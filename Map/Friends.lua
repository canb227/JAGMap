-- Friends online: your friends list (C_FriendList) and Battle.net friends playing this game (same project, same
-- faction: the game keeps the factions apart, so the other one's places aren't ours to show). For each, where the
-- game says they are (their zone's name) and how to reach them: a whisper (friends list) or Battle.net game data
-- (Battle.net friends). Map/Share.lua uses this to swap places with friends who run JAGMap; Map/ZoneBadges.lua
-- shows the rest by zone. Kept current from the game's friend events, read at most every couple of seconds.
local _, ns = ...
local F = {}
ns.Friends = F

local SCAN_EVERY = 2            -- seconds between reads while something changed
local ASK_EVERY = 60            -- seconds between asking the server for a fresh friends list

F.online = {}                   -- short name -> { name, class (file, e.g. "MAGE"), level, zone, whisper = target | bn = id }
local byAccount = {}            -- Battle.net game account ID -> short name
local dirty, nextScan, nextAsk = true, 0, 0
local classFile                 -- localized class name -> class file
local stats = { list = 0, bnet = 0 }
local onNew                     -- called with a short name for each friend just come online

local function Clean(v) if v ~= nil and not ns.IsSecret(v) then return v end end

local function Short(name)
    return Ambiguate and Ambiguate(name, "short") or name:match("^[^-]+") or name
end

local function ClassFile(localized)
    if type(localized) ~= "string" then return nil end
    if not classFile then
        classFile = {}
        for _, t in ipairs({ LOCALIZED_CLASS_NAMES_MALE or {}, LOCALIZED_CLASS_NAMES_FEMALE or {} }) do
            for file, name in pairs(t) do classFile[name] = file end
        end
    end
    return classFile[localized] or (localized:match("^%u+$") and localized) or nil
end

local function Level(v)
    v = tonumber(Clean(v))
    return v and v > 0 and v or nil
end

local function ScanList(out)
    if not (C_FriendList and C_FriendList.GetNumFriends and C_FriendList.GetFriendInfoByIndex) then return end
    for i = 1, Clean(C_FriendList.GetNumFriends()) or 0 do
        local f = C_FriendList.GetFriendInfoByIndex(i)
        local name = type(f) == "table" and Clean(f.connected) and Clean(f.name)
        if type(name) == "string" and name ~= "" then
            out[Short(name)] = { name = Short(name), class = ClassFile(Clean(f.className)), level = Level(f.level),
                zone = Clean(f.area), whisper = name }
            stats.list = stats.list + 1
        end
    end
end

local function ScanBattleNet(out)
    if not (BNGetNumFriends and C_BattleNet and C_BattleNet.GetFriendAccountInfo) then return end
    local mine = Clean(UnitFactionGroup("player"))
    for i = 1, Clean(BNGetNumFriends()) or 0 do
        local a = C_BattleNet.GetFriendAccountInfo(i)
        local g = type(a) == "table" and a.gameAccountInfo
        if type(g) == "table" and Clean(g.isOnline) and Clean(g.clientProgram) == (BNET_CLIENT_WOW or "WoW")
            and (not WOW_PROJECT_ID or Clean(g.wowProjectID) == WOW_PROJECT_ID)
            and mine and Clean(g.factionName) == mine then
            local name, id = Clean(g.characterName), Clean(g.gameAccountID)
            if type(name) == "string" and name ~= "" and id then
                local short = Short(name)
                local f = out[short] or { name = short }
                f.class = f.class or ClassFile(Clean(g.className))
                f.level = f.level or Level(g.characterLevel)
                f.zone = f.zone or Clean(g.areaName)
                f.bn = id                                   -- (reaches any realm: preferred over a whisper)
                out[short] = f
                byAccount[id] = short
                stats.bnet = stats.bnet + 1
            end
        end
    end
end

local function Scan()
    local before = F.online
    local now = {}
    wipe(byAccount)
    stats.list, stats.bnet = 0, 0
    for _, scan in ipairs({ ScanList, ScanBattleNet }) do
        local ok, err = pcall(scan, now)
        if not ok then ns.Break("friends", err) end
    end
    local me = Clean(UnitName("player"))
    if me then now[me] = nil end
    F.online = now
    if onNew then
        for name in pairs(now) do
            if not before[name] then onNew(name) end
        end
    end
end

-- Online friend by short name, or nil.
function F.Get(name) return F.online[name] end

-- The friend behind a Battle.net game account (BN_CHAT_MSG_ADDON's sender), or nil.
function F.ByAccount(id) return byAccount[id] end

-- Called with each friend's short name as they come online (and for everyone online at the first read).
function F.OnNew(fn) onNew = fn end

function F.Tick()
    local now = GetTime()
    if now >= nextAsk then
        nextAsk = now + ASK_EVERY
        if C_FriendList and C_FriendList.ShowFriends then pcall(C_FriendList.ShowFriends) end
    end
    if dirty and now >= nextScan then
        dirty, nextScan = false, now + SCAN_EVERY
        Scan()
    end
end

function F.Start()
    ns.db.diag.friends = stats
    local function Dirty() dirty = true end
    for _, e in ipairs({ "FRIENDLIST_UPDATE", "BN_FRIEND_INFO_CHANGED", "BN_FRIEND_ACCOUNT_ONLINE",
        "BN_FRIEND_ACCOUNT_OFFLINE", "BN_CONNECTED" }) do
        pcall(ns.On, e, Dirty)
    end
end
