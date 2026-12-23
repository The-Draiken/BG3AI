-- Roleplay Director, server side.
--
-- The in-game Roleplay Director window (Client/RoleplayDirectorClient.lua)
-- sends its requests here over the RoleplayDirector net channel. This file
-- turns them into the same bridge messages the BG3 AI App's own dashboard
-- buttons create, so the app needs no changes:
--
--   Queue request  -> "impersonation" event (speech and/or action), or a
--                     "manual_speech" message for thoughts only and for the
--                     "In character (AI)" rewrite the app already supports.
--   Force nearby   -> "force_trigger" event.
--   Drive roleplay -> "drive_roleplay" event with one assignment per actor.
--
-- Actions picked in the window run here, in the game, right away, through
-- the same BG3AI.Actions.Execute the app's commands use. Events go out through
-- BG3AI.EventReporter.CommitEvent (events.json), like every other game event.

BG3AI = BG3AI or {}
BG3AI.Director = BG3AI.Director or {}

local Director = BG3AI.Director

local MAX_ITEMS = 160
local MAX_SPELLS = 220
local MAX_OBJECTS = 40
local ORIGIN = "ingame_director"

local DEFAULT_FORCE_CONTEXT = "A quiet beat opens in the current scene. Nearby eligible characters may think, act, or speak only if their current context, memories, relationships, or mood naturally call for it."

local function log(message)
  _P("[BG3AI][Director] " .. tostring(message))
end

local function getConfig()
  return BG3AI.Config or {}
end

local function nowText()
  return tostring(Ext.Timer.MonotonicTime())
end

local function nullGuid()
  return tostring(getConfig().NullGuid or "NULL_00000000-0000-0000-0000-000000000000")
end

-- Plain UUID from "Name_uuid", "uuid" or nil.
local function uuidOf(value)
  local text = tostring(value or "")
  if text == "" or text == nullGuid() then
    return nil
  end
  return text:match("(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$")
end

local function safe(label, callback)
  local ok, value = pcall(callback)
  if ok then
    return value
  end
  log(tostring(label) .. " failed: " .. tostring(value))
  return nil
end

local function osiTrue(callback)
  local ok, value = pcall(callback)
  return ok and (value == 1 or value == true)
end

local function trimText(value)
  local text = tostring(value or "")
  text = text:gsub("^%s+", "")
  text = text:gsub("%s+$", "")
  return text
end

local function oneLine(value)
  local text = tostring(value or "")
  text = text:gsub("[\r\n]+", " ")
  text = text:gsub("%s+", " ")
  return trimText(text)
end

-- Some mods append a second line to a character's name (for example a quest
-- tag). The window shows only the first line.
local function cleanName(value)
  local text = tostring(value or ""):gsub("\r", "\n")
  local first = text:match("^([^\n]*)") or text
  return trimText(first)
end

local function rawDisplayName(guid)
  if guid == nil then
    return ""
  end
  local handle = safe("GetDisplayName " .. tostring(guid), function()
    return Osi.GetDisplayName(guid)
  end)
  if handle == nil or handle == "" then
    return ""
  end
  local text = safe("ResolveTranslatedString " .. tostring(handle), function()
    return Osi.ResolveTranslatedString(handle)
  end)
  return tostring(text or "")
end

local function displayName(guid)
  return cleanName(rawDisplayName(guid))
end

local function hostGuid()
  local host = safe("GetHostCharacter", function()
    return Osi.GetHostCharacter()
  end)
  return uuidOf(host)
end

local function distanceBetween(left, right)
  if left == nil or right == nil then
    return nil
  end
  if left == right then
    return 0.0
  end
  local value = safe("GetDistanceTo", function()
    return Osi.GetDistanceTo(left, right)
  end)
  return tonumber(value)
end

local function positionOf(guid)
  if guid ~= nil then
    local ok, x, y, z = pcall(function()
      return Osi.GetPosition(guid)
    end)
    if ok and x ~= nil then
      return {x = tonumber(x) or 0.0, y = tonumber(y) or 0.0, z = tonumber(z) or 0.0}
    end
  end
  return {x = 0.0, y = 0.0, z = 0.0}
end

local function roundTenth(value)
  return math.floor((tonumber(value) or 0.0) * 10 + 0.5) / 10
end

