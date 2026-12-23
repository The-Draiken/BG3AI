-- BG3AIBridge.lua
--
-- Describes each emote for EmoteService, which lives in this same mod.
-- Without these descriptions, casting an emote would look like a spell:
--   * animations/poses reach the app as an action in asterisks from the
--     character who did them -- "*Kneeling down (hand on heart)*",
--     "*Levitating*" -- the same way it reads actions the player types;
--   * voice lines reach it as the words the character actually said;
--   * none of them are reported or listed as spells.
--
-- EmoteService reads BG3AI.EmoteProvider (also published as the global
-- BG3AIEmoteProvider). Spell ids are still the original CLA_* ids.

-- Spell id prefixes that belong to this mod.
local OWN_PREFIXES = {"CLA_Emotes_", "Target_CLA_", "Shout_CLA_"}

-- Spells that are menus, toggles or settings rather than something the
-- character visibly does.
local IGNORED = {
  CLA_Emotes_Stop = true,
  CLA_Emotes_ZRemoveSpells = true,
  CLA_Emotes_ZEnableSummons = true,
  CLA_Emotes_ZDisableSummons = true,
  CLA_Emotes_Walk = true,
  CLA_Emotes_GroupWalk = true,
  Shout_CLA_StopEmotes = true
}

-- One-off emotes, by spell id (without number suffix for Animation_*).
local ACTIONS = {
  CLA_Emotes_SitOnGround = "Sitting down on the ground",
  CLA_Emotes_LieOnGround = "Lying down on the ground",
  CLA_Emotes_Laugh = "Slumping to the ground, laughing uncontrollably",
  CLA_Emotes_SquadLaugh = "Getting the whole party laughing",
  CLA_Emotes_Sleep = "Lying down to sleep",
  CLA_Emotes_Dance = "Dancing",
  CLA_Emotes_GroupDance = "Getting the whole party dancing",
  CLA_Emotes_Shout = "Shouting",
  CLA_Emotes_Cough = "Coughing",
  CLA_Emotes_Cower = "Cowering in fear",
  CLA_Emotes_Daze = "Swaying dizzily",
  CLA_Emotes_Hurt = "Hunching over in pain",
  CLA_Emotes_Madness = "Raving madly",
  CLA_Emotes_Bow = "Bowing",
  CLA_Emotes_Inquisition = "Raising a hand that glows with the Mark of the Inquisition",
  CLA_Emotes_Pose_Inquisition = "Raising a hand that glows with the Mark of the Inquisition",
  -- Animations (CLA_Emotes_Animation_<Name>[NN])
  Eat = "Eating",
  Beckon = "Beckoning",
  ShakeHead = "Shaking their head",
  Disapprove = "Wagging a finger in disapproval",
  JumpDanceFail = "Trying a dance jump and botching it",
  JumpDanceSuccess = "Pulling off a dance jump",
  PsychicDamage = "Wincing in pain",
  Serenade = "Singing",
  Taunt = "Taunting",
  PsionicPull = "Floating up and pulling at the air with psionic power",
  Flex = "Flexing",
  KungFu = "Dropping into a fighting stance",
  Quicksand = "Flailing as if sinking in quicksand",
  QuicksandReversed = "Rising out of imaginary quicksand",
  Zombie = "Shambling like a zombie",
  Vomit = "Vomiting",
  SlapButt = "Slapping their own backside",
  ChannelEnergy = "Channelling energy",
  BeckonTeam = "Beckoning the group onward",
  IllithidFloat = "Levitating with illithid power",
  ThreePoint = "Dropping into a three-point landing",
  Rude = "Making a rude gesture",
  PetAnimal = "Petting an animal",
  UngracefulDance = "Dancing ungracefully",
  FlowyDance = "Dancing fluidly",
  -- Armed animations need a drawn weapon; the number picks the motion.
  Armed01 = "Mock-stabbing themselves",
  Armed02 = "Mock-stabbing themselves over and over",
  Armed03 = "Making an executioner's strike",
  Armed04 = "Making an executioner's strike",
  Armed05 = "Inspecting their weapon",
  Armed06 = "Raising their blade dramatically",
  Armed07 = "Turning their blade on themselves dramatically",
  Armed08 = "Pretending to fish with their weapon",
  Armed09 = "Lowering their weapon",
  Armed10 = "Mock-stabbing their own head",
  Armed11 = "Admiring their weapon"
}

-- Looping poses (CLA_Emotes_Pose_<Family>[NN]). The pose's own name, from
-- the spell ("Kneel 9: Hand on Heart"), is added in brackets.
local POSES = {
  Sit = "Sitting down",
  Coy = "Posing shyly",
  Kneel = "Kneeling down",
  Stand = "Striking a pose",
  Romance = "Striking a romantic pose",
  Laying = "Lying down",
  Floating = "Levitating",
  Prone = "Lying prone",
  Misc = "Posing",
  FistsUp = "Raising their fists",
  Mosh = "Moshing",
  IllithidFloat = "Levitating with illithid power",
  TPose = "T-posing",
  UngracefulDance = "Dancing ungracefully",
  FlowyDance = "Dancing fluidly",
  TwirlyDance = "Twirling in a dance",
  WyllDance = "Dancing a fancy dance",
  AwkwardDance = "Dancing awkwardly",
  YesQueenDance = "Strutting and vogueing"
}

