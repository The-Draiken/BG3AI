BG3AI = BG3AI or {}
BG3AI.ClientManualSpeech = BG3AI.ClientManualSpeech or {}

local ManualSpeech = BG3AI.ClientManualSpeech
local unpackResults = table.unpack or unpack
local setWidgetText

ManualSpeech.State = ManualSpeech.State or {
  Open = false,
  Hotkey = "",
  Thoughts = "",
  Speech = "",
  Whisper = "",
  Status = "Press configured keys to open BG3AI manual speech.",
  SelectedLabel = "Unknown",
  SelectedSpeakerGuid = "",
  SelectedDisplayName = "",
  LastRequestId = "",
  LastSubmitKey = "",
  LastSubmitAt = 0,
  Submitting = false,
  LastReply = nil,
  InputEvents = {},
  InputProbe = {},
  ImGuiFailed = false,
  ImGuiInputFailed = false
}

local function log(message)
  BG3AI.DebugLog("ClientManualSpeech", message)
end

local function exists(value)
  return type(value) ~= "nil"
end

local function safeGet(object, fieldName)
  if not exists(object) then
    return false, nil
  end

  return pcall(function()
    return object[fieldName]
  end)
end

local function safeSet(object, fieldName, value)
  if not exists(object) then
    return false
  end

  return pcall(function()
    object[fieldName] = value
  end)
end

local function readTextValue(value)
  if type(value) == "string" or type(value) == "number" then
    return tostring(value)
  end
  if exists(value) then
    for _, fieldName in ipairs({"Text", "Value", "Input"}) do
      local ok, fieldValue = safeGet(value, fieldName)
      if ok and (type(fieldValue) == "string" or type(fieldValue) == "number") then
        return tostring(fieldValue)
      end
    end
  end
  return nil
end

local function readWidgetText(widget, fallback)
  local value = readTextValue(widget)
  if value ~= nil then
    return value
  end
  return tostring(fallback or "")
end

local function safeCallMethod(object, methodName, ...)
  if not exists(object) then
    return false, nil
  end

  local ok, method = safeGet(object, methodName)
  if not ok or type(method) ~= "function" then
    return false, method
  end

  local args = {...}
  local result = {pcall(function()
    return method(object, unpackResults(args))
  end)}

  if result[1] then
    return true, unpackResults(result, 2)
  end

  result = {pcall(function()
    return method(unpackResults(args))
  end)}

  if result[1] then
    return true, unpackResults(result, 2)
  end

  return false, result[2]
end

local function getConfig()
  return BG3AI and BG3AI.Config or {}
end

local function nowText()
  return tostring(Ext.Timer.MonotonicTime())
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

  return '{"type":"client_manual_speech_probe","json_stringify_failed":true}'
end

local function readField(value, fieldName)
  local ok, fieldValue = safeGet(value, fieldName)
  if ok then
    return fieldValue
  end

  return nil
end

local function safeDump(value)
  if Ext.DumpExport == nil then
    return nil
  end

  local ok, dumped = pcall(function()
    return Ext.DumpExport(value)
  end)

  if ok and dumped ~= nil then
    dumped = tostring(dumped)
    if string.len(dumped) > 4000 then
      return string.sub(dumped, 1, 4000) .. "...<truncated>"
    end
    return dumped
  end

  return nil
end

local function outPath(fileName)
  local config = getConfig()
  return (config.BridgeOut or "BG3AIApp/Out") .. "/" .. tostring(fileName)
end

local function writeProbe()
  local imgui = Ext.IMGUI or Ext.ImGui or Ext.Imgui
  local payload = {
    type = "client_manual_speech_probe",
    timestamp = nowText(),
    status = ManualSpeech.State.Status,
    input_events = ManualSpeech.State.InputEvents,
    input_probe = ManualSpeech.State.InputProbe,
    has_ext_ui = Ext.UI ~= nil,
    has_ext_imgui = imgui ~= nil,
    has_manual_speech_channel = BG3AI.Channels ~= nil and BG3AI.Channels.ManualSpeech ~= nil,
    selected_label = ManualSpeech.State.SelectedLabel,
    selected_speaker_guid = ManualSpeech.State.SelectedSpeakerGuid,
    selected_display_name = ManualSpeech.State.SelectedDisplayName,
    current_thoughts = ManualSpeech.State.Thoughts,
    current_speech = ManualSpeech.State.Speech,
    last_reply = ManualSpeech.State.LastReply,
    imgui_api_probe = ManualSpeech.State.ImGuiApiProbe,
    window_api_probe = ManualSpeech.State.WindowApiProbe,
    window_build_probe = ManualSpeech.State.WindowBuildProbe
  }

  local ok = Ext.IO.SaveFile(outPath("client_manual_speech_probe.json"), stringify(payload))
  log("wrote client probe success=" .. tostring(ok))
