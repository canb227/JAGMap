-- Guildmates and friends by zone: everyone online in your guild or on your friends lists (Map/Friends.lua) whose
-- exact place we don't have (they run neither JAGMap nor a sharing OpenMap, so Map/Share.lua hears nothing from
-- them) shows as a badge on the zone the game says they're in, with a count; hovering it lists them under Guild
-- and Friends (class-coloured, with level). Those in your group or sharing their place are left to Map/Group.lua's
-- dots. Zones are matched by name (the roster and friends lists give the zone's localized name, as C_Map.GetMapInfo
-- names the zone's map); a dungeon or a place without a zone map of ours shows nothing. The badge sits at the
-- zone's label spot (Data/Zones.lua labels), a little below the label when Labels are on, and shrinks zoomed out
-- like the quest markers.
local _, ns = ...
local GZ = {}
ns.ZoneBadges = GZ

local ROSTER_EVERY = 30         -- seconds between asking the server for a fresh roster while the map is open
local SCAN_EVERY = 5            -- seconds between reading the roster (also on GUILD_ROSTER_UPDATE)
local LIST_MAX = 25             -- names in a badge's tooltip
local SIZE = 20
local LABEL_GAP = 16            -- pixels below the zone's label when Labels are on

local layer
local badges, count = {}, 0
local zoneByName                -- localized zone name -> { cx, cy, name }
local nextAsk, nextScan, dirty = 0, 0, true
local lastScale
local stats = { online = 0, placed = 0, unplaced = 0 }

local function ClassColor(class)
    if not class or ns.IsSecret(class) then return 1, 1, 1 end
    local c = (C_ClassColor and C_ClassColor.GetClassColor(class)) or (RAID_CLASS_COLORS and RAID_CLASS_COLORS[class])
    if c then return c.r, c.g, c.b end
    return 1, 1, 1
end

local function Clean(v) if v ~= nil and not ns.IsSecret(v) then return v end end

-- Zone name -> its label spot on the canvas. Built once the layout is ready.
local function Zones()
    if zoneByName then return zoneByName end
    local P = ns.Projection
    if not P.ready then return nil end
    local t = {}
    for inst, d in pairs(ns.ZoneData) do
        local c = P.byInstance[inst]
        if c and d.labels then
            for _, z in ipairs(d.zones) do
                local spot = d.labels[z.area]
                if spot then
                    local info = C_Map.GetMapInfo(z.uiMap)
                    local name = info and Clean(info.name) or z.name
                    local e = { cx = c.gx0 + (spot[1] + 0.5) / 16 * c.tileW, cy = c.gy0 + (spot[2] + 0.5) / 16 * c.tileH,
                        name = name }
                    t[name] = t[name] or e
                    t[z.name] = t[z.name] or e              -- (the English name too, in case the roster gives it)
                end
            end
        end
    end
    zoneByName = t
    return t
end

-- One section of a badge's tooltip: a grey heading, then names (class-coloured) and levels.
local function Section(title, people, shown)
    if #people == 0 then return shown end
    GameTooltip:AddLine(title, 0.6, 0.6, 0.6)
    for i, m in ipairs(people) do
        if shown >= LIST_MAX then
            GameTooltip:AddLine(ns.Format("  ... and %d more", #people - i + 1), 0.6, 0.6, 0.6)
            return shown
        end
        shown = shown + 1
        local r, g, b = ClassColor(m.class)
        GameTooltip:AddDoubleLine("  " .. m.name, m.level and ((LEVEL or "Level") .. " " .. m.level) or "",
            r, g, b, 0.8, 0.8, 0.8)
    end
    return shown
end

local function OnEnter(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(self.zone, 1, 0.82, 0)
    local shown = Section(GUILD or "Guild", self.guild, 0)
    Section(FRIENDS or "Friends", self.friends, shown)
    GameTooltip:Show()
end

local function OnLeave(self)
    if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
end

local function Badge(i)
    local b = badges[i]
    if b then return b end
    b = CreateFrame("Frame", nil, layer)
    b:SetSize(SIZE, SIZE)
    b.icon = b:CreateTexture(nil, "ARTWORK")
    b.icon:SetAllPoints()
    if ns.HasAtlas("socialqueuing-icon-group") then
        b.icon:SetAtlas("socialqueuing-icon-group")
    else
        b.icon:SetTexture("Interface\\FriendsFrame\\UI-Toast-FriendOnlineIcon")
    end
    b.count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
    b.count:SetPoint("BOTTOMRIGHT", 4, -2)
    ns.Pins.HoverOnly(b)
    b:SetScript("OnEnter", OnEnter)
    b:SetScript("OnLeave", OnLeave)
    badges[i] = b
    return b
end

local function ByName(a, b) return a.name < b.name end

-- Guildmates (the guild roster) and friends (Map/Friends.lua) online, by zone, less those placed exactly (Map/Share.lua)
-- or in your group. Someone both in your guild and a friend is listed with the guild.
local function Scan()
    count = 0
    stats.online, stats.placed, stats.unplaced = 0, 0, 0
    local zones = Zones()
    if not zones then return end
    local skip = {}
    for name in pairs(ns.Share.Peers()) do skip[name] = true end
    local me = Clean(UnitName("player"))
    if me then skip[me] = true end
    local byZone, order = {}, {}
    local function Add(name, zone, class, level, kind)
        if skip[name] then return end
        local grouped = UnitInParty and Clean(UnitInParty(name)) or (UnitInRaid and Clean(UnitInRaid(name)))
        if grouped then return end
        skip[name] = true
        stats.online = stats.online + 1
        local z = type(zone) == "string" and zones[zone]
        if not z then stats.unplaced = stats.unplaced + 1 return end
        local e = byZone[z]
        if not e then
            e = { guild = {}, friends = {} }
            byZone[z] = e
            order[#order + 1] = z
        end
        local lv = Clean(level)
        table.insert(e[kind], { name = name, class = Clean(class), level = type(lv) == "number" and lv > 0 and lv or nil })
        stats.placed = stats.placed + 1
    end
    if ns.db.guildMembers ~= false and IsInGuild() and GetGuildRosterInfo then
        local mine = Clean(UnitGUID("player"))
        for i = 1, Clean(GetNumGuildMembers()) or 0 do
            local full, _, _, level, _, zone, _, _, online, _, class, _, _, _, _, _, guid = GetGuildRosterInfo(i)
            full, zone, online, guid = Clean(full), Clean(zone), Clean(online), Clean(guid)
            local name = type(full) == "string" and (Ambiguate and Ambiguate(full, "short") or full:match("^[^-]+") or full)
            if name and guid and guid == mine then
                skip[name] = true
                ns.Share.SetSelfName(name)                  -- (so our own OpenMap echo isn't a guildmate)
            elseif online and name then
                Add(name, zone, class, level, "guild")
            end
        end
    end
    for name, f in pairs(ns.Friends.online) do Add(name, f.zone, f.class, f.level, "friends") end
    for _, z in ipairs(order) do
        local e = byZone[z]
        table.sort(e.guild, ByName)
        table.sort(e.friends, ByName)
        count = count + 1
        local b = Badge(count)
        local n = #e.guild + #e.friends
        b.cx, b.cy, b.zone, b.guild, b.friends, b.hidden = z.cx, z.cy, z.name, e.guild, e.friends, nil
        b.count:SetText(n > 1 and n or "")
    end
    for i = count + 1, #badges do
        badges[i].hidden = true
        badges[i]:Hide()
    end
end

function GZ.Init()
    layer = ns.Pins.Group(5)
    ns.db.diag.zoneBadges = stats
    local function Dirty() dirty = true end
    ns.On("GUILD_ROSTER_UPDATE", Dirty)
    pcall(ns.On, "FRIENDLIST_UPDATE", Dirty)
    pcall(ns.On, "BN_FRIEND_INFO_CHANGED", Dirty)
end

function GZ.Refresh() dirty = true end

function GZ.Update(viewChanged)
    local now = GetTime()
    if now >= nextAsk then
        nextAsk = now + ROSTER_EVERY
        if IsInGuild() and C_GuildInfo and C_GuildInfo.GuildRoster then pcall(C_GuildInfo.GuildRoster) end
    end
    if dirty or now >= nextScan then
        dirty, nextScan = false, now + SCAN_EVERY
        Scan()
        viewChanged = true
    end
    local scale = ns.Quests.MarkerScale(ns.View.Level()) * ns.IconScale("sizeGuild")
    if scale ~= lastScale then lastScale, viewChanged = scale, true end
    if viewChanged then
        local oy = ns.db.labels and LABEL_GAP or 0
        for i = 1, count do
            local b = badges[i]
            if b:GetScale() ~= scale then b:SetScale(scale) end
            b.oy = oy
            ns.Pins.Place(b)
        end
    end
end

function GZ.Count() return count end
function GZ.Badge(i) return badges[i] end
