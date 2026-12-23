BG3AI = BG3AI or {}
BG3AI.Emotes = BG3AI.Emotes or {}

-- EmoteService.lua
--
-- Emotes are built into this mod (ScriptExtender/Lua/Emotes). Every character
-- gets a set of spells: casting one plays an animation, a looping pose, or a
-- voice line. Left alone, those look like ordinary spells, so the app would
-- log "Shadowheart cast Kneel 7: Divine", the AI would see dozens of "spells"
-- it could supposedly use, and voice lines would be treated as background barks.
--
-- This service turns them into roleplay instead:
--   * Animation/pose emotes are sent to the app exactly like a line the
--     player typed in the Speak box with an action in asterisks, e.g.
--     "*Kneeling down (hand on heart)*" or "*Levitating*", from whichever
--     character performed the emote.
--   * Voice-line emotes: the game plays the line as a voice bark, which
--     DialogCaptureService already captures with the real spoken text. That
--     capture is re-labelled as ordinary dialogue (not a background bark), so
--     the app reads it the same way as any other spoken line. If no capture
--     shows up in time, an approximate version of the line is sent instead.
--   * No emote is ever reported to the app as a spell cast, and emote spells
--     are left out of the spellbook lists sent to the app.
--
-- Descriptions come from BG3AI.EmoteProvider (Emotes/Server/BG3AIBridge.lua).
-- Without it, anything whose spell id starts with one of
-- Config.EmoteSpellPrefixes is still recognised and described from the
-- spell's in-game name.

local Emotes = BG3AI.Emotes
Emotes.PendingVoiceLines = Emotes.PendingVoiceLines or {}
Emotes.RecentEmotes = Emotes.RecentEmotes or {}
Emotes.RecentTargets = Emotes.RecentTargets or {}

local function log(message)
  BG3AI.DebugLog("Emotes", message)
end

local function getConfig()
  return BG3AI.Config or {}
end

local function nowMs()
  return tonumber(Ext.Timer.MonotonicTime()) or 0
end

local function enabled()
  return getConfig().EmoteIntegrationEnabled ~= false
end

-- Last 36 characters of a GUID string, so "S_Player_ShadowHeart_3ed7..." and
-- "3ed7..." compare equal.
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
  return name
end

local function translate(value)
  if value == nil then
    return ""
  end
  if type(value) == "table" or type(value) == "userdata" then
    local handle = nil
    pcall(function() handle = value.Handle and (value.Handle.Handle or value.Handle) end)
    if handle ~= nil then
      return translate(tostring(handle))
    end
    return ""
  end
  local text = tostring(value)
  if string.match(text, "^h%x+g%x+g") then
    text = string.gsub(text, ";%d+$", "")
    local ok, translated = pcall(function()
      return Ext.Loca.GetTranslatedString(text, "")
    end)
    if ok and translated ~= nil and translated ~= "" then
      return tostring(translated)
    end
    return ""
  end
  return text
end

-- In-game name of a spell, e.g. "Kneel 9: Hand on Heart".
function Emotes.SpellDisplayName(spell)
  if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.SpellDisplayName ~= nil then
    local ok, resolved = pcall(BG3AI.CharacterState.SpellDisplayName, spell)
    if ok and resolved ~= nil and resolved ~= "" then
      return tostring(resolved)
    end
  end
  local name = ""
  pcall(function()
    local stats = Ext.Stats.Get(spell, nil, false)
    if stats ~= nil then
      name = translate(stats.DisplayName)
    end
  end)
  return name
end

local function provider()
  if type(BG3AI.EmoteProvider) == "table" then
    return BG3AI.EmoteProvider
  end
  if type(BG3AIEmoteProvider) == "table" then
    return BG3AIEmoteProvider
  end
  return nil
end

local function hasDefaultPrefix(spell)
  local text = tostring(spell or "")
  for _, prefix in ipairs(getConfig().EmoteSpellPrefixes or {}) do
    if prefix ~= "" and string.sub(text, 1, string.len(prefix)) == prefix then
      return true
    end
  end
  return false
end

function Emotes.IsEmoteSpell(spell)
  if not enabled() then
    return false
  end
  local text = tostring(spell or "")
  if text == "" then
    return false
  end
  local p = provider()
  if p ~= nil and type(p.Owns) == "function" then
    local ok, owns = pcall(p.Owns, text)
    if ok and owns == true then
      return true
    end
  end
  return hasDefaultPrefix(text)
end

-- Fallback description when the provider doesn't have one: the spell's
-- in-game name as an action. "Kneel 9: Hand on Heart" -> "*Kneel (hand on heart)*".
local function defaultDescription(spell, target)
  local text = tostring(spell or "")
  if string.find(text, "Container", 1, true) then
    return {kind = "ignore"}
  end
  local name = Emotes.SpellDisplayName(text)
  if name == "" then
    name = text:gsub("^[%a]+_CLA_", ""):gsub("^CLA_Emotes_", ""):gsub("_", " ")
  end
  local base, variant = string.match(name, "^(.-)%s*%d*:%s*(.+)$")
  local action = base ~= nil and base ~= "" and (base .. " (" .. string.lower(variant) .. ")") or name
  if target ~= nil and target ~= "" then
    action = action .. " " .. target
  end
  return {kind = "action", text = action}
