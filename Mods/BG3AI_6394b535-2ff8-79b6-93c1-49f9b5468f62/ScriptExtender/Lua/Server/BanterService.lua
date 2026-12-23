-- BanterService.lua
--
-- The game's own banter: lines characters say by themselves, over their
-- heads, with no conversation open. The game calls them automated dialogs.
-- Someone who has just talked with you through BG3AI goes straight back to
-- them: in the Dank Crypt, Amallia laid down her weapon and then kept
-- repeating "At least there's no skeletons this time." for half an hour.
--
-- MCM: Banter.
--   * Base-game banter: Normal, Less often (someone who has said a line waits
--     before repeating it) or Off.
--   * Characters who have talked through the AI drop their banter for good.
--     Spoken lines count, thoughts don't. Kept in the save
--     (PersistentVars.BG3AIBanter).
--   * Whether companions' party banter is covered too.
--
-- How a line is stopped: the game raises AutomatedDialogStarted as the line
-- starts, and Osi.DialogRequestStopForDialog ends it there. That way of doing
-- it is known from Volitio's Reduce NPC Banter Repetitiveness; the code here
-- is BG3AI's own, and both mods can run at once.
--
-- Always left alone:
--   * BG3AI's own lines;
--   * lines that do more than talk: BanterKeepList.lua for the game's own,
--     and other mods' lines are checked for story flags as they start;
--   * crime warnings, and anything said during a BG3SX scene;
--   * remarks by one of the player's own characters, and the narrator;
--   * battle shouts, which are voice barks and not automated dialogs.
-- With banter Off or Less often, a line that answers a click still plays,
-- unless that character has talked through the AI.
--
-- Console: !bg3ai_banter_status, !bg3ai_banter_forget <name|all>.

BG3AI = BG3AI or {}
BG3AI.Banter = BG3AI.Banter or {}
PersistentVars = PersistentVars or {}

local Banter = BG3AI.Banter

local MODE_SETTING = "base_game_banter"
local DELAY_SETTING = "base_game_banter_repeat_minutes"
local TALKERS_SETTING = "ai_talkers_drop_base_game_banter"
local COMPANIONS_SETTING = "base_game_banter_covers_companions"
local UUID_PATTERN = "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$"

-- A line that starts this soon after a click on its speaker is the answer.
local CLICK_WINDOW_MS = 4000
-- A script that starts the same line again the moment it ends would be
-- stopped over and over. After this many stops this fast, one is let through.
local RESTART_LIMIT = 6
local RESTART_WINDOW_MS = 4000
-- How soon to look whether a stopped line is really gone.
local CHECK_MS = 250
-- How long the capture waits for a line that is about to be judged.
local PEEK_MS = 2000
local FORGET_INSTANCE_MS = 120000
local TEAM_CACHE_MS = 3000
local RECENT_LIMIT = 25

-- Story folders of the game itself. Lines from any other folder belong to a
-- mod, and BanterKeepList.lua knows nothing about them.
local GAME_FOLDERS = {
  gustav = true, gustavdev = true, gustavx = true, shared = true,
  shareddev = true, honour = true, honourx = true
}

-- instance id -> {verdict, why, dialog, at, ended}
Banter.Instances = Banter.Instances or {}
local waiting = {}     -- instance id -> {dialog, at}: speakers not known yet
local peeks = {}       -- instance id -> {block, at}
local lastPlayed = {}  -- dialog uuid -> ms
local lastSpoke = {}   -- speaker uuid -> ms of their last banter
local lastClick = {}   -- character uuid -> ms
local restarts = {}    -- dialog and speaker -> {count, since}
local storyLines = {}  -- dialog uuid -> true/false, for other mods' lines
local recent = {}      -- the last decisions, for !bg3ai_banter_status
local team, avatars, teamAt = {}, {}, nil

local function getConfig()
  return BG3AI.Config or {}
end

local function say(message)
  _P("[BG3AI][Banter] " .. tostring(message))
end

local function debugLog(message)
  if BG3AI.DebugLog ~= nil then
    BG3AI.DebugLog("Banter", message)
  end
end

local function nowMs()
  return tonumber(Ext.Timer.MonotonicTime()) or 0
end

-- The bare, lower-case UUID of a character or a dialog ("Name_<uuid>").
local function uuidOf(value)
  local id = tostring(value or ""):match(UUID_PATTERN)
  if id == nil or id == "00000000-0000-0000-0000-000000000000" then
    return nil
  end
  return string.lower(id)
