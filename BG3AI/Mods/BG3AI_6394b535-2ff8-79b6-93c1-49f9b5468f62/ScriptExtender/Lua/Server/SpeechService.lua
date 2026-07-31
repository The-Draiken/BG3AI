BG3AI = BG3AI or {}
BG3AI.Speech = BG3AI.Speech or {}

local Speech = BG3AI.Speech
local unpackResults = table.unpack or unpack
Speech.RecentSpeech = Speech.RecentSpeech or {}

local function log(message)
  BG3AI.DebugLog("Speech", message)
end

local function getConfig()
  return BG3AI and BG3AI.Config or {}
end

local function getNullGuid()
  return getConfig().NullGuid or "NULL_00000000-0000-0000-0000-000000000000"
end

local function nowText()
  return tostring(Ext.Timer.MonotonicTime())
end

local function monotonicMs()
  return tonumber(Ext.Timer.MonotonicTime()) or 0
end

local function speechDuplicateWindowMs()
  local windowMs = tonumber(getConfig().SpeechDuplicateWindowMs) or 1500
  if windowMs < 0 then
    windowMs = 0
  end
  return windowMs
end

local function speechDuplicateKey(speaker, text)
  return tostring(speaker or "") .. "|" .. tostring(text or "")
end

local function pruneRecentSpeech(now, windowMs)
  local pruneAfter = math.max(windowMs * 4, 10000)
  for key, seenAt in pairs(Speech.RecentSpeech or {}) do
    if now - (tonumber(seenAt) or 0) > pruneAfter then
      Speech.RecentSpeech[key] = nil
    end
  end
end

function Speech.MarkVisibleSpeech(speaker, text)
  local windowMs = speechDuplicateWindowMs()
  if windowMs <= 0 then
    return
  end
  local now = monotonicMs()
  Speech.RecentSpeech = Speech.RecentSpeech or {}
  Speech.RecentSpeech[speechDuplicateKey(speaker, text)] = now
  pruneRecentSpeech(now, windowMs)
end

function Speech.ShouldSuppressDuplicate(speaker, text, options)
  options = options or {}
  if options.allow_duplicate == true then
    return false, 0
  end
  local windowMs = speechDuplicateWindowMs()
  if windowMs <= 0 then
    return false, 0
  end
  local now = monotonicMs()
  Speech.RecentSpeech = Speech.RecentSpeech or {}
  pruneRecentSpeech(now, windowMs)
  local lastSeenAt = tonumber(Speech.RecentSpeech[speechDuplicateKey(speaker, text)])
  if lastSeenAt ~= nil and now - lastSeenAt < windowMs then
    return true, now - lastSeenAt
  end
  return false, 0
end

local function joinArgs(...)
  local parts = {...}
  local text = {}
  for i, value in ipairs(parts) do
    text[i] = tostring(value)
  end
  return table.concat(text, " ")
end

local function toJson(value)
  local ok, result = pcall(function()
    return Ext.Json.Stringify(value, {
      Beautify = true,
      StringifyInternalTypes = true
    })
  end)

  if ok and result ~= nil then
    return result
  end

  return tostring(value)
end

local function safeCall(label, fn)
  local result = {pcall(fn)}
  local ok = result[1]
  if ok then
    table.remove(result, 1)
    if (BG3AI.Config or {}).VerboseLogging == true then
      _P("[BG3AI][Speech] " .. label .. ": ", unpackResults(result))
    end
    return true, unpackResults(result)
  end

  log(label .. " failed: " .. tostring(result[2]))
  return false, nil, tostring(result[2])
end

local function readField(value, fieldName)
  if value == nil then
    return nil
  end

  local ok, fieldValue = pcall(function()
    return value[fieldName]
  end)

  if ok then
    return fieldValue
  end

  return nil
end

local function validCharacter(value)
  return value ~= nil and value ~= "" and value ~= getNullGuid()
end

local function peerToUserId(peerId)
  local numeric = tonumber(peerId)
  if numeric == nil then
    return nil
  end

  return math.floor(numeric / 65536) * 65536 + 1
end

local function addUserCandidate(candidates, seen, label, value)
  local numeric = tonumber(value)
  if numeric == nil then
    return
  end

  local key = tostring(numeric)
  if seen[key] then
    return
  end

  seen[key] = true
  table.insert(candidates, {
    label = label,
    value = numeric
  })
end

