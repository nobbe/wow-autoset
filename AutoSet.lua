local ADDON = ...

-- Defaults used the first time a character loads the addon.
-- Settings are saved per character in AutoSetDB.
local function NewDB()
    -- specs[1] / specs[2] = dual spec slot 1 / 2
    return { enabled = true, specs = {}, mountEnabled = true, mountSet = "Mount", swimEnabled = false, swimSet = "Swim", pvpOnFlag = false, slotMode = true }
end

local db
local lastTry = {}

local function InPvP()
    local _, t = IsInInstance()
    if t == "pvp" or t == "arena" then return true end
    return db.pvpOnFlag and UnitIsPVP("player")
end

-- Forever uses dual spec slots (spec 1/2) instead of retail specializations.
local function SpecKey()
    if C_SpecializationInfo and C_SpecializationInfo.GetActiveSpecGroup then
        return C_SpecializationInfo.GetActiveSpecGroup()
    end
    if GetActiveTalentGroup then return GetActiveTalentGroup() end
end

local function NumSpecs()
    return GetNumSpecGroups and GetNumSpecGroups() or 2
end

local function SpecName(i)
    return "Spec " .. i
end

-- Key and display name for where the player is: the instance inside dungeons,
-- otherwise the map (zone) the player is in.
local function CurrentZone()
    if IsInInstance() then
        local name, _, _, _, _, _, _, id = GetInstanceInfo()
        if id then return "i" .. id, name end
    end
    local mapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    if mapID then return "m" .. mapID, GetZoneText() end
end

-- Creature type of the target (e.g. "Undead"). Wrapped in pcall since the client
-- may hand out restricted values that can't be compared.
local function TargetType()
    local ok, t = pcall(function()
        local ct = UnitCreatureType("target")
        if type(ct) == "string" and ct ~= "" then return ct end
    end)
    if ok then return t end
end

local function TargetName()
    local ok, n = pcall(function()
        local name = UnitName("target")
        if type(name) == "string" and name ~= "" then return name end
    end)
    if ok then return n end
end

-- Set picked from the last hostile NPC target. Kept when the target is cleared,
-- dead or friendly, so the gear doesn't flip back and forth while clicking around.
-- Name rules (e.g. a boss) win over creature type rules.
local targetSet, targetType, targetByName

local function UpdateTarget()
    if not db then return end
    local ok, hostile = pcall(function()
        return UnitExists("target") and not UnitIsPlayer("target") and not UnitIsDead("target")
            and UnitCanAttack("player", "target")
    end)
    if not ok or not hostile then return end
    local n, t = TargetName(), TargetType()
    if n and db.names[n] then
        targetSet, targetType, targetByName = db.names[n], n, true
    elseif t and db.targets[t] then
        targetSet, targetType, targetByName = db.targets[t], t, false
    else
        targetSet, targetType, targetByName = nil, nil, nil
    end
end

-- What AutoSet does inside raids: "full", "notarget" (default) or "off".
-- "notarget" only skips creature type rules; boss/NPC name rules still apply.
local RAID_MODES = { "full", "notarget", "off" }
local RAID_MODE_TEXT = { full = "Full", notarget = "No type rules", off = "Off" }

local function RaidMode()
    local _, t = IsInInstance()
    if t ~= "raid" then return nil end
    return db.raidMode or "notarget"
end

local function EquippedSetName()
    for _, id in ipairs(C_EquipmentSet.GetEquipmentSetIDs()) do
        local name, _, _, isEquipped = C_EquipmentSet.GetEquipmentSetInfo(id)
        if isEquipped then return name end
    end
end

local function Msg(text)
    print("|cff40c0ffAutoSet:|r " .. text)
end

local warned = {}  -- sets that failed to equip; warned once, retried every 5 s

local NOTHING_MISSING = "nothing found - all items look worn, try saving the set again"

local SLOT_NAMES = {
    "Head", "Neck", "Shoulder", "Shirt", "Chest", "Waist", "Legs", "Feet", "Wrist", "Hands",
    "Finger 1", "Finger 2", "Trinket 1", "Trinket 2", "Back", "Main hand", "Off hand", "Ranged", "Tabard",
}

-- Where an equipment set location points: "worn", "bags", "bank" or nil.
local function LocationPlace(loc)
    if EquipmentManager_GetLocationData then
        local d = EquipmentManager_GetLocationData(loc)
        if d then
            if d.isBags then return "bags" elseif d.isBank then return "bank" elseif d.isPlayer then return "worn", d.slot end
        end
    elseif EquipmentManager_UnpackLocation then
        local player, bank, bags, _, slot = EquipmentManager_UnpackLocation(loc)
        if bags then return "bags" elseif bank then return "bank" elseif player then return "worn", slot end
    end
end

