-- SurrenderXpService.lua
--
-- XP for enemies the party talks out of a fight: half of what killing them
-- pays (MCM: Fights > "XP for enemies who surrender").
--
-- WHO: an enemy who gave up on their feet (CombatTalkService.lua decides
--   that), or ran after being called on to stop. Not the ones who were down,
--   not bosses, and each enemy once. A few seconds later they must still be
--   alive, out of the fight and no longer hostile, so "Enemies who leave a
--   fight become neutral" has to be on.
-- HOW MUCH: the base game's own table, below, by the enemy's XP tier and
--   level, so it is the same with a mod that changes what kills pay (the Rest
--   System halves them). As with a kill, every living party member gets the
--   full amount, not a share of it.
-- KILLED LATER ANYWAY: what they still pay (ServerExperienceGaveOut) is
--   lowered by what was paid here, so the two never add up to more than one
--   kill. Set again after every load; undone if they come back for revenge
--   (LeaveAreaService.lua), which is a new fight.
-- WITH THE REST SYSTEM the XP goes through its own GrantExact, or it would
--   take it away again as XP it can't explain.
--
-- Console: !bg3ai_surrender_xp shows who gave up and what it paid;
-- !bg3ai_surrender_xp pay also pays for those who gave up before this existed.

BG3AI = BG3AI or {}
BG3AI.SurrenderXp = BG3AI.SurrenderXp or {}

local SurrenderXp = BG3AI.SurrenderXp

local SETTING_ID = "surrender_xp_percent"
local UUID_PATTERN = "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$"
-- Several often give up within moments: paid together, once they are settled.
local SETTLE_MS = 4000
-- The game's own reward for a fight ended by talking.
local PAID_BY_THE_GAME = "PEACEFUL_RESOLUTION_XP"
local REST_SYSTEM_MOD_TABLES = {"apcs_RestSystem", "apcs_RestSystem_645184c2-5240-164d-408f-919df0888e6d"}

-- XP for a kill at the enemy's level, 1 to 12: the game's ExperienceRewards
-- (Shared, SharedDev and Gustav), by the UUID in the enemy's stats.
local TIERS = {
  ["484393d9-eb7b-4b3b-b69b-5fdbfa940403"] = {name = "Boss", 30, 75, 100, 150, 250, 320, 400, 500, 700, 875, 1120, 1400},
  ["206b753f-bc3b-46af-98b9-0c711d98c678"] = {name = "Miniboss", 20, 40, 50, 100, 150, 230, 280, 350, 500, 640, 800, 1000},
  ["4ee02692-eb98-43a6-803f-2da645364568"] = {name = "Elite", 15, 25, 40, 75, 90, 150, 180, 220, 315, 400, 510, 640},
  ["810b5510-6748-4c8e-bef0-d990880ed1dd"] = {name = "Combatant", 10, 15, 20, 40, 75, 90, 110, 140, 200, 250, 320, 400},
  ["c1d87aaa-7548-44da-b9dd-d17b027a3885"] = {name = "Pack", 3, 5, 10, 20, 40, 50, 60, 75, 110, 135, 170, 210},
  ["c83d6caa-c5c3-4356-b55c-8d634535976c"] = {name = "Civilian", 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1},
  ["40806669-8c6b-4068-8bc4-07e4981bb020"] = {name = "Zero", 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}
}
local TIER_BY_NAME = {}
for _, tier in pairs(TIERS) do
  TIER_BY_NAME[string.lower(tier.name)] = tier
end
SurrenderXp.Tiers = TIERS

local function getConfig()
  return BG3AI.Config or {}
end

local function say(message)
  _P("[BG3AI][SurrenderXp] " .. tostring(message))
end

local function uuidOf(value)
  local id = tostring(value or ""):match(UUID_PATTERN)
  return id ~= nil and string.lower(id) or nil
end

local function queryBool(callback)
  local ok, value = pcall(callback)
  return ok and (value == true or tonumber(value) == 1)
end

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

--- The share of a kill's XP, in percent. 0 switches this off.
function SurrenderXp.Percent()
  local value, found = mcmSetting(SETTING_ID)
  if not found then
    value = getConfig().SurrenderXpPercent
  end
  return math.max(0, math.min(100, tonumber(value) or 50))
