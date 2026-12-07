-- Opening the map without pictures popping in. The game loads a texture only once something draws it (alpha 0
-- included: its own map's detail layer waits at alpha 0 for its tiles, IsObjectLoaded), and every new texture waits
-- a few frames even when its file is at hand; a texture that has been drawn stays loaded while the map is closed. So:
--   * the zones around the player (their zone and the zones within its size of it, as the zone layer builds for the
--     opening view) are pinned: kept built whatever the view does (ZoneLayer.SetPinned), since opening always comes
--     back to the player;
--   * while the map is closed, on entering the world, on reaching a new zone and after closing the map, the opening
--     view is worked out (View.Warm), its zones built, and its files held drawn (PL.Hold, below), so the game loads
--     them and keeps them loaded while the map stays closed.
local _, ns = ...
local PL = {}
ns.Preload = PL

local lastZone
PL.stats = { warms = 0 }

-- The zones the opening view would build around zone z.
local function Around(z)
    local P = ns.Projection
    local x0, y0, x1, y1 = P.ZoneRect(z)
    if not x0 then return { z } end
    local m = math.max(x1 - x0, y1 - y0)
    local out = {}
    for _, other in ipairs(ns.Zones.Zones(z.instance)) do
        local a0, b0, a1, b1 = P.ZoneRect(other)
        if a0 and a1 >= x0 - m and a0 <= x1 + m and b1 >= y0 - m and b0 <= y1 + m then out[#out + 1] = other end
    end
    return out
end

-- Pin the zones around where you are and, the map being closed, warm its opening view.
function PL.Warm()
    local P = ns.Projection
    if not P.ready then
        local ok, built = pcall(P.Build)
        if not ok or not built then return end
    end
    local inst, wx, wy = P.PlayerWorld()
    local z = inst and P.byInstance[inst] and ns.Zones.ZoneAt(inst, wx, wy)
    if not z or z == lastZone then return end
    lastZone = z
    local around = Around(z)
    ns.ZoneLayer.SetPinned(around)
    PL.stats.zone, PL.stats.pinned = z.name, #around
    if not (ns.View.IsShown and ns.View.IsShown()) and ns.View.Warm() then PL.stats.warms = PL.stats.warms + 1 end
end

function PL.Init()
    ns.db.diag.preload = PL.stats
    local function Later(seconds)
        return function()
            C_Timer.After(seconds, function()
                if ns.broken.preload then return end
                local ok, err = pcall(PL.Warm)
                if not ok then ns.Break("preload", err) end
            end)
        end
    end
    ns.On("PLAYER_ENTERING_WORLD", Later(3))
    ns.On("ZONE_CHANGED_NEW_AREA", Later(1))
end

-- Holding: the game lets go of textures nothing draws while the map is closed, and keeps only the size they were
-- last drawn at (closed zoomed out, the zone art had been drawn small: opening at full size waited for it again).
-- So the opening view's files are kept drawn at the size the map draws them (FilesIn(rect, zoom)), fully opaque,
-- all stacked on one pixel in the screen's bottom-left corner that clips them (behind the rest of the UI): one pixel
-- shows, the game sees each drawn full size. Replaced by each warm-up.
-- Masks are held as masks (on a plain texture each): the game keeps a file loaded as a mask apart from the same
-- file loaded as a texture, so holding a mask's file as a texture kept nothing the map's masks use.
local holder, held, nHeld = nil, {}, 0
local heldMasks, nMasks = {}, 0
local heldZone                      -- the zone you were in when the set was held

local function PlayerZone()
    local P = ns.Projection
    local inst, wx, wy = P.PlayerWorld()
    return inst and P.byInstance[inst] and ns.Zones.ZoneAt(inst, wx, wy)
end

-- entries: { file, width, height (pixels), wrap mode (optional: "REPEAT"; else CLAMP), is a mask (optional) }.
function PL.Hold(entries)
    if not holder then
        holder = CreateFrame("Frame", nil, UIParent)
        holder:SetFrameStrata("BACKGROUND")
        holder:SetFrameLevel(0)
        holder:SetSize(1, 1)
        holder:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", 0, 0)
        holder:SetClipsChildren(true)
        holder:EnableMouse(false)
    end
    local seen, seenMask = {}, {}
    nHeld, nMasks = 0, 0
    for _, e in ipairs(entries or {}) do
        local f = e[1]
        if f and e[5] and not seenMask[f] then
            seenMask[f] = true
            nMasks = nMasks + 1
            local h = heldMasks[nMasks]
            if not h then
                h = { tex = holder:CreateTexture(nil, "BACKGROUND"), mask = holder:CreateMaskTexture() }
                h.tex:SetColorTexture(1, 1, 1, 1)
                h.mask:SetAllPoints(h.tex)
                h.tex:AddMaskTexture(h.mask)
                heldMasks[nMasks] = h
            end
            h.mask:SetTexture(f, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
            h.tex:ClearAllPoints()
            h.tex:SetPoint("CENTER", holder, "CENTER")
            h.tex:SetSize(math.max(1, e[2]), math.max(1, e[3]))
            h.tex:Show()
            h.mask:Show()
        elseif f and not e[5] and not seen[f] then
            seen[f] = true
            nHeld = nHeld + 1
            local t = held[nHeld]
            if not t then
                t = holder:CreateTexture(nil, "BACKGROUND")
                held[nHeld] = t
            end
            t:SetTexture(f, e[4] or "CLAMP", e[4] or "CLAMP", "TRILINEAR")
            t:ClearAllPoints()
            t:SetPoint("CENTER", holder, "CENTER")
            t:SetSize(math.max(1, e[2]), math.max(1, e[3]))
            t:Show()
        end
    end
    for i = nHeld + 1, #held do held[i]:SetTexture(nil) held[i]:Hide() end
    for i = nMasks + 1, #heldMasks do heldMasks[i].mask:SetTexture(nil) heldMasks[i].tex:Hide() end
    holder:Show()
    heldZone = PlayerZone()
    PL.stats.held, PL.stats.heldMasks = nHeld, nMasks
end

-- As the map opens: how many of the held files the game still had loaded. Returns true when they all were and were
-- held for where you are now: the opening view is ready, nothing to wait for.
function PL.NoteOpening()
    local loaded = 0
    for i = 1, nHeld do if held[i]:IsObjectLoaded() then loaded = loaded + 1 end end
    local masks = 0
    for i = 1, nMasks do
        local m = heldMasks[i].mask
        if not m.IsObjectLoaded or m:IsObjectLoaded() then masks = masks + 1 end
    end
    PL.stats.heldLoadedAtOpen = ns.Format("%d of %d, masks %d of %d", loaded, nHeld, masks, nMasks)
    return nHeld > 0 and loaded == nHeld and masks == nMasks and heldZone ~= nil and heldZone == PlayerZone()
end

function PL.HeldCount() return nHeld end

-- Forget the last zone, so the next Warm runs again (tests).
function PL.Reset() lastZone = nil end
