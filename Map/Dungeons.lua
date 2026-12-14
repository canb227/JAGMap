-- Dungeon and raid entrances (Data/Dungeons.lua: the client's corpse points, with OpenMap's level ranges, wings and
-- WoW Forever's own dungeons), the game's dungeon and raid icons, and in the tooltip each instance behind the
-- entrance with its level range, coloured on the zones' scale (Zones.LevelColor). Forever's client gives addons no
-- entrances itself; if a later one does (C_EncounterJournal.GetDungeonEntrancesForMap, as the game's map asks),
-- any it names that the data doesn't are added. Fixed size over the canvas, the same at every zoom, like the flight
-- points. Icons, names and level ranges each have their own setting (ns.db.dungeons, dungeonNames, dungeonLevels).
local _, ns = ...
local D = {}
ns.Dungeons = D

local SIZE = 32                 -- pixels, at every zoom

-- What players call them (Dungeon Journal's search aliases where it has them), shown over the icon.
local SHORT = {
    ["Shadowfang Keep"] = "SFK", ["Stormwind Stockade"] = "Stocks", ["Deadmines"] = "DM", ["Wailing Caverns"] = "WC",
    ["Razorfen Kraul"] = "RFK", ["Blackfathom Deeps"] = "BFD", ["Uldaman"] = "Ulda", ["Gnomeregan"] = "Gnomer",
    ["Sunken Temple"] = "ST", ["Razorfen Downs"] = "RFD", ["Scarlet Monastery - Graveyard"] = "SM",
    ["Scarlet Monastery - Library"] = "SM", ["Scarlet Monastery - Armory"] = "SM", ["Scarlet Monastery - Cathedral"] = "SM",
    ["Zul'Farrak"] = "ZF", ["Lower Blackrock Spire"] = "LBRS", ["Upper Blackrock Spire"] = "UBRS",
    ["Blackrock Depths"] = "BRD", ["Onyxia's Lair"] = "Ony", ["Scholomance"] = "Scholo", ["Zul'Gurub"] = "ZG",
    ["Stratholme"] = "Strat", ["Maraudon"] = "Mara", ["Ragefire Chasm"] = "RFC", ["Molten Core"] = "MC",
    ["Dire Maul - East"] = "DME", ["Dire Maul - West"] = "DMW", ["Dire Maul - North"] = "DMN", ["Blackwing Lair"] = "BWL",
    ["Ruins of Ahn'Qiraj"] = "AQ20", ["Ahn'Qiraj Temple"] = "AQ40",
    ["City of Dalaran"] = "Dala", ["The Drowned City"] = "Drowned", ["Blackmaw Hold"] = "Blackmaw",
    ["Alcaz Prison"] = "Alcaz", ["Excavation Site: Wetlands"] = "Exca", ["Ruins of Lordaeron"] = "RoL",
    ["Shaper's Terrace"] = "Shaper's", ["Krol'dok Stronghold"] = "Krol'dok", ["The Hall of Thanes"] = "HoT",
    ["Hyjal Summit"] = "Hyjal", ["The Barrow Deeps"] = "Barrow",
}

local layer
local pins, count = {}, 0
local dirty = true
local stats = { entrances = 0, maps = 0 }

local pressed                   -- the pin a press started on

local function Clean(v) if v ~= nil and not ns.IsSecret(v) then return v end end

local function Range(lo, hi)
    if not lo or lo <= 0 then return "" end
    local r, g, b = ns.Zones.LevelColor((lo + hi) / 2)
    return ns.Format(" |cff%02x%02x%02x(%s)|r", r * 255, g * 255, b * 255, lo == hi and tostring(hi) or (lo .. "-" .. hi))
end

-- One line per instance behind the entrance: name, level range, and a raid's size; under it, how to get in where
-- the data says (the Barrow Deeps from Blackmaw Hold).
local function OnEnter(self)
    if self.glow then self.glow:Show() end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    local first = true
    for _, inst in ipairs(self.instances or {}) do
        local name, raid, lo, hi, players = inst[1], inst[2], inst[3], inst[4], inst[5]
        local text = name .. Range(lo, hi)
        if raid then text = text .. ns.Format(" |cffa0a0a0%s%s|r", RAID or "Raid", players and players > 0 and (" " .. players) or "") end
        if first then GameTooltip:SetText(text) first = false else GameTooltip:AddLine(text, 1, 1, 1) end
        if inst[7] then GameTooltip:AddLine(inst[7], 0.63, 0.63, 0.63, true) end   -- how to get in, when it's not obvious
    end
    if self.description and self.description ~= "" then
        GameTooltip:AddLine(self.description, 1, 1, 1, true)
    end
    GameTooltip:Show()
end

local function OnLeave(self)
    if self.glow then self.glow:Hide() end
    if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
end

local function Pin(i)
    local p = pins[i]
    if p then return p end
    p = CreateFrame("Frame", nil, layer)
    p:SetSize(SIZE, SIZE)
    p.icon = p:CreateTexture(nil, "ARTWORK")
    p.icon:SetAllPoints()
    -- its short name over it, its levels under it
    p.short = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    p.short:SetPoint("BOTTOM", p, "TOP", 0, 0)
    p.short:SetShadowColor(0, 0, 0, 1)
    p.short:SetShadowOffset(1, -1)
    p.levels = p:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    p.levels:SetPoint("TOP", p, "BOTTOM", 0, 0)
    p.levels:SetShadowColor(0, 0, 0, 1)
    p.levels:SetShadowOffset(1, -1)
    -- lit a little while hovered: the same icon again, added on top
    p.glow = p:CreateTexture(nil, "ARTWORK", nil, 1)
    p.glow:SetAllPoints()
    p.glow:SetBlendMode("ADD")
    p.glow:SetAlpha(0.45)
    p.glow:Hide()
    -- clickable (a click opens its map), passing presses on to the map, so a drag from it still pans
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

local DUNGEON_ICON, RAID_ICON = "Dungeon", "Raid"           -- the game's map's atlases for them

local function SetIcon(p, atlas, raid)
    atlas = atlas or (raid and RAID_ICON or DUNGEON_ICON)
    for _, t in ipairs({ p.icon, p.glow }) do
        if ns.HasAtlas(atlas) then t:SetAtlas(atlas) else t:SetTexture("Interface\\Minimap\\Dungeon") end
    end
end

local function Add(x, y, instances, description, atlas)
    count = count + 1
    local p = Pin(count)
    p.cx, p.cy, p.hidden = x, y, nil
    p.instances, p.description = instances, description
    p.name = instances[1] and instances[1][1]
    local raid = true
    for _, inst in ipairs(instances) do if not inst[2] then raid = false end end
    SetIcon(p, atlas, raid)
    -- "LBRS/UBRS/MC/BWL" and the levels of them all
    local names, seen, lo, hi = {}, {}, nil, nil
    for _, inst in ipairs(instances) do
        local short = SHORT[inst[1]] or inst[1]
        if not seen[short] then seen[short] = true names[#names + 1] = short end
        if inst[3] and inst[3] > 0 then
            lo, hi = math.min(lo or inst[3], inst[3]), math.max(hi or inst[4], inst[4])
        end
    end
    p.short:SetText(table.concat(names, "/"))
    p.icon:SetShown(ns.db.dungeons ~= false)
    p.short:SetShown(ns.db.dungeonNames ~= false)
    p.levels:SetShown(ns.db.dungeonLevels ~= false)
    if lo then
        local r, g, b = ns.Zones.LevelColor((lo + hi) / 2)
        p.levels:SetText(lo == hi and tostring(hi) or (lo .. "-" .. hi))
        p.levels:SetTextColor(r, g, b)
    else
        p.levels:SetText("")
    end
    stats.entrances = stats.entrances + 1
end

-- The data's entrances; their instances' names go into seen.
local function AddData(seen)
    local P = ns.Projection
    local byMap = {}
    for _, inst in ipairs({ 0, 1 }) do
        for _, z in ipairs(ns.Zones.Zones(inst)) do byMap[z.uiMap] = z end
    end
    for _, e in ipairs(ns.DungeonData or {}) do
        local x, y
        if e.map then
            local z = byMap[e.map]
            if z then x, y = P.ZoneToCanvas(z, e[1], e[2]) end
        else
            local c = P.byInstance[e[1]]
            if c then x, y = P.WorldToCanvas(c, e[2], e[3]) end
        end
        local instances = e.map and e[3] or e[4]
        if x then
            Add(x, y, instances)
            for _, inst in ipairs(instances) do seen[inst[1]] = true end
        end
    end
end

-- Add a map's entrances from the game (none on Forever today): toCanvas(u, v) places a point of that map on the
-- canvas. seen holds what's added (the data's instance names, the game's entrances by POI and instance): a
-- continent's list adds only instances no zone gave.
local function AddEntrances(uiMap, toCanvas, seen, newInstancesOnly)
    local ok, list = pcall(C_EncounterJournal.GetDungeonEntrancesForMap, uiMap)
    if not ok or type(list) ~= "table" or #list == 0 then return end
    stats.maps = stats.maps + 1
    for _, e in ipairs(list) do
        local name = Clean(e.name)
        local instance = Clean(e.journalInstanceID)
        local key = Clean(e.areaPoiID) or name
        if newInstancesOnly and instance and seen["i" .. instance] then key = nil end
        if name and seen[name] then key = nil end           -- (the data has it)
        local pos = e.position
        local u, v
        if pos and pos.GetXY then u, v = pos:GetXY() end
        u, v = Clean(u), Clean(v)
        local x, y
        if u and v then x, y = toCanvas(u, v) end
        if x and key and not seen[key] then
            seen[key] = true
            if instance then seen["i" .. instance] = true end
            Add(x, y, { { name or "", false } }, Clean(e.description), Clean(e.atlasName))
        end
    end
end

local function Scan()
    count = 0
    stats.entrances, stats.maps = 0, 0
    if D.AnyShown() then
        local seen = {}
        AddData(seen)
        if C_EncounterJournal and C_EncounterJournal.GetDungeonEntrancesForMap then
            local P = ns.Projection
            for _, c in ipairs(P.continents or {}) do
                for _, z in ipairs(ns.Zones.Zones(c.instance)) do
                    AddEntrances(z.uiMap, function(u, v) return P.ZoneToCanvas(z, u, v) end, seen)
                end
            end
            for _, c in ipairs(P.continents or {}) do
                AddEntrances(c.uiMap, function(u, v) return c.x0 + u * c.sx, c.y0 + v * c.sy end, seen, true)
            end
        end
    end
    for i = count + 1, #pins do
        pins[i].hidden = true
        pins[i]:Hide()
    end
end

function D.Init()
    layer = ns.Pins.Group(2)        -- (over the flight points, so an entrance next to one takes the hover and click)
    ns.db.diag.dungeons = stats
end

-- The map opened, or the setting changed.
function D.Refresh() dirty = true end

-- Whether anything of the entrances shows: icons, names or level ranges.
function D.AnyShown()
    return ns.db.dungeons ~= false or ns.db.dungeonNames ~= false or ns.db.dungeonLevels ~= false
end

-- key: "dungeons" (icons), "dungeonNames", "dungeonLevels".
function D.Set(on, key)
    ns.db[key or "dungeons"] = on
    dirty = true
end

local lastScale

function D.Update(viewChanged)
    if dirty then
        dirty = false
        Scan()
        viewChanged = true
        lastScale = nil
    end
    local m = ns.IconScale("sizeDungeons")
    if m ~= lastScale then
        lastScale, viewChanged = m, true
        for i = 1, #pins do pins[i]:SetScale(m) end
    end
    if viewChanged then ns.Pins.PlaceAll(pins, count) end
end

function D.Count() return count end

-- A dungeon's map (a game uiMap, as GetQuestUiMapID gives a dungeon quest's) to its entrance: canvas x, y and the
-- entrance's instances that are that dungeon (rows of Data/Dungeons.lua), or nil. By the instance the map is in
-- (C_Map.GetWorldPosFromMapPos), else by name.
function D.EntranceFor(uiMap)
    if type(uiMap) ~= "number" or uiMap <= 0 then return nil end
    local P = ns.Projection
    local instID
    if C_Map.GetWorldPosFromMapPos and CreateVector2D then
        local ok, inst = pcall(C_Map.GetWorldPosFromMapPos, uiMap, CreateVector2D(0.5, 0.5))
        instID = ok and Clean(inst) or nil
    end
    local info = C_Map.GetMapInfo and C_Map.GetMapInfo(uiMap)
    local name = info and Clean(info.name)
    local byMap = {}
    for _, inst in ipairs({ 0, 1 }) do
        for _, z in ipairs(ns.Zones.Zones(inst)) do byMap[z.uiMap] = z end
    end
    for _, e in ipairs(ns.DungeonData or {}) do
        local instances = e.map and e[3] or e[4]
        local match = {}
        for _, inst in ipairs(instances) do
            if (instID and inst[6] == instID) or (name and (inst[1] == name or inst[1]:find(name, 1, true) == 1)) then
                match[#match + 1] = inst
            end
        end
        if #match > 0 then
            local x, y
            if e.map then
                local z = byMap[e.map]
                if z then x, y = P.ZoneToCanvas(z, e[1], e[2]) end
            else
                local c = P.byInstance[e[1]]
                if c then x, y = P.WorldToCanvas(c, e[2], e[3]) end
            end
            if x then return x, y, match end
        end
    end
end

-- The entrance under the mouse (the one a press started on), or nil.
function D.PinUnderMouse()
    if pressed and pressed:IsShown() then return pressed end
    for i = 1, count do
        local p = pins[i]
        if p:IsShown() and p:IsMouseOver() then return p end
    end
end
function D.Pin(i) return pins[i] end
