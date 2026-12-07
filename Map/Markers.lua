-- Things drawn at a fixed screen size over the canvas: the player arrow, and the cursor's zone and coordinates
-- in the map's bottom-left corner. They live on an overlay frame (not the scaled canvas) and are positioned from canvas points.
local _, ns = ...
local K = {}
ns.Markers = K

local overlay, arrow, readout
local px, py
local nextPoll, nextReadout = 0, 0
local lastText

local function PollPlayer()
    local inst, wx, wy = ns.Projection.PlayerWorld()
    local c = inst and ns.Projection.byInstance[inst]
    if not c then return nil end
    return ns.Projection.WorldToCanvas(c, wx, wy)
end

-- The player's canvas position, or nil (instances, hidden positions, other continents).
function K.PlayerCanvas()
    if ns.broken.player or not ns.Projection.ready then return nil end
    local ok, x, y = pcall(PollPlayer)
    if not ok then ns.Break("player", x) return nil end
    return x, y
end

function K.Init(ov, text)
    overlay, readout = ov, text
    arrow = overlay:CreateTexture(nil, "OVERLAY")
    arrow:SetTexture("Interface\\Minimap\\MinimapArrow")
    arrow:SetSize(32, 32)
    arrow:Hide()
end

local function Readout()
    local P = ns.Projection
    local x, y = ns.View.CursorCanvas()
    local c = P.ContinentAt(x, y)
    if not c then return "" end
    local wx, wy, u, v = P.CanvasToWorld(c, x, y)
    local info = C_Map.GetMapInfoAtPosition(c.uiMap, u, v)
    if not info or info.mapID == c.uiMap then return c.name end
    local _, pos = C_Map.GetMapPosFromWorldPos(c.instance, CreateVector2D(wx, wy), info.mapID)
    if not pos then return info.name end
    local zx, zy = pos:GetXY()
    return ns.Format("%s  |cffffd100%.1f, %.1f|r", info.name, zx * 100, zy * 100)
end

-- viewChanged: the canvas moved or zoomed this frame. The arrow is only re-placed when it or the view moved.
function K.Update(viewChanged)
    local now = GetTime()
    local moved = viewChanged
    if now >= nextPoll then
        nextPoll = now + 0.05
        local x, y = K.PlayerCanvas()
        if x ~= px or y ~= py then px, py, moved = x, y, true end
        local facing = GetPlayerFacing and GetPlayerFacing()
        if facing and not ns.IsSecret(facing) and facing ~= arrow.facing then
            arrow.facing = facing
            arrow:SetRotation(facing)
        end
    end
    if not moved then
        -- nothing to place
    elseif px then
        local x, y = ns.View.ToViewport(px, py)
        local w, h = overlay:GetSize()
        if x >= -16 and y >= -16 and x <= w + 16 and y <= h + 16 then
            arrow:ClearAllPoints()
            arrow:SetPoint("CENTER", overlay, "TOPLEFT", x, -y)
            arrow:Show()
        else
            arrow:Hide()
        end
    else
        arrow:Hide()
    end

    if now >= nextReadout and not ns.broken.readout then
        nextReadout = now + 0.066
        local text = ""
        if ns.View.IsMouseOver() then
            local ok, res = pcall(Readout)
            if ok then text = res else ns.Break("readout", res) end
        end
        if text ~= lastText then
            readout:SetText(text)
            lastText = text
        end
    end
end

function K.Text() return lastText end
