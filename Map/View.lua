-- The map window: our own frame (never Blizzard's WorldMapFrame), a clipping viewport, and a canvas frame
-- moved with SetPoint and zoomed with SetScale, so the engine does the per-texture work. The view is a canvas
-- point at the viewport centre (cx, cy) plus a zoom (screen units per canvas unit). Wheel zoom eases toward a
-- target while keeping the point under the cursor still; dragging pans, with a little inertia.
-- Layers, bottom up: world and continent art (ArtLayer), unlocked zones' art and their hover highlight,
-- minimap detail (MinimapLayer), locked zones' art and their hover highlight (ZoneLayer, Hover), quest areas
-- (Quests); then, unscaled, quest givers and markers and group members (Pins), and on top the player arrow and
-- titles (Markers, Hover). Its one control is an options button in the top-right corner (Map/Options.lua); the cursor's
-- zone and coordinates show in the bottom-left corner.
--
-- Zoom stages, by level (zoom over the fully-zoomed-out zoom): the continent maps over Azeroth's at every zoom,
-- then zone maps and minimap detail fade in from the starts in Map/Stages.lua (tunable, /jagmap tune). The map opens
-- framed on the zone you're in, as the game's own map does.
local _, ns = ...
local V = {}
ns.View = V

local ZOOM_STEP = 1.3
local ZOOM_RATE = 14            -- per second, exponential approach to the target zoom
local PAN_RATE = 8              -- per second, for "centre on me"
local FRICTION = 5              -- per second, inertia decay after a drag
local MAX_TILE_PX = 1024        -- deepest zoom: a 512 px minimap tile drawn 1024 px wide
local OPEN_DETAIL_MARGIN = 0.95 -- opening zoom stays this far under where minimap detail starts
local DOCK_TOP = 24             -- the game's title bar (PortraitFrameTemplate: close button 24 high at the top)
local HOVER_EVERY = 0.05        -- seconds between hover checks (while the cursor or the view moves; else once a second)
local hoverMX, hoverMY, hoverOver, hoverStale = nil, nil, nil, 0

local window, viewport, canvas, overlay
local cx, cy, zoom, target = 0, 0, 1, 1
local minZoom, maxZoom = 0.05, 8
local anchor                    -- { ax, ay, sx, sy }: canvas point held under a viewport point while zooming
local panTo                     -- { x, y }: eased centre target
local drag                      -- { x, y, moved }: last cursor position while the left button is down
local vx, vy = 0, 0             -- pan velocity, viewport units per second
local dirty, more = true, false
local rect = {}                 -- reused view rect handed to the layers
local nextHover = 0
local dockedTo                  -- the game's map frame while we're docked over it (Map/Dock.lua), else nil
local embedHost, embedLost      -- another addon's frame we fill (JAGMap.Embed), and what to call if we're taken back
local releasing                 -- (while V.Unembed hides the window)
local chrome                    -- BasicFrameTemplateWithInset's own regions and frames (border, title bar, close)
local titleText                 -- our title
local grip

-- Opening diagnostics beyond the zone art: per layer, its shown textures the game hadn't loaded yet (pop-in).
-- Only what's on screen (the viewport's rect): the game lets go of what isn't drawn.
local function LayersUnloaded(rect)
    local parts = {}
    -- (screen rects: the canvas is scaled, the viewport isn't)
    local vl, vr, vb, vt
    if viewport then vl, vb, vr, vt = viewport:GetScaledRect() if vl then vr, vt = vl + vr, vb + vt end end
    local function Count(name, frame)
        if not frame then return end
        local n, all, mn, mall = 0, 0, 0, 0
        for _, r in ipairs({ frame:GetRegions() }) do
            local l, b, w, h = r:GetScaledRect()
            local on = l and vl and l < vr and l + w > vl and b < vt and b + h > vb
            if on and r.IsObjectLoaded and r:IsShown() then
                local mask = r.GetObjectType and r:GetObjectType() == "MaskTexture"
                if mask then
                    mall = mall + 1
                    if not r:IsObjectLoaded() then mn = mn + 1 end
                elseif r:GetTexture() then
                    all = all + 1
                    if not r:IsObjectLoaded() then n = n + 1 end
                end
            end
        end
        parts[#parts + 1] = ns.Format("%s %d/%d (masks %d/%d)", name, n, all, mn, mall)
    end
    Count("art", ns.ArtLayer.frame)
    Count("continents", ns.ArtLayer.continents)
    Count("gap+sea", ns.GapLayer.frame)
    if ns.ZoneLayer.MasksPending then
        parts[#parts + 1] = ns.Format("zone masks %d/%d", ns.ZoneLayer.MasksPending(rect))
    end
    return table.concat(parts, ", ")
end

local function CursorInViewport()
    local x, y = GetCursorPosition()
    local s = viewport:GetEffectiveScale()
    return x / s - viewport:GetLeft(), viewport:GetTop() - y / s
end

-- Visible canvas rect.
function V.Rect()
    local w, h = viewport:GetSize()
    local hw, hh = w / (2 * zoom), h / (2 * zoom)
    return cx - hw, cy - hh, cx + hw, cy + hh
end

-- Canvas point to viewport offsets from its top-left (y down).
function V.ToViewport(x, y)
    local x0, y0 = V.Rect()
    return (x - x0) * zoom, (y - y0) * zoom
end

function V.CursorCanvas()
    local sx, sy = CursorInViewport()
    local x0, y0 = V.Rect()
    return x0 + sx / zoom, y0 + sy / zoom
end

function V.IsMouseOver() return viewport and viewport:IsMouseOver() end
function V.Zoom() return zoom end
-- How far in from fully zoomed out: 1 at the far limit.
function V.Level() return zoom / minZoom end
function V.MinZoom() return minZoom end
function V.Viewport() return viewport end
function V.IsShown() return window ~= nil and window:IsShown() end
function V.Frame() return window end

-- Fully zoomed out, the whole world map fits the window exactly: it fills one axis, and sits in the middle of the
-- other with the window's background either side (none when the window has the map's shape). Panning stops at
-- the map's edges.
local function Limits()
    local P = ns.Projection
    local w, h = viewport:GetSize()
    if not w or w <= 0 or h <= 0 then return end
    minZoom = math.min(w / P.CANVAS_W, h / P.CANVAS_H)
    maxZoom = MAX_TILE_PX / P.TileUnits()
end

-- A view centre at zoom z kept so the map's edges stay out of the window (centred on an axis the map doesn't fill).
local function Inside(x, y, z)
    local P = ns.Projection
    local w, h = viewport:GetSize()
    local hw, hh = w / (2 * z), h / (2 * z)
    x = hw * 2 >= P.CANVAS_W and P.CANVAS_W / 2 or math.max(hw, math.min(P.CANVAS_W - hw, x))
    y = hh * 2 >= P.CANVAS_H and P.CANVAS_H / 2 or math.max(hh, math.min(P.CANVAS_H - hh, y))
    return x, y
end

local function Clamp()
    zoom = math.max(minZoom, math.min(maxZoom, zoom))
    target = math.max(minZoom, math.min(maxZoom, target))
    cx, cy = Inside(cx, cy, zoom)
    if panTo then panTo.x, panTo.y = Inside(panTo.x, panTo.y, target) end   -- (where it can end up)
end

local function Apply()
    local w, h = viewport:GetSize()
    canvas:SetScale(zoom)
    canvas:ClearAllPoints()
    -- Offsets are in the canvas's own (scaled) units.
    canvas:SetPoint("TOPLEFT", viewport, "TOPLEFT", -(cx - w / (2 * zoom)), cy - h / (2 * zoom))
end

function V.ZoomBy(factor, sx, sy)
    local w, h = viewport:GetSize()
    sx, sy = sx or w / 2, sy or h / 2
    local x0, y0 = V.Rect()
    anchor = { ax = x0 + sx / zoom, ay = y0 + sy / zoom, sx = sx, sy = sy }
    panTo = nil
    target = math.max(minZoom, math.min(maxZoom, target * factor))
end

-- Ease to a canvas point, optionally to a zoom given as minimap-tile pixels.
function V.Goto(x, y, tilePx)
    anchor, drag = nil, nil
    vx, vy = 0, 0
    panTo = { x = x, y = y }
    if tilePx then target = math.max(minZoom, math.min(maxZoom, tilePx / ns.Projection.TileUnits())) end
end

function V.CenterOnPlayer(tilePx)
    local x, y = ns.Markers.PlayerCanvas()
    if x then V.Goto(x, y, tilePx) return true end
    ns.Print("can't place you on the map here (inside an instance, or position hidden).")
    return false
end

-- Profiling (/jagmap perf): while on, each part's time per frame (debugprofilestop, ms), its total and peak.
local perf                      -- { frames, total, peak, ms = { part = total }, max = { part = peak } }

local function Timed(name, fn, ...)
    if not perf then return pcall(fn, ...) end
    local t0 = debugprofilestop()
    local r = { pcall(fn, ...) }
    local t = debugprofilestop() - t0
    perf.ms[name] = (perf.ms[name] or 0) + t
    if t > (perf.max[name] or 0) then perf.max[name] = t end
    return unpack(r)
end

function V.ProfileStart() perf = { frames = 0, total = 0, peak = 0, ms = {}, max = {} } end
function V.ProfileStop() local p = perf perf = nil return p end

local layersOnly                -- set for the update run as the map opens, before it's laid out (Open)
-- Each opening, measured (diag.opening): zones built for it, zone textures the game hadn't loaded on the first frame,
-- and the frames until it had them all.
local opening

local function OnUpdate(_, dt)
    local frameStart = perf and debugprofilestop()
    local changed = dirty
    dirty = false

    if drag then
        local x, y = CursorInViewport()
        local dx, dy = x - drag.x, y - drag.y
        if dx ~= 0 or dy ~= 0 then
            cx, cy = cx - dx / zoom, cy - dy / zoom
            if anchor then anchor.sx, anchor.sy = anchor.sx + dx, anchor.sy + dy end
            drag.moved = GetTime()
            changed = true
        end
        if dt > 0 then
            local k = math.min(1, dt * 20)
            vx, vy = vx + (dx / dt - vx) * k, vy + (dy / dt - vy) * k
        end
        drag.x, drag.y = x, y
    elseif vx ~= 0 or vy ~= 0 then
        cx, cy = cx - vx * dt / zoom, cy - vy * dt / zoom
        local f = math.exp(-FRICTION * dt)
        vx, vy = vx * f, vy * f
        if vx * vx + vy * vy < 400 then vx, vy = 0, 0 end
        changed = true
    end

    if panTo then
        local k = 1 - math.exp(-PAN_RATE * dt)
        cx, cy = cx + (panTo.x - cx) * k, cy + (panTo.y - cy) * k
        if math.abs(panTo.x - cx) * zoom < 0.5 and math.abs(panTo.y - cy) * zoom < 0.5 then
            cx, cy, panTo = panTo.x, panTo.y, nil
        end
        changed = true
    end

    if zoom ~= target then
        local lz, lt = math.log(zoom), math.log(target)
        local nl = lz + (lt - lz) * (1 - math.exp(-ZOOM_RATE * dt))
        zoom = math.abs(lt - nl) < 0.001 and target or math.exp(nl)
        if anchor then
            local w, h = viewport:GetSize()
            cx, cy = anchor.ax + (w / 2 - anchor.sx) / zoom, anchor.ay + (h / 2 - anchor.sy) / zoom
        end
        changed = true
    elseif anchor then
        anchor = nil
    end

    if changed then
        Clamp()
        Apply()
    end
    if changed or more then
        rect.x0, rect.y0, rect.x1, rect.y1 = V.Rect()
        rect.zoom = zoom
        rect.level = zoom / minZoom
        rect.w, rect.h = viewport:GetSize()
        if not ns.broken.gaps then
            local ok, err = Timed("GapLayer.Update", ns.GapLayer.Update, rect.level)
            if not ok then ns.Break("gaps", err) end
        end
        local detailMore, zonesMore = false, false
        if not ns.broken.zoneart then
            local ok, res = Timed("ZoneLayer.Update", ns.ZoneLayer.Update, rect)
            if ok then zonesMore = res else ns.Break("zoneart", res) end
        end
        if not ns.broken.detail then
            local ok, res = Timed("MinimapLayer.Update", ns.MinimapLayer.Update, rect)
            if ok then detailMore = res else ns.Break("detail", res) end
        end
        more = detailMore or zonesMore
    end
    if not ns.broken.detail then
        local ok, err = Timed("MinimapLayer.Tick", ns.MinimapLayer.Tick)
        if not ok then ns.Break("detail", err) end
    end
    if not ns.broken.quests then
        local ok, err = Timed("Quests.Update", ns.Quests.Update, rect, changed)
        if not ok then ns.Break("quests", err) end
    end
    if not ns.broken.group then
        local ok, err = Timed("Group.Update", ns.Group.Update, changed)
        if not ok then ns.Break("group", err) end
    end
    if not ns.broken.labels then
        local ok, err = Timed("Labels.Update", ns.Labels.Update, rect, changed)
        if not ok then ns.Break("labels", err) end
    end
    if not ns.broken.zoneBadges then
        local ok, err = Timed("ZoneBadges.Update", ns.ZoneBadges.Update, changed)
        if not ok then ns.Break("zoneBadges", err) end
    end
    if not ns.broken.flight then
        local ok, err = Timed("Flight.Update", ns.Flight.Update, changed)
        if not ok then ns.Break("flight", err) end
    end
    if not ns.broken.dungeons then
        local ok, err = Timed("Dungeons.Update", ns.Dungeons.Update, changed)
        if not ok then ns.Break("dungeons", err) end
    end
    if not ns.broken.transports then
        local ok, err = Timed("Transports.Update", ns.Transports.Update, changed)
        if not ok then ns.Break("transports", err) end
    end
    if not ns.broken.corpse then
        local ok, err = Timed("Corpse.Update", ns.Corpse.Update, changed)
        if not ok then ns.Break("corpse", err) end
    end
    if not ns.broken.mark then
        local ok, err = Timed("Mark.Update", ns.Mark.Update, changed)
        if not ok then ns.Break("mark", err) end
    end
    if not ns.broken.zoneart then
        local ok, err = Timed("ZoneLayer.Tick", ns.ZoneLayer.Tick, dt, rect)
        if not ok then ns.Break("zoneart", err) end
    end
    if layersOnly then return end                       -- (the opening's own pass: the cursor parts wait a frame)
    do
        local ok, err = Timed("Markers.Update", ns.Markers.Update, changed)
        if not ok then ns.Break("markers", err) end
    end
    if dockedTo then
        local ok, err = Timed("Dock.Tick", ns.Dock.Tick)
        if not ok then ns.Break("dock", err) end
    end
    if not ns.broken.hover then
        local now = GetTime()
        local ok, err = true, nil
        -- what's under the cursor can only change when the cursor or the view moves (or the map changed under it)
        local mx, my = GetCursorPosition()
        local over = V.IsMouseOver() and true or false
        local still = not changed and mx == hoverMX and my == hoverMY and over == hoverOver and now < hoverStale
        if not still and (changed or now >= nextHover) then
            nextHover, hoverMX, hoverMY, hoverOver, hoverStale = now + HOVER_EVERY, mx, my, over, now + 1
            ok, err = Timed("Hover.Refresh", ns.Hover.Refresh)
            if not ns.broken.underground then
                local x, y
                if V.IsMouseOver() and ns.Stages.Alpha("detail", V.Level()) > 0 then x, y = V.CursorCanvas() end
                local uok, uerr = Timed("Interiors.Hover", ns.Interiors.Hover, x, y)
                if not uok then ns.Break("underground", uerr) end
            end
        end
        if ok then ok, err = Timed("Hover.Tick", ns.Hover.Tick, dt) end
        if not ok then ns.Break("hover", err) end
    end
    if opening then
        opening.frames = opening.frames + 1
        local pending, all = ns.ZoneLayer.Pending(rect)
        if opening.frames == 1 then
            opening.firstPending, opening.textures = pending, all
            local lok, layers = pcall(LayersUnloaded, rect)
            opening.layers = lok and layers or ("error: " .. tostring(layers))
            opening.built = ns.ZoneLayer.stats.builds - opening.builds
        end
        if pending == 0 or opening.frames >= 300 then
            ns.db.diag.opening = { zonesBuilt = opening.built, texturesNotLoadedAtFirst = opening.firstPending,
                textures = opening.textures, framesUntilLoaded = pending == 0 and opening.frames or "300+" }
            -- the last few, side by side: unloaded at the opening's own pass / at the first frame, faded in, ready
            local h = ns.db.diag.openings or {}
            ns.db.diag.openings = h
            table.insert(h, 1, ns.Format("%s: %d/%d unloaded (pass/frame 1), %d frames%s%s", date and date("%H:%M:%S") or "?",
                opening.syncPending or -1, opening.firstPending or -1, opening.frames,
                opening.gated and ", faded in" or "", opening.ready and ", held ready" or "")
                .. (opening.layers and ("; not loaded at frame 1: " .. opening.layers) or ""))
            while #h > 10 do table.remove(h) end
            opening = nil
        end
    end
    if perf then
        perf.frames = perf.frames + 1
        local t = debugprofilestop() - frameStart
        perf.total = perf.total + t
        if t > perf.peak then perf.peak = t end
    end
end

local function SaveWindow()
    if not window or dockedTo then return end
    ns.db.window = { left = window:GetLeft(), top = window:GetTop(), width = window:GetWidth(), height = window:GetHeight() }
end

local function SaveView()
    ns.db.view = { cx = cx, cy = cy, zoom = target }
end

-- The map's one control: a round button in its top-right corner (the game's own map buttons' look) opening the
-- options (Map/Options.lua).

-- An option by its text (tests, slash commands): { text, get, set, ... }.
function V.MenuItem(text) return ns.Options.Item(text) end

local function MenuButton(parent)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(32, 32)
    b:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -4, -2)
    b:SetFrameLevel(parent:GetFrameLevel() + 5)
    -- the game's own map options button (Camelot's WorldMapTrackingOptionsButtonTemplate): its round atlas at
    -- 4, -6, the pressed one while held, the same added at 40% as the highlight
    local UP, DOWN = "common-dropdown-a-button", "common-dropdown-a-button-pressed"
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetPoint("TOPLEFT", 4, -6)
    if ns.HasAtlas(UP) then
        icon:SetAtlas(UP, true)
        local hl = b:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAtlas(UP, true)
        hl:SetPoint("TOPLEFT", 4, -6)
        hl:SetBlendMode("ADD")
        hl:SetAlpha(0.4)
    else
        icon:SetTexture("Interface\\Buttons\\UI-OptionsButton")
        icon:SetSize(20, 20)
    end
    b.icon = icon
    b:SetScript("OnMouseDown", function() if ns.HasAtlas(DOWN) then icon:SetAtlas(DOWN, true) end end)
    b:SetScript("OnMouseUp", function() if ns.HasAtlas(UP) then icon:SetAtlas(UP, true) end end)
    b:SetScript("OnClick", function(self) ns.Options.Toggle(self) end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText("Map options")
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function(self) if GameTooltip:GetOwner() == self then GameTooltip:Hide() end end)
    return b
