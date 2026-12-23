-- LeaveAreaService.lua
--
-- Enemies who have given up can be talked into leaving the area, and those
-- who hold a grudge can come back for revenge.
--
-- LEAVING (MCM: Fights > "Enemies who gave up leave when talked into it")
--   1. Someone in the party tells them to go: "Leave this place and never
--      return", "Torgga, you can go". Said during the fight it still holds
--      once they have given up. By name, or everyone who gave up nearby.
--   2. Their answer decides, in words or *actions*: "We're gone", "Fine",
--      "*heads for the stairs*"; or "I'm not leaving", and they stay. "We"
--      speaks for the others who were told to go, unless they say otherwise.
--      Whoever hasn't answered is asked for an answer through the app, twice
--      at most. Someone who gave up and says "I'm leaving" on their own goes
--      too, and so does an enemy who runs from a fight.
--   3. They run out of sight and are gone, the way the base game sends people
--      away (PROC_DisappearOutOfSight). Keys and story items stay with you,
--      and quests that count defeated enemies stop counting them.
--   "Mari, wait!" or "don't go" stops them while they are still there.
--
-- COMING BACK (MCM: Fights > "Enemies who left can come back for revenge")
--   What they say and think after giving up is read for a grudge ("for now",
--   "this isn't over") or good will ("thank you"). With a grudge they may
--   join a later fight in the same region against you: a 20 % chance for each
--   of the first four fights, 30 % for the next three, then certain. Not in
--   camp, not in a fight with a boss, only once each, and at most three
--   together. They are healed and at least your level.
--
-- Saved in PersistentVars.BG3AILeftArea: uuid -> {guid, name, state (nil,
-- "going", "gone" or "back"), region, left_at, group, fights, feelings (above
-- 0: a grudge), grudge (the words), returned}.
--
-- Console: !bg3ai_leavers lists them; "test <line>" shows how a line reads;
-- "go <name>" sends someone away; "here <name>" puts them back, peacefully;
-- "revenge" brings those with a grudge into the fight you are in.

BG3AI = BG3AI or {}
BG3AI.LeaveArea = BG3AI.LeaveArea or {}

local LeaveArea = BG3AI.LeaveArea
local read = BG3AI.CombatWithdrawal.Text
local tools = BG3AI.CombatTalk.Tools
local uuidOf, query, queryBool = tools.uuidOf, tools.query, tools.queryBool

local LEAVE_SETTING = "surrendered_enemies_can_leave"
local RETURN_SETTING = "enemies_who_left_can_return"
local GONE_EVENT = "BG3AI_LeftArea"
local CAMP_TAG = "7fe47378-d9dc-48b4-b7be-53efbfbdca20"
local POOF = "VFX_Script_Stub_Poof_01_f0cf792a-0f74-d17e-ad0d-6052a6131416"

local TICK_MS = 2000
local EARSHOT = 25
-- How long being told to go stands: the app can take minutes to get to
-- everyone, and they may first have to give up.
local TOLD_KEEP_MS = 300000
local SAME_LINE_MS = 15000
local KEPT_MS = 600000
local MAX_ASKS = 2
local ASK_AT_ONCE = 4
-- Time to finish what they are saying; those someone else spoke for get
-- longer, to object.
local LINE_MS, LINE_MS_PER_LETTER, LINE_MS_MOST = 3000, 60, 12000
local SPOKEN_FOR_MS = 20000
local RAN_MS = 1500
-- Not out of sight by then: they vanish where they are.
local RUN_LIMIT_MS = 25000
local PLAN_KEEP_MS = 60000
local REPORT_MS = 5000

local REVENGE_AFTER_S = 300
local REVENGE_TOGETHER = 3
local FIGHT_SETTLES_MS = 4000

-- uuid -> {guid, name, since, asks, answered}: told to go, not decided yet
LeaveArea.Told = LeaveArea.Told or {}
-- uuid -> {guid, at, why}: about to go
LeaveArea.Planned = LeaveArea.Planned or {}
-- uuid -> {at}: running
LeaveArea.Going = LeaveArea.Going or {}
local justLeft = {names = {}, at = 0}
-- uuid -> {speech, thoughts}: what was last read for feelings
local lastRead = {}
-- uuid -> when they were asked by name to stay
LeaveArea.Kept = LeaveArea.Kept or {}
local lastHeard = {line = "", at = 0}

local function getConfig()
  return BG3AI.Config or {}
end

local function say(message)
  _P("[BG3AI][LeaveArea] " .. tostring(message))
end

local function call(name, ...)
  local arguments = {...}
  local ok, err = pcall(function() return Osi[name](table.unpack(arguments)) end)
  if not ok and BG3AI.DebugLog ~= nil then
    BG3AI.DebugLog("LeaveArea", name .. " failed: " .. tostring(err))
  end
  return ok
end

local function ask(name, ...)
  local arguments = {...}
  return query(function() return Osi[name](table.unpack(arguments)) end)
end

local function isTrue(name, ...)
  local arguments = {...}
  return queryBool(function() return Osi[name](table.unpack(arguments)) end)
end

local function nowMs()
  return tonumber(Ext.Timer.MonotonicTime()) or 0
end

local function epoch()
  return tonumber(query(function() return Ext.Timer.ClockEpoch() end)) or 0
end

local function setting(id, fallback)
  local value, found = tools.mcmSetting(id)
  if found then
    return value == true
  end
  return fallback ~= false
end

function LeaveArea.Enabled()
  return setting(LEAVE_SETTING, getConfig().SurrenderedCanLeaveArea)
end

function LeaveArea.ReturnEnabled()
  return setting(RETURN_SETTING, getConfig().LeaversCanReturn)
end

-- ---------------------------------------------------------------------------
-- Reading a line (no game calls below this point until "In the game")
-- ---------------------------------------------------------------------------

local function setOf(list)
  local set = {}
  for _, value in ipairs(list) do
    set[value] = true
  end
  return set
end

