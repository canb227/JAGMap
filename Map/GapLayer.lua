-- Land no zone's map covers (Gilneas, south of Silithus, the mountains between zones), filled with zone-map-style
-- detail so the zone maps run into crisp terrain instead of the blurrier, more saturated continent map. Real
-- zone-map art (ns.GapSources: mountain hatching, or bare parchment where the ground is flat) is laid in 2 x 2-tile
-- cells (ns.GapData, tools/mapdata/gaps.py), each with its own source and flips so nothing repeats, reaching a
-- little past its cell with soft edges (Media/GapCell) so neighbours cross-fade, all masked to the gap's shape
-- (Media/Gap<instance>). Sits just under the zone maps and fades in with them (the "zones" stage).
local addonName, ns = ...
local G = {}
ns.GapLayer = G

local MEDIA = "Interface\\AddOns\\" .. addonName .. "\\Media\\"
local CELL = 2                  -- minimap tiles per cell, each way (as gaps.py)
local OVERLAP = 0.3             -- each cell's art reaches this far (of a cell) past its edges (as gaps.py)
local ALPHA = 1                 -- the fill over the continent map, fully in (the sea fills under its coasts)

local frame
local built = false
local placed = {}                   -- { file, x0, y0, x1, y1 }: every cell's art and the masks (G.FilesIn)
G.count = 0

function G.Init(canvas)
    frame = CreateFrame("Frame", nil, canvas)
    frame:SetAllPoints(canvas)
    frame:SetFrameLevel(canvas:GetFrameLevel() + 3)
    frame:SetAlpha(0)
    G.frame = frame
end

local function Build()
    built = true
    local P = ns.Projection
    for inst, cells in pairs(ns.GapData or {}) do
        local c = P.byInstance[inst]
        if c then
            local gap = frame:CreateMaskTexture()
            gap:SetTexture(MEDIA .. "Gap" .. inst, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
            gap:SetPoint("TOPLEFT", frame, "TOPLEFT", c.gx0, -c.gy0)            -- over the 64 x 64 tile grid
            gap:SetSize(64 * c.tileW, 64 * c.tileH)
            placed[#placed + 1] = { MEDIA .. "Gap" .. inst, c.gx0, c.gy0, c.gx0 + 64 * c.tileW, c.gy0 + 64 * c.tileH, mask = true }
            local w, h = CELL * c.tileW, CELL * c.tileH
            local ow, oh = OVERLAP * w, OVERLAP * h
            for key, v in pairs(cells) do
                local src = ns.GapSources[math.floor(v / 4)]
                if src then
                    local col, row = math.floor(key / 64), key % 64
                    local x, y = P.TileOrigin(c, col, row)
                    local tex = frame:CreateTexture(nil, "ARTWORK")
                    tex:SetTexture(src[1], "CLAMP", "CLAMP", "TRILINEAR")
                    local u0, v0, u1, v1 = src[2], src[3], src[4], src[5]
                    if v % 2 == 1 then u0, u1 = u1, u0 end                       -- flipped across
                    if math.floor(v / 2) % 2 == 1 then v0, v1 = v1, v0 end      -- flipped down
                    tex:SetTexCoord(u0, u1, v0, v1)
                    tex:SetPoint("TOPLEFT", frame, "TOPLEFT", x - ow, -(y - oh))
                    tex:SetSize(w + 2 * ow, h + 2 * oh)
                    placed[#placed + 1] = { src[1], x - ow, y - oh, x + w + ow, y + h + oh }
                    local soft = frame:CreateMaskTexture()
                    soft:SetTexture(MEDIA .. "GapCell", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
                    soft:SetAllPoints(tex)
                    tex:AddMaskTexture(soft)
                    tex:AddMaskTexture(gap)
                    G.count = G.count + 1
                end
            end
        end
    end
end

-- level: the view's zoom level (View.Level). The fill comes in with the zone maps.
-- Built ahead of the zone maps coming in (View.Warm: the hold needs its files).
function G.Ensure()
    if not built then Build() end
    if ns.SeaLayer then ns.SeaLayer.Apply() end
end

function G.Update(level)
    local a = ns.Stages.Alpha("zones", level)
    frame:SetAlpha(a * ALPHA)
    if a > 0 and not built then Build() end
    if a > 0 and ns.SeaLayer then ns.SeaLayer.Apply() end
end

-- What's drawn in rect, at the zoom: { file, width, height in pixels } (the cells' soft-edge mask, one file, too).
function G.FilesIn(rect, zoom)
    local out = {}
    for _, p in ipairs(placed) do
        if p[4] > rect.x0 and p[2] < rect.x1 and p[5] > rect.y0 and p[3] < rect.y1 then
            out[#out + 1] = { p[1], (p[4] - p[2]) * zoom, (p[5] - p[3]) * zoom, nil, p.mask }
        end
    end
    if #out > 0 then out[#out + 1] = { MEDIA .. "GapCell", out[1][2], out[1][3], nil, true } end
    return out
end
