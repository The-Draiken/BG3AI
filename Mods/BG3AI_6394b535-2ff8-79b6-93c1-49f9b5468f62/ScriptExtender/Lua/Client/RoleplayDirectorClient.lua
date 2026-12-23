-- Roleplay Director, client side: the in-game window.
--
-- Queue request, Force nearby reactions and Drive roleplay without leaving the
-- game. Everything the window sends goes to Server/RoleplayDirectorService.lua
-- over the RoleplayDirector net channel; the server runs any chosen action
-- and hands the request to the BG3 AI App through the normal bridge files.
--
-- The same panel is drawn in its own window (keybind, MCM button, Mazzle's
-- window hotbar, or the console command `bg3ai_director`) and in an MCM tab.
-- Both copies share one state, so typing in one shows up in the other.

BG3AI = BG3AI or {}
BG3AI.DirectorClient = BG3AI.DirectorClient or {}

local D = BG3AI.DirectorClient

local MOD_UUID = (BG3AI.Config or {}).ModuleUUID or "6394b535-2ff8-79b6-93c1-49f9b5468f62"
local WINDOW_TITLE = "BG3AI - Roleplay Director###BG3AI_RoleplayDirector"
local LAYOUT_FILE = "BG3AI_RoleplayDirector.json"
local POLL_OPEN_MS = 2500
local POLL_IDLE_MS = 6000
local DETAILS_MAX_AGE_MS = 20000
local DEFAULT_KEY = {ScanCode = "F9", Modifier = "NONE"}

local COLORS = {
  muted = {0.65, 0.65, 0.65, 1.0},
  good = {0.55, 0.88, 0.55, 1.0},
  bad = {1.0, 0.45, 0.45, 1.0},
  heading = {0.9, 0.78, 0.5, 1.0}
}

---------------------------------------------------------------------------
-- Actions offered in the dropdowns. Field types:
--   character  someone nearby (stored as <key>_guid plus <key> name)
--   item       something the acting character carries
--   equipped   something the acting character wears or wields
--   their_item something the chosen target carries (Buy item)
--   spell      a spell or skill the acting character knows
--   object     a nearby object, or one picked in the world
--   position   a spot picked on the ground
--   int, bool, choice, text
---------------------------------------------------------------------------

local ACTIONS = {
  {id = "", group = "", label = "None"},

  {id = "join_party", group = "Party", label = "Join party",
    help = "Join the active player's party now.",
    fields = {{key = "target", type = "character", label = "Leader (optional)", optional = true}}},
  {id = "leave_party", group = "Party", label = "Leave party",
    help = "Leave the party and go to camp when the game allows it.", fields = {}},
  {id = "follow_character", group = "Party", label = "Follow someone",
    help = "Start following a character while staying an NPC.",
    fields = {{key = "target", type = "character", label = "Leader"}}},
  {id = "stop_following", group = "Party", label = "Stop following",
    help = "Stop following anyone.", fields = {}},
  {id = "join_as_attached_follower", group = "Party", label = "Join as follower",
    help = "Become a controllable follower of one party member, like a summon, not a full party member.",
    fields = {{key = "target", type = "character", label = "Owner"}}},
  {id = "leave_attached_follower", group = "Party", label = "Leave as follower",
    help = "Stop being someone's controllable follower.",
    fields = {{key = "target", type = "character", label = "Current owner (optional)", optional = true}}},

  {id = "start_combat", group = "Fighting", label = "Start a fight",
    help = "Enter combat with a character right away.",
    fields = {{key = "target", type = "character", label = "Fight with"}}},
  {id = "attack", group = "Fighting", label = "Attack",
    help = "Make a basic attack against a character.",
    fields = {{key = "target", type = "character", label = "Target"},
      {key = "always_hit", type = "bool", label = "Always hit", default = false}}},
  {id = "flee_combat", group = "Fighting", label = "Flee",
    help = "Leave the current fight and run from the enemies without ending the fight for everyone.", fields = {}},
  {id = "join_combat_side", group = "Fighting", label = "Join a side",
    help = "Fight on the same side as one character.",
    fields = {{key = "target", type = "character", label = "Side of"}}},
  {id = "switch_combat_side", group = "Fighting", label = "Switch sides",
    help = "Change sides mid-fight to support one character.",
    fields = {{key = "target", type = "character", label = "New side of"}}},
  {id = "end_combat", group = "Fighting", label = "End combat",
    help = "End this character's current fight.", fields = {}},
  {id = "leave_combat", group = "Fighting", label = "Leave combat",
    help = "Step out of the current fight.", fields = {}},

  {id = "transfer_item", group = "Items", label = "Give item",
    help = "Give some of one carried item to someone.",
    fields = {{key = "item", type = "item", label = "Item"},
      {key = "target", type = "character", label = "To"},
      {key = "amount", type = "int", label = "Quantity", default = 1, min = 1, max = 999}}},
  {id = "drop_item", group = "Items", label = "Drop item",
    help = "Put a carried item on the ground.",
    fields = {{key = "item", type = "item", label = "Item"}}},
  {id = "use_inventory_item", group = "Items", label = "Use item",
    help = "Use a carried item once (drink a potion, read a scroll...).",
    fields = {{key = "item", type = "item", label = "Item"}}},
  {id = "equip_item", group = "Items", label = "Equip item",
    help = "Put on or wield a carried item.",
    fields = {{key = "item", type = "item", label = "Item"},
      {key = "show_notification", type = "bool", label = "Show the game's notification", default = true}}},
  {id = "unequip_item", group = "Items", label = "Unequip item",
    help = "Take off something worn or wielded.",
    fields = {{key = "item", type = "equipped", label = "Equipped item"}}},
  {id = "trade_item", group = "Items", label = "Sell item",
    help = "Offer to sell a carried item for gold. A player buyer gets a Yes/No box first.",
    fields = {{key = "item", type = "item", label = "Item"},
      {key = "target", type = "character", label = "Buyer"},
      {key = "amount", type = "int", label = "Quantity", default = 1, min = 1, max = 999},
      {key = "price_gold", type = "int", label = "Total price (gold)", default = 0, min = 0, max = 1000000}}},
  {id = "buy_item", group = "Items", label = "Buy item",
    help = "Offer to buy something another character carries. A player seller gets a Yes/No box first.",
    fields = {{key = "target", type = "character", label = "Seller"},
      {key = "item", type = "their_item", label = "Their item"},
      {key = "amount", type = "int", label = "Quantity", default = 1, min = 1, max = 999},
      {key = "price_gold", type = "int", label = "Total price (gold)", default = 0, min = 0, max = 1000000}}},
  {id = "give_gold", group = "Items", label = "Give gold",
    help = "Offer gold from this character's own purse. A player recipient gets a Yes/No box first.",
    fields = {{key = "target", type = "character", label = "To"},
      {key = "amount_gold", type = "int", label = "Gold", default = 10, min = 1, max = 1000000}}},
  {id = "search_inventory", group = "Items", label = "Search someone's inventory",
    help = "Look through what someone carries for certain items. The result goes to the app.",
    fields = {{key = "target", type = "character", label = "Whose inventory"},
      {key = "query", type = "text", label = "Search words (e.g. potion, sword)"}}},
  {id = "inspect_inventory_item", group = "Items", label = "Inspect item",
    help = "Read the details of one carried item. The result goes to the app.",
    fields = {{key = "item", type = "item", label = "Item"}}},

  {id = "pick_up_object", group = "World", label = "Pick up",
    help = "Pick up an object nearby.",
    fields = {{key = "object", type = "object", label = "Object"}}},
  {id = "use_world_object", group = "World", label = "Use object (door, lever...)",
    help = "Use or interact with an object nearby.",
    fields = {{key = "object", type = "object", label = "Object"}}},
  {id = "move_to", group = "World", label = "Move / walk to",
    help = "Go to a character, an object or a spot. Pick one of them.",
    oneOf = {"target", "object", "position"},
    fields = {{key = "target", type = "character", label = "To a character", optional = true},
      {key = "object", type = "object", label = "Or to an object", optional = true},
      {key = "position", type = "position", label = "Or to a spot", optional = true},
      {key = "movement_speed", type = "choice", label = "Speed", options = {"Run", "Walk"}, default = "Run"}}},

  {id = "use_spell", group = "Magic", label = "Cast spell / use skill",
    help = "Use a spell or skill this character knows. Leave every target empty for self or no-target spells.",
    fields = {{key = "spell", type = "spell", label = "Spell or skill"},
      {key = "target", type = "character", label = "On a character", optional = true},
      {key = "object", type = "object", label = "Or on an object", optional = true},
      {key = "position", type = "position", label = "Or at a spot", optional = true},
      {key = "without_move", type = "bool", label = "Cast without moving closer", default = false}}}
}

