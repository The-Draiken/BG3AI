BG3AI = BG3AI or {}
BG3AI.GameContext = BG3AI.GameContext or {}

local Context = BG3AI.GameContext
local unpackResults = table.unpack or unpack
local NULL_GUID = tostring((BG3AI.Config or {}).NullGuid or "NULL_00000000-0000-0000-0000-000000000000")
local GAME_CONTEXT_HISTORY_LIMIT = 40

-- This runtime exposes ModVars inconsistently (GetModVariables/SyncModVariables
-- can be nil despite RequiredVersion 30). Config.json defines ModTable=BG3AI,
-- so the compatibility PersistentVars table is savegame-attached and restored
-- before SessionLoaded. Keep all access centralized here.
PersistentVars = PersistentVars or {}

local function log(message)
  BG3AI.DebugLog("GameContext", message)
end

local function checkpointLog(message)
  _P("[BG3AI][GameContext] " .. tostring(message))
end

local SERVER_GAME_STATE_NAMES = {
  [0] = "Unknown",
  [1] = "Uninitialized",
  [2] = "Init",
  [3] = "Idle",
  [4] = "Exit",
  [5] = "LoadLevel",
  [6] = "LoadModule",
  [7] = "LoadSession",
  [8] = "UnloadLevel",
  [9] = "UnloadModule",
  [10] = "UnloadSession",
  [11] = "Sync",
  [12] = "Paused",
  [13] = "Running",
  [14] = "Save",
  [15] = "Disconnect",
  [16] = "BuildStory",
  [17] = "ReloadStory"
}

local function serverGameStateName(value)
  local numeric = tonumber(value)
  if numeric ~= nil and SERVER_GAME_STATE_NAMES[numeric] ~= nil then
    return SERVER_GAME_STATE_NAMES[numeric]
  end
  return tostring(value or "")
end

local function safeCall(label, callback)
  local results = {pcall(callback)}
  local ok = table.remove(results, 1)
  if not ok then
    log(label .. " failed: " .. tostring(results[1]))
    return false, nil
  end
  return true, unpackResults(results)
end

local function validGuid(value)
  local text = tostring(value or "")
  return text ~= "" and text ~= NULL_GUID
end

local function boolCall(label, callback)
  local ok, value = safeCall(label, callback)
  if not ok or value == nil then
    return nil
  end
  return value == true or tonumber(value) == 1
end

local function numberCall(label, callback, fallback)
  local ok, value = safeCall(label, callback)
  if ok and value ~= nil then
    return tonumber(value) or fallback
  end
  return fallback
end

local function clockToken()
  local epoch = numberCall("ClockEpoch", function()
    return Ext.Timer.ClockEpoch()
  end, 0)
  Context.CheckpointCounter = (Context.CheckpointCounter or 0) + 1
  return table.concat({
    tostring(math.floor(epoch)),
    tostring(Ext.Timer.MonotonicTime()),
    tostring(Context.CheckpointCounter)
  }, "-")
end

local function contextEventId()
  Context.EventCounter = (Context.EventCounter or 0) + 1
  return table.concat({
    tostring(Context.SessionId or ""),
    tostring(Ext.Timer.MonotonicTime()),
    tostring(Context.EventCounter)
  }, "-")
end

local function defaultState()
  return {
    schema_version = 1,
    elapsed_seconds = 0.0,
    tav_profile_id = "",
    tav_display_name = "",
    checkpoint_id = "",
    checkpoint_seconds = 0.0,
    combat_rounds_elapsed = 0,
    updated_reason = "new_timeline"
  }
end

local function normalizeState(raw)
  local state = defaultState()
  if type(raw) == "table" then
    for key, value in pairs(raw) do
      state[key] = value
    end
  end
  state.elapsed_seconds = math.max(0.0, tonumber(state.elapsed_seconds) or 0.0)
  state.checkpoint_seconds = math.max(0.0, tonumber(state.checkpoint_seconds) or state.elapsed_seconds)
  state.combat_rounds_elapsed = math.max(0, math.floor(tonumber(state.combat_rounds_elapsed) or 0))
  state.tav_profile_id = tostring(state.tav_profile_id or "")
  state.tav_display_name = tostring(state.tav_display_name or "")
  state.checkpoint_id = tostring(state.checkpoint_id or "")
  return state