end

local function Create()
    local P = ns.Projection
    local f = CreateFrame("Frame", "JAGMapFrame", UIParent, "BasicFrameTemplateWithInset")
    f:SetFrameStrata("HIGH")
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:SetResizable(true)
    if f.SetResizeBounds then f:SetResizeBounds(420, 320) end
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    -- docked, a drag on our title or border moves the game's map frame, and ours with it (Map/Dock.lua)
    f:SetScript("OnDragStart", function(self) if dockedTo then ns.Dock.StartMove() else self:StartMoving() end end)
    f:SetScript("OnDragStop", function(self)
        if dockedTo then ns.Dock.StopMove() return end
        self:StopMovingOrSizing()
        SaveWindow()
    end)
    local w = ns.db.window
    if w and w.left and w.top then
        f:SetSize(w.width, w.height)
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", w.left, w.top)
    else
        f:SetSize(1000, 700)
        f:SetPoint("CENTER")
    end
    tinsert(UISpecialFrames, "JAGMapFrame")  -- Escape closes it
    chrome = { regions = { f:GetRegions() }, frames = { f:GetChildren() } }   -- (the template's, before ours)

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("TOP", 0, -6)
    title:SetText("Just A Good Map")
    titleText = title

    viewport = CreateFrame("Frame", nil, f)
    viewport:SetPoint("TOPLEFT", 8, -28)
    viewport:SetPoint("BOTTOMRIGHT", -8, 8)
    viewport:SetClipsChildren(true)
    viewport:EnableMouse(true)
    viewport:EnableMouseWheel(true)
    -- beside the map when the window's shape is far from the map's (Limits): the game's frame background
    local bg = viewport:CreateTexture(nil, "BACKGROUND", nil, -8)
    bg:SetAllPoints()
    bg:SetColorTexture(0.09, 0.08, 0.07, 1)
    local rock = viewport:CreateTexture(nil, "BACKGROUND", nil, -7)
    rock:SetAllPoints()
    rock:SetTexture("Interface\\FrameGeneral\\UI-Background-Rock", "REPEAT", "REPEAT")
    rock:SetHorizTile(true)
    rock:SetVertTile(true)


    canvas = CreateFrame("Frame", nil, viewport)
    canvas:SetSize(P.CANVAS_W, P.CANVAS_H)
    canvas:SetFrameLevel(viewport:GetFrameLevel() + 1)
    ns.Pins.Init(viewport, viewport:GetFrameLevel() + 12)
    overlay = CreateFrame("Frame", nil, viewport)
    overlay:SetAllPoints(viewport)
    overlay:SetFrameLevel(viewport:GetFrameLevel() + 20)

    ns.ArtLayer.Init(canvas)
    ns.GapLayer.Init(canvas)
    ns.ZoneLayer.Init(canvas)
    ns.MinimapLayer.Init(canvas)
    ns.Zones.OnChange(V.Refresh)
    ns.On("MAP_EXPLORATION_UPDATED", V.Refresh)

    -- the cursor's zone and coordinates, in the map's bottom-left corner on a dark backing (shown with text only)
    local readText = overlay:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    readText:SetPoint("BOTTOMLEFT", overlay, "BOTTOMLEFT", 10, 8)
    readText:SetJustifyH("LEFT")
    local readBack = overlay:CreateTexture(nil, "ARTWORK")
    readBack:SetColorTexture(0, 0, 0, 0.55)
    readBack:SetPoint("TOPLEFT", readText, "TOPLEFT", -6, 4)
    readBack:SetPoint("BOTTOMRIGHT", readText, "BOTTOMRIGHT", 6, -4)
    readBack:Hide()
    ns.Markers.Init(overlay, {
        SetText = function(_, text)
            readText:SetText(text)
            readBack:SetShown(text ~= nil and text ~= "")
        end,
    })
    ns.Hover.Init(canvas, overlay)
    ns.Quests.Init(canvas)
    ns.Group.Init()
    ns.Labels.Init()
    ns.Corpse.Init()
    ns.Mark.Init()
    ns.ZoneBadges.Init()
    ns.Flight.Init()
    ns.Dungeons.Init()
    ns.Transports.Init()

    ns.Tune.Init(viewport)
    V.menuButton = MenuButton(overlay)

    grip = CreateFrame("Button", nil, f)
    grip:SetSize(16, 16)
    grip:SetPoint("BOTTOMRIGHT", -4, 4)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    grip:SetScript("OnMouseDown", function() f:StartSizing("BOTTOMRIGHT") end)
    grip:SetScript("OnMouseUp", function() f:StopMovingOrSizing() SaveWindow() end)

    viewport:SetScript("OnSizeChanged", function() Limits() Clamp() Apply() dirty = true end)
    viewport:SetScript("OnMouseWheel", function(_, delta) V.ZoomBy(ZOOM_STEP ^ delta, CursorInViewport()) end)
    viewport:SetScript("OnMouseDown", function(_, button)
        if button == "LeftButton" then
            local x, y = CursorInViewport()
            drag = { x = x, y = y, sx = x, sy = y, moved = GetTime() }
            vx, vy, panTo = 0, 0, nil
        end
    end)
    viewport:SetScript("OnMouseUp", function(_, button)
        if button == "LeftButton" and drag then
            if GetTime() - drag.moved > 0.08 then vx, vy = 0, 0 end  -- held still before letting go: no fling
            local x, y = CursorInViewport()
            local click = math.abs(x - drag.sx) + math.abs(y - drag.sy) < 4
            drag = nil
            -- a click (not a pan) on a dungeon entrance: its map
            -- (flight points first while they're given priority: JAGMap.FlightPins.SetPriority)
            local first = click and ns.Flight.HasPriority() and ns.Flight.PinUnderMouse()
            local pin = click and not first and ns.Dungeons.PinUnderMouse()
            local dock = click and not first and not pin and ns.Transports.PinUnderMouse()
            local flight = first or (click and not pin and not dock and ns.Flight.PinUnderMouse())
            if flight and ns.Flight.Click(flight) then
                vx, vy = 0, 0
            elseif pin then
                vx, vy = 0, 0
                ns.DungeonView.OpenEntrance(pin.instances)
            elseif dock then                                -- a boat's or zeppelin's dock: to the other end
                vx, vy = 0, 0
                ns.Transports.GoOtherEnd(dock)
            end
        elseif button == "RightButton" then
            V.ZoomBy(1 / (ZOOM_STEP * ZOOM_STEP), CursorInViewport())
        end
    end)
    f:SetScript("OnUpdate", OnUpdate)
    f:SetScript("OnHide", function()
        local embedded = embedHost ~= nil
        -- hidden from outside (Escape) while embedded: give the window back, and tell the host
        if embedded and not releasing then C_Timer.After(0, function() V.Unembed(true) end) end
        -- the view it closed on may have left the zones around you undrawn (zoomed out, elsewhere): draw the opening
        -- view once, invisibly, so they're loaded for the next opening
        C_Timer.After(0, function() if not window:IsShown() then pcall(V.Warm) end end)    -- (next frame)
        if opening and ns.db then
            local pending, all = ns.ZoneLayer.Pending(rect)
            ns.db.diag.opening = { zonesBuilt = opening.built, texturesNotLoadedAtFirst = opening.firstPending,
                textures = opening.textures, framesUntilLoaded = "closed after " .. opening.frames .. " frames, "
                .. pending .. " of " .. all .. " not loaded" }
            opening = nil
        end
        if ns.Options then ns.Options.Hide() end
        drag = nil
        if not embedded then SaveView() end         -- (an embedded view isn't the world map's "last" view)
        ns.Hover.Clear()
    end)

    window = f
    Limits()
    local v = ns.db.view
    if v and v.cx then
        cx, cy, zoom, target = v.cx, v.cy, v.zoom, v.zoom
    else
        cx, cy = P.CANVAS_W / 2, P.CANVAS_H / 2
        zoom, target = minZoom, minZoom
    end
    Clamp()
    Apply()
    dirty = true
    f:Hide()                        -- (made ahead of opening, by the warm-up: shown only when the map opens)
end

-- Ease to a canvas point; if a zone is given and the map is zoomed out past where its map fills the window,
-- zoom in to frame it (never as close as minimap detail).
function V.Focus(x, y, z)
    if not viewport then return end
    local tilePx
    if z then
        local x0, y0, x1, y1 = ns.Projection.ZoneRect(z)
        local w, h = viewport:GetSize()
        if x0 and x1 > x0 and y1 > y0 then
            local fit = math.min(w / (x1 - x0), h / (y1 - y0), ns.Stages.Start("detail") * OPEN_DETAIL_MARGIN * minZoom)
            if target < fit then tilePx = fit * ns.Projection.TileUnits() end
        end
    end
    V.Goto(x, y, tilePx)
end

-- The view the map opens on, for a viewport of w x h: centre and zoom, and the zoom fully zoomed out; nil where
-- there's nothing to open on (inside an instance, unknown spots, with nothing left to go back to). By the
-- openTo setting:
--   "region": the zone you're in, its whole map in the window, centred on it (never as close as minimap detail);
--   "me": you in the middle, as close as "region";
--   "last": where the map was when it closed (else as "region").
local function OpeningView(w, h)
    local P = ns.Projection
    local mz = math.min(w / P.CANVAS_W, h / P.CANVAS_H)
    local mode, v = ns.db.openTo, ns.db.view
    if mode == "last" and type(v) == "table" and type(v.cx) == "number" and type(v.cy) == "number"
        and type(v.zoom) == "number" and v.zoom > 0 then
        return v.cx, v.cy, math.max(mz, v.zoom), mz
    end
    local inst, wx, wy = P.PlayerWorld()
    local c = inst and P.byInstance[inst]
    if not c then return nil end
    local z = ns.Zones.ZoneAt(inst, wx, wy)
    local cap = ns.Stages.Start("detail") * OPEN_DETAIL_MARGIN * mz
    local x, y, zm = nil, nil, cap
    if z then
        local a = z.art
        local x0, y0 = P.WorldToCanvas(c, a[3], a[4])
        local x1, y1 = P.WorldToCanvas(c, a[1], a[2])
        x, y, zm = (x0 + x1) / 2, (y0 + y1) / 2, math.min(w / (x1 - x0), h / (y1 - y0), cap)
    end
    if mode == "me" or not z then x, y = P.WorldToCanvas(c, wx, wy) end
    return x, y, zm, mz
end

local function OpenOnPlayer()
    local w, h = viewport:GetSize()
    local ox, oy, oz = OpeningView(w, h)
    if not ox then return false end
    anchor, panTo, drag, vx, vy = nil, nil, nil, 0, 0
    cx, cy, zoom = ox, oy, oz
    target = zoom
    Clamp()
    Apply()
    dirty = true
    return true
end

local function Ensure()
    if window then return true end
    if not ns.Projection.ready then
        local ok, built, reason = pcall(ns.Projection.Build)
        if not ok or not built then
            ns.Print("couldn't lay out the map: %s", ok and reason or built)
            return false
        end
    end
    Create()
    return true
end


-- Warming (Map/Preload.lua): while the map is closed (on entering the world, on reaching a new zone, after it closes),
-- the view it will open on is worked out, its zones built (ZoneLayer.Ensure) and the files it draws (zone maps,
-- continent and Azeroth art, gap fill) handed to the hold, which keeps them drawn at the size the map draws them,
-- so the game keeps them loaded. The canvas itself stays put (moving it to another frame and back cost a frame or
-- two of drawing as the map opened).
function V.Warm()
    if not Ensure() or window:IsShown() then return false end
    local w, h = viewport:GetSize()
    if not w or w < 50 or not h or h < 50 then
        -- never shown yet: the size it will open at (docked, the saved map area; else the window's, less its edges)
        local d, win = ns.db.dockSize, ns.db.window
        if ns.db.dock ~= false and type(d) == "table" and d.w then w, h = d.w, d.h - DOCK_TOP
        elseif type(win) == "table" and win.width then w, h = win.width - 16, win.height - 36
        else w, h = 1000, 640 end
    end
    local ox, oy, oz, mz = OpeningView(w, h)
    if not ox then return false end
    local r = { x0 = ox - w / (2 * oz), y0 = oy - h / (2 * oz), x1 = ox + w / (2 * oz), y1 = oy + h / (2 * oz),
        zoom = oz, level = oz / mz, w = w, h = h }
    local builds = ns.ZoneLayer.stats.builds
    ns.ZoneLayer.Ensure(r)
    if ns.GapLayer.Ensure then ns.GapLayer.Ensure() end
    local files = ns.ZoneLayer.FilesIn(r, oz)
    for _, layer in ipairs({ ns.ArtLayer, ns.GapLayer, ns.SeaLayer }) do
        for _, e in ipairs(layer.FilesIn(r, oz)) do files[#files + 1] = e end
    end
    if ns.Preload and ns.Preload.Hold then ns.Preload.Hold(files) end
    if ns.db and ns.db.diag then ns.db.diag.warm = { files = #files, built = ns.ZoneLayer.stats.builds - builds } end
    return true
end

local function Open()
    local ready = false
    if ns.Preload and ns.Preload.NoteOpening then
        local ok, r = pcall(ns.Preload.NoteOpening)
        ready = ok and r == true
    end
    -- the viewport was just given its docked size (Dress): lay it out now and take its limits from that, or the
    -- opening zoom came from the size it had while closed (the free window's) and the map opened further out
    viewport:GetRect()
    Limits()
    opening = { builds = ns.ZoneLayer.stats.builds, frames = 0 }
    local ok, opened = pcall(OpenOnPlayer)
    if not ok then ns.Break("open", opened) end
    ns.Quests.OnShow()
    ns.Flight.Refresh()
    ns.Dungeons.Refresh()
    window:Show()
    -- the whole view brought up to date now, before the map is first drawn: else its first frame showed the layers as
    -- they were when it closed (zoomed out: no zone maps), and they snapped in a frame later
    layersOnly = true
    OnUpdate(window, 0)
    layersOnly = nil
    -- anything of the zone maps in view still unloaded: they wait hidden and fade in (ZoneLayer.Gate), no pop
    -- (not when everything held for this view was still loaded: textures in a window that was hidden can read as
    -- unloaded until it's drawn once, and gating on that faded the zone maps in on every opening for nothing)
    local syncPending = ns.ZoneLayer.Pending(rect)
    local gated = not ready and syncPending > 0
    if gated then ns.ZoneLayer.Gate() end
    if opening then opening.syncPending, opening.gated, opening.ready = syncPending, gated, ready end
    dirty, hoverStale = true, 0                         -- (and fully again on its first frame: hover and all)
    if not ns.broken.dungeonView then
        local dok, err = pcall(ns.DungeonView.OnMapOpen)        -- (inside a dungeon: its map)
        if not dok then ns.Break("dungeonView", err) end
    end
end

function V.Show()
    if embedHost then return end
    if not Ensure() then return end
    if dockedTo then window:Show() return end
    Open()
end

function V.Toggle()
    if dockedTo or embedHost then return end  -- docked: it closes with the game's map (M or Escape); /jagmap says so
    if window and window:IsShown() then window:Hide() else V.Show() end
end

-- The free window's own place and size (saved), or the default.
local function PlaceFree()
    window:ClearAllPoints()
    local w = ns.db.window
    if w and w.left and w.top then
        window:SetSize(w.width, w.height)
        window:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", w.left, w.top)
    else
        window:SetSize(1000, 700)
        window:SetPoint("CENTER")
    end
end

-- The window's dress: free, its own frame (border, title, close button, resize grip); docked, none of that: the map
-- fills the game's map frame under its title bar, framed by the game's own border.
local function Dress(docked, mapArea)
    for _, r in ipairs(chrome.regions) do r:SetShown(not docked) end
    for _, c in ipairs(chrome.frames) do c:SetShown(not docked) end
    if type(window.CloseButton) == "table" then window.CloseButton:SetShown(not docked) end
    titleText:SetShown(not docked)
    grip:SetShown(not docked)
    viewport:ClearAllPoints()
    if docked then
        viewport:SetPoint("TOPLEFT", window, "TOPLEFT")
        viewport:SetPoint("BOTTOMRIGHT", mapArea, "BOTTOMRIGHT")
    else
        viewport:SetPoint("TOPLEFT", 8, -28)
        viewport:SetPoint("BOTTOMRIGHT", -8, 8)
    end
end

-- Docked: the window lies over the game's map frame, below its title bar (so its close and maximize/minimize
-- buttons stay uncovered), from its map area's left edge to its right (the quest log beside it stays the game's;
-- maximized, the map area spans the whole frame), one strata above it. The game's quest log toggle sits over the
-- map's bottom-right corner, as on the game's own map (Map/Dock.lua's proxy).

-- The game's frame border is drawn over its own map, but our window is a strata above the game's frame, so our
-- map would cover the border's inner edge (and the portrait, its round icon hanging down past the title bar). So a
-- copy of the border lies over our map: each NineSlice piece of the game's border frame (PortraitFrameTemplate's,
-- NineSliceLayouts.lua) redrawn with the same atlas and tiling, anchored to the game's own piece so it follows it
-- (maximized the game swaps its layout), and the portrait inside its ring, placed as the game places it
-- (SharedUIPanelTemplates.xml), shown while the game's is. Read every 0.2 s; nothing is written into the game's frames.
local borderCopy
local PORTRAIT_ASSET = "Interface\\QuestFrame\\UI-QuestLog-BookIcon"
local PIECES = { "TopLeftCorner", "TopRightCorner", "BottomLeftCorner", "BottomRightCorner",
                 "TopEdge", "BottomEdge", "LeftEdge", "RightEdge" }

local function CopyPiece(copy, src)
    if type(src) ~= "table" or not src.IsShown or not src:IsShown() then copy:Hide() return end
    local atlas = src.GetAtlas and src:GetAtlas()
    if atlas and not ns.IsSecret(atlas) then
        if copy.atlas ~= atlas then copy.atlas = atlas copy:SetAtlas(atlas) end
    else
        local tex = src:GetTexture()
        if tex == nil or ns.IsSecret(tex) then copy:Hide() return end
        copy.atlas = nil
        copy:SetTexture(tex)
        copy:SetTexCoord(src:GetTexCoord())
    end
    if src.GetHorizTile then copy:SetHorizTile(src:GetHorizTile()) copy:SetVertTile(src:GetVertTile()) end
    if copy.src ~= src then copy.src = src copy:ClearAllPoints() copy:SetAllPoints(src) end
    copy:Show()
end

local function BorderCopy(map)
    local border = map.BorderFrame
    if type(border) ~= "table" or not border.GetObjectType then return end
    local container = type(border.PortraitContainer) == "table" and border.PortraitContainer
    if not borderCopy then
        local f = CreateFrame("Frame", nil, window)
        f:SetAllPoints(border)
        f.pieces = {}
        for _, key in ipairs(PIECES) do
            local t = f:CreateTexture(nil, "OVERLAY", nil, 0)
            if t.SetSnapToPixelGrid then t:SetSnapToPixelGrid(false) t:SetTexelSnappingBias(0) end
            t:Hide()
            f.pieces[key] = t
        end
        local icon = f:CreateTexture(nil, "OVERLAY", nil, 1)
        icon:SetSize(62, 62)
        icon:SetPoint("TOPLEFT", border, "TOPLEFT", -5, 7)
        local mask = f:CreateMaskTexture()
        mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        mask:SetPoint("TOPLEFT", icon, "TOPLEFT", 2, 0)
        mask:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", -2, 4)
        icon:AddMaskTexture(mask)
        icon:SetTexture(PORTRAIT_ASSET)
        f.icon = icon
        local elapsed = 1
        local function Follow(self)
            local nine = type(border.NineSlice) == "table" and border.NineSlice or {}
            for key, t in pairs(self.pieces) do CopyPiece(t, nine[key]) end
            local src = container and container.portrait
            local on = src and src.IsVisible and src:IsVisible() or false                 -- (SetPortraitShown)
            self.icon:SetShown(on)
            if on and src.GetTexture then
                local tex = src:GetTexture()
                if tex ~= nil and not ns.IsSecret(tex) and tex ~= self.tex then
                    self.tex = tex
                    self.icon:SetTexture(tex)
                end
            end
        end
        f:SetScript("OnUpdate", function(self, dt)
            elapsed = elapsed + dt
            if elapsed < 0.2 then return end
            elapsed = 0
            local ok, err = pcall(Follow, self)
            if not ok then
                self:SetScript("OnUpdate", nil)
                ns.Break("border", err)
            end
        end)
        borderCopy = f
    end
    borderCopy:SetFrameLevel(window:GetFrameLevel() + 40)
    borderCopy:Show()
end

-- The game's border frame (HIGH strata, over its map and ours) draws a thin line (InsetBorderTop) along the top of
-- its own map area, under its nav bar; our map starts higher, so the line would cut across it. Docked, it's faded out
-- (a plain widget call, as Dock.lua's sizing; nothing written into the game's tables), and back when undocked.
local steppedAside = false         -- the window hidden for another map (V.StepAside)
local function InsetLine(map, alpha)
    local border = map and map.BorderFrame
    local line = type(border) == "table" and border.InsetBorderTop
    if type(line) == "table" and line.SetAlpha then line:SetAlpha(alpha) end
end

-- The game's map buttons in HIGH strata (Camelot's map pin button top-left, its map filter dropdown top-right, the
-- floor dropdown): they work on the game's map under ours and would lie over our map (our window is in the game's
-- map strata, MEDIUM, so bags and windows lie over it). Docked, they're faded out and let clicks through to our map
-- (plain widget calls: SetAlpha, EnableMouse), and back when undocked. Kept so every frame (V.Layer).
local function GameOverlays(map, on)
    local list = map and map.overlayFrames
    if type(list) ~= "table" then return end
    for _, f in ipairs(list) do
        if type(f) == "table" and f.GetFrameStrata and f:GetFrameStrata() == "HIGH" then
            local a = on and 1 or 0
            if f:GetAlpha() ~= a then f:SetAlpha(a) end
            if f.IsMouseEnabled and f:IsMouseEnabled() ~= on then f:EnableMouse(on) end
        end
    end
end

function V.Dock(map, mapArea)
    if not Ensure() then return end
    if embedHost then V.Unembed(true) end          -- the game's map takes the window back
    local wasDocked = dockedTo ~= nil
    dockedTo = map
    mapArea = mapArea or map
    window:ClearAllPoints()
    -- (the map area's left edge is the title spacer's, Blizzard_WorldMap.xml: TOPLEFT 2, 0 in the frame)
    local spacer = map.TitleCanvasSpacerFrame
    if type(spacer) == "table" then
        window:SetPoint("TOPLEFT", spacer, "TOPLEFT", 0, -DOCK_TOP)
    else
        window:SetPoint("TOPLEFT", map, "TOPLEFT", 2, -DOCK_TOP)
    end
    window:SetPoint("BOTTOMRIGHT", mapArea, "BOTTOMRIGHT", 0, 0)
    window:SetToplevel(false)                       -- (the game's map frame is the window now: it's raised, not us)
    ns.Dock.Adopt(window, map, ns.Dock.ABOVE_PINS)
    Dress(true, mapArea)
    if ns.DungeonView and ns.DungeonView.Watch then ns.DungeonView.Watch(true) end
    if not ns.broken.border then
        local ok, err = pcall(BorderCopy, map)
        if not ok then ns.Break("border", err) end
    end
    pcall(InsetLine, map, 0)
    pcall(GameOverlays, map, false)
    if not wasDocked or not window:IsShown() then Open() end
end

function V.Undock()
    if not dockedTo then return end
    pcall(InsetLine, dockedTo, 1)
    pcall(GameOverlays, dockedTo, true)
    steppedAside = false
    dockedTo = nil
    if ns.DungeonView and ns.DungeonView.Watch then ns.DungeonView.Watch(false) end
    if borderCopy then borderCopy:Hide() end
    window:Hide()
    ns.Dock.Release(window, "HIGH")
    window:SetToplevel(true)
    Dress(false)
    PlaceFree()
end

function V.IsDocked() return dockedTo ~= nil end

-- Embedded (JAGMap.Embed, for other addons): the map, with everything on it, fills another addon's frame, without
-- its own window dress, until V.Unembed. There is one map: while the game's map has it (docked and open) it can't
-- be embedded, and opening the game's map takes it back (onLost is called then, and when Escape hides it).
function V.Embed(host, onLost)
    if type(host) ~= "table" or not host.GetObjectType then return false end
    if dockedTo then return false end
    if not Ensure() then return false end
    if embedHost and embedHost ~= host then V.Unembed(true) end
    embedHost, embedLost = host, onLost
    window:ClearAllPoints()
    window:SetAllPoints(host)
    window:SetToplevel(false)
    ns.Dock.Adopt(window, host, 5)
    Dress(true, window)
    if window:IsShown() then
        viewport:GetRect()
        Limits()
        Clamp()
        dirty = true
    else
        Open()
    end
    return true
end

function V.Unembed(lost)
    if not embedHost then return end
    local cb = embedLost
    releasing = true
    window:Hide()
    releasing = nil
    embedHost, embedLost = nil, nil
    ns.Dock.Release(window, "HIGH")
    window:SetToplevel(true)
    Dress(false)
    PlaceFree()
    if lost and type(cb) == "function" then
        local ok, err = pcall(cb)
        if not ok then geterrorhandler()(err) end
    end
end

function V.EmbeddedIn() return embedHost end

-- for other addons: JAGMap.Embed
--   Show(host, onLost) -> true if the map now fills host (a frame of yours); false if it can't (the game's map has
--     it open). onLost() runs if it's taken back without your Hide (the game's map opened, Escape).
--   Hide()  give it back.   Host() -> the frame it fills, or nil.
JAGMap = JAGMap or {}
JAGMap.Embed = {
    apiVersion = 1,
    Show = function(host, onLost) return V.Embed(host, onLost) == true end,
    Hide = function() V.Unembed(false) end,
    Host = function() return embedHost end,
}

-- Docked, every frame (Dock.Tick): our map kept in the game's map's strata, just over its pins (the game sets its
-- map's strata as it opens, and raises it among the windows when clicked).
function V.Layer(map)
    if not window or dockedTo ~= map then return end
    local level = window:GetFrameLevel()
    ns.Dock.Adopt(window, map, ns.Dock.ABOVE_PINS)
    if borderCopy and window:GetFrameLevel() ~= level then borderCopy:SetFrameLevel(window:GetFrameLevel() + 40) end
    if not steppedAside then pcall(GameOverlays, map, false) end
end

-- Docked: hide the window while another map should show instead (Dungeon Journal's over the game's frame, or the
-- game's own map in a battleground or arena), and show it again after. Stepped aside, the game's map buttons and
-- its map-top line are given back.
function V.StepAside(on)
    if not window or not dockedTo then return end
    steppedAside = on and true or false
    if on then window:Hide() elseif not window:IsShown() then window:Show() end
    pcall(GameOverlays, dockedTo, on)
    pcall(InsetLine, dockedTo, on and 1 or 0)
end
function V.SteppedAside() return steppedAside end

function V.ResetWindow()
    ns.db.window, ns.db.view = nil, nil
    ns.Dock.Reset()
    if window and not dockedTo then PlaceFree() end
end

function V.Debug()
    local active, pooled, loading = ns.MinimapLayer.Counts()
    local s = ns.MinimapLayer.stats
    ns.Print("layout %s, canvas %.0fx%.0f, zoom %.3f (%.3f-%.3f), tile %.0f px",
        ns.Projection.layout, ns.Projection.CANVAS_W, ns.Projection.CANVAS_H or 0, zoom, minZoom, maxZoom,
        ns.Projection.TileUnits() * zoom)
    ns.Print("detail tiles: %d active, %d pooled, %d loading; %d loaded, %d released, peak %d, avg load %.0f ms",
        active, pooled, loading, s.loaded, s.released, s.peak, s.loaded > 0 and s.loadTime / s.loaded * 1000 or 0)
    local zones, locked, textures = ns.ZoneLayer.Counts()
    ns.Print("zone art: %d zones built (%d locked), %d textures; detail: %s; level %.2f", zones, locked, textures,
        ns.db.detail, zoom / minZoom)
    ns.Print("view centre %.1f, %.1f", cx, cy)
    local markers, offers, blobs = ns.Quests.Counts()
    ns.Print("quests: %d markers, %d givers, %d area frames; group dots: %d", markers, offers, blobs, ns.Group.Count())
end

-- Redraw everything for the current view on the next frame (after a setting change).
function V.Refresh()
    dirty = true
end
