-- A dungeon's own map, in place of the world: opened by clicking a dungeon entrance (Map/Dungeons.lua) or, inside
-- a dungeon, by opening the map. The game's own picture of each floor (Data/DungeonMaps.lua: 4 x 3 tiles, the
-- picture their top-left 1002 x 668), fitted to the window; a dropdown in the game's style picks the floor (and the
-- instance, where several share an entrance: Blackrock Mountain); a World Map button (or right-click) goes back to the
-- world, and inside a dungeon a Dungeon Map button on the world map comes back, as Dungeon Journal's do.
--
-- With Dungeon Journal (ForeverDungeonJournal) installed, its map is used instead where it has one: it lays its own
-- dungeon map over the game's map frame (by itself inside a dungeon, or FDJ.PeekDungeonMap for an entrance), so
-- while that's up JAGMap's docked window steps aside (View.StepAside) and comes back when Journal lets go. Only
-- Journal's own functions are called; nothing of its is written.
local _, ns = ...
local DV = {}
ns.DungeonView = DV

local PIC_W, PIC_H = 1002, 668              -- the picture, inside 1024 x 768 of tiles
local TILE = 256

local panel, holder, top, tiles, title, dropdown, hint
local returnButton                          -- on the world map, inside a dungeon: back to its map
local CurrentInstances
local entries = {}                          -- the floors on offer: { inst = instance row, floor = n, data = floor }
local current                               -- the entry shown

local function Clean(v) if v ~= nil and not ns.IsSecret(v) then return v end end

local function Range(lo, hi)
    if not lo or lo <= 0 then return "" end
    local r, g, b = ns.Zones.LevelColor((lo + hi) / 2)
    return ns.Format(" |cff%02x%02x%02x(%s)|r", r * 255, g * 255, b * 255, lo == hi and tostring(hi) or (lo .. "-" .. hi))
end

---------------------------------------------------------------------------------------------------------------
-- Dungeon Journal

local function Journal()
    local F = _G.ForeverDungeonJournal_NS
    if type(F) == "table" and type(F.DUNGEON_MAPS) == "table" and type(F.PeekDungeonMap) == "function" then return F end
end

-- Journal's names for one of ours, where they differ ("The Deadmines", "Dire Maul: East", ...).
local ALIASES = {
    ["Deadmines"] = { "The Deadmines" },
    ["Stormwind Stockade"] = { "The Stockade" },
    ["Stratholme"] = { "Stratholme: Living", "Stratholme: Undead" },
    ["The Hall of Thanes"] = { "Hall of Thanes" },
}