end

local function query(label, callback)
  local ok, value = pcall(callback)
  if not ok then
    debugLog(label .. " failed: " .. tostring(value))
    return nil
  end
  return value
end

local function queryBool(label, callback)
  local value = query(label, callback)
  return value == true or tonumber(value) == 1
end

local function displayName(guid)
  local name = ""
  pcall(function()
    local handle = Osi.GetDisplayName(guid)
    if handle ~= nil and handle ~= "" then
      name = tostring(Osi.ResolveTranslatedString(handle) or "")
    end
  end)
  if name ~= "" and BG3AI.Names ~= nil and BG3AI.Names.Clean ~= nil then
    name = tostring(BG3AI.Names.Clean(name) or name)
  end
  if name == "" then
    name = tostring(guid or "someone")
  end
  return name
end

---------------------------------------------------------------------------
-- Settings
---------------------------------------------------------------------------

-- Reads one of this mod's MCM settings. Returns value, found.
local function mcmSetting(settingId)
  local value, found = nil, false
  pcall(function()
    if MCM ~= nil and MCM.Get ~= nil then
      local current = MCM.Get(settingId)
      if current ~= nil then
        value, found = current, true
      end
    end
  end)
  if not found then
    pcall(function()
      if Mods ~= nil and Mods.BG3MCM ~= nil and Mods.BG3MCM.MCMAPI ~= nil then
        local current = Mods.BG3MCM.MCMAPI:GetSettingValue(settingId, getConfig().ModuleUUID)
        if current ~= nil then
          value, found = current, true
        end
      end
    end)
  end
  return value, found
end

-- "normal", "less" or "off".
function Banter.Mode()
  local value, found = mcmSetting(MODE_SETTING)
  if not found then
    value = getConfig().BanterMode
  end
  local text = string.lower(tostring(value or ""))
  if text == "off" then
    return "off"
  end
  if string.find(text, "less", 1, true) ~= nil then
    return "less"
  end
  return "normal"
end

function Banter.RepeatDelayMs()
  local value, found = mcmSetting(DELAY_SETTING)
  if not found then
    value = getConfig().BanterRepeatMinutes
  end
  local minutes = tonumber(value) or 5
  return math.max(1, math.min(240, minutes)) * 60000
end

function Banter.TalkersDropBanter()
  local value, found = mcmSetting(TALKERS_SETTING)
  if found then
    return value == true
  end
  return getConfig().BanterAiTalkersDropIt ~= false
end

function Banter.CoversCompanions()
  local value, found = mcmSetting(COMPANIONS_SETTING)
  if found then
    return value == true
  end
  return getConfig().BanterCoversCompanions ~= false
end

---------------------------------------------------------------------------
-- Who has talked through the AI
---------------------------------------------------------------------------

-- uuid -> {name = ...}. Read through this every time: loading a save
-- replaces PersistentVars.
local function talkers()
  PersistentVars = PersistentVars or {}
  if type(PersistentVars.BG3AIBanter) ~= "table" then
    PersistentVars.BG3AIBanter = {}
  end
  if type(PersistentVars.BG3AIBanter.Talkers) ~= "table" then
    PersistentVars.BG3AIBanter.Talkers = {}
  end
  return PersistentVars.BG3AIBanter.Talkers
end

local function refreshTeam()
  local now = nowMs()
  if teamAt ~= nil and now - teamAt < TEAM_CACHE_MS then
    return
  end
  teamAt = now
  local function read(name)
    local set = {}
    pcall(function()
      for _, row in pairs(Osi[name]:Get(nil) or {}) do
        local id = uuidOf(row[1])
        if id ~= nil then
          set[id] = true
        end
      end
    end)
    return set
  end
  avatars = read("DB_Avatars")
  team = read("DB_PartOfTheTeam")
end

-- The other half of an NPC who joined as a clone (NpcCloneService.lua).
local function twinOf(guid)
  local clones = BG3AI.Clones
  if clones == nil then
    return nil
  end
  local twin = nil
  pcall(function()
    local record = clones.RecordForNpc ~= nil and clones.RecordForNpc(guid) or nil
    if record ~= nil then
      twin = record.Clone
      return
    end
    record = clones.RecordForClone ~= nil and clones.RecordForClone(guid) or nil
    if record ~= nil then
      twin = record.Npc
    end
  end)
  return uuidOf(twin) ~= nil and tostring(twin) or nil
