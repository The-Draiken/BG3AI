local function log(message)
  BG3AI.DebugLog("DialogSmoke", message)
end

local unpackResults = table.unpack or unpack

local function joinArgs(...)
  local parts = {...}
  local text = {}
  for i, value in ipairs(parts) do
    text[i] = tostring(value)
  end
  return table.concat(text, " ")
end

local function safeCall(label, fn)
  local result = {pcall(fn)}
  local ok = result[1]
  if ok then
    table.remove(result, 1)
    _P("[BG3AI] " .. label .. ": ", unpackResults(result))
    return unpackResults(result)
  end

  _P("[BG3AI] " .. label .. " failed: " .. tostring(result[2]))
  return nil
end

local function getConfig()
  return BG3AI and BG3AI.Config or {}
end

local function getKnownDialog(name)
  local dialogs = getConfig().KnownDialogs or {}
  local key = tostring(name or "")
  if key == "" then
    key = "laezeltest"
  end

  local entry = dialogs[key]
  if entry == nil then
    _P("[BG3AI] Unknown dialog key: " .. key)
    _P("[BG3AI] Known keys:")
    for knownKey, _ in pairs(dialogs) do
      _P("[BG3AI] - " .. tostring(knownKey))
    end
  end

  return key, entry
end

local function getNullGuid()
  return getConfig().NullGuid or "NULL_00000000-0000-0000-0000-000000000000"
end

local function addCandidate(candidates, seen, value)
  if value == nil or value == "" or seen[value] then
    return
  end

  seen[value] = true
  table.insert(candidates, value)
end

local function getDialogResourceCandidates(entry)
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

local function getHost()
  return safeCall("host", function()
    return Osi.GetHostCharacter()
  end)
end

local function getDisplayNameText(character)
  if character == nil or character == "" then
    return ""
  end

  local handle = safeCall("display name handle " .. tostring(character), function()
    return Osi.GetDisplayName(character)
  end)

  if handle == nil or handle == "" then
    return ""
  end

  local displayName = safeCall("display name text " .. tostring(character), function()
    return Osi.ResolveTranslatedString(handle)
  end)

  return displayName or ""
end

local function printCharacterProbe(label, character)
  if character == nil or character == "" then
    _P("[BG3AI][SpeakerProbe] " .. label .. " = <none>")
    return
  end

  _P("[BG3AI][SpeakerProbe] " .. label
    .. " guid=" .. tostring(character)
    .. " name=" .. tostring(getDisplayNameText(character)))
end

local function getSpeaker(mode)
  mode = tostring(mode or "host")
  if mode == "" or mode == "host" then
    return getHost()
  end

  if mode == "current" or mode == "selected" then
    return safeCall("selected host character", function()
      return Osi.GetHostCharacter()
    end)
  end

  if mode == "debug" then
    return safeCall("debug character", function()
      return Osi.GetDebugCharacter()
    end)
  end

  _P("[BG3AI] Treating speaker mode as explicit GUID: " .. mode)
  return mode
end

local function updateKnownDialogText(entry, text)
  if entry.Handle == nil or entry.Handle == "" then
    _P("[BG3AI] Known dialog has no localization handle.")
    return false
  end

  local success = safeCall("loca_set", function()
    return Ext.Loca.UpdateTranslatedString(entry.Handle, text)
  end)

  safeCall("loca_get_after_set", function()
    return Ext.Loca.GetTranslatedString(entry.Handle, "MISSING_BG3AI_LINE")
  end)

  return success == true
end

Ext.RegisterConsoleCommand("bg3ai_ping", function()
  _P("[BG3AI] pong from server Lua")
end)

Ext.RegisterConsoleCommand("bg3ai_host", function()
  local host = getHost()
  if host ~= nil then
    safeCall("host_display_name_handle", function()
      return Osi.GetDisplayName(host)
    end)
  end
end)

Ext.RegisterConsoleCommand("bg3ai_loca_get", function(cmd, handle)
  if handle == nil or handle == "" then
    _P("[BG3AI] Usage: !bg3ai_loca_get <handle>")
    return
  end

  safeCall("loca_get", function()
    return Ext.Loca.GetTranslatedString(handle, "MISSING_BG3AI_LINE")
  end)
end)

