BG3AI = BG3AI or {}
BG3AI.ManualSpeech = BG3AI.ManualSpeech or {}

local ManualSpeech = BG3AI.ManualSpeech
ManualSpeech.RecentSubmissions = ManualSpeech.RecentSubmissions or {}
-- Rolling history of recently-written manual-speech messages. WriteBridgeMessage
-- used to Ext.IO.SaveFile a single message object over manual_speech.json every
-- time, so if the player typed twice (or hit Resend) before the external app's
-- next poll of that file, the earlier message was silently overwritten and lost
-- -- it never reached the app at all. Keeping a capped history and writing the
-- whole thing alongside the latest message means nothing already-written is
-- ever discarded before something has a chance to read it.
ManualSpeech.Outbox = ManualSpeech.Outbox or {}

local function log(message)
  BG3AI.DebugLog("ManualSpeech", message)
end

local function getConfig()
  return BG3AI and BG3AI.Config or {}
end

local function nowText()
  return tostring(Ext.Timer.MonotonicTime())
end

local function monotonicMs()
  return tonumber(Ext.Timer.MonotonicTime()) or 0
end

local function duplicateWindowMs()
  local windowMs = tonumber(getConfig().ManualSpeechDuplicateWindowMs) or 1500
  if windowMs < 0 then
    windowMs = 0
  end
  return windowMs
end

local function pruneRecentSubmissions(now, windowMs)
  local pruneAfter = math.max(windowMs * 4, 10000)
  for key, seenAt in pairs(ManualSpeech.RecentSubmissions or {}) do
    if now - (tonumber(seenAt) or 0) > pruneAfter then
      ManualSpeech.RecentSubmissions[key] = nil
    end
  end
end

function ManualSpeech.ShouldSuppressDuplicate(requestId, speaker, thoughts, speech)
  local windowMs = duplicateWindowMs()
  if windowMs <= 0 then
    return false, "", 0
  end
  local now = monotonicMs()
  ManualSpeech.RecentSubmissions = ManualSpeech.RecentSubmissions or {}
  pruneRecentSubmissions(now, windowMs)

  local requestKey = ""
  if requestId ~= nil and requestId ~= "" then
    requestKey = "request:" .. tostring(requestId)
    local requestSeenAt = tonumber(ManualSpeech.RecentSubmissions[requestKey])
    if requestSeenAt ~= nil and now - requestSeenAt < math.max(windowMs, 10000) then
      return true, "request_id", now - requestSeenAt
    end
  end

  local contentKey = "content:" .. tostring(speaker or "") .. "|" .. tostring(thoughts or "") .. "|" .. tostring(speech or "")
  local contentSeenAt = tonumber(ManualSpeech.RecentSubmissions[contentKey])
  if contentSeenAt ~= nil and now - contentSeenAt < windowMs then
    return true, "content", now - contentSeenAt
  end

  if requestKey ~= "" then
    ManualSpeech.RecentSubmissions[requestKey] = now
  end
  ManualSpeech.RecentSubmissions[contentKey] = now
  return false, "", 0
end

-- Shallow top-level copy so we can add manual_speech_log to the JSON we write
-- without mutating (and thus polluting, entry by entry, with a growing nested
-- array) the message object that also lives inside ManualSpeech.Outbox.
local function stableShallowCopy(value)
  local copy = {}
  if type(value) == "table" then
    for key, child in pairs(value) do
      copy[key] = child
    end
  end
  return copy
end

local function stringify(payload)
  if BG3AI.Names ~= nil then
    pcall(BG3AI.Names.CleanNameFields, payload)
  end
  local ok, result = pcall(function()
    return Ext.Json.Stringify(payload, {
      Beautify = true,
      StringifyInternalTypes = true
    })
  end)

  if ok and result ~= nil then
    return result
  end

  return '{"type":"manual_speech","payload":{"json_stringify_failed":true}}'
end

local function safeCall(label, fn)
  local ok, result1, result2, result3 = pcall(fn)
  if ok then
    return true, result1, result2, result3
  end

  log(label .. " failed: " .. tostring(result1))
  return false, nil, nil, nil
end

