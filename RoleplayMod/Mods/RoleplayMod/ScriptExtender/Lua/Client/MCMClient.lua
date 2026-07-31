RoleplayMod = RoleplayMod or {}
RoleplayMod.MCMClient = RoleplayMod.MCMClient or {}

local MCMClient = RoleplayMod.MCMClient
local ModuleUUID = "c39edcbb-1d3f-4115-a24a-66b5ec00015c"

MCMClient.Keys = {
  OpenClose = { ScanCode = "F4", Modifier = "NONE" },
  FocusInput = { ScanCode = "F5", Modifier = "NONE" },
  Send = { ScanCode = "F6", Modifier = "NONE" }
}

MCMClient.KeyOverride = {
  OpenClose = false,
  FocusInput = false,
  Send = false
}

MCMClient.Controller = {
  OpenClose = "",
  FocusInput = "",
  Send = ""
}

MCMClient.ControllerOverride = {
  OpenClose = false,
  FocusInput = false,
  Send = false
}

MCMClient.DisabledKeys = {
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false },
  { ScanCode = "", Modifier = "NONE", Enabled = false }
}

MCMClient.DisabledController = {
  { Button = "", Enabled = false },
  { Button = "", Enabled = false },
  { Button = "", Enabled = false },
  { Button = "", Enabled = false },
  { Button = "", Enabled = false },
  { Button = "", Enabled = false },
  { Button = "", Enabled = false },
  { Button = "", Enabled = false },
  { Button = "", Enabled = false },
  { Button = "", Enabled = false }
}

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
    RoleplayMod.MCMClient.Keys.OpenClose = {
      ScanCode = openClose.ScanCode or "F4",
      Modifier = openClose.Modifier or "NONE"
    }
  end

  local focusInput = MCM.Get("focus_input_keybinding")
  if focusInput ~= nil then
    RoleplayMod.MCMClient.Keys.FocusInput = {
      ScanCode = focusInput.ScanCode or "F5",
      Modifier = focusInput.Modifier or "NONE"
    }
  end

  local send = MCM.Get("send_keybinding")
  if send ~= nil then
    RoleplayMod.MCMClient.Keys.Send = {
      ScanCode = send.ScanCode or "F6",
      Modifier = send.Modifier or "NONE"
    }
  end

  RoleplayMod.MCMClient.KeyOverride.OpenClose = MCM.Get("open_close_override") or false
  RoleplayMod.MCMClient.KeyOverride.FocusInput = MCM.Get("focus_input_override") or false
  RoleplayMod.MCMClient.KeyOverride.Send = MCM.Get("send_override") or false

  RoleplayMod.MCMClient.Controller.OpenClose = MCM.Get("controller_open_close_button") or ""
  RoleplayMod.MCMClient.Controller.FocusInput = MCM.Get("controller_focus_input_button") or ""
  RoleplayMod.MCMClient.Controller.Send = MCM.Get("controller_send_button") or ""

  RoleplayMod.MCMClient.ControllerOverride.OpenClose = MCM.Get("controller_open_close_override") or false
  RoleplayMod.MCMClient.ControllerOverride.FocusInput = MCM.Get("controller_focus_input_override") or false
  RoleplayMod.MCMClient.ControllerOverride.Send = MCM.Get("controller_send_override") or false

  for i = 1, 10 do
    local keyVal = MCM.Get("disabled_key_" .. i)
    if keyVal ~= nil then
      RoleplayMod.MCMClient.DisabledKeys[i].ScanCode = keyVal.ScanCode or ""
      RoleplayMod.MCMClient.DisabledKeys[i].Modifier = keyVal.Modifier or "NONE"
    end
    local enabledVal = MCM.Get("disabled_key_" .. i .. "_enabled")
    if enabledVal ~= nil then
      RoleplayMod.MCMClient.DisabledKeys[i].Enabled = enabledVal == true
    end

    local ctrlVal = MCM.Get("disabled_ctrl_" .. i)
    if ctrlVal ~= nil then
      RoleplayMod.MCMClient.DisabledController[i].Button = ctrlVal or ""
    end
    local ctrlEnabledVal = MCM.Get("disabled_ctrl_" .. i .. "_enabled")
    if ctrlEnabledVal ~= nil then
      RoleplayMod.MCMClient.DisabledController[i].Enabled = ctrlEnabledVal == true
    end
  end
end

local actionKeyMap = {
  open_close_keybinding = "OpenClose",
  focus_input_keybinding = "FocusInput",
  send_keybinding = "Send"
}

local actionKeyOverrideMap = {
  open_close_override = "OpenClose",
  focus_input_override = "FocusInput",
  send_override = "Send"
}

local actionControllerMap = {
  controller_open_close_button = "OpenClose",
  controller_focus_input_button = "FocusInput",
  controller_send_button = "Send"
}

local actionControllerOverrideMap = {
  controller_open_close_override = "OpenClose",
  controller_focus_input_override = "FocusInput",
  controller_send_override = "Send"
}

local function onMCMSettingSaved(payload)
  if payload == nil or payload.modUUID ~= ModuleUUID or payload.settingId == nil then
    return
  end

  local settingId = payload.settingId

  local action = actionKeyMap[settingId]
  if action then
    RoleplayMod.MCMClient.Keys[action] = {
      ScanCode = payload.value.ScanCode or "F4",
      Modifier = payload.value.Modifier or "NONE"
    }
    return
  end

  local overrideAction = actionKeyOverrideMap[settingId]
  if overrideAction then
    RoleplayMod.MCMClient.KeyOverride[overrideAction] = payload.value == true
    return
  end

  local ctrlAction = actionControllerMap[settingId]
  if ctrlAction then
    RoleplayMod.MCMClient.Controller[ctrlAction] = payload.value or ""
    return
  end

  local ctrlOverrideAction = actionControllerOverrideMap[settingId]
  if ctrlOverrideAction then
    RoleplayMod.MCMClient.ControllerOverride[ctrlOverrideAction] = payload.value == true
    return
  end

  for i = 1, 10 do
    if settingId == "disabled_key_" .. i then
      RoleplayMod.MCMClient.DisabledKeys[i].ScanCode = payload.value.ScanCode or ""
      RoleplayMod.MCMClient.DisabledKeys[i].Modifier = payload.value.Modifier or "NONE"
      return
    end
    if settingId == "disabled_key_" .. i .. "_enabled" then
      RoleplayMod.MCMClient.DisabledKeys[i].Enabled = payload.value == true
      return
    end
    if settingId == "disabled_ctrl_" .. i then
      RoleplayMod.MCMClient.DisabledController[i].Button = payload.value or ""
      return
    end
    if settingId == "disabled_ctrl_" .. i .. "_enabled" then
      RoleplayMod.MCMClient.DisabledController[i].Enabled = payload.value == true
      return
    end
  end
end

loadSettingsFromMCM()

if MCM then
  Ext.ModEvents.BG3MCM["MCM_Setting_Saved"]:Subscribe(onMCMSettingSaved)
end

return MCMClient
