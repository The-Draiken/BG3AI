BG3AI = BG3AI or {}
BG3AI.Bridge = BG3AI.Bridge or {}

local Bridge = BG3AI.Bridge
-- Rolling history for transactional outputs that used to overwrite a single
-- fixed file on every call (speak_result.json, action_result.json). A rapid
-- pair of these -- two queued speech attempts finishing close together, or a
-- retry following a failure -- clobbered whichever one the external app
-- hadn't polled yet, so entries silently never arrived. Each write now also
-- carries a capped history alongside the existing single "latest" object, the
-- same pattern DialogCaptureService already uses for Capture.Outbox.
Bridge.SpeakResultOutbox = Bridge.SpeakResultOutbox or {}
Bridge.ActionResultOutbox = Bridge.ActionResultOutbox or {}

local function log(message)
  BG3AI.DebugLog("Bridge", message)
end

local function getConfig()
  return BG3AI and BG3AI.Config or {}
end

local function nowText()
  return tostring(Ext.Timer.MonotonicTime())
end

local function joinArgs(...)
  local parts = {...}
  local text = {}
  for i, value in ipairs(parts) do
    text[i] = tostring(value)
  end
  return table.concat(text, " ")
end

local function stringify(payload)
  if BG3AI.Names ~= nil then
    pcall(BG3AI.Names.CleanNameFields, payload)
  end
  -- Every bridge write (events.json, heartbeat.json, speak_result.json, ...)
  -- goes through here, and during combat that can be well over once a
  -- second. Beautify only adds indentation/newlines for a human reading the
  -- file directly -- the Godot app's JSON parser doesn't care -- so it's
  -- pure wasted CPU on the hot path. Turned off to cut per-write cost;
  -- flip back to true only if you need to eyeball these files by hand.
  local ok, result = pcall(function()
    return Ext.Json.Stringify(payload, {
      Beautify = false,
      StringifyInternalTypes = true
    })
  end)

  if ok and result ~= nil then
    return result
  end

  return '{"type":"json_stringify_failed","success":false}'
end

local function lower(value)
  return string.lower(tostring(value or ""))
end

local function normalizePrefixes(value)
  local prefixes = {}
  local seen = {}

  local function add(raw)
    local prefix = string.upper(tostring(raw or "")):gsub("^%s+", ""):gsub("%s+$", "")
    if prefix ~= "" and seen[prefix] ~= true then
      seen[prefix] = true
      table.insert(prefixes, prefix)
    end
  end

  if type(value) == "table" then
    for _, prefix in ipairs(value) do
      add(prefix)
    end
  elseif value ~= nil then
    local text = tostring(value)
    text = text:gsub("[,;]", "\n")
    for prefix in string.gmatch(text, "[^\n]+") do
      add(prefix)
    end
  end

  return prefixes
end

function Bridge.InPath(fileName)
  local config = getConfig()
  return (config.BridgeIn or "BG3AIApp/In") .. "/" .. tostring(fileName)
end

function Bridge.OutPath(fileName)
  local config = getConfig()
  return (config.BridgeOut or "BG3AIApp/Out") .. "/" .. tostring(fileName)
end

function Bridge.GetFileName(key, fallback)
  local files = getConfig().BridgeFiles or {}
  return files[key] or fallback
end

function Bridge.LoadText(path)
  local ok, raw = pcall(function()
    return Ext.IO.LoadFile(path)
  end)

  if not ok then
    return nil, "load_failed:" .. tostring(raw)
  end

  if raw == nil or raw == "" then
    return nil, "missing"
  end

  return raw, nil
end

function Bridge.ParseJson(raw)
  local ok, data = pcall(function()
    return Ext.Json.Parse(raw)
  end)

  if not ok then
    return nil, "json_parse_failed:" .. tostring(data)
  end

  if data == nil then
    return nil, "json_parse_returned_nil"
  end

  return data, nil
end

function Bridge.SaveJson(path, payload)
  if type(payload) == "table" and BG3AI.GameContext ~= nil and BG3AI.GameContext.Attach ~= nil then
    BG3AI.GameContext.Attach(payload)
  end
  local ok, result = pcall(function()
    return Ext.IO.SaveFile(path, stringify(payload))
  end)

  if not ok then
    log("save failed " .. tostring(path) .. ": " .. tostring(result))
    return false
  end

  log("wrote " .. tostring(path) .. " success=" .. tostring(result))
  return result == true
end

local function stableCopy(value, ignoredKeys, seen)
  if type(value) ~= "table" then
    return value
  end
  seen = seen or {}
  if seen[value] ~= nil then
    return "<cycle>"
  end
  seen[value] = true
  local copy = {}
  for key, child in pairs(value) do
    if not (type(key) == "string" and ignoredKeys[key] == true) then
      copy[key] = stableCopy(child, ignoredKeys, seen)
    end
  end
  seen[value] = nil
  return copy
end

function Bridge.SaveJsonIfChanged(path, payload, ignoredKeys)
  ignoredKeys = type(ignoredKeys) == "table" and ignoredKeys or {}
  local signature = stringify(stableCopy(payload, ignoredKeys, {}))
  Bridge.LastWrittenSignatures = Bridge.LastWrittenSignatures or {}
  if Bridge.LastWrittenSignatures[path] == signature then
    return true, false
  end
  local saved = Bridge.SaveJson(path, payload)
  if saved then
    Bridge.LastWrittenSignatures[path] = signature
  end
  return saved, saved == true
end

function Bridge.WriteStatus(payload)
  payload = payload or {}
  payload.type = payload.type or "bridge_status"
  payload.timestamp = payload.timestamp or nowText()
  payload.bridge_root = getConfig().BridgeRoot or "BG3AIApp"
  payload.in_path = getConfig().BridgeIn or "BG3AIApp/In"
  payload.out_path = getConfig().BridgeOut or "BG3AIApp/Out"

  return Bridge.SaveJson(Bridge.OutPath(Bridge.GetFileName("Status", "status.json")), payload)
