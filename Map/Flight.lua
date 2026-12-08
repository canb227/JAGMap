-- Flight points, as the game's map shows them (Blizzard_SharedMapDataProviders/FlightPointDataProvider.lua): every
-- flight master of your faction or neutral, from C_TaxiMap.GetTaxiNodesForMap, with the game's own icon (its
-- atlas tells discovered from undiscovered) and name; an undiscovered one's tooltip says so. Asked for each
-- continent's map (or its zones' maps, if the continent's gives none) once, then again when the game says a node changed (TAXI_NODE_STATUS_CHANGED: one learned at a
-- flight master) and when the map opens. Fixed size over the canvas, the same at every zoom. Only nodes that
-- really are flight masters (Data/Flights.lua): the game also lists ones nobody can fly from (Eastern
-- Plaguelands' towers), and so does its own map.
-- With Just A Good Flight Path installed (its global JAGFlightPath), flight times too: hovering a flight point
-- gives the time from the one you picked (click one; click it again to stop), or from the nearest one to you,
-- and draws the way the flight really goes; the picked one is ringed. Without it, none of this shows.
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
local routeLines = {}

local function FlightPath() return _G.JAGFlightPath end

local routeCanvas                -- the route on show, as canvas points { x1, y1, ... }; nil for pin-to-pin lines

local function HideRoute()
    routeCanvas = nil
    for _, l in ipairs(routeLines) do l:Hide() end
end

local function RouteLine(i)
    local l = routeLines[i]
    if not l then
        l = layer:CreateLine(nil, "BACKGROUND")
        routeLines[i] = l
    end
    return l
end

-- The way the flight really goes (JAGFlightPath.RouteLine: the flights' own points), placed over the map's view;
-- again whenever the view moves (F.Update).
local function PlaceRoute()
    if not routeCanvas then return end
    local V = ns.View
    local n = 0
    local px, py = V.ToViewport(routeCanvas[1], routeCanvas[2])
    for k = 3, #routeCanvas - 1, 2 do
        local x, y = V.ToViewport(routeCanvas[k], routeCanvas[k + 1])
        n = n + 1
        local l = RouteLine(n)
        l:ClearAllPoints()
        l:SetColorTexture(1, 0.82, 0.1, 0.95)
        l:SetThickness(3)
        l:SetStartPoint("TOPLEFT", layer, px, -py)
        l:SetEndPoint("TOPLEFT", layer, x, -y)
        l:Show()
        px, py = x, y
    end
    for i = n + 1, #routeLines do routeLines[i]:Hide() end
end

-- The route from the flight-time origin to this pin: the way it really flies, or pin to pin if that's unknown.
local function ShowRoute(pin)
    HideRoute()
    local fp = FlightPath()
    if not (fp and fp.GetOrigin and fp.Estimate and pin.nodeID) then return end
    local ok, origin = pcall(fp.GetOrigin)
    if not ok or not origin or origin == pin.nodeID then return end
    local ok2, secs, route = pcall(fp.Estimate, origin, pin.nodeID)
    if not ok2 or not secs or type(route) ~= "table" then return end
    if fp.RouteLine then
        local ok3, pts, instance = pcall(fp.RouteLine, route)
        local c
        for _, cont in ipairs(ns.Projection.continents or {}) do
            if cont.instance == instance and cont.top then c = cont end
        end
        if ok3 and type(pts) == "table" and #pts >= 4 and c then
            routeCanvas = {}
            for k = 1, #pts - 1, 2 do
                local x, y = ns.Projection.WorldToCanvas(c, pts[k], pts[k + 1])
                routeCanvas[k], routeCanvas[k + 1] = x, y
            end
            PlaceRoute()
            return
        end
    end
    for i = 1, #route - 1 do
        local a, b = byNode[route[i]], byNode[route[i + 1]]
        if a and b and a:IsShown() and b:IsShown() then
            local l = RouteLine(i)
            l:SetTexture("Interface\\TaxiFrame\\UI-Taxi-Line")
            l:SetThickness(16)
            l:ClearAllPoints()
            l:SetStartPoint("CENTER", a)
            l:SetEndPoint("CENTER", b)
            l:Show()
        end
    end
end

local PICKED_SCALE = 1.4        -- the picked flight point stands out: bigger, lit and ringed

-- Show which flight point is picked as the origin for flight times (one at a time: picking another moves it).
local function ShowPicked()
    local fp = FlightPath()
    local picked = fp and fp.GetPickedOrigin and fp.GetPickedOrigin()
    local m = ns.IconScale("sizeFlights")
    for i = 1, count do
        local p = pins[i]
        local on = picked ~= nil and p.nodeID == picked
        if p.ring then p.ring:SetShown(on) end
        if p.glow then p.glow:SetShown(on) end
        p:SetScale(m * (on and PICKED_SCALE or 1))
        p:SetFrameLevel(layer:GetFrameLevel() + (on and 10 or 1))    -- on top of its neighbours
    end
    if layer then ns.Pins.PlaceAll(pins, count) end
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
    local fp = FlightPath()
    if fp and fp.AddTooltipLines and self.nodeID and not self.undiscovered then
        local ok, err = pcall(fp.AddTooltipLines, GameTooltip, self.nodeID)
        if not ok then ns.Break("Flight times (JAGFlightPath)", err) end
        pcall(ShowRoute, self)
    end
    GameTooltip:Show()
end

local function OnLeave(self)
    if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
    HideRoute()
end

local function Pin(i)
    local p = pins[i]
    if p then return p end
    p = CreateFrame("Frame", nil, layer)
    p:SetSize(SIZE, SIZE)
    p.icon = p:CreateTexture(nil, "ARTWORK")
    p.icon:SetAllPoints()
    -- ringed while it's the origin picked for flight times (JAGFlightPath)
    p.ring = p:CreateTexture(nil, "OVERLAY")
    p.ring:SetPoint("CENTER")
    p.ring:SetSize(SIZE * 1.7, SIZE * 1.7)
    p.ring:SetTexture("Interface\\TaxiFrame\\UI-Taxi-Icon-Highlight")   -- the game's taxi map's own glow
    p.ring:SetBlendMode("ADD")
    p.ring:Hide()
    -- ... and lit: its icon again, added on top
    p.glow = p:CreateTexture(nil, "ARTWORK", nil, 1)
    p.glow:SetAllPoints()
    p.glow:SetBlendMode("ADD")
    p.glow:SetAlpha(0.6)
    p.glow:Hide()
    -- clickable (a click picks it for flight times), passing presses on to the map so a drag from it still pans,
    -- as the dungeon entrances and docks do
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
            for _, t in ipairs({ p.icon, p.glow }) do
                if atlas and ns.HasAtlas(atlas) then
                    t:SetAtlas(atlas)
                else
                    t:SetTexture("Interface\\TaxiFrame\\UI-Taxi-Icon-Green")
                end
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
    ShowPicked()
end

function F.Init()
    layer = ns.Pins.Group(1)
    ns.db.diag.flight = stats
    pcall(ns.On, "TAXI_NODE_STATUS_CHANGED", function() dirty = true end)
    local fp = FlightPath()
    if fp and fp.RegisterCallback then fp.RegisterCallback(ShowPicked) end
end

-- A click on a flight point (View.lua's click handling): with JAGFlightPath, pick it as where flight times
-- are counted from (or stop, if it already is). True if the click was taken.
function F.Click(pin)
    local fp = FlightPath()
    ns.db.diag.flightClick = { api = fp ~= nil, node = pin and pin.nodeID, undiscovered = pin and pin.undiscovered }
    if not (fp and fp.ToggleOrigin and pin and pin.nodeID and not pin.undiscovered) then return false end
    local ok, err = pcall(fp.ToggleOrigin, pin.nodeID)
    if not ok then ns.Break("Flight times (JAGFlightPath)", err) end
    ns.db.diag.flightClick.picked = fp.GetPickedOrigin and fp.GetPickedOrigin()
    ShowPicked()
    if pin:IsMouseOver() then OnEnter(pin) end      -- the tooltip now reads from the new origin
    return true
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
        for i = 1, #pins do pins[i]:SetScale(m) end
        ShowPicked()
    end
    if viewChanged then
        ns.Pins.PlaceAll(pins, count)
        PlaceRoute()
    end
end

function F.Count() return count end
function F.Pin(i) return pins[i] end