end

local function gaveOut(guid)
  local value = nil
  pcall(function() value = tonumber(Ext.Entity.Get(guid).ServerExperienceGaveOut.Experience) end)
  return value
end

local function setGaveOut(guid, value)
  return (pcall(function() Ext.Entity.Get(guid).ServerExperienceGaveOut.Experience = value end))
end

--- What killing this enemy pays each party member in the base game, the name
--- of the tier, and the level it is for.
function SurrenderXp.WorthOf(guid)
  local level = 1
  pcall(function() level = tonumber(Osi.GetLevel(guid)) or 1 end)
  local reward = nil
  pcall(function()
    local stats = Ext.Stats.Get(Ext.Entity.Get(guid).Data.StatsId)
    if stats ~= nil then
      reward = string.lower(tostring(stats.XPReward or ""))
    end
  end)
  if reward == "" then
    return 0, "no XP", level -- summons and the like
  end
  local tier = reward == nil and TIER_BY_NAME.combatant or TIERS[reward] or TIER_BY_NAME[reward]
  if tier == nil then
    -- Another mod's own tier: what the game would pay right now.
    return gaveOut(guid) or 0, "tier " .. reward, level
  end
  return tier[math.max(1, math.min(12, math.floor(level)))], tier.name, level
end

local function restSystemXp()
  local api = nil
  for _, name in ipairs(REST_SYSTEM_MOD_TABLES) do
    pcall(function()
      local found = Mods ~= nil and Mods[name] ~= nil and Mods[name].APCSXPRedistribution or nil
      if api == nil and type(found) == "table" and type(found.GrantExact) == "function"
          and type(found.LivingPartyMembers) == "function" then
        api = found
      end
    end)
  end
  return api
end

