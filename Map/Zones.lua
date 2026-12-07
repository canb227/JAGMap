-- Which zone owns each 33-yard terrain chunk (Data/Zones.lua), and which zones this character has unlocked.
--
-- A zone is unlocked once the character has discovered any part of it: either the game's own exploration says
-- so (any explored overlay on the zone's map; this covers everything explored before JAGMap was installed),
-- or the character has stood in it. Unlocked zones show minimap detail up close; locked ones keep their zone
-- map art. With ns.db.detail == "all" every zone counts as unlocked.
local _, ns = ...
local Z = {}
ns.Zones = Z

local floor = math.floor
local T = 1600 / 3
local POLL = 1                  -- seconds between checks of which zone the player is in

local byArea = {}               -- area ID -> zone def
local tileZones = {}            -- [instance][tile key] = { [zone def] = true } for tiles of several zones
local explored = {}             -- area ID -> true: the game says something in the zone is explored
local listeners = {}

-- Zone defs get: instance, index, and from Data/Zones.lua area, uiMap, name, mask, art.
for instance, d in pairs(ns.ZoneData) do
    for k, z in ipairs(d.zones) do
        z.instance, z.index = instance, k
        byArea[z.area] = z
    end
    tileZones[instance] = {}
end
local CHAR_INDEX = {}
for k = 1, #ns.ZoneAlphabet do CHAR_INDEX[ns.ZoneAlphabet:byte(k)] = k - 1 end

function Z.Zones(instance) return ns.ZoneData[instance] and ns.ZoneData[instance].zones or {} end

-- Colours for level ranges, on one fixed scale (the same for every character, unlike the game's, which is relative
-- to your level): green for the starting zones, through yellow and orange, to red at 60.
local SCALE = {
    { 1,  0.25, 0.95, 0.25 },
    { 20, 1.00, 1.00, 0.20 },
    { 40, 1.00, 0.55, 0.10 },
    { 60, 1.00, 0.18, 0.12 },
}
function Z.LevelColor(level)
    if level <= SCALE[1][1] then return SCALE[1][2], SCALE[1][3], SCALE[1][4] end
    for i = 2, #SCALE do
        local a, b = SCALE[i - 1], SCALE[i]
        if level <= b[1] then
            local t = (level - a[1]) / (b[1] - a[1])
            return a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t, a[4] + (b[4] - a[4]) * t
        end
    end
    local last = SCALE[#SCALE]
    return last[2], last[3], last[4]
end

-- A zone's level range, after its name as the game's map puts it (AreaLabelDataProvider): " (10-20)", coloured by
-- the middle of the range on the fixed scale above, or "" when the zone has none. The game's range
-- (C_Map.GetMapLevels) if it gives one, else ours (Data/Levels.lua).
function Z.LevelText(z)
    if not (z and z.uiMap) then return "" end
    local lo, hi
    if C_Map.GetMapLevels then lo, hi = C_Map.GetMapLevels(z.uiMap) end
    if type(lo) ~= "number" or type(hi) ~= "number" or ns.IsSecret(lo) or ns.IsSecret(hi) or lo <= 0 or hi <= 0 then
        local t = ns.ZoneLevels and ns.ZoneLevels[z.uiMap]       -- (Forever's client has none: Data/Levels.lua)
        if not t then return "" end
        lo, hi = t[1], t[2]
    end
    local r, g, b = Z.LevelColor((lo + hi) / 2)
    local range = lo == hi and tostring(hi) or (lo .. "-" .. hi)
    return ns.Format(" |cff%02x%02x%02x(%s)|r", r * 255, g * 255, b * 255, range)
end
function Z.ByArea(area) return byArea[area] end

-- fn(): the set of unlocked zones changed.
function Z.OnChange(fn) listeners[#listeners + 1] = fn end
local function Changed()
    local onError = geterrorhandler()
    for _, fn in ipairs(listeners) do xpcall(fn, onError) end
end

-- The zone owning chunk (i, j) of an instance (i east, j south, 16 per tile), or nil.
function Z.ZoneAtChunk(instance, i, j)
    local d = ns.ZoneData[instance]
    if not d then return nil end
    local col, row = floor(i / 16), floor(j / 16)
    local v = d.tiles[col * 64 + row]
    if type(v) == "number" then return d.zones[v] end
    if type(v) == "string" then
        local k = (j - row * 16) * 16 + (i - col * 16) + 1
        local z = CHAR_INDEX[v:byte(k)]
        return z and z > 0 and d.zones[z] or nil
    end
end

-- The zone at world position (wx north, wy west) on an instance map, or nil.
function Z.ZoneAt(instance, wx, wy)
    return Z.ZoneAtChunk(instance, floor((32 - wy / T) * 16), floor((32 - wx / T) * 16))
end

-- The area (subzones included) of chunk (i, j), or nil: an AreaTable ID, for C_Map.GetAreaInfo.
function Z.AreaAtChunk(instance, i, j)
    local d = ns.ZoneData[instance]
    if not d or not d.areaTiles then return nil end
    local col, row = floor(i / 16), floor(j / 16)
    local v = d.areaTiles[col * 64 + row]
    if type(v) == "number" then return d.areas[v] end
    if type(v) ~= "string" then return nil end
    local k = (j - row * 16) * 16 + (i - col * 16)     -- 0-based chunk index in the tile
    local seen, pos = 0, 1
    while pos <= #v do
        seen = seen + CHAR_INDEX[v:byte(pos)] + 1
        if k < seen then
            local code = CHAR_INDEX[v:byte(pos + 1)] * #ns.ZoneAlphabet + CHAR_INDEX[v:byte(pos + 2)]
            return code > 0 and d.areas[code] or nil
        end
        pos = pos + 3
    end
end

function Z.AreaAt(instance, wx, wy)
    return Z.AreaAtChunk(instance, floor((32 - wy / T) * 16), floor((32 - wx / T) * 16))
end

function Z.IsUnlocked(z)
    if ns.db.detail == "all" or explored[z.area] or ns.char.zones[z.area] == true then return true end
    -- a city without land of its own (Undercity, Ironforge: you stand in its zone's chunks there) comes with its zone
    if z.land == false and z.parent then
        local p = byArea[z.parent]
        return p ~= nil and Z.IsUnlocked(p)
    end
    return false
end

-- Does the minimap tile (col, row) touch any unlocked zone?
function Z.TileUnlocked(instance, col, row)
    if ns.db.detail == "all" then return true end
    local d = ns.ZoneData[instance]
    local v = d and d.tiles[col * 64 + row]
    if type(v) == "number" then return Z.IsUnlocked(d.zones[v]) end
    if type(v) ~= "string" then return false end
    local key = col * 64 + row
    local set = tileZones[instance][key]
    if not set then
        set = {}
        for k = 1, #v do
            local z = CHAR_INDEX[v:byte(k)]
            if z and z > 0 then set[d.zones[z]] = true end
        end
        tileZones[instance][key] = set
    end
    for z in pairs(set) do
        if Z.IsUnlocked(z) then return true end
    end
    return false
end

---------------------------------------------------------------------------------------------------------------
-- What the game says is explored: any explored overlay on a zone's map seeds that zone as unlocked for this
-- character (saved, so it stays unlocked even in a session where the game's exploration loads late). Asked once
-- per zone at login, at each loading screen, and when exploration changes. Zones whose maps have no overlays
-- (the capital cities) can only be unlocked by standing in them.

local function ReadGameExploration()
    if not (C_MapExplorationInfo and C_MapExplorationInfo.GetExploredMapTextures) then return false end
    local changed = false
    for area, z in pairs(byArea) do
        if not explored[area] then
            local overlays = C_MapExplorationInfo.GetExploredMapTextures(z.uiMap)
            if type(overlays) == "table" and #overlays > 0 then
                explored[area] = true
                if not ns.char.zones[area] then
                    ns.char.zones[area] = true
                    changed = true
                end
            end
        end
    end
    return changed
end

local function RefreshExplored()
    if ns.broken.zones then return end
    local ok, changed = pcall(ReadGameExploration)
    if not ok then ns.Break("zones", changed) return end
    if changed then Changed() end
end

function Z.ExploredByGame(area) return explored[area] == true end

-- Unlocks a zone for this character. Returns true if it wasn't already.
function Z.Unlock(z)
    if ns.char.zones[z.area] then return false end
    ns.char.zones[z.area] = true
    if not explored[z.area] then
        ns.Print("%s discovered: its close-up map detail is unlocked.", z.name)
        Changed()
    end
    return true
end

local lastZone
local function Poll()
    local inst, wx, wy = ns.Projection.PlayerWorld()
    if not inst then return end
    local z = Z.ZoneAt(inst, wx, wy)
    if z and z ~= lastZone then
        lastZone = z
        Z.Unlock(z)
    end
end

function Z.Start()
    RefreshExplored()
    ns.On("PLAYER_ENTERING_WORLD", RefreshExplored)     -- in case exploration wasn't loaded yet at login
    ns.On("MAP_EXPLORATION_UPDATED", RefreshExplored)
    C_Timer.NewTicker(POLL, function()
        if ns.broken.zones then return end
        local ok, err = pcall(Poll)
        if not ok then ns.Break("zones", err) end
    end)
end

-- Called when ns.db.detail changes.
function Z.Refresh() Changed() end
