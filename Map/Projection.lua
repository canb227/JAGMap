-- One canvas for the whole world. Canvas units: the Azeroth map (uiMap 947) stretched to CANVAS_W wide, y down.
-- Each continent sits where Azeroth's map shows it (C_Map.GetMapRectOnMap), and inside it world positions map
-- linearly from the continent's own world bounds (C_Map.GetWorldPosFromMapPos). World coordinates are the
-- client's: x runs north, y runs west, per instance map (0 Eastern Kingdoms, 1 Kalimdor).
local _, ns = ...
local P = {}
ns.Projection = P

P.WORLD_MAP = 947
P.TILE_YARDS = 1600 / 3     -- one terrain/minimap tile
P.CANVAS_W = 8192           -- about 6 yards per unit on the Eastern Kingdoms; keeps frame scales near 0.1-8
P.continents = {
    { uiMap = 1414, instance = 1, name = "Kalimdor" },
    { uiMap = 1415, instance = 0, name = "Eastern Kingdoms" },
}

local function XY(v)
    if v == nil then return nil end
    local x, y = v:GetXY()
    if ns.IsSecret(x) or ns.IsSecret(y) then return nil end
    return x, y
end

-- The highest-resolution art layer of a map and its tiles, as fractions of the map: { fid, u0, v0, u1, v1, tr, tb }
-- (tr/tb crop the last column/row, whose files are padded to a full tile).
function P.ArtTiles(uiMap)
    local layers = C_Map.GetMapArtLayers(uiMap)
    if not layers or #layers == 0 then return nil end
    local best, index
    for i, l in ipairs(layers) do
        if not best or l.layerWidth > best.layerWidth then best, index = l, i end
    end
    local fids = C_Map.GetMapArtLayerTextures(uiMap, index)
    if not fids or #fids == 0 then return nil end
    local LW, LH, TW, TH = best.layerWidth, best.layerHeight, best.tileWidth, best.tileHeight
    local cols, rows = math.ceil(LW / TW), math.ceil(LH / TH)
    local tiles = {}
    for r = 0, rows - 1 do
        for c = 0, cols - 1 do
            local fid = fids[r * cols + c + 1]
            if fid then
                local pw, ph = math.min(TW, LW - c * TW), math.min(TH, LH - r * TH)
                tiles[#tiles + 1] = {
                    fid = fid,
                    u0 = c * TW / LW, v0 = r * TH / LH, u1 = (c * TW + pw) / LW, v1 = (r * TH + ph) / LH,
                    tr = pw / TW, tb = ph / TH,
                }
            end
        end
    end
    return tiles, best
end

-- Fills P.CANVAS_H and each continent's world bounds and canvas rect. Returns true, or false and a reason.
function P.Build()
    local diag = { built = date and date("%Y-%m-%d %H:%M") or "?" }
    ns.db.diag.projection = diag

    for _, c in ipairs(P.continents) do
        local inst, tl = C_Map.GetWorldPosFromMapPos(c.uiMap, CreateVector2D(0, 0))
        local _, mid = C_Map.GetWorldPosFromMapPos(c.uiMap, CreateVector2D(0.5, 0.5))
        local top, left = XY(tl)
        local midX, midY = XY(mid)
        if not top or not midX then return false, "no world bounds for " .. c.name end
        c.top, c.left = top, left
        c.height, c.width = (top - midX) * 2, (left - midY) * 2
        diag[c.name] = { instance = inst, top = top, left = left, width = c.width, height = c.height }
        if inst ~= c.instance then
            diag[c.name].note = "expected instance " .. c.instance
            c.instance = inst
        end
    end

    -- Lay the continents out like Azeroth's map when the client has it, else side by side at one yard scale.
    local _, worldLayer = P.ArtTiles(P.WORLD_MAP)
    local rects = {}
    if worldLayer then
        for _, c in ipairs(P.continents) do
            local l, r, t, b = C_Map.GetMapRectOnMap(c.uiMap, P.WORLD_MAP)
            if not l or not r or r <= l or not b or b <= t then rects = nil break end
            rects[c] = { l, t, r, b }
        end
    else
        rects = nil
    end

    local W = P.CANVAS_W
    if rects then
        P.layout = "azeroth"
        P.CANVAS_H = W * worldLayer.layerHeight / worldLayer.layerWidth
        diag.worldArt = { w = worldLayer.layerWidth, h = worldLayer.layerHeight }
        for c, rect in pairs(rects) do
            c.x0, c.y0 = rect[1] * W, rect[2] * P.CANVAS_H
            c.sx, c.sy = (rect[3] - rect[1]) * W, (rect[4] - rect[2]) * P.CANVAS_H
            diag[c.name].rect = rect
        end
    else
        P.layout = "side-by-side"
        local total, tallest = 0, 0
        for _, c in ipairs(P.continents) do
            total = total + c.width
            tallest = math.max(tallest, c.height)
        end
        local k = W / (total * 1.1)
        P.CANVAS_H = tallest * k * 1.1
        local x = W * 0.03
        for _, c in ipairs(P.continents) do
            c.x0, c.sx, c.sy = x, c.width * k, c.height * k
            c.y0 = (P.CANVAS_H - c.sy) / 2
            x = x + c.sx + W * 0.04
        end
    end
    diag.layout = P.layout

    P.byInstance = {}
    for _, c in ipairs(P.continents) do
        P.byInstance[c.instance] = c
        -- Canvas size of one minimap tile, and the tile grid range inside the continent's map.
        c.tileW = P.TILE_YARDS / c.width * c.sx
        c.tileH = P.TILE_YARDS / c.height * c.sy
        -- Canvas position of the tile grid's corner (col 0, row 0): grid point (gx, gy) in tiles is at
        -- gx0 + gx * tileW, gy0 + gy * tileH.
        c.gx0 = c.x0 + (c.left - 32 * P.TILE_YARDS) / c.width * c.sx
        c.gy0 = c.y0 + (c.top - 32 * P.TILE_YARDS) / c.height * c.sy
        c.colMin = math.max(0, math.floor(32 - c.left / P.TILE_YARDS))
        c.colMax = math.min(63, math.ceil(32 - (c.left - c.width) / P.TILE_YARDS) - 1)
        c.rowMin = math.max(0, math.floor(32 - c.top / P.TILE_YARDS))
        c.rowMax = math.min(63, math.ceil(32 - (c.top - c.height) / P.TILE_YARDS) - 1)
        diag[c.name].tiles = { c.colMin, c.colMax, c.rowMin, c.rowMax, tileW = c.tileW, tileH = c.tileH }
    end
    P.ready = true
    return true
