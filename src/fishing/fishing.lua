-- Fishing helper of CatchIT: one key that casts and then interacts with the bobber, a key that only casts (for the
-- CatchIT app), a lure put on the pole before the cast, keys that eat a fishing food and use the hearthstone (nothing
-- has to be on the action bars), soft target while fishing, auto loot, and hidden names, enhanced sounds and only the
-- sounds of the bobber while fishing. Written for CatchIT, the idea of the one key comes
-- from BetterFishing by Yuyuli. Settings live in the CatchIT store (`global.fishing`).
local Addon = select(2, ...) ---@type Addon
local Containers = Addon:GetModule("Containers")
local DefaultStates = Addon:GetModule("DefaultStates")
local E = Addon:GetModule("Events")
local EventManager = Addon:GetModule("EventManager")
local Foods = Addon:GetModule("Foods")
local L = Addon:GetModule("Locale")
local Lures = Addon:GetModule("Lures")
local StateManager = Addon:GetModule("StateManager")
local Statistics = Addon:GetModule("Statistics")

--- @class Fishing
local Fishing = Addon:GetModule("Fishing")

BINDING_HEADER_CATCHIT = "CatchIT"
BINDING_NAME_CATCHITFISHINGKEY = "Cast and Interact"
BINDING_NAME_CATCHITCASTKEY = "Cast with Lure"

-- ============================================================================
-- Constants
-- ============================================================================

--- Spells whose channel is fishing: the ranks of the classic clients, the retail spells, Ice and Void fishing.
local FISHING_SPELLS = {
  [7620] = true, [7731] = true, [7732] = true, [18248] = true, [33095] = true, [51294] = true, [88868] = true,
  [110410] = true, [131474] = true, [131476] = true, [131490] = true, [158743] = true, [377895] = true,
  [1224771] = true
}

--- Soft target while fishing: any interactable object up to 60 yd in front of the player, marked with an icon.
local SOFT_TARGET = {
  SoftTargetInteract = "3",
  SoftTargetInteractArc = "2",
  SoftTargetInteractRange = "60",
  SoftTargetIconGameObject = "1",
  SoftTargetIconInteract = "1"
}

--- Nameplates and names hidden while fishing, so they do not cover the bobber. Names of hostile NPCs stay as they are.
local HIDDEN_NAMES = {
  nameplateShowEnemies = "0",
  nameplateShowFriends = "0",
  UnitNameNPC = "0",
  UnitNameNonCombatCreatureName = "0",
  UnitNameInteractiveNPC = "0",
  UnitNameFriendlySpecialNPCName = "0"
}

--- Sound files of the bobber that stay audible with "Keep only fishing sounds". The sound of the cast (569807) is not
--- one of them: after a lure the CatchIT app casts while it already listens for the bite.
local FISHING_SOUND_FILES = { [568970] = true, [569044] = true, [569285] = true, [569816] = true }

--- Sound played with "No catch sound" when fishing runs out of time: the CatchIT app hears it as a bite, presses the
--- catch key in vain and casts again right away. Fishing that ends sooner was caught, got away or was stopped, and
--- the app casts again after its catch by itself.
local CAST_END_SOUND_FILE = 568970

--- Milliseconds before its planned end that fishing may stop and still count as run out of time.
local CAST_END_TOLERANCE_MS = 500

--- Seconds the sounds stay enhanced at least after a lure was used, so the cast after it finds them enhanced.
local LURE_SOUND_SECONDS = 20

--- Seconds the sounds stay enhanced at least after the food key ate: the CatchIT app listens for a bite during the
--- eating already (the key may have cast instead), the eating must not sound like a bite.
local FOOD_SOUND_SECONDS = 40

--- The hearthstone, used by the "Use Hearthstone" key.
local HEARTHSTONE_ITEM_ID = 6948

local GetItemCount = C_Item and C_Item.GetItemCount or GetItemCount

--- Highest sound file muted by "Keep only fishing sounds". Files of the newest retail content are above it and stay.
local LAST_SOUND_FILE = 999999

--- Sound files muted or unmuted on one frame, so the game does not freeze.
local SOUND_FILES_PER_FRAME = 50000

-- ============================================================================
-- State
-- ============================================================================

--- `true` while the player channels a fishing spell.
local isFishing = false

--- `true` between an auto loot of fishing loot and the loot window closing.
local isAutoLooting = false

