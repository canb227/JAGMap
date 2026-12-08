-- A small panel on the map for tuning the zoom stages (Map/Stages.lua) by eye: for each stage a slider for
-- where it starts fading in and one for where it's fully in, each with a "here" button that takes the current
-- zoom, and the current zoom level shown live. Toggled from the map's options menu (Zoom stages) or /jagmap tune.
-- Changes apply at once and are saved.
local _, ns = ...
local T = {}
ns.Tune = T

local MIN_LEVEL, MAX_LEVEL = 1, 128     -- slider range (log scale)
local ROW = 22                          -- height of a slider row
local panel, current
local sliders = {}                      -- { stage, which, slider }

local function Label(parent, template, text)
    local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlightSmall")
    if text then fs:SetText(text) end
    return fs
end

local function Value(stage, which)
    return which == "full" and ns.Stages.Full(stage) or ns.Stages.Start(stage)
end

local function Sync()
    for _, e in ipairs(sliders) do
        local level = Value(e.stage, e.which)
        e.slider.syncing = true
        e.slider:SetValue(math.log(level))
        e.slider.syncing = false
        e.value:SetText(ns.Format("%.2f", level))
    end
end

local function Round(v) return math.floor(v * 100 + 0.5) / 100 end

-- One slider row: "starts" or "fully in" for a stage, at offset y.
local function Slider(stage, which, y)
    local label = Label(panel, "GameFontDisableSmall", which == "full" and "fully in" or "starts")
    label:SetPoint("TOPLEFT", 14, y - 3)
    local s = CreateFrame("Slider", nil, panel)
    s:SetOrientation("HORIZONTAL")
    s:SetSize(150, 16)
    s:SetPoint("TOPLEFT", 62, y)
    s:SetMinMaxValues(math.log(MIN_LEVEL), math.log(MAX_LEVEL))
    s:SetValueStep(0.005)
    if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(false) end
    s:EnableMouseWheel(true)
    local track = s:CreateTexture(nil, "BACKGROUND")
    track:SetPoint("LEFT")
    track:SetPoint("RIGHT")
    track:SetHeight(4)
    track:SetColorTexture(0.6, 0.5, 0.3, 0.8)
    s:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    local value = Label(panel)
    value:SetPoint("LEFT", s, "RIGHT", 6, 0)
    value:SetWidth(40)
    value:SetJustifyH("LEFT")
    s:SetScript("OnValueChanged", function(self, v)
        if self.syncing then return end
        ns.Stages.Set(stage, Round(math.exp(v)), which)
        Sync()
    end)
    s:SetScript("OnMouseWheel", function(self, delta)
        self:SetValue(self:GetValue() + delta * 0.02)
    end)
    local here = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    here:SetSize(44, 18)
    here:SetPoint("LEFT", s, "RIGHT", 48, 0)
    here:SetText("here")
    here:SetScript("OnClick", function()
        ns.Stages.Set(stage, Round(ns.View.Level()), which)
        Sync()
    end)
    sliders[#sliders + 1] = { stage = stage, which = which, slider = s, value = value }
end

-- Plain linear sliders: the reveal reach (Map/Explore.lua), the hover highlights' strengths (Map/Hover.lua), and in
-- a second column the icon size multipliers (ns.IconScale).
local linear = {}               -- { slider, get }

local function LinearSlider(title, y, lo, hi, step, get, set, x)
    x = x or 0
    local name = Label(panel, "GameFontNormalSmall", title)
    name:SetPoint("TOPLEFT", 12 + x, y)
    local s = CreateFrame("Slider", nil, panel)
    s:SetOrientation("HORIZONTAL")
    s:SetSize(198, 16)
    s:SetPoint("TOPLEFT", 14 + x, y - 18)
    s:SetMinMaxValues(lo, hi)
    s:SetValueStep(step)
    if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
    local track = s:CreateTexture(nil, "BACKGROUND")
    track:SetPoint("LEFT")
    track:SetPoint("RIGHT")
    track:SetHeight(4)
    track:SetColorTexture(0.6, 0.5, 0.3, 0.8)
    s:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    local value = Label(panel)
    value:SetPoint("LEFT", s, "RIGHT", 6, 0)
    s:SetScript("OnValueChanged", function(self, v)
        if not self.syncing then set(math.floor(v / step + 0.5) * step) end
        value:SetText(ns.Format("%d", get()))
    end)
    linear[#linear + 1] = { slider = s, get = get }
end

local function SyncLinear()
    for _, e in ipairs(linear) do
        e.slider.syncing = true
        e.slider:SetValue(e.get())
        e.slider.syncing = false
    end
end

local function Percent(key, default, refresh)
    return function() return math.floor((type(ns.db[key]) == "number" and ns.db[key] or default) * 100 + 0.5) end,
        function(v)
            ns.db[key] = v / 100
            if refresh and ns.View then ns.View.Refresh() end
        end
end

-- Icon size multipliers: ns.db key -> label (each read by its layer through ns.IconScale).
local SIZES = {
    { "sizeDungeons", "Dungeon entrances (%)" },
    { "sizeFlights", "Flight points (%)" },
    { "sizeTransports", "Boats & zeppelins (%)" },
    { "sizeGuild", "Guild members (%)" },
    { "sizeQuests", "Quest icons (%)" },
}

local function Create(parent)
    panel = CreateFrame("Frame", nil, parent, "TooltipBackdropTemplate")
    panel:SetSize(560, 318)
    panel:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -8, -42)       -- (under the options button)
    panel:SetFrameLevel(parent:GetFrameLevel() + 30)
    panel:EnableMouse(true)                     -- don't pan the map through the panel
    panel:EnableMouseWheel(true)
    panel:SetScript("OnMouseWheel", function() end)
    local title = Label(panel, "GameFontNormal", "Zoom stages")
    title:SetPoint("TOPLEFT", 12, -10)
    -- the game's close button (X) in the corner, so the panel closes where it is
    local close = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 2, 2)
    close:SetScript("OnClick", function() panel:Hide() end)
    panel.close = close
    current = Label(panel)
    current:SetPoint("TOPRIGHT", -36, -12)
    local y = -30
    for _, stage in ipairs(ns.Stages.ORDER) do
        local name = Label(panel, "GameFontNormalSmall", ns.Stages.NAMES[stage])
        name:SetPoint("TOPLEFT", 12, y)
        Slider(stage, "start", y - 16)
        Slider(stage, "full", y - 16 - ROW)
        y = y - 16 - 2 * ROW - 6
    end
    LinearSlider("Reveal areas within (yards)", y, 0, 300, 5, ns.Explore.Reach, ns.Explore.SetReach)
    LinearSlider("Zone highlight (%)", y - 44, 0, 150, 5, Percent("hoverZone", ns.Hover.DEFAULT_ZONE))
    LinearSlider("Area highlight (%)", y - 88, 0, 150, 5, Percent("hoverArea", ns.Hover.DEFAULT_AREA))
    -- second column: icon sizes
    local sizes = Label(panel, "GameFontNormal", "Icon sizes")
    sizes:SetPoint("TOPLEFT", 302, -10)
    for i, e in ipairs(SIZES) do
        local get, set = Percent(e[1], 1, true)
        LinearSlider(e[2], -30 - (i - 1) * 44, 50, 200, 5, get, set, 290)
    end
    local reset = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    reset:SetSize(60, 18)
    reset:SetPoint("BOTTOMRIGHT", -10, 8)
    reset:SetText("Reset")
    reset:SetScript("OnClick", function()
        ns.Stages.Reset()
        ns.Explore.SetReach(ns.Explore.DEFAULT_YARDS)
        ns.db.hoverZone, ns.db.hoverArea = ns.Hover.DEFAULT_ZONE, ns.Hover.DEFAULT_AREA
        for _, e in ipairs(SIZES) do ns.db[e[1]] = 1 end
        if ns.View then ns.View.Refresh() end
        Sync()
        SyncLinear()
    end)
    local hint = Label(panel, "GameFontDisableSmall", "level 1 = fully zoomed out")
    hint:SetPoint("BOTTOMLEFT", 12, 12)
    panel:SetScript("OnUpdate", function()
        current:SetText(ns.Format("now %.2f", ns.View.Level()))
    end)
    panel:Hide()
end

-- parent: the map's viewport.
function T.Init(parent)
    Create(parent)
end

function T.Toggle()
    if not panel then return end
    if panel:IsShown() then panel:Hide() else Sync() SyncLinear() panel:Show() end
end

function T.IsShown() return panel ~= nil and panel:IsShown() end
function T.CloseButton() return panel and panel.close end