end

local function refreshCheckpoint(reason)
  Context.State = normalizeState(Context.State)
  Context.State.checkpoint_id = clockToken()
  Context.State.checkpoint_seconds = Context.State.elapsed_seconds
  Context.State.updated_reason = tostring(reason or "timeline_checkpoint")
end

function Context.Persist(reason)
  Context.State = normalizeState(Context.State)
  Context.State.updated_reason = tostring(reason or "update")
  PersistentVars = PersistentVars or {}
  PersistentVars.TimelineState = Context.State
  return true
end

function Context.LoadPersistentState()
  PersistentVars = PersistentVars or {}
  local restored = PersistentVars.TimelineState
  Context.State = normalizeState(restored)
  if type(restored) ~= "table" then
    refreshCheckpoint("new_save_initialized")
    Context.Persist("new_save_initialized")
  end
  log("timeline loaded seconds=" .. tostring(Context.State.elapsed_seconds)
    .. " checkpoint=" .. tostring(Context.State.checkpoint_id)
    .. " tav=" .. tostring(Context.State.tav_profile_id))
  return Context.State
end

function Context.GameStateName()
  -- Query the engine first so a missed transition cannot leave services
  -- permanently gated by a stale LoadSession/Save state.
  local ok, current = pcall(function()
    return Ext.Utils.GetGameState()
  end)
  if ok and current ~= nil then
    local currentState = serverGameStateName(current)
    if currentState ~= "" then
      Context.GameState = currentState
      return currentState
    end
  end
  return serverGameStateName(Context.GameState)
end

function Context.IsGameRunning()
  return string.lower(Context.GameStateName()) == "running"
end

function Context.IsPaused()
  return Context.ClientPaused == true or not Context.IsGameRunning()
end

function Context.PauseReason()
  if Context.ClientPaused == true then
    return tostring(Context.ClientPauseReason or "client_pause_signal")
  end
  if not Context.IsGameRunning() then
    return "game_state_not_running"
  end
  return ""
end

function Context.OnTavSelected(tavProfileId, tavDisplayName)
  tavProfileId = tostring(tavProfileId or "")
  tavDisplayName = tostring(tavDisplayName or "")
  Context.State = normalizeState(Context.State)
  if tavProfileId ~= "" and Context.State.tav_profile_id ~= tavProfileId then
    Context.State = defaultState()
    Context.State.tav_profile_id = tavProfileId
    Context.State.tav_display_name = tavDisplayName
    refreshCheckpoint("new_tav_reset")
    Context.Persist("new_tav_reset")
    Context.WriteState("tav_reset")
    log("timeline reset for new Tav profile " .. tavProfileId)
    return true
  end
  if tavProfileId ~= "" then
    Context.State.tav_profile_id = tavProfileId
  end
  if tavDisplayName ~= "" then
    Context.State.tav_display_name = tavDisplayName
  end
  Context.Persist("tav_selected")
  return false
end

local function combatGuidFor(character)
  if not validGuid(character) then
    return ""
  end
  local ok, combatGuid = safeCall("CombatGetGuidFor " .. tostring(character), function()
    return Osi.CombatGetGuidFor(character)
  end)
  if ok and validGuid(combatGuid) then
    return tostring(combatGuid)
  end
  return ""
end

local function clearCombatStallPauseIfExploration()
  if Context.ClientPaused == true and tostring(Context.ClientPauseReason or "") == "game_clock_stalled" then
    Context.ClientPaused = false
    Context.ClientPauseReason = "running"
    Context.ClientStalledSamples = 0
  end
end

local function pruneStaleCombats()
  Context.Combats = Context.Combats or {}
  local removed = false
  for combatGuid, combat in pairs(Context.Combats) do
    if type(combat) ~= "table" then
      Context.Combats[combatGuid] = nil
      removed = true
    else
      combat.members = combat.members or {}
      for character in pairs(combat.members) do
        if combatGuidFor(character) ~= tostring(combatGuid) then
          combat.members[character] = nil
          removed = true
        end
      end
      if next(combat.members) == nil then
        Context.Combats[combatGuid] = nil
        removed = true
      else
        Context.Combats[combatGuid] = combat
      end
    end
  end
  if removed and next(Context.Combats) == nil then
    clearCombatStallPauseIfExploration()
  end
  return removed