Ext.RegisterConsoleCommand("bg3ai_speaker_probe", function(cmd, mode)
  local speaker = getSpeaker(mode)
  if speaker == nil then
    return
  end

  safeCall("speaker_display_name_handle", function()
    return Osi.GetDisplayName(speaker)
  end)

  safeCall("SpeakerGetDialog allowAutomated=0", function()
    return Osi.SpeakerGetDialog(speaker, 0)
  end)

  safeCall("SpeakerGetDialog allowAutomated=1", function()
    return Osi.SpeakerGetDialog(speaker, 1)
  end)
end)

Ext.RegisterConsoleCommand("bg3ai_host_selection_probe", function()
  _P("[BG3AI][SpeakerProbe] Select a party member with F1-F4 before running this command.")

  local host = safeCall("GetHostCharacter probe", function()
    return Osi.GetHostCharacter()
  end)
  printCharacterProbe("Osi.GetHostCharacter()", host)

  for _, userId in ipairs({0, 1, 65537}) do
    local current = safeCall("GetCurrentCharacter probe " .. tostring(userId), function()
      return Osi.GetCurrentCharacter(userId)
    end)
    printCharacterProbe("Osi.GetCurrentCharacter(" .. tostring(userId) .. ")", current)
  end

  local debugCharacter = safeCall("GetDebugCharacter probe", function()
    return Osi.GetDebugCharacter()
  end)
  printCharacterProbe("Osi.GetDebugCharacter()", debugCharacter)
end)

Ext.RegisterConsoleCommand("bg3ai_loca_set", function(cmd, handle, ...)
  if handle == nil or handle == "" then
    _P("[BG3AI] Usage: !bg3ai_loca_set <handle> <replacement text>")
    return
  end

  local text = joinArgs(...)
  if text == "" then
    text = "BG3AI runtime replacement line"
  end

  safeCall("loca_set", function()
    return Ext.Loca.UpdateTranslatedString(handle, text)
  end)

  safeCall("loca_get_after_set", function()
    return Ext.Loca.GetTranslatedString(handle, "MISSING_BG3AI_LINE")
  end)
end)

Ext.RegisterConsoleCommand("bg3ai_osi", function(cmd, term)
  term = string.lower(tostring(term or "dialog"))
  _P("[BG3AI] Osi functions containing: " .. term)

  local matches = 0
  for name, _ in pairs(Osi) do
    local lower = string.lower(tostring(name))
    if string.find(lower, term, 1, true) then
      matches = matches + 1
      _P("[BG3AI] Osi." .. tostring(name))
    end
  end

  _P("[BG3AI] Matches: " .. tostring(matches))
end)

Ext.RegisterConsoleCommand("bg3ai_known_dialogs", function()
  local config = getConfig()
  local resources = config.KnownDialogResources or {}
  local dialogs = config.KnownDialogs or {}

  _P("[BG3AI] Known Toolkit DialogResource GUIDs:")
  for name, guid in pairs(resources) do
    _P("[BG3AI] " .. tostring(name) .. " = " .. tostring(guid))
  end

  _P("[BG3AI] Known runtime dialogs:")
  for name, entry in pairs(dialogs) do
    local text = "MISSING_BG3AI_LINE"
    if entry.Handle ~= nil and entry.Handle ~= "" then
      text = Ext.Loca.GetTranslatedString(entry.Handle, "MISSING_BG3AI_LINE")
    end

    _P(
      "[BG3AI] " .. tostring(name)
        .. " resource=" .. tostring(entry.DialogResource)
        .. " dialog=" .. tostring(entry.DialogUUID)
        .. " toolkit=" .. tostring(entry.ToolkitResourceUUID)
        .. " handle=" .. tostring(entry.Handle)
        .. " text=" .. tostring(text)
    )
  end
end)

Ext.RegisterConsoleCommand("bg3ai_loca_get_known", function(cmd, name)
  local key, entry = getKnownDialog(name)
  if entry == nil then
    return
  end

  safeCall("loca_get_known " .. key, function()
    return Ext.Loca.GetTranslatedString(entry.Handle, "MISSING_BG3AI_LINE")
  end)
end)

Ext.RegisterConsoleCommand("bg3ai_loca_set_known", function(cmd, name, ...)
  local key, entry = getKnownDialog(name)
  if entry == nil then
    return
  end

  local text = joinArgs(...)
  if text == "" then
    text = "BG3AI runtime replacement line"
  end

  _P("[BG3AI] Updating known dialog " .. key .. " -> " .. text)
  updateKnownDialogText(entry, text)
end)