end

local function appendOutboxHistory(outbox, entry, configKey)
  table.insert(outbox, entry)
  local maxHistory = math.max(1, math.floor(tonumber(getConfig()[configKey]) or 24))
  while #outbox > maxHistory do
    table.remove(outbox, 1)
  end
  return outbox
end

function Bridge.WriteSpeakResult(result)
  result = result or {}
  result.type = result.type or "speak_overhead_result"
  result.timestamp = result.timestamp or nowText()
  Bridge.RememberTransactionalResult(result)

  -- Unconditional (not gated by VerboseLogging) one-line summary of how this
  -- line was actually delivered. "StartDialog_Internal"/"StartBehaviorDialog_Internal"
  -- register in BG3's own dialogue history; "DebugText" is an overhead-only
  -- fallback that does not. This is the one piece of evidence needed to
  -- confirm whether missed native-combat-log entries line up with DebugText
  -- fallbacks -- grep any future bg3_log/log.txt for "[BG3AI][SpeakResult]".
  _P("[BG3AI][SpeakResult] speaker=" .. tostring(result.speaker or "")
    .. " success=" .. tostring(result.success)
    .. " method=" .. tostring(result.method or "")
    .. " key=" .. tostring(result.dialog_key or "")
    .. " fallback=" .. tostring(result.fallback == true)
    .. " reason=" .. tostring(result.fallback_reason or result.error or "")
    .. " text=" .. tostring(result.text or ""):gsub("[\r\n]+", " "))

  Bridge.SpeakResultOutbox = Bridge.SpeakResultOutbox or {}
  appendOutboxHistory(Bridge.SpeakResultOutbox, stableCopy(result, {}, {}), "SpeakResultHistoryLength")
  local payload = stableCopy(result, {}, {})
  payload.speak_result_log = Bridge.SpeakResultOutbox

  return Bridge.SaveJson(Bridge.OutPath(Bridge.GetFileName("SpeakResult", "speak_result.json")), payload)
end

function Bridge.WriteActionResult(result)
  result = result or {}
  result.type = result.type or "action_result"
  result.timestamp = result.timestamp or nowText()
  Bridge.RememberTransactionalResult(result)

  Bridge.ActionResultOutbox = Bridge.ActionResultOutbox or {}
  appendOutboxHistory(Bridge.ActionResultOutbox, stableCopy(result, {}, {}), "ActionResultHistoryLength")
  local payload = stableCopy(result, {}, {})
  payload.action_result_log = Bridge.ActionResultOutbox

  return Bridge.SaveJson(Bridge.OutPath(Bridge.GetFileName("ActionResult", "action_result.json")), payload)
end

function Bridge.WriteApprovalChanged(payload)
  payload = payload or {}
  payload.type = payload.type or "approval_changed"
  payload.timestamp = payload.timestamp or nowText()
  return Bridge.SaveJson(Bridge.OutPath(Bridge.GetFileName("ApprovalChanged", "approval_changed.json")), payload)
end

function Bridge.TransactionalResultKey(path, result)
  if type(result) ~= "table" then
    return nil
  end
  local requestId = result.request_id or result.id
  local sourcePath = result.source_path or path
  if requestId == nil or requestId == "" or sourcePath == nil or sourcePath == "" then
    return nil
  end
  return tostring(sourcePath) .. "|id|" .. tostring(requestId)
end

function Bridge.RememberTransactionalResult(result)
  local key = Bridge.TransactionalResultKey(nil, result)
  if key == nil then
    return
  end
  Bridge.LastTransactionalResults = Bridge.LastTransactionalResults or {}
  Bridge.LastTransactionalResults[key] = result
end

function Bridge.ReplayTransactionalResult(path, requestKey)
  Bridge.LastTransactionalResults = Bridge.LastTransactionalResults or {}
  local result = Bridge.LastTransactionalResults[requestKey]
  if type(result) ~= "table" then
    return false
  end
  local copy = stableCopy(result, {}, {})
  copy.replayed_duplicate = true
  if copy.type == "speak_overhead_result" then
    return Bridge.WriteSpeakResult(copy)
  end
  if copy.type == "action_result" then
    return Bridge.WriteActionResult(copy)
  end
  return false
end

local function getPayload(message)
  if type(message) == "table" and type(message.payload) == "table" then
    return message.payload
  end

  return message
end

local function getMessageType(message)
  if type(message) ~= "table" then
    return ""
  end

  local payload = getPayload(message)
  return tostring(message.type or payload.type or "")
end

local function getRequestKey(path, raw, message)
  if type(message) ~= "table" then
    return path .. "|raw|" .. tostring(raw)
  end

  local payload = getPayload(message)
  local requestId = message.request_id or message.id or payload.request_id or payload.id
  if requestId ~= nil and requestId ~= "" then
    return path .. "|id|" .. tostring(requestId)
  end

  local timestamp = message.timestamp or payload.timestamp
  if timestamp ~= nil and timestamp ~= "" then
    return path .. "|timestamp|" .. tostring(timestamp)
  end

  return path .. "|raw|" .. tostring(raw)
end

local function monotonicMs()
  return tonumber(Ext.Timer.MonotonicTime()) or 0
end

