-- Quests, as the game's map shows them, on every zone at once:
--   * quest markers: each quest in the log on each zone map (C_QuestLog.GetQuestsOnMap), drawn with the game's
--     own POIButtonTemplate, so they look and click like the real ones (click: track and super-track);
--   * quest givers: available quests ("!") per zone (C_QuestLine.GetAvailableQuestLines), asked for zone by zone
--     as they come into view;
--   * quest areas: the engine's QuestPOIFrame, one per zone that has quests, placed over that zone's map on the
--     canvas so it pans and zooms with the art. The selected (super-tracked) and hovered quests' areas, as the
--     game's map shows them; and once the minimap detail comes in, every tracked quest's too, as the game's
--     minimap shows them (on frames of their own that fade in with the detail).
--     The engine keeps a drawing at the scale it was drawn at, so any zoom change redraws, that frame (after
--     forcing the frame's layout, so the drawing uses the new scale) and the next, as a safety.
-- The game's map only shows one zone's quests at a time; here they come from every zone, and only while the map
-- is open.
local _, ns = ...
local Q = {}
ns.Quests = Q

local SHOW_LEVEL = 1.25         -- quest givers appear with the zone maps (View.Level); markers show at every zoom
local REFRESH_EVERY = 0.5       -- seconds, at most, between re-reading the quest log
local REQUESTS_PER_FRAME = 3    -- quest-giver requests sent per frame for zones coming into view

local OFFER_ATLAS = {           -- as the game's QuestOfferDataProvider
    Normal = "QuestNormal", Questline = "QuestNormal", Recurring = "UI-QuestPoiRecurring-QuestBang",
    Meta = "quest-wrapper-available", Calling = "Quest-DailyCampaign-Available",
    Campaign = "Quest-Campaign-Available", Legendary = "UI-QuestPoiLegendary-QuestBang",
    Important = "importantavailablequesticon",
}

local pinLayer, offerLayer, blobLayer
local markers, nMarkers = {}, 0             -- quest marker buttons in use: first nMarkers
local offers, nOffers = {}, 0
local blobs = {}                            -- zone -> QuestPOIFrame (selected and hovered quests)
local trackedBlobs = {}                     -- zone -> QuestPOIFrame (tracked quests, at minimap zoom)
local trackedLayer
local watched = {}                          -- questID -> true: the tracked quests
local trackedDrawn                          -- whether tracked areas are drawn now
local zoneQuests = {}                       -- zone -> { questID = true } for quests with a marker on that zone
local requested, offerInfo = {}, {}         -- zone -> true once asked; zone -> list of offers
local dirty, offersDirty = true, true
local moreRequests = true                   -- zones in view still to ask for quest givers
local nextRefresh = 0
local hovered, super
local shownLevel                            -- whether markers were last placed as "zoomed in enough"
local lastZoom, redrawNext                  -- zoom at the previous frame; redraw areas again next frame
local laidOutZoom, markerScale = nil, 1     -- the zoom markers were last laid out for; their size now
local lastQuestScale                        -- the quest icon size multiplier last applied (Advanced Options)
local diag = { markers = 0, offers = 0, blobs = 0, zonesAsked = 0 }

local function Call(fn, ...) if fn then return fn(...) end end
local function Num(v) return type(v) == "number" and not ns.IsSecret(v) and v or nil end

local function AllZones()
    local out = {}
    for _, inst in ipairs({ 0, 1 }) do
        for _, z in ipairs(ns.Zones.Zones(inst)) do out[#out + 1] = z end
    end
    return out
end
local zones
local subMaps                   -- smaller maps inside the continents that aren't zones of ours (Blackrock Mountain):
                                -- { uiMap, name, rect = { x0, y0, x1, y1 } on the canvas }, for their quest areas

-- The continents' smaller maps (micro maps: Blackrock Mountain between Searing Gorge and Burning Steppes, ...), with
-- their place on the canvas. Quests whose areas the game keeps on one of those (the minimap rings them there)
-- would have no area on ours otherwise. Maps that are our zones, and ones not on the continent (dungeons), are left
-- out.
local function SubMaps()
    if subMaps then return subMaps end
    subMaps = {}
    diag.subMaps = {}
    if not (C_Map.GetMapChildrenInfo and C_Map.GetMapRectOnMap) then return subMaps end
    local ours = {}
    for _, z in ipairs(zones) do ours[z.uiMap] = true end
    local micro = Enum and Enum.UIMapType and Enum.UIMapType.Micro or 5
    for _, c in ipairs(ns.Projection.continents) do
        local ok, list = pcall(C_Map.GetMapChildrenInfo, c.uiMap, micro, true)
        for _, info in ipairs(ok and type(list) == "table" and list or {}) do
            local id = Num(info.mapID)
            if id and not ours[id] then
                local l, r, t, b = C_Map.GetMapRectOnMap(id, c.uiMap)
                l, r, t, b = Num(l), Num(r), Num(t), Num(b)
                if l and r and t and b and r > l and b > t then
                    local m = { uiMap = id, name = not ns.IsSecret(info.name) and info.name or ("map " .. id),
                        rect = { c.x0 + l * c.sx, c.y0 + t * c.sy, c.x0 + r * c.sx, c.y0 + b * c.sy } }
                    subMaps[#subMaps + 1] = m
                    diag.subMaps[#diag.subMaps + 1] = m.name .. " (" .. id .. ")"
                end
            end
        end
    end
    return subMaps
end

---------------------------------------------------------------------------------------------------------------
-- Tooltips

local function MarkerEnter(self)
    if POIButtonMixin then pcall(POIButtonMixin.OnEnter, self) end
    hovered = self.questID
    local ok, err = pcall(function()
        local qid = self.questID
        local title = C_QuestLog.GetTitleForQuestID(qid)
        if SetQuestTitleLevelAndDifficultyColor then title = SetQuestTitleLevelAndDifficultyColor(qid, title) end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT", 5, 2)
        GameTooltip:SetText(title or "")
        Call(QuestUtils_AddQuestTypeToTooltip, GameTooltip, qid, NORMAL_FONT_COLOR)
        local waypoint = (qid == super or self.waypoint) and Call(C_QuestLog.GetNextWaypointText, qid)
        if waypoint then
            GameTooltip:AddLine(QUEST_DASH .. waypoint, 1, 1, 1, true)
        else
            local index = C_QuestLog.GetLogIndexForQuestID(qid)
            for i = 1, index and GetNumQuestLeaderBoards(index) or 0 do
                local text, _, finished = GetQuestLogLeaderBoard(i, index)
                if text and not finished then GameTooltip:AddLine(QUEST_DASH .. text, 1, 1, 1, true) end
            end
        end
        GameTooltip:Show()
    end)
    if not ok then ns.Break("questtooltip", err) end
end

local function MarkerLeave(self)
    if POIButtonMixin then pcall(POIButtonMixin.OnLeave, self) end
    if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
    if hovered == self.questID then hovered = nil end
end

local function OfferEnter(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT", 5, 2)
    GameTooltip:SetText(self.info.questName or "")
    if self.info.questLineName and self.info.questLineName ~= "" then
        GameTooltip:AddLine(self.info.questLineName, 0.7, 0.7, 0.7, true)
    end
    GameTooltip:Show()
end

local function OfferClick(self)
    local pinType = Enum and Enum.SuperTrackingMapPinType and Enum.SuperTrackingMapPinType.QuestOffer
    if pinType and C_SuperTrack.SetSuperTrackedMapPin then
        pcall(C_SuperTrack.SetSuperTrackedMapPin, pinType, self.info.questID)
    end
end

-- A marker click, as the game's own map does it (POIButtonMixin:OnClick): the focused quest's marker clears the
-- focus; otherwise a shift-click with the chat box open links the quest, a shift-click on a tracked quest stops
-- tracking it, and a click tracks the quest if it isn't and focuses (super-tracks) it. Our own copy of that
-- rather than the template's, which reads state from the button. Calling these from addon code doesn't taint the
-- objective tracker: its event handlers run clean even when our call fires the event (ForeverTaintProbe,
-- docs/research/03-in-game-results.md). Out of combat only, to be safe: that was only tested out of combat.
-- Docked, the game's quest log beside our map opens to the clicked quest's details, as clicking it in the log does
-- (QuestMapFrame_ShowQuestDetails: the game's own function, out of combat, only for a quest in the log). Its focus
-- hook (Dock.lua) then centres our map on the quest, as a click in the log does. Calling the game's function from
-- addon code may taint the log's details frame; checked with the taint log before release.
local function OpenDetails(qid)
    if not (ns.View.IsDocked and ns.View.IsDocked()) or InCombatLockdown() then return end
    if not (QuestMapFrame_ShowQuestDetails and C_QuestLog.GetLogIndexForQuestID) then return end
    if not Num(C_QuestLog.GetLogIndexForQuestID(qid)) then return end
    local log = WorldMapFrame and WorldMapFrame.QuestLog
    if log and log.IsShown and not log:IsShown() then return end      -- (the log closed beside the map: left so)
    local ok, err = pcall(QuestMapFrame_ShowQuestDetails, qid)
    if not ok then diag.detailsError = tostring(err) end
end

local function MarkerClick(self, button)
    if button ~= "LeftButton" or InCombatLockdown() then return end
    local qid = self.questID
    if not qid or not C_SuperTrack then return end
    if qid == Num(C_SuperTrack.GetSuperTrackedQuestID()) then          -- (asked now: `super` is polled)
        if PlaySound and SOUNDKIT then PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_OFF) end
        if C_SuperTrack.ClearAllSuperTracked then C_SuperTrack.ClearAllSuperTracked() end
        return
    end
    if PlaySound and SOUNDKIT then PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON) end
    if ChatFrameUtil and ChatFrameUtil.TryInsertQuestLinkForQuestID
        and ChatFrameUtil.TryInsertQuestLinkForQuestID(qid) then return end
    local watched = C_QuestLog.GetQuestWatchType and C_QuestLog.GetQuestWatchType(qid) ~= nil
    if watched then
        if IsShiftKeyDown() then
            if not (QuestUtil and QuestUtil.CanRemoveQuestWatch) or QuestUtil.CanRemoveQuestWatch() then
                C_QuestLog.RemoveQuestWatch(qid)
            end
            return
        end
    else
        C_QuestLog.AddQuestWatch(qid)
    end
    C_SuperTrack.SetSuperTrackedQuestID(qid)
    OpenDetails(qid)
end

local function HideTooltip(self)
    if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
end

---------------------------------------------------------------------------------------------------------------
-- Pins

local function NewMarker()
    local ok, b = pcall(CreateFrame, "Button", nil, pinLayer, "POIButtonTemplate")
    if ok and b and b.SetQuestID then
        diag.template = "POIButtonTemplate"
    else
        diag.template = "plain: " .. tostring(b)
        b = CreateFrame("Button", nil, pinLayer)
        b:SetSize(20, 20)
        b.plain = b:CreateTexture(nil, "ARTWORK")
        b.plain:SetAllPoints()
    end
    b:SetScript("OnClick", MarkerClick)
    b:SetScript("OnEnter", MarkerEnter)
    b:SetScript("OnLeave", MarkerLeave)
    return b
end

local function StyleMarker(b, qid, waypoint)
    b.questID, b.waypoint = qid, waypoint
    b.super = qid == super
    if b.plain then
        local complete = C_QuestLog.IsComplete and C_QuestLog.IsComplete(qid)
        b.plain:SetAtlas(waypoint and "poi-traveldirections-arrow"
            or complete and "UI-QuestIcon-TurnIn-Normal" or "Quest-In-Progress-Icon-yellow")
        return
    end
    b:SetQuestID(qid)
    b:SetSelected(b.super)
    local U = POIButtonUtil
    b:SetStyle(waypoint and U.Style.Waypoint or U.GetStyle(qid))
    b:UpdateButtonStyle()
end

local function AddMarker(z, qid, u, v, waypoint)
    local x, y = ns.Projection.ZoneToCanvas(z, u, v)
    if not x then return end
    nMarkers = nMarkers + 1
    local b = markers[nMarkers] or NewMarker()
    markers[nMarkers] = b
    local ok, err = pcall(StyleMarker, b, qid, waypoint)
    if not ok then diag.styleError = tostring(err) end
    b.cx, b.cy = x, y
    return b
end

local function NewOffer()
    local b = CreateFrame("Button", nil, offerLayer)
    b.tex = b:CreateTexture(nil, "ARTWORK")
    b.tex:SetPoint("CENTER")
    b:SetScript("OnEnter", OfferEnter)
    b:SetScript("OnLeave", HideTooltip)
    b:SetScript("OnClick", OfferClick)
    return b
end

local function AddOffer(z, info)
    local x, y = ns.Projection.ZoneToCanvas(z, info.x, info.y)
    if not x then return end
    nOffers = nOffers + 1
    local b = offers[nOffers] or NewOffer()
    offers[nOffers] = b
    b.info, b.cx, b.cy, b.hidden = info, x, y, nil
    b.tex:SetAtlas(ns.HasAtlas(info.atlas) and info.atlas or "QuestNormal", true)
    local w, h = b.tex:GetSize()
    b:SetSize(math.max(w or 0, 16), math.max(h or 0, 16))
    b.tex:SetAlpha(info.isHidden and 0.5 or 1)
end

---------------------------------------------------------------------------------------------------------------
-- Reading the game's quest data

-- (diag.skipped: quest ID -> why a quest the game lists on some map was left off, for checking)
local function ShouldShowQuest(qid, info)
    local why
    if info.isMapIndicatorQuest then why = "map indicator"
    elseif Call(QuestUtils_IsQuestWorldQuest, qid) then why = "world quest"
    elseif Call(QuestUtils_IsQuestBonusObjective, qid) then why = "bonus objective"
    elseif HaveQuestData and not HaveQuestData(qid) then why = "no data yet" end
    if why then
        diag.skipped = diag.skipped or {}
        diag.skipped[qid] = why
        return false
    end
    return true
end

-- Whether a point on zone z's map lies in z's own land: neighbouring zone maps overlap, and each lists the quests
-- it can see, so the same quest comes back from several zones.
local function Owns(z, u, v)
    local P = ns.Projection
    local c = P.byInstance[z.instance]
    local x, y = P.ZoneToCanvas(z, u, v)
    if not c or not x then return false end
    local wx, wy = P.CanvasToWorld(c, x, y)
    return ns.Zones.ZoneAt(z.instance, wx, wy) == z
end

-- Quest markers are kept apart in screen space at every zoom, in small grids reminiscent of the game's map:
--   * clusters: markers closer on screen than a cell (one marker's footprint) join; two clusters whose layouts
--     would touch merge, until none do;
--   * each cluster gets its own little grid of cells centred on its markers' mean spot: the n lattice points
--     nearest the centre (ties broken along the cluster's own direction, so a pair side by side stays side by
--     side), and each marker takes the free cell nearest its own direction from the centre (outermost first);
--   * a lone marker sits exactly on its spot.
-- A cluster's arrangement doesn't depend on the zoom, only its spacing does (cell size on screen), so markers glide
-- as the map zooms and only move between cells when clusters split or merge. Markers shrink zoomed out
-- (MarkerScale), the cells with them.
local CELL_PX = 24              -- a cell (and a marker's footprint) on screen at full size
local MIN_SCALE = 0.55          -- markers' size fully zoomed out

-- Marker size by zoom level: full from the zone maps' stage in, down to MIN_SCALE fully zoomed out.
function Q.MarkerScale(level)
    local full = ns.Stages.Start("zones")
    if level >= full or full <= 1 then return 1 end
    local t = math.max(0, math.log(math.max(level, 1)) / math.log(full))
    return MIN_SCALE + (1 - MIN_SCALE) * t
end

-- A cluster's cells: the n lattice points nearest the origin, ties broken along (ax, ay) then by angle, centred
-- on their mean. Returns the cells and their largest distance from the centre (in cells). Cached per n and axis.
local slotCache = {}
local function Slots(n, ax, ay)
    local key = n .. ":" .. math.floor(ax * 8 + 0.5) .. ":" .. math.floor(ay * 8 + 0.5)
    local hit = slotCache[key]
    if hit then return hit[1], hit[2] end
    local reach = math.ceil(math.sqrt(n)) + 1
    local pts = {}
    for i = -reach, reach do
        for j = -reach, reach do
            pts[#pts + 1] = { i, j, i * i + j * j, -math.abs(i * ax + j * ay), math.atan2(j, i) }
        end
    end
    table.sort(pts, function(p, q)
        if p[3] ~= q[3] then return p[3] < q[3] end
        if math.abs(p[4] - q[4]) > 1e-9 then return p[4] < q[4] end
        return p[5] < q[5]
    end)
    local mx, my = 0, 0
    for k = 1, n do mx, my = mx + pts[k][1], my + pts[k][2] end
    mx, my = mx / n, my / n
    local cells, r = {}, 0
    for k = 1, n do
        local x, y = pts[k][1] - mx, pts[k][2] - my
        cells[k] = { x, y }
        r = math.max(r, math.sqrt(x * x + y * y))
    end
    slotCache[key] = { cells, r }
    return cells, r
end

-- A cluster's direction: from its first marker to the one farthest from it (unit vector, or 1, 0).
local function Axis(members)
    local a, far, best = members[1], nil, 0
    for _, m in ipairs(members) do
        local d = (m.bx - a.bx) ^ 2 + (m.by - a.by) ^ 2
        if d > best then far, best = m, d end
    end
    if not far then return 1, 0 end
    local l = math.sqrt(best)
    return (far.bx - a.bx) / l, (far.by - a.by) / l
end

local function Shape(cl)
    local n = #cl.members
    local sx, sy = 0, 0
    for _, m in ipairs(cl.members) do sx, sy = sx + m.bx, sy + m.by end
    cl.x, cl.y = sx / n, sy / n
    if n == 1 then cl.r, cl.cells = 0, nil return end
    cl.ax, cl.ay = Axis(cl.members)
    cl.cells, cl.r = Slots(n, cl.ax, cl.ay)
end

-- Lay the markers out for a zoom: sets each marker's b.cx, b.cy from its true spot b.bx, b.by.
local function Layout(zoom, scale)
    diag.layouts = (diag.layouts or 0) + 1
    local cell = CELL_PX * scale / zoom                 -- canvas units
    local clusters = {}
    for i = 1, nMarkers do
        local b = markers[i]
        if b.bx then
            local cl = { members = { b } }
            Shape(cl)
            clusters[#clusters + 1] = cl
        end
    end
    -- merge clusters whose layouts would touch, until none do
    local merged = true
    while merged do
        merged = false
        for i = 1, #clusters do
            local a = clusters[i]
            for j = i + 1, #clusters do
                local b = clusters[j]
                local reach = (a.r + b.r + 1) * cell
                if (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 < reach * reach then
                    for _, m in ipairs(b.members) do a.members[#a.members + 1] = m end
                    table.remove(clusters, j)
                    Shape(a)
                    merged = true
                    break
                end
            end
            if merged then break end
        end
    end
    for _, cl in ipairs(clusters) do
        if not cl.cells then
            local m = cl.members[1]
            m.cx, m.cy = m.bx, m.by
        else
            -- each marker takes the free cell nearest its own direction from the centre, outermost first; the
            -- directions are scaled to the grid's size so the choice doesn't depend on the zoom
            local far = 0
            for _, m in ipairs(cl.members) do far = math.max(far, math.sqrt((m.bx - cl.x) ^ 2 + (m.by - cl.y) ^ 2)) end
            local k = far > 0 and cl.r / far or 0
            local order = {}
            for _, m in ipairs(cl.members) do
                m.tx, m.ty = (m.bx - cl.x) * k, (m.by - cl.y) * k
                order[#order + 1] = m
            end
            table.sort(order, function(p, q)
                local dp, dq = p.tx * p.tx + p.ty * p.ty, q.tx * q.tx + q.ty * q.ty
                if math.abs(dp - dq) > 1e-9 then return dp > dq end
                return (p.questID or 0) < (q.questID or 0)
            end)
            local taken = {}
            for _, m in ipairs(order) do
                local best, bestD
                for idx, c in ipairs(cl.cells) do
                    if not taken[idx] then
                        local d = (c[1] - m.tx) ^ 2 + (c[2] - m.ty) ^ 2
                        if not bestD or d < bestD - 1e-9 then best, bestD = idx, d end
                    end
                end
                taken[best] = true
                local c = cl.cells[best]
                m.cx, m.cy = cl.x + c[1] * cell, cl.y + c[2] * cell
            end
        end
    end
end

-- Every zone's quests. A quest listed by several zones is kept where the zone's own land holds it (a quest with
-- objectives in two zones keeps both); if no listing zone holds it, the first listing is kept. Its markers and
-- quest areas go on the zones kept.
local function ReadWatched()
    wipe(watched)
    if not (C_QuestLog.GetNumQuestWatches and C_QuestLog.GetQuestIDForQuestWatchIndex) then return end
    local n = Num(C_QuestLog.GetNumQuestWatches()) or 0
    for i = 1, n do
        local qid = Num(C_QuestLog.GetQuestIDForQuestWatchIndex(i))
        if qid then watched[qid] = true end
    end
end

local function ReadQuests()
    nMarkers = 0
    wipe(zoneQuests)
    ReadWatched()
    super = C_SuperTrack and Num(C_SuperTrack.GetSuperTrackedQuestID())
    if super == 0 then super = nil end
    if GetCVarBool and not GetCVarBool("questPOI") then return end
    local entries, owned = {}, {}
    local function Add(z, qid, u, v, waypoint)
        local e = { z = z, qid = qid, u = u, v = v, waypoint = waypoint, owns = Owns(z, u, v) }
        entries[#entries + 1] = e
        local key = waypoint and -qid or qid
        if e.owns then owned[key] = true end
    end
    -- quests the game keeps on a smaller map: their areas only (their markers come from the zones around)
    for _, m in ipairs(SubMaps()) do
        local list = C_QuestLog.GetQuestsOnMap(m.uiMap)
        if type(list) == "table" then
            for _, info in ipairs(list) do
                local qid = Num(info.questID)
                if qid and ShouldShowQuest(qid, info) then
                    zoneQuests[m] = zoneQuests[m] or {}
                    zoneQuests[m][qid] = true
                end
            end
        end
    end
    for _, z in ipairs(zones) do
        local list = C_QuestLog.GetQuestsOnMap(z.uiMap)
        if type(list) == "table" then
            for _, info in ipairs(list) do
                local qid, u, v = Num(info.questID), Num(info.x), Num(info.y)
                if qid and u and v and ShouldShowQuest(qid, info) then Add(z, qid, u, v) end
            end
        end
        if super and C_QuestLog.GetNextWaypointForMap then
            local u, v = C_QuestLog.GetNextWaypointForMap(super, z.uiMap)
            u, v = Num(u), Num(v)
            if u and v then Add(z, super, u, v, true) end
        end
    end
    local kept, listed, byZone = {}, {}, {}
    for _, e in ipairs(entries) do
        local key = e.waypoint and -e.qid or e.qid
        listed[e.qid] = (listed[e.qid] and listed[e.qid] .. ", " or "") .. e.z.name .. (e.owns and "*" or "")
        if e.owns or (not owned[key] and not kept[key]) then
            kept[key] = true
            byZone[e.z] = byZone[e.z] or {}
            table.insert(byZone[e.z], e)
            zoneQuests[e.z] = zoneQuests[e.z] or {}
            zoneQuests[e.z][e.qid] = true
        end
    end
    for _, z in ipairs(zones) do
        local list = byZone[z]
        if list then
            for _, e in ipairs(list) do
                local b = AddMarker(z, e.qid, e.u, e.v, e.waypoint)
                if b then b.bx, b.by = b.cx, b.cy end
            end
        end
    end
    for i = nMarkers + 1, #markers do markers[i].hidden = true markers[i]:Hide() end
    diag.markers = nMarkers
    diag.listedBy = listed           -- quest ID -> zones listing it (* = in that zone's own land), for checking
end

local function Classification(qid)
    local c = C_QuestInfoSystem and C_QuestInfoSystem.GetQuestClassification(qid)
    if not c or not Enum or not Enum.QuestClassification then return "Normal" end
    for name, value in pairs(Enum.QuestClassification) do
        if value == c then return name end
    end
    return "Normal"
end

local function ShouldShowOffer(z, info)
    if info.inProgress then return false end
    if info.startMapID and info.startMapID ~= z.uiMap
        and not (MapUtil and MapUtil.IsChildMapCached and MapUtil.IsChildMapCached(info.startMapID, z.uiMap)) then
        return false
    end
    if info.isHidden and not Call(C_Minimap and C_Minimap.IsTrackingHiddenQuests) then return false end
    if info.isLocalStory and GetCVarBool and not GetCVarBool("questPOILocalStory") then return false end
    return true
end

local function ReadOffers()
    nOffers = 0
    local seen = {}
    for _, z in ipairs(zones) do
        if requested[z] then
            local list = C_QuestLine.GetAvailableQuestLines(z.uiMap)
            if type(list) == "table" then
                for _, info in ipairs(list) do
                    local qid = Num(info.questID)
                    if qid and not seen[qid] and Num(info.x) and Num(info.y) and ShouldShowOffer(z, info) then
                        seen[qid] = true
                        info.atlas = OFFER_ATLAS[Classification(qid)] or "QuestNormal"
                        AddOffer(z, info)
                    end
                end
            end
        end
    end
    for i = nOffers + 1, #offers do offers[i].hidden = true offers[i]:Hide() end
    diag.offers = nOffers
end

-- Ask for the quest givers of zones in view, a few per frame. The answers come back as QUESTLINE_UPDATE.
-- Returns true when it stopped at the per-frame limit with more zones to ask for.
local function RequestVisible(rect)
    if not C_QuestLine or not C_QuestLine.RequestQuestLinesForMap then return false end
    local sent = 0
    for _, z in ipairs(zones) do
        if not requested[z] then
            local x0, y0, x1, y1 = ns.Projection.ZoneRect(z)
            if x0 and x1 > rect.x0 and x0 < rect.x1 and y1 > rect.y0 and y0 < rect.y1 then
                requested[z] = true
                C_QuestLine.RequestQuestLinesForMap(z.uiMap)
                diag.zonesAsked = diag.zonesAsked + 1
                offersDirty = true
                sent = sent + 1
                if sent >= REQUESTS_PER_FRAME then return true end
            end
        end
    end
    return false
end

---------------------------------------------------------------------------------------------------------------
-- Quest areas

-- fill: the area's inside alpha (0-255); the tracked quests' frames draw the outline only, as the game's minimap
-- rings them (a quest whose area is a whole zone would otherwise wash the zone over).
local function Blob(z, cache, layer, fill)
    cache, layer = cache or blobs, layer or blobLayer
    local f = cache[z]
    if f ~= nil then return f or nil end
    if diag.blobError then return nil end
    local ok, frame = pcall(CreateFrame, "QuestPOIFrame", nil, layer)
    if not ok or not frame or not frame.DrawBlob then
        diag.blobError = tostring(ok and "no DrawBlob" or frame)
        return nil
    end
    frame:SetFillTexture("Interface\\WorldMap\\UI-QuestBlob-Inside")
    frame:SetBorderTexture("Interface\\WorldMap\\UI-QuestBlob-Outside")
    frame:SetFillAlpha(fill or 72)                  -- (the game's map uses 128: heavy over our brighter art)
    frame:SetBorderAlpha(192)
    frame:SetBorderScalar(1.0)
    frame:EnableMouse(false)
    local x0, y0, x1, y1
    if z.rect then x0, y0, x1, y1 = unpack(z.rect) else x0, y0, x1, y1 = ns.Projection.ZoneRect(z) end
    frame:SetPoint("TOPLEFT", layer, "TOPLEFT", x0, -y0)
    frame:SetSize(x1 - x0, y1 - y0)
    frame:SetMapID(z.uiMap)
    cache[z] = frame
    diag.blobs = diag.blobs + 1
    return frame
end

-- Lay a frame out at the canvas's current scale before drawing on it: the engine draws the area at the frame's
-- laid-out rect. The canvas was just rescaled (View's Apply), and frames are only laid out again at the end of
-- the frame, so drawing now would use last frame's scale: the area jumps, then snaps back when the next redraw
-- catches up. Reading the rect lays the frame out now.
local function LayOut(f)
    if f.IsRectValid and not f:IsRectValid() then diag.staleRects = (diag.staleRects or 0) + 1 end
    f:GetRect()
end

-- Every tracked quest's areas but the selected and hovered ones (drawn on the other frames), or none (on = false).
local function DrawTracked(on)
    for _, f in pairs(trackedBlobs) do
        if f then f:DrawNone() end
    end
    trackedDrawn = on
    diag.tracked = {}
    if not on or (GetCVarBool and not GetCVarBool("questPOI")) then return end
    for z, set in pairs(zoneQuests) do
        local f
        for qid in pairs(set) do
            if watched[qid] and qid ~= super and qid ~= hovered then
                if not f then
                    f = Blob(z, trackedBlobs, trackedLayer, 0)
                    if not f then return end
                    LayOut(f)
                end
                f:DrawBlob(qid, true)
                diag.tracked[#diag.tracked + 1] = z.name .. ": " .. qid
            end
        end
    end
end

local function DrawBlobs()
    for z, f in pairs(blobs) do
        if f then f:DrawNone() end
    end
    diag.selected = {}
    if GetCVarBool and not GetCVarBool("questPOI") then return end
    -- on each zone that kept the quest (ReadQuests), once: the selected and hovered quest can be the same one
    for z, set in pairs(zoneQuests) do
        local f
        local h = hovered ~= super and hovered or nil
        for _, qid in ipairs({ super or 0, h or 0 }) do
            if set[qid] then
                if not f then
                    f = Blob(z)
                    if not f then return end
                    LayOut(f)
                end
                f:DrawBlob(qid, true)
                diag.selected[#diag.selected + 1] = z.name .. ": " .. qid
            end
        end
    end
end

---------------------------------------------------------------------------------------------------------------

local function MarkDirty() dirty = true end

function Q.Init(canvas)
    pinLayer = ns.Pins.Group(2)
    offerLayer = ns.Pins.Group(1)
    blobLayer = CreateFrame("Frame", nil, canvas)
    blobLayer:SetAllPoints(canvas)
    blobLayer:SetFrameLevel(canvas:GetFrameLevel() + 9)
    trackedLayer = CreateFrame("Frame", nil, canvas)
    trackedLayer:SetAllPoints(canvas)
    trackedLayer:SetFrameLevel(canvas:GetFrameLevel() + 8)     -- (under the selected quest's)
    trackedLayer:SetAlpha(0)
    zones = AllZones()
    ns.db.diag.quests = diag
    for _, e in ipairs({ "QUEST_LOG_UPDATE", "QUEST_WATCH_LIST_CHANGED", "QUEST_POI_UPDATE", "SUPER_TRACKING_CHANGED" }) do
        ns.On(e, MarkDirty)
    end
    ns.On("QUESTLINE_UPDATE", function(_, requestRequired)
        if requestRequired == true then wipe(requested) moreRequests = true end
        offersDirty = true
    end)
    ns.On("CVAR_UPDATE", function(_, name)
        if name == "questPOI" or name == "questPOILocalStory" then dirty, offersDirty = true, true end
    end)
end

-- When the map opens: read everything afresh and ask again for quest givers.
function Q.OnShow()
    dirty, offersDirty = true, true
    subMaps = nil                   -- (the smaller maps found again: cheap, and the game may list more later)
    wipe(requested)
    lastZoom, moreRequests = nil, true
end

function Q.Update(rect, viewChanged)
    if not C_QuestLog or not C_QuestLog.GetQuestsOnMap then return end
    local now = GetTime()
    local placeMarkers, placeOffers = viewChanged, viewChanged
    local lastHovered, lastSuper = Q.drawnHovered, Q.drawnSuper
    local redraw, dataChanged = false, false

    if rect.level >= 1.12 and (viewChanged or moreRequests) then moreRequests = RequestVisible(rect) end
    if (dirty or offersDirty) and now >= nextRefresh then
        nextRefresh = now + REFRESH_EVERY
        if dirty then
            dirty = false
            ReadQuests()
            placeMarkers, redraw, dataChanged = true, true, true
            offersDirty = true          -- accepting or finishing quests changes the givers too
        end
        if offersDirty and C_QuestLine and C_QuestLine.GetAvailableQuestLines then
            offersDirty = false
            ReadOffers()
            placeOffers = true
        end
    end

    local zoomedIn = rect.level >= SHOW_LEVEL
    if zoomedIn ~= shownLevel then
        shownLevel = zoomedIn
        placeMarkers, placeOffers = true, true
    end
    local qm = ns.IconScale("sizeQuests")
    if qm ~= lastQuestScale then lastQuestScale, placeMarkers, laidOutZoom = qm, true, nil end
    if placeMarkers then
        markerScale = Q.MarkerScale(rect.level) * qm
        if dataChanged or rect.zoom ~= laidOutZoom then
            laidOutZoom = rect.zoom
            Layout(rect.zoom, markerScale)
        end
        for i = 1, nMarkers do
            local b = markers[i]
            b.hidden = false
            if b:GetScale() ~= markerScale then b:SetScale(markerScale) end
            ns.Pins.Place(b)
        end
    end
    if placeOffers then
        offerLayer:SetShown(zoomedIn)
        if zoomedIn then ns.Pins.PlaceAll(offers, nOffers) end
    end

    -- Quest areas of the selected and hovered quests; redrawn on every zoom change and the frame after it.
    if hovered ~= lastHovered or super ~= lastSuper then redraw = true end
    if rect.zoom ~= lastZoom then
        lastZoom, redraw, redrawNext = rect.zoom, true, true
    elseif redrawNext then
        redraw, redrawNext = true, false
    end
    -- Tracked quests' areas, in with the minimap detail (and its fade); redrawn with the others, and when the
    -- detail comes in or goes.
    local detail = ns.Stages.Alpha("detail", rect.level)
    if trackedLayer:GetAlpha() ~= detail then trackedLayer:SetAlpha(detail) end
    local wantTracked = detail > 0 and next(watched) ~= nil
    if redraw or wantTracked ~= (trackedDrawn or false) then
        if wantTracked or trackedDrawn then DrawTracked(wantTracked) end
    end
    if redraw then
        Q.drawnHovered, Q.drawnSuper = hovered, super
        if super or hovered or diag.drawn then DrawBlobs() end
        diag.drawn = (super or hovered) and true or nil
    end
end

-- A quest hovered in the game's quest log (Map/Dock.lua): show qid's area as if its marker were hovered (nil:
-- none). With only, clear it only if it is still that quest's.
function Q.SetHovered(qid, only)
    if qid == nil and only and hovered ~= only then return end
    hovered = qid
end

-- Move the map to a quest: the middle of its markers, or else the middle of the zone the game files it under.
function Q.Focus(qid)
    local sx, sy, n, zone = 0, 0, 0, nil
    for i = 1, nMarkers do
        local b = markers[i]
        if b.questID == qid and b.bx and not b.waypoint then sx, sy, n = sx + b.bx, sy + b.by, n + 1 end
    end
    local sub
    for z, set in pairs(zoneQuests) do
        if set[qid] then
            if z.rect then sub = z else zone = z break end
        end
    end
    if n == 0 then
        local uiMap = GetQuestUiMapID and Num(GetQuestUiMapID(qid))
        for _, z in ipairs(zones or {}) do
            if z.uiMap == uiMap then zone = z break end
        end
        if not zone and not sub then
            -- a dungeon quest: its dungeon's entrance on the world, and the dungeon's own map if we have one
            local x, y, instances = ns.Dungeons.EntranceFor(uiMap)
            if not x then return false end
            ns.View.Focus(x, y)
            if ns.DungeonView and instances then ns.DungeonView.OpenEntrance(instances) end
            diag.focusDungeon = instances and instances[1][1] or "?"
            return true
        end
        local x0, y0, x1, y1
        if zone then x0, y0, x1, y1 = ns.Projection.ZoneRect(zone) else x0, y0, x1, y1 = unpack(sub.rect) end
        if not x0 then return false end
        sx, sy, n = (x0 + x1) / 2, (y0 + y1) / 2, 1
    end
    ns.View.Focus(sx / n, sy / n, zone)
    return true
end

function Q.Counts() return nMarkers, nOffers, diag.blobs end

-- Diagnostics (/jagmap debug poi): what the game tells addons about the selected quest's spots, saved in
-- diag.poi: how many areas it has (GetQuestPOIBlobCount), whatever GetQuestPOIs returns, its objectives.
-- Looking for a way to draw every spot of a quest with several (the game's minimap rings each; its world map
-- and DrawBlob only the nearest).
function Q.DebugPOI()
    local qid = C_SuperTrack and Num(C_SuperTrack.GetSuperTrackedQuestID())
    if not qid or qid == 0 then ns.Print("select a quest first (click its marker)") return end
    local out = { quest = qid }
    local function Dump(...)
        local t = {}
        for i = 1, select("#", ...) do
            local v = select(i, ...)
            if ns.IsSecret(v) then t[i] = "<secret>"
            elseif type(v) == "table" then
                local parts = {}
                for k, w in pairs(v) do parts[#parts + 1] = tostring(k) .. "=" .. (type(w) == "table" and "{..}" or tostring(w)) end
                t[i] = "{" .. table.concat(parts, ", ") .. "}"
            else t[i] = tostring(v) end
        end
        return table.concat(t, " | ")
    end
    for _, name in ipairs({ "GetQuestPOIBlobCount", "GetQuestPOIs", "GetQuestPOILeaderBoard" }) do
        local fn = _G[name]
        if fn then
            local ok = { pcall(fn, qid) }
            out[name] = ok[1] and Dump(unpack(ok, 2)) or ("error: " .. tostring(ok[2]))
        else
            out[name] = "missing"
        end
    end
    local objectives = C_QuestLog.GetQuestObjectives and C_QuestLog.GetQuestObjectives(qid)
    out.objectives = {}
    for i, o in ipairs(objectives or {}) do out.objectives[i] = Dump(o) end
    local ok, a, b, c, d = pcall(C_QuestLog.GetNextWaypoint, qid)
    out.nextWaypoint = ok and Dump(a, b, c, d) or tostring(a)
    diag.poi = out
    ns.Print("quest %d: %s areas; saved to the diagnostics, /reload to write them", qid, out.GetQuestPOIBlobCount)
end
function Q.Marker(i) return markers[i] end

-- Markers shown (or that would be, if in view).
function Q.Shown()
    local n = 0
    for i = 1, nMarkers do if not markers[i].hidden then n = n + 1 end end
    return n
end