end

-- Called by SpeechService when an AI line has been spoken out loud. Thoughts
-- and lines the player typed never get here.
function Banter.NoteTalked(speaker)
  local id = uuidOf(speaker)
  if id == nil then
    return false
  end
  local twin = twinOf(speaker)
  refreshTeam()
  if twin == nil and avatars[id] then
    return false -- the player's own character has no banter to drop
  end
  local store = talkers()
  if store[id] == nil then
    local name = displayName(speaker)
    store[id] = { name = name }
    debugLog(name .. " has talked through the AI: no more base-game banter")
  end
  local twinId = uuidOf(twin)
  if twinId ~= nil and store[twinId] == nil then
    store[twinId] = { name = store[id].name }
  end
  return true
end

function Banter.HasTalked(guid)
  local id = uuidOf(guid)
  return id ~= nil and talkers()[id] ~= nil
end

---------------------------------------------------------------------------
-- What a line is
---------------------------------------------------------------------------

local function runningDialog(instanceId)
  local found = nil
  pcall(function()
    local dialogs = Ext.Utils.GetDialogManager().Dialogs
    found = dialogs[tonumber(instanceId) or instanceId]
  end)
  return found
end

-- "PB_Astarion_Gale_Bomb_<uuid>" -> "PB_Astarion_Gale_Bomb". The capture
-- service only knows the uuid, so the name is looked up then.
local function dialogName(dialog, id)
  local text = tostring(dialog or "")
  local name = text:gsub("_?%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$", "")
  if name == "" and id ~= nil then
    pcall(function()
      name = tostring(Ext.Resource.Get(id, "Dialog").Name or "")
    end)
  end
  return name
end

local function isOwnLine(dialog, instanceId)
  local speech = BG3AI.Speech
  if speech == nil then
    return false
  end
  local own = false
  pcall(function()
    own = (speech.IsGeneratedDialogInstance ~= nil and speech.IsGeneratedDialogInstance(instanceId) == true)
      or (speech.IsGeneratedDialogResource ~= nil and speech.IsGeneratedDialogResource(dialog) == true)
  end)
  return own
end

