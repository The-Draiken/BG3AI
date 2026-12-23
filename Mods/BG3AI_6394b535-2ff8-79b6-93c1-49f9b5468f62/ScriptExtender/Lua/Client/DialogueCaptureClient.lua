BG3AI = BG3AI or {}
BG3AI.ClientDialogueCapture = BG3AI.ClientDialogueCapture or {}

local Capture = BG3AI.ClientDialogueCapture
local unpackResults = table.unpack or unpack
Capture.Seen = Capture.Seen or {}
Capture.Probe = Capture.Probe or {}
Capture.Sequence = Capture.Sequence or 0
Capture.ScanRunning = Capture.ScanRunning or false
Capture.LastProbeWrite = Capture.LastProbeWrite or 0
Capture.ActiveInstances = Capture.ActiveInstances or {}
-- Server-known speaker name for a generated (BG3AI Speak) dialog instance,
-- keyed by instance id. Populated from the "start" dialogue_capture_window
-- broadcast's speaker_name field (see DialogCaptureService.lua's
-- broadcastClientCaptureWindow / Capture.OnDialogStarted), which resolves it
-- server-side from Speech.GeneratedDialogs[instanceId].speaker via
-- displayNameForGuid. Used as a companion/NPC speaker-name fallback in
-- scanDialogueHistory below, for the case where History.Items exposes no
-- resolvable speaker of its own for that row (see fallback there).
Capture.KnownInstanceSpeakerNames = Capture.KnownInstanceSpeakerNames or {}
-- Instance id of the BG3AI-generated (Speak) dialog that is currently the
-- "latest known" generated instance, independent of whatever instance
-- Capture.TranscriptInstance is pinned to. A generated dialog's own
-- DialogStarted broadcast (is_generated = true) only ever updates this --
-- it must never seize Capture.TranscriptInstance or trigger
-- resetCommittedTranscriptState(), since doing so was wiping the player's
-- own in-progress conversation tracking baseline mid-stream (the confirmed
-- cause of player lines intermittently dropping out of the log). The
-- companion/NPC speaker-name fallback in scanDialogueHistory below checks
-- this first, before falling back to Capture.TranscriptInstance.
Capture.ActiveGeneratedInstanceId = Capture.ActiveGeneratedInstanceId or ""
Capture.FocusedUntil = Capture.FocusedUntil or 0
Capture.FocusedSeen = Capture.FocusedSeen or {}
Capture.WindowSequence = Capture.WindowSequence or 0
Capture.LastWindowToken = Capture.LastWindowToken or ""
Capture.LastTranscriptInstance = Capture.LastTranscriptInstance or ""
Capture.TranscriptInstance = Capture.TranscriptInstance or ""
Capture.TranscriptWindowToken = Capture.TranscriptWindowToken or ""
Capture.WindowMessages = Capture.WindowMessages or 0
Capture.ScanTicks = Capture.ScanTicks or 0
Capture.DirectFindHits = Capture.DirectFindHits or 0
Capture.WalkScans = Capture.WalkScans or 0
Capture.WalkNodes = Capture.WalkNodes or 0
Capture.MatchedWidgets = Capture.MatchedWidgets or 0
Capture.CombinedMatches = Capture.CombinedMatches or 0
Capture.HistoryBaselinePending = Capture.HistoryBaselinePending ~= false
Capture.LastScanResult = Capture.LastScanResult or "not_started"
Capture.NextWalkAt = Capture.NextWalkAt or 0
Capture.NextUngatedFindAt = Capture.NextUngatedFindAt or 0
-- Native Noesis userdata must never survive a reload or timer boundary.
Capture.DialogueWidget = nil
Capture.WidgetDiscoveryScans = Capture.WidgetDiscoveryScans or 0
Capture.UiRootAcquisitions = Capture.UiRootAcquisitions or 0
Capture.UiRootFailures = Capture.UiRootFailures or 0
Capture.DialogueViewModelDirectHits = Capture.DialogueViewModelDirectHits or 0
Capture.DialogueViewModelWalkHits = Capture.DialogueViewModelWalkHits or 0
Capture.DialogueViewModelWalks = Capture.DialogueViewModelWalks or 0
Capture.DialogueViewModelWalkNodes = Capture.DialogueViewModelWalkNodes or 0
Capture.NextDialogueViewModelWalkAt = Capture.NextDialogueViewModelWalkAt or 0
Capture.DialogueContextChecks = Capture.DialogueContextChecks or 0
Capture.CurrentPlayerContextHits = Capture.CurrentPlayerContextHits or 0
Capture.SelectedCharacterContextHits = Capture.SelectedCharacterContextHits or 0
Capture.CharacterPropertiesContextHits = Capture.CharacterPropertiesContextHits or 0
Capture.ActiveDialogueContextHits = Capture.ActiveDialogueContextHits or 0
Capture.SelectedAnswerContextHits = Capture.SelectedAnswerContextHits or 0
Capture.HistoryContextHits = Capture.HistoryContextHits or 0
Capture.ContentRootFindHits = Capture.ContentRootFindHits or 0
Capture.ContentViewFindHits = Capture.ContentViewFindHits or 0
Capture.SelectedAnswerAnchorHits = Capture.SelectedAnswerAnchorHits or 0
Capture.SelectedAnswerFallbackHits = Capture.SelectedAnswerFallbackHits or 0
Capture.SelectedAnswerAnchorMisses = Capture.SelectedAnswerAnchorMisses or 0
Capture.SelectedAnswerScanErrors = Capture.SelectedAnswerScanErrors or 0
Capture.SelectedAnswerObservations = Capture.SelectedAnswerObservations or 0
Capture.SelectedAnswerPublishes = Capture.SelectedAnswerPublishes or 0
Capture.SelectedAnswerVisible = Capture.SelectedAnswerVisible or false
Capture.LastSelectedAnswerText = Capture.LastSelectedAnswerText or ""
Capture.LastSelectedAnswerObject = Capture.LastSelectedAnswerObject or ""
Capture.LastSelectedAnswerSpeaker = Capture.LastSelectedAnswerSpeaker or ""
Capture.SelectedAnswerPendingSince = Capture.SelectedAnswerPendingSince or -1
Capture.HistorySeen = Capture.HistorySeen or {}
Capture.HistoryPlayerTextSeen = Capture.HistoryPlayerTextSeen or {}
Capture.HistorySnapshot = Capture.HistorySnapshot or {}
Capture.HistoryLastCount = Capture.HistoryLastCount or 0
Capture.HistoryScans = Capture.HistoryScans or 0
Capture.HistoryItemsObserved = Capture.HistoryItemsObserved or 0
Capture.HistoryPublishes = Capture.HistoryPublishes or 0
Capture.HistoryParseMisses = Capture.HistoryParseMisses or 0
Capture.HistoryScanErrors = Capture.HistoryScanErrors or 0
Capture.RecentHistory = Capture.RecentHistory or {}
Capture.LastStartReason = Capture.LastStartReason or ""
Capture.ScanGeneration = Capture.ScanGeneration or 0
Capture.TimerTickCount = Capture.TimerTickCount or 0
Capture.LastTimerTick = Capture.LastTimerTick or 0

local captureWindowHasInstance

local function currentCaptureWindowToken()
  local transcriptToken = tostring(Capture.TranscriptWindowToken or "")
  if transcriptToken ~= "" then return transcriptToken end
  return tostring(Capture.LastWindowToken or "")
end

local function log(message)
  if BG3AI.DebugLog ~= nil then
    BG3AI.DebugLog("ClientDialogueCapture", message)
  end
end

local function safeGet(object, field)
  if object == nil then return nil end
  local ok, value = pcall(function() return object[field] end)
  return ok and value or nil
end

local function safeCall(object, method, ...)
  if object == nil then return nil end
  local fn = safeGet(object, method)
  if type(fn) ~= "function" then return nil end
  local args = {...}
  local ok, value = pcall(function() return fn(object, unpackResults(args)) end)
  if ok then return value end
  ok, value = pcall(function() return fn(unpackResults(args)) end)
  return ok and value or nil
