BG3AI = BG3AI or {}
BG3AI.Speech = BG3AI.Speech or {}

local Speech = BG3AI.Speech
local unpackResults = table.unpack or unpack
Speech.RecentSpeech = Speech.RecentSpeech or {}
Speech.RecentSpeechByText = Speech.RecentSpeechByText or {}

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

local function generatedTextEchoWindowMs()
  local windowMs = tonumber(getConfig().GeneratedSpeechEchoWindowMs) or 4000
  if windowMs < 0 then
    windowMs = 0
  end
  return windowMs
end

local function normalizedTextKey(text)
  local value = tostring(text or "")
  value = value:gsub("%s+", " ")
  value = value:gsub("^%s+", ""):gsub("%s+$", "")
  return value
end

local function pruneRecentSpeechByText(now, windowMs)
  local pruneAfter = math.max(windowMs * 4, 10000)
  for key, seenAt in pairs(Speech.RecentSpeechByText or {}) do
    if now - (tonumber(seenAt) or 0) > pruneAfter then
      Speech.RecentSpeechByText[key] = nil
    end
  end
end

---@summary Records that this exact text was just spoken as overhead BG3AI
--- speech, independent of (and in addition to) the speaker/text duplicate
--- suppression window above. Still populates Speech.RecentSpeechByText for
--- Speech.IsRecentGeneratedSpeechText below, but as of DialogCaptureService's
--- Capture.OnClientDisplayedDialogue no longer consuming that function, this
--- second window is currently write-only bookkeeping (kept in case a future
--- consumer needs a text-only "did BG3AI just say this" check; see the
--- comment on Speech.IsRecentGeneratedSpeechText for why the previous
--- consumer was removed).
function Speech.MarkVisibleSpeech(speaker, text)
  local now = monotonicMs()

  local windowMs = speechDuplicateWindowMs()
  if windowMs > 0 then
    Speech.RecentSpeech = Speech.RecentSpeech or {}
    Speech.RecentSpeech[speechDuplicateKey(speaker, text)] = now
    pruneRecentSpeech(now, windowMs)
  end

  local textWindowMs = generatedTextEchoWindowMs()
  if textWindowMs > 0 then
    local key = normalizedTextKey(text)
    if key ~= "" then
      Speech.RecentSpeechByText = Speech.RecentSpeechByText or {}
      Speech.RecentSpeechByText[key] = now
      pruneRecentSpeechByText(now, textWindowMs)
    end
  end
end

---@summary True if `text` matches BG3AI-generated overhead speech spoken
--- within the last GeneratedSpeechEchoWindowMs milliseconds.
---
--- Previously consumed by DialogCaptureService's Capture.OnClientDisplayedDialogue
--- to filter the client-observed dialogue-history capture path, on the
--- assumption that path could double-report a generated line already
--- captured server-side. That assumption no longer holds:
--- Capture.OnDialogStarted unconditionally excludes every BG3AI-generated
--- dialog instance/resource from server-side capture (Capture.Outbox), which
--- makes the client-observed path the ONLY place a generated line is ever
--- recorded. Using this check there meant a generated line was suppressed
--- for as long as this window stayed open after it was spoken -- at the
--- default 4000ms against a 200ms capture poll, that's effectively every
--- time -- which was a confirmed cause of generated speech going missing
--- from the companion app's log. That call site was removed; this function
--- is kept only in case a genuinely new use for a text-only "did BG3AI
--- recently say this" check comes up.
function Speech.IsRecentGeneratedSpeechText(text)
  local windowMs = generatedTextEchoWindowMs()
  if windowMs <= 0 then
    return false
  end
  local key = normalizedTextKey(text)
  if key == "" then
    return false
  end
  Speech.RecentSpeechByText = Speech.RecentSpeechByText or {}
  local seenAt = tonumber(Speech.RecentSpeechByText[key])
  if seenAt == nil then
    return false
  end
  return (monotonicMs() - seenAt) < windowMs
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