end

local function shallowEventProbe(event)
  local probe = {}
  if type(event) ~= "table" then
    probe = {
      event_type = type(event),
      value = tostring(event)
    }

    local fields = {
      "Key",
      "KeyName",
      "KeyCode",
      "InputId",
      "Input",
      "Action",
      "Event",
      "EventId",
      "Button",
      "Binding",
      "Name",
      "Pressed",
      "Down",
      "Released",
      "Repeat",
      "Character",
      "ScanCode",
      "Scan",
      "VirtualKey",
      "VkCode"
    }

    for _, fieldName in ipairs(fields) do
      local fieldValue = readField(event, fieldName)
      if fieldValue ~= nil then
        probe[fieldName] = tostring(fieldValue)
      end
    end

    probe.dump = safeDump(event)
    return probe
  end

  for key, value in pairs(event) do
    local valueType = type(value)
    if valueType == "string" or valueType == "number" or valueType == "boolean" then
      probe[tostring(key)] = value
    else
      probe[tostring(key)] = valueType .. ":" .. tostring(value)
    end
  end

  return probe
end

local function keyFromValue(value, fieldName)
  if value == nil then
    return nil
  end

  local text = string.lower(tostring(value))
  local field = string.lower(tostring(fieldName or ""))
  if text == "f1"
    or text == "112"
    or text == "290"
    or text == "572"
    or text == "1073741882"
    or string.find(text, "selectcharacter1", 1, true) then
    return "F1"
  end
  if text == "f2"
    or text == "113"
    or text == "291"
    or text == "573"
    or text == "1073741883"
    or string.find(text, "selectcharacter2", 1, true) then
    return "F2"
  end
  if text == "f3"
    or text == "114"
    or text == "292"
    or text == "574"
    or text == "1073741884"
    or string.find(text, "selectcharacter3", 1, true) then
    return "F3"
  end
  if text == "f4"
    or text == "115"
    or text == "293"
    or text == "575"
    or text == "1073741885"
    or string.find(text, "selectcharacter4", 1, true) then
    return "F4"
  end

  if string.find(field, "scan", 1, true) then
    if text == "58" then return "F1" end
    if text == "59" then return "F2" end
    if text == "60" then return "F3" end
    if text == "61" then return "F4" end
  end

  if string.find(field, "direct", 1, true) or string.find(field, "dik", 1, true) then
    if text == "59" then return "F1" end
    if text == "60" then return "F2" end
    if text == "61" then return "F3" end
    if text == "62" then return "F4" end
  end

  if text == "escape" or text == "esc" or text == "27" then
    return "Escape"
  end

  return nil
end

local function extractKey(event)
  local keys = {
    "Key",
    "KeyName",
    "KeyCode",
    "InputId",
    "Input",
    "Action",
    "Event",
    "EventId",
    "Button",
    "Binding",
    "Name"
  }

  for _, fieldName in ipairs(keys) do
    local value = nil
    if type(event) == "table" then
      value = event[fieldName]
    else
      value = readField(event, fieldName)
    end

    local key = keyFromValue(value, fieldName)
    if key ~= nil then
      return key
    end
  end

  if type(event) == "table" then
    for fieldName, value in pairs(event) do
      local key = keyFromValue(value, fieldName)
      if key ~= nil then
        return key
      end
    end
  end

  return keyFromValue(event)
end

local function readBooleanField(event, fieldName)
  local value = nil
  if type(event) == "table" then
    value = event[fieldName]
  else
    value = readField(event, fieldName)
  end

  if value == nil then
    return nil
  end

  if value == true or value == 1 then
    return true
  end

  if value == false or value == 0 then
    return false
  end

  local text = string.lower(tostring(value))
  if text == "true" or text == "pressed" or text == "down" then
    return true
  end
  if text == "false" or text == "released" or text == "up" then
    return false
  end

  return nil
end

