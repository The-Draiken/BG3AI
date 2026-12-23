BG3AI = BG3AI or {}
BG3AI.MCMClient = BG3AI.MCMClient or {}

local MCMClient = BG3AI.MCMClient
local Config = BG3AI.Config or {}

local DefaultKeys = Config.ManualSpeechKeys or {
  OpenClose = { ScanCode = "F4", Modifier = "NONE" },
  Thoughts = { ScanCode = "F5", Modifier = "NONE" },
  Speech = { ScanCode = "F6", Modifier = "NONE" },
  Send = { ScanCode = "F7", Modifier = "NONE" }
}

local DefaultKeyOverride = Config.ManualSpeechKeyOverride or {
  OpenClose = false,
  Thoughts = false,
  Speech = false,
  Send = false
}

local DefaultController = Config.ManualSpeechController or {
  OpenClose = "",
  Thoughts = "",
  Speech = "",
  Send = ""
}

local DefaultControllerOverride = Config.ManualSpeechControllerOverride or {
  OpenClose = false,
  Thoughts = false,
  Speech = false,
  Send = false
}

MCMClient.Keys = {
  OpenClose = { ScanCode = DefaultKeys.OpenClose.ScanCode, Modifier = DefaultKeys.OpenClose.Modifier },
  Thoughts = { ScanCode = DefaultKeys.Thoughts.ScanCode, Modifier = DefaultKeys.Thoughts.Modifier },
  Speech = { ScanCode = DefaultKeys.Speech.ScanCode, Modifier = DefaultKeys.Speech.Modifier },
  Send = { ScanCode = DefaultKeys.Send.ScanCode, Modifier = DefaultKeys.Send.Modifier }
}

MCMClient.KeyOverride = {
  OpenClose = DefaultKeyOverride.OpenClose,
  Thoughts = DefaultKeyOverride.Thoughts,
  Speech = DefaultKeyOverride.Speech,
  Send = DefaultKeyOverride.Send
}

MCMClient.Controller = {
  OpenClose = DefaultController.OpenClose,
  Thoughts = DefaultController.Thoughts,
  Speech = DefaultController.Speech,
  Send = DefaultController.Send
}

MCMClient.ControllerOverride = {
  OpenClose = DefaultControllerOverride.OpenClose,
  Thoughts = DefaultControllerOverride.Thoughts,
  Speech = DefaultControllerOverride.Speech,
  Send = DefaultControllerOverride.Send
}

local DefaultDisabledKeys = Config.ManualSpeechDisabledKeys or {
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false }
}

local DefaultDisabledController = Config.ManualSpeechDisabledController or {
  { Button = "", Enabled = false },
  { Button = "", Enabled = false },
  { Button = "", Enabled = false },
  { Button = "", Enabled = false },
  { Button = "", Enabled = false }
}

MCMClient.DisabledKeys = {}
for i, default in ipairs(DefaultDisabledKeys) do
  MCMClient.DisabledKeys[i] = { ScanCode = default.ScanCode, Modifier = default.Modifier, Enabled = default.Enabled }
end

MCMClient.DisabledController = {}
for i, default in ipairs(DefaultDisabledController) do
  MCMClient.DisabledController[i] = { Button = default.Button, Enabled = default.Enabled }
end

function MCMClient.IsKeyboardDisabled(eventInput)
  for _, entry in ipairs(MCMClient.DisabledKeys) do
    if entry.Enabled and entry.ScanCode ~= "" then
      if MCMClient.IsKeyboardBindingPressed(eventInput, entry) then
        return true
      end
    end
  end
  return false
end

function MCMClient.IsControllerDisabled(button)
  for _, entry in ipairs(MCMClient.DisabledController) do
    if entry.Enabled and entry.Button ~= "" and entry.Button == button then
      return true
    end
  end
  return false
end

local ControllerButtonState = {}