local ACTION_INDEX = {}
local ACTION_LABELS_QUEUE = {}
local ACTION_LABELS_DRIVE = {}
for index, action in ipairs(ACTIONS) do
  ACTION_INDEX[action.id] = index
  if action.id == "" then
    ACTION_LABELS_QUEUE[index] = "None (only talk or think)"
    ACTION_LABELS_DRIVE[index] = "None (let the AI decide)"
  else
    ACTION_LABELS_QUEUE[index] = action.group .. ": " .. action.label
    ACTION_LABELS_DRIVE[index] = action.group .. ": " .. action.label
  end
end

---------------------------------------------------------------------------
-- State shared by every copy of the panel
---------------------------------------------------------------------------

D.Instances = D.Instances or {}
D.State = D.State or {
  nearby = {},
  byGuid = {},
  radius = 12.0,
  host = "",
  speaker = nil,
  speakerName = "",
  details = {},
  detailsLoading = {},
  pickedObjects = {},
  queue = {thoughts = "", speech = "", whisper = "", action = "", args = {}, mult = 1.0, inCharacter = false},
  force = {context = ""},
  drive = {direction = "", lines = {}},
  status = "Ready.",
  statusError = false,
  busy = false,
  windowOpen = false,
  running = true,
  binding = {ScanCode = DEFAULT_KEY.ScanCode, Modifier = DEFAULT_KEY.Modifier},
  override = false,
  showOnLoad = false,
  defaultHearing = 1.0
}
local S = D.State

local function log(message)
  _P("[BG3AI][Director UI] " .. tostring(message))
end

local function now()
  return Ext.Timer.MonotonicTime()
end

local function trim(value)
  local text = tostring(value or "")
  text = text:gsub("^%s+", "")
  text = text:gsub("%s+$", "")
  return text
end

local function setProp(widget, key, value)
  if widget ~= nil then
    pcall(function() widget[key] = value end)
  end
end

local function getProp(widget, key)
  if widget == nil then
    return nil
  end
  local ok, value = pcall(function() return widget[key] end)
  if ok then
    return value
  end
  return nil
end

local function setColor(widget, which, rgba)
  if widget ~= nil then
    pcall(function() widget:SetColor(which, rgba) end)
  end
end

local function tooltip(widget, text)
  if widget ~= nil then
    pcall(function() widget:Tooltip():AddText(text) end)
  end
end

local function sameLine(widget)
  setProp(widget, "SameLine", true)
  return widget
end

local function scalar(value)
  if type(value) == "number" then
    return value
  end
  if type(value) == "table" or type(value) == "userdata" then
    local ok, first = pcall(function() return value[1] end)
    if ok and tonumber(first) ~= nil then
      return tonumber(first)
    end
  end
  return tonumber(value)
end

local function clearChildren(widget)
  if widget == nil then
    return
  end
  pcall(function()
    local list = {}
    for _, child in pairs(widget.Children or {}) do
      table.insert(list, child)
    end
    for _, child in ipairs(list) do
      pcall(function() child:Destroy() end)
    end
  end)
end

local function addText(parent, text, color)
  local ok, widget = pcall(function() return parent:AddText(text) end)
  if ok then
    if color ~= nil then
      setColor(widget, "Text", color)
    end
    return widget
  end
  return nil
end

local function addHeading(parent, text)
  local ok, widget = pcall(function() return parent:AddSeparatorText(text) end)
  if ok and widget ~= nil then
    return widget
  end
  pcall(function() parent:AddSeparator() end)
  return addText(parent, text, COLORS.heading)
end

local function addInput(parent, id, value, multiline, width, height)
  local ok, widget = pcall(function() return parent:AddInputText(id, value or "") end)
  if not ok then
    return nil
  end
  if multiline then
    setProp(widget, "Multiline", true)
  end
  setProp(widget, "SizeHint", {width or -1, height or 0})
  return widget
end

local function addCombo(parent, id, options, selectedIndex, width)
  local ok, widget = pcall(function() return parent:AddCombo(id) end)
  if not ok then
    return nil
  end
  setProp(widget, "Options", options)
  setProp(widget, "SelectedIndex", math.max(0, (selectedIndex or 1) - 1))
  if width ~= nil then
    setProp(widget, "ItemWidth", width)
  end
  return widget
end

local function addButton(parent, label, onClick)
  local ok, widget = pcall(function() return parent:AddButton(label) end)
  if not ok then
    return nil
  end
  widget.OnClick = function()
    local called, err = pcall(onClick)
    if not called then
      log("button " .. tostring(label) .. " failed: " .. tostring(err))
    end
  end
  return widget
end

local function comboIndex(widget)
  return (tonumber(getProp(widget, "SelectedIndex")) or 0) + 1
end

-- Last options written to each combo, so an open dropdown is not reset by
-- the periodic refresh when nothing changed.
local comboOptionCache = setmetatable({}, {__mode = "k"})

local function setComboOptions(widget, options, selectedIndex)
  if widget == nil then
    return
  end
  local joined = table.concat(options, "\31")
  local index = math.max(0, (selectedIndex or 1) - 1)
  local cached = comboOptionCache[widget]
  if cached ~= nil and cached.options == joined and cached.index == index then
    return
  end
  setProp(widget, "Options", options)
  setProp(widget, "SelectedIndex", index)
  pcall(function() comboOptionCache[widget] = {options = joined, index = index} end)
end

local function shallowCopy(value)
  local copy = {}
  for key, item in pairs(value or {}) do
    if type(item) == "table" then
      copy[key] = shallowCopy(item)
    else
      copy[key] = item
    end
  end
  return copy
end

local function actionDef(id)
  return ACTIONS[ACTION_INDEX[id or ""] or 1]
end

local function defaultArgs(def)
  local args = {}
  for _, field in ipairs(def.fields or {}) do
    if field.type == "bool" then
      args[field.key] = field.default == true and 1 or 0
    elseif field.type == "int" then
      args[field.key] = field.default or 0
    elseif field.type == "choice" then
      args[field.key] = field.default or (field.options or {})[1]
    end
  end
  return args
end

---------------------------------------------------------------------------
-- Talking to the server
---------------------------------------------------------------------------

local function request(payload, callback)
  callback = callback or function() end
  local channel = BG3AI.Channels ~= nil and BG3AI.Channels.RoleplayDirector or nil
  if channel == nil then
    callback({ok = false, error = "The Roleplay Director channel is missing."})
    return
  end
  local ok, err = pcall(function()
    channel:RequestToServer(payload, function(reply)
      local called, problem = pcall(callback, type(reply) == "table" and reply or {ok = false, error = "No reply from the game."})
      if not called then
        log("reply handler for " .. tostring(payload.op) .. " failed: " .. tostring(problem))
      end
    end)
  end)
  if not ok then
    log("request " .. tostring(payload.op) .. " failed: " .. tostring(err))
    callback({ok = false, error = "Could not reach the game: " .. tostring(err)})
  end
end

---------------------------------------------------------------------------
-- Labels
---------------------------------------------------------------------------

local function meters(value)
  value = tonumber(value) or -1
  if value < 0 then
    return "?m"
  end
  return string.format("%.1fm", value)
end

local function entryLabel(entry)
  local parts = {entry.name}
  if entry.is_host then
    table.insert(parts, " (you)")
  elseif entry.in_party then
    table.insert(parts, " [party]")
  end
  table.insert(parts, " " .. meters(entry.distance))
  if entry.dead then
    table.insert(parts, " - dead")
  elseif entry.far then
    table.insert(parts, " - too far to react")
  end
  return table.concat(parts)