-- Target emotes; %s is the target's name.
local TARGET_ACTIONS = {
  Target_CLA_SitOnTarget = "Sitting on %s",
  Target_CLA_LieOnTarget = "Lying down on %s",
  CLA_Emotes_Target_Kiss = "Kissing %s"
}

-- Roughly what each voice line says. Only used if BG3AI can't capture the
-- real line (the exact words differ per character).
local VOICE_LINES = {
  "Victory is mine!",
  "Lovely! Look at that.",
  "Now where'd he go?",
  "Wonder what that did?",
  "I need rest.",
  "This would be the worst time to take a nap.",
  "That looked painful.",
  "What is this?",
  "Worthless.",
  "Not much use anymore.",
  "*mutters a string of gibberish*",
  "This should burn going down.",
  "Going down well.",
  "Quite the welcome.",
  "I hear shouting up ahead.",
  "Children's game.",
  "Good riddance.",
  "That could have been worse.",
  "That's a dangerous foe.",
  "What the hell happened here?",
  "What in the hells was that?",
  "What in the hells? Get back!",
  "Hells, something just woke up down here.",
  "More of those wretched things.",
  "Stay back!",
  "Now that's... dedication?",
  "I wonder who... or what... those chains are for.",
  "Looks like that's going to bruise.",
  "Must find another way in.",
  "Back to the beginning.",
  "This place reeks of death.",
  "Watch out for the trap!"
}

local function startsWith(text, prefix)
  return string.sub(text, 1, string.len(prefix)) == prefix
end

-- "Kneel 9: Hand on Heart" -> "hand on heart"; "Sit: Random" -> nil
local function variantOf(displayName)
  local variant = string.match(tostring(displayName or ""), ":%s*(.+)$")
  if variant == nil or string.lower(variant) == "random" then
    return nil
  end
  return string.lower(variant)
end

BG3AIEmoteProvider = {}

function BG3AIEmoteProvider.Owns(spell)
  spell = tostring(spell or "")
  for _, prefix in ipairs(OWN_PREFIXES) do
    if startsWith(spell, prefix) then
      return true
    end
  end
  return false
end

-- Returns {kind = "action", text = ...}, {kind = "voiceline", voicebark = ...,
-- approximate = ...} or {kind = "ignore"}.
function BG3AIEmoteProvider.Describe(caster, spell, targetName, displayName)
  spell = tostring(spell or "")
  -- Expression spells share the emote prefix list, but this table only
  -- knows CLA emotes. Returning nil lets EmoteService keep the expression
  -- description instead of treating an unnamed spell as nothing.
  if not BG3AIEmoteProvider.Owns(spell) then
    return nil
  end
  if IGNORED[spell] or string.find(spell, "Container", 1, true) or startsWith(spell, "Shout_CLA_Emotes_") then
    return {kind = "ignore"}
  end

  local barkNumber = tonumber(string.match(spell, "^CLA_Emotes_VoiceBarks0*(%d+)$"))
  if barkNumber ~= nil then
    return {
      kind = "voiceline",
      voicebark = VOICEBARKS ~= nil and VOICEBARKS[barkNumber] or nil,
      approximate = VOICE_LINES[barkNumber]
    }
  end

  if TARGET_ACTIONS[spell] then
    local name = tostring(targetName or "")
    if name == "" then
      name = "someone"
    end
    return {kind = "action", text = string.format(TARGET_ACTIONS[spell], name)}
  end

  if ACTIONS[spell] then
    return {kind = "action", text = ACTIONS[spell]}
  end

  local animation = string.match(spell, "^CLA_Emotes_Animation_(.+)$")
  if animation ~= nil then
    local text = ACTIONS[animation] or ACTIONS[(animation:gsub("%d+$", ""))]
    if text == nil then
      text = (animation:gsub("%d+$", ""):gsub("(%l)(%u)", "%1 %2"))
    end
    return {kind = "action", text = text}
  end

  local family = string.match(spell, "^CLA_Emotes_Pose_(%a+)")
  if family ~= nil then
    local text = POSES[family] or (family:gsub("(%l)(%u)", "%1 %2"))
    local variant = variantOf(displayName)
    if variant ~= nil and string.match(spell, "%d+$") then
      text = text .. " (" .. variant .. ")"
    end
    return {kind = "action", text = text}
  end

  -- Anything else from this mod: use its in-game name.
  if displayName ~= nil and displayName ~= "" then
    return {kind = "action", text = displayName}
  end
  return {kind = "ignore"}
end

-- Called right before a voice line plays, so the captured bark is logged as
-- something the character chose to say.
function BG3AIEmoteProvider.ExpectVoiceLine(caster, voicebark, number)
  local spell = "CLA_Emotes_VoiceBarks" .. string.format("%02d", tonumber(number) or 0)
  local approximate = VOICE_LINES[tonumber(number) or 0]
  local emotes = BG3AI ~= nil and BG3AI.Emotes or nil
  if emotes ~= nil and emotes.ExpectVoiceLine ~= nil then
    emotes.ExpectVoiceLine(caster, voicebark, approximate, spell)
    return
  end
  pcall(function()
    local bg3ai = Mods ~= nil and Mods.BG3AI ~= nil and Mods.BG3AI.BG3AI or nil
    if bg3ai ~= nil and bg3ai.Emotes ~= nil and bg3ai.Emotes.ExpectVoiceLine ~= nil then
      bg3ai.Emotes.ExpectVoiceLine(caster, voicebark, approximate, spell)
    end
  end)
end

BG3AI = BG3AI or {}
BG3AI.EmoteProvider = BG3AIEmoteProvider
