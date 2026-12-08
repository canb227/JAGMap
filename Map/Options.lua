-- The map's options: a dense two-column panel under the options button, for changing things quickly. Built from the
-- game's own menu pieces (Blizzard_Menu's Mainline style: the common-dropdown-bg backdrop, its tick boxes and
-- checkmark, the quest-title highlight, the tooltip divider, the menu's fonts; the game's MinimalSliderWithSteppers
-- slider) so it reads as one of the game's menus, but laid out by us: the game's menu grid gives every cell the
-- size of its biggest, and a checkbox couldn't carry its slider on one row.
--
-- O.ITEMS lists every option (text, get, set; a slider's min/max/steps/format; a button's do); O.LAYOUT places them:
-- rows of two cells, a full-width row, a divider. Clicking outside, Escape, or the options button again closes it.
local _, ns = ...
local O = {}
ns.Options = O

local COL_W, ROW_H, PAD, GAP = 176, 20, 12, 8
local FONT, TITLE_FONT = "GameFontHighlight", "GameFontNormal"

local function Percent(v) return ns.Format("%d%%", math.floor(v * 100 + 0.5)) end

O.ITEMS = {
    labels = { "Zone labels", function() return ns.db.labels == true end, function(on) ns.Labels.Set(on) end },
    flights = { "Flight points", function() return ns.db.flights ~= false end, function(on) ns.Flight.Set(on) end },
    boats = { "Boats", function() return ns.db.boats ~= false end, function(on) ns.Transports.Set(on, "boats") end },
    zeppelins = { "Zeppelins", function() return ns.db.zeppelins ~= false end,
        function(on) ns.Transports.Set(on, "zeppelins") end },
    guild = { "Guild members", function() return ns.db.guildMembers ~= false end, function(on) ns.Group.SetGuild(on) end },
    dungeonIcons = { "Icons", function() return ns.db.dungeons ~= false end, function(on) ns.Dungeons.Set(on, "dungeons") end },
    dungeonNames = { "Names", function() return ns.db.dungeonNames ~= false end,
        function(on) ns.Dungeons.Set(on, "dungeonNames") end },
    dungeonLevels = { "Level ranges", function() return ns.db.dungeonLevels ~= false end,
        function(on) ns.Dungeons.Set(on, "dungeonLevels") end },
    cityDetail = { "City minimaps", function() return ns.db.cityDetail == true end,
        function(on) ns.ZoneLayer.SetCityDetail(on) end },
    underground = { "Underground", function() return ns.db.underground ~= false end,
        function(on) ns.Interiors.SetUnderground(on) end },
    undergroundAlpha = { "Underground opacity", function() return ns.Interiors.Alpha() end,
        function(v) ns.Interiors.SetAlpha(v) end, slider = { 0, 1, 20, Percent }, follows = "underground" },
    reveal = { "Reveal whole map", function() return ns.db.detail == "all" end,
        function(on) ns.SetDetail(on and "all" or "zones") end },
    shareGuild = { "Share position: guild", function() return ns.db.shareGuild == true end,
        function(on) ns.db.shareGuild = on end },
    shareFriends = { "Share position: friends", function() return ns.db.shareFriends ~= false end,
        function(on) ns.db.shareFriends = on end },
    openTo = { "Open the map on", function() return ns.db.openTo or "region" end,
        function(v) ns.db.openTo = v end,
        choices = { { "me", "Centred on me" }, { "last", "Last position" }, { "region", "Centred on region" } } },
    centre = { "Centre on me", button = function() ns.View.CenterOnPlayer() end },
    advanced = { "Advanced Options", button = function() ns.Tune.Toggle() end },
}

-- { "title", left, right }, { left key, right key }, { "wide", key, slider key }, { "select", key }, "-"
O.LAYOUT = {
    { "title", "Travel", "Dungeons" },
    { "flights", "dungeonIcons" },
    { "boats", "dungeonNames" },
    { "zeppelins", "dungeonLevels" },
    "-",
    { "title", "Map", nil },
    { "labels", "guild" },
    { "cityDetail" },
    { "wide", "underground", "undergroundAlpha" },
    { "select", "openTo" },
    "-",
    { "reveal" },
    "-",
    { "shareGuild", "shareFriends" },
    "-",
    { "centre", "advanced" },
}

-- The item called text (for tests and slash commands): { text, get, set, ... }, or nil.
function O.Item(text)
    for _, item in pairs(O.ITEMS) do
        if item[1] == text then return item end
    end
end

local panel, toggleButton
local widgets = {}                  -- every widget, refreshed together

local function Sound(on)
    if PlaySound and SOUNDKIT then
        PlaySound(on and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_OFF)
    end
end

local function Refresh()
    for _, w in ipairs(widgets) do w:Sync() end
end

local function Highlight(b)
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
end