end

local function relevantCombatGuid()
  pruneStaleCombats()
  if Context.IsPaused() then
    for combatGuid, combat in pairs(Context.Combats or {}) do
      if type(combat) == "table" and combat.relevant == true then
        return tostring(combatGuid)
      end
    end
    return ""
  end
  local host = nil
  safeCall("GetHostCharacter for combat", function()
    host = Osi.GetHostCharacter()
  end)
  local guid = combatGuidFor(host)
  if guid ~= "" then
    return guid
  end
  for combatGuid, combat in pairs(Context.Combats or {}) do
    if type(combat) == "table" and combat.relevant == true then
      return tostring(combatGuid)
    end
  end
  return ""
end

local function isRelevantCombat(combatGuid)
  combatGuid = tostring(combatGuid or "")
  if combatGuid == "" then
    return false
  end
  local count = numberCall("CombatGetInvolvedPartyMembersCount " .. combatGuid, function()
    return Osi.CombatGetInvolvedPartyMembersCount(combatGuid)
  end, 0)
  if count > 0 then
    return true
  end
  local combat = (Context.Combats or {})[combatGuid]
  if type(combat) == "table" then
    for character in pairs(combat.members or {}) do
      local partyMember = boolCall("IsPartyMember " .. tostring(character), function()
        return Osi.IsPartyMember(character, 1)
      end)
      if partyMember == true then
        return true
      end
    end
  end
  return false
end

function Context.CombatGuidFor(character)
  return combatGuidFor(character)
end

function Context.IsRelevantCombat(combatGuid)
  return isRelevantCombat(combatGuid)
end

function Context.EventCombatGuid(sourceGuid, targetGuid, payload)
  payload = type(payload) == "table" and payload or {}
  local explicit = tostring(payload.combat_guid or "")
  if explicit ~= "" and explicit ~= tostring((BG3AI.Config or {}).NullGuid or "") then
    return explicit
  end
  local sourceCombat = combatGuidFor(sourceGuid)
  if sourceCombat ~= "" then
    return sourceCombat
  end
  return combatGuidFor(targetGuid)
end

function Context.EventIsInRelevantCombat(sourceGuid, targetGuid, payload)
  local combatGuid = Context.EventCombatGuid(sourceGuid, targetGuid, payload)
  return combatGuid ~= "" and isRelevantCombat(combatGuid), combatGuid
end

function Context.NoteCombatMember(character, combatGuid)
  character = tostring(character or "")
  combatGuid = tostring(combatGuid or "")
  if not validGuid(character) or combatGuid == "" then
    return
  end
  Context.Combats = Context.Combats or {}
  local combat = Context.Combats[combatGuid] or {round = 0, members = {}, relevant = false}
  combat.members = combat.members or {}
  combat.members[character] = true
  combat.relevant = combat.relevant == true or isRelevantCombat(combatGuid)
  Context.Combats[combatGuid] = combat
end

function Context.RemoveCombatMember(character, combatGuid)
  combatGuid = tostring(combatGuid or "")
  local combat = (Context.Combats or {})[combatGuid]
  if type(combat) ~= "table" then
    pruneStaleCombats()
    return
  end
  combat.members[tostring(character or "")] = nil
  if next(combat.members or {}) == nil then
    Context.Combats[combatGuid] = nil
    if next(Context.Combats or {}) == nil then
      clearCombatStallPauseIfExploration()
    end
    Context.WriteState("combat_ended")
  else
    Context.Combats[combatGuid] = combat
  end
end

local function dispositionBetween(perspective, other)
  if not validGuid(perspective) or not validGuid(other) or tostring(perspective) == tostring(other) then
    return "self"
  end
  local enemy = boolCall("IsEnemy", function()
    return Osi.IsEnemy(perspective, other)
  end)
  if enemy == true then
    return "enemy"
  end
  local ally = boolCall("IsAlly", function()
    return Osi.IsAlly(perspective, other)
  end)
  if ally == true then
    return "ally"
  end
  return "neutral_or_unknown"
end

