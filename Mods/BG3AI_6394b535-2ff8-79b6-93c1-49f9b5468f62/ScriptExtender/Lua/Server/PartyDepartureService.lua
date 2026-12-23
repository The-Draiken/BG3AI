-- PartyDepartureService.lua
--
-- Whenever a companion leaves the party on her own, this relocates her to
-- a chosen destination instead of letting her idle wherever she stood or
-- trudge off to camp. The player removing her does not count.
--
-- CharacterLeftParty cannot tell those apart by itself. The base game
-- raises it from RemovePartyFollower/RemoveAllPartyFollowers and from
-- MakeNPC, and both "she left" and "the player removed her" go through
-- those calls. Relocating on the event alone sent Lae'zel to the Mountain
-- Pass whenever the player dismissed her. This file only relocates a
-- self-leave:
--   * the mod's own leave_party action (ActionService.lua's leaveParty(),
--     which marks her just before the remove call),
--   * the base game's low-approval Leaving dialog (armed once her approval
--     of the host is at or below PartyDepartureLowApprovalThreshold; the
--     Warning1/Warning2/Leaving chain lives in GLO_Origin_Laezel.txt),
--   * a story departure that starts a leave dialog or sets a leave flag,
--     such as Lae'zel breaking off at the Githyanki chokepoint
--     (PROC_Origins_CompanionLeaveTemporarily("LaezelRanToKnight") in
--     Act1_PLA_GithChokepoint.txt).
-- The player removing her -- the party screen, sending her to camp, or
-- dismissing her by hand -- raises the same event and is left wherever the
-- base game just put her.
--
-- Destinations are configured in Config.lua's PartyDepartureDestinations,
-- keyed by the departing character's GUID -> a level object/trigger GUID to
-- TeleportTo. Lae'zel defaults to the exact marker the base game itself
-- uses to place her out in the Mountain Pass (see Config.lua's comment for
-- the source reference), so a Lae'zel who leaves this playthrough ends up
-- roughly where the base game itself would leave her to be found again.
--
-- Relocating her is only half of it -- standing at the right coordinates
-- doesn't by itself make the base game's own re-recruitment dialogue
-- available. For Lae'zel specifically, vanilla only offers that through a
-- level trigger box (S_PLA_UpdateLaezelRecruitBox) that it explicitly
-- UNREGISTERS for the player the moment she's first recruited -- meaning
-- for anyone who was already recruited once (as she will have been, in this
-- scenario) it's switched off and won't fire again on its own. So right
-- after relocating a configured character, this also re-registers whatever
-- trigger is listed for them in Config.lua's PartyDepartureReRecruitTriggers
-- (Osi.TriggerRegisterForPlayers -- confirmed against the BG3 Osiris
-- reference as the real name; an earlier version of this file called it as
-- Osi.PROC_TriggerRegisterForPlayers, which is not a real Osiris call and
-- would have silently no-opped via the pcall below every time), which turns
-- that base-game logic back on. Walking into that trigger box afterward
-- should let the base
-- game's own "2nd recruit" Osiris rules (Act1_PLA_GithChokepoint.txt) take
-- over and set up the real, voiced Plains recruitment dialog
-- (Laezel_Recruitment_Plains_...) rather than leaving her a mute, inert NPC.
--
-- Disabling: there's no separate on/off switch. A character simply isn't
-- relocated unless they have an entry in PartyDepartureDestinations, so
-- removing (or never adding) an entry there is how this gets disabled for
-- that character; leaving the whole table empty makes this file a no-op.
-- (PartyDepartureReRecruitTriggers entries are likewise only consulted for
-- characters that also have a destination configured.)
--
-- Load-time false positives: BG3's own save-load process re-establishes
-- party state as it comes up, and that can raise CharacterLeftParty for a
-- companion who was NOT actually kicked out during play -- confirmed the
-- hard way: loading a save produced a Lae'zel who was already an NPC and
-- already relocated to the Mountain Pass before the player had even walked
-- out of camp, with nothing having actually happened in that play session.
-- To keep this reacting only to a departure that happens while you're
-- actually playing, CharacterLeftParty is ignored for a short grace window
-- right after each session load (Ext.Events.SessionLoaded) -- see
-- Config.lua's PartyDepartureLoadGraceMs.
--
-- "Wait here"/"wait at camp" false positives: CharacterLeftParty's own
-- documentation lists RemovePartyFollower as one of its triggers, and
-- asking a companion to wait at camp goes through that exact call without
-- fully removing them from the roster -- Osiris keeps IsPartyFollower
-- (actively traveling with you) and IsPartyMember (recruited at all,
-- camped companions included) as separate queries. So before relocating
-- anyone, Departure.OnCharacterLeftParty re-checks Osi.IsPartyMember: if
-- it's still true, the character was only benched, not actually let go,
-- and this leaves them exactly where the base game's own camp logic put
-- them instead of yanking them off to a departure destination.
--
-- Party-size-limiter mod false positives: a third-party mod that trims the
-- active party down to N members before a long rest and restores it
-- afterward (e.g. so a rest doesn't get blocked by an over-limit party) can
-- raise CharacterLeftParty for a companion it only meant to bench for the
-- rest -- confirmed the hard way, with Lae'zel relocated to the Mountain
-- Pass as a real departure purely because such a mod trimmed her out.
-- Unlike "wait at camp" above, such a mod can drop the trimmed companion out
-- of IsPartyMember too (not just IsPartyFollower), so the IsPartyMember
-- check alone doesn't catch it -- to Osiris it looks identical to an actual
-- departure.
--
-- Confirmed directly against one such mod's own Osiris source (the
-- "Configurable Party Limit"/"Adjustable Party Limit" mod): it does the trim
-- via PROC_GLO_PartyMembers_Remove when the player casts its
-- Shout_TrimPartyToFour spell, and the restore via PROC_GLO_PartyMembers_Add
-- when the player later casts its Shout_RestoreParty spell -- both driven by
-- CastedSpell, NOT by the actual LongRestStarted/LongRestFinished Osiris
-- events (that mod merely gates SetLongRestAvailable on the party already
-- being trimmed; it doesn't do the trim/restore itself at rest time). So
-- CharacterLeftParty is ignored for a window opened by either of two
-- mechanisms, to cover this mod precisely as well as stay a reasonable
-- generic fallback for a different party-limiter mod that trims closer to
-- the actual rest: (1) CastedSpell of "Shout_TrimPartyToFour" or
-- "Shout_RestoreParty" specifically (the precise trigger for this mod), and
-- (2) Osiris's own LongRestStarted/LongRestFinished events (a generic
-- fallback). Either one opens/extends the same window -- see
-- Departure.RestSuppressUntil below and Config.lua's
-- PartyDepartureRestGraceMs.

