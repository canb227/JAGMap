-- Fixed-size icons over the canvas (quest markers, group members): an unscaled frame between the canvas and
-- the marker overlay, so the player arrow and the hover title stay on top. Each pin keeps its canvas point
-- (pin.cx, pin.cy) and is re-placed only when the view or the point moves.
local _, ns = ...
local N = {}
ns.Pins = N

local MARGIN = 24               -- pins this far outside the viewport are hidden

function N.Init(viewport, level)
    local f = CreateFrame("Frame", nil, viewport)
    f:SetAllPoints(viewport)
    f:SetFrameLevel(level)
    N.frame = f
    return f
end

-- A child frame of the pin layer, layered by `sub` (higher draws on top).
function N.Group(sub)
    local g = CreateFrame("Frame", nil, N.frame)
    g:SetAllPoints(N.frame)
    g:SetFrameLevel(N.frame:GetFrameLevel() + sub)
    return g
end

-- Put a pin at its canvas point (moved pin.oy pixels down, if set), or hide it when it's off screen. Pins with
-- pin.hidden stay hidden.
function N.Place(pin)
    if pin.hidden or not pin.cx then pin:Hide() return end
    local x, y = ns.View.ToViewport(pin.cx, pin.cy)
    y = y + (pin.oy or 0)
    local w, h = N.frame:GetSize()
    if x < -MARGIN or y < -MARGIN or x > w + MARGIN or y > h + MARGIN then pin:Hide() return end
    pin:ClearAllPoints()
    local sc = pin:GetScale() or 1                      -- offsets are in the pin's own (scaled) units
    pin:SetPoint("CENTER", N.frame, "TOPLEFT", x / sc, -y / sc)
    pin:Show()
end

function N.PlaceAll(list, n)
    for i = 1, n or #list do N.Place(list[i]) end
end

-- Mouse-over tooltips without eating clicks or drags, so panning works across the pin.
function N.HoverOnly(frame)
    if frame.SetMouseClickEnabled then
        frame:SetMouseClickEnabled(false)
        frame:SetMouseMotionEnabled(true)
    else
        frame:EnableMouse(true)
    end
end
