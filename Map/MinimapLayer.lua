-- Close-zoom detail: the client's own minimap tiles (512 px per 533 yards), set by file ID from Data/Minimap.lua.
-- Tiles are kept for a box around the view (view + 25% each side); only when the view gets near that box's
-- edge is a new box worked out: tiles outside it are released and the missing ones queued nearest-first, then
-- loaded at most BUDGET per frame. Each fades in once its file has loaded. Panning inside the box costs no Lua.
-- All tiles are let go a few seconds after zooming back out past the fade. Underground cities' own minimap images
-- go over the tiles in the same frame (Map/Interiors.lua).
local _, ns = ...
local M = {}
ns.MinimapLayer = M

-- Detail fades in from the "detail" stage (Map/Stages.lua): past the zoom where a zone's map fills the window,
-- as the map opens (View.Show).
local MARGIN, SLACK = 0.25, 0.12    -- keep view + 25%; work out a new box when the view is within 13% of its edge
local BUDGET = 24                   -- new textures per frame
local MAX_ACTIVE = 800
local FADE_SECONDS = 0.25
local RELEASE_AFTER = 3             -- seconds of zero detail before every tile is let go

local frame
local pool, active, loading = {}, {}, {}
local activeCount = 0
local hiddenSince
local box                           -- { x0, y0, x1, y1, inner } the current keep box
local queue, queued = { next = 1 }, 0  -- tiles still to load for the current box, nearest first
M.stats = { loaded = 0, released = 0, peak = 0, loadTime = 0 }

function M.Init(canvas)
    frame = CreateFrame("Frame", nil, canvas)
    frame:SetAllPoints(canvas)
    frame:SetFrameLevel(canvas:GetFrameLevel() + 6)
    frame:SetAlpha(0)
    M.frame = frame
    ns.Zones.OnChange(M.OnUnlocksChanged)
end

local function Acquire(c, col, row, fid)
    local tex = table.remove(pool)
    if not tex then
        tex = frame:CreateTexture(nil, "ARTWORK")
        if tex.SetSnapToPixelGrid then
            tex:SetSnapToPixelGrid(false)
            tex:SetTexelSnappingBias(0)
        end
    end
    local P = ns.Projection
    local x, y = P.TileOrigin(c, col, row)
    local x1, y1 = P.TileOrigin(c, col + 1, row + 1)
    P.Fit(tex, frame, x, y, x1, y1)
    tex:SetTexture(fid, "CLAMP", "CLAMP", "TRILINEAR")
    tex.x0, tex.y0, tex.x1, tex.y1 = x, y, x1, y1
    tex.loadedAt = nil
    if tex.IsObjectLoaded then
        tex:SetAlpha(0)
        loading[tex] = GetTime()
    else
        tex:SetAlpha(1)
    end
    tex:Show()
    return tex
end