--- `true` once the open loot window is counted in the statistics.
local isLootCounted = false

--- When the current fishing runs out of time, in milliseconds of `GetTime()`, `nil` when the client does not tell.
local castEndMs = nil

--- Timer that restores the sounds after the last cast, `nil` while none waits.
local soundTimer = nil

--- `true` while the sound files are muted (or being muted) by "Keep only fishing sounds".
local soundFilesMuted = false

--- `true` while some sound files may still be muted, until an unmute has gone through all of them.
local soundFilesDirty = false

--- Ticker that mutes or unmutes the sound files, `nil` while none runs.
local soundFilesJob = nil

--- What the keys of "Cast and Interact" and "Cast with Lure" are pointed at, so they are only changed when something
--- changes.
local armedKeys = nil

--- Work that cannot run in combat, by name, run when combat ends. A newer entry replaces an older one.
--- @type table<string, function>
local afterCombat = {}

--- Owner of the override bindings of the "Cast and Interact" and "Cast with Lure" keys.
local bindingOwner = CreateFrame("Frame")

--- The button the cast keys click while not fishing: it puts a lure on the pole when one is due, otherwise it casts.
--- Its `lureId` is the lure it uses, `nil` while it casts.
local castButton = CreateFrame("Button", "CatchITCastButton", UIParent, "SecureActionButtonTemplate")
castButton:RegisterForClicks("LeftButtonDown")
castButton:SetAttribute("useOnKeyDown", true)

--- The button of the "Eat Food" key (a key of the store, see `Keybindings.SECURE_BUTTONS`): it eats the food of
--- `Foods:GetFoodToEat()` (its `foodId`), and when there is none (still well fed, no food) it does what the cast button
--- does: the lure that is due (`lureId`) or the cast. The CatchIT app can then go on fishing either way.
local foodButton = CreateFrame("Button", "CatchITFoodButton", UIParent, "SecureActionButtonTemplate")
foodButton:RegisterForClicks("LeftButtonDown")
foodButton:SetAttribute("useOnKeyDown", true)

--- The button of the "Use Hearthstone" key (a key of the store, see `Keybindings.SECURE_BUTTONS`): it uses the
--- hearthstone from the bags.
local hearthButton = CreateFrame("Button", "CatchITHearthButton", UIParent, "SecureActionButtonTemplate")
hearthButton:RegisterForClicks("LeftButtonDown")
hearthButton:SetAttribute("useOnKeyDown", true)

-- ============================================================================
-- Local Functions
-- ============================================================================

--- Returns the fishing settings, or their defaults while the store does not exist yet.
--- @return FishingState
local function getSettings()
  if StateManager:GetStore() then return StateManager:GetGlobalState().fishing end
  return DefaultStates.Global.fishing
end

--- Runs `func` now, or when combat ends if the player is in combat.
--- @param name string
--- @param func function
local function outOfCombat(name, func)
  if InCombatLockdown() then
    afterCombat[name] = func
  else
    afterCombat[name] = nil
    func()
  end
end

--- Returns the localized name of a spell.
--- @param spellId integer
--- @return string?
local function getSpellName(spellId)
  if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(spellId) end
  return (GetSpellInfo(spellId))
end

-- CVar groups: a group remembers the values the player had when it was first applied, and puts them back on restore.

--- @class CVarGroup
--- @field saved table<string, string>? Values of the player, `nil` while the group is not applied.

--- @type table<string, CVarGroup>
local groups = { softTarget = {}, names = {}, sounds = {} }

--- Sets the CVars of `values`. CVars the client does not have are skipped.
--- @param group CVarGroup
--- @param values table<string, string>
local function applyGroup(group, values)
  if not group.saved then
    group.saved = {}
    for name in pairs(values) do group.saved[name] = GetCVar(name) end
  end

  for name, value in pairs(values) do
    if group.saved[name] ~= nil then SetCVar(name, value) end
  end
end

--- Puts back the values the player had. Does nothing while the group is not applied.
--- @param group CVarGroup
local function restoreGroup(group)
  if not group.saved then return end
  for name, value in pairs(group.saved) do SetCVar(name, value) end
  group.saved = nil
end

