BG3AI = BG3AI or {}
BG3AI.Expressions = BG3AI.Expressions or {}

-- ExpressionService.lua
--
-- Emotes are part of this mod. When Mazzle's Master of Expressions is also
-- loaded, characters who have the emote spells get an Expressions container.
-- Each entry is one retained Mazzle face. Casting it sets that face through
-- Mazzle_Lib and, because the spell id starts with BG3AI_Expression_,
-- EmoteService records it as an action ("*Facial Expression Sad (A)*")
-- instead of a spell cast.

local Expressions = BG3AI.Expressions

local MAE_UUID = "35d89882-71f2-4484-b298-2ef7547b11be"
-- Two containers: one list of all 79 faces made a ContainerSpells line over
-- 2,000 characters, and the game crashed reading it before the main menu.
-- Keep each list well under ~1,300 characters.
local CONTAINERS = {
  "BG3AI_Expression_Container",
  "BG3AI_Expression_Container2"
}
local EMOTE_CONTAINER = "CLA_Emotes_BasicContainer"

local NAMES = {
  neutral = "Neutral",
  happy = "Happy",
  thinking = "Thinking",
  angry = "Angry",
  fear = "Fear",
  sad = "Sad",
  surprise = "Surprise",
  disgust = "Disgust",
  sleeping = "Sleeping",
  dead = "Dead",
  confusion = "Confusion",
  pain = "Pain"
}

local LETTERS = {
  [0] = "A",
  [1] = "B",
  [2] = "C",
  [3] = "D",
  [4] = "E",
  [23] = "X",
  [24] = "Y",
  [25] = "Z"
}

local SPECIAL = {
  ["happy:4"] = "Amused",
  ["happy:24"] = "Open Smile",
  ["fear:3"] = "Angrily Startled"
}

local function log(message)
  BG3AI.DebugLog("Expressions", message)
end

local function modLoaded(name, uuid)
  local loaded = false
  pcall(function()
    if Ext.Mod ~= nil and Ext.Mod.IsModLoaded ~= nil then
      local result = Ext.Mod.IsModLoaded(uuid)
      loaded = result == true or result == 1
    end
  end)
  if loaded then
    return true
  end
  local present = false
  pcall(function()
    present = Mods ~= nil and Mods[name] ~= nil
  end)
  return present
end

function Expressions.Available()
  return modLoaded("Mazzle_Master_Of_Expressions", MAE_UUID)
end

local function variantLabel(emotion, index)
  local name = NAMES[emotion]
  if name == nil then
    return nil
  end
  local special = SPECIAL[emotion .. ":" .. tostring(index)]
  local letter = special or LETTERS[index]
  if letter == nil then
    return nil
  end
  return name .. " (" .. letter .. ")"
end

-- {kind = "action" | "ignore", text} for expression spells, or nil for
-- anything else. EmoteService asks this before the emote provider,
-- so a button labelled "Sad (A)" is still recorded as a facial expression.
local EXPRESSION_PREFIX = "BG3AI_Expression_"

local function isExpressionSpell(spell)
  return string.sub(tostring(spell or ""), 1, string.len(EXPRESSION_PREFIX)) == EXPRESSION_PREFIX
end

function Expressions.Describe(spell)
  local text = tostring(spell or "")
  if not isExpressionSpell(text) then
    return nil
  end
  if string.find(text, "Container", 1, true) then
    return {kind = "ignore"}
  end
  if text == "BG3AI_Expression_Clear" then
    return {kind = "action", text = "Facial Expression Clear"}
  end
  local emotion, indexText = string.match(text, "^BG3AI_Expression_(%a+)_(%d+)$")
  local label = emotion ~= nil and variantLabel(emotion, tonumber(indexText)) or nil
  if label == nil then
    return {kind = "ignore"}
  end
  return {kind = "action", text = "Facial Expression " .. label}
end

local function actorUuid(character)
  local text = tostring(character or "")
  return string.match(text, "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$")
end

