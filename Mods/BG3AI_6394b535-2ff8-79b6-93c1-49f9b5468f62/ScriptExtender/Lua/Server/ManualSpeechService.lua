BG3AI = BG3AI or {}
BG3AI.ManualSpeech = BG3AI.ManualSpeech or {}

local ManualSpeech = BG3AI.ManualSpeech
ManualSpeech.RecentSubmissions = ManualSpeech.RecentSubmissions or {}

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

local function stringify(payload)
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

  return displayName or "", displayNameHandle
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

  local path = bridgeOutPath(fileName)
  local ok = Ext.IO.SaveFile(path, stringify(message))
  log("wrote " .. tostring(path) .. " success=" .. tostring(ok))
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

function ManualSpeech.HandleSubmission(data, user)
  data = data or {}

  local thoughts = tostring(data.thoughts or "")
  local speech = tostring(data.speech or "")
  local hotkey = tostring(data.hotkey or "")
  local requestId = tostring(data.request_id or ("manual-" .. nowText()))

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
    radius = tonumber(data.radius) or 25.0,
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
  if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.Capture ~= nil then
    message.source_snapshot = BG3AI.CharacterState.Capture(speaker, {reason = "manual"})
    message.location = message.source_snapshot and message.source_snapshot.location or {}
  end

  local speechOk = true
  local speechResult = nil

  if speech ~= "" and getConfig().ManualSpeechEchoOverhead ~= false then
    if BG3AI.Speech ~= nil and BG3AI.Speech.Speak ~= nil then
      speechOk, speechResult = BG3AI.Speech.Speak(speaker, speech, {
        speaker_guid = speaker
      })
    else
      speechOk = false
      speechResult = {
        error = "speech_service_not_loaded"
      }
    end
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