-- `key` is optional: when given, whichever identifier actually started that
-- dialog last time is tried first. speak_result.json showed that for every
-- shipped resource it is the dialog-bank ID (ToolkitResourceUUID) that
-- StartDialog_Internal accepts, so that one now leads the list instead of
-- being reached only after four failed Osiris calls per spoken line.
function Speech.GetDialogResourceCandidates(entry, key)
  local candidates = {}
  local seen = {}

  if key ~= nil and Speech.WorkingDialogResource ~= nil then
    addCandidate(candidates, seen, Speech.WorkingDialogResource[key])
  end
  addCandidate(candidates, seen, entry.ToolkitResourceUUID)
  addCandidate(candidates, seen, entry.DialogResource)
  addCandidate(candidates, seen, entry.DialogUUID)
  if entry.ResourceName ~= nil and entry.DialogUUID ~= nil then
    addCandidate(candidates, seen, entry.ResourceName .. "_" .. entry.DialogUUID)
  end
  addCandidate(candidates, seen, entry.ResourceName)

  return candidates
end

-- ---------------------------------------------------------------------------
-- Speech dialog pool. See the SpeechDialogKeys comment in Shared/Config.lua
-- for why there is a pool at all. Keys are handed out least-recently-used
-- first, so with N working keys a resource (and its text handle) is not
-- reused until N-1 other lines have been spoken.
-- ---------------------------------------------------------------------------
Speech.DialogKeyStats = Speech.DialogKeyStats or {}
Speech.WorkingDialogResource = Speech.WorkingDialogResource or {}
Speech.PoolMode = Speech.PoolMode or "default"

local function dialogKeyStats(key)
  local stats = Speech.DialogKeyStats[key]
  if stats == nil then
    stats = {
      successes = 0,
      failures = 0,
      unavailable = false,
      last_used_seq = 0
    }
    Speech.DialogKeyStats[key] = stats
  end
  return stats
end

function Speech.ConfiguredPoolKeys()
  local config = getConfig()
  local keys = nil
  if Speech.PoolMode == "legacy" then
    keys = config.SpeechLegacyDialogKeys
  end
  if type(keys) ~= "table" or #keys == 0 then
    keys = config.SpeechDialogKeys
  end
  if type(keys) ~= "table" then
    keys = {}
  end
  return keys
end

local function isLegacyPoolKey(key)
  for _, legacyKey in ipairs(getConfig().SpeechLegacyDialogKeys or {}) do
    if legacyKey == key then
      return true
    end
  end
  return false
end

