-- Runs AutoSet.lua outside the game with stand-ins for the WoW API, and plays out a few situations.
-- Run it from the repository folder:  lua5.1 tests/swim_test.lua
local sets = { Normal = 1, Mount = 2, Swim = 3, Raid = 4 }
local equipped = "Normal"
local now, swimming, mounted, combat, pvp = 100, false, false, false, false
local swaps = {}

local function noop() end
local env = setmetatable({}, { __index = _G })
env.hooksecurefunc, env.wipe = noop, function(t) for k in pairs(t) do t[k] = nil end end
env.GetMacroInfo, env.GetNumMacros, env.CreateMacro = noop, function() return 0, 0 end, noop
local function frame()
    return setmetatable({ scripts = {} }, { __index = function(t, k)
        if k == "SetScript" then return function(self, n, fn) self.scripts[n] = fn end end
        return noop
    end })
end
env._G = env
env.CreateFrame = frame
env.UIParent, env.UISpecialFrames = frame(), {}
env.tinsert, env.strtrim = table.insert, function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
env.GetTime = function() return now end
env.IsSwimming = function() return swimming end
env.IsMounted = function() return mounted end
env.InCombatLockdown = function() return combat end
env.UnitIsDeadOrGhost = function() return false end
env.UnitIsPVP = function() return false end
env.IsInInstance = function() if pvp then return true, "pvp" end return false, "none" end
env.GetNumGroupMembers = function() return 0 end
env.GetActiveTalentGroup = function() return 1 end
env.GetNumSpecGroups = function() return 2 end
env.C_SpecializationInfo = {}
env.print = noop
env.SlashCmdList = {}
env.GetInstanceInfo = function() return "Somewhere" end
local ticker
env.C_Timer = { After = noop, NewTicker = function(_, fn) ticker = fn end }
local byID = {}
for n, id in pairs(sets) do byID[id] = n end
env.C_EquipmentSet = {
    GetEquipmentSetIDs = function() return { 1, 2, 3, 4 } end,
    GetEquipmentSetID = function(n) return sets[n] end,
    GetEquipmentSetInfo = function(id) return byID[id], nil, id, byID[id] == equipped end,
    UseEquipmentSet = function(id) equipped = byID[id]; swaps[#swaps + 1] = equipped end,
}
local handler
env.CreateFrame = function() local f = frame(); f.SetScript = function(self, n, fn) if n == "OnEvent" then handler = fn end end; return f end

local chunk = assert(loadfile("AutoSet.lua"))
setfenv(chunk, env)
chunk("AutoSet")
env.AutoSetDB = { enabled = true, specs = { [1] = { normal = "Normal" } }, zones = {}, targets = {}, names = {}, macros = {},
    mountEnabled = true, mountSet = "Mount", swimEnabled = true, swimSet = "Swim", slotMode = true }
handler(nil, "ADDON_LOADED", "AutoSet")

local failures = 0
local function check(cond, what)
    if not cond then failures = failures + 1; print("FAIL: " .. what) end
end
local function tick(seconds, times)
    for _ = 1, times or 1 do now = now + seconds; ticker() end
end

tick(1, 2)
check(equipped == "Normal", "starts in the normal set")

-- wading for less than a second changes nothing
swimming = true; tick(0.5)
swimming = false; tick(0.5, 3)
check(equipped == "Normal" and #swaps == 0, "a short dip does not swap")

-- swimming: the swim set after the delay, then back after the hold
swimming = true; tick(1, 3)
check(equipped == "Swim", "swimming wears the swim set, got " .. equipped)
swimming = false; tick(1, 2)
check(equipped == "Swim", "the swim set is kept for a moment after leaving the water")
tick(1, 3)
check(equipped == "Normal", "back to the normal set, got " .. equipped)

-- mounted while swimming: the mount set wins; dismounting in the water gives the swim set
swaps = {}
mounted = true; swimming = true; tick(1, 3)
check(equipped == "Mount", "mounted beats swimming, got " .. equipped)
mounted = false; tick(1, 3)
check(equipped == "Swim", "dismounted in the water, got " .. equipped)
swimming = false; tick(1, 5)
check(equipped == "Normal", "out of the water again: the set from before, not the mount set, got " .. equipped)

-- not in combat only
combat = true; swimming = true; tick(1, 4)
check(equipped == "Normal", "nothing is swapped in combat")
combat = false; tick(1, 2)
check(equipped == "Swim", "swapped as soon as combat ends, got " .. equipped)
swimming = false; tick(1, 5)

-- off, or without the set, or in a battleground unless asked
env.AutoSetDB.swimEnabled = false
swimming = true; tick(1, 4)
check(equipped == "Normal", "the rule is off")
env.AutoSetDB.swimEnabled = true; env.AutoSetDB.swimSet = "Missing"; tick(1, 4)
check(equipped == "Normal", "a set that does not exist is not used")
env.AutoSetDB.swimSet = "Swim"; pvp = true; tick(1, 4)
check(equipped == "Normal", "not in a battleground by default")
env.AutoSetDB.swimInPvP = true; tick(1, 4)
check(equipped == "Swim", "in a battleground when asked, got " .. equipped)

-- with no rule for the spec, what was worn before is what comes back (not the mount set)
env.AutoSetDB.swimInPvP, pvp = false, false
env.AutoSetDB.specs = {}
swimming, mounted, equipped = false, false, "Raid"
handler(nil, "PLAYER_ENTERING_WORLD")
tick(1, 5)
mounted = true; handler(nil, "PLAYER_MOUNT_DISPLAY_CHANGED"); swimming = true; tick(1, 4)
check(equipped == "Mount", "no spec rule: mounted, got " .. equipped)
mounted = false; tick(1, 4)
check(equipped == "Swim", "no spec rule: dismounted in the water, got " .. equipped)
swimming = false; tick(1, 6)
check(equipped == "Raid", "no spec rule: the set from before it all comes back, got " .. equipped)

-- fishing: wearing the pole keeps the fishing set; taking it off goes back to the rules
swimming, mounted, equipped = false, false, "Normal"
env.AutoSetDB.specs = { [1] = { normal = "Normal" } }
handler(nil, "PLAYER_ENTERING_WORLD"); tick(1, 3)
sets.Fishing = 5; byID[5] = "Fishing"
env.C_EquipmentSet.GetEquipmentSetIDs = function() return { 1, 2, 3, 4, 5 } end
env.AutoSetDB.fishEnabled, env.AutoSetDB.fishSet = true, "Fishing"
local pole = false
env.GetInventoryItemID = function(_, slot) return slot == 16 and (pole and 6256 or 1) or nil end
env.GetItemInfoInstant = function(id) if id == 6256 then return id, "Weapon", "Fishing Poles", "", 0, 2, 20 end return id, "Weapon", "Swords", "", 0, 2, 7 end
tick(1, 3)
check(equipped == "Normal", "no pole, no fishing set, got " .. equipped)
pole = true; tick(1, 3)
check(equipped == "Fishing", "pole in hand wears the fishing set, got " .. equipped)
tick(1, 10)
check(equipped == "Fishing", "the fishing set is kept, got " .. equipped)
pole = false; tick(1, 3)
check(equipped == "Normal", "pole off: back to the normal set, got " .. equipped)

-- manual override: a set put on by hand is kept until the situation changes
equipped = "Raid"; tick(1, 5)
check(equipped == "Raid", "a set put on by hand is kept, got " .. equipped)
swaps = {}; tick(1, 10)
check(#swaps == 0, "nothing is swapped while holding")
handler(nil, "ACTIVE_TALENT_GROUP_CHANGED"); tick(1, 3)
check(equipped == "Normal", "spec change ends the hold, got " .. equipped)
equipped = "Raid"; tick(1, 3)
swimming = true; tick(1, 3)
check(equipped == "Swim", "swimming ends the hold, got " .. equipped)
swimming = false; tick(1, 6)
equipped = "Raid"; tick(1, 3)
env.AutoSetDB.manualOverride = false; tick(1, 3)
check(equipped == "Normal", "with the option off the hold is gone, got " .. equipped)

if failures > 0 then os.exit(1) end
print("all swim tests passed")
