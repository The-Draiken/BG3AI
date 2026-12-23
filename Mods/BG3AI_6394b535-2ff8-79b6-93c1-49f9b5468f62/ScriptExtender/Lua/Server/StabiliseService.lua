-- StabiliseService.lua
--
-- Keeps enemies who are down from dying after a fight that ended in talk.
--
-- Someone who is down goes on rolling death saves after they leave a fight.
-- In the Dank Crypt everyone still on their feet had been talked down, the
-- three who were down were taken out of the fight as well, and half a minute
-- later one of them bled to death.
--
-- Who is helped, once they are out of the fight:
--   1. whoever is down when BG3AI takes them out of it: "Leave combat" or
--      "End combat" from the Roleplay Director or the app, or
--      CombatTalkService.lua when nobody is left to fight;
--   2. whoever is down when a fight ends in which an enemy gave up, no matter
--      who ends it. The Rest System and Skynet end a fight themselves once
--      every enemy left in it is down, before BG3AI gets to it. In a fight won
--      by force alone nothing changes: that is theirs.
-- They are made neutral first (StandDownService.lua), or they would get up and
-- attack. Whoever stays an enemy (a boss, or "Enemies who leave a fight become
-- neutral" is off) is left as they are, and so are party members, allies and
-- anyone in one of the Rest System's sparring duels.
--
-- How: what hurts them every turn is taken away (burning, bleeding, the fire
-- they lie in), then the downed status is ended and their health set to 1, the
-- way the game's own scripts get an arrested criminal back up. Skynet's downed
-- enemies already have 1 health, so health says nothing about who is down.
--
-- MCM: Fights > "Stabilise downed enemies after talking". Config fallback:
-- StabiliseDownedLeavers. Console: !bg3ai_stabilise lists who is down nearby;
-- with a name after it, helps that character.

BG3AI = BG3AI or {}
BG3AI.Stabilise = BG3AI.Stabilise or {}

local Stabilise = BG3AI.Stabilise

local SETTING_ID = "stabilise_downed_enemies"
local UUID_PATTERN = "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$"

-- Timers run in game time, so a pause doesn't use them up.
local FIRST_LOOK_MS = 300
local LOOK_AGAIN_MS = 500
local SLOW_LOOK_MS = 3000
-- Long enough to see whether it worked.
local CHECK_MS = 1500
local MAX_TRIES = 3
-- Still in a fight after this long: they fight on, or were pulled into another.
local LEAVING_MS = 10000
-- Another mod may need a few goes to end a fight. It keeps the downed out of
-- combat each time, so they get up after the last one.
local ENDING_MS = 6000
-- They left, but the fight goes on around them: how long to wait for its end.
local FIGHT_GOES_ON_MS = 600000
local AFTER_LOAD_MS = 5000
local AFTER_FIGHT_MS = 1000
-- Lying down is a status of its own with some mods, and so is being stable.
-- The game ends these on their next turn; this saves them the wait.
local LEFTOVERS = {"SKYNET_PRONE_DOWNED", "PRONE_DOWNED", "RAW_STABILIZED"}
local LEFTOVERS_MS = 800
-- The Rest System's duels end themselves, and taking away the loser's downed
-- status would knock them out.
local DUEL_STATUSES = {"apcs_SPARRING_NONLETHAL", "apcs_SPARRING_DOWNED_AND_OUT"}

-- uuid -> {guid, name, combat, combatants, when_over, force, waited, tries}
Stabilise.Pending = Stabilise.Pending or {}

local function getConfig()
  return BG3AI.Config or {}
end

local function say(message)
  _P("[BG3AI][Stabilise] " .. tostring(message))
end

local function log(message)
  if BG3AI.DebugLog ~= nil then
    BG3AI.DebugLog("Stabilise", message)
  end
end

local function uuidOf(value)
  local id = tostring(value or ""):match(UUID_PATTERN)
  if id == nil then
    return nil
  end
  id = string.lower(id)
  return id ~= "00000000-0000-0000-0000-000000000000" and id or nil
end

local function query(callback)
  local ok, value = pcall(callback)
  if ok then
    return value
  end
  return nil
end

local function queryBool(callback)
  local value = query(callback)
  return value == true or tonumber(value) == 1
end

local function call(label, callback)
  local ok, err = pcall(callback)
  if not ok then
    log(label .. " failed: " .. tostring(err))
  end
  return ok
end

-- Reads one of this mod's MCM settings. Returns value, found.
local function mcmSetting(settingId)
  local value, found = nil, false
  pcall(function()
    if MCM ~= nil and MCM.Get ~= nil then
      local current = MCM.Get(settingId)
      if current ~= nil then
        value, found = current, true
      end
    end
  end)
  if not found then
    pcall(function()
      if Mods ~= nil and Mods.BG3MCM ~= nil and Mods.BG3MCM.MCMAPI ~= nil then
        local current = Mods.BG3MCM.MCMAPI:GetSettingValue(settingId, getConfig().ModuleUUID)
        if current ~= nil then
          value, found = current, true
        end
      end
    end)
  end
  return value, found
end

function Stabilise.Enabled()
  local value, found = mcmSetting(SETTING_ID)
  if found then
    return value == true
  end
  return getConfig().StabiliseDownedLeavers ~= false
end

local function displayName(guid)
  local name = ""
  pcall(function()
    local handle = Osi.GetDisplayName(guid)
    if handle ~= nil and handle ~= "" then
      name = tostring(Osi.ResolveTranslatedString(handle) or "")
    end
  end)
  if name ~= "" and BG3AI.Names ~= nil and BG3AI.Names.Clean ~= nil then
    name = tostring(BG3AI.Names.Clean(name) or name)
  end
  return name ~= "" and name or tostring(guid)
end

local function hasStatus(guid, status)
  return queryBool(function() return Osi.HasActiveStatus(guid, status) end)
end

local function removeStatus(guid, status)
  if hasStatus(guid, status) then
    call("RemoveStatus " .. status, function() Osi.RemoveStatus(guid, status) end)
  end
end

local function isDowned(guid)
  return BG3AI.CharacterState ~= nil and BG3AI.CharacterState.IsDowned ~= nil
    and BG3AI.CharacterState.IsDowned(guid) == true
end

local function isDead(guid)
  return queryBool(function() return Osi.IsDead(guid) end)
end

local function isInCombat(guid)
  return queryBool(function() return Osi.IsInCombat(guid) end)
end

local function healthOf(guid)
  return tonumber(query(function() return Osi.GetHitpoints(guid) end)) or 0
end

local function isOnPartySide(guid)
  return uuidOf(guid) == uuidOf(query(function() return Osi.GetHostCharacter() end))
    or queryBool(function() return Osi.IsPartyMember(guid, 1) end)
    or queryBool(function() return Osi.IsPlayer(guid) end)
    or queryBool(function() return Osi.IsPartyFollower(guid) end)
end

local function isInDuel(guid)
  for _, status in ipairs(DUEL_STATUSES) do
    if hasStatus(guid, status) then
      return true
    end
  end
  return false
end

local function isEnemyOfParty(guid)
  return BG3AI.StandDown == nil or BG3AI.StandDown.IsEnemyOfParty == nil
    or BG3AI.StandDown.IsEnemyOfParty(guid) == true
end

local function recordOf(guid)
  return BG3AI.StandDown ~= nil and BG3AI.StandDown.Record ~= nil and BG3AI.StandDown.Record(guid) or nil
end

-- ---------------------------------------------------------------------------
-- Getting someone up
-- ---------------------------------------------------------------------------

local hurting = {}

-- Does this status hurt whoever has it, turn after turn?
local function hurtsEveryTurn(status)
  if hurting[status] == nil then
    hurting[status] = status:find("^BURNING") ~= nil or status:find("^BLEEDING") ~= nil
    pcall(function()
      for _, group in pairs(Ext.Stats.Get(status).TickFunctors or {}) do
        for _, functor in pairs(group.Functors or {}) do
          if functor.TypeId == "DealDamage" or tostring(functor.TypeId) == "DealDamage" then
            hurting[status] = true
          end
        end
      end
    end)
  end
  return hurting[status]
end

local function hurtsToLieIn(surface)
  local name = string.lower(tostring(surface or ""))
  if name:find("holyfire", 1, true) or name:find("potion", 1, true) then
    return false
  end
  for _, word in ipairs({"fire", "acid", "brine", "electrified", "poison", "venom", "spike", "blade",
      "tentacles", "cloudkill", "malice"}) do
    if name:find(word, 1, true) then
      return true
    end
  end
  return false
end

-- With 1 health the next bit of fire would put them down again.
local function endWhatHurts(guid)
  local statuses = {BURNING = true, BLEEDING = true}
  pcall(function()
    for _, status in pairs(Ext.Entity.Get(guid).StatusContainer.Statuses) do
      if hurtsEveryTurn(tostring(status)) then
        statuses[tostring(status)] = true
      end
    end
  end)
  for status in pairs(statuses) do
    removeStatus(guid, status)
  end
  if hurtsToLieIn(query(function() return Osi.GetSurfaceGroundAt(guid) end)) then
    call("RemoveSurfaceLayer Ground", function() Osi.RemoveSurfaceLayer(guid, "Ground", 2.0) end)
  end
  if hurtsToLieIn(query(function() return Osi.GetSurfaceCloudAt(guid) end)) then
    call("RemoveSurfaceLayer Cloud", function() Osi.RemoveSurfaceLayer(guid, "Cloud", 2.0) end)
  end
end

local function getUp(guid, try)
  endWhatHurts(guid)
  if try > 1 then
    -- It didn't take: health first this time, past anything that stops
    -- healing, then every status of the downed kind.
    if healthOf(guid) < 1 then
      call("SetHitpoints", function() Osi.SetHitpoints(guid, 1, "Guaranteed") end)
    end
    call("RemoveStatusesWithType", function() Osi.RemoveStatusesWithType(guid, "DOWNED", guid) end)
  end
  for _, status in ipairs(getConfig().DownedStatuses or {"DOWNED"}) do
    removeStatus(guid, status)
  end
  if healthOf(guid) < 1 then
    call("SetHitpoints", function() Osi.SetHitpoints(guid, 1) end)
  end
  Ext.Timer.WaitFor(LEFTOVERS_MS, function()
    if isDead(guid) or isDowned(guid) then
      return
    end
    for _, status in ipairs(LEFTOVERS) do
      removeStatus(guid, status)
    end
  end)
end

-- Only someone who won't start the fight again is helped up.
local function makePeaceful(case)
  local guid, standDown = case.guid, BG3AI.StandDown
  local options = {
    block_rejoin = false, combatants = case.combatants, force = case.force, include_bosses = case.force
  }
  if isEnemyOfParty(guid) and standDown ~= nil and standDown.Apply ~= nil and standDown.Eligible(guid, options) then
    call("StandDown.Apply", function() standDown.Apply(guid, case.combat, "down_when_the_fight_ended", options) end)
  end
  -- The record is saved with the game: after a load, Sweep goes on from it.
  local record = recordOf(guid)
  if record ~= nil then
    record.was_down, record.helped_up = true, nil
  end
  return not isEnemyOfParty(guid)
end

local look

local function lookAgain(key, ms)
  local case = Stabilise.Pending[key]
  case.waited = case.waited + ms
  Ext.Timer.WaitFor(ms, function()
    local ok, err = pcall(look, key, case)
    if not ok then
      log("gave up on " .. tostring(case.name) .. ": " .. tostring(err))
      Stabilise.Pending[key] = nil
    end
  end)
end

look = function(key, case)
  if case ~= Stabilise.Pending[key] then
    return -- another game was loaded, or they were dealt with
  end
  local guid = case.guid
  local function done(message)
    Stabilise.Pending[key] = nil
    if message ~= nil then
      say(case.name .. " " .. message)
    end
  end

  if isDead(guid) then
    return done("died before they could be stabilised.")
  end
  if not isDowned(guid) then
    if case.tries == 0 then
      return done() -- someone else got there first
    end
    local record = recordOf(guid)
    if record ~= nil then
      record.helped_up = true
    end
    return done("was dying and is stable now: back up with " .. tostring(healthOf(guid)) .. " health.")
  end
  if isInCombat(guid) then
    if case.waited >= LEAVING_MS then
      return done()
    end
    return lookAgain(key, LOOK_AGAIN_MS)
  end
  -- Before the wait for the fight's end: a save made meanwhile knows then.
  if not makePeaceful(case) then
    return done("is down but still your enemy, so they were left as they are.")
  end
  if case.when_over and queryBool(function() return Osi.CombatIsActive(case.combat) end)
      and (case.waited < ENDING_MS or BG3AI.CombatTalk.AnyoneStanding(case.combat)) then
    if case.waited >= FIGHT_GOES_ON_MS then
      return done()
    end
    return lookAgain(key, case.waited < LEAVING_MS and LOOK_AGAIN_MS or SLOW_LOOK_MS)
  end
  if case.tries >= MAX_TRIES then
    return done("is down and could not be got back up.")
  end
  case.tries = case.tries + 1
  getUp(guid, case.tries)
  lookAgain(key, CHECK_MS)
end

--- Looks after an enemy who is down, once they are out of the fight. Returns
--- true if that is going to happen.
---   options.when_over  someone else took them out of this fight: wait until it
---                      is over
---   options.force      anyone who is down but the party's own, whatever the
---                      settings say (console)
function Stabilise.Request(guid, combatGuid, options)
  options = options or {}
  local key, force = uuidOf(guid), options.force == true
  if key == nil or not isDowned(guid) or isDead(guid) or isOnPartySide(guid) or isInDuel(guid) then
    return false
  end
  -- A record: BG3AI has made them neutral already.
  if not force and (not Stabilise.Enabled() or (recordOf(guid) == nil and not isEnemyOfParty(guid))) then
    return false
  end
  local case = Stabilise.Pending[key]
  if case ~= nil then
    case.when_over = case.when_over and options.when_over == true
    return true
  end
  local combatants = nil
  if BG3AI.StandDown ~= nil and BG3AI.StandDown.Combatants ~= nil then
    combatants = query(function() return BG3AI.StandDown.Combatants(combatGuid) end)
  end
  Stabilise.Pending[key] = {
    guid = tostring(guid), name = displayName(guid), combat = tostring(combatGuid or ""),
    combatants = combatants, when_over = options.when_over == true, force = force, waited = 0, tries = 0
  }
  lookAgain(key, FIRST_LOOK_MS)
  return true
end

-- Looks after everyone who left a fight down and lies there still: after a
-- load, because timers are not saved, and when a fight ends, because some can
-- only be made neutral then. Also whoever gave up in the fight that just ended
-- and went down afterwards, from their burns say.
function Stabilise.Sweep(endedCombatGuid)
  if not Stabilise.Enabled() or BG3AI.StandDown == nil or BG3AI.StandDown.Records == nil then
    return
  end
  local ended = uuidOf(endedCombatGuid)
  for _, record in pairs(BG3AI.StandDown.Records()) do
    if type(record) == "table" and record.helped_up ~= true
        and (record.was_down ~= false or (ended ~= nil and uuidOf(record.combat_guid) == ended))
        and queryBool(function() return Osi.Exists(record.guid) end) and isDowned(record.guid)
        and not isInCombat(record.guid) and not isEnemyOfParty(record.guid) then
      Stabilise.Request(record.guid, record.combat_guid)
    end
  end
end

-- ---------------------------------------------------------------------------
-- When to look
-- ---------------------------------------------------------------------------

local function registerEvent(name, arity, callback)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(name, arity, "after", function(...)
      local callbackOk, callbackErr = pcall(callback, ...)
      if not callbackOk then
        log(name .. " listener failed: " .. tostring(callbackErr))
      end
    end)
  end)
  if not ok then
    log("failed to register " .. name .. "/" .. tostring(arity) .. ": " .. tostring(err))
  end