end

local function nameOf(guid)
  local entry = S.byGuid[guid or ""]
  if entry ~= nil then
    return entry.name
  end
  if guid ~= nil and guid == S.speaker then
    return S.speakerName
  end
  return ""
end

local function speakerOptions()
  local options, ids, found = {}, {}, false
  for _, entry in ipairs(S.nearby) do
    if not entry.dead or entry.guid == S.speaker then
      table.insert(options, entryLabel(entry))
      table.insert(ids, entry.guid)
      if entry.guid == S.speaker then
        found = true
      end
    end
  end
  if S.speaker ~= nil and not found then
    table.insert(options, 1, (S.speakerName ~= "" and S.speakerName or "Chosen character") .. " (not nearby)")
    table.insert(ids, 1, S.speaker)
  end
  if #options == 0 then
    options = {"(no one found yet - press Refresh)"}
    ids = {""}
  end
  return options, ids
end

local function indexOf(list, value)
  for index, item in ipairs(list) do
    if item == value then
      return index
    end
  end
  return nil
end

local function nearbySummary()
  local close, far = {}, {}
  for _, entry in ipairs(S.nearby) do
    if not entry.is_host and not entry.dead then
      local text = entry.name .. " " .. meters(entry.distance)
      if entry.far then
        table.insert(far, text)
      else
        table.insert(close, text)
      end
    end
  end
  local lines = {}
  local function wrap(prefix, list)
    if #list == 0 then
      return
    end
    local row, first = {}, true
    for index, text in ipairs(list) do
      table.insert(row, text)
      if #row == 4 or index == #list then
        table.insert(lines, (first and prefix or "    ") .. table.concat(row, ",  "))
        first = false
        row = {}
      end
    end
  end
  wrap("Nearby (within " .. string.format("%.0f", S.radius) .. "m): ", close)
  if #close == 0 then
    table.insert(lines, "Nearby: no one within " .. string.format("%.0f", S.radius) .. "m.")
  end
  wrap("Too far to react: ", far)
  return table.concat(lines, "\n")
end

local function whisperRange()
  return tonumber((BG3AI.Config or {}).WhisperRangeMeters) or 3.0
end

local function isWhispering()
  return trim(S.queue.whisper) ~= ""
end

local function likelyToHear()
  local radius = S.radius * (S.queue.mult or 1.0)
  if isWhispering() then
    radius = whisperRange()
  end
  local names = {}
  for _, entry in ipairs(S.nearby) do
    local distance = tonumber(entry.speaker_distance) or -1
    if entry.guid ~= S.speaker and not entry.dead and distance >= 0 and distance <= radius then
      table.insert(names, entry.name .. " " .. meters(distance))
    end
  end
  local prefix = "Likely to hear (" .. string.format("%.1f", radius) .. "m): "
  if #names == 0 then
    return prefix .. "no one"
  end
  return prefix .. table.concat(names, ", ")
end

local function driveCandidates()
  local list = {}
  for _, entry in ipairs(S.nearby) do
    if not entry.dead and (not entry.far or entry.picked) then
      table.insert(list, entry)
    end
  end
  return list
end

local function candidateKey()
  local ids = {}
  for _, entry in ipairs(driveCandidates()) do
    table.insert(ids, entry.guid)
  end
  table.sort(ids)
  return table.concat(ids, ",")
end

---------------------------------------------------------------------------
-- Status and live refresh of every panel copy
---------------------------------------------------------------------------

function D.SetStatus(text, isError)
  S.status = tostring(text or "")
  S.statusError = isError == true
  for _, inst in pairs(D.Instances) do
    setProp(inst.w.status, "Label", S.status)
    setColor(inst.w.status, "Text", S.statusError and COLORS.bad or COLORS.good)
  end
end

function D.UpdateLive()
  local options, ids = speakerOptions()
  local selected = indexOf(ids, S.speaker) or 1
  local summary = nearbySummary()
  local likely = likelyToHear()
  for _, inst in pairs(D.Instances) do
    inst.speakerIds = ids
    setComboOptions(inst.w.speakerCombo, options, selected)
    setProp(inst.w.nearbyText, "Label", summary)
    setProp(inst.w.likely, "Label", likely)
    for guid, row in pairs(inst.lineRows or {}) do
      local entry = S.byGuid[guid]
      if entry ~= nil then
        setProp(row.check, "Label", entryLabel(entry) .. "###rd_line_" .. inst.key .. "_" .. guid)
      end
    end
    for _, button in ipairs(inst.sendButtons or {}) do
      setProp(button, "Disabled", S.busy)
    end
  end
end

-- Push typed values from one panel copy into the others.
function D.SyncAll(exceptKey)
  for key, inst in pairs(D.Instances) do
    if key ~= exceptKey then
      local w = inst.w
      setProp(w.thoughts, "Text", S.queue.thoughts)
      setProp(w.speech, "Text", S.queue.speech)
      setProp(w.whisper, "Text", S.queue.whisper or "")
      setProp(w.actionCombo, "SelectedIndex", (ACTION_INDEX[S.queue.action] or 1) - 1)
      setProp(w.actionHelp, "Label", actionDef(S.queue.action).help or "")
      setProp(w.hearing, "Value", {S.queue.mult, 0, 0, 0})
      setProp(w.inCharacter, "Checked", S.queue.inCharacter)
      setProp(w.forceContext, "Text", S.force.context)
      setProp(w.direction, "Text", S.drive.direction)
      for guid, row in pairs(inst.lineRows or {}) do
        local line = S.drive.lines[guid]
        if line ~= nil then
          setProp(row.check, "Checked", line.enabled)
          setProp(row.body, "Visible", line.enabled)
          setProp(row.input, "Text", line.instruction)
        end
      end
    end
  end
end

---------------------------------------------------------------------------
-- Server data
---------------------------------------------------------------------------

function D.RefreshState(force)
  if S.stateInFlight and not force then
    return
  end
  S.stateInFlight = true
  request({op = "state", speaker = S.speaker}, function(reply)
    S.stateInFlight = false
    if not reply.ok then
      return
    end
    local before = candidateKey()
    S.nearby = type(reply.nearby) == "table" and reply.nearby or {}
    S.byGuid = {}
    for _, entry in ipairs(S.nearby) do
      S.byGuid[entry.guid] = entry
    end
    S.radius = tonumber(reply.radius) or S.radius
    S.host = tostring(reply.host or "")
    if (S.speaker == nil or S.speaker == "") and S.host ~= "" then
      D.SetSpeaker(S.host, nameOf(S.host), true)
      return
    end
    if S.speaker ~= nil and S.byGuid[S.speaker] ~= nil then
      S.speakerName = S.byGuid[S.speaker].name
    end
    D.UpdateLive()
    if candidateKey() ~= before then
      D.RebuildLines()
    end
  end)
end

function D.RequestDetails(guid, force)
  if guid == nil or guid == "" then
    return
  end
  local cached = S.details[guid]
  if not force and cached ~= nil and now() - (cached._at or 0) < DETAILS_MAX_AGE_MS then
    return
  end
  if S.detailsLoading[guid] then
    return
  end
  S.detailsLoading[guid] = true
  request({op = "details", guid = guid}, function(reply)
    S.detailsLoading[guid] = nil
    if reply.ok and type(reply.details) == "table" then
      reply.details._at = now()
      S.details[guid] = reply.details
      D.RebuildDynamic()
    end
  end)
end

function D.SetSpeaker(guid, name, quiet)
  if guid == nil or guid == "" then
    return
  end
  local changed = guid ~= S.speaker
  S.speaker = guid
  S.speakerName = name ~= nil and name ~= "" and name or nameOf(guid)
  if changed then
    local def = actionDef(S.queue.action)
    S.queue.args = defaultArgs(def)
  end
  D.RequestDetails(guid)
  D.UpdateLive()
  D.RebuildDynamic()
  if changed then
    D.RefreshState(true)
  end
  if not quiet then
    D.SetStatus("Acting character: " .. tostring(S.speakerName) .. ".", false)
  end
end

