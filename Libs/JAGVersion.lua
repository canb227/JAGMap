-- JAGVersion: tells players of Just A Good addons when a newer version of one they run exists.
--
-- Embedded, identical, in every JAG addon (Libs/JAGVersion.lua, listed first in the .toc). The copy with the
-- highest MINOR wins: an older or equal copy only registers its addon with the one already loaded, a newer copy
-- takes the shared state over and replaces the functions. Events and timers always call through `lib`, so the
-- winner's code is the code that runs, whichever addon loaded first.
--
-- Addons can't go online, so copies compare notes over the guild and group addon channels (prefix "JAGVer"):
--   "A,<token>,<Addon>=<version>;<Addon>=<version>..."   announce: on login (guild, group) and on joining a group
--   "R,<token>,<Addon>=<version>;..."                    reply: to an announce that showed an older version than ours
-- A reply never draws a reply. Repliers wait 1-4 s at random and stand down if someone else's reply on that channel
-- already covered what the announcer was missing. Every message is self-contained (one or more under 250 bytes).
-- The token is random per session: the guild channel echoes our own messages back, and the sender name can't be
-- trusted to match UnitName (Forever's last names). Versions come from each addon's .toc (## Version, filled in
-- by the packager); an unpackaged checkout ("@project-version@", "dev") is neither announced nor compared.
--
-- When a peer reports a newer version of an addon we run, one chat line per addon per session:
--   "Just A Good Map: version 0.6.1 is available (you have 0.6.0-beta4)."
-- That line is the only chat output JAG addons make on their own.
local addonName = ...
local MINOR = 1

local lib = _G.JAGVersion
if not lib or (lib.minor or 0) < MINOR then
    lib = lib or {}
    _G.JAGVersion = lib
    lib.minor = MINOR

    local PREFIX = "JAGVer"
    local CHUNK = 240               -- bytes of "<Addon>=<version>" pairs per message
    local MAX_PAIRS = 16            -- more in one message than this: not ours, ignore it
    local SEND_GAP = 1              -- seconds between our messages (the game throttles bursts)
    local LOGIN_DELAY = 10          -- after login, before the first announce (the guild channel comes up late)
    local ANNOUNCE_EVERY = 60       -- at most one announce per channel this often
    local REPLY_EVERY = 30          -- at most one reply per channel this often
    local GROUP_DEBOUNCE = 3        -- roster updates come in bursts

    lib.addons = lib.addons or {}   -- addon folder name -> { version = string or nil, title = string }
    lib.told = lib.told or {}       -- addon -> version already shown in chat this session
    lib.newest = lib.newest or {}   -- addon -> newest version string heard from anyone
    lib.stats = lib.stats or { sent = 0, received = 0, ignored = 0, secret = 0, own = 0, results = {} }
    lib.queue = lib.queue or {}     -- { channel, text } waiting to be sent
    lib.lastAnnounce = lib.lastAnnounce or {}
    lib.lastReply = lib.lastReply or {}
    lib.pending = lib.pending or {} -- channel -> { addon -> our version } a reply we mean to send
    if not lib.token then
        local chars, t = "abcdefghijklmnopqrstuvwxyz0123456789", ""
        for _ = 1, 8 do
            local k = math.random(1, #chars)
            t = t .. chars:sub(k, k)
        end
        lib.token = t
    end

    local function Secret(v) return issecretvalue ~= nil and issecretvalue(v) == true end
    local GetMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata

    -- "0.6.0-beta4" -> { 0, 6, 0, 0, rank, n }; nil if it isn't a version. Release beats rc beats beta beats alpha.
    local RANK = { alpha = 1, a = 1, beta = 2, b = 2, rc = 3 }
    function lib.Parse(v)
        if type(v) ~= "string" or #v > 32 then return nil end
        local nums, pre = v:match("^[vV]?(%d+[%.%d]*)(.*)$")
        if not nums or nums:find("%.%.") or nums:find("%.$") then return nil end
        local out, i = {}, 0
        for part in nums:gmatch("%d+") do
            i = i + 1
            if i > 4 then return nil end
            out[i] = tonumber(part)
        end
        for k = i + 1, 4 do out[k] = 0 end
        if pre == "" then
            out[5], out[6] = 4, 0
        else
            local word, n = pre:lower():match("^[%-%.]?(%a+)%.?(%d*)$")
            if not word or not RANK[word] then return nil end
            out[5], out[6] = RANK[word], tonumber(n) or 0
        end
        return out
    end

    -- -1, 0, 1 like a < b, a == b, a > b; nil if either isn't a version.
    function lib.Compare(a, b)
        local x, y = lib.Parse(a), lib.Parse(b)
        if not (x and y) then return nil end
        for k = 1, 6 do
            if x[k] ~= y[k] then return x[k] < y[k] and -1 or 1 end
        end
        return 0
    end

    function lib.Register(name)
        if type(name) ~= "string" or lib.addons[name] then return end
        local version = GetMeta and GetMeta(name, "Version")
        if not lib.Parse(version) then version = nil end   -- unpackaged checkout: nothing to compare
        local title = GetMeta and GetMeta(name, "Title")
        if type(title) ~= "string" or title == "" then title = name end
        lib.addons[name] = { version = version, title = title:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") }
    end

    -- Our addons and versions, sorted by name, as "<Addon>=<version>" pairs.
    local function Pairs()
        local list = {}
        for name, a in pairs(lib.addons) do
            if a.version then list[#list + 1] = name .. "=" .. a.version end
        end
        table.sort(list)
        return list
    end

    function lib.Pump()
        lib.pumping = nil
        local m = table.remove(lib.queue, 1)
        if not m then return end
        if InCombatLockdown and InCombatLockdown() then
            table.insert(lib.queue, 1, m)
            lib.waitCombat = true                           -- PLAYER_REGEN_ENABLED starts the pump again
            return
        end
        lib.stats.sent = lib.stats.sent + 1
        local ok, result = pcall(C_ChatInfo.SendAddonMessage, PREFIX, m.text, m.channel)
        local key = tostring(ok and result)
        lib.stats.results[key] = (lib.stats.results[key] or 0) + 1
        local sent = ok and (result == nil or result == 0 or result == true)   -- 0: Enum.SendAddonMessageResult.Success
        if not sent then
            m.tries = (m.tries or 0) + 1
            if m.tries < 3 then lib.queue[#lib.queue + 1] = m end   -- try again later, twice at most
        end
        if #lib.queue > 0 then
            lib.pumping = true
            C_Timer.After(sent and SEND_GAP or 10, function() lib.Pump() end)
        end
    end

    local function Send(kind, channel, list)
        local head = kind .. "," .. lib.token .. ","
        local body = ""
        for _, pair in ipairs(list) do
            if body ~= "" and #body + 1 + #pair > CHUNK then
                lib.queue[#lib.queue + 1] = { channel = channel, text = head .. body }
                body = ""
            end
            body = body == "" and pair or (body .. ";" .. pair)
        end
        if body ~= "" then lib.queue[#lib.queue + 1] = { channel = channel, text = head .. body } end
        if not lib.pumping then
            lib.pumping = true
            C_Timer.After(0, function() lib.Pump() end)
        end
    end

    local function GroupChannel()
        if LE_PARTY_CATEGORY_INSTANCE and IsInGroup and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then return "INSTANCE_CHAT" end
        if IsInRaid and IsInRaid() then return "RAID" end
        if IsInGroup and IsInGroup() then return "PARTY" end
    end

    function lib.Announce(channel)
        if not channel then return end
        local now = GetTime()
        if lib.lastAnnounce[channel] and now - lib.lastAnnounce[channel] < ANNOUNCE_EVERY then return end
        local list = Pairs()
        if #list == 0 then return end
        lib.lastAnnounce[channel] = now
        Send("A", channel, list)
    end

    function lib.AnnounceAll()
        if IsInGuild and IsInGuild() then lib.Announce("GUILD") end
        lib.Announce(GroupChannel())
    end

    -- A peer's version of one of our addons: the chat line, once per addon per session, if theirs is newer.
    local function Heard(name, version)
        local a = lib.addons[name]
        if not a then return end
        if not lib.newest[name] or lib.Compare(version, lib.newest[name]) == 1 then lib.newest[name] = version end
        if a.version and not lib.told[name] and lib.Compare(version, a.version) == 1 then
            lib.told[name] = version
            print(("|cff66ccff%s|r: version %s is available (you have %s)."):format(a.title, version, a.version))
        end
    end

    function lib.Reply(channel)
        local want = lib.pending[channel]
        lib.pending[channel] = nil
        if not want or not next(want) then return end
        local now = GetTime()
        if lib.lastReply[channel] and now - lib.lastReply[channel] < REPLY_EVERY then return end
        lib.lastReply[channel] = now
        Send("R", channel, Pairs())
    end

    -- (prefix, text, channel, sender) of CHAT_MSG_ADDON. Anything that doesn't parse is dropped whole.
    function lib.OnMessage(prefix, text, channel, sender)
        if Secret(prefix) or Secret(text) or Secret(channel) or Secret(sender) then
            lib.stats.secret = lib.stats.secret + 1
            return
        end
        if prefix ~= PREFIX then return end
        if channel ~= "GUILD" and channel ~= "PARTY" and channel ~= "RAID" and channel ~= "INSTANCE_CHAT" then return end
        if type(text) ~= "string" or #text > 255 then lib.stats.ignored = lib.stats.ignored + 1 return end
        local kind, token, body = text:match("^([AR]),(%w+),(.+)$")
        if not kind or #token > 16 then lib.stats.ignored = lib.stats.ignored + 1 return end
        if token == lib.token then lib.stats.own = lib.stats.own + 1 return end
        local heard, n = {}, 0
        for pair in (body .. ";"):gmatch("([^;]*);") do
            local name, version = pair:match("^(JAG%w+)=([%w%.%-]+)$")
            n = n + 1
            if not name or #name > 40 or not lib.Parse(version) or n > MAX_PAIRS then
                lib.stats.ignored = lib.stats.ignored + 1
                return
            end
            heard[name] = version
        end
        lib.stats.received = lib.stats.received + 1
        for name, version in pairs(heard) do Heard(name, version) end
        local want = lib.pending[channel]
        if kind == "R" then
            -- someone else answered: stand down for what their reply covers
            if want then
                for name, ours in pairs(want) do
                    if heard[name] and lib.Compare(heard[name], ours) >= 0 then want[name] = nil end
                end
            end
            return
        end
        -- an announce: answer if it shows an older version than ours of something we run
        for name, version in pairs(heard) do
            local a = lib.addons[name]
            if a and a.version and lib.Compare(version, a.version) == -1 then
                if not want then
                    want = {}
                    lib.pending[channel] = want
                    C_Timer.After(1 + math.random() * 3, function() lib.Reply(channel) end)
                end
                want[name] = a.version
            end
        end
    end

    function lib.OnEvent(event, ...)
        if event == "CHAT_MSG_ADDON" then
            lib.OnMessage(...)
        elseif event == "PLAYER_LOGIN" then
            if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then pcall(C_ChatInfo.RegisterAddonMessagePrefix, PREFIX) end
            lib.inGroup = GroupChannel() ~= nil
            C_Timer.After(LOGIN_DELAY, function() lib.AnnounceAll() end)
        elseif event == "GROUP_JOINED" or event == "GROUP_ROSTER_UPDATE" then
            local inGroup = GroupChannel() ~= nil
            local joined = inGroup and (event == "GROUP_JOINED" or not lib.inGroup)
            lib.inGroup = inGroup
            if joined and not lib.groupTimer then
                lib.groupTimer = true
                C_Timer.After(GROUP_DEBOUNCE, function()
                    lib.groupTimer = nil
                    lib.Announce(GroupChannel())
                end)
            end
        elseif event == "PLAYER_REGEN_ENABLED" then
            if lib.waitCombat then
                lib.waitCombat = nil
                if not lib.pumping then lib.pumping = true C_Timer.After(SEND_GAP, function() lib.Pump() end) end
            end
        end
    end

    lib.frame = lib.frame or CreateFrame("Frame")
    lib.frame:UnregisterAllEvents()
    for _, event in ipairs({ "PLAYER_LOGIN", "CHAT_MSG_ADDON", "GROUP_JOINED", "GROUP_ROSTER_UPDATE", "PLAYER_REGEN_ENABLED" }) do
        pcall(lib.frame.RegisterEvent, lib.frame, event)
    end
    lib.frame:SetScript("OnEvent", function(_, event, ...) lib.OnEvent(event, ...) end)
end

lib.Register(addonName)
