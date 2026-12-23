-- Thoughts in the combat log, for thoughts that come without speech.
--
-- The BG3 AI App only writes speak.json when a character says something, so
-- a character who only thinks (or thinks while acting) never reached
-- Bridge.QueueThoughtForCombatLog. The app does record every line, thoughts
-- included, in BG3AIApp/In/dialogue_ui.json (its dialogue window feed). This
-- service reads that file and sends each new thought on:
--
--   * thought followed by that character's spoken line: left to speak.json,
--     which shows the thought after the spoken line. If speak.json never
--     brings it (the app only speaks some lines privately), it is shown here
--     after SPOKEN_WAIT_MS instead.
--   * thought with no spoken line: shown on its own after ALONE_WAIT_MS.
--
-- Thoughts the player typed into a Speak box are skipped; those were never
-- shown in the combat log. Which characters are shown is decided by the
-- three Combat Log checkboxes (see Bridge.QueueThoughtForCombatLog).
--
-- The peace detector (CombatWithdrawalService.lua) gets lines from here too:
-- a thought with no spoken line, so an enemy who only thinks "I'll take the
-- peace offer" still leaves the fight; and a spoken line that speak.json
-- never brought (the app keeps some lines private), with its thought. For
-- that the file is read even with the Combat Log checkboxes off.
-- CombatTalkService.lua is told of every line too, to know who has answered
-- you and when the app has gone quiet.

BG3AI = BG3AI or {}
BG3AI.ThoughtLog = BG3AI.ThoughtLog or {}

local ThoughtLog = BG3AI.ThoughtLog

local POLL_MS = 400
local ALONE_WAIT_MS = 1500
local SPOKEN_WAIT_MS = 45000
local TYPED_KEEP_MS = 10 * 60 * 1000
local MAX_PENDING = 40

ThoughtLog.Pending = ThoughtLog.Pending or {}
ThoughtLog.Typed = ThoughtLog.Typed or {}
ThoughtLog.Primed = false
ThoughtLog.Shown = ThoughtLog.Shown or 0

local function log(message)
  _P("[BG3AI][ThoughtLog] " .. tostring(message))
end

local function now()
  return Ext.Timer.MonotonicTime()
end