-- Everyone in the line: {guid, uuid, party, avatar, character}. A follower
-- who can't be controlled counts as an NPC. `joining` is someone the game is
-- adding right now.
local function speakersOf(instanceId, joining)
  local instance = tonumber(instanceId) or instanceId
  local list, seen = {}, {}
  refreshTeam()
  local function add(guid)
    local id = uuidOf(guid)
    if id == nil or seen[id] then
      return
    end
    seen[id] = true
    local who = { guid = tostring(guid), uuid = id, avatar = avatars[id] == true }
    who.party = who.avatar or team[id] == true
      or queryBool("IsPlayer", function() return Osi.IsPlayer(guid) end)
      or queryBool("IsPartyMember", function() return Osi.IsPartyMember(guid, 0) end)
    who.character = who.party or queryBool("IsCharacter", function() return Osi.IsCharacter(guid) end)
    list[#list + 1] = who
  end
  local npcs = tonumber(query("DialogGetNumberOfInvolvedNPCs", function()
    return Osi.DialogGetNumberOfInvolvedNPCs(instance)
  end)) or 0
  for index = 1, math.max(1, math.min(npcs, 20)) do
    add(query("DialogGetInvolvedNPC", function() return Osi.DialogGetInvolvedNPC(instance, index) end))
  end
  local players = tonumber(query("DialogGetNumberOfInvolvedPlayers", function()
    return Osi.DialogGetNumberOfInvolvedPlayers(instance)
  end)) or 0
  for index = 1, math.min(players, 20) do
    add(query("DialogGetInvolvedPlayer", function() return Osi.DialogGetInvolvedPlayer(instance, index) end))
  end
  add(joining)
  return list
end

-- Another mod's line that sets a flag outside the dialog itself may be part
-- of that mod's story. The game's own are in BanterKeepList.lua.
local function isStoryLineOfAMod(id, instanceId)
  if id ~= nil and storyLines[id] ~= nil then
    return storyLines[id]
  end
  local sure, story = false, false
  pcall(function()
    local active = runningDialog(instanceId).ActiveDialog
    local file = string.lower(tostring(active.FileName or "")):gsub("\\", "/")
    local folder = file:match("/mods/([^/]+)/") or file:match("^mods/([^/]+)/")
    if folder == nil then
      return
    end
    if not GAME_FOLDERS[folder] then
      for _, node in pairs(active.Nodes) do
        for kind, flags in pairs(node.SetFlags.Flags) do
          kind = tostring(kind)
          if kind ~= "Local" and kind ~= "Dialog" then
            for _ in pairs(flags) do
              story = true
              break
            end
          end
        end
      end
    end
    sure = true
  end)
  if sure and id ~= nil then
    storyLines[id] = story
  end
  return story
end

local function inScene(guid)
  return queryBool("HasActiveStatus BG3SX_DisableAI", function()
    return Osi.HasActiveStatus(guid, "BG3SX_DisableAI")
  end)
end

---------------------------------------------------------------------------
-- The decision
---------------------------------------------------------------------------

-- Returns "play" or "block", why, and the speakers it counts for. Returns nil
-- while the game doesn't say yet who is speaking. Changes nothing.
local function decide(dialog, instanceId, now, joining)
  local mode = Banter.Mode()
  local known = talkers()
  local talkersDropIt = Banter.TalkersDropBanter() and next(known) ~= nil
  if mode == "normal" and not talkersDropIt then
    return "play", "banter is on"
  end
  if isOwnLine(dialog, instanceId) then
    return "play", "BG3AI's own line"
  end
  local id = uuidOf(dialog)
  if id ~= nil and (BG3AI.BanterKeepList or {})[id] then
    return "play", "does more than talk"
  end
  local name = string.lower(dialogName(dialog, id))
  if string.find(name, "^bg3sx") ~= nil then
    return "play", "scene line"
  end
  if queryBool("DialogIsCrimeDialog", function()
    return Osi.DialogIsCrimeDialog(tonumber(instanceId) or instanceId)
  end) then
    return "play", "crime warning"
  end

  local speakers = speakersOf(instanceId, joining)
  if #speakers == 0 then
    return nil, "speakers not known yet"
  end
  local npcs, party = {}, {}
  for _, who in ipairs(speakers) do
    if who.party then
      party[#party + 1] = who
    elseif who.character then
      npcs[#npcs + 1] = who
    end
  end
  if #npcs == 0 then
    local partyBanter = #party > 1
      and (string.find(name, "^pb_") ~= nil or string.find(name, "banter", 1, true) ~= nil)
    if not partyBanter then
      return "play", "a remark, not banter"
    end
    if not Banter.CoversCompanions() then
      return "play", "party banter is left alone"
    end
  end
  local cast = #npcs > 0 and npcs or party
  for _, who in ipairs(cast) do
    if inScene(who.guid) then
      return "play", "in a scene"
    end
  end
  if isStoryLineOfAMod(id, instanceId) then
    return "play", "sets a flag of another mod"
  end

  if talkersDropIt then
    for _, who in ipairs(cast) do
      if known[who.uuid] ~= nil and not (who.avatar and #npcs == 0) then
        return "block", tostring(known[who.uuid].name or who.guid) .. " has talked through the AI", cast
      end
    end
  end
  if mode == "normal" then
    return "play", "banter is on", cast
  end

  for _, who in ipairs(npcs) do
    local clicked = lastClick[who.uuid]
    if clicked ~= nil and now - clicked <= CLICK_WINDOW_MS then
      return "play", "answers a click", cast
    end
  end
  if mode == "off" then
    return "block", "banter is off", cast
  end

  local newest = id ~= nil and lastPlayed[id] or nil
  if newest == nil then
    return "play", "first time", cast
  end
  for _, who in ipairs(cast) do
    if (lastSpoke[who.uuid] or 0) > newest then
      newest = lastSpoke[who.uuid]
    end
  end
  if now - newest < Banter.RepeatDelayMs() then
    return "block", "heard " .. tostring(math.floor((now - newest) / 1000)) .. " s ago", cast
  end
  return "play", "waited long enough", cast
end

local function restartsTooFast(dialog, cast, now)
  local key = tostring(dialog) .. "|" .. tostring(((cast or {})[1] or {}).uuid or "")
  local entry = restarts[key]
  if entry == nil or now - entry.since > RESTART_WINDOW_MS then
    restarts[key] = { count = 1, since = now }
    return false
  end
  entry.count = entry.count + 1
  if entry.count > RESTART_LIMIT then
    restarts[key] = nil
    return true
  end
  return false
end

---------------------------------------------------------------------------
-- Stopping it
---------------------------------------------------------------------------

local function requestStop(dialog, speaker)
  local ok, err = pcall(function()
    Osi.DialogRequestStopForDialog(dialog, speaker)
  end)
  if not ok then
    debugLog("DialogRequestStopForDialog failed for " .. tostring(dialog) .. ": " .. tostring(err))
  end
  return ok
end

local function stillRunning(key)
  local entry = Banter.Instances[key]
  if entry == nil or entry.ended == true then
    return false
  end
  local instance = runningDialog(key)
  if instance == nil then
    return false
  end
  local stopped = false
  pcall(function()
    stopped = instance.ForceStopped == true
  end)
  return not stopped
end

local function prune(now)
  for key, entry in pairs(Banter.Instances) do
    if now - (tonumber(entry.at) or 0) > FORGET_INSTANCE_MS then
      Banter.Instances[key] = nil
    end
  end
  for _, list in ipairs({ waiting, peeks }) do
    for key, entry in pairs(list) do
      if now - entry.at > FORGET_INSTANCE_MS then
        list[key] = nil
      end
    end
  end
  for key, entry in pairs(restarts) do
    if now - entry.since > RESTART_WINDOW_MS then
      restarts[key] = nil
    end
  end
end

local function settle(dialog, instanceId, verdict, why, cast, now)
  local key = tostring(instanceId)
  waiting[key] = nil
  peeks[key] = nil
  if verdict == "block" and restartsTooFast(dialog, cast, now) then
    verdict, why = "play", "its script restarts it at once"
  end
  local entry = { verdict = verdict, why = why, dialog = tostring(dialog), at = now, cast = cast }
  Banter.Instances[key] = entry

  if cast ~= nil then
    recent[#recent + 1] = entry
    if #recent > RECENT_LIMIT then
      table.remove(recent, 1)
    end
  end
  if verdict ~= "block" then
    if cast ~= nil then
      local id = uuidOf(dialog)
      if id ~= nil then
        lastPlayed[id] = now
      end
      for _, who in ipairs(cast) do
        lastSpoke[who.uuid] = now
      end
    end
    return
  end

  debugLog("stopped " .. tostring(dialog) .. " (" .. tostring(why) .. ")")
  local speaker = cast[1].guid
  requestStop(dialog, speaker)
  -- A line that was already being recorded for the app wasn't said after all.
  if BG3AI.DialogCapture ~= nil and BG3AI.DialogCapture.DropInstance ~= nil then
    pcall(BG3AI.DialogCapture.DropInstance, key, "banter stopped")
  end
  Ext.Timer.WaitFor(CHECK_MS, function()
    if not stillRunning(key) then
      return
    end
    requestStop(dialog, speaker)
    Ext.Timer.WaitFor(CHECK_MS * 2, function()
      if stillRunning(key) then
        -- It is being heard, so the app should hear it too.
        entry.verdict, entry.why = "play", "the game would not stop it"
        debugLog("could not stop " .. tostring(dialog))
      end
    end)
  end)
end

local function onStarted(dialog, instanceId)
  local now = nowMs()
  prune(now)
  local verdict, why, cast = decide(dialog, instanceId, now)
  if verdict == nil then
    waiting[tostring(instanceId)] = { dialog = dialog, at = now }
    return
  end
  settle(dialog, instanceId, verdict, why, cast, now)
end

-- Speakers join a moment after the line starts. That settles a line whose
-- speakers weren't known, and stops one that someone who has talked through
-- the AI turns out to be part of.
local function onActorJoined(dialog, instanceId, actor)
  local key = tostring(instanceId)
  local now = nowMs()
  if waiting[key] ~= nil then
    local verdict, why, cast = decide(dialog, instanceId, now, actor)
    if verdict ~= nil then
      settle(dialog, instanceId, verdict, why, cast, now)
    end
    return
  end
  local entry = Banter.Instances[key]
  if entry == nil or entry.verdict ~= "play" or entry.cast == nil or not Banter.HasTalked(actor) then
    return
  end
  for _, who in ipairs(entry.cast) do
    if who.uuid == uuidOf(actor) then
      return
    end
  end
  local verdict, why, cast = decide(dialog, instanceId, now, actor)
  if verdict == "block" and Banter.TalkersDropBanter() then
    for _, who in ipairs(cast) do
      if who.uuid == uuidOf(actor) then
        settle(dialog, instanceId, verdict, why, cast, now)
        return
      end
    end
  end
end

local function onEnded(instanceId)
  local key = tostring(instanceId)
  waiting[key] = nil
  peeks[key] = nil
  if Banter.Instances[key] ~= nil then
    Banter.Instances[key].ended = true
  end
end

---------------------------------------------------------------------------
-- For DialogCaptureService, so the app never hears a line that was stopped
---------------------------------------------------------------------------

function Banter.IsSilenced(instanceId)
  local entry = Banter.Instances[tostring(instanceId)]
  return entry ~= nil and entry.verdict == "block"
end

-- The capture can notice a line a moment before the game announces it. True:
-- leave it alone, it was stopped or is about to be.
function Banter.ShouldSkipCapture(instanceId, dialog)
  local key = tostring(instanceId)
  local entry = Banter.Instances[key]
  if entry ~= nil then
    return entry.verdict == "block"
  end
  local now = nowMs()
  local peek = peeks[key]
  if peek == nil then
    local ok, verdict = pcall(decide, dialog, instanceId, now)
    peek = { block = ok and verdict == "block", at = now }
    peeks[key] = peek
  end
  return peek.block and now - peek.at <= PEEK_MS
end

---------------------------------------------------------------------------
-- Listeners
---------------------------------------------------------------------------

local function listen(event, arity, when, callback)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(event, arity, when, function(...)
      local handled, problem = pcall(callback, ...)
      if not handled then
        debugLog(event .. " handler failed: " .. tostring(problem))
      end
    end)
  end)
  if not ok then
    say("could not listen to " .. event .. ": " .. tostring(err))
  end
end

listen("AutomatedDialogStarted", 2, "before", onStarted)
listen("DialogActorJoined", 4, "before", onActorJoined)
listen("AutomatedDialogEnded", 2, "after", function(_, instanceId)
  onEnded(instanceId)
end)
listen("DialogStartRequested", 2, "before", function(target, _)
  local id = uuidOf(target)
  if id ~= nil then
    lastClick[id] = nowMs()
  end
end)

---------------------------------------------------------------------------
-- Console
---------------------------------------------------------------------------

local MODE_NAMES = { normal = "Normal", less = "Less often", off = "Off" }

Ext.RegisterConsoleCommand("bg3ai_banter_status", function()
  local mode = Banter.Mode()
  say("Base-game banter: " .. MODE_NAMES[mode]
    .. (mode == "less" and (" (" .. tostring(math.floor(Banter.RepeatDelayMs() / 60000)) .. " min before a repeat)") or "")
    .. ". Characters who have talked through the AI " .. (Banter.TalkersDropBanter() and "drop" or "keep") .. " their banter."
    .. " Companions' party banter is " .. (Banter.CoversCompanions() and "covered too." or "left alone."))
  local names, seen = {}, {}
  for _, entry in pairs(talkers()) do
    local name = tostring((type(entry) == "table" and entry.name) or "?")
    if not seen[name] then
      seen[name] = true
      names[#names + 1] = name
    end
  end
  table.sort(names)
  say("Talked through the AI: " .. (#names > 0 and table.concat(names, ", ") or "nobody yet") .. ".")
  if #recent == 0 then
    say("No banter judged since the save was loaded.")
  end
  for _, entry in ipairs(recent) do
    local who = {}
    for _, speaker in ipairs(entry.cast) do
      who[#who + 1] = displayName(speaker.guid)
    end
    say((entry.verdict == "block" and "stopped " or "played  ") .. table.concat(who, ", ") .. ": "
      .. dialogName(entry.dialog, nil) .. " (" .. tostring(entry.why) .. ")")
  end
end)

-- Gives someone their banter back, until they talk through the AI again.
Ext.RegisterConsoleCommand("bg3ai_banter_forget", function(_, ...)
  local parts = {}
  for _, value in ipairs({ ... }) do
    parts[#parts + 1] = tostring(value)
  end
  local wanted = string.lower(table.concat(parts, " "))
  if wanted == "" then
    say("Use !bg3ai_banter_forget <name>, or !bg3ai_banter_forget all.")
    return
  end
  local store, count = talkers(), 0
  for id, entry in pairs(store) do
    local name = string.lower(tostring((type(entry) == "table" and entry.name) or ""))
    if wanted == "all" or name == wanted or id == uuidOf(wanted) then
      store[id] = nil
      count = count + 1
    end
  end
  say(count > 0 and "Done: base-game banter is back for them until they talk through the AI again."
    or ("Nobody called '" .. wanted .. "' has talked through the AI in this save."))
end)

return Banter