BG3AI = BG3AI or {}
BG3AI.PartyDeparture = BG3AI.PartyDeparture or {}

local Departure = BG3AI.PartyDeparture

local function log(message)
  BG3AI.DebugLog("PartyDeparture", message)
end

local function nullGuid()
  return tostring((BG3AI.Config or {}).NullGuid or "NULL_00000000-0000-0000-0000-000000000000")
end

local function isGuid(value)
  local text = tostring(value or "")
  return text ~= "" and text ~= nullGuid()
end

local function monotonicMs()
  return tonumber(Ext.Timer.MonotonicTime()) or 0
end

-- character_guid -> monotonic-ms this character was last relocated, so a
-- single logical departure that raises CharacterLeftParty more than once
-- (e.g. once from RemovePartyFollower, again from MakeNPC) only teleports
-- them once.
Departure.RecentRelocations = Departure.RecentRelocations or {}

local function loadGraceMs()
  local ms = tonumber((BG3AI.Config or {}).PartyDepartureLoadGraceMs)
  if ms == nil or ms < 0 then
    return 15000
  end
  return ms
end

-- monotonic-ms before which CharacterLeftParty is treated as save-load
-- noise rather than a real in-play departure. Set as soon as this file
-- loads (the server Lua state is rebuilt on every session load, so this
-- itself already runs close to load time) and refreshed on the explicit
-- SessionLoaded event below.
Departure.SessionReadyAt = monotonicMs() + loadGraceMs()

Ext.Events.SessionLoaded:Subscribe(function()
  Departure.SessionReadyAt = monotonicMs() + loadGraceMs()
  log("session (re)loaded -- ignoring CharacterLeftParty as save-load noise for the next "
    .. tostring(loadGraceMs()) .. "ms")
end)

local function restGraceMs()
  local ms = tonumber((BG3AI.Config or {}).PartyDepartureRestGraceMs)
  if ms == nil or ms < 0 then
    return 30000
  end
  return ms