---------------------------------------------------------------------------
-- Picking in the world (click a character, an object or a spot)
---------------------------------------------------------------------------

local function pickedGuid(helper)
  if helper == nil then
    return nil
  end
  local ok, guid = pcall(function()
    local inner = helper.Inner.Inner[1]
    local entity = inner.GameObject or inner.Character or inner.Item
    return Ext.Entity.HandleToUuid(entity)
  end)
  if ok and guid ~= nil and guid ~= "" then
    return tostring(guid)
  end
  ok, guid = pcall(function() return helper.UIEntity.Uuid.EntityUuid end)
  if ok and guid ~= nil and guid ~= "" then
    return tostring(guid)
  end
  return nil
end

local function pickedPosition(helper)
  if helper == nil then
    return nil
  end
  local ok, position = pcall(function() return helper.Inner.Position end)
  if not ok or position == nil then
    return nil
  end
  local x = tonumber(getProp(position, 1) or getProp(position, "x"))
  local y = tonumber(getProp(position, 2) or getProp(position, "y"))
  local z = tonumber(getProp(position, 3) or getProp(position, "z"))
  if x == nil or y == nil or z == nil then
    return nil
  end
  return {x = x, y = y, z = z}
end

function D.EndPick(message, isError)
  local pick = S.pick
  if pick == nil then
    return
  end
  S.pick = nil
  if pick.mouse ~= nil then
    pcall(function() Ext.Events.MouseButtonInput:Unsubscribe(pick.mouse) end)
  end
  if pick.key ~= nil then
    pcall(function() Ext.Events.KeyInput:Unsubscribe(pick.key) end)
  end
  if pick.hidWindow and D.Window ~= nil then
    setProp(D.Window, "Visible", true)
  end
  if message ~= nil then
    D.SetStatus(message, isError)
  end
end

local function finishPick(pick)
  local helper = nil
  pcall(function() helper = Ext.UI.GetPickingHelper(1) end)
  if pick.mode == "position" then
    local position = pickedPosition(helper)
    D.EndPick()
    if position == nil then
      pick.callback({ok = false, error = "No ground there. Try again."})
    else
      pick.callback({ok = true, kind = "position", position = position})
    end
    return
  end
  local guid = pickedGuid(helper)
  D.EndPick()
  if guid == nil then
    pick.callback({ok = false, error = "Nothing to pick there. Try again."})
    return
  end
  request({op = "pick", guid = guid, pin = pick.mode == "character"}, function(reply)
    if reply.ok and pick.mode == "character" and reply.kind ~= "character" then
      reply = {ok = false, error = "That is not a character."}
    elseif reply.ok and pick.mode == "object" and reply.kind ~= "item" then
      reply = {ok = false, error = "That is not an object."}
    end
    pick.callback(reply)
  end)
end

function D.BeginPick(mode, callback)
  D.EndPick()
  local pick = {mode = mode, callback = callback}
  S.pick = pick
  if S.windowOpen and D.Window ~= nil then
    pick.hidWindow = true
    setProp(D.Window, "Visible", false)
  end
  local what = mode == "position" and "a spot on the ground" or (mode == "object" and "an object" or "a character")
  D.SetStatus("Click " .. what .. " in the world. Right-click or Esc cancels.", false)
  local okMouse, mouse = pcall(function()
    return Ext.Events.MouseButtonInput:Subscribe(function(event)
      if S.pick ~= pick then
        return
      end
      pcall(function() event:PreventAction() end)
      if event.Button == 1 then
        if event.Pressed then
          pick.armed = true
        elseif pick.armed then
          finishPick(pick)
        end
      elseif event.Button == 3 and not event.Pressed then
        D.EndPick("Pick cancelled.", false)
      end
    end)
  end)
  pick.mouse = okMouse and mouse or nil
  local okKey, key = pcall(function()
    return Ext.Events.KeyInput:Subscribe(function(event)
      if S.pick ~= pick then
        return
      end
      if (event.Pressed == true or tostring(event.Event or "") == "KeyDown") and string.upper(tostring(event.Key)) == "ESCAPE" then
        pcall(function() event:PreventAction() end)
        D.EndPick("Pick cancelled.", false)
      end
    end)
  end)
  pick.key = okKey and key or nil
  if pick.mouse == nil then
    D.EndPick("World picking is not available in this Script Extender version.", true)
  end
end

---------------------------------------------------------------------------
-- Action fields (shared by Queue request and each Drive roleplay line)
---------------------------------------------------------------------------

local function detailsFor(guid)
  local details = S.details[guid or ""]
  if details == nil then
    D.RequestDetails(guid)
  end
  return details
end

local function characterField(parent, field, args, idBase, onChanged)
  local guidKey = field.key .. "_guid"
  local options = {field.optional and "(none)" or "(choose someone)"}
  local ids = {""}
  for _, entry in ipairs(S.nearby) do
    if not entry.dead then
      table.insert(options, entryLabel(entry))
      table.insert(ids, entry.guid)
    end
  end
  if args[guidKey] ~= nil and indexOf(ids, args[guidKey]) == nil then
    table.insert(options, (args[field.key] or "Picked character") .. " (picked)")
    table.insert(ids, args[guidKey])
  end
  addText(parent, field.label)
  local combo = addCombo(parent, "##" .. idBase, options, indexOf(ids, args[guidKey]) or 1, 280)
  if combo ~= nil then
    combo.OnChange = function(widget)
      local guid = ids[comboIndex(widget)] or ""
      if guid == "" then
        args[guidKey] = nil
        args[field.key] = nil
      else
        args[guidKey] = guid
        args[field.key] = nameOf(guid)
      end
      onChanged(field)
    end
  end
  sameLine(addButton(parent, "Pick in world##" .. idBase .. "_pick", function()
    D.BeginPick("character", function(result)
      if not result.ok then
        D.SetStatus(result.error or "Pick failed.", true)
        return
      end
      args[guidKey] = result.guid
      args[field.key] = result.name
      D.SetStatus("Picked " .. tostring(result.name) .. ".", false)
      D.RefreshState(true)
      onChanged(field)
    end)
  end))
end

local function itemField(parent, field, args, actorGuid, idBase, onChanged)
  local sourceGuid = actorGuid
  if field.type == "their_item" then
    sourceGuid = args.target_guid
  end
  addText(parent, field.label)
  if sourceGuid == nil or sourceGuid == "" then
    addText(parent, field.type == "their_item" and "(choose the seller first)" or "(choose who acts first)", COLORS.muted)
    return
  end
  local details = detailsFor(sourceGuid)
  if details == nil then
    addText(parent, "(loading what " .. (nameOf(sourceGuid) ~= "" and nameOf(sourceGuid) or "they") .. " carries...)", COLORS.muted)
    return
  end
  local list = field.type == "equipped" and details.equipped or details.inventory
  local options, ids, names = {"(choose an item)"}, {""}, {""}
  for _, item in ipairs(list or {}) do
    local label = item.name
    if (tonumber(item.amount) or 1) > 1 then
      label = label .. " x" .. tostring(item.amount)
    end
    if field.type == "equipped" and item.slot ~= nil and item.slot ~= "" then
      label = label .. " (" .. item.slot .. ")"
    elseif item.equipped then
      label = label .. " (equipped)"
    end
    table.insert(options, label)
    table.insert(ids, item.guid)
    table.insert(names, item.name)
  end
  if #ids == 1 then
    addText(parent, "(nothing found)", COLORS.muted)
    return
  end
  local combo = addCombo(parent, "##" .. idBase, options, indexOf(ids, args.item_guid) or 1, 320)
  if combo ~= nil then
    combo.OnChange = function(widget)
      local index = comboIndex(widget)
      if ids[index] == "" then
        args.item_guid = nil
        args.item_name = nil
      else
        args.item_guid = ids[index]
        args.item_name = names[index]
      end
      onChanged(field)
    end
  end
end

