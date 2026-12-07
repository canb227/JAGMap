-- The zoom stages, in one place: where each layer starts fading in, as a zoom level (the view's zoom over its
-- fully-zoomed-out zoom, View.Level), and where it's fully in (by default its start times SPAN). Both are saved
-- (JAGMapDB.fades, JAGMapDB.fadeEnds) and can be tuned on the map (Map/Tune.lua, /jagmap tune).
--   zones:      each zone's own map, once a continent about fills the window, as the game's map changes over;
--   detail:     the client's minimap tiles, covering the zone maps (a long fade: the zone maps hand over
--               gradually). Hover highlights fade out as the detail comes in (Map/Hover.lua).
local _, ns = ...
local S = {}
ns.Stages = S

S.ORDER = { "zones", "detail" }
S.NAMES = { zones = "Zone maps", detail = "Minimap detail" }
S.DEFAULT = { zones = 1.69, detail = 13.3 }
S.SPAN = { zones = 1.43, detail = 2.856 }      -- (detail: fully in at 37.98)

local function Smooth(a, b, x)
    if x <= a then return 0 end
    if x >= b then return 1 end
    local t = (x - a) / (b - a)
    return t * t * (3 - 2 * t)
end

function S.Start(stage)
    local v = ns.db and ns.db.fades and ns.db.fades[stage]
    return type(v) == "number" and v > 0 and v or S.DEFAULT[stage]
end

-- Where a stage is fully in: its saved end, else start x SPAN; always a little past the start.
function S.Full(stage)
    local start = S.Start(stage)
    local v = ns.db and ns.db.fadeEnds and ns.db.fadeEnds[stage]
    local full = type(v) == "number" and v or start * S.SPAN[stage]
    return math.max(full, start * 1.01)
end

-- How far in a stage's layer is at a zoom level: 0 (not yet) to 1 (fully in), eased.
function S.Alpha(stage, level)
    return Smooth(S.Start(stage), S.Full(stage), level)
end

-- which: "start" (default) or "full".
function S.Set(stage, level, which)
    local key = which == "full" and "fadeEnds" or "fades"
    ns.db[key] = type(ns.db[key]) == "table" and ns.db[key] or {}
    ns.db[key][stage] = level
    if ns.View then ns.View.Refresh() end
end

function S.Reset()
    ns.db.fades, ns.db.fadeEnds = {}, {}
    if ns.View then ns.View.Refresh() end
end
