BG3AI = BG3AI or {}

BG3AI.Config = BG3AI.Config or {
  ModuleUUID = "6394b535-2ff8-79b6-93c1-49f9b5468f62",
  BridgeRoot = "BG3AIApp",
  BridgeIn = "BG3AIApp/In",
  BridgeOut = "BG3AIApp/Out",
  BridgeAutoStart = true,
  VerboseLogging = false,
  BridgePollIntervalMs = 1000,
  DialogCapturePollIntervalMs = 200,
  -- The shipped view model exposes the committed transcript at
  -- ActiveDialogue.History.Items and the immediate Tav answer at
  -- ActiveDialogue.SelectedAnswer.BodyText. Both are read from fresh anchors;
  -- no complete Noesis-tree scan or cross-frame UI userdata cache is used.
  ClientSelectedAnswerCaptureEnabled = true,
  ClientDialogueFocusedScanEnabled = false,
  ClientDialogueUiScanEnabled = false,
  HeartbeatIntervalMs = 10000,
  TimelinePublishIntervalSeconds = 15,
  SpellPollMode = "every_n_heartbeats",
  SpellPollHeartbeatInterval = 3,
  SpellPollOnDialogue = true,
  SpellPollOnEvents = false,
  InventoryPollHeartbeatInterval = 3,
  WorldObjectPollHeartbeatInterval = 3,
  ClassInfoPollHeartbeatInterval = 10,
  NearbyRadius = 25.0,
  SelectedTavDisplayName = "",
  EnabledEvents = {
    status_applied = false,
    status_removed = false
  },
  BridgeFiles = {
    Command = "command.json",
    Speak = "speak.json",
    ManualSpeech = "manual_speech.json",
    BaseGameDialogue = "base_game_dialogue.json",
    DialogueCaptureProbe = "dialog_capture_probe.json",
    GameContext = "game_context.json",
    GameContextEvents = "game_context_events.json",
    Heartbeat = "heartbeat.json",
    Events = "events.json",
    Status = "status.json",
    SpeakResult = "speak_result.json",
    ActionResult = "action_result.json",
    ApprovalChanged = "approval_changed.json"
  },
  ManualSpeechEchoOverhead = true,
  SpeechDebugTextFallback = true,
  SpeechEnsureDebugText = false,
  SpeechQueueEnabled = true,
  SpeechQueueBaseDelayMs = 2500,
  SpeechQueueCharDelayMs = 35,
  SpeechQueueMaxDelayMs = 9000,
  SpeechQueueMaxAttempts = 3,
  SpeechQueueRetryDelayMs = 900,
  SpeechDuplicateWindowMs = 1500,
  ManualSpeechDuplicateWindowMs = 1500,
  ManualSpeechOpenDelayMs = 150,
  ManualSpeechKeys = {
    OpenClose = { ScanCode = "F4", Modifier = "NONE" },
    Thoughts = { ScanCode = "F5", Modifier = "NONE" },
    Speech = { ScanCode = "F6", Modifier = "NONE" },
    Send = { ScanCode = "F7", Modifier = "NONE" }
  },
  ManualSpeechKeyOverride = {
    OpenClose = false,
    Thoughts = false,
    Speech = false,
    Send = false
  },
  ManualSpeechController = {
    OpenClose = "",
    Thoughts = "",
    Speech = "",
    Send = ""
  },
  ManualSpeechControllerOverride = {
    OpenClose = false,
    Thoughts = false,
    Speech = false,
    Send = false
  },
  ManualSpeechDisabledKeys = {
    { ScanCode = "", Modifier = "NONE", Enabled = false },
    { ScanCode = "", Modifier = "NONE", Enabled = false },
    { ScanCode = "", Modifier = "NONE", Enabled = false },
    { ScanCode = "", Modifier = "NONE", Enabled = false },
    { ScanCode = "", Modifier = "NONE", Enabled = false }
  },
  ManualSpeechDisabledController = {
    { Button = "", Enabled = false },
    { Button = "", Enabled = false },
    { Button = "", Enabled = false },
    { Button = "", Enabled = false },
    { Button = "", Enabled = false }
  },
  NullGuid = "NULL_00000000-0000-0000-0000-000000000000",
  BannedStatusPrefixes = {
    "BOOST_",
    "SG_",
    "AI_",
    "AI_HELPER_",
    "HELPER_",
    "PROC_",
    "TRIGGER_",
    "INTERNAL_",
    "DEBUG_",
    "VISUAL_",
    "TRAVELBLOCK_",
    "INITIAL_",
    "INSURFACE",
    "N_",
    "HUNTERS_MARK_OWNER",
    "HUNTERS_MARK_REAPPLY"
  },
  CannotReactStatusPrefixes = {
    "SILENCED",
    "STUNNED",
    "PARALYZED",
    "PARALYSED",
    "SLEEPING",
    "SLEEP",
    "KNOCKED_OUT",
    "DOWNED"
  },
  CannotPerceiveStatusPrefixes = {
    "DEAD",
    "SLEEPING",
    "SLEEP",
    "KNOCKED_OUT",
    "DOWNED",
    "PETRIFIED",
    "BANISHED"
  },
  DefaultSpeechDialogKey = "laezeltest",
  SpeechDialogKeys = {
    "laezeltest",
    "shartspeak"
  },
  KnownDialogResources = {
    froglady = "856462c5-1166-f4ec-e3fb-149862596fa8",
    laezeltest = "3e2d558f-bfe9-5232-540c-25f0d57db172",
    shartspeak = "09181d5d-adc7-d958-4371-bc496f27a8f6",
    ultimatetest = "477af710-beab-5606-0eb6-5630e51571fc"
  },
  KnownDialogs = {
    laezeltest = {
      ResourceName = "laezeltest",
      DialogUUID = "bfcf23ef-f69d-00ae-a919-f3f625a6471f",
      DialogResource = "laezeltest_bfcf23ef-f69d-00ae-a919-f3f625a6471f",
      ToolkitResourceUUID = "3e2d558f-bfe9-5232-540c-25f0d57db172",
      Handle = "hfaa95378g0fe4g2f0fg4f88g8186072d77f2",
      DefaultText = "Test Speak",
      Category = "Repeated automated NPC Dialog",
      WorksForOverheadSpeech = true
    },
    player_laezel = {
      ResourceName = "Player_Laezel",
      DialogUUID = "aeafe035-81a7-3e78-8dad-71046337e204",
      DialogResource = "Player_Laezel_aeafe035-81a7-3e78-8dad-71046337e204",
      Handle = "h9231db0eg11e6ge7a7gfc4bg5852d57b7356",
      DefaultText = "Hello! [1]",
      Category = "Generic NPC Dialog",
      WorksForOverheadSpeech = false
    },
    shartspeak = {
      ResourceName = "shartspeak",
      DialogUUID = "833cd27d-b9e2-1850-ccec-9e85edac75a9",
      DialogResource = "shartspeak_833cd27d-b9e2-1850-ccec-9e85edac75a9",
      ToolkitResourceUUID = "09181d5d-adc7-d958-4371-bc496f27a8f6",
      Handle = "h9e7956f8g5f23gf3d2gec9bg91575c5e7278",
      DefaultText = "This is a test to see if this works!",
      Category = "Automated NPC Dialog",
      WorksForOverheadSpeech = true
    },
    ultimatetest = {
      ResourceName = "ultimatetest",
      DialogUUID = "6ea0bf0b-d5f3-6a63-02ae-cdbb2587cc51",
      DialogResource = "ultimatetest_6ea0bf0b-d5f3-6a63-02ae-cdbb2587cc51",
      ToolkitResourceUUID = "477af710-beab-5606-0eb6-5630e51571fc",
      Handle = "h6e9e37cbg75f6g518fg6bbcg16251f1168af",
      DefaultText = "In here!",
      Category = "Generic NPC Dialog",
      WorksForOverheadSpeech = false
    }
  }
}

function BG3AI.IsEventEnabled(eventType)
  local enabled = (BG3AI.Config or {}).EnabledEvents
  if type(enabled) ~= "table" or enabled[eventType] == nil then
    return true
  end
  return enabled[eventType] == true
end

function BG3AI.DebugLog(scope, message)
  if (BG3AI.Config or {}).VerboseLogging == true then
    _P("[BG3AI][" .. tostring(scope or "Debug") .. "] " .. tostring(message))
  end
end

local function compactLine(value)
  local text = tostring(value or ""):gsub("[\r\n]+", " ")
  return text
end

function BG3AI.RoleplayLog(speaker, text)
  _P("[BG3AI][Roleplay] " .. compactLine(speaker) .. ": " .. compactLine(text))
end

function BG3AI.DialogueLog(speaker, text)
  _P("[BG3AI][Dialogue] " .. compactLine(speaker) .. ": " .. compactLine(text))
end

return BG3AI.Config
