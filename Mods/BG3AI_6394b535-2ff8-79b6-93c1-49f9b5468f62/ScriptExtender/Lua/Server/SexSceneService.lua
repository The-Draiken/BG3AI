BG3AI = BG3AI or {}
BG3AI.SexScenes = BG3AI.SexScenes or {}

-- SexSceneService.lua
--
-- BG3SX (and the Lewd addon) start a scene from a spell or from the MCM
-- panel. The spell is only the launcher. The first thing that actually
-- happens is an intimate pose, and a named position is chosen after that.
-- Those are PlayAnimation calls, so this service listens there and sends
-- each person an action line, the same way an emote becomes "*Coughing*"
-- instead of a spell cast.
--
-- Opening pose:
--   one person     *Naked, masturbating*
--   two people     *Naked, kissing Shadowheart*
--   three women or three men
--                  *Naked, in a threesome, kissing Lae'zel and Shadowheart*
--   two women, one man
--                  she: *Naked, kissing Tav, in a threesome with Karlach*
--                  he:  *Naked, in a threesome with Lae'zel and Karlach*
--   two men, one woman
--                  he:  *Naked, kissing Shadowheart, in a threesome with Gale*
--                  she: *Naked, in a threesome with Astarion and Gale*
-- A mixed group does not claim the two matching partners kiss each other.
--
-- Once a position is chosen:
--   *Naked, masturbating (Wanking)*
--   *Naked, having sex with Shadowheart (Missionary)*
--   *Naked, having a threesome with Lae'zel and Karlach (Standing Spit Roast)*
--
-- "Naked, " is included only for someone who was stripped for the scene, or
-- who already had no clothes on. Launcher spells are left out of the
-- spellbook and are not reported as casts.

local SexScenes = BG3AI.SexScenes
SexScenes.Reported = SexScenes.Reported or {}

local INTRO_NAMES = {
  ["Hug or Carry"] = true,
  ["Ask for Sex"] = true,
  ["Start Masturbating"] = true,
  ["Start Female Solo"] = true,
  ["Start SFW"] = true,
  ["M1M2F1"] = true,
  ["M1F1F2"] = true,
  ["F1F2F3"] = true,
  ["M1M2M3"] = true,
  ["FutaTrio"] = true
}

-- Slots that cover the body. Jewelry, weapons and a hat do not count.
local CLOTHING_SLOTS = {"Breast", "Underwear", "VanityBody", "Cloak"}

local function log(message)
  BG3AI.DebugLog("Sex", message)
end

local function getConfig()
  return BG3AI.Config or {}
end

local function enabled()
  return getConfig().SexSceneIntegrationEnabled ~= false
end

local function guidKey(value)
  local text = tostring(value or "")
  local uuid = string.match(text, "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$")
  return string.lower(uuid or text)
end

local function displayName(guid)
  local name = ""
  pcall(function()
    local handle = Osi.GetDisplayName(guid)
    if handle ~= nil and handle ~= "" then
      name = BG3AI.Names.Clean(Osi.ResolveTranslatedString(handle))
    end
  end)
  if name == "" then
    return "someone"
  end
  return name
end

local function sexOf(guid)
  local gender = ""
  pcall(function()
    gender = tostring(Osi.GetGender(guid, 0) or "")
  end)
  if gender == "Female" then
    return "F"
  end
  if gender == "Male" then
    return "M"
  end
  return nil
end

local function hasItem(item)
  local text = tostring(item or "")
  if text == "" then
    return false
  end
  if string.find(text, "NULL_00000000-0000-0000-0000-000000000000", 1, true) then
    return false
  end
  return true
end

local function wasStripped(scene, guid)
  local stripped = scene and scene.StrippedEQ
  if type(stripped) ~= "table" then
    return false
  end
  local key = guidKey(guid)
  for entity, gear in pairs(stripped) do
    if gear ~= nil and guidKey(entity) == key then
      return true
    end
  end
  return false
end

local function wearingClothes(guid)
  for _, slot in ipairs(CLOTHING_SLOTS) do
    local item = nil
    pcall(function()
      item = Osi.GetEquippedItem(guid, slot)
    end)
    if hasItem(item) then
      return true
    end
  end
  return false