-- command.json and speak.json are two parallel mailboxes for the same
-- speak_overhead traffic -- Bridge.PollOnce/Bridge.PrimeFixedMailboxes poll
-- both of them every tick as a pair. getRequestKey above bakes the source
-- `path` into its key, which is correct for detecting a re-read of the SAME
-- file, but means the SAME request written to BOTH files looks like two
-- distinct, brand-new requests: one via command.json, one via speak.json.
-- Bridge.HandleSpeakOverhead -> BG3AI.Speech.Enqueue then runs twice for one
-- logical line, and because Speech's own duplicate-suppression window
-- (SpeechDuplicateWindowMs, 5s by default) is shorter than the queue spacing
-- for any line of more than ~70 characters (SpeechQueueBaseDelayMs +
-- SpeechQueueCharDelayMs*len), the second queued copy plays right past that
-- guard -- which is why the overhead text/dialogue has been showing up twice
-- over a character's head on essentially every generated line. This tracks a
-- path-INDEPENDENT signature across all bridge mailboxes so the second copy
-- of the same request, however it arrives, is recognized and skipped instead
-- of being treated as new.
local function getCrossMailboxRequestKey(message)
  if type(message) ~= "table" then
    return nil
  end

  local payload = getPayload(message)
  local requestId = message.request_id or message.id or payload.request_id or payload.id
  if requestId ~= nil and requestId ~= "" then
    return "id|" .. tostring(requestId)
  end

  -- No explicit request id to key on: fall back to the exact content that
  -- makes two mailbox files "the same logical request" for speak_overhead
  -- traffic specifically, since that is the one message type known to be
  -- mirrored across command.json and speak.json.
  if getMessageType(message) == "speak_overhead" then
    local speech = message.speech or payload.speech or message.text or payload.text or ""
    local speaker = message.speaker_guid or payload.speaker_guid or message.speaker or payload.speaker or ""
    if tostring(speech) ~= "" then
      return "speak|" .. tostring(speaker) .. "|" .. tostring(speech)
    end
  end

  return nil
end

local function pruneCrossMailboxKeys(now)
  Bridge.LastProcessedCrossMailboxKeys = Bridge.LastProcessedCrossMailboxKeys or {}
  -- Comfortably longer than the slowest a mirrored duplicate could realistically
  -- arrive: BridgePollIntervalMs plus the longest possible speech queue delay.
  local pruneAfterMs = 20000
  for key, seenAt in pairs(Bridge.LastProcessedCrossMailboxKeys) do
    if now - (tonumber(seenAt) or 0) > pruneAfterMs then
      Bridge.LastProcessedCrossMailboxKeys[key] = nil
    end
  end
end

local function resolveSpeakerRequest(message)
  local payload = getPayload(message)
  local speakerGuid = message.speaker_guid or payload.speaker_guid
  if speakerGuid ~= nil and speakerGuid ~= "" then
    return speakerGuid, nil
  end

  local speakerDisplayName = message.speaker_display_name or payload.speaker_display_name
  if speakerDisplayName ~= nil and speakerDisplayName ~= "" then
    if BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.ResolveGuidByDisplayName ~= nil then
      local resolvedGuid = BG3AI.NearbyCharacters.ResolveGuidByDisplayName(speakerDisplayName)
      if resolvedGuid ~= nil and resolvedGuid ~= "" then
        return resolvedGuid, nil
      end
    end
    return nil, "speaker_display_name_not_in_latest_roster:" .. tostring(speakerDisplayName)
  end

  local speakerMode = message.speaker_mode or payload.speaker_mode
  if speakerMode ~= nil and speakerMode ~= "" then
    return speakerMode, nil
  end

  local speaker = message.speaker or payload.speaker
  local speakerText = tostring(speaker or "")
  local normalized = lower(speakerText)
  if normalized == "host" or normalized == "current" or normalized == "selected" or normalized == "debug" then
    return speakerText, nil
  end

  if string.find(speakerText, "-", 1, true) or string.find(speakerText, "_", 1, true) then
    return speakerText, nil
  end

  if speakerText ~= "" then
    return nil, "speaker_display_name_requires_guid_or_mode:" .. speakerText
  end

  return "host", nil
end

function Bridge.HandleDebugPing(path, raw, message)
  local payload = getPayload(message)
  local response = {
    type = "debug_pong",
    success = true,
    request_id = message.request_id or payload.request_id,
    source_path = path,
    timestamp = nowText(),
    message = "BG3AI bridge debug ping reached Lua"
  }

  Bridge.WriteStatus(response)
  return true, response
end

-- ---------------------------------------------------------------------------
-- Thoughts in the combat log (MCM: "Combat Log" tab, thoughts_in_combat_log).
-- ---------------------------------------------------------------------------

-- Values the client pushed over BG3AI.Channels.Settings (see MCMClient.lua).
-- Only consulted when the server cannot read MCM itself.
Bridge.ClientSettings = Bridge.ClientSettings or {}

-- Reads one of this mod's MCM settings from server Lua. Returns value, found.
local function readMcmSetting(settingId)
  local value = nil
  local found = false
  pcall(function()
    if MCM ~= nil and MCM.Get ~= nil then
      local current = MCM.Get(settingId)
      if current ~= nil then
        value = current
        found = true
      end
    end
  end)
  if not found then
    pcall(function()
      if Mods ~= nil and Mods.BG3MCM ~= nil and Mods.BG3MCM.MCMAPI ~= nil then
        local current = Mods.BG3MCM.MCMAPI:GetSettingValue(settingId, getConfig().ModuleUUID)
        if current ~= nil then
          value = current
          found = true
        end
      end
    end)
  end
  return value, found
end

-- The three checkboxes on the Combat Log tab, and the Config.lua value
-- used for each when MCM can't be read at all.
--   party      a party member's thought, spoken or not
--   npc_speech an NPC's thought that came with a spoken line
--   npc_alone  an NPC's thought with no spoken line (only thinking, or
--              thinking while doing something)
Bridge.ThoughtSettings = {
  party = {id = "thoughts_in_combat_log", config = "ThoughtsInCombatLog"},
  npc_speech = {id = "npc_thoughts_with_speech_in_combat_log", config = "NpcThoughtsWithSpeechInCombatLog"},
  npc_alone = {id = "npc_thoughts_alone_in_combat_log", config = "NpcThoughtsAloneInCombatLog"}
}

-- Returns enabled, source ("mcm" / "client" / "config").
function Bridge.ThoughtSettingEnabled(which)
  local setting = Bridge.ThoughtSettings[which] or Bridge.ThoughtSettings.party
  local value, found = readMcmSetting(setting.id)
  if found then
    return value == true, "mcm"
  end
  if Bridge.ClientSettings[setting.id] ~= nil then
    return Bridge.ClientSettings[setting.id] == true, "client"
  end
  return getConfig()[setting.config] == true, "config"
