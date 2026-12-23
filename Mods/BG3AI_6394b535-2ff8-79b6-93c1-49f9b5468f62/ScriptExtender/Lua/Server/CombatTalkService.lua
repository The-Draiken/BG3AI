-- CombatTalkService.lua
--
-- Talking enemies out of a fight: makes sure the ones you speak to get to
-- answer, and that the fight can end once they have.
--
-- Why it is needed (all of it happened in one fight in the Dank Crypt):
--   * The app asks at most a few characters per line you type (its "max
--     speakers" setting), companions included, and it only knows who is meant
--     when a name is spelled exactly. "Tamma, drop your weapons" or "you all
--     lay down your arms" could reach no enemy at all.
--   * A line typed while the app is still working through the last one is
--     added to that one, and nobody new is asked.
--   * Enemies who are down can't answer, so they stayed in the fight after
--     everyone else had given up.
--
-- What it does, in a fight the party is in:
--   1. Works out which enemies a typed line is for: by name, also misspelled
--      ("Tamma" is Taman, "amalia" is Amallia), or all of them when the line
--      calls for an end to the fight and names nobody. The app is told, so
--      they are the first it asks. "Kill Torgga first!" is about her, not to
--      her, and changes nothing.
--   2. Remembers that someone in the party called for an end to the fight, so
--      the peace detector (CombatWithdrawalService.lua) can read a grudging
--      "Fine." or a lowered weapon as the answer to it.
--   3. If an enemy you spoke to has neither said nor thought anything once the
--      app has gone quiet, or has had the time for everyone it asks, asks the
--      app for their answer, twice at most. What they answer is up to them.
--   4. Once an enemy has given up or run and nobody is left who can fight,
--      takes the enemies who are down out of the fight too. Whether they live
--      is up to StabiliseService.lua.
--
-- MCM: Fights > "Enemies you talk to in a fight answer you" (1 and 3) and
-- "Downed enemies leave once the others gave up" (4). Config fallbacks:
-- CombatTalkAnswersEnabled, CombatTalkQuietSeconds, DownedLeaveSettledFights.
-- Console: !bg3ai_combat_talk shows what is going on; with a line after it,
-- who that line would be for.

BG3AI = BG3AI or {}
BG3AI.CombatTalk = BG3AI.CombatTalk or {}

local CombatTalk = BG3AI.CombatTalk

local ANSWER_SETTING = "enemies_you_talk_to_in_fights_answer"
local DOWNED_SETTING = "downed_enemies_leave_settled_fights"
local UUID_PATTERN = "(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$"

local TICK_MS = 2000
-- How long a call to end the fight stands: the app can take over a minute to
-- get to everyone it asks.
local OFFER_KEEP_MS = 150000
-- Give up on an answer: the app never showed it got the line, or this long
-- has passed anyway.
local UNHEARD_KEEP_MS = 90000
local WAIT_KEEP_MS = 360000
-- A line of theirs this soon after yours was already on its way: the fastest
-- answer seen took 6 seconds.
local TOO_SOON_MS = 4000
-- In a busy fight the app may not go quiet for minutes, because it also
-- reacts to blows and to its own lines. By this long after a typed line it is
-- through with the characters it picked for it (4, some 20 seconds each), and
-- a request goes ahead of its other reactions.
local ROUND_OVER_MS = 100000
local MAX_ASKS = 2
local ASK_AT_ONCE = 4
-- "All of you": the nearest this many are named and waited for.
local MAX_ADDRESSED = 8
-- Nobody left who can fight for this long before the downed are taken out.
local SETTLED_HOLD_MS = 4000

-- {at, kind, combat, addressed (set of uuids, nil = every enemy)}, oldest first
CombatTalk.Offers = CombatTalk.Offers or {}
-- uuid -> {guid, name, combat, since, offer, asks, heard}
CombatTalk.Waiting = CombatTalk.Waiting or {}
-- combat uuid -> {guid, since} once an enemy has given up or run in it
CombatTalk.Settled = CombatTalk.Settled or {}
-- combat uuid -> true once an enemy has given up in it; kept when it is over
CombatTalk.GaveUpIn = CombatTalk.GaveUpIn or {}
CombatTalk.LastAppLineAt = CombatTalk.LastAppLineAt or 0
CombatTalk.LastAskAt = CombatTalk.LastAskAt or 0
CombatTalk.LastTypedAt = CombatTalk.LastTypedAt or 0

local function getConfig()
  return BG3AI and BG3AI.Config or {}
end

local function say(message)
  _P("[BG3AI][CombatTalk] " .. tostring(message))
end

local function log(message)
  if BG3AI.DebugLog ~= nil then
    BG3AI.DebugLog("CombatTalk", message)
  end
end

local function nowMs()
  return tonumber(Ext.Timer.MonotonicTime()) or 0
end

local function uuidOf(value)
  local id = tostring(value or ""):match(UUID_PATTERN)
  if id == nil then
    return nil
  end
  id = string.lower(id)
  return id ~= "00000000-0000-0000-0000-000000000000" and id or nil
end

local function query(callback)
  local ok, value = pcall(callback)
  if ok then
    return value
  end
  return nil
end

local function queryBool(callback)
  local value = query(callback)
  return value == true or tonumber(value) == 1
end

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

function CombatTalk.AnswersEnabled()
  local value, found = mcmSetting(ANSWER_SETTING)
  if found then
    return value == true
  end
  return getConfig().CombatTalkAnswersEnabled ~= false
end

function CombatTalk.DownedLeave()
  local value, found = mcmSetting(DOWNED_SETTING)
  if found then
    return value == true
  end
  return getConfig().DownedLeaveSettledFights ~= false
end

local function quietMs()
  return math.max(5, tonumber(getConfig().CombatTalkQuietSeconds) or 40) * 1000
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

local function plainText(text)
  local value = string.lower(tostring(text or ""))
  value = value:gsub("\226\128\152", "'"):gsub("\226\128\153", "'"):gsub("`", "'")
  value = value:gsub("[\r\n\t]", " "):gsub("%s+", " ")
  return value
end

-- " word word " with everything but letters, digits and apostrophes gone, so
-- whole words can be found with a plain search.
local function padded(text)
  local value = plainText(text):gsub("[^%w'\128-\255]+", " ")
  return " " .. value:gsub("^%s+", ""):gsub("%s+$", "") .. " "
end

-- Someone in the party calling for an end to the fight. Yes to one of these
-- ends it.
local DEMAND_PHRASES = {
  "drop your", "drop the weapon", "drop the weapons", "drop it", "drop them", "drop that",
  "drop those", "lay down your", "lay down the", "lay down arms", "lay your weapon",
  "lay your weapons", "lay your arms", "lay it down", "lay them down", "put down your",
  "put down the", "put your weapon", "put your weapons", "put your sword", "put your blade",
  "put your bow", "put your axe", "put your dagger", "put your staff", "put it down",
  "put them down", "put that down", "put it away", "put that away", "put those away",
  "throw down your", "throw your weapon", "throw your weapons", "lower your", "lower the weapon",
  "lower the weapons", "sheathe your", "sheath your", "weapons down", "weapon down", "blades down",
  "surrender", "yield", "give up", "give it up", "give yourself up", "give yourselves up",
  "stand down", "back down", "back off", "walk away", "turn around", "turn back", "go home",
  "leave now", "leave this place", "leave here", "just leave", "get out of here", "get lost",
  "run away", "run while", "flee while", "leave while", "go while",
  "end this", "end the fight", "end the fighting", "ends here", "end here", "stop this",
  "stop fighting", "stop the fight", "stop the fighting", "stop attacking", "stop it",
  "enough of this", "enough blood", "enough fighting", "enough killing", "no more fighting",
  "no more blood", "no more killing", "no more death", "call it off", "call off", "cease fire",
  "ceasefire", "truce", "mercy", "peace", "peaceful", "peacefully", "parley", "parlay",
  "negotiate", "talk this out", "talk it out", "talk about this", "let's talk", "make a deal",
  "a deal", "terms",
  "has to die", "have to die", "needs to die", "need to die", "have to end", "has to end",
  "doesn't have to", "don't have to", "do not have to", "does not have to",
  "don't want to fight", "do not want to fight", "don't want to kill", "do not want to kill",
  "don't want to hurt", "do not want to hurt", "don't want this fight", "not your enemy",
  "not your enemies", "not here to fight", "no need to fight", "no need for this",
  "no reason to fight", "be smart", "be reasonable", "see reason", "see sense", "last chance",
  "last warning", "one chance", "save yourself", "save yourselves",
  "let you go", "let you all go", "let you live", "let you all live", "let you walk",
  "let you leave", "let you all leave", "spare you", "spare your", "you can go", "you can leave",
  "you can walk", "you can live", "you may go", "you may leave", "free to go", "go free",
  "it's over", "it is over", "this is over", "fight is over", "fight's over", "battle is over",
  "you're alone", "you are alone", "you're all alone", "you are all alone", "you're outnumbered",
  "you are outnumbered", "you've lost", "you have lost", "you lost", "you're beaten",
  "you are beaten", "you can't win", "you cannot win", "you won't win", "had enough"
}
-- Asking whether they mean to go on: a no to one of these ends it.
local CONTINUE_PHRASES = {
  "continue this", "continue the fight", "continue fighting", "continue to fight",
  "keep fighting", "keep on fighting", "keep this up", "go on fighting", "go on with this",
  "carry on with this", "carry on fighting", "want to do this", "wanna do this",
  "want to fight", "wanna fight", "wish to fight", "want to keep", "want to go on",
  "want to continue", "wish to continue", "want this fight", "want more of this"
}
-- A question about dying: which way a yes or no points is anyone's guess.
local OTHER_PHRASES = {
  "want to die", "wanna die", "wish to die", "ready to die", "die for this", "die here",
  "worth dying", "worth your life", "worth your lives", "throw your life", "throw your lives"
}
-- "Never surrender!", "no mercy", "don't give up": said to their own side, or
-- the opposite of an offer.
local TURNED_AROUND = setOf({
  "never", "no", "not", "don't", "dont", "won't", "wont", "can't", "cannot", "without", "dare", "zero"
})

local function findPhrase(text, phrase, from)
  return string.find(text, " " .. phrase .. " ", from or 1, true)
end

local function saysAnyOf(sentence, phrases, askedOfThem)
  for _, phrase in ipairs(phrases) do
    local first = findPhrase(sentence.text, phrase)
    while first ~= nil do
      local before = {}
      for word in sentence.text:sub(1, first):gmatch("%S+") do
        before[#before + 1] = word
      end
      local turned, toThem = false, false
      for index = 1, #before do
        toThem = toThem or before[index] == "you" or before[index] == "ya"
        if index > #before - 3 and TURNED_AROUND[before[index]] and before[index + 1] ~= "you" then
          turned = true
        end
      end
      if not turned and (not askedOfThem or sentence.question or toThem) then
        return true
      end
      first = findPhrase(sentence.text, phrase, first + 1)
    end
  end
  return false
end

--- How a line calls for an end to the fight: "demand" ("drop your weapon"),
--- "continue" ("do you want to go on with this?"), "other" (both, or a
--- question about dying), or nil when it doesn't.
function CombatTalk.OfferIn(text)
  local demand, continue, other = false, false, false
  -- What is written in *asterisks* is done, not said.
  local spoken = plainText(text):gsub("%*[^%*]*%*", " ")
  for body, stop in spoken:gmatch("([^%.!%?;]+)([%.!%?;]*)") do
    local sentence = {text = padded(body), question = stop:find("?", 1, true) ~= nil}
    demand = demand or saysAnyOf(sentence, DEMAND_PHRASES, false)
    if saysAnyOf(sentence, CONTINUE_PHRASES, true) then
      if findPhrase(sentence.text, "if") ~= nil then
        other = true
      else
        continue = true
      end
    end
    other = other or saysAnyOf(sentence, OTHER_PHRASES, true)
  end
  if demand and continue then
    return "other"
  end
  return demand and "demand" or continue and "continue" or other and "other" or nil
end

-- Words that are never someone's misspelled name.
local COMMON_WORDS = setOf({
  "about", "above", "after", "again", "against", "alive", "alone", "along", "already", "always",
  "among", "angry", "another", "answer", "anyone", "anything", "arms", "around", "arrow", "attack",
  "away", "axes", "back", "bandit", "bandits", "barely", "battle", "beaten", "because", "been",
  "before", "behind", "being", "believe", "better", "between", "beyond", "blade", "blades", "blood",
  "bloody", "body", "bodies", "boss", "both", "brave", "bring", "broken", "brother", "bury", "button",
  "call", "calm", "came", "camp", "captain", "care", "careful", "carry", "cause", "chance", "change",
  "choice", "choose", "clear", "close", "coming", "common", "companion", "continue", "corner",
  "coward", "cowards", "crazy", "crew", "crypt", "dagger", "dark", "dead", "deal", "death", "deserve",
  "didn't", "died", "dies", "different", "don't", "done", "door", "down", "draw", "drop", "dropped",
  "dying", "each", "easy", "either", "else", "empty", "ended", "ending", "enemies", "enemy", "enough",
  "even", "ever", "every", "everyone", "everything", "face", "fair", "fall", "fallen", "family",
  "fast", "fear", "feel", "fight", "fighter", "fighting", "find", "fine", "fire", "first", "fool",
  "fools", "force", "forget", "found", "free", "friend", "friends", "from", "gave", "getting", "give",
  "given", "giving", "going", "gold", "gone", "good", "great", "ground", "group", "guard", "guards",
  "hand", "hands", "happen", "happened", "hard", "have", "having", "head", "healed", "hear", "heard",
  "heart", "hello", "help", "here", "hers", "hold", "home", "honest", "honor", "hope", "hour", "human",
  "hurt", "instead", "into", "join", "just", "keep", "kill", "killed", "killing", "kind", "know",
  "lads", "lady", "last", "late", "later", "lead", "leader", "leave", "leaving", "left", "less",
  "life", "like", "listen", "little", "live", "lives", "living", "long", "longer", "look", "looking",
  "lose", "losing", "lost", "love", "lower", "made", "make", "making", "many", "maria", "mark",
  "master", "matter", "maybe", "mean", "means", "meant", "mercy", "might", "mine", "money", "more",
  "most", "move", "much", "must", "myself", "name", "near", "need", "never", "nice", "night", "nobody",
  "none", "nothing", "only", "open", "other", "others", "ours", "outside", "over", "pain", "pardon",
  "part", "party", "past", "peace", "people", "person", "place", "please", "point", "power", "promise",
  "put", "quick", "quiet", "quit", "ready", "real", "really", "reason", "remember", "rest", "return",
  "right", "ruin", "said", "same", "save", "says", "scared", "second", "seem", "seen", "serious",
  "shield", "should", "show", "side", "since", "sister", "small", "smart", "some", "someone",
  "something", "sorry", "speak", "spare", "stand", "standing", "start", "stay", "steel", "still",
  "stone", "stop", "strong", "stupid", "such", "sure", "surrender", "sword", "swords", "take",
  "taken", "taking", "talk", "talking", "tell", "than", "thank", "thanks", "that", "their", "them",
  "then", "there", "these", "they", "thing", "things", "think", "this", "those", "though", "thought",
  "three", "threw", "throw", "tired", "today", "together", "told", "tomb", "took", "touch", "toward",
  "treasure", "tried", "true", "truly", "trust", "truth", "turn", "under", "until", "upon", "used",
  "very", "wait", "walk", "want", "wanted", "warn", "warning", "waste", "watch", "weapon", "weapons",
  "well", "went", "were", "what", "when", "where", "which", "while", "whole", "whose", "will", "wish",
  "with", "without", "woman", "women", "wonder", "word", "words", "work", "worth", "would", "wound",
  "wounded", "wrong", "yeah", "years", "yield", "your", "yours", "yourself", "yourselves"
})
local GROUP_PHRASES = {
  "you all", "all of you", "y'all", "yall", "everyone", "everybody", "rest of you", "you lot",
  "both of you", "you both", "you two", "you three", "you four", "each of you", "every one of you",
  "any of you", "anyone", "anybody", "none of you", "you people", "lads", "boys", "folks",
  "gentlemen", "bandits", "your people", "your men", "your crew", "your friends"
}

-- "Taman!??", "So Torgga, where is your boss?" and "Enough of this, Torgga"
-- are said to someone; "Kill Torgga first!" is about them.
local YOU_WORDS = setOf({
  "you", "your", "yours", "youre", "youve", "youll", "youd", "yourself", "yourselves", "ya", "u", "ur"
})
local OPENING_WORDS = setOf({
  "so", "hey", "oi", "oy", "and", "but", "well", "ok", "okay", "look", "listen", "hello", "hi", "yes",
  "no", "please", "now", "alright", "ah", "oh", "ha", "psst", "dear", "come", "sorry", "thanks", "wait"
})

-- "Amallia's" -> "amallia"; an apostrophe inside a name ("lae'zel") goes too.
local function nameWords(text)
  local words = {}
  for word in padded(text):gmatch("%S+") do
    word = word:gsub("'s$", ""):gsub("'", "")
    if word ~= "" then
      words[#words + 1] = word
    end
  end
  return words
end

-- How a name sounds, roughly: "Karlos" and "Carlos", "Amallia" and "amalia",
-- "Mari" and "Mary" come out the same.
local function soundOf(word)
  local key = word:gsub("[^%a\128-\255]", "")
  key = key:gsub("ph", "f"):gsub("ck", "k"):gsub("c([eiy])", "s%1"):gsub("c", "k"):gsub("qu", "kw")
  key = key:gsub("x", "ks"):gsub("z", "s"):gsub("y", "i")
  local letters = {}
  for letter in key:gmatch(".") do
    if letters[#letters] ~= letter then -- "mm" sounds like "m"
      letters[#letters + 1] = letter
    end
  end
  if #letters > 3 and letters[#letters] == "e" then
    letters[#letters] = nil
  end
  return table.concat(letters)
end

-- Letters to change, add or drop to turn one into the other.
local function editDistance(left, right)
  local previous = {}
  for column = 0, #right do
    previous[column] = column
  end
  for row = 1, #left do
    local current = {[0] = row}
    for column = 1, #right do
      local cost = left:byte(row) == right:byte(column) and 0 or 1
      current[column] = math.min(previous[column] + 1, current[column - 1] + 1, previous[column - 1] + cost)
    end
    previous = current
  end
  return previous[#right]
end

local function allowedDistance(left, right)
  local longest = math.max(#left, #right)
  if longest <= 4 then
    return 0
  end
  return longest <= 7 and 1 or 2
end

-- Where these words stand in a line, or nil.
local function placeOf(words, wanted)
  if #wanted == 0 then
    return nil
  end
  for start = 1, #words - #wanted + 1 do
    local same = true
    for offset = 1, #wanted do
      if words[start + offset - 1] ~= wanted[offset] then
        same = false
        break
      end
    end
    if same then
      return start
    end
  end
  return nil
end

--- Who a line is for. names: the enemies' names; partyNames: names that are
--- not a misspelled enemy. kind: what OfferIn made of the line.
--- Returns a list of indexes into names and a set of those named exactly.
function CombatTalk.AddressedIn(text, names, partyNames, kind)
  local words = nameWords(text)
  local parts, exact, found = {}, {}, {}
  local taken = {}
  local firstPlace, lastPlace = math.huge, 0
  local function foundAt(index, place)
    found[index] = true
    firstPlace, lastPlace = math.min(firstPlace, place), math.max(lastPlace, place)
  end
  for index, name in ipairs(names) do
    parts[index] = nameWords(name)
    local place = placeOf(words, parts[index])
    if place ~= nil then
      exact[index] = true
      foundAt(index, place)
      for _, part in ipairs(parts[index]) do
        taken[part] = true
      end
    elseif #parts[index] > 1 then
      -- "Gut" for "Priestess Gut", "goblins" for every goblin. The app knows
      -- such a name too, unless it is the first word of it.
      for position, part in ipairs(parts[index]) do
        local partPlace = #part >= 3 and not COMMON_WORDS[part] and placeOf(words, {part}) or nil
        if partPlace ~= nil then
          taken[part] = true
          foundAt(index, partPlace)
          exact[index] = exact[index] or position > 1 or nil
        end
      end
    end
  end
  local partyNamed = false
  for _, name in ipairs(partyNames or {}) do
    local party = nameWords(name)
    partyNamed = partyNamed or placeOf(words, party) ~= nil
    for _, part in ipairs(party) do
      taken[part] = true
    end
  end
  for place, word in ipairs(words) do
    if not taken[word] and not COMMON_WORDS[word] and #word >= 3 then
      local sound = soundOf(word)
      local singular = soundOf((word:gsub("s$", "")))
      local best, matches = nil, {}
      for index in ipairs(names) do
        for _, part in ipairs(parts[index]) do
          if #part >= 4 and not COMMON_WORDS[part] then
            local wanted = soundOf(part)
            for _, heard in ipairs({sound, singular}) do
              local distance = editDistance(heard, wanted)
              if distance <= allowedDistance(heard, wanted) then
                if best == nil or distance < best then
                  best, matches = distance, {}
                end
                if distance == best then
                  matches[index] = part
                end
              end
            end
          end
        end
      end
      -- Two different names equally close: could be either, so neither. The
      -- same word in several names ("goblin") means all of them.
      local part, ambiguous = nil, false
      for _, matched in pairs(matches) do
        ambiguous = ambiguous or (part ~= nil and part ~= matched)
        part = matched
      end
      if not ambiguous then
        for index in pairs(matches) do
          foundAt(index, place)
        end
      end
    end
  end

  local list = {}
  for index in ipairs(names) do
    if found[index] then
      list[#list + 1] = index
    end
  end
  if kind == nil and #list > 0 then
    local toThem = firstPlace == 1 or (firstPlace == 2 and OPENING_WORDS[words[1]] == true)
    for _, word in ipairs(words) do
      toThem = toThem or YOU_WORDS[word] == true
    end
    local tail = nameWords(plainText(text):match(",([^,]*)$") or "")
    toThem = toThem or (#tail > 0 and #tail <= 2 and lastPlace > #words - #tail)
    if partyNamed or not toThem then
      return {}, exact, false
    end
  end
  local group = false
  local spoken = padded(text)
  for _, phrase in ipairs(GROUP_PHRASES) do
    group = group or findPhrase(spoken, phrase) ~= nil
  end
  -- "Your boss Torgga dropped hers, all of you lay down your arms": everyone.
  -- "Torgga, Karlos, you two drop it": those two.
  local everyone = kind ~= nil and ((group and #list < 2) or (#list == 0 and not partyNamed))
  if everyone then
    list = {}
    for index in ipairs(names) do
      list[#list + 1] = index
    end
  end
  return list, exact, everyone
end

-- ---------------------------------------------------------------------------
-- In the game
-- ---------------------------------------------------------------------------

local function displayName(guid)
  local name = ""
  pcall(function()
    local handle = Osi.GetDisplayName(guid)
    if handle ~= nil and handle ~= "" then
      name = tostring(Osi.ResolveTranslatedString(handle) or "")
    end
  end)
  if BG3AI.Names ~= nil and BG3AI.Names.Clean ~= nil then
    name = tostring(BG3AI.Names.Clean(name) or name)
  end
  return name
end

local function hostGuid()
  return query(function() return Osi.GetHostCharacter() end)
end

local function onPartySide(guid)
  local key = uuidOf(guid)
  return key ~= nil and (key == uuidOf(hostGuid())
    or queryBool(function() return Osi.IsPartyMember(guid, 1) end)
    or queryBool(function() return Osi.IsPartyFollower(guid) end))
end

local function combatOf(guid)
  local combat = query(function() return Osi.CombatGetGuidFor(guid) end)
  return uuidOf(combat) ~= nil and tostring(combat) or nil
end

local function isDead(guid)
  return queryBool(function() return Osi.IsDead(guid) end)
end

-- Down or knocked out: either way they can't fight or answer.
local function isDown(guid)
  return (BG3AI.CharacterState ~= nil and BG3AI.CharacterState.IsDowned ~= nil
      and BG3AI.CharacterState.IsDowned(guid) == true)
    or queryBool(function() return Osi.HasActiveStatus(guid, "KNOCKED_OUT") end)
end

local function distanceBetween(left, right)
  return tonumber(query(function() return Osi.GetDistanceTo(left, right) end)) or 9999
end

-- The living enemies in a fight: {guid, uuid, name, down}.
local function enemiesIn(combatGuid)
  local list = {}
  local standDown = BG3AI.StandDown
  if standDown == nil or standDown.Combatants == nil or standDown.IsEnemyOfParty == nil then
    return list
  end
  for _, guid in ipairs(standDown.Combatants(combatGuid)) do
    if not onPartySide(guid) and not isDead(guid) and standDown.IsEnemyOfParty(guid) then
      list[#list + 1] = {guid = guid, uuid = uuidOf(guid), name = displayName(guid), down = isDown(guid)}
    end
  end
  return list
end

-- Can they take a line in and say something back right now?
local function canAnswer(guid)
  if isDead(guid) or isDown(guid) then
    return false
  end
  local state = nil
  if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.Capture ~= nil then
    local ok, snapshot = pcall(BG3AI.CharacterState.Capture, guid, {reason = "event"})
    state = ok and type(snapshot) == "table" and snapshot.state or nil
  end
  return type(state) ~= "table" or (state.can_think ~= false and state.can_speak ~= false)
end

local function partyNames()
  local list, seen = {}, {}
  local function add(guid)
    local key = uuidOf(guid)
    if key ~= nil and not seen[key] then
      seen[key] = true
      local name = displayName(guid)
      if name ~= "" then
        list[#list + 1] = name
      end
    end
  end
  add(hostGuid())
  for _, database in ipairs({"DB_PartyMembers", "DB_Players"}) do
    pcall(function()
      for _, row in pairs(Osi[database]:Get(nil) or {}) do
        add(row[1])
      end
    end)
  end
  return list
end

-- Each name once: to the app, three characters called "Goblin" are one.
local function namesOf(enemies)
  local names, seen = {}, {}
  for _, enemy in ipairs(enemies) do
    if not seen[enemy.name] then
      seen[enemy.name] = true
      names[#names + 1] = enemy.name
    end
  end
  return names
end

local function joinNames(names)
  if #names < 2 then
    return names[1] or ""
  end
  return table.concat(names, ", ", 1, #names - 1) .. " and " .. names[#names]
end

local function noteOffer(kind, combatGuid, addressed)
  local now = nowMs()
  local set = nil
  if addressed ~= nil then
    set = {}
    for _, enemy in ipairs(addressed) do
      set[enemy.uuid] = true
    end
  end
  table.insert(CombatTalk.Offers, {at = now, kind = kind, combat = uuidOf(combatGuid), addressed = set})
  while #CombatTalk.Offers > 20 or (CombatTalk.Offers[1] ~= nil and now - CombatTalk.Offers[1].at > OFFER_KEEP_MS) do
    table.remove(CombatTalk.Offers, 1)
  end
end

-- How the party lately called on someone to end a fight, or nil.
local function calledOn(key, combat)
  local now = nowMs()
  for index = #CombatTalk.Offers, 1, -1 do
    local offer = CombatTalk.Offers[index]
    if now - offer.at <= OFFER_KEEP_MS and offer.combat == combat
        and (offer.addressed == nil or offer.addressed[key] == true) then
      return offer.kind
    end
  end
  return nil
end

--- For the peace detector: how the party lately called on this enemy to end
--- the fight ("demand", "continue", "other"), or nil.
function CombatTalk.OfferFor(guid)
  local key, combat = uuidOf(guid), uuidOf(combatOf(guid))
  if key == nil or combat == nil or BG3AI.StandDown == nil or BG3AI.StandDown.IsEnemyOfParty == nil
      or not BG3AI.StandDown.IsEnemyOfParty(guid) then
    return nil
  end
  return calledOn(key, combat)
end

-- The enemies who could answer a line, and which of them it is for.
local function whoIsMeant(text, combatGuid, kind)
  local enemies = {}
  for _, enemy in ipairs(enemiesIn(combatGuid)) do
    if not enemy.down and enemy.name ~= "" then
      enemies[#enemies + 1] = enemy
    end
  end
  local names = {}
  for index, enemy in ipairs(enemies) do
    names[index] = enemy.name
  end
  local indexes, exact, everyone = CombatTalk.AddressedIn(text, names, partyNames(), kind)
  local meant, allExact = {}, true
  for _, index in ipairs(indexes) do
    meant[#meant + 1] = enemies[index]
    allExact = allExact and exact[index] == true
  end
  return meant, allExact, everyone
end

--- Called with every line spoken in the game (CombatWithdrawalService.lua). A
--- companion's "Lay down your weapons!" is an offer like yours.
function CombatTalk.OnSpoken(speaker, text)
  -- A whisper only counts for those close by; OnTyped sees to that.
  if not onPartySide(speaker) or plainText(text):find("^%s*%*%s*whisper") ~= nil then
    return
  end
  local combatGuid = combatOf(speaker)
  local kind = combatGuid ~= nil and CombatTalk.OfferIn(text) or nil
  if kind == nil then
    return
  end
  local meant, _, everyone = whoIsMeant(text, combatGuid, kind)
  if everyone or #meant > 0 then
    noteOffer(kind, combatGuid, not everyone and meant or nil)
  end
end

--- Called by ManualSpeechService with a line you typed, before it goes to the
--- app: names the enemies it is for, so the app asks them first.
function CombatTalk.OnTyped(message, speaker)
  local payload = type(message) == "table" and type(message.payload) == "table" and message.payload or {}
  local speech = tostring(payload.speech or "")
  if speech == "" then
    -- "Say it in character": the app words it anew and keeps the rest.
    speech = tostring(payload.original_input or "")
  end
  if speech == "" then
    return
  end
  CombatTalk.LastTypedAt = nowMs()
  if not onPartySide(speaker) then
    return
  end
  local combatGuid = combatOf(speaker) or combatOf(hostGuid())
  if combatGuid == nil then
    return
  end
  -- The app only knows of fighters the mod has listed; after a load, or when
  -- someone joined late, that list can be short.
  local context = BG3AI.GameContext
  if context ~= nil and context.NoteCombatMember ~= nil and BG3AI.StandDown ~= nil then
    local listed = {}
    for member in pairs(((context.Combats or {})[combatGuid] or {}).members or {}) do
      listed[uuidOf(member) or ""] = true
    end
    for _, guid in ipairs(BG3AI.StandDown.Combatants(combatGuid)) do
      if not listed[uuidOf(guid)] then
        pcall(context.NoteCombatMember, guid, combatGuid)
      end
    end
  end
  local kind = CombatTalk.OfferIn(speech)
  local meant, allExact, everyone = whoIsMeant(speech, combatGuid, kind)
  if payload.whisper == true then
    local range = tonumber(payload.hearing_radius) or 3
    local near = {}
    for _, enemy in ipairs(meant) do
      if distanceBetween(speaker, enemy.guid) <= range then
        near[#near + 1] = enemy
      end
    end
    meant, everyone = near, false
  end
  if #meant == 0 then
    return
  end
  if kind ~= nil then
    noteOffer(kind, combatGuid, not everyone and meant or nil)
  end
  if not CombatTalk.AnswersEnabled() then
    return
  end

  for _, enemy in ipairs(meant) do
    enemy.distance = distanceBetween(speaker, enemy.guid)
  end
  table.sort(meant, function(left, right) return left.distance < right.distance end)
  while #meant > MAX_ADDRESSED do
    table.remove(meant)
  end
  local names = namesOf(meant)
  if #names == 1 then
    message.target = {name = names[1], kind = "character", guid = meant[1].guid}
  end
  if not allExact then
    -- Part of the line the app reads, so it is written as a remark.
    payload.selection_text = "(said to " .. joinNames(names) .. ")"
  end
  local now = CombatTalk.LastTypedAt
  for _, enemy in ipairs(meant) do
    local before = CombatTalk.Waiting[enemy.uuid]
    CombatTalk.Waiting[enemy.uuid] = {
      guid = enemy.guid, name = enemy.name, combat = uuidOf(combatGuid), since = now, asks = 0, heard = false,
      -- "Taman?!" after "drop your weapons" still waits for that answer.
      offer = kind or (before ~= nil and before.offer) or CombatTalk.OfferFor(enemy.guid)
    }
  end
  say("your line is for " .. joinNames(names) .. (kind ~= nil and " (a call to end the fight)" or "") .. ".")
end

--- Called by ThoughtLogService with every line the app shows. kind: "thought"
--- or "speech" (yours too, once the app has it); the game's own dialogue
--- comes as "dialogue" and says nothing about the app.
function CombatTalk.OnAppLine(kind, speaker)
  if kind ~= "thought" and kind ~= "speech" then
    return
  end
  local now = nowMs()
  CombatTalk.LastAppLineAt = now
  local name = plainText(speaker)
  for key, waiting in pairs(CombatTalk.Waiting) do
    waiting.heard = true
    if plainText(waiting.name) == name and now - waiting.since > TOO_SOON_MS then
      CombatTalk.Waiting[key] = nil
    end
  end
end

--- Called by ActionService when BG3AI has taken someone out of a fight. ran:
--- they fled.
function CombatTalk.OnLeftFight(guid, combatGuid, ran)
  local key, combat = uuidOf(guid), uuidOf(combatGuid)
  if key == nil then
    return
  end
  CombatTalk.Waiting[key] = nil
  if combat == nil or onPartySide(guid) or BG3AI.StandDown == nil then
    return
  end
  -- Neutral by now, unless that is switched off; the record tells they were
  -- an enemy in this fight.
  local record = BG3AI.StandDown.Record(guid)
  if record ~= nil and uuidOf(record.combat_guid) ~= combat then
    record = nil
  end
  if record == nil and not BG3AI.StandDown.IsEnemyOfParty(guid) then
    return
  end
  -- Someone who was down had no say in it. Running counts as giving up if they
  -- were called on to stop.
  local down = isDown(guid)
  local gaveUp = not down and (ran ~= true or calledOn(key, combat) ~= nil)
  if record ~= nil then
    record.was_down, record.helped_up = down, nil
    record.gave_up_in = gaveUp and combat or record.gave_up_in
  end
  if gaveUp then
    CombatTalk.GaveUpIn[combat] = true
    if BG3AI.SurrenderXp ~= nil and BG3AI.SurrenderXp.Request ~= nil then
      pcall(BG3AI.SurrenderXp.Request, guid)
    end
  end
  if not down and CombatTalk.Settled[combat] == nil then
    CombatTalk.Settled[combat] = {guid = tostring(combatGuid)}
  end
end

--- For StabiliseService: has an enemy given up in this fight?
function CombatTalk.TalkedDown(combatGuid)
  local combat = uuidOf(combatGuid)
  if combat ~= nil and CombatTalk.GaveUpIn[combat] == nil and BG3AI.StandDown ~= nil
      and BG3AI.StandDown.SomeoneLeft ~= nil then
    local _, gaveUp = BG3AI.StandDown.SomeoneLeft(combatGuid)
    CombatTalk.GaveUpIn[combat] = gaveUp == true or nil
  end
  return combat ~= nil and CombatTalk.GaveUpIn[combat] == true
end

--- For StabiliseService: is an enemy in this fight still on their feet?
function CombatTalk.AnyoneStanding(combatGuid)
  for _, enemy in ipairs(enemiesIn(combatGuid)) do
    if not enemy.down then
      return true
    end
  end
  return false
end

-- These two must not contain an attack ("strikes") or the name of anything
-- the character can cast or do ("help", "surrender" with some mods): the app
-- would make them do it.
local ASK_FOR_AN_END = "Someone has just called on you to stop and you have not answered them."
  .. " Answer now, out loud, the way you would say it, in one brief line: you are done with this, or you go on, or you run."
  .. " It is your own choice. Judge it by who is still on their feet, who has quit,"
  .. " how badly you are hurt and what you have to lose."
  .. " If you are done, say so openly, such as \"I'm done\", and lower what you hold."
local ASK_FOR_A_WORD = "You were just spoken to by name and have not answered."
  .. " Answer now, out loud, the way you would say it, in one brief line that fits this moment."
CombatTalk.AskTexts = {ASK_FOR_AN_END, ASK_FOR_A_WORD}

local function positionOf(guid)
  local ok, x, y, z = pcall(function() return Osi.GetPosition(guid) end)
  if ok and x ~= nil then
    return {x = x or 0.0, y = y or 0.0, z = z or 0.0}
  end
  return {x = 0.0, y = 0.0, z = 0.0}
end

-- Asks the app for an answer from just these characters, the way the Roleplay
-- Director drives a scene. list: {name, offer or ask (the request itself)}.
local function askForAnswers(list)
  CombatTalk.LastAskAt = nowMs()
  local reporter = BG3AI.EventReporter
  if reporter == nil or reporter.CommitEvent == nil then
    return false
  end
  local host = hostGuid()
  local assignments, parts = {}, {}
  for _, waiting in ipairs(list) do
    local text = waiting.ask or (waiting.offer ~= nil and ASK_FOR_AN_END or ASK_FOR_A_WORD)
    assignments[#assignments + 1] = {character = waiting.name, instruction = text}
    parts[#parts + 1] = waiting.name .. ": " .. text
  end
  local requestId = "BG3AI_CombatTalk_" .. tostring(nowMs())
  local event = {
    event_id = requestId,
    timestamp = tostring(nowMs()),
    type = "drive_roleplay",
    reaction_types = {"drive_roleplay"},
    source = {name = "Authored story beat", kind = "app", guid = ""},
    target = {name = "", kind = "none", guid = ""},
    position = positionOf(host),
    location = {},
    radius = tonumber(getConfig().NearbyRadius) or 12.0,
    payload = {
      directive = table.concat(parts, "; "),
      assignments = assignments,
      context = "Private authored assignments are pending; nothing has happened yet.",
      origin = "combat_talk",
      request_id = requestId
    }
  }
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.Attach ~= nil then
    pcall(BG3AI.GameContext.Attach, event, host)
  end
  local ok, sent = pcall(reporter.CommitEvent, event)
  if not ok or sent == false then
    log("could not ask for answers: " .. tostring(sent))
    return false
  end
  say("asked the app for an answer from " .. joinNames(namesOf(list)) .. ".")
  return true
end
CombatTalk.Ask = askForAnswers

--- Has the app gone quiet, or had the time for everyone it asks about a line?
function CombatTalk.AppIsDone(now)
  now = now or nowMs()
  local busySince = math.max(CombatTalk.LastTypedAt, CombatTalk.LastAskAt)
  return now - math.max(busySince, CombatTalk.LastAppLineAt) >= quietMs() or now - busySince >= ROUND_OVER_MS
end

local function askWhoeverIsLeft(now)
  if next(CombatTalk.Waiting) == nil then
    return
  end
  local ready = {}
  for key, waiting in pairs(CombatTalk.Waiting) do
    local age = now - waiting.since
    if age > WAIT_KEEP_MS or (not waiting.heard and age > UNHEARD_KEEP_MS)
        or uuidOf(combatOf(waiting.guid)) ~= waiting.combat or isDead(waiting.guid) then
      CombatTalk.Waiting[key] = nil
    elseif waiting.heard and waiting.asks < MAX_ASKS then
      ready[#ready + 1] = waiting
    end
  end
  if #ready == 0 or not CombatTalk.AppIsDone(now) or not CombatTalk.AnswersEnabled() then
    return
  end
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.IsPaused ~= nil and query(BG3AI.GameContext.IsPaused) == true then
    return
  end
  local host = hostGuid()
  for _, waiting in ipairs(ready) do
    waiting.distance = distanceBetween(host, waiting.guid)
  end
  -- Those not asked yet first, then the nearest.
  table.sort(ready, function(left, right)
    if left.asks ~= right.asks then
      return left.asks < right.asks
    end
    return left.distance < right.distance
  end)
  local able, named = {}, {}
  for _, waiting in ipairs(ready) do
    if #able < ASK_AT_ONCE and not named[waiting.name] and canAnswer(waiting.guid) then
      named[waiting.name] = true
      able[#able + 1] = waiting
    end
  end
  if #able == 0 then
    return
  end
  if askForAnswers(able) then
    for _, waiting in ipairs(able) do
      waiting.asks = waiting.asks + 1
    end
  end
end

-- After a load: the stand-down records tell that an enemy has given up or run
-- in the fight you are in.
local function recallWhoGaveUp()
  local combatGuid = combatOf(hostGuid())
  local combat = uuidOf(combatGuid)
  if combat ~= nil and CombatTalk.Settled[combat] == nil and BG3AI.StandDown ~= nil
      and BG3AI.StandDown.SomeoneLeft ~= nil and BG3AI.StandDown.SomeoneLeft(combatGuid) then
    CombatTalk.Settled[combat] = {guid = combatGuid}
  end
end

local function takeOutTheDowned(now)
  for combat, settled in pairs(CombatTalk.Settled) do
    local fighting, down = 0, {}
    for _, enemy in ipairs(enemiesIn(settled.guid)) do
      if enemy.down then
        down[#down + 1] = enemy
      else
        fighting = fighting + 1
      end
    end
    if fighting > 0 then
      settled.since = nil
    elseif #down == 0 then
      CombatTalk.Settled[combat] = nil -- nobody left at all
    elseif CombatTalk.DownedLeave() then
      settled.since = settled.since or now
      if now - settled.since >= SETTLED_HOLD_MS then
        settled.since = now + 30000 -- if one can't be taken out, not again at once
        say("nobody is left to fight: taking " .. joinNames(namesOf(down)) .. " out of it too.")
        for index, enemy in ipairs(down) do
          pcall(BG3AI.Actions.Execute, {
            action = "leave_combat",
            request_id = "BG3AI_DownedLeave_" .. tostring(now) .. "_" .. tostring(index),
            arguments = {actor_guid = enemy.guid, source = "downed_in_settled_fight"}
          })
        end
      end
    end
  end
end

-- For LeaveAreaService.lua.
CombatTalk.Tools = {
  plainText = plainText, padded = padded, findPhrase = findPhrase, turnedAround = TURNED_AROUND,
  uuidOf = uuidOf, query = query, queryBool = queryBool, mcmSetting = mcmSetting,
  displayName = displayName, hostGuid = hostGuid, onPartySide = onPartySide, partyNames = partyNames,
  combatOf = combatOf, isDead = isDead, isDown = isDown, enemiesIn = enemiesIn, canAnswer = canAnswer,
  distanceBetween = distanceBetween, positionOf = positionOf, joinNames = joinNames
}

function CombatTalk.Tick()
  local now = nowMs()
  askWhoeverIsLeft(now)
  recallWhoGaveUp()
  takeOutTheDowned(now)
end

local function tick()
  local ok, err = pcall(CombatTalk.Tick)
  if not ok then
    log("tick failed: " .. tostring(err))
  end
  Ext.Timer.WaitForRealtime(TICK_MS, tick)
end

Ext.Events.SessionLoaded:Subscribe(function()
  CombatTalk.Offers, CombatTalk.Waiting, CombatTalk.Settled, CombatTalk.GaveUpIn = {}, {}, {}, {}
  if not CombatTalk.Ticking then
    CombatTalk.Ticking = true
    Ext.Timer.WaitForRealtime(TICK_MS, tick)
  end
end)

-- !bg3ai_combat_talk [line]: the state of the fight's talking, or who a line
-- would be for.
Ext.RegisterConsoleCommand("bg3ai_combat_talk", function(_, ...)
  local line = table.concat({...}, " ")
  local combatGuid = combatOf(hostGuid())
  if combatGuid == nil then
    say("You are not in a fight.")
    return
  end
  if line ~= "" then
    local kind = CombatTalk.OfferIn(line)
    local meant = whoIsMeant(line, combatGuid, kind)
    say("for: " .. (#meant > 0 and joinNames(namesOf(meant)) or "nobody in particular")
      .. "; calls for an end to the fight: " .. (kind or "no") .. ".")
    return
  end
  for _, enemy in ipairs(enemiesIn(combatGuid)) do
    local waiting = CombatTalk.Waiting[enemy.uuid]
    say(enemy.name .. ": " .. (enemy.down and "down" or canAnswer(enemy.guid) and "can answer" or "can't answer now")
      .. (waiting ~= nil and (", owes you an answer (asked again " .. tostring(waiting.asks) .. "x)") or "")
      .. (CombatTalk.OfferFor(enemy.guid) ~= nil and ", has been called on to stop" or ""))
  end
  say("answers " .. (CombatTalk.AnswersEnabled() and "on" or "off") .. "; downed leave "
    .. (CombatTalk.DownedLeave() and "on" or "off") .. "; someone gave up in this fight: "
    .. (CombatTalk.TalkedDown(combatGuid) and "yes" or CombatTalk.Settled[uuidOf(combatGuid)] ~= nil and "no, but someone ran"
      or "no") .. ".")
end)

return CombatTalk