local function addPeerCandidates(candidates, seen, label, value)
  local numeric = tonumber(value)
  if numeric == nil then
    return
  end

  addUserCandidate(candidates, seen, label .. "_peer_to_user", peerToUserId(numeric))
  addUserCandidate(candidates, seen, label .. "_plus_one", numeric + 1)
  addUserCandidate(candidates, seen, label .. "_raw", numeric)
end

local function addFieldPeerCandidates(candidates, seen, label, value, fieldNames)
  for _, fieldName in ipairs(fieldNames) do
    addPeerCandidates(candidates, seen, label .. "." .. fieldName, readField(value, fieldName))
  end
end

local function getCurrentCharacterCandidates(user, context)
  local candidates = {}
  local seen = {}
  local userFields = {
    "UserID",
    "UserId",
    "User",
    "PeerID",
    "PeerId",
    "Peer",
    "ClientID",
    "ClientId",
    "Client",
    "ID",
    "Id"
  }

  addPeerCandidates(candidates, seen, "net_user", user)
  addFieldPeerCandidates(candidates, seen, "net_user", user, userFields)

  if context ~= nil then
    addPeerCandidates(candidates, seen, "payload.user_id", context.user_id)
    addPeerCandidates(candidates, seen, "payload.userId", context.userId)
    addPeerCandidates(candidates, seen, "payload.peer_id", context.peer_id)
    addPeerCandidates(candidates, seen, "payload.peerId", context.peerId)
    addFieldPeerCandidates(candidates, seen, "payload.user", context.user, userFields)
  end

  addUserCandidate(candidates, seen, "default_user_1", 1)
  addUserCandidate(candidates, seen, "default_user_0", 0)
  addUserCandidate(candidates, seen, "default_user_65537", 65537)

  return candidates
end

local function resolveCurrentCharacter(user, context)
  local attempts = {}

  for _, candidate in ipairs(getCurrentCharacterCandidates(user, context)) do
    local ok, current = safeCall(
      "GetCurrentCharacter " .. tostring(candidate.label) .. "=" .. tostring(candidate.value),
      function()
        return Osi.GetCurrentCharacter(candidate.value)
      end
    )

    table.insert(attempts, {
      method = "GetCurrentCharacter",
      label = candidate.label,
      user_id = candidate.value,
      ok = ok == true,
      result = tostring(current or "")
    })

    if ok and validCharacter(current) then
      return current, {
        method = "GetCurrentCharacter",
        label = candidate.label,
        user_id = candidate.value,
        attempts = attempts
      }
    end
  end

  local debugOk, debugCharacter = safeCall("GetDebugCharacter fallback", function()
    return Osi.GetDebugCharacter()
  end)
  table.insert(attempts, {
    method = "GetDebugCharacter",
    ok = debugOk == true,
    result = tostring(debugCharacter or "")
  })
  if debugOk and validCharacter(debugCharacter) then
    return debugCharacter, {
      method = "GetDebugCharacter",
      attempts = attempts
    }
  end

  local hostOk, host = safeCall("GetHostCharacter fallback", function()
    return Osi.GetHostCharacter()
  end)
  table.insert(attempts, {
    method = "GetHostCharacter",
    ok = hostOk == true,
    result = tostring(host or "")
  })
  if hostOk and validCharacter(host) then
    return host, {
      method = "GetHostCharacter",
      attempts = attempts
    }
  end

  return nil, {
    method = "none",
    attempts = attempts
  }
end

local function addCandidate(candidates, seen, value)
  if value == nil or value == "" or seen[value] then
    return
  end

  seen[value] = true
  table.insert(candidates, value)
end

function Speech.GetDialogResourceCandidates(entry)
  local candidates = {}
  local seen = {}

  addCandidate(candidates, seen, entry.DialogResource)
  addCandidate(candidates, seen, entry.DialogUUID)
  if entry.ResourceName ~= nil and entry.DialogUUID ~= nil then
    addCandidate(candidates, seen, entry.ResourceName .. "_" .. entry.DialogUUID)
  end
  addCandidate(candidates, seen, entry.ToolkitResourceUUID)
  addCandidate(candidates, seen, entry.ResourceName)

  return candidates
end