local function spellField(parent, field, args, actorGuid, idBase, onChanged)
  addText(parent, field.label)
  if actorGuid == nil or actorGuid == "" then
    addText(parent, "(choose who acts first)", COLORS.muted)
    return
  end
  local details = detailsFor(actorGuid)
  if details == nil then
    addText(parent, "(loading spells...)", COLORS.muted)
    return
  end
  local options, ids = {"(choose a spell or skill)"}, {""}
  for _, spell in ipairs(details.spells or {}) do
    table.insert(options, spell.name .. (spell.available == false and " (no uses left)" or ""))
    table.insert(ids, spell.id)
  end
  if #ids == 1 then
    addText(parent, "(no spells found)", COLORS.muted)
    return
  end
  local combo = addCombo(parent, "##" .. idBase, options, indexOf(ids, args.spell_id) or 1, 320)
  if combo ~= nil then
    combo.OnChange = function(widget)
      local id = ids[comboIndex(widget)] or ""
      args.spell_id = id ~= "" and id or nil
      onChanged(field)
    end
  end
end

local function objectField(parent, field, args, actorGuid, idBase, onChanged)
  addText(parent, field.label)
  local options, ids, names = {field.optional and "(none)" or "(choose an object)"}, {""}, {""}
  local seen = {}
  local details = actorGuid ~= nil and actorGuid ~= "" and detailsFor(actorGuid) or nil
  for _, object in ipairs((details ~= nil and details.objects) or {}) do
    if not seen[object.guid] then
      seen[object.guid] = true
      table.insert(options, object.name .. " " .. meters(object.distance))
      table.insert(ids, object.guid)
      table.insert(names, object.name)
    end
  end
  for _, object in ipairs(S.pickedObjects) do
    if not seen[object.guid] then
      seen[object.guid] = true
      table.insert(options, object.name .. " (picked)")
      table.insert(ids, object.guid)
      table.insert(names, object.name)
    end
  end
  local combo = addCombo(parent, "##" .. idBase, options, indexOf(ids, args.object_guid) or 1, 280)
  if combo ~= nil then
    combo.OnChange = function(widget)
      local index = comboIndex(widget)
      if ids[index] == "" then
        args.object_guid = nil
        args.object_name = nil
      else
        args.object_guid = ids[index]
        args.object_name = names[index]
      end
      onChanged(field)
    end
  end
  sameLine(addButton(parent, "Pick in world##" .. idBase .. "_pick", function()
    D.BeginPick("object", function(result)
      if not result.ok then
        D.SetStatus(result.error or "Pick failed.", true)
        return
      end
      local known = false
      for _, object in ipairs(S.pickedObjects) do
        if object.guid == result.guid then
          known = true
        end
      end
      if not known then
        table.insert(S.pickedObjects, {guid = result.guid, name = result.name})
      end
      args.object_guid = result.guid
      args.object_name = result.name
      D.SetStatus("Picked " .. tostring(result.name) .. ".", false)
      onChanged(field)
    end)
  end))
end

local function positionField(parent, field, args, idBase, onChanged)
  addText(parent, field.label)
  local position = args.position
  local text = "(no spot picked)"
  if type(position) == "table" then
    text = string.format("Spot picked (%.1f, %.1f, %.1f)", tonumber(position.x) or 0, tonumber(position.y) or 0, tonumber(position.z) or 0)
  end
  addText(parent, text, COLORS.muted)
  sameLine(addButton(parent, "Pick spot##" .. idBase .. "_pick", function()
    D.BeginPick("position", function(result)
      if not result.ok then
        D.SetStatus(result.error or "Pick failed.", true)
        return
      end
      args.position = result.position
      D.SetStatus("Spot picked.", false)
      onChanged(field)
    end)
  end))
  if type(position) == "table" then
    sameLine(addButton(parent, "Clear##" .. idBase .. "_clear", function()
      args.position = nil
      onChanged(field)
    end))
  end
end

local function simpleField(parent, field, args, idBase)
  if field.type == "bool" then
    local ok, box = pcall(function() return parent:AddCheckbox(field.label .. "##" .. idBase, (args[field.key] or 0) == 1) end)
    if ok and box ~= nil then
      box.OnChange = function(widget)
        args[field.key] = getProp(widget, "Checked") == true and 1 or 0
      end
    end
  elseif field.type == "int" then
    addText(parent, field.label)
    local input = addInput(parent, "##" .. idBase, tostring(args[field.key] or field.default or 0), false, 140)
    if input ~= nil then
      input.OnChange = function(widget)
        local value = math.floor(tonumber(trim(getProp(widget, "Text"))) or (field.default or 0))
        if field.min ~= nil and value < field.min then value = field.min end
        if field.max ~= nil and value > field.max then value = field.max end
        args[field.key] = value
      end
    end
  elseif field.type == "choice" then
    addText(parent, field.label)
    local options = field.options or {}
    local combo = addCombo(parent, "##" .. idBase, options, indexOf(options, args[field.key]) or 1, 140)
    if combo ~= nil then
      combo.OnChange = function(widget)
        args[field.key] = options[comboIndex(widget)]
      end
    end
  elseif field.type == "text" then
    addText(parent, field.label)
    local input = addInput(parent, "##" .. idBase, tostring(args[field.key] or ""), false, 320)
    if input ~= nil then
      input.OnChange = function(widget)
        args[field.key] = tostring(getProp(widget, "Text") or "")
      end
    end
  end
end

local function buildFields(parent, def, args, actorGuid, idBase)
  local function changed(field)
    if field ~= nil and field.key == "target" and def.id == "buy_item" then
      args.item_guid = nil
      args.item_name = nil
    end
    D.SyncAll(nil)
    D.RebuildDynamic()
  end
  for _, field in ipairs(def.fields or {}) do
    local id = idBase .. "_" .. field.key
    if field.type == "character" then
      characterField(parent, field, args, id, changed)
    elseif field.type == "item" or field.type == "equipped" or field.type == "their_item" then
      itemField(parent, field, args, actorGuid, id, changed)
    elseif field.type == "spell" then
      spellField(parent, field, args, actorGuid, id, changed)
    elseif field.type == "object" then
      objectField(parent, field, args, actorGuid, id, changed)
    elseif field.type == "position" then
      positionField(parent, field, args, id, changed)
    else
      simpleField(parent, field, args, id)
    end
  end
end

-- Label of the first required field still empty, or nil.
local function missingField(def, args)
  for _, field in ipairs(def.fields or {}) do
    if not field.optional then
      local filled = true
      if field.type == "character" then
        filled = args[field.key .. "_guid"] ~= nil
      elseif field.type == "item" or field.type == "equipped" or field.type == "their_item" then
        filled = args.item_guid ~= nil
      elseif field.type == "spell" then
        filled = args.spell_id ~= nil
      elseif field.type == "object" then
        filled = args.object_guid ~= nil
      elseif field.type == "position" then
        filled = type(args.position) == "table"
      elseif field.type == "text" then
        filled = trim(args[field.key]) ~= ""
      end
      if not filled then
        return field.label
      end
    end
  end
  if def.oneOf ~= nil then
    local any = false
    for _, key in ipairs(def.oneOf) do
      if key == "position" then
        any = any or type(args.position) == "table"
      elseif args[key .. "_guid"] ~= nil then
        any = true
      end
    end
    if not any then
      return "a character, an object or a spot"
    end
  end
  return nil
end

-- What the server needs: guids, ids and numbers only.
local function serverArgs(def, args)
  local output = {}
  for key, value in pairs(args or {}) do
    output[key] = value
  end
  if def.id == "use_spell" and output.spell_id ~= nil then
    output.spell = output.spell_id
  end
  return output
end

---------------------------------------------------------------------------
-- Dynamic parts of the panel
---------------------------------------------------------------------------

function D.RebuildArgs()
  local def = actionDef(S.queue.action)
  for _, inst in pairs(D.Instances) do
    local group = inst.w.argsGroup
    if group ~= nil then
      clearChildren(group)
      if def.id ~= "" then
        buildFields(group, def, S.queue.args, S.speaker, "rd_q_" .. inst.key)
      end
    end
  end
end

local function ensureLine(guid)
  local line = S.drive.lines[guid]
  if line == nil then
    line = {enabled = false, instruction = "", action = "", args = {}}
    S.drive.lines[guid] = line
  end
  return line
end