local function livingParty(rest)
  if rest ~= nil then
    local ok, members = pcall(rest.LivingPartyMembers)
    if ok and type(members) == "table" and #members > 0 then
      return members
    end
  end
  local members, seen = {}, {}
  pcall(function()
    for _, row in pairs(Osi.DB_Players:Get(nil) or {}) do
      local key = uuidOf(row[1])
      if key ~= nil and not seen[key] and not queryBool(function() return Osi.IsDead(row[1]) end) then
        seen[key] = true
        members[#members + 1] = row[1]
      end
    end
  end)
  return members
end

-- Gives every living party member this much. Returns how many got it.
local function grant(amount, reason)
  local rest = restSystemXp()
  local paid = 0
  for _, member in ipairs(livingParty(rest)) do
    local ok, done = false, false
    if rest ~= nil then
      ok, done = pcall(rest.GrantExact, member, amount, reason)
      done = ok and done == true
    else
      done = pcall(function() Osi.AddExplorationExperience(member, amount) end)
    end
    if done then
      paid = paid + 1
    end
  end
  return paid, rest ~= nil
end

-- The stand-down record of someone to be paid for, or nil and why not.
local function toPayFor(guid)
  local standDown = BG3AI.StandDown
  local record = standDown ~= nil and standDown.Record ~= nil and standDown.Record(guid) or nil
  if record == nil then
    return nil, "not made to stand down"
  elseif record.xp ~= nil then
    return nil, "paid already"
  elseif record.was_down == true then
    return nil, "was down, didn't give up"
  elseif queryBool(function() return Osi.IsDead(guid) end) then
    return nil, "dead"
  elseif queryBool(function() return Osi.IsInCombat(guid) end) then
    return nil, "fighting again"
  elseif standDown.IsEnemyOfParty ~= nil and standDown.IsEnemyOfParty(guid) then
    return nil, "still hostile"
  elseif queryBool(function() return Osi.HasActiveStatus(guid, PAID_BY_THE_GAME) end) then
    return nil, "the game paid for them"
  end
  return record
end

local function payFor(guids)
  local percent = SurrenderXp.Percent()
  if percent <= 0 then
    return 0
  end
  local total, names, records = 0, {}, {}
  for _, guid in ipairs(guids) do
    local record, why = toPayFor(guid)
    if record == nil then
      say(tostring(guid) .. ": no XP (" .. tostring(why) .. ")")
    else
      local worth, tier, level = SurrenderXp.WorthOf(guid)
      local share = math.floor(worth * percent / 100 + 0.5)
      local left = gaveOut(guid)
      say(string.format("%s gave up: %s, level %d, a kill pays %d XP, so %d for each of you (the game would pay %s now)",
        tostring(record.name or guid), tier, level, worth, share, tostring(left or "?")))
      record.xp = {paid = share, full = left, left = left ~= nil and math.max(0, left - share) or nil}
      records[#records + 1] = {record = record, guid = guid}
      if share > 0 then
        total = total + share
        names[#names + 1] = tostring(record.name or guid)
      end
    end
  end
  if total <= 0 then
    return 0
  end
  local members, viaRest = grant(total, "enemies who gave up")
  if members == 0 then
    for _, entry in ipairs(records) do
      entry.record.xp = nil
    end
    say("nobody in the party could be given the XP")
    return 0
  end
  for _, entry in ipairs(records) do
    if entry.record.xp.left ~= nil then
      setGaveOut(entry.guid, entry.record.xp.left)
    end
  end
  say(total .. " XP to each of " .. members .. " party member(s)" .. (viaRest and " through the Rest System" or ""))
  pcall(function()
    Osi.ShowNotification(Osi.GetHostCharacter(), "+" .. total .. " XP each: " .. table.concat(names, ", ")
      .. " surrendered.")
  end)
  return total
end

local waiting, generation = {}, 0

--- Called by CombatTalkService when an enemy has given up.
function SurrenderXp.Request(guid)
  local key = uuidOf(guid)
  if key == nil or SurrenderXp.Percent() <= 0 then
    return
  end
  waiting[key] = tostring(guid)
  generation = generation + 1
  local mine = generation
  Ext.Timer.WaitFor(SETTLE_MS, function()
    if generation ~= mine then
      return
    end
    local guids = {}
    for _, who in pairs(waiting) do
      guids[#guids + 1] = who
    end
    waiting = {}
    table.sort(guids)
    local ok, err = pcall(payFor, guids)
    if not ok then
      say("paying failed: " .. tostring(err))
    end
  end)
end

--- For LeaveAreaService: they fight again as if nothing had been paid.
function SurrenderXp.Restore(record)
  if type(record) == "table" and type(record.xp) == "table" and record.xp.full ~= nil then
    setGaveOut(record.guid, record.xp.full)
  end
end

local function standDownRecords()
  local standDown = BG3AI.StandDown
  return standDown ~= nil and standDown.Records ~= nil and standDown.Records() or {}
end

pcall(function()
  Ext.Osiris.RegisterListener("LevelGameplayStarted", 2, "after", function()
    for _, record in pairs(standDownRecords()) do
      if type(record) == "table" and type(record.xp) == "table" and record.xp.left ~= nil then
        local now = gaveOut(record.guid)
        if now ~= nil and now > record.xp.left then
          setGaveOut(record.guid, record.xp.left)
        end
      end
    end
  end)
end)

Ext.RegisterConsoleCommand("bg3ai_surrender_xp", function(_, what)
  local list = {}
  for _, record in pairs(standDownRecords()) do
    if type(record) == "table" then
      local open, why = toPayFor(record.guid)
      local worth, tier, level = SurrenderXp.WorthOf(record.guid)
      say(string.format("%s: %s, level %d, a kill pays %d; %s", tostring(record.name or record.guid), tier, level, worth,
        type(record.xp) == "table" and ("paid " .. tostring(record.xp.paid) .. " each") or open ~= nil and "not paid yet" or tostring(why)))
      if open ~= nil then
        list[#list + 1] = record.guid
      end
    end
  end
  say(#list .. " not paid yet; the share is " .. SurrenderXp.Percent() .. " % (MCM: BG3AI > Fights)."
    .. (#list > 0 and what ~= "pay" and " !bg3ai_surrender_xp pay pays for them now." or ""))
  if what == "pay" and #list > 0 then
    table.sort(list)
    payFor(list)
  end
end)

return SurrenderXp
