-- Far-zoom art: Azeroth's map underneath, each continent's (finer) map on top of it, set by file ID from the
-- client's own map art. Azeroth's map gives the open sea, the Maelstrom and the islands; the continent maps are
-- always in over it, at every zoom. Each continent map is masked to its
-- land and coast (Media/Continent<instance>, from the terrain), so the open sea is always Azeroth's map: the
-- continent maps are much bigger than their land and their seas overlap in the middle.
local addonName, ns = ...
local A = {}
ns.ArtLayer = A

local MASK = "Interface\\AddOns\\" .. addonName .. "\\Media\\Continent"

-- Every tile and mask placed, with its canvas rect (A.FilesIn: what Map/Preload.lua keeps drawn).
local placed = {}                   -- { file, x0, y0, x1, y1 }

local function Place(frame, tiles, x0, y0, sx, sy, layer, sublevel, mask)
    for _, t in ipairs(tiles) do
        placed[#placed + 1] = { t.fid, x0 + t.u0 * sx, y0 + t.v0 * sy, x0 + t.u1 * sx, y0 + t.v1 * sy }
        local tex = frame:CreateTexture(nil, layer, nil, sublevel)
        tex:SetTexture(t.fid, "CLAMP", "CLAMP", "TRILINEAR")
        tex:SetTexCoord(0, t.tr, 0, t.tb)
        if tex.SetSnapToPixelGrid then
            tex:SetSnapToPixelGrid(false)
            tex:SetTexelSnappingBias(0)
        end
        ns.Projection.Fit(tex, frame, x0 + t.u0 * sx, y0 + t.v0 * sy, x0 + t.u1 * sx, y0 + t.v1 * sy)
        if mask then tex:AddMaskTexture(mask) end
    end
end

function A.Init(canvas)
    local P = ns.Projection
    local frame = CreateFrame("Frame", nil, canvas)
    frame:SetAllPoints(canvas)
    frame:SetFrameLevel(canvas:GetFrameLevel() + 1)
    A.frame = frame
    local continents = CreateFrame("Frame", nil, frame)
    continents:SetAllPoints(canvas)
    continents:SetFrameLevel(frame:GetFrameLevel())
    A.continents = continents
    local diag = { }
    ns.db.diag.art = diag

    if P.layout == "azeroth" then
        local tiles = P.ArtTiles(P.WORLD_MAP)
        Place(frame, tiles, 0, 0, P.CANVAS_W, P.CANVAS_H, "BACKGROUND", 0)
        diag.world = #tiles
    end
    for _, c in ipairs(P.continents) do
        local tiles = P.ArtTiles(c.uiMap)
        if tiles then
            local mask = continents:CreateMaskTexture()
            mask:SetTexture(MASK .. c.instance, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
            mask:SetPoint("TOPLEFT", continents, "TOPLEFT", c.gx0, -c.gy0)      -- covers the 64 x 64 tile grid
            mask:SetSize(64 * c.tileW, 64 * c.tileH)
            placed[#placed + 1] = { MASK .. c.instance, c.gx0, c.gy0, c.gx0 + 64 * c.tileW, c.gy0 + 64 * c.tileH, mask = true }
            Place(continents, tiles, c.x0, c.y0, c.sx, c.sy, "BORDER", 0, mask)
            diag[c.name] = #tiles
        else
            diag[c.name] = 0
        end
    end
end

-- What's drawn in rect, at the zoom: { file, width, height in pixels, nil, is a mask } (Preload.Hold).
function A.FilesIn(rect, zoom)
    local out = {}
    for _, p in ipairs(placed) do
        if p[4] > rect.x0 and p[2] < rect.x1 and p[5] > rect.y0 and p[3] < rect.y1 then
            out[#out + 1] = { p[1], (p[4] - p[2]) * zoom, (p[5] - p[3]) * zoom, nil, p.mask }
        end
    end
    return out
end
