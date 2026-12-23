-- StandDownService.lua
--
-- Makes an enemy who leaves a fight through BG3AI stop being an enemy.
--
-- Leaving combat (Osi.LeaveCombat) does not change whose side a character is
-- on. A bandit taken out of a fight is still in the bandit faction and still
-- in the bandits' combat group, so the game puts him straight back in the
-- next time his group sees the party. That is what happened to Barton in the
-- Dank Crypt.
--
-- So when BG3AI takes an enemy out of a fight (Roleplay Director "Leave
-- combat" or "Flee", the app's leave_combat / end_combat / flee_combat, or an
-- NPC agreeing to peace, see CombatWithdrawalService.lua), this:
--   * clears their combat group (SetCombatGroupID ""), so the rest of their
--     group can't pull them back in;
--   * moves them to the Neutral NPC faction, so they are no longer hostile
--     to the party;
--   * keeps them from joining any combat (SetCanJoinCombat 0) until the
--     fight they left is over, then gives that back.
-- Their original faction and combat group are kept in PersistentVars, so
-- !bg3ai_standdown_undo <name> puts them back.
--
-- Never applied to the host, party members, followers, summons, the dead,
-- anyone who is not an enemy of the party, or bosses (Osi.IsBoss). The
-- console command !bg3ai_standdown <name> can still force it.
--
-- If Neutral NPC would make their own side attack them (a few enemy factions,
-- Evil NPC among them, are hostile to Neutral NPC), GLO_CampFollower is tried
-- instead: no faction has any relation to it, so it is neutral to everyone.
-- If that fails too, their faction is left alone and tried once more when the
-- fight ends. They are kept out of the fight either way.
--
-- MCM: Fights > "Enemies who leave a fight become neutral". Config fallback:
-- StandDownMakesNeutral.

BG3AI = BG3AI or {}
BG3AI.StandDown = BG3AI.StandDown or {}
PersistentVars = PersistentVars or {}

local StandDown = BG3AI.StandDown

-- Bare UUIDs, as the game's own scripts write Neutral NPC (its name has a
-- space in it).
local DEFAULT_NEUTRAL_FACTION = "cfb709b3-220f-9682-bcfb-6f0d8837462e"  -- Neutral NPC
local DEFAULT_FALLBACK_FACTION = "1abb421c-48c0-3a98-db2c-8dddec0ed750" -- GLO_CampFollower
local SETTING_ID = "enemies_who_leave_become_neutral"
local UUID_PATTERN = "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$"

local function getConfig()
  return BG3AI.Config or {}
end

local function say(message)
  _P("[BG3AI][StandDown] " .. tostring(message))
end

local function debugLog(message)
  if BG3AI.DebugLog ~= nil then
    BG3AI.DebugLog("StandDown", message)
  end
end

local function nullGuid()
  return tostring(getConfig().NullGuid or "NULL_00000000-0000-0000-0000-000000000000")
end

local function isGuid(value)
  local text = tostring(value or "")
  return text ~= "" and text ~= nullGuid() and text:match(UUID_PATTERN) ~= nil
end

-- The bare, lower-case UUID. The same character arrives as "Name_<uuid>"
-- from Osiris events and as a bare "<uuid>" from the Roleplay Director.
local function uuidOf(value)
  local id = tostring(value or ""):match(UUID_PATTERN)
  return id ~= nil and string.lower(id) or nil
end

local function query(label, callback)
  local ok, value = pcall(callback)
  if not ok then
    debugLog(label .. " failed: " .. tostring(value))
    return nil
  end
  return value
end

local function queryBool(label, callback)
  local value = query(label, callback)
  return value == true or tonumber(value) == 1
end

local function call(label, callback)
  local ok, err = pcall(callback)
  if not ok then
    debugLog(label .. " failed: " .. tostring(err))
  end
  return ok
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
  if name == "" then
    name = tostring(guid or "someone")
  end
  return name
end