end

local function scalarText(value)
  local kind = type(value)
  if kind == "string" or kind == "number" then
    return tostring(value)
  end
  return ""
end

local function normalize(value)
  local valueText = tostring(value or "")
  valueText = string.gsub(valueText, "<[^>]->", "")
  valueText = string.gsub(valueText, "&nbsp;", " ")
  valueText = string.gsub(valueText, "&amp;", "&")
  valueText = string.gsub(valueText, "[\r\n\t]+", " ")
  valueText = string.gsub(valueText, "%s+", " ")
  valueText = string.gsub(valueText, "^%s+", "")
  valueText = string.gsub(valueText, "%s+$", "")
  return valueText
end

local function objectText(value)
  local direct = normalize(scalarText(value))
  if direct ~= "" and direct ~= "nil" then return direct end
  if value == nil then return "" end

  for _, field in ipairs({"Text", "DisplayText", "FormattedText", "String", "Value", "Content"}) do
    local nested = normalize(scalarText(safeGet(value, field)))
    if nested ~= "" and nested ~= "nil" then return nested end
  end

  local converted = safeCall(value, "ToString")
  local convertedText = normalize(scalarText(converted))
  if convertedText ~= "" and convertedText ~= "nil" then return convertedText end
  return ""
end

local function lower(value)
  return string.lower(tostring(value or ""))
end

local function monotonic()
  local ok, value = pcall(function() return Ext.Timer.MonotonicTime() end)
  return ok and tonumber(value) or 0
end

local function hostCanSend()
  if Ext.Net ~= nil and Ext.Net.IsHost ~= nil then
    local ok, isHost = pcall(function() return Ext.Net.IsHost() end)
    if ok and isHost ~= true then return false end
  end
  return true
end

local function readProperties(node)
  local properties = safeCall(node, "GetAllProperties")
  return type(properties) == "table" and properties or {}
end

local textFields = {
  "Text", "DisplayText", "FormattedText", "RichText", "Label", "String", "Value"
}

local function textFromNode(node, properties)
  for _, field in ipairs(textFields) do
    local valueText = scalarText(properties[field])
    if valueText == "" then valueText = scalarText(safeGet(node, field)) end
    valueText = normalize(valueText)
    if valueText ~= "" and valueText ~= "nil" then return valueText, field end
  end

  local content = properties.Content or safeGet(node, "Content")
  if type(content) == "string" then
    return normalize(content), "Content"
  end
  return "", ""
end

local function isVisible(properties)
  local visible = properties.IsVisible
  if visible == false then return false end
  local visibility = lower(properties.Visibility)
  if string.find(visibility, "hidden", 1, true)
    or string.find(visibility, "collapsed", 1, true) then
    return false
  end
  local opacity = tonumber(properties.Opacity)
  return opacity == nil or opacity > 0.001
end

local contextWords = {
  "dialog", "subtitle", "overhead", "speech", "speaker", "voice", "bark", "history", "vo_", "vo-",
  "activeroll", "active_roll"
}

local strictContextWords = {
  "subtitle", "overhead", "dialoghistory", "dialog_history", "dialoguehistory", "dialogue_history",
  "voiceline", "voice_line", "speakerline", "speaker_line"
}

local function containsWord(context, words)
  local contextText = lower(context)
  for _, word in ipairs(words) do
    if string.find(contextText, word, 1, true) then return true end
  end
  return false
end

local rejectedPrefixes = {
  ["armor class"] = true, ["difficulty class"] = true, ["damage"] = true,
  ["range"] = true, ["weight"] = true, ["value"] = true, ["cost"] = true,
  ["level"] = true, ["class"] = true, ["race"] = true, ["duration"] = true,
  ["recharge"] = true, ["saving throw"] = true, ["attack roll"] = true
}

local function plausibleSpeaker(value)
  local speaker = normalize(value)
  if #speaker < 1 or #speaker > 64 or rejectedPrefixes[lower(speaker)] then return false end
  if string.find(speaker, "[%d<>{}%[%]=]") then return false end
  if string.find(speaker, "[.!?]$") then return false end
  return string.find(speaker, "[%a]") ~= nil
end

local function parseCombined(value)
  local valueText = normalize(value)
  local speaker, line = string.match(valueText, "^([^:\r\n]-):%s*(.+)$")
  speaker = normalize(speaker)
  line = normalize(line)
  if not plausibleSpeaker(speaker) or #line < 2 then return nil, nil end
  return speaker, line
end

local function recordProbe(candidate)
  table.insert(Capture.Probe, candidate)
  while #Capture.Probe > 240 do table.remove(Capture.Probe, 1) end
end

local function compactTimelineProbe()
  local output = {}
  if Ext.Entity == nil or Ext.Entity.GetAllEntitiesWithComponent == nil then return output end
  for _, componentName in ipairs({"ClientTimelineControl", "TimelineData", "ClientTimelineActorControl", "TimelineActorData"}) do
    local ok, entities = pcall(function()
      return Ext.Entity.GetAllEntitiesWithComponent(componentName)
    end)
    local entries = {}
    if ok and type(entities) == "table" then
      for index, entity in ipairs(entities) do
        if index > 12 then break end
        local component = safeGet(entity, componentName)
        if component == nil then component = safeCall(entity, "GetComponent", componentName) end
        local entry = {entity = tostring(entity)}
        if component ~= nil then
          for _, field in ipairs({"InstanceId", "Timeline", "InitialTimeline", "DialogInstanceId", "PlaybackState", "CreationState", "Actor", "Slot", "IsListener", "IsAdditional"}) do
            local value = safeGet(component, field)
            if value ~= nil then entry[field] = tostring(value) end
          end
          local nodes = safeGet(component, "Nodes")
          if nodes ~= nil then
            entry.nodes = {}
            local nodesOk = pcall(function()
              for nodeIndex, node in pairs(nodes) do
                if #entry.nodes >= 24 then break end
                table.insert(entry.nodes, {
                  index = tostring(nodeIndex),
                  node_id = tostring(safeGet(node, "NodeId") or ""),
                  override = tostring(safeGet(node, "ContentNodeIdOverride") or ""),
                  override_1 = tostring(safeGet(node, "ContentNodeIdOverride1") or ""),
                  override_2 = tostring(safeGet(node, "ContentNodeIdOverride2") or ""),
                  field_48 = tostring(safeGet(node, "field_48") or "")
                })
              end
            end)
            if not nodesOk then entry.nodes_error = true end
          end
        end
        table.insert(entries, entry)
      end
    end
    output[componentName] = {available = ok, entries = entries}
  end
  return output
end

