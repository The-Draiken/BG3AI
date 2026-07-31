local function stringifyArgs(...)
  local args = {...}
  local parts = {}
  for i, value in ipairs(args) do
    parts[i] = tostring(value)
  end
  return table.concat(parts, ", ")
end

local function registerEvent(name, arity)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(name, arity, "after", function(...)
      BG3AI.DebugLog("DialogEvent", name .. "(" .. stringifyArgs(...) .. ")")
    end)
  end)

  if ok then
    BG3AI.DebugLog("DialogEvent", "registered " .. name)
  else
    BG3AI.DebugLog("DialogEvent", "failed to register " .. name .. ": " .. tostring(err))
  end
end

if (BG3AI.Config or {}).VerboseLogging == true then
  registerEvent("DialogStarted", 2)
  registerEvent("DialogRequestFailed", 2)
  registerEvent("DialogEnded", 2)
  registerEvent("AutomatedDialogStarted", 2)
  registerEvent("AutomatedDialogRequestFailed", 2)
  registerEvent("AutomatedDialogEnded", 2)
  registerEvent("VoiceBarkStarted", 2)
  registerEvent("VoiceBarkFailed", 1)
end