local function clamp(value, low, high)
  value = tonumber(value) or low
  if value < low then
    return low
  end
  if value > high then
    return high
  end
  return value
end

local function newRequestId(kind)
  Director.Counter = (Director.Counter or 0) + 1
  return "ingame-" .. tostring(kind) .. "-" .. nowText() .. "-" .. tostring(math.random(100000, 999999)) .. "-" .. tostring(Director.Counter)
end

local function tavName(host)
  local configured = cleanName(getConfig().SelectedTavDisplayName)
  if configured ~= "" then
    return configured
  end
  return displayName(host)
end

function Director.HearingRadius()
  -- The app's settings sync copies its event radius into NearbyRadius.
  return math.max(1.0, tonumber(getConfig().NearbyRadius) or 12.0)
end

local function partyMembers()
  local output, seen = {}, {}
  for _, databaseName in ipairs({"DB_PartyMembers", "DB_Players"}) do
    pcall(function()
      local database = Osi[databaseName]
      if database == nil then
        return
      end
      for _, row in pairs(database:Get(nil) or {}) do
        local id = uuidOf(row[1])
        if id ~= nil and not seen[id] then
          seen[id] = true
          table.insert(output, id)
        end
      end
    end)
  end
  return output
end

---------------------------------------------------------------------------
-- Who is around
---------------------------------------------------------------------------

function Director.BuildNearby(speaker)
  local host = hostGuid()
  speaker = uuidOf(speaker) or host
  local radius = Director.HearingRadius()
  local entries, byId = {}, {}

  local function add(guid, tag)
    local id = uuidOf(guid)
    if id == nil then
      return
    end
    local existing = byId[id]
    if existing ~= nil then
      if tag == "picked" then
        existing.picked = true
      end
      return
    end
    if not osiTrue(function() return Osi.IsCharacter(id) end) then
      return
    end
    local name = displayName(id)
    if name == "" then
      return
    end
    local distance = distanceBetween(host, id)
    local entry = {
      guid = id,
      name = name,
      distance = distance ~= nil and roundTenth(distance) or -1,
      in_party = osiTrue(function() return Osi.IsPartyMember(id, 1) end),
      is_host = id == host,
      dead = osiTrue(function() return Osi.IsDead(id) end),
      picked = tag == "picked"
    }
    entry.far = entry.distance < 0 or entry.distance > radius + 0.25
    local fromSpeaker = distanceBetween(speaker, id)
    entry.speaker_distance = fromSpeaker ~= nil and roundTenth(fromSpeaker) or -1
    byId[id] = entry
    table.insert(entries, entry)
  end

  add(host, "host")
  for _, guid in ipairs(partyMembers()) do
    add(guid, "party")
  end
  local nearby = BG3AI.NearbyCharacters
  for _, entry in ipairs((nearby ~= nil and nearby.LastCharacters) or {}) do
    if type(entry) == "table" then
      add(entry.guid, "nearby")
    end
  end
  for guid, _ in pairs(Director.Picked or {}) do
    add(guid, "picked")
  end

  table.sort(entries, function(left, right)
    if left.is_host ~= right.is_host then
      return left.is_host
    end
    local leftDistance = left.distance < 0 and 99999 or left.distance
    local rightDistance = right.distance < 0 and 99999 or right.distance
    if leftDistance ~= rightDistance then
      return leftDistance < rightDistance
    end
    return string.lower(left.name) < string.lower(right.name)
  end)
  return entries, radius, host or ""
end

---------------------------------------------------------------------------
-- What the chosen character carries, knows and can reach
---------------------------------------------------------------------------

local function stackAmount(item)
  local ok, exact, total = pcall(function()
    return Osi.GetStackAmount(item)
  end)
  if ok then
    return math.max(1, tonumber(total) or tonumber(exact) or 1)
  end
  return 1
end

local function byName(left, right)
  return string.lower(left.name) < string.lower(right.name)
end

