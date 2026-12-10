-- Flight points, as the game's map shows them (Blizzard_SharedMapDataProviders/FlightPointDataProvider.lua): every
-- flight master of your faction or neutral, from C_TaxiMap.GetTaxiNodesForMap, with the game's own icon (its
-- atlas tells discovered from undiscovered) and name; an undiscovered one's tooltip says so. Asked for each
-- continent's map (or its zones' maps, if the continent's gives none) once, then again when the game says a node changed (TAXI_NODE_STATUS_CHANGED: one learned at a
-- flight master) and when the map opens. Fixed size over the canvas, the same at every zoom. Only nodes that
-- really are flight masters (Data/Flights.lua): the game also lists ones nobody can fly from (Eastern
-- Plaguelands' towers), and so does its own map.
-- Other addons can add to the flight points through the global JAGMap.FlightPins (below): Just A Good Flight
-- Path uses it for flight times (pick a point by clicking it, hover another for the time and route). JAGMap
-- itself only offers the pins, their clicks and hovers, and a way to draw over the map.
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

local byNode = {}               -- node ID -> its pin, while shown
local pressed                   -- the pin a press started on (the click lands on it even if the cursor slid)
local handlers = {}             -- other addons' (JAGMap.FlightPins.RegisterHandler)

-- Call every handler's method; true if any returned true. A handler's error is reported once and then it's
-- dropped for the session.
local function Call(method, ...)
    local taken = false
    for i = #handlers, 1, -1 do
        local h = handlers[i]
        local fn = h[method]
        if fn then
            local ok, r = pcall(fn, ...)
            if not ok then
                ns.Break("Flight point add-on (" .. tostring(h.name) .. ")", r)
                table.remove(handlers, i)
            elseif r then
                taken = true
            end
        end
    end
    return taken
end

local function ApplyScale(m)
    for i = 1, #pins do pins[i]:SetScale(m * (pins[i].extraScale or 1)) end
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
    Call("OnEnter", self, GameTooltip)
    GameTooltip:Show()
end

local function OnLeave(self)
    if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
    Call("OnLeave", self)
end

local function Pin(i)
    local p = pins[i]
    if p then return p end
    p = CreateFrame("Frame", nil, layer)
    p:SetSize(SIZE, SIZE)
    p.icon = p:CreateTexture(nil, "ARTWORK")
    p.icon:SetAllPoints()
    -- clickable (for other addons' handlers), passing presses on to the map so a drag from it still pans, as the
    -- dungeon entrances and docks do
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
            p.nodeID = id
            if id then byNode[id] = p end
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
    wipe(byNode)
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
    Call("OnScan")
end

-- Flight points over every other marker (quests, entrances, docks, group dots...), for hover and clicks: while an
-- addon asks (JAGFlightPath, with the map in its flight master window). Else they sit low, under the rest.
local LOW, HIGH = 1, 9
local priority = false
function F.HasPriority() return priority end
function F.SetPriority(on)
    on = on == true
    if on == priority or not layer then priority = on return end
    priority = on
    local base = ns.Pins.frame:GetFrameLevel()
    local old = layer:GetFrameLevel()
    local new = base + (on and HIGH or LOW)
    layer:SetFrameLevel(new)
    for i = 1, #pins do                         -- (children keep their place over the layer)
        local p = pins[i]
        p:SetFrameLevel(math.max(new + 1, (p:GetFrameLevel() or old) - old + new))
    end
end

function F.Init()
    layer = ns.Pins.Group(priority and HIGH or LOW)
    ns.db.diag.flight = stats
    pcall(ns.On, "TAXI_NODE_STATUS_CHANGED", function() dirty = true end)
end

-- A click on a flight point (View.lua's click handling): offered to other addons' handlers. True if one took it.
function F.Click(pin)
    if pin.undiscovered then return false end
    return Call("OnClick", pin)
end

function F.PinUnderMouse()
    if pressed and pressed:IsShown() then return pressed end
    for i = 1, count do
        local p = pins[i]
        if p:IsShown() and p:IsMouseOver() then return p end
    end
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
        ApplyScale(m)
    end
    if viewChanged then
        ns.Pins.PlaceAll(pins, count)
        Call("OnViewChanged")
    end
end

function F.Count() return count end
function F.Pin(i) return pins[i] end

-- ---- for other addons: JAGMap.FlightPins -------------------------------------------------------------------
-- RegisterHandler(h): h.name, and any of h.OnEnter(pin, tooltip) (add tooltip lines; JAGMap shows it after),
--   h.OnLeave(pin), h.OnClick(pin) -> true if taken, h.OnScan() (the pins were rebuilt), h.OnViewChanged() (the
--   map moved or zoomed: redo anything drawn over it).
-- Pins(): the flight point pins shown, each a frame with .nodeID (C_TaxiMap's), .name, .undiscovered, .icon.
-- SetPriority(on): the flight points over every other marker for hover and clicks (off: under them, the default).
-- PinForNode(nodeID), SetPinScale(pin, factor) (on top of the user's icon size), Layer() (a frame over the map
--   to draw on), WorldToLayer(instance, x, y) -> x, y from Layer()'s top left (y down), for a world position on
--   a continent (instance 0 Eastern Kingdoms, 1 Kalimdor); nil if not on the map.
JAGMap = JAGMap or {}
JAGMap.FlightPins = {
    apiVersion = 1,
    RegisterHandler = function(h) handlers[#handlers + 1] = h end,
    Pins = function()
        local list = {}
        for i = 1, count do list[i] = pins[i] end
        return list
    end,
    PinForNode = function(id) return byNode[id] end,
    SetPinScale = function(pin, factor)
        pin.extraScale = factor
        pin:SetScale(ns.IconScale("sizeFlights") * (factor or 1))
        ns.Pins.Place(pin)
    end,
    Layer = function() return layer end,
    SetPriority = function(on) F.SetPriority(on) end,    -- flight points over every other marker, or back under
    HasPriority = function() return F.HasPriority() end,
    WorldToLayer = function(instance, wx, wy)
        local P = ns.Projection
        for _, c in ipairs(P.continents or {}) do
            if c.instance == instance and c.top then
                return ns.View.ToViewport(P.WorldToCanvas(c, wx, wy))
            end
        end
    end,
}
