-- Namespace, printing and secret-safe helpers. Loaded first; everything else hangs off `ns`.
local addonName, ns = ...

ns.name = addonName
local GetMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
ns.version = GetMeta(addonName, "Version") or "dev"
if ns.version:find("^@") then ns.version = "dev" end  -- unpackaged checkout: the packager fills @project-version@

local issecret = issecretvalue
function ns.IsSecret(v)
    return issecret ~= nil and issecret(v) == true
end

-- string.format that never throws: secrets become "<secret>", non-numbers go through tostring.
function ns.Format(fmt, ...)
    local n = select("#", ...)
    if n == 0 then return fmt end
    local args = { ... }
    for i = 1, n do
        local v = args[i]
        if ns.IsSecret(v) then args[i] = "<secret>"
        elseif type(v) ~= "number" then args[i] = tostring(v) end
    end
    local ok, s = pcall(string.format, fmt, unpack(args, 1, n))
    if ok then return s end
    return fmt .. " [format error: " .. tostring(s) .. "]"
end

function ns.HasAtlas(name)
    return name ~= nil and C_Texture ~= nil and C_Texture.GetAtlasInfo(name) ~= nil
end

local PREFIX = "|cff66ccffJAGMap|r: "
function ns.Print(fmt, ...)
    print(PREFIX .. ns.Format(fmt, ...))
end

-- Turns a feature off for the session after its first error, with one line in chat and a note in the
-- SavedVariables, instead of an error every frame.
-- An icon size multiplier from the Advanced Options (ns.db.sizeDungeons, sizeFlights, sizeGuild, sizeQuests, ...).
function ns.IconScale(key)
    local v = ns.db and ns.db[key]
    return type(v) == "number" and math.max(0.25, math.min(3, v)) or 1
end

ns.broken = {}
function ns.Break(feature, err)
    if ns.broken[feature] then return end
    ns.broken[feature] = tostring(err)
    ns.Print("%s turned off for this session: %s", feature, err)
    if ns.db then
        ns.db.diag.errors = ns.db.diag.errors or {}
        ns.db.diag.errors[feature] = tostring(err)
    end
end
