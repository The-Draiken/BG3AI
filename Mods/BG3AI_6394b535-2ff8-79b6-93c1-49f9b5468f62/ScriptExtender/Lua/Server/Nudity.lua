-- Nudity.lua
--
-- ImmersiveNudity_SE_Patch, built into BG3AI for the NPC clones
-- (NpcCloneService.lua), the way apcs_RestSystem has it built in.
--
-- The script is the standalone's own, byte-identical:
-- Server/ImmersiveNudity/ImmersiveNuditySEPatch.lua here,
-- Shared/ImmersiveNudity/ImmersiveNuditySEPatch.lua in apcs_RestSystem.
-- Copy fixes across as the whole file. This file only sets IMNSEP_HOST (the
-- script's TWO HOMES block explains it) and decides whether it runs:
--
--   * Only one copy runs. apcs_RestSystem and ImmersiveNudity_SE_Patch each
--     run their own, so with either of them installed this copy is not
--     loaded and the clones use theirs (Mods.IMNSEP.IMNSEP, where both put
--     it). Two copies would hand out the same look-item templates (the 480
--     in RootTemplates/IMNSEP_Look.lsf.lsx, the same ids in all three mods)
--     for different outfits.
--   * Alone, this copy is put at Mods.IMNSEP.IMNSEP (for Damage_Destruction
--     and the clones), and MCM BG3AI > Party > "Strip the dead and looted"
--     decides its dead/looted features (on by default). The clones' looks
--     are stripped either way.
--   * Which look-item template shows which outfit (the "claims") is kept in
--     the PersistentVars of the copy that made it. While another mod's copy
--     runs, BG3AI keeps a copy of those claims in its own PersistentVars,
--     and claims BG3AI's own copy made earlier are handed to it once. So a
--     clone's clothes keep their look when the Rest System or the standalone
--     is added or removed mid-save.
--   * The look-item templates have no stats of their own (since 2026-12-23),
--     so loot and cheat-menu mods don't hand out unused ones. A copy of the
--     script from before that date needs help with cloaks then:
--     Nudity.CloakStatsForOlderCopy.
--
-- Data shipped for it: Public/BG3AI_.../RootTemplates/IMNSEP_Look.lsf.lsx
-- (the look-item templates, the same ids) and
-- Stats/Generated/Data/ImmersiveNudity_Status_BOOST.txt (INSP_STRIPPED_VISUALS).

BG3AI = BG3AI or {}
BG3AI.Nudity = BG3AI.Nudity or {}
PersistentVars = PersistentVars or {}

local Nudity = BG3AI.Nudity

local REST_SYSTEM_UUID = "645184c2-5240-164d-408f-919df0888e6d"
local STANDALONE_UUID = "21dad3fb-2a36-0547-464c-3020e46b2a2a"
local REST_SYSTEM_MOD_TABLES = { "apcs_RestSystem_645184c2-5240-164d-408f-919df0888e6d", "apcs_RestSystem" }
local STANDALONE_MOD_TABLE = "IMNSEP"
local SETTING_ID = "strip_the_dead_and_looted"
local LOG_PREFIX = "[BG3AI nudity]"

local function say(message)
  _P(LOG_PREFIX .. " " .. tostring(message))
end

local function modLoaded(uuid)
  local ok, loaded = pcall(function() return Ext.Mod.IsModLoaded(uuid) end)
  return ok and loaded == true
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
        local current = Mods.BG3MCM.MCMAPI:GetSettingValue(settingId, (BG3AI.Config or {}).ModuleUUID)
        if current ~= nil then
          value, found = current, true
        end
      end
    end)
  end
  return value, found
end

local function copyTable(value)
  if type(value) ~= "table" then
    return value
  end
  local out = {}
  for key, item in pairs(value) do
    out[key] = copyTable(item)
  end
  return out
end

local function countKeys(list)
  local count = 0
  for _ in pairs(type(list) == "table" and list or {}) do
    count = count + 1
  end
  return count
end

