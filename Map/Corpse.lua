-- Your corpse, while you're a ghost: the game's own corpse icon (as its map draws it, DeathMapDataProvider) at
-- the spot C_DeathInfo.GetCorpseMapPosition gives on the continent's map, with the game's "Corpse" tooltip.
-- Polled about once a second while the map is open; nothing shows while you're alive.
local _, ns = ...
local C = {}
ns.Corpse = C

local POLL = 1
local layer, pin
local nextPoll = 0

local function Find()
    if not C_DeathInfo or not C_DeathInfo.GetCorpseMapPosition then return nil end
    for _, c in ipairs(ns.Projection.continents or {}) do
        local pos = C_DeathInfo.GetCorpseMapPosition(c.uiMap)
        if pos then
            local u, v = pos:GetXY()
            if not ns.IsSecret(u) and not ns.IsSecret(v) and (u ~= 0 or v ~= 0) then
                return c.x0 + u * c.sx, c.y0 + v * c.sy
            end
        end
    end
end

function C.Init()
    layer = ns.Pins.Group(6)
    pin = CreateFrame("Frame", nil, layer)
    pin:SetSize(24, 24)
    local t = pin:CreateTexture(nil, "ARTWORK")
    t:SetAllPoints()
    t:SetTexture("Interface\\Minimap\\POIIcons")
    t:SetTexCoord(0.56640625, 0.6328125, 0.001953125, 0.03515625)
    ns.Pins.HoverOnly(pin)
    pin:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(CORPSE_RED or "Corpse")
        GameTooltip:Show()
    end)
    pin:SetScript("OnLeave", function(self) if GameTooltip:GetOwner() == self then GameTooltip:Hide() end end)
    pin.hidden = true
    pin:Hide()
end

function C.Update(viewChanged)
    local now = GetTime()
    if now >= nextPoll then
        nextPoll = now + POLL
        local x, y = Find()
        if x ~= pin.cx or y ~= pin.cy or (x == nil) ~= (pin.hidden == true) then
            pin.cx, pin.cy, pin.hidden = x, y, x == nil or nil
            viewChanged = true
        end
    end
    if viewChanged then ns.Pins.Place(pin) end
end

function C.Shown() return pin and pin:IsShown() or false end