end

-- Stripping runs before the pose plays, so a stripped character's slots are
-- already empty. Someone with stripping turned off keeps whatever they wore.
local function isNaked(scene, guid)
  if wasStripped(scene, guid) then
    return true
  end
  return not wearingClothes(guid)
end

local function nakedPrefix(naked)
  if naked then
    return "Naked, "
  end
  return ""
end

local function entityList(scene)
  local list = {}
  local entities = scene and scene.entities
  if type(entities) ~= "table" then
    return list
  end
  local seen = {}
  local function add(entity)
    local id = tostring(entity or "")
    local key = guidKey(id)
    if id ~= "" and key ~= "" and seen[key] ~= true then
      seen[key] = true
      table.insert(list, id)
    end
  end
  for i = 1, #entities do
    add(entities[i])
  end
  if #list == 0 then
    for _, entity in pairs(entities) do
      if type(entity) == "string" then
        add(entity)
      end
    end
  end
  return list
end

local function peopleIn(scene)
  local people = {}
  for _, guid in ipairs(entityList(scene)) do
    table.insert(people, {
      guid = guid,
      key = guidKey(guid),
      name = displayName(guid),
      sex = sexOf(guid),
      naked = isNaked(scene, guid)
    })
  end
  return people
end

local function othersNamed(people, key)
  local names = {}
  for _, person in ipairs(people) do
    if person.key ~= key then
      table.insert(names, person.name)
    end
  end
  return names
end