end

-- monotonic-ms before which CharacterLeftParty is treated as a third-party
-- party-size-limiter mod's rest-time trim/restore rather than a real
-- departure (see the "Party-size-limiter mod false positives" note at the
-- top of this file). 0 means no rest is currently within its grace window.
Departure.RestSuppressUntil = Departure.RestSuppressUntil or 0

local function extendRestSuppression(reason)
  local ms = restGraceMs()
  if ms <= 0 then
    return
  end
  Departure.RestSuppressUntil = monotonicMs() + ms
  log("ignoring CharacterLeftParty as long-rest party-trim noise for the next "
    .. tostring(ms) .. "ms (" .. tostring(reason) .. ")")
end

-- Spell names used by the "Configurable Party Limit"/"Adjustable Party
-- Limit" mod's own trim/restore shouts (confirmed directly from that mod's
-- Osiris source: ZZ_ConfigurablePartyLimit_TrimParty.txt and
-- _RestoreParty.txt). This is the precise trigger for THIS mod -- see the
-- "Party-size-limiter mod false positives" note at the top of this file.
local PARTY_LIMITER_SPELLS = {
  Shout_TrimPartyToFour = true,
  Shout_RestoreParty = true
}

local function registerRestListeners()
  local ok, err = pcall(function()
    -- Fires once RequestLongRest has actually succeeded. Kept as a generic
    -- fallback for a party-limiter mod that trims/restores at actual
    -- rest-time rather than via its own spell (unlike the mod this was
    -- confirmed against, see CastedSpell below for that one).
    Ext.Osiris.RegisterListener("LongRestStarted", 0, "after", function()
      extendRestSuppression("LongRestStarted")
    end)
    -- Fires on waking up the next morning -- generic fallback, see above.
    Ext.Osiris.RegisterListener("LongRestFinished", 0, "after", function()
      extendRestSuppression("LongRestFinished")
    end)
    -- The precise trigger for the "Configurable Party Limit" mod: its own
    -- trim/restore shouts, cast directly by the player (independent of, and
    -- not necessarily close in time to, LongRestStarted/LongRestFinished --
    -- the trim happens BEFORE a rest is even allowed to start, and the
    -- restore can happen any time after waking, whenever the player gets
    -- around to casting it).
    Ext.Osiris.RegisterListener("CastedSpell", 5, "after",
      function(caster, spell, spellType, storyActionId, cause)
        local spellName = tostring(spell or "")
        if PARTY_LIMITER_SPELLS[spellName] == true then
          extendRestSuppression("CastedSpell:" .. spellName)
        end
      end)
  end)
  if not ok then
    log("failed to register long-rest/party-limiter-spell listeners: " .. tostring(err))
  end
end

registerRestListeners()

local function pruneRecentRelocations(now, windowMs)
  local pruneAfter = math.max(windowMs * 2, 20000)
  for guid, relocatedAt in pairs(Departure.RecentRelocations or {}) do
    if now - (tonumber(relocatedAt) or 0) > pruneAfter then
      Departure.RecentRelocations[guid] = nil
    end
  end
end

local function departureDestination(character)
  local destinations = (BG3AI.Config or {}).PartyDepartureDestinations
  if type(destinations) ~= "table" then
    return nil
  end
  local destination = destinations[tostring(character)]
  if isGuid(destination) then
    return tostring(destination)
  end
  return nil
end

local function reRecruitTrigger(character)
  local triggers = (BG3AI.Config or {}).PartyDepartureReRecruitTriggers
  if type(triggers) ~= "table" then
    return nil
  end
  local trigger = triggers[tostring(character)]
  if isGuid(trigger) then
    return tostring(trigger)
  end
  return nil
end

-- guid -> { untilMs, reason, instanceId }. A CharacterLeftParty is only a
-- relocation when one of these is still inside its window, or low approval
-- has her armed to walk out. The player dismissing her sets neither.
Departure.Voluntary = Departure.Voluntary or {}
-- guid -> true once her approval of the host is at or below the leave
-- threshold. Cleared when approval climbs back above it, when she rejoins,
-- or after she has actually been relocated.
Departure.LowApproval = Departure.LowApproval or {}
-- dialog instance id -> dialog name, for Leaving conversations that arm a
-- self-leave and then shrink it if she is talked into staying.
Departure.SelfLeaveDialogs = Departure.SelfLeaveDialogs or {}