local function cleanText(value)
  local text = tostring(value or "")
  text = text:gsub("[\r\n]+", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  return text
end

local function lowerName(value)
  return string.lower(cleanText(value))
end

-- Called by ManualSpeechService when a typed thought is sent to the app.
function ThoughtLog.NoteTypedThought(text)
  local key = string.lower(cleanText(text))
  if key ~= "" then
    ThoughtLog.Typed[key] = now()
  end
end

local function isTyped(text)
  local time = now()
  for key, at in pairs(ThoughtLog.Typed) do
    if time - at > TYPED_KEEP_MS then
      ThoughtLog.Typed[key] = nil
    end
  end
  return ThoughtLog.Typed[string.lower(cleanText(text))] ~= nil
end

local function bridge()
  return BG3AI.Bridge
end

local function filePath()
  local bridgeService = bridge()
  local name = "dialogue_ui.json"
  if bridgeService.GetFileName ~= nil then
    name = bridgeService.GetFileName("DialogueUi", name)
  end
  return bridgeService.InPath(name)
end

local function resolveSpeaker(name)
  local nearby = BG3AI.NearbyCharacters
  if nearby == nil or nearby.ResolveGuidByDisplayName == nil then
    return nil
  end
  local ok, guid = pcall(nearby.ResolveGuidByDisplayName, name)
  if ok and guid ~= nil and guid ~= "" then
    return tostring(guid)
  end
  return nil
end

local function peaceDetectionOn()
  local withdrawal = BG3AI.CombatWithdrawal
  if withdrawal == nil or withdrawal.Enabled == nil or withdrawal.Consider == nil then
    return false
  end
  local ok, on = pcall(withdrawal.Enabled)
  if not (ok and on == true) and BG3AI.LeaveArea ~= nil and BG3AI.LeaveArea.Enabled ~= nil then
    ok, on = pcall(BG3AI.LeaveArea.Enabled) -- it reads the same lines
  end
  return ok and on == true
end

-- Hands a line to the peace detector unless speak.json already brought it
-- there (it does for most lines, when the line is actually spoken). The
-- detector itself ignores thoughts when that is switched off.
local function notePeace(guid, item)
  if not peaceDetectionOn() then
    return
  end
  local bridgeService = bridge()
  if bridgeService.ThoughtHandled ~= nil and bridgeService.ThoughtHandled(guid, item.text) then
    return
  end
  local ok, err = pcall(BG3AI.CombatWithdrawal.Consider, guid,
    item.spoken and (item.speech or "") or "", item.text)
  if not ok then
    log("peace check failed: " .. tostring(err))
  end
end

-- CombatTalkService is waiting for an enemy to answer you.
local function answersAwaited()
  return BG3AI.CombatTalk ~= nil and type(BG3AI.CombatTalk.Waiting) == "table"
    and next(BG3AI.CombatTalk.Waiting) ~= nil
end

local function combatLogWantsThoughts()
  local bridgeService = bridge()
  return bridgeService ~= nil and bridgeService.AnyThoughtsInCombatLogEnabled ~= nil
    and bridgeService.AnyThoughtsInCombatLogEnabled() == true
end

local function deliver(item)
  if isTyped(item.text) then
    return
  end
  local guid = item.guid or resolveSpeaker(item.speaker)
  if guid == nil then
    if not item.spoken and combatLogWantsThoughts() then
      log("no nearby character named '" .. tostring(item.speaker) .. "'; thought not shown")
    end
    return
  end
  notePeace(guid, item)
  if not combatLogWantsThoughts() then
    return
  end
  local queued, reason = bridge().QueueThoughtForCombatLog(guid, item.text, {speaker_guid = guid},
    "dialogue_ui", {alone = not item.spoken, low_priority = item.spoken})
  if queued then
    ThoughtLog.Shown = ThoughtLog.Shown + 1
    log("shown " .. (item.spoken and "late spoken" or "unspoken") .. " thought for " .. tostring(item.speaker))
  elseif reason ~= "already_handled" then
    log("thought for " .. tostring(item.speaker) .. " not shown: " .. tostring(reason))
  end
end

local function takeNewLines(lines, count)
  local first = math.max(1, #lines - count + 1)
  for index = first, #lines do
    local line = lines[index]
    if type(line) == "table" then
      local kind = tostring(line.kind or "")
      local speaker = tostring(line.speaker or "")
      local text = cleanText(line.text)
      if BG3AI.CombatTalk ~= nil and BG3AI.CombatTalk.OnAppLine ~= nil then
        pcall(BG3AI.CombatTalk.OnAppLine, kind, speaker)
      end
      local previous = ThoughtLog.LastLine
      ThoughtLog.LastLine = nil
      if kind == "thought" and text ~= "" and speaker ~= "" and not isTyped(text) then
        local item = {
          speaker = speaker,
          name = lowerName(speaker),
          text = text,
          guid = resolveSpeaker(speaker),
          spoken = false,
          due = now() + ALONE_WAIT_MS
        }
        table.insert(ThoughtLog.Pending, item)
        while #ThoughtLog.Pending > MAX_PENDING do
          table.remove(ThoughtLog.Pending, 1)
        end
        ThoughtLog.LastLine = item
      elseif kind == "speech" and previous ~= nil and previous.name == lowerName(speaker) then
        -- The app writes a reply's thought and its spoken line one after the
        -- other; speak.json will bring this thought with the spoken line.
        previous.spoken = true
        previous.speech = text
        previous.due = now() + SPOKEN_WAIT_MS
      end
    end
  end
end

local function readFile()
  local bridgeService = bridge()
  local raw = bridgeService.LoadText(filePath())
  if raw == nil then
    if not ThoughtLog.Primed then
      -- No file yet (the app has not shown a line since it started): the
      -- first file it writes is all new.
      ThoughtLog.Primed = true
      ThoughtLog.Session = ""
      ThoughtLog.Revision = 0
      ThoughtLog.LastLine = nil
    end
    return
  end
  if raw == ThoughtLog.LastRaw then
    return
  end
  local data = bridgeService.ParseJson(raw)
  if type(data) ~= "table" or type(data.lines) ~= "table" then
    -- Most likely caught while the app was writing it; read again next time.
    return
  end
  ThoughtLog.LastRaw = raw
  local session = tostring(data.session or "")
  local revision = tonumber(data.revision) or 0
  if not ThoughtLog.Primed then
    -- Lines already in the file are from before this load: don't replay them.
    ThoughtLog.Primed = true
    ThoughtLog.Session = session
    ThoughtLog.Revision = revision
    ThoughtLog.LastLine = nil
    return
  end
  local count
  if session ~= ThoughtLog.Session then
    -- The app was restarted: every line of its new session is new.
    count = revision
    ThoughtLog.LastLine = nil
  else
    count = revision - (ThoughtLog.Revision or 0)
  end
  ThoughtLog.Session = session
  ThoughtLog.Revision = revision
  if count > 0 then
    takeNewLines(data.lines, math.min(count, #data.lines))
  end
end

local function deliverDue()
  local time = now()
  local remaining = {}
  local due = {}
  for _, item in ipairs(ThoughtLog.Pending) do
    if time >= item.due then
      table.insert(due, item)
    else
      table.insert(remaining, item)
    end
  end
  ThoughtLog.Pending = remaining
  for _, item in ipairs(due) do
    local ok, err = pcall(deliver, item)
    if not ok then
      log("showing a thought failed: " .. tostring(err))
    end
  end
end

function ThoughtLog.PollOnce()
  local bridgeService = bridge()
  if bridgeService == nil or bridgeService.QueueThoughtForCombatLog == nil
      or bridgeService.AnyThoughtsInCombatLogEnabled == nil then
    return
  end
  if not bridgeService.AnyThoughtsInCombatLogEnabled() and not peaceDetectionOn() and not answersAwaited() then
    -- Off: forget where we were, so turning it on later doesn't replay.
    ThoughtLog.Primed = false
    ThoughtLog.LastRaw = nil
    ThoughtLog.LastLine = nil
    ThoughtLog.Pending = {}
    return
  end
  readFile()
  deliverDue()
end

function ThoughtLog.Status()
  return "dialogue_ui reader polling=" .. tostring(ThoughtLog.Polling == true)
    .. " primed=" .. tostring(ThoughtLog.Primed)
    .. " revision=" .. tostring(ThoughtLog.Revision or "")
    .. " pending=" .. tostring(#ThoughtLog.Pending)
    .. " shown=" .. tostring(ThoughtLog.Shown)
    .. " file=" .. tostring(bridge() ~= nil and filePath() or "")
end

local function tick()
  local ok, err = pcall(ThoughtLog.PollOnce)
  if not ok then
    log("poll failed: " .. tostring(err))
  end
  Ext.Timer.WaitForRealtime(POLL_MS, tick)
end

Ext.Events.SessionLoaded:Subscribe(function()
  ThoughtLog.Primed = false
  ThoughtLog.LastRaw = nil
  ThoughtLog.LastLine = nil
  ThoughtLog.Pending = {}
  if not ThoughtLog.Polling then
    ThoughtLog.Polling = true
    Ext.Timer.WaitForRealtime(POLL_MS, tick)
  end
end)

return ThoughtLog
