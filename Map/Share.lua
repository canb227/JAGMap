-- Guildmates' and friends' positions. The game only places party and raid members, so each JAGMap user tells
-- the guild where they are over the guild addon channel, and their friends who run JAGMap by whisper (friends
-- list) or Battle.net game data (Battle.net friends, Map/Friends.lua): every few seconds while moving, a heartbeat
-- while standing still, and a "hidden" note on entering an instance. Friends who run JAGMap are found by a
-- hello ("H,<token>", answered "h,<token>") sent to each friend as they come online; places are only taken from
-- the guild channel and from friends. Runs whether or not the map is open; /jagmap share turns sending to the
-- guild off, /jagmap sharefriends sending to friends (you still see others).
--
-- OpenMap's guildmates are heard too: OpenMap (v0.8.x) users who turn on its "Share where you are" send
-- "L1\t<uiMapID>\t<x>\t<y>\t<CLASS>\t<level>" (x, y on that zone's map, 0..1) under prefix "OpenMapLoc" to the
-- guild every 10 s while moving and every 60 s standing still, and "L0" when they stop. Addon message prefixes
-- are per client, not per addon, so registering theirs is all it takes: OpenMap needn't be installed here. We
-- only listen: nothing of ours is sent under their prefix.
--
-- Message (prefix "JAGMap"): "1,<instance>,<world x>,<world y>,<CLASS>,<token>" in whole yards, or "1,-,<token>"
-- when hidden. The token is random per session: the guild channel echoes our own messages back, and the sender
-- name can't be trusted to match UnitName (Forever's last names), so a message with our token is ours.
local _, ns = ...
local S = {}
ns.Share = S