-- A menu checkbox: the tick box, its checkmark, the text.
local function Checkbox(parent, item)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(COL_W, ROW_H)
    Highlight(b)
    local box = b:CreateTexture(nil, "ARTWORK")
    if ns.HasAtlas("common-dropdown-ticksquare") then box:SetAtlas("common-dropdown-ticksquare", true)
    else box:SetTexture("Interface\\Buttons\\UI-CheckBox-Up") box:SetSize(16, 16) end
    box:SetPoint("LEFT", 2, 0)
    local mark = b:CreateTexture(nil, "OVERLAY")
    if ns.HasAtlas("common-dropdown-icon-checkmark-yellow") then mark:SetAtlas("common-dropdown-icon-checkmark-yellow", true)
    else mark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check") mark:SetSize(16, 16) end
    mark:SetPoint("CENTER", box, "CENTER", 2, 1)
    local text = b:CreateFontString(nil, "OVERLAY", FONT)
    text:SetPoint("LEFT", box, "RIGHT", 7, 1)
    text:SetPoint("RIGHT", b, "RIGHT", -2, 1)
    text:SetJustifyH("LEFT")
    text:SetText(item[1])
    b.item = item
    function b.Sync() mark:SetShown(item[2]() and true or false) end
    b:SetScript("OnClick", function()
        local on = not item[2]()
        item[3](on)
        Sound(on)
        Refresh()
    end)
    return b
end

-- A menu button: its text, the highlight.
local function Action(parent, item)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(COL_W, ROW_H)
    Highlight(b)
    local text = b:CreateFontString(nil, "OVERLAY", FONT)
    text:SetPoint("LEFT", 4, 1)
    text:SetText(item[1])
    b.item = item
    function b.Sync() end
    b:SetScript("OnClick", function()
        Sound(true)
        O.Hide()
        item.button()
    end)
    return b
end

-- The game's slider, its value beside it; greyed while the option it follows is off.
local function Slider(parent, item, width)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(width, ROW_H)
    local value = holder:CreateFontString(nil, "OVERLAY", FONT)
    value:SetPoint("RIGHT", holder, "RIGHT", -2, 1)
    value:SetWidth(38)
    value:SetJustifyH("RIGHT")
    local lo, hi, steps, fmt = unpack(item.slider)
    local ok, s = pcall(CreateFrame, "Frame", nil, holder, "MinimalSliderWithSteppersTemplate")
    if not ok or not s or not s.Init then s = nil end
    if s then
        s:SetPoint("LEFT", holder, "LEFT", 0, 0)
        s:SetPoint("RIGHT", value, "LEFT", -4, 0)
        s:SetHeight(ROW_H)
        s:Init(item[2](), lo, hi, steps, {})
        if MinimalSliderWithSteppersMixin then
            s:RegisterCallback(MinimalSliderWithSteppersMixin.Event.OnValueChanged, function(_, v)
                v = lo + math.floor((v - lo) / (hi - lo) * steps + 0.5) * (hi - lo) / steps
                value:SetText(fmt(v))
                if math.abs(v - item[2]()) > 1e-6 then item[3](v) end
            end, holder)
        end
    end
    holder.item, holder.slider = item, s
    function holder.Sync()
        local on = not item.follows or O.ITEMS[item.follows][2]()
        value:SetText(fmt(item[2]()))
        value:SetTextColor(on and 1 or 0.5, on and 1 or 0.5, on and 1 or 0.5)
        if s then
            if s.SetValue then s:SetValue(item[2]()) end
            if s.SetEnabled then s:SetEnabled(on and true or false) end
        end
    end
    return holder
end

-- A choice of a few: its text, the game's dropdown (WowStyle1DropdownTemplate, radio entries) in the right column.
-- Where that template is missing, a button showing the choice that steps to the next when clicked.
local SELECT_H = 26

local function Select(parent, item)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(2 * COL_W + GAP, SELECT_H)
    local label = holder:CreateFontString(nil, "OVERLAY", FONT)
    label:SetPoint("LEFT", holder, "LEFT", 4, 1)
    label:SetText(item[1])
    holder.item = item
    local function Choose(v)
        if v ~= item[2]() then item[3](v) end
        Sound(true)
    end
    local ok, d = pcall(CreateFrame, "DropdownButton", nil, holder, "WowStyle1DropdownTemplate")
    if ok and d and d.SetupMenu then
        d:SetPoint("RIGHT", holder, "RIGHT", -2, 0)
        d:SetWidth(COL_W)
        d:SetupMenu(function(_, root)
            for _, c in ipairs(item.choices) do
                root:CreateRadio(c[2], function(v) return item[2]() == v end, Choose, c[1])
            end
        end)
        holder.dropdown = d
        function holder.Sync() if d.GenerateMenu then d:GenerateMenu() end end
        return holder
    end
    local b = CreateFrame("Button", nil, holder)
    b:SetPoint("RIGHT", holder, "RIGHT", -2, 0)
    b:SetSize(COL_W, ROW_H)
    Highlight(b)
    local text = b:CreateFontString(nil, "OVERLAY", FONT)
    text:SetPoint("LEFT", 4, 1)
    function holder.Sync()
        for _, c in ipairs(item.choices) do if c[1] == item[2]() then text:SetText(c[2] .. " >") end end
    end
    b:SetScript("OnClick", function()
        local n = #item.choices
        for i, c in ipairs(item.choices) do
            if c[1] == item[2]() then Choose(item.choices[i % n + 1][1]) break end
        end
        holder.Sync()
    end)
    holder.button = b
    return holder
