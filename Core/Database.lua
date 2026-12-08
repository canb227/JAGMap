-- SavedVariables: JAGMapDB (account) and JAGMapCharDB (character), with defaults and a version for migrations.
-- ns.Ready(fn) runs fn once the table exists (at our ADDON_LOADED), or at once if it already does.
local addonName, ns = ...

local DB_VERSION = 2
local DEFAULTS = {
    dbVersion = DB_VERSION,
    detail = "all",     -- "zones": as discovered (detail in discovered zones, explored overlays); "all": revealed
    fades = {},         -- zoom level where each layer starts fading in (Map/Stages.lua); empty: defaults
    fadeEnds = {},      -- ... and where it's fully in
    labels = false,     -- zone name labels with their level ranges (Map/Labels.lua)
    dock = true,        -- the game's map (M) opens as JAGMap over it, its quest log beside (Map/Dock.lua)
    cityDetail = false, -- cities' minimap detail up close (off: the city's own map stays over it; Map/ZoneLayer.lua)
    underground = true, -- underground places' maps (Map/Interiors.lua) ...
    undergroundAlpha = 0.5, -- ... at this opacity until hovered
    flights = true,     -- flight points (Map/Flight.lua)
    boats = true,       -- boats' (and airships') docks (Map/Transports.lua) ...
    zeppelins = true,   -- ... and zeppelins' 
    guildMembers = true, -- guildmates' dots and zone badges (Map/Group.lua, Map/ZoneBadges.lua)
    dungeonNames = true, -- dungeon entrances' short names (Map/Dungeons.lua) ...
    dungeonLevels = false, -- ... and level ranges (always in the entrance's tooltip)
    dungeons = true,    -- dungeon and raid entrances' icons (Map/Dungeons.lua)
    revealYards = 45,   -- how far away an area gets revealed (Map/Explore.lua)
    hoverZone = 0.5,    -- hover highlight strengths (Map/Hover.lua): zone ...
    hoverArea = 0.35,    -- ... and area
    shareGuild = true,  -- tell the guild where you are (Map/Share.lua)
    shareFriends = true, -- tell friends who run JAGMap where you are (Map/Share.lua)
    openTo = "region",  -- the map opens: "me" centred on you, "last" where it was left, "region" on your zone's map
    window = nil,       -- { left, top, width, height }
    view = nil,         -- { cx, cy, zoom } in canvas units
    diag = {},          -- what the client told us when the map was built, for reading back after a session
}

local readyCallbacks = {}
function ns.Ready(fn)
    if ns.db then fn() else readyCallbacks[#readyCallbacks + 1] = fn end
end

local function DeepCopy(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, val in pairs(v) do out[k] = DeepCopy(val) end
    return out
end

ns.On("ADDON_LOADED", function(_, name)
    if name ~= addonName then return end
    local db = type(JAGMapDB) == "table" and JAGMapDB or {}
    -- version 2 turned zone labels and dungeon level ranges off by default: saved settings from before still held
    -- the old defaults, so they take the new ones once (ticking them back on is kept from then on)
    if type(db.dbVersion) == "number" and db.dbVersion < 2 then db.labels, db.dungeonLevels = false, false end
    for k, v in pairs(DEFAULTS) do
        if db[k] == nil then db[k] = DeepCopy(v) end
    end
    db.dbVersion = DB_VERSION
    JAGMapDB, ns.db = db, db
    db.fog = nil        -- 0.2's fog setting
    db.tint = nil       -- 0.3's tint setting
    if db.detail ~= "zones" and db.detail ~= "all" then db.detail = "zones" end
    db.sea = nil        -- the sea test toggle (crisp is now always on)
    -- Per character: zones this character has stood in (Map/Zones.lua), [area ID] = true.
    local char = type(JAGMapCharDB) == "table" and JAGMapCharDB or {}
    char.zones = type(char.zones) == "table" and char.zones or {}
    char.fog = nil      -- 0.2's per-cell fog
    -- Per character: explored-area overlays revealed (Map/Explore.lua), [uiMap] = { [first file ID] = true }.
    char.explored = type(char.explored) == "table" and char.explored or {}
    JAGMapCharDB, ns.char = char, char

    local onError = geterrorhandler()
    for _, fn in ipairs(readyCallbacks) do xpcall(fn, onError) end
    readyCallbacks = {}
end)