end

-- {kind = "action" | "voiceline" | "ignore", text, voicebark, approximate}
function Emotes.Describe(caster, spell, targetGuid)
  if BG3AI.Expressions ~= nil and BG3AI.Expressions.Describe ~= nil then
    local ok, description = pcall(BG3AI.Expressions.Describe, spell)
    if ok and type(description) == "table" and description.kind ~= nil then
      return description
    end
    if not ok then
      log("expression describe failed: " .. tostring(description))
    end
  end
  local targetName = targetGuid ~= nil and targetGuid ~= "" and displayName(targetGuid) or ""
  local p = provider()
  if p ~= nil and type(p.Describe) == "function" then
    local ok, description = pcall(p.Describe, caster, spell, targetName, Emotes.SpellDisplayName(spell))
    if ok and type(description) == "table" and description.kind ~= nil then
      return description
    end
    if not ok then
      log("emote provider Describe failed: " .. tostring(description))
    end
  end
  return defaultDescription(spell, targetName)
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

-- Sends `speech` to the app as if `caster` had typed it in the Speak box.
local function submit(caster, speech, extra)
  if BG3AI.ManualSpeech == nil or BG3AI.ManualSpeech.SubmitNarration == nil then
    log("ManualSpeech.SubmitNarration unavailable; emote not sent")
    return false
  end
  local ok, result = pcall(BG3AI.ManualSpeech.SubmitNarration, caster, speech, extra)
  if not ok then
    log("SubmitNarration failed: " .. tostring(result))
    return false
  end
  return result == true
end

-- Remember target-spell targets (UsingSpellOnTarget fires before CastSpell).
function Emotes.NoteTarget(caster, target, spell)
  Emotes.RecentTargets[guidKey(caster)] = {target = tostring(target or ""), spell = tostring(spell or ""), at = nowMs()}
end

local function recentTarget(caster, spell)
  local entry = Emotes.RecentTargets[guidKey(caster)]
  if entry ~= nil and entry.spell == tostring(spell) and nowMs() - (tonumber(entry.at) or 0) < 5000 then
    return entry.target
  end
  return nil
end

---------------------------------------------------------------------------
-- Voice lines
---------------------------------------------------------------------------