local function JournalKeys(F, name)
    local out = {}
    local tries = ALIASES[name] or { name, (name:gsub(" %- ", ": ")), "The " .. name, (name:gsub("^The ", "")) }
    for _, k in ipairs(tries) do
        if F.DUNGEON_MAPS[k] then
            local dup = false
            for _, o in ipairs(out) do if o == k then dup = true end end
            if not dup then out[#out + 1] = k end
        end
    end
    return out
end

-- Whether Journal's map is up over the game's map frame.
function DV.JournalShown()
    local F = Journal()
    if not F or type(F.IsWorldMapOverlayAttached) ~= "function" then return false end
    local ok, on = pcall(F.IsWorldMapOverlayAttached)
    return ok and on == true
end

-- Whether Journal will put its own map up for the dungeon we're in.
local function JournalHasCurrent()
    local F = Journal()
    if not F or type(F.CurrentDungeon) ~= "function" then return false end
    local ok, name = pcall(F.CurrentDungeon)
    return ok and type(name) == "string" and F.DUNGEON_MAPS[name] ~= nil
end

---------------------------------------------------------------------------------------------------------------
-- The panel

local function Layout()
    if not panel then return end
    local w, h = panel:GetSize()
    if not w or w <= 0 or not h or h <= 0 then return end
    local k = math.min(w / PIC_W, h / PIC_H)
    holder:SetSize(PIC_W * k, PIC_H * k)
    for i, t in ipairs(tiles) do
        local col, row = (i - 1) % 4, math.floor((i - 1) / 4)
        t:SetSize(TILE * k, TILE * k)
        t:ClearAllPoints()
        t:SetPoint("TOPLEFT", holder, "TOPLEFT", col * TILE * k, -row * TILE * k)
    end
end

local function Show(entry)
    current = entry
    for i, t in ipairs(tiles) do t:SetTexture(entry.data.tiles[i], "CLAMP", "CLAMP", "TRILINEAR") end
    local inst = entry.inst
    title:SetText(inst[1] .. Range(inst[3], inst[4]))
    -- docked, the game's portrait hangs over the top-left corner: start past it
    if dropdown then
        dropdown:ClearAllPoints()
        dropdown:SetPoint("TOPLEFT", top, "TOPLEFT", ns.View.IsDocked() and 64 or 12, -10)
    end
    if dropdown and dropdown.GenerateMenu then dropdown:GenerateMenu() end      -- (its text: the floor picked)
end

local function SetupDropdown(dd, root)
    local multi = false
    for i = 2, #entries do if entries[i].inst ~= entries[1].inst then multi = true end end
    local last
    for _, e in ipairs(entries) do
        if multi and e.inst ~= last then
            root:CreateTitle(e.inst[1])
            last = e.inst
        end
        root:CreateRadio(e.data.name or e.inst[1], function() return current == e end, function() Show(e) end)
    end
end

local function Create()
    local viewport = ns.View.Viewport()
    panel = CreateFrame("Frame", nil, viewport)
    panel:SetAllPoints(viewport)
    panel:SetFrameLevel(viewport:GetFrameLevel() + 22)        -- (over the pins and titles, under the options)
    panel:EnableMouse(true)
    panel:EnableMouseWheel(true)
    panel:SetScript("OnMouseWheel", function() end)
    panel:SetScript("OnMouseUp", function(_, button) if button == "RightButton" then DV.Close() end end)
    panel:SetScript("OnSizeChanged", Layout)
    local bg = panel:CreateTexture(nil, "BACKGROUND", nil, -8)
    bg:SetAllPoints()
    bg:SetColorTexture(0.09, 0.08, 0.07, 1)
    local rock = panel:CreateTexture(nil, "BACKGROUND", nil, -7)
    rock:SetAllPoints()
    rock:SetTexture("Interface\\FrameGeneral\\UI-Background-Rock", "REPEAT", "REPEAT")
    rock:SetHorizTile(true)
    rock:SetVertTile(true)
    holder = CreateFrame("Frame", nil, panel)
    holder:SetPoint("CENTER")
    holder:SetClipsChildren(true)
    tiles = {}
    for i = 1, 12 do
        local t = holder:CreateTexture(nil, "ARTWORK")
        if t.SetSnapToPixelGrid then t:SetSnapToPixelGrid(false) t:SetTexelSnappingBias(0) end
        tiles[i] = t
    end
    -- over the picture: the dropdown, the dungeon's name and levels beside it, the hint
    top = CreateFrame("Frame", nil, panel)
    top:SetAllPoints(panel)
    top:SetFrameLevel(holder:GetFrameLevel() + 5)
    local ok, dd = pcall(CreateFrame, "DropdownButton", nil, top, "WowStyle1DropdownTemplate")
    if ok and dd and dd.SetupMenu then
        dd:SetPoint("TOPLEFT", top, "TOPLEFT", 12, -10)
        dd:SetWidth(200)
        dd:SetupMenu(SetupDropdown)
        dropdown = dd
    end
    title = top:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    if dropdown then title:SetPoint("LEFT", dropdown, "RIGHT", 10, 0) else title:SetPoint("TOPLEFT", top, "TOPLEFT", 64, -14) end
    title:SetTextColor(1, 1, 1)
    title:SetShadowColor(0, 0, 0, 1)
    title:SetShadowOffset(1, -1)
    -- back to the world, as Dungeon Journal's button (the game's red panel button, top right; left of our options)
    local world = CreateFrame("Button", nil, top, "UIPanelButtonTemplate")
    world:SetSize(130, 22)
    world:SetPoint("TOPRIGHT", top, "TOPRIGHT", -44, -8)
    world:SetText(WORLD_MAP or "World Map")
    world:SetScript("OnClick", function() DV.Close() end)
    hint = top:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    hint:SetPoint("BOTTOMLEFT", top, "BOTTOMLEFT", 10, 8)
    hint:SetText("Right-click: back to the world map")
    local back = top:CreateTexture(nil, "ARTWORK")
    back:SetColorTexture(0, 0, 0, 0.55)
    back:SetPoint("TOPLEFT", hint, "TOPLEFT", -6, 4)
    back:SetPoint("BOTTOMRIGHT", hint, "BOTTOMRIGHT", 6, -4)
    panel:Hide()