local function captureStateProbe()
  local active = {}
  for instanceId, token in pairs(Capture.ActiveInstances) do
    table.insert(active, {instance_id = tostring(instanceId), token = tostring(token)})
  end
  return {
    active_instances = active,
    scan_running = Capture.ScanRunning == true,
    scan_generation = tonumber(Capture.ScanGeneration or 0),
    timer_tick_count = tonumber(Capture.TimerTickCount or 0),
    last_timer_tick = tostring(Capture.LastTimerTick or 0),
    last_start_reason = tostring(Capture.LastStartReason or ""),
    focused_until = tostring(Capture.FocusedUntil or 0),
    last_window_token = tostring(Capture.LastWindowToken or ""),
    transcript_instance = tostring(Capture.TranscriptInstance or ""),
    transcript_window_token = tostring(Capture.TranscriptWindowToken or ""),
    window_messages = tonumber(Capture.WindowMessages or 0),
    scan_ticks = tonumber(Capture.ScanTicks or 0),
    direct_find_hits = tonumber(Capture.DirectFindHits or 0),
    walk_scans = tonumber(Capture.WalkScans or 0),
    walk_nodes = tonumber(Capture.WalkNodes or 0),
    matched_widgets = tonumber(Capture.MatchedWidgets or 0),
    combined_matches = tonumber(Capture.CombinedMatches or 0),
    widget_discovery_scans = tonumber(Capture.WidgetDiscoveryScans or 0),
    ui_available = Ext.UI ~= nil,
    ui_get_root_available = Ext.UI ~= nil and Ext.UI.GetRoot ~= nil,
    ui_root_acquisitions = tonumber(Capture.UiRootAcquisitions or 0),
    ui_root_failures = tonumber(Capture.UiRootFailures or 0),
    dialogue_view_model_direct_hits = tonumber(Capture.DialogueViewModelDirectHits or 0),
    dialogue_view_model_walk_hits = tonumber(Capture.DialogueViewModelWalkHits or 0),
    dialogue_view_model_walks = tonumber(Capture.DialogueViewModelWalks or 0),
    dialogue_view_model_walk_nodes = tonumber(Capture.DialogueViewModelWalkNodes or 0),
    dialogue_context_checks = tonumber(Capture.DialogueContextChecks or 0),
    current_player_context_hits = tonumber(Capture.CurrentPlayerContextHits or 0),
    selected_character_context_hits = tonumber(Capture.SelectedCharacterContextHits or 0),
    character_properties_context_hits = tonumber(Capture.CharacterPropertiesContextHits or 0),
    active_dialogue_context_hits = tonumber(Capture.ActiveDialogueContextHits or 0),
    selected_answer_context_hits = tonumber(Capture.SelectedAnswerContextHits or 0),
    history_context_hits = tonumber(Capture.HistoryContextHits or 0),
    content_root_find_hits = tonumber(Capture.ContentRootFindHits or 0),
    content_view_find_hits = tonumber(Capture.ContentViewFindHits or 0),
    selected_answer_anchor_hits = tonumber(Capture.SelectedAnswerAnchorHits or 0),
    selected_answer_fallback_hits = tonumber(Capture.SelectedAnswerFallbackHits or 0),
    selected_answer_anchor_misses = tonumber(Capture.SelectedAnswerAnchorMisses or 0),
    selected_answer_scan_errors = tonumber(Capture.SelectedAnswerScanErrors or 0),
    selected_answer_observations = tonumber(Capture.SelectedAnswerObservations or 0),
    selected_answer_publishes = tonumber(Capture.SelectedAnswerPublishes or 0),
    selected_answer_visible = Capture.SelectedAnswerVisible == true,
    last_selected_answer_text = tostring(Capture.LastSelectedAnswerText or ""),
    last_selected_answer_speaker = tostring(Capture.LastSelectedAnswerSpeaker or ""),
    history_scans = tonumber(Capture.HistoryScans or 0),
    history_items_observed = tonumber(Capture.HistoryItemsObserved or 0),
    history_publishes = tonumber(Capture.HistoryPublishes or 0),
    history_parse_misses = tonumber(Capture.HistoryParseMisses or 0),
    history_scan_errors = tonumber(Capture.HistoryScanErrors or 0),
    history_last_count = tonumber(Capture.HistoryLastCount or 0),
    history_snapshot_count = #(Capture.HistorySnapshot or {}),
    recent_history = Capture.RecentHistory,
    history_baseline_pending = Capture.HistoryBaselinePending == true,
    last_scan_result = tostring(Capture.LastScanResult or "")
  }
end

local function writeProbe(force)
  local now = monotonic()
  if not force and now - Capture.LastProbeWrite < 1000 then return end
  Capture.LastProbeWrite = now
  local payload = {
    type = "client_dialogue_capture_probe",
    timestamp = tostring(now),
    capture_state = captureStateProbe(),
    recent_text_candidates = Capture.Probe,
    timeline = compactTimelineProbe()
  }
  local ok, json = pcall(function()
    return Ext.Json.Stringify(payload, {Beautify = true, StringifyInternalTypes = true})
  end)
  if ok then
    local path = (BG3AI.Config.BridgeOut or "BG3AIApp/Out") .. "/client_dialogue_capture_probe.json"
    pcall(function() Ext.IO.SaveFile(path, json) end)
  end
end

local function publish(speaker, line, metadata)
  speaker = normalize(speaker)
  line = normalize(line)
  if not plausibleSpeaker(speaker) or #line < 2 or not hostCanSend() then return end
  local signature = lower(speaker .. "|" .. line)
  local windowToken = currentCaptureWindowToken()
  local dedupeKey = signature .. "|window:" .. windowToken
  local now = monotonic()
  if Capture.Seen[dedupeKey] ~= nil and now - Capture.Seen[dedupeKey] < 15000 then return end
  Capture.Seen[dedupeKey] = now
  Capture.Sequence = Capture.Sequence + 1
  local payload = {
    type = "client_displayed_dialogue",
    sequence = Capture.Sequence,
    speaker_name = speaker,
    text = line,
    ui_context = metadata.context,
    ui_type = metadata.type_name,
    ui_name = metadata.name,
    capture_method = metadata.method,
    capture_window = windowToken
  }
  local ok, err = pcall(function()
    BG3AI.Channels.DialogueCapture:SendToServer(payload)
  end)
  if ok then
    log("published displayed dialogue speaker=" .. speaker .. " text=" .. string.sub(line, 1, 100))
  else
    log("failed to publish displayed dialogue: " .. tostring(err))
  end
end

local function publishSelectedAnswer(line, speakerName)
  line = normalize(line)
  speakerName = normalize(speakerName)
  if #line < 2 or not hostCanSend() then return false end

  Capture.Sequence = Capture.Sequence + 1
  local captureWindow = currentCaptureWindowToken()
  local instanceId = string.match(captureWindow, "^(.-):%d+$") or ""
  local payload = {
    type = "client_selected_answer",
    sequence = Capture.Sequence,
    instance_id = instanceId,
    speaker_name = speakerName,
    text = line,
    capture_method = "client_active_dialogue_selected_answer",
    capture_window = captureWindow
  }
  local ok, err = pcall(function()
    BG3AI.Channels.DialogueCapture:SendToServer(payload)
  end)
  if ok then
    Capture.SelectedAnswerPublishes = Capture.SelectedAnswerPublishes + 1
    log("published selected player answer speaker=" .. speakerName
      .. " text=" .. string.sub(line, 1, 120))
    return true
  end
  log("failed to publish selected player answer: " .. tostring(err))
  return false
end

local function publishHistoryLine(itemKey, lineType, speakerName, line)
  line = normalize(line)
  speakerName = normalize(speakerName)
  lineType = normalize(lineType)
  if #line < 1 or not hostCanSend() then return false end

  Capture.Sequence = Capture.Sequence + 1
  local captureWindow = currentCaptureWindowToken()
  local instanceId = string.match(captureWindow, "^(.-):%d+$") or ""
  local payload = {
    type = "client_dialogue_history_line",
    sequence = Capture.Sequence,
    instance_id = instanceId,
    speaker_name = speakerName,
    text = line,
    line_type = lineType,
    history_index = tostring(itemKey or ""),
    capture_method = "client_active_dialogue_history",
    capture_window = captureWindow
  }
  local ok, err = pcall(function()
    BG3AI.Channels.DialogueCapture:SendToServer(payload)
  end)
  if ok then
    Capture.HistoryPublishes = Capture.HistoryPublishes + 1
    log("published dialogue history line type=" .. lineType
      .. " speaker=" .. speakerName .. " text=" .. string.sub(line, 1, 120))
    return true
  end
  log("failed to publish dialogue history line: " .. tostring(err))
  return false
end

