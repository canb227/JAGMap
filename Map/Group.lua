-- Party/raid members, guildmates and friends as class-coloured dots, like the game's map. Party and raid positions
-- come from the game (open world only); guildmates and friends from Map/Share.lua (JAGMap's own messages, or
-- OpenMap's), drawn with a ring (green: guild, blue: friend) and only when they aren't in the group already.
-- Hovering a dot names everyone under the cursor, each with where we heard of them (<guild>, <friend, OpenMap>)
-- on the line below. Dots shrink zoomed out, like the quest markers.
local _, ns = ...
local G = {}
ns.Group = G

local POLL = 0.1                -- seconds between position reads
local DOT, GUILD_DOT = 14, 12   -- pixels
local GUILD_RING = { 0.25, 1, 0.35 }
local FRIEND_RING = { 0.35, 0.7, 1 }

local layer
local dots, count = {}, 0
local nextPoll = 0
local stats = { party = 0, guild = 0, hidden = 0 }
local lastScale

local function ClassColor(class)
    if not class or ns.IsSecret(class) then return 1, 1, 1 end
    local c = (C_ClassColor and C_ClassColor.GetClassColor(class)) or (RAID_CLASS_COLORS and RAID_CLASS_COLORS[class])
    if c then return c.r, c.g, c.b end
    return 1, 1, 1
end

local function Atlas(tex, atlas, fallback)
    if ns.HasAtlas(atlas) then tex:SetAtlas(atlas) else tex:SetTexture(fallback) end
end

local function OnEnter(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    local first = true
    for i = 1, count do
        local d = dots[i]
        if d:IsShown() and d:IsMouseOver() then
            -- unit names may be secret: hand them straight to the tooltip
            if d.unit then
                if first then GameTooltip:SetText((UnitName(d.unit))) else GameTooltip:AddLine(UnitName(d.unit), 1, 1, 1) end
            else
                if first then GameTooltip:SetText(d.name) else GameTooltip:AddLine(d.name, 1, 1, 1) end
                local c = d.tagColor
                GameTooltip:AddLine(d.tag, c[1], c[2], c[3])
            end
            first = false
        end
    end
    GameTooltip:Show()
end

local function OnLeave(self)
    if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
end

local function Dot(i)
    local d = dots[i]
    if d then return d end
    d = CreateFrame("Frame", nil, layer)
    if lastScale then d:SetScale(lastScale) end
    d.ring = d:CreateTexture(nil, "ARTWORK", nil, 1)
    d.ring:SetPoint("CENTER")
    Atlas(d.ring, "WhiteCircle-RaidBlips", "Interface\\Minimap\\PartyRaidBlips")
    d.icon = d:CreateTexture(nil, "ARTWORK", nil, 2)
    d.icon:SetPoint("CENTER")
    Atlas(d.icon, "WhiteCircle-RaidBlips", "Interface\\Minimap\\PartyRaidBlips")
    ns.Pins.HoverOnly(d)
    d:SetScript("OnEnter", OnEnter)
    d:SetScript("OnLeave", OnLeave)
    dots[i] = d
    return d
end

local function Use(inst, wx, wy)
    local c = ns.Projection.byInstance[inst]
    if not c then return nil end
    count = count + 1
    local d = Dot(count)
    d.cx, d.cy = ns.Projection.WorldToCanvas(c, wx, wy)
    d.hidden = nil
    return d
end

local function Style(d, size, r, g, b, ring)
    d:SetSize(size, size)
    d.icon:SetSize(size, size)
    d.icon:SetVertexColor(r, g, b)
    if ring then
        d.ring:SetSize(size + 5, size + 5)
        d.ring:SetVertexColor(ring[1], ring[2], ring[3])
        d.ring:Show()
    else
        d.ring:Hide()
    end
end

local function Units()
    if IsInRaid() then return "raid", GetNumGroupMembers() end
    if IsInGroup() then return "party", GetNumSubgroupMembers() end
    return nil, 0
end

-- The group's names, as guildmates' and friends' messages name them: Forever's addon-message sender is
-- "First Last" (a space), while UnitName gives the first name and the last name apart (docs/research/03).
-- inGroup: those full names and first names; groupClass: first name -> class, for a peer whose name came in
-- another form ("First-Last", first name alone).
local inGroup, groupClass = {}, {}
local function InGroup(name, class)
    if inGroup[name] then return true end
    local first = type(name) == "string" and name:match("^([^%s%-]+)")
    return first ~= nil and groupClass[first] ~= nil and (class == nil or groupClass[first] == false or groupClass[first] == class)
end

local function Poll()
    count = 0
    wipe(inGroup)
    wipe(groupClass)
    stats.party, stats.guild, stats.hidden = 0, 0, 0
    local kind, n = Units()
    for i = 1, n do
        local unit = kind .. i
        local isMe = UnitIsUnit(unit, "player")
        if ns.IsSecret(isMe) then isMe = false end
        if not isMe then
            local name, last = UnitName(unit)
            local _, class = UnitClass(unit)
            if ns.IsSecret(class) then class = nil end
            if type(name) == "string" and not ns.IsSecret(name) and name ~= "" then
                inGroup[name] = true
                groupClass[name] = class or false
                if type(last) == "string" and not ns.IsSecret(last) and last ~= "" then
                    inGroup[name .. " " .. last], inGroup[name .. "-" .. last] = true, true
                end
            end
            local inst, wx, wy = ns.Projection.UnitWorld(unit)
            local d = inst and Use(inst, wx, wy)
            if d then
                local r, g, b = ClassColor(class)
                Style(d, DOT, r, g, b)
                d.unit, d.name = unit, nil
                stats.party = stats.party + 1
            else
                stats.hidden = stats.hidden + 1
            end
        end
    end
    local guildOn = ns.db.guildMembers ~= false
    for name, p in pairs(ns.Share.Peers()) do
        local friend0 = p.friend or (ns.Friends.Get(name) ~= nil)
        if not InGroup(name, p.class) and (guildOn or not p.guild or friend0) then
            local d = Use(p.inst, p.wx, p.wy)
            if d then
                local r, g, b = ClassColor(p.class)
                local friend = p.friend or (ns.Friends.Get(name) ~= nil)
                local kinds = {}
                if p.guild then kinds[#kinds + 1] = "guild" end
                if friend then kinds[#kinds + 1] = "friend" end
                if p.via == "openmap" then kinds[#kinds + 1] = "OpenMap" end
                local ring = (p.guild and guildOn) and GUILD_RING or FRIEND_RING
                Style(d, GUILD_DOT, r, g, b, ring)
                d.unit, d.name = nil, name
                d.tag, d.tagColor = "<" .. table.concat(kinds, ", ") .. ">", ring
                stats.guild = stats.guild + 1
            end
        end
    end
    for i = count + 1, #dots do
        dots[i].hidden = true
        dots[i]:Hide()
    end
end

function G.Init()
    layer = ns.Pins.Group(4)
    ns.db.diag.group = stats
end

local lastGuild

function G.Update(viewChanged)
    local now = GetTime()
    local polled = false
    if now >= nextPoll then
        nextPoll = now + POLL
        Poll()
        viewChanged, polled = true, true
    end
    local scale = ns.Quests.MarkerScale(ns.View.Level())
    local gm = ns.IconScale("sizeGuild")
    if scale ~= lastScale or gm ~= lastGuild or polled then
        if scale ~= lastScale or gm ~= lastGuild then viewChanged = true end
        lastScale, lastGuild = scale, gm
        -- guildmates' and friends' dots (named) at the guild members' size; the group's as they are
        for i = 1, #dots do dots[i]:SetScale(scale * (dots[i].name and gm or 1)) end
    end
    if viewChanged then ns.Pins.PlaceAll(dots, count) end
end

function G.Count() return count end

-- Show guildmates or not (friends and the group stay).
function G.SetGuild(on)
    ns.db.guildMembers = on
    nextPoll = 0
    if ns.ZoneBadges and ns.ZoneBadges.Refresh then ns.ZoneBadges.Refresh() end
end
function G.Dot(i) return dots[i] end