local function modTable(name)
  local found = nil
  pcall(function()
    if Mods ~= nil then
      found = Mods[name]
    end
  end)
  return type(found) == "table" and found or nil
end

Nudity.RestSystemLoaded = modLoaded(REST_SYSTEM_UUID)
Nudity.StandaloneLoaded = modLoaded(STANDALONE_UUID)
Nudity.Active = not Nudity.RestSystemLoaded and not Nudity.StandaloneLoaded
Nudity.Loaded = false

function Nudity.LootFeaturesOn()
  local value, found = mcmSetting(SETTING_ID)
  if found then
    return value == true
  end
  return (BG3AI.Config or {}).StripTheDeadAndLooted ~= false
end

-- The ImmersiveNudity copy the clones use: BG3AI's own, or the one the Rest
-- System or the standalone runs. nil when none could be found.
function Nudity.Api()
  if Nudity.Active then
    return type(IMNSEP) == "table" and IMNSEP or nil
  end
  local api = nil
  pcall(function()
    local published = modTable("IMNSEP")
    if published ~= nil and type(published.IMNSEP) == "table" then
      api = published.IMNSEP
    end
  end)
  if api == nil then
    for _, name in ipairs(REST_SYSTEM_MOD_TABLES) do
      local mod = modTable(name)
      if api == nil and mod ~= nil and type(mod.IMNSEP) == "table" then
        api = mod.IMNSEP
      end
    end
  end
  return api
end

-- Who runs the copy in use: "BG3AI", "ImmersiveNudity_SE_Patch",
-- "apcs_RestSystem" or "none".
function Nudity.Owner()
  if Nudity.Active then
    return Nudity.Loaded and "BG3AI" or "none"
  end
  if Nudity.StandaloneLoaded then
    return "ImmersiveNudity_SE_Patch"
  end
  return "apcs_RestSystem"
end

-- The PersistentVars of the mod whose copy is in use, when it is not ours.
local function ownerVars()
  if Nudity.Active then
    return nil
  end
  local mod = nil
  if Nudity.StandaloneLoaded then
    mod = modTable(STANDALONE_MOD_TABLE)
  else
    for _, name in ipairs(REST_SYSTEM_MOD_TABLES) do
      mod = mod or modTable(name)
    end
  end
  local vars = nil
  pcall(function()
    vars = mod ~= nil and mod.PersistentVars or nil
  end)
  return type(vars) == "table" and vars or nil
end

-- Keeps the look-item claims in step (see the header). Run at load, before
-- the copy in use puts its claims on the templates (SavegameLoaded), and
-- after a clone is given look items.
function Nudity.SyncClaims(reason)
  if Nudity.Active then
    PersistentVars.BG3AINudityClaims = "BG3AI"
    return
  end
  local theirVars = ownerVars()
  if theirVars == nil then
    return
  end
  local ok, err = pcall(function()
    local ours = PersistentVars.IMNSEP_Look
    local handed, clashes = 0, 0
    -- Claims BG3AI's own copy made, before the Rest System or the standalone
    -- was installed: handed over once.
    if PersistentVars.BG3AINudityClaims == "BG3AI" and type(ours) == "table" and countKeys(ours.Claims) > 0 then
      theirVars.IMNSEP_Look = type(theirVars.IMNSEP_Look) == "table" and theirVars.IMNSEP_Look or {}
      local theirs = theirVars.IMNSEP_Look
      theirs.Claims = theirs.Claims or {}
      theirs.Items = theirs.Items or {}
      theirs.Corpses = theirs.Corpses or {}
      for templateId, claim in pairs(ours.Claims) do
        local present = theirs.Claims[templateId]
        if present == nil then
          theirs.Claims[templateId] = copyTable(claim)
          handed = handed + 1
        elseif type(present) == "table" and type(claim) == "table" and present.Key ~= claim.Key then
          clashes = clashes + 1
        end
      end
      for key, item in pairs(type(ours.Items) == "table" and ours.Items or {}) do
        if theirs.Items[key] == nil then
          theirs.Items[key] = copyTable(item)
        end
      end
      say(string.format("handed %d look-item claim(s) to %s's ImmersiveNudity (%d already used for other outfits)",
        handed, Nudity.Owner(), clashes))
    end
    if type(theirVars.IMNSEP_Look) == "table" then
      PersistentVars.IMNSEP_Look = copyTable(theirVars.IMNSEP_Look)
    end
    PersistentVars.BG3AINudityClaims = "copy"
  end)
  if not ok then
    say("keeping the look-item claims in step failed (" .. tostring(reason) .. "): " .. tostring(err))
  end
