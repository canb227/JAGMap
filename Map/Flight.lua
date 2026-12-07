-- Flight points, as the game's map shows them (Blizzard_SharedMapDataProviders/FlightPointDataProvider.lua): every
-- flight master of your faction or neutral, from C_TaxiMap.GetTaxiNodesForMap, with the game's own icon (its
-- atlas tells discovered from undiscovered) and name; an undiscovered one's tooltip says so. Asked for each
-- continent's map (or its zones' maps, if the continent's gives none) once, then again when the game says a node changed (TAXI_NODE_STATUS_CHANGED: one learned at a
-- flight master) and when the map opens. Fixed size over the canvas, the same at every zoom. Only nodes that
-- really are flight masters (Data/Flights.lua): the game also lists ones nobody can fly from (Eastern
-- Plaguelands' towers), and so does its own map.
local _, ns = ...
local F = {}
ns.Flight = F

local SIZE = 24                 -- pixels, at every zoom (zoomed out they're the landmarks; they don't shrink)

local layer
local pins, count = {}, 0
local dirty = true
local stats = { nodes = 0, undiscovered = 0, maps = 0 }

local function Clean(v) if v ~= nil and not ns.IsSecret(v) then return v end end

local function Visible(faction, node)
    local f = Clean(node.faction)
    if Enum and Enum.FlightPathFaction then
        if f == Enum.FlightPathFaction.Horde then return faction == "Horde" end
        if f == Enum.FlightPathFaction.Alliance then return faction == "Alliance" end
    end
    return true
end

local function OnEnter(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(self.name or "")
    if self.undiscovered then
        local f = self.faction
        local text
        if Enum and Enum.FlightPathFaction and f == Enum.FlightPathFaction.Horde and UNDISCOVERED_FACTION_FLIGHTPOINT then
            text = UNDISCOVERED_FACTION_FLIGHTPOINT:format(FACTION_HORDE or "Horde")
        elseif Enum and Enum.FlightPathFaction and f == Enum.FlightPathFaction.Alliance and UNDISCOVERED_FACTION_FLIGHTPOINT then
            text = UNDISCOVERED_FACTION_FLIGHTPOINT:format(FACTION_ALLIANCE or "Alliance")
        else
            text = UNDISCOVERED_NEUTRAL_FLIGHTPOINT or "Undiscovered flight point"
        end
        GameTooltip:AddLine(text, 0.6, 0.6, 0.6, true)
    end
    GameTooltip:Show()
end

local function OnLeave(self)
    if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
end

local function Pin(i)
    local p = pins[i]
    if p then return p end
    p = CreateFrame("Frame", nil, layer)
    p:SetSize(SIZE, SIZE)
    p.icon = p:CreateTexture(nil, "ARTWORK")
    p.icon:SetAllPoints()
    ns.Pins.HoverOnly(p)
    p:SetScript("OnEnter", OnEnter)
    p:SetScript("OnLeave", OnLeave)
    pins[i] = p
    return p
end

-- Add a map's nodes: toCanvas(u, v) places a point of that map on the canvas.
local function AddNodes(uiMap, toCanvas, faction, seen)
    local ok, nodes = pcall(C_TaxiMap.GetTaxiNodesForMap, uiMap)
    if not ok or type(nodes) ~= "table" or #nodes == 0 then return 0 end
    stats.maps = stats.maps + 1
    for _, node in ipairs(nodes) do
        local id = Clean(node.nodeID)
        local pos = node.position
        local u, v
        if pos and pos.GetXY then u, v = pos:GetXY() end
        u, v = Clean(u), Clean(v)
        local x, y
        if u and v then x, y = toCanvas(u, v) end
        local real = not (id and ns.FlightNodes) or ns.FlightNodes[id]   -- (Data/Flights.lua: no phantom towers)
        if x and real and (not id or not seen[id]) and Visible(faction, node) then
            if id then seen[id] = true end
            count = count + 1
            local p = Pin(count)
            p.cx, p.cy, p.hidden = x, y, nil
            p.name, p.faction = Clean(node.name), Clean(node.faction)
            p.undiscovered = Clean(node.isUndiscovered) == true
            local atlas = Clean(node.atlasName)
            local kit = Clean(node.textureKit)
            if atlas and kit and ATLAS_WITH_TEXTURE_KIT_PREFIX then
                atlas = ATLAS_WITH_TEXTURE_KIT_PREFIX:format(kit, atlas)
            end
            if atlas and ns.HasAtlas(atlas) then
                p.icon:SetAtlas(atlas)
            else
                p.icon:SetTexture("Interface\\TaxiFrame\\UI-Taxi-Icon-Green")
            end
            stats.nodes = stats.nodes + 1
            if p.undiscovered then stats.undiscovered = stats.undiscovered + 1 end
        end
    end
    return #nodes
end

-- Each continent's map; if one gives none (the game may only list them on zone maps), each of its zones' maps.
local function Scan()
    count = 0
    stats.nodes, stats.undiscovered, stats.maps = 0, 0, 0
    if ns.db.flights == false or not (C_TaxiMap and C_TaxiMap.GetTaxiNodesForMap) then
        for i = 1, #pins do pins[i].hidden = true pins[i]:Hide() end
        return
    end
    local faction = Clean(UnitFactionGroup("player"))
    local seen = {}
    local P = ns.Projection
    for _, c in ipairs(P.continents or {}) do
        local n = AddNodes(c.uiMap, function(u, v) return c.x0 + u * c.sx, c.y0 + v * c.sy end, faction, seen)
        if n == 0 then
            for _, z in ipairs(ns.Zones.Zones(c.instance)) do
                AddNodes(z.uiMap, function(u, v) return P.ZoneToCanvas(z, u, v) end, faction, seen)
            end
        end
    end
    for i = count + 1, #pins do
        pins[i].hidden = true
        pins[i]:Hide()
    end
end

function F.Init()
    layer = ns.Pins.Group(1)
    ns.db.diag.flight = stats
    pcall(ns.On, "TAXI_NODE_STATUS_CHANGED", function() dirty = true end)
end

-- The map opened: the nodes may have changed while it was closed.
function F.Refresh() dirty = true end

function F.Set(on)
    ns.db.flights = on
    dirty = true
end

local lastScale

function F.Update(viewChanged)
    if dirty then
        dirty = false
        Scan()
        viewChanged = true
        lastScale = nil
    end
    local m = ns.IconScale("sizeFlights")
    if m ~= lastScale then
        lastScale, viewChanged = m, true
        for i = 1, #pins do pins[i]:SetScale(m) end
    end
    if viewChanged then ns.Pins.PlaceAll(pins, count) end
end

function F.Count() return count end
function F.Pin(i) return pins[i] end
