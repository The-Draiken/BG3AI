BG3AI = BG3AI or {}
BG3AI.DialogCapture = BG3AI.DialogCapture or {}

local Capture = BG3AI.DialogCapture
local unpackResults = table.unpack or unpack

Capture.Active = Capture.Active or {}
Capture.Polling = Capture.Polling or false
Capture.InstanceSpeakerActors = Capture.InstanceSpeakerActors or {}
Capture.RecentDialogStates = Capture.RecentDialogStates or {}
Capture.Outbox = Capture.Outbox or {}
Capture.NextCaptureId = Capture.NextCaptureId or 0
Capture.ClientDisplayedSeen = Capture.ClientDisplayedSeen or {}
Capture.PendingDialogueLogs = Capture.PendingDialogueLogs or {}
Capture.DialogueLogGeneration = Capture.DialogueLogGeneration or 0

local function log(message)
  BG3AI.DebugLog("DialogCapture", message)
end

local function getConfig()
  return BG3AI and BG3AI.Config or {}
end

local function nowText()
  return tostring(Ext.Timer.MonotonicTime())
end

local function exists(value)
  return type(value) ~= "nil"
end

local function safeGet(object, key)
  if not exists(object) then
    return false, nil
  end

  return pcall(function()
    return object[key]
  end)
end

local function safeCall(label, fn)
  local result = {pcall(fn)}
  if result[1] then
    table.remove(result, 1)
    return true, unpackResults(result)
  end

  log(label .. " failed: " .. tostring(result[2]))
  return false, nil
end

local function stringify(payload)
  if BG3AI.Names ~= nil then
    pcall(BG3AI.Names.CleanNameFields, payload)
  end
  local ok, result = pcall(function()
    return Ext.Json.Stringify(payload, {
      Beautify = true,
      StringifyInternalTypes = true
    })
  end)

  if ok and result ~= nil then
    return result
  end

  return '{"type":"dialog_capture_stringify_failed"}'
end

local function safeDump(value, limit)
  if Ext.DumpExport == nil then
    return nil
  end

  local ok, dumped = pcall(function()
    return Ext.DumpExport(value)
  end)

  if not ok or dumped == nil then
    return nil
  end

  dumped = tostring(dumped)
  limit = limit or 12000
  if string.len(dumped) > limit then
    return string.sub(dumped, 1, limit) .. "...<truncated>"
  end

  return dumped
end

local function outPath(fileName)
  if BG3AI.Bridge ~= nil and BG3AI.Bridge.OutPath ~= nil then
    return BG3AI.Bridge.OutPath(fileName)
  end

  return (getConfig().BridgeOut or "BG3AIApp/Out") .. "/" .. tostring(fileName)
end

local function bridgeFile(key, fallback)
  if BG3AI.Bridge ~= nil and BG3AI.Bridge.GetFileName ~= nil then
    return BG3AI.Bridge.GetFileName(key, fallback)
  end

  local files = getConfig().BridgeFiles or {}
  return files[key] or fallback
end

local function saveOut(key, fallback, payload)
  local fileName = bridgeFile(key, fallback)
  local path = outPath(fileName)
  local ok = Ext.IO.SaveFile(path, stringify(payload))
  log("wrote " .. tostring(path) .. " success=" .. tostring(ok))
  return ok, path
end

local function broadcastClientCaptureWindow(action, eventName, dialog, instanceId, speakerName, isGenerated)
  local channel = BG3AI.Channels and BG3AI.Channels.DialogueCaptureWindow or nil
  if channel == nil then
    log("client capture-window channel unavailable")
    return
  end
  local ok, err = pcall(function()
    channel:Broadcast({
      type = "dialogue_capture_window",
      action = tostring(action or ""),
      event_name = tostring(eventName or ""),
      dialog = tostring(dialog or ""),
      instance_id = tostring(instanceId or ""),
      -- Authoritative speaker for a BG3AI-generated (Speak) dialog instance,
      -- resolved here (see Capture.OnDialogStarted) from
      -- Speech.GeneratedDialogs[instanceId].speaker via displayNameForGuid.
      -- Empty for an ordinary, non-generated dialog. The client uses this as
      -- a companion/NPC speaker-name fallback in DialogueCaptureClient.lua's
      -- scanDialogueHistory, for rows whose own History.Items entry never
      -- yields a resolvable speaker -- the confirmed leading cause of
      -- companion lines being captured far less consistently than player
      -- lines.
      speaker_name = tostring(speakerName or ""),
      -- Whether this instance is a BG3AI-generated (Speak) dialog, decided
      -- the same way as the speaker-name resolution above
      -- (BG3AI.Speech.IsGeneratedDialogInstance). The client uses this to
      -- know a "start" is a synthetic side-channel line, not a genuine new
      -- conversation, so it must never seize the committed transcript
      -- window or reset its dedupe state for one -- see the matching note
      -- in DialogueCaptureClient.lua's capture-window handler (confirmed
      -- cause of a companion Speak dialog intermittently wiping/misaligning
      -- the player's own in-progress conversation capture).
      is_generated = isGenerated == true
    })
  end)
  if not ok then
    log("failed to broadcast client capture window: " .. tostring(err))
  else
    log("broadcast client capture window action=" .. tostring(action)
      .. " instance=" .. tostring(instanceId)
      .. " speaker=" .. tostring(speakerName)
      .. " generated=" .. tostring(isGenerated == true))
  end
end

local function unwrap(value)
  if type(value) == "table" and exists(value.value) then
    return unwrap(value.value)
  end

  return value
end

local function asString(value)
  value = unwrap(value)
  if value == nil then
    return ""
  end

  return tostring(value)
end

local function readAny(object, names)
  for _, name in ipairs(names) do
    local ok, value = safeGet(object, name)
    if ok and exists(value) then
      return unwrap(value), name
    end
  end

  return nil, nil
end

local function readNumber(object, names)
  local value = readAny(object, names)
  local ok, numberValue = pcall(tonumber, value)
  if ok then
    return numberValue
  end
  return nil
end

local function isUuidText(value)
  value = asString(value)
  return value ~= "" and string.find(value, "-", 1, true) ~= nil
end

local function iterPairs(value)
  local valueType = type(value)
  if valueType ~= "table" and valueType ~= "userdata" then
    return nil
  end

  local ok, iterator, tableValue, initial = pcall(pairs, value)
  if not ok or type(iterator) ~= "function" then
    return nil
  end

  local function safeIterator(state, key)
    local iterOk, nextKey, nextValue = pcall(iterator, state, key)
    if not iterOk then
      return nil
    end

    return nextKey, nextValue
  end

  return safeIterator, tableValue, initial
end

local function getNodeUuid(node)
  local value = readAny(node, {
    "UUID",
    "Uuid",
    "uuid",
    "ID",
    "Id",
    "id",
    "NodeUUID",
    "NodeId",
    "NodeID"
  })

  return asString(value)
end

local function getNodeConstructor(node)
  local value = readAny(node, {
    "ConstructorID",
    "constructor",
    "Constructor",
    "constructorID",
    "NodeType",
    "Type"
  })

  return asString(value)
end

local function getSourceNodeUuid(node)
  local value = readAny(node, {
    "SourceNode",
    "sourceNode",
    "SourceNodeUUID",
    "sourceNodeUUID"
  })

  local direct = asString(value)
  if isUuidText(direct) then
    return direct
  end

  if exists(value) then
    local nested = getNodeUuid(value)
    if nested ~= "" then
      return nested
    end
  end

  return ""
end

local function findNodeByUuid(root, uuid, seen, depth)
  if uuid == "" or not exists(root) then
    return nil
  end

  depth = depth or 0
  if depth > 40 then
    return nil
  end

  seen = seen or {}
  local seenKey = tostring(root)
  if seen[seenKey] then
    return nil
  end
  seen[seenKey] = true

  local directOk, direct = safeGet(root, uuid)
  if directOk and exists(direct) then
    return direct
  end

  if getNodeUuid(root) == uuid then
    return root
  end

  local iterator, tableValue, initial = iterPairs(root)
  if iterator == nil then
    return nil
  end

  for key, child in iterator, tableValue, initial do
    if tostring(key) == uuid then
      return child
    end

    local found = findNodeByUuid(child, uuid, seen, depth + 1)
    if found ~= nil then
      return found
    end
  end

  return nil
end

local function nodeHasChild(node, childUuid)
  if childUuid == "" then
    return false
  end

  local function containsUuid(value, seen, depth)
    if not exists(value) then
      return false
    end

    if asString(value) == childUuid then
      return true
    end

    depth = depth or 0
    if depth > 30 then
      return false
    end

    seen = seen or {}
    local seenKey = tostring(value)
    if seen[seenKey] then
      return false
    end
    seen[seenKey] = true

    local iterator, tableValue, initial = iterPairs(value)
    if iterator == nil then
      return false
    end

    for _, child in iterator, tableValue, initial do
      if containsUuid(child, seen, depth + 1) then
        return true
      end
    end

    return false
  end

  local direct = asString(readAny(node, {"Child", "child", "ChildUUID", "childUUID"}))
  if direct == childUuid then
    return true
  end

  local iterator, tableValue, initial = iterPairs(node)
  if iterator == nil then
    return false
  end

  for key, value in iterator, tableValue, initial do
    local keyText = string.lower(tostring(key))
    if string.find(keyText, "child", 1, true) then
      if containsUuid(value) then
        return true
      end
    end
  end

  return false
end

local function findParentNode(root, childUuid, seen, depth)
  if childUuid == "" or not exists(root) then
    return nil
  end

  depth = depth or 0
  if depth > 40 then
    return nil
  end

  seen = seen or {}
  local seenKey = tostring(root)
  if seen[seenKey] then
    return nil
  end
  seen[seenKey] = true

  if getNodeUuid(root) ~= "" and nodeHasChild(root, childUuid) then
    return root
  end

  local iterator, tableValue, initial = iterPairs(root)
  if iterator == nil then
    return nil
  end

  for _, child in iterator, tableValue, initial do
    local found = findParentNode(child, childUuid, seen, depth + 1)
    if found ~= nil then
      return found
    end
  end

  return nil
end

local function findParentNodeCandidates(nodes, childUuid)
  local output = {}
  if childUuid == "" or not exists(nodes) then
    return output
  end

  -- getNodes() already returns the dialog's UUID-to-node map. Recursing into
  -- every field of every node follows text/rule containers and ParentDialog
  -- backreferences, turning a single transition into a multi-second scan.
  -- Parent ownership only depends on each top-level node's Children field.
  local iterator, tableValue, initial = iterPairs(nodes)
  if iterator == nil then
    return output
  end

  for _, node in iterator, tableValue, initial do
    if getNodeUuid(node) ~= "" and nodeHasChild(node, childUuid) then
      table.insert(output, node)
    end
  end

  return output
end

local function isTranslatedStringHandle(value)
  value = asString(value)
  if value == "" then
    return false
  end

  if value == "ls::TranslatedStringRepository::s_HandleUnknown" then
    return false
  end

  return string.sub(value, 1, 1) == "h" or string.sub(value, 1, 7) == "ResStr_"
end

local function extractTranslatedStringHandle(value, seen, depth)
  value = unwrap(value)
  if not exists(value) then
    return ""
  end

  if type(value) == "string" or type(value) == "number" then
    local text = asString(value)
    return isTranslatedStringHandle(text) and text or ""
  end

  depth = depth or 0
  if depth > 8 then
    return ""
  end

  seen = seen or {}
  local seenKey = tostring(value)
  if seen[seenKey] then
    return ""
  end
  seen[seenKey] = true

  local getFn = readAny(value, {"Get", "get"})
  if type(getFn) == "function" then
    local ok, result = pcall(function()
      return getFn(value)
    end)
    if ok then
      local handle = extractTranslatedStringHandle(result, seen, depth + 1)
      if handle ~= "" then
        return handle
      end
    end

    ok, result = pcall(getFn)
    if ok then
      local handle = extractTranslatedStringHandle(result, seen, depth + 1)
      if handle ~= "" then
        return handle
      end
    end
  end

  for _, key in ipairs({
    "Handle",
    "handle",
    "TranslatedStringHandle",
    "translatedStringHandle",
    "TagText",
    "ActualText",
    "Text",
    "text",
    "Value",
    "value"
  }) do
    local child = readAny(value, {key})
    local handle = extractTranslatedStringHandle(child, seen, depth + 1)
    if handle ~= "" then
      return handle
    end
  end

  return ""
end

local function addHandle(handles, seen, value)
  value = extractTranslatedStringHandle(value)
  if value == "" or seen[value] then
    return false
  end

  seen[value] = true
  table.insert(handles, value)
  return true
end

local function collectLineHandles(line, handles, seenHandles)
  if not exists(line) then
    return
  end

  if type(line) == "string" or type(line) == "number" then
    addHandle(handles, seenHandles, line)
    return
  end

  for _, names in ipairs({
    {"ActualText", "actualText"},
    {"TagText", "tagText"},
    {"Text", "text"},
    {"TranslatedString", "translatedString"},
    {"TranslatedStringHandle", "translatedStringHandle"},
    {"Handle", "handle"}
  }) do
    if addHandle(handles, seenHandles, readAny(line, names)) then
      return
    end
  end

  addHandle(handles, seenHandles, line)
end

local function collectLineListHandles(lines, handles, seenHandles)
  if not exists(lines) then
    return
  end

  local iterator, tableValue, initial = iterPairs(lines)
  if iterator == nil then
    collectLineHandles(lines, handles, seenHandles)
    return
  end

  for _, line in iterator, tableValue, initial do
    collectLineHandles(line, handles, seenHandles)
  end
end