local function dialogueStateFromContext(context)
  if context == nil then return nil, nil end
  Capture.DialogueContextChecks = Capture.DialogueContextChecks + 1

  local currentPlayer = safeGet(context, "CurrentPlayer")
  if currentPlayer ~= nil then
    Capture.CurrentPlayerContextHits = Capture.CurrentPlayerContextHits + 1
  end
  local selectedCharacter = safeGet(currentPlayer, "SelectedCharacter")
    or safeGet(context, "SelectedCharacter")
  if selectedCharacter ~= nil then
    Capture.SelectedCharacterContextHits = Capture.SelectedCharacterContextHits + 1
  end
  local characterProperties = safeGet(selectedCharacter, "PlayerCharacterProperties")
    or safeGet(context, "PlayerCharacterProperties")
  if characterProperties ~= nil then
    Capture.CharacterPropertiesContextHits = Capture.CharacterPropertiesContextHits + 1
  end
  local activeDialogue = safeGet(characterProperties, "ActiveDialogue")
    or safeGet(context, "ActiveDialogue")

  -- Some dialogue template scopes inherit the application context; others
  -- expose PlayerCharacterProperties or ActiveDialogue itself.
  if activeDialogue == nil
      and (safeGet(context, "SelectedAnswer") ~= nil or safeGet(context, "History") ~= nil) then
    activeDialogue = context
  end
  if activeDialogue ~= nil then
    Capture.ActiveDialogueContextHits = Capture.ActiveDialogueContextHits + 1
    if safeGet(activeDialogue, "SelectedAnswer") ~= nil then
      Capture.SelectedAnswerContextHits = Capture.SelectedAnswerContextHits + 1
    end
    if safeGet(activeDialogue, "History") ~= nil then
      Capture.HistoryContextHits = Capture.HistoryContextHits + 1
    end
  end
  return selectedCharacter, activeDialogue
end

local function widgetHasDialogueState(widget)
  local _, activeDialogue = dialogueStateFromContext(safeGet(widget, "DataContext"))
  return activeDialogue ~= nil
    and (safeGet(activeDialogue, "SelectedAnswer") ~= nil or safeGet(activeDialogue, "History") ~= nil)
end

local function findDialogueWidget()
  if Ext.UI == nil or Ext.UI.GetRoot == nil then
    Capture.LastScanResult = "ui_root_api_unavailable"
    Capture.UiRootFailures = Capture.UiRootFailures + 1
    return nil
  end
  local ok, root = pcall(function() return Ext.UI.GetRoot() end)
  if not ok or root == nil then
    Capture.LastScanResult = ok and "ui_root_missing" or "ui_root_error"
    Capture.UiRootFailures = Capture.UiRootFailures + 1
    return nil
  end

  Capture.UiRootAcquisitions = Capture.UiRootAcquisitions + 1
  Capture.WidgetDiscoveryScans = Capture.WidgetDiscoveryScans + 1

  if widgetHasDialogueState(root) then
    Capture.DialogueViewModelDirectHits = Capture.DialogueViewModelDirectHits + 1
    return root
  end

  -- AnswerSelected is the unique committed-answer display in Larian's shipped
  -- DialogueTemplates.xaml. Its inherited DataContext is the dialogue widget
  -- view model, so prefer this constant-time lookup before walking UI roots.
  local answerSelected = safeCall(root, "Find", "AnswerSelected")
  if answerSelected ~= nil and widgetHasDialogueState(answerSelected) then
    Capture.SelectedAnswerAnchorHits = Capture.SelectedAnswerAnchorHits + 1
    return answerSelected
  end

  for _, widgetName in ipairs({"Dialogue", "Dialogue_c"}) do
    local node = safeCall(root, "Find", widgetName)
    if node ~= nil and widgetHasDialogueState(node) then
      Capture.SelectedAnswerFallbackHits = Capture.SelectedAnswerFallbackHits + 1
      return node
    end
  end

  local contentRoot = safeCall(root, "Find", "ContentRoot")
  if contentRoot ~= nil then Capture.ContentRootFindHits = Capture.ContentRootFindHits + 1 end
  if contentRoot ~= nil and widgetHasDialogueState(contentRoot) then
    Capture.DialogueViewModelDirectHits = Capture.DialogueViewModelDirectHits + 1
    return contentRoot
  end

  -- Do not call VisualChild or walk the Noesis tree. That access crashes in
  -- BG3ScriptExtender's property marshal, and pcall does not catch it. The
  -- crash backtrace is tick -> scanSelectedAnswer -> findDialogueWidget ->
  -- safeCall(VisualChild). Find() above is the lookup that stays.
  Capture.SelectedAnswerAnchorMisses = Capture.SelectedAnswerAnchorMisses + 1
  Capture.LastScanResult = "dialogue_view_model_missing"
  return nil
end

local function selectedAnswerFromDialogueWidget(widget)
  local selectedCharacter, activeDialogue = dialogueStateFromContext(safeGet(widget, "DataContext"))
  local selectedAnswer = safeGet(activeDialogue, "SelectedAnswer")
  if selectedAnswer == nil then return nil, "", objectText(safeGet(selectedCharacter, "Name")), activeDialogue end
  return selectedAnswer,
    objectText(safeGet(selectedAnswer, "BodyText")),
    objectText(safeGet(selectedCharacter, "Name")),
    activeDialogue
end

local function historySpeakerName(item)
  local name = objectText(safeGet(item, "SpeakerName"))
  if name ~= "" then return name end
  local speaker = safeGet(item, "Speaker")
  if speaker ~= nil then
    name = objectText(safeGet(speaker, "Name"))
  end
  return name
end