local function tableContains(tbl, element)
  if type(tbl) ~= "table" or element == nil then
    return false
  end
  for _, value in pairs(tbl) do
    if value == element then
      return true
    end
  end
  return false
end

local function isActiveModifier(modifier)
  return tableContains({ "LShift", "RShift", "LCtrl", "RCtrl", "LAlt", "RAlt" }, modifier)
end

local function extractActiveModifiers(modifiers)
  local active = {}
  for _, mod in ipairs(modifiers or {}) do
    if isActiveModifier(mod) then
      active[mod] = true
    end
  end
  return active
end

function MCMClient.IsKeyboardBindingPressed(eventInput, binding)
  if binding == nil or binding.ScanCode == nil or binding.ScanCode == "" then
    return false
  end

  if string.lower(tostring(eventInput.Key)) ~= string.lower(binding.ScanCode) then
    return false
  end

  local requiredModifier = binding.Modifier or "NONE"
  if requiredModifier == "NONE" or requiredModifier == "" or requiredModifier == nil then
    local eventMods = extractActiveModifiers(eventInput.Modifiers)
    for _, _ in pairs(eventMods) do
      return false
    end
    return true
  end

  local eventMods = extractActiveModifiers(eventInput.Modifiers)
  local requiredMods = extractActiveModifiers({ requiredModifier })

  for mod, _ in pairs(requiredMods) do
    if not eventMods[mod] then
      return false
    end
  end
  for mod, _ in pairs(eventMods) do
    if not requiredMods[mod] then
      return false
    end
  end

  return true
end

function MCMClient.IsActionKeyboardPressed(eventInput, action)
  local binding = MCMClient.Keys[action]
  if binding == nil then
    return false
  end
  return MCMClient.IsKeyboardBindingPressed(eventInput, binding)
end

function MCMClient.IsKeyboardOverride(action)
  return MCMClient.KeyOverride[action] == true
end

function MCMClient.IsActionControllerPressed(action)
  local button = MCMClient.Controller[action]
  if button == nil or button == "" then
    return false
  end
  return ControllerButtonState[button] == true
end

function MCMClient.IsControllerOverride(action)
  return MCMClient.ControllerOverride[action] == true
end

function MCMClient.OnControllerButtonInput(eventInput)
  local button = tostring(eventInput.Button)
  ControllerButtonState[button] = eventInput.Pressed
end

function MCMClient.OnControllerAxisInput(eventInput)
  local axis = tostring(eventInput.Axis)
  if axis == "TriggerLeft" or axis == "TriggerRight" then
    if ControllerButtonState[axis] then
      if eventInput.Value == 0.0 then
        ControllerButtonState[axis] = false
      end
    else
      if eventInput.Value > 0.0 then
        ControllerButtonState[axis] = true
      end
    end
  end
end