-- Once per Lua state: a pool key whose text handle is not in the loaded
-- localization belongs to a resource the installed .pak does not contain
-- (the mod folder was updated but not repacked), so it is left out up
-- front instead of being discovered one failed line at a time. The two
-- original keys are never excluded this way.
local function probePoolLocalization()
  if Speech.PoolLocalizationProbed == true then
    return
  end
  Speech.PoolLocalizationProbed = true
  local dialogs = getConfig().KnownDialogs or {}
  local missing = {}
  for _, key in ipairs(getConfig().SpeechDialogKeys or {}) do
    local entry = dialogs[key]
    if entry ~= nil and not isLegacyPoolKey(key)
        and entry.Handle ~= nil and entry.Handle ~= "" then
      local ok, value = pcall(function()
        return Ext.Loca.GetTranslatedString(entry.Handle, "")
      end)
      if ok and (value == nil or value == "") then
        dialogKeyStats(key).unavailable = true
        table.insert(missing, key)
      end
    end
  end
  if #missing > 0 then
    _P("[BG3AI][SpeechPool] " .. tostring(#missing)
      .. " pool dialog(s) are not in the installed .pak (text handle missing): "
      .. table.concat(missing, ", ")
      .. " -- repack the mod to get the full pool.")
  end
end

local function availablePoolKeys()
  probePoolLocalization()
  local dialogs = getConfig().KnownDialogs or {}
  local available = {}
  local present = {}
  for _, key in ipairs(Speech.ConfiguredPoolKeys()) do
    if dialogs[key] ~= nil and dialogKeyStats(key).unavailable ~= true then
      table.insert(available, key)
      present[key] = true
    end
  end
  -- Never run on a single resource: every line re-using one resource
  -- back-to-back is the one configuration known to be worse than the old
  -- two-entry rotation. Top up from the original keys if the pool shrank.
  if #available < 2 then
    for _, key in ipairs(getConfig().SpeechLegacyDialogKeys or {}) do
      if dialogs[key] ~= nil and present[key] ~= true then
        table.insert(available, key)
        present[key] = true
      end
    end
  end
  return available
end

-- Least-recently-used pool key that is not in `exclude` (a set). With
-- `provenOnly`, only keys that have already started a dialog this session.
local function pickPoolKey(exclude, provenOnly)
  local best = nil
  local bestSeq = nil
  for _, key in ipairs(availablePoolKeys()) do
    local stats = dialogKeyStats(key)
    if (exclude == nil or exclude[key] ~= true)
        and (provenOnly ~= true or stats.successes > 0) then
      local seq = tonumber(stats.last_used_seq) or 0
      if bestSeq == nil or seq < bestSeq then
        best = key
        bestSeq = seq
      end
    end
  end
  if best ~= nil then
    Speech.DialogUseSeq = (Speech.DialogUseSeq or 0) + 1
    dialogKeyStats(best).last_used_seq = Speech.DialogUseSeq
  end
  return best
end

function Speech.NextPoolKey(exclude)
  return pickPoolKey(exclude, false)
end

function Speech.ProvenPoolKey(exclude)
  return pickPoolKey(exclude, true)
end

-- Bookkeeping for one pool key after a speak attempt. A failure is only
-- reported here when another key started fine for the same speaker in the
-- same call, i.e. when the resource -- not the speaker's state -- is the
-- problem (typically a bg3ai_line_* resource missing from an older .pak).
function Speech.NoteDialogKeyResult(key, started, resource)
  if key == nil or key == "" then
    return
  end
  local stats = dialogKeyStats(key)
  if started then
    stats.successes = stats.successes + 1
    if resource ~= nil and resource ~= "" then
      Speech.WorkingDialogResource[key] = resource
    end
    return
  end
  if stats.successes > 0 or stats.unavailable == true then
    return
  end
  stats.failures = stats.failures + 1
  local limit = math.max(1, math.floor(tonumber(getConfig().SpeechPoolKeyFailureLimit) or 2))
  if stats.failures >= limit then
    stats.unavailable = true
    _P("[BG3AI][SpeechPool] dialog key '" .. tostring(key)
      .. "' never started a dialog while other keys did -- dropped from the pool for this session."
      .. " (If this is a bg3ai_line_* key, the installed .pak was built without its dialog files.)")
  end

  -- The added resources all ship (or go missing) together. Once two
  -- different ones have failed this way, stop probing the rest one line at
  -- a time: every line spent finding that out falls back to the same
  -- proven resource, i.e. the back-to-back reuse the pool exists to avoid.
  local failedKeys = 0
  for otherKey, otherStats in pairs(Speech.DialogKeyStats) do
    if otherStats.successes == 0 and otherStats.failures > 0 and not isLegacyPoolKey(otherKey) then
      failedKeys = failedKeys + 1
    end
  end
  if failedKeys >= 2 and Speech.UnprovenPoolKeysDropped ~= true then
    Speech.UnprovenPoolKeysDropped = true
    local dropped = {}
    for _, poolKey in ipairs(getConfig().SpeechDialogKeys or {}) do
      local poolStats = dialogKeyStats(poolKey)
      if poolStats.successes == 0 and not isLegacyPoolKey(poolKey) then
        poolStats.unavailable = true
        table.insert(dropped, poolKey)
      end
    end
    _P("[BG3AI][SpeechPool] the added speech dialogs are not loading -- using only the keys that work for this session."
      .. " dropped: " .. table.concat(dropped, ", "))
  end
end

function Speech.GetKnownDialog(key)
  local config = getConfig()
  local dialogs = config.KnownDialogs or {}
  key = tostring(key or "")

  if key == "" then
    -- No explicit key: next entry of the pool. Do not collapse this to a
    -- single resource -- forcing DefaultSpeechDialogKey for every line was
    -- tried once and made things strictly worse (see Shared/Config.lua).
    key = Speech.NextPoolKey(nil) or config.DefaultSpeechDialogKey or "laezeltest"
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

  -- An NPC who joined as a clone (NpcCloneService.lua): the line goes to
  -- whichever of the two is on stage.
  if BG3AI.Clones ~= nil and BG3AI.Clones.Visible ~= nil then
    local ok, visible = pcall(BG3AI.Clones.Visible, speakerMode)
    if ok and visible ~= nil and visible ~= "" and tostring(visible) ~= speakerMode then
      return tostring(visible), nil, {
        method = "explicit_clone_twin",
        requested = speakerMode
      }
    end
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

-- Fires the optional text-detection hooks (BG3AI.GiftDetection, see
-- Server/GiftDetectionService.lua; BG3AI.CombatWithdrawal, see
-- Server/CombatWithdrawalService.lua) whenever a line is actually spoken out
-- loud. Each hook is independently pcall-wrapped so a bug in one module can
-- never break the speech pipeline itself, or stop the other hook from
-- running.
local function triggerSpeechDetectionHooks(speaker, text)
  if BG3AI.GiftDetection ~= nil and BG3AI.GiftDetection.OnSpeechSpoken ~= nil then
    local ok, err = pcall(function()
      BG3AI.GiftDetection.OnSpeechSpoken(speaker, text)
    end)
    if not ok then
      log("GiftDetection.OnSpeechSpoken failed: " .. tostring(err))
    end
  end

  if BG3AI.CombatWithdrawal ~= nil and BG3AI.CombatWithdrawal.OnSpeechSpoken ~= nil then
    local ok, err = pcall(function()
      BG3AI.CombatWithdrawal.OnSpeechSpoken(speaker, text)
    end)
    if not ok then
      log("CombatWithdrawal.OnSpeechSpoken failed: " .. tostring(err))
    end
  end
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

-- BG3SXDefeat talks over a running scene by starting an automated dialog with
-- QRY_StartDialogCustom_Fixed. That call leaves the sex animation playing and
-- still writes the line to the combat log, which is what the app captures.
-- The status check is enough: Scene.FindSceneByEntity logs a miss on every
-- character who is not in a scene.
local function speakerInBg3sxScene(speaker)
  local present = false
  pcall(function()
    present = Osi.HasActiveStatus(speaker, "BG3SX_DisableAI") == 1
  end)
  return present
end

local function startSceneDialog(resource, speaker)
  local n = getNullGuid()
  return safeCall("QRY_StartDialogCustom_Fixed", function()
    return Osi.QRY_StartDialogCustom_Fixed(resource, speaker, n, n, n, n, n, n, 1, 1, -1, 1)
  end)
end

-- Defeat passes "ResourceName_DialogUUID". StartDialog_Internal prefers the
-- dialog-bank id, which is a different string, so the scene path tries the
-- defeat form first.
local function sceneDialogResources(entry, key)
  local resources = {}
  local seen = {}
  local function add(value)
    if value == nil or value == "" or seen[value] then
      return
    end
    seen[value] = true
    table.insert(resources, value)
  end
  add(entry.DialogResource)
  if entry.ResourceName ~= nil and entry.DialogUUID ~= nil then
    add(entry.ResourceName .. "_" .. entry.DialogUUID)
  end
  add(entry.ToolkitResourceUUID)
  add(entry.DialogUUID)
  add(entry.ResourceName)
  if key ~= nil and Speech.WorkingDialogResource ~= nil then
    add(Speech.WorkingDialogResource[key])
  end
  return resources
end

function Speech.SpeakNow(speakerMode, text, options)
  options = options or {}
  text = tostring(text or ""):gsub("[\r\n]+", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")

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

  -- A scene that started while DialogueBlock was still applied cannot open
  -- the defeat-style bark until that boost is actually gone. Removing it does
  -- not clear IsDialogueBlocked in the same call, so the bark waits one tick.
  -- The sex animation is left running.
  local inScene = speakerInBg3sxScene(speaker)
  if inScene and options._bg3sxBark ~= true then
    local blockedNow = false
    pcall(function()
      blockedNow = Osi.IsDialogueBlocked(speaker) == 1
    end)
    if blockedNow then
      pcall(Osi.RemoveBoosts, speaker, "DialogueBlock()", 0, "", "")
      pcall(Osi.RemoveBoosts, speaker, "VoicebarkBlock()", 0, "", "")
      local deferred = {}
      for key, value in pairs(options) do
        deferred[key] = value
      end
      deferred._bg3sxBark = true
      deferred.allow_duplicate = true
      deferred.speaker_guid = speaker
      Ext.Timer.WaitFor(100, function()
        local speakOk, speakResult = Speech.SpeakNow(speaker, text, deferred)
        speakResult = type(speakResult) == "table" and speakResult or {}
        _P("[BG3AI][SceneSpeech] success=" .. tostring(speakOk)
          .. " method=" .. tostring(speakResult.method or "")
          .. " error=" .. tostring(speakResult.error or speakResult.fallback_reason or "")
          .. " text=" .. tostring(text))
      end)
      return true, {
        type = "speak_overhead_result",
        success = true,
        method = "scene_bark",
        speaker = speaker,
        text = text,
        timestamp = nowText()
      }
    end
  end

  -- options.no_debug_fallback: this line is only worth delivering as a real
  -- dialog (a thought meant for the combat log -- DebugText is overhead-only
  -- and never reaches the log). options.skip_detection_hooks: the text is
  -- not something the character said out loud, so it must not trigger the
  -- gift / combat-withdrawal text detectors. options.typed_by_player: the
  -- player wrote the line for one of their own characters, so it doesn't make
  -- them someone who has talked through the AI (BanterService.lua).
  local allowDebugFallback = getConfig().SpeechDebugTextFallback ~= false
    and options.allow_debug_fallback ~= false
    and options.no_debug_fallback ~= true
  local function runDetectionHooks()
    if options.skip_detection_hooks ~= true then
      triggerSpeechDetectionHooks(speaker, text)
      if options.typed_by_player ~= true and BG3AI.Banter ~= nil and BG3AI.Banter.NoteTalked ~= nil then
        local ok, err = pcall(BG3AI.Banter.NoteTalked, speaker)
        if not ok then
          log("Banter.NoteTalked failed: " .. tostring(err))
        end
      end
    end
  end

  local blocked = false
  if not inScene then
    safeCall("IsDialogueBlocked preflight", function()
      blocked = Osi.IsDialogueBlocked(speaker) == 1
    end)
  end
  if blocked then
    if allowDebugFallback then
      local debugOk = safeCall("DebugText blocked-dialog fallback", function()
        return Osi.DebugText(speaker, text)
      end)
      -- Also emit the line through the dialog capture system so it reaches the
      -- companion app's log even when the game's dialog pipeline is blocked
      -- (e.g. during a BG3SX sex scene). The capture runs independently of
      -- DebugText: one shows overhead text, the other records the line.
      pcall(function()
        if BG3AI.DialogCapture ~= nil and BG3AI.DialogCapture.EmitDialogueLines ~= nil then
          local capture = BG3AI.DialogCapture
          local lineCount = (capture.LineCount or 0) + 1
          capture.LineCount = lineCount
          local node = "bg3ai-blocked-fallback:" .. tostring(lineCount)
          capture.EmitDialogueLines("bg3ai-blocked", nil, nil, "", node, false, {
            {
              role = "speaker",
              speaker_name = tostring(safeCall("GetDisplayName for capture", function()
                return Osi.GetDisplayName(speaker)
              end) or speaker),
              speaker_guid = tostring(speaker),
              speaker_slot = "speech",
              node_uuid = node,
              source_node_uuid = "",
              constructor = "BlockedDialogFallback",
              handles = {},
              text = text,
              line_id = "",
              line_id_source = "bg3ai",
              capture_method = "blocked_dialog_fallback",
            }
          })
        end
      end)
      if debugOk then
        Speech.MarkVisibleSpeech(speaker, text)
        runDetectionHooks()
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

  -- One speak attempt may go through several pool keys: the least recently
  -- used one first, then (if that resource would not start at all) a key
  -- that is already known to work, so one unusable resource never costs a
  -- line. An explicit options.dialog_key is tried on its own, as before.
  local explicitKey = tostring(options.dialog_key or "")
  local maxKeys = 1
  if explicitKey == "" then
    maxKeys = math.max(1, math.floor(tonumber(getConfig().SpeechPoolMaxKeysPerAttempt) or 3))
  end

  local failures = {}
  local failedPoolKeys = {}
  local triedKeys = {}
  local key = nil

  local function started(method, resource, instanceId)
    Speech.MarkGeneratedDialog(resource, instanceId, speaker, text)
    Speech.MarkVisibleSpeech(speaker, text)
    runDetectionHooks()
    if explicitKey == "" then
      Speech.NoteDialogKeyResult(key, true, resource)
      for _, failedKey in ipairs(failedPoolKeys) do
        Speech.NoteDialogKeyResult(failedKey, false)
      end
    else
      Speech.WorkingDialogResource[key] = resource
    end
    local debugAttempted = getConfig().SpeechEnsureDebugText == true and options.no_debug_fallback ~= true
    local debugOk, debugError = false, "disabled"
    if debugAttempted then
      debugOk, debugError = ensureDebugOverhead(speaker, text)
    end
    return true, {
      type = "speak_overhead_result",
      success = true,
      method = method,
      dialog_key = key,
      dialog_resource = resource,
      speaker = speaker,
      display_name_handle = Speech.GetDisplayNameHandle(speaker),
      text = text,
      instance_id = instanceId,
      is_thought = options.is_thought == true or nil,
      debug_overhead_attempted = debugAttempted,
      debug_overhead_success = debugOk,
      debug_overhead_error = debugError,
      timestamp = nowText()
    }
  end

  for keyAttempt = 1, maxKeys do
    local entry, dialogError
    if explicitKey ~= "" then
      key, entry, dialogError = Speech.GetKnownDialog(explicitKey)
    else
      local poolKey = nil
      if keyAttempt > 1 then
        poolKey = Speech.ProvenPoolKey(triedKeys)
      end
      if poolKey == nil then
        poolKey = Speech.NextPoolKey(triedKeys)
      end
      if poolKey == nil then
        if keyAttempt > 1 then
          break
        end
        poolKey = getConfig().DefaultSpeechDialogKey or "laezeltest"
      end
      key, entry, dialogError = Speech.GetKnownDialog(poolKey)
      triedKeys[poolKey] = true
    end

    if entry == nil then
      if #failures == 0 then
        return false, {
          type = "speak_overhead_result",
          success = false,
          error = dialogError or "dialog_resolution_failed",
          requested_speaker = tostring(requestedSpeaker),
          speaker = speaker,
          timestamp = nowText()
        }
      end
      break
    end

    local textUpdated, textError = Speech.UpdateDialogText(entry, text)
    if not textUpdated then
      if explicitKey ~= "" then
        return false, {
          type = "speak_overhead_result",
          success = false,
          error = textError,
          dialog_key = key,
          speaker = speaker,
          timestamp = nowText()
        }
      end
      table.insert(failures, {
        method = "UpdateTranslatedString",
        dialog_key = key,
        returned = tostring(textError)
      })
    else
      local resources = inScene and sceneDialogResources(entry, key) or Speech.GetDialogResourceCandidates(entry, key)
      for candidateIndex, resource in ipairs(resources) do
        -- A second/third key is only a quick retry: just its one known-good
        -- identifier, not every spelling again.
        if keyAttempt > 1 and candidateIndex > 1 then
          break
        end
        log("trying " .. tostring(key) .. " resource=" .. tostring(resource) .. " speaker=" .. tostring(speaker))

        if inScene then
          -- Same start the defeat scenes use while a BG3SX animation is playing.
          -- StartDialog_Internal takes the character out of that animation.
          local barkOk, barkSuccess, barkErr = startSceneDialog(resource, speaker)
          -- A query that does not throw and does not return false started the
          -- line. Requiring true/1 would also fire DebugText when the binding
          -- returns nothing, and the line would show twice.
          if barkOk and barkSuccess ~= false and barkSuccess ~= 0 then
            return started("QRY_StartDialogCustom_Fixed", resource, nil)
          end
          table.insert(failures, {
            method = "QRY_StartDialogCustom_Fixed",
            dialog_key = key,
            resource = resource,
            returned = tostring(barkSuccess or barkErr)
          })
        else
          -- Prefer a normal dialog because BG3 records it in dialogue history. The
          -- behavior-dialog path remains a fallback for resources that only support
          -- overhead barks.
          local dialogOk, dialogSuccess, dialogInstanceId = startDialog(resource, speaker)
          if dialogOk and (dialogSuccess == 1 or dialogSuccess == true) then
            return started("StartDialog_Internal", resource, dialogInstanceId)
          end

          table.insert(failures, {
            method = "StartDialog_Internal",
            dialog_key = key,
            resource = resource,
            returned = tostring(dialogSuccess)
          })

          local behaviorOk, behaviorSuccess, behaviorInstanceId = startBehavior(resource, speaker)
          if behaviorOk and (behaviorSuccess == 1 or behaviorSuccess == true) then
            return started("StartBehaviorDialog_Internal", resource, behaviorInstanceId)
          end

          table.insert(failures, {
            method = "StartBehaviorDialog_Internal",
            dialog_key = key,
            resource = resource,
            returned = tostring(behaviorSuccess)
          })
        end
      end
    end

    if explicitKey == "" then
      table.insert(failedPoolKeys, key)
    end
  end

  if allowDebugFallback then
    local debugOk = safeCall("DebugText fallback", function()
      return Osi.DebugText(speaker, text)
    end)
    -- Emit through the dialog capture system so the companion app records
    -- the line even when no game dialog resource was available (e.g. during
    -- a BG3SX scene).
    pcall(function()
      if BG3AI.DialogCapture ~= nil and BG3AI.DialogCapture.EmitDialogueLines ~= nil then
        local capture = BG3AI.DialogCapture
        local lineCount = (capture.LineCount or 0) + 1
        capture.LineCount = lineCount
        local node = "bg3ai-debugtext-fallback:" .. tostring(lineCount)
        capture.EmitDialogueLines("bg3ai-debugtext", nil, nil, "", node, false, {
          {
            role = "speaker",
            speaker_name = tostring(safeCall("GetDisplayName for capture", function()
              return Osi.GetDisplayName(speaker)
            end) or speaker),
            speaker_guid = tostring(speaker),
            speaker_slot = "speech",
            node_uuid = node,
            source_node_uuid = "",
            constructor = "DebugTextFallback",
            handles = {},
            text = text,
            line_id = "",
            line_id_source = "bg3ai",
            capture_method = "debug_text_fallback",
          }
        })
      end
    end)
    if debugOk then
      Speech.MarkVisibleSpeech(speaker, text)
      runDetectionHooks()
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
  local spokenText = tostring(item.text or ""):gsub("[\r\n]+", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if spokenText == "" then
    -- Nothing to say. Don't open a blank dialog (that blocks the speaker)
    -- and don't hold up a thought that was queued behind this item.
    if item.callback ~= nil then
      local callbackOk, callbackError = pcall(item.callback, true, {
        type = "speak_overhead_result",
        success = true,
        method = "no_speech",
        text = "",
        queued = true,
        attempts = item.attempts,
        timestamp = nowText()
      })
      if not callbackOk then
        log("queued speech callback failed: " .. tostring(callbackError))
      end
    end
    Ext.Timer.WaitForRealtime(1, function()
      Speech.ProcessQueue()
    end)
    return
  end
  local maximumAttempts = math.max(1, math.floor(tonumber(getConfig().SpeechQueueMaxAttempts) or 3))
  item.options = item.options or {}
  item.options.allow_debug_fallback = item.attempts >= maximumAttempts
    and item.options.no_debug_fallback ~= true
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

-- options.low_priority marks a line that should never hold up speech (a
-- thought being written to the combat log): it waits at the back of the
-- queue, and anything spoken that arrives later is slotted in ahead of it.
function Speech.Enqueue(speakerMode, text, options, callback)
  Speech.Queue = Speech.Queue or {}
  local item = {
    speakerMode = speakerMode,
    text = tostring(text or ""),
    options = options or {},
    callback = callback,
    attempts = 0
  }

  local position = #Speech.Queue + 1
  if item.options.low_priority ~= true then
    for index, queued in ipairs(Speech.Queue) do
      if type(queued.options) == "table" and queued.options.low_priority == true then
        position = index
        break
      end
    end
  end
  table.insert(Speech.Queue, position, item)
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

-- !bg3ai_speech_pool            -> print the live pool
-- !bg3ai_speech_pool legacy     -> this session: old laezeltest/shartspeak rotation
-- !bg3ai_speech_pool default    -> this session: back to SpeechDialogKeys
-- !bg3ai_speech_pool reset      -> forget which keys were dropped as unusable
Ext.RegisterConsoleCommand("bg3ai_speech_pool", function(cmd, mode)
  mode = string.lower(tostring(mode or ""))
  if mode == "legacy" or mode == "default" then
    Speech.PoolMode = mode
  elseif mode == "reset" then
    Speech.DialogKeyStats = {}
    Speech.PoolLocalizationProbed = false
    Speech.UnprovenPoolKeysDropped = false
  end

  local dialogs = getConfig().KnownDialogs or {}
  local inUse = {}
  for _, key in ipairs(availablePoolKeys()) do
    inUse[key] = true
  end
  _P("[BG3AI][SpeechPool] mode=" .. tostring(Speech.PoolMode)
    .. " keys_in_use=" .. tostring(#availablePoolKeys())
    .. " configured=" .. tostring(#Speech.ConfiguredPoolKeys()))
  local listed = {}
  local function printKey(key)
    if listed[key] then
      return
    end
    listed[key] = true
    local stats = dialogKeyStats(key)
    local entry = dialogs[key] or {}
    _P("[BG3AI][SpeechPool] " .. tostring(key)
      .. " in_use=" .. tostring(inUse[key] == true)
      .. " started=" .. tostring(stats.successes)
      .. " failed=" .. tostring(stats.failures)
      .. " dropped=" .. tostring(stats.unavailable == true)
      .. " category=" .. tostring(entry.Category or "?")
      .. " resource=" .. tostring(Speech.WorkingDialogResource[key] or entry.ToolkitResourceUUID or "?"))
  end
  for _, key in ipairs(getConfig().SpeechDialogKeys or {}) do
    printKey(key)
  end
  for _, key in ipairs(getConfig().SpeechLegacyDialogKeys or {}) do
    printKey(key)
  end
end)

log("registered speech service commands")