end

function Bridge.ThoughtsInCombatLogEnabled()
  return Bridge.ThoughtSettingEnabled("party")
end

function Bridge.AnyThoughtsInCombatLogEnabled()
  for which, _ in pairs(Bridge.ThoughtSettings) do
    if Bridge.ThoughtSettingEnabled(which) then
      return true
    end
  end
  return false
end

-- One thought can reach the mod twice: in speak.json with the spoken line,
-- and in the app's dialogue_ui.json (Server/ThoughtLogService.lua). Whichever
-- gets here first is the one handled; the other is skipped.
Bridge.ThoughtsHandled = Bridge.ThoughtsHandled or {}
local THOUGHT_REPEAT_WINDOW_MS = 10 * 60 * 1000

local function thoughtKey(speaker, text)
  local id = tostring(speaker or "")
  id = id:match("(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$") or id
  return string.lower(id) .. "|" .. string.lower(tostring(text or ""))
end

-- Records the thought as handled. Returns false if it already was, recently.
local function claimThought(speaker, text)
  local now = Ext.Timer.MonotonicTime()
  for key, at in pairs(Bridge.ThoughtsHandled) do
    if now - at > THOUGHT_REPEAT_WINDOW_MS then
      Bridge.ThoughtsHandled[key] = nil
    end
  end
  local key = thoughtKey(speaker, text)
  if Bridge.ThoughtsHandled[key] ~= nil then
    return false
  end
  Bridge.ThoughtsHandled[key] = now
  return true
end

-- True when this thought already came through (speak.json brought it, or it
-- was shown). Only looks; does not claim it.
function Bridge.ThoughtHandled(speaker, text)
  local at = Bridge.ThoughtsHandled[thoughtKey(speaker, text)]
  return at ~= nil and Ext.Timer.MonotonicTime() - at <= THOUGHT_REPEAT_WINDOW_MS
end

local function isPartyMember(character)
  local member = false
  pcall(function()
    local result = Osi.IsPartyMember(character, 1)
    member = result == 1 or result == true
  end)
  return member
end