--- Sets `button` to put the lure `lureId` on the pole, or to cast fishing without one. Not in combat.
--- @param button Button
--- @param lureId integer?
local function setCastAttributes(button, lureId)
  local spellName = getSpellName(7620) or getSpellName(131474)
  local setting = lureId and ("item:" .. lureId) or spellName
  if button.setting == setting then return end
  button.setting, button.lureId, button.foodId = setting, lureId, nil

  button:SetAttribute("type", lureId and "item" or "spell")
  button:SetAttribute("item", lureId and setting or nil)
  button:SetAttribute("target-slot", lureId and (INVSLOT_MAINHAND or 16) or nil)
  button:SetAttribute("spell", not lureId and spellName or nil)
end

--- Sets the cast button to the lure that is due, or to casting fishing.
local function refreshCastButton()
  outOfCombat("button", function() setCastAttributes(castButton, Lures:GetLureToApply()) end)
end

--- Sets the food button to the food that is due, or like the cast button when none is.
local function refreshFoodButton()
  outOfCombat("food", function()
    local foodId = Foods:GetFoodToEat()
    if not foodId then return setCastAttributes(foodButton, Lures:GetLureToApply()) end

    local setting = "food:" .. foodId
    if foodButton.setting == setting then return end
    foodButton.setting, foodButton.lureId, foodButton.foodId = setting, nil, foodId

    foodButton:SetAttribute("type", "item")
    foodButton:SetAttribute("item", "item:" .. foodId)
    foodButton:SetAttribute("target-slot", nil)
    foodButton:SetAttribute("spell", nil)
  end)
end

--- Sets the hearthstone button once.
local function setHearthButton()
  outOfCombat("hearth", function()
    hearthButton:SetAttribute("type", "item")
    hearthButton:SetAttribute("item", "item:" .. HEARTHSTONE_ITEM_ID)
  end)
end

--- Points the keys of "Cast and Interact" and "Cast with Lure" at the cast button, and while fishing the keys of
--- "Cast and Interact" at the soft target. The keys of "Cast with Lure" then do nothing (their own binding runs
--- `CatchIT_Fishing_Run()`), so a second press casts after a lure and does nothing while fishing.
local function armKeys()
  refreshCastButton()
  refreshFoodButton()
  outOfCombat("keys", function()
    local fishKey1, fishKey2 = GetBindingKey("CATCHITFISHINGKEY")
    local castKey1, castKey2 = GetBindingKey("CATCHITCASTKEY")
    local keys = strjoin(" ", tostring(isFishing), tostring(fishKey1), tostring(fishKey2), tostring(castKey1),
      tostring(castKey2))
    if armedKeys == keys then return end

    ClearOverrideBindings(bindingOwner)
    armedKeys = keys


    for _, key in pairs({ fishKey1, fishKey2 }) do
      if isFishing then
        SetOverrideBinding(bindingOwner, true, key, "INTERACTTARGET")
      else
        SetOverrideBindingClick(bindingOwner, true, key, castButton:GetName(), "LeftButton")
      end
    end

    if isFishing then return end
    for _, key in pairs({ castKey1, castKey2 }) do
      SetOverrideBindingClick(bindingOwner, true, key, castButton:GetName(), "LeftButton")
    end
  end)
end

--- Stops the timer that restores the sounds.
local function cancelSoundTimer()
  if soundTimer then
    soundTimer:Cancel()
    soundTimer = nil
  end
end

--- Mutes (`true`) or unmutes (`false`) every sound file but the ones of the bobber, a part on each frame. A newer call
--- stops an older one. Muted files stay muted through a reload (only a restart of the game clears them), so they are
--- unmuted on logout, see `PLAYER_LOGOUT`.
--- @param mute boolean
local function muteSoundFiles(mute)
  if soundFilesJob then soundFilesJob:Cancel() end
  soundFilesMuted = mute
  if mute then soundFilesDirty = true end

  local setFile = mute and MuteSoundFile or UnmuteSoundFile
  local nextFile = 1
  local job
  job = C_Timer.NewTicker(0, function()
    local lastFile = math.min(nextFile + SOUND_FILES_PER_FRAME - 1, LAST_SOUND_FILE)
    for fileId = nextFile, lastFile do
      if not FISHING_SOUND_FILES[fileId] then setFile(fileId) end
    end
    nextFile = lastFile + 1

    if nextFile > LAST_SOUND_FILE then
      job:Cancel()
      if soundFilesJob == job then soundFilesJob = nil end
      if not mute then soundFilesDirty = false end
    end
  end)
  soundFilesJob = job
end