function D.RebuildLines()
  local candidates = driveCandidates()
  for _, inst in pairs(D.Instances) do
    local group = inst.w.linesGroup
    if group ~= nil then
      clearChildren(group)
      inst.lineRows = {}
      if #candidates == 0 then
        addText(group, "No one is close enough. Walk closer, or use Pick in world at the top.", COLORS.muted)
      end
      for _, entry in ipairs(candidates) do
        local guid = entry.guid
        local line = ensureLine(guid)
        local row = {}
        local idBase = "rd_line_" .. inst.key .. "_" .. guid
        local ok, check = pcall(function() return group:AddCheckbox(entryLabel(entry) .. "###" .. idBase, line.enabled) end)
        row.check = ok and check or nil
        local okBody, body = pcall(function() return group:AddGroup(idBase .. "_body") end)
        row.body = okBody and body or group
        setProp(row.body, "Visible", line.enabled)
        if row.check ~= nil then
          row.check.OnChange = function(widget)
            line.enabled = getProp(widget, "Checked") == true
            setProp(row.body, "Visible", line.enabled)
            D.SyncAll(inst.key)
          end
        end
        addText(row.body, "    What " .. entry.name .. " does or says", COLORS.muted)
        row.input = addInput(row.body, "##" .. idBase .. "_text", line.instruction, false, -1)
        if row.input ~= nil then
          row.input.OnChange = function(widget)
            line.instruction = tostring(getProp(widget, "Text") or "")
            D.SyncAll(inst.key)
          end
        end
        addText(row.body, "    Action (optional, happens for sure)", COLORS.muted)
        row.actionCombo = addCombo(row.body, "##" .. idBase .. "_action", ACTION_LABELS_DRIVE, ACTION_INDEX[line.action] or 1, 300)
        if row.actionCombo ~= nil then
          row.actionCombo.OnChange = function(widget)
            local def = ACTIONS[comboIndex(widget)] or ACTIONS[1]
            line.action = def.id
            line.args = defaultArgs(def)
            if def.id ~= "" then
              D.RequestDetails(guid)
            end
            D.RebuildDynamic()
          end
        end
        local def = actionDef(line.action)
        if def.id ~= "" then
          addText(row.body, "    " .. (def.help or ""), COLORS.muted)
          buildFields(row.body, def, line.args, guid, idBase)
        end
        pcall(function() row.body:AddSeparator() end)
        inst.lineRows[guid] = row
      end
    end
  end
end

function D.RebuildDynamic()
  D.RebuildArgs()
  D.RebuildLines()
  D.UpdateLive()
end

---------------------------------------------------------------------------
-- Sending
---------------------------------------------------------------------------

local function send(payload, onSuccess)
  if S.busy then
    D.SetStatus("Still sending the last request...", true)
    return
  end
  S.busy = true
  D.UpdateLive()
  D.SetStatus("Sending...", false)
  S.last = shallowCopy(payload)
  request(payload, function(reply)
    S.busy = false
    if reply.ok then
      D.SetStatus(reply.message or "Sent.", false)
      if onSuccess ~= nil then
        onSuccess(reply)
      end
    else
      D.SetStatus(reply.error or "Something went wrong.", true)
    end
    D.UpdateLive()
    D.RefreshState(true)
  end)
end

function D.SendQueue()
  if S.speaker == nil or S.speaker == "" then
    D.SetStatus("Choose who is acting first.", true)
    return
  end
  local def = actionDef(S.queue.action)
  if def.id ~= "" then
    local missing = missingField(def, S.queue.args)
    if missing ~= nil then
      D.SetStatus(def.label .. " needs: " .. missing .. ".", true)
      return
    end
  end
  local whispering = isWhispering()
  if whispering and trim(S.queue.speech) ~= "" then
    D.SetStatus("Use either Speech or Whisper, not both. One send is one line.", true)
    return
  end
  if trim(S.queue.thoughts) == "" and trim(S.queue.speech) == "" and not whispering and def.id == "" then
    D.SetStatus("Type thoughts, speech or a whisper, or pick an action.", true)
    return
  end
  send({
    op = "queue",
    speaker = S.speaker,
    thoughts = S.queue.thoughts,
    speech = whispering and S.queue.whisper or S.queue.speech,
    whisper = whispering,
    action = def.id,
    arguments = serverArgs(def, S.queue.args),
    distance_multiplier = S.queue.mult,
    in_character = S.queue.inCharacter and not whispering
  }, function()
    S.queue.thoughts = ""
    S.queue.speech = ""
    S.queue.whisper = ""
    S.queue.action = ""
    S.queue.args = {}
    D.SyncAll(nil)
    D.RebuildArgs()
  end)
end

function D.SendForce()
  send({op = "force", context = S.force.context}, function()
    S.force.context = ""
    D.SyncAll(nil)
  end)
end

function D.FillLines()
  local candidates = driveCandidates()
  local direction = tostring(S.drive.direction or "")
  local filled = {}
  for segment in (direction .. ";"):gmatch("([^;\n]*)[;\n]") do
    segment = trim(segment)
    if segment ~= "" then
      local lower = segment:lower()
      local bestPosition, best = nil, nil
      for _, entry in ipairs(candidates) do
        local name = entry.name:lower()
        local position = lower:find(name, 1, true)
        if position == nil then
          local firstWord = name:match("^(%S+)")
          if firstWord ~= nil and #firstWord >= 3 then
            position = lower:find(firstWord, 1, true)
          end
        end
        if position ~= nil and (bestPosition == nil or position < bestPosition) then
          bestPosition, best = position, entry
        end
      end
      if best ~= nil then
        local line = ensureLine(best.guid)
        line.enabled = true
        line.instruction = trim(segment:sub(bestPosition))
        table.insert(filled, best.name)
      end
    end
  end
  D.SyncAll(nil)
  D.RebuildLines()
  if #filled == 0 then
    D.SetStatus("No nearby character's name found in the direction. Tick characters and type their lines instead.", true)
  else
    D.SetStatus("Lines filled for: " .. table.concat(filled, ", ") .. ". Check them, then press Drive roleplay.", false)
  end
  return #filled
end

function D.SendDrive()
  local lines = {}
  local function collect()
    lines = {}
    for _, entry in ipairs(driveCandidates()) do
      local line = S.drive.lines[entry.guid]
      if line ~= nil and line.enabled and (trim(line.instruction) ~= "" or line.action ~= "") then
        local def = actionDef(line.action)
        if def.id ~= "" then
          local missing = missingField(def, line.args)
          if missing ~= nil then
            return entry.name .. "'s " .. def.label .. " needs: " .. missing .. "."
          end
        end
        table.insert(lines, {
          guid = entry.guid,
          instruction = line.instruction,
          action = def.id,
          arguments = serverArgs(def, line.args)
        })
      end
    end
    return nil
  end
  local problem = collect()
  if problem ~= nil then
    D.SetStatus(problem, true)
    return
  end
  if #lines == 0 and trim(S.drive.direction) ~= "" then
    if D.FillLines() > 0 then
      problem = collect()
      if problem ~= nil then
        D.SetStatus(problem, true)
        return
      end
    end
  end
  if #lines == 0 and trim(S.drive.direction) == "" then
    D.SetStatus("Type a direction, or tick characters and give them lines.", true)
    return
  end
  send({op = "drive", direction = S.drive.direction, lines = lines}, function()
    S.drive.direction = ""
    for _, line in pairs(S.drive.lines) do
      line.enabled = false
      line.instruction = ""
      line.action = ""
      line.args = {}
    end
    D.SyncAll(nil)
    D.RebuildLines()
  end)
end

function D.ResendLast()
  if S.last == nil then
    D.SetStatus("Nothing has been sent yet.", true)
    return
  end
  send(shallowCopy(S.last))
end

function D.OpenApp()
  request({op = "open_app"}, function(reply)
    if reply.ok then
      D.SetStatus(reply.message or "Asked the app to come to the front.", false)
    else
      D.SetStatus(reply.error or "Could not reach the app.", true)
    end
  end)
end

---------------------------------------------------------------------------
-- Building one copy of the panel
---------------------------------------------------------------------------