local function Release(key, tex)
    active[key] = nil
    loading[tex] = nil
    activeCount = activeCount - 1
    tex:Hide()
    tex:ClearAllPoints()
    tex:SetTexture(nil)
    pool[#pool + 1] = tex
    M.stats.released = M.stats.released + 1
end

function M.ReleaseAll()
    for key, tex in pairs(active) do Release(key, tex) end
    box = nil
end

local function Inside(view)       -- (and not much smaller than the view the box was made for: as ZoneLayer's)
    local m = math.max(view.x1 - view.x0, view.y1 - view.y0)
    return box and m * 2 >= box.m and view.x0 >= box.x0 + box.inner and view.y0 >= box.y0 + box.inner
        and view.x1 <= box.x1 - box.inner and view.y1 <= box.y1 - box.inner
end

-- A new keep box around the view: release tiles outside it, queue the missing ones nearest first.
local function NewBox(view)
    local P = ns.Projection
    local m = math.max(view.x1 - view.x0, view.y1 - view.y0)
    box = { x0 = view.x0 - m * MARGIN, y0 = view.y0 - m * MARGIN, x1 = view.x1 + m * MARGIN,
        y1 = view.y1 + m * MARGIN, inner = m * (MARGIN - SLACK), m = m }
    for key, tex in pairs(active) do
        if tex.x1 < box.x0 or tex.x0 > box.x1 or tex.y1 < box.y0 or tex.y0 > box.y1 then Release(key, tex) end
    end
    local cx, cy = (view.x0 + view.x1) / 2, (view.y0 + view.y1) / 2
    queue, queued = {}, 0
    for _, c in ipairs(P.continents) do
        local tiles = ns.MinimapTiles[c.instance]
        if tiles then
            local col0 = math.max(c.colMin, math.floor((box.x0 - c.gx0) / c.tileW))
            local col1 = math.min(c.colMax, math.floor((box.x1 - c.gx0) / c.tileW))
            local row0 = math.max(c.rowMin, math.floor((box.y0 - c.gy0) / c.tileH))
            local row1 = math.min(c.rowMax, math.floor((box.y1 - c.gy0) / c.tileH))
            for col = col0, col1 do
                for row = row0, row1 do
                    local fid = tiles[col * 64 + row]
                    local key = c.instance * 4096 + col * 64 + row
                    if fid and not active[key] and ns.Zones.TileUnlocked(c.instance, col, row) then
                        local dx = c.gx0 + (col + 0.5) * c.tileW - cx
                        local dy = c.gy0 + (row + 0.5) * c.tileH - cy
                        queued = queued + 1
                        queue[queued] = { d = dx * dx + dy * dy, c = c, col = col, row = row, fid = fid, key = key }
                    end
                end
            end
        end
    end
    table.sort(queue, function(a, b) return a.d < b.d end)
    queue.next = 1
end

-- view: { x0, y0, x1, y1, zoom, w, h (screen size) }, called when the view changed and while it returns true (tiles still queued).
function M.Update(view)
    local P = ns.Projection
    local alpha = ns.Stages.Alpha("detail", view.level)
    frame:SetAlpha(alpha)
    if alpha <= 0 then
        box = nil
        if activeCount > 0 then
            hiddenSince = hiddenSince or GetTime()
            if GetTime() - hiddenSince > RELEASE_AFTER then M.ReleaseAll() hiddenSince = nil end
            return activeCount > 0
        end
        return false
    end
    hiddenSince = nil
    if not Inside(view) then NewBox(view) end
    if not ns.broken.interiors then
        local ok, err = pcall(ns.Interiors.Update, view, frame)
        if not ok then ns.Break("interiors", err) end
    end

    local n = 0
    while queue.next <= queued and n < BUDGET and activeCount < MAX_ACTIVE do
        local t = queue[queue.next]
        queue.next = queue.next + 1
        if not active[t.key] then
            active[t.key] = Acquire(t.c, t.col, t.row, t.fid)
            activeCount = activeCount + 1
            n = n + 1
        end
    end
    M.stats.loaded = M.stats.loaded + n
    if activeCount > M.stats.peak then M.stats.peak = activeCount end
    return queue.next <= queued and activeCount < MAX_ACTIVE
end

-- Every frame while the map is open: fade in tiles whose files have loaded. Returns true while any are loading.
function M.Tick()
    if next(loading) == nil then return false end
    local now = GetTime()
    for tex, started in pairs(loading) do
        if tex.loadedAt then
            local a = (now - tex.loadedAt) / FADE_SECONDS
            if a >= 1 then
                tex:SetAlpha(1)
                tex.loadedAt = nil
                loading[tex] = nil
            else
                tex:SetAlpha(a)
            end
        elseif tex:IsObjectLoaded() then
            tex.loadedAt = now
            M.stats.loadTime = M.stats.loadTime + (now - started)
        end
    end
    return true
end

-- Unlocks changed: let go of tiles that are no longer unlocked, and work out the box again.
function M.OnUnlocksChanged()
    ns.Interiors.Refresh()
    for key, tex in pairs(active) do
        if not ns.Zones.TileUnlocked(math.floor(key / 4096), math.floor(key % 4096 / 64), key % 64) then
            Release(key, tex)
        end
    end
    box = nil
end

function M.Counts()
    local n = 0
    for _ in pairs(loading) do n = n + 1 end
    return activeCount, #pool, n
end

function M.Has(instance, col, row)
    return active[instance * 4096 + col * 64 + row] ~= nil
end