-- Someone in the party telling others to go. A comma stands for the start or
-- the end of a clause: ", leave ," is the word on its own.
local CALLS = {
  -- "Go!", "Take your things and leave."
  ", go ,", ", go now ,", ", go then ,", "and go ,", ", leave ,", "and leave ,", ", out ,", "out with you",
  ", run ,", "and run ,", "and walk ,", "start walking", "start running", "keep walking", "keep running",
  "now go", "just go", "please go", "then go", "so go", "better go", "now leave", "just leave",
  "please leave", "then leave", "so leave", "better leave", "better run",
  -- from where, and how
  "leave this place", "leave this area", "leave the area", "leave this crypt", "leave the crypt",
  "leave this cave", "leave the cave", "leave this village", "leave the village", "leave this town",
  "leave town", "leave this city", "leave the city", "leave these lands", "leave this land", "leave here",
  "leave the way you", "leave our sight", "leave my sight", "leave us ,", "leave us be", "leave us alone",
  "leave now", "leave at once", "leave immediately", "leave right now", "leave in peace", "leave peacefully",
  "leave quietly", "leave together", "leave alive", "leave safely", "leave while you", "leave before",
  "leave with your", "leave and never", "leave and don't", "leave and do not",
  -- who
  "you can leave", "you can all leave", "you all can leave", "you may leave", "you may all leave",
  "you should leave", "you should all leave", "you must leave", "you could leave", "you all leave",
  "all of you leave", "you to leave", "you need to leave", "you have to leave", "free to leave",
  "allowed to leave", "suggest you leave", "say you leave", "you can go", "you can all go", "you all can go",
  "you can both go", "you both can go", "you two can go", "you may go", "you may all go", "you should go",
  "you should all go", "you must go", "you could go", "you to go", "you need to go", "you have to go",
  "free to go", "allowed to go", "suggest you go", "say you go",
  -- where to
  "go home", "go on home", "go back to", "go back home", "go away", "go far away", "go far from",
  "go somewhere else", "go elsewhere", "go in peace", "go peacefully", "go quietly", "go free",
  "go and never", "go and don't", "go and do not", "go live", "go your own way", "go your way",
  "go your separate ways", "go before i", "go before we", "go before he", "go before she", "go before they",
  "go while you", "go while i", "go while we", "go with the gods", "go find another", "go find honest",
  "go start",
  -- "Get out!"
  "get out", "get lost", "get moving", "get going", "get gone", "get away from here", "get away from this",
  "be gone", "begone", ", be off", "be off with you", "on your way", "off with you", "off you go",
  "away with you", "run along", "run home", "run away", "run while", "run off", "run before", "clear out",
  "clear off", "move along", "walk away", "walk out of", "walk out alive", "walk free", "scram", "shoo",
  ", vanish ,", "and vanish", "just vanish", "now vanish", ", disappear ,", "and disappear",
  "just disappear", "now disappear", ", flee ,", "and flee", "flee while", "flee now", "flee this",
  "flee before", "free to flee", "you can flee", "you may flee",
  -- and not back
  "never return", "never come back", "don't come back", "do not come back", "don't you come back",
  "don't ever come back", "never ever come back", "don't return", "do not return", "never show your",
  "don't show your", "do not show your", "don't let me see you", "don't let us see you",
  "don't let me catch you", "don't let us catch you", "never see you", "never want to see you",
  "don't want to see you", "do not want to see you", "ever see you again", "see you here again",
  "see your face again", "see your faces again", "if you come back", "if you ever come back",
  "if you ever return", "you can't stay", "you cannot stay", "you're not staying", "you are not staying",
  "can't stay here", "cannot stay here", "don't stay here", "if you stay here", "if you don't leave",
  "if you don't go", "unless you leave", "unless you go", "not welcome here", "find somewhere else",
  "find another place", "start over somewhere", "want you gone", "want you all gone",
  "want all of you gone", "want you out", "time you left", "time you all left", "you're dismissed",
  "you are dismissed", "safe travels", "safe journey",
  -- let go
  "let you go", "let you all go", "let you both go", "let you leave", "let you all leave", "let you walk",
  "let you all walk", "letting you go", "letting you all go", "letting you both go", "letting you leave",
  "letting you all leave", "letting you walk", "letting you all walk", "you're free ,", "you are free ,",
  "you're all free ,", "you are all free ,"
}
-- And telling them not to.
local STAYS = {
  "don't go ,", "don't go yet", "don't go just yet", "don't go anywhere", "don't go away", "don't go please",
  "don't go now", "don't you go", "do not go ,", "do not go yet", "do not go anywhere", "do not go away",
  "don't leave ,", "don't leave yet", "don't leave just yet", "don't leave us", "don't leave me",
  "don't leave now", "don't leave please", "don't leave here", "don't leave this", "don't leave the",
  "don't you leave", "do not leave ,", "do not leave yet", "do not leave us", "do not leave me",
  "do not leave here", "do not leave this", "do not leave the", "don't run", "do not run",
  "you don't have to go", "you don't have to leave", "you do not have to go", "you do not have to leave",
  "you don't need to go", "you don't need to leave", "you needn't go", "you needn't leave",
  "no need to go ,", "no need to leave", "don't want you to go", "don't want you to leave",
  "do not want you to go", "do not want you to leave", "please stay", "stay ,", "stay here", "stay with me",
  "stay with us", "stay a while", "stay a moment", "stay a bit", "stay where you", "stay right",
  "stay put", "stay for", "you can stay", "you may stay", "you should stay", "you could stay",
  "you to stay", "come back ,", "come back here", "get back here", "come with me", "come with us",
  "come along ,", "come along with", "join me", "join us", "travel with me", "travel with us", "not you ,"
}
-- "Wait, you can go after all": what follows counts.
local HOLDS = {
  ", wait", "wait ,", "hold on", "hold up", "hold it", "hang on", "not so fast", ", one moment",
  ", just a moment", ", stop ,", "stop right there", "stop there"
}
-- "You can go first", "please go on", "you can leave it": not that.
local NOT_AFTER = {
  go = setOf({
    "on", "ahead", "with", "through", "first", "second", "last", "next", "check", "get", "fetch", "look",
    "see", "ask", "talk", "tell", "bring", "help", "wait", "stand", "sit", "over", "up", "down", "in",
    "inside", "into", "after", "for", "around", "by", "under", "without"
  }),
  leave = setOf({
    "your", "it", "that", "those", "these", "this", "them", "him", "her", "me", "my", "his", "our", "their",
    "the", "a", "an", "some", "any", "anything", "everything", "nothing", "one", "out", "off"
  }),
  out = setOf({"your", "the", "a", "my", "some", "for"}),
  to = setOf({"camp", "sleep", "normal", "how", "being", "fighting"})
}
local OUT_OF = {"of the way", "of my way", "of our way", "of his way", "of her way", "of their way",
  "of it", "of that", "of those", "of these", "of bed", "of my head", "of this alive", "of this mess"}
-- "We should get out of here", "let's leave this place": said to their own.
local OWN_SIDE = setOf({"we", "we'll", "we're", "we've", "we'd", "let's", "lets", "us", "i", "i'll", "i'm", "i've", "i'd"})
local OWN_PLANS = {"we should", "let's", "lets", "we need", "we have to", "we must", "we'd better", "we could",
  "we ought", "we want to", "i should", "i need to", "i want to", "i have to"}
-- "If you stay ..." asks nobody to.
local MAYBE = setOf({"if", "when", "unless", "until", "before", "ever", "why"})
-- "They can go home", "tell them to leave this place": about others.
local OTHERS = setOf({"they", "they'll", "they're", "he", "he'll", "he's", "she", "she'll", "she's"})
local ABOUT = setOf({"them", "him", "her", "people", "everyone", "someone"})
-- A question tells someone to go only when it asks that of them.
local ASKING_THEM = {"will you", "would you", "can you", "could you", "can't you", "why don't you",
  "won't you", "how about you", "what if you", "do you want to", "don't you want to"}
local ASKING_ELSE = setOf({"who", "what", "where", "when", "how", "did", "was", "were", "why"})
-- "Tell me who hired you, and you can go": first things first.
local WANTS = {"tell me", "tell us", "answer me", "answer us", "answer my", "answer our", "answer the",
  "give me", "give us", "hand over", "hand me", "hand us", "show me", "show us", "explain", "help me",
  "help us", "bring me", "bring us", "but first"}
local NO_WANT = setOf({"word", "promise", "weapon", "weapons", "blade", "blades", "sword", "swords", "bow", "bows",
  "arms", "dagger", "daggers"})

