-- NpcCloneService.lua
--
-- NPCs who join the party join as clones: a real player character, made in
-- the game's own character creation, that wears the NPC's look and carries
-- the NPC's story state, while the NPC itself is hidden. Ported from
-- apcs_RestSystem's Shared/RecruitClone.lua (RECRUIT_LEVELUP_NOTES.md
-- sections 18-21 there), which got the method from RemoveMultiplayerCharacter
-- by Wayden (who credits Eralyne's Appearance Edit).
--
-- WHY: a world NPC made into a party member keeps NPC rules. It can't level
-- up or take a class (the level-up and respec screens crash for it), and the
-- game's own join (PROC_GLO_PartyMembers_Add, BG3AI's old join_party) only
-- works for companions with an in-party dialog and a party faction. A clone
-- levels up like any player character.
--
-- JOINING (ActionService join_party: the app, or the Roleplay Director):
--   * Companions and hirelings (an in-party dialog or a default party
--     faction) still join the game's own way.
--   * Anyone else: character creation opens right away, or once the fight or
--     game conversation the host is in is over (the request is kept in the
--     save until then). Pick the NPC's race and body there, and any class;
--     the face doesn't matter.
--   * Then, as in the Rest System: the NPC's flags, tags, passives and
--     statuses are copied onto the new character (Server/CloneLists, a batch
--     per tick); the clone takes the NPC's name and look (Transform with
--     BG3AI's own shapeshift rule, Public/BG3AI_.../Shapeshift/Rulebook.lsx),
--     joins the party the way the game's own companion join does, and the
--     NPC goes off stage. ImmersiveNudity (Server/Nudity.lua) takes the
--     clothes out of the look so the clone shows real equipment, and gives
--     the clothes back as items, which the clone puts on.
--   * What the NPC wears and carries moves to the clone
--     (CloneBelongingsService.lua).
--   * An NPC whose clone left the party gets the same clone back: no
--     character creation the second time.
-- LEAVING (leave_party): the NPC comes back on stage where the clone stands,
--   in its own clothes and with its own things; the clone is hidden and kept
--   with its levels, class and gear. During a fight it waits until the fight
--   is over.
--   With "Original stays away" ticked for that recruit (MCM: Party, the table
--   of recruits; record.OriginalAway) nobody changes places: the clone stays
--   where it is with everything it has, as the person it was made from, and
--   the NPC stays hidden (record.Stays). It can be asked to join again.
-- CONVERSATIONS AND CUTSCENES (MCM: Party > "The original stands in for
--   conversations and cutscenes"):
--   * Talking to a clone plays the NPC's own dialogue: the NPC appears where
--     the clone stands, the clone goes off stage, and they swap back when the
--     conversation ends.
--   * When the game starts a conversation or cutscene with the NPC, the same
--     swap happens just before it opens: the game runs
--     PROC_StartDialog_SaveControlledPlayer for every speaker of an
--     interactive dialog right before StartDialog_Internal
--     (__GLOBAL_Dialogs.txt), and this listens to it.
--   * Barks are never swapped, and nothing swaps during a fight.
--   * A clone can't start a conversation. Whoever the player clicks while
--     playing a clone says a short line over their head (MCM: Party >
--     "Others brush off a clone"; Config.lua CloneBrushOffLines) and no
--     conversation opens: the clone is marked reserved
--     (DB_DialogStart_SpeakerReserved, which the game's speaker check reads)
--     while the game handles the click. Conversations the game itself starts
--     with a clone in them (a scene the whole party joins) are left alone.
-- IDENTITY: the clone has the NPC's name, so the app keeps using the NPC's
--   character card. Commands that name either of the two go to the one on
--   stage (Clones.Visible), and the hidden one is left out of the nearby
--   list (Clones.IsHiddenTwin).
-- WITH THE REST SYSTEM INSTALLED both work side by side: BG3AI doesn't open
--   character creation while the Rest System is making a clone, and a Rest
--   System clone that BG3AI is told to take out of the party, or bring back,
--   goes through the Rest System's own dismiss and rejoin.
--
-- Console (n = number from !bg3ai_clone_status, or a name; "nearest" = the
-- closest non-player within 8 m of the host):
--   !bg3ai_clone_status                  every clone, the queue, what's being made
--   !bg3ai_clone_start <name|nearest|guid>  join as a clone (as join_party does)
--   !bg3ai_clone_pick <guid>             use this character if the new one wasn't found
--   !bg3ai_clone_cancel                  forget the clone being made and the queue
--   !bg3ai_clone_dismiss <n|name>        the clone leaves, the NPC is back (clone kept)
--   !bg3ai_clone_rejoin <n|name>         a clone that left comes back
--   !bg3ai_clone_scene <n|name> [in|out] the original stands in, or the clone comes back
--   !bg3ai_clone_bring <n|name>          teleport a clone to the host
--   !bg3ai_clone_strip <n|name>          clothes out of the clone's look again, items if missing
--   !bg3ai_clone_look <n|name> [ours|disguise]  the NPC's look on the clone again
--   !bg3ai_clone_things <n|name>         the NPC's things to the clone, if any were left behind
--   !bg3ai_clone_original <n|name> [away|back]  does the original stay away when the clone leaves?
--   !bg3ai_clone_undo <n|name>           clone out and hidden, NPC back, clone forgotten
-- Log: bg3ai_npc_clones.log (Script Extender folder), [BG3AI][Clones] lines.

BG3AI = BG3AI or {}
BG3AI.Clones = BG3AI.Clones or {}
PersistentVars = PersistentVars or {}

local Clones = BG3AI.Clones

local LOG_PREFIX = "[BG3AI][Clones] "
local LOG_FILE = "bg3ai_npc_clones.log"
local NIL_UUID = "00000000-0000-0000-0000-000000000000"
local NULL_GUID = "NULL_00000000-0000-0000-0000-000000000000"
local REST_SYSTEM_MOD_TABLES = { "apcs_RestSystem_645184c2-5240-164d-408f-919df0888e6d", "apcs_RestSystem" }
-- Shapeshift rules for the clone's look (!bg3ai_clone_look switches):
local LOOK_RULES = {
  -- BG3AI's own (Public/BG3AI_.../Shapeshift/Rulebook.lsx): the Rest
  -- System's rule under BG3AI's own id. Ignores the creation face.
  ours = "09739054-b1c4-485f-8394-d91022579c19",
  -- The game's Disguise rule: ignores the face too, but also gives the
  -- clone the NPC's identity.
  disguise = "ceccc4eb-d774-4cd5-9147-12322b81b763",
}
local DEFAULT_LOOK_RULE = "ours"
local AVATAR_TAG = "AVATAR_306b9b05-1057-4770-aa17-01af21acd650"
local BLOCK_RESURRECTION_TAG = "BLOCK_RESURRECTION_22a75dbb-1588-407e-b559-5aa4e6d4e6a6"
-- RMC's placeholder debug avatar: while it's in DB_DebugAVATARFound, the
-- game's debug party code treats a new character as an extra, not as the
-- avatar.
local PLACEHOLDER_AVATAR = "S_WAY_DEBUGCHAR_00000000-0000-0000-0000-000000000000"
local NIGHTSONG = "6c55edb0-901b-4ba4-b9e8-3475a8392d9b"
local NIGHTSONG_LOOK = "9671ecbb-4030-48ff-b63e-f138e988835f" -- RMC's special case
local COPY_BATCH = 1500
local NEAREST_METERS = 8
local NAME_SEARCH_METERS = 30
local FIND_TIMEOUT_MS = 90000
local ACTIVATE_WAIT_MS = 10000      -- longest wait for the new character to be in the world
local PLACE_CHECK_MS = { 1000, 2000, 3000 } -- distance checks after joining (1, 3 and 6 s)
local NEAR_HOST_METERS = 10
local HIDE_NPC_MS = 1500            -- the NPC stays on stage while its look is read
local NAME_CHECK_MS = { 1500, 2000, 4000 }
local STRIP_AFTER_LOAD_MS = 2000
local FIRST_START_DELAY_MS = 1500   -- character creation opens this long after the NPC agrees
local QUEUE_POLL_MS = 2000
local STALE_CREATION_MS = 30 * 60 * 1000
local EQUIP_WINDOW_MS = 10000       -- look items arriving in a new clone's bags this soon are put on
local LOOK_ITEM_MARK = "IMNSEP_Look_"
local NEUTRAL_FACTION = "cfb709b3-220f-9682-bcfb-6f0d8837462e" -- as StandDownService's
local SCENE_START_DELAY_MS = 300    -- the NPC's dialog opens this long after it stands in
local SCENE_FIRST_CHECK_MS = 8000   -- no conversation by then: the clone comes back
local SCENE_CHECK_MS = 3000
local SCENE_BACK_DELAY_MS = 600
local SKIP_STATUS_WORDS = { "DEAD", "DOWNED", "DYING", "UNCONSCIOUS", "KNOCKED_OUT", "SURPRISED", "SLEEP", "SNEAKING", "INVISIBLE" }
local SETTINGS = {
  enabled = { id = "npcs_join_as_clones", config = "NpcClonesEnabled" },
  standIn = { id = "clone_originals_stand_in_for_scenes", config = "CloneOriginalsStandIn" },
  brushOff = { id = "clone_brush_off_line", config = "CloneBrushOffLine" },
}
local DEFAULT_BRUSH_OFF_LINES = {
  "You're not the one I'm meant to be talking to.",
  "Not you. Send me whoever's in charge.",
  "I've nothing to say to you.",
  "Talk to your leader, not me.",
}

-- =============================================================================
--   SMALL HELPERS
-- =============================================================================
local logLines = {}
local function log(message)
  local text = LOG_PREFIX .. tostring(message)
  _P(text)
  logLines[#logLines + 1] = text
  if #logLines > 600 then
    table.remove(logLines, 1)
  end
  if Ext ~= nil and Ext.IO ~= nil and Ext.IO.SaveFile ~= nil then
    pcall(Ext.IO.SaveFile, LOG_FILE, table.concat(logLines, "\n") .. "\n")
  end
end

local function runSafely(context, callback)
  local traceback = debug ~= nil and debug.traceback or function(err) return err end
  local ok, err = xpcall(callback, traceback)
  if not ok then
    log(context .. " failed: " .. tostring(err))
  end
  return ok
end

local function wait(ms, callback)
  local timer = Ext ~= nil and Ext.Timer or nil
  if timer == nil or timer.WaitFor == nil then
    runSafely("timer", callback)
    return
  end
  timer.WaitFor(ms, function() runSafely("timer", callback) end)
end

local function nowMs()
  local ok, value = pcall(function() return Ext.Timer.MonotonicTime() end)
  return ok and tonumber(value) or 0
end

local function osiCall(name, ...)
  local fn = Osi ~= nil and Osi[name] or nil
  if fn == nil then
    return false, "no Osi." .. tostring(name)
  end
  return pcall(fn, ...)
end

local function osiQuery(name, ...)
  local fn = Osi ~= nil and Osi[name] or nil
  if fn == nil then
    return nil
  end
  local ok, value = pcall(fn, ...)
  if ok then
    return value
  end
  return nil
end

local function osiTrue(name, ...)
  local value = osiQuery(name, ...)
  return value == 1 or value == true
end

local function guidKey(guid)
  if guid == nil then
    return nil
  end
  local text = string.lower(tostring(guid))
  return string.match(text, "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$") or text
end

local function sameGuid(a, b)
  return a ~= nil and b ~= nil and guidKey(a) == guidKey(b)
end

local function isNull(guid)
  return guid == nil or guid == "" or guidKey(guid) == NIL_UUID
end

local function dbRows(name, ...)
  local db = Osi ~= nil and Osi[name] or nil
  if db == nil then
    return {}
  end
  local args = { ... }
  local n = select("#", ...)
  local unpackArgs = table.unpack or unpack
  local ok, rows = pcall(function() return db:Get(unpackArgs(args, 1, n)) end)
  if ok and type(rows) == "table" then
    return rows
  end
  return {}
end

local function inDb(name, character)
  for _, row in ipairs(dbRows(name, nil)) do
    if sameGuid(row[1], character) then
      return true
    end
  end
  return false
end

local function getConfig()
  return BG3AI.Config or {}
end

-- One of this mod's MCM settings. Returns value, found.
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

local function setting(key)
  local spec = SETTINGS[key]
  local value, found = mcmSetting(spec.id)
  if found then
    return value == true
  end
  return getConfig()[spec.config] ~= false
end

local function displayName(character)
  local name = ""
  pcall(function()
    local handle = Osi.GetDisplayName(character)
    if handle ~= nil and handle ~= "" then
      name = tostring(Osi.ResolveTranslatedString(handle) or "")
    end
  end)
  if name ~= "" and BG3AI.Names ~= nil and BG3AI.Names.Clean ~= nil then
    local ok, clean = pcall(BG3AI.Names.Clean, name)
    if ok and clean ~= nil and tostring(clean) ~= "" then
      name = tostring(clean)
    end
  end
  if name == "" then
    return tostring(character)
  end
  return name
end

local function hostCharacter()
  return osiQuery("GetHostCharacter")
end

local function notifyHost(message, host)
  log("notify: " .. tostring(message))
  host = host or hostCharacter()
  if host ~= nil and host ~= "" then
    osiCall("ShowNotification", host, tostring(message))
  end
end

local function getEntity(character)
  if character == nil then
    return nil
  end
  local ok, entity = pcall(function() return Ext.Entity.Get(character) end)
  if ok then
    return entity
  end
  return nil
end

local function positionOf(character)
  local ok, x, y, z = pcall(function() return Osi.GetPosition(character) end)
  if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then
    return string.format("(%.1f, %.1f, %.1f)", x, y, z)
  end
  return "(unknown)"
end

local function isDead(character)
  return osiTrue("IsDead", character)
end

local function inCombat(character)
  return osiTrue("IsInCombat", character)
end

-- In a dialog of any kind, or about to start one.
local function inDialog(character)
  return osiQuery("IsSpeakerReserved", character) == 1 or inDb("DB_DialogStart_SpeakerReserved", character)
end

-- In the same level (an unknown level counts as the same).
local function sameLevel(a, b)
  local ra, rb = osiQuery("GetRegion", a), osiQuery("GetRegion", b)
  if ra == nil or rb == nil or ra == "" or rb == "" then
    return true
  end
  return tostring(ra) == tostring(rb)
end

-- =============================================================================
--   THE LISTS (copied from RemoveMultiplayerCharacter, see Server/CloneLists)
-- =============================================================================
local LISTS = { flags = {}, tags = {}, passives = {}, statuses = {} }
for _, entry in ipairs({
  { key = "flags", path = "Server/CloneLists/ERA_Flags.lua" },
  { key = "tags", path = "Server/CloneLists/ERA_Tags.lua" },
  { key = "passives", path = "Server/CloneLists/WAY_Passives.lua" },
  { key = "statuses", path = "Server/CloneLists/WAY_Status.lua" },
}) do
  local ok, result = pcall(Ext.Require, entry.path)
  if ok and type(result) == "table" then
    LISTS[entry.key] = result
  else
    log("could not load " .. entry.path .. ": " .. tostring(result))
  end
end

-- =============================================================================
--   STATE
--   PersistentVars.BG3AIClones = { LookRule, Queue = { {Npc, NpcName, Kind,
--     Reason, Told} }, List = { {Clone, Npc, NpcName, NameKey, Look, Rule,
--     Host, NpcVisual, Copied, Stripped, ClothesGiven, ClothesMade,
--     ClothesWorn, GenitalVisual, Genital, GenitalInRecord, Released,
--     Dismissed, StandingIn, LeaveAfterFight, OriginalAway, Stays,
--     Belongings} } }.
--   A clone being made is not saved (the game can't save during character
--   creation); a join that is still waiting is (Queue). Released: forgotten
--   for good (!bg3ai_clone_undo). Dismissed: left the party, kept for a
--   rejoin; hidden and the NPC back, or with Stays, still there itself and the
--   NPC hidden. StandingIn: the NPC is on stage for a scene, the clone off.
--   OriginalAway: the player's choice for the next time it leaves.
--   Belongings: see CloneBelongingsService.lua.
-- =============================================================================
local function store()
  PersistentVars.BG3AIClones = PersistentVars.BG3AIClones or {}
  local s = PersistentVars.BG3AIClones
  s.List = s.List or {}
  s.Queue = s.Queue or {}
  if LOOK_RULES[s.LookRule] == nil then
    s.LookRule = DEFAULT_LOOK_RULE
  end
  return s
end

local pending = nil

-- The clone of this NPC, in use or dismissed (not a forgotten one).
local function recordForNpc(npc)
  if npc == nil then
    return nil
  end
  for _, record in ipairs(store().List) do
    if not record.Released and sameGuid(record.Npc, npc) then
      return record
    end
  end
  return nil
end

local function recordForClone(clone)
  if clone == nil then
    return nil
  end
  for _, record in ipairs(store().List) do
    if not record.Released and sameGuid(record.Clone, clone) then
      return record
    end
  end
  return nil
end

-- In the party.
local function inUse(record)
  return record ~= nil and not record.Released and not record.Dismissed
end

-- The clone, not the NPC, is the one out in the world: in the party, or gone
-- from it with the original staying away.
local function cloneIsOut(record)
  return record ~= nil and not record.Released and (not record.Dismissed or record.Stays == true)
end

local function clonesOut()
  local out = {}
  for _, record in ipairs(store().List) do
    if cloneIsOut(record) then
      out[#out + 1] = record
    end
  end
  return out
end

-- CloneBelongingsService.lua, loaded before this file.
local function belongings(name, ...)
  local service = BG3AI.CloneBelongings
  if service == nil or service[name] == nil then
    return nil
  end
  local ok, result = pcall(service[name], ...)
  if not ok then
    log("belongings: " .. name .. " failed: " .. tostring(result))
    return nil
  end
  return result
end

-- =============================================================================
--   THE REST SYSTEM (when it's installed)
-- =============================================================================
local function restSystem()
  local api = nil
  for _, name in ipairs(REST_SYSTEM_MOD_TABLES) do
    pcall(function()
      local mod = Mods ~= nil and Mods[name] or nil
      if api == nil and mod ~= nil and type(mod.ApcsRecruitClone) == "table" then
        api = mod.ApcsRecruitClone
      end
    end)
  end
  return api
end

local function restSystemBusy()
  local api = restSystem()
  if api == nil or type(api.busy) ~= "function" then
    return false
  end
  local ok, busy = pcall(api.busy)
  return ok and busy == true
end

-- kind "npc" or "clone": the Rest System's record for that character.
local function restSystemRecord(kind, guid)
  local api = restSystem()
  if api == nil then
    return nil
  end
  local fn = kind == "npc" and api.recordForNpc or api.recordForClone
  if type(fn) ~= "function" then
    return nil
  end
  local ok, record = pcall(fn, guid)
  if ok and type(record) == "table" and not record.Released then
    return record
  end
  return nil
end

local function isClone(character)
  if recordForClone(character) ~= nil then
    return true
  end
  local api = restSystem()
  if api ~= nil and type(api.isClone) == "function" then
    local ok, yes = pcall(api.isClone, character)
    return ok and yes == true
  end
  return false
end

-- =============================================================================
--   WHO IS ON STAGE
-- =============================================================================

-- Of a clone and its NPC, the one on stage now: the clone while it's in the
-- party (or left and the original stays away), the NPC while it stands in for
-- a scene or after the clone left. Anyone else is returned as given.
function Clones.Visible(guid)
  if guid == nil or guid == "" then
    return guid
  end
  local record = recordForNpc(guid) or recordForClone(guid)
  if record ~= nil then
    local visible = (cloneIsOut(record) and not record.StandingIn) and record.Clone or record.Npc
    return sameGuid(visible, guid) and guid or visible
  end
  local rest = restSystemRecord("npc", guid)
  if rest ~= nil and not rest.Dismissed and rest.Clone ~= nil then
    return rest.Clone
  end
  rest = restSystemRecord("clone", guid)
  if rest ~= nil and rest.Dismissed and rest.Npc ~= nil then
    return rest.Npc
  end
  return guid
end

-- The hidden one of a pair (left out of the nearby list), and a clone still
-- being made (it has the creation name until it's done).
function Clones.IsHiddenTwin(guid)
  if guid == nil or guid == "" then
    return false
  end
  if pending ~= nil and pending.Clone ~= nil and sameGuid(pending.Clone, guid) then
    return true
  end
  local visible = Clones.Visible(guid)
  return visible ~= nil and not sameGuid(visible, guid)
end

-- =============================================================================
--   PICKING THE NPC (console)
-- =============================================================================

-- The character the clone joins and is brought to: the one the host played
-- when the clone was started (p.Host). Never the clone itself -- after
-- character creation the game gives the host the new character, and
-- GetHostCharacter names it -- and never another clone.
local function partyHost(p, clone)
  local options = { p ~= nil and p.Host or nil, hostCharacter() }
  for _, row in ipairs(dbRows("DB_Avatars", nil)) do
    options[#options + 1] = row[1]
  end
  for _, row in ipairs(dbRows("DB_Players", nil)) do
    options[#options + 1] = row[1]
  end
  for _, character in ipairs(options) do
    if character ~= nil and not sameGuid(character, clone) and not isClone(character) then
      return character
    end
  end
  return nil
end

-- Non-player characters within `meters` of the host (clones left out), nearest first.
local function charactersNear(host, meters)
  local out = {}
  local ok, entities = pcall(function() return Ext.Entity.GetAllEntitiesWithComponent("ServerCharacter") end)
  if not ok or type(entities) ~= "table" then
    return out
  end
  for _, entity in pairs(entities) do
    local guid = nil
    pcall(function() guid = entity.Uuid.EntityUuid end)
    if guid ~= nil and not sameGuid(guid, host) and not osiTrue("IsPlayer", guid) and not isClone(guid)
        and osiQuery("IsOnStage", guid) ~= 0 then
      local dist = osiQuery("GetDistanceTo", host, guid)
      if type(dist) == "number" and dist < meters then
        out[#out + 1] = { guid = tostring(guid), dist = dist }
      end
    end
  end
  table.sort(out, function(a, b) return a.dist < b.dist end)
  return out
end

-- name (any case, the start will do) | nearest | GUID
local function resolveNpc(arg)
  if arg == nil or arg == "" then
    return nil
  end
  local host = hostCharacter()
  if string.lower(arg) == "nearest" then
    if host == nil then
      return nil
    end
    for _, c in ipairs(charactersNear(host, NEAREST_METERS)) do
      if not isDead(c.guid) then
        return c.guid
      end
    end
    return nil
  end
  if osiTrue("IsCharacter", arg) then
    return arg
  end
  if host == nil then
    return nil
  end
  local wanted = string.lower(arg)
  for _, c in ipairs(charactersNear(host, NAME_SEARCH_METERS)) do
    local name = string.lower(displayName(c.guid))
    if name == wanted or string.sub(name, 1, #wanted) == wanted then
      return c.guid
    end
  end
  return nil
end

-- What to pick in character creation, from the NPC's own race and body.
local function creationHint(npc)
  local entity = getEntity(npc)
  local race, body = nil, nil
  pcall(function()
    local raceRes = Ext.StaticData.Get(entity.Race.Race, "Race")
    race = raceRes.DisplayName:Get()
    if race == nil or race == "" then
      race = raceRes.Name
    end
  end)
  pcall(function()
    local bt = entity.BodyType.BodyType
    local bs = 0
    pcall(function() bs = entity.CharacterCreationStats.BodyShape or 0 end)
    body = (bt == 1 and "female" or "male") .. (bs == 1 and " strong" or "") .. " body"
  end)
  return tostring(race or "their race") .. ", " .. tostring(body or "their body type")
end

-- =============================================================================
--   THE LOOK
--   Transform(clone, npc, rule): the clone wears the NPC's own look. The NPC
--   has to be on stage while the game reads it, so a hidden one comes on
--   stage for it and is hidden again a moment later.
-- =============================================================================
local function lookOf(npc)
  return sameGuid(npc, NIGHTSONG) and NIGHTSONG_LOOK or npc
end

local function templateInfo(character)
  local name, id, visual = "?", "?", "?"
  pcall(function()
    local template = Ext.Entity.Get(character).ServerCharacter.Template
    name, id, visual = tostring(template.Name), tostring(template.Id), tostring(template.CharacterVisualResourceID)
  end)
  return "template " .. name .. " (" .. id .. "), visual " .. visual
end

local function applyLook(clone, npc, ruleName, label)
  if LOOK_RULES[ruleName] == nil then
    ruleName = DEFAULT_LOOK_RULE
  end
  local rule, look = LOOK_RULES[ruleName], lookOf(npc)
  local hidden = osiQuery("IsOnStage", npc) == 0
  if hidden then
    osiCall("SetOnStage", npc, 1)
  end
  local ok, err = osiCall("Transform", clone, look, rule)
  log("look (" .. label .. "): Transform(" .. tostring(clone) .. ", " .. tostring(look) .. ", " .. ruleName .. " rule "
    .. rule .. ") ok=" .. tostring(ok) .. (ok and "" or (" error=" .. tostring(err))))
  wait(1000, function()
    log("look (" .. label .. "): clone has " .. templateInfo(clone) .. "; NPC has " .. templateInfo(npc))
    if hidden then
      osiCall("SetOnStage", npc, 0)
    end
  end)
  return ok
end

-- =============================================================================
--   COPYING THE NPC'S STORY STATE (a batch per tick)
-- =============================================================================
local function skipStatus(status)
  local upper = string.upper(tostring(status))
  for _, word in ipairs(SKIP_STATUS_WORDS) do
    if string.find(upper, word, 1, true) then
      return true
    end
  end
  return false
end

local function copySteps(npc, clone, stats)
  return {
    { key = "flags", list = LISTS.flags, apply = function(flag)
      if osiQuery("GetFlag", flag, npc) == 1 and osiQuery("GetFlag", flag, clone) ~= 1 then
        return (osiCall("SetFlag", flag, clone, 0, 1))
      end
    end },
    { key = "tags", list = LISTS.tags, apply = function(tag)
      if osiTrue("IsTagged", npc, tag) and not osiTrue("IsTagged", clone, tag) then
        return (osiCall("SetTag", clone, tag))
      end
    end },
    { key = "passives", list = LISTS.passives, apply = function(passive)
      if osiTrue("HasPassive", npc, passive) and not osiTrue("HasPassive", clone, passive) then
        return (osiCall("AddPassive", clone, passive))
      end
    end },
    { key = "statuses", list = LISTS.statuses, apply = function(status)
      if not osiTrue("HasActiveStatus", npc, status) or osiTrue("HasActiveStatus", clone, status) then
        return false
      end
      if skipStatus(status) then
        stats.skippedStatuses[#stats.skippedStatuses + 1] = status
        return false
      end
      local lifetime = osiQuery("GetStatusCurrentLifetime", npc, status)
      if type(lifetime) ~= "number" then
        lifetime = -1
      end
      local ok = osiCall("ApplyStatus", clone, status, lifetime, 1, clone)
      if ok then
        stats.statusNames[#stats.statusNames + 1] = status
      end
      return ok
    end },
  }
end

local function copyStoryState(npc, clone, onDone)
  local stats = { flags = 0, tags = 0, passives = 0, statuses = 0, statusNames = {}, skippedStatuses = {} }
  local steps = copySteps(npc, clone, stats)
  local stepIndex, index = 1, 1
  local function tick()
    local step = steps[stepIndex]
    if step == nil then
      onDone(stats)
      return
    end
    local last = math.min(#step.list, index + COPY_BATCH - 1)
    for n = index, last do
      local ok, changed = pcall(step.apply, step.list[n])
      if ok and changed then
        stats[step.key] = stats[step.key] + 1
      end
    end
    if last >= #step.list then
      stepIndex, index = stepIndex + 1, 1
    else
      index = last + 1
    end
    wait(1, tick)
  end
  tick()
end

-- =============================================================================
--   JOINING THE PARTY (the game's own companion join, as the Rest System's
--   companion style: _GLO_Shared_PartyMembers.txt PROC_GLO_PartyMembers_Add
--   minus the in-party dialog, which a clone doesn't have)
-- =============================================================================
local function ensurePlaceholderAvatar()
  if not inDb("DB_DebugAVATARFound", PLACEHOLDER_AVATAR) then
    pcall(function() Osi.DB_DebugAVATARFound(PLACEHOLDER_AVATAR) end)
  end
end

local function removePlaceholderAvatar()
  pcall(function() Osi.DB_DebugAVATARFound:Delete(PLACEHOLDER_AVATAR) end)
end

-- The new character's dream guardian, made by character creation.
local function removeDaisies(clone)
  for _, row in ipairs(dbRows("DB_GLO_DaisyAwaitsAvatar", nil, nil)) do
    if sameGuid(row[2], clone) then
      osiCall("SetOnStage", row[1], 0)
      pcall(function() Osi.DB_GLO_DaisyAwaitsAvatar:Delete(row[1], row[2]) end)
      log("join: took " .. tostring(clone) .. "'s Daisy " .. tostring(row[1]) .. " off stage")
    end
  end
end

local function partyLine(character)
  local where = {}
  for _, db in ipairs({ "DB_Players", "DB_PartyMembers", "DB_PartOfTheTeam", "DB_Avatars", "DB_DebugAVATARFound" }) do
    if inDb(db, character) then
      where[#where + 1] = db
    end
  end
  return string.format("player=%s partyMember=%s avatarTag=%s onStage=%s in {%s}",
    tostring(osiQuery("IsPlayer", character)), tostring(osiQuery("IsPartyMember", character, 0)),
    tostring(osiQuery("IsTagged", character, AVATAR_TAG)), tostring(osiQuery("IsOnStage", character)),
    table.concat(where, ", "))
end

local function joinParty(clone, host)
  if host == nil then
    log("join: no host character found; " .. tostring(clone) .. " not joined")
    return
  end
  osiCall("ClearTag", clone, AVATAR_TAG)
  if not (osiCall("MakePlayer", clone, host)) then
    osiCall("MakePlayer", clone)
  end
  osiCall("RegisterAsCompanion", clone, host)
  osiCall("PROC_AssignCharacterToPlayer", clone, host)
  osiCall("ClearTag", clone, BLOCK_RESURRECTION_TAG)
  if not inDb("DB_Players", clone) then
    pcall(function() Osi.DB_Players(clone) end)
  end
  if not inDb("DB_PartOfTheTeam", clone) then
    pcall(function() Osi.DB_PartOfTheTeam(clone) end)
  end
  pcall(function() Osi.DB_GLO_Playable(clone) end)
  osiCall("PROC_CheckPartyFull")
  local user = osiQuery("GetReservedUserID", host)
  if user ~= nil then
    osiCall("AssignToUser", user, clone)
  end
  removePlaceholderAvatar()
  local faction = osiQuery("GetFaction", host)
  if faction ~= nil then
    osiCall("SetFaction", clone, faction)
  end
  if osiQuery("InSamePartyGroup", clone, host) == 0 then
    osiCall("AttachToPartyGroup", clone, host)
    log("join: attached " .. tostring(clone) .. " to the host's party group")
  end
  osiCall("SetTadpoleTreeState", clone, 2)
  -- Clicking the clone has to reach DialogStartRequested (the original
  -- stands in for its own dialogue).
  osiCall("SetHasDialog", clone, 1)
  osiCall("TeleportTo", clone, host, "", 1, 1, 1, 1, 1)
  log("join: companion style, next to " .. tostring(host) .. " at " .. positionOf(host))
end

-- The game can still be placing a new character after creation: check that
-- the clone stands with the host (1, 3 and 6 s after joining) and teleport it
-- again while it's far away. The first check also gives the host their own
-- character back if creation left them controlling the clone.
local function keepNearHost(clone, host, attempt)
  local delay = PLACE_CHECK_MS[attempt]
  if host == nil or delay == nil then
    return
  end
  wait(delay, function()
    if attempt == 1 and osiTrue("IsControlled", clone) then
      osiCall("MakePlayerActive", host)
    end
    local dist = osiQuery("GetDistanceTo", clone, host)
    local near = type(dist) == "number" and dist <= NEAR_HOST_METERS
    local last = PLACE_CHECK_MS[attempt + 1] == nil
    log(string.format("place %d: clone at %s, host at %s, %s%s", attempt, positionOf(clone), positionOf(host),
      type(dist) == "number" and string.format("%.1f m apart", dist) or "distance unknown",
      near and "" or (last and " -- still far" or " -- teleporting it to the host again")))
    if near then
      return
    end
    if last then
      notifyHost("A clone is still far from you: !bg3ai_clone_bring <name>.")
      return
    end
    osiCall("TeleportTo", clone, host, "", 1, 1, 1, 1, 1)
    keepNearHost(clone, host, attempt + 1)
  end)
end

-- =============================================================================
--   THE NAME
--   SetStoryDisplayName takes the name itself. A name key ("h38a33e1ag...")
--   would show as that key.
-- =============================================================================
local function setName(clone, npcName)
  local name = tostring(npcName or "")
  if name == "" or string.match(name, "^h%x+g") or string.match(name, "%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-") then
    log("name: no readable name for " .. tostring(clone) .. " (" .. name .. "); left as it is")
    return
  end
  local okName = osiCall("SetStoryDisplayName", clone, name)
  log("name: " .. name .. " ok=" .. tostring(okName))
end

-- The name again, a few times after the clone is made: character creation or
-- the transform can put the creation name back after it's set. Checked at
-- 1.5, 3.5 and 7.5 s.
local function keepName(clone, npcName, attempt)
  local delay = NAME_CHECK_MS[attempt]
  if delay == nil then
    return
  end
  wait(delay, function()
    local want = string.lower(tostring(npcName or ""))
    local shown = tostring(displayName(clone))
    if want ~= "" and string.lower(shown) ~= want then
      log("name: " .. tostring(clone) .. " shows '" .. shown .. "'; " .. tostring(npcName) .. " again")
      setName(clone, npcName)
    end
    keepName(clone, npcName, attempt + 1)
  end)
end

-- =============================================================================
--   THE CLONE'S CLOTHES (Server/Nudity.lua: ImmersiveNudity, BG3AI's own copy
--   or the Rest System's / the standalone's)
--   The clone wears its NPC's look: clothes baked in, equipment hidden.
--   IMNSEP.StripLook takes the clothes out of that look and shows equipment
--   (everyone sharing the look loses those clothes too, as with a looted
--   corpse) and puts the genital ImmersiveNudity picks for that body into the
--   look. Look edits aren't saved, so the look is redone after every load.
--   The clothes come back as look items in the clone's bags, and a new clone
--   puts them on.
-- =============================================================================
local function nudityApi()
  local api = nil
  if BG3AI.Nudity ~= nil and BG3AI.Nudity.Api ~= nil then
    local ok, found = pcall(BG3AI.Nudity.Api)
    if ok and type(found) == "table" then
      api = found
    end
  end
  if api ~= nil and type(api.StripLook) == "function" then
    return api
  end
  return nil
end

local function stripCloneLook(record, reason)
  local api = nudityApi()
  if api == nil then
    log("clothes (" .. reason .. "): no ImmersiveNudity copy is loaded; " .. tostring(record.NpcName) .. "'s clone keeps the NPC's clothes")
    return false
  end
  local ok, result = pcall(api.StripLook, record.Npc, record.Clone,
    { SkipGenital = record.GenitalInRecord == true, Visual = record.NpcVisual, GenitalVisual = record.GenitalVisual })
  if not ok or type(result) ~= "table" then
    log("clothes (" .. reason .. ") failed for " .. tostring(record.NpcName) .. "'s clone: " .. tostring(result))
    return false
  end
  if result.Visual ~= nil and record.NpcVisual == nil then
    record.NpcVisual = tostring(result.Visual)
  end
  if result.GenitalVisual ~= nil then
    record.GenitalVisual = tostring(result.GenitalVisual)
  end
  if result.Genital ~= nil then
    record.Genital = tostring(result.Genital)
  end
  if result.CreationRecordGenital ~= nil then
    record.GenitalInRecord = true
  end
  record.Stripped = result.Missing ~= true and result.Error == nil
  log(string.format("clothes (%s): %s's look %s: %d piece(s) taken out, equipment shown now=%s, genital %s in the look=%s, creation record %s%s",
    reason, tostring(record.NpcName), tostring(result.Visual), tonumber(result.Removed) or 0, tostring(result.EquipmentShown),
    tostring(record.GenitalVisual), tostring(result.GenitalInLook == true),
    result.CreationRecordGenital ~= nil and ("given " .. tostring(result.CreationRecordGenital))
      or (record.GenitalInRecord and "has it already" or "not given (no creation option for it)"),
    result.Missing and " -- look not found" or (result.Error ~= nil and (" -- " .. tostring(result.Error)) or "")))
  return record.Stripped
end

-- Look items arriving in these clones' bags are put on (clone key ->
-- {Until, Record}).
local equipWindows = {}

local function isLookItem(template, item)
  if string.find(tostring(template or ""), LOOK_ITEM_MARK, 1, true) then
    return true
  end
  return string.find(tostring(osiQuery("GetTemplate", item) or ""), LOOK_ITEM_MARK, 1, true) ~= nil
end

-- The clothes taken out of the NPC's look, as look items in the clone's own
-- bags (the same items a looted corpse gives). Once per clone; a clone whose
-- items couldn't be made gets them at the next load. wear: put them on as
-- they arrive.
local function giveCloneClothes(record, reason, wear)
  if record.ClothesGiven then
    return
  end
  local api = nudityApi()
  if api == nil or type(api.GiveLookItems) ~= "function" then
    log("clothes items (" .. reason .. "): no ImmersiveNudity copy is loaded; " .. tostring(record.NpcName) .. "'s clone gets none")
    return
  end
  -- Opened first: the items' TemplateAddedTo events may come at once.
  if wear then
    equipWindows[guidKey(record.Clone)] = { Until = nowMs() + EQUIP_WINDOW_MS, Record = record }
  end
  local ok, result = pcall(api.GiveLookItems, record.Npc, record.Clone)
  if not ok or type(result) ~= "table" then
    log("clothes items (" .. reason .. ") failed for " .. tostring(record.NpcName) .. "'s clone: " .. tostring(result))
    return
  end
  if result.Missing or result.Error ~= nil then
    log("clothes items (" .. reason .. "): not now for " .. tostring(record.NpcName) .. "'s clone ("
      .. (result.Missing and "NPC not found" or tostring(result.Error)) .. "); tried again after the next load")
    return
  end
  record.ClothesGiven = true
  record.ClothesMade = tonumber(result.Made) or 0
  log(string.format("clothes items (%s): %d look item(s) for %s's clone: %s", reason, record.ClothesMade,
    tostring(record.NpcName), table.concat(result.Slots or {}, ", ")))
  if record.ClothesMade > 0 and not wear then
    notifyHost(tostring(record.NpcName) .. "'s clothes are in the clone's bags.")
  end
  -- The claims, kept in step with BG3AI's own copy (Server/Nudity.lua).
  wait(3000, function()
    if BG3AI.Nudity ~= nil and BG3AI.Nudity.SyncClaims ~= nil then
      BG3AI.Nudity.SyncClaims("clone clothes")
    end
  end)
end

-- The NPC's look back as it was, unless another clone still wears it. (Call once the record itself no longer needs it stripped.)
local function restoreNpcLook(record, label)
  local api = nudityApi()
  if api == nil or type(api.RestoreLook) ~= "function" or record.NpcVisual == nil then
    return
  end
  for _, other in ipairs(clonesOut()) do
    if other ~= record and other.NpcVisual == record.NpcVisual and not other.StandingIn then
      log(label .. ": " .. tostring(record.NpcName) .. "'s look stays stripped: " .. tostring(other.NpcName) .. "'s clone wears it too")
      return
    end
  end
  local okRestore, restored = pcall(api.RestoreLook, record.NpcVisual)
  osiCall("RefreshAppearance", record.Npc)
  log(label .. ": " .. tostring(record.NpcName) .. "'s look put back: " .. tostring(okRestore and restored))
end

-- =============================================================================
--   MAKING THE CLONE
-- =============================================================================

-- Runs once the copy is done AND the new character is in the world.
local function finishClone(p)
  if p.Finishing or pending ~= p then
    return
  end
  p.Finishing = true
  local stats, clone, npc = p.Stats, p.Clone, p.Npc
  local host = partyHost(p, clone)
  log(string.format("copy: %d flags, %d tags, %d passives, %d statuses copied from %s",
    stats.flags, stats.tags, stats.passives, stats.statuses, tostring(npc)))
  if #stats.statusNames > 0 then
    log("copy: statuses " .. table.concat(stats.statusNames, ", ", 1, math.min(#stats.statusNames, 40)))
  end
  if #stats.skippedStatuses > 0 then
    log("copy: not copied " .. table.concat(stats.skippedStatuses, ", "))
  end
  log("finish: " .. (p.Activated and "the new character is in the world" or
    ("no Activated event within " .. math.floor(ACTIVATE_WAIT_MS / 1000) .. " s; going on anyway"))
    .. "; host " .. tostring(host) .. (sameGuid(host, p.Host) and "" or (" (started by " .. tostring(p.Host) .. ")"))
    .. "; the game now gives the host " .. tostring(hostCharacter()))

  setName(clone, p.NpcName)
  local ruleName = store().LookRule
  applyLook(clone, npc, ruleName, "new clone")
  joinParty(clone, host)
  removeDaisies(clone)

  local npcVisual = nil
  pcall(function() npcVisual = tostring(Ext.Entity.Get(npc).ServerCharacter.Template.CharacterVisualResourceID) end)
  local record = { Clone = clone, Npc = npc, NpcName = p.NpcName, NameKey = p.NameKey,
    Look = lookOf(npc), Rule = ruleName, Host = host, NpcVisual = npcVisual, Reason = p.Reason,
    Copied = { Flags = stats.flags, Tags = stats.tags, Passives = stats.passives, Statuses = stats.statuses } }
  table.insert(store().List, record)
  pending = nil
  log("done: " .. tostring(clone) .. " is " .. tostring(p.NpcName) .. "'s clone; "
    .. tostring(npc) .. " goes off stage in a moment")
  notifyHost(tostring(p.NpcName) .. " joined the party.")
  wait(HIDE_NPC_MS, function()
    stripCloneLook(record, "new clone")
    giveCloneClothes(record, "new clone", true)
    osiCall("SetOnStage", npc, 0)
    belongings("Take", record, "new clone", { new = true })
    removeDaisies(clone)
    log("after join: clone " .. partyLine(clone))
    log("after join: NPC " .. tostring(npc) .. " onStage=" .. tostring(osiQuery("IsOnStage", npc)))
  end)
  keepNearHost(clone, host, 1)
  keepName(clone, p.NpcName, 1)
end

local function markActivated(p)
  if p.Activated then
    return
  end
  p.Activated = true
  log("in the world: " .. tostring(p.Clone) .. " (Activated)")
  if p.CopyDone then
    runSafely("finish clone", function() finishClone(p) end)
  end
end

local function beginClone(candidate, how)
  if pending == nil or pending.Clone ~= nil then
    return
  end
  pending.Clone = candidate
  if pending.Seen[guidKey(candidate)] then
    pending.Activated = true
  end
  log("new character: " .. tostring(candidate) .. " (" .. tostring(how) .. "); " .. partyLine(candidate)
    .. (pending.Activated and "; already in the world" or ""))
  local p = pending
  copyStoryState(p.Npc, candidate, function(stats)
    if pending ~= p then
      log("copy finished, but the clone of " .. tostring(p.Npc) .. " was cancelled; " .. tostring(candidate) .. " left as it is")
      return
    end
    p.Stats, p.CopyDone = stats, true
    if p.Activated then
      runSafely("finish clone", function() finishClone(p) end)
      return
    end
    log("copy done; waiting for " .. tostring(candidate) .. " to be put in the world (Activated)")
    wait(ACTIVATE_WAIT_MS, function() runSafely("finish clone", function() finishClone(p) end) end)
  end)
end

-- playerEvent: CharacterSelectedForUser / CharacterMadePlayer, which only fire
-- for player characters; Activated fires for everything, so it also needs the
-- character to be a player (or tagged AVATAR) already.
local function isNewCharacter(character, playerEvent)
  if pending == nil or character == nil then
    return false
  end
  if pending.Snapshot[guidKey(character)] then
    return false
  end
  if sameGuid(character, pending.Npc) then
    return false
  end
  -- A clone made earlier (BG3AI's or the Rest System's) is never the new one.
  if isClone(character) then
    return false
  end
  -- The game's own story characters start with S_; a new one doesn't.
  if string.find(tostring(character), "S_", 1, true) == 1 then
    return false
  end
  if not osiTrue("IsCharacter", character) then
    return false
  end
  if playerEvent then
    return true
  end
  return osiTrue("IsPlayer", character) or osiTrue("IsTagged", character, AVATAR_TAG)
end

local function consider(character, how)
  local playerEvent = how == "CharacterSelectedForUser" or how == "CharacterMadePlayer"
  if pending == nil or pending.Clone ~= nil or not isNewCharacter(character, playerEvent) then
    return
  end
  if pending.Finished then
    beginClone(character, how)
  elseif pending.Candidate == nil then
    pending.Candidate = character
    pending.CandidateHow = how
    log("candidate before creation finished: " .. tostring(character) .. " (" .. tostring(how) .. ")")
  end
end

local function partySnapshot()
  local seen = {}
  for _, db in ipairs({ "DB_Players", "DB_Avatars", "DB_PartyMembers", "DB_PartOfTheTeam" }) do
    for _, row in ipairs(dbRows(db, nil)) do
      if row[1] ~= nil then
        seen[guidKey(row[1])] = true
      end
    end
  end
  return seen
end

-- Opens character creation for npc's clone. Returns ok and a message.
local function startClone(npc, host, reason)
  host = host or hostCharacter()
  if host == nil then
    return false, "No host character."
  end
  if npc == nil or not osiTrue("IsCharacter", npc) then
    return false, "That isn't a character."
  end
  if pending ~= nil then
    return false, tostring(pending.NpcName) .. "'s clone is still being made."
  end
  if recordForNpc(npc) ~= nil or restSystemRecord("npc", npc) ~= nil then
    return false, displayName(npc) .. " already has a clone."
  end
  if inDb("DB_Players", npc) or osiTrue("IsPartyMember", npc, 0) then
    return false, displayName(npc) .. " is in the party already."
  end
  pending = {
    Npc = npc, NpcName = displayName(npc), NameKey = osiQuery("GetDisplayName", npc),
    Snapshot = partySnapshot(), Finished = false, Host = host, Seen = {},
    Started = nowMs(), Reason = reason,
  }
  local hint = creationHint(npc)
  ensurePlaceholderAvatar()
  local ok, err = osiCall("StartCharacterCreation")
  log("start: clone of " .. tostring(npc) .. " (" .. tostring(pending.NpcName) .. ") for " .. tostring(reason)
    .. ", " .. store().LookRule .. " look rule, host " .. tostring(host) .. " at " .. positionOf(host)
    .. ", character creation opened ok=" .. tostring(ok) .. (ok and "" or (" error=" .. tostring(err))))
  if not ok then
    pending = nil
    removePlaceholderAvatar()
    return false, "Character creation didn't open; see bg3ai_npc_clones.log."
  end
  local message = tostring(pending.NpcName) .. " is joining: pick " .. hint .. ", any class. The face doesn't matter: "
    .. tostring(pending.NpcName) .. " keeps their own look."
  notifyHost(message, host)
  return true, message
end

-- =============================================================================
--   LEAVING AND COMING BACK
-- =============================================================================

-- `who` comes on stage where `there` stands. Teleported both before and after
-- coming on stage: whichever an off-stage character takes, it ends up there.
local function comeOnStageAt(who, there)
  osiCall("TeleportTo", who, there, "", 0, 1, 1, 1, 1)
  osiCall("SetOnStage", who, 1)
  osiCall("TeleportTo", who, there, "", 0, 1, 1, 1, 1)
end

-- `to` comes on stage where `from` stands, and `from` goes off stage.
local function changePlaces(from, to)
  comeOnStageAt(to, from)
  osiCall("SetOnStage", from, 0)
end

-- A clone out in the world without the party is on the NPC's side, or on
-- nobody's while that side is hostile to the party. (The game's own way out
-- of the party leaves it in the player's faction.)
local function standAlone(record)
  local clone, npc = record.Clone, record.Npc
  pcall(function() Osi.DB_PartOfTheTeam:Delete(clone) end)
  local faction = osiQuery("GetFaction", npc)
  local hostile = false
  if BG3AI.StandDown ~= nil and BG3AI.StandDown.IsEnemyOfParty ~= nil then
    local ok, enemy = pcall(BG3AI.StandDown.IsEnemyOfParty, npc)
    hostile = ok and enemy == true
  end
  if faction == nil or faction == "" or hostile then
    faction = tostring(getConfig().StandDownNeutralFaction or NEUTRAL_FACTION)
  end
  osiCall("SetFaction", clone, faction)
  osiCall("SetHasDialog", clone, 1)
end

-- stays: the clone remains where it stands; otherwise it goes off stage.
local function takeOutOfParty(record, host, stays)
  local clone = record.Clone
  if host ~= nil and osiTrue("IsControlled", clone) then
    osiCall("MakePlayerActive", host)
  end
  belongings("LeaveWithParty", record, host)
  osiCall("PROC_GLO_PartyMembers_Initialize", clone)
  pcall(function() Osi.DB_Players:Delete(clone) end)
  pcall(function() Osi.DB_DebugAVATARFound:Delete(clone) end)
  if stays then
    standAlone(record)
  else
    osiCall("SetOnStage", clone, 0)
  end
end

-- The clone out of the party, kept with its levels, class and gear. It goes
-- off stage and the NPC comes back where it stood, in its own look and with
-- its own things; or, with "Original stays away", it stays there itself.
-- Returns ok and a message.
local function dismissClone(record, why)
  if record == nil or record.Released then
    return false, "That clone is gone."
  end
  local name = tostring(record.NpcName)
  if record.Dismissed then
    return false, name .. " has already left the party."
  end
  local clone, npc = record.Clone, record.Npc
  local host = partyHost(nil, clone)
  local stays = record.OriginalAway == true
  record.LeaveAfterFight = nil
  if record.StandingIn then
    -- The NPC is on stage already (a scene). If it is to stay away, the clone
    -- is back when the scene is over; otherwise only the clone's part ends.
    takeOutOfParty(record, host)
    record.Dismissed = true
    record.Stays = stays or nil
    if not stays then
      record.StandingIn = nil
      restoreNpcLook(record, "dismiss")
      belongings("GiveBack", record, "dismiss")
    end
    log("dismiss (" .. tostring(why) .. "): " .. name .. " was standing in; the clone "
      .. (stays and "comes back after the scene" or "stays hidden"))
    return true, name .. " left the party."
  end
  if isDead(clone) then
    return false, name .. " is dead: revive them first."
  end
  if inCombat(clone) then
    return false, name .. " can't leave during a fight."
  end
  local where = positionOf(clone)
  if stays then
    takeOutOfParty(record, host, true)
    record.Dismissed, record.Stays = true, true
    log("dismiss (" .. tostring(why) .. "): " .. name .. "'s clone " .. tostring(clone) .. " out of the party, stays at "
      .. where .. " in faction " .. tostring(osiQuery("GetFaction", clone)) .. "; " .. tostring(npc) .. " stays hidden")
    local message = name .. " left the party."
    notifyHost(message)
    return true, message
  end
  -- An NPC can't follow the party to another level: it comes back on stage
  -- where it was hidden.
  local here = sameLevel(clone, npc)
  if here then
    comeOnStageAt(npc, clone)
  else
    osiCall("SetOnStage", npc, 1)
  end
  takeOutOfParty(record, host)
  record.Dismissed = true
  log("dismiss (" .. tostring(why) .. "): " .. name .. "'s clone " .. tostring(clone) .. " out of the party and off stage, kept; "
    .. tostring(npc) .. " back on stage " .. (here and ("where the clone stood " .. where) or "in its own level, where it was hidden")
    .. ", now at " .. positionOf(npc))
  restoreNpcLook(record, "dismiss")
  if here then
    belongings("GiveBack", record, "dismiss")
  end
  local message = name .. " left the party" .. (here and "." or " and went back to where you met them.")
  notifyHost(message)
  return true, message
end

-- A clone that left back in the party (no character creation): the look
-- stripped again and the NPC off stage in the same step, then the clone on
-- stage and joined next to the host. One that stayed itself only joins. Its
-- clothes aren't given twice.
local function rejoinClone(record, why)
  if record == nil or record.Released then
    return false, "That clone is gone."
  end
  local name = tostring(record.NpcName)
  if not record.Dismissed then
    return false, name .. " is in the party already."
  end
  if pending ~= nil then
    return false, tostring(pending.NpcName) .. "'s clone is still being made."
  end
  local clone, npc = record.Clone, record.Npc
  local host = partyHost(nil, clone)
  if host == nil then
    return false, "No host character."
  end
  local hidden = record.Stays ~= true or record.StandingIn == true
  record.Dismissed, record.Stays, record.StandingIn = nil, nil, nil
  stripCloneLook(record, "rejoin")
  if hidden then
    osiCall("TeleportTo", clone, npc, "", 0, 1, 1, 1, 1)
    osiCall("SetOnStage", npc, 0)
    osiCall("SetOnStage", clone, 1)
  end
  setName(clone, record.NpcName)
  joinParty(clone, host)
  removeDaisies(clone)
  log("rejoin (" .. tostring(why) .. "): " .. name .. "'s clone " .. tostring(clone) .. " back in the party; "
    .. tostring(npc) .. " off stage; clone " .. partyLine(clone))
  belongings("Take", record, "rejoin")
  keepNearHost(clone, host, 1)
  keepName(clone, record.NpcName, 1)
  local message = name .. " is back in the party."
  notifyHost(message)
  return true, message
end

-- Forgets the clone for good (console only).
local function undoClone(record)
  local host = partyHost(nil, record.Clone)
  record.StandingIn, record.Stays = nil, nil
  takeOutOfParty(record, host)
  osiCall("SetOnStage", record.Npc, 1)
  record.Released = true
  log("undo: clone " .. tostring(record.Clone) .. " out of the party and off stage; " .. tostring(record.Npc) .. " back on stage")
  restoreNpcLook(record, "undo")
  belongings("GiveBack", record, "undo")
  belongings("HandOver", record, host, "undo")
end

-- "Original stays away" for one recruit: from the table in MCM's Party tab, or
-- the console. Someone who has left already changes places with the original
-- right away. Returns ok and a message.
function Clones.SetOriginalAway(guid, away)
  local record = recordForClone(guid)
  if record == nil then
    return false, "That recruit isn't in this save any more."
  end
  away = away == true
  local name = tostring(record.NpcName)
  if not record.Dismissed then
    record.OriginalAway = away or nil
    log("original: " .. name .. "'s original " .. (away and "stays away" or "comes back") .. " when the clone leaves")
    return true, away and ("When " .. name .. " leaves the party, the original won't come back.")
      or ("When " .. name .. " leaves the party, the original comes back.")
  end
  if (record.Stays == true) ~= away then
    local clone, npc = record.Clone, record.Npc
    local out = (record.Stays and not record.StandingIn) and clone or npc
    local host = partyHost(nil, clone)
    local problem = nil
    if getEntity(clone) == nil or getEntity(npc) == nil or not sameLevel(clone, npc)
        or (host ~= nil and not sameLevel(out, host)) then
      problem = "not in this area"
    elseif isDead(out) then
      problem = "dead"
    elseif inCombat(out) then
      problem = "in a fight"
    elseif record.StandingIn or inDialog(out) then
      problem = "in a conversation"
    elseif away and BG3AI.StandDown ~= nil and BG3AI.StandDown.IsEnemyOfParty(npc) then
      problem = "hostile to you"
    end
    if problem ~= nil then
      return false, name .. " has left already and is " .. problem .. ", so that can't be changed now."
    end
    if away then
      record.Stays = true
      stripCloneLook(record, "original away")
      changePlaces(npc, clone)
      standAlone(record)
      setName(clone, record.NpcName)
      belongings("Take", record, "original away")
    else
      record.Stays = nil
      restoreNpcLook(record, "original back")
      changePlaces(clone, npc)
      belongings("GiveBack", record, "original back")
    end
  end
  record.OriginalAway = away or nil
  log("original: " .. name .. " has left already; the original is " .. (away and "hidden, the clone back in its place" or "back"))
  return true, away and (name .. " is there as you recruited them, and the original is gone.")
    or (name .. "'s original is back.")
end

-- For that table: everyone recruited in this save, oldest first.
function Clones.Recruits()
  local rows = {}
  for _, record in ipairs(store().List) do
    if not record.Released then
      local where = "In the party"
      if record.Dismissed then
        where = record.Stays and "Left, but still around as you recruited them" or "Left; the original is back"
      end
      rows[#rows + 1] = { clone = guidKey(record.Clone), name = tostring(record.NpcName), where = where,
        original_away = record.OriginalAway == true }
    end
  end
  return rows
end

-- That table asks for the list, or changes one (Client/RecruitsClient.lua).
if BG3AI.Channels ~= nil and BG3AI.Channels.Recruits ~= nil then
  BG3AI.Channels.Recruits:SetRequestHandler(function(data)
    local message = nil
    if type(data) == "table" and data.op == "set" then
      local ok, result, text = pcall(Clones.SetOriginalAway, data.clone, data.away == true)
      message = ok and text or "Something went wrong: " .. tostring(result)
    end
    return { rows = Clones.Recruits(), message = message }
  end)
end

-- =============================================================================
--   THE QUEUE: joins wait until the host is out of fights and conversations
-- =============================================================================
local polling = false
local processQueue

local function schedulePoll(delay)
  if polling then
    return
  end
  polling = true
  wait(delay or QUEUE_POLL_MS, function()
    polling = false
    processQueue("poll")
  end)
end

local function anythingWaiting()
  if #store().Queue > 0 then
    return true
  end
  for _, record in ipairs(clonesOut()) do
    if record.LeaveAfterFight then
      return true
    end
  end
  return false
end

-- What keeps a join from happening now, or nil.
local function joinBlocker(entry, host)
  if host == nil then
    return "no host"
  end
  local who = Clones.Visible(entry.Npc)
  if inCombat(host) or inCombat(who) then
    return "the fight"
  end
  if inDialog(host) or inDialog(who) then
    return "this conversation"
  end
  -- A returning clone waits too: becoming a player again while character
  -- creation is on, it could be taken for the new character.
  if pending ~= nil then
    return "the clone being made"
  end
  if restSystemBusy() then
    return "the Rest System's clone being made"
  end
  return nil
end

processQueue = function(why)
  local s = store()
  -- Clones waiting for a fight to end before they leave.
  for _, record in ipairs(clonesOut()) do
    if record.LeaveAfterFight and not inCombat(record.Clone) and not record.StandingIn then
      dismissClone(record, "after the fight")
    end
  end
  -- A creation that never finished (the screen was closed another way).
  if pending ~= nil and not pending.Finished and nowMs() - (pending.Started or 0) > STALE_CREATION_MS then
    log("queue: " .. tostring(pending.NpcName) .. "'s character creation never finished; forgotten")
    pending = nil
    removePlaceholderAvatar()
  end
  -- Returning clones first (no character creation), then new ones in the
  -- order asked; one that has to wait doesn't hold up the others.
  local host = hostCharacter()
  local order = {}
  for pass = 1, 2 do
    for _, entry in ipairs(s.Queue) do
      local record = recordForNpc(entry.Npc)
      local returning = record ~= nil and record.Dismissed == true
      if (pass == 1) == returning then
        order[#order + 1] = entry
      end
    end
  end
  local function dequeue(entry)
    for i, queued in ipairs(s.Queue) do
      if queued == entry then
        table.remove(s.Queue, i)
        return
      end
    end
  end
  for _, entry in ipairs(order) do
    local npc = entry.Npc
    local record = recordForNpc(npc)
    local gone = not osiTrue("IsCharacter", npc) or isDead(Clones.Visible(npc))
    local already = inDb("DB_Players", npc) or (record ~= nil and not record.Dismissed)
      or (record == nil and restSystemRecord("npc", npc) ~= nil)
    local blocker = nil
    if not gone and not already then
      blocker = joinBlocker(entry, host)
    end
    if gone or already then
      dequeue(entry)
      log("queue: " .. tostring(entry.NpcName) .. " dropped (" .. (gone and "gone or dead" or "in the party already") .. ")")
      if gone then
        notifyHost(tostring(entry.NpcName) .. " can't join any more.")
      end
    elseif blocker ~= nil then
      if entry.Waiting ~= blocker then
        entry.Waiting = blocker
        entry.WaitPolls = 0
        log("queue: " .. tostring(entry.NpcName) .. " waits for " .. blocker)
      end
      entry.WaitPolls = (entry.WaitPolls or 0) + 1
      -- A conversation is announced only once it has lasted a few polls: the
      -- NPC's own spoken agreement keeps them busy for a moment too.
      local message = nil
      if blocker == "the fight" or (blocker == "this conversation" and entry.WaitPolls >= 3) then
        message = tostring(entry.NpcName) .. " will join once " .. blocker .. " is over."
      elseif blocker == "the clone being made" and pending ~= nil then
        message = tostring(entry.NpcName) .. " will join once " .. tostring(pending.NpcName)
          .. "'s clone is made (!bg3ai_clone_cancel if character creation was closed)."
      end
      if message ~= nil and entry.Told ~= blocker then
        entry.Told = blocker
        notifyHost(message)
      end
    else
      dequeue(entry)
      local ok, message
      if record ~= nil and record.Dismissed then
        ok, message = rejoinClone(record, entry.Reason or "join")
      else
        ok, message = startClone(npc, host, entry.Reason or "join")
      end
      log("queue: " .. tostring(entry.NpcName) .. " " .. (ok and "started" or "not started") .. ": " .. tostring(message))
      if not ok then
        notifyHost(tostring(message))
      end
    end
  end
  if anythingWaiting() then
    schedulePoll()
  end
end

-- =============================================================================
--   STANDING IN FOR SCENES
-- =============================================================================
local scheduleSceneCheck
local standBack

-- The NPC on stage where the clone stands, in its own clothes; the clone off
-- stage. Returns ok and why not.
local function standIn(record, why)
  if not cloneIsOut(record) then
    return false, "the NPC is there already"
  end
  if record.StandingIn then
    return true
  end
  local clone, npc = record.Clone, record.Npc
  local name = tostring(record.NpcName)
  if isDead(npc) then
    return false, name .. "'s NPC is dead"
  end
  if not sameLevel(clone, npc) then
    log("scene: " .. name .. " can't stand in (" .. why .. "): the NPC is in another level")
    return false, "the NPC is in another level"
  end
  local host = partyHost(nil, clone)
  if host ~= nil and osiTrue("IsControlled", clone) then
    osiCall("MakePlayerActive", host)
  end
  record.StandingIn = true
  restoreNpcLook(record, "stand in")
  changePlaces(clone, npc)
  belongings("DressOriginal", record)
  record.SceneSeen = false
  record.SceneInstances = {}
  record.SceneGen = (record.SceneGen or 0) + 1
  log("scene: " .. name .. " stands in for the clone (" .. why .. ") at " .. positionOf(npc))
  scheduleSceneCheck(record, record.SceneGen, SCENE_FIRST_CHECK_MS)
  return true
end

-- The clone back where the NPC stands, the NPC off stage. If the scene left
-- the NPC dead, or fighting the party, the clone leaves the party instead, and
-- what it had from the party goes to the player.
standBack = function(record, why)
  if record == nil or not record.StandingIn then
    return
  end
  local clone, npc = record.Clone, record.Npc
  local name = tostring(record.NpcName)
  local host = partyHost(nil, clone)
  local turned = inCombat(npc) and host ~= nil and osiTrue("IsEnemy", npc, host)
  if isDead(npc) or turned then
    record.StandingIn, record.Stays = nil, nil
    if not record.Dismissed then
      takeOutOfParty(record, host)
      notifyHost(name .. " is no longer with you.")
    end
    record.Dismissed = true
    log("scene over (" .. why .. "): " .. name .. (turned and " turned on the party" or " died") .. "; the clone doesn't come back")
    belongings("GiveBack", record, "scene over")
    belongings("HandOver", record, host, "scene over")
    return
  end
  if inCombat(npc) then
    log("scene over (" .. why .. "): " .. name .. " is in a fight; the clone comes back after it")
    scheduleSceneCheck(record, record.SceneGen, SCENE_CHECK_MS)
    return
  end
  record.StandingIn = nil
  stripCloneLook(record, "scene over")
  changePlaces(npc, clone)
  if record.Dismissed then
    standAlone(record)
  else
    osiCall("SetHasDialog", clone, 1)
  end
  setName(clone, record.NpcName)
  belongings("Take", record, "scene over")
  log("scene over (" .. why .. "): " .. name .. "'s clone is back at " .. positionOf(clone))
end

-- While the NPC stands in: once it is in no dialog any more, the clone comes
-- back. The first check also ends a stand-in no conversation came of.
scheduleSceneCheck = function(record, gen, delay)
  wait(delay, function()
    if not record.StandingIn or record.SceneGen ~= gen then
      return
    end
    if inDialog(record.Npc) then
      scheduleSceneCheck(record, gen, SCENE_CHECK_MS)
      return
    end
    standBack(record, record.SceneSeen and "conversation over" or "no conversation started")
  end)
end

local function sceneMaybeOver(record, why)
  local gen = record.SceneGen
  wait(SCENE_BACK_DELAY_MS, function()
    if not record.StandingIn or record.SceneGen ~= gen or inDialog(record.Npc) then
      return
    end
    standBack(record, why)
  end)
end

-- The NPC's own dialog with the player who clicked the clone: the game's own
-- choice, as a click on the NPC makes it (QRY_SelectAndStartDialog). If no
-- conversation has started a moment later, the NPC's own dialog
-- (DB_Dialogs, as the game files it) through the game's QRY_StartDialog.
local function npcDialog(npc)
  for _, row in ipairs(dbRows("DB_Dialogs", npc, nil)) do
    if row[2] ~= nil then
      return row[2]
    end
  end
  for _, row in ipairs(dbRows("DB_Internal_Dialogs", npc, nil, nil, 1)) do
    if row[2] ~= nil then
      return row[2]
    end
  end
  return nil
end

local function startNpcDialog(record, player)
  if not record.StandingIn then
    return
  end
  local npc, gen = record.Npc, record.SceneGen
  local ok, result = pcall(function() return Osi.QRY_SelectAndStartDialog(npc, player) end)
  log("scene: QRY_SelectAndStartDialog(" .. tostring(npc) .. ", " .. tostring(player) .. ") ok=" .. tostring(ok)
    .. " result=" .. tostring(result))
  wait(1500, function()
    if not record.StandingIn or record.SceneGen ~= gen or record.SceneSeen or inDialog(npc) then
      return
    end
    local dialog = npcDialog(npc)
    if dialog == nil then
      log("scene: no conversation started and no dialog of " .. tostring(record.NpcName) .. " found")
      return
    end
    local okQuery, started = pcall(function() return Osi.QRY_StartDialog(dialog, npc, player) end)
    log("scene: no conversation started; QRY_StartDialog(" .. tostring(dialog) .. ") ok=" .. tostring(okQuery)
      .. " result=" .. tostring(started))
    if okQuery then
      return
    end
    local okStart, success, instance = pcall(function()
      return Osi.StartDialog_Internal(dialog, 1, npc, player, NULL_GUID, NULL_GUID, NULL_GUID, NULL_GUID, 0)
    end)
    log("scene: StartDialog_Internal(" .. tostring(dialog) .. ") ok=" .. tostring(okStart) .. " success="
      .. tostring(success) .. " instance=" .. tostring(instance))
  end)
end

local brushIndex = 0
local function brushOff(target, clone)
  log("brush-off: " .. displayName(target) .. " won't talk to " .. displayName(clone))
  if not setting("brushOff") then
    return
  end
  local lines = getConfig().CloneBrushOffLines
  if type(lines) ~= "table" or #lines == 0 then
    lines = DEFAULT_BRUSH_OFF_LINES
  end
  brushIndex = brushIndex % #lines + 1
  local line = tostring(lines[brushIndex])
  if BG3AI.Speech ~= nil and BG3AI.Speech.Enqueue ~= nil then
    local ok, err = pcall(BG3AI.Speech.Enqueue, target, line, {
      speaker_guid = target, skip_detection_hooks = true, allow_duplicate = true,
    })
    if not ok then
      log("brush-off: speech failed: " .. tostring(err))
    end
  end
end

-- A character marked as about to start a dialog can't be put in another
-- (QRY_SpeakerIsAvailableForDialogSlot). Returns the GUID when this added
-- the mark, nil when it was there already.
local function reserve(guid)
  if inDb("DB_DialogStart_SpeakerReserved", guid) then
    return nil
  end
  local ok = pcall(function() Osi.DB_DialogStart_SpeakerReserved(guid) end)
  return ok and guid or nil
end

local function unreserve(guid)
  if guid ~= nil then
    pcall(function() Osi.DB_DialogStart_SpeakerReserved:Delete(guid) end)
  end
end

-- A click being handled (DialogStartRequested before -> after).
local click = nil
-- After a brush-off: a conversation that opens anyway with the clone or the
-- person it clicked is closed again ({Clone, Target, Until}). The reserve
-- mark only stops it when the game lists the clicking player as a speaker.
local brushGuard = nil

local function onClickBefore(target, player)
  click = nil
  if isNull(target) or isNull(player) or sameGuid(target, player) then
    return
  end
  local byClone = recordForClone(player)
  if inUse(byClone) and not byClone.StandingIn then
    if not osiTrue("IsCharacter", target) or isDead(target) or inCombat(player) then
      return
    end
    click = { Kind = "brush_off", Target = target, Player = player, Reserved = reserve(player) }
  else
    local clicked = recordForClone(target)
    if not cloneIsOut(clicked) or clicked.StandingIn or not setting("standIn") then
      return
    end
    if inCombat(target) or inCombat(player) or isDead(clicked.Npc) or not sameLevel(clicked.Clone, clicked.Npc) then
      return
    end
    click = { Kind = "talk", Record = clicked, Target = target, Player = player, Reserved = reserve(target) }
  end
  -- Never left reserved, even if the after-listener doesn't come.
  local state = click
  wait(1000, function()
    if not state.Done then
      state.Done = true
      unreserve(state.Reserved)
      if click == state then
        click = nil
      end
    end
  end)
end

local function onClickAfter(target, player)
  local state = click
  click = nil
  if state == nil or state.Done or not sameGuid(state.Target, target) or not sameGuid(state.Player, player) then
    return
  end
  state.Done = true
  unreserve(state.Reserved)
  if state.Kind == "brush_off" then
    brushGuard = { Clone = state.Player, Target = state.Target, Until = nowMs() + 3000 }
    -- A moment later, so a conversation that opens anyway is stopped before
    -- the line (stopping it by the clicked person would stop the line too).
    wait(400, function() brushOff(state.Target, state.Player) end)
    return
  end
  local ok = standIn(state.Record, "talked to")
  if ok then
    wait(SCENE_START_DELAY_MS, function() startNpcDialog(state.Record, state.Player) end)
  end
end

-- The game is about to open an interactive dialog with this speaker
-- (PROC_StartDialog_SaveControlledPlayer, see the header).
local function onDialogAboutToStart(dialog, speaker)
  if isNull(speaker) then
    return
  end
  local record = recordForNpc(speaker)
  if not cloneIsOut(record) or record.StandingIn then
    return
  end
  if not setting("standIn") then
    return
  end
  if inCombat(record.Clone) then
    log("scene: not during a fight; " .. tostring(record.NpcName) .. " doesn't stand in for " .. tostring(dialog))
    return
  end
  standIn(record, "game dialog " .. tostring(dialog))
end

-- =============================================================================
--   AFTER A LOAD
-- =============================================================================
local function afterLoad()
  for _, record in ipairs(store().List) do
    if not record.Released and not cloneIsOut(record) and belongings("Unreturned", record) then
      belongings("GiveBack", record, "after load")
    end
  end
  for _, record in ipairs(clonesOut()) do
    if record.StandingIn then
      -- Saved mid-scene: the clone back first.
      record.SceneGen = (record.SceneGen or 0) + 1
      standBack(record, "after load")
    end
    if not record.StandingIn then
      setName(record.Clone, record.NpcName)
      stripCloneLook(record, "after load")
      giveCloneClothes(record, "after load", true)
      osiCall("SetHasDialog", record.Clone, 1)
      belongings("Take", record, "after load", { tell = true })
    end
  end
  if anythingWaiting() then
    processQueue("after load")
  end
end

-- =============================================================================
--   FOR ACTIONSERVICE (join_party, leave_party)
-- =============================================================================

-- Whether npc joins the game's own way (companions and hirelings).
local function hasOwnJoin(npc)
  if #dbRows("DB_OriginInPartyDialog", npc, nil) > 0 then
    return true
  end
  if #dbRows("DB_GLO_PartyMembers_InPartyDialog", npc, nil) > 0 then
    return true
  end
  if #dbRows("DB_GLO_PartyMembers_DefaultFaction", npc, nil) > 0 then
    return true
  end
  return inDb("DB_Origins", npc)
end

-- join_party for npc. Returns nil when the clone way doesn't apply (the
-- caller joins the old way), else ok and a table for the action result.
function Clones.Join(npc, options)
  options = options or {}
  local reason = tostring(options.reason or "join_party")
  if npc == nil or npc == "" then
    return nil
  end
  local record = recordForNpc(npc) or recordForClone(npc)
  if record ~= nil then
    if not record.Dismissed then
      return false, { error = "actor_already_in_party", clone_guid = record.Clone }
    end
    -- The queue goes by the NPC; a clone that stayed itself is asked directly.
    npc = record.Npc
  else
    local rest = restSystemRecord("npc", npc) or restSystemRecord("clone", npc)
    if rest ~= nil then
      if not rest.Dismissed then
        return false, { error = "actor_already_in_party", clone_guid = rest.Clone }
      end
      local api = restSystem()
      local called, ok, message = pcall(api.rejoin, rest)
      log("join: " .. tostring(rest.NpcName) .. " is a Rest System clone; its rejoin ok=" .. tostring(called and ok)
        .. " " .. tostring(message))
      if called and ok then
        return true, { method = "rest_system_rejoin", message = tostring(message) }
      end
      return false, { error = "rest_system_rejoin_failed", message = tostring(message) }
    end
    if not setting("enabled") then
      return nil
    end
    if not osiTrue("IsCharacter", npc) or hasOwnJoin(npc) then
      return nil
    end
    if osiTrue("IsSummon", npc) or osiTrue("IsPartyFollower", npc) then
      return nil
    end
    if isDead(npc) then
      return false, { error = "actor_dead" }
    end
  end
  local s = store()
  local name = record ~= nil and tostring(record.NpcName) or displayName(npc)
  if pending ~= nil and sameGuid(pending.Npc, npc) then
    return true, { method = "npc_clone", clone_status = "character_creation_open", message = name .. " is joining now." }
  end
  local queued = false
  for _, entry in ipairs(s.Queue) do
    if sameGuid(entry.Npc, npc) then
      queued = true
    end
  end
  if not queued then
    table.insert(s.Queue, { Npc = npc, NpcName = name, Kind = record ~= nil and "rejoin" or "create", Reason = reason })
  end
  log("join: " .. name .. " queued (" .. (record ~= nil and "their clone comes back" or "new clone") .. ", " .. reason .. ")")
  if record ~= nil then
    processQueue("join request")
  else
    schedulePoll(FIRST_START_DELAY_MS)
  end
  local status = "waiting"
  if pending ~= nil and sameGuid(pending.Npc, npc) then
    status = "character_creation_open"
  elseif record ~= nil and not record.Dismissed then
    status = "rejoined"
  end
  return true, {
    method = record ~= nil and "npc_clone_rejoin" or "npc_clone",
    clone_status = status,
    message = record ~= nil and (name .. " is coming back to the party.")
      or (name .. " is joining: character creation opens for their clone."),
  }
end

-- leave_party for a clone (or its NPC). Returns nil when guid isn't one.
function Clones.Leave(guid, options)
  options = options or {}
  local reason = tostring(options.reason or "leave_party")
  local record = recordForClone(guid) or recordForNpc(guid)
  if record ~= nil then
    if record.Dismissed then
      return false, { error = "actor_not_in_party" }
    end
    if inCombat(record.Clone) and not record.StandingIn then
      record.LeaveAfterFight = true
      notifyHost(tostring(record.NpcName) .. " will leave once the fight is over.")
      schedulePoll()
      return true, { method = "npc_clone_dismiss", clone_status = "after_the_fight",
        message = tostring(record.NpcName) .. " leaves once the fight is over." }
    end
    local ok, message = dismissClone(record, reason)
    if ok then
      return true, { method = "npc_clone_dismiss", clone_status = "left", message = message }
    end
    return false, { error = "clone_dismiss_failed", message = message }
  end
  local rest = restSystemRecord("clone", guid) or restSystemRecord("npc", guid)
  if rest ~= nil and not rest.Dismissed then
    local api = restSystem()
    local called, ok, message = pcall(api.dismiss, rest)
    log("leave: " .. tostring(rest.NpcName) .. " is a Rest System clone; its dismiss ok=" .. tostring(called and ok)
      .. " " .. tostring(message))
    if called and ok then
      return true, { method = "rest_system_dismiss", message = tostring(message) }
    end
    return false, { error = "rest_system_dismiss_failed", message = tostring(message) }
  end
  return nil
end

Clones.IsClone = function(guid) return recordForClone(guid) ~= nil end
Clones.CloneIsOut = cloneIsOut
Clones.Log = log
Clones.Notify = notifyHost
Clones.RecordForNpc = recordForNpc
Clones.RecordForClone = recordForClone
Clones.Busy = function() return pending ~= nil, pending ~= nil and pending.NpcName or nil end
Clones.Status = function() return store(), pending end
Clones.Lists = LISTS

-- =============================================================================
--   EVENTS
-- =============================================================================
local function listen(name, arity, when, handler)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(name, arity, when, function(...)
      local args = { ... }
      local n = select("#", ...)
      local unpackArgs = table.unpack or unpack
      runSafely(name, function() handler(unpackArgs(args, 1, n)) end)
    end)
  end)
  if not ok then
    log("could not listen to " .. name .. ": " .. tostring(err))
  end
  return ok
end

listen("CharacterCreationFinished", 0, "before", function()
  if pending == nil then
    return
  end
  pending.Finished = true
  log("character creation finished")
  if pending.Candidate ~= nil then
    beginClone(pending.Candidate, pending.CandidateHow)
  end
  local p = pending
  wait(FIND_TIMEOUT_MS, function()
    if pending ~= p or p.Clone ~= nil then
      return
    end
    local found = {}
    pcall(function()
      for _, entity in pairs(Ext.Entity.GetAllEntitiesWithComponent("ServerCharacter")) do
        local guid = nil
        pcall(function() guid = entity.Uuid.EntityUuid end)
        if guid ~= nil and not p.Snapshot[guidKey(guid)] and osiTrue("IsPlayer", guid) then
          found[#found + 1] = tostring(guid)
        end
      end
    end)
    log("no new character found " .. math.floor(FIND_TIMEOUT_MS / 1000) .. " s after character creation; players not there before: "
      .. (#found > 0 and table.concat(found, ", ") or "none") .. ". Use !bg3ai_clone_pick <guid>.")
    notifyHost("The clone wasn't found: !bg3ai_clone_pick <guid> (see bg3ai_npc_clones.log).")
  end)
end)

listen("CharacterSelectedForUser", 2, "after", function(character, _)
  consider(character, "CharacterSelectedForUser")
end)
listen("CharacterMadePlayer", 1, "after", function(character)
  consider(character, "CharacterMadePlayer")
end)
-- Activated: a character was put in the world. While a clone is being made,
-- everyone who turns up is remembered, so the new character counts as placed
-- even if this came before it was recognised.
listen("Activated", 1, "after", function(object)
  local p = pending
  if p == nil or object == nil then
    return
  end
  p.Seen[guidKey(object)] = true
  if p.Clone ~= nil then
    if sameGuid(object, p.Clone) then
      markActivated(p)
    end
    return
  end
  consider(object, "Activated")
end)

-- A new clone's look items, put on as they arrive.
listen("TemplateAddedTo", 4, "after", function(template, item, holder, _)
  local key = guidKey(holder)
  local window = key ~= nil and equipWindows[key] or nil
  if window == nil then
    return
  end
  if nowMs() > window.Until then
    equipWindows[key] = nil
    return
  end
  if not isLookItem(template, item) then
    return
  end
  wait(200, function()
    local ok, err = osiCall("Equip", holder, item, 1, 0, 0)
    if ok then
      window.Record.ClothesWorn = (window.Record.ClothesWorn or 0) + 1
    end
    log("clothes: " .. tostring(window.Record.NpcName) .. "'s clone put on " .. tostring(item) .. " ok=" .. tostring(ok)
      .. (ok and "" or (" error=" .. tostring(err))))
  end)
end)

-- Scenes.
local hooked = listen("PROC_StartDialog_SaveControlledPlayer", 2, "before", onDialogAboutToStart)
log("game dialogs " .. (hooked and "are" or "are NOT") .. " watched for clones' NPCs (PROC_StartDialog_SaveControlledPlayer)")
listen("DialogStartRequested", 2, "before", onClickBefore)
listen("DialogStartRequested", 2, "after", onClickAfter)
-- The brush-off's fallback: an interactive dialog that opened anyway with
-- the clone or the person it clicked is stopped.
listen("DialogStarted", 2, "after", function(dialog, instance)
  local guard = brushGuard
  if guard == nil then
    return
  end
  if nowMs() > guard.Until then
    brushGuard = nil
    return
  end
  if osiQuery("DialogIsAutomated", dialog) == 1 then
    return
  end
  if BG3AI.Speech ~= nil then
    for _, check in ipairs({ { BG3AI.Speech.IsGeneratedDialogResource, dialog }, { BG3AI.Speech.IsGeneratedDialogInstance, instance } }) do
      if check[1] ~= nil then
        local okCheck, generated = pcall(check[1], check[2])
        if okCheck and generated then
          return
        end
      end
    end
  end
  local byClone, byTarget = false, false
  local players = tonumber(osiQuery("DialogGetNumberOfInvolvedPlayers", instance)) or 0
  for index = 1, players do
    if sameGuid(osiQuery("DialogGetInvolvedPlayer", instance, index), guard.Clone) then
      byClone = true
    end
  end
  local npcs = tonumber(osiQuery("DialogGetNumberOfInvolvedNPCs", instance)) or 0
  for index = 1, npcs do
    if sameGuid(osiQuery("DialogGetInvolvedNPC", instance, index), guard.Target) then
      byTarget = true
    end
  end
  if not byClone and not byTarget then
    return
  end
  brushGuard = nil
  osiCall("DialogRequestStop", byClone and guard.Clone or guard.Target)
  log("brush-off: " .. tostring(dialog) .. " opened anyway; stopped")
end)
listen("DialogActorJoined", 4, "after", function(_, instance, actor, _)
  local record = recordForNpc(actor)
  if record == nil or not record.StandingIn then
    return
  end
  record.SceneInstances = record.SceneInstances or {}
  record.SceneInstances[tostring(instance)] = true
  record.SceneSeen = true
end)
listen("DialogActorLeft", 4, "after", function(_, instance, actor, _)
  local record = recordForNpc(actor)
  if record == nil or not record.StandingIn then
    return
  end
  if record.SceneInstances ~= nil then
    record.SceneInstances[tostring(instance)] = nil
  end
  sceneMaybeOver(record, "left the conversation")
end)
listen("DialogEnded", 2, "after", function(_, instance)
  for _, record in ipairs(clonesOut()) do
    if record.StandingIn and record.SceneInstances ~= nil and record.SceneInstances[tostring(instance)] then
      record.SceneInstances[tostring(instance)] = nil
      sceneMaybeOver(record, "conversation ended")
    end
  end
end)

listen("CombatEnded", 1, "after", function(_)
  if anythingWaiting() then
    schedulePoll(1000)
  end
end)

listen("SavegameLoaded", 0, "after", function()
  wait(STRIP_AFTER_LOAD_MS, afterLoad)
end)

if Ext.Events ~= nil and Ext.Events.SessionLoaded ~= nil then
  Ext.Events.SessionLoaded:Subscribe(function()
    pending = nil
    polling = false
    -- The clones' looks, stripped again before anyone is drawn.
    runSafely("clone looks at session load", function()
      local api = nudityApi()
      if api == nil or type(api.StripLookResource) ~= "function" then
        return
      end
      local done = {}
      for _, record in ipairs(clonesOut()) do
        if record.NpcVisual ~= nil and not record.StandingIn and not done[record.NpcVisual] then
          done[record.NpcVisual] = true
          api.StripLookResource(record.NpcVisual, { Genital = record.GenitalVisual })
        end
      end
    end)
  end)
end

-- =============================================================================
--   CONSOLE
-- =============================================================================
local function command(name, handler)
  if Ext == nil or Ext.RegisterConsoleCommand == nil then
    return
  end
  Ext.RegisterConsoleCommand(name, function(_, ...)
    local args = { ... }
    runSafely(name, function() handler(table.unpack(args)) end)
  end)
end

local function joinedArgs(...)
  local parts = {}
  for _, part in ipairs({ ... }) do
    if part ~= nil and tostring(part) ~= "" then
      parts[#parts + 1] = tostring(part)
    end
  end
  return table.concat(parts, " ")
end

-- n (from !bg3ai_clone_status) | GUID of the clone or its NPC | the NPC's
-- name (any case, the start will do: the newest clone of that NPC)
local function resolveRecord(arg)
  if arg == nil or arg == "" then
    return nil
  end
  local list = store().List
  local index = tonumber(arg)
  if index ~= nil then
    return list[index]
  end
  for _, record in ipairs(list) do
    if sameGuid(record.Clone, arg) or sameGuid(record.Npc, arg) then
      return record
    end
  end
  local wanted = string.lower(arg)
  for i = #list, 1, -1 do
    local record = list[i]
    local name = string.lower(tostring(record.NpcName))
    if not record.Released and (name == wanted or string.sub(name, 1, #wanted) == wanted) then
      return record
    end
  end
  return nil
end

local function say(message)
  log(message)
  notifyHost(message)
end

command("bg3ai_clone_start", function(...)
  local arg = joinedArgs(...)
  local npc = resolveNpc(arg)
  if npc == nil then
    say("Clone: usage: !bg3ai_clone_start <name|nearest|guid> (someone within " .. NAME_SEARCH_METERS .. " m).")
    return
  end
  local ok, info = Clones.Join(npc, { reason = "console" })
  if ok == nil then
    say("Clone: " .. displayName(npc) .. " joins the game's own way (a companion), or clones are off in MCM.")
    return
  end
  say("Clone: " .. tostring(info and (info.message or info.error) or ok))
end)

command("bg3ai_clone_pick", function(guid)
  if pending == nil then
    say("Clone: no clone is being made.")
    return
  end
  if guid == nil or not osiTrue("IsCharacter", guid) then
    say("Clone: usage: !bg3ai_clone_pick <guid of the new character>.")
    return
  end
  pending.Finished = true
  pending.Seen[guidKey(guid)] = true
  beginClone(guid, "picked by hand")
end)

command("bg3ai_clone_cancel", function()
  local s = store()
  local forgot = {}
  if pending ~= nil then
    forgot[#forgot + 1] = tostring(pending.NpcName) .. " (being made)"
    pending = nil
    removePlaceholderAvatar()
  end
  for _, entry in ipairs(s.Queue) do
    forgot[#forgot + 1] = tostring(entry.NpcName) .. " (waiting)"
  end
  s.Queue = {}
  say("Clone: " .. (#forgot > 0 and ("forgot " .. table.concat(forgot, ", ")) or "nothing to forget") .. ".")
end)

command("bg3ai_clone_status", function()
  local s = store()
  log("look rule: " .. s.LookRule .. " (" .. LOOK_RULES[s.LookRule] .. "); lists loaded: " .. #LISTS.flags .. " flags, "
    .. #LISTS.tags .. " tags, " .. #LISTS.passives .. " passives, " .. #LISTS.statuses .. " statuses; ImmersiveNudity: "
    .. tostring(BG3AI.Nudity ~= nil and BG3AI.Nudity.Owner ~= nil and BG3AI.Nudity.Owner() or "?")
    .. "; clones on=" .. tostring(setting("enabled")) .. ", stand-in on=" .. tostring(setting("standIn"))
    .. ", brush-off line on=" .. tostring(setting("brushOff")))
  if pending ~= nil then
    log("being made: clone of " .. tostring(pending.Npc) .. " (" .. tostring(pending.NpcName) .. "; creation finished="
      .. tostring(pending.Finished) .. ", new character=" .. tostring(pending.Clone or pending.Candidate) .. ")")
  end
  for i, entry in ipairs(s.Queue) do
    log("waiting #" .. i .. ": " .. tostring(entry.NpcName) .. " (" .. tostring(entry.Kind) .. ", " .. tostring(entry.Reason) .. ")")
  end
  if #s.List == 0 then
    log("no clones yet")
  end
  for i, record in ipairs(s.List) do
    log(string.format("#%d %s: clone %s of %s%s", i, tostring(record.NpcName), tostring(record.Clone), tostring(record.Npc),
      (record.Released and ", RELEASED" or (record.Stays and ", LEFT THE PARTY (still there itself; the NPC stays hidden)"
        or (record.Dismissed and ", LEFT THE PARTY (hidden; the NPC is back)" or "")))
        .. (record.StandingIn and ", THE NPC STANDS IN" or "")
        .. (record.OriginalAway and ", original stays away" or "")))
    log("   clone " .. partyLine(record.Clone) .. ", level " .. tostring(osiQuery("GetLevel", record.Clone))
      .. ", look rule " .. tostring(record.Rule) .. (record.LeaveAfterFight and ", leaves after the fight" or ""))
    local host = partyHost(nil, record.Clone)
    local dist = host ~= nil and osiQuery("GetDistanceTo", record.Clone, host) or nil
    log("   at " .. positionOf(record.Clone) .. ", " .. (type(dist) == "number" and string.format("%.1f m", dist) or "? m")
      .. " from " .. tostring(host) .. (osiTrue("IsControlled", record.Clone) and ", controlled" or ""))
    log("   clothes: stripped=" .. tostring(record.Stripped == true) .. ", items given=" .. tostring(record.ClothesGiven == true)
      .. " (" .. tostring(record.ClothesMade or 0) .. ", worn " .. tostring(record.ClothesWorn or 0) .. "), genital "
      .. tostring(record.GenitalVisual or "none") .. ", NPC look " .. tostring(record.NpcVisual))
    log("   belongings: " .. tostring(belongings("Describe", record)))
    log("   NPC onStage=" .. tostring(osiQuery("IsOnStage", record.Npc)) .. "; copied "
      .. tostring(record.Copied and record.Copied.Flags) .. " flags, " .. tostring(record.Copied and record.Copied.Tags)
      .. " tags, " .. tostring(record.Copied and record.Copied.Passives) .. " passives, "
      .. tostring(record.Copied and record.Copied.Statuses) .. " statuses")
  end
  notifyHost("Clone status is in the console and bg3ai_npc_clones.log.")
end)

command("bg3ai_clone_dismiss", function(...)
  local record = resolveRecord(joinedArgs(...))
  if record == nil or record.Released then
    say("Clone: usage: !bg3ai_clone_dismiss <n|name> (a clone from !bg3ai_clone_status).")
    return
  end
  local ok, message = dismissClone(record, "console")
  if not ok then
    say("Clone: " .. tostring(message))
  end
end)

command("bg3ai_clone_rejoin", function(...)
  local record = resolveRecord(joinedArgs(...))
  if record == nil or record.Released then
    say("Clone: usage: !bg3ai_clone_rejoin <n|name> (a clone that left, from !bg3ai_clone_status).")
    return
  end
  local ok, message = rejoinClone(record, "console")
  if not ok then
    say("Clone: " .. tostring(message))
  end
end)

command("bg3ai_clone_scene", function(arg, which)
  local record = resolveRecord(arg)
  if not cloneIsOut(record) then
    say("Clone: usage: !bg3ai_clone_scene <n|name> [in|out] (a clone whose NPC is hidden).")
    return
  end
  which = string.lower(tostring(which or (record.StandingIn and "out" or "in")))
  if which == "out" then
    record.SceneGen = (record.SceneGen or 0) + 1
    standBack(record, "console")
    return
  end
  local ok, why = standIn(record, "console")
  if not ok then
    say("Clone: " .. tostring(record.NpcName) .. " can't stand in: " .. tostring(why))
  end
end)

command("bg3ai_clone_bring", function(...)
  local record = resolveRecord(joinedArgs(...))
  if not inUse(record) then
    say("Clone: usage: !bg3ai_clone_bring <n|name> (a clone in the party).")
    return
  end
  local host = partyHost(nil, record.Clone)
  if host == nil then
    say("Clone: no host character.")
    return
  end
  osiCall("TeleportTo", record.Clone, host, "", 1, 1, 1, 1, 1)
  log("bring: " .. tostring(record.Clone) .. " from " .. positionOf(record.Clone) .. " to " .. tostring(host) .. " at " .. positionOf(host))
  keepNearHost(record.Clone, host, 1)
end)

command("bg3ai_clone_strip", function(...)
  local record = resolveRecord(joinedArgs(...))
  if not cloneIsOut(record) then
    say("Clone: usage: !bg3ai_clone_strip <n|name> (a clone whose NPC is hidden).")
    return
  end
  local ok = stripCloneLook(record, "console")
  giveCloneClothes(record, "console", true)
  say("Clone: " .. tostring(record.NpcName) .. "'s clone " .. (ok and "stripped" or "not stripped; see bg3ai_npc_clones.log") .. ".")
end)

command("bg3ai_clone_look", function(arg, ruleName)
  local record = resolveRecord(arg)
  ruleName = ruleName ~= nil and string.lower(tostring(ruleName)) or nil
  if not cloneIsOut(record) or (ruleName ~= nil and LOOK_RULES[ruleName] == nil) then
    say("Clone: usage: !bg3ai_clone_look <n|name> [ours|disguise] (a clone whose NPC is hidden).")
    return
  end
  if ruleName ~= nil then
    store().LookRule = ruleName
  end
  local name = store().LookRule
  local okRemove = osiCall("RemoveTransforms", record.Clone)
  log("look again: RemoveTransforms(" .. tostring(record.Clone) .. ") ok=" .. tostring(okRemove) .. ", then the " .. name .. " rule")
  wait(500, function()
    applyLook(record.Clone, record.Npc, name, "again")
    record.Rule = name
    setName(record.Clone, record.NpcName)
  end)
end)

command("bg3ai_clone_things", function(...)
  local record = resolveRecord(joinedArgs(...))
  if not cloneIsOut(record) or record.StandingIn then
    say("Clone: usage: !bg3ai_clone_things <n|name> (a clone whose NPC is hidden).")
    return
  end
  belongings("Take", record, "console", { again = true, tell = true })
end)

command("bg3ai_clone_original", function(arg, which)
  local record = resolveRecord(arg)
  if record == nil or record.Released or (which ~= nil and which ~= "away" and which ~= "back") then
    say("Clone: usage: !bg3ai_clone_original <n|name> [away|back] (a clone from !bg3ai_clone_status).")
    return
  end
  local away = which == "away" or (which == nil and record.OriginalAway ~= true)
  local _, message = Clones.SetOriginalAway(record.Clone, away)
  say("Clone: " .. tostring(message))
end)

command("bg3ai_clone_undo", function(...)
  local record = resolveRecord(joinedArgs(...))
  if record == nil or record.Released then
    say("Clone: usage: !bg3ai_clone_undo <n|name> (a clone from !bg3ai_clone_status).")
    return
  end
  undoClone(record)
  say("Clone: " .. tostring(record.NpcName) .. "'s clone is gone; " .. tostring(record.NpcName) .. " is back.")
end)

log("loaded: " .. #LISTS.flags .. " flags, " .. #LISTS.tags .. " tags, " .. #LISTS.passives .. " passives, "
  .. #LISTS.statuses .. " statuses to copy")