local function orderedHistoryItems(items)
  local ordered = {}
  local ok, err = pcall(function()
    for key, item in pairs(items) do
      table.insert(ordered, {
        key = tostring(key),
        order = tonumber(key) or (#ordered + 1),
        item = item
      })
      if #ordered >= 512 then break end
    end
  end)
  if not ok then return nil, err end
  table.sort(ordered, function(left, right)
    if left.order == right.order then return left.key < right.key end
    return left.order < right.order
  end)
  return ordered, nil
end

local function scanDialogueHistory(activeDialogue, selectedSpeakerName)
  local history = safeGet(activeDialogue, "History")
  local items = safeGet(history, "Items")
  if items == nil then return end

  local ordered, scanError = orderedHistoryItems(items)
  if ordered == nil then
    Capture.HistoryScanErrors = Capture.HistoryScanErrors + 1
    Capture.LastScanResult = "dialogue_history_error:" .. tostring(scanError)
    return
  end
  Capture.HistoryScans = Capture.HistoryScans + 1
  Capture.HistoryLastCount = #ordered

  -- History.Items is rebuilt and reindexed whenever a choice is committed.
  -- Collection keys and nested dialog instance ids are therefore not stable
  -- row identities. Reconcile the normalized committed sequence instead: an
  -- append publishes only its new suffix, a transient shrink publishes
  -- nothing, and a rolling list can continue from a previous suffix overlap.
  local rows = {}
  local currentSeen = {}
  for _, entry in ipairs(ordered) do
    local bodyText = objectText(safeGet(entry.item, "BodyText"))
    local lineType = objectText(safeGet(entry.item, "LineType"))
    local parsedSpeaker, parsedLine = parseCombined(bodyText)
    local lineTypeText = lower(lineType)
    -- In the live dialogue-history model Tav is Avatar.  Player is also used
    -- for ordinary spoken rows (for example Shadowheart), so treating Player
    -- as a selected answer duplicates/misattributed NPC dialogue.
    local avatarLine = lineTypeText == "avatar"
    local narratorLine = lineTypeText == "narrator"
    local speakerName = parsedSpeaker or historySpeakerName(entry.item)
    local line = parsedLine or bodyText
    if avatarLine and speakerName == "" then speakerName = selectedSpeakerName end
    if narratorLine and speakerName == "" then speakerName = "Narrator" end
    -- Companion/NPC rows had no fallback here at all: unlike the avatar
    -- (player) line above, which falls back to selectedSpeakerName, a row
    -- whose own item/BodyText never yielded a speaker name was simply
    -- dropped below via Capture.HistoryParseMisses. That is the confirmed
    -- cause of companion lines being captured far less reliably than player
    -- lines: BG3AI's own generated (Speak) dialog instances frequently expose
    -- no resolvable per-row speaker in the transient history view model.
    -- Fall back to the server-resolved speaker for the instance this
    -- transcript is currently pinned to (see Capture.KnownInstanceSpeakerNames
    -- / the "start" dialogue_capture_window handler above), which is
    -- authoritative for exactly this case: a BG3AI-generated dialog instance
    -- has exactly one known speaker for its whole run. Prefer
    -- Capture.ActiveGeneratedInstanceId first -- it tracks the latest known
    -- generated instance independent of whatever Capture.TranscriptInstance
    -- happens to be pinned to right now, which matters because generated
    -- instances are no longer allowed to steal that pin (see the capture-
    -- window handler below). Capture.TranscriptInstance remains as a
    -- fallback for the ordinary case where the transcript actually is
    -- pinned to the generated instance itself.
    if not avatarLine and not narratorLine and speakerName == "" then
      local knownSpeaker = Capture.KnownInstanceSpeakerNames[tostring(Capture.ActiveGeneratedInstanceId or "")]
      if knownSpeaker == nil or knownSpeaker == "" then
        knownSpeaker = Capture.KnownInstanceSpeakerNames[tostring(Capture.TranscriptInstance or "")]
      end
      if knownSpeaker ~= nil and knownSpeaker ~= "" then
        speakerName = knownSpeaker
      end
    end

    local seenKey = tostring(entry.key)
    local signature = lower(normalize(lineType) .. "|" .. normalize(speakerName) .. "|" .. normalize(line))
    if bodyText ~= "" then
      currentSeen[seenKey] = signature
      table.insert(rows, {
        key = seenKey,
        signature = signature,
        line_type = lineType,
        line_type_text = lineTypeText,
        speaker_name = speakerName,
        text = line,
        avatar = avatarLine,
        narrator = narratorLine
      })
    end
  end
  Capture.HistorySeen = currentSeen

  local previous = Capture.HistorySnapshot or {}
  local commonPrefix = 0
  while commonPrefix < #previous and commonPrefix < #rows
      and previous[commonPrefix + 1] == rows[commonPrefix + 1].signature do
    commonPrefix = commonPrefix + 1
  end

  -- BG3 briefly exposes a shorter prefix while rebuilding the same view
  -- model. Keep the longer snapshot so restored rows are not replayed.
  if #rows < #previous and commonPrefix == #rows then
    return
  end

  local publishFrom = 1
  if commonPrefix == #previous then
    publishFrom = commonPrefix + 1
  elseif commonPrefix > 0 then
    publishFrom = commonPrefix + 1
  else
    local overlap = 0
    local maximum = math.min(#previous, #rows)
    for candidate = maximum, 1, -1 do
      local matches = true
      for offset = 1, candidate do
        if previous[#previous - candidate + offset] ~= rows[offset].signature then
          matches = false
          break
        end
      end
      if matches then
        overlap = candidate
        break
      end
    end
    publishFrom = overlap + 1
  end

  local snapshot = {}
  for index, row in ipairs(rows) do snapshot[index] = row.signature end
  Capture.HistorySnapshot = snapshot

  local changed = false
  for rowIndex = publishFrom, #rows do
    local row = rows[rowIndex]
    if row ~= nil then
      changed = true
      Capture.HistoryItemsObserved = Capture.HistoryItemsObserved + 1
      local record = {
        index = row.key,
        line_type = row.line_type,
        speaker_name = row.speaker_name,
        text = row.text
      }
      table.insert(Capture.RecentHistory, record)
      while #Capture.RecentHistory > 40 do table.remove(Capture.RecentHistory, 1) end

      local supportedType = row.avatar or row.narrator
        or row.line_type_text == "npc" or row.line_type_text == "player"
      if supportedType and (row.avatar or row.speaker_name ~= "") then
        if row.avatar then
          Capture.HistoryPlayerTextSeen[lower(normalize(row.text))] = monotonic()
        end
        publishHistoryLine(row.key, row.line_type, row.speaker_name, row.text)
      else
        Capture.HistoryParseMisses = Capture.HistoryParseMisses + 1
      end
    end
  end
  if changed then writeProbe(true) end
end

local function scanSelectedAnswer()
  local now = monotonic()
  -- DialogEnded can reach the client before the final committed answer is
  -- sampled. Keep using the stopped instance token during the short server
  -- grace window; the view model retains SelectedAnswer for 4.4 seconds.
  if not captureWindowHasInstance() and now > tonumber(Capture.FocusedUntil or 0) then
    Capture.SelectedAnswerVisible = false
    Capture.LastSelectedAnswerObject = ""
    Capture.LastSelectedAnswerText = ""
    Capture.LastSelectedAnswerSpeaker = ""
    Capture.SelectedAnswerPendingSince = -1
    return
  end

  -- Never retain Noesis userdata across frames. BG3 destroys and recreates
  -- Dialogue/AnswerSelected visuals between nested dialogs, and even reading a
  -- cached expired UIWidget can escape the property pcall in the extender's
  -- native parameter marshal. Resolve a fresh anchor for every sample.
  Capture.DialogueWidget = nil
  local widget = findDialogueWidget()
  if widget == nil then return end

  local selectedAnswer, bodyText, speakerName, activeDialogue = selectedAnswerFromDialogueWidget(widget)
  scanDialogueHistory(activeDialogue, speakerName)
  if selectedAnswer == nil or bodyText == "" then
    Capture.SelectedAnswerVisible = false
    Capture.LastSelectedAnswerObject = ""
    Capture.LastSelectedAnswerText = ""
    Capture.LastSelectedAnswerSpeaker = ""
    Capture.SelectedAnswerPendingSince = -1
    return
  end

  Capture.SelectedAnswerObservations = Capture.SelectedAnswerObservations + 1
  Capture.LastScanResult = "selected_answer_observed"
  -- Keep only scalar state; even tostring(userdata) can cross the native
  -- lifetime boundary while BG3 replaces a dialogue view model.
  local objectIdentity = bodyText
  local changed = not Capture.SelectedAnswerVisible
    or objectIdentity ~= tostring(Capture.LastSelectedAnswerObject or "")
    or bodyText ~= tostring(Capture.LastSelectedAnswerText or "")
  Capture.SelectedAnswerVisible = true
  Capture.LastSelectedAnswerObject = objectIdentity
  Capture.LastSelectedAnswerText = bodyText
  Capture.LastSelectedAnswerSpeaker = speakerName
  if changed then
    -- SelectedAnswer can surface just before its authoritative Avatar history
    -- row. Give History.Items a few scans to publish the committed indexed row
    -- first; the fallback remains available if history never catches up.
    Capture.SelectedAnswerPendingSince = now
  end
  local pendingSince = tonumber(Capture.SelectedAnswerPendingSince or -1)
  if pendingSince >= 0 and now - pendingSince >= 200 then
    local historySeenAt = tonumber(Capture.HistoryPlayerTextSeen[lower(normalize(bodyText))])
    if historySeenAt == nil or now - historySeenAt > 2500 then
      publishSelectedAnswer(bodyText, speakerName)
    end
    Capture.SelectedAnswerPendingSince = -1
    writeProbe(true)
  end
end

local function collectNamedVisuals(root, wantedName, limit, maxMatches)
  local matches = {}
  local combined = {}
  local stack = {{node = root, path = "0", context = "root"}}
  local count = 0
  while #stack > 0 and count < limit and #matches < maxMatches do
    local current = table.remove(stack)
    local node = current.node
    if node ~= nil then
      count = count + 1
      local typeName = tostring(safeGet(node, "Type") or "")
      local typeText = lower(typeName)
      local textLike = string.find(typeText, "text", 1, true) ~= nil
        or string.find(typeText, "label", 1, true) ~= nil
        or string.find(typeText, "subtitle", 1, true) ~= nil
      local name = scalarText(safeGet(node, "Name"))
      local properties = textLike and readProperties(node) or {}
      if name == "" and textLike then
        name = scalarText(properties.Name)
      end
      local context = string.sub(current.context .. "/" .. typeName .. "#" .. name, -900)
      if name == wantedName then
        table.insert(matches, {
          node = node,
          path = current.path,
          name = name,
          context = context,
          allow_hidden = string.find(lower(context), "history", 1, true) ~= nil,
          method = string.find(lower(context), "history", 1, true) ~= nil
            and "client_ui_dialogue_history_text"
            or "client_ui_focused_dialogue_text"
        })
      end
      if textLike and #combined < 64 then
        local valueText = textFromNode(node, properties)
        local speaker = parseCombined(valueText)
        local contextText = lower(context)
        local historyContext = string.find(contextText, "history", 1, true) ~= nil
        local visible = isVisible(properties)
        local rejectedContext = string.find(contextText, "answertext", 1, true) ~= nil
          or string.find(contextText, "answerlist", 1, true) ~= nil
          or string.find(contextText, "dialogchoices", 1, true) ~= nil
        if speaker ~= nil
            and not rejectedContext
            and (visible or containsWord(context, contextWords)) then
          table.insert(combined, {
            node = node,
            path = current.path,
            name = name,
            context = context,
            allow_hidden = not visible,
            method = historyContext and "client_ui_dialogue_history_text"
              or "client_ui_dialogue_combined_text"
          })
        end
      end
      local childCount = tonumber(safeGet(node, "VisualChildrenCount")) or 0
      for childIndex = childCount, 1, -1 do
        local child = safeCall(node, "VisualChild", childIndex)
        if child ~= nil then
          table.insert(stack, {
            node = child,
            path = current.path .. "/" .. tostring(childIndex),
            context = context
          })
        end
      end
    end
  end
  return matches, count, combined
end

local function focusedTextValues(item)
  local values = {}
  local function addValue(node, path)
    local properties = readProperties(node)
    local valueText, field = textFromNode(node, properties)
    if valueText ~= "" and #valueText <= 2000
        and (isVisible(properties) or item.allow_hidden == true) then
      table.insert(values, {
        node = node,
        path = path,
        properties = properties,
        text = valueText,
        field = field
      })
    end
  end

  addValue(item.node, item.path)
  if #values > 0 then return values end

  -- Some dialogue-history templates put the repeated name on a container and
  -- the combined text (or speaker/line pair) on immediate descendants.
  local stack = {}
  local childCount = tonumber(safeGet(item.node, "VisualChildrenCount")) or 0
  for childIndex = childCount, 1, -1 do
    local child = safeCall(item.node, "VisualChild", childIndex)
    if child ~= nil then
      table.insert(stack, {node = child, path = item.path .. "/" .. tostring(childIndex)})
    end
  end
  local count = 0
  while #stack > 0 and count < 64 and #values < 8 do
    local current = table.remove(stack)
    count = count + 1
    addValue(current.node, current.path)
    local nestedCount = tonumber(safeGet(current.node, "VisualChildrenCount")) or 0
    for childIndex = nestedCount, 1, -1 do
      local child = safeCall(current.node, "VisualChild", childIndex)
      if child ~= nil then
        table.insert(stack, {node = child, path = current.path .. "/" .. tostring(childIndex)})
      end
    end
  end
  return values
end

local function scanFocusedDialogueText(allowWalk)
  if Ext.UI == nil or Ext.UI.GetRoot == nil then return end
  local ok, root = pcall(function() return Ext.UI.GetRoot() end)
  if not ok or root == nil then return end

  Capture.ScanTicks = Capture.ScanTicks + 1
  local candidates = {}
  local direct = safeCall(root, "Find", "TextBodyContainer")
  if direct ~= nil then
    Capture.DirectFindHits = Capture.DirectFindHits + 1
    table.insert(candidates, {node = direct, path = "direct"})
  end

  local walkedNodes = 0
  if allowWalk then
    local walked, combined
    walked, walkedNodes, combined = collectNamedVisuals(root, "TextBodyContainer", 12000, 32)
    Capture.WalkScans = Capture.WalkScans + 1
    Capture.WalkNodes = Capture.WalkNodes + walkedNodes
    for _, item in ipairs(walked) do table.insert(candidates, item) end
    Capture.CombinedMatches = Capture.CombinedMatches + #combined
    for _, item in ipairs(combined) do table.insert(candidates, item) end
  end

  Capture.MatchedWidgets = Capture.MatchedWidgets + #candidates
  Capture.LastScanResult = "direct=" .. tostring(direct ~= nil)
    .. " walk=" .. tostring(allowWalk)
    .. " nodes=" .. tostring(walkedNodes)
    .. " matches=" .. tostring(#candidates)

  local baselineHistory = allowWalk and Capture.HistoryBaselinePending == true
  for _, item in ipairs(candidates) do
    local visibleValues = focusedTextValues(item)
    local anyChanged = false
    local publishedCombined = false
    for _, value in ipairs(visibleValues) do
      local identity = "focused|" .. tostring(value.path) .. "|" .. tostring(value.field or "")
      local changed = Capture.FocusedSeen[identity] ~= value.text
      Capture.FocusedSeen[identity] = value.text
      local historyBaselineValue = baselineHistory
        and (tostring(item.method or "") == "client_ui_dialogue_history_text"
          or item.allow_hidden == true)
      local eligibleChanged = changed and not historyBaselineValue
      anyChanged = anyChanged or eligibleChanged
      if eligibleChanged then
        local speaker, line = parseCombined(value.text)
        local candidate = {
          text = value.text,
          type_name = tostring(safeGet(value.node, "Type") or "TextBlock"),
          name = tostring(item.name or "TextBodyContainer"),
          field = value.field,
          context = tostring(item.context or "focused/ls.UIWidget#Dialogue/TextBlock#TextBodyContainer"),
          context_relevant = true,
          strict_context = true,
          combined = speaker ~= nil,
          changed = true,
          path = tostring(value.path),
          parent = "focused/DialogueContainer"
        }
        recordProbe(candidate)
        if speaker ~= nil then
          publishedCombined = true
          publish(speaker, line, {
            context = candidate.context,
            type_name = candidate.type_name,
            name = candidate.name,
            method = tostring(item.method or "client_ui_focused_dialogue_text")
          })
        end
      end
    end
    if anyChanged and not publishedCombined and #visibleValues == 2 then
      local first, second = visibleValues[1], visibleValues[2]
      local speakerValue = #first.text <= #second.text and first or second
      local lineValue = speakerValue == first and second or first
      if not plausibleSpeaker(speakerValue.text) then
        speakerValue, lineValue = lineValue, speakerValue
      end
      if #speakerValue.text <= 64 and plausibleSpeaker(speakerValue.text) and #lineValue.text >= 2 then
        publish(speakerValue.text, lineValue.text, {
          context = "focused/ls.UIWidget#Dialogue/TextBodyContainer",
          type_name = tostring(safeGet(lineValue.node, "Type") or "TextBlock"),
          name = tostring(item.name or "TextBodyContainer"),
          method = tostring(item.method or "client_ui_focused_dialogue_text")
        })
      end
    end
  end
  if allowWalk then Capture.HistoryBaselinePending = false end
  if allowWalk or direct ~= nil then writeProbe(false) end
end

local function scan()
  if Ext.UI == nil or Ext.UI.GetRoot == nil then return end
  local ok, root = pcall(function() return Ext.UI.GetRoot() end)
  if not ok or root == nil then return end

  local stack = {{node = root, context = "root", path = "0", parent_path = ""}}
  local visited = {}
  local candidates = {}
  local splitCandidates = {}
  local count = 0
  while #stack > 0 and count < 12000 do
    local current = table.remove(stack)
    local node = current.node
    local key = current.path
    if node ~= nil and visited[key] ~= true then
      visited[key] = true
      count = count + 1
      local typeName = tostring(safeGet(node, "Type") or "")
      local name = scalarText(safeGet(node, "Name"))
      local typeText = lower(typeName)
      local textLike = string.find(typeText, "text", 1, true) ~= nil
        or string.find(typeText, "label", 1, true) ~= nil
        or string.find(typeText, "subtitle", 1, true) ~= nil
      local properties = textLike and readProperties(node) or {}
      if name == "" and textLike then
        name = scalarText(properties.Name)
      end
      local context = current.context .. "/" .. typeName .. "#" .. name
      local valueText, field = textLike and textFromNode(node, properties) or "", ""
      if valueText ~= "" and #valueText <= 2000 and isVisible(properties) then
        local identity = current.path .. "|" .. field
        local changed = Capture.Seen[identity] ~= valueText
        Capture.Seen[identity] = valueText
        local speaker, line = parseCombined(valueText)
        local candidate = {
          text = valueText,
          type_name = typeName,
          name = name,
          field = field,
          context = string.sub(context, -900),
          context_relevant = containsWord(context, contextWords),
          strict_context = containsWord(context, strictContextWords),
          combined = speaker ~= nil,
          changed = changed,
          parent = current.parent_path
        }
        if candidate.strict_context and not candidate.combined then
          table.insert(splitCandidates, candidate)
        end
        if changed then
          table.insert(candidates, candidate)
          recordProbe(candidate)
          if speaker ~= nil and candidate.context_relevant then
            publish(speaker, line, {
              context = candidate.context,
              type_name = typeName,
              name = name,
              method = "client_ui_combined_text"
            })
          end
        end
      end

      local childCount = tonumber(safeGet(node, "VisualChildrenCount")) or 0
      for childIndex = childCount, 1, -1 do
        local child = safeCall(node, "VisualChild", childIndex)
        if child ~= nil then
          table.insert(stack, {
            node = child,
            context = context,
            path = current.path .. "/" .. tostring(childIndex),
            parent_path = current.path
          })
        end
      end
    end
  end

  -- Only pair an unambiguous two-text strict subtitle/overhead container.
  -- Generic dialog containers may contain unselected player choices.
  local groups = {}
  for _, candidate in ipairs(splitCandidates) do
    if candidate.parent ~= "" then
      groups[candidate.parent] = groups[candidate.parent] or {}
      table.insert(groups[candidate.parent], candidate)
    end
  end
  for _, group in pairs(groups) do
    if #group == 2 and (group[1].changed or group[2].changed) then
      local first, second = group[1], group[2]
      local speakerCandidate = #first.text <= #second.text and first or second
      local lineCandidate = speakerCandidate == first and second or first
      if #speakerCandidate.text <= 64 and plausibleSpeaker(speakerCandidate.text) and #lineCandidate.text >= 2 then
        publish(speakerCandidate.text, lineCandidate.text, {
          context = lineCandidate.context,
          type_name = lineCandidate.type_name,
          name = lineCandidate.name,
          method = "client_ui_split_subtitle"
        })
      end
    end
  end

  if #candidates > 0 then writeProbe(false) end
end

local function captureWindowActive()
  for _, active in pairs(Capture.ActiveInstances) do
    if active ~= nil then return true end
  end
  return monotonic() <= tonumber(Capture.FocusedUntil or 0)
end

captureWindowHasInstance = function()
  for _, active in pairs(Capture.ActiveInstances) do
    if active ~= nil then return true end
  end
  return false
end

local function tick(generation)
  if not Capture.ScanRunning or generation ~= Capture.ScanGeneration then return end
  Capture.TimerTickCount = Capture.TimerTickCount + 1
  Capture.LastTimerTick = monotonic()
  local now = monotonic()
  if BG3AI.Config == nil or BG3AI.Config.ClientSelectedAnswerCaptureEnabled ~= false then
    local selectedOk, selectedError = pcall(scanSelectedAnswer)
    if not selectedOk then
      Capture.DialogueWidget = nil
      Capture.SelectedAnswerScanErrors = Capture.SelectedAnswerScanErrors + 1
      Capture.LastScanResult = "selected_answer_error:" .. tostring(selectedError)
      writeProbe(true)
      log("selected player answer scan failed: " .. tostring(selectedError))
    end
  end
  local windowActive = captureWindowActive()
  local ungatedFindDue = now >= tonumber(Capture.NextUngatedFindAt or 0)
  if windowActive or ungatedFindDue then
    if not windowActive then Capture.NextUngatedFindAt = now + 250 end
    if BG3AI.Config ~= nil and BG3AI.Config.ClientDialogueFocusedScanEnabled ~= false then
      local allowWalk = captureWindowHasInstance() and now >= tonumber(Capture.NextWalkAt or 0)
      if allowWalk then Capture.NextWalkAt = now + 250 end
      local focusedOk, focusedError = pcall(scanFocusedDialogueText, allowWalk)
      if not focusedOk then
        Capture.LastScanResult = "error:" .. tostring(focusedError)
        writeProbe(true)
        log("focused dialogue UI scan failed: " .. tostring(focusedError))
      end
    end
    if BG3AI.Config ~= nil and BG3AI.Config.ClientDialogueUiScanEnabled == true then
      local fullOk, fullError = pcall(scan)
      if not fullOk then log("full dialogue UI scan failed: " .. tostring(fullError)) end
    end
  end
  Ext.Timer.WaitForRealtime(150, function()
    tick(generation)
  end)
end

local function start(reason)
  reason = tostring(reason or "unspecified")
  -- The load lifecycle can invalidate a timer after an earlier phase has set
  -- ScanRunning. Always create a new generation instead of trusting that flag;
  -- callbacks from an older live generation stop themselves when they next run.
  Capture.ScanGeneration = Capture.ScanGeneration + 1
  local generation = Capture.ScanGeneration
  local selectedEnabled = BG3AI.Config == nil or BG3AI.Config.ClientSelectedAnswerCaptureEnabled ~= false
  local focusedEnabled = BG3AI.Config ~= nil and BG3AI.Config.ClientDialogueFocusedScanEnabled ~= false
  local fullEnabled = BG3AI.Config ~= nil and BG3AI.Config.ClientDialogueUiScanEnabled == true
  if not selectedEnabled and not focusedEnabled and not fullEnabled then
    Capture.ScanRunning = false
    log("client dialogue display capture disabled; using server capture")
    return
  end
  Capture.ScanRunning = true
  Capture.LastStartReason = reason
  Capture.LastScanResult = "started:" .. reason
  Ext.Timer.WaitForRealtime(1, function()
    tick(generation)
  end)
  Ext.Timer.WaitForRealtime(1000, function()
    if generation == Capture.ScanGeneration then writeProbe(true) end
  end)
  log("client dialogue capture started selected_answer=" .. tostring(selectedEnabled)
    .. " focused=" .. tostring(focusedEnabled)
    .. " full_tree=" .. tostring(fullEnabled)
    .. " reason=" .. reason)
end

local function resetCommittedTranscriptState()
  Capture.HistorySeen = {}
  Capture.HistoryPlayerTextSeen = {}
  Capture.HistorySnapshot = {}
  Capture.HistoryLastCount = 0
  Capture.RecentHistory = {}
  Capture.SelectedAnswerVisible = false
  Capture.LastSelectedAnswerObject = ""
  Capture.LastSelectedAnswerText = ""
  Capture.LastSelectedAnswerSpeaker = ""
  Capture.SelectedAnswerPendingSince = -1
end

if BG3AI.Channels ~= nil and BG3AI.Channels.DialogueCaptureWindow ~= nil then
  BG3AI.Channels.DialogueCaptureWindow:SetHandler(function(data)
    if type(data) ~= "table" or tostring(data.type or "") ~= "dialogue_capture_window" then
      return
    end
    -- Client Lua may be loaded or reloaded after SessionLoaded has already
    -- fired. The server window is itself authoritative lifecycle evidence, so
    -- never let a live dialogue remain unscanned just because that one-shot
    -- startup event was missed.
    start("capture_window")
    Capture.WindowMessages = Capture.WindowMessages + 1
    local instanceId = tostring(data.instance_id or "")
    local eventName = tostring(data.event_name or "")
    if tostring(data.action or "") == "start" and instanceId ~= "" then
      -- Authoritative speaker for a BG3AI-generated (Speak) dialog instance,
      -- resolved server-side (Speech.GeneratedDialogs[instanceId].speaker via
      -- displayNameForGuid) since the client's own History.Items scan often
      -- cannot resolve a speaker for these synthetic one-off instances at all
      -- (see the companion/NPC fallback in scanDialogueHistory). Empty for an
      -- ordinary, non-generated dialog -- nothing to store in that case.
      local knownSpeakerName = tostring(data.speaker_name or "")
      if knownSpeakerName ~= "" then
        Capture.KnownInstanceSpeakerNames[instanceId] = knownSpeakerName
      end
      -- is_generated marks this instance as a BG3AI-generated (Speak) one-off
      -- line rather than a genuine new conversation. Track it separately so
      -- scanDialogueHistory's companion-speaker fallback can still find it,
      -- without ever letting it seize Capture.TranscriptInstance below --
      -- that seizure + the resetCommittedTranscriptState() it triggered was
      -- wiping the player's own in-progress conversation tracking baseline
      -- mid-stream, intermittently dropping player lines from the log.
      local isGeneratedInstance = data.is_generated == true
      if isGeneratedInstance then
        Capture.ActiveGeneratedInstanceId = instanceId
      end
      if Capture.ActiveInstances[instanceId] == nil then
        Capture.WindowSequence = Capture.WindowSequence + 1
        Capture.LastWindowToken = instanceId .. ":" .. tostring(Capture.WindowSequence)
        Capture.FocusedSeen = {}
        Capture.HistoryBaselinePending = true
        -- AutomatedDialogStarted also fires for unrelated ambient actors while
        -- an old companion view model remains resident. A server capture window
        -- is therefore not an authoritative client transcript boundary: keep
        -- committed-row and SelectedAnswer dedupe state across these windows.
        Capture.ActiveInstances[instanceId] = Capture.LastWindowToken
      end
      -- One on-screen conversation can create additional DialogStarted and
      -- automated nested instances for individual branches. Pin the committed
      -- History.Items stream to the first still-active focused instance; a
      -- nested branch must not reset or steal its transcript window.
      local trackedTranscript = tostring(Capture.TranscriptInstance or "")
      local trackedStillActive = trackedTranscript ~= ""
        and Capture.ActiveInstances[trackedTranscript] ~= nil
      -- A generated instance's own DialogStarted must never steal the
      -- transcript pin or reset the player's committed transcript state --
      -- see the is_generated handling above and Capture.ActiveGeneratedInstanceId.
      if eventName == "DialogStarted" and not trackedStillActive and not isGeneratedInstance then
        Capture.TranscriptInstance = instanceId
        Capture.LastTranscriptInstance = instanceId
        Capture.TranscriptWindowToken = tostring(Capture.ActiveInstances[instanceId] or Capture.LastWindowToken)
        resetCommittedTranscriptState()
      end
      Capture.FocusedUntil = monotonic() + 1500
      Capture.NextWalkAt = 0
      Capture.NextDialogueViewModelWalkAt = 0
    elseif tostring(data.action or "") == "stop" then
      if instanceId ~= "" then
        local token = Capture.ActiveInstances[instanceId]
        if token ~= nil and tostring(Capture.TranscriptInstance or "") == "" then
          Capture.LastWindowToken = token
        end
        Capture.ActiveInstances[instanceId] = nil
        Capture.KnownInstanceSpeakerNames[instanceId] = nil
        if tostring(Capture.ActiveGeneratedInstanceId or "") == instanceId then
          Capture.ActiveGeneratedInstanceId = ""
        end
        if tostring(Capture.TranscriptInstance or "") == instanceId then
          Capture.LastWindowToken = tostring(Capture.TranscriptWindowToken or token or Capture.LastWindowToken)
          Capture.TranscriptInstance = ""
        end
      end
      Capture.FocusedUntil = monotonic() + 1500
    end
    writeProbe(true)
  end)
end

Ext.Events.SessionLoaded:Subscribe(function()
  -- Clear window-local state set by an earlier load phase, then force a fresh
  -- loop; ordinary realtime timers are not persistent load-session handles.
  Capture.ScanRunning = false
  Capture.ActiveInstances = {}
  Capture.KnownInstanceSpeakerNames = {}
  Capture.ActiveGeneratedInstanceId = ""
  Capture.FocusedUntil = 0
  Capture.LastWindowToken = ""
  Capture.LastTranscriptInstance = ""
  Capture.TranscriptInstance = ""
  Capture.TranscriptWindowToken = ""
  Capture.HistoryBaselinePending = true
  resetCommittedTranscriptState()
  Capture.TimerTickCount = 0
  Capture.LastTimerTick = 0
  start("session_loaded")
end)
Ext.Events.ResetCompleted:Subscribe(function()
  Capture.ScanRunning = false
  Capture.Seen = {}
  Capture.Probe = {}
  Capture.ActiveInstances = {}
  Capture.KnownInstanceSpeakerNames = {}
  Capture.ActiveGeneratedInstanceId = ""
  Capture.FocusedUntil = 0
  Capture.FocusedSeen = {}
  Capture.WindowSequence = 0
  Capture.LastWindowToken = ""
  Capture.LastTranscriptInstance = ""
  Capture.TranscriptInstance = ""
  Capture.TranscriptWindowToken = ""
  Capture.WindowMessages = 0
  Capture.ScanTicks = 0
  Capture.TimerTickCount = 0
  Capture.LastTimerTick = 0
  Capture.DirectFindHits = 0
  Capture.WalkScans = 0
  Capture.WalkNodes = 0
  Capture.MatchedWidgets = 0
  Capture.CombinedMatches = 0
  Capture.HistoryBaselinePending = true
  Capture.LastScanResult = "reset"
  Capture.NextWalkAt = 0
  Capture.NextUngatedFindAt = 0
  Capture.DialogueWidget = nil
  Capture.WidgetDiscoveryScans = 0
  Capture.UiRootAcquisitions = 0
  Capture.UiRootFailures = 0
  Capture.DialogueViewModelDirectHits = 0
  Capture.DialogueViewModelWalkHits = 0
  Capture.DialogueViewModelWalks = 0
  Capture.DialogueViewModelWalkNodes = 0
  Capture.NextDialogueViewModelWalkAt = 0
  Capture.DialogueContextChecks = 0
  Capture.CurrentPlayerContextHits = 0
  Capture.SelectedCharacterContextHits = 0
  Capture.CharacterPropertiesContextHits = 0
  Capture.ActiveDialogueContextHits = 0
  Capture.SelectedAnswerContextHits = 0
  Capture.HistoryContextHits = 0
  Capture.ContentRootFindHits = 0
  Capture.ContentViewFindHits = 0
  Capture.SelectedAnswerAnchorHits = 0
  Capture.SelectedAnswerFallbackHits = 0
  Capture.SelectedAnswerAnchorMisses = 0
  Capture.SelectedAnswerScanErrors = 0
  Capture.SelectedAnswerObservations = 0
  Capture.SelectedAnswerPublishes = 0
  Capture.SelectedAnswerVisible = false
  Capture.LastSelectedAnswerText = ""
  Capture.LastSelectedAnswerObject = ""
  Capture.LastSelectedAnswerSpeaker = ""
  Capture.SelectedAnswerPendingSince = -1
  Capture.HistorySeen = {}
  Capture.HistoryPlayerTextSeen = {}
  Capture.HistorySnapshot = {}
  Capture.HistoryLastCount = 0
  Capture.HistoryScans = 0
  Capture.HistoryItemsObserved = 0
  Capture.HistoryPublishes = 0
  Capture.HistoryParseMisses = 0
  Capture.HistoryScanErrors = 0
  Capture.RecentHistory = {}
  start("reset_completed")
end)
