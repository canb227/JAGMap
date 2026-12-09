-- A marked spot: the map goes there and puts the game's map pin on it, with its label. For now from Dungeon
-- Journal (ForeverDungeonJournal): its quest pages' "Show on Map" / "Show turn-in" buttons open the game's map on
-- the spot's zone and mark it on the game's own canvas, which lies under our docked map. So we hook those buttons
-- (HookScript: after Journal's own click, nothing of Journal's written) and show the same spot here, read from the
-- button as Journal reads it (button.prereqLocation, else FDJ.QUEST_START_MAPS[button.quest.id]: { mapID, x, y,
-- label }). The mark stays until another spot is marked, or MARK_SECONDS pass.
local _, ns = ...
local M = {}
ns.Mark = M

local MARK_SECONDS = 15 * 60
local HOOK_EVERY = 1                -- seconds between looks for Journal's buttons (made the first time it shows a quest)
local ATLAS = "Waypoint-MapPin-Tracked"

local layer, pin
local markedAt
local nextHook, hooked = 0, {}

local function Clean(v) if v ~= nil and not ns.IsSecret(v) then return v end end

-- A point on a game map (uiMap, u, v) to our canvas: through our zone with that map, else the map's world position.
local function ToCanvas(uiMap, u, v)
    local P = ns.Projection
    if not P.ready then return nil end
    for _, inst in ipairs({ 0, 1 }) do
        for _, z in ipairs(ns.Zones.Zones(inst)) do
            if z.uiMap == uiMap then
                local x, y = P.ZoneToCanvas(z, u, v)
                return x, y, z
            end
        end
    end
    if C_Map.GetWorldPosFromMapPos and CreateVector2D then
        local ok, inst, pos = pcall(C_Map.GetWorldPosFromMapPos, uiMap, CreateVector2D(u, v))
        inst = ok and Clean(inst)
        local c = inst and P.byInstance[inst]
        if c and pos then
            local wx, wy = pos:GetXY()
            wx, wy = Clean(wx), Clean(wy)
            if wx and wy then
                local x, y = P.WorldToCanvas(c, wx, wy)
                return x, y, ns.Zones.ZoneAt(inst, wx, wy)
            end
        end
    end
end

-- Mark a spot and go there: uiMap and u, v on it (0-1), label for the tooltip. Returns true when placed.
function M.Show(uiMap, u, v, label)
    uiMap, u, v = tonumber(uiMap), tonumber(u), tonumber(v)
    if not (uiMap and u and v and pin) then return false end
    local x, y, zone = ToCanvas(uiMap, u, v)
    if not x then return false end
    pin.cx, pin.cy, pin.hidden, pin.label = x, y, nil, label
    markedAt = GetTime()
    if ns.View.IsShown() then ns.View.Focus(x, y, zone) end
    ns.Pins.Place(pin)
    if ns.db and ns.db.diag then ns.db.diag.mark = ns.Format("%d %.3f %.3f %s", uiMap, u, v, tostring(label)) end
    return true
end

function M.Clear()
    if pin then pin.hidden = true pin:Hide() end
    markedAt = nil
end

function M.Shown() return pin ~= nil and not pin.hidden end

---------------------------------------------------------------------------------------------------------------
-- Dungeon Journal's buttons

local function JournalClick(button)
    local F = _G.ForeverDungeonJournal_NS
    local loc = button.prereqLocation
    if not loc and type(F) == "table" and type(F.QUEST_START_MAPS) == "table" and type(button.quest) == "table" then
        loc = F.QUEST_START_MAPS[button.quest.id]
    end
    if type(loc) ~= "table" then return end
    local label = loc.label or (type(button.quest) == "table" and button.quest.name) or nil
    -- (Journal has just opened the game's map, and with it ours, which opens on its own view: go there after)
    C_Timer.After(0.1, function()
        if ns.View.IsDocked() and ns.View.IsShown() then M.Show(loc.mapID, loc.x, loc.y, label) end
    end)
end

local function HookJournal()
    local f = _G.ForeverDungeonJournalFrame
    if type(f) ~= "table" then return end
    for _, key in ipairs({ "questMapButton", "questTurninMapButton" }) do
        local b = f[key]
        if type(b) == "table" and b.HookScript and not hooked[b] then
            hooked[b] = true
            -- (after Journal's own handler: PostClick where Journal put its handler there, else OnClick)
            b:HookScript(b:GetScript("PostClick") and "PostClick" or "OnClick", JournalClick)
        end
    end
end

---------------------------------------------------------------------------------------------------------------

function M.Init()
    layer = ns.Pins.Group(7)
    pin = CreateFrame("Frame", nil, layer)
    pin:SetSize(26, 26)
    local t = pin:CreateTexture(nil, "ARTWORK")
    t:SetAllPoints()
    if ns.HasAtlas(ATLAS) then t:SetAtlas(ATLAS) else t:SetTexture("Interface\\Minimap\\Ping\\ping5") end
    pin.oy = -10                                    -- (the pin's point at the spot)
    ns.Pins.HoverOnly(pin)
    pin:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(self.label or "Marked spot")
        GameTooltip:Show()
    end)
    pin:SetScript("OnLeave", function(self) if GameTooltip:GetOwner() == self then GameTooltip:Hide() end end)
    pin.hidden = true
    pin:Hide()
end

-- Every frame while the map is open (View): place the mark when the view moved; look for Journal's buttons now and
-- then; let an old mark go.
function M.Update(viewChanged)
    local now = GetTime()
    if now >= nextHook then
        nextHook = now + HOOK_EVERY
        HookJournal()
        if markedAt and now - markedAt > MARK_SECONDS then M.Clear() end
    end
    if viewChanged and pin then ns.Pins.Place(pin) end
end

-- While the map is closed too (Journal's buttons are clicked with it closed): look every few seconds until both are
-- hooked, from login on, when Journal is installed.
ns.On("PLAYER_LOGIN", function()
    if not (C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded("ForeverDungeonJournal")) then return end
    local ticker
    ticker = C_Timer.NewTicker(3, function()
        local ok = pcall(HookJournal)
        local f = _G.ForeverDungeonJournalFrame
        if not ok or (type(f) == "table" and hooked[f.questMapButton or 0] and hooked[f.questTurninMapButton or 0]) then
            ticker:Cancel()
        end
    end)
end)
