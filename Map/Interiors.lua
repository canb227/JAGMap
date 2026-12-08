-- Underground places' own minimap images (Data/Interiors.lua: caves, mines, crypts, Undercity), drawn over the
-- surface minimap detail in the same frame, so they fade in and out with it. Each image block is a texture
-- centred on its world spot, sized in yards and turned to the building's angle (Texture:SetRotation, about its
-- centre). Shown while ns.db.underground is on (the options' Underground checkbox), at a reduced opacity
-- (ns.db.undergroundAlpha, its slider; 0 hides them) and at full opacity while the cursor is over one of their blocks; an exempt place (Undercity,
-- Ironforge) is always at full opacity. Blocks show where the surface detail would: on tiles of discovered zones, or everywhere
-- when the map is revealed. A place's textures are made the first time the detail is in near it, then only shown
-- or hidden.
local _, ns = ...
local I = {}
ns.Interiors = I

local SUBLEVELS = 16            -- draw sublevels to spread a place's floors over, deepest lowest

local built = {}                -- place -> { [texture] = { col, row, x, y, hw, hh, block } } (canvas centre, half size)
local bounds = {}               -- place -> canvas rect, worked out once
local stale = true              -- which blocks to show needs working out again
local hovered                   -- the place under the cursor, at full opacity

local function Bounds(d)
    local b = bounds[d]
    if b ~= nil then return b or nil end
    local c = ns.Projection.byInstance[d.instance]
    if not c then bounds[d] = false return nil end
    local x0, y0, x1, y1
    for _, blk in ipairs(d.blocks) do
        local x, y = ns.Projection.WorldToCanvas(c, blk[2], blk[3])
        local r = math.max(blk[4], blk[5]) / c.width * c.sx
        x0, y0 = math.min(x0 or x, x - r), math.min(y0 or y, y - r)
        x1, y1 = math.max(x1 or x, x + r), math.max(y1 or y, y + r)
    end
    b = { x0 = x0, y0 = y0, x1 = x1, y1 = y1 }
    bounds[d] = b
    return b
end

local function Build(frame, d)
    local P = ns.Projection
    local c = P.byInstance[d.instance]
    local k = c.sx / c.width                            -- canvas units per yard (east-west; north-south matches)
    local textures = {}
    local n = #d.blocks
    for i, blk in ipairs(d.blocks) do
        local tex = frame:CreateTexture(nil, "OVERLAY", nil, math.floor((i - 1) / n * SUBLEVELS) - 8)
        if tex.SetSnapToPixelGrid then
            tex:SetSnapToPixelGrid(false)
            tex:SetTexelSnappingBias(0)
        end
        tex:SetTexture(blk[1], "CLAMP", "CLAMP", "TRILINEAR")
        local x, y = P.WorldToCanvas(c, blk[2], blk[3])
        tex:SetPoint("CENTER", frame, "TOPLEFT", x, -y)
        tex:SetSize(blk[4] * k, blk[5] * k)
        tex:SetRotation(d.angle)
        tex:Hide()
        textures[tex] = { math.floor(32 - blk[3] / P.TILE_YARDS), math.floor(32 - blk[2] / P.TILE_YARDS),
            x, y, blk[4] * k / 2, blk[5] * k / 2, blk }
    end
    built[d] = textures
end

function I.Alpha()
    local a = ns.db and ns.db.undergroundAlpha
    return type(a) == "number" and math.max(0, math.min(1, a)) or 0.5
end

local function PlaceAlpha(d)
    if d.exempt ~= nil or d == hovered then return 1 end
    return I.Alpha()
end

-- A place is drawn while underground places are on (ns.db.underground); an exempt place (a city: Undercity,
-- Ironforge) instead with the city minimaps (ns.db.cityDetail): off, the city's own map shows alone.
function I.Shown(d)
    if d.exempt ~= nil then return ns.db.cityDetail == true end
    return ns.db.underground ~= false
end

local function Show(d)
    local all = ns.db.detail == "all"
    local a = PlaceAlpha(d)
    local on = I.Shown(d)
    for tex, tile in pairs(built[d]) do
        tex:SetShown(on and (all or ns.Zones.TileUnlocked(d.instance, tile[1], tile[2])))
        tex:SetAlpha(a)
    end
end

-- Whether a block's image has art at (u, v), fractions across and down it (its mask, Data/Interiors.lua: rows of hex
-- digits from the top, a digit's 8 bit the leftmost column; no mask: art everywhere).
local function HasArt(blk, u, v)
    local cols, mask = blk[6], blk[7]
    if not mask then return true end
    local perRow = math.ceil(cols / 4)
    local rows = #mask / perRow
    local c = math.min(cols - 1, math.floor(u * cols))
    local r = math.min(rows - 1, math.floor(v * rows))
    local i = r * perRow + math.floor(c / 4) + 1
    local digit = tonumber(mask:sub(i, i), 16) or 0
    return math.floor(digit / 2 ^ (3 - c % 4)) % 2 == 1
end

-- Whether canvas point (x, y) is on the art of one of a place's shown blocks (each turned by the place's angle
-- about its centre).
local function Over(d, x, y)
    local b = Bounds(d)
    if not b or x < b.x0 or x > b.x1 or y < b.y0 or y > b.y1 then return false end
    local cos, sin = math.cos(d.angle or 0), math.sin(d.angle or 0)
    for tex, t in pairs(built[d]) do
        if tex:IsShown() then
            local dx, dy = x - t[3], t[4] - y           -- (y up, as the rotation turns)
            local lx, ly = dx * cos + dy * sin, -dx * sin + dy * cos
            if math.abs(lx) <= t[5] and math.abs(ly) <= t[6]
                and HasArt(t[7], (lx + t[5]) / (2 * t[5]), (t[6] - ly) / (2 * t[6])) then
                return true
            end
        end
    end
    return false
