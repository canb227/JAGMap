-- Mid-zoom art: each zone's own map, as the game's world map shows it (base art plus the explored overlays),
-- placed by the world rectangle its map covers. A zone map also paints its neighbours, so each zone's art is
-- masked to the zone's own shape (Media/Zones/<area>, see tools/mapdata/zones.py) and neighbours meet at a soft
-- seam.
--
-- Cities (Data/Zones.lua: inset = true, parent = their zone) are drawn over their zone's map: their mask, cut from
-- the city map's art (tools/mapdata/cities.py), covers the city map's whole rect, and their textures go in the
-- ARTWORK layer, above every zone's BORDER layer art (and covers) in the same frame. A city goes above the minimap
-- detail (the locked frame) unless both it and its zone are unlocked, so it's never under its zone.
--
-- Two frames: unlocked zones sit below the minimap layer, so close-up detail fades in over them; locked zones
-- sit above it, so their art keeps covering their land wherever a shared minimap tile carries detail. So does
-- the "cover" of an unlocked zone's unexplored areas (its base art cut to each unexplored overlay's shape), so
-- the detail stays hidden there too, as the game's map leaves them unexplored. Zones are
-- built when the zone art is visible and they come within a box around the view, and let go a few seconds after
-- zooming out past the fade.
local addonName, ns = ...
local L = {}
ns.ZoneLayer = L

local MASK_PATH = "Interface\\AddOns\\" .. addonName .. "\\Media\\Zones\\"
-- Zone art fades in from the "zones" stage (Map/Stages.lua).
local MARGIN, SLACK = 0.5, 0.25
local RELEASE_AFTER = 30         -- seconds zoomed out past the zone maps before their textures are let go
                                -- (zooming back in within that is instant, nothing to load again)

local below, above              -- frames
local built = {}                -- zone def -> { frame, mask, textures = {} }
local pools = {}                -- frame -> { textures = {}, masks = {} }
local box, hiddenSince
L.stats = { builds = 0, textures = 0, retries = 0 }
local RETRY_AFTER = 2                   -- seconds: a zone whose art the game didn't give yet is asked again
local retryAt = {}                      -- zone -> when to try building it again
local pinned = {}                       -- zone -> true: around the player, kept built (Map/Preload.lua)

function L.Init(canvas)
    ns.db.diag.zoneArt = L.stats
    below = CreateFrame("Frame", nil, canvas)
    below:SetAllPoints(canvas)
    below:SetFrameLevel(canvas:GetFrameLevel() + 4)
    above = CreateFrame("Frame", nil, canvas)
    above:SetAllPoints(canvas)
    above:SetFrameLevel(canvas:GetFrameLevel() + 7)
    for _, f in ipairs({ below, above }) do
        f:SetAlpha(0)
        pools[f] = { textures = {}, masks = {} }
    end
    L.below, L.above = below, above
    ns.Zones.OnChange(L.OnUnlocksChanged)
    ns.Explore.OnChange(L.OnExplorationChanged)
end

local function ArtRect(z) return ns.Projection.ZoneRect(z) end