Ext.RegisterConsoleCommand("bg3ai_dialog_probe", function(cmd, name)
  local key, entry = getKnownDialog(name)
  if entry == nil then
    return
  end

  _P("[BG3AI] Probing " .. key)
  _P("[BG3AI] DialogResource=" .. tostring(entry.DialogResource))
  _P("[BG3AI] DialogUUID=" .. tostring(entry.DialogUUID))
  _P("[BG3AI] ToolkitResourceUUID=" .. tostring(entry.ToolkitResourceUUID))
  _P("[BG3AI] Handle=" .. tostring(entry.Handle))
  _P("[BG3AI] Category=" .. tostring(entry.Category))

  for _, candidate in ipairs(getDialogResourceCandidates(entry)) do
    _P("[BG3AI] Candidate resource: " .. tostring(candidate))

    safeCall("DialogIsAutomated", function()
      return Osi.DialogIsAutomated(candidate)
    end)

    safeCall("DialogIsAllowingJoinCombat", function()
      return Osi.DialogIsAllowingJoinCombat(candidate)
    end)

    safeCall("DialogAllowDeadSpeakers", function()
      return Osi.DialogAllowDeadSpeakers(candidate)
    end)

    safeCall("DialogSpeakerHasLines slot0", function()
      return Osi.DialogSpeakerHasLines(candidate, 0)
    end)
  end

  safeCall("loca_get", function()
    return Ext.Loca.GetTranslatedString(entry.Handle, "MISSING_BG3AI_LINE")
  end)
end)

Ext.RegisterConsoleCommand("bg3ai_debug_text", function(cmd, ...)
  local text = joinArgs(...)
  if text == "" then
    text = "BG3AI debug text above host"
  end

  local host = getHost()
  if host == nil then
    return
  end

  safeCall("DebugText", function()
    return Osi.DebugText(host, text)
  end)
end)

Ext.RegisterConsoleCommand("bg3ai_say_dialog", function(cmd, name, ...)
  local key, entry = getKnownDialog(name)
  if entry == nil then
    return
  end

  local text = joinArgs(...)
  if text == "" then
    text = "BG3AI StartDialog test"
  end

  local host = getHost()
  if host == nil then
    return
  end

  updateKnownDialogText(entry, text)

  local n = getNullGuid()
  local resource = entry.DialogResource or entry.DialogUUID
  safeCall("StartDialog_Internal " .. key, function()
    return Osi.StartDialog_Internal(resource, 0, host, n, n, n, n, n, 0)
  end)
end)

Ext.RegisterConsoleCommand("bg3ai_say_behavior", function(cmd, name, ...)
  local key, entry = getKnownDialog(name)
  if entry == nil then
    return
  end

  local text = joinArgs(...)
  if text == "" then
    text = "BG3AI StartBehaviorDialog test"
  end

  local host = getHost()
  if host == nil then
    return
  end

  updateKnownDialogText(entry, text)

  local n = getNullGuid()
  local resource = entry.DialogResource or entry.DialogUUID
  safeCall("StartBehaviorDialog_Internal " .. key, function()
    return Osi.StartBehaviorDialog_Internal(resource, 0, host, n, n, n, n, n, n, n, n)
  end)
end)

Ext.RegisterConsoleCommand("bg3ai_say_auto", function(cmd, name, ...)
  local key, entry = getKnownDialog(name)
  if entry == nil then
    return
  end

  local text = joinArgs(...)
  if text == "" then
    text = "BG3AI auto speech test"
  end

  local host = getHost()
  if host == nil then
    return
  end

  updateKnownDialogText(entry, text)

  local n = getNullGuid()
  local resource = entry.DialogResource or entry.DialogUUID
  local behaviorSuccess = safeCall("StartBehaviorDialog_Internal " .. key, function()
    return Osi.StartBehaviorDialog_Internal(resource, 0, host, n, n, n, n, n, n, n, n)
  end)

  if behaviorSuccess == 1 or behaviorSuccess == true then
    return
  end

  safeCall("StartDialog_Internal " .. key, function()
    return Osi.StartDialog_Internal(resource, 0, host, n, n, n, n, n, 0)
  end)
end)