-- Set on a companion by story/approval when they are the one leaving.
-- Distinct from the player dismissing them through the party UI.
local SELF_LEAVE_FLAG = "363c71f4-8b46-c0c0-4bbb-0e5a85e4652d"

local function positiveMs(name, fallback)
  local ms = tonumber((BG3AI.Config or {})[name])
  if ms == nil or ms < 0 then
    return fallback
  end
  return ms
end

local function voluntaryActionMs()
  return positiveMs("PartyDepartureVoluntaryActionMs", 20000)
end

local function voluntaryDialogMs()
  return positiveMs("PartyDepartureVoluntaryDialogMs", 180000)
end

local function voluntaryDialogEndGraceMs()
  return positiveMs("PartyDepartureVoluntaryDialogEndGraceMs", 8000)
end

local function lowApprovalThreshold()
  local value = tonumber((BG3AI.Config or {}).PartyDepartureLowApprovalThreshold)
  if value == nil then
    return -50
  end
  return value
end

local function containsText(value, needle)
  return string.find(string.lower(tostring(value or "")), needle, 1, true) ~= nil
end

-- Config keys are the full Osiris name (S_Player_Laezel_<uuid>). Events
-- sometimes hand back that name and sometimes just the uuid.
local function configuredKey(character)
  local text = tostring(character or "")
  if text == "" then
    return nil
  end
  if departureDestination(text) ~= nil then
    return text
  end
  local destinations = (BG3AI.Config or {}).PartyDepartureDestinations
  if type(destinations) ~= "table" then
    return nil
  end
  for key in pairs(destinations) do
    local name = tostring(key)
    if name == text or string.find(name, text, 1, true) or string.find(text, name, 1, true) then
      return name
    end
  end
  return nil
end

local function isPartyMember(character)
  local ok, value = pcall(function()
    return Osi.IsPartyMember(character, 1)
  end)
  return ok and (value == true or tonumber(value) == 1)
end

local function sameCharacter(a, b)
  local left = string.lower(tostring(a or ""))
  local right = string.lower(tostring(b or ""))
  if left == "" or right == "" then
    return false
  end
  return left == right or string.find(left, right, 1, true) ~= nil or string.find(right, left, 1, true) ~= nil
end

local function hostCharacter()
  local ok, host = pcall(function()
    return Osi.GetHostCharacter()
  end)
  if ok and isGuid(host) then
    return tostring(host)
  end
  return nil
end

local function approvalOf(character)
  local host = hostCharacter()
  if host == nil then
    return nil
  end
  local ok, rating = pcall(function()
    return Osi.GetApprovalRating(character, host)
  end)
  if not ok then
    return nil
  end
  return tonumber(rating)
end

local function isSelfLeaveDialog(dialog)
  local name = string.lower(tostring(dialog or ""))
  if name == "" then
    return false
  end
  if containsText(name, "rantoknight") or containsText(name, "githchokepoint")
    or containsText(name, "leaveparty") or containsText(name, "leavesparty")
    or containsText(name, "leftparty") or containsText(name, "companionleave")
    or containsText(name, "_leaving") then
    return true
  end
  return containsText(name, "lowapproval") and containsText(name, "leav")
end

local function isSelfLeaveFlag(flag)
  local text = string.lower(tostring(flag or ""))
  if text == "" or containsText(text, "removefrompartyafterdialog") then
    return false
  end
  if text == string.lower(SELF_LEAVE_FLAG) or containsText(text, SELF_LEAVE_FLAG) then
    return true
  end
  local nameOk, name = pcall(function()
    return Osi.GetFlagName(flag)
  end)
  if nameOk then
    text = text .. " " .. string.lower(tostring(name or ""))
  end
  if containsText(text, "removefrompartyafterdialog") then
    return false
  end
  if containsText(text, "rantoknight") or containsText(text, "leaveparty")
    or containsText(text, "leavesparty") or containsText(text, "leftparty")
    or containsText(text, "companionleave") or containsText(text, "leaves_party") then
    return true
  end
  return containsText(text, "lowapproval") and containsText(text, "leav")
end