-- Called just before an emote starts a voice bark (and again from the
-- spell listeners below, for the same cast).
-- Repeated calls for the same caster/bark only extend the same entry.
function Emotes.ExpectVoiceLine(caster, voicebark, approximate, spell)
  if not enabled() then
    return
  end
  local key = guidKey(caster)
  local existing = Emotes.PendingVoiceLines[key]
  local now = nowMs()
  local windowMs = tonumber(getConfig().EmoteVoiceLineClaimWindowMs) or 6000
  -- Already expected (or already captured) for this cast: just fill in any
  -- details. A claimed entry is kept until its window ends so the later
  -- CastSpell for the same emote can't start a second wait (and a second,
  -- duplicate fallback line).
  if existing ~= nil and now - (tonumber(existing.at) or 0) < windowMs then
    existing.voicebark = existing.voicebark or (voicebark ~= nil and tostring(voicebark) or nil)
    existing.approximate = existing.approximate or approximate
    return
  end
  local entry = {
    caster = tostring(caster or ""),
    voicebark = voicebark ~= nil and tostring(voicebark) or nil,
    approximate = approximate,
    spell = tostring(spell or ""),
    at = now,
    claimed = false
  }
  Emotes.PendingVoiceLines[key] = entry
  Ext.Timer.WaitForRealtime(windowMs, function()
    if Emotes.PendingVoiceLines[key] == entry then
      Emotes.PendingVoiceLines[key] = nil
    end
    if entry.claimed == true then
      return
    end
    if getConfig().EmoteVoiceLineFallback == false then
      return
    end
    local line = tostring(entry.approximate or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if line == "" then
      local name = Emotes.SpellDisplayName(entry.spell)
      line = name ~= "" and name or ""
    end
    if line == "" then
      return
    end
    log("no voice bark capture for " .. tostring(entry.caster) .. " -- sending approximate line")
    submit(entry.caster, line, {
      origin = "emote_voiceline_fallback",
      emote_spell = entry.spell,
      approximate = true
    })
  end)
end

-- DialogCaptureService calls this for every voice bark it is about to send.
-- If the bark was started by an emote, relabel it as ordinary dialogue.
function Emotes.ClaimVoiceBarkCapture(message, sourceGuid)
  if not enabled() or type(message) ~= "table" or type(message.payload) ~= "table" then
    return false
  end
  local payload = message.payload
  local candidates = {guidKey(sourceGuid)}
  for _, line in ipairs(payload.lines or {}) do
    if type(line) == "table" and line.speaker_guid ~= nil then
      table.insert(candidates, guidKey(line.speaker_guid))
    end
  end
  local dialog = string.lower(tostring(payload.dialog or ""))
  local now = nowMs()
  local windowMs = tonumber(getConfig().EmoteVoiceLineClaimWindowMs) or 6000
  local matchedKey, matched = nil, nil
  for key, entry in pairs(Emotes.PendingVoiceLines) do
    if entry.claimed ~= true and now - (tonumber(entry.at) or 0) <= windowMs then
      local barkMatch = entry.voicebark ~= nil and entry.voicebark ~= ""
        and string.find(dialog, string.lower(entry.voicebark), 1, true) ~= nil
      local speakerMatch = false
      for _, candidate in ipairs(candidates) do
        if candidate ~= "" and candidate == key then
          speakerMatch = true
        end
      end
      if barkMatch or speakerMatch then
        matchedKey, matched = key, entry
        if barkMatch then
          break
        end
      end
    end
  end
  if matched == nil then
    return false
  end
  matched.claimed = true
  payload.voice_bark = false
  payload.automated = false
  payload.capture_kind = "dialogue"
  payload.emote_voiceline = true
  payload.emote_spell = matched.spell
  for _, line in ipairs(payload.lines or {}) do
    if type(line) == "table" then
      line.emote_voiceline = true
    end
  end
  log("emote voice line captured as dialogue for " .. tostring(matched.caster))
  return true
end

---------------------------------------------------------------------------
-- Casts
---------------------------------------------------------------------------

-- UsingSpell and CastSpell both lead here; only the first one in a short
-- window does anything.
local function firstSeen(caster, spell)
  local key = guidKey(caster) .. "|" .. tostring(spell)
  local now = nowMs()
  local last = tonumber(Emotes.RecentEmotes[key])
  if last ~= nil and now - last < 1500 then
    return false
  end
  Emotes.RecentEmotes[key] = now
  for otherKey, seenAt in pairs(Emotes.RecentEmotes) do
    if now - (tonumber(seenAt) or 0) > 20000 then
      Emotes.RecentEmotes[otherKey] = nil
    end
  end
  return true
end

-- Returns true when `spell` was an emote and has been handled (so the caller
-- must not report it as a spell cast).
function Emotes.OnEmoteSpell(caster, spell, targetGuid)
  if not Emotes.IsEmoteSpell(spell) then
    return false
  end
  if not firstSeen(caster, spell) then
    return true
  end
  local target = targetGuid
  if target == nil or target == "" then
    target = recentTarget(caster, spell)
  end
  local description = Emotes.Describe(caster, spell, target)
  if description.kind == "voiceline" then
    Emotes.ExpectVoiceLine(caster, description.voicebark, description.approximate, spell)
  elseif description.kind == "action" then
    local text = asAction(description.text)
    if text ~= "" then
      submit(caster, text, {origin = "emote", emote_spell = tostring(spell)})
    end
  end
  log("emote " .. tostring(spell) .. " by " .. tostring(caster) .. " -> " .. tostring(description.kind))
  return true
end

local function registerEvent(name, arity, callback)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(name, arity, "after", function(...)
      local callbackOk, callbackErr = pcall(callback, ...)
      if not callbackOk then
        log(name .. " emote listener failed: " .. tostring(callbackErr))
      end
    end)
  end)
  if not ok then
    log("failed to register " .. name .. ": " .. tostring(err))
  end
end

-- ImmediateCast shouts, including the expression buttons, often fire
-- UsingSpell and never CastSpell. Voice lines still only register an
-- expectation here; the spoken words arrive with the bark. Actions are
-- sent now. firstSeen drops the later CastSpell so the app gets one line.
registerEvent("UsingSpell", 5, function(caster, spell)
  if not Emotes.IsEmoteSpell(spell) then
    return
  end
  local description = Emotes.Describe(caster, spell, nil)
  if description.kind == "voiceline" then
    Emotes.ExpectVoiceLine(caster, description.voicebark, description.approximate, spell)
  elseif description.kind == "action" then
    Emotes.OnEmoteSpell(caster, spell, nil)
  end
end)

registerEvent("UsingSpellOnTarget", 6, function(caster, target, spell)
  if Emotes.IsEmoteSpell(spell) then
    Emotes.NoteTarget(caster, target, spell)
  end
end)

Ext.Events.SessionLoaded:Subscribe(function()
  Emotes.PendingVoiceLines = {}
  Emotes.RecentEmotes = {}
  Emotes.RecentTargets = {}
end)

-- !bg3ai_emote_test <spell id> -- shows how BG3AI would describe an emote
-- for the host character, without sending anything.
Ext.RegisterConsoleCommand("bg3ai_emote_test", function(cmd, spell)
  local host = ""
  pcall(function() host = tostring(Osi.GetHostCharacter() or "") end)
  local description = Emotes.Describe(host, tostring(spell or ""), nil)
  _P("[BG3AI][Emotes] spell=" .. tostring(spell)
    .. " is_emote=" .. tostring(Emotes.IsEmoteSpell(spell))
    .. " provider=" .. tostring(provider() ~= nil)
    .. " kind=" .. tostring(description.kind)
    .. " text=" .. tostring(description.text or description.approximate or ""))
end)

log("registered emote integration")