-- "ACT1_CHA_SanctumBandit_7d34754f-..." -> "ACT1_CHA_SanctumBandit"
local function shortFaction(faction)
  local text = tostring(faction or "")
  local short = text:gsub("_?%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$", "")
  if short == "" then
    return text ~= "" and text or "their old faction"
  end
  return short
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

function StandDown.Enabled()
  local value, found = mcmSetting(SETTING_ID)
  if found then
    return value == true
  end
  return getConfig().StandDownMakesNeutral ~= false
end

-- The factions to try, in order.
local function neutralFactions()
  local list, seen = {}, {}
  for _, faction in ipairs({
    tostring(getConfig().StandDownNeutralFaction or DEFAULT_NEUTRAL_FACTION),
    tostring(getConfig().StandDownFallbackFaction or DEFAULT_FALLBACK_FACTION)
  }) do
    if faction ~= "" and not seen[faction] then
      seen[faction] = true
      list[#list + 1] = faction
    end
  end
  return list
end

-- uuid -> record. Lives in the save.
--   guid, name, source, combat_guid
--   original_faction, original_combat_group, original_can_join_combat
--   neutral          their faction is now a neutral one (neutral_faction)
--   deferred_neutral a neutral faction would have made their own side
--                    attack them; tried once more when the fight ends
--                    (allies: who was on their side)
--   rejoin_blocked   SetCanJoinCombat 0 is in force until the fight ends
local function records()
  PersistentVars = PersistentVars or {}
  if type(PersistentVars.BG3AIStandDown) ~= "table" then
    PersistentVars.BG3AIStandDown = {}
  end
  return PersistentVars.BG3AIStandDown
end

function StandDown.Record(guid)
  local key = uuidOf(guid)
  local record = key ~= nil and records()[key] or nil
  return type(record) == "table" and record or nil
end

--- Everyone BG3AI has made stand down: uuid -> record, saved with the game.
function StandDown.Records()
  return records()
end

--- For CombatTalkService: has BG3AI taken an enemy out of this fight who was
--- still on their feet? Second result: did any of them give up in it? Known
--- after a load too, because the records are saved.
function StandDown.SomeoneLeft(combatGuid)
  local combat = uuidOf(combatGuid)
  local left, gaveUp = false, false
  for _, record in pairs(records()) do
    if combat ~= nil and type(record) == "table" then
      if record.gave_up_in == combat then
        left, gaveUp = true, true
      elseif uuidOf(record.combat_guid) == combat and record.was_down ~= true then
        left = true
        -- A record from before was_down was kept says nothing about it.
        gaveUp = gaveUp or record.was_down == nil
      end
    end
  end
  return left, gaveUp
end

local function hostGuid()
  return query("GetHostCharacter", function()
    return Osi.GetHostCharacter()
  end)
end

local function partyMembers()
  local list, seen = {}, {}
  local function add(guid)
    local key = uuidOf(guid)
    if key ~= nil and not seen[key] then
      seen[key] = true
      list[#list + 1] = tostring(guid)
    end
  end
  add(hostGuid())
  for _, dbName in ipairs({"DB_PartyMembers", "DB_Players"}) do
    pcall(function()
      for _, row in pairs(Osi[dbName]:Get(nil) or {}) do
        add(row[1])
      end
    end)
  end
  return list
end

local function isOnPartySide(guid)
  local key = uuidOf(guid)
  if key == nil then
    return false
  end
  if key == uuidOf(hostGuid()) then
    return true
  end
  return queryBool("IsPartyMember", function() return Osi.IsPartyMember(guid, 1) end)
    or queryBool("IsPlayer", function() return Osi.IsPlayer(guid) end)
    or queryBool("IsPartyFollower", function() return Osi.IsPartyFollower(guid) end)
end

local function isDead(guid)
  return queryBool("IsDead", function() return Osi.IsDead(guid) end)
end

local function areEnemies(left, right)
  return queryBool("IsEnemy", function() return Osi.IsEnemy(left, right) end)
    or queryBool("IsEnemy", function() return Osi.IsEnemy(right, left) end)
end

-- Returns true and the party member they are hostile to.
local function enemyOfParty(guid)
  local key = uuidOf(guid)
  for _, member in ipairs(partyMembers()) do
    if uuidOf(member) ~= key and areEnemies(guid, member) then
      return true, member
    end
  end
  return false, nil
end

--- For CombatTalkService: is this character hostile to anyone in the party?
function StandDown.IsEnemyOfParty(guid)
  return (enemyOfParty(guid)) == true
end

local function combatActive(combatGuid)
  if not isGuid(combatGuid) then
    return false
  end
  return queryBool("CombatIsActive", function() return Osi.CombatIsActive(combatGuid) end)
end

local function nearbyCharacters()
  local list = {}
  for _, entry in ipairs(((BG3AI.NearbyCharacters or {}).LastCharacters) or {}) do
    if type(entry) == "table" and isGuid(entry.guid) then
      list[#list + 1] = tostring(entry.guid)
    end
  end
  return list
end

-- Everyone in a fight. Read before the fight is ended: once it is over the
-- game no longer lists who was in it.
function StandDown.Combatants(combatGuid)
  local list, seen = {}, {}
  local function add(guid)
    local key = uuidOf(guid)
    if key ~= nil and not seen[key] then
      seen[key] = true
      list[#list + 1] = tostring(guid)
    end
  end
  if not isGuid(combatGuid) then
    return list
  end
  pcall(function()
    for _, row in pairs(Osi.DB_Is_InCombat:Get(nil, combatGuid) or {}) do
      add(row[1])
    end
  end)
  if #list == 0 then
    local wanted = uuidOf(combatGuid)
    for _, other in ipairs(nearbyCharacters()) do
      local theirs = query("CombatGetGuidFor", function() return Osi.CombatGetGuidFor(other) end)
      if uuidOf(theirs) == wanted then
        add(other)
      end
    end
  end
  return list
end

-- Returns ok, reason. options.include_bosses / options.include_non_enemies
-- are only used by the console command.
function StandDown.Eligible(guid, options)
  options = options or {}
  if not isGuid(guid) then
    return false, "no_character"
  end
  if isDead(guid) then
    return false, "dead"
  end
  if isOnPartySide(guid) then
    return false, "party_side"
  end
  if queryBool("IsSummon", function() return Osi.IsSummon(guid) end) then
    return false, "summon"
  end
  if options.include_bosses ~= true and queryBool("IsBoss", function() return Osi.IsBoss(guid) end) then
    return false, "boss"
  end
  if options.include_non_enemies ~= true and not enemyOfParty(guid) then
    return false, "not_an_enemy"
  end
  return true, nil
end

-- Who was on their side: in the same fight, not the party, alive, and not
-- hostile to them. Must be read before their faction changes.
local function sideOf(guid, pool)
  local key = uuidOf(guid)
  local allies = {}
  for _, other in ipairs(pool or {}) do
    if uuidOf(other) ~= key and not isOnPartySide(other) and not isDead(other)
        and not areEnemies(guid, other) then
      allies[#allies + 1] = other
    end
  end
  return allies
end

local function firstHostile(guid, allies)
  for _, other in ipairs(allies or {}) do
    if areEnemies(guid, other) then
      return other
    end
  end
  return nil
end

-- Tries each neutral faction in turn and keeps the first that doesn't turn
-- anyone on their old side against them. Returns the faction, or nil and the
-- old ally who would have attacked them (their faction is then put back).
local function switchToNeutral(guid, allies, originalFaction)
  local blocker = nil
  for _, faction in ipairs(neutralFactions()) do
    if call("SetFaction " .. faction, function() Osi.SetFaction(guid, faction) end) then
      local attacker = firstHostile(guid, allies)
      if attacker == nil then
        return faction, nil
      end
      blocker = blocker or attacker
    end
  end
  if tostring(originalFaction or "") ~= "" then
    call("SetFaction revert", function() Osi.SetFaction(guid, originalFaction) end)
  end
  return nil, blocker
end

local function armReentryGuard(guid, combatGuid)
  local actions = BG3AI.Actions
  if actions ~= nil and actions.MarkRecentCombatLeaver ~= nil then
    pcall(actions.MarkRecentCombatLeaver, guid, combatGuid)
  end
end

local function clearReentryGuard(guid)
  local actions = BG3AI.Actions
  if actions ~= nil and type(actions.RecentCombatLeavers) == "table" then
    local key = uuidOf(guid)
    if key ~= nil then
      actions.RecentCombatLeavers[key] = nil
    end
  end
end

local function liftRejoinBlock(record, why)
  if type(record) ~= "table" or record.rejoin_blocked ~= true then
    return false
  end
  local value = tonumber(record.original_can_join_combat) or 1
  call("SetCanJoinCombat restore", function()
    Osi.SetCanJoinCombat(record.guid, value)
  end)
  record.rejoin_blocked = false
  clearReentryGuard(record.guid)
  debugLog(tostring(record.name) .. " can join combat again (" .. tostring(why) .. ")")
  return true
end

-- Lets a stood-down character fight again (they joined a side, or started
-- an attack themselves through BG3AI). Their faction is left as it is.
function StandDown.LiftRejoinBlock(guid, why)
  return liftRejoinBlock(StandDown.Record(guid), why)
end

-- For a character whose neutral faction was put off during the fight: one
-- more try once it is over (their old side may be dead or gone by then).
local function retryNeutral(record)
  if type(record) ~= "table" or record.deferred_neutral ~= true or record.retried == true then
    return
  end
  record.retried = true
  local guid = record.guid
  if not isGuid(guid) or isDead(guid) then
    return
  end
  local living = {}
  for _, other in ipairs(type(record.allies) == "table" and record.allies or {}) do
    if not isDead(other) then
      living[#living + 1] = other
    end
  end
  local faction, blocker = switchToNeutral(guid, sideOf(guid, living), record.original_faction)
  if faction == nil then
    say(tostring(record.name) .. " keeps their faction: as a neutral, " .. displayName(blocker)
      .. " would attack them. !bg3ai_standdown " .. tostring(record.name) .. " forces it.")
    return
  end
  record.neutral = true
  record.neutral_faction = faction
  record.deferred_neutral = false
  record.allies = nil
  say(tostring(record.name) .. " is now neutral.")
end

-- Makes `guid` stop being an enemy after BG3AI took them out of a fight.
--   combatGuid  the fight they left ("" if unknown)
--   source      what took them out (kept in the record and the log)
--   options.force                ignore the MCM switch (console)
--   options.include_bosses       allow bosses (console)
--   options.include_non_enemies  allow someone who is not an enemy (console)
--   options.block_rejoin         false: don't SetCanJoinCombat 0 (end_combat
--                                ends the fight anyway)
--   options.combatants           who was in the fight, read before it ended
-- Returns applied, info (a table) or applied=false, reason.
function StandDown.Apply(guid, combatGuid, source, options)
  options = options or {}
  if options.force ~= true and not StandDown.Enabled() then
    return false, "disabled"
  end
  local eligible, reason = StandDown.Eligible(guid, options)
  if not eligible then
    if reason == "boss" then
      say(displayName(guid) .. " left the fight but is a boss, so they keep their side.")
    end
    return false, reason
  end

  local key = uuidOf(guid)
  combatGuid = tostring(combatGuid or "")
  local name = displayName(guid)
  local record = StandDown.Record(guid)
  if record == nil then
    -- First time: remember how they were, so it can be undone.
    record = {
      guid = tostring(guid),
      original_faction = tostring(query("GetFaction", function() return Osi.GetFaction(guid) end) or ""),
      original_combat_group = tostring(query("GetCombatGroupID", function() return Osi.GetCombatGroupID(guid) end) or ""),
      -- Whoever was in a fight can join one. Reading it isn't enough: the Rest
      -- System has it switched off while they are down.
      original_can_join_combat = combatGuid ~= "" and 1
        or tonumber(query("CanJoinCombat", function() return Osi.CanJoinCombat(guid) end)) or 1
    }
  end
  record.name = name
  record.source = tostring(source or "")
  record.combat_guid = combatGuid

  local pool = type(options.combatants) == "table" and options.combatants or StandDown.Combatants(combatGuid)
  local allies = sideOf(guid, pool)

  call("SetCombatGroupID", function() Osi.SetCombatGroupID(guid, "") end)
  local faction, attacker = switchToNeutral(guid, allies, record.original_faction)
  local switched = faction ~= nil
  record.neutral = switched
  record.neutral_faction = faction
  record.deferred_neutral = not switched
  record.retried = nil
  record.allies = (not switched) and allies or nil

  if options.block_rejoin ~= false and combatGuid ~= ""
      and getConfig().StandDownBlockRejoinUntilFightEnds ~= false then
    if call("SetCanJoinCombat 0", function() Osi.SetCanJoinCombat(guid, 0) end) then
      record.rejoin_blocked = true
    end
  end

  local stillHostileTo = nil
  if switched then
    local hostile, toWhom = enemyOfParty(guid)
    if hostile then
      stillHostileTo = toWhom
    end
  end
  record.still_hostile_to = stillHostileTo ~= nil and tostring(stillHostileTo) or nil
  records()[key] = record

  if switched then
    local line = name .. " left the fight and is now neutral (was " .. shortFaction(record.original_faction) .. ")."
    if stillHostileTo ~= nil then
      line = line .. " The game still has them hostile to " .. displayName(stillHostileTo) .. "."
    end
    say(line)
  elseif attacker ~= nil then
    say(name .. " left the fight but keeps their faction for now: as a neutral, "
      .. displayName(attacker) .. " would attack them. They can't rejoin this fight; BG3AI tries again when it ends.")
  else
    say(name .. " left the fight, but their faction could not be changed.")
  end

  return true, {
    now_neutral = switched == true,
    original_faction = record.original_faction,
    rejoin_blocked = record.rejoin_blocked == true,
    kept_faction_because_of = attacker ~= nil and displayName(attacker) or nil,
    still_hostile_to = stillHostileTo ~= nil and displayName(stillHostileTo) or nil
  }
end

-- Puts a stood-down character back the way they were.
function StandDown.Undo(guid)
  local key = uuidOf(guid)
  local record = StandDown.Record(guid)
  if record == nil then
    return false, "not_stood_down"
  end
  local target = isGuid(record.guid) and record.guid or guid
  if tostring(record.original_faction or "") ~= "" then
    call("SetFaction undo", function() Osi.SetFaction(target, record.original_faction) end)
  end
  call("SetCombatGroupID undo", function()
    Osi.SetCombatGroupID(target, tostring(record.original_combat_group or ""))
  end)
  if record.rejoin_blocked == true then
    liftRejoinBlock(record, "undo")
  end
  clearReentryGuard(target)
  records()[key] = nil
  return true, record
end

-- A fight ended: give back combat to whoever left it (or any fight that is no
-- longer running), and retry the neutral faction where it was put off.
local function onFightOver(endedCombatGuid)
  local ended = uuidOf(endedCombatGuid)
  for _, record in pairs(records()) do
    if type(record) == "table" and (record.rejoin_blocked == true or record.deferred_neutral == true) then
      local theirs = uuidOf(record.combat_guid)
      if theirs == nil or theirs == ended or not combatActive(record.combat_guid) then
        liftRejoinBlock(record, "fight_over")
        retryNeutral(record)
      end
    end
  end
end

local function registerEvent(name, arity, callback)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(name, arity, "after", function(...)
      local callbackOk, callbackErr = pcall(callback, ...)
      if not callbackOk then
        debugLog(name .. " listener failed: " .. tostring(callbackErr))
      end
    end)
  end)
  if not ok then
    debugLog("failed to register " .. name .. "/" .. tostring(arity) .. ": " .. tostring(err))
  end
end

registerEvent("CombatEnded", 1, function(combatGuid)
  onFightOver(combatGuid)
end)

-- After a load: a fight that is over gets its rejoin back; a fight still
-- running gets the re-add guard back (it is not saved).
registerEvent("LevelGameplayStarted", 2, function()
  for _, record in pairs(records()) do
    if type(record) == "table" and record.rejoin_blocked == true then
      if combatActive(record.combat_guid) then
        armReentryGuard(record.guid, record.combat_guid)
      else
        liftRejoinBlock(record, "fight_over_on_load")
        retryNeutral(record)
      end
    end
  end
end)

-- ---------------------------------------------------------------------------
-- Console
-- ---------------------------------------------------------------------------

local function joinArgs(...)
  local parts = {}
  for _, value in ipairs({...}) do
    if tostring(value or "") ~= "" then
      parts[#parts + 1] = tostring(value)
    end
  end
  return table.concat(parts, " ")
end

local function resolveCharacter(text)
  text = tostring(text or "")
  if text == "" then
    return nil
  end
  if isGuid(text) then
    return text
  end
  if BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.ResolveGuidByDisplayName ~= nil then
    local ok, guid = pcall(BG3AI.NearbyCharacters.ResolveGuidByDisplayName, text)
    if ok and isGuid(guid) then
      return tostring(guid)
    end
  end
  local wanted = string.lower(text)
  for _, record in pairs(records()) do
    if type(record) == "table" and string.lower(tostring(record.name or "")) == wanted then
      return tostring(record.guid)
    end
  end
  return nil
end

-- !bg3ai_standdown <name or guid>: take them out of their fight and make them
-- neutral now. Works on bosses and non-enemies too.
Ext.RegisterConsoleCommand("bg3ai_standdown", function(_, ...)
  local wanted = joinArgs(...)
  local guid = resolveCharacter(wanted)
  if guid == nil then
    say("No character called '" .. wanted .. "' nearby. Use their name as shown in game, or their GUID.")
    return
  end
  local combatGuid = ""
  if queryBool("IsInCombat", function() return Osi.IsInCombat(guid) end) then
    combatGuid = tostring(query("CombatGetGuidFor", function() return Osi.CombatGetGuidFor(guid) end) or "")
    call("LeaveCombat console", function() Osi.LeaveCombat(guid) end)
    armReentryGuard(guid, combatGuid)
  end
  local applied, info = StandDown.Apply(guid, combatGuid, "console", {
    force = true, include_bosses = true, include_non_enemies = true
  })
  if not applied then
    say(displayName(guid) .. " was not changed (" .. tostring(info) .. ").")
  end
end)

-- !bg3ai_standdown_undo <name or guid>: put back their old faction and group.
Ext.RegisterConsoleCommand("bg3ai_standdown_undo", function(_, ...)
  local wanted = joinArgs(...)
  local guid = resolveCharacter(wanted)
  if guid == nil then
    say("No stood-down character called '" .. wanted .. "'. !bg3ai_standdown_list shows them.")
    return
  end
  local undone, record = StandDown.Undo(guid)
  if not undone then
    say(displayName(guid) .. " was not stood down by BG3AI, so there is nothing to undo.")
    return
  end
  say(tostring(record.name or displayName(guid)) .. " is back in " .. shortFaction(record.original_faction) .. ".")
end)

-- !bg3ai_standdown_list: everyone BG3AI has made neutral in this save.
Ext.RegisterConsoleCommand("bg3ai_standdown_list", function()
  local count = 0
  for _, record in pairs(records()) do
    if type(record) == "table" then
      count = count + 1
      local state = record.neutral == true and "neutral" or "kept faction (neutral put off)"
      say(tostring(record.name or record.guid) .. ": " .. state
        .. ", was " .. shortFaction(record.original_faction)
        .. (record.rejoin_blocked == true and ", kept out of the current fight" or "")
        .. ", by " .. tostring(record.source or "?"))
    end
  end
  if count == 0 then
    say("Nobody has been made neutral by BG3AI in this save.")
  end
  local enabled = StandDown.Enabled()
  say("Making leavers neutral is " .. (enabled and "on" or "off") .. " (MCM: BG3AI > Fights).")
end)

return StandDown