-- Writes a character's private thought to the combat log, if the player
-- turned that on. The only way to get text into BG3's combat log is to have
-- the character "say" it as an automated dialog line, so that is what this
-- queues. A thought does not require a spoken line: if they think and say
-- nothing, this line is the one that gets displayed.
--
-- Which checkbox applies: party members use "thoughts_in_combat_log" for
-- every thought; anyone else uses one of the two NPC checkboxes, depending
-- on queueOptions.alone (true: the thought came without a spoken line).
--
-- queueOptions.low_priority (default true) keeps a thought that follows a
-- real spoken line from delaying that line. A thought with no spoken line
-- is queued as a normal line so it is not left waiting on speech that will
-- never play. Never a DebugText fallback (overhead-only, pointless here),
-- without the spoken-text detectors (a thought like "I should run" must not
-- make an NPC flee), and without its own speak_result.json entry (the app
-- only expects one result per request id).
function Bridge.QueueThoughtForCombatLog(speakerRequest, thoughts, speechOptions, requestId, queueOptions)
  local text = tostring(thoughts or ""):gsub("[\r\n]+", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if text == "" then
    return false, "no_thoughts"
  end
  if BG3AI.Speech == nil or BG3AI.Speech.Enqueue == nil or BG3AI.Speech.ResolveSpeaker == nil then
    return false, "speech_service_not_loaded"
  end

  speechOptions = speechOptions or {}
  queueOptions = queueOptions or {}
  local speaker = BG3AI.Speech.ResolveSpeaker(speechOptions.speaker_guid or speechOptions.speaker_mode or speakerRequest or "host")
  if speaker == nil or speaker == "" then
    return false, "speaker_resolution_failed"
  end
  if not claimThought(speaker, text) then
    return false, "already_handled"
  end
  local which = "party"
  if not isPartyMember(speaker) then
    which = queueOptions.alone == true and "npc_alone" or "npc_speech"
  end
  if not Bridge.ThoughtSettingEnabled(which) then
    return false, "disabled:" .. which
  end

  local line = tostring(getConfig().ThoughtCombatLogPrefix or "(thinking) ") .. text
  BG3AI.Speech.Enqueue(speaker, line, {
    speaker_guid = speaker,
    is_thought = true,
    low_priority = queueOptions.low_priority ~= false,
    no_debug_fallback = true,
    skip_detection_hooks = true
  }, function(ok, result)
    result = result or {}
    _P("[BG3AI][ThoughtResult] speaker=" .. tostring(speaker)
      .. " request=" .. tostring(requestId or "")
      .. " success=" .. tostring(ok)
      .. " method=" .. tostring(result.method or "")
      .. " key=" .. tostring(result.dialog_key or "")
      .. " reason=" .. tostring(result.error or ""))
  end)
  return true, nil
end

if BG3AI.Channels ~= nil and BG3AI.Channels.Settings ~= nil then
  BG3AI.Channels.Settings:SetHandler(function(data)
    if type(data) ~= "table" then
      return
    end
    for _, setting in pairs(Bridge.ThoughtSettings) do
      if data[setting.id] ~= nil then
        Bridge.ClientSettings[setting.id] = data[setting.id] == true
      end
    end
  end)
end

Ext.RegisterConsoleCommand("bg3ai_thoughts_status", function()
  for _, which in ipairs({"party", "npc_speech", "npc_alone"}) do
    local enabled, source = Bridge.ThoughtSettingEnabled(which)
    _P("[BG3AI][Thoughts] " .. which .. "=" .. tostring(enabled) .. " source=" .. tostring(source))
  end
  _P("[BG3AI][Thoughts] prefix=" .. tostring(getConfig().ThoughtCombatLogPrefix or ""))
  if BG3AI.ThoughtLog ~= nil and BG3AI.ThoughtLog.Status ~= nil then
    _P("[BG3AI][Thoughts] " .. BG3AI.ThoughtLog.Status())
  end
end)

-- Peace detection (CombatWithdrawalService.lua) reads the speaker's thought
-- along with the spoken line, so an NPC who thinks "I'll take the peace
-- offer" leaves the fight. A thought with no spoken line is judged at once;
-- otherwise it waits for the line to actually be spoken.
local function notePeaceLine(speakerRequest, speechOptions, speech, thoughts)
  if BG3AI.CombatWithdrawal == nil or BG3AI.CombatWithdrawal.NoteLine == nil then
    return
  end
  local ok, err = pcall(function()
    local speaker = speechOptions.speaker_guid
    if tostring(speaker or "") == "" and BG3AI.Speech ~= nil and BG3AI.Speech.ResolveSpeaker ~= nil then
      speaker = BG3AI.Speech.ResolveSpeaker(speechOptions.speaker_mode or speakerRequest or "host")
    end
    BG3AI.CombatWithdrawal.NoteLine(speaker, speech, type(thoughts) == "string" and thoughts or "")
  end)
  if not ok then
    _P("[BG3AI][Peace] reading the line failed: " .. tostring(err))
  end
end

function Bridge.HandleSpeakOverhead(path, raw, message)
  if BG3AI.Speech == nil or BG3AI.Speech.Speak == nil then
    local errorResult = {
      type = "speak_overhead_result",
      success = false,
      error = "speech_service_not_loaded",
      source_path = path,
      timestamp = nowText()
    }
    Bridge.WriteSpeakResult(errorResult)
    return false, errorResult
  end

  local payload = getPayload(message)
  local function visibleLine(value)
    return tostring(value or ""):gsub("[\r\n]+", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  end
  local speech = visibleLine(message.speech or payload.speech or message.text or payload.text)
  local thoughts = message.thoughts or payload.thoughts
  local requestId = message.request_id or message.id or payload.request_id or payload.id
  local speakerRequest, speakerRequestError = resolveSpeakerRequest(message)

  if string.find(tostring(payload.origin or message.origin or ""), "godot", 1, true) and BG3AI.RoleplayLog ~= nil then
    BG3AI.RoleplayLog(payload.speaker_display_name or message.speaker_display_name or speakerRequest or "Character", speech)
  end

  if speakerRequestError ~= nil then
    local result = {
      type = "speak_overhead_result",
      success = false,
      error = speakerRequestError,
      request_id = requestId,
      source_path = path,
      timestamp = nowText()
    }
    Bridge.WriteSpeakResult(result)
    return false, result
  end

  local speechOptions = {
    speaker_guid = message.speaker_guid or payload.speaker_guid,
    speaker_mode = message.speaker_mode or payload.speaker_mode,
    speaker_display_name = message.speaker_display_name or payload.speaker_display_name,
    dialog_key = message.dialog_key or payload.dialog_key
  }

  local function finishSpeakResult(ok, result)
    result = result or {}
    result.request_id = requestId
    result.source_path = path
    result.source = message.source or payload.source
    result.target = message.target or payload.target
    result.thoughts = message.thoughts or payload.thoughts
    result.processed_at = nowText()
    Bridge.WriteSpeakResult(result)
    return ok, result
  end

  notePeaceLine(speakerRequest, speechOptions, speech, thoughts)

  -- A blank spoken line is not a line. Queueing it used to fail inside the
  -- speech queue (empty_speech) and was the only thing in front of the
  -- thought, so a companion who thought but did not talk never reached the
  -- combat log. Show the thought on its own instead.
  if speech == "" then
    local thoughtQueued, thoughtReason = Bridge.QueueThoughtForCombatLog(
      speakerRequest, thoughts, speechOptions, requestId, {low_priority = false, alone = true})
    return finishSpeakResult(true, {
      type = "speak_overhead_result",
      success = true,
      method = thoughtQueued and "thought_only" or "no_speech",
      thought_queued = thoughtQueued == true,
      thought_skipped = thoughtQueued ~= true and tostring(thoughtReason or "") or nil,
      speaker = speakerRequest,
      text = "",
      timestamp = nowText()
    })
  end

  if BG3AI.Speech.Enqueue ~= nil and getConfig().SpeechQueueEnabled ~= false then
    local queuedOk, queuedResult = BG3AI.Speech.Enqueue(speakerRequest, speech, speechOptions, function(ok, result)
      finishSpeakResult(ok, result)
    end)
    queuedResult = queuedResult or {}
    queuedResult.request_id = requestId
    queuedResult.source_path = path
    queuedResult.source = message.source or payload.source
    queuedResult.target = message.target or payload.target
    queuedResult.thoughts = thoughts
    queuedResult.processed_at = nowText()
    -- Queued after the spoken line, so the reply itself is never delayed.
    Bridge.QueueThoughtForCombatLog(speakerRequest, thoughts, speechOptions, requestId)
    return queuedOk, queuedResult
  end

  local ok, result = BG3AI.Speech.Speak(speakerRequest, speech, speechOptions)
  local finishedOk, finishedResult = finishSpeakResult(ok, result)
  Bridge.QueueThoughtForCombatLog(speakerRequest, thoughts, speechOptions, requestId)
  return finishedOk, finishedResult
end

function Bridge.HandleSettingsSync(path, raw, message)
  local payload = getPayload(message)
  local config = getConfig()
  local radius = tonumber(payload.event_radius)
  local heartbeatSeconds = tonumber(payload.lua_heartbeat_interval_seconds)
  local timelinePublishSeconds = tonumber(payload.timeline_publish_interval_seconds)
  local spellPollMode = tostring(payload.spell_poll_mode or "")
  local spellPollHeartbeatInterval = tonumber(payload.spell_poll_heartbeat_interval)
  local inventoryPollHeartbeatInterval = tonumber(payload.inventory_poll_heartbeat_interval)
  local worldObjectPollHeartbeatInterval = tonumber(payload.world_object_poll_heartbeat_interval)
  local classInfoPollHeartbeatInterval = tonumber(payload.class_info_poll_heartbeat_interval)

  if radius ~= nil then
    config.NearbyRadius = math.max(1.0, radius)
  end
  if heartbeatSeconds ~= nil then
    config.HeartbeatIntervalMs = math.max(500, math.floor(heartbeatSeconds * 1000))
  end
  if timelinePublishSeconds ~= nil then
    config.TimelinePublishIntervalSeconds = math.max(5, timelinePublishSeconds)
  end
  if spellPollMode == "every_heartbeat"
      or spellPollMode == "every_n_heartbeats"
      or spellPollMode == "dialogue_and_events"
      or spellPollMode == "disabled" then
    config.SpellPollMode = spellPollMode
  end
  if spellPollHeartbeatInterval ~= nil then
    config.SpellPollHeartbeatInterval = math.max(1, math.floor(spellPollHeartbeatInterval))
  end
  if inventoryPollHeartbeatInterval ~= nil then
    config.InventoryPollHeartbeatInterval = math.max(1, math.floor(inventoryPollHeartbeatInterval))
  end
  if worldObjectPollHeartbeatInterval ~= nil then
    config.WorldObjectPollHeartbeatInterval = math.max(1, math.floor(worldObjectPollHeartbeatInterval))
  end
  if classInfoPollHeartbeatInterval ~= nil then
    config.ClassInfoPollHeartbeatInterval = math.max(1, math.floor(classInfoPollHeartbeatInterval))
  end
  if payload.spell_poll_on_dialogue ~= nil then
    config.SpellPollOnDialogue = payload.spell_poll_on_dialogue == true
  end
  if payload.spell_poll_on_events ~= nil then
    config.SpellPollOnEvents = payload.spell_poll_on_events == true
  end
  if type(payload.enabled_events) == "table" then
    config.EnabledEvents = payload.enabled_events
  end
  local statusPrefixBlocklist = payload.status_prefix_blocklist or payload.banned_status_prefixes
  if statusPrefixBlocklist ~= nil then
    config.BannedStatusPrefixes = normalizePrefixes(statusPrefixBlocklist)
  end
  if payload.cannot_react_status_prefixes ~= nil then
    config.CannotReactStatusPrefixes = normalizePrefixes(payload.cannot_react_status_prefixes)
  end
  if payload.cannot_perceive_status_prefixes ~= nil then
    config.CannotPerceiveStatusPrefixes = normalizePrefixes(payload.cannot_perceive_status_prefixes)
  end
  local selectedTavDisplayName = payload.selected_tav_display_name or payload.tav_display_name
  if selectedTavDisplayName ~= nil then
    config.SelectedTavDisplayName = tostring(selectedTavDisplayName)
  end
  local tavProfileId = payload.tav_profile_id
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.OnTavSelected ~= nil then
    BG3AI.GameContext.OnTavSelected(tavProfileId, config.SelectedTavDisplayName)
  end

  local result = {
    type = "settings_sync_result",
    success = true,
    source_path = path,
    nearby_radius = config.NearbyRadius,
    heartbeat_interval_ms = config.HeartbeatIntervalMs,
    timeline_publish_interval_seconds = config.TimelinePublishIntervalSeconds,
    spell_poll_mode = config.SpellPollMode,
    spell_poll_heartbeat_interval = config.SpellPollHeartbeatInterval,
    spell_poll_on_dialogue = config.SpellPollOnDialogue,
    spell_poll_on_events = config.SpellPollOnEvents,
    inventory_poll_heartbeat_interval = config.InventoryPollHeartbeatInterval,
    world_object_poll_heartbeat_interval = config.WorldObjectPollHeartbeatInterval,
    class_info_poll_heartbeat_interval = config.ClassInfoPollHeartbeatInterval,
    enabled_events = config.EnabledEvents,
    status_prefix_blocklist = config.BannedStatusPrefixes,
    cannot_react_status_prefixes = config.CannotReactStatusPrefixes,
    cannot_perceive_status_prefixes = config.CannotPerceiveStatusPrefixes,
    selected_tav_display_name = config.SelectedTavDisplayName,
    tav_profile_id = tostring(tavProfileId or ""),
    timestamp = nowText()
  }
  Bridge.WriteStatus(result)
  return true, result
end

function Bridge.HandleActionCommand(path, raw, message)
  if BG3AI.Actions == nil or BG3AI.Actions.Execute == nil then
    local result = {
      type = "action_result",
      success = false,
      error = "action_service_not_loaded",
      source_path = path,
      timestamp = nowText()
    }
    Bridge.WriteActionResult(result)
    return false, result
  end

  local ok, result = BG3AI.Actions.Execute(message)
  result = result or {}
  result.source_path = path
  result.processed_at = nowText()
  Bridge.WriteActionResult(result)
  return ok == true, result
end

function Bridge.HandleMessage(path, raw, message)
  local messageType = getMessageType(message)
  log("handling " .. tostring(messageType) .. " from " .. tostring(path))

  if messageType == "debug_ping" then
    return Bridge.HandleDebugPing(path, raw, message)
  end

  if messageType == "speak_overhead" then
    return Bridge.HandleSpeakOverhead(path, raw, message)
  end

  if messageType == "settings_sync" then
    return Bridge.HandleSettingsSync(path, raw, message)
  end

  if messageType == "action_command" or messageType == "tool_call" or messageType == "roleplay_action" then
    return Bridge.HandleActionCommand(path, raw, message)
  end

  local result = {
    type = "bridge_message_result",
    success = false,
    error = "unsupported_message_type",
    message_type = messageType,
    source_path = path,
    timestamp = nowText()
  }
  Bridge.WriteStatus(result)
  return false, result
end

function Bridge.ProcessPath(path)
  local raw, loadError = Bridge.LoadText(path)
  if raw == nil then
    return false, {
      type = "bridge_process_result",
      success = false,
      skipped = true,
      reason = loadError,
      source_path = path,
      timestamp = nowText()
    }
  end

  local message, parseError = Bridge.ParseJson(raw)
  if message == nil then
    local result = {
      type = "bridge_process_result",
      success = false,
      error = parseError,
      source_path = path,
      timestamp = nowText()
    }
    Bridge.WriteStatus(result)
    return false, result
  end

  Bridge.LastProcessedKeys = Bridge.LastProcessedKeys or {}
  local requestKey = getRequestKey(path, raw, message)
  if Bridge.LastProcessedKeys[path] == requestKey then
    Bridge.LastReplayedKeys = Bridge.LastReplayedKeys or {}
    if Bridge.LastReplayedKeys[path] ~= requestKey and Bridge.ReplayTransactionalResult(path, requestKey) then
      Bridge.LastReplayedKeys[path] = requestKey
    end
    return false, {
      type = "bridge_process_result",
      success = false,
      skipped = true,
      reason = "duplicate_or_already_processed",
      request_key = requestKey,
      source_path = path,
      timestamp = nowText()
    }
  end

  -- Cross-mailbox check: same request content/id seen via command.json AND
  -- speak.json (or a second read of either after the app rewrote it with the
  -- same content). See getCrossMailboxRequestKey's comment above for why this
  -- exists in addition to the per-path check just above.
  local crossMailboxKey = getCrossMailboxRequestKey(message)
  if crossMailboxKey ~= nil then
    Bridge.LastProcessedCrossMailboxKeys = Bridge.LastProcessedCrossMailboxKeys or {}
    local now = monotonicMs()
    pruneCrossMailboxKeys(now)
    if Bridge.LastProcessedCrossMailboxKeys[crossMailboxKey] ~= nil then
      Bridge.LastProcessedKeys[path] = requestKey
      log("skipped cross-mailbox duplicate path=" .. tostring(path) .. " key=" .. tostring(crossMailboxKey))
      return false, {
        type = "bridge_process_result",
        success = false,
        skipped = true,
        reason = "duplicate_across_bridge_mailboxes",
        request_key = requestKey,
        source_path = path,
        timestamp = nowText()
      }
    end
    Bridge.LastProcessedCrossMailboxKeys[crossMailboxKey] = now
  end

  Bridge.ProcessingKeys = Bridge.ProcessingKeys or {}
  if Bridge.ProcessingKeys[path] == requestKey then
    return false, {
      type = "bridge_process_result",
      success = false,
      skipped = true,
      reason = "already_processing",
      request_key = requestKey,
      source_path = path,
      timestamp = nowText()
    }
  end

  Bridge.ProcessingKeys[path] = requestKey
  local ok, handledOk, handledResult = pcall(function()
    return Bridge.HandleMessage(path, raw, message)
  end)
  Bridge.ProcessingKeys[path] = nil
  if not ok then
    local result = {
      type = "bridge_process_result",
      success = false,
      error = "handler_failed:" .. tostring(handledOk),
      request_key = requestKey,
      source_path = path,
      timestamp = nowText()
    }
    Bridge.WriteStatus(result)
    return false, result
  end

  Bridge.LastProcessedKeys[path] = requestKey
  Bridge.LastReplayedKeys = Bridge.LastReplayedKeys or {}
  Bridge.LastReplayedKeys[path] = nil
  return handledOk, handledResult
end

function Bridge.PrimePath(path)
  local raw = Bridge.LoadText(path)
  if raw == nil then
    return false
  end
  local message = Bridge.ParseJson(raw)
  Bridge.LastProcessedKeys = Bridge.LastProcessedKeys or {}
  if message ~= nil then
    Bridge.LastProcessedKeys[path] = getRequestKey(path, raw, message)
  else
    Bridge.LastProcessedKeys[path] = path .. "|raw|" .. tostring(raw)
  end
  return true
end

function Bridge.PrimeFixedMailboxes()
  local commandPath = Bridge.InPath(Bridge.GetFileName("Command", "command.json"))
  local speakPath = Bridge.InPath(Bridge.GetFileName("Speak", "speak.json"))
  local ignored = 0
  if Bridge.PrimePath(commandPath) then
    ignored = ignored + 1
  end
  if Bridge.PrimePath(speakPath) then
    ignored = ignored + 1
  end
  return ignored
end

function Bridge.PollOnce()
  local commandPath = Bridge.InPath(Bridge.GetFileName("Command", "command.json"))
  local speakPath = Bridge.InPath(Bridge.GetFileName("Speak", "speak.json"))
  local results = {}
  local processed = 0

  local commandOk, commandResult = Bridge.ProcessPath(commandPath)
  table.insert(results, commandResult)
  if commandOk then
    processed = processed + 1
  end

  local speakOk, speakResult = Bridge.ProcessPath(speakPath)
  table.insert(results, speakResult)
  if speakOk then
    processed = processed + 1
  end

  local status = {
    type = "bridge_poll_result",
    success = true,
    processed = processed,
    results = results,
    timestamp = nowText()
  }
  if processed > 0 then
    Bridge.WriteStatus(status)
  end
  return status
end

function Bridge.SeedSpeak(text, speakerMode, dialogKey)
  text = tostring(text or "")
  if text == "" then
    text = "BG3AI bridge seeded speech"
  end

  local message = {
    timestamp = nowText(),
    type = "speak_overhead",
    request_id = "console-" .. nowText(),
    source = {
      name = "ScriptExtenderConsole",
      kind = "debug"
    },
    target = {
      name = "",
      kind = "none"
    },
    position = {
      x = 0.0,
      y = 0.0,
      z = 0.0
    },
    radius = 0.0,
    payload = {
      speaker_mode = speakerMode or "host",
      dialog_key = dialogKey,
      thoughts = "Console-seeded bridge speech test.",
      speech = text
    }
  }

  local path = Bridge.InPath(Bridge.GetFileName("Speak", "speak.json"))
  Bridge.SaveJson(path, message)
  return message
end

function Bridge.StartPolling(intervalMs)
  intervalMs = tonumber(intervalMs) or getConfig().BridgePollIntervalMs or 100
  if intervalMs < 50 then
    intervalMs = 50
  end

  if Bridge.Polling then
    return false, {
      type = "bridge_polling_status",
      success = false,
      error = "already_polling",
      interval_ms = Bridge.PollIntervalMs,
      timestamp = nowText()
    }
  end

  Bridge.Polling = true
  Bridge.PollIntervalMs = intervalMs
  local ignoredExisting = Bridge.PrimeFixedMailboxes()
  if BG3AI.Speech ~= nil and BG3AI.Speech.ClearQueue ~= nil then
    BG3AI.Speech.ClearQueue("bridge_polling_started")
  end

  local function tick()
    if not Bridge.Polling then
      return
    end

    local ok, err = pcall(function()
      Bridge.PollOnce()
    end)
    Ext.Timer.WaitForRealtime(Bridge.PollIntervalMs, tick)
    if not ok then
      log("poll handler failed but polling will continue: " .. tostring(err))
      Bridge.WriteStatus({
        type = "bridge_poll_error",
        success = false,
        error = tostring(err),
        polling = true,
        timestamp = nowText()
      })
    end
  end

  Ext.Timer.WaitForRealtime(1, tick)

  return true, {
    type = "bridge_polling_status",
    success = true,
    polling = true,
    interval_ms = Bridge.PollIntervalMs,
    ignored_existing_mailboxes = ignoredExisting,
    timestamp = nowText()
  }
end

function Bridge.StopPolling()
  Bridge.Polling = false
  return true, {
    type = "bridge_polling_status",
    success = true,
    polling = false,
    timestamp = nowText()
  }
end

function Bridge.StartDefaultPolling()
  if getConfig().BridgeAutoStart == false then
    log("automatic bridge polling disabled by config")
    return false, {
      type = "bridge_polling_status",
      success = false,
      error = "bridge_autostart_disabled",
      polling = Bridge.Polling == true,
      timestamp = nowText()
    }
  end

  if Bridge.Polling then
    return false, {
      type = "bridge_polling_status",
      success = false,
      error = "already_polling",
      polling = true,
      interval_ms = Bridge.PollIntervalMs,
      timestamp = nowText()
    }
  end

  local ok, result = Bridge.StartPolling(getConfig().BridgePollIntervalMs)
  log("automatic bridge polling start success=" .. tostring(ok) .. " interval_ms=" .. tostring((result or {}).interval_ms))
  Bridge.WriteStatus(result)
  return ok, result
end

Ext.Events.SessionLoaded:Subscribe(function()
  Bridge.StartDefaultPolling()
end)

Ext.RegisterConsoleCommand("bg3ai_bridge_paths", function()
  local config = getConfig()
  _P("[BG3AI][Bridge] root=" .. tostring(config.BridgeRoot or "BG3AIApp"))
  _P("[BG3AI][Bridge] in=" .. tostring(config.BridgeIn or "BG3AIApp/In"))
  _P("[BG3AI][Bridge] out=" .. tostring(config.BridgeOut or "BG3AIApp/Out"))
  _P("[BG3AI][Bridge] command=" .. Bridge.InPath(Bridge.GetFileName("Command", "command.json")))
  _P("[BG3AI][Bridge] speak=" .. Bridge.InPath(Bridge.GetFileName("Speak", "speak.json")))
  _P("[BG3AI][Bridge] status=" .. Bridge.OutPath(Bridge.GetFileName("Status", "status.json")))
  _P("[BG3AI][Bridge] speak_result=" .. Bridge.OutPath(Bridge.GetFileName("SpeakResult", "speak_result.json")))
end)

Ext.RegisterConsoleCommand("bg3ai_bridge_write", function()
  Bridge.WriteStatus({
    type = "se_smoke_test",
    success = true,
    message = "BG3AI Script Extender bridge write smoke test",
    timestamp = nowText()
  })
end)

Ext.RegisterConsoleCommand("bg3ai_bridge_poll", function()
  local result = Bridge.PollOnce()
  _P("[BG3AI][Bridge] poll result=" .. stringify(result))
end)

Ext.RegisterConsoleCommand("bg3ai_bridge_seed_speak", function(cmd, ...)
  local text = joinArgs(...)
  local message = Bridge.SeedSpeak(text, "host", nil)
  _P("[BG3AI][Bridge] seeded speak message=" .. stringify(message))
end)

Ext.RegisterConsoleCommand("bg3ai_bridge_seed_speak_as", function(cmd, speakerMode, ...)
  local text = joinArgs(...)
  local message = Bridge.SeedSpeak(text, speakerMode or "host", nil)
  _P("[BG3AI][Bridge] seeded speak message=" .. stringify(message))
end)

Ext.RegisterConsoleCommand("bg3ai_bridge_start", function(cmd, intervalMs)
  local ok, result = Bridge.StartPolling(intervalMs)
  _P("[BG3AI][Bridge] start success=" .. tostring(ok) .. " result=" .. stringify(result))
end)

Ext.RegisterConsoleCommand("bg3ai_bridge_stop", function()
  local ok, result = Bridge.StopPolling()
  _P("[BG3AI][Bridge] stop success=" .. tostring(ok) .. " result=" .. stringify(result))
end)

Ext.RegisterConsoleCommand("bg3ai_bridge_status", function()
  local result = {
    type = "bridge_polling_status",
    success = true,
    polling = Bridge.Polling == true,
    interval_ms = Bridge.PollIntervalMs or getConfig().BridgePollIntervalMs or 100,
    timestamp = nowText()
  }
  _P("[BG3AI][Bridge] status=" .. stringify(result))
  Bridge.WriteStatus(result)
end)

log("registered bridge service commands")