end

-- Open the maps of the instances behind an entrance (rows of Data/Dungeons.lua: { name, raid, min, max, players,
-- map }), on the floor named floorName if there is one. Returns false when none has a map.
-- Rows sharing a map whose floors aren't marked by wing (Scarlet Monastery's four) become one: the dungeon's own
-- name, and the wings' levels together.
local function Merge(instances)
    local out, byMap = {}, {}
    for _, inst in ipairs(instances or {}) do
        local floors = inst[6] and ns.DungeonMaps and ns.DungeonMaps[inst[6]]
        local tagged = false
        for _, f in ipairs(floors or {}) do if f.wing then tagged = true end end
        local m = not tagged and inst[6] and byMap[inst[6]]
        if m then
            m[1] = (m[1]:gsub(" %- .*$", ""))
            m[3], m[4] = math.min(m[3], inst[3]), math.max(m[4], inst[4])
        else
            local row = { inst[1], inst[2], inst[3], inst[4], inst[5], inst[6] }
            out[#out + 1] = row
            if not tagged and inst[6] then byMap[inst[6]] = row end
        end
    end
    return out
end

function DV.Open(instances, floorName)
    wipe(entries)
    for _, inst in ipairs(Merge(instances)) do
        local floors = inst[6] and ns.DungeonMaps and ns.DungeonMaps[inst[6]]
        if floors then
            -- a wing's own floors where they're marked (Blackrock Spire, Scarlet Monastery), else all of them
            local own = {}
            for i, f in ipairs(floors) do if f.wing == inst[1] then own[#own + 1] = i end end
            if #own == 0 then for i in ipairs(floors) do own[#own + 1] = i end end
            for _, i in ipairs(own) do entries[#entries + 1] = { inst = inst, floor = i, data = floors[i] } end
        end
    end
    if #entries == 0 then return false end
    if not panel then Create() end
    local pick = entries[1]
    if floorName then
        for _, e in ipairs(entries) do if e.data.name == floorName then pick = e break end end
    end
    panel:Show()
    Layout()
    Show(pick)
    if returnButton then returnButton:Hide() end
    return true
end

-- Inside a dungeon whose map we have, on the world map: a Dungeon Map button back to it.
local function UpdateReturn()
    local inside = not DV.IsShown() and not JournalHasCurrent() and CurrentInstances and CurrentInstances()
    if inside and not returnButton then
        local overlay = ns.View.Viewport()
        returnButton = CreateFrame("Button", nil, overlay, "UIPanelButtonTemplate")
        returnButton:SetSize(130, 22)
        returnButton:SetPoint("TOPRIGHT", overlay, "TOPRIGHT", -44, -8)
        returnButton:SetFrameLevel(overlay:GetFrameLevel() + 24)
        returnButton:SetText("Dungeon Map")
        returnButton:SetScript("OnClick", function() DV.OnMapOpen() end)
    end
    if returnButton then returnButton:SetShown(inside and true or false) end
end

function DV.Close()
    if panel then panel:Hide() end
    current = nil
    pcall(UpdateReturn)
end

function DV.IsShown() return panel ~= nil and panel:IsShown() end
function DV.ReturnShown() return returnButton ~= nil and returnButton:IsShown() end
function DV.Current() return current end

-- A dungeon entrance was clicked: Journal's map if it has one (and the game's map frame is up to show it on),
-- else ours.
function DV.OpenEntrance(instances)
    local how = DV.OpenEntranceHow(instances)
    if ns.db and ns.db.diag then
        ns.db.diag.dungeonClick = ((instances and instances[1] and instances[1][1]) or "?") .. ": " .. tostring(how)
    end
    return how ~= false
end

-- (returns "journal", true for ours, or false)
function DV.OpenEntranceHow(instances)
    local F = Journal()
    if F and ns.View.IsDocked() and WorldMapFrame and WorldMapFrame:IsShown() then
        local keys = {}
        for _, inst in ipairs(instances or {}) do
            for _, k in ipairs(JournalKeys(F, inst[1])) do keys[#keys + 1] = k end
        end
        if #keys > 0 then
            local ok, shown = pcall(F.PeekDungeonMap, keys[1], keys)
            if ok and shown then return "journal" end
        end
    end
    return DV.Open(instances)
end

-- The instance we're in (with a map of ours), as rows of Data/Dungeons.lua, or nil outside one.
function CurrentInstances()
    if not (IsInInstance and GetInstanceInfo) then return nil end
    local inside, kind = IsInInstance()
    if not Clean(inside) or (kind ~= "party" and kind ~= "raid") then return nil end
    local mapID = Clean(select(8, GetInstanceInfo()))
    if not mapID then return nil end
    local out = {}
    for _, e in ipairs(ns.DungeonData or {}) do
        for _, inst in ipairs(e.map and e[3] or e[4]) do
            if inst[6] == mapID and ns.DungeonMaps and ns.DungeonMaps[mapID] then out[#out + 1] = inst end
        end
    end
    return #out > 0 and out or nil
end

-- The map opened: inside a dungeon, its map (unless Journal shows its own); outside, the world.
function DV.OnMapOpen()
    local instances = CurrentInstances()
    if not instances then DV.Close() return end
    if JournalHasCurrent() then DV.Close() return end
    local sub = GetSubZoneText and Clean(GetSubZoneText())
    DV.Open(instances, sub ~= "" and sub or nil)
end

-- In a battleground or arena: the game's own map is that place's map, with everything the fight needs (bases and
-- objectives in their owners' colours, capture timers, flag carriers, your team), all of it the game's, so nothing
-- of ours is in the way in combat there.
local function InPvP()
    if not IsInInstance then return false end
    local inside, kind = IsInInstance()
    return Clean(inside) and (kind == "pvp" or kind == "arena") or false
end
DV.InPvP = InPvP

-- Docked, step aside while Journal's map is up over the game's map frame or you're in a battleground or arena, and
-- come back when that ends.
local stepped = false
local wait = 0
function DV.Tick(dt)
    wait = wait - dt
    if wait > 0 then return end
    wait = 0.1
    if not (ns.View and ns.View.IsDocked and ns.View.IsDocked()) then stepped = false return end
    local up = DV.JournalShown() or InPvP()
    if up ~= stepped then
        stepped = up
        ns.View.StepAside(up)
    end
end
local watcher = CreateFrame("Frame")
watcher:Hide()                                          -- (runs only while docked: View.Dock / Undock)
function DV.Watch(on)
    if on then watcher:Show() else watcher:Hide() stepped = false end
end
watcher:SetScript("OnUpdate", function(_, dt)
    local ok, err = pcall(DV.Tick, dt)
    if not ok then watcher:SetScript("OnUpdate", nil) ns.Break("journal", err) end
end)