-- Whether a zone's art goes below the minimap detail: unlocked, and for a city its zone too, and only with city
-- minimaps on (ns.db.cityDetail, off by default: the city's own map stays over the detail).
local function Below(z)
    if not ns.Zones.IsUnlocked(z) then return false end
    if z.inset and not ns.db.cityDetail then return false end
    local p = z.inset and z.parent and ns.Zones.ByArea(z.parent)
    return not p or ns.Zones.IsUnlocked(p)
end

local function Texture(frame, layer, sublevel)
    local pool = pools[frame].textures
    local tex = table.remove(pool) or frame:CreateTexture()
    tex:SetDrawLayer(layer, sublevel)
    if tex.SetSnapToPixelGrid then
        tex:SetSnapToPixelGrid(false)
        tex:SetTexelSnappingBias(0)
    end
    tex:Show()
    return tex
end

-- Place a texture over the fraction (u0, v0)-(u1, v1) of the art rect (edge to edge with its neighbours).
local function Place(tex, frame, x0, y0, sx, sy, u0, v0, u1, v1)
    ns.Projection.Fit(tex, frame, x0 + u0 * sx, y0 + v0 * sy, x0 + u1 * sx, y0 + v1 * sy)
end

local function Release(z)
    local b = built[z]
    if not b then return end
    local pool = pools[b.frame]
    for _, tex in ipairs(b.textures) do
        tex:RemoveMaskTexture(b.mask)
        tex:Hide()
        tex:SetTexture(nil)
        tex:ClearAllPoints()
        pool.textures[#pool.textures + 1] = tex
    end
    b.mask:Hide()
    pool.masks[#pool.masks + 1] = b.mask
    L.stats.textures = L.stats.textures - #b.textures
    local cpool = pools[above]
    for _, piece in ipairs(b.cover or {}) do
        piece.tex:RemoveMaskTexture(piece.mask)
        piece.tex:RemoveMaskTexture(b.coverMask)
        piece.tex:Hide()
        piece.tex:SetTexture(nil)
        piece.tex:ClearAllPoints()
        cpool.textures[#cpool.textures + 1] = piece.tex
    end
    for _, m in ipairs(b.coverMasks or {}) do
        m:Hide()
        cpool.masks[#cpool.masks + 1] = m
    end
    L.stats.textures = L.stats.textures - #(b.cover or {})
    built[z] = nil
end

-- keepPinned: leave the zones around the player built (zoomed out a while: the rest go).
function L.ReleaseAll(keepPinned)
    for z in pairs(built) do
        if not (keepPinned and pinned[z]) then Release(z) end
    end
    box = nil
end

-- The zones around the player (list), kept built whatever the view does, so opening the map (which comes back to
-- the player) never has new textures to wait for.
function L.SetPinned(list)
    wipe(pinned)
    for _, z in ipairs(list or {}) do pinned[z] = true end
end

-- A zone map's overlays in the game's own shape (Data/Overlays.lua): every one ("reveal all"), or the ones this
-- character has explored (Map/Explore.lua).
local function Overlays(uiMap, exploredOnly)
    local list = {}
    for _, o in ipairs(ns.OverlayData and ns.OverlayData[uiMap] or {}) do
        if not exploredOnly or ns.Explore.IsExplored(uiMap, o[5][1]) then
            list[#list + 1] = { textureWidth = o[1], textureHeight = o[2], offsetX = o[3], offsetY = o[4], fileDataIDs = o[5] }
        end
    end
    return list
end

-- Each tile of an overlay as Blizzard's MapExplorationPin lays it out: cut into tiles of the art layer's tile
-- size, the last row and column in smaller power-of-two files. Calls fn(fid, px, py, pw, ph, tr, tb): the tile's
-- art-pixel rect and its texcoord crop.
function L.EachOverlayTile(o, layer, fn)
    local TW, TH = layer.tileWidth, layer.tileHeight
    local wide, tall = math.ceil(o.textureWidth / TW), math.ceil(o.textureHeight / TH)
    for j = 1, tall do
        local ph, fh = TH, TH
        if j == tall then
            ph = o.textureHeight % TH
            if ph == 0 then ph = TH end
            fh = 16
            while fh < ph do fh = fh * 2 end
        end
        for k = 1, wide do
            local pw, fw = TW, TW
            if k == wide then
                pw = o.textureWidth % TW
                if pw == 0 then pw = TW end
                fw = 16
                while fw < pw do fw = fw * 2 end
            end
            local fid = o.fileDataIDs[(j - 1) * wide + k]
            if fid then fn(fid, o.offsetX + TW * (k - 1), o.offsetY + TH * (j - 1), pw, ph, pw / fw, ph / fh) end
        end
    end
end

-- The explored overlays (or all of them when the map is revealed), over the zone's base art.
local function AddOverlays(b, frame, z, x0, y0, sx, sy)
    local overlays
    if ns.db.detail == "all" then
        overlays = Overlays(z.uiMap)
    elseif ns.OverlayData and ns.OverlayData[z.uiMap] then
        overlays = Overlays(z.uiMap, true)
    elseif C_MapExplorationInfo and C_MapExplorationInfo.GetExploredMapTextures then
        overlays = C_MapExplorationInfo.GetExploredMapTextures(z.uiMap)   -- a map we have no data for
    end
    local layers = C_Map.GetMapArtLayers(z.uiMap)
    local layer = layers and layers[1]
    if type(overlays) ~= "table" or not layer then return end
    local LW, LH = layer.layerWidth, layer.layerHeight
    for _, o in ipairs(overlays) do
        if not o.isShownByMouseOver then
            L.EachOverlayTile(o, layer, function(fid, px, py, pw, ph, tr, tb)
                local tex = Texture(frame, z.inset and "ARTWORK" or "BORDER", o.isDrawOnTopLayer and 2 or 1)
                tex:SetTexture(fid, "CLAMP", "CLAMP", "TRILINEAR")
                tex:SetTexCoord(0, tr, 0, tb)
                Place(tex, frame, x0, y0, sx, sy, px / LW, py / LH, (px + pw) / LW, (py + ph) / LH)
                tex:AddMaskTexture(b.mask)
                b.textures[#b.textures + 1] = tex
            end)
        end
    end
end

-- The cover over an unlocked zone's unexplored areas: for each overlay the game hasn't revealed, the zone's base
-- art again, in the frame above the minimap detail, masked by that overlay's own art (its alpha is the area's
-- shape; overlapping overlays add up) and by the zone's land mask.
local function AddCover(b, z, tiles, x0, y0, sx, sy)
    local list = ns.OverlayData and ns.OverlayData[z.uiMap]
    local layers = C_Map.GetMapArtLayers(z.uiMap)
    local layer = layers and layers[1]
    if not list or not layer then return end
    local explored = ns.Explore.Set(z.uiMap)
    local pool = pools[above]
    local LW, LH = layer.layerWidth, layer.layerHeight
    b.cover, b.coverMasks = {}, {}
    for _, o in ipairs(list) do
        if not explored[o[5][1]] then
            local shape = { textureWidth = o[1], textureHeight = o[2], offsetX = o[3], offsetY = o[4], fileDataIDs = o[5] }
            L.EachOverlayTile(shape, layer, function(fid, px, py, pw, ph, tr, tb)
                if not b.coverMask then
                    local zm = table.remove(pool.masks) or above:CreateMaskTexture()
                    zm:SetTexture(MASK_PATH .. z.area, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
                    zm:ClearAllPoints()
                    zm:SetAllPoints(b.mask)
                    zm:Show()
                    b.coverMask = zm
                    b.coverMasks[#b.coverMasks + 1] = zm
                end
                -- the overlay tile's whole file (padding included) as a mask over its spot
                local m = table.remove(pool.masks) or above:CreateMaskTexture()
                m:SetTexture(fid, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
                m:ClearAllPoints()
                m:SetPoint("TOPLEFT", above, "TOPLEFT", x0 + px / LW * sx, -(y0 + py / LH * sy))
                m:SetSize(pw / tr / LW * sx, ph / tb / LH * sy)
                m:Show()
                b.coverMasks[#b.coverMasks + 1] = m
                -- the base art under the tile's used part
                local u0, v0, u1, v1 = px / LW, py / LH, (px + pw) / LW, (py + ph) / LH
                for _, t in ipairs(tiles) do
                    local iu0, iv0 = math.max(u0, t.u0), math.max(v0, t.v0)
                    local iu1, iv1 = math.min(u1, t.u1), math.min(v1, t.v1)
                    if iu1 > iu0 and iv1 > iv0 then
                        local tex = Texture(above, "BORDER", 0)
                        tex:SetTexture(t.fid, "CLAMP", "CLAMP", "TRILINEAR")
                        local du, dv = t.u1 - t.u0, t.v1 - t.v0
                        tex:SetTexCoord((iu0 - t.u0) / du * t.tr, (iu1 - t.u0) / du * t.tr,
                            (iv0 - t.v0) / dv * t.tb, (iv1 - t.v0) / dv * t.tb)
                        Place(tex, above, x0, y0, sx, sy, iu0, iv0, iu1, iv1)
                        tex:AddMaskTexture(m)
                        tex:AddMaskTexture(b.coverMask)
                        b.cover[#b.cover + 1] = { tex = tex, mask = m }
                    end
                end
            end)
        end
    end
    L.stats.textures = L.stats.textures + #b.cover
end

local function Build(z)
    local P = ns.Projection
    local c = P.byInstance[z.instance]
    local tiles = P.ArtTiles(z.uiMap)
    local x0, y0, x1, y1 = ArtRect(z)
    if not c or not x0 then
        built[z] = false                                -- nowhere to draw it; don't ask again this session
        return
    end
    if not tiles then
        -- the game gave no art for the map (yet: it can, early on): ask again shortly rather than leave the zone
        -- to the blurry continent map for the session
        retryAt[z] = GetTime() + RETRY_AFTER
        L.stats.retries = L.stats.retries + 1
        L.stats.lastRetry = z.name
        return
    end
    retryAt[z] = nil
    local frame = Below(z) and below or above
    local pool = pools[frame]
    local mask = table.remove(pool.masks) or frame:CreateMaskTexture()
    mask:SetTexture(MASK_PATH .. z.area, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    mask:ClearAllPoints()
    if z.inset then                                     -- a city: over its map's art
        mask:SetPoint("TOPLEFT", frame, "TOPLEFT", x0, -y0)
        mask:SetSize(x1 - x0, y1 - y0)
    else
        local m = z.mask                                -- chunk rect i0, j0, w, h
        mask:SetPoint("TOPLEFT", frame, "TOPLEFT", c.gx0 + m[1] / 16 * c.tileW, -(c.gy0 + m[2] / 16 * c.tileH))
        mask:SetSize(m[3] / 16 * c.tileW, m[4] / 16 * c.tileH)
    end
    mask:Show()
    local layer = z.inset and "ARTWORK" or "BORDER"
    local b = { frame = frame, mask = mask, textures = {}, x0 = x0, y0 = y0, x1 = x1, y1 = y1,
        revealed = ns.db.detail == "all" }
    local sx, sy = x1 - x0, y1 - y0
    for _, t in ipairs(tiles) do
        local tex = Texture(frame, layer, 0)
        tex:SetTexture(t.fid, "CLAMP", "CLAMP", "TRILINEAR")
        tex:SetTexCoord(0, t.tr, 0, t.tb)
        Place(tex, frame, x0, y0, sx, sy, t.u0, t.v0, t.u1, t.v1)
        tex:AddMaskTexture(mask)
        b.textures[#b.textures + 1] = tex
    end
    AddOverlays(b, frame, z, x0, y0, sx, sy)
    if frame == below and not b.revealed then AddCover(b, z, tiles, x0, y0, sx, sy) end
    built[z] = b
    L.stats.builds = L.stats.builds + 1
    L.stats.textures = L.stats.textures + #b.textures
end

-- Whether the view still fits the keep box: inside it, and not much smaller than the view it was made for (zoomed
-- back in, a box made zoomed out kept every zone of the wide view built, the closer view always "inside" it: the
-- game then let textures go and the map popped in on every opening).
local function Inside(view)
    local m = math.max(view.x1 - view.x0, view.y1 - view.y0)
    return box and m * 2 >= box.m and view.x0 >= box.x0 + box.inner and view.y0 >= box.y0 + box.inner
        and view.x1 <= box.x1 - box.inner and view.y1 <= box.y1 - box.inner
end

local function NewBox(view)
    local m = math.max(view.x1 - view.x0, view.y1 - view.y0)
    box = { x0 = view.x0 - m * MARGIN, y0 = view.y0 - m * MARGIN, x1 = view.x1 + m * MARGIN,
        y1 = view.y1 + m * MARGIN, inner = m * (MARGIN - SLACK), m = m }
    for _, c in ipairs(ns.Projection.continents) do
        for _, z in ipairs(ns.Zones.Zones(c.instance)) do
            local b = built[z]
            local x0, y0, x1, y1
            if b then x0, y0, x1, y1 = b.x0, b.y0, b.x1, b.y1 elseif b == nil then x0, y0, x1, y1 = ArtRect(z) end
            if x0 then
                local near = x1 >= box.x0 and x0 <= box.x1 and y1 >= box.y0 and y0 <= box.y1
                if near and b == nil and (retryAt[z] or 0) <= GetTime() then Build(z)
                elseif not near and b and not pinned[z] then Release(z) end
            end
        end
    end
end

-- Build the zones a view of rect would (as NewBox does), without letting any go: the map's opening view, worked
-- out while it's closed (View.Warm).
function L.Ensure(rect)
    local m = math.max(rect.x1 - rect.x0, rect.y1 - rect.y0)
    local x0, y0, x1, y1 = rect.x0 - m * MARGIN, rect.y0 - m * MARGIN, rect.x1 + m * MARGIN, rect.y1 + m * MARGIN
    for _, c in ipairs(ns.Projection.continents) do
        for _, z in ipairs(ns.Zones.Zones(c.instance)) do
            if built[z] == nil and (retryAt[z] or 0) <= GetTime() then
                local a0, b0, a1, b1 = ArtRect(z)
                if a0 and a1 >= x0 and a0 <= x1 and b1 >= y0 and b0 <= y1 then Build(z) end
            end
        end
    end
end

-- view: { x0, y0, x1, y1, zoom, level, w, h }, called when the view moved or zoomed.
-- Opening with zone textures in view not loaded yet (the game had let them go), the zone maps wait hidden until they
-- are and then fade in (GATE_FADE), as the game's own map holds a detail layer at alpha 0 until its tiles load:
-- a fade rather than a pop. gate: 1 normally.
local GATE_FADE = 0.15
local gate, stageAlpha = 1, 0

local function ApplyAlpha()
    below:SetAlpha(stageAlpha * gate)
    above:SetAlpha(stageAlpha * gate)
end

function L.Gate()
    gate = 0
    ApplyAlpha()
end

-- Every frame (View): while gated, open the gate once what's in view has loaded.
function L.Tick(dt, view)
    if gate >= 1 then return end
    if gate == 0 and L.Pending(view) > 0 then return end
    gate = math.min(1, gate + dt / GATE_FADE)
    if gate == 0 then gate = 0.001 end
    ApplyAlpha()
end

function L.Update(view)
    local alpha = ns.Stages.Alpha("zones", view.level)
    stageAlpha = alpha
    ApplyAlpha()
    if alpha <= 0 then
        box = nil
        if next(built) then
            hiddenSince = hiddenSince or GetTime()
            if GetTime() - hiddenSince > RELEASE_AFTER then L.ReleaseAll(true) hiddenSince = nil end
            return true                                 -- keep being called until released
        end
        return false
    end
    hiddenSince = nil
    local due = false
    for _, t in pairs(retryAt) do if t <= GetTime() then due = true break end end
    if due or not Inside(view) then NewBox(view) end
    return next(retryAt) ~= nil                         -- (keep being called while a zone waits to be retried)
end

-- City minimaps on or off: the cities move over or under the minimap detail.
function L.SetCityDetail(on)
    ns.db.cityDetail = on and true or false
    if ns.Interiors and ns.Interiors.Refresh then ns.Interiors.Refresh() end     -- (Undercity's, Ironforge's)
    L.OnUnlocksChanged()
    if ns.View then ns.View.Refresh() end
end

-- A zone was unlocked (or "reveal all" changed): rebuild the zones that changed frame or overlays.
function L.OnUnlocksChanged()
    local revealed = ns.db.detail == "all"
    for z, b in pairs(built) do
        if b and ((b.frame == below) ~= Below(z) or b.revealed ~= revealed) then Release(z) end
    end
    box = nil
end

-- More of some zone maps was explored (maps: uiMap -> true): rebuild those zones so their overlays are current.
function L.OnExplorationChanged(maps)
    for z, b in pairs(built) do
        if b and (not maps or maps[z.uiMap]) then Release(z) end
    end
    box = nil
end

function L.Counts()
    local zones, locked = 0, 0
    for z, b in pairs(built) do
        if b then
            zones = zones + 1
            if not ns.Zones.IsUnlocked(z) then locked = locked + 1 end
        end
    end
    return zones, locked, L.stats.textures
end

function L.IsBuilt(z) return built[z] and true or false end
-- Whether zone z is built under the minimap detail (tests).
function L.IsBelow(z) return built[z] and built[z].frame == below or false end

-- What the built zones in rect draw, at the zoom: { file, width, height in pixels } for their art, explored areas,
-- covers and masks (Map/Preload.lua holds them drawn at that size).
function L.FilesIn(rect, zoom)
    local out = {}
    local function Add(region, file, mask)
        local w, h = region:GetSize()
        out[#out + 1] = { file, (w or 1) * zoom, (h or 1) * zoom, nil, mask }
    end
    for z, b in pairs(built) do
        if b and b.x1 > rect.x0 and b.x0 < rect.x1 and b.y1 > rect.y0 and b.y0 < rect.y1 then
            Add(b.mask, MASK_PATH .. z.area, true)
            for _, m in ipairs(b.coverMasks or {}) do Add(m, m:GetTexture(), true) end
            for _, tex in ipairs(b.textures) do Add(tex, tex:GetTexture()) end
            for _, piece in ipairs(b.cover or {}) do Add(piece.tex, piece.tex:GetTexture()) end
        end
    end
    return out
end

-- Diagnostics: the built zones' masks (in rect) the game hasn't loaded yet, and all of them. A zone's art draws
-- nothing where its mask isn't loaded, even when the art itself is.
function L.MasksPending(rect)
    local n, all = 0, 0
    for _, b in pairs(built) do
        if b and b.mask and (not rect or (b.x1 > rect.x0 and b.x0 < rect.x1 and b.y1 > rect.y0 and b.y0 < rect.y1)) then
            all = all + 1
            if b.mask.IsObjectLoaded and not b.mask:IsObjectLoaded() then n = n + 1 end
        end
    end
    return n, all
end

-- Textures of the built zones (in rect, if given: the game only loads what's drawn) the game hasn't loaded yet (they
-- draw nothing until it has), and all of them.
function L.Pending(rect)
    local n, all = 0, 0
    for _, b in pairs(built) do
        if b and (not rect or (b.x1 > rect.x0 and b.x0 < rect.x1 and b.y1 > rect.y0 and b.y0 < rect.y1)) then
            for _, tex in ipairs(b.textures) do
                all = all + 1
                if tex.IsObjectLoaded and not tex:IsObjectLoaded() then n = n + 1 end
            end
        end
    end
    return n, all
end