function D.BuildPanel(parent, key)
  local inst = {key = key, parent = parent, w = {}, lineRows = {}, sendButtons = {}}
  D.Instances[key] = inst
  local w = inst.w

  addText(parent, "Acting character")
  local options, ids = speakerOptions()
  inst.speakerIds = ids
  w.speakerCombo = addCombo(parent, "##rd_speaker_" .. key, options, indexOf(ids, S.speaker) or 1, 300)
  if w.speakerCombo ~= nil then
    w.speakerCombo.OnChange = function(widget)
      local guid = (inst.speakerIds or {})[comboIndex(widget)]
      if guid ~= nil and guid ~= "" then
        D.SetSpeaker(guid, nameOf(guid))
      end
    end
  end
  tooltip(w.speakerCombo, "Who speaks, thinks or acts in Queue request. Anyone nearby, party or not.")
  w.pickSpeaker = sameLine(addButton(parent, "Pick in world##rd_pick_speaker_" .. key, function()
    D.BeginPick("character", function(result)
      if result.ok then
        D.SetSpeaker(result.guid, result.name)
      else
        D.SetStatus(result.error or "Pick failed.", true)
      end
    end)
  end))
  tooltip(w.pickSpeaker, "Click any character in the world, even one far away or outside the party.")
  w.refresh = sameLine(addButton(parent, "Refresh##rd_refresh_" .. key, function()
    D.RefreshState(true)
    D.RequestDetails(S.speaker, true)
    D.SetStatus("Refreshed.", false)
  end))
  w.nearbyText = addText(parent, nearbySummary(), COLORS.muted)

  local okBar, bar = pcall(function() return parent:AddTabBar("##rd_tabs_" .. key) end)
  local function tab(label)
    if okBar and bar ~= nil then
      local okTab, item = pcall(function() return bar:AddTabItem(label) end)
      if okTab and item ~= nil then
        return item
      end
    end
    addHeading(parent, label)
    return parent
  end

  -- Queue request
  local queue = tab("Queue request")
  addText(queue, "Thoughts (private, only the app hears them)")
  w.thoughts = addInput(queue, "##rd_thoughts_" .. key, S.queue.thoughts, true, -1, 52)
  if w.thoughts ~= nil then
    w.thoughts.OnChange = function(widget)
      S.queue.thoughts = tostring(getProp(widget, "Text") or "")
      D.SyncAll(key)
    end
  end
  addText(queue, "Speech (said out loud)")
  w.speech = addInput(queue, "##rd_speech_" .. key, S.queue.speech, true, -1, 52)
  if w.speech ~= nil then
    w.speech.OnChange = function(widget)
      S.queue.speech = tostring(getProp(widget, "Text") or "")
      D.SyncAll(key)
    end
  end
  addText(queue, "Whisper (only characters within 3 m hear it; starts with *Whisper*)")
  w.whisper = addInput(queue, "##rd_whisper_" .. key, S.queue.whisper or "", true, -1, 40)
  if w.whisper ~= nil then
    w.whisper.OnChange = function(widget)
      S.queue.whisper = tostring(getProp(widget, "Text") or "")
      D.SyncAll(key)
      D.UpdateLive()
    end
  end
  addText(queue, "Action")
  w.actionCombo = addCombo(queue, "##rd_action_" .. key, ACTION_LABELS_QUEUE, ACTION_INDEX[S.queue.action] or 1, 320)
  if w.actionCombo ~= nil then
    w.actionCombo.OnChange = function(widget)
      local def = ACTIONS[comboIndex(widget)] or ACTIONS[1]
      S.queue.action = def.id
      S.queue.args = defaultArgs(def)
      D.SyncAll(nil)
      D.RebuildArgs()
      D.UpdateLive()
    end
  end
  w.actionHelp = addText(queue, actionDef(S.queue.action).help or "", COLORS.muted)
  local okArgs, argsGroup = pcall(function() return queue:AddGroup("rd_args_" .. key) end)
  w.argsGroup = okArgs and argsGroup or nil
  addText(queue, "Hearing distance")
  local okSlider, slider = pcall(function() return queue:AddSlider("##rd_hearing_" .. key, S.queue.mult, 0.25, 3.0) end)
  w.hearing = okSlider and slider or nil
  if w.hearing ~= nil then
    w.hearing.OnChange = function(widget)
      S.queue.mult = scalar(getProp(widget, "Value")) or 1.0
      D.SyncAll(key)
      D.UpdateLive()
    end
    tooltip(w.hearing, "1.0 is a normal voice. Lower is a quiet aside, higher is a shout. A whisper is always 3 m.")
  end
  w.likely = addText(queue, likelyToHear(), COLORS.muted)
  local okCheck, check = pcall(function() return queue:AddCheckbox("In character (AI)##rd_ic_" .. key, S.queue.inCharacter) end)
  w.inCharacter = okCheck and check or nil
  if w.inCharacter ~= nil then
    w.inCharacter.OnChange = function(widget)
      S.queue.inCharacter = getProp(widget, "Checked") == true
      D.SyncAll(key)
    end
    tooltip(w.inCharacter, "The app rewrites your Speech in the character's own voice before they say it. Whispers are sent as typed.")
  end
  local sendQueue = addButton(queue, "Send##rd_send_queue_" .. key, D.SendQueue)
  table.insert(inst.sendButtons, sendQueue)

  -- Force nearby reactions
  local force = tab("Force nearby")
  addText(force, "What is happening (optional)")
  w.forceContext = addInput(force, "##rd_force_" .. key, S.force.context, true, -1, 70)
  if w.forceContext ~= nil then
    w.forceContext.OnChange = function(widget)
      S.force.context = tostring(getProp(widget, "Text") or "")
      D.SyncAll(key)
    end
  end
  addText(force, "Leave it empty for a quiet moment. Nearby characters react only if it makes sense for them.", COLORS.muted)
  table.insert(inst.sendButtons, addButton(force, "Force nearby reactions##rd_send_force_" .. key, D.SendForce))

  -- Drive roleplay
  local drive = tab("Drive roleplay")
  addText(drive, "Direction (separate characters with ; )")
  w.direction = addInput(drive, "##rd_direction_" .. key, S.drive.direction, true, -1, 60)
  if w.direction ~= nil then
    w.direction.OnChange = function(widget)
      S.drive.direction = tostring(getProp(widget, "Text") or "")
      D.SyncAll(key)
    end
  end
  addText(drive, "e.g. Shadowheart breaks down crying; Astarion insults Gale", COLORS.muted)
  addButton(drive, "Split into lines##rd_fill_" .. key, D.FillLines)
  addText(drive, "Tick who takes part. An action you pick happens for sure; the AI only adds words.", COLORS.muted)
  local okLines, linesGroup = pcall(function() return drive:AddGroup("rd_lines_" .. key) end)
  w.linesGroup = okLines and linesGroup or nil
  table.insert(inst.sendButtons, addButton(drive, "Drive roleplay##rd_send_drive_" .. key, D.SendDrive))

  -- Footer
  pcall(function() parent:AddSeparator() end)
  w.status = addText(parent, S.status, S.statusError and COLORS.bad or COLORS.good)
  w.resend = addButton(parent, "Resend last##rd_resend_" .. key, D.ResendLast)
  tooltip(w.resend, "Send the last request again. A chosen action happens again too.")
  w.openApp = sameLine(addButton(parent, "Open AI App##rd_open_app_" .. key, D.OpenApp))
  if key == "window" then
    w.close = sameLine(addButton(parent, "Close##rd_close_" .. key, function() D.Close() end))
  end

  D.RebuildDynamic()
  return inst
end

---------------------------------------------------------------------------
-- The floating window
---------------------------------------------------------------------------

local function loadLayout()
  local ok, raw = pcall(function() return Ext.IO.LoadFile(LAYOUT_FILE) end)
  if not ok or raw == nil or raw == "" then
    return nil
  end
  local parsed, data = pcall(function() return Ext.Json.Parse(raw) end)
  if parsed and type(data) == "table" then
    return data
  end
  return nil
end