local function resolveSpeaker(speakerMode, user, context)
  if BG3AI.Speech ~= nil and BG3AI.Speech.ResolveSpeaker ~= nil then
    return BG3AI.Speech.ResolveSpeaker(speakerMode or "current", user, context)
  end

  local ok, current = safeCall("GetHostCharacter selected/current", function()
    return Osi.GetHostCharacter()
  end)

  if ok and current ~= nil and current ~= "" then
    return current, nil, {
      method = "GetHostCharacter",
      confirmed_selection_follows_host = true
    }
  end

  local hostOk, host = safeCall("GetHostCharacter fallback", function()
    return Osi.GetHostCharacter()
  end)

  if hostOk and host ~= nil and host ~= "" then
    return host, nil, {
      method = "GetHostCharacter"
    }
  end

  return nil, "current_character_not_found", {
    method = "none"
  }
end

local function getDisplayName(speaker)
  local ok, displayNameHandle = safeCall("GetDisplayName", function()
    return Osi.GetDisplayName(speaker)
  end)

  if not ok or displayNameHandle == nil or displayNameHandle == "" then
    return "", ""
  end

  local _, displayName = safeCall("ResolveTranslatedString", function()
    return Osi.ResolveTranslatedString(displayNameHandle)
  end)

  return BG3AI.Names.Clean(displayName), displayNameHandle
end

local function getPosition(speaker)
  local ok, x, y, z = safeCall("GetPosition", function()
    return Osi.GetPosition(speaker)
  end)

  if ok then
    return {
      x = x or 0.0,
      y = y or 0.0,
      z = z or 0.0
    }
  end

  return {
    x = 0.0,
    y = 0.0,
    z = 0.0
  }
end

local function bridgeOutPath(fileName)
  if BG3AI.Bridge ~= nil and BG3AI.Bridge.OutPath ~= nil then
    return BG3AI.Bridge.OutPath(fileName)
  end

  return (getConfig().BridgeOut or "BG3AIApp/Out") .. "/" .. tostring(fileName)
end