local function loadSettingsFromMCM()
  if not MCM then
    return
  end

  local openClose = MCM.Get("open_close_keybinding")
  if openClose ~= nil then
    MCMClient.Keys.OpenClose = {
      ScanCode = openClose.ScanCode or DefaultKeys.OpenClose.ScanCode,
      Modifier = openClose.Modifier or DefaultKeys.OpenClose.Modifier
    }
  end

  local thoughts = MCM.Get("thoughts_keybinding")
  if thoughts ~= nil then
    MCMClient.Keys.Thoughts = {
      ScanCode = thoughts.ScanCode or DefaultKeys.Thoughts.ScanCode,
      Modifier = thoughts.Modifier or DefaultKeys.Thoughts.Modifier
    }
  end

  local speech = MCM.Get("speech_keybinding")
  if speech ~= nil then
    MCMClient.Keys.Speech = {
      ScanCode = speech.ScanCode or DefaultKeys.Speech.ScanCode,
      Modifier = speech.Modifier or DefaultKeys.Speech.Modifier
    }
  end

  local send = MCM.Get("send_keybinding")
  if send ~= nil then
    MCMClient.Keys.Send = {
      ScanCode = send.ScanCode or DefaultKeys.Send.ScanCode,
      Modifier = send.Modifier or DefaultKeys.Send.Modifier
    }
  end

  MCMClient.KeyOverride.OpenClose = MCM.Get("open_close_override") or DefaultKeyOverride.OpenClose
  MCMClient.KeyOverride.Thoughts = MCM.Get("thoughts_override") or DefaultKeyOverride.Thoughts
  MCMClient.KeyOverride.Speech = MCM.Get("speech_override") or DefaultKeyOverride.Speech
  MCMClient.KeyOverride.Send = MCM.Get("send_override") or DefaultKeyOverride.Send

  MCMClient.Controller.OpenClose = MCM.Get("controller_open_close_button") or DefaultController.OpenClose
  MCMClient.Controller.Thoughts = MCM.Get("controller_thoughts_button") or DefaultController.Thoughts
  MCMClient.Controller.Speech = MCM.Get("controller_speech_button") or DefaultController.Speech
  MCMClient.Controller.Send = MCM.Get("controller_send_button") or DefaultController.Send

  MCMClient.ControllerOverride.OpenClose = MCM.Get("controller_open_close_override") or DefaultControllerOverride.OpenClose
  MCMClient.ControllerOverride.Thoughts = MCM.Get("controller_thoughts_override") or DefaultControllerOverride.Thoughts
  MCMClient.ControllerOverride.Speech = MCM.Get("controller_speech_override") or DefaultControllerOverride.Speech
  MCMClient.ControllerOverride.Send = MCM.Get("controller_send_override") or DefaultControllerOverride.Send

  for i = 1, 5 do
    local keyVal = MCM.Get("disabled_key_" .. i)
    if keyVal ~= nil then
      MCMClient.DisabledKeys[i].ScanCode = keyVal.ScanCode or ""
      MCMClient.DisabledKeys[i].Modifier = keyVal.Modifier or "NONE"
    end
    local enabledVal = MCM.Get("disabled_key_" .. i .. "_enabled")
    if enabledVal ~= nil then
      MCMClient.DisabledKeys[i].Enabled = enabledVal == true
    end

    local ctrlVal = MCM.Get("disabled_ctrl_" .. i)
    if ctrlVal ~= nil then
      MCMClient.DisabledController[i].Button = ctrlVal or ""
    end
    local ctrlEnabledVal = MCM.Get("disabled_ctrl_" .. i .. "_enabled")
    if ctrlEnabledVal ~= nil then
      MCMClient.DisabledController[i].Enabled = ctrlEnabledVal == true
    end
  end
end

local actionKeyMap = {
  open_close_keybinding = "OpenClose",
  thoughts_keybinding = "Thoughts",
  speech_keybinding = "Speech",
  send_keybinding = "Send"
}

local actionKeyOverrideMap = {
  open_close_override = "OpenClose",
  thoughts_override = "Thoughts",
  speech_override = "Speech",
  send_override = "Send"
}

local actionControllerMap = {
  controller_open_close_button = "OpenClose",
  controller_thoughts_button = "Thoughts",
  controller_speech_button = "Speech",
  controller_send_button = "Send"
}

local actionControllerOverrideMap = {
  controller_open_close_override = "OpenClose",
  controller_thoughts_override = "Thoughts",
  controller_speech_override = "Speech",
  controller_send_override = "Send"
}