end

-- The cursor's canvas point (nil: off the map, or the detail isn't in): lights the place under it.
function I.Hover(x, y)
    local over
    if x then
        for _, d in ipairs(ns.InteriorData or {}) do
            if built[d] and d.exempt == nil and Over(d, x, y) then over = d break end
        end
    end
    if over == hovered then return end
    local was = hovered
    hovered = over
    if was and built[was] then Show(was) end
    if over then Show(over) end
end

function I.Hovered() return hovered end

-- view: the visible canvas rect; frame: the minimap detail's frame (only called while the detail shows).
function I.Update(view, frame)
    for _, d in ipairs(ns.InteriorData or {}) do
        if built[d] then
            if stale then Show(d) end
        else
            local b = Bounds(d)
            if b and b.x1 > view.x0 and b.x0 < view.x1 and b.y1 > view.y0 and b.y0 < view.y1 then
                Build(frame, d)
                Show(d)
            end
        end
    end
    stale = false
end

-- Discovered zones, "reveal" or the opacity changed.
function I.Refresh() stale = true end

function I.Count()
    local n = 0
    for _, textures in pairs(built) do for tex in pairs(textures) do if tex:IsShown() then n = n + 1 end end end
    return n
end

-- Blocks of one place shown (0 if it isn't built yet), and their opacity.
function I.PlaceCount(d)
    local n, a = 0, nil
    for tex in pairs(built[d] or {}) do if tex:IsShown() then n, a = n + 1, tex:GetAlpha() end end
    return n, a
end

function I.SetUnderground(on)
    ns.db.underground = on
    I.Refresh()
    if ns.View then ns.View.Refresh() end
end

-- The underground places' opacity until hovered, 0 to 1 (0 hides them until hovered).
function I.SetAlpha(a)
    ns.db.undergroundAlpha = math.max(0, math.min(1, a))
    I.Refresh()
    if ns.View then ns.View.Refresh() end
end