function ManualSpeech.WriteBridgeMessage(message)
  local fileName = "manual_speech.json"
  if BG3AI.Bridge ~= nil and BG3AI.Bridge.GetFileName ~= nil then
    fileName = BG3AI.Bridge.GetFileName("ManualSpeech", fileName)
  else
    local files = getConfig().BridgeFiles or {}
    fileName = files.ManualSpeech or fileName
  end

  -- A typed thought comes back in the app's dialogue_ui.json; it is the
  -- player's own, so ThoughtLogService must not show it in the combat log.
  if BG3AI.ThoughtLog ~= nil and BG3AI.ThoughtLog.NoteTypedThought ~= nil and type(message) == "table" then
    local typedPayload = type(message.payload) == "table" and message.payload or message
    pcall(BG3AI.ThoughtLog.NoteTypedThought, typedPayload.thoughts or message.thoughts)
  end

  ManualSpeech.Outbox = ManualSpeech.Outbox or {}
  table.insert(ManualSpeech.Outbox, message)
  local maxHistory = math.max(1, math.floor(tonumber(getConfig().ManualSpeechHistoryLength) or 24))
  while #ManualSpeech.Outbox > maxHistory do
    table.remove(ManualSpeech.Outbox, 1)
  end

  local path = bridgeOutPath(fileName)
  -- `message` fields stay at the JSON root for backward compatibility with
  -- any reader that only ever looked at the latest object; `manual_speech_log`
  -- additionally carries everything recent so nothing gets lost to a missed poll.
  local payload = stableShallowCopy(message)
  payload.manual_speech_log = ManualSpeech.Outbox
  local ok = Ext.IO.SaveFile(path, stringify(payload))
  log("wrote " .. tostring(path) .. " success=" .. tostring(ok) .. " history=" .. tostring(#ManualSpeech.Outbox))
  return ok, path
end

function ManualSpeech.ResolveSpeakerForClient(data, user)
  data = data or {}

  local speakerMode = data.speaker_mode or "selected"
  local requestId = tostring(data.request_id or ("speaker-" .. nowText()))
  local speaker, speakerError, resolution = resolveSpeaker(speakerMode, user, data)

  if speaker == nil or speaker == "" then
    log("selected speaker lookup failed: " .. tostring(speakerError or "speaker_resolution_failed"))
    return {
      type = "resolve_manual_speaker_result",
      success = false,
      error = speakerError or "speaker_resolution_failed",
      request_id = requestId,
      speaker_resolution = resolution,
      timestamp = nowText()
    }
  end

  local displayName, displayNameHandle = getDisplayName(speaker)
  log("selected speaker lookup resolved speaker=" .. tostring(speaker) .. " name=" .. tostring(displayName))

  return {
    type = "resolve_manual_speaker_result",
    success = true,
    request_id = requestId,
    speaker_mode = speakerMode,
    speaker_guid = speaker,
    speaker_display_name = displayName,
    display_name_handle = displayNameHandle,
    speaker_resolution = resolution,
    timestamp = nowText()
  }
end

-- Whispers -----------------------------------------------------------------
-- A whispered line is heard only within Config.WhisperRangeMeters (3 m) of
-- the whisperer and always starts with Config.WhisperPrefix ("*Whisper* ").
-- The app's hearing range for an event is its own AI Response Radius times
-- payload.speech_distance_multiplier; Config.NearbyRadius is that radius
-- (settings_sync copies it from the app), so the multiplier is range/radius.

function ManualSpeech.WhisperRange()
  return math.max(0.5, tonumber(getConfig().WhisperRangeMeters) or 3.0)
end

function ManualSpeech.WhisperMultiplier()
  local radius = tonumber(getConfig().NearbyRadius) or 12.0
  if radius <= 0 then
    radius = 12.0
  end
  return math.min(10.0, math.max(0.01, ManualSpeech.WhisperRange() / radius))
end

function ManualSpeech.WhisperText(text)
  local body = tostring(text or ""):gsub("[\r\n]+", " "):gsub("%s+", " ")
  body = body:gsub("^%s+", ""):gsub("%s+$", "")
  -- Typed "*Whisper*" (any spacing or case) is not doubled.
  body = body:gsub("^%*%s*[Ww][Hh][Ii][Ss][Pp][Ee][Rr]%s*%*%s*", "")
  if body == "" then
    return ""
  end
  return tostring(getConfig().WhisperPrefix or "*Whisper* ") .. body
end

-- Extra payload fields that make an event a whisper.
function ManualSpeech.WhisperPayload()
  return {
    whisper = true,
    speech_distance_multiplier = ManualSpeech.WhisperMultiplier(),
    hearing_radius = ManualSpeech.WhisperRange()
  }
end

function ManualSpeech.HandleSubmission(data, user)
  data = data or {}

  local thoughts = tostring(data.thoughts or "")
  local speech = tostring(data.speech or "")
  local hotkey = tostring(data.hotkey or "")
  local requestId = tostring(data.request_id or ("manual-" .. nowText()))
  local whisper = data.whisper == true
  if whisper then
    speech = ManualSpeech.WhisperText(speech)
    if speech == "" then
      return {
        success = false,
        error = "empty_whisper",
        request_id = requestId,
        timestamp = nowText()
      }
    end
  end

  if thoughts == "" and speech == "" then
    return {
      success = false,
      error = "empty_thoughts_and_speech",
      request_id = requestId,
      timestamp = nowText()
    }
  end

  local speakerMode = data.speaker_mode or "current"
  local speaker, speakerError, resolution = resolveSpeaker(speakerMode, user, data)
  if speaker == nil or speaker == "" then
    log("manual speech speaker resolution failed: " .. tostring(speakerError or "speaker_resolution_failed"))
    return {
      success = false,
      error = speakerError or "speaker_resolution_failed",
      request_id = requestId,
      speaker_resolution = resolution,
      timestamp = nowText()
    }
  end

  local displayName, displayNameHandle = getDisplayName(speaker)
  local duplicate, duplicateReason, duplicateElapsedMs = ManualSpeech.ShouldSuppressDuplicate(requestId, speaker, thoughts, speech)
  if duplicate then
    log("duplicate manual speech suppressed reason=" .. tostring(duplicateReason)
      .. " speaker=" .. tostring(speaker)
      .. " elapsed_ms=" .. tostring(duplicateElapsedMs))
    return {
      success = true,
      duplicate_suppressed = true,
      duplicate_reason = duplicateReason,
      duplicate_elapsed_ms = duplicateElapsedMs,
      bridge_written = false,
      overhead_spoken = false,
      request_id = requestId,
      speaker_guid = speaker,
      speaker_display_name = displayName,
      speaker_resolution = resolution,
      timestamp = nowText()
    }
  end

  local message = {
    timestamp = nowText(),
    type = "manual_speech",
    source = {
      name = displayName,
      kind = "character",
      guid = speaker,
      display_name_handle = displayNameHandle,
      selected_by = hotkey
    },
    target = {
      name = "",
      kind = "none"
    },
    position = getPosition(speaker),
    radius = whisper and ManualSpeech.WhisperRange() or (tonumber(data.radius) or 25.0),
    payload = {
      request_id = requestId,
      speaker_mode = speakerMode,
      speaker_guid = speaker,
      speaker_display_name = displayName,
      speaker_resolution = resolution,
      thoughts = thoughts,
      speech = speech,
      hotkey = hotkey,
      origin = "f1_f4_ui"
    }
  }
  if whisper then
    for key, value in pairs(ManualSpeech.WhisperPayload()) do
      message.payload[key] = value
    end
  end
  if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.Capture ~= nil then
    message.source_snapshot = BG3AI.CharacterState.Capture(speaker, {reason = "manual"})
    message.location = message.source_snapshot and message.source_snapshot.location or {}
  end

  local speechOk = true
  local speechResult = nil

  if speech ~= "" and getConfig().ManualSpeechEchoOverhead ~= false then
    if BG3AI.Speech ~= nil and BG3AI.Speech.Speak ~= nil then
      speechOk, speechResult = BG3AI.Speech.Speak(speaker, speech, {
        speaker_guid = speaker,
        typed_by_player = true
      })
    else
      speechOk = false
      speechResult = {
        error = "speech_service_not_loaded"
      }
    end
    -- A scene line goes out as a real automated dialog, the same way the
    -- defeat scenes do, and the capture system records that on its own.
    local sceneMethod = type(speechResult) == "table" and speechResult.method or ""
    local sceneDialog = sceneMethod == "scene_bark" or sceneMethod == "QRY_StartDialogCustom_Fixed"
    if not sceneDialog then
    pcall(function()
      if BG3AI.DialogCapture ~= nil and BG3AI.DialogCapture.EmitDialogueLines ~= nil then
        local capture = BG3AI.DialogCapture
        local lineCount = (capture.LineCount or 0) + 1
        capture.LineCount = lineCount
        local node = "bg3ai-manual-speech:" .. tostring(lineCount)
        capture.EmitDialogueLines("bg3ai-manual", nil, nil, "", node, false, {
          {
            role = "speaker",
            speaker_name = tostring(displayName or speaker),
            speaker_guid = tostring(speaker),
            speaker_slot = "speech",
            node_uuid = node,
            source_node_uuid = "",
            constructor = "ManualSpeech",
            handles = {},
            text = speech,
            line_id = "",
            line_id_source = "bg3ai",
            capture_method = "manual_speech",
          }
        })
      end
    end)
    end
    -- Same unconditional evidence line as Bridge.WriteSpeakResult, so a
    -- player-typed line's delivery method (real dialog vs DebugText
    -- fallback) is visible in the console log too, not just AI-generated
    -- lines. Player speech goes through this synchronous path directly
    -- rather than the queue, so it's the more likely place to see a
    -- fallback if one is happening.
    local resultTable = type(speechResult) == "table" and speechResult or {}
    _P("[BG3AI][ManualSpeechResult] speaker=" .. tostring(speaker)
      .. " success=" .. tostring(speechOk)
      .. " method=" .. tostring(resultTable.method or "")
      .. " fallback=" .. tostring(resultTable.fallback == true)
      .. " reason=" .. tostring(resultTable.fallback_reason or resultTable.error or "")
      .. " text=" .. tostring(speech):gsub("[\r\n]+", " "))
  end

  local speechDuplicateSuppressed = type(speechResult) == "table" and speechResult.duplicate_suppressed == true
  local overheadSpoken = speech ~= "" and speechOk == true and not speechDuplicateSuppressed
  message.payload.overhead_requested = speech ~= ""
  message.payload.overhead_spoken = overheadSpoken
  message.payload.overhead_duplicate_suppressed = speechDuplicateSuppressed
  message.payload.overhead_result = speechResult
  if speechResult ~= nil and speechResult.error ~= nil then
    message.payload.overhead_error = tostring(speechResult.error)
  else
    message.payload.overhead_error = ""
  end

  if BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.AttachLatest ~= nil then
    BG3AI.NearbyCharacters.AttachLatest(message, speaker)
  end
  -- In a fight: tell the app which enemies this is for (CombatTalkService).
  if BG3AI.CombatTalk ~= nil and BG3AI.CombatTalk.OnTyped ~= nil then
    local talkOk, talkError = pcall(BG3AI.CombatTalk.OnTyped, message, speaker)
    if not talkOk then
      log("combat talk failed: " .. tostring(talkError))
    end
  end
  -- "Leave this place", said to enemies who have given up.
  if BG3AI.LeaveArea ~= nil and BG3AI.LeaveArea.OnTyped ~= nil then
    local leaveOk, leaveError = pcall(BG3AI.LeaveArea.OnTyped, message, speaker)
    if not leaveOk then
      log("leave area failed: " .. tostring(leaveError))
    end
  end
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.Attach ~= nil then
    BG3AI.GameContext.Attach(message, speaker)
  end
  local wrote, path = true, "event_disabled"
  if BG3AI.IsEventEnabled == nil or BG3AI.IsEventEnabled("manual_speech") then
    wrote, path = ManualSpeech.WriteBridgeMessage(message)
  else
    log("manual_speech bridge event disabled by settings")
  end
  local resultError = nil
  if wrote ~= true then
    resultError = "bridge_write_failed"
  elseif speech ~= "" and speechOk ~= true then
    resultError = message.payload.overhead_error ~= "" and message.payload.overhead_error or "overhead_speech_failed"
  end

  return {
    success = wrote == true and speechOk == true,
    error = resultError,
    bridge_written = wrote == true,
    bridge_path = path,
    overhead_spoken = overheadSpoken,
    overhead_duplicate_suppressed = speechDuplicateSuppressed,
    speech_result = speechResult,
    request_id = requestId,
    speaker_guid = speaker,
    speaker_display_name = displayName,
    speaker_resolution = resolution,
    timestamp = nowText()
  }
end

-- Sends `speech` to the app exactly like a Speak-box line typed as
-- `speaker` -- used for emotes (EmoteService.lua), which arrive as
-- "*Kneeling down*"-style actions or as the words of an emote voice line.
-- Unlike HandleSubmission, nothing is spoken in-game: the emote itself is
-- already visible (animation / voice bark), so echoing it would duplicate it.
function ManualSpeech.SubmitNarration(speaker, speech, extra)
  speaker = tostring(speaker or "")
  speech = tostring(speech or "")
  extra = type(extra) == "table" and extra or {}
  if speaker == "" or speech == "" then
    return false
  end
  if BG3AI.IsEventEnabled ~= nil and not BG3AI.IsEventEnabled("manual_speech") then
    log("emote narration skipped: manual_speech bridge event disabled by settings")
    return false
  end

  local displayName, displayNameHandle = getDisplayName(speaker)
  local requestId = tostring(extra.origin or "emote") .. "-" .. nowText() .. "-" .. tostring(math.random(100000, 999999))
  local message = {
    timestamp = nowText(),
    type = "manual_speech",
    source = {
      name = displayName,
      kind = "character",
      guid = speaker,
      display_name_handle = displayNameHandle,
      selected_by = "emote"
    },
    target = {
      name = "",
      kind = "none"
    },
    position = getPosition(speaker),
    radius = 25.0,
    payload = {
      request_id = requestId,
      speaker_mode = "explicit",
      speaker_guid = speaker,
      speaker_display_name = displayName,
      speaker_resolution = {method = "emote_caster"},
      thoughts = "",
      speech = speech,
      hotkey = "",
      origin = tostring(extra.origin or "emote"),
      emote_spell = extra.emote_spell,
      approximate = extra.approximate == true or nil,
      overhead_requested = false,
      overhead_spoken = false,
      overhead_duplicate_suppressed = false,
      overhead_error = ""
    }
  }
  if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.Capture ~= nil then
    message.source_snapshot = BG3AI.CharacterState.Capture(speaker, {reason = "manual"})
    message.location = message.source_snapshot and message.source_snapshot.location or {}
  end
  if BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.AttachLatest ~= nil then
    BG3AI.NearbyCharacters.AttachLatest(message, speaker)
  end
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.Attach ~= nil then
    BG3AI.GameContext.Attach(message, speaker)
  end
  local wrote = ManualSpeech.WriteBridgeMessage(message)
  local label = "Emote"
  if extra.origin == "sex_scene" then
    label = "Sex"
  end
  _P("[BG3AI][" .. label .. "] " .. tostring(displayName ~= "" and displayName or speaker) .. ": " .. speech:gsub("[\r\n]+", " ")
    .. (extra.approximate == true and " (approximate)" or ""))
  return wrote == true
end

if BG3AI.Channels ~= nil and BG3AI.Channels.ManualSpeech ~= nil then
  BG3AI.Channels.ManualSpeech:SetRequestHandler(function(data, user)
    local requestType = "manual_speech"
    if data ~= nil and data.type ~= nil then
      requestType = tostring(data.type)
    end

    log("manual speech request received type=" .. requestType .. " user=" .. tostring(user))
    if requestType == "resolve_manual_speaker" then
      return ManualSpeech.ResolveSpeakerForClient(data, user)
    end

    return ManualSpeech.HandleSubmission(data, user)
  end)
  log("registered manual speech net channel handler")
else
  log("manual speech net channel missing")
end