function Director.SpeakerDetails(guid)
  local id = uuidOf(guid)
  local details = {
    guid = id or "",
    name = id ~= nil and displayName(id) or "",
    inventory = {},
    equipped = {},
    spells = {},
    objects = {},
    gold = 0
  }
  local state = BG3AI.CharacterState
  if id == nil or state == nil then
    return details
  end

  local inventory = nil
  if state.RefreshInventory ~= nil then
    inventory = safe("RefreshInventory", function()
      return state.RefreshInventory(id)
    end)
  end
  local seenItems = {}
  for _, item in ipairs((type(inventory) == "table" and inventory.items) or {}) do
    local itemId = uuidOf(item.guid)
    local name = cleanName(item.name)
    if itemId ~= nil and name ~= "" and not seenItems[itemId] and #details.inventory < MAX_ITEMS then
      seenItems[itemId] = true
      table.insert(details.inventory, {
        guid = itemId,
        name = name,
        amount = stackAmount(itemId),
        equipped = item.is_equipped == true
      })
    end
  end
  table.sort(details.inventory, byName)

  if state.CaptureEquipment ~= nil then
    local equipment = safe("CaptureEquipment", function()
      return state.CaptureEquipment(id, inventory)
    end)
    for _, item in ipairs((type(equipment) == "table" and equipment.items) or {}) do
      local itemId = uuidOf(item.guid)
      local name = cleanName(item.name)
      if itemId ~= nil and name ~= "" then
        table.insert(details.equipped, {guid = itemId, name = name, slot = tostring(item.slot or "")})
      end
    end
  end

  if state.CaptureAbilities ~= nil then
    local book = safe("CaptureAbilities", function()
      return state.CaptureAbilities(id)
    end)
    local seenSpells = {}
    for _, spell in ipairs((type(book) == "table" and book.spells) or {}) do
      local spellId = tostring(spell.id or "")
      if spellId ~= "" and not seenSpells[spellId] and #details.spells < MAX_SPELLS then
        seenSpells[spellId] = true
        local name = cleanName(spell.name)
        if name == "" then
          name = spellId
        end
        table.insert(details.spells, {id = spellId, name = name, available = spell.available ~= false})
      end
    end
    table.sort(details.spells, byName)
  end

  if state.CaptureNearbyObjects ~= nil then
    local objects = safe("CaptureNearbyObjects", function()
      return state.CaptureNearbyObjects(id, true)
    end)
    for _, object in ipairs(objects or {}) do
      local objectId = uuidOf(object.guid)
      local name = cleanName(object.name)
      if objectId ~= nil and name ~= "" and #details.objects < MAX_OBJECTS then
        table.insert(details.objects, {guid = objectId, name = name, distance = roundTenth(object.distance)})
      end
    end
  end

  details.gold = tonumber(safe("GetGold", function()
    return Osi.GetGold(id)
  end)) or 0
  return details
end

---------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------

local function friendlyError(result)
  local text = tostring((type(result) == "table" and (result.error or result.reason)) or result or "unknown error")
  return (text:gsub("_", " "))
end

local function runAction(actor, action, arguments, requestId)
  if BG3AI.Actions == nil or BG3AI.Actions.Execute == nil then
    return false, {error = "action_service_not_loaded"}
  end
  local args = {}
  for key, value in pairs(type(arguments) == "table" and arguments or {}) do
    args[key] = value
  end
  args.actor_guid = actor
  local message = {
    type = "action_command",
    request_id = requestId,
    payload = {
      action = action,
      arguments = args,
      request_id = requestId,
      origin = ORIGIN
    }
  }
  local called, success, result = pcall(BG3AI.Actions.Execute, message)
  if not called then
    log("action " .. tostring(action) .. " raised: " .. tostring(success))
    return false, {error = tostring(success)}
  end
  result = type(result) == "table" and result or {}
  result.source_path = ORIGIN
  result.processed_at = nowText()
  if BG3AI.Bridge ~= nil and BG3AI.Bridge.WriteActionResult ~= nil then
    pcall(BG3AI.Bridge.WriteActionResult, result)
  end
  log("action " .. tostring(action) .. " by " .. tostring(actor) .. " success=" .. tostring(success == true)
    .. " error=" .. tostring(result.error or ""))
  return success == true, result
end

local function argName(args, key)
  local guid = uuidOf(args[key])
  if guid ~= nil then
    return displayName(guid)
  end
  return ""
end

local function spellNameFor(id)
  if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.SpellDisplayName ~= nil then
    local name = safe("SpellDisplayName", function()
      return BG3AI.CharacterState.SpellDisplayName(id)
    end)
    if name ~= nil and name ~= "" then
      return cleanName(name)
    end
  end
  return tostring(id or "")
end