local function saveLayout()
  if D.Window == nil then
    return
  end
  local position = getProp(D.Window, "LastPosition")
  local size = getProp(D.Window, "LastSize")
  local data = {}
  if position ~= nil and scalar(position) ~= nil then
    data.position = {scalar(position), tonumber(getProp(position, 2)) or 0}
  end
  if size ~= nil and scalar(size) ~= nil then
    data.size = {scalar(size), tonumber(getProp(size, 2)) or 0}
  end
  if data.position == nil and data.size == nil then
    return
  end
  pcall(function() Ext.IO.SaveFile(LAYOUT_FILE, Ext.Json.Stringify(data)) end)
end

local function registerHotbar()
  if D.Window == nil or D.Hotbar ~= nil then
    return
  end
  local ok, hotbar = pcall(function() return Mods.Mazzle_Lib.WindowHotbar end)
  if not ok or hotbar == nil or hotbar.RegisterWindow == nil then
    return
  end
  local registered, registration = pcall(hotbar.RegisterWindow, {
    modUUID = MOD_UUID,
    id = "roleplay_director",
    name = "BG3AI Roleplay Director",
    window = D.Window,
    keepIconWhenClosed = true,
    onOpen = function() D.Open(true) end,
    onExpand = function() D.RefreshState(true) end
  })
  if registered and registration ~= nil then
    D.Hotbar = registration
    log("added to Mazzle's window hotbar")
  end
end

function D.CreateWindow()
  if D.Window ~= nil then
    return D.Window
  end
  local imgui = Ext.IMGUI
  if imgui == nil or imgui.NewWindow == nil then
    log("Ext.IMGUI.NewWindow is not available")
    return nil
  end
  local ok, window = pcall(imgui.NewWindow, WINDOW_TITLE)
  if not ok or window == nil then
    log("could not create the window: " .. tostring(window))
    return nil
  end
  D.Window = window
  setProp(window, "Closeable", true)
  setProp(window, "Open", false)
  setProp(window, "Visible", false)
  local layout = loadLayout() or {}
  local size = type(layout.size) == "table" and layout.size or {600, 700}
  if not pcall(function() window:SetSize(size, "FirstUseEver") end) then
    pcall(function() window:SetSize(size) end)
  end
  if type(layout.position) == "table" then
    pcall(function() window:SetPos(layout.position) end)
  end
  window.OnClose = function()
    S.windowOpen = false
    saveLayout()
  end
  local built, err = pcall(D.BuildPanel, window, "window")
  if not built then
    log("building the panel failed: " .. tostring(err))
  end
  registerHotbar()
  return window
end

function D.Open(fromHotbar)
  local window = D.CreateWindow()
  if window == nil then
    return
  end
  setProp(window, "Open", true)
  setProp(window, "Visible", true)
  S.windowOpen = true
  if not fromHotbar and D.Hotbar ~= nil then
    pcall(function()
      if D.Hotbar:IsMinimized() then
        D.Hotbar:Expand()
      end
    end)
  end
  if S.speaker == nil and S.defaultHearing ~= nil then
    S.queue.mult = S.defaultHearing
    D.SyncAll(nil)
  end
  D.RefreshState(true)
  D.RequestDetails(S.speaker)
end

function D.Close()
  saveLayout()
  if D.Window ~= nil then
    setProp(D.Window, "Open", false)
  end
  S.windowOpen = false
end

function D.Toggle()
  if S.windowOpen and D.Window ~= nil and getProp(D.Window, "Open") ~= false then
    D.Close()
  else
    D.Open()
  end
end

---------------------------------------------------------------------------
-- MCM: settings, keybind, Open button and the panel tab
---------------------------------------------------------------------------

local function mcmGet(id)
  if MCM == nil or MCM.Get == nil then
    return nil
  end
  local ok, value = pcall(function() return MCM.Get(id) end)
  if ok then
    return value
  end
  return nil
end

local function loadSettings()
  local binding = mcmGet("roleplay_director_keybinding")
  if type(binding) == "table" and binding.ScanCode ~= nil then
    S.binding = {ScanCode = tostring(binding.ScanCode), Modifier = tostring(binding.Modifier or "NONE")}
  end
  S.override = mcmGet("roleplay_director_override") == true
  S.showOnLoad = mcmGet("roleplay_director_show_on_load") == true
  local hearing = tonumber(mcmGet("roleplay_director_hearing"))
  if hearing ~= nil then
    S.defaultHearing = hearing
    if S.speaker == nil then
      S.queue.mult = hearing
    end
  end
end

local function bindingPressed(event)
  local mcm = BG3AI.MCMClient
  if mcm ~= nil and mcm.IsKeyboardBindingPressed ~= nil then
    local ok, pressed = pcall(mcm.IsKeyboardBindingPressed, event, S.binding)
    return ok and pressed == true
  end
  return string.lower(tostring(event.Key)) == string.lower(tostring(S.binding.ScanCode or ""))
end

local function registerMcmHooks()
  if MCM == nil then
    return
  end
  if not D.ButtonRegistered and MCM.EventButton ~= nil and MCM.EventButton.RegisterCallback ~= nil then
    local ok = pcall(function()
      MCM.EventButton.RegisterCallback("roleplay_director_open", function() D.Open() end)
    end)
    D.ButtonRegistered = ok
  end
  if not D.McmTabRegistered and MCM.InsertModMenuTab ~= nil then
    local function drawTab(tab)
      local built, err = pcall(D.BuildPanel, tab, "mcm")
      if not built then
        log("building the MCM panel failed: " .. tostring(err))
      end
      D.RefreshState(true)
    end
    local ok = pcall(function()
      MCM.InsertModMenuTab({tabId = "Roleplay Director Panel", tabName = "Roleplay Director Panel", tabCallback = drawTab, modUUID = MOD_UUID})
    end)
    if not ok then
      ok = pcall(function() MCM.InsertModMenuTab("Roleplay Director Panel", drawTab, MOD_UUID) end)
    end
    D.McmTabRegistered = ok
    if not ok then
      log("could not add the MCM panel tab")
    end
  end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local function subscribe(eventName, handler)
  local event = Ext.Events[eventName]
  if event == nil or event.Subscribe == nil then
    return false
  end
  local ok = pcall(function() event:Subscribe(handler) end)
  return ok
end

local function keyDown(event)
  if event.Repeat == true then
    return false
  end
  if event.Pressed == true then
    return true
  end
  return tostring(event.Event or "") == "KeyDown"
end

subscribe("KeyInput", function(event)
  if S.pick ~= nil then
    return
  end
  if not keyDown(event) then
    return
  end
  if bindingPressed(event) then
    D.Toggle()
    if S.override then
      pcall(function() event:PreventAction() end)
    end
  end
end)

subscribe("Tick", function()
  if not S.running then
    return
  end
  local hasMcmPanel = D.Instances.mcm ~= nil
  if not S.windowOpen and not hasMcmPanel then
    return
  end
  local time = now()
  if time < (S.nextPoll or 0) then
    return
  end
  S.nextPoll = time + (S.windowOpen and POLL_OPEN_MS or POLL_IDLE_MS)
  D.RefreshState()
end)

subscribe("GameStateChanged", function(event)
  local state = tostring(event.ToState or "")
  S.running = state == "Running"
  if state == "Running" and not S.openedOnce then
    S.openedOnce = true
    loadSettings()
    registerMcmHooks()
    if S.showOnLoad then
      Ext.Timer.WaitForRealtime(1500, function() D.Open() end)
    end
  end
  if state ~= "Running" and S.pick ~= nil then
    D.EndPick()
  end
end)

subscribe("SessionLoaded", function()
  loadSettings()
  registerMcmHooks()
end)

if Ext.ModEvents ~= nil and Ext.ModEvents.BG3MCM ~= nil then
  pcall(function()
    Ext.ModEvents.BG3MCM["MCM_Setting_Saved"]:Subscribe(function(payload)
      if payload ~= nil and payload.modUUID == MOD_UUID and tostring(payload.settingId or ""):find("^roleplay_director_") then
        loadSettings()
      end
    end)
  end)
end

pcall(function()
  Ext.RegisterConsoleCommand("bg3ai_director", function()
    D.Toggle()
  end)
end)

loadSettings()
registerMcmHooks()
log("roleplay director window loaded (key " .. tostring(S.binding.ScanCode) .. ")")

return D