-- Slots of a set that aren't worn right now, with the item and where it is.
local function MissingItems(id)
    local out = {}
    local ok, err = pcall(function()
        local ids = C_EquipmentSet.GetItemIDs and C_EquipmentSet.GetItemIDs(id) or {}
        local locs = C_EquipmentSet.GetItemLocations and C_EquipmentSet.GetItemLocations(id) or {}
        local ignored = C_EquipmentSet.GetIgnoredSlots and C_EquipmentSet.GetIgnoredSlots(id) or {}
        for slot = 1, 19 do
            local itemID, loc = ids[slot], locs[slot]
            if not ignored[slot] and type(itemID) == "number" and itemID > 0 then
                local where
                if loc == -1 then
                    where = "not found"  -- the item is gone (sold, destroyed, mailed...)
                elseif type(loc) == "number" and loc > 1 then
                    local place, wornSlot = LocationPlace(loc)
                    if place == "worn" and wornSlot ~= slot then place = "worn in another slot" end
                    if place ~= "worn" then where = place or "?" end
                elseif GetInventoryItemID("player", slot) ~= itemID then
                    where = "not worn"
                end
                if where then
                    local item = select(2, GetItemInfo(itemID)) or ("item " .. itemID)
                    out[#out + 1] = ("%s: %s (%s)"):format(SLOT_NAMES[slot] or slot, item, where)
                end
            end
        end
    end)
    if not ok then out[#out + 1] = "error: " .. tostring(err) end
    return out
end

local function Equip(name, reason)
    local id = name and C_EquipmentSet.GetEquipmentSetID(name)
    if not id then return false end
    local _, _, _, isEquipped = C_EquipmentSet.GetEquipmentSetInfo(id)
    if isEquipped then
        if warned[name] then Msg("|cff40ff40\"" .. name .. "\" equipped|r") end
        warned[name] = nil
    elseif (lastTry[name] or 0) + 5 < GetTime() then
        lastTry[name] = GetTime()  -- throttle so it doesn't spam if an item is in the bank
        if db.notify ~= false and not warned[name] then
            Msg(("%s -> %s (%s)"):format(EquippedSetName() or "?", name, reason or "?"))
        end
        C_EquipmentSet.UseEquipmentSet(id)
        C_Timer.After(2, function()
            local id2 = C_EquipmentSet.GetEquipmentSetID(name)
            if not id2 or warned[name] or InCombatLockdown() then return end
            local _, _, _, ok = C_EquipmentSet.GetEquipmentSetInfo(id2)
            if not ok then
                warned[name] = true
                local missing = MissingItems(id2)
                Msg(("|cffff4040couldn't fully equip \"%s\", still missing: %s. Retrying every 5 s.|r"):format(
                    name, #missing > 0 and table.concat(missing, ", ") or NOTHING_MISSING))
            end
        end)
    end
    return true
end

local setDialog  -- Automation dialog, created on first use

-- Don't enforce sets while the player is editing them.
local function EditingSets()
    local pane = (PaperDollFrame and PaperDollFrame.EquipmentManagerPane) or _G.PaperDollEquipmentManagerPane
    return (pane and pane:IsVisible()) or (setDialog and setDialog:IsShown()) or false
end

local function SetExists(name)
    return name and C_EquipmentSet.GetEquipmentSetID(name) and true or false
end

-- The set the rules pick right now, ignoring the mount rule. Also used for the macros.
local function Desired()
    if not db.enabled or RaidMode() == "off" then return end
    local zk = CurrentZone()
    local zone = zk and db.zones[zk]
    if zone and SetExists(zone.set) then return zone.set, "zone: " .. (zone.name or "?") end
    local key = SpecKey()
    local s = db.specs[key] or {}
    if InPvP() and SetExists(s.pvp) then return s.pvp, "PvP" end
    local tset = targetSet
    if RaidMode() == "notarget" and not targetByName then tset = nil end
    if SetExists(tset) then return tset, "target: " .. (targetType or "?") end
    if SetExists(s.normal) then return s.normal, key and SpecName(key) or "spec" end
end

local function MountRuleActive()
    return db.mountEnabled and IsMounted() and (db.mountInPvP or not InPvP())
        and (not RaidMode() or db.mountInRaid ~= false) and SetExists(db.mountSet)
end

-- Swimming: the set is worn after a second in the water and kept for three seconds after leaving
-- it, so wading along a shore doesn't swap gear back and forth. Mounted, the mount set wins.
local swimActive, swimSince, swimLost
local SWIM_DELAY, SWIM_HOLD = 1, 3

local function SwimRuleActive()
    if not (db.swimEnabled and (db.swimInPvP or not InPvP()) and SetExists(db.swimSet)) then
        swimActive, swimSince, swimLost = false, nil, nil
        return false
    end
    local now = GetTime()
    if IsSwimming() then
        swimLost = nil
        swimSince = swimSince or now
        if not swimActive and now - swimSince >= SWIM_DELAY then swimActive = true end
    else
        swimSince = nil
        if swimActive then
            swimLost = swimLost or now
            if now - swimLost >= SWIM_HOLD then swimActive, swimLost = false, nil end
        end
    end
    return swimActive
end

-- Fishing: a fishing pole in the main hand means "I'm fishing", so the fishing set is kept on
-- (it should contain the pole). Taking the pole off hands control back to the other rules.
local function FishingPoleWorn()
    local id = GetInventoryItemID("player", 16)
    if not id then return false end
    local info = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    if not info then return false end
    local _, _, _, _, _, classID, subClassID = info(id)
    return classID == 2 and subClassID == 20  -- weapon / fishing pole
end

local function FishingRuleActive()
    return db.fishEnabled and (db.fishInPvP or not InPvP()) and SetExists(db.fishSet) and FishingPoleWorn()
end

-- The sets that are only worn for a moment (mounted, swimming, fishing) and the one to go back to afterwards.
local function IsOverrideSet(name)
    return name and (name == db.mountSet or name == db.swimSet or name == db.fishSet)
end

-- Manual override: when the player puts on a set by hand (not AutoSet, not what the rules want),
-- that set is left alone until the situation changes: new zone, spec, mounting or combat.
local manualSet            -- set the player switched to, held until a trigger clears it
local lastSeen, seenInit   -- set worn on the previous check
local autoTarget           -- set AutoSet itself last asked for
local wasSwimming

local function ClearManual()
    manualSet = nil
end

-- What the rules pick right now: name, reason and whether it is a temporary override set.
local function PickSet(swimming)
    if MountRuleActive() then return db.mountSet, "mounted", true end
    if swimming then return db.swimSet, "swimming", true end
    if FishingRuleActive() then return db.fishSet, "fishing", true end
    local name, reason = Desired()
    return name, reason, false
end

local function Evaluate()
    if not db or not db.enabled or InCombatLockdown() or UnitIsDeadOrGhost("player") then return end
    if EditingSets() or RaidMode() == "off" then return end
    local swimming = SwimRuleActive()
    if swimming and not wasSwimming then ClearManual() end  -- starting to swim ends a manual hold
    wasSwimming = swimming
    local name, reason, override = PickSet(swimming)
    local cur = EquippedSetName()

    if db.manualOverride ~= false then
        if not seenInit then
            seenInit, lastSeen = true, cur
        elseif cur ~= lastSeen then
            lastSeen = cur
            if cur and cur ~= autoTarget and cur ~= name then manualSet = cur end
        end
        if manualSet then
            if cur == manualSet then return end  -- hold what the player chose
            manualSet = nil
        end
    else
        manualSet = nil
    end

    if override then
        -- remember what was worn before, so it can be restored afterwards
        if cur and not IsOverrideSet(cur) then db.preMount = cur end
        autoTarget = name
        Equip(name, reason)
        return
    end
    if name then
        autoTarget = name
        Equip(name, reason)
        db.preMount = nil
        return
    end
    -- no rule: restore the set worn before mounting
    if db.preMount then
        autoTarget = db.preMount
        if cur == db.preMount or not Equip(db.preMount, "dismounted") then db.preMount = nil end
    end
end

-- === Macros ===
-- For each spell in db.macros a per-character macro "AS <spell>" is kept up to date:
-- it first equips the set the rules want (ignoring the mount rule), then casts the spell.
-- A key press may swap armor out of combat, so e.g. Charge from a mount gets the right gear.

local function MacroName(spell)
    return ("AS " .. spell):sub(1, 16)
end

local function MacroBody(spell)
    local set = Desired()
    if not set and db.enabled and RaidMode() ~= "off" and (IsMounted() or swimActive) then set = db.preMount end
    -- don't undo a set the player chose by hand, or the fishing set
    if manualSet or (db.enabled and FishingRuleActive()) then set = nil end
    local body = "#showtooltip " .. spell .. "\n"
    if set then body = body .. "/equipset " .. set .. "\n" end
    return body .. "/cast " .. spell
end

local macrosReady = false

local function UpdateMacros()
    if not db or not macrosReady or InCombatLockdown() then return end
    for spell in pairs(db.macros) do
        local name, body = MacroName(spell), MacroBody(spell)
        local idx = GetMacroIndexByName(name)
        if idx and idx > 0 then
            if GetMacroBody(idx) ~= body then EditMacro(idx, name, nil, body) end
        else
            local _, perChar = GetNumMacros()
            if perChar >= (MAX_CHARACTER_MACROS or 18) then
                Msg("|cffff4040no free character macro slot for " .. name .. "|r")
            else
                CreateMacro(name, "INV_MISC_QUESTIONMARK", body, true)
            end
        end
    end
end

local function RemoveMacro(spell)
    db.macros[spell] = nil
    if InCombatLockdown() then return end
    local idx = GetMacroIndexByName(MacroName(spell))
    if idx and idx > 0 then DeleteMacro(idx) end
end

-- === Shared UI building blocks ===

local frames = {}  -- all windows; each has .widgets with :Refresh()

local function RefreshAll()
    for _, fr in ipairs(frames) do
        if fr:IsShown() then
            for _, w in ipairs(fr.widgets) do w.Refresh() end
        end
    end
end

local function Changed()
    lastTry = {}
    RefreshAll()
    Evaluate()
    UpdateMacros()
end

local function NewWindow(name, width)
    local fr = CreateFrame("Frame", name, UIParent, "BasicFrameTemplateWithInset")
    fr:SetFrameStrata("DIALOG")
    fr:SetWidth(width)
    fr:SetPoint("CENTER")
    fr:SetClampedToScreen(true)
    fr:SetMovable(true)
    fr:EnableMouse(true)
    fr:RegisterForDrag("LeftButton")
    fr:SetScript("OnDragStart", fr.StartMoving)
    fr:SetScript("OnDragStop", fr.StopMovingOrSizing)
    fr:SetScript("OnShow", RefreshAll)
    tinsert(UISpecialFrames, name)  -- Esc closes the window
    fr.widgets = {}
    fr.title = fr.TitleText
    if not fr.title then
        fr.title = fr:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        fr.title:SetPoint("TOP", 0, -6)
    end
    frames[#frames + 1] = fr
    return fr
end

local function SetNames()
    local t = {}
    for _, id in ipairs(C_EquipmentSet.GetEquipmentSetIDs()) do
        t[#t + 1] = (C_EquipmentSet.GetEquipmentSetInfo(id))
    end
    table.sort(t)
    return t
end

-- Button that cycles through the sets: left-click next, right-click previous.
local function CycleButton(fr, getter, setter)
    local b = CreateFrame("Button", nil, fr, "UIPanelButtonTemplate")
    b:SetSize(150, 22)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b.Refresh = function()
        local v = getter()
        if not v then
            b:SetText("|cff888888(none)|r")
        elseif C_EquipmentSet.GetEquipmentSetID(v) then
            b:SetText(v)
        else
            b:SetText("|cffff4040" .. v .. " (missing)|r")
        end
    end
    b:SetScript("OnClick", function(_, button)
        local opts = SetNames()
        local cur = 0
        for i, n in ipairs(opts) do
            if n == getter() then cur = i end
        end
        local step = button == "RightButton" and -1 or 1
        setter(opts[(cur + step) % (#opts + 1)])  -- index 0 = (none)
        Changed()
    end)
    fr.widgets[#fr.widgets + 1] = b
    return b
end

local function Check(fr, label, getter, setter)
    local c = CreateFrame("CheckButton", nil, fr, "UICheckButtonTemplate")
    c:SetSize(24, 24)
    c.label = c:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    c.label:SetPoint("LEFT", c, "RIGHT", 4, 0)
    c.label:SetText(label)
    c.Refresh = function() c:SetChecked(getter() and true or false) end
    c:SetScript("OnClick", function()
        setter(c:GetChecked() and true or false)
        Changed()
    end)
    fr.widgets[#fr.widgets + 1] = c
    return c
end

local function Text(fr, template, text, x, y)
    local fs = fr:CreateFontString(nil, "ARTWORK", template)
    fs:SetPoint("TOPLEFT", x, y)
    fs:SetText(text)
    return fs
end

-- Zone and target rules as text, for one set or (setName nil) all sets.
local function RuleSummary(setName)
    local zones, targets, names = {}, {}, {}
    for _, z in pairs(db.zones) do
        if not setName then
            zones[#zones + 1] = (z.name or "?") .. " -> " .. z.set
        elseif z.set == setName then
            zones[#zones + 1] = z.name or "?"
        end
    end
    local function collect(rules, out)
        for k, set in pairs(rules) do
            if not setName then
                out[#out + 1] = k .. " -> " .. set
            elseif set == setName then
                out[#out + 1] = k
            end
        end
        table.sort(out)
    end
    collect(db.targets, targets)
    collect(db.names, names)
    table.sort(zones)
    local function list(t) return #t > 0 and table.concat(t, ", ") or "(none)" end
    return "Zones: " .. list(zones) .. "\nTarget types: " .. list(targets) .. "\nBosses/NPCs: " .. list(names)
end

local function SpecLabel(fr, i, x, y)
    local label = Text(fr, "GameFontHighlight", "", x, y)
    fr.widgets[#fr.widgets + 1] = {
        Refresh = function()
            local name = SpecName(i)
            label:SetText(SpecKey() == i and ("|cff40ff40" .. name .. " (active)|r") or name)
        end,
    }
    return label
end

-- === Overview window (/autoset) ===

local panel

local function BuildPanel()
    panel = NewWindow("AutoSetPanel", 470)
    panel.title:SetText("AutoSet")

    Text(panel, "GameFontNormal", "Spec", 16, -34)
    Text(panel, "GameFontNormal", "Normal", 140, -34)
    Text(panel, "GameFontNormal", "PvP (BG/arena)", 300, -34)

    local y = -56
    for i = 1, NumSpecs() do
        SpecLabel(panel, i, 16, y - 4)
        for col, field in ipairs({ "normal", "pvp" }) do
            local b = CycleButton(panel,
                function() return db.specs[i] and db.specs[i][field] end,
                function(v)
                    db.specs[i] = db.specs[i] or {}
                    db.specs[i][field] = v
                end)
            b:SetPoint("TOPLEFT", col == 1 and 140 or 300, y)
        end
        y = y - 30
    end

    y = y - 8
    Check(panel, "When mounted", function() return db.mountEnabled end, function(v) db.mountEnabled = v end)
        :SetPoint("TOPLEFT", 12, y)
    CycleButton(panel, function() return db.mountSet end, function(v) db.mountSet = v end)
        :SetPoint("TOPLEFT", 140, y)
    y = y - 30
    Check(panel, "Use mount set in BGs/arena",
        function() return db.mountInPvP end, function(v) db.mountInPvP = v end)
        :SetPoint("TOPLEFT", 12, y)
    y = y - 28
    Check(panel, "When swimming", function() return db.swimEnabled end, function(v) db.swimEnabled = v end)
        :SetPoint("TOPLEFT", 12, y)
    CycleButton(panel, function() return db.swimSet end, function(v) db.swimSet = v end)
        :SetPoint("TOPLEFT", 140, y)
    y = y - 30
    Check(panel, "Use swim set in BGs/arena",
        function() return db.swimInPvP end, function(v) db.swimInPvP = v end)
        :SetPoint("TOPLEFT", 12, y)
    y = y - 28
    Check(panel, "When fishing (pole in main hand)", function() return db.fishEnabled end, function(v) db.fishEnabled = v end)
        :SetPoint("TOPLEFT", 12, y)
    CycleButton(panel, function() return db.fishSet end, function(v) db.fishSet = v end)
        :SetPoint("TOPLEFT", 140, y)
    y = y - 30
    Check(panel, "Use fishing set in BGs/arena",
        function() return db.fishInPvP end, function(v) db.fishInPvP = v end)
        :SetPoint("TOPLEFT", 12, y)
    y = y - 28
    Check(panel, "Keep a set I put on by hand (until zone/spec/mount/combat)",
        function() return db.manualOverride ~= false end,
        function(v) db.manualOverride = v; ClearManual() end)
        :SetPoint("TOPLEFT", 12, y)
    y = y - 28
    Check(panel, "Use PvP set when PvP flagged in the world",
        function() return db.pvpOnFlag end, function(v) db.pvpOnFlag = v end)
        :SetPoint("TOPLEFT", 12, y)
    y = y - 30
    Text(panel, "GameFontHighlight", "In raids", 16, y - 4)
    local raidBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    raidBtn:SetSize(150, 22)
    raidBtn:SetPoint("TOPLEFT", 140, y)
    raidBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    raidBtn.Refresh = function() raidBtn:SetText(RAID_MODE_TEXT[db.raidMode or "notarget"]) end
    raidBtn:SetScript("OnClick", function(_, button)
        local cur = 1
        for i, m in ipairs(RAID_MODES) do
            if m == (db.raidMode or "notarget") then cur = i end
        end
        local step = button == "RightButton" and -1 or 1
        db.raidMode = RAID_MODES[(cur - 1 + step) % #RAID_MODES + 1]
        Changed()
    end)
    panel.widgets[#panel.widgets + 1] = raidBtn
    y = y - 30
    Check(panel, "Use mount set in raids",
        function() return db.mountInRaid ~= false end, function(v) db.mountInRaid = v end)
        :SetPoint("TOPLEFT", 12, y)
    y = y - 28
    Check(panel, "Chat message when swapping",
        function() return db.notify ~= false end, function(v) db.notify = v end)
        :SetPoint("TOPLEFT", 12, y)
    y = y - 28
    Check(panel, "AutoSet enabled (/autoset pause or key binding)",
        function() return db.enabled end, function(v) db.enabled = v end)
        :SetPoint("TOPLEFT", 12, y)
    y = y - 32
    local rules = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    rules:SetPoint("TOPLEFT", 16, y)
    rules:SetWidth(438)
    rules:SetJustifyH("LEFT")
    panel.widgets[#panel.widgets + 1] = { Refresh = function() rules:SetText(RuleSummary()) end }
    y = y - 52

    -- Macros: type a spell, press the button to add or remove its "AS <spell>" macro.
    Text(panel, "GameFontNormal", "Macro (equip right set, then cast)", 16, y)
    y = y - 22
    local box = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
    box:SetSize(150, 20)
    box:SetPoint("TOPLEFT", 22, y)
    box:SetAutoFocus(false)
    box:SetText("Charge")
    local macroBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    macroBtn:SetSize(130, 22)
    macroBtn:SetPoint("LEFT", box, "RIGHT", 10, 0)
    local function Spell()
        local s = strtrim(box:GetText() or "")
        return s ~= "" and s or nil
    end
    macroBtn.Refresh = function()
        local s = Spell()
        macroBtn:SetText(s and db.macros[s] and "Remove macro" or "Create macro")
        macroBtn:SetEnabled(s ~= nil and not InCombatLockdown())
    end
    macroBtn:SetScript("OnClick", function()
        local s = Spell()
        if not s then return end
        if db.macros[s] then
            RemoveMacro(s)
        else
            db.macros[s] = true
            Msg("created macro \"" .. MacroName(s) .. "\" - drag it to your bars from /macro (character tab)")
        end
        Changed()
    end)
    box:SetScript("OnTextChanged", macroBtn.Refresh)
    box:SetScript("OnEnterPressed", box.ClearFocus)
    box:SetScript("OnEscapePressed", box.ClearFocus)
    panel.widgets[#panel.widgets + 1] = macroBtn
    y = y - 26
    local macroList = Text(panel, "GameFontHighlightSmall", "", 16, y)
    panel.widgets[#panel.widgets + 1] = {
        Refresh = function()
            local t = {}
            for s in pairs(db.macros) do t[#t + 1] = MacroName(s) end
            table.sort(t)
            macroList:SetText("Macros: " .. (#t > 0 and table.concat(t, ", ") or "(none)"))
        end,
    }
    y = y - 22
    Text(panel, "GameFontDisableSmall", "Left-click: next set   Right-click: previous", 16, y)

    panel:SetHeight(-y + 26)
    panel:Hide()
end

-- === Automation for a single set (gear menu) ===

local currentSet  -- name of the set the dialog is showing

local function BuildSetDialog()
    setDialog = NewWindow("AutoSetSetDialog", 300)

    local y = -32
    for i = 1, NumSpecs() do
        SpecLabel(setDialog, i, 16, y)
        y = y - 20
        for _, field in ipairs({ "normal", "pvp" }) do
            Check(setDialog, field == "normal" and ("Use in spec " .. i) or ("Use in spec " .. i .. " for PvP (BG/arena)"),
                function() return db.specs[i] and db.specs[i][field] == currentSet end,
                function(v)
                    db.specs[i] = db.specs[i] or {}
                    if v then
                        db.specs[i][field] = currentSet
                    elseif db.specs[i][field] == currentSet then
                        db.specs[i][field] = nil
                    end
                end):SetPoint("TOPLEFT", 24, y)
            y = y - 24
        end
        y = y - 6
    end

    Check(setDialog, "Use when mounted",
        function() return db.mountEnabled and db.mountSet == currentSet end,
        function(v)
            if v then
                db.mountSet, db.mountEnabled = currentSet, true
            elseif db.mountSet == currentSet then
                db.mountSet = nil
            end
        end):SetPoint("TOPLEFT", 12, y)
    y = y - 24
    Check(setDialog, "Also in BGs/arena",
        function() return db.mountInPvP end, function(v) db.mountInPvP = v end)
        :SetPoint("TOPLEFT", 24, y)
    y = y - 24
    Check(setDialog, "Also in raids",
        function() return db.mountInRaid ~= false end, function(v) db.mountInRaid = v end)
        :SetPoint("TOPLEFT", 24, y)
    y = y - 30

    Check(setDialog, "Use when swimming",
        function() return db.swimEnabled and db.swimSet == currentSet end,
        function(v)
            if v then
                db.swimSet, db.swimEnabled = currentSet, true
            elseif db.swimSet == currentSet then
                db.swimSet = nil
            end
        end):SetPoint("TOPLEFT", 12, y)
    y = y - 24
    Check(setDialog, "Also in BGs/arena",
        function() return db.swimInPvP end, function(v) db.swimInPvP = v end)
        :SetPoint("TOPLEFT", 24, y)
    y = y - 30

    Check(setDialog, "Use when fishing (pole in main hand)",
        function() return db.fishEnabled and db.fishSet == currentSet end,
        function(v)
            if v then
                db.fishSet, db.fishEnabled = currentSet, true
            elseif db.fishSet == currentSet then
                db.fishSet = nil
            end
        end):SetPoint("TOPLEFT", 12, y)
    y = y - 30

    local zoneCheck = Check(setDialog, "",
        function()
            local k = CurrentZone()
            return k and db.zones[k] and db.zones[k].set == currentSet
        end,
        function(v)
            local k, name = CurrentZone()
            if not k then return end
            if v then
                db.zones[k] = { set = currentSet, name = name }
            elseif db.zones[k] and db.zones[k].set == currentSet then
                db.zones[k] = nil
            end
        end)
    zoneCheck:SetPoint("TOPLEFT", 12, y)
    setDialog.widgets[#setDialog.widgets + 1] = {
        Refresh = function()
            local k, name = CurrentZone()
            zoneCheck.label:SetText("Use in this zone: " .. (name or "?"))
            zoneCheck:SetEnabled(k ~= nil)
        end,
    }
    y = y - 24

    local targetCheck = Check(setDialog, "",
        function()
            local t = TargetType()
            return t and db.targets[t] == currentSet
        end,
        function(v)
            local t = TargetType()
            if not t then return end
            if v then
                db.targets[t] = currentSet
            elseif db.targets[t] == currentSet then
                db.targets[t] = nil
            end
        end)
    targetCheck:SetPoint("TOPLEFT", 12, y)
    setDialog.widgets[#setDialog.widgets + 1] = {
        Refresh = function()
            local t = TargetType()
            targetCheck.label:SetText("Use vs target type: " .. (t or "(target a mob)"))
            targetCheck:SetEnabled(t ~= nil)
        end,
    }
    y = y - 24

    -- name of the target if it's an NPC (bosses etc.), for name rules
    local function NpcName()
        local ok, npc = pcall(function() return UnitExists("target") and not UnitIsPlayer("target") end)
        return ok and npc and TargetName() or nil
    end
    local nameCheck = Check(setDialog, "",
        function()
            local n = NpcName()
            return n and db.names[n] == currentSet
        end,
        function(v)
            local n = NpcName()
            if not n then return end
            if v then
                db.names[n] = currentSet
            elseif db.names[n] == currentSet then
                db.names[n] = nil
            end
        end)
    nameCheck:SetPoint("TOPLEFT", 12, y)
    setDialog.widgets[#setDialog.widgets + 1] = {
        Refresh = function()
            local n = NpcName()
            nameCheck.label:SetText("Use vs this NPC: " .. (n or "(target a boss/NPC)"))
            nameCheck:SetEnabled(n ~= nil)
        end,
    }
    y = y - 30

    local rules = setDialog:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    rules:SetPoint("TOPLEFT", 16, y)
    rules:SetWidth(268)
    rules:SetJustifyH("LEFT")
    setDialog.widgets[#setDialog.widgets + 1] = { Refresh = function() rules:SetText(RuleSummary(currentSet)) end }
    y = y - 46

    local clear = CreateFrame("Button", nil, setDialog, "UIPanelButtonTemplate")
    clear:SetSize(200, 22)
    clear:SetPoint("TOPLEFT", 16, y)
    clear:SetText("Clear zone/target rules")
    clear:SetScript("OnClick", function()
        for k, z in pairs(db.zones) do
            if z.set == currentSet then db.zones[k] = nil end
        end
        for t, set in pairs(db.targets) do
            if set == currentSet then db.targets[t] = nil end
        end
        for n, set in pairs(db.names) do
            if set == currentSet then db.names[n] = nil end
        end
        targetSet, targetType, targetByName = nil, nil, nil
        Changed()
    end)
    y = y - 32
    Text(setDialog, "GameFontDisableSmall", "All rules: /autoset", 16, y)

    setDialog:SetHeight(-y + 24)
    setDialog:Hide()
    -- close together with the character window (the dialog also pauses AutoSet while open)
    if CharacterFrame then
        CharacterFrame:HookScript("OnHide", function() setDialog:Hide() end)
    end
end

local function OpenSetDialog(setID, anchor)
    if not db then return end
    local name = C_EquipmentSet.GetEquipmentSetInfo(setID)
    if not name then return end
    if not setDialog then BuildSetDialog() end
    currentSet = name
    setDialog.title:SetText("Automation: " .. name)
    setDialog:ClearAllPoints()
    local cf = CharacterFrame and CharacterFrame:IsShown() and CharacterFrame
    if cf then
        setDialog:SetPoint("TOPLEFT", cf, "TOPRIGHT", 4, 0)
    elseif anchor then
        setDialog:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 4, 0)
    else
        setDialog:SetPoint("CENTER")
    end
    setDialog:Show()
    RefreshAll()
end

-- Adds "Automation" to the gear menu. The tag on Blizzard's menu may differ
-- between client versions, so several candidates are tried.
local menuWorks = false

local function SetIDFrom(owner)
    if not owner then return end
    if owner.setID then return owner.setID end
    local p = owner.GetParent and owner:GetParent()
    return p and p.setID
end

local function AddMenuEntry(owner, root)
    local setID = SetIDFrom(owner)
    if not setID then return end
    menuWorks = true
    root:CreateDivider()
    root:CreateButton("Automation", function() OpenSetDialog(setID, owner) end)
end

if Menu and Menu.ModifyMenu then
    for _, tag in ipairs({
        "MENU_PAPERDOLL_EQUIPMENT_SET", "MENU_PAPERDOLL_EQUIPMENTSET", "MENU_EQUIPMENT_SET",
        "MENU_GEAR_SET", "MENU_PAPERDOLL_FRAME",
    }) do
        Menu.ModifyMenu(tag, AddMenuEntry)
    end
end

-- Fallback: if the menu entry didn't show up, open the Automation dialog next
-- to the character frame when the gear button is clicked.
local function HookSetButton(frame)
    local edit = frame and frame.EditButton
    if not edit or edit.autoSetHooked then return end
    edit.autoSetHooked = true
    edit:HookScript("OnClick", function()
        C_Timer.After(0, function()
            if not menuWorks and frame.setID then OpenSetDialog(frame.setID, frame) end
        end)
    end)
end

local function HookEquipmentPane()
    local pane = (PaperDollFrame and PaperDollFrame.EquipmentManagerPane) or _G.PaperDollEquipmentManagerPane
    local sb = pane and pane.ScrollBox
    if sb and ScrollUtil and ScrollUtil.AddAcquiredFrameCallback then
        ScrollUtil.AddAcquiredFrameCallback(sb, function(_, frame) HookSetButton(frame) end, pane, true)
    end
end

-- === Events ===

local f = CreateFrame("Frame")
for _, e in ipairs({
    "ADDON_LOADED", "PLAYER_LOGIN", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED",
    "ZONE_CHANGED_NEW_AREA", "PLAYER_MOUNT_DISPLAY_CHANGED", "EQUIPMENT_SETS_CHANGED",
    "ACTIVE_TALENT_GROUP_CHANGED", "PLAYER_SPECIALIZATION_CHANGED", "UNIT_FACTION",
    "PLAYER_TARGET_CHANGED", "PLAYER_REGEN_DISABLED", "BAG_UPDATE_DELAYED", "PLAYERBANKSLOTS_CHANGED", "UNIT_INVENTORY_CHANGED",
}) do pcall(f.RegisterEvent, f, e) end

f:SetScript("OnEvent", function(_, event, arg1)
    if event == "BAG_UPDATE_DELAYED" or event == "PLAYERBANKSLOTS_CHANGED" or event == "UNIT_INVENTORY_CHANGED" then
        -- items moved: retry a set that failed right away instead of waiting
        if event == "UNIT_INVENTORY_CHANGED" and arg1 ~= "player" then return end
        -- (at most once a second, since our own swaps fire these events too)
        if next(warned) then
            for name in pairs(warned) do
                lastTry[name] = math.min(lastTry[name] or 0, GetTime() - 4)
            end
            Evaluate()
        end
        return
    end
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON then return end
        AutoSetDB = AutoSetDB or NewDB()
        AutoSetDB.specs = AutoSetDB.specs or {}
        AutoSetDB.zones = AutoSetDB.zones or {}      -- zone key -> { set, name }
        AutoSetDB.targets = AutoSetDB.targets or {}  -- creature type -> set
        AutoSetDB.names = AutoSetDB.names or {}      -- NPC/boss name -> set
        AutoSetDB.macros = AutoSetDB.macros or {}    -- spell -> true
        if not AutoSetDB.slotMode then
            -- old settings were keyed by retail spec index and don't match the slots
            AutoSetDB.specs = {}
            AutoSetDB.slotMode = true
        end
        db = AutoSetDB
        return
    end
    if event == "PLAYER_LOGIN" then
        HookEquipmentPane()
    end
    if event == "UNIT_FACTION" and arg1 ~= "player" then return end
    -- a new situation ends the hold on a set the player put on by hand
    if event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" or event == "PLAYER_REGEN_DISABLED"
        or event == "PLAYER_MOUNT_DISPLAY_CHANGED" or event == "ACTIVE_TALENT_GROUP_CHANGED"
        or event == "PLAYER_SPECIALIZATION_CHANGED" then
        ClearManual()
    end
    if event == "PLAYER_ENTERING_WORLD" and not macrosReady then
        -- the macro list may not be loaded right at login; wait so no duplicates get created
        C_Timer.After(3, function() macrosReady = true; UpdateMacros() end)
    end
    if event == "ZONE_CHANGED_NEW_AREA" or event == "PLAYER_ENTERING_WORLD" then
        targetSet, targetType, targetByName = nil, nil, nil
    elseif event == "PLAYER_TARGET_CHANGED" then
        UpdateTarget()
    end
    Changed()
end)
C_Timer.NewTicker(1, Evaluate)

-- Pause/resume; also used by the key binding in Bindings.xml.
function AutoSet_Toggle()
    if not db then return end
    db.enabled = not db.enabled
    Msg(db.enabled and "|cff40ff40resumed|r" or "|cffffd000paused|r")
    Changed()
end

BINDING_HEADER_AUTOSET = "AutoSet"
BINDING_NAME_AUTOSET_TOGGLE = "Pause / resume AutoSet"

SLASH_AUTOSET1 = "/autoset"
SlashCmdList.AUTOSET = function(msg)
    if msg == "pause" then
        AutoSet_Toggle()
        return
    end
    if msg == "auto" then
        ClearManual()
        Msg("manual hold cleared")
        Evaluate()
        return
    end
    if msg == "debug" then
        local function call(fn, ...)
            if type(fn) ~= "function" then return "missing" end
            local ok, a, b = pcall(fn, ...)
            if not ok then return "error" end
            return tostring(a) .. (b ~= nil and (", " .. tostring(b)) or "")
        end
        local csi = C_SpecializationInfo or {}
        print("AutoSet debug:")
        print("  GetSpecialization = " .. call(GetSpecialization))
        print("  GetNumSpecializations = " .. call(GetNumSpecializations))
        print("  GetSpecializationInfo(1..3) = " .. call(GetSpecializationInfo, 1) .. " | "
            .. call(GetSpecializationInfo, 2) .. " | " .. call(GetSpecializationInfo, 3))
        print("  GetActiveTalentGroup = " .. call(GetActiveTalentGroup))
        print("  GetNumTalentGroups = " .. call(GetNumTalentGroups))
        print("  GetActiveSpecGroup = " .. call(GetActiveSpecGroup))
        print("  GetNumSpecGroups = " .. call(GetNumSpecGroups))
        print("  C_SpecializationInfo.GetActiveSpecGroup = " .. call(csi.GetActiveSpecGroup))
        print("  C_SpecializationInfo.GetNumSpecGroups = " .. call(csi.GetNumSpecGroups))
        return
    end
    if not db then return end
    if msg == "status" then
        local s = db.specs[SpecKey()] or {}
        print(("AutoSet: spec = %s (%s), normal = %s, PvP set = %s, in PvP = %s"):format(
            tostring(SpecKey()), SpecKey() and SpecName(SpecKey()) or "?",
            tostring(s.normal), tostring(s.pvp), tostring(InPvP() and true or false)))
        print(("AutoSet: equipped = %s, mount set = %s, mounted = %s, before mount = %s, gear menu = %s, paused (editing) = %s"):format(
            tostring(EquippedSetName()), tostring(db.mountSet), tostring(IsMounted()),
            tostring(db.preMount), menuWorks and "yes" or "no/unknown", tostring(EditingSets())))
        print(("AutoSet: swim set = %s (%s), swimming = %s, swim rule active = %s"):format(
            tostring(db.swimSet), db.swimEnabled and "on" or "off", tostring(IsSwimming() and true or false), tostring(swimActive and true or false)))
        local zk, zname = CurrentZone()
        print(("AutoSet: zone = %s (%s), zone set = %s, target = %s / %s, target set = %s (from %s)"):format(
            tostring(zname), tostring(zk), tostring(zk and db.zones[zk] and db.zones[zk].set),
            tostring(TargetName()), tostring(TargetType()), tostring(targetSet), tostring(targetType)))
        print(("AutoSet: fish set = %s (%s), pole worn = %s, fishing rule active = %s, manual hold = %s"):format(
            tostring(db.fishSet), db.fishEnabled and "on" or "off", tostring(FishingPoleWorn()),
            tostring(FishingRuleActive() and true or false), tostring(manualSet)))
        print(("AutoSet: wanted set = %s"):format(tostring((Desired()))))
        for name in pairs(warned) do
            local id = C_EquipmentSet.GetEquipmentSetID(name)
            local missing = id and MissingItems(id) or {}
            print(("AutoSet: |cffff4040failed: %s, missing: %s|r"):format(
                name, #missing > 0 and table.concat(missing, ", ") or NOTHING_MISSING))
        end
        print(("AutoSet: in raid = %s, raid mode = %s"):format(
            tostring(RaidMode() ~= nil), RAID_MODE_TEXT[db.raidMode or "notarget"]))
        return
    end
    if not panel then BuildPanel() end
    panel:SetShown(not panel:IsShown())
end