--- Arms a self-leave for `character`. A mark that already lasts longer is
--- left in place, so a short leave_party mark cannot cut down a Leaving
--- dialog's window. Dialog end shrinks its own mark directly.
function Departure.MarkVoluntary(character, reason, durationMs, instanceId)
  local key = configuredKey(character)
  if key == nil then
    return
  end
  local ms = tonumber(durationMs)
  if ms == nil or ms < 0 then
    ms = voluntaryActionMs()
  end
  local untilMs = monotonicMs() + ms
  local existing = Departure.Voluntary[key]
  if existing ~= nil and (tonumber(existing.untilMs) or 0) > untilMs then
    return
  end
  Departure.Voluntary[key] = {
    untilMs = untilMs,
    reason = tostring(reason or "self_leave"),
    instanceId = instanceId ~= nil and tostring(instanceId) or nil
  }
  log(key .. " armed as a self-leave (" .. tostring(reason) .. ") for " .. tostring(ms) .. "ms")
end

function Departure.ClearVoluntary(character)
  local key = configuredKey(character) or tostring(character or "")
  if key ~= "" then
    Departure.Voluntary[key] = nil
  end
  local raw = tostring(character or "")
  if raw ~= "" and raw ~= key then
    Departure.Voluntary[raw] = nil
  end
end

local function voluntaryEntry(character)
  local raw = tostring(character or "")
  if Departure.Voluntary[raw] ~= nil then
    return Departure.Voluntary[raw], raw
  end
  local key = configuredKey(character)
  if key ~= nil and Departure.Voluntary[key] ~= nil then
    return Departure.Voluntary[key], key
  end
  return nil, key or raw
end

local function isVoluntary(character)
  local entry = voluntaryEntry(character)
  if entry ~= nil and monotonicMs() < (tonumber(entry.untilMs) or 0) then
    return true, tostring(entry.reason or "self_leave")
  end
  local key = configuredKey(character) or tostring(character or "")
  if Departure.LowApproval[key] == true or Departure.LowApproval[tostring(character or "")] == true then
    return true, "low_approval"
  end
  return false, nil
end

local function syncLowApproval(character)
  local key = configuredKey(character)
  if key == nil then
    return
  end
  local rating = approvalOf(key)
  if rating ~= nil and rating <= lowApprovalThreshold() then
    if Departure.LowApproval[key] ~= true then
      log(key .. " approval " .. tostring(rating) .. " is at the self-leave threshold")
    end
    Departure.LowApproval[key] = true
  else
    Departure.LowApproval[key] = nil
  end
end

local function syncConfiguredLowApproval()
  local destinations = (BG3AI.Config or {}).PartyDepartureDestinations
  if type(destinations) ~= "table" then
    return
  end
  for key in pairs(destinations) do
    syncLowApproval(key)
  end
end

local function eachInvolvedNpc(instanceId, callback)
  local ok, count = pcall(function()
    return Osi.DialogGetNumberOfInvolvedNPCs(instanceId)
  end)
  count = ok and tonumber(count) or 0
  if count == nil or count <= 0 then
    return
  end
  for index = 0, count do
    local npcOk, npc = pcall(function()
      return Osi.DialogGetInvolvedNPC(instanceId, index)
    end)
    if npcOk and isGuid(npc) then
      callback(npc)
    end
  end
end

local function noteSelfLeaveDialog(dialog, instanceId)
  if not isSelfLeaveDialog(dialog) then
    return
  end
  local id = tostring(instanceId)
  Departure.SelfLeaveDialogs[id] = tostring(dialog or "")
  eachInvolvedNpc(instanceId, function(npc)
    Departure.MarkVoluntary(npc, "dialog:" .. tostring(dialog), voluntaryDialogMs(), id)
  end)
end

local function finishSelfLeaveDialog(instanceId)
  local id = tostring(instanceId)
  if Departure.SelfLeaveDialogs[id] == nil then
    return
  end
  Departure.SelfLeaveDialogs[id] = nil
  local grace = voluntaryDialogEndGraceMs()
  for key, entry in pairs(Departure.Voluntary) do
    if tostring(entry.instanceId or "") == id and isPartyMember(key) then
      entry.untilMs = monotonicMs() + grace
      entry.reason = tostring(entry.reason or "dialog") .. ":stayed"
      log(key .. " Leaving dialog ended and she is still in the party -- "
        .. "self-leave mark shrinks to " .. tostring(grace) .. "ms")
    end
  end
