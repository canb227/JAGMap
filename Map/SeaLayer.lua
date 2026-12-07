-- A crisp sea near the coasts, under the zone maps, where otherwise the blurrier
-- continent map's sea and shore hatching show (most of all past the edge of a zone map's art). Laid out like the
-- gap fill (Map/GapLayer.lua) and drawn in its frame, so it fades in with the zone maps: the sea under the gap fill
-- (BORDER), the hatching and shoreline over it (ARTWORK 6, 7: water only, so they sharpen its soft coast):
--   * open sea cut from zone maps (ns.SeaSources), in 2 x 2-tile cells (ns.SeaData), each flipped its own way,
--     reaching past its cell with soft edges (Media/GapCell) so neighbours cross-fade, masked to the sea near
--     land (Media/Sea<instance>, fading out to the continent map's open sea);
--   * our own drawn hatching (Media/HatchLines, horizontal strokes) tiled across at zone-map scale, masked by its
--     strength along the coasts (Media/Hatch<instance>);
--   * a pale shoreline just off the land's edge (Media/Shore<instance>).
-- Data from tools/mapdata/sea.py.
local addonName, ns = ...
local S = {}
ns.SeaLayer = S

local MEDIA = "Interface\\AddOns\\" .. addonName .. "\\Media\\"
local CELL = 2                  -- minimap tiles per cell, each way (as sea.py)
local OVERLAP = 0.3             -- each cell's art reaches this far (of a cell) past its edges (as GapCell.tga)
local HATCH_PX = 256            -- HatchLines.tga's size
local HATCH_YARDS_PX = 4.5      -- yards one hatching pixel covers: about a zone map's pixel
local SHORE_COLOR = { 0.70, 0.78, 0.78, 0.9 }   -- the zone maps' pale coast line

local built = false
local textures = {}
local placed = {}                   -- { file, x0, y0, x1, y1 } (S.FilesIn)
S.count = 0

local function Build()
    built = true
    local P = ns.Projection
    local frame = ns.GapLayer.frame
    for inst, cells in pairs(ns.SeaData or {}) do
        local c = P.byInstance[inst]
        if c then
            local gx, gy, gw, gh = c.gx0, c.gy0, 64 * c.tileW, 64 * c.tileH
            local sea = frame:CreateMaskTexture()
            sea:SetTexture(MEDIA .. "Sea" .. inst, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
            sea:SetPoint("TOPLEFT", frame, "TOPLEFT", gx, -gy)
            sea:SetSize(gw, gh)
            placed[#placed + 1] = { MEDIA .. "Sea" .. inst, gx, gy, gx + gw, gy + gh, mask = true }
            local w, h = CELL * c.tileW, CELL * c.tileH
            local ow, oh = OVERLAP * w, OVERLAP * h
            for key, v in pairs(cells) do
                local src = ns.SeaSources[math.floor(v / 4)]
                if src then
                    local col, row = math.floor(key / 64), key % 64
                    local x, y = P.TileOrigin(c, col, row)
                    local tex = frame:CreateTexture(nil, "BORDER", nil, 0)
                    tex:SetTexture(src[1], "CLAMP", "CLAMP", "TRILINEAR")
                    local u0, v0, u1, v1 = src[2], src[3], src[4], src[5]
                    if v % 2 == 1 then u0, u1 = u1, u0 end
                    if math.floor(v / 2) % 2 == 1 then v0, v1 = v1, v0 end
                    tex:SetTexCoord(u0, u1, v0, v1)
                    tex:SetPoint("TOPLEFT", frame, "TOPLEFT", x - ow, -(y - oh))
                    tex:SetSize(w + 2 * ow, h + 2 * oh)
                    placed[#placed + 1] = { src[1], x - ow, y - oh, x + w + ow, y + h + oh }
                    local soft = frame:CreateMaskTexture()
                    soft:SetTexture(MEDIA .. "GapCell", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
                    soft:SetAllPoints(tex)
                    tex:AddMaskTexture(soft)
                    tex:AddMaskTexture(sea)
                    textures[#textures + 1] = tex
                    S.count = S.count + 1
                end
            end
            -- the hatching: one repeating texture over the whole tile grid, masked to the coasts
            local hatch = frame:CreateMaskTexture()
            hatch:SetTexture(MEDIA .. "Hatch" .. inst, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
            hatch:SetPoint("TOPLEFT", frame, "TOPLEFT", gx, -gy)
            hatch:SetSize(gw, gh)
            local lines = frame:CreateTexture(nil, "ARTWORK", nil, 6)
            lines:SetTexture(MEDIA .. "HatchLines", "REPEAT", "REPEAT", "TRILINEAR")
            local n = 64 * P.TILE_YARDS / (HATCH_PX * HATCH_YARDS_PX)
            lines:SetTexCoord(0, n, 0, n)
            lines:SetPoint("TOPLEFT", frame, "TOPLEFT", gx, -gy)
            lines:SetSize(gw, gh)
            lines:AddMaskTexture(hatch)
            textures[#textures + 1] = lines
            placed[#placed + 1] = { MEDIA .. "Hatch" .. inst, gx, gy, gx + gw, gy + gh, mask = true }
            -- the shoreline: a pale band just off the land's edge
            local shoreMask = frame:CreateMaskTexture()
            shoreMask:SetTexture(MEDIA .. "Shore" .. inst, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
            shoreMask:SetPoint("TOPLEFT", frame, "TOPLEFT", gx, -gy)
            shoreMask:SetSize(gw, gh)
            local shore = frame:CreateTexture(nil, "ARTWORK", nil, 7)
            shore:SetColorTexture(SHORE_COLOR[1], SHORE_COLOR[2], SHORE_COLOR[3], SHORE_COLOR[4])
            shore:SetPoint("TOPLEFT", frame, "TOPLEFT", gx, -gy)
            shore:SetSize(gw, gh)
            shore:AddMaskTexture(shoreMask)
            textures[#textures + 1] = shore
            placed[#placed + 1] = { MEDIA .. "Shore" .. inst, gx, gy, gx + gw, gy + gh, mask = true }
            placed[#placed + 1] = { MEDIA .. "HatchLines", gx, gy, gx + gw, gy + gh, wrap = "REPEAT" }
        end
    end
end

-- Called with the gap fill's (View.Warm, GapLayer.Update): built the first time it's wanted.
function S.Apply()
    if not built and ns.GapLayer.frame then Build() end
end

function S.FilesIn(rect, zoom)
    local out = {}
    for _, p in ipairs(placed) do
        if p[4] > rect.x0 and p[2] < rect.x1 and p[5] > rect.y0 and p[3] < rect.y1 then
            out[#out + 1] = { p[1], (p[4] - p[2]) * zoom, (p[5] - p[3]) * zoom, p.wrap, p.mask }
        end
    end
    local cw = ns.Projection.byInstance and next(ns.Projection.byInstance) and select(2, next(ns.Projection.byInstance))
    if #out > 0 and cw then             -- the cells' soft edge (GapCell), at a cell's size
        out[#out + 1] = { MEDIA .. "GapCell", CELL * (1 + 2 * OVERLAP) * cw.tileW * zoom,
            CELL * (1 + 2 * OVERLAP) * cw.tileH * zoom, nil, true }
    end
    return out
end
