-- Name labels for testing (the bottom bar's Labels checkbox, ns.db.labels): small zone names on the continent
-- and zone maps, each at a spot of the zone's land near its middle (Data/Zones.lua labels), with its level range
-- (Zones.LevelText), fading out as the minimap detail comes in. Names are the game's (localized). Drawn at a fixed size over the canvas, only those in view.
local _, ns = ...
local B = {}
ns.Labels = B

local layer
local zoneLabels                -- { cx, cy, text }, made on first use
local pool, used = {}, 0
local lastAlpha

local function Name(uiMap)
    local info = C_Map.GetMapInfo(uiMap)
    if info and info.name and not ns.IsSecret(info.name) then return info.name end
end

local function Collect()
    zoneLabels = {}
    local P = ns.Projection
    for inst, d in pairs(ns.ZoneData) do
        local c = P.byInstance[inst]
        if c and d.labels then
            local zoneOf = {}
            for _, z in ipairs(d.zones) do zoneOf[z.area] = z end
            for area, spot in pairs(d.labels) do
                local z = zoneOf[area]
                if z then
                    zoneLabels[#zoneLabels + 1] = { cx = c.gx0 + (spot[1] + 0.5) / 16 * c.tileW,
                        cy = c.gy0 + (spot[2] + 0.5) / 16 * c.tileH, text = Name(z.uiMap) or z.name, zone = z }
                end
            end
        end
    end
end

local function Label(text, alpha, x, y)
    used = used + 1
    local fs = pool[used]
    if not fs then
        fs = layer:CreateFontString(nil, "OVERLAY")
        fs:SetShadowColor(0, 0, 0, 1)
        fs:SetShadowOffset(1, -1)
        pool[used] = fs
    end
    fs:SetFontObject("GameFontNormalSmall")
    fs:SetTextColor(1, 0.85, 0.4)
    fs:SetText(text)
    fs:SetAlpha(alpha)
    fs:ClearAllPoints()
    fs:SetPoint("CENTER", layer, "TOPLEFT", x, -y)
    fs:Show()
end

local function Place(list, alpha, w, h)
    if alpha <= 0.01 then return end
    for _, l in ipairs(list) do
        local x, y = ns.View.ToViewport(l.cx, l.cy)
        if x > -60 and y > -12 and x < w + 60 and y < h + 12 then Label(l.text .. ns.Zones.LevelText(l.zone), alpha, x, y) end
    end
end

function B.Init()
    layer = ns.Pins.Group(0)
    B.layer = layer
end

function B.Update(rect, viewChanged)
    if not ns.db.labels then
        if used > 0 then
            for i = 1, used do pool[i]:Hide() end
            used = 0
        end
        lastAlpha = nil
        return
    end
    if not zoneLabels then Collect() end
    local S = ns.Stages
    local alpha = 1 - S.Alpha("detail", rect.level)
    if not viewChanged and alpha == lastAlpha then return end
    lastAlpha = alpha
    for i = 1, used do pool[i]:Hide() end
    used = 0
    local w, h = layer:GetSize()
    Place(zoneLabels, alpha, w, h)
end

function B.Count() return used end

function B.Set(on)
    ns.db.labels = on
    lastAlpha = nil
    if ns.View then ns.View.Refresh() end
end