end

--- Called for Osi's CharacterLeftParty(_Character). The event fires for every
--- removal; relocation happens only when she left on her own.
function Departure.OnCharacterLeftParty(character)
  if not isGuid(character) then
    return
  end

  -- CharacterLeftParty fires from RemovePartyFollower (per its own
  -- documentation), and being asked to wait at camp/wait here goes through
  -- that same call without ever making the character a full NPC or actually
  -- removing them from the roster -- Osiris still distinguishes "party
  -- follower" (actively traveling with you) from "party member" (recruited
  -- at all, camped companions included), via the separate IsPartyFollower
  -- and IsPartyMember queries. So if IsPartyMember still says true right
  -- after this event, the character wasn't actually let go -- they were
  -- just benched -- and this must NOT relocate them; they should stay
  -- exactly where the base game's own "wait here"/"wait at camp" logic put
  -- them. Dropping out of IsPartyMember is necessary, but not sufficient:
  -- the player dismissing her fully also does that. The self-leave check
  -- further down is what decides whether this removal is hers.
  if isPartyMember(character) then
    log(tostring(character) .. " CharacterLeftParty fired but IsPartyMember is still true -- "
      .. "this looks like being benched (e.g. 'wait here'/'wait at camp'), not an actual departure -- "
      .. "skipping relocation")
    return
  end

  local now = monotonicMs()
  if Departure.SessionReadyAt == nil or now < Departure.SessionReadyAt then
    log(tostring(character) .. " CharacterLeftParty fired during the post-load grace window -- "
      .. "treating as save-load reconciliation noise, not a real departure, and skipping relocation")
    return
  end

  if Departure.RestSuppressUntil ~= nil and now < Departure.RestSuppressUntil then
    log(tostring(character) .. " CharacterLeftParty fired during the long-rest grace window -- "
      .. "treating as a party-size-limiter mod's rest-time trim, not a real departure, and skipping relocation")
    return
  end

  local destination = departureDestination(character)
  if destination == nil then
    -- No configured destination for this character -- leave whatever the
    -- base game (or our own leaveParty() fallback) already did in place.
    return
  end

  -- Still a member was already excluded above (sent to camp / told to wait).
  -- A full removal with no self-leave mark is the player dismissing her.
  -- She keeps the base game's own result of that dismiss instead of being
  -- pulled to the departure destination.
  local voluntary, voluntaryReason = isVoluntary(character)
  if not voluntary then
    log(tostring(character) .. " left the party without leaving on her own -- "
      .. "this looks like the player removing her, so skipping relocation")
    return
  end

  local windowMs = tonumber((BG3AI.Config or {}).PartyDepartureDedupeWindowMs) or 10000
  if windowMs < 0 then
    windowMs = 0
  end
  pruneRecentRelocations(now, windowMs)
  if windowMs > 0 then
    local lastRelocatedAt = tonumber(Departure.RecentRelocations[tostring(character)])
    if lastRelocatedAt ~= nil and now - lastRelocatedAt < windowMs then
      return
    end
  end
  Departure.RecentRelocations[tostring(character)] = now
  Departure.ClearVoluntary(character)
  local approvalKey = configuredKey(character) or tostring(character)
  Departure.LowApproval[approvalKey] = nil
  Departure.LowApproval[tostring(character)] = nil

  log(tostring(character) .. " left the party on her own (" .. tostring(voluntaryReason)
    .. ") -- relocating to configured departure destination " .. tostring(destination))

  local ok, err = pcall(function()
    -- TeleportTo(_SourceObject, _TargetObject, _Event, _TeleportLinkedCharacters,
    --   _TeleportPartyFollowers, _TeleportSummons, _LeaveCombat, _SnapToGround)
    -- No linked characters/followers/summons dragged along (they're gone
    -- solo), force them out of combat if they happened to still be flagged
    -- in one, and snap to the nearest valid AI-grid position rather than an
    -- exact (possibly stale/underground) coordinate.
    return Osi.TeleportTo(character, destination, "", 0, 0, 0, 1, 1)
  end)
  if not ok then
    log("TeleportTo failed for " .. tostring(character) .. " -> " .. tostring(destination) .. ": " .. tostring(err))
  end

  -- Being physically at the destination isn't enough on its own -- re-arm
  -- whatever base-game trigger box actually drives the "find/re-recruit her
  -- here" dialogue setup for this character (see Config.lua's
  -- PartyDepartureReRecruitTriggers for exactly why this is necessary for
  -- Lae'zel specifically: vanilla unregisters that box the moment she's
  -- first recruited, so it has to be turned back on for this to work a
  -- second time).
  local trigger = reRecruitTrigger(character)
  if trigger ~= nil then
    local triggerOk, triggerErr = pcall(function()
      -- Real Osiris name is TriggerRegisterForPlayers, no "PROC_" prefix --
      -- confirmed against the BG3 Osiris function reference. This used to
      -- call the nonexistent Osi.PROC_TriggerRegisterForPlayers, which threw
      -- inside this pcall and was silently swallowed every time, so the
      -- trigger was never actually being re-armed.
      return Osi.TriggerRegisterForPlayers(trigger)
    end)
    if triggerOk then
      log("re-registered re-recruit trigger " .. tostring(trigger) .. " for players after relocating "
        .. tostring(character))
    else
      log("TriggerRegisterForPlayers failed for trigger " .. tostring(trigger) .. ": " .. tostring(triggerErr))
    end
  end