function Context.DispositionBetween(perspective, other)
  return dispositionBetween(perspective, other)
end

local function distanceBetween(left, right)
  if not validGuid(left) or not validGuid(right) then
    return nil
  end
  local ok, distance = safeCall("GetDistanceTo combat", function()
    return Osi.GetDistanceTo(left, right)
  end)
  if ok then
    return tonumber(distance)
  end
  return nil
end

local function participantSummary(character, perspective, existing)
  local snapshot = existing
  if type(snapshot) ~= "table" and BG3AI.CharacterState ~= nil and BG3AI.CharacterState.Capture ~= nil then
    snapshot = BG3AI.CharacterState.Capture(character, {reason = "event"})
  end
  snapshot = type(snapshot) == "table" and snapshot or {}
  local stats = type(snapshot.stats) == "table" and snapshot.stats or {}
  local state = type(snapshot.state) == "table" and snapshot.state or {}
  return {
    guid = tostring(character or snapshot.guid or ""),
    display_name = tostring(snapshot.display_name or snapshot.name or ""),
    disposition = dispositionBetween(perspective, character),
    is_party_member = boolCall("IsPartyMember combat participant", function()
      return Osi.IsPartyMember(character, 1)
    end) == true,
    distance_meters = distanceBetween(perspective, character),
    hp = tonumber(stats.hp) or 0,
    max_hp = tonumber(stats.max_hp) or 0,
    hp_percent = tonumber(stats.hp_percent) or 0.0,
    alive = not (state.dead == true),
    downed = state.knocked_out == true,
    can_speak = state.can_speak ~= false,
    statuses = snapshot.statuses or state.statuses or {}
  }
end

function Context.BuildCombatContext(perspective, nearbyCharacters)
  perspective = tostring(perspective or "")
  if not validGuid(perspective) then
    safeCall("GetHostCharacter combat context", function()
      perspective = tostring(Osi.GetHostCharacter() or "")
    end)
  end
  local combatGuid = combatGuidFor(perspective)
  if combatGuid == "" then
    combatGuid = relevantCombatGuid()
  end
  local result = {
    in_combat = combatGuid ~= "",
    combat_guid = combatGuid,
    round = 0,
    active_entity_guid = "",
    active_entity_name = "",
    perspective_guid = perspective,
    allies = {},
    enemies = {},
    neutral_or_unknown = {},
    participants = {}
  }
  if combatGuid == "" then
    return result
  end

  local combat = (Context.Combats or {})[combatGuid]
  if type(combat) == "table" then
    result.round = math.floor(tonumber(combat.round) or 0)
  end
  safeCall("CombatGetActiveEntity " .. combatGuid, function()
    result.active_entity_guid = tostring(Osi.CombatGetActiveEntity(combatGuid) or "")
  end)
  if validGuid(result.active_entity_guid) and BG3AI.CharacterState ~= nil and BG3AI.CharacterState.Capture ~= nil then
    local activeSnapshot = BG3AI.CharacterState.Capture(result.active_entity_guid, {reason = "event"})
    if type(activeSnapshot) == "table" then
      result.active_entity_name = tostring(activeSnapshot.display_name or activeSnapshot.name or "")
    end
  end

  local byGuid = {}
  for _, entry in ipairs(type(nearbyCharacters) == "table" and nearbyCharacters or {}) do
    if type(entry) == "table" and validGuid(entry.guid) then
      byGuid[tostring(entry.guid)] = entry
      Context.NoteCombatMember(entry.guid, combatGuidFor(entry.guid))
    end
  end
  local memberGuids = {}
  local seen = {}
  if type(combat) == "table" then
    for character in pairs(combat.members or {}) do
      if not seen[character] then
        seen[character] = true
        table.insert(memberGuids, character)
      end
    end
  end
  for character in pairs(byGuid) do
    if combatGuidFor(character) == combatGuid and not seen[character] then
      seen[character] = true
      table.insert(memberGuids, character)
    end
  end
  if validGuid(perspective) and not seen[perspective] then
    table.insert(memberGuids, perspective)
  end

  for _, character in ipairs(memberGuids) do
    local summary = participantSummary(character, perspective, byGuid[character])
    table.insert(result.participants, summary)
    if summary.disposition == "ally" or summary.disposition == "self" then
      table.insert(result.allies, summary)
    elseif summary.disposition == "enemy" then
      table.insert(result.enemies, summary)
    else
      table.insert(result.neutral_or_unknown, summary)
    end
  end
  return result