end

-- Everyone in a fight leaves it when it ends, whoever ended it.
registerEvent("LeftCombat", 2, function(object, combatGuid)
  local talk = BG3AI.CombatTalk
  if talk ~= nil and talk.TalkedDown ~= nil and talk.TalkedDown(combatGuid) then
    Stabilise.Request(object, combatGuid, {when_over = true})
  end
end)

registerEvent("CombatEnded", 1, function(combatGuid)
  Ext.Timer.WaitFor(AFTER_FIGHT_MS, function()
    call("sweep", function() Stabilise.Sweep(combatGuid) end)
  end)
end)

registerEvent("LevelGameplayStarted", 2, function()
  Ext.Timer.WaitFor(AFTER_LOAD_MS, function() call("sweep", Stabilise.Sweep) end)
end)

Ext.Events.SessionLoaded:Subscribe(function()
  Stabilise.Pending = {}
end)

-- ---------------------------------------------------------------------------
-- Console
-- ---------------------------------------------------------------------------

local function listTheDowned()
  local seen, count = {}, 0
  local function mention(guid)
    local key = uuidOf(guid)
    if key == nil or seen[key] or not queryBool(function() return Osi.Exists(guid) end)
        or isDead(guid) or not isDowned(guid) then
      return
    end
    seen[key], count = true, count + 1
    say(displayName(guid) .. ": down with " .. tostring(healthOf(guid)) .. " health, "
      .. (isOnPartySide(guid) and "in your party" or isEnemyOfParty(guid) and "an enemy" or "neutral")
      .. (isInCombat(guid) and ", in a fight" or "")
      .. (Stabilise.Pending[key] ~= nil and ", being looked after" or "") .. ".")
  end
  for _, entry in ipairs(((BG3AI.NearbyCharacters or {}).LastCharacters) or {}) do
    mention(type(entry) == "table" and entry.guid or nil)
  end
  if BG3AI.StandDown ~= nil and BG3AI.StandDown.Records ~= nil then
    for _, record in pairs(BG3AI.StandDown.Records()) do
      mention(type(record) == "table" and record.guid or nil)
    end
  end
  if count == 0 then
    say("Nobody nearby is down.")
  end
  say("Stabilising is " .. (Stabilise.Enabled() and "on" or "off") .. " (MCM: BG3AI > Fights).")