local function expressionApi()
  local api = nil
  pcall(function()
    if Mods ~= nil and Mods.Mazzle_Lib ~= nil then
      api = Mods.Mazzle_Lib.ML_Expressions
    end
  end)
  if type(api) == "table" and type(api.SetSelection) == "function" then
    return api
  end
  return nil
end

local function applyExpression(caster, preset)
  local api = expressionApi()
  local actor = actorUuid(caster)
  if api == nil or actor == nil then
    log("could not set an expression for " .. tostring(caster) .. " (api or character id missing)")
    return
  end
  local ok, result = pcall(api.SetSelection, actor, preset)
  if not ok or result ~= true then
    log("SetSelection failed for " .. actor .. " preset=" .. tostring(preset) .. " (" .. tostring(result) .. ")")
  end
end

local function onExpressionSpell(caster, spell)
  if not Expressions.Available() then
    return
  end
  local text = tostring(spell or "")
  if text == "BG3AI_Expression_Clear" then
    applyExpression(caster, nil)
    return
  end
  local emotion, indexText = string.match(text, "^BG3AI_Expression_(%a+)_(%d+)$")
  if emotion == nil or NAMES[emotion] == nil or LETTERS[tonumber(indexText)] == nil then
    return
  end
  applyExpression(caster, emotion .. ":" .. tostring(tonumber(indexText)))
end

local function hasSpell(character, spell)
  local result = 0
  pcall(function()
    result = Osi.HasSpell(character, spell)
  end)
  return result == true or tonumber(result) == 1
end

local function syncCharacter(character)
  if character == nil or character == "" then
    return
  end
  local shouldHave = Expressions.Available() and hasSpell(character, EMOTE_CONTAINER)
  for _, container in ipairs(CONTAINERS) do
    local hasContainer = hasSpell(character, container)
    if shouldHave and not hasContainer then
      local ok, err = pcall(function()
        Osi.AddSpell(character, container, 1, 1)
      end)
      if ok then
        log("gave " .. container .. " to " .. tostring(character))
      else
        log("AddSpell " .. container .. " failed for " .. tostring(character) .. ": " .. tostring(err))
      end
    elseif not shouldHave and hasContainer then
      pcall(function()
        Osi.RemoveSpell(character, container)
      end)
    end
  end
end

local function syncParty()
  local rows = nil
  pcall(function()
    rows = Osi.DB_PartyMembers:Get(nil)
  end)
  if type(rows) ~= "table" then
    return
  end
  for i = #rows, 1, -1 do
    local row = rows[i]
    if type(row) == "table" then
      syncCharacter(row[1])
    end
  end
end

local function syncSoon()
  Ext.Timer.WaitForRealtime(1000, syncParty)
end

local function registerEvent(name, arity, callback)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(name, arity, "after", function(...)
      local callbackOk, callbackErr = pcall(callback, ...)
      if not callbackOk then
        log(name .. " listener failed: " .. tostring(callbackErr))
      end
    end)
  end)
  if not ok then
    log("failed to register " .. name .. ": " .. tostring(err))
  end
end

registerEvent("LevelGameplayStarted", 2, function()
  syncSoon()
end)

registerEvent("CharacterJoinedParty", 1, function(character)
  Ext.Timer.WaitForRealtime(1000, function()
    syncCharacter(character)
  end)
end)

local function onExpressionCast(caster, spell)
  onExpressionSpell(caster, spell)
  if spell == "CLA_Emotes_ZEnableSummons"
      or spell == "CLA_Emotes_ZDisableSummons"
      or spell == "CLA_Emotes_ZRemoveSpells" then
    syncSoon()
  end
end

-- These shouts are ImmediateCast. UsingSpell is the click. CastSpell often
-- never follows, so the face has to be applied from both.
registerEvent("UsingSpell", 5, function(caster, spell)
  onExpressionCast(caster, spell)
end)

registerEvent("CastSpell", 5, function(caster, spell)
  onExpressionCast(caster, spell)
end)

log("registered expression container")