--- Puts back the sounds of the player: the sound CVars and the muted sound files.
local function restoreSounds()
  restoreGroup(groups.sounds)
  if soundFilesMuted then muteSoundFiles(false) end
end

--- Mutes music, ambience, dialog (NPC speech and yells) and pets and sets the volume of the effects, so the splash is easy to hear. With "Keep only
--- fishing sounds" every sound file but the ones of the bobber is muted too.
local function enhanceSounds()
  cancelSoundTimer()
  local settings = getSettings()
  if not settings.enhanceSounds then return end

  local backgroundWasOff = GetCVar("Sound_EnableSoundWhenGameIsInBG") ~= "1"
  local volume = tostring(settings.enhanceSoundsScale or 1)
  applyGroup(groups.sounds, {
    Sound_EnableAllSound = "1",
    Sound_EnableSFX = "1",
    Sound_EnableSoundWhenGameIsInBG = "1",
    Sound_EnableMusic = "0",
    Sound_EnableAmbience = "0",
    Sound_EnableDialog = "0",
    Sound_EnablePetSounds = "0",
    Sound_SFXVolume = volume,
    Sound_MasterVolume = volume
  })

  -- The game applies the sound in the background only when its window gets the focus again: with the CatchIT app the
  -- window may stay in the background the whole time (fishing started from the app), so the sound system is
  -- restarted once, when the sound in the background was just turned on. A restart may forget the muted sound files,
  -- they are muted again below.
  if backgroundWasOff and GetCVar("Sound_EnableSoundWhenGameIsInBG") == "1" and Sound_GameSystem_RestartSoundSystem then
    Sound_GameSystem_RestartSoundSystem()
    soundFilesMuted = false
  end
  if settings.keepOnlyFishingSounds and not soundFilesMuted then muteSoundFiles(true) end
end

--- Restores the sounds `soundDelayMinutes` after the last cast, or right away when it is `0`. The next cast cancels
--- the wait, so the sounds stay enhanced while the player keeps fishing.
--- @param minSeconds number? The wait is at least this long.
local function scheduleSoundRestore(minSeconds)
  cancelSoundTimer()
  local seconds = math.max((tonumber(getSettings().soundDelayMinutes) or 0) * 60, minSeconds or 0)

  if seconds <= 0 then
    restoreSounds()
  else
    soundTimer = C_Timer.NewTimer(seconds, function()
      soundTimer = nil
      restoreSounds()
    end)
  end
end

-- A lure is put on the pole with the sounds enhanced already, so its sounds do not sound like a bite to the CatchIT app.
castButton:HookScript("PostClick", function(self)
  if not self.lureId then return end
  Lures:Used(self.lureId)
  enhanceSounds()
  scheduleSoundRestore(LURE_SOUND_SECONDS)
end)

-- Eating with the sounds enhanced already, like the lure. When it did not eat, it put a lure on or cast: say why.
foodButton:HookScript("PostClick", function(self)
  if self.foodId then
    enhanceSounds()
    scheduleSoundRestore(FOOD_SOUND_SECONDS)
    return
  end
  if self.lureId then
    Lures:Used(self.lureId)
    enhanceSounds()
    scheduleSoundRestore(LURE_SOUND_SECONDS)
  end
  if not getSettings().autoFood then return end
  if Foods:IsWellFed() then
    Addon:Print(L.STILL_WELL_FED:format(math.ceil(Foods:GetWellFedSecondsLeft() / 60)))
  else
    Addon:Print(L.NO_FOOD_TO_EAT)
  end
end)

-- No hearthstone: the key does nothing, say why.
hearthButton:HookScript("PostClick", function()
  if (GetItemCount(HEARTHSTONE_ITEM_ID) or 0) == 0 then Addon:Print(L.NO_HEARTHSTONE) end
end)

-- ============================================================================
-- Events
-- ============================================================================

--- @type table<string, function>
local handlers = {}

function handlers.PLAYER_LOGIN()
  setHearthButton()
  armKeys()
end

function handlers.UPDATE_BINDINGS()
  armKeys()
end

function handlers.PLAYER_REGEN_ENABLED()
  local pending = afterCombat
  afterCombat = {}
  for _, func in pairs(pending) do func() end
end