local function split(phrase)
  local words = {}
  for word in phrase:gmatch("%S+") do
    words[#words + 1] = word
  end
  return words
end

for _, list in ipairs({CALLS, STAYS, HOLDS, OUT_OF, OWN_PLANS, ASKING_THEM, WANTS}) do
  for index, phrase in ipairs(list) do
    list[index] = split(phrase)
  end
end

-- The words of a sentence, with a comma at its start, its end and at every
-- break in it.
local function wordsAndBreaks(sentence)
  local value = tools.plainText(sentence):gsub("\226\128[\147\148]", ","):gsub("%s%-+%s", ","):gsub("%-%-+", ",")
  value = value:gsub("[,:%(%)\"]", " , "):gsub("[^%w'\128-\255,]+", " ")
  local words = {","}
  for word in (value .. " ,"):gmatch("%S+") do
    if word ~= "," or words[#words] ~= "," then
      words[#words + 1] = word
    end
  end
  return words
end

-- Where a phrase stands among those words: its first and last place, or nil.
-- A comma inside it doesn't matter ("now, go").
local function standsAt(words, phrase, from)
  for start = from or 1, #words do
    local at, same = start, true
    for index, wanted in ipairs(phrase) do
      if index > 1 and wanted ~= "," and words[at] == "," then
        at = at + 1
      end
      if words[at] ~= wanted then
        same = false
        break
      end
      at = at + 1
    end
    if same then
      return start, at - 1
    end
  end
  return nil
end

local function anyStands(words, phrases, from)
  for _, phrase in ipairs(phrases) do
    local first, last = standsAt(words, phrase, from)
    if first ~= nil then
      return first, last
    end
  end
  return nil
end

-- Is a phrase at this place said to those who hear it, and meant?
local function saidToThem(words, phrase, first, last, staying)
  local said = phrase[#phrase]
  if said ~= "," and NOT_AFTER[said] ~= nil then
    if NOT_AFTER[said][words[last + 1]]
        or (said == "out" and anyStands({table.unpack(words, last + 1, last + 3)}, OUT_OF) == 1) then
      return false
    end
  end
  local toYou = false
  for _, word in ipairs(phrase) do
    toYou = toYou or word == "you" or word == "your"
  end
  local whose, index = nil, first - 1
  if words[first] == "," then
    index = 0
  end
  while index > 0 and words[index] ~= "," do
    local word, next, near = words[index], words[index + 1], first - index
    if near <= 3 and tools.turnedAround[word]
        and (staying or next ~= "you" or (word == "don't" and words[index - 1] ~= "why")) then
      return false
    end
    if (word == "before" and near <= 4) or (staying and MAYBE[word]) then
      return false
    end
    if whose == nil then
      whose = (word == "you" or word == "your" or word == "you'll" or word == "you're" or word == "you'd") and "you"
        or OWN_SIDE[word] and "own" or OTHERS[word] and "others"
        or (word == "to" and near == 1 and ABOUT[words[index - 1]]) and "others" or nil
    end
    index = index - 1
  end
  if whose == nil and not toYou then
    -- "We should pack up, leave this place and find an inn."
    local plan, planEnd = anyStands({table.unpack(words, 1, first)}, OWN_PLANS)
    if plan ~= nil and standsAt({table.unpack(words, planEnd + 1, first)}, {"you"}) == nil then
      return false
    end
  end
  return whose ~= "others" and (whose ~= "own" or toYou)
end

local function lastSaid(words, phrases, staying)
  local place = nil
  for _, phrase in ipairs(phrases) do
    local first, last = standsAt(words, phrase)
    while first ~= nil do
      if (place == nil or first > place) and saidToThem(words, phrase, first, last, staying) then
        place = first
      end
      first, last = standsAt(words, phrase, first + 1)
    end
  end
  return place
end

local function wantsSomething(words)
  for _, phrase in ipairs(WANTS) do
    local first, last = standsAt(words, phrase)
    if first ~= nil then
      local other = false
      for offset = 1, 3 do -- "hand over your weapons", "give me your word"
        other = other or NO_WANT[words[last + offset] or ""] == true
      end
      if not other then
        return true
      end
    end
  end
  return false
end

--- What a line of the party's tells others: a list of its sentences, {text,
--- tells}, where tells is "go", "stay" or nil. A number says how many have one.
function LeaveArea.CallsIn(text)
  local sentences, count = {}, 0
  -- What is written in *asterisks* is done, not said.
  local spoken = tools.plainText(text):gsub("%*[^%*]*%*", " "):gsub("\226\128\166", "...")
  local wanted = false
  for body, stop in spoken:gmatch("([^%.!%?;]+)([%.!%?;]*)") do
    local words = wordsAndBreaks(body)
    local question = stop:find("?", 1, true) ~= nil
    local asked = not question or anyStands(words, ASKING_THEM) ~= nil
    local go = asked and lastSaid(words, CALLS, false) or nil
    local tells = nil
    if (asked or not ASKING_ELSE[words[2]]) and lastSaid(words, STAYS, true) ~= nil then
      tells = "stay"
    else
      local hold = not question and lastSaid(words, HOLDS, true) or nil
      if hold ~= nil and (go == nil or go < hold) then
        tells = "stay"
      elseif go ~= nil and not wantsSomething(words) and not (wanted and (words[2] == "then" or words[2] == "after")) then
        tells = "go"
      end
    end
    wanted = wantsSomething(words)
    count = count + (tells ~= nil and 1 or 0)
    sentences[#sentences + 1] = {text = body, tells = tells}
  end
  return sentences, count
end

-- Each "I" phrase also as "we": {text, we}.
local function withWe(list)
  local phrases = {}
  for _, phrase in ipairs(list) do
    phrases[#phrases + 1] = {text = phrase}
    local plural = (" " .. phrase .. " "):gsub(" i'", " we'"):gsub(" we'm ", " we're "):gsub(" i am ", " we are ")
      :gsub(" i was ", " we were "):gsub(" i ", " we "):gsub(" me ", " us "):gsub(" my ", " our ")
    plural = plural:sub(2, -2)
    if plural ~= phrase then
      phrases[#phrases + 1] = {text = plural, we = true}
    end
  end
  return phrases
end

-- Their own words for going, whatever follows ("I'm leaving, and ...").
local LEAVING = withWe({
  "i'm leaving", "i am leaving", "i'll leave", "i will leave", "i'll be leaving", "i'm walking away",
  "i'll walk away", "i will walk away", "i'm walking out", "i'll walk out", "i'm getting out",
  "i'll get out", "i'm out of here", "i'll be gone", "i will be gone", "i'll be on my way",
  "i'll be out of", "i'm going home", "i am going home", "i'll go home", "i will go home",
  "i'm heading home", "i'm heading out", "i'll head home", "i'll disappear", "i'll vanish",
  "you won't see me", "you will not see me", "you'll never see me", "you will never see me",
  "you'll not see me", "you've seen the last of me", "won't be seeing me", "i won't come back",
  "i will not come back", "i won't be back", "i'll never come back", "i'll never return",
  "i won't return", "i will not return", "i'm never coming back", "i'm not coming back",
  "i'm not staying", "i won't stay", "i was never here", "i'll get going", "i'll take my leave"
})
for _, phrase in ipairs({"let's get out of here", "let's go home", "let's leave", "let's get going",
    "let's get moving", "and i are leaving", "and i are going", "and i will leave", "and i'll leave",
    "time we left", "time we were gone"}) do
  LEAVING[#LEAVING + 1] = {text = phrase, we = true}
end
-- "I'm leaving you", "I'll leave it to you", "I'm leaving my sword": not that.
local OTHER_LEAVING = setOf({
  "you", "it", "him", "her", "them", "nothing", "my", "our", "your", "his", "their", "no", "none",
  "some", "something", "a", "an", "one", "that", "those", "these", "enough"
})
-- These only with nothing, or one of these, after them: "I'll go get my
-- brother" and "I'll go with you" are not leaving.
local GOING = withWe({
  "i'm gone", "i am gone", "i'll go", "i will go", "i'm going", "i am going", "i'm off", "i go",
  "i'm running", "i'll run"
})
for _, phrase in ipairs({"let's go", "let's move"}) do
  GOING[#GOING + 1] = {text = phrase, we = true}
end
local GOING_TAILS = {
  "now", "then", "home", "away", "quietly", "peacefully", "in peace", "here", "right now", "right away",
  "for good", "already", "too", "far", "out of here", "out of your", "before you", "before they", "before he", "before she",
  "while i", "while we", "at once", "immediately", "this instant", "and never", "and you", "and i won't",
  "and we won't", "with my life", "with our lives", "back home", "back to", "somewhere", "elsewhere", "as far"
}
-- An answer to being told to go, but not enough on its own.
local TOLD_ANSWERS = {
  "thank you", "thanks", "my thanks", "much obliged", "gods bless you", "understood", "as you command",
  "no more trouble", "any more trouble", "no trouble from", "won't trouble you", "won't bother you",
  "won't cross you", "out of your way", "out of your hair", "goodbye", "farewell", "time to go",
  "tell me twice", "tell us twice", "ask me twice", "ask us twice", "say it twice", "say no more",
  "no argument", "gladly", "happily", "with pleasure", "consider me gone", "consider us gone",
  "thank the gods", "done here", "let me go", "let us go", "leaving", "you heard", "come on, let's"
}
local STAYING = {
  "i'm not leaving", "i am not leaving", "we're not leaving", "we are not leaving", "ain't leaving",
  "not going anywhere", "i'm staying", "i am staying", "we're staying", "we are staying", "i'll stay",
  "i will stay", "we'll stay", "we will stay", "i stay", "we stay", "i won't leave", "i will not leave",
  "we won't leave", "we will not leave", "i can't leave", "i cannot leave", "we can't leave",
  "we cannot leave", "i'm not going", "i am not going", "we're not going", "i won't go", "i can't go",
  "we can't go", "not without", "nowhere to go", "nowhere else to go", "nowhere left to go",
  "let me stay", "let us stay", "rather stay", "i want to stay", "take me with you", "take us with you",
  "come with you", "coming with you", "go with you", "going with you", "travel with you", "join you",
  "make me", "make us", "over my dead body", "this is our", "you should leave", "you're the ones who should leave"
}
-- "*heads for the stairs*", once told to go.
local MOVING = setOf({
  "heads", "heading", "makes", "making", "backs", "backing", "walks", "walking", "limps", "limping",
  "hurries", "hurrying", "stumbles", "stumbling", "shuffles", "shuffling", "moves", "moving", "trudges",
  "trudging", "edges", "edging", "starts", "starting", "runs", "running", "slips", "slipping", "staggers",
  "staggering", "jogs", "jogging", "strides", "striding", "stalks", "stalking", "scrambles", "scrambling"
})
local WAYS_OUT = setOf({
  "exit", "door", "doorway", "stairs", "stairway", "stairwell", "steps", "entrance", "outside", "tunnel",
  "passage", "ladder", "road", "hatch", "gate", "surface", "daylight", "sunlight", "out"
})
local LEAVE_ACTIONS = {
  "turns to leave", "turning to leave", "turns to go", "turning to go", "begins to leave", "starts to leave",
  "gets up to leave", "takes their leave", "takes his leave", "takes her leave", "departs", "sets off",
  "leaves the crypt", "leaves the area", "leaves the room", "leaves without", "gathers their things",
  "gathers his things", "gathers her things", "packs up"
}
local NOT_MOVING_OUT = setOf({
  "block", "blocks", "blocking", "guard", "guards", "behind", "cover", "position", "ambush", "if", "as",
  "watches", "watching", "considers", "almost", "pretends", "tries"
})

local function firstOf(sentence, phrases, tails)
  for _, phrase in ipairs(phrases) do
    local first, last = read.find(sentence, phrase.text)
    while first ~= nil do
      local tail = (sentence:sub(last + 1):match("^([^,:]*)") or ""):gsub(" %- .*$", ""):gsub("^%s+", "")
      if tails == nil then
        local word = tail:match("^[%w']+") or ""
        if not OTHER_LEAVING[word] and tail:find("to you", 1, true) == nil
            and read.stands(sentence, first, last, false) then
          return phrase
        end
      elseif read.stands(sentence:sub(1, last), first, last, true) then
        local allowed = tail == ""
        for _, start in ipairs(tails) do
          allowed = allowed or read.find(tail, start) == 1
        end
        if allowed then
          return phrase
        end
      end
      first, last = read.find(sentence, phrase.text, first + 1)
    end
  end
  return nil
end

-- "I don't want revenge", "I'm not after revenge".
local function turnedDown(before)
  local words = read.words(before:match("([^,:]*)$") or "")
  for index = math.max(1, #words - 4), #words do
    local word = words[index]
    if word == "not" or word == "never" or word == "no" or word == "without" or word:find("n't", 1, true) ~= nil then
      return true
    end
  end
  return false
end

local function goingIn(text)
  for _, sentence in ipairs(read.sentences(text)) do
    if not sentence.question then
      local phrase = firstOf(sentence.text, LEAVING) or firstOf(sentence.text, GOING, GOING_TAILS)
      if phrase ~= nil then
        return phrase
      end
    end
  end
  return nil
end

local function movesOut(action)
  local words = read.words(action)
  for _, word in ipairs(words) do
    if NOT_MOVING_OUT[word] then
      return nil
    end
  end
  local phrase = read.containsAny(action, LEAVE_ACTIONS)
  if phrase ~= nil then
    return phrase
  end
  for index, word in ipairs(words) do
    if MOVING[word] then
      for offset = 1, 5 do
        if WAYS_OUT[words[index + offset] or ""] then
          return table.concat(words, " ", index, index + offset)
        end
      end
    end
  end
  return nil
end

--- What someone who has given up says about leaving. told: they were told to
--- go, so a "Fine" is an answer to that. Returns nil, or a table:
---   go / stay  true: which it is
---   we         they speak for the others too
---   matched, where ("said", "did" or "thought")
function LeaveArea.Assess(speech, thoughts, told)
  local actions, words = read.splitActions(read.normalized(speech))
  local verdict = nil
  local previous = nil
  for _, sentence in ipairs(read.sentences(words)) do
    if not sentence.question then
      local text = sentence.text
      local phrase = firstOf(text, LEAVING) or firstOf(text, GOING, GOING_TAILS)
      -- The last word counts: "I'm leaving. Not without my dagger, though."
      if phrase ~= nil then
        verdict = {go = true, we = phrase.we, matched = phrase.text, where = "said"}
      else
        local staying = read.containsAny(text, STAYING)
        if staying ~= nil or (told and read.saysNo(text)) then
          verdict = {stay = true, matched = staying or text, where = "said"}
        elseif told and verdict == nil and not (previous ~= nil and previous.question) then
          local answer = read.containsAny(text, TOLD_ANSWERS)
            or (read.saysYes(text) and text:find("^%s*no%f[^%w']") == nil and text) or nil
          if answer ~= nil then
            verdict = {go = true, matched = answer, where = "said"}
          end
        end
      end
    end
    previous = sentence
  end
  if verdict ~= nil then
    return verdict
  end
  for _, action in ipairs(actions) do
    local matched = read.runs(action) or (told and movesOut(action)) or nil
    if matched ~= nil then
      return {go = true, matched = matched, where = "did"}
    end
  end
  if told then
    local phrase = goingIn(read.normalized((tostring(thoughts or ""):gsub("%*", " "))))
    if phrase ~= nil then
      return {go = true, matched = phrase.text, where = "thought"}
    end
  end
  return nil
end

-- What shows a grudge ...
local GRUDGE = {
  "revenge", "vengeance", "payback", "get even", "you'll regret", "you will regret", "they'll regret",
  "they will regret", "he'll regret", "she'll regret", "you'll pay", "you will pay", "they'll pay",
  "they will pay", "he'll pay", "she'll pay", "make them pay", "make you pay", "make him pay",
  "make her pay", "pay for this", "pay for what", "isn't over", "is not over", "ain't over", "not over yet",
  "next time you", "next time, you", "next time they", "next time, they", "next time we meet",
  "next time i see", "there'll be a next time", "there will be a next time", "until next time",
  "we'll meet again", "we will meet again", "i'll be back", "we'll be back",
  "i'll come back for", "we'll come back for", "i'll remember this", "we'll remember this",
  "i'll remember what", "we'll remember what", "remember your face", "remember your faces",
  "remember their faces", "fight another day", "watch your back",
  "one eye open", "settle this", "settle the score", "score to settle", "i'll find you", "we'll find you",
  "find them again", "hunt you", "hunt them", "i'll kill you", "i'll kill them", "i'll kill him",
  "i'll kill her", "i hate you", "i hate them", "i hate him", "i hate her", "i hate this", "curse you",
  "curse them", "humiliated", "humiliation", "when they least expect", "in your back", "in your throat",
  "in his back", "in her back", "in their back", "in their backs", "between your ribs", "between his ribs",
  "between her ribs", "between their ribs", "bide my time",
  "bastards will", "bastard will", "get what's coming", "you haven't seen the last"
}
-- "You win. For now.", "I'll play along for now"; not "I'm safe for now".
local FOR_NOW = {
  "won", "win", "wins", "got it", "got this", "have it", "play along", "playing along", "let them", "they say",
  "you say", "your way", "their way", "fine", "alright", "yield", "back down", "stand down", "bow", "kneel", "behave"
}
-- ... and what shows there is none.
local GOOD_WILL = {
  "thank you", "thanks", "grateful", "gratitude", "owe you my", "owe you our", "owe you one", "owe you a",
  "owe you everything", "owe them my", "owe them our", "owe him my", "owe her my",
  "kept your word", "kept their word", "kept his word", "kept her word", "keeping your word",
  "true to your word", "you let us go", "you let me go", "they let us go", "they let me go",
  "letting us go", "letting me go", "letting us live", "letting me live", "letting us walk", "spared us",
  "spared me", "sparing us", "sparing me", "showed mercy", "showing mercy", "your mercy", "their mercy",
  "merciful", "not a liar", "not liars", "not a monster", "not monsters", "good of you", "kind of you",
  "kindness", "no hard feelings", "no quarrel", "no grudge", "honest work", "fresh start", "new life",
  "start over", "my family", "done with this life", "done with banditry", "done with this gang",
  "could've killed us", "could have killed us", "could've killed me", "could have killed me",
  "didn't have to spare", "fair enough", "they meant it", "you meant it"
}

--- The feelings towards the party in a line and a thought: above 0 a grudge,
--- below 0 good will. Second result: the words that showed a grudge.
function LeaveArea.FeelingsIn(speech, thoughts)
  local grudge, goodWill, shown = 0, 0, nil
  for _, part in ipairs({speech or "", thoughts or ""}) do
    for _, sentence in ipairs(read.sentences((read.normalized(part):gsub("%*", " ")))) do
      -- "I won't forget this" is no "not".
      local text = sentence.text:gsub(" will not forget", "'ll remember"):gsub(" won't forget", "'ll remember")
        :gsub("'ll never forget", "'ll remember")
      for _, phrase in ipairs(sentence.question and {} or GRUDGE) do
        local first = read.find(text, phrase)
        if first ~= nil and not turnedDown(text:sub(1, first - 1)) then
          grudge, shown = grudge + 1, shown or phrase
        end
      end
      if read.find(text, "for now") ~= nil and (#read.words(text) <= 2 or read.containsAny(text, FOR_NOW) ~= nil) then
        grudge, shown = grudge + 1, shown or "for now"
      end
      local kind = text:match("[ey] let [%w'%-]+ live") ~= nil -- "he let Cefrey live"
      for _, phrase in ipairs(GOOD_WILL) do
        local first, last = read.find(text, phrase)
        kind = kind or (first ~= nil and read.stands(text, first, last, false))
      end
      goodWill = goodWill + (kind and 1 or 0)
    end
  end
  return math.min(grudge, 2) - math.min(goodWill, 2), shown
end

-- For the app: no attack, and nothing named like something they can do (see
-- CombatTalkService.lua).
local ASK_WHETHER_THEY_GO = "Someone has just told you to leave this place, and you have not answered them."
  .. " Answer now, out loud, the way you would say it, in one brief line: you go, or you stay."
  .. " It is your own choice. Judge it by what keeps you here, how badly you are hurt"
  .. " and whether you believe that they will let you walk. Let it show what you think of these people."
  .. " If you go, say so openly, such as \"I'm leaving\"."
local ASK_FOR_THE_GRUDGE = "You once gave up to these people and ran off, and you have not forgiven them."
  .. " Now you have found them again, and you are here to get even."
  .. " Tell them so, out loud, the way you would say it, in one brief line."
LeaveArea.AskTexts = {ASK_WHETHER_THEY_GO, ASK_FOR_THE_GRUDGE}

-- ---------------------------------------------------------------------------
-- In the game
-- ---------------------------------------------------------------------------

local function store()
  PersistentVars = PersistentVars or {}
  if type(PersistentVars.BG3AILeftArea) ~= "table" then
    PersistentVars.BG3AILeftArea = {}
  end
  return PersistentVars.BG3AILeftArea
end

local function entryFor(guid)
  local key = uuidOf(guid)
  local entry = store()[key]
  if type(entry) ~= "table" then
    entry = {feelings = 0}
    store()[key] = entry
  end
  entry.guid = tostring(guid)
  local name = tools.displayName(guid)
  entry.name = name ~= "" and name or entry.name or tostring(guid)
  return entry
end

local function stateOf(key)
  local entry = store()[key]
  return type(entry) == "table" and entry.state or nil
end

local function recordOf(guid)
  local standDown = BG3AI.StandDown
  return standDown ~= nil and standDown.Record ~= nil and standDown.Record(guid) or nil
end

local function notify(text)
  call("ShowNotification", tools.hostGuid(), text)
end

-- Someone who can be told to go: alive, there, not with the party, no boss,
-- and not the hidden original of someone recruited.
local function isHere(guid)
  local key = uuidOf(guid)
  local state = key ~= nil and stateOf(key) or nil
  if key == nil or state == "going" or state == "gone" or tools.isDead(guid) or tools.onPartySide(guid)
      or isTrue("IsBoss", guid) or ask("IsOnStage", guid) == 0 then
    return false
  end
  local clones = BG3AI.Clones
  return not (clones ~= nil and clones.IsHiddenTwin ~= nil
    and queryBool(function() return clones.IsHiddenTwin(guid) end))
end

-- Has given up, and is free to go now.
local function canGo(guid)
  return isHere(guid) and recordOf(guid) ~= nil and not isTrue("IsInCombat", guid) and not tools.isDown(guid)
end

-- Keys and story items stay with the party: whoever leaves is gone with
-- everything they carry.
local function leaveWhatMatters(guid)
  local belongings, host = BG3AI.CloneBelongings, tools.hostGuid()
  if belongings == nil or belongings.Read == nil or host == nil then
    return
  end
  belongings.Read(guid, function(worn, bags, inside)
    local names = {}
    for _, list in ipairs({worn or {}, bags or {}, inside or {}}) do
      for _, item in ipairs(list) do
        local key = query(function() return Ext.Entity.Get(item.Item).Key.Key end)
        if isTrue("IsStoryItem", item.Item) or (key ~= nil and tostring(key) ~= "") then
          if item.Slot ~= nil then
            call("Unequip", guid, item.Item)
          end
          if call("ToInventory", item.Item, host, tonumber(ask("GetStackAmount", item.Item)) or 1, 1, 1) then
            names[#names + 1] = tostring(item.Name)
          end
        end
      end
    end
    if #names > 0 then
      say("you keep what " .. tools.displayName(guid) .. " had of importance: " .. table.concat(names, ", ") .. ".")
    end
  end)
end

-- Quests that count defeated enemies: the game itself takes those who leave
-- out of the count (Act1_DEN_AttackOnDen).
local function stopCounting(guid)
  local key = uuidOf(guid)
  pcall(function()
    for _, row in pairs(Osi.DB_GLO_DefeatCounter:Get(nil, nil) or {}) do
      if uuidOf(row[1]) == key then
        local id = row[2]
        Osi.DB_GLO_DefeatCounter:Delete(row[1], id)
        for _, target in pairs(Osi.DB_GLO_DefeatCounter_Target:Get(id, nil) or {}) do
          Osi.DB_GLO_DefeatCounter_Target:Delete(id, target[2])
          Osi.DB_GLO_DefeatCounter_Target(id, math.max(0, target[2] - 1))
        end
        Osi.PROC_GLO_DefeatCounter_CheckFinished(id)
        say("the quest count \"" .. tostring(id) .. "\" goes on without " .. tools.displayName(guid) .. ".")
      end
    end
  end)
end

-- Puts a line of narration into the memory of everyone near, without asking
-- the app for reactions.
local function tellApp(text)
  local reporter, host = BG3AI.EventReporter, tools.hostGuid()
  if reporter == nil or reporter.CommitEvent == nil
      or (BG3AI.IsEventEnabled ~= nil and not BG3AI.IsEventEnabled("base_game_dialogue")) then
    return
  end
  local event = {
    event_id = "BG3AI_LeaveArea_" .. tostring(nowMs()),
    timestamp = tostring(nowMs()),
    type = "base_game_dialogue",
    reaction_types = {},
    source = {name = "Narrator", kind = "dialogue", guid = ""},
    target = {name = "", kind = "none", guid = ""},
    position = tools.positionOf(host),
    location = {},
    radius = tonumber(getConfig().NearbyRadius) or 25.0,
    payload = {
      dialog = "", automated = false, voice_bark = false, capture_kind = "dialogue", origin = "bg3ai_leave_area",
      lines = {{role = "narrator", speaker_name = "Narrator", speaker_guid = "", text = text}}
    }
  }
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.Attach ~= nil then
    pcall(BG3AI.GameContext.Attach, event, host)
  end
  pcall(reporter.CommitEvent, event)
end

-- ---------------------------------------------------------------------------
-- Leaving
-- ---------------------------------------------------------------------------

local function isGone(key)
  local entry = store()[key]
  LeaveArea.Going[key] = nil
  if type(entry) ~= "table" or entry.state ~= "going" then
    return
  end
  entry.state = "gone"
  if ask("IsOnStage", entry.guid) ~= 0 then
    call("SetOnStage", entry.guid, 0)
  end
  stopCounting(entry.guid)
  justLeft.names[#justLeft.names + 1] = tostring(entry.name)
  justLeft.at = nowMs()
  say(tostring(entry.name) .. " is gone" .. ((tonumber(entry.feelings) or 0) > 0
    and (" and holds a grudge (\"" .. tostring(entry.grudge) .. "\").") or " and holds no grudge."))
end

local function sendAway(guid, why)
  local key = uuidOf(guid)
  local entry = entryFor(guid)
  local record = recordOf(guid)
  entry.state = "going"
  entry.region = tostring(ask("GetRegion", guid) or "")
  entry.left_at = epoch()
  entry.group = uuidOf(record ~= nil and record.combat_guid) or key
  entry.fights = 0
  LeaveArea.Going[key] = {at = nowMs()}
  LeaveArea.Told[key], LeaveArea.Planned[key] = nil, nil
  say(tostring(entry.name) .. " leaves the area (" .. tostring(why) .. ").")
  leaveWhatMatters(guid)
  call("PurgeOsirisQueue", guid, 1)
  call("PROC_DisappearOutOfSight", guid, "Run", 1, GONE_EVENT)
end

local function plan(guid, delay, why)
  local key = uuidOf(guid)
  if key ~= nil and LeaveArea.Planned[key] == nil then
    LeaveArea.Planned[key] = {guid = tostring(guid), at = nowMs() + delay, why = why}
  end
end

-- They stay after all.
local function callOff(key, why)
  local entry = store()[key]
  LeaveArea.Told[key], LeaveArea.Planned[key], LeaveArea.Going[key] = nil, nil, nil
  if type(entry) == "table" and entry.state == "going" then
    entry.state = nil
    call("PROC_CancelDisappearOutOfSight", entry.guid)
    say(tostring(entry.name) .. " stays (" .. tostring(why) .. ").")
  end
end

--- Called with everything said or thought by anyone who isn't in the party
--- (CombatWithdrawalService.lua).
function LeaveArea.OnLine(speaker, speech, thoughts)
  local key = uuidOf(speaker)
  local record = key ~= nil and recordOf(speaker) or nil
  if record == nil or tools.onPartySide(speaker) or stateOf(key) == "gone" then
    return
  end
  speech = tostring(speech or "")
  local withdrawal = BG3AI.CombatWithdrawal
  thoughts = withdrawal.UseThoughts() and tostring(thoughts or "") or ""
  -- A thought can come twice: with their line, and from the app's log.
  local last = lastRead[key] or {}
  local change, words = LeaveArea.FeelingsIn(speech ~= last.speech and speech or "",
    thoughts ~= last.thoughts and thoughts or "")
  lastRead[key] = {speech = speech ~= "" and speech or last.speech, thoughts = thoughts ~= "" and thoughts or last.thoughts}
  if change ~= 0 then
    local entry = entryFor(speaker)
    entry.feelings = math.max(-3, math.min(3, (tonumber(entry.feelings) or 0) + change))
    entry.grudge = change > 0 and words or entry.grudge
  end
  if not LeaveArea.Enabled() or not (isHere(speaker) or stateOf(key) == "going") then
    return
  end
  local told = LeaveArea.Told[key]
  local answer = LeaveArea.Assess(speech, thoughts, told ~= nil)
  if answer == nil then
    if told ~= nil and speech ~= "" then
      told.asks = MAX_ASKS -- they have answered, if not clearly: no need to ask
    end
    return
  end
  local because = answer.where .. ": \"" .. tostring(answer.matched) .. "\""
  if answer.stay then
    callOff(key, because)
    return
  end
  LeaveArea.Told[key] = nil
  LeaveArea.Planned[key] = nil -- someone spoke for them, now they say it themselves
  local delay = math.min(LINE_MS_MOST, LINE_MS + LINE_MS_PER_LETTER * #speech)
  plan(speaker, delay, because)
  if answer.we then
    for other, waiting in pairs(LeaveArea.Told) do
      if other ~= key then
        plan(waiting.guid, delay + SPOKEN_FOR_MS, tools.displayName(speaker) .. " spoke for them")
      end
    end
  end
end

--- Called by ActionService when someone has run from a fight.
function LeaveArea.OnRan(guid)
  if LeaveArea.Enabled() and recordOf(guid) ~= nil and isHere(guid) then
    plan(guid, RAN_MS, "ran from the fight")
  end
end

-- Everyone near who has given up, or may yet in the fight the party is in.
local function inEarshot(speaker, range)
  local list, seen = {}, {}
  local function add(guid)
    local key = uuidOf(guid)
    local going = key ~= nil and stateOf(key) == "going"
    if key == nil or seen[key] or not (going or (isHere(guid) and not tools.isDown(guid))) then
      return
    end
    local distance = tools.distanceBetween(speaker, guid)
    local name = tools.displayName(guid)
    if name ~= "" and distance <= (going and range * 2 or range) then
      seen[key] = true
      list[#list + 1] = {guid = tostring(guid), uuid = key, name = name, distance = distance, going = going}
    end
  end
  for _, record in pairs(BG3AI.StandDown ~= nil and BG3AI.StandDown.Records() or {}) do
    if type(record) == "table" then
      add(record.guid)
    end
  end
  local combatGuid = tools.combatOf(speaker) or tools.combatOf(tools.hostGuid())
  if combatGuid ~= nil then
    for _, enemy in ipairs(tools.enemiesIn(combatGuid)) do
      add(enemy.guid)
    end
  end
  table.sort(list, function(left, right) return left.distance < right.distance end)
  return list
end

local OPENERS = setOf({"hey", "oh", "ok", "okay", "alright", "right", "now", "well", "no", "yes", "and", "so", "please",
  "dear", "sorry", "thanks", "come", "on", "listen", "look"})

-- "Gale, you can go home": said to someone in the party, or to anyone else
-- near who isn't one of these.
local function toSomeoneElse(text, near)
  local mine, others = {}, {}
  for _, one in ipairs(near) do
    mine[table.concat(wordsAndBreaks(one.name), " ")] = true
  end
  for _, name in ipairs(tools.partyNames()) do
    local words = wordsAndBreaks(name)
    others[table.concat(words, " ")] = true
    others[", " .. tostring(words[2]) .. " ,"] = true
  end
  local called = {}
  for _, word in ipairs(wordsAndBreaks(text)) do
    if word ~= "," and word ~= "and" and word ~= "you" then
      if #called > 0 or not OPENERS[word] then
        called[#called + 1] = word
      end
    else
      local name = table.concat(called, " ")
      if #called > 0 and #called <= 4 and not mine[", " .. name .. " ,"] then
        local nearby = BG3AI.NearbyCharacters
        if others[", " .. name .. " ,"] or (nearby ~= nil and nearby.ResolveGuidByDisplayName ~= nil
            and query(function() return nearby.ResolveGuidByDisplayName(name) end) ~= nil) then
          return true
        end
      end
      called = {}
    end
  end
  return false
end

-- Which of them a sentence is for: those it names, or those the rest of the
-- line names, or everyone. Second result: whether they were named.
local function meantBy(sentence, line, near)
  local names, party = {}, tools.partyNames()
  for index, one in ipairs(near) do
    names[index] = one.name
  end
  local function namedIn(text)
    local indexes, _, everyone = BG3AI.CombatTalk.AddressedIn(text, names, party, "demand")
    local list = {}
    for _, index in ipairs(everyone and {} or indexes) do
      list[#list + 1] = near[index]
    end
    return list
  end
  local meant = namedIn(sentence)
  if #meant > 0 then
    return meant, true
  end
  if toSomeoneElse(sentence, near) then
    return {}, false
  end
  meant = namedIn(line)
  local padded = tools.padded(sentence)
  if tools.findPhrase(padded, "rest of you") ~= nil or tools.findPhrase(padded, "everyone else") ~= nil then
    -- "Mari, tell me about it. The rest of you can go."
    local left = {}
    for _, one in ipairs(near) do
      local named = false
      for _, other in ipairs(meant) do
        named = named or other == one
      end
      if not named then
        left[#left + 1] = one
      end
    end
    return left, false
  end
  if #meant > 0 then
    return meant, true
  end
  return toSomeoneElse(line, near) and {} or near, false
end

local function heard(speaker, text, range)
  if not LeaveArea.Enabled() then
    return
  end
  local sentences, count = LeaveArea.CallsIn(text)
  local now = nowMs()
  -- What you type comes twice: once typed, once spoken.
  local line = tostring(uuidOf(speaker)) .. tools.padded(text)
  if count == 0 or (lastHeard.line == line and now - lastHeard.at < SAME_LINE_MS) then
    return
  end
  lastHeard = {line = line, at = now}
  local rest = {}
  for _, sentence in ipairs(sentences) do
    if sentence.tells ~= "stay" then
      rest[#rest + 1] = sentence.text
    end
  end
  rest = table.concat(rest, ". ")
  local near, names = inEarshot(speaker, range), {}
  for _, sentence in ipairs(sentences) do
    if sentence.tells == "stay" then
      local meant, byName = meantBy(sentence.text, text, near)
      for _, one in ipairs(meant) do
        callOff(one.uuid, "told to stay")
        LeaveArea.Kept[one.uuid] = byName and now or LeaveArea.Kept[one.uuid]
      end
    elseif sentence.tells == "go" then
      local meant, byName = meantBy(sentence.text, rest, near)
      for _, one in ipairs(meant) do
        -- "Mari, stay" stands when everyone is told to go.
        local kept = LeaveArea.Kept[one.uuid]
        if not one.going and (byName or kept == nil or now - kept > KEPT_MS) then
          LeaveArea.Kept[one.uuid] = nil
          LeaveArea.Told[one.uuid] = {guid = one.guid, name = one.name, since = now, asks = 0}
          names[one.uuid] = one.name
        end
      end
    end
  end
  local list = {}
  for key, name in pairs(names) do
    if LeaveArea.Told[key] ~= nil then
      list[#list + 1] = name
    end
  end
  if #list > 0 then
    table.sort(list)
    say("told to leave the area: " .. tools.joinNames(list) .. ".")
  end
end

--- Called with every line spoken in the game: a companion's "go home" counts
--- like yours. Whispers come through OnTyped, for those close by.
function LeaveArea.OnSpoken(speaker, text)
  if tools.onPartySide(speaker) and tools.plainText(text):find("^%s*%*%s*whisper") == nil then
    heard(speaker, text, EARSHOT)
  end
end

--- Called by ManualSpeechService with a line you typed.
function LeaveArea.OnTyped(message, speaker)
  local payload = type(message) == "table" and type(message.payload) == "table" and message.payload or {}
  local speech = tostring(payload.speech or "")
  if speech == "" then
    speech = tostring(payload.original_input or "")
  end
  if speech ~= "" and tools.onPartySide(speaker) then
    heard(speaker, speech, payload.whisper == true and (tonumber(payload.hearing_radius) or 3) or EARSHOT)
  end
end

-- Whoever was told to go and hasn't answered.
local function askThem(now)
  local ready = {}
  for key, told in pairs(LeaveArea.Told) do
    if now - told.since > TOLD_KEEP_MS or not isHere(told.guid) then
      LeaveArea.Told[key] = nil
    elseif told.asks < MAX_ASKS and LeaveArea.Planned[key] == nil and canGo(told.guid)
        and tools.canAnswer(told.guid) then
      ready[#ready + 1] = told
    end
  end
  if #ready == 0 or not BG3AI.CombatTalk.AppIsDone(now)
      or (BG3AI.CombatTalk.LastAppLineAt or 0) == 0 then -- the app isn't running
    return
  end
  local host = tools.hostGuid()
  table.sort(ready, function(left, right)
    if left.asks ~= right.asks then
      return left.asks < right.asks
    end
    return tools.distanceBetween(host, left.guid) < tools.distanceBetween(host, right.guid)
  end)
  local list, named = {}, {}
  for _, told in ipairs(ready) do
    -- To the app, two characters called "Bandit" are one.
    if #list < ASK_AT_ONCE and not named[told.name] then
      named[told.name] = true
      list[#list + 1] = {guid = told.guid, name = told.name, ask = ASK_WHETHER_THEY_GO}
      told.asks = told.asks + 1
    end
  end
  BG3AI.CombatTalk.Ask(list)
end

local function carryOut(now)
  for key, planned in pairs(LeaveArea.Planned) do
    if now >= planned.at then
      if canGo(planned.guid) and not isTrue("IsSpeakerReserved", planned.guid) then
        sendAway(planned.guid, planned.why)
      elseif now - planned.at > PLAN_KEEP_MS or not isHere(planned.guid) then
        LeaveArea.Planned[key] = nil
      end
    end
  end
  for key, going in pairs(LeaveArea.Going) do
    local entry = store()[key]
    if type(entry) ~= "table" or entry.state ~= "going" then
      LeaveArea.Going[key] = nil
    elseif tools.isDead(entry.guid) or isTrue("IsInCombat", entry.guid) then
      callOff(key, tools.isDead(entry.guid) and "dead" or "drawn into a fight")
    elseif now - going.at > RUN_LIMIT_MS then
      call("PROC_CancelDisappearOutOfSight", entry.guid)
      call("PlayEffect", entry.guid, POOF, "", 1.0)
      isGone(key)
    end
  end
  if #justLeft.names > 0 and (next(LeaveArea.Going) == nil or now - justLeft.at > REPORT_MS) then
    local names = tools.joinNames(justLeft.names)
    local text = names .. (#justLeft.names == 1 and " has left the area." or " have left the area.")
    justLeft.names = {}
    notify(text)
    tellApp(text)
  end
end

-- ---------------------------------------------------------------------------
-- Coming back
-- ---------------------------------------------------------------------------

-- A free spot 5 to 8 metres from someone, on their level.
local function spotNear(who, target, turn)
  local around = tools.positionOf(target)
  for try = 0, 11 do
    local angle = turn + try * math.pi / 6
    local distance = 8 - (try % 4)
    local found, x, y, z = pcall(function()
      return Osi.FindValidPosition(around.x + math.cos(angle) * distance, around.y,
        around.z + math.sin(angle) * distance, 4.0, who, 1)
    end)
    if found and x ~= nil and y ~= nil and z ~= nil and math.abs(y - around.y) <= 3
        and (x - around.x) ^ 2 + (z - around.z) ^ 2 >= 9 then
      return x, y, z
    end
  end
  return nil
end

local function partyLevel()
  local level = 1
  pcall(function()
    for _, row in pairs(Osi.DB_Players:Get(nil) or {}) do
      level = math.max(level, tonumber(Osi.GetLevel(row[1])) or 1)
    end
  end)
  return level
end

local function backOnStage(entry, x, y, z)
  call("SetOnStage", entry.guid, 1)
  call("TeleportToPosition", entry.guid, x, y, z, "", 0, 0, 0, 0, 1)
end

local function heal(guid)
  if not call("SetHitpointsPercentage", guid, 100.0, "Guaranteed") then
    call("SetHitpointsPercentage", guid, 100.0)
  end
end

-- Into the fight `member` is in. Returns the entries of those who came.
local function takeRevenge(list, member)
  local came, turn = {}, math.random() * 2 * math.pi
  for index, entry in ipairs(list) do
    local x, y, z = spotNear(entry.guid, member, turn + (index - 1) * math.pi / 5)
    if x ~= nil and #came < (tonumber(getConfig().LeaversReturnTogether) or REVENGE_TOGETHER) then
      local undone, record = BG3AI.StandDown.Undo(entry.guid)
      backOnStage(entry, x, y, z)
      entry.state, entry.returned = "back", true
      if undone and BG3AI.SurrenderXp ~= nil then
        BG3AI.SurrenderXp.Restore(record)
      end
      local level = partyLevel()
      if (tonumber(ask("GetLevel", entry.guid)) or level) < level then
        call("SetLevel", entry.guid, level)
      end
      call("RemoveHarmfulStatuses", entry.guid)
      heal(entry.guid)
      call("SetCanJoinCombat", entry.guid, 1)
      call("PlayEffect", entry.guid, POOF, "", 1.0)
      came[#came + 1] = entry
    end
  end
  if #came == 0 then
    return came
  end
  local names = {}
  for index, entry in ipairs(came) do
    names[index] = tostring(entry.name)
  end
  local function attack()
    for _, entry in ipairs(came) do
      if not isTrue("IsInCombat", entry.guid) then
        if not BG3AI.StandDown.IsEnemyOfParty(entry.guid) then
          call("SetRelationTemporaryHostile", entry.guid, member)
        end
        call("EnterCombat", entry.guid, member)
      end
    end
  end
  Ext.Timer.WaitFor(500, function()
    for _, entry in ipairs(came) do
      heal(entry.guid) -- a higher level brings more health
    end
    attack()
  end)
  Ext.Timer.WaitFor(3000, attack)
  local text = tools.joinNames(names) .. (#names == 1 and " is" or " are") .. " back for revenge"
  say(text .. ".")
  notify(text .. "!")
  tellApp(tools.joinNames(names) .. ", who once gave up and left, " .. (#names == 1 and "has" or "have")
    .. " come back for revenge and joined the fight.")
  Ext.Timer.WaitFor(3500, function()
    pcall(BG3AI.CombatTalk.Ask, {{guid = came[1].guid, name = came[1].name, ask = ASK_FOR_THE_GRUDGE}})
  end)
  return came
end

-- Who might come back in this region, by the group they left with, worst
-- grudge first. anytime: also those who have only just left.
local function grudgesIn(region, anytime)
  local groups, order = {}, {}
  for _, entry in pairs(store()) do
    if type(entry) == "table" and entry.state == "gone" and entry.returned ~= true
        and (tonumber(entry.feelings) or 0) > 0 and entry.region == region
        and (anytime or epoch() - (tonumber(entry.left_at) or 0) >= REVENGE_AFTER_S) then
      local id = tostring(entry.group)
      if groups[id] == nil then
        groups[id] = {}
        order[#order + 1] = id
      end
      table.insert(groups[id], entry)
    end
  end
  table.sort(order)
  for index, id in ipairs(order) do
    table.sort(groups[id], function(left, right)
      if left.feelings ~= right.feelings then
        return left.feelings > right.feelings
      end
      return left.guid < right.guid
    end)
    order[index] = groups[id]
  end
  return order
end

-- The party member in this fight, the host first.
local function memberIn(combatGuid)
  local wanted = uuidOf(combatGuid)
  local host = tools.hostGuid()
  if wanted ~= nil and uuidOf(tools.combatOf(host)) == wanted then
    return host
  end
  for _, guid in ipairs(BG3AI.StandDown.Combatants(combatGuid)) do
    if tools.onPartySide(guid) then
      return guid
    end
  end
  return nil
end

--- A fight has begun: does anyone come back for revenge?
function LeaveArea.OnFightStarted(combatGuid)
  if not LeaveArea.ReturnEnabled() or BG3AI.StandDown == nil then
    return
  end
  local member = memberIn(combatGuid)
  if member == nil or isTrue("IsTagged", member, CAMP_TAG) then
    return
  end
  local groups = grudgesIn(tostring(ask("GetRegion", member) or ""))
  if #groups == 0 then
    return
  end
  for _, guid in ipairs(BG3AI.StandDown.Combatants(combatGuid)) do
    if isTrue("IsBoss", guid) then
      return
    end
  end
  local came = false
  for _, group in ipairs(groups) do
    local fights = 0
    for _, entry in ipairs(group) do
      entry.fights = (tonumber(entry.fights) or 0) + 1
      fights = math.max(fights, entry.fights)
    end
    local chance = fights >= 8 and 100 or fights >= 5 and 30 or 20
    if not came and math.random(100) <= chance then
      came = #takeRevenge(group, member) > 0
    end
  end
end

-- ---------------------------------------------------------------------------

function LeaveArea.Tick()
  local context = BG3AI.GameContext
  if context ~= nil and context.IsPaused ~= nil and query(context.IsPaused) == true then
    -- Nobody gets anywhere while the game is paused.
    for _, going in pairs(LeaveArea.Going) do
      going.at = going.at + TICK_MS
    end
    return
  end
  if (next(LeaveArea.Told) ~= nil or next(LeaveArea.Planned) ~= nil) and not LeaveArea.Enabled() then
    LeaveArea.Told, LeaveArea.Planned = {}, {}
  end
  local now = nowMs()
  askThem(now)
  carryOut(now)
end

local function tick()
  local ok, err = pcall(LeaveArea.Tick)
  if not ok then
    say("tick failed: " .. tostring(err))
  end
  Ext.Timer.WaitForRealtime(TICK_MS, tick)
end

Ext.Events.SessionLoaded:Subscribe(function()
  LeaveArea.Told, LeaveArea.Planned, LeaveArea.Going, LeaveArea.Kept = {}, {}, {}, {}
  lastRead, lastHeard, justLeft.names = {}, {line = "", at = 0}, {}
  if not LeaveArea.Ticking then
    LeaveArea.Ticking = true
    Ext.Timer.WaitForRealtime(TICK_MS, tick)
  end
end)

local function listen(event, arity, callback)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(event, arity, "after", function(...)
      local done, problem = pcall(callback, ...)
      if not done then
        say(event .. " failed: " .. tostring(problem))
      end
    end)
  end)
  if not ok then
    say("could not listen for " .. event .. ": " .. tostring(err))
  end
end

listen("EntityEvent", 2, function(object, event)
  if event == GONE_EVENT then
    isGone(uuidOf(object))
  end
end)

listen("CombatStarted", 1, function(combatGuid)
  Ext.Timer.WaitFor(FIGHT_SETTLES_MS, function()
    local ok, err = pcall(LeaveArea.OnFightStarted, combatGuid)
    if not ok then
      say("coming back failed: " .. tostring(err))
    end
  end)
end)

listen("LevelGameplayStarted", 2, function()
  for key, entry in pairs(store()) do
    if type(entry) == "table" and entry.state == "going" then
      -- Saved while they ran: give the game a moment to finish it.
      LeaveArea.Going[key] = {at = nowMs() - RUN_LIMIT_MS + 8000}
    elseif type(entry) == "table" and entry.state == "gone" and ask("IsOnStage", entry.guid) == 1 then
      entry.state = nil -- the game itself has brought them back
      say(tostring(entry.name) .. " is here again.")
    end
  end
end)

-- ---------------------------------------------------------------------------
-- Console
-- ---------------------------------------------------------------------------

local function describe(entry)
  local feelings = tonumber(entry.feelings) or 0
  return tostring(entry.name) .. ": " .. (entry.state == "gone" and "left " .. tostring(entry.region)
      or entry.state == "going" and "on the way out" or entry.state == "back" and "came back for revenge" or "still here")
    .. (feelings > 0 and ", grudge " .. feelings .. " (\"" .. tostring(entry.grudge) .. "\")"
      or feelings < 0 and ", good will" or ", no grudge")
    .. (entry.state == "gone" and entry.returned == true and ", won't come back again" or "")
    .. (entry.state == "gone" and entry.returned ~= true and feelings > 0
      and ", " .. tostring(entry.fights or 0) .. " fight(s) since" or "")
end

local function named(name)
  local wanted = tools.plainText(name)
  for _, list in ipairs({store(), BG3AI.StandDown.Records()}) do
    for _, entry in pairs(list) do
      if type(entry) == "table" and entry.guid ~= nil and tools.plainText(entry.name or "") == wanted then
        return entry.guid
      end
    end
  end
  return nil
end

Ext.RegisterConsoleCommand("bg3ai_leavers", function(_, what, ...)
  local rest = table.concat({...}, " ")
  if what == "test" then
    local tells = nil
    for _, sentence in ipairs((LeaveArea.CallsIn(rest))) do
      tells = sentence.tells or tells
    end
    local answer = LeaveArea.Assess(rest, "", true)
    local feelings, words = LeaveArea.FeelingsIn(rest, "")
    say("said by you: " .. (tells ~= nil and "tells them to " .. tells or "nothing about leaving")
      .. "; as their answer: " .. (answer == nil and "undecided" or (answer.go and "goes" or "stays")
        .. (answer.we and ", and speaks for the others" or "") .. " (" .. answer.where .. ": \"" .. answer.matched .. "\")")
      .. "; feelings: "
      .. (feelings > 0 and "a grudge (\"" .. tostring(words) .. "\")" or feelings < 0 and "good will" or "none"))
    return
  end
  if what == "go" or what == "here" then
    local guid = named(rest)
    if guid == nil then
      say("nobody called \"" .. rest .. "\" has given up in this save; !bg3ai_standdown_list shows who has.")
    elseif what == "go" then
      if canGo(guid) then
        sendAway(guid, "console")
      else
        say(rest .. " can't leave now (fighting, down, dead, with you, a boss, or gone already).")
      end
    else
      local entry = entryFor(guid)
      if entry.state == "gone" then
        local x, y, z = spotNear(guid, tools.hostGuid(), 0)
        if x == nil then
          say("no room for them here.")
          return
        end
        backOnStage(entry, x, y, z)
        entry.state = nil
        say(rest .. " is back, as they were.")
      else
        callOff(uuidOf(guid), "console")
      end
    end
    return
  end
  if what == "revenge" then
    local host = tools.hostGuid()
    local groups = grudgesIn(tostring(ask("GetRegion", host) or ""), true)
    if tools.combatOf(host) == nil or #groups == 0 then
      say(#groups == 0 and "nobody who left this region holds a grudge." or "be in a fight first.")
    elseif #takeRevenge(groups[1], host) == 0 then
      say("no room for them here.")
    end
    return
  end
  local count = 0
  for _, entry in pairs(store()) do
    if type(entry) == "table" and entry.guid ~= nil then
      count = count + 1
      say(describe(entry))
    end
  end
  for key, told in pairs(LeaveArea.Told) do
    say(tostring(told.name) .. " was told to go and hasn't decided"
      .. (LeaveArea.Planned[key] ~= nil and "; someone spoke for them" or "") .. ".")
  end
  say(count .. " known; leaving is " .. (LeaveArea.Enabled() and "on" or "off") .. ", coming back "
    .. (LeaveArea.ReturnEnabled() and "on" or "off")
    .. " (MCM: BG3AI > Fights). Also: test <line>, go <name>, here <name>, revenge.")
end)

return LeaveArea