end

function P.WorldToCanvas(c, wx, wy)
    return c.x0 + (c.left - wy) / c.width * c.sx, c.y0 + (c.top - wx) / c.height * c.sy
end

-- Returns world x, y and the continent-map fractions u, v.
function P.CanvasToWorld(c, x, y)
    local u, v = (x - c.x0) / c.sx, (y - c.y0) / c.sy
    return c.top - v * c.height, c.left - u * c.width, u, v
end

-- Canvas top-left of minimap tile (col, row).
function P.TileOrigin(c, col, row)
    return c.gx0 + col * c.tileW, c.gy0 + row * c.tileH
end

-- Put a texture exactly over the canvas rect (x0, y0)-(x1, y1) of frame, by both corners. Tiles that share an edge
-- pass the same number for it, so they meet on the same line: no gap and no overlap (an overlap shifts the art a
-- pixel at the seam, and while a layer fades it is drawn twice there, a dark line: a frame's alpha applies to
-- each texture on its own).
function P.Fit(tex, frame, x0, y0, x1, y1)
    tex:ClearAllPoints()
    tex:SetPoint("TOPLEFT", frame, "TOPLEFT", x0, -y0)
    tex:SetPoint("BOTTOMRIGHT", frame, "TOPLEFT", x1, -y1)
end

-- A unit's instance map ID and world x (north), y (west), or nil when unknown or hidden (instances, units
-- the game won't place). Works for the player and party/raid members. Needs no layout, so zone discovery works
-- before the map is ever opened.
function P.UnitWorld(unit)
    local mapID = C_Map.GetBestMapForUnit(unit)
    if not mapID or ns.IsSecret(mapID) then return nil end
    local pos = C_Map.GetPlayerMapPosition(mapID, unit)
    if not pos then return nil end
    local inst, world = C_Map.GetWorldPosFromMapPos(mapID, pos)
    if not world or ns.IsSecret(inst) then return nil end
    local wx, wy = world:GetXY()
    if ns.IsSecret(wx) or ns.IsSecret(wy) then return nil end
    return inst, wx, wy
end

function P.PlayerWorld() return P.UnitWorld("player") end

-- Canvas rect (left, top, right, bottom) of a zone's map, from Data/Zones.lua's world rect.
function P.ZoneRect(z)
    local c = P.byInstance and P.byInstance[z.instance]
    if not c then return nil end
    local a = z.art                                     -- world minX, minY, maxX, maxY (x north, y west)
    local x0, y0 = P.WorldToCanvas(c, a[3], a[4])
    local x1, y1 = P.WorldToCanvas(c, a[1], a[2])
    return x0, y0, x1, y1
end

-- A point on a zone's map (fractions, as the game's map APIs give them) to canvas.
function P.ZoneToCanvas(z, u, v)
    local x0, y0, x1, y1 = P.ZoneRect(z)
    if not x0 then return nil end
    return x0 + u * (x1 - x0), y0 + v * (y1 - y0)
end

-- The continent whose map contains the canvas point, or nil.
function P.ContinentAt(x, y)
    for _, c in ipairs(P.continents) do
        if x >= c.x0 and x <= c.x0 + c.sx and y >= c.y0 and y <= c.y0 + c.sy then return c end
    end
end

-- The smallest tile size on screen per unit of zoom (zoom * this = pixels per tile).
function P.TileUnits()
    local m
    for _, c in ipairs(P.continents) do
        m = m and math.min(m, c.tileW, c.tileH) or math.min(c.tileW, c.tileH)
    end
    return m
end