local function isPressed(event)
  local pressed = readBooleanField(event, "Pressed")
  if pressed ~= nil then
    return pressed
  end

  local down = readBooleanField(event, "Down")
  if down ~= nil then
    return down
  end

  local released = readBooleanField(event, "Released")
  if released ~= nil then
    return not released
  end

  local eventKind = nil
  if type(event) == "table" then
    eventKind = event.Event
  else
    eventKind = readField(event, "Event")
  end
  if eventKind ~= nil then
    local text = string.lower(tostring(eventKind))
    if string.find(text, "release", 1, true) or string.find(text, "up", 1, true) then
      return false
    end
  end

  return true
end

function ManualSpeech.ClearWindowRefs(destroy)
  local state = ManualSpeech.State

  if destroy then
    safeCallMethod(state.Window, "Destroy")
    safeCallMethod(state.Window, "Close")
  else
    safeSet(state.Window, "Open", false)
    safeSet(state.Window, "Visible", false)
  end

  state.Window = nil
  state.TitleWidget = nil
  state.SelectedWidget = nil
  state.StatusWidget = nil
  state.ThoughtsInput = nil
  state.SpeechInput = nil
  state.WhisperInput = nil
  state.SendButton = nil
  state.CancelButton = nil
end

function ManualSpeech.SetStatus(message)
  local state = ManualSpeech.State
  state.Status = tostring(message or "")

  if exists(state.StatusWidget) then
    local textOk = safeSet(state.StatusWidget, "Text", state.Status)
    local labelOk = safeSet(state.StatusWidget, "Label", state.Status)
    if not textOk and not labelOk then
      state.StatusWidget = nil
    end
  end
end

function ManualSpeech.SetSelectedLabel(label)
  local state = ManualSpeech.State
  state.SelectedLabel = tostring(label or "Unknown")
  setWidgetText(state.SelectedWidget, "Selected: " .. state.SelectedLabel)
end

function ManualSpeech.RequestSelectedCharacter()
  local state = ManualSpeech.State

  if type(BG3AI.Channels) == "nil" or type(BG3AI.Channels.ManualSpeech) == "nil" then
    ManualSpeech.SetSelectedLabel("Unknown")
    log("manual speech channel is not available for selected character lookup")
    writeProbe()
    return
  end

  local requestId = "client-speaker-" .. nowText()
  local payload = {
    type = "resolve_manual_speaker",
    request_id = requestId,
    hotkey = state.Hotkey,
    speaker_mode = "selected"
  }

  local ok, err = pcall(function()
    BG3AI.Channels.ManualSpeech:RequestToServer(payload, function(reply)
      state.LastSpeakerReply = reply
      if reply ~= nil and reply.success == true then
        state.SelectedSpeakerGuid = tostring(reply.speaker_guid or "")
        state.SelectedDisplayName = tostring(reply.speaker_display_name or "")
        if state.SelectedDisplayName ~= "" then
          ManualSpeech.SetSelectedLabel(state.SelectedDisplayName)
        elseif state.SelectedSpeakerGuid ~= "" then
          ManualSpeech.SetSelectedLabel(state.SelectedSpeakerGuid)
        else
          ManualSpeech.SetSelectedLabel("Unknown")
        end
      else
        local errorText = "unknown_error"
        if reply ~= nil and reply.error ~= nil then
          errorText = tostring(reply.error)
        end
        log("selected character lookup failed: " .. errorText)
        ManualSpeech.SetSelectedLabel("Unknown")
      end

      writeProbe()
    end)
  end)

  if not ok then
    log("selected character lookup request failed: " .. tostring(err))
    ManualSpeech.SetSelectedLabel("Unknown")
    writeProbe()
  end
end