local function joinAnd(names)
  if #names == 0 then
    return "someone"
  end
  if #names == 1 then
    return names[1]
  end
  if #names == 2 then
    return names[1] .. " and " .. names[2]
  end
  local text = names[1]
  for i = 2, #names - 1 do
    text = text .. ", " .. names[i]
  end
  return text .. " and " .. names[#names]
end

local function withSex(people, sex)
  local found = {}
  for _, person in ipairs(people) do
    if person.sex == sex then
      table.insert(found, person)
    end
  end
  return found
end

local function partnerNamed(people, key, sex)
  for _, person in ipairs(people) do
    if person.sex == sex and person.key ~= key then
      return person.name
    end
  end
  return "someone"
end

local function animationRecord(animData)
  if type(animData) ~= "table" then
    return nil
  end
  if animData.Name ~= nil then
    return animData
  end
  if type(animData.animationData) == "table" then
    return animData.animationData
  end
  return animData
end

local function animationName(animData)
  local record = animationRecord(animData)
  if record == nil or record.Name == nil then
    return ""
  end
  return tostring(record.Name)
end

local function isIntro(animData, name)
  local record = animationRecord(animData)
  if type(record) == "table" and record.IsIntro == true then
    return true
  end
  return INTRO_NAMES[name] == true
end

local function asAction(text)
  text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if text == "" then
    return ""
  end
  if string.sub(text, 1, 1) ~= "*" then
    text = "*" .. text .. "*"
  end
  return text
end

local function openingLine(person, people)
  local prefix = nakedPrefix(person.naked)
  local count = #people
  if count <= 1 then
    return prefix .. "masturbating"
  end
  if count == 2 then
    return prefix .. "kissing " .. joinAnd(othersNamed(people, person.key))
  end

  local males = withSex(people, "M")
  local females = withSex(people, "F")
  local both = joinAnd(othersNamed(people, person.key))
  if count == 3 and (#males == 3 or #females == 3) then
    return prefix .. "in a threesome, kissing " .. both
  end
  if count == 3 and #males == 1 and #females == 2 then
    if person.sex == "M" then
      return prefix .. "in a threesome with " .. both
    end
    return prefix .. "kissing " .. males[1].name .. ", in a threesome with " .. partnerNamed(people, person.key, "F")
  end
  if count == 3 and #males == 2 and #females == 1 then
    if person.sex == "F" then
      return prefix .. "in a threesome with " .. both
    end
    return prefix .. "kissing " .. females[1].name .. ", in a threesome with " .. partnerNamed(people, person.key, "M")
  end
  return prefix .. "in a threesome with " .. both
end

local function positionLine(person, people, position)
  local prefix = nakedPrefix(person.naked)
  local count = #people
  local detail = ""
  if position ~= nil and position ~= "" then
    detail = " (" .. position .. ")"
  end
  if count <= 1 then
    return prefix .. "masturbating" .. detail
  end
  if count == 2 then
    return prefix .. "having sex with " .. joinAnd(othersNamed(people, person.key)) .. detail
  end
  return prefix .. "having a threesome with " .. joinAnd(othersNamed(people, person.key)) .. detail
end

local function submit(person, text, position)
  if BG3AI.ManualSpeech == nil or BG3AI.ManualSpeech.SubmitNarration == nil then
    log("ManualSpeech.SubmitNarration unavailable; sex scene not sent")
    return
  end
  local speech = asAction(text)
  if speech == "" then
    return
  end
  local ok, result = pcall(BG3AI.ManualSpeech.SubmitNarration, person.guid, speech, {
    origin = "sex_scene",
    sex_position = position
  })
  if not ok then
    log("SubmitNarration failed: " .. tostring(result))
  end
end

-- Called after BG3SX Scene:PlayAnimation. The first call of a scene is the
-- opening pose; a later call with a different animation is the position.
function SexScenes.OnAnimation(scene, animData)
  if not enabled() or type(scene) ~= "table" then
    return
  end
  if tostring(scene.Type or "") == "SFW" then
    return
  end
  local name = animationName(animData)
  if name == "" then
    name = animationName(scene.currentAnimation or scene.AnimationData)
  end
  if name == "" then
    return
  end
  local sceneId = tostring(scene.Uuid or "")
  local reportKey = sceneId .. "|" .. name
  if SexScenes.Reported[reportKey] == true then
    return
  end
  local people = peopleIn(scene)
  if #people == 0 then
    return
  end
  SexScenes.Reported[reportKey] = true
  local intro = isIntro(animData, name) or isIntro(scene.currentAnimation or scene.AnimationData, name)
  for _, person in ipairs(people) do
    local text = intro and openingLine(person, people) or positionLine(person, people, name)
    submit(person, text, intro and "" or name)
  end
  log((intro and "opening " or "position ") .. name .. " for " .. tostring(#people))
end

function SexScenes.IsSexSpell(spell)
  if not enabled() then
    return false
  end
  local text = tostring(spell or "")
  if text == "" then
    return false
  end
  for _, prefix in ipairs(getConfig().SexSpellPrefixes or {}) do
    if prefix ~= "" and string.sub(text, 1, string.len(prefix)) == prefix then
      return true
    end
  end
  return false
end

-- Launcher spells are not the scene. Swallow the cast; the pose line is
-- sent when PlayAnimation actually runs.
function SexScenes.OnSexSpell(caster, spell)
  if not SexScenes.IsSexSpell(spell) then
    return false
  end
  log("suppressed sex spell " .. tostring(spell) .. " by " .. tostring(caster))
  return true
end

local function installHook()
  local sceneClass = nil
  pcall(function()
    if Mods ~= nil and Mods.BG3SX ~= nil then
      sceneClass = Mods.BG3SX.Scene
    end
  end)
  if type(sceneClass) ~= "table" or type(sceneClass.PlayAnimation) ~= "function" then
    log("BG3SX is not loaded; sex scenes will not be narrated")
    return
  end
  if sceneClass.PlayAnimation == SexScenes.WrappedPlayAnimation then
    return
  end
  local original = sceneClass.PlayAnimation
  local function wrapped(self, animData, ...)
    original(self, animData, ...)
    local ok, err = pcall(SexScenes.OnAnimation, self, animData)
    if not ok then
      log("animation narration failed: " .. tostring(err))
    end
  end
  SexScenes.WrappedPlayAnimation = wrapped
  sceneClass.PlayAnimation = wrapped
  log("hooked BG3SX scene animations")
end

Ext.Events.SessionLoaded:Subscribe(function()
  SexScenes.Reported = {}
  -- Every mod's bootstrap has already run, including Lewd's PlayAnimation
  -- wrapper, so this hook sees duo, solo and threesome playback.
  local ok, err = pcall(installHook)
  if not ok then
    log("failed to hook BG3SX: " .. tostring(err))
  end
end)

log("registered sex scene narration")