end

function Context.TimeSnapshot()
  Context.State = normalizeState(Context.State)
  local combatGuid = relevantCombatGuid()
  local combat = (Context.Combats or {})[combatGuid]
  return {
    elapsed_seconds = Context.State.elapsed_seconds,
    mode = combatGuid ~= "" and "combat_rounds" or "exploration_half_realtime",
    combat_round = type(combat) == "table" and (tonumber(combat.round) or 0) or 0,
    combat_guid = combatGuid,
    checkpoint_id = Context.State.checkpoint_id,
    checkpoint_seconds = Context.State.checkpoint_seconds,
    tav_profile_id = Context.State.tav_profile_id,
    tav_display_name = Context.State.tav_display_name,
    session_id = tostring(Context.SessionId or ""),
    game_state = Context.GameStateName(),
    paused = Context.IsPaused(),
    pause_reason = Context.PauseReason(),
    server_game_time = Context.LastGameClock,
    client_game_time = Context.ClientGameTime,
    client_stalled_samples = tonumber(Context.ClientStalledSamples) or 0
  }
end

function Context.Attach(message, perspective)
  if type(message) ~= "table" then
    return message
  end
  if type(message.game_time) ~= "table" then
    message.game_time = Context.TimeSnapshot()
  end
  local payload = type(message.payload) == "table" and message.payload or {}
  local nearby = payload.nearby_characters
  local source = type(message.source) == "table" and message.source or {}
  perspective = tostring(perspective or source.guid or payload.host_guid or "")
  if type(message.combat_context) ~= "table" then
    message.combat_context = Context.BuildCombatContext(perspective, nearby)
  end
  return message
end

function Context.WriteState(action)
  if BG3AI.Bridge == nil then
    return false
  end
  local message = Context.Attach({
    type = "game_context",
    timestamp = tostring(Ext.Timer.MonotonicTime()),
    event_id = contextEventId(),
    action = tostring(action or "updated"),
    payload = {
      action = tostring(action or "updated"),
      tav_display_name = tostring((BG3AI.Config or {}).SelectedTavDisplayName or Context.State.tav_display_name or ""),
      tav_profile_id = Context.State.tav_profile_id,
      checkpoint_id = Context.State.checkpoint_id,
      checkpoint_seconds = Context.State.checkpoint_seconds
    }
  })
  local path = BG3AI.Bridge.OutPath(BG3AI.Bridge.GetFileName("GameContext", "game_context.json"))
  local fixedSaved = BG3AI.Bridge.SaveJson(path, message)
  Context.GameContextEvents = Context.GameContextEvents or {}
  table.insert(Context.GameContextEvents, message)
  while #Context.GameContextEvents > GAME_CONTEXT_HISTORY_LIMIT do
    table.remove(Context.GameContextEvents, 1)
  end
  local eventsPath = BG3AI.Bridge.OutPath(BG3AI.Bridge.GetFileName("GameContextEvents", "game_context_events.json"))
  local historySaved = BG3AI.Bridge.SaveJson(eventsPath, {
    type = "game_context_events",
    timestamp = tostring(Ext.Timer.MonotonicTime()),
    events = Context.GameContextEvents
  })
  return fixedSaved == true or historySaved == true
end

function Context.BeginSave()
  Context.State = normalizeState(Context.State)
  -- Every distinct save needs its own ID, including repeated quicksaves made
  -- before the in-world timeline advances. This exact ID is serialized into
  -- PersistentVars and is also sent to Godot for the matching card backup.
  refreshCheckpoint("save_checkpoint_created")
  Context.Persist("save_started")
  Context.SaveInProgress = true
  local wrote = Context.WriteState("save_started")
  checkpointLog("save started; checkpoint=" .. Context.State.checkpoint_id
    .. " seconds=" .. tostring(Context.State.checkpoint_seconds)
    .. " bridge_write=" .. tostring(wrote))
end