local function collectTaggedTextObjectHandles(taggedText, handles, seenHandles, depth)
  if not exists(taggedText) then
    return
  end

  depth = depth or 0
  if depth > 5 then
    return
  end

  local before = #handles
  collectLineListHandles(readAny(taggedText, {"Lines", "lines"}), handles, seenHandles)

  local tagTexts = readAny(taggedText, {"TagTexts", "tagTexts"})
  local iterator, tableValue, initial = iterPairs(tagTexts)
  if iterator ~= nil then
    for _, tagTextGroup in iterator, tableValue, initial do
      collectLineListHandles(readAny(tagTextGroup, {"TagText", "tagText"}), handles, seenHandles)
    end
  elseif exists(tagTexts) then
    collectLineListHandles(readAny(tagTexts, {"TagText", "tagText"}), handles, seenHandles)
  end

  local nestedTaggedTexts = readAny(taggedText, {"TaggedText", "taggedText"})
  iterator, tableValue, initial = iterPairs(nestedTaggedTexts)
  if iterator ~= nil then
    for _, nestedTaggedText in iterator, tableValue, initial do
      collectTaggedTextObjectHandles(nestedTaggedText, handles, seenHandles, depth + 1)
    end
  elseif exists(nestedTaggedTexts) then
    collectTaggedTextObjectHandles(nestedTaggedTexts, handles, seenHandles, depth + 1)
  end

  if #handles == before then
    collectLineHandles(taggedText, handles, seenHandles)
  end
end

local function collectTagTextHandles(node, handles, seenHandles)
  if not exists(node) then
    return
  end

  -- Dialog nodes carry backlinks such as ParentDialog. Only walk known text
  -- containers or one active node can leak every sibling line in the dialog.
  local before = #handles
  local taggedTexts = readAny(node, {"TaggedTexts", "taggedTexts"})
  local iterator, tableValue, initial = iterPairs(taggedTexts)
  if iterator ~= nil then
    for _, taggedText in iterator, tableValue, initial do
      collectTaggedTextObjectHandles(taggedText, handles, seenHandles)
    end
  elseif exists(taggedTexts) then
    collectTaggedTextObjectHandles(taggedTexts, handles, seenHandles)
  end

  if #handles == before then
    collectLineListHandles(readAny(node, {"Lines", "lines"}), handles, seenHandles)
  end

  if #handles == before then
    collectLineHandles(node, handles, seenHandles)
  end
end

local function collectTextLines(node)
  local output = {}
  if not exists(node) then
    return output
  end

  local taggedTexts = readAny(node, {"TaggedTexts", "taggedTexts"})
  local taggedIterator, taggedTable, taggedInitial = iterPairs(taggedTexts)
  if taggedIterator ~= nil then
    for taggedKey, taggedText in taggedIterator, taggedTable, taggedInitial do
      local lines = readAny(taggedText, {"Lines", "lines"})
      local lineIterator, lineTable, lineInitial = iterPairs(lines)
      if lineIterator ~= nil then
        for lineKey, line in lineIterator, lineTable, lineInitial do
          table.insert(output, {
            tagged_index = tonumber(taggedKey),
            line_index = tonumber(lineKey),
            line = line
          })
        end
      end
    end
  end

  if #output == 0 then
    local lines = readAny(node, {"Lines", "lines"})
    local lineIterator, lineTable, lineInitial = iterPairs(lines)
    if lineIterator ~= nil then
      for lineKey, line in lineIterator, lineTable, lineInitial do
        table.insert(output, {
          tagged_index = nil,
          line_index = tonumber(lineKey),
          line = line
        })
      end
    end
  end

  return output
end

local translateHandle
local normalizedLineText

