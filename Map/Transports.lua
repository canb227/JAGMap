-- Boats', zeppelins' and airships' docks (Data/Transports.lua, from OpenMap's tables of the game's), with the
-- game's own icons as OpenMap found them in the client: a cargo ship for boats (and the airships to Zephras Isle,
-- under Boats), the Horde airship for zeppelins. The tooltip says what sails from there and where to ("To Ratchet
-- in The Barrens"); a click glides the map to the other end. Fixed size over the canvas, like the flight points; Boats and
-- Zeppelins each have their own setting (ns.db.boats, ns.db.zeppelins) and a size (Advanced Options).
local _, ns = ...
local T = {}
ns.Transports = T

local SIZE = 32
local LOOK = {
    boat = { atlas = "Ships_CargoShip-Map", texture = "Interface\\Minimap\\ObjectIcons" },
    zeppelin = { atlas = "vehicle-air-horde", texture = "Interface\\Vehicles\\SeatIndicator\\Vehicle-HordeZeppelin" },
}
LOOK.airship = LOOK.boat
local NAMES = { boat = "Boat", zeppelin = "Zeppelin", airship = "Airship" }
local AWAY = { [2991] = "Zephras Isle" }           -- destinations off our two continents

local layer
local pins, count = {}, 0
local dirty = true
local pressed
local lastScale

local function Shown(kind)
    if kind == "zeppelin" then return ns.db.zeppelins ~= false end
    return ns.db.boats ~= false                         -- (boats and airships)
end

local function Clean(v) if v ~= nil and not ns.IsSecret(v) then return v end end

-- Where a dock goes, as "To <place> in <zone>" (the game's names: the area at the other end, its zone's map), or
-- "To <zone>" where the place is the zone itself, or the island off the map.
local function Destination(p)
    if AWAY[p.to] then return "To " .. AWAY[p.to] end
    local z = ns.Zones.ZoneAt(p.to, p.tx, p.ty)
    if not z then return nil end
    local info = C_Map.GetMapInfo and C_Map.GetMapInfo(z.uiMap)
    local zone = info and Clean(info.name) or z.name
    local area = ns.Zones.AreaAt(p.to, p.tx, p.ty)
    local place = area and area ~= z.area and C_Map.GetAreaInfo and Clean(C_Map.GetAreaInfo(area))
    if type(place) == "string" and place ~= "" and place ~= zone then return "To " .. place .. " in " .. zone end
    return "To " .. zone
end

local function OnEnter(self)
    if self.glow then self.glow:Show() end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(NAMES[self.kind] or self.kind)
    local dest = Destination(self)
    if dest then GameTooltip:AddLine(dest, 1, 1, 1) end
    GameTooltip:Show()
end

local function OnLeave(self)
    if self.glow then self.glow:Hide() end
    if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
end

local function SetLook(t, look)
    if ns.HasAtlas(look.atlas) then t:SetAtlas(look.atlas) else t:SetTexture(look.texture) end
end

local function Pin(i)
    local p = pins[i]
    if p then return p end
    p = CreateFrame("Frame", nil, layer)
    p:SetSize(SIZE, SIZE)
    p.icon = p:CreateTexture(nil, "ARTWORK")
    p.icon:SetAllPoints()
    p.glow = p:CreateTexture(nil, "ARTWORK", nil, 1)
    p.glow:SetAllPoints()
    p.glow:SetBlendMode("ADD")
    p.glow:SetAlpha(0.45)
    p.glow:Hide()
    -- clickable, passing presses on to the map so a drag from it still pans (as the dungeon entrances)
    p:EnableMouse(true)
    p:SetScript("OnMouseDown", function(self, button)
        pressed = self
        local vp = ns.View.Viewport()
        local fn = vp and vp:GetScript("OnMouseDown")
        if fn then fn(vp, button) end
    end)
    p:SetScript("OnMouseUp", function(_, button)
        local vp = ns.View.Viewport()
        local fn = vp and vp:GetScript("OnMouseUp")
        if fn then fn(vp, button) end
        pressed = nil
    end)
    p:SetScript("OnEnter", OnEnter)
    p:SetScript("OnLeave", OnLeave)
    pins[i] = p
    return p
end

local function Scan()
    count = 0
    local P = ns.Projection
    local faction = UnitFactionGroup and UnitFactionGroup("player")
    if ns.IsSecret(faction) then faction = nil end
    for _, d in ipairs(ns.TransportData or {}) do
        local kind, route, cont, x, y, to, tx, ty, only = unpack(d)
        local c = P.byInstance[cont]
        if c and Shown(kind) and LOOK[kind] and (not only or only == faction) then
            local cx, cy = P.WorldToCanvas(c, x, y)
            count = count + 1
            local p = Pin(count)
            p.cx, p.cy, p.hidden = cx, cy, nil
            p.kind, p.route, p.to, p.tx, p.ty = kind, route, to, tx, ty
            SetLook(p.icon, LOOK[kind])
            SetLook(p.glow, LOOK[kind])
        end
    end
    for i = count + 1, #pins do
        pins[i].hidden = true
        pins[i]:Hide()
    end
end

function T.Init()
    layer = ns.Pins.Group(2)
end

function T.Refresh() dirty = true end

-- key: "boats" or "zeppelins".
function T.Set(on, key)
    ns.db[key] = on
    dirty = true
end

function T.Update(viewChanged)
    if dirty then
        dirty = false
        Scan()
        viewChanged, lastScale = true, nil
    end
    local m = ns.IconScale("sizeTransports")
    if m ~= lastScale then
        lastScale, viewChanged = m, true
        for i = 1, #pins do pins[i]:SetScale(m) end
    end
    if viewChanged then ns.Pins.PlaceAll(pins, count) end
end

function T.Count() return count end
function T.Pin(i) return pins[i] end

-- The dock under the mouse (the one a press started on), or nil.
function T.PinUnderMouse()
    if pressed and pressed:IsShown() then return pressed end
    for i = 1, count do
        local p = pins[i]
        if p:IsShown() and p:IsMouseOver() then return p end
    end
end

-- A dock was clicked: glide to the other end, zooming in to its zone's map if the view is further out than that
-- (a dock off our map: nothing).
function T.GoOtherEnd(p)
    local c = ns.Projection.byInstance[p.to]
    if not c then return false end
    local x, y = ns.Projection.WorldToCanvas(c, p.tx, p.ty)
    ns.View.Focus(x, y, ns.Zones.ZoneAt(p.to, p.tx, p.ty))
    return true
end