local function onMCMSettingSaved(payload)
  if payload == nil or payload.modUUID ~= Config.ModuleUUID or payload.settingId == nil then
    return
  end

  local settingId = payload.settingId

  local action = actionKeyMap[settingId]
  if action then
    MCMClient.Keys[action] = {
      ScanCode = payload.value.ScanCode or DefaultKeys[action].ScanCode,
      Modifier = payload.value.Modifier or DefaultKeys[action].Modifier
    }
    return
  end

  local overrideAction = actionKeyOverrideMap[settingId]
  if overrideAction then
    MCMClient.KeyOverride[overrideAction] = payload.value == true
    return
  end

  local ctrlAction = actionControllerMap[settingId]
  if ctrlAction then
    MCMClient.Controller[ctrlAction] = payload.value or ""
    return
  end

  local ctrlOverrideAction = actionControllerOverrideMap[settingId]
  if ctrlOverrideAction then
    MCMClient.ControllerOverride[ctrlOverrideAction] = payload.value == true
    return
  end

  for i = 1, 5 do
    if settingId == "disabled_key_" .. i then
      MCMClient.DisabledKeys[i].ScanCode = payload.value.ScanCode or ""
      MCMClient.DisabledKeys[i].Modifier = payload.value.Modifier or "NONE"
      return
    end
    if settingId == "disabled_key_" .. i .. "_enabled" then
      MCMClient.DisabledKeys[i].Enabled = payload.value == true
      return
    end
    if settingId == "disabled_ctrl_" .. i then
      MCMClient.DisabledController[i].Button = payload.value or ""
      return
    end
    if settingId == "disabled_ctrl_" .. i .. "_enabled" then
      MCMClient.DisabledController[i].Enabled = payload.value == true
      return
    end
  end
end

-- The thought checkboxes on the Combat Log tab. The server is what acts on
-- them (BridgeService.lua) and normally reads MCM itself; this copy is
-- pushed over BG3AI.Channels.Settings as a backup for the case where
-- server-side Lua cannot.
local THOUGHT_SETTINGS = {
  thoughts_in_combat_log = "ThoughtsInCombatLog",
  npc_thoughts_with_speech_in_combat_log = "NpcThoughtsWithSpeechInCombatLog",
  npc_thoughts_alone_in_combat_log = "NpcThoughtsAloneInCombatLog"
}
MCMClient.ThoughtSettings = {}
for settingId, configKey in pairs(THOUGHT_SETTINGS) do
  MCMClient.ThoughtSettings[settingId] = Config[configKey] == true
end
MCMClient.ThoughtsInCombatLog = MCMClient.ThoughtSettings.thoughts_in_combat_log

local function readThoughtsInCombatLog()
  if not MCM then
    return
  end
  for settingId, _ in pairs(THOUGHT_SETTINGS) do
    local ok, value = pcall(function()
      return MCM.Get(settingId)
    end)
    if ok and value ~= nil then
      MCMClient.ThoughtSettings[settingId] = value == true
    end
  end
  MCMClient.ThoughtsInCombatLog = MCMClient.ThoughtSettings.thoughts_in_combat_log
end

local function pushServerSettings()
  if BG3AI.Channels == nil or BG3AI.Channels.Settings == nil then
    return
  end
  local data = {}
  for settingId, value in pairs(MCMClient.ThoughtSettings) do
    data[settingId] = value == true
  end
  pcall(function()
    BG3AI.Channels.Settings:SendToServer(data)
  end)
end

local function onThoughtsSettingSaved(payload)
  if payload == nil or payload.modUUID ~= Config.ModuleUUID
      or THOUGHT_SETTINGS[tostring(payload.settingId or "")] == nil then
    return
  end
  MCMClient.ThoughtSettings[payload.settingId] = payload.value == true
  MCMClient.ThoughtsInCombatLog = MCMClient.ThoughtSettings.thoughts_in_combat_log
  pushServerSettings()
end

loadSettingsFromMCM()
readThoughtsInCombatLog()

if MCM then
  Ext.ModEvents.BG3MCM["MCM_Setting_Saved"]:Subscribe(onMCMSettingSaved)
  Ext.ModEvents.BG3MCM["MCM_Setting_Saved"]:Subscribe(onThoughtsSettingSaved)
end

-- The net channel is not usable until the session is up.
Ext.Events.SessionLoaded:Subscribe(function()
  Ext.Timer.WaitForRealtime(4000, function()
    readThoughtsInCombatLog()
    pushServerSettings()
  end)
end)

return MCMClient