local PREFIX = "JAGMap"
local FORMAT = "1"
local TICK = 1                  -- seconds between checks
local SEND_EVERY = 3            -- at most this often while moving
local MOVE_YARDS = 5            -- what counts as moving
local HEARTBEAT = 20            -- resend this often while standing still
local EXPIRE = 50               -- forget a guildmate not heard from in this long
local OPENMAP_PREFIX = "OpenMapLoc"
local OPENMAP_EXPIRE = 150      -- (OpenMap's own: it sends every 60 s standing still)
local SELF_YARDS = 15           -- an OpenMap place this close to ours, same class: our own echo (we run it too)

S.peers = {}                    -- short name -> { inst, wx, wy, class, seen, expire, via ("openmap" or nil), level }
local selfNames = {}            -- names we go by in the guild (UnitName; the roster's, Map/ZoneBadges.lua)
local TOKEN_CHARS = "abcdefghijklmnopqrstuvwxyz0123456789"
local token = ""
for _ = 1, 8 do
    local k = math.random(1, #TOKEN_CHARS)
    token = token .. TOKEN_CHARS:sub(k, k)
end
S.token = token
local last = { sent = 0 }       -- what we last sent: inst, wx, wy (nil when hidden), sent time
local stats = { sent = 0, received = 0, results = {}, secret = 0, friendSent = 0, friendsKnown = 0 }
local MAX_FRIENDS = 20          -- friends sent to, at most (each send is its own message)
local knownFriends = {}         -- short name -> true: friends heard from under our prefix (they run JAGMap)
local hellos = {}               -- friends still to say hello to, a few a tick (the game throttles bursts)
local HELLOS_PER_TICK = 3

local function Result(result)
    local key = tostring(result)
    stats.results[key] = (stats.results[key] or 0) + 1
    return result == nil or result == 0 or result == true      -- 0: Enum.SendAddonMessageResult.Success
end

local function Send(text)
    stats.sent = stats.sent + 1
    return Result(C_ChatInfo.SendAddonMessage(PREFIX, text, "GUILD"))
end

-- To one friend: Battle.net game data when they're a Battle.net friend (any realm), else a whisper.
local function ToFriend(name, text)
    local f = ns.Friends.Get(name)
    if not f then return false end
    stats.friendSent = stats.friendSent + 1
    if f.bn and BNSendGameData then
        return Result(select(2, pcall(BNSendGameData, f.bn, PREFIX, text)))
    elseif f.whisper then
        return Result(C_ChatInfo.SendAddonMessage(PREFIX, text, "WHISPER", f.whisper))
    end
    return false
end

-- Send a place (or the hidden note) to the guild and to friends who run JAGMap, as each is turned on.
local function Broadcast(text)
    local any = false
    local guild = ns.db.shareGuild and IsInGuild()
    if guild then any = Send(text) or any end
    if ns.db.shareFriends ~= false then
        local n = 0
        for name in pairs(knownFriends) do
            if ns.Friends.Get(name) and n < MAX_FRIENDS then
                n = n + 1
                any = ToFriend(name, text) or any
            end
        end
    end
    return any
end

local function Sharing()
    return (ns.db.shareGuild and IsInGuild()) or (ns.db.shareFriends ~= false and next(knownFriends) ~= nil)
end

local function Tick()
    ns.Friends.Tick()
    for _ = 1, HELLOS_PER_TICK do
        local name = table.remove(hellos)
        if not name then break end
        ToFriend(name, "H," .. token)
    end
    if not Sharing() then return end
    local now = GetTime()
    local inst, wx, wy = ns.Projection.PlayerWorld()
    if not inst then
        if last.inst and Broadcast(FORMAT .. ",-," .. token) then last.inst, last.sent = nil, now end
        return
    end
    wx, wy = math.floor(wx + 0.5), math.floor(wy + 0.5)
    local moved = last.inst ~= inst or not last.wx
        or (wx - last.wx) ^ 2 + (wy - last.wy) ^ 2 >= MOVE_YARDS * MOVE_YARDS
    if (moved and now - last.sent >= SEND_EVERY) or now - last.sent >= HEARTBEAT then
        local _, class = UnitClass("player")
        if ns.IsSecret(class) or not class then class = "" end
        if Broadcast(ns.Format("%s,%d,%d,%d,%s,%s", FORMAT, inst, wx, wy, class, token)) then
            last.inst, last.wx, last.wy, last.sent = inst, wx, wy, now
        end
    end
end

local me

-- An OpenMap place: L1 (where they are) or L0 (stopped sharing).
local function OnOpenMap(text, name)
    local kind, m, x, y, class, level = strsplit("\t", text)
    if kind == "L0" then
        if S.peers[name] and S.peers[name].via == "openmap" then S.peers[name] = nil end
        return
    end
    if kind ~= "L1" then return end
    m, x, y = tonumber(m), tonumber(x), tonumber(y)
    if not (m and x and y) or x < 0 or x > 1 or y < 0 or y > 1 then return end
    local inst, world = C_Map.GetWorldPosFromMapPos(m, CreateVector2D(x, y))
    if not world or ns.IsSecret(inst) then return end
    local wx, wy = world:GetXY()
    if ns.IsSecret(wx) or ns.IsSecret(wy) then return end
    class = class and class:match("^%u+$")
    local pi, px, py = ns.Projection.PlayerWorld()
    if pi == inst and (wx - px) ^ 2 + (wy - py) ^ 2 < SELF_YARDS * SELF_YARDS then
        local _, mine = UnitClass("player")
        if not ns.IsSecret(mine) and mine == class then stats.ownOpenMap = (stats.ownOpenMap or 0) + 1 return end
    end
    local p = S.peers[name]
    if p and not p.via and GetTime() - p.seen < EXPIRE then return end     -- (they run JAGMap too: ours is fresher)
    stats.openmap = (stats.openmap or 0) + 1
    S.peers[name] = { inst = inst, wx = wx, wy = wy, class = class, level = tonumber(level), seen = GetTime(),
        expire = OPENMAP_EXPIRE, via = "openmap", guild = true }
end

-- A message under our prefix from `name`: from the guild channel (guild true) or from a friend.
local function OnJAGMap(text, name, guild)
    local format, a, b, c, class, from = strsplit(",", text)
    if (format == "H" or format == "h") and not guild then
        if a == token then return end
        if not knownFriends[name] then knownFriends[name] = true stats.friendsKnown = stats.friendsKnown + 1 end
        if format == "H" then ToFriend(name, "h," .. token) end
        last.sent = 0                                   -- (they hear where we are at the next tick)
        return
    end
    if format ~= FORMAT then return end
    if (a == "-" and b == token) or from == token then stats.own = (stats.own or 0) + 1 return end
    if not guild and not knownFriends[name] then knownFriends[name] = true stats.friendsKnown = stats.friendsKnown + 1 end
    stats.received = stats.received + 1
    if a == "-" then S.peers[name] = nil return end
    local inst, wx, wy = tonumber(a), tonumber(b), tonumber(c)
    if not (inst and wx and wy) then return end
    local old = S.peers[name]
    S.peers[name] = { inst = inst, wx = wx, wy = wy, class = class ~= "" and class or nil, seen = GetTime(),
        guild = guild or (old and old.guild and GetTime() - old.seen < EXPIRE) or nil, friend = not guild or nil }
end

local function Short(sender) return Ambiguate and Ambiguate(sender, "short") or sender:match("^[^-]+") or sender end

local function OnMessage(_, prefix, text, channel, sender)
    if ns.IsSecret(prefix) or ns.IsSecret(text) or ns.IsSecret(channel) or ns.IsSecret(sender) then
        stats.secret = stats.secret + 1
        return
    end
    if type(text) ~= "string" or type(sender) ~= "string" then return end
    local name = Short(sender)
    me = me or UnitName("player")
    if name == "" or name == me or selfNames[name] then return end
    if channel == "GUILD" then
        if prefix == OPENMAP_PREFIX then OnOpenMap(text, name)
        elseif prefix == PREFIX then OnJAGMap(text, name, true) end
    elseif channel == "WHISPER" and prefix == PREFIX and ns.Friends.Get(name) then
        OnJAGMap(text, name, false)
    end
end

-- Battle.net game data: (prefix, text, channel, sender game account ID).
local function OnBattleNet(_, prefix, text, _, account)
    if ns.IsSecret(prefix) or ns.IsSecret(text) or ns.IsSecret(account) then stats.secret = stats.secret + 1 return end
    if prefix ~= PREFIX or type(text) ~= "string" then return end
    local name = ns.Friends.ByAccount(account)
    if name then OnJAGMap(text, name, false) end
end

-- A name we go by in the guild roster (Forever's names: the roster's can differ from UnitName).
function S.SetSelfName(name)
    if type(name) == "string" and name ~= "" then
        selfNames[name] = true
        if S.peers[name] then S.peers[name] = nil end
    end
end

-- Guildmates and friends heard from recently: name -> peer.
function S.Peers()
    local now = GetTime()
    for name, p in pairs(S.peers) do
        if now - p.seen > (p.expire or EXPIRE) then S.peers[name] = nil end
    end
    return S.peers
end

function S.Start()
    if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then return end
    if C_ChatInfo.RegisterAddonMessagePrefix then
        C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
        pcall(C_ChatInfo.RegisterAddonMessagePrefix, OPENMAP_PREFIX)    -- (fails harmlessly if OpenMap did first)
    end
    ns.db.diag.share = stats
    ns.On("CHAT_MSG_ADDON", OnMessage)
    pcall(ns.On, "BN_CHAT_MSG_ADDON", OnBattleNet)
    ns.Friends.Start()
    ns.Friends.OnNew(function(name) hellos[#hellos + 1] = name end)
    C_Timer.NewTicker(TICK, function()
        if ns.broken.share then return end
        local ok, err = pcall(Tick)
        if not ok then ns.Break("share", err) end
    end)
end
