-- JAGMap over the game's own map, with the game's own quest log beside it.
--
-- The game opens its map (M, L, its buttons) as its own code, and we only watch: when WorldMapFrame shows, our
-- window lies over its map area (View.Dock), leaving its quest log (QuestMapFrame) on the right uncovered and
-- entirely the game's: its details view, share and abandon, done by the game's own frames from your clicks. We
-- never write into its frames or call its panel functions (writing Blizzard state is how OpenMap taints them).
--
-- What we take from the game's map we only read, through hooks that run after its own code:
--   * a quest hovered in its log (SetHighlightedQuestID) shows that quest's area on our map;
--   * a quest clicked in its log (SetFocusedQuestID) moves our map to it;
--   * its map closing (OnHide) closes ours.
-- The log's show/hide button sits in the map area's bottom-right corner, under our window, so a secure "click"
-- button (SecureActionButtonTemplate, type "click") with the same art lies over it and clicks the game's button
-- for you, the way the secure templates are meant to be used. It's protected, so it's placed and shown only out of
-- combat (in combat it stays as it was, and is faded out if the map closes) and is never anchored to our frames.
--
-- Resizing (windowed, not fullscreen): a grip on the game's map frame's bottom-right corner sizes the frame itself,
-- the way ForeverMove moves Blizzard windows: plain widget calls (SetSize), no Lua fields written into the game's
-- frames. The game's quest log is anchored top and bottom to that frame, so it grows taller with it and keeps its
-- width (330); our map fills the rest. The game sets the frame's size again when the log opens or closes and when
-- it leaves fullscreen, so Tick puts ours back (JAGMapDB.dockSize: the map area's width, and the height).
-- Moving, the same way: dragging our window's title or border (or the game's title bar, through a handle of ours
-- over it, clear of its buttons) moves the game's map frame with SetPoint. The game puts its panels back where it
-- wants them (UpdateUIPanelPositions, on every panel shown or hidden), so a hook on that, and Tick, put ours back
-- (JAGMapDB.dockPos: the frame's top-left). Fullscreen is the game's own place and size.
-- Right-click the grip for the game's own size and place (also /jagmap reset). Out of combat only if the frame is
-- protected.
--
-- /jagmap dock turns this off: the game's map is then left alone, and our map opens in its own window (/jagmap).
local _, ns = ...
local D = {}
ns.Dock = D

local hooked, docked = false, false
local proxy
local last = {}                 -- what the proxy last showed: shown, open, x, y, w, h
local diag = { hooked = false }
local grip, sizing              -- the resize grip; while dragging: { x, y, w, h } at the start
local MIN_W, MIN_H = 480, 360   -- the map area, at least
local moving                    -- while dragging the window: { x, y, left, top } at the start
local handle                    -- our drag handle over the game's title bar

local function Map() return WorldMapFrame end
local function MapArea(map) return map.ScrollContainer or (map.GetCanvasContainer and map:GetCanvasContainer()) end

local function Hovered(_, questID)
    if docked then ns.Quests.SetHovered(type(questID) == "number" and questID or nil) end
end

local function Focused(_, questID)
    if docked and type(questID) == "number" and not ns.IsSecret(questID) then ns.Quests.Focus(questID) end
end

---------------------------------------------------------------------------------------------------------------
-- Resizing

local function LogWidth(map)
    return map.QuestLog and map.QuestLog:IsShown() and (tonumber(map.questLogWidth) or 333) or 0
end

local function CanSize(map)
    if map.IsMaximized and map:IsMaximized() then return false end
    return not (InCombatLockdown() and map:IsProtected())
end

-- The frame size we want: our saved map area plus the log, or nil for the game's own.
local function Wanted(map)
    local s = ns.db.dockSize
    if type(s) ~= "table" or not s.w then return nil end
    return s.w + LogWidth(map), s.h
end

local function Apply(map)
    if not CanSize(map) then return end
    local w, h = Wanted(map)
    if w then
        local cw, ch = map:GetSize()
        if math.abs(cw - w) > 0.5 or math.abs(ch - h) > 0.5 then map:SetSize(w, h) end
    end
    local p = ns.db.dockPos
    if type(p) == "table" and p.x then
        local l, t = map:GetLeft(), map:GetTop()
        if not l or math.abs(l - p.x) > 0.5 or math.abs(t - p.y) > 0.5 then
            map:ClearAllPoints()
            map:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", p.x, p.y)
        end
    end
end

-- The game's own size for the frame (Blizzard_WorldMap: minimizedWidth/Height, plus the log when it shows).
local function GameSize(map)
    local w, h = tonumber(map.minimizedWidth) or 702, tonumber(map.minimizedHeight) or 534
    return w + LogWidth(map), h
end

-- Back to the game's own size and place: the size set now; the place at the game's next panel layout (any panel
-- shown or hidden, the map's next opening). Calling its layout from here would run its panel code as ours.
function D.Reset()
    ns.db.dockSize, ns.db.dockPos, moving, sizing = nil, nil, nil, nil
    local map = Map()
    if map and CanSize(map) then map:SetSize(GameSize(map)) end
end
local ResetSize = D.Reset

-- Dragging the window: the frame's top-left follows the cursor, kept on screen.
function D.StartMove()
    local map = Map()
    if not docked or not map or not CanSize(map) or not map:GetLeft() then return end
    local x, y = GetCursorPosition()
    moving = { x = x, y = y, left = map:GetLeft(), top = map:GetTop(), s = map:GetEffectiveScale() }
end

function D.StopMove() moving = nil end

local function Move(map)
    if not moving then return end
    if not IsMouseButtonDown("LeftButton") or not CanSize(map) then moving = nil return end
    local x, y = GetCursorPosition()
    local k = UIParent:GetEffectiveScale() / moving.s
    local sw, sh = (UIParent:GetWidth() or 4000) * k, (UIParent:GetHeight() or 4000) * k
    local w, h = map:GetSize()
    local left = math.max(0, math.min(sw - w, moving.left + (x - moving.x) / moving.s))
    local top = math.max(h, math.min(sh, moving.top + (y - moving.y) / moving.s))
    ns.db.dockPos = { x = math.floor(left + 0.5), y = math.floor(top + 0.5) }
end

-- Our frames over the game's map are children of its frame while docked, as its quest log is: in the game's
-- strata for its map (a game rule), raised and lowered with it, so bags and other windows opened over the map lie
-- over ours too. Their scale stays UIParent's (SetIgnoreParentScale), so nothing changes size. `above`: levels
-- over the map frame's (its pins sit near 2000-2800: MapCanvas_PinFrameLevelsManager starts them at 2000).
D.ABOVE_PINS = 2900                 -- our map: over the game's map and its pins
D.ABOVE_OURS = 2960                 -- the title handle, the grip and the quest log button: over our map too
function D.Adopt(f, map, above)
    if f:GetParent() ~= map then
        f:SetParent(map)
        if f.SetIgnoreParentScale then f:SetIgnoreParentScale(true) end
    end
    local s = UIParent:GetEffectiveScale()
    if math.abs(f:GetScale() - s) > 1e-4 then f:SetScale(s) end
    local strata = map:GetFrameStrata()
    if f:GetFrameStrata() ~= strata then f:SetFrameStrata(strata) end
    local level = math.min(9000, map:GetFrameLevel() + above)
    if f:GetFrameLevel() ~= level then f:SetFrameLevel(level) end
end

-- ... and back on UIParent, undocked.
function D.Release(f, strata)
    if f:GetParent() ~= UIParent then f:SetParent(UIParent) end
    if f.SetIgnoreParentScale then f:SetIgnoreParentScale(false) end
    f:SetScale(1)
    f:SetFrameStrata(strata)
end

local function MakeHandle(map)
    local h = CreateFrame("Frame", nil, UIParent)
    h:SetPoint("TOPLEFT", map, "TOPLEFT", 60, 0)
    h:SetPoint("BOTTOMRIGHT", map, "TOPRIGHT", -60, -22)      -- clear of the portrait and the max/close buttons
    h:EnableMouse(true)
    h:SetScript("OnMouseDown", function(_, button) if button == "LeftButton" then D.StartMove() end end)
    h:SetScript("OnMouseUp", function() D.StopMove() end)
    h:Hide()
    handle = h
end

local function MakeGrip()
    local g = CreateFrame("Button", "JAGMapDockGrip", UIParent)
    g:SetSize(16, 16)
    g:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    g:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    g:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    g:RegisterForClicks("RightButtonUp")
    g:Hide()
    g:SetScript("OnMouseDown", function(self, button)
        local map = Map()
        if button ~= "LeftButton" or not map or not CanSize(map) then return end
        local x, y = GetCursorPosition()
        local w, h = map:GetSize()
        sizing = { x = x, y = y, w = w - LogWidth(map), h = h, s = map:GetEffectiveScale() }
        moving = nil
    end)
    g:SetScript("OnMouseUp", function() sizing = nil end)
    g:SetScript("OnClick", function(_, button) if button == "RightButton" then ResetSize() end end)
    g:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Drag to resize the map")
        GameTooltip:AddLine("Drag the title to move it", 0.8, 0.8, 0.8)
        GameTooltip:AddLine("Right-click: the game's own size and place", 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end)
    g:SetScript("OnLeave", function(self) if GameTooltip:GetOwner() == self then GameTooltip:Hide() end end)
    grip = g
end

-- While dragging the grip: the map area follows the cursor (top-left stays put), within the screen.
local function Drag(map)
    if not sizing then return end
    if not IsMouseButtonDown("LeftButton") or not CanSize(map) then sizing = nil return end
    local x, y = GetCursorPosition()
    local s = sizing.s
    local maxW = (UIParent:GetRight() or 4000) / (map:GetEffectiveScale() / UIParent:GetEffectiveScale())
        - (map:GetLeft() or 0) - LogWidth(map)
    local maxH = (map:GetTop() or 4000) - 4
    local w = math.max(MIN_W, math.min(maxW, sizing.w + (x - sizing.x) / s))
    local h = math.max(MIN_H, math.min(maxH, sizing.h + (sizing.y - y) / s))
    ns.db.dockSize = { w = math.floor(w + 0.5), h = math.floor(h + 0.5) }
end

-- Keep the grip on the frame's corner, shown while docked and windowed; it isn't protected, so no combat rules.
local function PlaceGrip(map, want)
    if not grip then return end
    local show = want and not (map.IsMaximized and map:IsMaximized())
    if not show then
        if grip:IsShown() then grip:Hide() end
        sizing = nil
        return
    end
    D.Adopt(grip, map, D.ABOVE_OURS)
    local s = map:GetEffectiveScale() / UIParent:GetEffectiveScale()
    local r, b = map:GetRight(), map:GetBottom()
    if not r then return end
    local gx, gy = r * s + 4, b * s - 4
    if gx ~= grip.gx or gy ~= grip.gy then                -- (only when the frame moved: no layout every frame)
        grip.gx, grip.gy = gx, gy
        grip:ClearAllPoints()
        grip:SetPoint("BOTTOMRIGHT", UIParent, "BOTTOMLEFT", gx, gy)
    end
    if not grip:IsShown() then grip:Show() end
end

---------------------------------------------------------------------------------------------------------------
-- The quest log toggle

local function MakeProxy()
    local ok, b = pcall(CreateFrame, "Button", "JAGMapQuestLogToggle", UIParent, "SecureActionButtonTemplate")
    if not ok or not b then diag.proxyError = tostring(b) return end
    b:RegisterForClicks("LeftButtonUp")
    -- SecureActionButton_OnClick acts on the press, not the release, while the ActionButtonUseKeyDown CVar is on
    -- (the default) unless told otherwise: registered for the release only, it never acted at all.
    b:SetAttribute("useOnKeyDown", false)
    b:SetAttribute("type", "click")
    b:Hide()
    local corner = b:CreateTexture(nil, "BACKGROUND")
    corner:SetAtlas("MapCornerShadow-Right", true)
    corner:SetPoint("BOTTOMRIGHT", 2, -1)
    b.art = b:CreateTexture(nil, "ARTWORK")
    b.art:SetAllPoints()
    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetTexture("Interface\\Buttons\\UI-Common-MouseHilight")
    hl:SetBlendMode("ADD")
    hl:SetAllPoints()
    b:HookScript("OnMouseDown", function(self) self.art:SetAtlas(last.open and "QuestCollapse-Hide-Down" or "QuestCollapse-Show-Down") end)
    b:HookScript("OnMouseUp", function(self) self.art:SetAtlas(last.open and "QuestCollapse-Hide-Up" or "QuestCollapse-Show-Up") end)
    proxy = b
end

-- Keep the proxy over the game's toggle, showing its state. Cheap when nothing changed; runs every frame while
-- docked (View's OnUpdate) and when the map shows or hides.
function D.Tick()
    local map = Map()
    if map and docked then
        Drag(map)
        Move(map)
        Apply(map)
    end
    if map then PlaceGrip(map, docked) end
    if map and docked then ns.View.Layer(map) end
    if handle then
        local show = docked and not (map.IsMaximized and map:IsMaximized())
        if show then D.Adopt(handle, map, D.ABOVE_OURS) end
        if show ~= handle:IsShown() then handle:SetShown(show) end
        if not show then moving = nil end
    end
    if not proxy then return end
    local toggle = map and map.SidePanelToggle
    local want = docked and toggle ~= nil and toggle:IsVisible()
    local open = map and map.QuestLog and map.QuestLog:IsShown() or false
    if open ~= last.open then
        last.open = open
        proxy.art:SetAtlas(open and "QuestCollapse-Hide-Up" or "QuestCollapse-Show-Up")
    end
    local alpha = (want or not InCombatLockdown()) and 1 or 0
    if alpha ~= last.alpha then last.alpha = alpha proxy:SetAlpha(alpha) end
    if InCombatLockdown() then return end       -- protected: no moving, showing or hiding now (faded out above)
    if map and want then D.Adopt(proxy, map, D.ABOVE_OURS) end   -- (protected: out of combat only, as here)
    if not want then
        if last.shown then proxy:Hide() last.shown = false end
        return
    end
    local s = toggle:GetEffectiveScale() / UIParent:GetEffectiveScale()
    local x, y, w, h = toggle:GetLeft(), toggle:GetBottom(), toggle:GetWidth(), toggle:GetHeight()
    if not x then return end
    x, y, w, h = x * s, y * s, w * s, h * s
    if x ~= last.x or y ~= last.y or w ~= last.w or h ~= last.h then
        last.x, last.y, last.w, last.h = x, y, w, h
        proxy:ClearAllPoints()
        proxy:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", x, y)
        proxy:SetSize(w, h)
    end
    local target = open and toggle.CloseButton or toggle.OpenButton
    if proxy:GetAttribute("clickbutton") ~= target then proxy:SetAttribute("clickbutton", target) end
    if not last.shown then proxy:Show() last.shown = true end
end

---------------------------------------------------------------------------------------------------------------

local FitBackground             -- (the quest log's background, below)

function D.Dock()
    local map = Map()
    if not map or ns.db.dock == false then return end
    docked = true
    ns.View.Dock(map, MapArea(map))
    D.Tick()
    local w = ns.View.Frame and ns.View.Frame()
    if w then
        diag.layer = { strata = map:GetFrameStrata(), mapLevel = map:GetFrameLevel(), ourStrata = w:GetFrameStrata(),
            ourLevel = w:GetFrameLevel() }
    end
    pcall(FitBackground)
end

function D.Undock()
    if not docked then return end
    docked = false
    ns.Quests.SetHovered(nil)
    ns.View.Undock()
    D.Tick()
    pcall(FitBackground)
end

function D.IsDocked() return docked end

---------------------------------------------------------------------------------------------------------------
-- The quest log's background: its picture (QuestLog-main-background) is a fixed height pinned to the log's top, and
-- the game leaves it at that height when the log is taller (QuestLogScrollFrameMixin:ResizeBackground), so the
-- panel behind shows below it. Docked, the map frame is often taller than the game's own size, so after the game
-- sizes it (a hook on ResizeBackground), the picture is stretched to the log's height; undocked, it's put back.

-- Size the picture as the game does (QuestLogScrollFrameMixin:ResizeBackground), but docked and taller than the
-- picture, stretched to the log's height. Its own height is the atlas's (C_Texture.GetAtlasInfo), never read back
-- from the texture, so stretching can't feed on itself.
function FitBackground()
    local log = QuestScrollFrame
    local bg = type(log) == "table" and log.Background
    if type(bg) ~= "table" or not bg.SetHeight or not bg.GetAtlas then return end
    local atlas = bg:GetAtlas()
    local info = atlas and not ns.IsSecret(atlas) and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlas)
    local own = info and info.height
    local h = log:GetHeight()
    if not own or own <= 0 or not h or ns.IsSecret(h) or h <= 0 then return end
    if docked and h > own then
        bg:SetHeight(h)
        bg:SetTexCoord(0, 1, 0, 1)
    elseif h > own then
        bg:SetHeight(own)
        bg:SetTexCoord(0, 1, 0, 1)
    else
        bg:SetHeight(h)
        bg:SetTexCoord(0, 1, 0, h / own)
    end
end

local function HookBackground()
    local log = QuestScrollFrame
    if type(log) ~= "table" or type(log.ResizeBackground) ~= "function" then diag.noLogBackground = true return end
    hooksecurefunc(log, "ResizeBackground", function()
        local ok, err = pcall(FitBackground)
        if not ok then diag.logBackground = tostring(err) end
    end)
end

local function Hook()
    local map = Map()
    if hooked or not map then return end
    hooked = true
    diag.hooked = true
    map:HookScript("OnShow", function() if ns.db.dock ~= false then D.Dock() end end)
    map:HookScript("OnHide", function() D.Undock() end)
    for name, fn in pairs({ SetHighlightedQuestID = Hovered, ClearHighlightedQuestID = Hovered, SetFocusedQuestID = Focused }) do
        if type(map[name]) == "function" then hooksecurefunc(map, name, fn) else diag["no " .. name] = true end
    end
    MakeProxy()
    MakeGrip()
    MakeHandle(map)
    HookBackground()
    if type(UpdateUIPanelPositions) == "function" then
        hooksecurefunc("UpdateUIPanelPositions", function()     -- the game re-placed its panels: ours back
            local m = Map()
            if docked and m then Apply(m) end
        end)
    end
    if map:IsShown() and ns.db.dock ~= false then D.Dock() end
end

function D.Start()
    ns.db.diag.dock = diag
    if WorldMapFrame then
        Hook()
    else
        ns.On("ADDON_LOADED", function(_, name) if name == "Blizzard_WorldMap" then Hook() end end)
    end
    ns.On("PLAYER_REGEN_ENABLED", D.Tick)
end

-- /jagmap dock: on or off. Off while docked: our window leaves the game's map.
function D.Set(on)
    ns.db.dock = on and true or false
    if not on then
        D.Undock()
        local map = Map()
        if map and ns.db.dockSize and CanSize(map) then map:SetSize(GameSize(map)) end
        -- (its place: the game's again at its next panel layout, as nothing of ours puts it back now)
    elseif Map() and Map():IsShown() then
        D.Dock()
    end
end