function Context.CompleteSave()
  if not Context.SaveInProgress then
    return
  end
  Context.SaveInProgress = false
  Context.Persist("save_completed")
  local wrote = Context.WriteState("save_completed")
  checkpointLog("save completed; checkpoint=" .. tostring(Context.State.checkpoint_id)
    .. " bridge_write=" .. tostring(wrote))
end

local function stateLooksLikeSaving(value)
  local text = string.lower(serverGameStateName(value))
  return string.find(text, "save", 1, true) ~= nil and string.find(text, "load", 1, true) == nil
end

local function registerOsiris(name, arity, callback)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(name, arity, "after", callback)
  end)
  if not ok then
    log("failed to register " .. name .. ": " .. tostring(err))
  end
end

Context.State = defaultState()
Context.Combats = {}
Context.GameState = Context.GameStateName()

function Context.StartTimelineLoop()
  if Context.TimelineLoopStarted then
    return
  end
  Context.TimelineLoopStarted = true
  Context.Generation = (Context.Generation or 0) + 1
  local generation = Context.Generation
  local function readGameClock()
    local ok, value = safeCall("Timer.GameTime timeline", function()
      return Ext.Timer.GameTime()
    end)
    if ok and value ~= nil then
      return tonumber(value)
    end
    return nil
  end

  Context.LastGameClock = readGameClock()

  local function gameClockDelta(current, previous)
    if current == nil or previous == nil then
      return nil
    end
    local delta = current - previous
    if delta < 0 then
      return 0.0
    end
    if delta > 100.0 then
      delta = delta / 1000.0
    end
    if delta > 5.0 then
      delta = 5.0
    end
    return delta
  end

  local function explorationTick()
    if generation ~= Context.Generation then
      return
    end
    local currentGameClock = readGameClock()
    local delta = gameClockDelta(currentGameClock, Context.LastGameClock)
    if currentGameClock ~= nil then
      Context.LastGameClock = currentGameClock
    end
    local clientGameClock = tonumber(Context.ClientGameTime)
    local clientDelta = gameClockDelta(clientGameClock, Context.LastClientGameTime)
    if clientGameClock ~= nil then
      Context.LastClientGameTime = clientGameClock
    end
    local shouldAdvance = Context.IsGameRunning()
      and not Context.IsPaused()
      and relevantCombatGuid() == ""
      and not Context.SaveInProgress
    local gameSeconds = 0.0
    if shouldAdvance then
      gameSeconds = math.max(tonumber(delta) or 0.0, tonumber(clientDelta) or 0.0)
      if gameSeconds > 0.0 then
        Context.State.elapsed_seconds = (tonumber(Context.State.elapsed_seconds) or 0.0) + (gameSeconds * 0.5)
      end
    end
    if shouldAdvance and gameSeconds > 0.0 then
      refreshCheckpoint("exploration_tick")
      Context.Persist("exploration_tick")
      local publishInterval = math.max(5.0, tonumber((BG3AI.Config or {}).TimelinePublishIntervalSeconds) or 15.0)
      local lastPublished = tonumber(Context.LastPublishedSeconds) or -publishInterval
      if Context.State.elapsed_seconds - lastPublished >= publishInterval then
        Context.LastPublishedSeconds = Context.State.elapsed_seconds
        Context.WriteState("timeline_updated")
      end
    end
    Ext.Timer.WaitFor(1000, explorationTick)
  end

  Ext.Timer.WaitFor(1000, explorationTick)
  log("pause-aware exploration timeline started")
end

if BG3AI.Channels ~= nil and BG3AI.Channels.PauseState ~= nil then
  BG3AI.Channels.PauseState:SetHandler(function(data)
    data = type(data) == "table" and data or {}
    Context.ClientGameState = tostring(data.state or "")
    Context.ClientPaused = data.paused == true
    Context.ClientPauseReason = tostring(data.reason or "")
    Context.ClientGameTime = tonumber(data.game_time)
    Context.ClientStalledSamples = tonumber(data.stalled_samples) or 0
    Context.WriteState("pause_state_changed")
  end)
end