-- Past-tense line for the app, written so it never contains the words the app
-- treats as an order to attack or cast again (see neutralize below).
local function describeDone(action, args)
  local target = argName(args, "target_guid")
  local item = argName(args, "item_guid")
  local object = argName(args, "object_guid")
  local amount = tonumber(args.amount) or 1
  local onTarget = target ~= "" and (" " .. target) or ""
  if action == "attack" then return "attacked" .. onTarget end
  if action == "start_combat" then return "started a fight with" .. onTarget end
  if action == "flee_combat" then return "fled from the fight" end
  if action == "join_combat_side" then return "took the side of" .. onTarget end
  if action == "switch_combat_side" then return "switched sides to join" .. onTarget end
  if action == "end_combat" then return "ended the fight" end
  if action == "leave_combat" then return "stepped out of the fight" end
  if action == "pick_up_object" then return "picked up " .. (object ~= "" and object or "an object") end
  if action == "use_world_object" then return "used " .. (object ~= "" and object or "an object") end
  if action == "use_inventory_item" then return "used " .. (item ~= "" and item or "an item") end
  if action == "drop_item" then return "dropped " .. (item ~= "" and item or "an item") end
  if action == "inspect_inventory_item" then return "looked closely at " .. (item ~= "" and item or "an item") end
  if action == "transfer_item" then return "gave " .. (amount > 1 and (tostring(amount) .. " x ") or "") .. (item ~= "" and item or "an item") .. (target ~= "" and (" to " .. target) or "") end
  if action == "trade_item" then return "offered to sell " .. (item ~= "" and item or "an item") .. (target ~= "" and (" to " .. target) or "") .. " for " .. tostring(tonumber(args.price_gold) or 0) .. " gold" end
  if action == "buy_item" then return "offered to buy " .. tostring(args.item_name or "an item") .. (target ~= "" and (" from " .. target) or "") .. " for " .. tostring(tonumber(args.price_gold) or 0) .. " gold" end
  if action == "give_gold" then return "offered " .. tostring(tonumber(args.amount_gold) or 0) .. " gold" .. (target ~= "" and (" to " .. target) or "") end
  if action == "search_inventory" then return "searched what" .. onTarget .. " carries" end
  if action == "equip_item" then return "equipped " .. (item ~= "" and item or "an item") end
  if action == "unequip_item" then return "took off " .. (item ~= "" and item or "an item") end
  if action == "use_spell" or action == "cast_spell" or action == "use_skill" then
    if target ~= "" then return "used a prepared ability on " .. target end
    if object ~= "" then return "used a prepared ability on " .. object end
    return "used a prepared ability"
  end
  if action == "move_to" then
    if target ~= "" then return "moved to " .. target end
    if object ~= "" then return "moved to " .. object end
    return "moved to a spot nearby"
  end
  if action == "follow_character" then return "started following" .. onTarget end
  if action == "stop_following" then return "stopped following anyone" end
  if action == "join_party" then return "joined the party" end
  if action == "leave_party" then return "left the party" end
  if action == "join_as_attached_follower" then return "became a follower of" .. onTarget end
  if action == "leave_attached_follower" then return "stopped being a follower" .. (target ~= "" and (" of " .. target) or "") end
  return "did this: " .. tostring(action):gsub("_", " ")
end