end

local function registerListener()
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener("CharacterLeftParty", 1, "after", function(character)
      local callbackOk, callbackErr = pcall(Departure.OnCharacterLeftParty, character)
      if not callbackOk then
        log("CharacterLeftParty listener failed: " .. tostring(callbackErr))
      end
    end)
    Ext.Osiris.RegisterListener("CharacterJoinedParty", 1, "after", function(character)
      Departure.ClearVoluntary(character)
      syncLowApproval(character)
    end)
    -- Approval crossing the vanilla leave threshold arms a self-leave before
    -- the Leaving dialog gets around to actually removing her. Climbing back
    -- above the threshold disarms it, so a later manual dismissal does not
    -- inherit a stale "she wants out" mark.
    Ext.Osiris.RegisterListener("ApprovalRatingChanged", 3, "after", function(owner, rated, newApproval)
      local key = configuredKey(owner)
      local rating = tonumber(newApproval)
      if key == nil or rating == nil then
        return
      end
      local host = hostCharacter()
      if host ~= nil and tostring(rated or "") ~= "" and not sameCharacter(rated, host) then
        return
      end
      if rating <= lowApprovalThreshold() then
        if Departure.LowApproval[key] ~= true then
          log(key .. " approval " .. tostring(rating) .. " is at the self-leave threshold")
        end
        Departure.LowApproval[key] = true
      else
        Departure.LowApproval[key] = nil
      end
    end)
    local function onDialogStarted(dialog, instanceId)
      noteSelfLeaveDialog(dialog, instanceId)
    end
    Ext.Osiris.RegisterListener("DialogStarted", 2, "after", onDialogStarted)
    Ext.Osiris.RegisterListener("AutomatedDialogStarted", 2, "after", onDialogStarted)
    Ext.Osiris.RegisterListener("DialogActorJoined", 4, "after", function(dialog, instanceId, actor)
      local id = tostring(instanceId)
      if Departure.SelfLeaveDialogs[id] == nil and isSelfLeaveDialog(dialog) then
        Departure.SelfLeaveDialogs[id] = tostring(dialog or "")
      end
      if Departure.SelfLeaveDialogs[id] == nil then
        return
      end
      Departure.MarkVoluntary(actor, "dialog:" .. tostring(Departure.SelfLeaveDialogs[id]), voluntaryDialogMs(), id)
    end)
    Ext.Osiris.RegisterListener("DialogEnded", 2, "after", function(dialog, instanceId)
      finishSelfLeaveDialog(instanceId)
    end)
    Ext.Osiris.RegisterListener("FlagSet", 3, "after", function(flag, speaker)
      if configuredKey(speaker) == nil or not isSelfLeaveFlag(flag) then
        return
      end
      Departure.MarkVoluntary(speaker, "flag:" .. tostring(flag), voluntaryDialogMs())
    end)
  end)
  if not ok then
    log("failed to register party-departure listeners: " .. tostring(err))
  end
end

registerListener()

Ext.Events.SessionLoaded:Subscribe(function()
  local approvalOk, approvalErr = pcall(syncConfiguredLowApproval)
  if not approvalOk then
    log("low-approval scan after load failed: " .. tostring(approvalErr))
  end
end)