function Context.WritePendingLoadState()
  if not Context.PendingLoadWrite or not Context.IsGameRunning() then
    return
  end
  Context.PendingLoadWrite = false
  Ext.Timer.WaitFor(250, function()
    if Context.IsGameRunning() then
      local wrote = Context.WriteState("save_loaded")
      checkpointLog("load notification sent; checkpoint=" .. tostring(Context.State.checkpoint_id)
        .. " bridge_write=" .. tostring(wrote))
    else
      Context.PendingLoadWrite = true
    end
  end)
end

registerOsiris("EnteredCombat", 2, function(character, combatGuid)
  Context.NoteCombatMember(character, combatGuid)
end)

registerOsiris("LeftCombat", 2, function(character, combatGuid)
  Context.RemoveCombatMember(character, combatGuid)
end)

registerOsiris("CombatRoundStarted", 2, function(combatGuid, round)
  combatGuid = tostring(combatGuid or "")
  Context.Combats = Context.Combats or {}
  local combat = Context.Combats[combatGuid] or {members = {}, relevant = false}
  local previousRound = math.floor(tonumber(combat.round) or 0)
  local newRound = math.floor(tonumber(round) or 0)
  combat.round = newRound
  combat.relevant = combat.relevant == true or isRelevantCombat(combatGuid)
  Context.Combats[combatGuid] = combat
  if combat.relevant and newRound > previousRound then
    Context.State.elapsed_seconds = (tonumber(Context.State.elapsed_seconds) or 0.0) + 6.0
    Context.State.combat_rounds_elapsed = (tonumber(Context.State.combat_rounds_elapsed) or 0) + 1
    refreshCheckpoint("combat_round_" .. tostring(newRound))
    Context.Persist("combat_round_" .. tostring(newRound))
    Context.WriteState("combat_round_started")
    log("combat round " .. tostring(newRound) .. " advanced timeline by 6 seconds")
  end
end)

-- GameStateChanged is the supported public event in Script Extender v30.
-- Accessing the internal EsvLuaGameStateChanged alias returns a proxy that
-- looks truthy but never dispatches and logs "nonexistent event".
Ext.Events.GameStateChanged:Subscribe(function(event)
  local fromState = serverGameStateName(event.FromState)
  local toState = serverGameStateName(event.ToState)
  Context.GameState = toState
  log("game state " .. fromState .. " -> " .. toState)
  local wasSaving = stateLooksLikeSaving(fromState)
  local isSaving = stateLooksLikeSaving(toState)
  local handledSaveTransition = false
  if isSaving and not wasSaving then
    Context.BeginSave()
    handledSaveTransition = true
  elseif wasSaving and not isSaving then
    Context.CompleteSave()
    handledSaveTransition = true
  end
  if Context.IsGameRunning() then
    Context.StartTimelineLoop()
    Context.WritePendingLoadState()
  end
  -- game_context.json is a fixed mailbox. Do not immediately overwrite the
  -- save_started/save_completed notification before Godot can poll it.
  if not handledSaveTransition then
    Context.WriteState("game_state_changed")
  end
end)

Ext.Events.SessionLoaded:Subscribe(function()
  Context.Combats = {}
  Context.GameContextEvents = {}
  Context.SessionId = clockToken()
  Context.SaveInProgress = false
  Context.Generation = (Context.Generation or 0) + 1
  Context.TimelineLoopStarted = false
  Context.LoadPersistentState()
  Context.ClientPaused = false
  Context.LastPublishedSeconds = Context.State.elapsed_seconds - math.max(5.0, tonumber((BG3AI.Config or {}).TimelinePublishIntervalSeconds) or 15.0)
  Context.PendingLoadWrite = true
  checkpointLog("session loaded; restored checkpoint=" .. tostring(Context.State.checkpoint_id))
  if Context.IsGameRunning() then
    Context.StartTimelineLoop()
    Context.WritePendingLoadState()
  end
end)

Ext.RegisterConsoleCommand("bg3ai_time_status", function()
  _P("[BG3AI][GameContext] " .. Ext.Json.Stringify({
    game_time = Context.TimeSnapshot(),
    combat = Context.BuildCombatContext(nil, nil)
  }, {Beautify = true, StringifyInternalTypes = true}))
end)

Ext.RegisterConsoleCommand("bg3ai_save_checkpoint", function()
  Context.BeginSave()
  Context.CompleteSave()
end)

log("registered save-persistent hybrid timeline and combat context")