-- Case-insensitive Lua pattern for a literal word or phrase. Any run of
-- spaces, underscores or hyphens in the phrase matches any such run.
local function looseCasePattern(text)
  local parts = {}
  for character in tostring(text):gmatch(".") do
    if character:match("[%s_%-]") then
      if parts[#parts] ~= "[%s_%-]*" then
        table.insert(parts, "[%s_%-]*")
      end
    elseif character:match("%a") then
      table.insert(parts, "[" .. character:lower() .. character:upper() .. "]")
    elseif character:match("[%^%$%(%)%%%.%[%]%*%+%?]") then
      table.insert(parts, "%" .. character)
    else
      table.insert(parts, character)
    end
  end
  return table.concat(parts)
end

local function matchKey(value)
  return (tostring(value or ""):lower():gsub("[%s_%-'%.,:]", ""):gsub("\226\128\153", ""))
end

local ATTACK_WORDS = {
  {"attacks", "attacked"}, {"strikes", "struck"}, {"stabs", "stabbed"}, {"slashes", "slashed"},
  {"punches", "punched"}, {"kicks", "kicked"}, {"shoots", "shot"}, {"hits", "hit"}
}
local SPELL_PART_IGNORE = {target = true, projectile = true, shout = true, spell = true, zone = true, rush = true, wall = true, throw = true}

-- The app enforces an attack when a Drive Roleplay line has an attack verb,
-- and a cast when it names a spell the character knows. When the window has
-- already done that action in the game, reword the line so it happens once.
local function neutralize(text, action, args)
  text = tostring(text or "")
  if action == "attack" or action == "start_combat" then
    for _, pair in ipairs(ATTACK_WORDS) do
      text = text:gsub("%f[%a]" .. looseCasePattern(pair[1]) .. "%f[%A]", pair[2])
    end
  end
  if action == "use_spell" or action == "cast_spell" or action == "use_skill" then
    local spellId = tostring(args.spell_id or args.ability or "")
    local keys = {}
    local name = spellNameFor(spellId)
    if name ~= "" then
      text = text:gsub(looseCasePattern(name), "the ability")
      if #matchKey(name) >= 4 then
        table.insert(keys, matchKey(name))
      end
    end
    if #matchKey(spellId) >= 4 then
      table.insert(keys, matchKey(spellId))
    end
    for part in spellId:gmatch("[^_]+") do
      local key = matchKey(part)
      if #key >= 5 and not SPELL_PART_IGNORE[key] then
        text = text:gsub(looseCasePattern(part), "the ability")
        table.insert(keys, key)
      end
    end
    local flat = matchKey(text)
    for _, key in ipairs(keys) do
      if flat:find(key, 1, true) then
        -- Something odd still spells the ability out; drop the free text.
        return ""
      end
    end
  end
  return text
end

---------------------------------------------------------------------------
-- Bridge writers
---------------------------------------------------------------------------

local function compactSnapshot(guid)
  if BG3AI.CharacterState == nil or BG3AI.CharacterState.Capture == nil then
    return nil
  end
  local snapshot = safe("Capture " .. tostring(guid), function()
    return BG3AI.CharacterState.Capture(guid, {reason = "manual"})
  end)
  if type(snapshot) ~= "table" then
    return nil
  end
  local nearby = BG3AI.NearbyCharacters
  if nearby ~= nil and nearby.CompactEventSnapshot ~= nil then
    return nearby.CompactEventSnapshot(snapshot), snapshot
  end
  return snapshot, snapshot
end

local function commitEvent(event, center)
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.Attach ~= nil then
    pcall(BG3AI.GameContext.Attach, event, center)
  end
  local reporter = BG3AI.EventReporter
  if reporter == nil or reporter.CommitEvent == nil then
    return false, "event_reporter_not_loaded"
  end
  local ok, scheduled = pcall(reporter.CommitEvent, event)
  if not ok then
    log("CommitEvent failed: " .. tostring(scheduled))
    return false, tostring(scheduled)
  end
  log("sent " .. tostring(event.type) .. " id=" .. tostring(event.event_id))
  return scheduled ~= false, nil
end

local function writeManualSpeech(speaker, name, thoughts, speech, requestId, radius, extra)
  local manual = BG3AI.ManualSpeech
  if manual == nil or manual.WriteBridgeMessage == nil then
    return false
  end
  local handle = safe("GetDisplayName", function()
    return Osi.GetDisplayName(speaker)
  end)
  local message = {
    timestamp = nowText(),
    type = "manual_speech",
    source = {
      name = name,
      kind = "character",
      guid = speaker,
      display_name_handle = tostring(handle or ""),
      selected_by = "roleplay_director"
    },
    target = {name = "", kind = "none"},
    position = positionOf(speaker),
    radius = radius,
    payload = {
      request_id = requestId,
      speaker_mode = speaker,
      speaker_guid = speaker,
      speaker_display_name = name,
      speaker_resolution = {method = "roleplay_director"},
      thoughts = thoughts,
      speech = speech,
      hotkey = "",
      origin = ORIGIN,
      overhead_requested = false,
      overhead_spoken = false
    }
  }
  for key, value in pairs(extra or {}) do
    message.payload[key] = value
  end
  local _, fullSnapshot = compactSnapshot(speaker)
  if type(fullSnapshot) == "table" then
    message.source_snapshot = fullSnapshot
    message.location = fullSnapshot.location or {}
  end
  if BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.AttachLatest ~= nil then
    pcall(BG3AI.NearbyCharacters.AttachLatest, message, speaker)
  end
  if BG3AI.CombatTalk ~= nil and BG3AI.CombatTalk.OnTyped ~= nil then
    pcall(BG3AI.CombatTalk.OnTyped, message, speaker)
  end
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.Attach ~= nil then
    pcall(BG3AI.GameContext.Attach, message, speaker)
  end
  local ok, wrote = pcall(manual.WriteBridgeMessage, message)
  log("manual_speech " .. tostring(requestId) .. " written=" .. tostring(ok and wrote == true))
  return ok and wrote == true
end

local function speakOverhead(speaker, speech)
  if BG3AI.Speech == nil or BG3AI.Speech.Speak == nil then
    return false, "speech_service_not_loaded"
  end
  local ok, spoke, result = pcall(BG3AI.Speech.Speak, speaker, speech, {speaker_guid = speaker})
  if not ok then
    return false, tostring(spoke)
  end
  return spoke == true, result
end

---------------------------------------------------------------------------
-- Requests
---------------------------------------------------------------------------

function Director.SubmitQueue(data)
  local speaker = uuidOf(data.speaker)
  if speaker == nil then
    return {ok = false, error = "Pick who is acting first."}
  end
  local thoughts = trimText(data.thoughts)
  local speech = oneLine(data.speech)
  local action = tostring(data.action or "")
  local arguments = type(data.arguments) == "table" and data.arguments or {}
  local multiplier = clamp(data.distance_multiplier or 1.0, 0.1, 10.0)
  local inCharacter = data.in_character == true
  local whisper = data.whisper == true
  if whisper then
    local manual = BG3AI.ManualSpeech
    if manual == nil or manual.WhisperText == nil then
      return {ok = false, error = "Whispering is not available (manual speech service missing)."}
    end
    speech = manual.WhisperText(speech)
    if speech == "" then
      return {ok = false, error = "Type what to whisper first."}
    end
    -- The app's rewrite would replace the line and lose "*Whisper*".
    inCharacter = false
    multiplier = manual.WhisperMultiplier()
  end
  if thoughts == "" and speech == "" and action == "" then
    return {ok = false, error = "Type thoughts or speech, or pick an action."}
  end

  local name = displayName(speaker)
  local requestId = newRequestId("queue")
  local radius = Director.HearingRadius() * multiplier
  if whisper then
    radius = BG3AI.ManualSpeech.WhisperRange()
  end
  local description = ""
  local notes = {}

  if action ~= "" then
    local actionOk, result = runAction(speaker, action, arguments, requestId .. "-action")
    if not actionOk then
      return {ok = false, error = "Action failed: " .. friendlyError(result) .. ". Nothing was sent."}
    end
    description = describeDone(action, arguments)
    table.insert(notes, name .. " " .. description)
    if type(result) == "table" and type(result.summary) == "string" and result.summary ~= "" then
      table.insert(notes, result.summary)
    end
  end

  if inCharacter and speech ~= "" then
    local function sendRewrite()
      writeManualSpeech(speaker, name, "", "", requestId, radius, {
        rewrite_in_character = true,
        original_input = speech,
        action = action,
        action_description = description,
        speech_distance_multiplier = multiplier
      })
    end
    if thoughts ~= "" then
      writeManualSpeech(speaker, name, thoughts, "", requestId .. "-thoughts", radius, {})
      -- manual_speech.json holds one message; give the app time to read the
      -- thoughts before the rewrite request replaces them.
      Ext.Timer.WaitForRealtime(1500, sendRewrite)
    else
      sendRewrite()
    end
    table.insert(notes, "sent to the app to say in character")
    return {ok = true, message = table.concat(notes, "; ") .. "."}
  end

  if speech == "" and action == "" then
    -- Thoughts only stay private to the speaker, like the Speak box.
    local wrote = writeManualSpeech(speaker, name, thoughts, "", requestId, radius, {})
    if not wrote then
      return {ok = false, error = "Could not write to the app bridge."}
    end
    return {ok = true, message = name .. "'s thoughts sent to the app."}
  end

  if speech ~= "" then
    local spoke, speakResult = speakOverhead(speaker, speech)
    if not spoke then
      table.insert(notes, "overhead line failed (" .. friendlyError(speakResult) .. ")")
    end
  end

  local compact = compactSnapshot(speaker)
  local event = {
    event_id = requestId,
    timestamp = nowText(),
    type = "impersonation",
    reaction_types = {"impersonation"},
    source = {name = name, kind = "character", guid = speaker},
    target = {name = "", kind = "none", guid = ""},
    position = positionOf(speaker),
    location = type(compact) == "table" and compact.location or {},
    radius = radius,
    source_snapshot = compact,
    payload = {
      speaker_id = speaker,
      speaker_guid = speaker,
      speaker_display_name = name,
      virtual_entity = "",
      host_name = "",
      delivery = "public",
      public_attribution = "host",
      host_performs_action = false,
      thoughts = thoughts,
      speech = speech,
      speech_distance_multiplier = multiplier,
      hearing_radius = radius,
      whisper = whisper or nil,
      action = action,
      action_description = description,
      relationship_note = {},
      origin = ORIGIN,
      request_id = requestId
    }
  }
  if speech ~= "" and BG3AI.CombatTalk ~= nil and BG3AI.CombatTalk.OnTyped ~= nil then
    -- In a fight: which enemies this is for, like a Speak box line.
    pcall(BG3AI.CombatTalk.OnTyped, event, speaker)
  end
  local committed, commitError = commitEvent(event, speaker)
  if not committed then
    return {ok = false, error = "Could not send to the app: " .. friendlyError(commitError)}
  end
  table.insert(notes, 1, "Sent " .. name .. "'s " .. (whisper and "whisper" or "request") .. " to the app")
  return {ok = true, message = table.concat(notes, "; ") .. "."}
end

function Director.SubmitForce(data)
  local host = hostGuid()
  local context = trimText(data.context)
  if context == "" then
    context = DEFAULT_FORCE_CONTEXT
  end
  local requestId = newRequestId("force")
  local event = {
    event_id = requestId,
    timestamp = nowText(),
    type = "force_trigger",
    reaction_types = {"force_trigger"},
    source = {name = tavName(host), kind = "character", guid = host or ""},
    target = {name = "", kind = "none", guid = ""},
    position = positionOf(host),
    location = {},
    radius = Director.HearingRadius(),
    payload = {
      context = context,
      origin = ORIGIN,
      request_id = requestId
    }
  }
  local committed, commitError = commitEvent(event, host)
  if not committed then
    return {ok = false, error = "Could not send to the app: " .. friendlyError(commitError)}
  end
  return {ok = true, message = "Asked nearby characters to react."}
end

function Director.SubmitDrive(data)
  local host = hostGuid()
  local direction = trimText(data.direction)
  local lines = type(data.lines) == "table" and data.lines or {}
  local requestId = newRequestId("drive")
  local assignments, notes, parts = {}, {}, {}

  for index, line in ipairs(lines) do
    local actor = uuidOf(line.guid)
    local instruction = trimText(line.instruction)
    local action = tostring(line.action or "")
    local arguments = type(line.arguments) == "table" and line.arguments or {}
    if actor ~= nil and (instruction ~= "" or action ~= "") then
      local shownName = displayName(actor)
      local appName = cleanName(rawDisplayName(actor))
      if action ~= "" then
        local actionOk, result = runAction(actor, action, arguments, requestId .. "-" .. tostring(index))
        if actionOk then
          local done = describeDone(action, arguments)
          local rest = neutralize(instruction, action, arguments)
          instruction = (rest ~= "" and (rest .. " ") or "")
            .. "(In the game you have already " .. done .. " as part of this beat. Do not do it again; act out the rest in your own words.)"
          table.insert(notes, shownName .. " " .. done)
        else
          table.insert(notes, shownName .. ": action failed (" .. friendlyError(result) .. ")")
        end
      end
      if instruction ~= "" then
        table.insert(assignments, {character = appName, instruction = instruction})
        table.insert(parts, appName .. " " .. instruction)
      end
    end
  end

  if #assignments == 0 and direction == "" then
    return {ok = false, error = "Type a direction, or give at least one character a line or an action."}
  end
  local directive = direction ~= "" and direction or table.concat(parts, "; ")
  local event = {
    event_id = requestId,
    timestamp = nowText(),
    type = "drive_roleplay",
    reaction_types = {"drive_roleplay"},
    source = {name = "Authored story beat", kind = "app", guid = ""},
    target = {name = "", kind = "none", guid = ""},
    position = positionOf(host),
    location = {},
    radius = Director.HearingRadius(),
    payload = {
      directive = directive,
      assignments = assignments,
      context = "Private authored assignments are pending; nothing has happened yet.",
      origin = ORIGIN,
      request_id = requestId
    }
  }
  local committed, commitError = commitEvent(event, host)
  if not committed then
    return {ok = false, error = "Could not send to the app: " .. friendlyError(commitError)}
  end
  local summary = "Scene sent to the app"
  if #assignments > 0 then
    summary = summary .. " (" .. tostring(#assignments) .. " character" .. (#assignments == 1 and "" or "s") .. ")"
  end
  if #notes > 0 then
    summary = summary .. ". " .. table.concat(notes, "; ")
  end
  return {ok = true, message = summary .. "."}
end

function Director.OpenApp()
  local bridge = BG3AI.Bridge
  if bridge == nil or bridge.OutPath == nil or bridge.SaveJson == nil then
    return {ok = false, error = "The bridge is not loaded."}
  end
  local path = bridge.OutPath("open_ai_app.json")
  local ok, saved = pcall(bridge.SaveJson, path, {
    type = "open_ai_app",
    request_id = newRequestId("open"),
    timestamp = nowText()
  })
  if not ok or saved == false then
    return {ok = false, error = "Could not write the request for the app."}
  end
  return {ok = true, message = "Asked the BG3 AI App to come to the front."}
end

function Director.Classify(guid)
  local id = uuidOf(guid)
  if id == nil then
    return {ok = false, error = "Nothing was picked."}
  end
  if osiTrue(function() return Osi.IsCharacter(id) end) then
    return {ok = true, kind = "character", guid = id, name = displayName(id)}
  end
  if osiTrue(function() return Osi.IsItem(id) end) then
    local name = displayName(id)
    if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.NoteWorldObject ~= nil then
      pcall(BG3AI.CharacterState.NoteWorldObject, id, "roleplay_director_pick")
    end
    return {ok = true, kind = "item", guid = id, name = name ~= "" and name or "Object"}
  end
  return {ok = false, error = "That is not a character or an object."}
end

function Director.HandleRequest(data, user)
  data = type(data) == "table" and data or {}
  local op = tostring(data.op or "")
  local ok, reply = pcall(function()
    if op == "state" then
      local nearby, radius, host = Director.BuildNearby(data.speaker)
      return {ok = true, op = op, nearby = nearby, radius = radius, host = host}
    elseif op == "details" then
      return {ok = true, op = op, details = Director.SpeakerDetails(data.guid)}
    elseif op == "pick" then
      local result = Director.Classify(data.guid)
      if result.ok and result.kind == "character" and data.pin ~= false then
        Director.Picked = Director.Picked or {}
        Director.Picked[result.guid] = true
      end
      result.op = op
      return result
    elseif op == "unpin" then
      local id = uuidOf(data.guid)
      if id ~= nil and Director.Picked ~= nil then
        Director.Picked[id] = nil
      end
      return {ok = true, op = op}
    elseif op == "queue" then
      return Director.SubmitQueue(data)
    elseif op == "force" then
      return Director.SubmitForce(data)
    elseif op == "drive" then
      return Director.SubmitDrive(data)
    elseif op == "open_app" then
      return Director.OpenApp()
    end
    return {ok = false, error = "Unknown request: " .. op}
  end)
  if not ok then
    log("request " .. op .. " failed: " .. tostring(reply))
    return {ok = false, op = op, error = "Something went wrong: " .. tostring(reply)}
  end
  reply = type(reply) == "table" and reply or {ok = false, error = "No reply."}
  reply.op = reply.op or op
  reply.request_tag = data.request_tag
  return reply
end

if BG3AI.Channels ~= nil and BG3AI.Channels.RoleplayDirector ~= nil then
  BG3AI.Channels.RoleplayDirector:SetRequestHandler(function(data, user)
    return Director.HandleRequest(data, user)
  end)
  log("roleplay director ready")
else
  log("RoleplayDirector channel missing; the in-game window cannot reach the server")
end

return Director
