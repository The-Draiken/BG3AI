-- CombatWithdrawalService.lua
--
-- Takes an NPC out of a fight when they give up, accept a peaceful end, or
-- run from it.
--
-- The app's "Disable concrete AI actions while in combat" setting keeps the
-- AI from choosing leave_combat or flee_combat itself during a fight, so an
-- enemy who has been talked down (or frightened off) would keep fighting
-- until the player stepped in with the Roleplay Director. This reads what
-- the NPC says -- and what they think, when the app sends a thought with the
-- line -- and when they are clearly out of the fight, runs ActionService's
-- leave_combat on them (flee_combat when they run). It needs nothing from
-- the app but the line itself, so it works with that setting on.
-- StandDownService.lua then makes them neutral so they stay out.
--
-- What counts, said or thought (first person; not a question; nothing like
-- "if", "maybe", "won't" or "never" in front of it):
--   * giving up: "I yield", "I surrender", "I give up", "I stand down",
--     "I'm done.", "I'm out.", "count me out", "I won't fight you", ...
--   * taking the offer: "You want peace? You've got it", "I'll take the
--     peace offer", "I accept your terms", "peace it is", "we have a deal"
--   * leaving: "I'll walk away", "I'll go quietly", ...
--   * begging off: "spare me", "have mercy", "please, no more", ...
--   * what they do in *asterisks*: lowering, dropping or sheathing a weapon,
--     open or raised hands -- unless the same action also aims, attacks or
--     casts.
--   * repeating it: "I already said I'm done."
--   * once someone in the party has called for an end to the fight ("drop
--     your weapon", "do you want to continue this fight?"; CombatTalkService
--     .lua keeps track), also a grudging yes: "You've got it.", "Fine.",
--     "I'm not dying for nothing", or just a lowered weapon -- unless the
--     line also threatens, asks something back or hesitates ("lowers the bow
--     an inch").
--   * running (these use flee_combat, so they also run off): "I'm
--     retreating", "I'm fleeing", "I'm getting out of here", and in
--     *asterisks* "turns and flees", "runs off", "walks away", "limps off",
--     "abandons the fight" -- when the speaker is the one doing it, and not
--     to cover, to flank, to hide, out of a fire or back into the fight.
-- What stops it: a plan to trick ("pretend", "once they turn their backs",
-- "wait for an opening"), a refusal ("I won't yield", "I'm not done",
-- "I'd rather die"), and spoken calls to keep fighting ("kill them all",
-- "to the death").
--
-- Never applied to the player, party members, followers, bosses (Osi.IsBoss),
-- or anyone not in combat. A missed line leaves the fight as it was (the
-- Roleplay Director can still take them out); a wrong one takes an NPC out
-- of a fight they meant to stay in, so the lists stay strict.
--
-- MCM: Fights > "NPCs who agree to peace leave the fight". Config fallback:
-- AutoCombatWithdrawalDetectionEnabled; PeaceDetectionUsesThoughts turns the
-- thought reading off. Console: !bg3ai_peace_test <text> shows what a line
-- would do (a thought after " || ").

BG3AI = BG3AI or {}
BG3AI.CombatWithdrawal = BG3AI.CombatWithdrawal or {}

local Withdrawal = BG3AI.CombatWithdrawal

local SETTING_ID = "npcs_who_agree_to_peace_leave_fights"
local THOUGHT_KEEP_MS = 120000
local UUID_PATTERN = "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$"

local function getConfig()
  return BG3AI and BG3AI.Config or {}
end

local function say(message)
  _P("[BG3AI][Peace] " .. tostring(message))
end

local function log(message)
  if BG3AI.DebugLog ~= nil then
    BG3AI.DebugLog("CombatWithdrawal", message)
  end
end

local function nullGuid()
  return tostring((BG3AI.Config or {}).NullGuid or "NULL_00000000-0000-0000-0000-000000000000")
end

local function isGuid(value)
  local text = tostring(value or "")
  return text ~= "" and text ~= nullGuid()
end

local function uuidOf(value)
  local id = tostring(value or ""):match(UUID_PATTERN)
  return id ~= nil and string.lower(id) or nil
end

local function monotonicMs()
  return tonumber(Ext.Timer.MonotonicTime()) or 0
end

local function trim(text)
  return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- ---------------------------------------------------------------------------
-- Reading a line (no game calls below this point until "In the game")
-- ---------------------------------------------------------------------------

local function normalizedText(text)
  local value = string.lower(tostring(text or ""))
  value = value:gsub("\226\128\152", "'"):gsub("\226\128\153", "'")
  value = value:gsub("\226\128\156", '"'):gsub("\226\128\157", '"')
  value = value:gsub("\226\128\148", " - "):gsub("\226\128\147", " - "):gsub("%-%-+", " - ")
  value = value:gsub("\226\128\166", "...")
  value = value:gsub("[\r\n\t]", " "):gsub("%s+", " ")
  return trim(value)
end

local function setOf(list)
  local set = {}
  for _, value in ipairs(list) do
    set[value] = true
  end
  return set
end

local function wordsOf(text)
  local list = {}
  for word in tostring(text or ""):gmatch("[%w']+") do
    list[#list + 1] = word
  end
  return list
end

-- Finds `phrase` in `text` as whole words. Returns first, last or nil.
local function findWords(text, phrase, from)
  local position = from or 1
  while true do
    local first, last = string.find(text, phrase, position, true)
    if first == nil then
      return nil
    end
    local before = first > 1 and text:sub(first - 1, first - 1) or ""
    local after = text:sub(last + 1, last + 1)
    local startsWord = phrase:sub(1, 1):match("%w") == nil or before == "" or before:match("%w") == nil
    local endsWord = phrase:sub(-1):match("%w") == nil or after == "" or after:match("%w") == nil
    if startsWord and endsWord then
      return first, last
    end
    position = first + 1
  end
end

local function containsAny(text, phrases)
  for _, phrase in ipairs(phrases) do
    if findWords(text, phrase) ~= nil then
      return phrase
    end
  end
  return nil
end

-- Splits off the actions written in *asterisks*.
-- Returns the actions (a list) and the spoken words.
local function splitActions(text)
  local actions, spoken = {}, {}
  local position = 1
  while true do
    local first, last, inner = text:find("%*([^%*]+)%*", position)
    if first == nil then
      break
    end
    spoken[#spoken + 1] = text:sub(position, first - 1)
    actions[#actions + 1] = trim(inner)
    position = last + 1
  end
  spoken[#spoken + 1] = text:sub(position)
  return actions, trim((table.concat(spoken, " "):gsub("%*", " "):gsub("%s+", " ")))
end

-- Sentences, each marked when it ended in a question mark.
local function sentencesOf(text)
  local list = {}
  for body, stop in tostring(text or ""):gmatch("([^%.!%?;]+)([%.!%?;]*)") do
    body = trim((body:gsub("^[%s\"']+", ""):gsub("[%s\"']+$", "")))
    if body ~= "" then
      list[#list + 1] = {text = body, question = stop:find("?", 1, true) ~= nil}
    end
  end
  return list
end

-- Words in front of a phrase (anywhere earlier in its sentence) that make it
-- a maybe, a plan, a condition or someone else's words, not a decision.
local NOT_YET_WORDS = setOf({
  "if", "unless", "whether", "maybe", "perhaps", "might", "could", "would",
  "should", "until", "once", "when", "before", "pretend", "pretending",
  "act", "acting", "say", "said", "says", "tell", "told", "heard"
})

-- Right in front of a phrase, these are the speaker repeating themselves:
-- "I already said I'm done." "Like I told you, I yield."
local OWN_REPORTS = {
  "like i already said", "as i already said", "i already said", "i've already said",
  "i have already said", "like i said", "as i said", "i just said", "i said",
  "like i told you", "as i told you", "i already told you", "i've already told you",
  "i just told you", "i told you", "i already told him", "i told him", "i already told her",
  "i told her", "i already told them", "i told them"
}

-- Words in front of a phrase in its own clause that turn it around.
local NEGATION_WORDS = setOf({"not", "never", "no", "nobody", "nothing"})

-- What may follow a phrase that must end its clause ("I'm done." yes, "I'm
-- done with you" no).
local ALLOWED_TAILS = setOf({
  "", "here", "now", "then", "too", "already", "for today", "as well",
  "with this", "with this fight", "with the fight", "with this battle",
  "with fighting", "with the fighting", "with all this", "with all of this",
  "with it", "fighting", "here and now", "for good", "this time", "this round",
  "this one", "of this", "of this fight", "of fighting", "of this fighting", "please"
})

-- What may not follow any phrase in its clause.
-- The only words allowed before a phrase that must end its clause, so that
-- "Alright, I'm done." counts and "one more hit and I'm done" (I'm dead)
-- does not.
local LEAD_IN_WORDS = setOf({
  "alright", "all", "right", "fine", "okay", "ok", "enough", "look", "listen", "gods",
  "hells", "yes", "yeah", "aye", "please", "honestly", "just", "so", "well", "now",
  "then", "very", "oh", "ugh", "argh", "damn", "i", "think", "guess", "suppose",
  "reckon", "that's", "it", "it's", "decided"
})

-- A condition after it counts too: "I'll walk away when you're dead".
local REVERSING_TAILS = {
  "nothing", "to no one", "to nobody", "never", "for no one", "if ", "unless",
  "when ", "once ", "after ", "only if", "as soon as", "the moment ", "the second ",
  "the minute "
}

-- Said or thought: giving up, taking the offer, leaving, begging off.
local PEACE_PHRASES = {
  "i yield", "we yield", "i'll yield", "i will yield", "we'll yield", "we will yield",
  "i surrender", "we surrender", "i'll surrender", "i will surrender", "we'll surrender",
  "i give up", "we give up", "i give in", "we give in",
  "i stand down", "we stand down", "i'll stand down", "i will stand down", "we'll stand down",
  "i'm standing down", "i am standing down", "we're standing down", "we are standing down",
  "i back down", "i'll back down", "i'm backing down", "i am backing down",
  "i already surrendered", "i've surrendered", "i have surrendered", "i've already surrendered",
  "i have already surrendered", "i already yielded", "i've yielded", "i have yielded",
  "count me out", "leave me out of this", "i'm out of this fight", "i'm out of this",
  "i want no part of this", "i want no more of this", "enough fighting", "no more fighting",
  "this fight is over for me",
  "not worth dying for", "isn't worth dying for", "is not worth dying for", "not worth my life",
  "i won't fight you", "i will not fight you", "i'm not fighting you", "i'm not going to fight",
  "i won't fight anymore", "i will not fight anymore", "i won't fight any more", "i'm not fighting anymore",
  "i'm done fighting", "i am done fighting", "we're done fighting", "we are done fighting",
  "i'm through fighting", "i don't want to fight", "i do not want to fight", "we don't want to fight",
  "we do not want to fight", "i can't fight anymore", "i cannot fight anymore", "we can't fight anymore",
  "we cannot fight anymore",
  "i'll take the peace", "i'll take your peace", "i will take the peace", "i'll take the offer",
  "i'll take your offer", "i will take your offer", "i'll take the deal", "i'll take your deal",
  "i'll take the way out", "i'll take that way out", "i'll take your mercy", "i'll take the mercy",
  "i accept your peace", "i accept the peace", "i accept your offer", "i accept the offer",
  "i accept your terms", "i accept the terms", "i accept your mercy", "i accept the truce",
  "i accept your truce", "i accept your deal", "i accept the deal", "we accept your offer",
  "we accept your terms", "we accept the truce", "i'll accept your offer", "i'll accept your terms",
  "i'll accept the truce", "i'll accept your mercy", "i'll accept the peace",
  "i'll follow the ceasefire", "i'll follow the truce", "i'll keep the peace", "i'll keep the truce",
  "i'll honor the truce", "i'll honour the truce", "i'll honor the ceasefire", "i'll honour the ceasefire",
  "i'll honor the peace", "i'll honour the peace", "peace it is", "truce it is", "ceasefire it is", "a truce, then", "truce, then", "peace, then", "we have a truce",
  "we have a deal", "you have a deal", "you've got a deal", "it's a deal",
  "you've got your peace", "you have your peace", "you've got your truce", "you have your truce",
  "you have my surrender", "let's end this peacefully", "let us end this peacefully",
  "call it a draw", "call it even",
  "i'm walking away", "i'll walk away",
  "i will walk away", "we're walking away", "i'll go quietly", "i'll leave quietly",
  "i'll leave peacefully", "i'll go peacefully",
  "please, no more", "please no more", "no more, please", "stop, please", "please, stop",
  "please stop fighting", "have mercy", "mercy, please", "please, mercy",
  "call off the attack", "call it off"
}

-- Said or thought: running from the fight. These use flee_combat.
local FLEE_PHRASES = {
  "i'm retreating", "i am retreating", "we're retreating", "we are retreating",
  "i'm fleeing", "i am fleeing", "we're fleeing", "we are fleeing",
  "i'm running away", "i am running away", "we're running away", "we are running away",
  "i'm getting out of here", "i am getting out of here", "we're getting out of here",
  "i'm out of here", "we're out of here", "every man for himself", "every one for themselves"
}

-- Said or thought, but only when nothing (or an ALLOWED_TAILS word) follows
-- in the clause.
local FINAL_PHRASES = {
  "i'm done", "i am done", "we're done", "we are done", "i'm through", "i am through",
  "i'm out", "i am out", "we're out", "i'm leaving", "i am leaving", "we're leaving",
  "i'll leave", "i will leave", "i'll go", "i will go", "you win", "standing down",
  "spare me", "spare us", "i've had enough", "i have had enough", "we've had enough",
  "i'm gone", "we're gone"
}

-- Not enough to end a fight unasked, but a yes once the party has called for
-- an end to it.
local RELUCTANT_PHRASES = {
  "i'm not dying for", "i am not dying for", "we're not dying for", "we are not dying for",
  "i'm not dying over", "we're not dying over", "not dying for nothing",
  "i won't die for", "i will not die for", "we won't die for", "i'm not going to die for",
  "we're not going to die for", "i'm not gonna die for", "i don't want to die", "we don't want to die",
  "i'm not throwing my life away", "i won't throw my life away", "not throwing my life away",
  "no point dying", "no point in dying", "no sense dying", "no sense in dying", "not worth dying",
  "not worth the blood", "not worth it", "ain't worth it", "isn't worth it",
  "i know when i'm beaten", "i know when i'm beat", "we're beaten", "i'm beaten",
  "you've made your point", "have it, then", "it's over for us"
}

-- "I lower my bow", "I'm laying down my sword": these, then a weapon within
-- three words.
local WEAPON_TALK = {
  "i lower my", "i'm lowering my", "i'll lower my", "i will lower my", "lowering my",
  "i drop my", "i'm dropping my", "i'll drop my", "dropping my",
  "i lay down my", "i'm laying down my", "i'll lay down my", "laying down my",
  "i put down my", "i'm putting down my", "i'll put down my", "putting down my",
  "i'll put away my", "i'm putting away my", "i sheathe my", "i'm sheathing my", "i'll sheathe my"
}

local WEAPON_WORDS = setOf({
  "bow", "bows", "shortbow", "longbow", "crossbow", "weapon", "weapons", "blade", "blades",
  "sword", "swords", "longsword", "greatsword", "shortsword", "axe", "axes", "greataxe",
  "handaxe", "mace", "club", "greatclub", "staff", "quarterstaff", "dagger", "daggers",
  "knife", "knives", "spear", "hammer", "warhammer", "maul", "scimitar", "rapier",
  "halberd", "glaive", "pike", "flail", "morningstar", "trident", "sickle", "whip",
  "javelin", "wand", "shield", "fists", "arrow", "bolt", "steel", "arms", "guard",
  "grip", "bowstring"
})

-- A question about peace, then one of these as the whole next sentence:
-- "You want peace? You've got it."
local PEACE_QUESTION_WORDS = {
  "peace", "truce", "mercy", "deal", "terms", "way out", "walk away", "surrender",
  "yield", "stop", "end this", "lay down", "put down", "lower", "leave", "go",
  "let us walk", "let me walk", "let us live", "let me live", "us gone", "me gone"
}
local PEACE_ANSWERS = setOf({
  "you've got it", "you have it", "you've got it then", "then you have it", "fine",
  "fine by me", "fine then", "done", "deal", "agreed", "so be it", "very well",
  "all right", "alright", "okay", "ok", "yes", "aye", "you win", "you have my word",
  "granted", "i accept", "accepted", "it's yours", "then take it", "we're gone", "i'm gone"
})

-- The same, as an answer to what someone in the party said. A yes to "drop
-- your weapon" ends it; a yes to "do you want to go on?" does not, a no does.
local OFFER_ANSWERS = setOf({
  "you've got it", "you got it", "you have it", "you've got it then", "you have it then",
  "fine", "fine by me", "fine then", "all right then", "alright then", "deal", "agreed",
  "you win", "you have my word", "granted", "i accept", "accepted", "we're gone", "i'm gone",
  "you've got your way", "you have your way", "no more", "it's yours"
})
local DEMAND_ANSWERS = setOf({
  "yes", "yeah", "aye", "okay", "ok", "all right", "alright", "very well", "as you wish",
  "as you say", "done", "whatever you say", "yes, yes", "all right, all right",
  "alright, alright", "okay, okay", "fine, fine"
})
local CONTINUE_ANSWERS = setOf({
  "no", "nah", "gods, no", "gods no", "hells, no", "hells no", "not anymore", "not any more",
  "not really", "i don't", "i do not", "no, i don't", "we don't", "not for this", "not for him",
  "not for her", "not for them"
})
-- A plain no to the offer outweighs whatever they think or do.
local DEMAND_REFUSALS = setOf({
  "no", "nah", "never", "not happening", "like hell", "like the hells", "no deal", "i refuse",
  "we refuse", "hells no", "gods no", "not yet", "i think not", "absolutely not", "piss off",
  "sod off", "go to hell", "go to the hells", "to the hells with you", "fuck you", "fuck off",
  "screw you", "not today", "not on your life"
})
local CONTINUE_REFUSALS = setOf({
  "yes", "yeah", "aye", "always", "of course", "damn right", "i do", "we do", "gladly",
  "with pleasure", "piss off", "sod off", "go to hell", "go to the hells", "fuck you", "fuck off",
  "screw you"
})
-- A sound before the answer: "Tch. You've got it." is already two sentences;
-- "Tch, fine" is one.
local ANSWER_LEAD_INS = {"tch", "bah", "ugh", "hmph", "argh", "damn it", "damn you", "damn", "gods", "hells",
  "well", "oh", "ah", "shit", "piss off", "all right", "alright", "okay", "fine", "yes", "yeah", "aye", "enough"}

-- Any of these said with it, and a grudging yes is not a yes.
local THREAT_PHRASES = {
  "kill you", "kill him", "kill her", "kill them", "kill your", "gut you", "cut you", "bleed you",
  "burn you", "break you", "crush you", "rip you", "tear you", "bury you", "end you", "finish you",
  "finish this", "finish it", "your head", "your blood", "your throat", "your corpse", "your grave",
  "your funeral", "then die", "you die", "you'll die", "you will die", "die first", "you're dead",
  "you are dead", "dead man", "dead woman", "come at me", "come and get", "come get", "come on then",
  "come on, then", "come take", "come and take", "try me", "try it", "make me", "bring it",
  "let's dance", "let's go", "fight me", "take you with me", "taking you with me", "one more step",
  "step closer", "come closer", "stay back", "not another step", "not a chance", "no chance",
  "you first", "yours first", "drop yours", "lower yours", "says who", "regret this", "regret it",
  "you'll regret", "you'll pay", "will pay for", "not afraid of you", "isn't over", "ain't over",
  "is not over", "not over yet", "far from over", "fight's not over", "have it your way", "blood for",
  "get your weapon", "draw your", "raise your", "on your guard", "defend yourself", "prove it",
  "come and", "come here", "earn it", "want me dead", "want my head", "show you", "teach you",
  "i'll kill", "i'll gut", "i'll cut", "i'll carve", "i'll rip", "i'll tear", "i'll break", "i'll burn",
  "i'll bury", "i'll end", "i'll skin", "i'll feed", "i'll finish", "i'll have your", "i'll take your head"
}
-- In a thought: they mean to go on once it suits them.
local THOUGHT_THREATS = {
  "i'll kill", "i will kill", "going to kill", "gonna kill", "i'll gut", "i'll cut", "i'll strike",
  "i'll stab", "i'll put a", "wait until", "wait till", "the moment he", "the moment she",
  "the moment they", "as soon as he", "as soon as she", "as soon as they", "when he turns",
  "when she turns", "when they turn", "his back", "her back", "their backs", "first chance",
  "isn't looking", "aren't looking", "not looking", "get close", "gets close", "come closer",
  "closer", "an opening", "keep fighting", "fight on", "not done", "not finished"
}
-- Lowered, but not given up.
local HESITATION_WORDS = setOf({
  "slightly", "inch", "inches", "fraction", "hair", "halfway", "half", "barely", "bit",
  "little", "touch", "almost", "nearly", "partway", "ready", "still", "warily", "but"
})

-- In *asterisks*: giving up a weapon (counts on its own) ...
local DROPPING_VERBS = setOf({
  "drop", "drops", "dropping", "dropped", "sheathe", "sheathes", "sheathing", "sheathed",
  "sheath", "sheaths", "holsters"
})
-- ... only lowering it (counts when the words are about ending the fight:
-- someone also lowers a bow once the enemy they shot is down) ...
local LOWERING_VERBS = setOf({
  "lower", "lowers", "lowering", "lowered", "unnocks", "unnocking", "relaxes", "relaxing"
})
-- ... or "throws/sets/lays/puts/tosses/lets <weapon> down/aside/away".
local PUTTING_VERBS = setOf({
  "throw", "throws", "throwing", "toss", "tosses", "tossing", "set", "sets", "setting",
  "lay", "lays", "laying", "put", "puts", "putting", "let", "lets", "letting"
})
local PUTTING_WAYS = setOf({"down", "aside", "away", "fall", "drop", "ground", "floor", "dirt"})
-- ... or "drives/plants/jams <weapon> into the dirt": counts like lowering it.
local PLANTING_VERBS = setOf({
  "drive", "drives", "driving", "drove", "plant", "plants", "planting", "jam", "jams", "jamming",
  "bury", "buries", "burying", "sink", "sinks", "sinking", "stick", "sticks", "sticking",
  "rest", "rests", "resting", "ground", "grounds", "grounding"
})
local GROUND_WORDS = setOf({"ground", "floor", "dirt", "earth", "mud", "sand", "flagstones", "grass", "soil"})
-- "lowers his spear at you", "lowers the bow toward Gale": taking aim.
local AIMING_WORDS = setOf({"at", "toward", "towards", "against"})
local AIM_BETWEEN_WORDS = setOf({"straight", "directly", "level", "right", "squarely", "tip", "point"})
local OWN_SIDE_WORDS = setOf({"ground", "floor", "dirt", "earth", "mud", "sand", "stone", "stones", "side", "sides", "feet", "hip", "thigh", "boots"})
-- ... or open, empty or raised hands.
local OPEN_HANDS = {
  "hands open", "open hands", "open-handed", "palms up", "palms open", "palms out",
  "palms forward", "empty hands", "hands empty", "hands raised", "hands up",
  "raises his hands", "raises her hands", "raises their hands", "raises both hands",
  "raising his hands", "raising her hands", "raising their hands", "raising both hands",
  "holds up his hands", "holds up her hands", "holds up their hands", "holds up both hands",
  "puts his hands up", "puts her hands up", "puts their hands up",
  "shows his hands", "shows her hands", "shows their hands", "shows his empty hands",
  "shows her empty hands", "shows their empty hands", "in surrender", "surrenders", "yields"
}
-- An action with any of these is not standing down (aiming, attacking,
-- casting, hiding something, or hands thrown up in anger).
local ACTION_VETO_WORDS = setOf({
  "aim", "aims", "aiming", "sights", "sighting", "nocks", "nocking", "draws", "drawing",
  "fires", "firing", "shoots", "shooting", "looses", "loosing", "charges", "charging",
  "lunges", "lunging", "swings", "swinging", "strikes", "striking", "stabs", "stabbing",
  "slashes", "slashing", "attacks", "attacking", "readies", "readying", "cast", "casts",
  "casting", "spell", "incants", "incanting", "chants", "chanting", "magic", "arcane",
  "glow", "glows", "glowing", "crackle", "crackles", "crackling", "flame", "flames",
  "lightning", "energy", "sigil", "eldritch", "hidden", "concealed", "feint", "feints",
  "grips", "gripping", "tightens", "exasperation", "frustration", "disgust", "anger",
  "rage", "fury", "mocking", "mock", "mockingly"
})
-- A lowered weapon alone can be someone done shooting a dead enemy. It counts
-- only when the line or the thought is about ending the fight.
local PEACE_CONTEXT = {
  "peace", "peaceful", "peacefully", "truce", "mercy", "surrender", "surrendered",
  "yield", "yielded", "stand down", "standing down", "give up", "offer", "offering",
  "terms", "deal", "way out", "lay down", "put down", "spare", "spared", "fine",
  "alright", "all right", "okay", "enough", "you win", "talk", "listen", "easy",
  "attention", "parley", "negotiate", "agreement", "no more", "not worth", "end this",
  "walk away", "stop fighting", "live"
}

local ACTION_VETO_PHRASES = {
  "behind his back", "behind her back", "behind their back", "reaches for", "palms a",
  "slips a", "takes aim", "lets fly", "still raised", "raises his weapon", "raises her weapon",
  "raises their weapon", "levels", "points"
}

-- In *asterisks*: running from the fight. Only the forms an NPC uses for
-- their own actions ("flees", "runs off"); "the goblins flee" or "the
-- fleeing bandit" is someone else.
local FLEE_ACTION_PHRASES = {
  "turns and flees", "turns and runs", "turns tail", "breaks and runs", "takes off running",
  "makes a run for it", "makes a break for it", "flees", "fleeing",
  "runs away", "running away", "runs off", "running off", "bolts away", "bolts off",
  "walks away", "walking away", "walks off", "storms off", "stalks off",
  "limps away", "limps off", "staggers away", "staggers off", "stumbles away", "stumbles off",
  "crawls away", "crawling away", "scrambles away", "scrambling away",
  "abandons the fight", "abandons the battle", "leaves the fight", "leaves the battle",
  "quits the fight", "withdraws from the fight", "withdraws from the battle",
  "retreats from the fight", "retreats from the battle"
}
-- The word right before it must show the speaker is the one running: the
-- action starts there, or after a comma, or after one of these. (A single
-- word before it is taken as their own name: "*Barton flees*".)
local FLEE_LEAD_WORDS = setOf({
  "and", "then", "before", "simply", "just", "quickly", "finally", "immediately",
  "suddenly", "silently", "quietly", "slowly", "wordlessly", "abruptly", "promptly", "instead"
})
local FLEE_FIRST_WORDS = setOf({"he", "she", "they", "it"})
-- Anywhere before it in the action: someone else running ("*laughs as she
-- flees*"), or not actually doing it ("*tries to flee*").
local FLEE_NOT_THEM_WORDS = setOf({
  "as", "while", "watches", "watching", "sees", "seeing", "lets", "letting", "until",
  "when", "whenever", "if", "unless", "once", "eyes", "eyeing", "glares", "glaring",
  "stares", "staring", "chases", "chasing", "follows", "following", "tries", "trying",
  "attempts", "attempting", "pretends", "pretending", "feigns", "feigning", "almost",
  "nearly", "considers", "considering", "wants"
})
-- A single word before it that is not a name ("*the fleeing goblin*").
local NOT_A_NAME = setOf({
  "the", "a", "an", "his", "her", "their", "its", "my", "your", "our", "to", "about",
  "at", "after", "of", "for", "from", "with", "not", "never"
})
-- Moving for the fight, not away from it: cover, flanking, hiding, dodging
-- something, or coming back.
local FLEE_VETO_WORDS = setOf({
  "behind", "cover", "flank", "flanks", "flanking", "position", "reposition", "repositions",
  "repositioning", "distance", "regroup", "regroups", "regrouping", "ambush", "help", "aid",
  "rally", "raised", "shadow", "shadows", "hide", "hides", "hiding", "stealth", "unseen",
  "invisible", "fire", "fireball", "blast", "explosion", "acid", "web", "grease", "smoke",
  "cloud", "spray", "returns", "returning"
})
local FLEE_VETO_PHRASES = {"circles back", "doubles back", "comes back", "turns back", "high ground"}
-- ACTION_VETO_WORDS that are only feelings: someone can storm off in disgust.
local FEELING_WORDS = setOf({
  "grips", "gripping", "tightens", "exasperation", "frustration", "disgust", "anger",
  "rage", "fury", "mocking", "mock", "mockingly"
})

-- Plans to trick and first-person refusals, said or thought.
local VETO_PHRASES = {
  "i'll pretend", "i pretend", "pretend to", "pretending to", "i'll feign", "feign", "feigning",
  "play along", "playing along", "let them think i", "let him think i", "let her think i",
  "make them think i", "make him think i", "make her think i",
  "once they turn their backs", "when they turn their backs", "once his back is turned",
  "when his back is turned", "once her back is turned", "when her back is turned",
  "once they let their guard down", "when they let their guard down",
  "once they lower their guard", "when they lower their guard",
  "wait for an opening", "waiting for an opening", "i'll find an opening", "bide my time",
  "biding my time", "buy time", "buying time", "stall them", "stalling them",
  "then i strike", "then i'll strike", "then i'll attack", "then i'll kill",
  "stab them in the back", "stab him in the back", "stab her in the back",
  "fake surrender", "false surrender", "fake my surrender", "faking", "lure them",
  "catch them off guard", "catch him off guard", "catch her off guard", "trick them", "fool them",
  "i'll never surrender", "i will never surrender", "i won't surrender", "i will not surrender",
  "i'm not surrendering", "i am not surrendering", "we won't surrender", "we will not surrender",
  "we'll never surrender", "i'll never yield", "i will never yield", "i won't yield",
  "i will not yield", "i'm not yielding", "we won't yield", "i won't give up",
  "i will not give up", "i'm not giving up", "i am not giving up", "i won't stand down",
  "i will not stand down", "i'm not standing down", "i won't back down", "i will not back down",
  "i'm not backing down", "i'm not done", "i am not done", "we're not done", "we are not done",
  "not done yet", "far from done", "i'm not finished", "i am not finished",
  "i'd rather die", "i would rather die", "over my dead body", "i'll fight to the",
  "we fight to the", "i'll keep fighting", "i will keep fighting", "my last breath",
  "but i will fight", "but i'll fight", "but i will if", "but i'll do it", "but i have to",
  "but i must"
}

-- Spoken only: calls to keep fighting.
local SPOKEN_VETO_PHRASES = {
  "never surrender", "never yield", "never give up", "no surrender", "keep fighting",
  "fight on", "to the death", "kill them all", "finish them", "finish him", "finish her",
  "attack!", "charge!", "at them!", "get them!"
}

-- Is the phrase found at first..last a decision, judged by what is around it?
-- sentence: the sentence text; final: it must end its clause.
local function stands(sentence, first, last, final)
  local before = sentence:sub(1, first - 1)
  for _, report in ipairs(OWN_REPORTS) do
    local from, to = findWords(before, report)
    if from ~= nil then
      local between = trim((before:sub(to + 1):gsub("[,:]", " ")))
      if between == "" or between == "that" then
        before = before:sub(1, from - 1)
        break
      end
    end
  end
  for word in before:gmatch("[%w']+") do
    if NOT_YET_WORDS[word] then
      return false
    end
  end
  if before:find('"', 1, true) ~= nil then
    return false -- inside a quote: someone else's words
  end
  -- The phrase's own clause: after the last comma, dash or colon before it,
  -- up to the next one after it.
  local clauseStart = 1
  for position in before:gmatch("()[,:]") do
    clauseStart = position + 1
  end
  for position in before:gmatch("() %- ") do
    clauseStart = math.max(clauseStart, position + 3)
  end
  local clauseBefore = before:sub(clauseStart)
  for word in clauseBefore:gmatch("[%w']+") do
    if NEGATION_WORDS[word] or word:find("n't", 1, true) ~= nil then
      return false
    end
    if final and not LEAD_IN_WORDS[word] then
      return false
    end
  end
  local after = sentence:sub(last + 1)
  local tail = trim((after:match("^([^,:]*)") or ""):gsub(" %- .*$", ""))
  for _, reversing in ipairs(REVERSING_TAILS) do
    if tail:sub(1, #reversing) == reversing then
      return false
    end
  end
  if final and not ALLOWED_TAILS[tail] then
    return false
  end
  return true
end

local function firstStanding(sentence, phrases, final)
  for _, phrase in ipairs(phrases) do
    local from = 1
    while true do
      local first, last = findWords(sentence, phrase, from)
      if first == nil then
        break
      end
      if stands(sentence, first, last, final) then
        return phrase
      end
      from = first + 1
    end
  end
  return nil
end

local function weaponWithin(words, index, count)
  for offset = 1, count do
    local word = words[index + offset]
    if word == nil then
      return false
    end
    if WEAPON_WORDS[word] then
      return true
    end
  end
  return false
end

local RAISING_VERBS = setOf({
  "raise", "raises", "raising", "lift", "lifts", "lifting", "heft", "hefts", "hefting", "level",
  "levels", "leveling", "levelling", "brandish", "brandishes", "brandishing", "shoulders", "hoists",
  "twirls", "spins", "cocks", "reloads", "loads", "loading", "reloading"
})
local BREATHS = setOf({"breath", "breaths", "blood"})
local LOOKS = setOf({"glance", "glances", "look", "looks", "eye", "eyes", "gaze", "wary"})

-- Does this action aim, attack or cast? "draws a ragged breath" and "casts a
-- glance" don't. withFeelings: anger and a tightened grip count too.
local function attacksIn(words, withFeelings)
  for index, word in ipairs(words) do
    if ACTION_VETO_WORDS[word] and (withFeelings or not FEELING_WORDS[word]) then
      local harmless = nil
      if word == "draws" or word == "drawing" then
        harmless = BREATHS
      elseif word == "cast" or word == "casts" or word == "casting" then
        harmless = LOOKS
      end
      local fine = false
      for offset = 1, 4 do
        fine = fine or (harmless ~= nil and harmless[words[index + offset] or ""] == true)
      end
      if not fine then
        return true
      end
    end
  end
  return false
end

-- "lowers his spear at you": the weapon after words[index] ends up pointed at
-- someone, not at the ground or their own side.
local function lowersAtSomeone(words, index)
  local weapon = nil
  for offset = 1, 3 do
    if WEAPON_WORDS[words[index + offset] or ""] then
      weapon = index + offset
      break
    end
  end
  if weapon == nil then
    return false
  end
  -- Right after the weapon ("lowers bow, glances at" is a glance), or after
  -- one word such as "straight" or "level".
  local aim = weapon + 1
  if not AIMING_WORDS[words[aim] or ""] and AIM_BETWEEN_WORDS[words[aim] or ""] then
    aim = aim + 1
  end
  if not AIMING_WORDS[words[aim] or ""] then
    return false
  end
  for further = 1, 3 do
    if OWN_SIDE_WORDS[words[aim + further] or ""] then
      return false
    end
  end
  return true
end

local function weaponTalk(sentence)
  for _, phrase in ipairs(WEAPON_TALK) do
    local first, last = findWords(sentence, phrase)
    if first ~= nil and stands(sentence, first, last, false) then
      local rest = wordsOf(sentence:sub(last + 1))
      if weaponWithin(rest, 0, 3) then
        return phrase .. " " .. table.concat(rest, " ", 1, math.min(#rest, 3))
      end
    end
  end
  return nil
end

-- Spoken words or a thought. Returns the phrase that decided it and its
-- kind ("flee" or "leave"), or nil.
local function peaceIn(text)
  local sentences = sentencesOf(text)
  for index, sentence in ipairs(sentences) do
    if not sentence.question then
      local previous = sentences[index - 1]
      if previous ~= nil and previous.question and PEACE_ANSWERS[sentence.text]
          and containsAny(previous.text, PEACE_QUESTION_WORDS) ~= nil then
        return previous.text .. "? " .. sentence.text, "leave"
      end
      local fled = firstStanding(sentence.text, FLEE_PHRASES, false)
      if fled ~= nil then
        return fled, "flee"
      end
      local hit = firstStanding(sentence.text, PEACE_PHRASES, false)
        or firstStanding(sentence.text, FINAL_PHRASES, true)
        or weaponTalk(sentence.text)
      if hit ~= nil then
        return hit, "leave"
      end
    end
  end
  return nil, nil
end

-- One *action*. Returns the words when the speaker runs from the fight in it.
local function fleeAction(action)
  local words = wordsOf(action)
  for _, word in ipairs(words) do
    if FLEE_VETO_WORDS[word] or (ACTION_VETO_WORDS[word] and not FEELING_WORDS[word]) then
      return nil
    end
  end
  if containsAny(action, FLEE_VETO_PHRASES) ~= nil or containsAny(action, ACTION_VETO_PHRASES) ~= nil then
    return nil
  end
  for _, phrase in ipairs(FLEE_ACTION_PHRASES) do
    local from = 1
    while true do
      local first, last = findWords(action, phrase, from)
      if first == nil then
        break
      end
      local before = trim(action:sub(1, first - 1))
      local beforeWords = wordsOf(before)
      local previous = beforeWords[#beforeWords]
      local them = false
      for _, word in ipairs(beforeWords) do
        if FLEE_NOT_THEM_WORDS[word] then
          them = true
          break
        end
      end
      local theirs = before == "" or before:sub(-1) == ","
        or FLEE_LEAD_WORDS[previous or ""] == true
        or (#beforeWords == 1 and (FLEE_FIRST_WORDS[previous] or not NOT_A_NAME[previous]))
      if theirs and not them then
        local rest = wordsOf(action:sub(last + 1))
        local tail = table.concat(rest, " ", 1, math.min(#rest, 3))
        return trim(phrase .. " " .. tail)
      end
      from = first + 1
    end
  end
  return nil
end

-- One *action*. Returns a description when it gives up a weapon or shows
-- open hands, and whether that counts on its own ("strong") or only with
-- words about ending the fight ("weak"). nil when it is neither.
local function standDownAction(action)
  local words = wordsOf(action)
  if attacksIn(words, true) then
    return nil
  end
  if containsAny(action, ACTION_VETO_PHRASES) ~= nil then
    return nil
  end
  local weak = nil
  for index, word in ipairs(words) do
    if DROPPING_VERBS[word] and weaponWithin(words, index, 3) then
      return table.concat(words, " ", index, math.min(#words, index + 3)), "strong"
    end
    if PUTTING_VERBS[word] and weaponWithin(words, index, 4) then
      for offset = 1, 6 do
        if PUTTING_WAYS[words[index + offset] or ""] then
          return table.concat(words, " ", index, math.min(#words, index + offset)), "strong"
        end
      end
    end
    if weak == nil and LOWERING_VERBS[word] and weaponWithin(words, index, 3)
        and not lowersAtSomeone(words, index) then
      weak = table.concat(words, " ", index, math.min(#words, index + 3))
    end
    if weak == nil and PLANTING_VERBS[word] and weaponWithin(words, index, 3) then
      for offset = 2, 9 do
        if GROUND_WORDS[words[index + offset] or ""] then
          weak = table.concat(words, " ", index, math.min(#words, index + offset))
          break
        end
      end
    end
  end
  local hands = containsAny(action, OPEN_HANDS)
  if hands ~= nil then
    return hands, "strong"
  end
  if weak ~= nil then
    return weak, "weak"
  end
  return nil, nil
end

-- "tch, fine" -> "fine"
local function answerText(sentence)
  local text = trim((sentence:gsub("^[%-%s]+", ""):gsub("[%-%s,]+$", "")))
  for _, lead in ipairs(ANSWER_LEAD_INS) do
    local first, last = findWords(text, lead)
    if first == 1 and last < #text and text:sub(last + 1):match("^%s*[,%-]") ~= nil then
      return trim((text:sub(last + 1):gsub("^[%s,%-]+", "")))
    end
  end
  return text
end

local function isAnswer(text, offer)
  if text == nil or text == "" then
    return false
  end
  return OFFER_ANSWERS[text] == true
    or (offer == "demand" and DEMAND_ANSWERS[text] == true)
    or (offer == "continue" and CONTINUE_ANSWERS[text] == true)
end

-- What only counts once someone in the party has called for an end to the
-- fight. offer: "demand" ("drop your weapon"), "continue" ("do you want to
-- go on with this?") or "other". Returns a verdict or nil.
local function yesToOffer(words, actions, thought, offer)
  local spokenThreat = containsAny(words, THREAT_PHRASES)
  for _, action in ipairs(actions) do
    spokenThreat = spokenThreat or containsAny(action, THREAT_PHRASES)
  end
  if spokenThreat ~= nil then
    return nil
  end
  for _, action in ipairs(actions) do
    local did = wordsOf(action)
    if attacksIn(did, false) or containsAny(action, ACTION_VETO_PHRASES) ~= nil then
      return nil
    end
    for index, word in ipairs(did) do
      if RAISING_VERBS[word] and weaponWithin(did, index, 3) and not action:find("shield", 1, true) then
        return nil
      end
    end
  end
  if thought ~= "" and containsAny(thought, THOUGHT_THREATS) ~= nil then
    return nil
  end
  local sentences = sentencesOf(words)
  local asks = false
  for _, sentence in ipairs(sentences) do
    asks = asks or sentence.question
    local rest = answerText(sentence.text)
    if (offer ~= "continue" and (DEMAND_REFUSALS[sentence.text] or DEMAND_REFUSALS[rest]))
        or (offer ~= "demand" and (CONTINUE_REFUSALS[sentence.text] or CONTINUE_REFUSALS[rest])) then
      return nil
    end
  end
  for index, sentence in ipairs(sentences) do
    if not sentence.question then
      -- "You want my attention? You've got it!" answers their own question,
      -- not the offer.
      local previous = sentences[index - 1]
      local answersThemselves = previous ~= nil and previous.question
        and containsAny(previous.text, PEACE_QUESTION_WORDS) == nil
      if not answersThemselves
          and (isAnswer(sentence.text, offer) or isAnswer(answerText(sentence.text), offer)) then
        return {leave = true, matched = sentence.text, where = "said", kind = "leave", offer = offer}
      end
      local reluctant = firstStanding(sentence.text, RELUCTANT_PHRASES, false)
      if reluctant ~= nil then
        return {leave = true, matched = reluctant, where = "said", kind = "leave", offer = offer}
      end
    end
  end
  if not asks then
    for _, action in ipairs(actions) do
      local hit = standDownAction(action)
      if hit ~= nil then
        local hesitates = false
        for _, word in ipairs(wordsOf(action)) do
          hesitates = hesitates or HESITATION_WORDS[word] == true
        end
        if not hesitates then
          return {leave = true, matched = hit, where = "did", kind = "leave", offer = offer}
        end
      end
    end
  end
  for _, sentence in ipairs(sentencesOf(thought)) do
    if not sentence.question then
      local reluctant = firstStanding(sentence.text, RELUCTANT_PHRASES, false)
      if reluctant ~= nil then
        return {leave = true, matched = reluctant, where = "thought", kind = "leave", offer = offer}
      end
    end
  end
  return nil
end

function Withdrawal.UseThoughts()
  return getConfig().PeaceDetectionUsesThoughts ~= false
end

--- Reads a spoken line (actions in *asterisks* included) and the thought
--- that came with it. Returns a table:
---   leave   true when the speaker is clearly out of the fight
---   matched the words that decided it (or the veto that stopped it)
---   where   "said", "did" or "thought"
---   kind    "flee" (they run: flee_combat) or "leave" (leave_combat)
---   reason  why not ("veto", "no_match") when leave is false
--- offer: how someone in the party lately called for an end to the fight
--- ("demand", "continue" or "other"; see CombatTalkService.lua), or nil.
function Withdrawal.Assess(speech, thoughts, offer)
  local spoken = normalizedText(speech)
  local thought = ""
  if Withdrawal.UseThoughts() then
    thought = normalizedText((tostring(thoughts or ""):gsub("%*", " ")))
  end
  local actions, words = splitActions(spoken)

  local veto = containsAny(words, SPOKEN_VETO_PHRASES) or containsAny(words, VETO_PHRASES)
  local vetoWhere = "said"
  if veto == nil and thought ~= "" then
    veto = containsAny(thought, VETO_PHRASES)
    vetoWhere = "thought"
  end
  if veto == nil then
    for _, action in ipairs(actions) do
      veto = containsAny(action, VETO_PHRASES)
      if veto ~= nil then
        vetoWhere = "did"
        break
      end
    end
  end
  if veto ~= nil then
    return {leave = false, reason = "veto", matched = veto, where = vetoWhere}
  end

  local hit, kind = peaceIn(words)
  local fled = nil
  for _, action in ipairs(actions) do
    fled = fleeAction(action)
    if fled ~= nil then
      break
    end
  end
  if hit ~= nil then
    return {leave = true, matched = hit, where = "said", kind = fled ~= nil and "flee" or kind}
  end
  if fled ~= nil then
    return {leave = true, matched = fled, where = "did", kind = "flee"}
  end
  local aboutPeace = nil
  for _, action in ipairs(actions) do
    local strength
    hit, strength = standDownAction(action)
    if hit ~= nil then
      if aboutPeace == nil then
        aboutPeace = containsAny(words, PEACE_CONTEXT) ~= nil
          or (thought ~= "" and containsAny(thought, PEACE_CONTEXT) ~= nil)
      end
      if strength == "strong" or aboutPeace then
        return {leave = true, matched = hit, where = "did", kind = "leave"}
      end
    end
  end
  if thought ~= "" then
    hit, kind = peaceIn(thought)
    if hit ~= nil then
      return {leave = true, matched = hit, where = "thought", kind = kind}
    end
  end
  if offer ~= nil then
    local yes = yesToOffer(words, actions, thought, offer)
    if yes ~= nil then
      return yes
    end
  end
  return {leave = false, reason = "no_match"}
end

-- For LeaveAreaService.lua, which reads lines the same way.
Withdrawal.Text = {
  normalized = normalizedText,
  splitActions = splitActions,
  sentences = sentencesOf,
  words = wordsOf,
  find = findWords,
  containsAny = containsAny,
  stands = stands,
  runs = fleeAction,
  saysYes = function(sentence)
    return isAnswer(sentence, "demand") or isAnswer(answerText(sentence), "demand")
  end,
  saysNo = function(sentence)
    return DEMAND_REFUSALS[sentence] == true or DEMAND_REFUSALS[answerText(sentence)] == true
  end
}

--- Kept for anything that still asks the old question about one line.
function Withdrawal.LooksLikeWithdrawalLine(text)
  local verdict = Withdrawal.Assess(text, nil)
  return verdict.leave == true, verdict.matched
end

-- ---------------------------------------------------------------------------
-- In the game
-- ---------------------------------------------------------------------------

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

function Withdrawal.Enabled()
  local value, found = mcmSetting(SETTING_ID)
  if found then
    return value == true
  end
  return getConfig().AutoCombatWithdrawalDetectionEnabled ~= false
end

local function queryBool(callback)
  local ok, value = pcall(callback)
  return ok and (value == true or tonumber(value) == 1)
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
  return name ~= "" and name or tostring(guid)
end

local function onPartySide(speaker)
  local hostOk, host = pcall(function() return Osi.GetHostCharacter() end)
  if hostOk and uuidOf(host) ~= nil and uuidOf(host) == uuidOf(speaker) then
    return true
  end
  return queryBool(function() return Osi.IsPartyMember(speaker, 1) end)
    or queryBool(function() return Osi.IsPartyFollower(speaker) end)
end

Withdrawal.RecentAttempts = Withdrawal.RecentAttempts or {}
Withdrawal.RecentThoughts = Withdrawal.RecentThoughts or {}

local function pruneRecent(now, windowMs)
  local pruneAfter = math.max(windowMs * 2, 30000)
  for key, seenAt in pairs(Withdrawal.RecentAttempts) do
    if now - (tonumber(seenAt) or 0) > pruneAfter then
      Withdrawal.RecentAttempts[key] = nil
    end
  end
  for key, entry in pairs(Withdrawal.RecentThoughts) do
    if type(entry) ~= "table" or now - (tonumber(entry.at) or 0) > THOUGHT_KEEP_MS then
      Withdrawal.RecentThoughts[key] = nil
    end
  end
end

local function takeThoughts(speaker)
  local key = uuidOf(speaker)
  local entry = key ~= nil and Withdrawal.RecentThoughts[key] or nil
  if type(entry) ~= "table" then
    return nil
  end
  Withdrawal.RecentThoughts[key] = nil
  if monotonicMs() - (tonumber(entry.at) or 0) > THOUGHT_KEEP_MS then
    return nil
  end
  return entry.text
end

local function leavesFight(speaker, speech, thoughts)
  if not Withdrawal.Enabled() then
    return false, "disabled"
  end
  if not isGuid(speaker) then
    return false, "no_speaker"
  end
  if onPartySide(speaker) then
    -- The player's own lines and companions' lines never take anyone out.
    return false, "party"
  end
  if not queryBool(function() return Osi.IsInCombat(speaker) end) then
    return false, "not_in_combat"
  end

  local offer = nil
  if BG3AI.CombatTalk ~= nil and BG3AI.CombatTalk.OfferFor ~= nil then
    local offerOk, kind = pcall(BG3AI.CombatTalk.OfferFor, speaker)
    offer = offerOk and kind or nil
  end
  local verdict = Withdrawal.Assess(speech, thoughts, offer)
  if not verdict.leave then
    if verdict.reason == "veto" then
      log(tostring(speaker) .. " stays in the fight (" .. tostring(verdict.where) .. ": \""
        .. tostring(verdict.matched) .. "\")")
    end
    return false, verdict.reason
  end

  local windowMs = tonumber(getConfig().AutoCombatWithdrawalDedupeWindowMs) or 30000
  if windowMs < 0 then
    windowMs = 0
  end
  local now = monotonicMs()
  pruneRecent(now, windowMs)
  local key = uuidOf(speaker) or tostring(speaker)
  local last = tonumber(Withdrawal.RecentAttempts[key])
  if windowMs > 0 and last ~= nil and now - last < windowMs then
    return false, "recent"
  end
  Withdrawal.RecentAttempts[key] = now

  local name = displayName(speaker)
  local because = tostring(verdict.where) .. ": \"" .. tostring(verdict.matched) .. "\""
  local fleeing = verdict.kind == "flee"
  if queryBool(function() return Osi.IsBoss(speaker) end) then
    say(name .. (fleeing and " tried to run (" or " sounded ready to stop (") .. because
      .. "), but bosses stay in the fight.")
    return false, "boss"
  end
  if BG3AI.Actions == nil or BG3AI.Actions.Execute == nil then
    log("BG3AI.Actions.Execute unavailable, cannot take " .. name .. " out of the fight")
    return false, "no_action_service"
  end

  -- Running: flee_combat takes them out of the fight and sends them away
  -- from the nearest enemy. Otherwise they stay where they are.
  say(name .. (fleeing and " runs from the fight (" or " steps out of the fight (") .. because .. ").")
  local ok, err = pcall(function()
    BG3AI.Actions.Execute({
      action = fleeing and "flee_combat" or "leave_combat",
      request_id = "BG3AI_AutoCombatWithdrawal_" .. tostring(now),
      arguments = {
        actor_guid = speaker,
        source = fleeing and "flee_detection" or "peace_detection",
        matched_phrase = verdict.matched
      }
    })
  end)
  if not ok then
    say("taking " .. name .. " out of the fight failed: " .. tostring(err))
    return false, "error"
  end
  return true, verdict
end

--- Decides whether `speaker` leaves their fight over this line and thought,
--- and if so takes them out. Returns true, or false and why not.
function Withdrawal.Consider(speaker, speech, thoughts)
  local left, info = leavesFight(speaker, speech, thoughts)
  -- Someone who has given up may be saying that they leave the area too.
  if BG3AI.LeaveArea ~= nil and BG3AI.LeaveArea.OnLine ~= nil then
    local ok, err = pcall(BG3AI.LeaveArea.OnLine, speaker, speech, thoughts)
    if not ok then
      log("LeaveArea.OnLine failed: " .. tostring(err))
    end
  end
  return left, info
end

--- From BridgeService (speak.json): the app's line and thought for a
--- speaker. A thought with no spoken line is judged now; otherwise it is kept
--- for when the line is actually spoken (OnSpeechSpoken).
function Withdrawal.NoteLine(speaker, speech, thoughts)
  local key = uuidOf(speaker)
  if key == nil then
    return
  end
  local thought = trim(thoughts)
  if trim(speech) == "" then
    if thought ~= "" then
      Withdrawal.Consider(speaker, "", thought)
    end
    return
  end
  if thought ~= "" then
    Withdrawal.RecentThoughts[key] = {text = thought, at = monotonicMs()}
  end
end

--- Called from SpeechService.lua (Speech.SpeakNow) every time a line is
--- actually spoken, with the resolved speaker GUID and the spoken text.
function Withdrawal.OnSpeechSpoken(speaker, text)
  if BG3AI.CombatTalk ~= nil and BG3AI.CombatTalk.OnSpoken ~= nil then
    -- Someone in the party calling for an end to the fight: enemies' next
    -- lines are read as answers to it.
    pcall(BG3AI.CombatTalk.OnSpoken, speaker, text)
  end
  if BG3AI.LeaveArea ~= nil and BG3AI.LeaveArea.OnSpoken ~= nil then
    pcall(BG3AI.LeaveArea.OnSpoken, speaker, text)
  end
  Withdrawal.Consider(speaker, text, takeThoughts(speaker))
end

-- !bg3ai_peace_test <line> [|| <thought> [|| <what you said before>]]: what
-- the detector makes of it.
Ext.RegisterConsoleCommand("bg3ai_peace_test", function(_, ...)
  local text = table.concat({...}, " ")
  local speech, thought = text:match("^(.-)%s*||%s*(.*)$")
  if speech == nil then
    speech, thought = text, ""
  end
  local offer = nil
  local thoughtOnly, before = thought:match("^(.-)%s*||%s*(.*)$")
  if thoughtOnly ~= nil then
    thought = thoughtOnly
    if BG3AI.CombatTalk ~= nil and BG3AI.CombatTalk.OfferIn ~= nil then
      offer = BG3AI.CombatTalk.OfferIn(before)
      say(offer ~= nil and "\"" .. before .. "\" calls for an end to the fight (" .. offer .. ")."
        or "\"" .. before .. "\" does not read as calling for an end to the fight.")
    end
  end
  local verdict = Withdrawal.Assess(speech, thought, offer)
  if verdict.leave then
    say((verdict.kind == "flee" and "would run from the fight (" or "would leave the fight (")
      .. tostring(verdict.where) .. ": \"" .. tostring(verdict.matched) .. "\")")
  elseif verdict.reason == "veto" then
    say("would stay: " .. tostring(verdict.where) .. " \"" .. tostring(verdict.matched) .. "\"")
  else
    say("would stay: nothing in it reads as giving up, accepting peace or running")
  end
  say("detector is " .. (Withdrawal.Enabled() and "on" or "off") .. "; thoughts "
    .. (Withdrawal.UseThoughts() and "read" or "ignored") .. ".")
end)

return Withdrawal