function handlers.UNIT_SPELLCAST_CHANNEL_START(_, _, spellId)
  if not FISHING_SPELLS[spellId] then return end
  isFishing = true
  castEndMs = select(5, UnitChannelInfo("player"))
  Statistics:RecordCast()
  Lures:CastStarted()

  applyGroup(groups.softTarget, SOFT_TARGET)
  enhanceSounds()
  if getSettings().hideNamePlates then
    outOfCombat("names", function() applyGroup(groups.names, HIDDEN_NAMES) end)
  end
  armKeys()
end

-- Any end of the channel while fishing ends it, some clients do not pass the spell here.
function handlers.UNIT_SPELLCAST_CHANNEL_STOP()
  if not isFishing then return end
  isFishing = false
  Statistics:RecordCastEnd()

  restoreGroup(groups.softTarget)
  scheduleSoundRestore()
  outOfCombat("names", function() restoreGroup(groups.names) end)
  armKeys()

  -- Ran out of time: tell the CatchIT app that it can cast again, see `CAST_END_SOUND_FILE`.
  local settings = getSettings()
  if castEndMs and GetTime() * 1000 >= castEndMs - CAST_END_TOLERANCE_MS and settings.enhanceSounds
    and settings.noCatchSound then
    PlaySoundFile(CAST_END_SOUND_FILE, "Master")
  end
end

--- Counts the catch in the statistics, once for each loot window.
local function countCatch()
  if isLootCounted or not IsFishingLoot() then return end
  isLootCounted = true
  Statistics:RecordCatch()
  Containers:NoteCatch()
end

--- Loots the whole catch, or a container opened by CatchIT, when the game itself does not loot it automatically.
function handlers.LOOT_READY(gameAutoLoots)
  countCatch()
  if gameAutoLoots or not getSettings().autoLoot then return end
  if not IsFishingLoot() and not Containers:JustOpened() then return end
  isAutoLooting = true
  for slot = GetNumLootItems(), 1, -1 do LootSlot(slot) end
end

function handlers.LOOT_OPENED()
  countCatch()
end

--- Confirms bind on pickup items of the catch, which the older clients ask about.
function handlers.LOOT_BIND_CONFIRM(slot)
  if not isAutoLooting then return end
  ConfirmLootSlot(slot)
  StaticPopup_Hide("LOOT_BIND")
end

function handlers.LOOT_CLOSED()
  isAutoLooting = false
  isLootCounted = false
end

--- Every CVar goes back to the player's value, the game saves them on logout. Logout also runs on a reload, which
--- keeps muted files but not this addon's memory of them, so they are unmuted all at once here.
function handlers.PLAYER_LOGOUT()
  cancelSoundTimer()
  for _, group in pairs(groups) do restoreGroup(group) end

  if soundFilesJob then soundFilesJob:Cancel() end
  if soundFilesDirty then
    for fileId = 1, LAST_SOUND_FILE do UnmuteSoundFile(fileId) end
    soundFilesMuted, soundFilesDirty = false, false
  end
end

local eventFrame = CreateFrame("Frame")
eventFrame:SetScript("OnEvent", function(_, event, ...) handlers[event](...) end)
for event in pairs(handlers) do
  if event:find("^UNIT_") then
    eventFrame:RegisterUnitEvent(event, "player")
  else
    eventFrame:RegisterEvent(event)
  end
end

-- The lure runs out without an event, and bags and the pole change: the cast and food buttons follow each second.
C_Timer.NewTicker(1, function()
  Lures:Check()
  refreshCastButton()
  refreshFoodButton()
end)

-- Turning an option off while it is active restores right away.
EventManager:On(E.StateUpdated, function(state)
  refreshCastButton()
  refreshFoodButton()
  local settings = state.global.fishing
  if not settings.enhanceSounds then
    cancelSoundTimer()
    restoreSounds()
  elseif not settings.keepOnlyFishingSounds and soundFilesMuted then
    muteSoundFiles(false)
  end
  if not settings.hideNamePlates then
    outOfCombat("names", function() restoreGroup(groups.names) end)
  end
end)

-- ============================================================================
-- Fishing
-- ============================================================================

--- Returns `true` while the player channels a fishing spell.
--- @return boolean
function Fishing:IsFishing()
  return isFishing
end

--- Runs from the "Cast and Interact" and "Cast with Lure" bindings while their keys are not pointed yet (for example
--- right after the key was bound in combat), and from "Cast with Lure" while fishing, where it does nothing more.
--- From then on the keys cast and interact by themselves.
function CatchIT_Fishing_Run()
  armKeys()
end