end

-- The script gives a look-item template its stats together with its outfit.
-- Copies from before 2026-12-23 do that for every slot except the cloak, whose
-- stats they expect from the templates' file. BG3AI's file has none, and it is
-- the one the game uses when BG3AI loads last: a cloak from someone's look
-- would then be an item without stats. So the cloaks get theirs here.
-- (Newer copies give every unused template a plain look at SessionLoaded. If
-- the last one still shows nothing after that, an older copy is in use.)
local LAST_CLOAK_TEMPLATE = "f8f3d91d-75b0-5ec6-a744-5c8cd0b2375b" -- IMNSEP_Look_Cloak_096

function Nudity.CloakStatsForOlderCopy()
  if Nudity.Active or Nudity.Api() == nil then
    return
  end
  local given = 0
  local ok, err = pcall(function()
    for _, pieces in pairs(Ext.Template.GetRootTemplate(LAST_CLOAK_TEMPLATE).Equipment.Visuals) do
      if #pieces > 0 then
        return
      end
    end
    for _, template in pairs(Ext.Template.GetAllRootTemplates()) do
      if string.find(tostring(template.Name), "^IMNSEP_Look_Cloak_") and template.Stats == "" then
        template.Stats = "ARM_Cloak"
        given = given + 1
      end
    end
  end)
  if not ok then
    say("giving the cloak look items their stats failed: " .. tostring(err))
  elseif given > 0 then
    say(string.format("%s has an older ImmersiveNudity: %d cloak look-item templates given their stats", Nudity.Owner(), given))
  end
end

if Nudity.Active then
  IMNSEP_HOST = {
    Name = "BG3AI",
    BackupDir = "BG3AI_ImmersiveNudity",
    LogPrefix = LOG_PREFIX,
    LogFile = "bg3ai_nudity.log",
    StandaloneLoaded = false,
    LootFeaturesOn = function()
      return Nudity.LootFeaturesOn()
    end,
  }
  local loaded, loadError = pcall(Ext.Require, "Server/ImmersiveNudity/ImmersiveNuditySEPatch.lua")
  if not loaded then
    say("the ImmersiveNudity script failed to load: " .. tostring(loadError))
  else
    Nudity.Loaded = type(IMNSEP) == "table"
    -- Damage_Destruction looks for ImmersiveNudity at Mods.IMNSEP.IMNSEP.
    if Nudity.Loaded then
      local ok, err = pcall(function()
        Mods.IMNSEP = Mods.IMNSEP or {}
        Mods.IMNSEP.IMNSEP = IMNSEP
      end)
      if not ok then
        say("could not publish Mods.IMNSEP.IMNSEP: " .. tostring(err))
      end
    end
    say("built in: MCM 'Strip the dead and looted' decides the dead and looted; clone looks are stripped either way")
  end
else
  say("using " .. Nudity.Owner() .. "'s ImmersiveNudity for clone looks; BG3AI's built-in copy is off")
end

if Ext.Events ~= nil and Ext.Events.SessionLoaded ~= nil then
  Ext.Events.SessionLoaded:Subscribe(function()
    Nudity.SyncClaims("session_loaded")
  end)
  -- After the other mod's own SessionLoaded work (default priority 100).
  Ext.Events.SessionLoaded:Subscribe(Nudity.CloakStatsForOlderCopy, { Priority = 50 })
end
