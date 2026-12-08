-- What the cursor is over: the zone under it lights up softly and the area under it more strongly, with the
-- zone's name across the top of the map and the area's name under it.
--
-- The zone highlight is JAGMap's own mask of the zone's land (Media/Areas/<area>, from the terrain's area IDs,
-- see tools/mapdata/zones.py) filled with a warm additive colour. The area highlight follows the game's own map:
-- areas are its explored-area overlays, picked by their hit rects (Data/Overlays.lua) and lit by drawing the
-- overlay's own art additively; only overlays you've explored count, unless the map is revealed. (AREA_SOURCE
-- "terrain" lights every named area and subzone through its land mask instead, finer than the game's map.)
-- Each highlight cross-fades between the old and new area, so moving across a border doesn't flicker.
--
-- Highlights belong to the map layer they light, so they fade in and out with it and never tint the close-up
-- detail: on the continent maps the zone alone, with the game's own highlight texture for it, exactly as the
-- game's continent map draws it (C_Map.GetMapHighlightInfoAtPosition, a child of ArtLayer.continents); on the
-- zone maps the zone and its area, just over a discovered zone's art and under the
-- minimap detail (a child of ZoneLayer.below), or just over an undiscovered zone's art (ZoneLayer.above). The
-- area's name only shows once the zone maps are mostly in.
-- All highlights fade out as the minimap detail fades in (the "detail" stage), so none are drawn at minimap zoom,
-- not even over an undiscovered zone's art; the continent maps' one also fades out as the zone maps fade in (the
-- "zones" stage), so it never shows through half-faded zone art.
--
-- Canvas frame levels (over the canvas's own): 1 world and continent art, 2 continent highlight, 3 gap fill
-- (GapLayer), 4 discovered zones' art, 5 their highlight, 6 minimap detail, 7 undiscovered zones' art, 8 their
-- highlight, 9 quest areas. Pins (markers, group) sit in their own frame over the canvas.
local addonName, ns = ...
local H = {}
ns.Hover = H

local TITLE_SCALE, SUBTITLE_SCALE = 0.72, 0.85   -- the zone title and area line over the map

local MASK_PATH = "Interface\\AddOns\\" .. addonName .. "\\Media\\Areas\\"
local ZONE_COLOUR = { 1, 0.82, 0.5, 0.16 }
local AREA_COLOUR = { 1, 0.9, 0.62, 0.3 }
local FADE_RATE = 12            -- per second
local AREA_SOURCE = "overlays"  -- "overlays" (as the game's map) or "terrain" (JAGMap's per-area land masks)
local OVERLAY_ALPHA = 0.5       -- strength of an overlay's art drawn additively as its highlight
-- Both highlights are scaled by a strength the Tune panel sets (JAGMapDB.hoverZone / hoverArea, 1 = the colours
-- above); the zone's also scales the continent maps' highlight.
H.DEFAULT_ZONE, H.DEFAULT_AREA = 0.5, 0.35

local frame, title, subtitle   -- frame: the set being lit (Light/LightOverlay draw into it)
local sets = {}                 -- below, above: { frame, zone = layer, area = layer }; layer: { slots, current }
local active                    -- the set lit last
local titleText, subtitleText

local function NewSlot(colour)
    local mask = frame:CreateMaskTexture()
    local tex = frame:CreateTexture(nil, "ARTWORK")
    tex:SetColorTexture(colour[1], colour[2], colour[3], colour[4])
    tex:SetBlendMode("ADD")
    tex:SetAllPoints(mask)
    tex:AddMaskTexture(mask)
    tex:SetAlpha(0)
    tex:Hide()
    return { tex = tex, mask = mask, alpha = 0, want = 0 }
end

-- A slot for the game's own highlight texture: drawn additively, as the game's MapHighlightPin does.
local function NewGameSlot()
    local tex = frame:CreateTexture(nil, "ARTWORK")
    tex:SetBlendMode("ADD")
    tex:SetAlpha(0)
    tex:Hide()
    return { tex = tex, alpha = 0, want = 0 }
end

-- An overlay slot: a frame of overlay art tiles, faded as a whole.
local function NewOverlaySlot()
    local f = CreateFrame("Frame", nil, frame)
    f:SetAllPoints(frame)
    f:SetAlpha(0)
    f:Hide()
    return { tex = f, tiles = {}, alpha = 0, want = 0 }
end

local function NewSet(parent, canvas, gameHighlight)
    frame = CreateFrame("Frame", nil, parent)
    frame:SetAllPoints(canvas)
    frame:SetFrameLevel(parent:GetFrameLevel() + 1)
    local set = { frame = frame }
    if gameHighlight then
        set.zone = { slots = { NewGameSlot(), NewGameSlot() }, kind = "zone" }
        set.area = { slots = {}, kind = "area" }
    else
        set.zone = { slots = { NewSlot(ZONE_COLOUR), NewSlot(ZONE_COLOUR) }, kind = "zone" }
    end
    if gameHighlight then
        -- the zone only
    elseif AREA_SOURCE == "terrain" then
        set.area = { slots = { NewSlot(AREA_COLOUR), NewSlot(AREA_COLOUR) }, kind = "area" }
    else
        set.area = { slots = { NewOverlaySlot(), NewOverlaySlot() }, kind = "area" }
    end
    return set
end

function H.Init(canvas, overlay)
    sets.continent = NewSet(ns.ArtLayer.continents, canvas, true)
    sets.below = NewSet(ns.ZoneLayer.below, canvas)
    sets.above = NewSet(ns.ZoneLayer.above, canvas)
    active = sets.below
    frame = active.frame
    H.sets = sets

    local font = _G.WorldMapTextFont and "WorldMapTextFont" or "GameFontNormalHuge"
    title = overlay:CreateFontString(nil, "OVERLAY", font)
    title:SetPoint("TOP", overlay, "TOP", 0, -12)
    title:SetTextColor(1, 1, 1)
    title:SetShadowColor(0, 0, 0, 1)
    title:SetShadowOffset(1, -1)
    -- the game's fonts, a little smaller: full size they crowded the top of the map
    if title.SetTextScale then title:SetTextScale(TITLE_SCALE) end
    subtitle = overlay:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    if subtitle.SetTextScale then subtitle:SetTextScale(SUBTITLE_SCALE) end
    subtitle:SetPoint("TOP", title, "BOTTOM", 0, -4)
    subtitle:SetTextColor(1, 0.92, 0.75)
    subtitle:SetShadowColor(0, 0, 0, 1)
    subtitle:SetShadowOffset(1, -1)
end

local function SetTitles(zoneName, areaName)
    if zoneName ~= titleText then
        titleText = zoneName
        title:SetText(zoneName or "")
    end
    if areaName ~= subtitleText then
        subtitleText = areaName
        subtitle:SetText(areaName or "")
    end
end

local function ZoneName(z)
    local info = C_Map.GetMapInfo(z.uiMap)
    local name = info and info.name
    if name == nil or ns.IsSecret(name) then return z.name end     -- (a level range is added to it)
    return name
end

local function AreaName(area)
    if not (area and C_Map.GetAreaInfo) then return nil end
    local name = C_Map.GetAreaInfo(area)
    if type(name) == "string" and name ~= "" then return name end
end

-- Light `area` (on continent c) on a layer, or nothing when area is nil.
local function Light(layer, c, area)
    local cur = layer.current
    if cur and cur.key == area then return end
    if cur then cur.want = 0 end
    layer.current = nil
    local rect = area and c and ns.ZoneData[c.instance].highlights and ns.ZoneData[c.instance].highlights[area]
    if not rect then return end
    -- the slot that isn't fading the old area out (or the fainter one)
    local a, b = layer.slots[1], layer.slots[2]
    local slot = (a ~= cur and (b == cur or a.alpha <= b.alpha)) and a or b
    slot.key = area
    slot.mask:SetTexture(MASK_PATH .. area, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    slot.mask:ClearAllPoints()
    slot.mask:SetPoint("TOPLEFT", frame, "TOPLEFT", c.gx0 + rect[1] / 16 * c.tileW, -(c.gy0 + rect[2] / 16 * c.tileH))
    slot.mask:SetSize(rect[3] / 16 * c.tileW, rect[4] / 16 * c.tileH)
    slot.tex:Show()
    slot.want = 1
    layer.current = slot
end

---------------------------------------------------------------------------------------------------------------
-- The game map's areas: explored-area overlays.

local artLayer = {}             -- uiMap -> its art layer (sizes the overlay data is in)

local function ArtLayer(uiMap)
    local l = artLayer[uiMap]
    if l == nil then
        local layers = C_Map.GetMapArtLayers(uiMap)
        l = layers and layers[1] or false
        artLayer[uiMap] = l
    end
    return l or nil
end

local function Explored(uiMap) return ns.Explore.Set(uiMap) end

-- The overlay of zone z under canvas point (x, y), as the game's map picks it: the overlays whose hit rect holds
-- the point (explored ones, unless revealed); among several, the one listing the terrain's area there, else the
-- smallest. Returns its index in ns.OverlayData[z.uiMap], or nil.
local function OverlayAt(z, x, y, area)
    local list = ns.OverlayData and ns.OverlayData[z.uiMap]
    local layer = list and ArtLayer(z.uiMap)
    local x0, y0, x1, y1 = ns.Projection.ZoneRect(z)
    if not layer or not x0 then return nil end
    local px = (x - x0) / (x1 - x0) * layer.layerWidth
    local py = (y - y0) / (y1 - y0) * layer.layerHeight
    local revealed = ns.db.detail == "all"
    local explored = not revealed and Explored(z.uiMap)
    local best, bestSize, bestHasArea
    for i, o in ipairs(list) do
        local hit = o[6]
        if hit and py >= hit[1] and py <= hit[2] and px >= hit[3] and px <= hit[4]
            and (revealed or explored[o[5][1]]) then
            local hasArea = false
            for _, a in ipairs(o[7] or {}) do if a == area then hasArea = true end end
            local size = (hit[2] - hit[1]) * (hit[4] - hit[3])
            if not best or (hasArea and not bestHasArea) or (hasArea == bestHasArea and size < bestSize) then
                best, bestSize, bestHasArea = i, size, hasArea
            end
        end
    end
    return best
end

-- Light overlay `index` of zone z on the area layer (nil: nothing).
local function LightOverlay(layer, z, index)
    local key = index and (z.uiMap * 1000 + index)
    local cur = layer.current
    if cur and cur.key == key then return end
    if cur then cur.want = 0 end
    layer.current = nil
    if not key then return end
    local o = ns.OverlayData[z.uiMap][index]
    local art = ArtLayer(z.uiMap)
    local x0, y0, x1, y1 = ns.Projection.ZoneRect(z)
    local a, b = layer.slots[1], layer.slots[2]
    local slot = (a ~= cur and (b == cur or a.alpha <= b.alpha)) and a or b
    for _, t in ipairs(slot.tiles) do t:Hide() end
    local n = 0
    local sx, sy, LW, LH = x1 - x0, y1 - y0, art.layerWidth, art.layerHeight
    local shape = { textureWidth = o[1], textureHeight = o[2], offsetX = o[3], offsetY = o[4], fileDataIDs = o[5] }
    ns.ZoneLayer.EachOverlayTile(shape, art, function(fid, px, py, pw, ph, tr, tb)
        n = n + 1
        local t = slot.tiles[n]
        if not t then
            t = slot.tex:CreateTexture(nil, "ARTWORK")
            t:SetBlendMode("ADD")
            t:SetAlpha(OVERLAY_ALPHA)
            if t.SetSnapToPixelGrid then                -- each tile snapping on its own would shift its seams
                t:SetSnapToPixelGrid(false)
                t:SetTexelSnappingBias(0)
            end
            slot.tiles[n] = t
        end
        t:SetTexture(fid, "CLAMP", "CLAMP", "TRILINEAR")
        t:SetTexCoord(0, tr, 0, tb)
        ns.Projection.Fit(t, frame, x0 + px / LW * sx, y0 + py / LH * sy, x0 + (px + pw) / LW * sx, y0 + (py + ph) / LH * sy)
        t:Show()
    end)
    slot.key, slot.area = key, o[7] and o[7][1]
    slot.tex:Show()
    slot.want = 1
    layer.current = slot
end

-- The game's highlight for the continent map c under canvas point (x, y), placed as its MapHighlightPin places
-- it over the continent's map (nil c: nothing).
local function Num(v) return type(v) == "number" and not ns.IsSecret(v) and v or nil end

local function GameLight(layer, c, x, y)
    local fid, atlas, px, py, tw, th, sx, sy
    if c and C_Map.GetMapHighlightInfoAtPosition then
        fid, atlas, px, py, tw, th, sx, sy = C_Map.GetMapHighlightInfoAtPosition(c.uiMap, (x - c.x0) / c.sx, (y - c.y0) / c.sy)
        fid, px, py, tw, th, sx, sy = Num(fid), Num(px), Num(py), Num(tw), Num(th), Num(sx), Num(sy)
        if ns.IsSecret(atlas) or type(atlas) ~= "string" then atlas = nil end
    end
    local key = atlas or (fid and fid > 0 and fid) or nil
    if key and not (atlas or (px and py and tw and th and tw > 0 and th > 0 and sx and sy)) then key = nil end
    local cur = layer.current
    if cur and cur.key == key then return end
    if cur then cur.want = 0 end
    layer.current = nil
    if not key then return end
    local a, b = layer.slots[1], layer.slots[2]
    local slot = (a ~= cur and (b == cur or a.alpha <= b.alpha)) and a or b
    local t = slot.tex
    t:ClearAllPoints()
    if atlas then
        t:SetAtlas(atlas, true, "TRILINEAR")
        local w, h = t:GetSize()
        t:SetPoint("CENTER", frame, "TOPLEFT", c.x0 + ((sx or 0) + 0.5 * (tw or 0)) * c.sx, -(c.y0 + ((sy or 0) + 0.5 * (th or 0)) * c.sy))
    else
        t:SetTexture(fid, nil, nil, "TRILINEAR")
        t:SetTexCoord(0, px, 0, py)
        t:SetPoint("TOPLEFT", frame, "TOPLEFT", c.x0 + sx * c.sx, -(c.y0 + sy * c.sy))
        t:SetSize(tw * c.sx, th * c.sy)
    end
    slot.key = key
    t:Show()
    slot.want = 1
    layer.current = slot
end

-- Work out what's under the cursor. Called several times a second while the map is open.
function H.Refresh()
    local P = ns.Projection
    local c, z, area, x, y
    if ns.View.IsMouseOver() then
        x, y = ns.View.CursorCanvas()
        c = P.ContinentAt(x, y)
        if c then
            local wx, wy = P.CanvasToWorld(c, x, y)
            z = ns.Zones.ZoneAt(c.instance, wx, wy)
            area = ns.Zones.AreaAt(c.instance, wx, wy)
            -- where the game's own map has no zone (a blank patch of a continent the terrain still gives to a
            -- zone), nothing is lit or named, as on the game's map
            if z and C_Map.GetMapInfoAtPosition then
                local info = C_Map.GetMapInfoAtPosition(c.uiMap, (x - c.x0) / c.sx, (y - c.y0) / c.sy)
                local id = info and info.mapID
                if not id or ns.IsSecret(id) or id == c.uiMap then z, area = nil, nil end
            end
        end
    end
    local want = z and (ns.Zones.IsUnlocked(z) and sets.below or sets.above)
    -- the continent maps light what the game's continent map would
    frame = sets.continent.frame
    GameLight(sets.continent.zone, c, x, y)
    for key, set in pairs(sets) do
        if set ~= want and key ~= "continent" then
            frame = set.frame
            Light(set.zone, nil, nil)
            if AREA_SOURCE == "terrain" then Light(set.area, nil, nil) else LightOverlay(set.area, nil, nil) end
        end
    end
    if not z then
        SetTitles(nil, nil)
        return
    end
    active, frame = want, want.frame
    local layers = active
    Light(layers.zone, c, z.area)
    if AREA_SOURCE == "terrain" then
        local sub = area ~= z.area and area or nil
        Light(layers.area, c, sub)
        SetTitles(ZoneName(z) .. ns.Zones.LevelText(z), sub and AreaName(sub) or nil)
    else
        local index = OverlayAt(z, x, y, area)
        LightOverlay(layers.area, z, index)
        local areas = index and ns.OverlayData[z.uiMap][index][7]
        local zonesIn = ns.Stages.Alpha("zones", ns.View.Level()) >= 0.5
        SetTitles(ZoneName(z) .. ns.Zones.LevelText(z), zonesIn and areas and areas[1] and AreaName(areas[1]) or nil)
    end
end

-- Every frame: ease the highlights in and out.
function H.Strength(kind)
    local v = ns.db[kind == "area" and "hoverArea" or "hoverZone"]
    if type(v) ~= "number" or v < 0 then v = kind == "area" and H.DEFAULT_AREA or H.DEFAULT_ZONE end
    return v
end

local setAlpha, continentAlpha
local applied = {}              -- kind -> strength last applied
function H.Tick(dt)
    local level = ns.View.Level()
    local a = 1 - ns.Stages.Alpha("detail", level)
    -- the continent maps' highlight (the game's bright zone shape) gives way to the zone maps' own as they come
    -- in: through half-faded zone art it washed the whole zone over
    local ca = a * (1 - ns.Stages.Alpha("zones", level))
    if a ~= setAlpha or ca ~= continentAlpha then
        setAlpha, continentAlpha = a, ca
        for key, set in pairs(sets) do set.frame:SetAlpha(key == "continent" and ca or a) end
    end
    local k = 1 - math.exp(-FADE_RATE * dt)
    for _, layer in ipairs({ sets.continent.zone, sets.below.zone, sets.below.area, sets.above.zone, sets.above.area }) do
        local m = H.Strength(layer.kind)
        local changed = applied[layer] ~= m
        applied[layer] = m
        for _, s in ipairs(layer.slots) do
            if changed and s.alpha > 0 then s.tex:SetAlpha(s.alpha * m) end
            if s.alpha ~= s.want then
                s.alpha = math.abs(s.want - s.alpha) < 0.01 and s.want or s.alpha + (s.want - s.alpha) * k
                s.tex:SetAlpha(s.alpha * m)
                if s.alpha == 0 then
                    s.tex:Hide()
                    s.key = nil
                end
            end
        end
    end
end

function H.TitleText() return titleText, subtitleText end
-- What's lit: the zone's area ID, or for the area layer the area ID it's named after.
function H.Lit(which)
    local cur = active[which].current
    return cur and (cur.area or cur.key)
end

function H.Clear()
    for _, layer in ipairs({ sets.continent.zone, sets.below.zone, sets.below.area, sets.above.zone, sets.above.area }) do
        layer.current = nil
        for _, s in ipairs(layer.slots) do
            s.alpha, s.want, s.key = 0, 0, nil
            s.tex:SetAlpha(0)
            s.tex:Hide()
        end
    end
    SetTitles(nil, nil)
end