local function resolveTextForExactLine(nodes, node, lineId)
  local sourceNodeUuid = getSourceNodeUuid(node)
  local textNode = node
  if sourceNodeUuid ~= "" then
    local sourceNode = findNodeByUuid(nodes, sourceNodeUuid)
    if sourceNode ~= nil then
      textNode = sourceNode
    end
  end

  local lineIdText = asString(lineId)
  local numericLineId = tonumber(lineId)
  local guidLineId = isUuidText(lineIdText) and lineIdText or ""
  if guidLineId == "" and (numericLineId == nil or numericLineId < 0) then
    return nil, "exact_line_id_missing"
  end

  local records = collectTextLines(textNode)
  if #records == 0 and textNode ~= node then
    records = collectTextLines(node)
  elseif guidLineId ~= "" and textNode ~= node then
    -- Player voice-bark instances can keep the selected LineId on the active
    -- node even when SourceNode points at a shared variant container. Include
    -- both containers for GUID matching; the exact LineId still prevents us
    -- from guessing between tagged variants.
    for _, record in ipairs(collectTextLines(node)) do
      table.insert(records, record)
    end
  end
  if #records == 0 then
    return nil, "exact_line_records_missing"
  end

  -- CurrentNode.field_10 is a Guid and can identify TextLine.LineId directly.
  -- NodeSelectionInfo.LineId is an engine int32 index into the node's flattened
  -- selectable lines. Prefer the native zero-based interpretation. Key-based
  -- matching is only a compatibility fallback when the engine index is outside
  -- the flattened list; combining interpretations can select multiple variants.
  local candidates = {}
  if guidLineId ~= "" then
    for _, record in ipairs(records) do
      local recordLineId = asString(readAny(record.line, {"LineId", "LineID", "lineId", "line_id"}))
      if string.lower(recordLineId) == string.lower(guidLineId) then
        table.insert(candidates, {record = record, method = "text_line_guid"})
      end
    end
  else
    local direct = records[numericLineId + 1]
    if direct ~= nil then
      table.insert(candidates, {record = direct, method = "flat_zero_based"})
    elseif numericLineId > 0 and records[numericLineId] ~= nil then
      table.insert(candidates, {record = records[numericLineId], method = "flat_one_based_fallback"})
    else
      for _, record in ipairs(records) do
        if record.line_index == numericLineId or record.tagged_index == numericLineId then
          table.insert(candidates, {record = record, method = "container_key_fallback"})
        end
      end
    end
  end

  local resolved = {}
  local resolvedByText = {}
  for _, candidate in ipairs(candidates) do
    local handles = {}
    collectLineHandles(candidate.record.line, handles, {})
    for _, handle in ipairs(handles) do
      local text = translateHandle(handle)
      local normalized = normalizedLineText(text)
      if normalized ~= "" and resolvedByText[normalized] == nil then
        local item = {
          source_node_uuid = sourceNodeUuid,
          handles = {handle},
          texts = {text},
          line_id = guidLineId ~= "" and guidLineId or numericLineId,
          line_id_match = candidate.method
        }
        resolvedByText[normalized] = item
        table.insert(resolved, item)
      end
    end
  end

  if #resolved == 1 then
    return resolved[1], nil
  end
  if #resolved > 1 then
    return nil, "exact_line_id_ambiguous:" .. tostring(lineId) .. ":" .. tostring(#resolved)
  end
  return nil, "exact_line_id_not_found:" .. tostring(lineId)
end

translateHandle = function(handle)
  local text = ""
  local ok, translated = safeCall("Ext.Loca.GetTranslatedString " .. tostring(handle), function()
    return Ext.Loca.GetTranslatedString(handle, "")
  end)

  if ok and translated ~= nil and translated ~= "" then
    text = tostring(translated)
  else
    local osiOk, osiTranslated = safeCall("Osi.ResolveTranslatedString " .. tostring(handle), function()
      return Osi.ResolveTranslatedString(handle)
    end)
    if osiOk and osiTranslated ~= nil then
      text = tostring(osiTranslated)
    end
  end

  return text
end

local function resolveTextForNode(nodes, node)
  local sourceNodeUuid = getSourceNodeUuid(node)
  local textNode = node

  if sourceNodeUuid ~= "" then
    local sourceNode = findNodeByUuid(nodes, sourceNodeUuid)
    if sourceNode ~= nil then
      textNode = sourceNode
    end
  end

  local handles = {}
  local seenHandles = {}
  collectTagTextHandles(textNode, handles, seenHandles)

  if #handles == 0 and textNode ~= node then
    collectTagTextHandles(node, handles, seenHandles)
  end

  local texts = {}
  for _, handle in ipairs(handles) do
    local text = translateHandle(handle)
    if text ~= "" then
      table.insert(texts, text)
    end
  end

  return {
    source_node_uuid = sourceNodeUuid,
    handles = handles,
    texts = texts
  }
end

normalizedLineText = function(value)
  local text = tostring(value or "")
  text = string.lower(text)
  text = string.gsub(text, "<[^>]->", "")
  text = string.gsub(text, "&nbsp;", " ")
  text = string.gsub(text, "&amp;", "&")
  text = string.gsub(text, "[\r\n\t]+", " ")
  text = string.gsub(text, "%s+", " ")
  text = string.gsub(text, "^%s+", "")
  text = string.gsub(text, "%s+$", "")
  return text
end

local function requireSingleResolvedText(textResult)
  if textResult == nil or type(textResult.texts) ~= "table" then
    return nil, "text_result_missing"
  end

  local seen = {}
  local uniqueTexts = {}
  for _, text in ipairs(textResult.texts) do
    local normalized = normalizedLineText(text)
    if normalized ~= "" and not seen[normalized] then
      seen[normalized] = true
      table.insert(uniqueTexts, tostring(text))
    end
  end

  if #uniqueTexts == 0 then
    return nil, "no_resolved_text"
  end

  if #uniqueTexts > 1 then
    return nil, "ambiguous_text_variants:" .. tostring(#uniqueTexts)
  end

  textResult.texts = {uniqueTexts[1]}
  return textResult, nil
end

local function displayNameForGuid(guid)
  if guid == nil or guid == "" then
    return ""
  end

  local ok, handle = safeCall("GetDisplayName " .. tostring(guid), function()
    return Osi.GetDisplayName(guid)
  end)
  if not ok or handle == nil or handle == "" then
    return ""
  end

  local _, name = safeCall("ResolveTranslatedString " .. tostring(handle), function()
    return Osi.ResolveTranslatedString(handle)
  end)

  return BG3AI.Names.Clean(name)
end

local function extractGuid(value, seen, depth)
  local valueType = type(value)
  if valueType == "string" then
    return isUuidText(value) and value or ""
  end

  if valueType ~= "table" and valueType ~= "userdata" then
    return ""
  end

  depth = depth or 0
  if depth > 6 then
    return ""
  end

  seen = seen or {}
  local seenKey = tostring(value)
  if seen[seenKey] then
    return ""
  end
  seen[seenKey] = true

  local direct = readAny(value, {
    "Guid",
    "GUID",
    "Uuid",
    "UUID",
    "EntityUuid",
    "EntityUUID",
    "NetId",
    "NetID"
  })
  direct = asString(direct)
  if isUuidText(direct) then
    return direct
  end

  local uuidObject = readAny(value, {"Uuid", "UUID"})
  if exists(uuidObject) then
    local nested = readAny(uuidObject, {"EntityUuid", "EntityUUID", "Uuid", "UUID"})
    nested = asString(nested)
    if isUuidText(nested) then
      return nested
    end
  end

  for _, key in ipairs({
    "Entity",
    "entity",
    "EntityHandle",
    "entityHandle",
    "Object",
    "object",
    "Actor",
    "actor",
    "Character",
    "character"
  }) do
    local child = readAny(value, {key})
    local nested = extractGuid(child, seen, depth + 1)
    if nested ~= "" then
      return nested
    end
  end

  return ""
end

local function getSpeakerList(dialogInstance)
  local speakers = readAny(dialogInstance, {"Speakers", "speakers", "Actors", "actors"})
  local list = {}

  local iterator, tableValue, initial = iterPairs(speakers)
  if iterator == nil then
    return list
  end

  for key, speaker in iterator, tableValue, initial do
    local guid = extractGuid(speaker)
    table.insert(list, {
      key = tostring(key),
      guid = guid,
      name = displayNameForGuid(guid),
      raw = tostring(speaker)
    })
  end

  return list
end

local function speakerForNode(dialogInstance, node, fallbackRole, state)
  local slot = readAny(node, {
    "Speaker",
    "speaker",
    "SpeakerIndex",
    "speakerIndex",
    "SpeakerSlot",
    "speakerSlot",
    "SpeakerID",
    "speakerID"
  })

  local slotText = asString(slot)
  local speakerActors = state and state.SpeakerIndexActors or nil
  if speakerActors ~= nil then
    local mappedGuid = asString(speakerActors[slotText])
    local numericSlot = tonumber(unwrap(slot))
    if mappedGuid == "" and numericSlot ~= nil then
      mappedGuid = asString(speakerActors[tostring(numericSlot)])
    end
    if isUuidText(mappedGuid) then
      return {
        role = fallbackRole,
        guid = mappedGuid,
        name = displayNameForGuid(mappedGuid),
        slot = slotText
      }
    end
  end

  local speakers = readAny(dialogInstance, {"Speakers", "speakers", "Actors", "actors"})
  if slot ~= nil and speakers ~= nil then
    local numericSlot = tonumber(unwrap(slot))
    local speaker = nil
    if numericSlot ~= nil then
      local okZero, zeroValue = safeGet(speakers, numericSlot)
      local okOne, oneValue = safeGet(speakers, numericSlot + 1)
      if okZero and exists(zeroValue) then
        speaker = zeroValue
      elseif okOne and exists(oneValue) then
        speaker = oneValue
      end
    else
      local okDirect, direct = safeGet(speakers, unwrap(slot))
      if okDirect and exists(direct) then
        speaker = direct
      end
    end

    local guid = extractGuid(speaker)
    if guid ~= "" then
      return {
        role = fallbackRole,
        guid = guid,
        name = displayNameForGuid(guid),
        slot = tostring(slot)
      }
    end
  end

  return {
    role = fallbackRole,
    guid = "",
    name = fallbackRole == "player" and "(Player)" or "",
    slot = slotText
  }
end

local function textLooksNarrated(textResult)
  if textResult == nil or type(textResult.texts) ~= "table" then
    return false
  end

  for _, text in ipairs(textResult.texts) do
    local cleaned = tostring(text or "")
    cleaned = string.gsub(cleaned, "<[^>]->", "")
    cleaned = string.gsub(cleaned, "^%s+", "")
    cleaned = string.gsub(cleaned, "%s+$", "")
    if string.sub(cleaned, 1, 1) == "*" or string.sub(cleaned, -1) == "*" then
      return true
    end
  end

  return false
end

local function normalizeSpeakerForLine(speaker, node, textResult)
  if speaker == nil then
    speaker = {
      role = "speaker",
      guid = "",
      name = "",
      slot = ""
    }
  end

  if (speaker.guid or "") ~= "" or (speaker.name or "") ~= "" then
    return speaker
  end

  local slotNumber = tonumber(speaker.slot or "")
  local constructor = string.lower(getNodeConstructor(node))
  if (slotNumber ~= nil and slotNumber < 0 and constructor ~= "alias")
      or textLooksNarrated(textResult)
      or string.find(constructor, "narrat", 1, true) ~= nil then
    return {
      role = "narrator",
      guid = "",
      name = "Narrator",
      slot = speaker.slot or ""
    }
  end

  return speaker
end

local function nodeForSpeakerResolution(nodes, node)
  if string.lower(getNodeConstructor(node)) ~= "alias" then
    return node
  end
  local sourceNodeUuid = getSourceNodeUuid(node)
  if sourceNodeUuid ~= "" then
    local sourceNode = findNodeByUuid(nodes, sourceNodeUuid)
    if sourceNode ~= nil then
      return sourceNode
    end
  end
  return node
end

local function playerSpeakerForChoice(dialogInstance, state)
  local lastPlayerSlot = asString(readAny(dialogInstance, {"LastPlayerSpeakerIndex", "lastPlayerSpeakerIndex"}))
  if lastPlayerSlot ~= "" and lastPlayerSlot ~= "-1" then
    local mapped = speakerForNode(dialogInstance, {Speaker = tonumber(lastPlayerSlot) or lastPlayerSlot}, "player", state)
    if mapped ~= nil and isUuidText(mapped.guid or "") then
      mapped.role = "player"
      mapped.slot = "last_player:" .. lastPlayerSlot
      return mapped
    end
  end

  local ok, host = safeCall("Osi.GetHostCharacter dialog player", function()
    return Osi.GetHostCharacter()
  end)
  local guid = ok and asString(host) or ""
  if isUuidText(guid) then
    local name = displayNameForGuid(guid)
    if name ~= "" then
      return {
        role = "player",
        guid = guid,
        name = name,
        slot = "host"
      }
    end
  end

  return {
    role = "player",
    guid = "",
    name = "(Player)",
    slot = lastPlayerSlot ~= "" and ("last_player:" .. lastPlayerSlot) or ""
  }
end

local function normalizeResolvedPlayerSpeaker(speaker)
  if speaker == nil or speaker.role == "narrator" then
    return speaker
  end

  local selectedTavName = asString(getConfig().SelectedTavDisplayName)
  if selectedTavName ~= ""
      and normalizedLineText(speaker.name or "") == normalizedLineText(selectedTavName) then
    speaker.role = "player"
    speaker.name = selectedTavName
    return speaker
  end

  local ok, host = safeCall("Osi.GetHostCharacter dialogue role", function()
    return Osi.GetHostCharacter()
  end)
  local hostGuid = ok and asString(host) or ""
  if isUuidText(hostGuid)
      and isUuidText(speaker.guid or "")
      and string.lower(asString(speaker.guid)) == string.lower(hostGuid) then
    speaker.role = "player"
    if (speaker.name or "") == "" then
      speaker.name = displayNameForGuid(hostGuid)
    end
  end

  return speaker
end

local function getDialogManagerDialog(instanceId)
  local ok, manager = safeCall("Ext.Utils.GetDialogManager", function()
    return Ext.Utils.GetDialogManager()
  end)

  if not ok or manager == nil then
    return nil, "dialog_manager_unavailable"
  end

  local dialogs = readAny(manager, {"Dialogs", "dialogs"})
  if dialogs == nil then
    return nil, "dialog_manager_dialogs_missing"
  end

  local okDirect, dialogInstance = safeGet(dialogs, instanceId)
  if okDirect and exists(dialogInstance) then
    return dialogInstance, nil
  end

  local okString, dialogInstanceString = safeGet(dialogs, tostring(instanceId))
  if okString and exists(dialogInstanceString) then
    return dialogInstanceString, nil
  end

  return nil, "dialog_instance_missing"
end

local function getNodes(dialogInstance)
  local nodes = readAny(dialogInstance, {"Nodes", "nodes"})
  if nodes ~= nil then
    return nodes
  end

  local activeDialog = readAny(dialogInstance, {
    "ActiveDialog",
    "activeDialog",
    "Dialog",
    "dialog",
    "DialogResource",
    "dialogResource"
  })
  if activeDialog ~= nil then
    nodes = readAny(activeDialog, {"Nodes", "nodes"})
    if nodes ~= nil then
      return nodes
    end
  end

  return nil
end

local function getCurrentNodeUuid(dialogInstance)
  local direct = readAny(dialogInstance, {
    "CurrentNode",
    "CurrentNodeId",
    "CurrentNodeID",
    "CurrentNodeUUID",
    "CurrentNodeUuid",
    "CurrentNodeGuid",
    "CurrentNodeGUID",
    "ActiveNode",
    "ActiveNodeId",
    "ActiveNodeID",
    "ActiveNodeUUID",
    "Node",
    "NodeId",
    "NodeID",
    "NodeUUID"
  })

  local directText = asString(direct)
  if isUuidText(directText) then
    return directText
  end

  if exists(direct) then
    local nested = getNodeUuid(direct)
    if nested ~= "" then
      return nested
    end
  end

  return ""
end

local function currentNodeLineSelection(dialogInstance, currentNodeUuid)
  local currentNode = readAny(dialogInstance, {"CurrentNode", "currentNode"})
  local lineGuid = asString(readAny(currentNode, {"LineId", "LineID", "lineId", "line_id", "field_10"}))
  if isUuidText(lineGuid) then
    local nodes = getNodes(dialogInstance)
    local node = findNodeByUuid(nodes, currentNodeUuid)
    if node ~= nil then
      local exact = resolveTextForExactLine(nodes, node, lineGuid)
      if exact ~= nil then
        return lineGuid, "current_node_line_guid", nil
      end
    end
  end

  local selections = readAny(dialogInstance, {"NodeSelection", "nodeSelection"})
  local iterator, tableValue, initial = iterPairs(selections)
  if iterator ~= nil then
    for _, selection in iterator, tableValue, initial do
      local selectionNode = readAny(selection, {"Node", "node"})
      if selectionNode ~= nil and getNodeUuid(selectionNode) == currentNodeUuid then
        local lineId = readNumber(selection, {"LineId", "LineID", "lineId", "line_id"})
        if lineId ~= nil and lineId >= 0 then
          return lineId, "node_selection", selectionNode
        end
      end
    end
  end

  return nil, "", nil
end

local function soleNodeSelection(dialogInstance)
  local selections = readAny(dialogInstance, {"NodeSelection", "nodeSelection"})
  local iterator, tableValue, initial = iterPairs(selections)
  if iterator == nil then
    return nil
  end
  local found = nil
  local foundCount = 0
  for _, selection in iterator, tableValue, initial do
    local node = readAny(selection, {"Node", "node"})
    local nodeUuid = getNodeUuid(node)
    local lineId = readNumber(selection, {"LineId", "LineID", "lineId", "line_id"})
    if nodeUuid ~= "" then
      foundCount = foundCount + 1
      if foundCount > 1 then
        return nil
      end
      found = {
        node = node,
        node_uuid = nodeUuid,
        line_id = lineId ~= nil and lineId >= 0 and lineId or nil,
        source = lineId ~= nil and lineId >= 0 and "sole_node_selection" or "sole_node_selection_node"
      }
    end
  end
  return found
end

local function getOrderedVisitedNodeUuids(dialogInstance)
  local visitedNodes = readAny(dialogInstance, {"VisitedNodes", "visitedNodes"})
  local entries = {}
  local iterator, tableValue, initial = iterPairs(visitedNodes)
  if iterator ~= nil then
    for key, visitedNode in iterator, tableValue, initial do
      local uuid = getNodeUuid(visitedNode)
      if uuid == "" then
        local asText = asString(visitedNode)
        if isUuidText(asText) then
          uuid = asText
        end
      end
      if uuid ~= "" then
        table.insert(entries, {
          index = tonumber(key) or (#entries + 1),
          uuid = uuid
        })
      end
    end
  end

  table.sort(entries, function(left, right)
    if left.index == right.index then
      return tostring(left.uuid) < tostring(right.uuid)
    end

    return left.index < right.index
  end)

  return entries
end

local function probeKeys(value, limit)
  local keys = {}
  local iterator, tableValue, initial = iterPairs(value)
  if iterator == nil then
    return keys
  end

  for key, child in iterator, tableValue, initial do
    table.insert(keys, tostring(key) .. ":" .. type(child))
    if #keys >= (limit or 80) then
      break
    end
  end

  table.sort(keys)
  return keys
end

local function probeTextHandlesForNode(node)
  local handles = {}
  collectTagTextHandles(node, handles, {})
  return handles
end

local function probeNodeListDetails(nodes, value, limit)
  local details = {}
  local iterator, tableValue, initial = iterPairs(value)
  if iterator == nil then
    return details
  end

  for key, child in iterator, tableValue, initial do
    if #details >= (limit or 12) then
      break
    end
    local selectedNode = readAny(child, {"Node", "node"})
    local node = selectedNode or child
    local uuid = getNodeUuid(node)
    if uuid == "" then
      local asText = asString(child)
      if isUuidText(asText) then
        uuid = asText
      end
    end
    if uuid ~= "" then
      local mapped = findNodeByUuid(nodes, uuid)
      if mapped ~= nil then
        node = mapped
      end
    end
    local textResult = resolveTextForNode(nodes, node)
    table.insert(details, {
      key = tostring(key),
      uuid = uuid,
      line_id = readNumber(child, {"LineId", "lineId", "LineID"}),
      raw_fields = probeKeys(child, 24),
      constructor = getNodeConstructor(node),
      handles = textResult.handles or {},
      texts = textResult.texts or {}
    })
  end

  return details
end

local function buildDialogProbeFocus(dialogInstance)
  local currentNode = readAny(dialogInstance, {"CurrentNode", "currentNode", "ActiveNode", "activeNode"})
  local nodeSelection = readAny(dialogInstance, {"NodeSelection", "nodeSelection"})
  local visitedNodes = readAny(dialogInstance, {"VisitedNodes", "visitedNodes"})
  local nodes = getNodes(dialogInstance)

  return {
    current_node_uuid = getNodeUuid(currentNode),
    current_node_field_4 = asString(readAny(currentNode, {"field_4"})),
    current_node_field_10 = asString(readAny(currentNode, {"field_10"})),
    current_node_constructor = getNodeConstructor(currentNode),
    current_node_keys = probeKeys(currentNode, 80),
    current_node_handles = probeTextHandlesForNode(currentNode),
    node_selection_keys = probeKeys(nodeSelection, 80),
    node_selection_details = probeNodeListDetails(nodes, nodeSelection, 12),
    visited_nodes_keys = probeKeys(visitedNodes, 80),
    visited_nodes_details = probeNodeListDetails(nodes, visitedNodes, 20),
    host_highlighted_answer = asString(readAny(dialogInstance, {"HostHighlightedAnswer", "hostHighlightedAnswer"})),
    local_highlighted_answer = asString(readAny(dialogInstance, {"LocalHighlightedAnswer", "localHighlightedAnswer"})),
    last_player_speaker_index = asString(readAny(dialogInstance, {"LastPlayerSpeakerIndex", "lastPlayerSpeakerIndex"}))
  }
end

function Capture.WriteProbe(instanceId, reason, dialogInstance)
  local payload = {
    type = "dialog_capture_probe",
    timestamp = nowText(),
    instance_id = tostring(instanceId),
    reason = reason,
    dialog_instance_keys = probeKeys(dialogInstance, 120),
    focus = buildDialogProbeFocus(dialogInstance),
    dump = safeDump(dialogInstance, 16000)
  }

  saveOut("DialogueCaptureProbe", "dialog_capture_probe.json", payload)
end

local function makeLine(role, speaker, nodeUuid, node, textResult)
  local line = {
    role = role,
    speaker_name = speaker.name or "",
    speaker_guid = speaker.guid or "",
    speaker_slot = speaker.slot or "",
    node_uuid = nodeUuid,
    source_node_uuid = textResult.source_node_uuid,
    constructor = getNodeConstructor(node),
    handles = textResult.handles,
    text = table.concat(textResult.texts, "\n")
  }
  if textResult.line_id ~= nil then
    line.line_id = textResult.line_id
    line.line_id_match = textResult.line_id_match or ""
  end
  if textResult.line_id_source ~= nil then
    line.line_id_source = textResult.line_id_source
  end
  if speaker.attribution_uncertain == true then
    line.attribution_uncertain = true
  end
  return line
end

local function isPlayerChoiceNode(node)
  local constructor = string.lower(getNodeConstructor(node))
  if constructor == "" then
    return false
  end

  return string.find(constructor, "question", 1, true) ~= nil
    or string.find(constructor, "choice", 1, true) ~= nil
    or string.find(constructor, "player", 1, true) ~= nil
end

local function captureHighlightedPlayerChoice(state, dialogInstance, nodes)
  local highlighted = readNumber(dialogInstance, {"HostHighlightedAnswer", "hostHighlightedAnswer"})
  if highlighted == nil or highlighted < 0 then
    highlighted = readNumber(dialogInstance, {"LocalHighlightedAnswer", "localHighlightedAnswer"})
  end
  if highlighted == nil or highlighted < 0 then
    return
  end

  local selections = readAny(dialogInstance, {"NodeSelection", "nodeSelection"})
  local iterator, tableValue, initial = iterPairs(selections)
  if iterator == nil then
    return
  end
  local ordered = {}
  for key, selection in iterator, tableValue, initial do
    table.insert(ordered, {index = tonumber(key) or (#ordered + 1), selection = selection})
  end
  table.sort(ordered, function(left, right) return left.index < right.index end)

  -- HighlightedAnswer is a native zero-based answer index; Lua array proxies
  -- expose NodeSelection as one-based entries.
  local selected = ordered[highlighted + 1]
  if selected == nil then
    return
  end
  local node = readAny(selected.selection, {"Node", "node"})
  local nodeUuid = getNodeUuid(node)
  if nodeUuid == "" or not isPlayerChoiceNode(node) then
    return
  end
  local mappedNode = findNodeByUuid(nodes, nodeUuid)
  if mappedNode ~= nil then
    node = mappedNode
  end
  local textResult = requireSingleResolvedText(resolveTextForNode(nodes, node))
  if textResult == nil or #textResult.texts == 0 then
    return
  end
  textResult.line_id_source = "highlighted_answer"
  local speaker = playerSpeakerForChoice(dialogInstance, state)
  if speaker == nil or ((speaker.name or "") == "" and (speaker.guid or "") == "") then
    return
  end
  local line = makeLine("player", speaker, nodeUuid, node, textResult)
  line._player_uuid = "highlighted:" .. nodeUuid
  state.PendingHighlightedPlayerLine = line
  state.LastHighlightedAnswer = highlighted
end

local function captureSoleCommittedPlayerChoice(state, dialogInstance, nodes)
  local selected = soleNodeSelection(dialogInstance)
  if selected == nil or selected.node_uuid == "" or not isPlayerChoiceNode(selected.node) then
    return
  end

  local node = findNodeByUuid(nodes, selected.node_uuid) or selected.node
  local textResult, textError = nil, nil
  if selected.line_id ~= nil then
    textResult, textError = resolveTextForExactLine(nodes, node, selected.line_id)
  else
    textResult, textError = requireSingleResolvedText(resolveTextForNode(nodes, node))
  end
  if textResult == nil or #textResult.texts == 0 then
    if textError ~= nil and state.LastAmbiguousCommittedPlayerUuid ~= selected.node_uuid then
      state.LastAmbiguousCommittedPlayerUuid = selected.node_uuid
      log("suppressed sole committed player-choice text node=" .. tostring(selected.node_uuid)
        .. " reason=" .. tostring(textError))
    end
    return
  end

  local playerKey = tostring(selected.node_uuid)
  if selected.line_id ~= nil then
    playerKey = playerKey .. "|line:" .. tostring(selected.line_id)
  end
  if state.EmittedPlayerNodeUuids ~= nil and state.EmittedPlayerNodeUuids[playerKey] == true then
    return
  end

  textResult.line_id_source = selected.source or "sole_node_selection"
  local speaker = playerSpeakerForChoice(dialogInstance, state)
  if speaker == nil or ((speaker.name or "") == "" and (speaker.guid or "") == "") then
    return
  end

  local line = makeLine("player", speaker, selected.node_uuid, node, textResult)
  line._player_uuid = playerKey
  state.PendingCommittedPlayerLine = line
  state.LastCommittedPlayerNodeUuid = selected.node_uuid
end

local function isAutomatedDialog(dialogResource)
  local ok, automated = safeCall("DialogIsAutomated " .. tostring(dialogResource), function()
    return Osi.DialogIsAutomated(dialogResource)
  end)
  return ok and (automated == true or tonumber(automated) == 1)
end

local function isVoiceBarkInstance(state, dialogInstance)
  if state ~= nil and tostring(state.EventName or "") == "VoiceBarkStarted" then
    return true
  end

  for _, key in ipairs({"VoiceBark", "IsVoiceBark", "Bark", "IsBark"}) do
    local value = readAny(dialogInstance, {key})
    if value == true or tonumber(asString(value)) == 1 then
      return true
    end
  end

  return false
end

local function isAutomatedInstance(state, dialogInstance)
  if isVoiceBarkInstance(state, dialogInstance)
      or (state ~= nil and tostring(state.EventName or "") == "AutomatedDialogStarted") then
    return true
  end

  for _, key in ipairs({"AutomatedDialog", "Automated", "IsAutomated"}) do
    local value = readAny(dialogInstance, {key})
    if value == true or tonumber(asString(value)) == 1 then
      return true
    end
  end

  return isAutomatedDialog(state and state.Dialog or "")
end

local function capturedSpeakerIsReliable(speaker, automated)
  if speaker == nil then
    return false, "speaker_missing"
  end

  if speaker.role == "player" then
    return (speaker.name or "") ~= "" or (speaker.guid or "") ~= "", "player_speaker_missing"
  end

  if speaker.role == "narrator" then
    return (speaker.name or "") ~= "", "narrator_speaker_missing"
  end

  if not automated then
    return true, nil
  end

  if (speaker.guid or "") == "" and (speaker.name or "") == "" then
    speaker.name = "Unknown"
    speaker.attribution_uncertain = true
  end

  return true, nil
end

local function compactSpeakerName(value)
  local text = string.lower(tostring(value or ""))
  text = string.gsub(text, "[^%w]", "")
  return text
end

local function isLocalizationResourceName(value)
  local text = string.lower(asString(value))
  return string.match(text, "^resstr_%d+$") ~= nil
end

local function textResultContains(textResult, marker)
  if textResult == nil or type(textResult.texts) ~= "table" then
    return false
  end

  marker = string.lower(tostring(marker or ""))
  if marker == "" then
    return false
  end

  for _, text in ipairs(textResult.texts) do
    if string.find(string.lower(tostring(text or "")), marker, 1, true) ~= nil then
      return true
    end
  end

  return false
end

local function expectedSpeakerForExclusiveText(textResult)
  local markers = {
    {speaker = "Lae'zel", phrases = {
      "music to githyanki ears",
      "vlaakith blesses",
      "tsk'va",
      "ghaik",
      "istik"
    }}
  }

  for _, entry in ipairs(markers) do
    for _, phrase in ipairs(entry.phrases) do
      if textResultContains(textResult, phrase) then
        return entry.speaker
      end
    end
  end

  return ""
end

local function speakerForDisplayName(state, displayName, fallbackSlot)
  local wanted = compactSpeakerName(displayName)
  if wanted == "" then
    return nil
  end

  if state ~= nil and type(state.SpeakerIndexActors) == "table" then
    for slot, guid in pairs(state.SpeakerIndexActors) do
      guid = asString(guid)
      if isUuidText(guid) and compactSpeakerName(displayNameForGuid(guid)) == wanted then
        return {
          role = "speaker",
          guid = guid,
          name = displayNameForGuid(guid),
          slot = tostring(slot or fallbackSlot or "")
        }
      end
    end
  end

  if BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.ResolveGuidByDisplayName ~= nil then
    local guid = BG3AI.NearbyCharacters.ResolveGuidByDisplayName(displayName)
    guid = asString(guid)
    if isUuidText(guid) then
      return {
        role = "speaker",
        guid = guid,
        name = displayNameForGuid(guid),
        slot = tostring(fallbackSlot or "")
      }
    end
  end

  return {
    role = "speaker",
    guid = "",
    name = displayName,
    slot = tostring(fallbackSlot or "")
  }
end

local function correctExclusiveTextSpeaker(speaker, automated, textResult, state)
  if not automated then
    return speaker, nil
  end

  local expected = expectedSpeakerForExclusiveText(textResult)
  if expected == "" then
    return speaker, nil
  end

  if compactSpeakerName(speaker and speaker.name or "") == compactSpeakerName(expected) then
    return speaker, nil
  end

  local corrected = speakerForDisplayName(state, expected, speaker and speaker.slot or "")
  return corrected, {
    reason = "exclusive_text_owner",
    expected_speaker = expected,
    original_speaker_name = speaker and speaker.name or "",
    original_speaker_guid = speaker and speaker.guid or "",
    original_speaker_slot = speaker and speaker.slot or ""
  }
end

local function makeVisitedLine(instanceId, state, dialogInstance, nodes, nodeUuid, node, automated)
  if state.EmittedPlayerNodeUuids == nil then
    state.EmittedPlayerNodeUuids = {}
  end
  if state.EmittedSpeakerNodeUuids == nil then
    state.EmittedSpeakerNodeUuids = {}
  end

  if isPlayerChoiceNode(node) then
    if state.EmittedPlayerNodeUuids[nodeUuid] == true then
      return nil, "duplicate_player"
    end

    local playerText, playerTextError = requireSingleResolvedText(resolveTextForNode(nodes, node))
    if playerText ~= nil and #playerText.texts > 0 then
      local playerSpeaker = playerSpeakerForChoice(dialogInstance, state)
      local speakerOk, speakerError = capturedSpeakerIsReliable(playerSpeaker, automated)
      if speakerOk then
        local line = makeLine("player", playerSpeaker, nodeUuid, node, playerText)
        line._player_uuid = nodeUuid
        return line, nil
      end

      log("suppressed visited player line with unreliable speaker node=" .. tostring(nodeUuid) .. " reason=" .. tostring(speakerError))
      return nil, speakerError or "player_speaker_unreliable"
    end

    if playerTextError ~= nil then
      log("suppressed ambiguous visited player-choice text node=" .. tostring(nodeUuid) .. " reason=" .. tostring(playerTextError))
      if state.LastAmbiguousTextProbeUuid ~= nodeUuid then
        state.LastAmbiguousTextProbeUuid = nodeUuid
        Capture.WriteProbe(instanceId, "ambiguous_visited_player_text:" .. tostring(nodeUuid) .. ":" .. tostring(playerTextError), dialogInstance)
      end
      return nil, playerTextError
    end

    return nil, "player_text_missing"
  end

  if state.EmittedSpeakerNodeUuids[nodeUuid] == true then
    return nil, "duplicate_speaker"
  end

  local speakerText, speakerTextError = requireSingleResolvedText(resolveTextForNode(nodes, node))
  if speakerText ~= nil and #speakerText.texts > 0 then
    local speaker = speakerForNode(dialogInstance, nodeForSpeakerResolution(nodes, node), "speaker", state)
    speaker = normalizeSpeakerForLine(speaker, node, speakerText)
    speaker = normalizeResolvedPlayerSpeaker(speaker)
    local speakerOk, speakerError = capturedSpeakerIsReliable(speaker, automated)
    if speakerOk then
      local correction = nil
      speaker, correction = correctExclusiveTextSpeaker(speaker, automated, speakerText, state)
      local line = makeLine(speaker.role or "speaker", speaker, nodeUuid, node, speakerText)
      if correction ~= nil then
        line.attribution_correction = correction
        log("corrected automated dialogue speaker node=" .. tostring(nodeUuid)
          .. " from=" .. tostring(correction.original_speaker_name)
          .. " to=" .. tostring(speaker.name)
          .. " reason=" .. tostring(correction.reason))
      end
      line._speaker_uuid = nodeUuid
      return line, nil
    end

    log("suppressed visited speaker line with unreliable speaker node=" .. tostring(nodeUuid) .. " reason=" .. tostring(speakerError))
    if state.LastUnreliableSpeakerProbeUuid ~= nodeUuid then
      state.LastUnreliableSpeakerProbeUuid = nodeUuid
      Capture.WriteProbe(instanceId, "visited_speaker_unreliable:" .. tostring(nodeUuid) .. ":" .. tostring(speakerError), dialogInstance)
    end
    return nil, speakerError or "speaker_unreliable"
  end

  if speakerTextError ~= nil then
    log("suppressed ambiguous visited speaker text node=" .. tostring(nodeUuid) .. " reason=" .. tostring(speakerTextError))
    if state.LastAmbiguousTextProbeUuid ~= nodeUuid then
      state.LastAmbiguousTextProbeUuid = nodeUuid
      Capture.WriteProbe(instanceId, "ambiguous_visited_speaker_text:" .. tostring(nodeUuid) .. ":" .. tostring(speakerTextError), dialogInstance)
    end
    return nil, speakerTextError
  end

  return nil, "speaker_text_missing"
end

local function markLineEmitted(state, line)
  if line == nil then
    return
  end

  if line._player_uuid ~= nil then
    state.EmittedPlayerNodeUuids[line._player_uuid] = true
    state.LastPlayerNodeUuid = line._player_uuid
    line._player_uuid = nil
  end

  if line._speaker_uuid ~= nil then
    state.EmittedSpeakerNodeUuids[line._speaker_uuid] = true
    line._speaker_uuid = nil
  end
end

local function emissionKey(nodeUuid, lineId)
  if lineId == nil then
    return tostring(nodeUuid)
  end
  return tostring(nodeUuid) .. "|line:" .. tostring(lineId)
end

local function captureHasPlayerLine(capture)
  local capturedLines = capture and capture.payload and capture.payload.lines or {}
  for _, capturedLine in ipairs(capturedLines) do
    if asString(capturedLine.role) == "player" then
      return true
    end
  end
  return false
end

local function captureHistoryIndex(capture)
  local capturedLines = capture and capture.payload and capture.payload.lines or {}
  for _, capturedLine in ipairs(capturedLines) do
    local historyIndex = tonumber(capturedLine.history_index)
    if historyIndex ~= nil then return historyIndex end
  end
  return nil
end

local function compactDialogueTransport(capture)
  if type(capture) ~= "table" then return capture end
  local nearby = BG3AI.NearbyCharacters
  local compact = nearby and nearby.CompactEventSnapshot
  if type(compact) ~= "function" then return capture end
  capture.source_snapshot = compact(capture.source_snapshot)
  local payload = capture.payload
  if type(payload) == "table" then
    payload.host_snapshot = compact(payload.host_snapshot)
    if type(payload.nearby_characters) == "table" then
      for index, snapshot in ipairs(payload.nearby_characters) do
        payload.nearby_characters[index] = compact(snapshot)
      end
    end
  end
  return capture
end

local function writeDialogueCaptureLog(capture)
  local capturedLines = capture and capture.payload and capture.payload.lines or {}
  for _, capturedLine in ipairs(capturedLines) do
    if BG3AI.DialogueLog ~= nil then
      BG3AI.DialogueLog(
        capturedLine.speaker_name ~= "" and capturedLine.speaker_name or capturedLine.role,
        capturedLine.text
      )
    end
  end
end

local function queueDialogueCaptureLog(message)
  local captureId = asString(message and message.capture_id)
  if captureId == "" then
    writeDialogueCaptureLog(message)
    return
  end

  Capture.PendingDialogueLogs[captureId] = message
  Capture.DialogueLogGeneration = Capture.DialogueLogGeneration + 1
  local generation = Capture.DialogueLogGeneration
  Ext.Timer.WaitForRealtime(75, function()
    if generation ~= Capture.DialogueLogGeneration then
      return
    end
    for _, capture in ipairs(Capture.Outbox) do
      local pendingId = asString(capture and capture.capture_id)
      if Capture.PendingDialogueLogs[pendingId] ~= nil then
        writeDialogueCaptureLog(capture)
        Capture.PendingDialogueLogs[pendingId] = nil
      end
    end
  end)
end

function Capture.EmitDialogueLines(instanceId, state, dialogInstance, oldNodeUuid, newNodeUuid, automated, lines)
  if lines == nil or #lines == 0 then
    return
  end

  -- The focused dialogue view model exposes the exact committed transcript.
  -- Server graph reconstruction can point at an unselected sibling while a
  -- nested companion branch changes instances, so it is only a fallback when
  -- committed client capture is disabled. Automated dialogue and voice barks
  -- remain server-authoritative.
  if getConfig().ClientSelectedAnswerCaptureEnabled ~= false
      and state ~= nil and tostring(state.EventName or "") == "DialogStarted" then
    local committedClientLines = {}
    for _, line in ipairs(lines) do
      if line.constructor == "ClientDisplayedDialogue"
          or line.constructor == "ClientSelectedAnswer" then
        table.insert(committedClientLines, line)
      end
    end
    if #committedClientLines == 0 then
      log("suppressed focused server reconstruction; awaiting committed client transcript instance="
        .. tostring(instanceId))
      return
    end
    lines = committedClientLines
  end

  -- If the focused client observer won the race, suppress the same server line
  -- for a short echo window. Client-displayed lines themselves bypass this.
  local filteredLines = {}
  local now = tonumber(Ext.Timer.MonotonicTime()) or 0
  for _, line in ipairs(lines) do
    local signature = normalizedLineText((line.speaker_name or "") .. "|" .. (line.text or ""))
    local clientSeen = tonumber(Capture.ClientDisplayedSeen[signature])
    if line.constructor ~= "ClientDisplayedDialogue"
        and line.constructor ~= "ClientSelectedAnswer"
        and clientSeen ~= nil
        and now - clientSeen < 2500 then
      log("suppressed server/client dialogue echo speaker=" .. tostring(line.speaker_name))
    else
      table.insert(filteredLines, line)
    end
  end
  lines = filteredLines
  if #lines == 0 then
    return
  end

  state = state or {
    Dialog = "",
    SpeakerIndexActors = {}
  }
  local firstSpeaker = lines[#lines].speaker_name or ""
  local speakers = {}
  if dialogInstance ~= nil then
    speakers = getSpeakerList(dialogInstance)
  end
  local syntheticDialogue = lines[#lines].constructor == "BG3AISyntheticTimelineHistory"
  local message = {
    timestamp = nowText(),
    type = "base_game_dialogue",
    source = {
      name = firstSpeaker,
      kind = "dialogue"
    },
    target = {
      name = "",
      kind = "none"
    },
    position = {
      x = 0.0,
      y = 0.0,
      z = 0.0
    },
    radius = tonumber(getConfig().NearbyRadius) or 25.0,
    payload = {
      instance_id = tostring(instanceId),
      dialog = state.Dialog,
      automated = automated,
      old_node_uuid = oldNodeUuid,
      new_node_uuid = newNodeUuid,
      speakers = speakers,
      speaker_index_actors = state.SpeakerIndexActors or {},
      synthetic = syntheticDialogue,
      voice_bark = isVoiceBarkInstance(state, dialogInstance),
      capture_kind = isVoiceBarkInstance(state, dialogInstance) and "voice_bark"
        or (automated and "automated_dialogue" or "dialogue"),
      start_event = tostring(state.EventName or ""),
      lines = lines
    }
  }

  local sourceGuid = tostring(lines[#lines].speaker_guid or "")
  message.source.guid = sourceGuid
  -- A voice bark the player triggered through an emote is the character
  -- deliberately speaking: EmoteService relabels it as ordinary dialogue.
  if message.payload.voice_bark == true and BG3AI.Emotes ~= nil and BG3AI.Emotes.ClaimVoiceBarkCapture ~= nil then
    local claimOk, claimErr = pcall(BG3AI.Emotes.ClaimVoiceBarkCapture, message, sourceGuid)
    if not claimOk then
      log("emote voice line claim failed: " .. tostring(claimErr))
    end
  end
  if sourceGuid ~= "" and BG3AI.CharacterState ~= nil and BG3AI.CharacterState.Capture ~= nil then
    message.source_snapshot = BG3AI.CharacterState.Capture(sourceGuid, {
      reason = "dialogue",
      refresh_expensive = false
    })
    if type(message.source_snapshot) == "table" then
      message.source_snapshot.inventory = nil
      message.source_snapshot.inventory_probe = nil
      message.source_snapshot.skills = nil
      message.source_snapshot.spells = nil
      message.source_snapshot.nearby_objects = nil
      message.source_snapshot.nearby_object_probe = nil
    end
    message.position = message.source_snapshot and message.source_snapshot.position or message.position
    message.location = message.source_snapshot and message.source_snapshot.location or {}
  end
  if sourceGuid ~= "" and not syntheticDialogue and BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.ShouldCaptureDialogue ~= nil then
    local shouldCapture, distance = BG3AI.NearbyCharacters.ShouldCaptureDialogue(sourceGuid, tonumber(message.radius) or 25.0)
    message.payload.distance_to_host = distance
    if not shouldCapture then
      message.payload.outside_dialogue_radius = true
      log("capturing distant dialogue speaker=" .. tostring(firstSpeaker)
        .. " distance=" .. tostring(distance)
        .. " radius=" .. tostring(message.radius))
    end
  end
  if BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.AttachLatest ~= nil then
    BG3AI.NearbyCharacters.AttachLatest(message, sourceGuid)
  end
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.Attach ~= nil then
    BG3AI.GameContext.Attach(message, sourceGuid)
  end

  if BG3AI.IsEventEnabled == nil or BG3AI.IsEventEnabled("base_game_dialogue") then
    Capture.NextCaptureId = Capture.NextCaptureId + 1
    message.capture_id = "dialogue-" .. nowText() .. "-" .. tostring(Capture.NextCaptureId)
    local insertIndex = nil
    local singleLine = #lines == 1 and lines[1] or nil
    local lateClientPlayer = singleLine ~= nil
      and asString(singleLine.role) == "player"
      and asString(singleLine.constructor) == "ClientSelectedAnswer"
    if lateClientPlayer then
      -- The server node transition can report the NPC reply a few milliseconds
      -- before the focused client exposes Tav's committed Avatar history row.
      -- Keep mailbox transcript order logical by moving that late player row
      -- ahead of only the immediately preceding same-dialogue NPC tail.
      local playerHistoryIndex = tonumber(singleLine.history_index)
      for captureIndex = #Capture.Outbox, 1, -1 do
        local priorCapture = Capture.Outbox[captureIndex]
        local priorTimestamp = tonumber(priorCapture and priorCapture.timestamp)
        local captureAge = priorTimestamp ~= nil and (now - priorTimestamp) or 1000000000
        local sameInstance = tostring(priorCapture and priorCapture.payload
          and priorCapture.payload.instance_id or "") == tostring(instanceId)
        if not sameInstance or captureAge < 0 or captureAge > 750 or captureHasPlayerLine(priorCapture) then
          break
        end
        -- A committed history index is an ordering boundary. Move the player
        -- row across a later row, but never ahead of the NPC question that has
        -- a smaller index. Server-only reply captures have no index and remain
        -- eligible for the narrow arrival-race correction.
        local priorHistoryIndex = captureHistoryIndex(priorCapture)
        if playerHistoryIndex ~= nil and priorHistoryIndex ~= nil then
          if priorHistoryIndex <= playerHistoryIndex then break end
        end
        insertIndex = captureIndex
      end
    end
    compactDialogueTransport(message)
    if insertIndex ~= nil then
      message.payload.late_player_reordered = true
      table.insert(Capture.Outbox, insertIndex, message)
      log("reordered late client player line ahead of immediate NPC reply")
    else
      table.insert(Capture.Outbox, message)
    end
    while #Capture.Outbox > 64 do
      table.remove(Capture.Outbox, 1)
    end
    -- Hot reload preserves the rolling outbox. Compact older entries too so a
    -- prior replay storm cannot leave Godot parsing a multi-megabyte mailbox.
    for _, capture in ipairs(Capture.Outbox) do
      compactDialogueTransport(capture)
    end
    queueDialogueCaptureLog(message)
    saveOut("BaseGameDialogue", "base_game_dialogue.json", {
      timestamp = nowText(),
      type = "base_game_dialogue_batch",
      captures = Capture.Outbox
    })
  else
    writeDialogueCaptureLog(message)
    log("base_game_dialogue bridge event disabled by settings")
  end
end

function Capture.OnClientDisplayedDialogue(data)
  if type(data) ~= "table" or tostring(data.type or "") ~= "client_displayed_dialogue" then
    return
  end

  local speakerName = asString(data.speaker_name)
  local text = asString(data.text)
  if speakerName == "" or text == "" then
    return
  end

  -- NOTE: a text-based exclusion used to sit here (checking
  -- BG3AI.Speech.IsRecentGeneratedSpeechText), added to stop a generated
  -- line from being logged twice. It has been removed: since
  -- Capture.OnDialogStarted unconditionally ignores every BG3AI-generated
  -- dialog instance/resource (via IsGeneratedDialogInstance /
  -- IsGeneratedDialogResource, see that function -- there is no code path
  -- where a generated line ever reaches Capture.Outbox), this client-
  -- observed path is the ONLY place a generated line is ever recorded. A
  -- text-match window here wasn't preventing a second copy -- it was
  -- deleting the sole copy for as long as the window stayed open (which,
  -- at GeneratedSpeechEchoWindowMs=4000ms against a
  -- DialogCapturePollIntervalMs=200ms poll, was effectively "almost
  -- always"). This was a confirmed contributor to generated speech going
  -- missing from the captured/logged output. The Capture.Outbox cross-check
  -- immediately below still correctly de-duplicates a line that legitimately
  -- WAS captured both ways (e.g. genuine base-game/vanilla dialogue seen by
  -- both the server node-scan and this client scrape), so removing this
  -- text-only check does not reintroduce double-logging for that case.
  local signature = normalizedLineText(speakerName .. "|" .. text)
  local now = tonumber(Ext.Timer.MonotonicTime()) or 0
  local captureWindow = asString(data.capture_window)
  local windowInstanceId = string.match(captureWindow, "^(.-):%d+$") or ""

  -- If the exact line was already recovered from an unambiguous server node,
  -- the client display is confirmation rather than a second event.
  for captureIndex = #Capture.Outbox, math.max(1, #Capture.Outbox - 8), -1 do
    local capture = Capture.Outbox[captureIndex]
    local captureAge = now - (tonumber(capture and capture.timestamp) or -1000000000)
    local capturedLines = capture and capture.payload and capture.payload.lines or {}
    local sameInstance = windowInstanceId ~= ""
      and tostring(capture and capture.payload and capture.payload.instance_id or "") == windowInstanceId
    for _, capturedLine in ipairs(capturedLines) do
      local sameClientWindow = captureWindow ~= ""
        and tostring(capturedLine.capture_window or "") == captureWindow
      local recentCapture = captureAge >= 0 and captureAge < 2500
      if recentCapture and (sameInstance or sameClientWindow or windowInstanceId == "")
          and normalizedLineText((capturedLine.speaker_name or "") .. "|" .. (capturedLine.text or "")) == signature then
        Capture.ClientDisplayedSeen[signature] = now
        return
      end
    end
  end
  Capture.ClientDisplayedSeen[signature] = now

  local instanceId = "client-display"
  local state = nil
  if windowInstanceId ~= "" then
    instanceId = windowInstanceId
    state = Capture.Active[windowInstanceId] or Capture.RecentDialogStates[windowInstanceId]
  end
  if state == nil then
    for activeInstanceId, activeState in pairs(Capture.Active) do
      instanceId = tostring(activeInstanceId)
      state = activeState
      break
    end
  end
  state = state or {
    Dialog = "",
    SpeakerIndexActors = {}
  }

  local compactName = compactSpeakerName(speakerName)
  local hostPlayer = playerSpeakerForChoice(nil, state)
  local hostPlayerName = compactSpeakerName(hostPlayer and hostPlayer.name or "")
  local playerAlias = data.player_answer == true
    or compactName == "us"
    or compactName == "player"
    or compactName == "theplayer"
    or compactName == "tav"
    or compactName == "you"
    or (hostPlayerName ~= "" and hostPlayerName ~= "player" and compactName == hostPlayerName)
  local speaker = nil
  if data.player_answer == true then
    speaker = {
      role = "player",
      guid = asString(data.speaker_guid),
      name = speakerName,
      slot = asString(data.speaker_slot) ~= "" and asString(data.speaker_slot) or "client_selected_answer"
    }
  elseif playerAlias then
    speaker = hostPlayer
  else
    speaker = speakerForDisplayName(state, speakerName, "client")
    speaker = normalizeResolvedPlayerSpeaker(speaker)
  end
  local role = compactName == "narrator" and "narrator" or (speaker and speaker.role or "speaker")
  local canonicalSpeakerName = speaker and asString(speaker.name) or ""
  if canonicalSpeakerName == "" then
    canonicalSpeakerName = speakerName
  end
  local canonicalSignature = normalizedLineText(canonicalSpeakerName .. "|" .. text)
  if canonicalSignature ~= signature then
    for captureIndex = #Capture.Outbox, math.max(1, #Capture.Outbox - 8), -1 do
      local capture = Capture.Outbox[captureIndex]
      local captureAge = now - (tonumber(capture and capture.timestamp) or -1000000000)
      local capturedLines = capture and capture.payload and capture.payload.lines or {}
      local sameInstance = windowInstanceId ~= ""
        and tostring(capture and capture.payload and capture.payload.instance_id or "") == windowInstanceId
      for _, capturedLine in ipairs(capturedLines) do
        local sameClientWindow = captureWindow ~= ""
          and tostring(capturedLine.capture_window or "") == captureWindow
        local recentCapture = captureAge >= 0 and captureAge < 2500
        if recentCapture and (sameInstance or sameClientWindow or windowInstanceId == "")
            and normalizedLineText((capturedLine.speaker_name or "") .. "|" .. (capturedLine.text or "")) == canonicalSignature then
          Capture.ClientDisplayedSeen[signature] = now
          Capture.ClientDisplayedSeen[canonicalSignature] = now
          return
        end
      end
    end
  end
  Capture.ClientDisplayedSeen[canonicalSignature] = now
  local line = {
    role = role,
    speaker_name = canonicalSpeakerName,
    speaker_guid = speaker and speaker.guid or "",
    speaker_slot = speaker and speaker.slot or "client",
    node_uuid = (data.player_answer == true and "client-selected-answer:" or "client-display:")
      .. tostring(data.sequence or now),
    source_node_uuid = "",
    constructor = data.player_answer == true and "ClientSelectedAnswer" or "ClientDisplayedDialogue",
    handles = {},
    text = text,
    line_id = "",
    line_id_source = asString(data.line_id_source) ~= "" and asString(data.line_id_source) or "client_display",
    capture_method = asString(data.capture_method),
    capture_window = captureWindow,
    history_index = asString(data.history_index),
    history_line_type = asString(data.line_type),
    ui_context = asString(data.ui_context),
    ui_type = asString(data.ui_type),
    ui_name = asString(data.ui_name)
  }

  local automated = isAutomatedInstance(state, nil)
  Capture.EmitDialogueLines(
    instanceId,
    state,
    nil,
    "",
    line.node_uuid,
    automated,
    {line}
  )
  log("accepted client-displayed dialogue speaker=" .. canonicalSpeakerName
    .. " method=" .. tostring(line.capture_method))
end

function Capture.OnClientSelectedAnswer(data)
  if type(data) ~= "table" or tostring(data.type or "") ~= "client_selected_answer" then
    return
  end

  local text = asString(data.text)
  if text == "" then return end

  local captureWindow = asString(data.capture_window)
  local instanceId = asString(data.instance_id)
  if instanceId == "" then
    instanceId = string.match(captureWindow, "^(.-):%d+$") or ""
  end
  local state = instanceId ~= "" and (Capture.Active[instanceId] or Capture.RecentDialogStates[instanceId]) or nil
  if state == nil then
    for activeInstanceId, activeState in pairs(Capture.Active) do
      instanceId = tostring(activeInstanceId)
      state = activeState
      break
    end
  end
  state = state or {Dialog = "", SpeakerIndexActors = {}}

  local dialogInstance = instanceId ~= "" and getDialogManagerDialog(instanceId) or nil
  local player = normalizeResolvedPlayerSpeaker(playerSpeakerForChoice(dialogInstance, state))
  local selectedSpeakerName = asString(data.speaker_name)
  if selectedSpeakerName ~= "" and not isLocalizationResourceName(selectedSpeakerName) then
    local selectedPlayer = speakerForDisplayName(state, selectedSpeakerName, "client_selected_answer")
    if selectedPlayer ~= nil and isUuidText(selectedPlayer.guid or "") then
      player = selectedPlayer
    elseif player ~= nil then
      -- The dialogue view model's SelectedCharacter owns SelectedAnswer, so its
      -- display name is authoritative even when no client entity GUID crosses
      -- the network channel. Preserve the server-resolved player GUID/slot.
      player.name = selectedSpeakerName
    else
      player = selectedPlayer
    end
    if player ~= nil then player.role = "player" end
  end
  local playerName = player and asString(player.name) or ""
  if playerName == "" then playerName = "(Player)" end

  Capture.OnClientDisplayedDialogue({
    type = "client_displayed_dialogue",
    sequence = data.sequence,
    speaker_name = playerName,
    speaker_guid = player and asString(player.guid) or "",
    speaker_slot = player and asString(player.slot) or "client_selected_answer",
    text = text,
    capture_method = asString(data.capture_method) ~= "" and asString(data.capture_method)
      or "client_active_dialogue_selected_answer",
    capture_window = captureWindow,
    player_answer = true,
    line_id_source = asString(data.line_id_source) ~= "" and asString(data.line_id_source)
      or "client_selected_answer",
    history_index = data.history_index,
    line_type = data.line_type
  })
end

function Capture.OnClientDialogueHistoryLine(data)
  if type(data) ~= "table" or tostring(data.type or "") ~= "client_dialogue_history_line" then
    return
  end

  local lineType = string.lower(asString(data.line_type))
  local historySpeakerName = asString(data.speaker_name)
  local selectedTavName = asString(getConfig().SelectedTavDisplayName)
  local playerLine = lineType == "avatar"
    or (selectedTavName ~= ""
      and compactSpeakerName(historySpeakerName) == compactSpeakerName(selectedTavName))
  if playerLine then
    Capture.OnClientSelectedAnswer({
      type = "client_selected_answer",
      sequence = data.sequence,
      instance_id = data.instance_id,
      speaker_name = data.speaker_name,
      text = data.text,
      capture_method = asString(data.capture_method) ~= "" and asString(data.capture_method)
        or "client_active_dialogue_history",
      capture_window = data.capture_window,
      line_id_source = "client_dialogue_history",
      history_index = data.history_index,
      line_type = data.line_type
    })
    return
  end

  Capture.OnClientDisplayedDialogue({
    type = "client_displayed_dialogue",
    sequence = data.sequence,
    speaker_name = data.speaker_name,
    text = data.text,
    capture_method = asString(data.capture_method) ~= "" and asString(data.capture_method)
      or "client_active_dialogue_history",
    capture_window = data.capture_window,
    line_id_source = "client_dialogue_history",
    history_index = data.history_index,
    line_type = data.line_type
  })
end

function Capture.ProcessVisitedNodes(instanceId, state, dialogInstance)
  local visited = getOrderedVisitedNodeUuids(dialogInstance)
  if #visited == 0 then
    return false
  end

  local nodes = getNodes(dialogInstance)
  if nodes == nil then
    Capture.WriteProbe(instanceId, "visited_nodes_missing_node_map", dialogInstance)
    return false
  end

  state.EmittedVisitedNodeUuids = state.EmittedVisitedNodeUuids or {}
  state.EmittedPlayerNodeUuids = state.EmittedPlayerNodeUuids or {}
  state.EmittedSpeakerNodeUuids = state.EmittedSpeakerNodeUuids or {}

  local automated = isAutomatedInstance(state, dialogInstance)
  local lines = {}
  local firstNewUuid = ""
  local lastUuid = ""

  for _, entry in ipairs(visited) do
    local nodeUuid = entry.uuid
    lastUuid = nodeUuid
    if state.EmittedVisitedNodeUuids[nodeUuid] ~= true then
      local node = findNodeByUuid(nodes, nodeUuid)
      if node == nil then
        log("visited node not found " .. tostring(nodeUuid))
        if state.LastVisitedNodeNotFoundProbeUuid ~= nodeUuid then
          state.LastVisitedNodeNotFoundProbeUuid = nodeUuid
          Capture.WriteProbe(instanceId, "visited_node_not_found:" .. tostring(nodeUuid), dialogInstance)
        end
      else
        local line = makeVisitedLine(instanceId, state, dialogInstance, nodes, nodeUuid, node, automated)
        if line ~= nil then
          if firstNewUuid == "" then
            firstNewUuid = nodeUuid
          end
          table.insert(lines, line)
        end
      end
      state.EmittedVisitedNodeUuids[nodeUuid] = true
    end
  end

  if #lines == 0 then
    return false
  end

  for _, line in ipairs(lines) do
    markLineEmitted(state, line)
  end

  Capture.EmitDialogueLines(instanceId, state, dialogInstance, firstNewUuid, lastUuid, automated, lines)
  state.LastNodeUuid = lastUuid
  log("emitted visited dialogue batch instance=" .. tostring(instanceId)
    .. " count=" .. tostring(#lines)
    .. " first=" .. tostring(firstNewUuid)
    .. " last=" .. tostring(lastUuid))
  return true
end

function Capture.ProcessNodeChange(instanceId, state, dialogInstance, oldNodeUuid, newNodeUuid, newLineId, newLineIdSource, oldLineId, oldLineIdSource)
  local nodes = getNodes(dialogInstance)
  if nodes == nil then
    Capture.WriteProbe(instanceId, "nodes_missing", dialogInstance)
    return
  end

  local node = findNodeByUuid(nodes, newNodeUuid)
  if node == nil then
    Capture.WriteProbe(instanceId, "node_not_found:" .. tostring(newNodeUuid), dialogInstance)
    return
  end

  state.EmittedPlayerNodeUuids = state.EmittedPlayerNodeUuids or {}
  state.EmittedSpeakerNodeUuids = state.EmittedSpeakerNodeUuids or {}

  local automated = isAutomatedInstance(state, dialogInstance)
  local pendingPlayerLine = nil
  local lines = {}
  local choiceNode = nil
  local choiceNodeSource = ""
  if oldNodeUuid ~= "" then
    choiceNode = findNodeByUuid(nodes, oldNodeUuid)
    choiceNodeSource = "old_node"
  end
  -- InstanceDialogChanged resets LastNodeUuid before the first line of a
  -- nested companion dialog. In that case the committed Tav question is the
  -- unique player-question parent of the newly active NPC answer. Resolve the
  -- parent even when oldNodeUuid is empty; otherwise the first Tav line in
  -- every nested branch is silently skipped.
  if choiceNode == nil or not isPlayerChoiceNode(choiceNode) then
    local playerParents = {}
    for _, candidate in ipairs(findParentNodeCandidates(nodes, newNodeUuid)) do
      if isPlayerChoiceNode(candidate) then
        table.insert(playerParents, candidate)
      end
    end
    if #playerParents == 1 then
      choiceNode = playerParents[1]
      choiceNodeSource = oldNodeUuid == "" and "nested_dialog_parent" or "single_parent"
    elseif #playerParents > 1 then
      log("suppressed ambiguous player-choice parent new=" .. tostring(newNodeUuid) .. " count=" .. tostring(#playerParents))
      if state.LastAmbiguousPlayerParentProbeUuid ~= newNodeUuid then
        state.LastAmbiguousPlayerParentProbeUuid = newNodeUuid
        Capture.WriteProbe(instanceId, "ambiguous_player_parent:" .. tostring(newNodeUuid) .. ":" .. tostring(#playerParents), dialogInstance)
      end
    end
  end
  if choiceNode ~= nil and isPlayerChoiceNode(choiceNode) then
    local choiceUuid = getNodeUuid(choiceNode)
    local selectedChoiceLineId, selectedChoiceSource = currentNodeLineSelection(dialogInstance, choiceUuid)
    if selectedChoiceLineId ~= nil then
      oldLineId = selectedChoiceLineId
      oldLineIdSource = selectedChoiceSource
    elseif choiceNodeSource ~= "old_node" then
      -- A parent recovered after a nested-dialog transition has no relation to
      -- the previous dialog's line selection. Resolve its sole displayed text.
      oldLineId = nil
      oldLineIdSource = choiceNodeSource
    end
    local playerKey = emissionKey(choiceUuid, oldLineId)
    local playerText, playerTextError = nil, nil
    if oldLineId ~= nil then
      playerText, playerTextError = resolveTextForExactLine(nodes, choiceNode, oldLineId)
    end
    if playerText == nil and oldLineId == nil then
      playerText, playerTextError = requireSingleResolvedText(resolveTextForNode(nodes, choiceNode))
    end
    if playerText ~= nil and #playerText.texts > 0 and state.EmittedPlayerNodeUuids[playerKey] ~= true then
      playerText.line_id_source = oldLineIdSource ~= "" and oldLineIdSource or choiceNodeSource
      local playerSpeaker = playerSpeakerForChoice(dialogInstance, state)
      local speakerOk, speakerError = capturedSpeakerIsReliable(playerSpeaker, automated)
      if speakerOk then
        pendingPlayerLine = makeLine("player", playerSpeaker, choiceUuid, choiceNode, playerText)
        pendingPlayerLine._player_uuid = playerKey
      else
        log("suppressed player line with unreliable speaker node=" .. tostring(choiceUuid) .. " reason=" .. tostring(speakerError))
      end
    elseif playerTextError ~= nil and state.LastAmbiguousTextProbeUuid ~= choiceUuid then
      state.LastAmbiguousTextProbeUuid = choiceUuid
      log("suppressed ambiguous player-choice text node=" .. tostring(choiceUuid) .. " source=" .. tostring(choiceNodeSource) .. " reason=" .. tostring(playerTextError))
      Capture.WriteProbe(instanceId, "ambiguous_player_text:" .. tostring(choiceUuid) .. ":" .. tostring(playerTextError), dialogInstance)
    end
  end

  local currentNodeSuppressed = false
  local currentKey = emissionKey(newNodeUuid, newLineId)
  if isPlayerChoiceNode(node) then
    local playerText, playerTextError = nil, nil
    if newLineId ~= nil then
      playerText, playerTextError = resolveTextForExactLine(nodes, node, newLineId)
    else
      playerText, playerTextError = requireSingleResolvedText(resolveTextForNode(nodes, node))
    end
    if playerText ~= nil and state.EmittedPlayerNodeUuids[currentKey] ~= true then
      playerText.line_id_source = newLineIdSource or ""
      local playerSpeaker = playerSpeakerForChoice(dialogInstance, state)
      local speakerOk = capturedSpeakerIsReliable(playerSpeaker, automated)
      if speakerOk then
        local playerLine = makeLine("player", playerSpeaker, newNodeUuid, node, playerText)
        playerLine._player_uuid = currentKey
        table.insert(lines, playerLine)
      end
    else
      currentNodeSuppressed = true
      if playerTextError ~= nil and state.LastAmbiguousTextProbeUuid ~= currentKey then
        state.LastAmbiguousTextProbeUuid = currentKey
        Capture.WriteProbe(instanceId, "exact_player_text:" .. currentKey .. ":" .. tostring(playerTextError), dialogInstance)
      end
    end
  elseif state.EmittedSpeakerNodeUuids[currentKey] == true then
    currentNodeSuppressed = true
    log("suppressed repeated speaker node/line " .. tostring(currentKey))
  else
    local npcText, npcTextError = nil, nil
    if newLineId ~= nil then
      npcText, npcTextError = resolveTextForExactLine(nodes, node, newLineId)
    else
      npcText, npcTextError = requireSingleResolvedText(resolveTextForNode(nodes, node))
    end
    if npcText ~= nil and #npcText.texts > 0 then
      npcText.line_id_source = newLineIdSource or ""
      local npcSpeaker = speakerForNode(dialogInstance, nodeForSpeakerResolution(nodes, node), "speaker", state)
      npcSpeaker = normalizeSpeakerForLine(npcSpeaker, node, npcText)
      npcSpeaker = normalizeResolvedPlayerSpeaker(npcSpeaker)
      local speakerOk, speakerError = capturedSpeakerIsReliable(npcSpeaker, automated)
      if speakerOk then
        local correction = nil
        npcSpeaker, correction = correctExclusiveTextSpeaker(npcSpeaker, automated, npcText, state)
        local speakerLine = makeLine(npcSpeaker.role or "speaker", npcSpeaker, newNodeUuid, node, npcText)
        if correction ~= nil then
          speakerLine.attribution_correction = correction
          log("corrected automated dialogue speaker node=" .. tostring(newNodeUuid)
            .. " from=" .. tostring(correction.original_speaker_name)
            .. " to=" .. tostring(npcSpeaker.name)
            .. " reason=" .. tostring(correction.reason))
        end
        speakerLine._speaker_uuid = currentKey
        table.insert(lines, speakerLine)
      else
        currentNodeSuppressed = true
        log("suppressed speaker line with unreliable speaker node=" .. tostring(newNodeUuid) .. " reason=" .. tostring(speakerError))
        if state.LastUnreliableSpeakerProbeUuid ~= newNodeUuid then
          state.LastUnreliableSpeakerProbeUuid = newNodeUuid
          Capture.WriteProbe(instanceId, "speaker_unreliable:" .. tostring(newNodeUuid) .. ":" .. tostring(speakerError), dialogInstance)
        end
      end
    elseif npcTextError ~= nil then
      currentNodeSuppressed = true
      log("suppressed ambiguous speaker text node=" .. tostring(newNodeUuid) .. " reason=" .. tostring(npcTextError))
      if state.LastAmbiguousTextProbeUuid ~= newNodeUuid then
        state.LastAmbiguousTextProbeUuid = newNodeUuid
        Capture.WriteProbe(instanceId, "ambiguous_speaker_text:" .. tostring(newNodeUuid) .. ":" .. tostring(npcTextError), dialogInstance)
      end
    end
  end

  local cachedPlayerLine = state.PendingCommittedPlayerLine or state.PendingHighlightedPlayerLine
  if pendingPlayerLine ~= nil then
    table.insert(lines, 1, pendingPlayerLine)
  elseif cachedPlayerLine ~= nil then
    local hasPlayerLine = false
    for _, line in ipairs(lines) do
      if line.role == "player" then
        hasPlayerLine = true
        break
      end
    end
    local cachedKey = cachedPlayerLine._player_uuid
    local alreadyEmitted = cachedKey ~= nil and state.EmittedPlayerNodeUuids[cachedKey] == true
    if not hasPlayerLine and not alreadyEmitted then
      table.insert(lines, 1, cachedPlayerLine)
    end
  end
  state.PendingCommittedPlayerLine = nil
  state.PendingHighlightedPlayerLine = nil

  if #lines == 0 then
    if currentNodeSuppressed then
      return
    end

    log("node change had no text old=" .. tostring(oldNodeUuid) .. " new=" .. tostring(newNodeUuid))
    if state.LastNoTextProbeUuid ~= newNodeUuid then
      state.LastNoTextProbeUuid = newNodeUuid
      Capture.WriteProbe(instanceId, "node_text_missing:" .. tostring(newNodeUuid), dialogInstance)
    end
    return
  end

  for _, line in ipairs(lines) do
    markLineEmitted(state, line)
  end

  Capture.EmitDialogueLines(instanceId, state, dialogInstance, oldNodeUuid, newNodeUuid, automated, lines)
end

function Capture.ScanInstance(instanceId, state)
  if BG3AI.Speech ~= nil then
    if BG3AI.Speech.IsGeneratedDialogInstance ~= nil and BG3AI.Speech.IsGeneratedDialogInstance(instanceId) then
      Capture.Active[tostring(instanceId)] = nil
      log("ignored generated BG3AI speech instance=" .. tostring(instanceId))
      return
    end
    if BG3AI.Speech.IsGeneratedDialogResource ~= nil and BG3AI.Speech.IsGeneratedDialogResource(state.Dialog) then
      Capture.Active[tostring(instanceId)] = nil
      log("ignored generated BG3AI speech dialog=" .. tostring(state.Dialog) .. " instance=" .. tostring(instanceId))
      return
    end
  end

  local dialogInstance, err = getDialogManagerDialog(instanceId)
  if dialogInstance == nil then
    if state.ProbedMissing ~= true then
      state.ProbedMissing = true
      log("dialog instance " .. tostring(instanceId) .. " unavailable: " .. tostring(err))
    end
    return
  end

  local activeNodes = getNodes(dialogInstance)
  if activeNodes ~= nil then
    captureHighlightedPlayerChoice(state, dialogInstance, activeNodes)
    -- A committed answer can collapse NodeSelection to one question while
    -- CurrentNode still points at the preceding line. Cache it here so a
    -- following nested-dialog switch cannot discard the exact Tav text.
    captureSoleCommittedPlayerChoice(state, dialogInstance, activeNodes)
  end

  local currentNodeUuid = getCurrentNodeUuid(dialogInstance)
  if currentNodeUuid == "" then
    local soleSelection = soleNodeSelection(dialogInstance)
    if soleSelection ~= nil then
      local selectionKey = emissionKey(soleSelection.node_uuid, soleSelection.line_id)
      if selectionKey ~= state.LastSelectionOnlyKey then
        local oldNodeUuid = state.LastNodeUuid or ""
        local oldLineId = state.LastLineId
        local oldLineIdSource = state.LastLineIdSource
        state.LastSelectionOnlyKey = selectionKey
        state.LastNodeUuid = soleSelection.node_uuid
        state.LastLineId = soleSelection.line_id
        state.LastLineIdSource = soleSelection.source
        Capture.ProcessNodeChange(instanceId, state, dialogInstance, oldNodeUuid, soleSelection.node_uuid, soleSelection.line_id, soleSelection.source, oldLineId, oldLineIdSource)
      end
      return
    end
    if state.ProbedCurrentNode ~= true then
      state.ProbedCurrentNode = true
      Capture.WriteProbe(instanceId, "current_node_field_missing", dialogInstance)
    end
    return
  end

  local currentLineId, currentLineIdSource = currentNodeLineSelection(dialogInstance, currentNodeUuid)
  if currentNodeUuid ~= state.LastNodeUuid or currentLineId ~= state.LastLineId then
    local oldNodeUuid = state.LastNodeUuid or ""
    local oldLineId = state.LastLineId
    local oldLineIdSource = state.LastLineIdSource
    state.LastNodeUuid = currentNodeUuid
    state.LastLineId = currentLineId
    state.LastLineIdSource = currentLineIdSource
    log("Node/line change detected. Old: '" .. tostring(oldNodeUuid) .. "', New: '" .. tostring(currentNodeUuid)
      .. "', line=" .. tostring(currentLineId) .. " source=" .. tostring(currentLineIdSource))
    Capture.ProcessNodeChange(instanceId, state, dialogInstance, oldNodeUuid, currentNodeUuid, currentLineId, currentLineIdSource, oldLineId, oldLineIdSource)
  end
end

function Capture.SafeScanInstance(instanceId, state)
  local ok, err = pcall(Capture.ScanInstance, instanceId, state)
  if not ok then
    state.ScanErrorCount = (state.ScanErrorCount or 0) + 1
    if state.ScanErrorCount <= 3 or state.ScanErrorCount % 120 == 0 then
      log("dialog scan failed instance=" .. tostring(instanceId) .. ": " .. tostring(err))
    end
  else
    state.ScanErrorCount = 0
  end
  return ok
end

function Capture.DiscoverAndScanInstances()
  local ok, manager = safeCall("Ext.Utils.GetDialogManager discovery", function()
    return Ext.Utils.GetDialogManager()
  end)
  if not ok or manager == nil then
    return
  end
  local dialogs = readAny(manager, {"Dialogs", "dialogs"})
  local iterator, tableValue, initial = iterPairs(dialogs)
  if iterator == nil then
    return
  end

  local seen = {}
  local hasActive = false
  for key, dialogInstance in iterator, tableValue, initial do
    local instanceId = tostring(key)
    seen[instanceId] = true
    local state = Capture.Active[instanceId]
    -- Base-game banter that BanterService stopped, or is about to, was never
    -- heard, so the app must not hear about it either.
    local silenced = false
    if state == nil and BG3AI.Banter ~= nil and BG3AI.Banter.ShouldSkipCapture ~= nil
        and readAny(dialogInstance, {"AutomatedDialog"}) == true then
      local banterOk, skip = pcall(BG3AI.Banter.ShouldSkipCapture, instanceId,
        asString(readAny(dialogInstance, {"DialogResourceUUID", "InitialDialogResourceUUID"})))
      silenced = banterOk and skip == true
    end
    if silenced then
      goto next_instance
    end
    if state == nil then
      local resource = asString(readAny(dialogInstance, {"DialogResourceUUID", "InitialDialogResourceUUID"}))
      state = {
        Dialog = resource,
        LastNodeUuid = "",
        LastPlayerNodeUuid = "",
        EmittedVisitedNodeUuids = {},
        EmittedPlayerNodeUuids = {},
        EmittedSpeakerNodeUuids = {},
        SpeakerIndexActors = Capture.InstanceSpeakerActors[instanceId] or {},
        EventName = "DialogSystemDiscovered",
        StartedAt = nowText()
      }
      Capture.Active[instanceId] = state
      Capture.RecentDialogStates[instanceId] = state
      -- Same known-speaker resolution as Capture.OnDialogStarted, for the
      -- case where this discovery-poll path is what first notices a BG3AI-
      -- generated instance (e.g. its DialogStarted event fired before this
      -- module finished loading).
      local discoveredSpeakerName = ""
      if BG3AI.Speech ~= nil and BG3AI.Speech.GeneratedDialogs ~= nil then
        local generated = BG3AI.Speech.GeneratedDialogs[instanceId]
        local generatedSpeakerGuid = generated ~= nil and asString(generated.speaker) or ""
        if generatedSpeakerGuid ~= "" then
          discoveredSpeakerName = displayNameForGuid(generatedSpeakerGuid)
        end
      end
      -- Same is_generated signal as Capture.OnDialogStarted's broadcast, so
      -- a generated instance first noticed via this discovery-poll path
      -- (rather than the direct DialogStarted listener) still can't steal
      -- the client's committed-transcript pin.
      local discoveredIsGenerated = BG3AI.Speech ~= nil
        and BG3AI.Speech.IsGeneratedDialogInstance ~= nil
        and BG3AI.Speech.IsGeneratedDialogInstance(instanceId) == true
      broadcastClientCaptureWindow("start", state.EventName, state.Dialog, instanceId, discoveredSpeakerName, discoveredIsGenerated)
      log("dialog system discovered instance=" .. instanceId .. " dialog=" .. resource)
    end
    state.MissingSystemUpdates = 0
    hasActive = true
    Capture.SafeScanInstance(instanceId, state)
    ::next_instance::
  end

  if hasActive then
    Capture.StartPolling()
  end

  for instanceId, state in pairs(Capture.Active) do
    if not seen[instanceId] then
      state.MissingSystemUpdates = (state.MissingSystemUpdates or 0) + 1
      if state.MissingSystemUpdates >= 3 then
        state.EndedAt = nowText()
        Capture.RecentDialogStates[instanceId] = state
        broadcastClientCaptureWindow("stop", state.EventName, state.Dialog, instanceId)
        Capture.Active[instanceId] = nil
        Capture.InstanceSpeakerActors[instanceId] = nil
      end
    end
  end
end

function Capture.OnDialogSystemUpdate()
  if Capture.SystemUpdateBusy then
    return
  end
  Capture.SystemUpdateBusy = true
  local ok, err = pcall(Capture.DiscoverAndScanInstances)
  Capture.SystemUpdateBusy = false
  if not ok then
    log("dialog system update failed: " .. tostring(err))
  end
end

function Capture.Tick()
  Capture.Polling = false

  local hasActive = false
  for instanceId, state in pairs(Capture.Active) do
    hasActive = true
    Capture.SafeScanInstance(instanceId, state)
  end

  if hasActive then
    Capture.StartPolling()
  end
end

function Capture.StartPolling()
  if Capture.Polling then
    return
  end

  Capture.Polling = true
  Ext.Timer.WaitForRealtime(getConfig().DialogCapturePollIntervalMs or 50, function()
    Capture.Tick()
  end)
end

-- True for base-game banter that BanterService stopped as it started.
local function isSilencedBanter(eventName, instanceId)
  if eventName ~= "AutomatedDialogStarted" and eventName ~= "AutomatedDialogEnded" then
    return false
  end
  if BG3AI.Banter == nil or BG3AI.Banter.IsSilenced == nil then
    return false
  end
  local ok, silenced = pcall(BG3AI.Banter.IsSilenced, instanceId)
  return ok and silenced == true
end

-- Stops following an instance without recording anything more from it.
function Capture.DropInstance(instanceId, reason)
  instanceId = tostring(instanceId)
  local state = Capture.Active[instanceId]
  Capture.InstanceSpeakerActors[instanceId] = nil
  if state == nil then
    return
  end
  Capture.Active[instanceId] = nil
  broadcastClientCaptureWindow("stop", state.EventName, state.Dialog, instanceId)
  log("dropped instance=" .. instanceId .. " (" .. tostring(reason) .. ")")
end

function Capture.OnDialogStarted(eventName, dialog, instanceId)
  instanceId = tostring(instanceId)

  if isSilencedBanter(eventName, instanceId) then
    Capture.DropInstance(instanceId, "banter stopped")
    return
  end

  -- Notify the client that a (possibly new) dialog window has started
  -- BEFORE the generated-dialog exclusion below, and unconditionally --
  -- this used to be skipped entirely for BG3AI's own generated speech
  -- dialogs (the exclusion returned before ever reaching this broadcast).
  -- DialogueCaptureClient.lua's transcript-reset logic
  -- (resetCommittedTranscriptState) only runs in response to a "start"
  -- broadcast for a not-already-tracked instance, so every BG3AI-generated
  -- line was going out with the client's dedupe/seen-state never reset for
  -- it specifically. That's the current leading theory for why generated
  -- lines only reach the companion app's log intermittently: with no reset
  -- signal, the client keeps comparing each new one-off dialog's history
  -- against a baseline left over from whatever last genuinely reset it,
  -- rather than treating each generated line as the fresh, independent
  -- conversation it actually is. Broadcasting unconditionally fixes that
  -- without touching the server-side exclusion immediately below, which
  -- exists for a different reason (preventing this mod's own server-side
  -- node-scan capture from double-logging a generated line) and must stay.
  --
  -- Also resolve the known speaker for a BG3AI-generated (Speak) dialog
  -- instance and send it along. Speech.GeneratedDialogs[instanceId].speaker
  -- is a character GUID (the same value passed to Osi.StartDialog /
  -- Osi.StartBehaviorDialog when the line was spoken), so it is run through
  -- the same displayNameForGuid helper already used everywhere else in this
  -- file to turn a GUID into the plain display name ("Lae'zel",
  -- "Shadowheart", ...). The client stores this per instance and falls back
  -- to it for companion/NPC history rows whose own speaker can't be
  -- resolved -- see the matching comment in DialogueCaptureClient.lua.
  local knownSpeakerName = ""
  if BG3AI.Speech ~= nil and BG3AI.Speech.GeneratedDialogs ~= nil then
    local generated = BG3AI.Speech.GeneratedDialogs[instanceId]
    local generatedSpeakerGuid = generated ~= nil and asString(generated.speaker) or ""
    if generatedSpeakerGuid ~= "" then
      knownSpeakerName = displayNameForGuid(generatedSpeakerGuid)
    end
  end
  -- Decided up front (same helper used for the server-side exclusion just
  -- below) so the client can be told, in the very same "start" broadcast,
  -- that this instance is a synthetic BG3AI Speak line rather than a real
  -- new conversation. Without this, the client's capture-window handler
  -- had no way to tell a generated line's own DialogStarted apart from a
  -- genuine one, so it could seize the committed-transcript pin away from
  -- the player's still-ongoing conversation and wipe its dedupe baseline --
  -- the confirmed cause of player lines intermittently dropping out of the
  -- log after the companion-speaker fallback shipped.
  local isGeneratedInstance = BG3AI.Speech ~= nil
    and BG3AI.Speech.IsGeneratedDialogInstance ~= nil
    and BG3AI.Speech.IsGeneratedDialogInstance(instanceId) == true
  broadcastClientCaptureWindow("start", eventName, dialog, instanceId, knownSpeakerName, isGeneratedInstance)

  if BG3AI.Speech ~= nil then
    if BG3AI.Speech.IsGeneratedDialogInstance ~= nil and BG3AI.Speech.IsGeneratedDialogInstance(instanceId) then
      log(eventName .. " ignored generated BG3AI speech instance=" .. tostring(instanceId)
        .. " for server-side capture (client was still notified above)")
      return
    end
    if BG3AI.Speech.IsGeneratedDialogResource ~= nil and BG3AI.Speech.IsGeneratedDialogResource(dialog) then
      log(eventName .. " ignored generated BG3AI speech dialog=" .. tostring(dialog)
        .. " for server-side capture (client was still notified above)")
      return
    end
  end
  local existing = Capture.Active[instanceId]
  if existing ~= nil then
    existing.Dialog = tostring(dialog or existing.Dialog or "")
    existing.EventName = tostring(eventName or existing.EventName or "")
    existing.SpeakerIndexActors = Capture.InstanceSpeakerActors[instanceId] or existing.SpeakerIndexActors or {}
    Capture.RecentDialogStates[instanceId] = existing
    log(eventName .. " joined existing dialogue tracking dialog=" .. tostring(dialog) .. " instance=" .. tostring(instanceId))
    Capture.SafeScanInstance(instanceId, existing)
  else
    local speakerActors = Capture.InstanceSpeakerActors[instanceId] or {}
    local state = {
      Dialog = tostring(dialog or ""),
      LastNodeUuid = "",
      LastPlayerNodeUuid = "",
      LastLineId = nil,
      LastLineIdSource = "",
      EmittedVisitedNodeUuids = {},
      EmittedPlayerNodeUuids = {},
      EmittedSpeakerNodeUuids = {},
      SpeakerIndexActors = speakerActors,
      EventName = eventName,
      StartedAt = nowText()
    }
    Capture.Active[instanceId] = state
    Capture.RecentDialogStates[instanceId] = state

    log(eventName .. " tracking dialog=" .. tostring(dialog) .. " instance=" .. tostring(instanceId))
    Capture.SafeScanInstance(instanceId, state)
  end

  -- Bark selections can be exposed for less than the regular 50 ms polling
  -- interval. Sample a bounded burst around the authoritative start event.
  for _, delayMs in ipairs({1, 5, 10, 20, 35, 50, 75}) do
    Ext.Timer.WaitForRealtime(delayMs, function()
      if Capture.Active[instanceId] ~= nil then
        Capture.SafeScanInstance(instanceId, Capture.Active[instanceId])
      end
    end)
  end
  Capture.StartPolling()
end

function Capture.OnDialogEnded(eventName, dialog, instanceId)
  instanceId = tostring(instanceId)
  if isSilencedBanter(eventName, instanceId) then
    Capture.DropInstance(instanceId, "banter stopped")
    return
  end
  local state = Capture.Active[instanceId]
  if state ~= nil then
    Capture.SafeScanInstance(instanceId, state)
    state.EndedAt = nowText()
    Capture.RecentDialogStates[instanceId] = state
  end
  broadcastClientCaptureWindow("stop", eventName, dialog, instanceId)
  Capture.Active[instanceId] = nil
  Capture.InstanceSpeakerActors[instanceId] = nil
  log(eventName .. " stopped tracking dialog=" .. tostring(dialog) .. " instance=" .. tostring(instanceId))
end

function Capture.OnDialogActorJoined(dialog, instanceId, actor, speakerIndex)
  instanceId = tostring(instanceId)
  local actorGuid = extractGuid(actor)
  if actorGuid == "" then
    actorGuid = asString(actor)
  end
  if not isUuidText(actorGuid) then
    return
  end

  local map = Capture.InstanceSpeakerActors[instanceId]
  if map == nil then
    map = {}
    Capture.InstanceSpeakerActors[instanceId] = map
  end

  local slotText = asString(speakerIndex)
  map[slotText] = actorGuid
  local numericSlot = tonumber(slotText)
  if numericSlot ~= nil then
    map[tostring(numericSlot)] = actorGuid
  end

  local state = Capture.Active[instanceId]
  if state ~= nil then
    state.SpeakerIndexActors = map
    Capture.RecentDialogStates[instanceId] = state
  end

  log("DialogActorJoined dialog=" .. tostring(dialog)
    .. " instance=" .. tostring(instanceId)
    .. " speaker_index=" .. tostring(speakerIndex)
    .. " actor=" .. tostring(actorGuid)
    .. " name=" .. tostring(displayNameForGuid(actorGuid)))
end

function Capture.OnActorSpeakerIndexChanged(instanceId, actor, oldIndex, newIndex)
  instanceId = tostring(instanceId)
  local actorGuid = extractGuid(actor)
  if actorGuid == "" then
    actorGuid = asString(actor)
  end
  if not isUuidText(actorGuid) then
    return
  end

  local map = Capture.InstanceSpeakerActors[instanceId]
  if map == nil then
    map = {}
    Capture.InstanceSpeakerActors[instanceId] = map
  end

  local oldSlot = asString(oldIndex)
  if oldSlot ~= "" and map[oldSlot] == actorGuid then
    map[oldSlot] = nil
  end

  local newSlot = asString(newIndex)
  if newSlot ~= "" then
    map[newSlot] = actorGuid
    local numericSlot = tonumber(newSlot)
    if numericSlot ~= nil then
      map[tostring(numericSlot)] = actorGuid
    end
  end

  local state = Capture.Active[instanceId]
  if state ~= nil then
    state.SpeakerIndexActors = map
    Capture.RecentDialogStates[instanceId] = state
  end

  log("ActorSpeakerIndexChanged instance=" .. tostring(instanceId)
    .. " old_index=" .. tostring(oldIndex)
    .. " new_index=" .. tostring(newIndex)
    .. " actor=" .. tostring(actorGuid)
    .. " name=" .. tostring(displayNameForGuid(actorGuid)))
end

function Capture.OnInstanceDialogChanged(instanceId, oldDialog, newDialog, oldDialogStopping)
  instanceId = tostring(instanceId)
  local state = Capture.Active[instanceId]
  if state == nil then
    return
  end

  state.Dialog = tostring(newDialog or state.Dialog or "")
  state.LastNodeUuid = ""
  state.LastLineId = nil
  state.LastLineIdSource = ""
  state.LastSelectionOnlyKey = nil
  Capture.RecentDialogStates[instanceId] = state
  log("InstanceDialogChanged instance=" .. instanceId
    .. " old=" .. tostring(oldDialog)
    .. " new=" .. tostring(newDialog)
    .. " oldStopping=" .. tostring(oldDialogStopping))
end

local function registerEvent(name, arity, callback)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(name, arity, "after", callback)
  end)

  if ok then
    log("registered " .. name)
  else
    log("failed to register " .. name .. ": " .. tostring(err))
  end
end

if BG3AI.Channels ~= nil and BG3AI.Channels.DialogueCapture ~= nil then
  BG3AI.Channels.DialogueCapture:SetHandler(function(data)
    local ok, err = pcall(function()
      if type(data) == "table" and tostring(data.type or "") == "client_dialogue_history_line" then
        Capture.OnClientDialogueHistoryLine(data)
      elseif type(data) == "table" and tostring(data.type or "") == "client_selected_answer" then
        Capture.OnClientSelectedAnswer(data)
      else
        Capture.OnClientDisplayedDialogue(data)
      end
    end)
    if not ok then
      log("client displayed dialogue handler failed: " .. tostring(err))
    end
  end)
  log("registered client displayed dialogue channel")
else
  log("client displayed dialogue channel unavailable")
end

registerEvent("DialogStarted", 2, function(dialog, instanceId)
  Capture.OnDialogStarted("DialogStarted", dialog, instanceId)
end)
registerEvent("AutomatedDialogStarted", 2, function(dialog, instanceId)
  Capture.OnDialogStarted("AutomatedDialogStarted", dialog, instanceId)
end)
registerEvent("VoiceBarkStarted", 2, function(bark, instanceId)
  Capture.OnDialogStarted("VoiceBarkStarted", bark, instanceId)
end)
registerEvent("DialogEnded", 2, function(dialog, instanceId)
  Capture.OnDialogEnded("DialogEnded", dialog, instanceId)
end)
registerEvent("AutomatedDialogEnded", 2, function(dialog, instanceId)
  Capture.OnDialogEnded("AutomatedDialogEnded", dialog, instanceId)
end)
registerEvent("VoiceBarkEnded", 2, function(bark, instanceId)
  Capture.OnDialogEnded("VoiceBarkEnded", bark, instanceId)
end)
registerEvent("InstanceDialogChanged", 4, function(instanceId, oldDialog, newDialog, oldDialogStopping)
  Capture.OnInstanceDialogChanged(instanceId, oldDialog, newDialog, oldDialogStopping)
end)
registerEvent("DialogActorJoined", 4, function(dialog, instanceId, actor, speakerIndex)
  Capture.OnDialogActorJoined(dialog, instanceId, actor, speakerIndex)
end)
registerEvent("ActorSpeakerIndexChanged", 4, function(instanceId, actor, oldIndex, newIndex)
  Capture.OnActorSpeakerIndexChanged(instanceId, actor, oldIndex, newIndex)
end)
local systemUpdateOk, systemUpdateError = pcall(function()
  Ext.Entity.OnSystemUpdate("ServerDialog", function()
    Capture.OnDialogSystemUpdate()
  end)
end)
local systemPostUpdateOk, systemPostUpdateError = pcall(function()
  Ext.Entity.OnSystemPostUpdate("ServerDialog", function()
    Capture.OnDialogSystemUpdate()
  end)
end)
Capture.UsingSystemUpdate = systemUpdateOk
if systemUpdateOk or systemPostUpdateOk then
  log("registered dialogue system capture pre=" .. tostring(systemUpdateOk) .. " post=" .. tostring(systemPostUpdateOk))
else
  log("dialogue system capture unavailable; using timer fallback: pre=" .. tostring(systemUpdateError) .. " post=" .. tostring(systemPostUpdateError))
  Capture.StartPolling()
end

Ext.RegisterConsoleCommand("bg3ai_dialog_capture_probe", function(cmd, instanceId)
  instanceId = tostring(instanceId or "")
  if instanceId == "" then
    for activeInstanceId, _ in pairs(Capture.Active) do
      instanceId = tostring(activeInstanceId)
      break
    end
  end

  if instanceId == "" then
    log("no active dialog instance to probe")
    return
  end

  local dialogInstance = getDialogManagerDialog(instanceId)
  if dialogInstance == nil then
    log("dialog instance unavailable for probe: " .. instanceId)
    return
  end

  Capture.WriteProbe(instanceId, "manual_probe", dialogInstance)
end)

log("registered base-game dialogue capture")
