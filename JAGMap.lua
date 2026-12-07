-- Entry points: slash commands, the addon compartment, and the key binding (Bindings.xml).
local _, ns = ...

ns.Command("", "show or hide the map", function() ns.View.Toggle() end)
ns.Command("me", "centre the map on you", function()
    ns.View.Show()
    if ns.View.IsShown() then ns.View.CenterOnPlayer() end
end)
local DETAIL_TEXT = {
    zones = "map revealed as you discover it: zones you've been to get close-up detail",
    all = "whole map revealed: every area of every zone map, close-up detail everywhere",
}
function ns.SetDetail(mode)
    ns.db.detail = mode
    ns.Zones.Refresh()
    ns.Print("%s", DETAIL_TEXT[mode])
end

ns.Command("reveal", "toggle revealing the whole map", function()
    ns.SetDetail(ns.db.detail == "all" and "zones" or "all")
end)
ns.Command("detail", "the map as you've discovered it, or all revealed (/jagmap detail zones|all)", function(arg)
    if arg == "" then arg = ns.db.detail == "all" and "zones" or "all" end
    if not DETAIL_TEXT[arg] then ns.Print("detail modes: zones, all") return end
    ns.SetDetail(arg)
end)
ns.Command("zones", "list the zones this character has unlocked", function()
    local names = {}
    for _, instance in ipairs({ 0, 1 }) do
        for _, z in ipairs(ns.Zones.Zones(instance)) do
            if ns.Zones.IsUnlocked(z) then names[#names + 1] = z.name end
        end
    end
    table.sort(names)
    ns.Print("%d zones unlocked: %s", #names, #names > 0 and table.concat(names, ", ") or "none yet")
end)
ns.Command("labels", "toggle zone name labels on the continent and zone maps (for testing)", function()
    ns.Labels.Set(not ns.db.labels)
    ns.Print(ns.db.labels and "showing zone names." or "zone names hidden.")
end)
ns.Command("dock", "toggle opening Just A Good Map over the game's own map (M), with the game's quest log beside it", function()
    ns.Dock.Set(ns.db.dock == false)
    ns.Print(ns.db.dock ~= false and "the game's map (M) now opens as Just A Good Map, with its quest log beside it."
        or "the game's map is left alone; /jagmap opens Just A Good Map in its own window.")
end)
ns.Command("underground", "toggle underground places' maps, or set their opacity until hovered, 0-100 (/jagmap underground 40)", function(arg)
    local n = tonumber(arg)
    if n and n >= 0 and n <= 100 then
        ns.Interiors.SetAlpha(n / 100)
        ns.Interiors.SetUnderground(true)
    else
        ns.Interiors.SetUnderground(ns.db.underground == false)
    end
    if ns.db.underground == false then
        ns.Print("underground places hidden (Undercity and Ironforge still show).")
    else
        ns.Print("underground places at %d%% until hovered (Undercity and Ironforge always full).", math.floor(ns.Interiors.Alpha() * 100 + 0.5))
    end
end)
ns.Command("share", "toggle telling your guild where you are (guildmates with Just A Good Map see each other)", function()
    ns.db.shareGuild = not ns.db.shareGuild
    ns.Print(ns.db.shareGuild and "sharing your position with your guild." or "no longer sharing your position (you still see guildmates who share theirs).")
end)
ns.Command("sharefriends", "toggle telling your friends who run Just A Good Map where you are", function()
    ns.db.shareFriends = ns.db.shareFriends == false
    ns.Print(ns.db.shareFriends and "sharing your position with friends who run Just A Good Map."
        or "no longer sharing your position with friends (you still see friends who share theirs).")
end)
ns.Command("tune", "show or hide the zoom-stage sliders on the map", function()
    ns.View.Show()
    if ns.View.IsShown() then ns.Tune.Toggle() end
end)
ns.Command("reach", "how far away (yards) an area gets revealed as you travel (/jagmap reach 80)", function(arg)
    local n = tonumber(arg)
    if n and n >= 0 and n <= 1000 then ns.Explore.SetReach(math.floor(n)) end
    ns.Print("areas are revealed within %d yards of you.", ns.Explore.Reach())
end)
-- /jagmap perf [seconds]: time each part of the map for a while (open the map and use it meanwhile), then print where the
-- time went, with the game's own profiler figures for all of Just A Good Map and its memory; saved to diag.perf.
local function Metric(name)
    local P, E = C_AddOnProfiler, Enum and Enum.AddOnProfilerMetric
    if not (P and P.GetAddOnMetric and E and E[name]) then return nil end
    local ok, v = pcall(P.GetAddOnMetric, ns.name, E[name])
    return ok and type(v) == "number" and not ns.IsSecret(v) and v or nil
end

ns.Command("perf", "measure Just A Good Map's CPU for a while (/jagmap perf 15), then report where the time goes", function(arg)
    local seconds = math.max(3, math.min(120, tonumber(arg) or 10))
    ns.View.ProfileStart()
    ns.Print("measuring for %d s: open the map and use it (pan, zoom, hover) to see its costs.", seconds)
    C_Timer.After(seconds, function()
        local p = ns.View.ProfileStop()
        local out = { seconds = seconds, frames = p.frames, parts = {} }
        if p.frames > 0 then
            out.avg, out.peak = p.total / p.frames, p.peak
            ns.Print("map update: %d frames, %.3f ms average, %.2f ms peak", p.frames, out.avg, p.peak)
            local list = {}
            for name, ms in pairs(p.ms) do list[#list + 1] = { name, ms / p.frames, p.max[name] or 0 } end
            table.sort(list, function(a, b) return a[2] > b[2] end)
            for i, e in ipairs(list) do
                out.parts[e[1]] = ns.Format("%.4f avg, %.3f peak", e[2], e[3])
                if i <= 6 then print(ns.Format("  %s: %.4f ms average, %.3f ms peak", e[1], e[2], e[3])) end
            end
        else
            ns.Print("the map wasn't open: no map frames measured.")
        end
        local recent, peak = Metric("RecentAverageTime"), Metric("PeakTime")
        local over1, over5 = Metric("CountTimeOver1Ms"), Metric("CountTimeOver5Ms")
        if recent then
            out.recent, out.sessionPeak, out.over1, out.over5 = recent, peak, over1, over5
            ns.Print("all of Just A Good Map (the game's profiler): %.3f ms recent average, %.2f ms peak; %d ticks over 1 ms, %d over 5 ms",
                recent, peak or 0, over1 or 0, over5 or 0)
        end
        if UpdateAddOnMemoryUsage and GetAddOnMemoryUsage then
            UpdateAddOnMemoryUsage()
            out.memoryKB = GetAddOnMemoryUsage(ns.name)
            ns.Print("memory: %.1f MB", out.memoryKB / 1024)
        end
        ns.db.diag.perf = out
    end)
end)
ns.Command("debug", "print zoom and tile counts", function(arg)
    if arg == "sea" then        -- diagnostics: hide the crisp sea for this session (pop-in hunt)
        ns.SeaLayer.off = not ns.SeaLayer.off
        ns.SeaLayer.Apply()
        ns.View.Refresh()
        ns.Print("crisp sea %s for this session", ns.SeaLayer.off and "off" or "on")
        return
    end
    if ns.View.IsShown() then ns.View.Debug() else ns.Print("open the map first") end
end)
ns.Command("reset", "put the window back in the middle (docked: the game's map at its own size and place) and forget the saved view", function() ns.View.ResetWindow() end)

function JAGMap_Toggle() ns.View.Toggle() end
function JAGMap_OnCompartmentClick() ns.View.Toggle() end

ns.On("PLAYER_LOGIN", function()
    ns.Zones.Start()
    ns.Explore.Start()
    ns.Share.Start()
    ns.Dock.Start()
    ns.Preload.Init()
end)

BINDING_HEADER_JAGMAP = "Just A Good Map"
BINDING_NAME_JAGMAP_TOGGLE = "Show or hide the map"