end

-- !bg3ai_stabilise: who is down nearby. !bg3ai_stabilise <name or guid>: helps
-- them up now, as a neutral, whatever the setting says.
local function command(_, ...)
  local wanted = table.concat({...}, " ")
  if wanted == "" then
    listTheDowned()
    return
  end
  local guid = uuidOf(wanted) ~= nil and wanted or nil
  if guid == nil and BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.ResolveGuidByDisplayName ~= nil then
    guid = query(function() return (BG3AI.NearbyCharacters.ResolveGuidByDisplayName(wanted)) end)
  end
  if uuidOf(guid) == nil then
    say("No character called '" .. wanted .. "' nearby. Use their name as shown in game, or their GUID.")
  elseif isDead(guid) or not isDowned(guid) then
    say(displayName(guid) .. " is " .. (isDead(guid) and "dead." or "not down."))
  elseif isInCombat(guid) then
    say(displayName(guid) .. " is still in a fight. Take them out of it first (Roleplay Director, 'Leave combat').")
  elseif not Stabilise.Request(guid, "", {force = true}) then
    say(displayName(guid) .. " is in your party or in a duel, so this leaves them alone.")
  end
end

Ext.RegisterConsoleCommand("bg3ai_stabilise", command)
Ext.RegisterConsoleCommand("bg3ai_stabilize", command)

return Stabilise