end

local function Title(parent, text)
    local fs = parent:CreateFontString(nil, "OVERLAY", TITLE_FONT)
    fs:SetText(text or "")
    fs:SetJustifyH("LEFT")
    return fs
end

local function Divider(parent)
    local t = parent:CreateTexture(nil, "ARTWORK")
    t:SetTexture("Interface\\Common\\UI-TooltipDivider-Transparent")
    t:SetHeight(13)
    return t
end

local function Create()
    panel = CreateFrame("Frame", "JAGMapOptions", UIParent)
    panel:SetFrameStrata("FULLSCREEN_DIALOG")
    panel:SetClampedToScreen(true)
    panel:EnableMouse(true)
    panel:Hide()
    tinsert(UISpecialFrames, "JAGMapOptions")         -- Escape closes it
    local bg = panel:CreateTexture(nil, "BACKGROUND")
    if ns.HasAtlas("common-dropdown-bg") then
        bg:SetAtlas("common-dropdown-bg")
        bg:SetPoint("TOPLEFT", -10, 3)
        bg:SetPoint("BOTTOMRIGHT", 10, -3)
        bg:SetAlpha(0.925)
    else
        bg:SetColorTexture(0.05, 0.05, 0.05, 0.92)
        bg:SetAllPoints()
    end
    local y = -PAD
    local width = 2 * COL_W + GAP
    for _, row in ipairs(O.LAYOUT) do
        if row == "-" then
            local d = Divider(panel)
            d:SetPoint("TOPLEFT", PAD, y)
            d:SetPoint("TOPRIGHT", -PAD, y)
            y = y - 13
        elseif row[1] == "title" then
            local a, b = Title(panel, row[2]), Title(panel, row[3])
            a:SetPoint("TOPLEFT", PAD + 4, y - 3)
            b:SetPoint("TOPLEFT", PAD + COL_W + GAP + 4, y - 3)
            y = y - ROW_H
        elseif row[1] == "select" then
            local s = Select(panel, O.ITEMS[row[2]])
            s:SetPoint("TOPLEFT", PAD, y)
            widgets[#widgets + 1] = s
            y = y - SELECT_H
        elseif row[1] == "wide" then
            local cb = Checkbox(panel, O.ITEMS[row[2]])
            cb:SetPoint("TOPLEFT", PAD, y)
            widgets[#widgets + 1] = cb
            local sl = Slider(panel, O.ITEMS[row[3]], width - COL_W + 20)
            sl:SetPoint("TOPLEFT", PAD + COL_W - 20, y)
            widgets[#widgets + 1] = sl
            cb:SetWidth(COL_W - 24)
            y = y - ROW_H
        else
            for i = 1, 2 do
                local item = row[i] and O.ITEMS[row[i]]
                if item then
                    local w = item.button and Action(panel, item) or Checkbox(panel, item)
                    w:SetPoint("TOPLEFT", PAD + (i - 1) * (COL_W + GAP), y)
                    widgets[#widgets + 1] = w
                end
            end
            y = y - ROW_H
        end
    end
    panel:SetSize(width + 2 * PAD, -y + PAD - 4)
    -- a click anywhere else closes it (the options button toggles it itself)
    panel:SetScript("OnEvent", function(self)
        if not self:IsShown() or self:IsMouseOver() or (toggleButton and toggleButton:IsMouseOver()) then return end
        for _, w in ipairs(widgets) do
            if w.dropdown and w.dropdown.IsMenuOpen and w.dropdown:IsMenuOpen() then return end  -- (its own menu)
        end
        O.Hide()
    end)
    panel:SetScript("OnShow", function(self) pcall(self.RegisterEvent, self, "GLOBAL_MOUSE_DOWN") end)
    panel:SetScript("OnHide", function(self) pcall(self.UnregisterEvent, self, "GLOBAL_MOUSE_DOWN") end)
end

-- Open under the button (right edges together, so it grows left, clear of the game's quest log), or close.
function O.Toggle(button)
    if panel and panel:IsShown() then O.Hide() return end
    if not panel then Create() end
    toggleButton = button
    panel:ClearAllPoints()
    panel:SetPoint("TOPRIGHT", button, "BOTTOMRIGHT", 0, -2)
    Refresh()
    panel:Show()
    Sound(true)
end

function O.Hide() if panel then panel:Hide() end end
function O.IsShown() return panel ~= nil and panel:IsShown() end

-- The widget for an item (tests).
function O.Widget(text)
    for _, w in ipairs(widgets) do if w.item and w.item[1] == text then return w end end
end