function Speech.GetKnownDialog(key)
  local config = getConfig()
  local dialogs = config.KnownDialogs or {}
  key = tostring(key or "")

  if key == "" then
    local speechKeys = config.SpeechDialogKeys or {}
    if #speechKeys > 0 then
      Speech.LastDialogIndex = ((Speech.LastDialogIndex or 0) % #speechKeys) + 1
      key = speechKeys[Speech.LastDialogIndex]
    else
      key = config.DefaultSpeechDialogKey or "laezeltest"
    end
  end

  local entry = dialogs[key]
  if entry == nil then
    return nil, nil, "unknown_dialog_key:" .. tostring(key)
  end

  return key, entry, nil
end

function Speech.IsGeneratedDialogResource(dialog)
  local value = tostring(dialog or "")
  if value == "" then
    return false
  end
  for _, entry in pairs((getConfig().KnownDialogs or {})) do
    if entry.WorksForOverheadSpeech == true then
      for _, candidate in ipairs(Speech.GetDialogResourceCandidates(entry)) do
        if value == tostring(candidate) or string.find(value, tostring(candidate), 1, true) then
          return true
        end
      end
    end
  end
  return false
end

function Speech.MarkGeneratedDialog(resource, instanceId, speaker, text)
  Speech.GeneratedDialogs = Speech.GeneratedDialogs or {}
  local id = tostring(instanceId or "")
  if id == "" then
    return
  end
  Speech.GeneratedDialogs[id] = {
    resource = tostring(resource or ""),
    speaker = tostring(speaker or ""),
    text = tostring(text or ""),
    timestamp = nowText()
  }
end

function Speech.IsGeneratedDialogInstance(instanceId)
  local id = tostring(instanceId or "")
  return id ~= "" and Speech.GeneratedDialogs ~= nil and Speech.GeneratedDialogs[id] ~= nil
end

function Speech.ResolveSpeaker(speakerMode, user, context)
  speakerMode = tostring(speakerMode or "")
  if speakerMode == "" then
    speakerMode = "host"
  end

  local normalized = string.lower(speakerMode)
  if normalized == "host" then
    local ok, host = safeCall("GetHostCharacter", function()
      return Osi.GetHostCharacter()
    end)
    if ok and host ~= nil and host ~= "" then
      return host, nil, {
        method = "GetHostCharacter"
      }
    end
    return nil, "host_character_not_found", {
      method = "GetHostCharacter"
    }
  end

  if normalized == "current" or normalized == "selected" then
    local hostOk, host = safeCall("GetHostCharacter selected/current", function()
      return Osi.GetHostCharacter()
    end)
    if hostOk and validCharacter(host) then
      return host, nil, {
        method = "GetHostCharacter",
        confirmed_selection_follows_host = true
      }
    end

    local current, resolution = resolveCurrentCharacter(user, context)
    if validCharacter(current) then
      log("resolved " .. normalized .. " speaker via " .. tostring(resolution.method))
      return current, nil, resolution
    end
    return nil, "current_character_not_found", resolution
  end

  if normalized == "debug" then
    local ok, debugCharacter = safeCall("GetDebugCharacter", function()
      return Osi.GetDebugCharacter()
    end)
    if ok and debugCharacter ~= nil and debugCharacter ~= "" then
      return debugCharacter, nil, {
        method = "GetDebugCharacter"
      }
    end
    return nil, "debug_character_not_found", {
      method = "GetDebugCharacter"
    }
  end

  return speakerMode, nil, {
    method = "explicit"
  }
end

function Speech.GetDisplayNameHandle(speaker)
  if speaker == nil or speaker == "" then
    return nil
  end

  local ok, displayName = safeCall("GetDisplayName", function()
    return Osi.GetDisplayName(speaker)
  end)

  if ok then
    return displayName
  end

  return nil
end

function Speech.UpdateDialogText(entry, text)
  if entry == nil or entry.Handle == nil or entry.Handle == "" then
    return false, "dialog_missing_localization_handle"
  end

  local ok, result = safeCall("UpdateTranslatedString " .. tostring(entry.Handle), function()
    return Ext.Loca.UpdateTranslatedString(entry.Handle, text)
  end)

  if not ok or result == false then
    return false, "localization_update_failed"
  end

  safeCall("GetTranslatedString after update", function()
    return Ext.Loca.GetTranslatedString(entry.Handle, "MISSING_BG3AI_LINE")
  end)

  return true, nil
end

local function startBehavior(resource, speaker)
  local n = getNullGuid()
  local ok, success, instanceId = safeCall("StartBehaviorDialog_Internal", function()
    return Osi.StartBehaviorDialog_Internal(resource, 0, speaker, n, n, n, n, n, n, n, n)
  end)

  return ok, success, instanceId
end

local function startDialog(resource, speaker)
  local n = getNullGuid()
  local ok, success, instanceId = safeCall("StartDialog_Internal", function()
    return Osi.StartDialog_Internal(resource, 0, speaker, n, n, n, n, n, 0)
  end)

  return ok, success, instanceId
end

local function ensureDebugOverhead(speaker, text)
  if getConfig().SpeechEnsureDebugText ~= true then
    return false, "disabled"
  end
  local ok, result, err = safeCall("DebugText opt-in success mirror", function()
    return Osi.DebugText(speaker, text)
  end)
  if not ok or result == false then
    return false, err or "debug_text_failed"
  end
  return true, nil
end

function Speech.SpeakNow(speakerMode, text, options)
  options = options or {}
  text = tostring(text or "")

  if text == "" then
    return false, {
      type = "speak_overhead_result",
      success = false,
      error = "empty_speech",
      timestamp = nowText()
    }
  end

  local requestedSpeaker = options.speaker_guid or options.speaker_mode or speakerMode or "host"
  local speaker, speakerError = Speech.ResolveSpeaker(requestedSpeaker)
  if speaker == nil then
    return false, {
      type = "speak_overhead_result",
      success = false,
      error = speakerError or "speaker_resolution_failed",
      requested_speaker = tostring(requestedSpeaker),
      timestamp = nowText()
    }
  end

  local duplicate, duplicateElapsedMs = Speech.ShouldSuppressDuplicate(speaker, text, options)
  if duplicate then
    log("duplicate visible speech suppressed speaker=" .. tostring(speaker)
      .. " elapsed_ms=" .. tostring(duplicateElapsedMs))
    return true, {
      type = "speak_overhead_result",
      success = true,
      method = "duplicate_suppressed",
      duplicate_suppressed = true,
      duplicate_elapsed_ms = duplicateElapsedMs,
      duplicate_window_ms = speechDuplicateWindowMs(),
      speaker = speaker,
      text = text,
      timestamp = nowText()
    }
  end

  local blocked = false
  safeCall("IsDialogueBlocked preflight", function()
    blocked = Osi.IsDialogueBlocked(speaker) == 1
  end)
  if blocked then
    if getConfig().SpeechDebugTextFallback ~= false and options.allow_debug_fallback ~= false then
      local debugOk = safeCall("DebugText blocked-dialog fallback", function()
        return Osi.DebugText(speaker, text)
      end)
      if debugOk then
        Speech.MarkVisibleSpeech(speaker, text)
        return true, {
          type = "speak_overhead_result",
          success = true,
          method = "DebugText",
          fallback = true,
          fallback_reason = "dialogue_temporarily_blocked",
          speaker = speaker,
          text = text,
          timestamp = nowText()
        }
      end
    end
    return false, {
      type = "speak_overhead_result",
      success = false,
      error = "dialogue_temporarily_blocked",
      retryable = true,
      speaker = speaker,
      timestamp = nowText()
    }
  end

  local key, entry, dialogError = Speech.GetKnownDialog(options.dialog_key)
  if entry == nil then
    return false, {
      type = "speak_overhead_result",
      success = false,
      error = dialogError or "dialog_resolution_failed",
      requested_speaker = tostring(requestedSpeaker),
      speaker = speaker,
      timestamp = nowText()
    }
  end

  local textUpdated, textError = Speech.UpdateDialogText(entry, text)
  if not textUpdated then
    return false, {
      type = "speak_overhead_result",
      success = false,
      error = textError,
      dialog_key = key,
      speaker = speaker,
      timestamp = nowText()
    }
  end

  local failures = {}
  for _, resource in ipairs(Speech.GetDialogResourceCandidates(entry)) do
    log("trying " .. tostring(key) .. " resource=" .. tostring(resource) .. " speaker=" .. tostring(speaker))

    -- Prefer a normal dialog because BG3 records it in dialogue history. The
    -- behavior-dialog path remains a fallback for resources that only support
    -- overhead barks.
    local dialogOk, dialogSuccess, dialogInstanceId = startDialog(resource, speaker)
    if dialogOk and (dialogSuccess == 1 or dialogSuccess == true) then
      Speech.MarkGeneratedDialog(resource, dialogInstanceId, speaker, text)
      Speech.MarkVisibleSpeech(speaker, text)
      local debugAttempted = getConfig().SpeechEnsureDebugText == true
      local debugOk, debugError = ensureDebugOverhead(speaker, text)
      return true, {
        type = "speak_overhead_result",
        success = true,
        method = "StartDialog_Internal",
        dialog_key = key,
        dialog_resource = resource,
        speaker = speaker,
        display_name_handle = Speech.GetDisplayNameHandle(speaker),
        text = text,
        instance_id = dialogInstanceId,
        debug_overhead_attempted = debugAttempted,
        debug_overhead_success = debugOk,
        debug_overhead_error = debugError,
        timestamp = nowText()
      }
    end

    table.insert(failures, {
      method = "StartDialog_Internal",
      resource = resource,
      returned = tostring(dialogSuccess)
    })

    local behaviorOk, behaviorSuccess, behaviorInstanceId = startBehavior(resource, speaker)
    if behaviorOk and (behaviorSuccess == 1 or behaviorSuccess == true) then
      Speech.MarkGeneratedDialog(resource, behaviorInstanceId, speaker, text)
      Speech.MarkVisibleSpeech(speaker, text)
      local debugAttempted = getConfig().SpeechEnsureDebugText == true
      local debugOk, debugError = ensureDebugOverhead(speaker, text)
      return true, {
        type = "speak_overhead_result",
        success = true,
        method = "StartBehaviorDialog_Internal",
        dialog_key = key,
        dialog_resource = resource,
        speaker = speaker,
        display_name_handle = Speech.GetDisplayNameHandle(speaker),
        text = text,
        instance_id = behaviorInstanceId,
        debug_overhead_attempted = debugAttempted,
        debug_overhead_success = debugOk,
        debug_overhead_error = debugError,
        timestamp = nowText()
      }
    end

    table.insert(failures, {
      method = "StartBehaviorDialog_Internal",
      resource = resource,
      returned = tostring(behaviorSuccess)
    })
  end

  if getConfig().SpeechDebugTextFallback ~= false and options.allow_debug_fallback ~= false then
    local debugOk = safeCall("DebugText fallback", function()
      return Osi.DebugText(speaker, text)
    end)
    if debugOk then
      Speech.MarkVisibleSpeech(speaker, text)
      return true, {
        type = "speak_overhead_result",
        success = true,
        method = "DebugText",
        fallback = true,
        dialog_key = key,
        speaker = speaker,
        text = text,
        dialog_failures = failures,
        timestamp = nowText()
      }
    end
  end

  return false, {
    type = "speak_overhead_result",
    success = false,
    error = "all_dialog_candidates_failed",
    dialog_key = key,
    speaker = speaker,
    text = text,
    failures = failures,
    timestamp = nowText()
  }
end

function Speech.QueueDelayMs(text)
  local config = getConfig()
  local base = tonumber(config.SpeechQueueBaseDelayMs) or 2500
  local perChar = tonumber(config.SpeechQueueCharDelayMs) or 35
  local maximum = tonumber(config.SpeechQueueMaxDelayMs) or 9000
  local delay = base + (string.len(tostring(text or "")) * perChar)
  if delay < base then
    delay = base
  end
  if delay > maximum then
    delay = maximum
  end
  return math.floor(delay)
end

function Speech.ProcessQueue()
  Speech.Queue = Speech.Queue or {}
  local item = table.remove(Speech.Queue, 1)
  if item == nil then
    Speech.QueueRunning = false
    return
  end

  item.attempts = (tonumber(item.attempts) or 0) + 1
  local maximumAttempts = math.max(1, math.floor(tonumber(getConfig().SpeechQueueMaxAttempts) or 3))
  item.options = item.options or {}
  item.options.allow_debug_fallback = item.attempts >= maximumAttempts
  local callOk, speakOk, speakResult = pcall(Speech.SpeakNow, item.speakerMode, item.text, item.options)
  local ok = speakOk
  local result = speakResult
  if not callOk then
    local exceptionText = tostring(speakOk)
    ok = false
    result = {
      type = "speak_overhead_result",
      success = false,
      error = "speech_process_exception",
      retryable = true,
      exception = exceptionText,
      timestamp = nowText()
    }
    log("queued speech process exception: " .. tostring(result.exception))
  end
  result = result or {}
  local retryable = result.retryable == true
    or result.error == "dialogue_temporarily_blocked"
    or result.error == "all_dialog_candidates_failed"
  if not ok and retryable and item.attempts < maximumAttempts then
    table.insert(Speech.Queue, 1, item)
    local retryDelay = math.max(250, math.floor(tonumber(getConfig().SpeechQueueRetryDelayMs) or 900))
    log("queued speech retry attempt=" .. tostring(item.attempts + 1)
      .. "/" .. tostring(maximumAttempts)
      .. " reason=" .. tostring(result.error)
      .. " delay_ms=" .. tostring(retryDelay))
    Ext.Timer.WaitForRealtime(retryDelay, function()
      Speech.ProcessQueue()
    end)
    return
  end
  result.queued = true
  result.attempts = item.attempts
  result.queue_remaining = #Speech.Queue
  if item.callback ~= nil then
    local callbackOk, callbackError = pcall(item.callback, ok, result)
    if not callbackOk then
      log("queued speech callback failed: " .. tostring(callbackError))
    end
  end

  local delayMs = Speech.QueueDelayMs(item.text)
  log("queued speech complete success=" .. tostring(ok) .. " next_delay_ms=" .. tostring(delayMs) .. " remaining=" .. tostring(#Speech.Queue))
  Ext.Timer.WaitForRealtime(delayMs, function()
    Speech.ProcessQueue()
  end)
end

function Speech.Enqueue(speakerMode, text, options, callback)
  Speech.Queue = Speech.Queue or {}
  table.insert(Speech.Queue, {
    speakerMode = speakerMode,
    text = tostring(text or ""),
    options = options or {},
    callback = callback,
    attempts = 0
  })

  local position = #Speech.Queue
  if not Speech.QueueRunning then
    Speech.QueueRunning = true
    Ext.Timer.WaitForRealtime(1, function()
      Speech.ProcessQueue()
    end)
  end

  return true, {
    type = "speak_overhead_result",
    success = true,
    queued = true,
    queue_position = position,
    queue_delay_ms = Speech.QueueDelayMs(text),
    timestamp = nowText()
  }
end

function Speech.ClearQueue(reason)
  local pending = #(Speech.Queue or {})
  Speech.Queue = {}
  Speech.QueueRunning = false
  log("speech queue cleared reason=" .. tostring(reason or "manual") .. " pending=" .. tostring(pending))
  return pending
end

function Speech.Speak(speakerMode, text, options)
  return Speech.SpeakNow(speakerMode, text, options)
end

local function printResult(label, ok, result)
  log(label .. " success=" .. tostring(ok))
  _P("[BG3AI][Speech] " .. label .. " result=" .. toJson(result))
end

Ext.RegisterConsoleCommand("bg3ai_speak", function(cmd, ...)
  local text = joinArgs(...)
  if text == "" then
    text = "BG3AI service speech test"
  end

  local ok, result = Speech.Speak("host", text, {})
  printResult("bg3ai_speak", ok, result)
end)

Ext.RegisterConsoleCommand("bg3ai_speak_as", function(cmd, speakerMode, ...)
  local text = joinArgs(...)
  if text == "" then
    text = "BG3AI service speech test"
  end

  local ok, result = Speech.Speak(speakerMode or "host", text, {})
  printResult("bg3ai_speak_as", ok, result)
end)

Ext.RegisterConsoleCommand("bg3ai_speak_with", function(cmd, dialogKey, speakerMode, ...)
  local text = joinArgs(...)
  if text == "" then
    text = "BG3AI service speech test"
  end

  local ok, result = Speech.Speak(speakerMode or "host", text, {
    dialog_key = dialogKey
  })
  printResult("bg3ai_speak_with", ok, result)
end)

Ext.RegisterConsoleCommand("bg3ai_speech_resources", function()
  local config = getConfig()
  local keys = config.SpeechDialogKeys or {}
  _P("[BG3AI][Speech] active overhead speech dialog keys:")
  for _, key in ipairs(keys) do
    local entry = (config.KnownDialogs or {})[key]
    if entry ~= nil then
      _P("[BG3AI][Speech] " .. tostring(key)
        .. " resource=" .. tostring(entry.DialogResource)
        .. " handle=" .. tostring(entry.Handle)
        .. " works=" .. tostring(entry.WorksForOverheadSpeech))
    else
      _P("[BG3AI][Speech] " .. tostring(key) .. " is missing from KnownDialogs")
    end
  end
end)

log("registered speech service commands")
