BG3AI = BG3AI or {}
BG3AI.Channels = BG3AI.Channels or {}

local config = BG3AI.Config or {}
local moduleUuid = config.ModuleUUID or "6394b535-2ff8-79b6-93c1-49f9b5468f62"

BG3AI.Channels.ManualSpeech = BG3AI.Channels.ManualSpeech
  or Ext.Net.CreateChannel(moduleUuid, "ManualSpeech")
BG3AI.Channels.PauseState = BG3AI.Channels.PauseState
  or Ext.Net.CreateChannel(moduleUuid, "PauseState")
BG3AI.Channels.DialogueCapture = BG3AI.Channels.DialogueCapture
  or Ext.Net.CreateChannel(moduleUuid, "DialogueCapture")
BG3AI.Channels.DialogueCaptureWindow = BG3AI.Channels.DialogueCaptureWindow
  or Ext.Net.CreateChannel(moduleUuid, "DialogueCaptureWindow")

return BG3AI.Channels
