-- Which explored-area overlays this character has revealed, kept by JAGMap (JAGMapCharDB.explored) instead of
-- asked of the game, so an area can be revealed from a distance: every second, the terrain areas within a reach
-- of the player (ns.db.revealYards, a ring of samples) reveal any overlay listing one of them, before the game
-- counts you as there. Seeded from, and topped up with, the game's own exploration at login, at each loading
-- screen and whenever the game explores something. Revealing an area also discovers its zone (Map/Zones.lua).
--
-- Overlays are known by their first file ID, as in Data/Overlays.lua and C_MapExplorationInfo's lists.
local _, ns = ...
local E = {}
ns.Explore = E

local POLL = 1                  -- seconds between position reads (all it does unless you've moved)
local MIN_MOVE = 8              -- yards moved before looking again, at least ...
local RINGS, SPOKES = 3, 8      -- samples: the player's spot plus RINGS rings of SPOKES points out to the reach
-- ... and otherwise one ring's spacing (reach / RINGS): moving less than that mostly re-samples the same ground.
-- A look costs ~30 microseconds (25 area lookups), so even at a run this is a check every few seconds.
E.DEFAULT_YARDS = 45

local byArea = {}               -- area ID -> { { uiMap, key }, ... } overlays listing it
local zoneOf = {}               -- uiMap -> zone def
local listeners = {}
local lastX, lastY, lastInst

function E.OnChange(fn) listeners[#listeners + 1] = fn end

local function Changed(maps)
    local onError = geterrorhandler()
    for _, fn in ipairs(listeners) do xpcall(function() fn(maps) end, onError) end
end

function E.Set(uiMap)
    local all = ns.char.explored
    local set = all[uiMap]
    if not set then
        set = {}
        all[uiMap] = set
    end
    return set
end

function E.IsExplored(uiMap, key) return ns.char.explored[uiMap] ~= nil and ns.char.explored[uiMap][key] == true end

function E.Reach()
    local v = ns.db.revealYards
    return type(v) == "number" and v >= 0 and v or E.DEFAULT_YARDS
end

function E.SetReach(yards)
    ns.db.revealYards = yards
    lastInst = nil                  -- look again straight away
end

-- Mark overlays explored; returns the set of maps that changed (or nil).
local function Mark(list)
    local changed
    for _, o in ipairs(list) do
        local set = E.Set(o[1])
        if not set[o[2]] then
            set[o[2]] = true
            changed = changed or {}
            changed[o[1]] = true
        end
    end
    return changed
end

-- Add the game's own exploration.
local function Seed()
    if not (C_MapExplorationInfo and C_MapExplorationInfo.GetExploredMapTextures) then return end
    local found = {}
    for uiMap in pairs(ns.OverlayData or {}) do
        local got = C_MapExplorationInfo.GetExploredMapTextures(uiMap)
        for _, o in ipairs(type(got) == "table" and got or {}) do
            if o.fileDataIDs and o.fileDataIDs[1] then found[#found + 1] = { uiMap, o.fileDataIDs[1] } end
        end
    end
    local changed = Mark(found)
    if changed then Changed(changed) end
end

-- Reveal what's within reach of the player.
local function Poll()
    local inst, wx, wy = ns.Projection.PlayerWorld()
    if not inst then return end
    local reach = E.Reach()
    local move = math.max(MIN_MOVE, reach / RINGS)
    if inst == lastInst and (wx - lastX) ^ 2 + (wy - lastY) ^ 2 < move * move then return end
    lastInst, lastX, lastY = inst, wx, wy
    local areas = {}
    local a = ns.Zones.AreaAt(inst, wx, wy)
    if a then areas[a] = true end
    if reach > 0 then
        for r = 1, RINGS do
            local d = reach * r / RINGS
            for k = 0, SPOKES - 1 do
                local t = k / SPOKES * 2 * math.pi
                a = ns.Zones.AreaAt(inst, wx + d * math.cos(t), wy + d * math.sin(t))
                if a then areas[a] = true end
            end
        end
    end
    local found = {}
    for area in pairs(areas) do
        for _, o in ipairs(byArea[area] or {}) do found[#found + 1] = o end
    end
    local changed = Mark(found)
    if not changed then return end
    for uiMap in pairs(changed) do
        local z = zoneOf[uiMap]
        if z then ns.Zones.Unlock(z) end
    end
    Changed(changed)
end

function E.Start()
    ns.char.explored = type(ns.char.explored) == "table" and ns.char.explored or {}
    for _, inst in ipairs({ 0, 1 }) do
        for _, z in ipairs(ns.Zones.Zones(inst)) do zoneOf[z.uiMap] = z end
    end
    for uiMap, list in pairs(ns.OverlayData or {}) do
        for _, o in ipairs(list) do
            for _, area in ipairs(o[7] or {}) do
                byArea[area] = byArea[area] or {}
                table.insert(byArea[area], { uiMap, o[5][1] })
            end
        end
    end
    local function Safe(fn)
        return function()
            if ns.broken.explore then return end
            local ok, err = pcall(fn)
            if not ok then ns.Break("explore", err) end
        end
    end
    Safe(Seed)()
    ns.On("PLAYER_ENTERING_WORLD", Safe(Seed))
    ns.On("MAP_EXPLORATION_UPDATED", Safe(Seed))
    C_Timer.NewTicker(POLL, Safe(Poll))
end