function ManualSpeech.Submit()
  local state = ManualSpeech.State
  if exists(state.ThoughtsInput) then
    local value = readWidgetText(state.ThoughtsInput, state.Thoughts)
    if value ~= "" or state.Thoughts == "" then
      state.Thoughts = value
    end
  end
  if exists(state.SpeechInput) then
    local value = readWidgetText(state.SpeechInput, state.Speech)
    if value ~= "" or state.Speech == "" then
      state.Speech = value
    end
  end
  state.Whisper = tostring(state.Whisper or "")
  if exists(state.WhisperInput) then
    local value = readWidgetText(state.WhisperInput, state.Whisper)
    if value ~= "" or state.Whisper == "" then
      state.Whisper = value
    end
  end

  log("submit captured thoughts_chars=" .. tostring(string.len(state.Thoughts))
    .. " speech_chars=" .. tostring(string.len(state.Speech))
    .. " whisper_chars=" .. tostring(string.len(state.Whisper)))

  local speechText = (state.Speech or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local whisperText = (state.Whisper or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if speechText ~= "" and whisperText ~= "" then
    ManualSpeech.SetStatus("Use either Speech or Whisper, not both. One send is one line.")
    log("manual speech submit ignored: both speech and whisper filled")
    return
  end
  local whispering = whisperText ~= ""

  if state.Thoughts == "" and state.Speech == "" and not whispering then
    ManualSpeech.SetStatus("Enter thoughts, speech or a whisper before sending.")
    log("manual speech submit ignored: empty thoughts and speech")
    return
  end

  if type(BG3AI.Channels) == "nil" or type(BG3AI.Channels.ManualSpeech) == "nil" then
    ManualSpeech.SetStatus("Manual speech channel is not available.")
    log("manual speech channel is not available")
    writeProbe()
    return
  end

  local now = Ext.Timer.MonotonicTime()
  local submitKey = tostring(state.Hotkey or "") .. "|"
    .. tostring(state.SelectedSpeakerGuid or "") .. "|"
    .. tostring(state.Thoughts or "") .. "|"
    .. tostring(state.Speech or "") .. "|"
    .. tostring(state.Whisper or "")
  if state.Submitting == true and state.LastSubmitAt ~= nil and now - state.LastSubmitAt < 10000 then
    ManualSpeech.SetStatus("Sending manual speech...")
    log("manual speech submit ignored: request already in flight")
    return
  end
  if state.LastSubmitKey == submitKey and state.LastSubmitAt ~= nil and now - state.LastSubmitAt < 1500 then
    ManualSpeech.SetStatus("Duplicate send ignored.")
    log("manual speech submit ignored: duplicate content debounce")
    return
  end

  local requestId = "client-manual-" .. nowText()
  state.LastRequestId = requestId
  state.LastSubmitKey = submitKey
  state.LastSubmitAt = now
  state.Submitting = true
  ManualSpeech.SetStatus("Sending manual speech...")

  local payload = {
    type = "manual_speech",
    request_id = requestId,
    hotkey = state.Hotkey,
    speaker_mode = "selected",
    thoughts = state.Thoughts,
    speech = whispering and state.Whisper or state.Speech,
    whisper = whispering,
    radius = 25.0
  }

  local ok, err = pcall(function()
    BG3AI.Channels.ManualSpeech:RequestToServer(payload, function(reply)
      state.Submitting = false
      state.LastReply = reply
      if reply ~= nil and reply.success == true then
        if reply.duplicate_suppressed == true or reply.overhead_duplicate_suppressed == true then
          ManualSpeech.SetStatus("Duplicate send ignored.")
        elseif reply.overhead_spoken == true and whispering then
          ManualSpeech.SetStatus("Whispered. Only characters within 3 m can hear it.")
        elseif reply.overhead_spoken == true then
          ManualSpeech.SetStatus("Sent. Bridge written and speech appeared overhead.")
        else
          ManualSpeech.SetStatus("Sent to bridge. No overhead speech was requested.")
        end
        state.Open = false
        state.Thoughts = ""
        state.Speech = ""
        state.Whisper = ""
        safeSet(state.Window, "Open", false)
        safeSet(state.Window, "Visible", false)
      else
        local errorText = "unknown_error"
        if reply ~= nil and reply.error ~= nil then
          errorText = tostring(reply.error)
        end
        log("manual speech failed: " .. errorText)
        ManualSpeech.SetStatus("Manual speech failed: " .. errorText)
      end
      writeProbe()
    end)
  end)

  if not ok then
    state.Submitting = false
    log("manual speech request failed: " .. tostring(err))
    ManualSpeech.SetStatus("Manual speech request failed: " .. tostring(err))
    writeProbe()
  end
end

function ManualSpeech.Close()
  ManualSpeech.State.Open = false
  ManualSpeech.SetStatus("Closed.")
  safeSet(ManualSpeech.State.Window, "Open", false)
  safeSet(ManualSpeech.State.Window, "Visible", false)
end

function ManualSpeech.Open(hotkey)
  local state = ManualSpeech.State
  local window = ManualSpeech.EnsureWindow()
  if not exists(window) then
    state.Open = false
    writeProbe()
    return
  end

  state.Open = true
  state.Hotkey = tostring(hotkey or "")
  state.Thoughts = ""
  state.Speech = ""
  state.Whisper = ""
  state.SelectedLabel = "Resolving..."
  state.SelectedSpeakerGuid = ""
  state.SelectedDisplayName = ""
  ManualSpeech.SetStatus("Speak UI opened.")

  safeSet(state.Window, "Open", true)
  safeSet(state.Window, "Visible", true)
  ManualSpeech.SetSelectedLabel(state.SelectedLabel)
  safeSet(state.ThoughtsInput, "Text", "")
  safeSet(state.SpeechInput, "Text", "")
  safeSet(state.WhisperInput, "Text", "")

  -- Focus the appropriate input based on the hotkey action
  if hotkey == "Thoughts" and exists(state.ThoughtsInput) then
    safeCallMethod(state.ThoughtsInput, "SetFocus")
    safeCallMethod(state.ThoughtsInput, "Focus")
    safeSet(state.ThoughtsInput, "Focused", true)
  elseif hotkey == "Speech" and exists(state.SpeechInput) then
    safeCallMethod(state.SpeechInput, "SetFocus")
    safeCallMethod(state.SpeechInput, "Focus")
    safeSet(state.SpeechInput, "Focused", true)
  end

  ManualSpeech.RequestSelectedCharacter()
  writeProbe()
end

local function scheduleOpen(hotkey)
  local delay = getConfig().ManualSpeechOpenDelayMs or 150
  Ext.Timer.WaitForRealtime(delay, function()
    ManualSpeech.Open(hotkey)
  end)
end

local function handleInputEvent(eventName, event)
  local state = ManualSpeech.State

  if #state.InputProbe < 12 then
    table.insert(state.InputProbe, {
      event = eventName,
      payload = shallowEventProbe(event)
    })
    writeProbe()
  end

  if not isPressed(event) then
    return
  end

  local mcm = BG3AI.MCMClient

  if mcm and mcm.IsKeyboardDisabled(event) then
    pcall(function() event:PreventAction() end)
    return
  end

  local key = extractKey(event)
  if key == nil then
    return
  end

  if key == "Escape" and state.Open then
    ManualSpeech.Close()
    return
  end

  if mcm then
    local now = Ext.Timer.MonotonicTime()
    local debounce = 500

    if state.Open and mcm.IsActionKeyboardPressed(event, "Send") then
      if state.LastHotkey == "Send" and state.LastHotkeyAt ~= nil and now - state.LastHotkeyAt < debounce then
        return
      end
      state.LastHotkey = "Send"
      state.LastHotkeyAt = now
      log("detected Send action; submitting manual speech")
      ManualSpeech.Submit()
      if mcm.IsKeyboardOverride("Send") then
        pcall(function() event:PreventAction() end)
      end
      return
    end

    if mcm.IsActionKeyboardPressed(event, "OpenClose") then
      if state.LastHotkey == "OpenClose" and state.LastHotkeyAt ~= nil and now - state.LastHotkeyAt < debounce then
        return
      end
      state.LastHotkey = "OpenClose"
      state.LastHotkeyAt = now
      log("detected OpenClose action; toggling manual speech")
      if state.Open then
        ManualSpeech.Close()
      else
        scheduleOpen("OpenClose")
      end
      if mcm.IsKeyboardOverride("OpenClose") then
        pcall(function() event:PreventAction() end)
      end
      return
    end

    if mcm.IsActionKeyboardPressed(event, "Thoughts") then
      if state.LastHotkey == "Thoughts" and state.LastHotkeyAt ~= nil and now - state.LastHotkeyAt < debounce then
        return
      end
      state.LastHotkey = "Thoughts"
      state.LastHotkeyAt = now
      log("detected Thoughts action; opening manual speech focused on Thoughts")
      if state.Open then
        if exists(state.ThoughtsInput) then
          pcall(function() state.ThoughtsInput:SetFocus() end)
          pcall(function() state.ThoughtsInput.Focused = true end)
        end
      else
        scheduleOpen("Thoughts")
      end
      if mcm.IsKeyboardOverride("Thoughts") then
        pcall(function() event:PreventAction() end)
      end
      return
    end

    if mcm.IsActionKeyboardPressed(event, "Speech") then
      if state.LastHotkey == "Speech" and state.LastHotkeyAt ~= nil and now - state.LastHotkeyAt < debounce then
        return
      end
      state.LastHotkey = "Speech"
      state.LastHotkeyAt = now
      log("detected Speech action; opening manual speech focused on Speech")
      if state.Open then
        if exists(state.SpeechInput) then
          pcall(function() state.SpeechInput:SetFocus() end)
          pcall(function() state.SpeechInput.Focused = true end)
        end
      else
        scheduleOpen("Speech")
      end
      if mcm.IsKeyboardOverride("Speech") then
        pcall(function() event:PreventAction() end)
      end
      return
    end
  end

  if key ~= "F1" and key ~= "F2" and key ~= "F3" and key ~= "F4" then
    return
  end

  if state.Open then
    ManualSpeech.Close()
    return
  end

  local now = Ext.Timer.MonotonicTime()
  if state.LastHotkey == key and state.LastHotkeyAt ~= nil and now - state.LastHotkeyAt < 500 then
    return
  end

  state.LastHotkey = key
  state.LastHotkeyAt = now
  log("detected " .. key .. "; opening manual speech")
  scheduleOpen(key)
end

local function handleControllerInputEvent(eventName, event)
  local state = ManualSpeech.State
  local mcm = BG3AI.MCMClient
  if not mcm then
    return
  end

  if eventName == "ControllerButtonInput" then
    mcm.OnControllerButtonInput(event)
  elseif eventName == "ControllerAxisInput" then
    mcm.OnControllerAxisInput(event)
  end

  if eventName == "ControllerButtonInput" then
    local pressed = event.Pressed
    if pressed ~= true then
      return
    end
  end

  if eventName == "ControllerAxisInput" then
    local axis = tostring(event.Axis or "")
    if axis ~= "TriggerLeft" and axis ~= "TriggerRight" then
      return
    end
  end

  local button = ""
  if eventName == "ControllerButtonInput" then
    button = tostring(event.Button or "")
  elseif eventName == "ControllerAxisInput" then
    button = tostring(event.Axis or "")
  end
  if button ~= "" and mcm.IsControllerDisabled(button) then
    pcall(function() event:PreventAction() end)
    return
  end

  local now = Ext.Timer.MonotonicTime()
  local debounce = 500

  if state.Open and mcm.IsActionControllerPressed("Send") then
    if state.LastHotkey == "CtrlSend" and state.LastHotkeyAt ~= nil and now - state.LastHotkeyAt < debounce then
      return
    end
    state.LastHotkey = "CtrlSend"
    state.LastHotkeyAt = now
    log("detected controller Send action; submitting manual speech")
    ManualSpeech.Submit()
    if mcm.IsControllerOverride("Send") then
      pcall(function() event:PreventAction() end)
    end
    return
  end

  if mcm.IsActionControllerPressed("OpenClose") then
    if state.LastHotkey == "CtrlOpenClose" and state.LastHotkeyAt ~= nil and now - state.LastHotkeyAt < debounce then
      return
    end
    state.LastHotkey = "CtrlOpenClose"
    state.LastHotkeyAt = now
    log("detected controller OpenClose action; toggling manual speech")
    if state.Open then
      ManualSpeech.Close()
    else
      scheduleOpen("CtrlOpenClose")
    end
    if mcm.IsControllerOverride("OpenClose") then
      pcall(function() event:PreventAction() end)
    end
    return
  end

  if mcm.IsActionControllerPressed("Thoughts") then
    if state.LastHotkey == "CtrlThoughts" and state.LastHotkeyAt ~= nil and now - state.LastHotkeyAt < debounce then
      return
    end
    state.LastHotkey = "CtrlThoughts"
    state.LastHotkeyAt = now
    log("detected controller Thoughts action; opening manual speech focused on Thoughts")
    if state.Open then
      if exists(state.ThoughtsInput) then
        pcall(function() state.ThoughtsInput:SetFocus() end)
        pcall(function() state.ThoughtsInput.Focused = true end)
      end
    else
      scheduleOpen("CtrlThoughts")
    end
    if mcm.IsControllerOverride("Thoughts") then
      pcall(function() event:PreventAction() end)
    end
    return
  end

  if mcm.IsActionControllerPressed("Speech") then
    if state.LastHotkey == "CtrlSpeech" and state.LastHotkeyAt ~= nil and now - state.LastHotkeyAt < debounce then
      return
    end
    state.LastHotkey = "CtrlSpeech"
    state.LastHotkeyAt = now
    log("detected controller Speech action; opening manual speech focused on Speech")
    if state.Open then
      if exists(state.SpeechInput) then
        pcall(function() state.SpeechInput:SetFocus() end)
        pcall(function() state.SpeechInput.Focused = true end)
      end
    else
      scheduleOpen("CtrlSpeech")
    end
    if mcm.IsControllerOverride("Speech") then
      pcall(function() event:PreventAction() end)
    end
    return
  end
end

local function subscribeInputEvents()
  local candidates = {
    "KeyInput"
  }

  for _, eventName in ipairs(candidates) do
    local event = Ext.Events[eventName]
    if event ~= nil and event.Subscribe ~= nil then
      local ok, err = pcall(function()
        event:Subscribe(function(payload)
          handleInputEvent(eventName, payload)
        end)
      end)

      table.insert(ManualSpeech.State.InputEvents, {
        name = eventName,
        subscribed = ok == true,
        error = ok and nil or tostring(err)
      })
    end
  end

  -- Subscribe to controller events if available
  local controllerCandidates = {
    "ControllerButtonInput",
    "ControllerAxisInput"
  }

  for _, eventName in ipairs(controllerCandidates) do
    local event = Ext.Events[eventName]
    if event ~= nil and event.Subscribe ~= nil then
      local ok, err = pcall(function()
        event:Subscribe(function(payload)
          handleControllerInputEvent(eventName, payload)
        end)
      end)

      table.insert(ManualSpeech.State.InputEvents, {
        name = eventName,
        subscribed = ok == true,
        error = ok and nil or tostring(err)
      })
    end
  end

  if #ManualSpeech.State.InputEvents == 0 then
    ManualSpeech.SetStatus("No key input event was exposed by this Script Extender build.")
  end

  writeProbe()
end

local function subscribeLifecycleEvents()
  local candidates = {
    "SessionLoading",
    "ResetCompleted"
  }

  for _, eventName in ipairs(candidates) do
    local event = Ext.Events[eventName]
    if exists(event) and exists(event.Subscribe) then
      pcall(function()
        event:Subscribe(function()
          log("clearing manual speech UI refs on " .. eventName)
          ManualSpeech.ClearWindowRefs(true)
        end)
      end)
    end
  end
end

local function getImGui()
  return Ext.IMGUI or Ext.ImGui or Ext.Imgui
end

local function widgetMethod(widget, methodName, ...)
  if not exists(widget) then
    return nil
  end

  local ok, method = safeGet(widget, methodName)
  if not ok or type(method) ~= "function" then
    return nil
  end

  local args = {...}
  local result = {pcall(function()
    return method(widget, unpackResults(args))
  end)}

  if result[1] then
    return unpackResults(result, 2)
  end

  result = {pcall(function()
    return method(unpackResults(args))
  end)}

  if result[1] then
    return unpackResults(result, 2)
  end

  return nil
end

local function probeWidgetApi(widget, limit)
  local api = {}
  if not exists(widget) then
    return api
  end

  local ok = pcall(function()
    for key, value in pairs(widget) do
      local valueType = type(value)
      if valueType == "function" then
        table.insert(api, tostring(key))
      elseif valueType == "string" or valueType == "number" or valueType == "boolean" then
        table.insert(api, tostring(key) .. "=" .. tostring(value))
      else
        table.insert(api, tostring(key) .. ":" .. valueType)
      end
      if #api >= (limit or 80) then
        break
      end
    end
  end)

  if ok then
    table.sort(api)
  else
    table.insert(api, "pairs_failed")
  end

  local dumped = safeDump(widget)
  if dumped ~= nil then
    table.insert(api, "dump=" .. dumped)
  end

  return api
end

setWidgetText = function(widget, text)
  if not exists(widget) then
    return
  end

  safeSet(widget, "Text", text)
  safeSet(widget, "Label", text)
end

local function addWidget(window, methodNames, ...)
  for _, methodName in ipairs(methodNames) do
    local widget = widgetMethod(window, methodName, ...)
    if exists(widget) then
      return widget, methodName
    end
  end

  return nil, nil
end

local function wireInput(widget, targetField)
  if not exists(widget) then
    return
  end

  local handler = function(...)
    local args = {...}
    local captured = nil
    for _, input in ipairs(args) do
      local value = readTextValue(input)
      if value ~= nil then
        captured = value
      end
    end
    if captured == nil then
      captured = readWidgetText(widget, ManualSpeech.State[targetField])
    end
    if captured ~= nil then
      ManualSpeech.State[targetField] = tostring(captured)
    end
  end

  safeSet(widget, "OnChange", handler)
  safeSet(widget, "OnTextChanged", handler)
  safeSet(widget, "OnDeactivate", handler)
end

local function wireButton(widget, callback)
  if not exists(widget) then
    return
  end

  safeSet(widget, "OnClick", callback)
  safeSet(widget, "OnActivate", callback)
  safeSet(widget, "Clicked", callback)
end

function ManualSpeech.EnsureWindow()
  local state = ManualSpeech.State
  if exists(state.Window) then
    local ok = safeSet(state.Window, "Open", state.Open == true)
    if ok then
      return state.Window
    end

    log("discarding expired manual speech window")
    ManualSpeech.ClearWindowRefs(false)
  end

  local imgui = getImGui()
  if not exists(imgui) or type(imgui.NewWindow) == "nil" then
    ManualSpeech.SetStatus("Ext.IMGUI.NewWindow is not available.")
    return nil
  end

  local ok, windowOrError = pcall(function()
    return imgui.NewWindow("Speak")
  end)

  if not ok or not exists(windowOrError) then
    ManualSpeech.SetStatus("Failed to create BG3AI manual speech window.")
    log("NewWindow failed: " .. tostring(windowOrError))
    writeProbe()
    return nil
  end

  local window = windowOrError
  state.Window = window
  state.WindowApiProbe = probeWidgetApi(window, 120)

  pcall(function() window.ID = "BG3AI_ManualSpeech" end)
  pcall(function() window.Open = false end)
  pcall(function() window.Visible = false end)
  pcall(function() window.Closeable = true end)
  pcall(function() window.AlwaysAutoResize = false end)
  pcall(function() window.Size = {620, 540} end)

  state.TitleWidget = addWidget(window, {"AddText", "AddLabel"}, "Speak")
  state.SelectedWidget = addWidget(window, {"AddText", "AddLabel"}, "Selected: " .. state.SelectedLabel)
  state.StatusWidget = nil

  addWidget(window, {"AddSeparator"})
  addWidget(window, {"AddText", "AddLabel"}, "Thoughts")
  state.ThoughtsInput = addWidget(window, {
    "AddInputTextMultiline",
    "AddInputTextMultiLine",
    "AddInputText",
    "AddTextInput"
  }, "##BG3AIThoughts", "")

  addWidget(window, {"AddText", "AddLabel"}, "Speech")
  state.SpeechInput = addWidget(window, {
    "AddInputTextMultiline",
    "AddInputTextMultiLine",
    "AddInputText",
    "AddTextInput"
  }, "##BG3AISpeech", "")

  addWidget(window, {"AddText", "AddLabel"}, "Whisper (only characters within 3 m hear it)")
  state.WhisperInput = addWidget(window, {
    "AddInputTextMultiline",
    "AddInputTextMultiLine",
    "AddInputText",
    "AddTextInput"
  }, "##BG3AIWhisper", "")

  wireInput(state.ThoughtsInput, "Thoughts")
  wireInput(state.SpeechInput, "Speech")
  wireInput(state.WhisperInput, "Whisper")

  state.SendButton = addWidget(window, {"AddButton"}, "Send")
  state.CancelButton = addWidget(window, {"AddButton"}, "Cancel")

  wireButton(state.SendButton, function()
    ManualSpeech.Submit()
  end)
  wireButton(state.CancelButton, function()
    ManualSpeech.Close()
  end)

  state.WindowBuildProbe = {
    thoughts_input = exists(state.ThoughtsInput),
    speech_input = exists(state.SpeechInput),
    send_button = exists(state.SendButton),
    cancel_button = exists(state.CancelButton),
    thoughts_api = probeWidgetApi(state.ThoughtsInput, 80),
    speech_api = probeWidgetApi(state.SpeechInput, 80),
    send_api = probeWidgetApi(state.SendButton, 80)
  }

  writeProbe()
  return window
end

local function probeImGuiApi()
  local imgui = getImGui()
  if not exists(imgui) then
    return
  end

  local api = {}
  local ok = pcall(function()
    for key, value in pairs(imgui) do
      if type(value) == "function" then
        table.insert(api, tostring(key))
      end
      if #api >= 80 then
        break
      end
    end
  end)

  if ok then
    table.sort(api)
    ManualSpeech.State.ImGuiApiProbe = api
  else
    ManualSpeech.State.ImGuiApiProbe = {
      "pairs_failed"
    }
  end
end

probeImGuiApi()
subscribeLifecycleEvents()
subscribeInputEvents()
log("manual speech client loaded")