Ext.RegisterConsoleCommand("bg3ai_say_candidates", function(cmd, name, ...)
  local key, entry = getKnownDialog(name)
  if entry == nil then
    return
  end

  local text = joinArgs(...)
  if text == "" then
    text = "BG3AI candidate speech test"
  end

  local host = getHost()
  if host == nil then
    return
  end

  updateKnownDialogText(entry, text)

  local n = getNullGuid()
  for _, candidate in ipairs(getDialogResourceCandidates(entry)) do
    _P("[BG3AI] Trying candidate: " .. tostring(candidate))

    local behaviorSuccess = safeCall("StartBehaviorDialog_Internal " .. key, function()
      return Osi.StartBehaviorDialog_Internal(candidate, 0, host, n, n, n, n, n, n, n, n)
    end)

    if behaviorSuccess == 1 or behaviorSuccess == true then
      return
    end

    local dialogSuccess = safeCall("StartDialog_Internal " .. key, function()
      return Osi.StartDialog_Internal(candidate, 0, host, n, n, n, n, n, 0)
    end)

    if dialogSuccess == 1 or dialogSuccess == true then
      return
    end
  end
end)

Ext.RegisterConsoleCommand("bg3ai_say_candidates_as", function(cmd, name, speakerMode, ...)
  local key, entry = getKnownDialog(name)
  if entry == nil then
    return
  end

  local text = joinArgs(...)
  if text == "" then
    text = "BG3AI candidate speech test"
  end

  local speaker = getSpeaker(speakerMode)
  if speaker == nil then
    return
  end

  updateKnownDialogText(entry, text)

  local n = getNullGuid()
  for _, candidate in ipairs(getDialogResourceCandidates(entry)) do
    _P("[BG3AI] Trying candidate as " .. tostring(speakerMode) .. ": " .. tostring(candidate))

    local behaviorSuccess = safeCall("StartBehaviorDialog_Internal " .. key, function()
      return Osi.StartBehaviorDialog_Internal(candidate, 0, speaker, n, n, n, n, n, n, n, n)
    end)

    if behaviorSuccess == 1 or behaviorSuccess == true then
      return
    end

    local dialogSuccess = safeCall("StartDialog_Internal " .. key, function()
      return Osi.StartDialog_Internal(candidate, 0, speaker, n, n, n, n, n, 0)
    end)

    if dialogSuccess == 1 or dialogSuccess == true then
      return
    end
  end
end)

Ext.RegisterConsoleCommand("bg3ai_probe_all_dialogs", function()
  local dialogs = getConfig().KnownDialogs or {}
  for key, entry in pairs(dialogs) do
    _P("[BG3AI] ==== " .. tostring(key) .. " ====")
    for _, candidate in ipairs(getDialogResourceCandidates(entry)) do
      _P("[BG3AI] Candidate resource: " .. tostring(candidate))
      safeCall("DialogSpeakerHasLines slot0", function()
        return Osi.DialogSpeakerHasLines(candidate, 0)
      end)
    end
  end
end)

Ext.RegisterConsoleCommand("bg3ai_say_all_known", function(cmd, ...)
  local text = joinArgs(...)
  if text == "" then
    text = "BG3AI all known speech test"
  end

  local dialogs = getConfig().KnownDialogs or {}
  for key, _ in pairs(dialogs) do
    _P("[BG3AI] ==== trying " .. tostring(key) .. " ====")
    local _, entry = getKnownDialog(key)
    if entry ~= nil then
      local host = getHost()
      if host ~= nil then
        updateKnownDialogText(entry, text .. " (" .. tostring(key) .. ")")
        local n = getNullGuid()
        for _, candidate in ipairs(getDialogResourceCandidates(entry)) do
          _P("[BG3AI] Trying candidate: " .. tostring(candidate))
          local success = safeCall("StartDialog_Internal " .. key, function()
            return Osi.StartDialog_Internal(candidate, 0, host, n, n, n, n, n, 0)
          end)
          if success == 1 or success == true then
            return
          end
        end
      end
    end
  end
end)

Ext.RegisterConsoleCommand("bg3ai_get_dialog", function()
  local host = getHost()
  if host == nil then
    return
  end

  safeCall("SpeakerGetDialog allowAutomated=0", function()
    return Osi.SpeakerGetDialog(host, 0)
  end)

  safeCall("SpeakerGetDialog allowAutomated=1", function()
    return Osi.SpeakerGetDialog(host, 1)
  end)
end)

Ext.RegisterConsoleCommand("bg3ai_stop_dialog", function()
  local host = getHost()
  if host == nil then
    return
  end

  safeCall("DialogRequestSmoothStop", function()
    return Osi.DialogRequestSmoothStop(host)
  end)

  safeCall("DialogRequestStop", function()
    return Osi.DialogRequestStop(host)
  end)
end)

log("registered console commands")
