BG3AI = BG3AI or {}
BG3AI.Actions = BG3AI.Actions or {}
PersistentVars = PersistentVars or {}

local Actions = BG3AI.Actions
local unpackResults = table.unpack or unpack

local function log(message)
  BG3AI.DebugLog("Actions", message)
end

local function nowText()
  return tostring(Ext.Timer.MonotonicTime())
end

local function safeCall(label, callback)
  local results = {pcall(callback)}
  local ok = table.remove(results, 1)
  if not ok then
    log(label .. " failed: " .. tostring(results[1]))
    return false, tostring(results[1])
  end
  return true, unpackResults(results)
end

local function nullGuid()
  return tostring((BG3AI.Config or {}).NullGuid or "NULL_00000000-0000-0000-0000-000000000000")
end

local function isGuid(value)
  local text = tostring(value or "")
  return text ~= "" and text ~= nullGuid()
end

-- An NPC who joined as a clone (NpcCloneService.lua) is two characters with
-- one name: commands naming either go to the one on stage.
local function visibleTwin(guid)
  if not isGuid(guid) or BG3AI.Clones == nil or BG3AI.Clones.Visible == nil then
    return guid
  end
  local ok, visible = pcall(BG3AI.Clones.Visible, tostring(guid))
  if ok and isGuid(visible) then
    return tostring(visible)
  end
  return guid
end

-- One key per character, whatever form the GUID came in: Osiris events give
-- "Name_<uuid>", the Roleplay Director passes a bare "<uuid>". Pending
-- actions and the leave-combat re-add guard are keyed by this, so an event
-- about a character finds the action that character was given.
local function actorKey(value)
  local text = tostring(value or "")
  local id = text:match("(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$")
  return string.lower(id or text)
end
Actions.ActorKey = actorKey

local function getPayload(message)
  if type(message) == "table" and type(message.payload) == "table" then
    return message.payload
  end
  return message
end

local function getArguments(message)
  local payload = getPayload(message)
  if type(payload.arguments) == "table" then
    return payload.arguments
  end
  if type(message.arguments) == "table" then
    return message.arguments
  end
  return type(payload) == "table" and payload or {}
end

local function displayName(guid)
  if not isGuid(guid) then
    return ""
  end
  local ok, handle = safeCall("GetDisplayName " .. tostring(guid), function()
    return Osi.GetDisplayName(guid)
  end)
  if not ok or handle == nil or handle == "" then
    return ""
  end
  local translatedOk, translated = safeCall("ResolveTranslatedString " .. tostring(handle), function()
    return Osi.ResolveTranslatedString(handle)
  end)
  if translatedOk and translated ~= nil then
    return BG3AI.Names.Clean(translated)
  end
  return ""
end

local function resolveByDisplayName(name)
  name = tostring(name or "")
  if name == "" then
    return nil
  end
  if BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.ResolveGuidByDisplayName ~= nil then
    local resolved = BG3AI.NearbyCharacters.ResolveGuidByDisplayName(name)
    if isGuid(resolved) then
      return tostring(resolved)
    end
  end
  local wanted = string.lower(name)
  for _, authority in pairs(Actions.ApprovalAuthority or {}) do
    if type(authority) == "table" and isGuid(authority.rating_owner)
        and string.lower(displayName(authority.rating_owner)) == wanted then
      return tostring(authority.rating_owner)
    end
  end
  return nil
end

local function resolveActor(args)
  local direct = args.actor_guid or args.character_guid or args.caster_guid or args.speaker_guid
  if isGuid(direct) then
    local twin = visibleTwin(tostring(direct))
    return twin, twin == tostring(direct) and "guid" or "guid:clone_twin"
  end

  local mode = tostring(args.actor_mode or args.speaker_mode or args.mode or "")
  if mode ~= "" and BG3AI.Speech ~= nil and BG3AI.Speech.ResolveSpeaker ~= nil then
    local speaker, err, resolution = BG3AI.Speech.ResolveSpeaker(mode)
    if isGuid(speaker) then
      return tostring(speaker), "mode:" .. tostring((resolution or {}).method or mode)
    end
    return nil, err or "actor_mode_not_resolved"
  end

  local name = args.actor or args.character or args.caster or args.speaker or args.actor_display_name
  local resolved = resolveByDisplayName(name)
  if isGuid(resolved) then
    return visibleTwin(resolved), "display_name"
  end
  if tostring(name or "") ~= "" then
    return nil, "actor_display_name_not_resolved"
  end

  if BG3AI.Speech ~= nil and BG3AI.Speech.ResolveSpeaker ~= nil then
    local speaker, err, resolution = BG3AI.Speech.ResolveSpeaker("host")
    if isGuid(speaker) then
      return tostring(speaker), "fallback:" .. tostring((resolution or {}).method or "host")
    end
    return nil, err or "host_not_resolved"
  end

  return nil, "actor_not_resolved"
end

local function resolveCharacterTarget(args)
  local direct = args.target_guid or args.target_character_guid or args.victim_guid
  if isGuid(direct) then
    local twin = visibleTwin(tostring(direct))
    return twin, twin == tostring(direct) and "guid" or "guid:clone_twin"
  end
  local name = args.target or args.target_character or args.victim or args.target_display_name
  local resolved = resolveByDisplayName(name)
  if isGuid(resolved) then
    return visibleTwin(resolved), "display_name"
  end
  return nil, "target_character_not_resolved"
end

local function resolveObjectTarget(actor, args)
  local direct = args.object_guid or args.item_guid or args.target_guid
  if isGuid(direct) then
    return tostring(direct), "guid", BG3AI.CharacterState and BG3AI.CharacterState.DescribeObject and BG3AI.CharacterState.DescribeObject(direct, "direct_guid") or nil
  end
  if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.ResolveNearbyObject ~= nil then
    local guid, entry = BG3AI.CharacterState.ResolveNearbyObject(actor, args)
    if isGuid(guid) then
      return tostring(guid), "nearby_object", entry
    end
  end
  return nil, "object_not_resolved", nil
end

local function resolveInventoryItem(actor, args)
  if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.ResolveInventoryItem ~= nil then
    local guid, entry = BG3AI.CharacterState.ResolveInventoryItem(actor, args)
    if isGuid(guid) then
      local requested = tostring(args.item_guid or args.object_guid or args.target_guid or "")
      return tostring(guid), requested == tostring(guid) and "live_guid" or "live_inventory_match", entry
    end
  end
  return nil, "inventory_item_not_resolved", nil
end

local function resultBase(message, action, requestId)
  return {
    type = "action_result",
    request_id = requestId,
    action = action,
    timestamp = nowText()
  }
end

local function fail(message, action, requestId, errorText, extra)
  local result = resultBase(message, action, requestId)
  result.success = false
  result.error = tostring(errorText or "action_failed")
  if type(extra) == "table" then
    for key, value in pairs(extra) do
      result[key] = value
    end
  end
  return false, result
end

local function succeed(message, action, requestId, extra)
  local result = resultBase(message, action, requestId)
  result.success = true
  if type(extra) == "table" then
    for key, value in pairs(extra) do
      result[key] = value
    end
  end
  return true, result
end

local function proc(label, callback)
  local ok, value = safeCall(label, callback)
  if not ok then
    return false, value
  end
  return true, value
end

local function combatGuidFor(actor)
  if not isGuid(actor) then
    return ""
  end
  local ok, combatGuid = safeCall("CombatGetGuidFor action", function()
    return Osi.CombatGetGuidFor(actor)
  end)
  if ok and isGuid(combatGuid) then
    return tostring(combatGuid)
  end
  return ""
end

Actions.Pending = Actions.Pending or {}
Actions.PendingByActor = Actions.PendingByActor or {}
Actions.RecentItemUses = Actions.RecentItemUses or {}
Actions.ApprovalAuthority = Actions.ApprovalAuthority or {}
Actions.ApprovalWrites = Actions.ApprovalWrites or {}
Actions.ApprovalSettleUntil = Actions.ApprovalSettleUntil or {}
Actions.ApprovalWriteGeneration = Actions.ApprovalWriteGeneration or {}
-- actor_guid -> {combat_guid = "...", expires_at = monotonic-ms safety net}.
-- That actor just left combat via our end_combat/leave_combat action (or the
-- auto combat-withdrawal text detector, see CombatWithdrawalService.lua) and
-- should not be allowed to stay back in combat if the base game re-adds
-- them (typically because an allied/faction member they were fighting
-- alongside is still actively hostile nearby). This guard is meant to last
-- the rest of that fight, not a fixed few seconds: the primary way an entry
-- gets cleared is the CombatEnded(combat_guid) listener below, which fires
-- once that specific combat instance is actually over. expires_at is just a
-- safety-net ceiling in case CombatEnded is somehow never observed for that
-- guid (e.g. an edge case around combat merges). See the EnteredCombat and
-- CombatEnded listeners below.
Actions.RecentCombatLeavers = Actions.RecentCombatLeavers or {}

local APPROVAL_AUTHORITY_VERSION = 2
local APPROVAL_SETTLE_MS = 1500
local APPROVAL_OBSERVE_MS = 500

local function approvalKey(ratingOwner, ratedCharacter)
  return tostring(ratingOwner or "") .. "|" .. tostring(ratedCharacter or "")
end

local function persistApprovalAuthority()
  PersistentVars = PersistentVars or {}
  PersistentVars.BG3AIApprovalAuthorityV2 = Actions.ApprovalAuthority
end

local function approvalRating(ratingOwner, ratedCharacter)
  local ok, value = safeCall("GetApprovalRating", function()
    return Osi.GetApprovalRating(ratingOwner, ratedCharacter)
  end)
  if not ok or tonumber(value) == nil then
    return nil, tostring(value or "approval_rating_unavailable")
  end
  return math.floor(tonumber(value)), nil
end

local function approvalNow()
  return tonumber(Ext.Timer.MonotonicTime()) or 0
end

-- Safety-net ceiling only. The guard normally clears itself via CombatEnded
-- (see below) as soon as the specific fight the actor left is actually
-- over, however long that takes -- this is just a backstop in case that
-- event is somehow never observed for a given combat_guid, so a guard entry
-- can never leak forever.
local function leaveCombatReentryGuardMaxMs()
  local ms = tonumber((BG3AI.Config or {}).LeaveCombatReentryGuardMaxMs)
  if ms == nil or ms < 0 then
    return 900000 -- 15 minutes
  end
  return ms
end

local function pruneRecentCombatLeavers(now)
  for guid, guard in pairs(Actions.RecentCombatLeavers or {}) do
    local expiresAt = type(guard) == "table" and tonumber(guard.expires_at) or tonumber(guard)
    if now >= (expiresAt or 0) then
      Actions.RecentCombatLeavers[guid] = nil
    end
  end
end

-- Marks `actorGuid` as having just left `combatGuid` on purpose (via our own
-- end_combat/leave_combat action, or the auto combat-withdrawal detector),
-- so the EnteredCombat guard below knows to push back if the base game
-- immediately re-adds them, and the CombatEnded listener knows when it's
-- safe to lift the guard for good.
local function markRecentCombatLeaver(actorGuid, combatGuid)
  if not isGuid(actorGuid) then
    return
  end
  local now = approvalNow()
  pruneRecentCombatLeavers(now)
  -- Keyed by actorKey: EnteredCombat names the character "Name_<uuid>"
  -- while a Roleplay Director action carries the bare uuid, so a raw-string
  -- key never matched and the guard never fired for Director leaves.
  Actions.RecentCombatLeavers[actorKey(actorGuid)] = {
    combat_guid = tostring(combatGuid or ""),
    expires_at = now + leaveCombatReentryGuardMaxMs()
  }
end
-- StandDownService re-arms the guard after a load (it is not saved).
Actions.MarkRecentCombatLeaver = markRecentCombatLeaver

-- Makes an enemy who just left a fight neutral (Server/StandDownService.lua).
-- Returns StandDown.Apply's info table, or nil if nothing was changed.
local function standDown(actor, combatGuid, source, options)
  if BG3AI.StandDown == nil or BG3AI.StandDown.Apply == nil then
    return nil
  end
  local ok, applied, info = pcall(BG3AI.StandDown.Apply, actor, combatGuid, source, options)
  if not ok then
    log("StandDown.Apply failed for " .. tostring(actor) .. ": " .. tostring(applied))
    return nil
  end
  if applied ~= true then
    return nil
  end
  return type(info) == "table" and info or {}
end

-- Someone is out of a fight through BG3AI: once nobody is left to fight,
-- CombatTalkService takes the enemies who are down out of it too, and
-- StabiliseService keeps this one from dying if they are down. ran: they
-- fled, and LeaveAreaService lets them run out of the area.
local function noteLeftFight(actor, combatGuid, ran)
  if BG3AI.CombatTalk ~= nil and BG3AI.CombatTalk.OnLeftFight ~= nil then
    pcall(BG3AI.CombatTalk.OnLeftFight, actor, combatGuid, ran)
  end
  if BG3AI.Stabilise ~= nil and BG3AI.Stabilise.Request ~= nil then
    pcall(BG3AI.Stabilise.Request, actor, combatGuid)
  end
  if ran == true and BG3AI.LeaveArea ~= nil and BG3AI.LeaveArea.OnRan ~= nil then
    pcall(BG3AI.LeaveArea.OnRan, actor)
  end
end

-- A stood-down character fights again (they attack, are attacked through
-- BG3AI, or join a side): let them back into combat.
local function endStandDown(character, why)
  if not isGuid(character) then
    return
  end
  Actions.RecentCombatLeavers[actorKey(character)] = nil
  if BG3AI.StandDown ~= nil and BG3AI.StandDown.LiftRejoinBlock ~= nil then
    pcall(BG3AI.StandDown.LiftRejoinBlock, character, why)
  end
end

local function approvalIsSettling(key)
  return Actions.ApprovalWrites[key] == true
    or approvalNow() < (tonumber(Actions.ApprovalSettleUntil[key]) or 0)
end

local function beginApprovalWrite(key)
  local generation = (tonumber(Actions.ApprovalWriteGeneration[key]) or 0) + 1
  Actions.ApprovalWriteGeneration[key] = generation
  Actions.ApprovalWrites[key] = true
  Actions.ApprovalSettleUntil[key] = approvalNow() + APPROVAL_SETTLE_MS
  return generation
end

local function observeApprovalWrite(key, ratingOwner, ratedCharacter, generation)
  Ext.Timer.WaitForRealtime(APPROVAL_OBSERVE_MS, function()
    if tonumber(Actions.ApprovalWriteGeneration[key]) ~= generation then
      return
    end
    local authority = Actions.ApprovalAuthority[key]
    if type(authority) == "table" then
      local applied = approvalRating(ratingOwner, ratedCharacter)
      if applied ~= nil then
        authority.native = applied
        authority.clamped = applied ~= tonumber(authority.desired)
        authority.updated_at = nowText()
        persistApprovalAuthority()
      end
    end
    Actions.ApprovalWrites[key] = nil
  end)
end

local function applyApprovalTarget(ratingOwner, ratedCharacter, desiredApproval, source)
  local desired = math.max(-100, math.min(100, math.floor(tonumber(desiredApproval) or 0)))
  local key = approvalKey(ratingOwner, ratedCharacter)
  local current, currentError = approvalRating(ratingOwner, ratedCharacter)
  if current == nil then
    return false, currentError
  end
  Actions.ApprovalAuthority[key] = {
    version = APPROVAL_AUTHORITY_VERSION,
    rating_owner = ratingOwner,
    rated_character = ratedCharacter,
    desired = desired,
    native = desired,
    source = tostring(source or "app"),
    updated_at = nowText()
  }
  persistApprovalAuthority()
  if current ~= desired then
    local generation = beginApprovalWrite(key)
    local changed, changeResult = safeCall("ChangeApprovalRating app authority", function()
      return Osi.ChangeApprovalRating(ratingOwner, ratedCharacter, 0, desired - current)
    end)
    if not changed then
      Actions.ApprovalWrites[key] = nil
      Actions.ApprovalAuthority[key] = nil
      persistApprovalAuthority()
      return false, changeResult
    end
    observeApprovalWrite(key, ratingOwner, ratedCharacter, generation)
  end
  return true, {
    previous_approval = current,
    desired_approval = desired,
    approval = desired,
    correction = desired - current,
    settling = current ~= desired
  }
end

local function resolveApprovalTarget(args)
  local target, resolution = resolveCharacterTarget(args)
  if isGuid(target) then
    return target, resolution
  end
  if tostring(args.target_mode or "") == "host" and BG3AI.Speech ~= nil and BG3AI.Speech.ResolveSpeaker ~= nil then
    local host, err, hostResolution = BG3AI.Speech.ResolveSpeaker("host")
    if isGuid(host) then
      return tostring(host), "mode:" .. tostring((hostResolution or {}).method or "host")
    end
    return nil, err or "approval_target_host_not_resolved"
  end
  return nil, resolution or "approval_target_not_resolved"
end

local function writeTerminal(pending, success, errorText, extra)
  if type(pending) ~= "table" or pending.completed == true then
    return
  end
  pending.completed = true
  Actions.Pending[pending.request_id] = nil
  if Actions.PendingByActor[actorKey(pending.actor)] == pending.request_id then
    Actions.PendingByActor[actorKey(pending.actor)] = nil
  end
  local result = resultBase({}, pending.action, pending.request_id)
  result.success = success == true
  result.pending = false
  result.actor_guid = pending.actor
  result.actor_name = displayName(pending.actor)
  result.forced_flush = pending.forced_flush == true
  if not result.success then
    result.error = tostring(errorText or "action_failed")
  end
  if type(extra) == "table" then
    for key, value in pairs(extra) do
      result[key] = value
    end
  end
  if BG3AI.Bridge ~= nil and BG3AI.Bridge.WriteActionResult ~= nil then
    BG3AI.Bridge.WriteActionResult(result)
  end
end

local function completePendingLater(pending, success, errorText, extra)
  Ext.Timer.WaitForRealtime(1, function()
    writeTerminal(pending, success, errorText, extra)
  end)
end

local function beginPending(action, requestId, actor, expected)
  if requestId == "" then
    return nil
  end
  local existingId = Actions.PendingByActor[actorKey(actor)]
  local existing = existingId ~= nil and Actions.Pending[existingId] or nil
  if existing ~= nil then
    writeTerminal(existing, false, "superseded_by_new_action")
  end
  local pending = {
    action = action,
    request_id = requestId,
    actor = actor,
    expected = expected or {},
    started = false,
    completed = false,
    forced_flush = false
  }
  Actions.Pending[requestId] = pending
  Actions.PendingByActor[actorKey(actor)] = requestId
  return pending
end

local function schedulePendingWatchdog(pending)
  if pending == nil then
    return
  end
  Ext.Timer.WaitForRealtime(250, function()
    if pending.completed == true or pending.started == true then
      return
    end
    pending.forced_flush = true
    local ok, err = proc("FlushOsirisQueue stalled action", function()
      return Osi.FlushOsirisQueue(pending.actor)
    end)
    if not ok then
      writeTerminal(pending, false, "stalled_action_flush_failed: " .. tostring(err))
      return
    end
    Ext.Timer.WaitForRealtime(750, function()
      if pending.completed == true then
        return
      end
      writeTerminal(pending, false, "action_not_observed_after_forced_flush")
    end)
  end)
end

-- Leaving a fight is not a character task, so the generic watchdog (wait for
-- the task to start, flush the queue, give up after a second) reported
-- leaves that had worked as failed: "action_not_observed_after_forced_flush".
-- In turn-based combat the game can also take a moment to let them go. So
-- check the result instead: out of combat within a few seconds is success.
-- For end_combat, the fight no longer running counts too.
local LEAVE_CHECKS_MS = {300, 1000, 2500, 5000}

local function scheduleLeaveVerification(pending, actor, combatGuid, action)
  if pending == nil then
    return
  end
  pending.started = true
  local function stillFighting()
    if action == "end_combat" and isGuid(combatGuid) then
      local ok, active = safeCall("CombatIsActive leave check", function()
        return Osi.CombatIsActive(combatGuid)
      end)
      if ok and tonumber(active) == 0 then
        return false
      end
    end
    local ok, value = safeCall("IsInCombat leave check", function()
      return Osi.IsInCombat(actor)
    end)
    if not ok then
      return true
    end
    return value == true or tonumber(value) == 1
  end
  local index = 1
  local function check()
    if pending.completed == true then
      return
    end
    if not stillFighting() then
      writeTerminal(pending, true, nil, {observed_event = "IsInCombat", combat_guid = combatGuid})
      return
    end
    index = index + 1
    if LEAVE_CHECKS_MS[index] == nil then
      writeTerminal(pending, false, "still_in_combat", {combat_guid = combatGuid})
      return
    end
    Ext.Timer.WaitForRealtime(LEAVE_CHECKS_MS[index] - LEAVE_CHECKS_MS[index - 1], check)
  end
  Ext.Timer.WaitForRealtime(LEAVE_CHECKS_MS[1], check)
end

local function pendingForActor(actor)
  local requestId = Actions.PendingByActor[actorKey(actor)]
  return requestId ~= nil and Actions.Pending[requestId] or nil
end

local function observePending(actor, success, errorText, extra)
  local pending = pendingForActor(actor)
  if pending == nil then
    return
  end
  pending.started = success == true
  completePendingLater(pending, success, errorText, extra)
end

local function markPendingStarted(actor, spell)
  local pending = pendingForActor(actor)
  if pending == nil then
    return
  end
  local expectedSpell = tostring((pending.expected or {}).spell or "")
  if expectedSpell ~= "" and tostring(spell or "") ~= expectedSpell then
    return
  end
  pending.started = true
  Ext.Timer.WaitForRealtime(10000, function()
    if pending.completed ~= true then
      writeTerminal(pending, false, "action_started_but_did_not_complete")
    end
  end)
end

local function queryBool(label, callback, fallback)
  local ok, value = safeCall(label, callback)
  if not ok then
    return fallback
  end
  return value == true or tonumber(value) == 1
end

local function schedulePartyVerification(pending, actor, shouldBeMember)
  if pending == nil then
    return
  end
  pending.started = true
  Ext.Timer.WaitForRealtime(500, function()
    if pending.completed == true then
      return
    end
    local isMember = queryBool("IsPartyMember party verification", function()
      return Osi.IsPartyMember(actor, 1)
    end, false)
    if isMember == shouldBeMember then
      writeTerminal(pending, true, nil, {observed_event = "IsPartyMember", is_party_member = isMember})
    else
      writeTerminal(pending, false, shouldBeMember and "character_did_not_join_party" or "character_did_not_leave_party", {
        observed_event = "IsPartyMember", is_party_member = isMember
      })
    end
  end)
end

local function joinParty(actor, leader)
  local procedureOk, procedureError = proc("PROC_GLO_PartyMembers_Add action", function()
    return Osi.PROC_GLO_PartyMembers_Add(actor, leader)
  end)
  if procedureOk then
    return true, "PROC_GLO_PartyMembers_Add"
  end
  log("party add procedure unavailable; using companion/player fallback: " .. tostring(procedureError))
  local registerOk, registerError = proc("RegisterAsCompanion action", function()
    return Osi.RegisterAsCompanion(actor, leader)
  end)
  if not registerOk then
    return false, registerError
  end
  local playerOk, playerError = proc("MakePlayer action", function()
    return Osi.MakePlayer(actor, leader, 1)
  end)
  if not playerOk then
    local followerOk, followerError = proc("AddPartyFollower action", function()
      return Osi.AddPartyFollower(actor, leader)
    end)
    if not followerOk then
      return false, tostring(playerError) .. "; " .. tostring(followerError)
    end
    return true, "RegisterAsCompanion+AddPartyFollower"
  end
  return true, "RegisterAsCompanion+MakePlayer"
end

local function hasCustomDepartureDestination(actor)
  local destinations = (BG3AI.Config or {}).PartyDepartureDestinations
  if type(destinations) ~= "table" then
    return false
  end
  return isGuid(destinations[tostring(actor)])
end

local function leaveParty(actor, leader)
  -- CharacterLeftParty also fires when the player dismisses her. Mark this
  -- one first, synchronously, so PartyDepartureService treats the events
  -- this call raises as her leaving rather than a manual removal.
  if BG3AI.PartyDeparture ~= nil and BG3AI.PartyDeparture.MarkVoluntary ~= nil then
    BG3AI.PartyDeparture.MarkVoluntary(actor, "leave_party")
  end
  local procedureOk, procedureError = proc("PROC_GLO_PartyMembers_Remove action", function()
    return Osi.PROC_GLO_PartyMembers_Remove(actor, 1)
  end)
  if procedureOk then
    return true, "PROC_GLO_PartyMembers_Remove"
  end
  log("party remove procedure unavailable; using NPC/follower fallback: " .. tostring(procedureError))
  pcall(function() Osi.RemovePartyFollower(actor, leader) end)
  local npcOk, npcError = proc("MakeNPC action", function()
    return Osi.MakeNPC(actor)
  end)
  if not npcOk then
    if BG3AI.PartyDeparture ~= nil and BG3AI.PartyDeparture.ClearVoluntary ~= nil then
      BG3AI.PartyDeparture.ClearVoluntary(actor)
    end
    return false, npcError
  end
  -- Don't send this actor walking off toward camp if PartyDepartureService
  -- is about to teleport them somewhere specific instead (e.g. Lae'zel to
  -- the Mountain Pass, see Config.lua's PartyDepartureDestinations) -- the
  -- two movement orders would otherwise race/fight each other. The actual
  -- relocation happens from the CharacterLeftParty listener in
  -- PartyDepartureService.lua, which MakeNPC (just above) triggers.
  if hasCustomDepartureDestination(actor) then
    return true, "RemovePartyFollower+MakeNPC"
  end
  pcall(function() Osi.RequestGatherAtCamp(actor) end)
  return true, "RemovePartyFollower+MakeNPC+RequestGatherAtCamp"
end

local function spellType(spellData)
  if type(spellData) ~= "table" then
    return ""
  end
  return string.lower(tostring(spellData.type or spellData.spell_type or ""))
end

local function shouldUseNoTargetSpellCall(spellData, args, target, actor)
  if tostring(args.target_mode or args.spell_target_mode or "") == "none" or args.no_target == true then
    return true
  end
  local typeText = spellType(spellData)
  if typeText == "shout" or typeText == "self" then
    return not isGuid(target) or tostring(target) == tostring(actor)
  end
  return false
end

local function useSpellOnTarget(actor, spell, target)
  -- Empty target slots can queue without ever starting (notably Shout_Dash).
  log("UseSpell caster=" .. tostring(actor) .. " spell=" .. tostring(spell) .. " target=" .. tostring(target))
  return Osi.UseSpell(actor, spell, target)
end

local function actorCanAct(actor)
  if queryBool("IsDead action preflight", function() return Osi.IsDead(actor) end, false) then
    return false, "actor_is_dead"
  end
  return true, nil
end

-- ---------------------------------------------------------------------------
-- Item ownership and hand-overs (drop_item, give_item*, transfer_item)
-- ---------------------------------------------------------------------------
--
-- Ownership: BG3 decides "stealing" from an item's owner. An item an NPC
-- drops keeps that NPC as its owner, so picking it up afterwards is a crime.
-- The base game's own scripts reassign ownership with exactly two engine
-- calls, ClearOwnership(item) followed by SetOwner(item, newOwner) -- see
-- Shared/Story/RawFiles/Goals/_CRIME_ItemOwnership.txt. That is what this
-- uses. (The previous version called Osi.SetOriginalOwner, which the base
-- game never uses, and only ran at all when the app passed a beneficiary --
-- which it never does for an AI/drive-roleplay drop -- so dropped items
-- always stayed owned.)
--
-- Completion: Drop and ToInventory are instant engine calls, not character
-- tasks, so there is no "started" signal for the old watchdog to see, and
-- DroppedBy does not reliably fire for a scripted drop. Every successful
-- drop/hand-over was therefore reported back to the app as failed
-- ("action_not_observed_after_forced_flush"). Both are now confirmed by
-- checking where the item actually ended up.

Actions.RecentAiDrops = Actions.RecentAiDrops or {}

local function looksLikeGuid(value)
  return string.find(tostring(value or ""), "%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x") ~= nil
end

local function itemIsHeldBy(item, holder)
  if not isGuid(item) or not isGuid(holder) then
    return false
  end
  if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.IsItemInInventoryOf ~= nil then
    local ok, held = pcall(BG3AI.CharacterState.IsItemInInventoryOf, item, holder)
    if ok and held == true then
      return true
    end
  end
  return queryBool("IsInInventoryOf " .. tostring(item), function()
    return Osi.IsInInventoryOf(item, holder)
  end, false)
end

local function inventoryOwnerOf(item)
  local ok, owner = safeCall("GetInventoryOwner " .. tostring(item), function()
    return Osi.GetInventoryOwner(item)
  end)
  if ok and isGuid(owner) then
    return tostring(owner)
  end
  return ""
end

local function itemOwnerOf(item)
  local ok, owner = safeCall("GetOwner " .. tostring(item), function()
    return Osi.GetOwner(item)
  end)
  if ok and isGuid(owner) then
    return tostring(owner)
  end
  return ""
end

-- ClearOwnership, then SetOwner when there is a new owner. Returns
-- cleared, ownerSet (ownerSet is nil when no new owner was asked for).
local function reassignItemOwnership(item, newOwner)
  local cleared = proc("ClearOwnership", function()
    return Osi.ClearOwnership(item)
  end)
  local ownerSet = nil
  if isGuid(newOwner) then
    ownerSet = proc("SetOwner", function()
      return Osi.SetOwner(item, newOwner)
    end)
  end
  return cleared == true, ownerSet
end

-- Calls check() every 250 ms until it returns true or timeoutMs passes,
-- then onDone(true/false). Runs even when there is no pending request, so
-- the ownership follow-up always happens.
local function pollUntil(check, timeoutMs, onDone)
  local deadline = (tonumber(Ext.Timer.MonotonicTime()) or 0) + (tonumber(timeoutMs) or 4000)
  local function step()
    local ok, passed = pcall(check)
    if ok and passed == true then
      onDone(true)
      return
    end
    if (tonumber(Ext.Timer.MonotonicTime()) or 0) >= deadline then
      onDone(false)
      return
    end
    Ext.Timer.WaitForRealtime(250, step)
  end
  Ext.Timer.WaitForRealtime(100, step)
end

-- Keys and short values of what the app sent, for the console/result when
-- something can't be resolved (the app's tool arguments are not otherwise
-- visible from the game side).
local function describeArguments(args)
  local parts = {}
  for key, value in pairs(args or {}) do
    local valueType = type(value)
    if valueType == "string" or valueType == "number" or valueType == "boolean" then
      local text = tostring(value)
      if #text > 60 then
        text = string.sub(text, 1, 60) .. "..."
      end
      table.insert(parts, tostring(key) .. "=" .. text)
    else
      table.insert(parts, tostring(key) .. "=<" .. valueType .. ">")
    end
  end
  table.sort(parts)
  return table.concat(parts, ", ")
end

-- A character named by GUID, by display name, by a {guid=..., name=...}
-- table, or as "player"/"host"/"tav". Returns guid, resolution.
local function resolveNamedCharacter(value)
  if value == nil then
    return nil, nil
  end
  if type(value) == "table" then
    local guid = value.guid or value.id or value.character_guid or value.uuid
    if isGuid(guid) and looksLikeGuid(guid) then
      return tostring(guid), "table_guid"
    end
    local name = value.name or value.display_name or value.character
    if name ~= nil and tostring(name) ~= "" then
      return resolveNamedCharacter(tostring(name))
    end
    return nil, nil
  end
  local text = tostring(value):gsub("^%s+", ""):gsub("%s+$", "")
  if text == "" or text == nullGuid() then
    return nil, nil
  end
  if looksLikeGuid(text) then
    return text, "guid"
  end
  local lowered = string.lower(text)
  if lowered == "player" or lowered == "host" or lowered == "tav" or lowered == "me" or lowered == "you" then
    if BG3AI.Speech ~= nil and BG3AI.Speech.ResolveSpeaker ~= nil then
      local host = BG3AI.Speech.ResolveSpeaker("host")
      if isGuid(host) then
        return tostring(host), "host_keyword"
      end
    end
    return nil, "host_not_resolved"
  end
  local resolved = resolveByDisplayName(text)
  if isGuid(resolved) then
    return resolved, "display_name"
  end
  return nil, "character_name_not_resolved:" .. text
end

-- First of `keys` in args that resolves to a character. `skip` is a GUID
-- that must not be returned (the item itself, when a tool reuses
-- target_guid for it). Returns guid, resolution, anyNamed.
local function resolveCharacterFromKeys(args, keys, skip)
  local anyNamed = false
  local lastResolution = nil
  for _, key in ipairs(keys) do
    local value = args[key]
    local isNoneTarget = type(value) == "table" and tostring(value.kind or "") == "none"
    if value ~= nil and value ~= "" and not isNoneTarget then
      anyNamed = true
      local guid, resolution = resolveNamedCharacter(value)
      if isGuid(guid) and tostring(guid) ~= tostring(skip or "") then
        return guid, key .. ":" .. tostring(resolution), true
      end
      lastResolution = key .. ":" .. tostring(resolution or "unresolved")
    end
  end
  return nil, lastResolution, anyNamed
end

local RECIPIENT_KEYS = {
  "recipient_guid", "receiver_guid", "to_guid", "give_to_guid", "target_character_guid", "target_guid",
  "recipient", "recipient_name", "receiver", "receiver_name", "to", "to_character", "give_to",
  "target_character", "target_display_name", "target_name", "target"
}

local GIVER_KEYS = {
  "from_guid", "giver_guid", "source_character_guid", "holder_guid",
  "from", "giver", "from_character", "source_character", "holder"
}

-- Builds an item query from whatever naming the app used. Deliberately does
-- not pass the raw args through: ResolveInventoryItem also reads target_name
-- and target_guid as item fields, which for a hand-over name the recipient.
local function itemQueryFromArgs(args, action)
  local query = {}
  local item = args.item or args.item_ref or args.object
  if type(item) == "table" then
    query.item_guid = item.guid or item.item_guid or item.id
    query.item_name = item.name or item.display_name or item.item_name
    query.template = item.template
    query.stat = item.stat
  elseif item ~= nil and tostring(item) ~= "" then
    if looksLikeGuid(item) then
      query.item_guid = tostring(item)
    else
      query.item_name = tostring(item)
    end
  end
  query.item_guid = query.item_guid or args.item_guid or args.object_guid
  query.item_name = query.item_name or args.item_name or args.item_display_name or args.object_name
  query.template = query.template or args.item_template or args.template
  query.stat = query.stat or args.item_stat or args.stat
  local name = args.name
  if query.item_name == nil and name ~= nil and tostring(name) ~= "" and tostring(name) ~= tostring(action) then
    query.item_name = tostring(name)
  end
  return query
end

local function itemQueryIsEmpty(query)
  return not isGuid(query.item_guid) and tostring(query.item_name or "") == ""
    and tostring(query.template or "") == "" and tostring(query.stat or "") == ""
end

local function logItemAction(text)
  _P("[BG3AI][ItemTransfer] " .. text)
end

---------------------------------------------------------------------------
-- Extra actions: following, attached followers, combat sides, fleeing, gold,
-- selling, buying, searching and inspecting. The BG3 AI App lists these in
-- its action dropdown and the in-game Roleplay Director uses them too.
---------------------------------------------------------------------------

local GOLD_TEMPLATE = "1c3c9c74-34a1-4685-989e-410dc080be6f"

Actions.PendingOffers = Actions.PendingOffers or {}

local function uuidPart(value)
  local text = tostring(value or "")
  return string.lower(text:match("(%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x)$") or text)
end

local function sameCharacter(left, right)
  return uuidPart(left) ~= "" and uuidPart(left) == uuidPart(right)
end

local function goldOf(holder)
  local ok, value = safeCall("GetGold " .. tostring(holder), function()
    return Osi.GetGold(holder)
  end)
  return ok and (tonumber(value) or 0) or 0
end

local function isPlayerCharacter(character)
  return queryBool("IsPlayer " .. tostring(character), function()
    return Osi.IsPlayer(character)
  end, false)
end

-- Take gold from a purse. AddGold with a negative amount normally does it;
-- if the game ignores that, the gold item is removed from the inventory.
local function takeGold(holder, amount)
  amount = math.floor(tonumber(amount) or 0)
  if amount <= 0 then
    return true
  end
  local before = goldOf(holder)
  if before < amount then
    return false, "not_enough_gold"
  end
  proc("AddGold take", function()
    return Osi.AddGold(holder, -amount)
  end)
  if goldOf(holder) > before - amount then
    proc("TemplateRemoveFrom gold", function()
      return Osi.TemplateRemoveFrom(GOLD_TEMPLATE, holder, amount)
    end)
  end
  if goldOf(holder) > before - amount then
    return false, "could_not_take_gold"
  end
  return true
end

local function addGold(holder, amount)
  amount = math.floor(tonumber(amount) or 0)
  if amount <= 0 then
    return true
  end
  return proc("AddGold give", function()
    return Osi.AddGold(holder, amount)
  end)
end

local function moveGold(from, to, amount)
  local taken, why = takeGold(from, amount)
  if not taken then
    return false, why
  end
  local given, err = addGold(to, amount)
  if not given then
    addGold(from, amount)
    return false, err or "could_not_give_gold"
  end
  return true
end

local function stackTotal(item)
  local ok, exact, total = safeCall("GetStackAmount " .. tostring(item), function()
    return Osi.GetStackAmount(item)
  end)
  if not ok then
    return 1
  end
  return math.max(1, tonumber(total) or tonumber(exact) or 1)
end

local function goldValueOf(item)
  local ok, value = safeCall("ItemGetGoldValue " .. tostring(item), function()
    return Osi.ItemGetGoldValue(item)
  end)
  return ok and (tonumber(value) or 0) or 0
end

-- Characters the mod already knows are around, plus the party.
local function knownCharacters()
  local output, seen = {}, {}
  local function add(guid)
    local key = uuidPart(guid)
    if key ~= "" and not seen[key] and isGuid(guid) then
      seen[key] = true
      table.insert(output, tostring(guid))
    end
  end
  for _, entry in ipairs(((BG3AI.NearbyCharacters or {}).LastCharacters) or {}) do
    if type(entry) == "table" then
      add(entry.guid)
    end
  end
  for _, databaseName in ipairs({"DB_PartyMembers", "DB_Players"}) do
    pcall(function()
      for _, row in pairs(Osi[databaseName]:Get(nil) or {}) do
        add(row[1])
      end
    end)
  end
  return output
end

local function finishOffer(offer, accepted)
  local result = {
    type = "action_result",
    request_id = offer.request_id,
    action = offer.action,
    actor_guid = offer.actor,
    actor_name = displayName(offer.actor),
    offer_answered = true,
    accepted = accepted == true,
    timestamp = nowText()
  }
  if not accepted then
    result.success = false
    result.error = "offer_declined"
    result.summary = displayName(offer.player) .. " declined the offer."
  else
    local ok, err = offer.complete()
    result.success = ok == true
    if ok then
      result.summary = offer.summary
    else
      result.error = tostring(err or "offer_failed")
      result.summary = "The offer was accepted but could not be completed: " .. tostring(err or "unknown error"):gsub("_", " ")
    end
  end
  log(offer.action .. " offer answered accepted=" .. tostring(accepted == true) .. " success=" .. tostring(result.success))
  if BG3AI.Bridge ~= nil and BG3AI.Bridge.WriteActionResult ~= nil then
    pcall(BG3AI.Bridge.WriteActionResult, result)
  end
  pcall(function()
    Osi.ShowNotification(offer.player, result.summary)
  end)
end

-- Ask a player character Yes/No in the game; `complete` runs on Yes.
local function openOffer(player, text, offer)
  offer.player = player
  offer.text = text
  offer.created = Ext.Timer.MonotonicTime()
  Actions.PendingOffers[uuidPart(player) .. "|" .. text] = offer
  local ok, err = proc("OpenMessageBoxYesNo", function()
    return Osi.OpenMessageBoxYesNo(player, text)
  end)
  if not ok then
    Actions.PendingOffers[uuidPart(player) .. "|" .. text] = nil
  end
  return ok, err
end

pcall(function()
  Ext.Osiris.RegisterListener("MessageBoxYesNoClosed", 3, "after", function(character, text, answer)
    local key = uuidPart(character) .. "|" .. tostring(text)
    local offer = Actions.PendingOffers[key]
    if offer == nil then
      return
    end
    Actions.PendingOffers[key] = nil
    local ok, err = pcall(finishOffer, offer, tonumber(answer) == 1)
    if not ok then
      log("offer answer failed: " .. tostring(err))
    end
  end)
end)

local function itemLabel(item, amount)
  local name = displayName(item)
  if name == "" then
    name = "an item"
  end
  if (tonumber(amount) or 1) > 1 then
    return name .. " x" .. tostring(amount)
  end
  return name
end

-- Runs one of the extra actions. Returns nil when `action` is not one of them.
local function executeExtraAction(message, action, requestId, actor, args, inCombat)
  if action == "follow_character" then
    local leader, resolution = resolveCharacterTarget(args)
    if not isGuid(leader) then
      return fail(message, action, requestId, resolution or "leader_not_resolved", {actor_guid = actor})
    end
    if sameCharacter(leader, actor) then
      return fail(message, action, requestId, "cannot_follow_self", {actor_guid = actor})
    end
    local ok, err = proc("Follow action", function()
      return Osi.Follow(actor, leader)
    end)
    if not ok then
      return fail(message, action, requestId, err, {actor_guid = actor, target_guid = leader})
    end
    return succeed(message, action, requestId, {
      actor_guid = actor, actor_name = displayName(actor),
      target_guid = leader, target_name = displayName(leader),
      summary = displayName(actor) .. " is now following " .. displayName(leader) .. "."
    })
  end

  if action == "stop_following" then
    local ok, err = proc("StopFollow action", function()
      return Osi.StopFollow(actor)
    end)
    if not ok then
      return fail(message, action, requestId, err, {actor_guid = actor})
    end
    return succeed(message, action, requestId, {
      actor_guid = actor, actor_name = displayName(actor),
      summary = displayName(actor) .. " stopped following."
    })
  end

  if action == "join_as_attached_follower" then
    local leader, resolution = resolveCharacterTarget(args)
    if not isGuid(leader) then
      return fail(message, action, requestId, resolution or "leader_not_resolved", {actor_guid = actor})
    end
    if sameCharacter(leader, actor) then
      return fail(message, action, requestId, "cannot_follow_self", {actor_guid = actor})
    end
    local ok, err = proc("AddPartyFollower action", function()
      return Osi.AddPartyFollower(actor, leader)
    end)
    if not ok then
      return fail(message, action, requestId, err, {actor_guid = actor, target_guid = leader})
    end
    return succeed(message, action, requestId, {
      actor_guid = actor, actor_name = displayName(actor),
      target_guid = leader, target_name = displayName(leader),
      summary = displayName(actor) .. " is now a follower of " .. displayName(leader) .. "."
    })
  end

  if action == "leave_attached_follower" then
    local leader = resolveCharacterTarget(args)
    local leaders = {}
    if isGuid(leader) then
      table.insert(leaders, leader)
    else
      for _, guid in ipairs(knownCharacters()) do
        if queryBool("IsPartyMember follower owner", function() return Osi.IsPartyMember(guid, 1) end, false) then
          table.insert(leaders, guid)
        end
      end
    end
    if #leaders == 0 then
      return fail(message, action, requestId, "leader_not_resolved", {actor_guid = actor})
    end
    local removed = false
    for _, owner in ipairs(leaders) do
      local ok = proc("RemovePartyFollower action", function()
        return Osi.RemovePartyFollower(actor, owner)
      end)
      removed = removed or ok
    end
    if not removed then
      return fail(message, action, requestId, "remove_follower_failed", {actor_guid = actor})
    end
    return succeed(message, action, requestId, {
      actor_guid = actor, actor_name = displayName(actor),
      summary = displayName(actor) .. " is no longer a follower."
    })
  end

  if action == "flee_combat" then
    if not inCombat then
      return fail(message, action, requestId, "actor_not_in_combat", {actor_guid = actor})
    end
    local combatGuid = combatGuidFor(actor)
    local nearestEnemy, nearestDistance = nil, nil
    for _, other in ipairs(knownCharacters()) do
      if not sameCharacter(other, actor)
          and queryBool("IsEnemy flee", function() return Osi.IsEnemy(actor, other) end, false) then
        local okDistance, distance = safeCall("GetDistanceTo flee", function()
          return Osi.GetDistanceTo(actor, other)
        end)
        distance = okDistance and tonumber(distance) or nil
        if distance ~= nil and (nearestDistance == nil or distance < nearestDistance) then
          nearestEnemy, nearestDistance = other, distance
        end
      end
    end
    local left, err = proc("LeaveCombat flee", function()
      return Osi.LeaveCombat(actor)
    end)
    if not left then
      return fail(message, action, requestId, err, {actor_guid = actor, combat_guid = combatGuid})
    end
    markRecentCombatLeaver(actor, combatGuid)
    local ran = false
    if nearestEnemy ~= nil and Osi.FleeFromObject ~= nil then
      ran = proc("FleeFromObject", function()
        return Osi.FleeFromObject(actor, nearestEnemy, 20.0)
      end)
    end
    if not ran then
      ran = proc("FleeFrom", function()
        return Osi.FleeFrom(actor, "Enemy", 20.0)
      end)
    end
    -- After the flee orders: FleeFrom "Enemy" needs them to still have enemies.
    local stoodDown = standDown(actor, combatGuid, tostring(args.source or action))
    noteLeftFight(actor, combatGuid, true)
    return succeed(message, action, requestId, {
      actor_guid = actor, actor_name = displayName(actor),
      combat_guid = combatGuid, ran_away = ran == true,
      now_neutral = stoodDown ~= nil and stoodDown.now_neutral == true or nil,
      summary = displayName(actor) .. " fled from the fight."
        .. ((stoodDown ~= nil and stoodDown.now_neutral == true) and " They are no longer hostile." or "")
    })
  end

  if action == "join_combat_side" or action == "switch_combat_side" then
    local side, resolution = resolveCharacterTarget(args)
    if not isGuid(side) then
      return fail(message, action, requestId, resolution or "side_not_resolved", {actor_guid = actor})
    end
    if sameCharacter(side, actor) then
      return fail(message, action, requestId, "cannot_join_own_side", {actor_guid = actor})
    end
    local okFaction, faction = safeCall("GetFaction side", function()
      return Osi.GetFaction(side)
    end)
    if not okFaction or faction == nil or tostring(faction) == "" then
      return fail(message, action, requestId, "side_faction_not_found", {actor_guid = actor, target_guid = side})
    end
    local _, previous = safeCall("GetFaction actor", function()
      return Osi.GetFaction(actor)
    end)
    local set, err = proc("SetFaction join side", function()
      return Osi.SetFaction(actor, faction)
    end)
    if not set then
      return fail(message, action, requestId, err, {actor_guid = actor, target_guid = side})
    end
    -- An earlier "leave combat" guard (or a stand-down's "can't join combat")
    -- would pull them straight back out.
    endStandDown(actor, "joined_side")
    local foughtAgainst = nil
    if queryBool("IsInCombat side", function() return Osi.IsInCombat(side) end, false) then
      for _, other in ipairs(knownCharacters()) do
        if not sameCharacter(other, actor) and not sameCharacter(other, side)
            and queryBool("IsInCombat other", function() return Osi.IsInCombat(other) end, false)
            and queryBool("IsEnemy side other", function() return Osi.IsEnemy(side, other) end, false) then
          if proc("EnterCombat join side", function() return Osi.EnterCombat(actor, other) end) then
            foughtAgainst = other
            break
          end
        end
      end
    end
    return succeed(message, action, requestId, {
      actor_guid = actor, actor_name = displayName(actor),
      target_guid = side, target_name = displayName(side),
      faction = tostring(faction), previous_faction = tostring(previous or ""),
      entered_combat_against = foughtAgainst,
      summary = displayName(actor) .. " is now on " .. displayName(side) .. "'s side."
    })
  end

  if action == "give_gold" then
    local recipient, resolution = resolveCharacterTarget(args)
    if not isGuid(recipient) then
      return fail(message, action, requestId, resolution or "recipient_not_resolved", {actor_guid = actor})
    end
    if sameCharacter(recipient, actor) then
      return fail(message, action, requestId, "recipient_is_giver", {actor_guid = actor})
    end
    local amount = math.floor(tonumber(args.amount_gold or args.amount) or 0)
    if amount <= 0 then
      return fail(message, action, requestId, "missing_gold_amount", {actor_guid = actor})
    end
    if goldOf(actor) < amount then
      return fail(message, action, requestId, "not_enough_gold", {actor_guid = actor, gold = goldOf(actor)})
    end
    local summary = displayName(actor) .. " gave " .. tostring(amount) .. " gold to " .. displayName(recipient) .. "."
    local function complete()
      return moveGold(actor, recipient, amount)
    end
    if isPlayerCharacter(recipient) and not isPlayerCharacter(actor) then
      local text = displayName(actor) .. " offers you " .. tostring(amount) .. " gold. Accept?"
      local opened, err = openOffer(recipient, text, {
        action = action, request_id = requestId, actor = actor, complete = complete, summary = summary
      })
      if not opened then
        return fail(message, action, requestId, err or "could_not_ask_player", {actor_guid = actor})
      end
      return succeed(message, action, requestId, {
        actor_guid = actor, target_guid = recipient, amount_gold = amount,
        awaiting_player_answer = true,
        summary = "Waiting for " .. displayName(recipient) .. " to accept " .. tostring(amount) .. " gold."
      })
    end
    local ok, err = complete()
    if not ok then
      return fail(message, action, requestId, err, {actor_guid = actor, target_guid = recipient})
    end
    return succeed(message, action, requestId, {
      actor_guid = actor, target_guid = recipient, amount_gold = amount, summary = summary
    })
  end

  if action == "trade_item" or action == "buy_item" then
    local other, resolution = resolveCharacterTarget(args)
    if not isGuid(other) then
      return fail(message, action, requestId, resolution or "trade_partner_not_resolved", {actor_guid = actor})
    end
    if sameCharacter(other, actor) then
      return fail(message, action, requestId, "cannot_trade_with_self", {actor_guid = actor})
    end
    local seller = action == "trade_item" and actor or other
    local buyer = action == "trade_item" and other or actor
    local query = itemQueryFromArgs(args, action)
    if itemQueryIsEmpty(query) then
      return fail(message, action, requestId, "missing_item", {actor_guid = actor})
    end
    local item = nil
    if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.ResolveInventoryItem ~= nil then
      item = BG3AI.CharacterState.ResolveInventoryItem(seller, query)
    end
    if not isGuid(item) then
      return fail(message, action, requestId, "item_not_in_seller_inventory", {
        actor_guid = actor, seller_guid = seller, requested_item_name = query.item_name
      })
    end
    local amount = math.max(1, math.floor(tonumber(args.amount or args.quantity) or 1))
    amount = math.min(amount, stackTotal(item))
    local price = math.max(0, math.floor(tonumber(args.price_gold or args.price) or 0))
    if goldOf(buyer) < price then
      return fail(message, action, requestId, "buyer_cannot_afford", {
        actor_guid = actor, buyer_guid = buyer, buyer_gold = goldOf(buyer), price_gold = price
      })
    end
    local label = itemLabel(item, amount)
    local summary = displayName(seller) .. " sold " .. label .. " to " .. displayName(buyer) .. " for " .. tostring(price) .. " gold."
    local function complete()
      if not isGuid(item) or not (BG3AI.CharacterState ~= nil and BG3AI.CharacterState.IsItemInInventoryOf ~= nil
          and BG3AI.CharacterState.IsItemInInventoryOf(item, seller)) then
        return false, "item_no_longer_with_seller"
      end
      if price > 0 then
        local paid, why = moveGold(buyer, seller, price)
        if not paid then
          return false, why
        end
      end
      local moved, err = proc("ToInventory trade", function()
        return Osi.ToInventory(item, buyer, amount, 1, 1)
      end)
      if not moved then
        if price > 0 then
          moveGold(seller, buyer, price)
        end
        return false, err
      end
      return true
    end
    -- The player on the other side of the deal answers in game first.
    local asked = action == "trade_item" and buyer or seller
    if isPlayerCharacter(asked) and not isPlayerCharacter(actor) then
      local text
      if action == "trade_item" then
        text = displayName(actor) .. " offers to sell you " .. label .. " for " .. tostring(price) .. " gold. Accept?"
      else
        text = displayName(actor) .. " offers to buy your " .. label .. " for " .. tostring(price) .. " gold. Accept?"
      end
      local opened, err = openOffer(asked, text, {
        action = action, request_id = requestId, actor = actor, complete = complete, summary = summary
      })
      if not opened then
        return fail(message, action, requestId, err or "could_not_ask_player", {actor_guid = actor})
      end
      return succeed(message, action, requestId, {
        actor_guid = actor, target_guid = other, item_guid = item, amount = amount, price_gold = price,
        awaiting_player_answer = true,
        summary = "Waiting for " .. displayName(asked) .. " to answer the offer."
      })
    end
    local ok, err = complete()
    if not ok then
      return fail(message, action, requestId, err, {actor_guid = actor, target_guid = other, item_guid = item})
    end
    return succeed(message, action, requestId, {
      actor_guid = actor, target_guid = other, item_guid = item, amount = amount, price_gold = price, summary = summary
    })
  end

  if action == "search_inventory" then
    local holder, resolution = resolveCharacterTarget(args)
    if not isGuid(holder) then
      return fail(message, action, requestId, resolution or "target_character_not_resolved", {actor_guid = actor})
    end
    local words = {}
    for word in string.lower(tostring(args.query or args.search or args.item_name or "")):gmatch("%S+") do
      table.insert(words, word)
    end
    local inventory = nil
    if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.RefreshInventory ~= nil then
      inventory = BG3AI.CharacterState.RefreshInventory(holder)
    end
    local function matches(name, needAll)
      if #words == 0 then
        return true
      end
      local lowered = string.lower(name)
      local found = 0
      for _, word in ipairs(words) do
        if lowered:find(word, 1, true) then
          found = found + 1
        end
      end
      return needAll and found == #words or (not needAll and found > 0)
    end
    local results = {}
    for _, needAll in ipairs({true, false}) do
      for _, entry in ipairs((type(inventory) == "table" and inventory.items) or {}) do
        local name = tostring(entry.name or "")
        if name ~= "" and #results < 20 and matches(name, needAll) then
          local amount = stackTotal(entry.guid)
          local unit = goldValueOf(entry.guid)
          table.insert(results, {
            name = name, item_guid = tostring(entry.guid), amount = amount,
            unit_value = unit, gold_value = unit * amount, equipped = entry.is_equipped == true
          })
        end
      end
      if #results > 0 then
        break
      end
    end
    local names = {}
    for index, entry in ipairs(results) do
      if index <= 6 then
        table.insert(names, entry.name .. (entry.amount > 1 and (" x" .. tostring(entry.amount)) or ""))
      end
    end
    return succeed(message, action, requestId, {
      actor_guid = actor, target_guid = holder, target_name = displayName(holder),
      query = tostring(args.query or ""), matches = results, match_count = #results,
      summary = #results == 0 and (displayName(holder) .. " carries nothing like that.")
        or ("Found on " .. displayName(holder) .. ": " .. table.concat(names, ", ") .. (#results > 6 and ", ..." or "") .. ".")
    })
  end

  if action == "inspect_inventory_item" then
    local query = itemQueryFromArgs(args, action)
    if itemQueryIsEmpty(query) then
      return fail(message, action, requestId, "missing_item", {actor_guid = actor})
    end
    local item = nil
    if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.ResolveInventoryItem ~= nil then
      item = BG3AI.CharacterState.ResolveInventoryItem(actor, query)
    end
    if not isGuid(item) then
      return fail(message, action, requestId, "item_not_in_inventory", {actor_guid = actor})
    end
    local details = {}
    if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.DescribeObject ~= nil then
      details = BG3AI.CharacterState.DescribeObject(item, "inventory") or {}
    end
    details.amount = stackTotal(item)
    details.unit_value = goldValueOf(item)
    details.gold_value = details.unit_value * details.amount
    local okStats, statsEntry = pcall(function()
      return Ext.Stats.Get(tostring(details.stat or ""), nil, false)
    end)
    if okStats and statsEntry ~= nil then
      pcall(function() details.rarity = tostring(statsEntry.Rarity or "") end)
      pcall(function() details.weight = tonumber(statsEntry.Weight) end)
    end
    local name = tostring(details.name or displayName(item))
    return succeed(message, action, requestId, {
      actor_guid = actor, item_guid = item, item = details,
      summary = name .. " (x" .. tostring(details.amount) .. ", worth " .. tostring(details.gold_value) .. " gold)."
    })
  end

  return nil
end

function Actions.Execute(message)
  message = type(message) == "table" and message or {}
  local payload = getPayload(message)
  local args = getArguments(message)
  local action = tostring(message.action or message.name or payload.action or payload.name or payload.tool or "")
  local requestId = tostring(message.request_id or payload.request_id or args.request_id or "")
  if action == "" then
    return fail(message, action, requestId, "missing_action")
  end

  local actor, actorResolution = resolveActor(args)
  if not isGuid(actor) then
    return fail(message, action, requestId, actorResolution or "actor_not_resolved")
  end

  if action == "sync_approval" then
    local target, targetResolution = resolveApprovalTarget(args)
    if not isGuid(target) then
      return fail(message, action, requestId, targetResolution or "approval_target_not_resolved", {actor_guid = actor})
    end
    local desired = tonumber(args.desired_approval or args.value)
    if desired == nil then
      return fail(message, action, requestId, "missing_desired_approval", {actor_guid = actor, target_guid = target})
    end
    local applied, result = applyApprovalTarget(actor, target, desired, args.source)
    if not applied then
      return fail(message, action, requestId, result or "approval_sync_failed", {actor_guid = actor, target_guid = target})
    end
    result.actor_guid = actor
    result.actor_name = displayName(actor)
    result.actor_resolution = actorResolution
    result.target_guid = target
    result.target_name = displayName(target)
    result.target_resolution = targetResolution
    return succeed(message, action, requestId, result)
  end

  local canAct, cannotActReason = actorCanAct(actor)
  if not canAct then
    return fail(message, action, requestId, cannotActReason, {actor_guid = actor})
  end

  local eventId = "BG3AI_Action_" .. tostring(requestId ~= "" and requestId or nowText())
  local inCombat = queryBool("IsInCombat action preflight", function() return Osi.IsInCombat(actor) end, false)

  if action == "join_party" or action == "leave_party" then
    local isMember = queryBool("IsPartyMember action preflight", function() return Osi.IsPartyMember(actor, 1) end, false)
    if action == "join_party" and isMember then
      return fail(message, action, requestId, "actor_already_in_party", {actor_guid = actor})
    end
    if action == "leave_party" and not isMember then
      return fail(message, action, requestId, "actor_not_in_party", {actor_guid = actor})
    end
    -- NPCs who aren't companions join as clones, and clones leave their own
    -- way (NpcCloneService.lua). nil: the clone way doesn't apply.
    if BG3AI.Clones ~= nil then
      local cloneHandler = action == "join_party" and BG3AI.Clones.Join or BG3AI.Clones.Leave
      local cloneCalled, cloneOk, cloneInfo = false, nil, nil
      if cloneHandler ~= nil then
        cloneCalled, cloneOk, cloneInfo = pcall(cloneHandler, actor, {reason = action, request_id = requestId})
        if not cloneCalled then
          log("clone " .. action .. " failed: " .. tostring(cloneOk))
          cloneOk = nil
        end
      end
      if cloneOk ~= nil then
        local extra = {actor_guid = actor, actor_name = displayName(actor), actor_resolution = actorResolution}
        for key, value in pairs(type(cloneInfo) == "table" and cloneInfo or {}) do
          extra[key] = value
        end
        if cloneOk then
          return succeed(message, action, requestId, extra)
        end
        return fail(message, action, requestId, extra.error or "clone_party_action_failed", extra)
      end
    end
    local leader, leaderResolution = resolveCharacterTarget(args)
    if not isGuid(leader) and BG3AI.Speech ~= nil and BG3AI.Speech.ResolveSpeaker ~= nil then
      leader, _, leaderResolution = BG3AI.Speech.ResolveSpeaker("host")
    end
    if not isGuid(leader) then
      return fail(message, action, requestId, "party_leader_not_resolved", {actor_guid = actor})
    end
    local pending = beginPending(action, requestId, actor, {kind = action, leader = leader})
    local ok, methodOrError
    if action == "join_party" then
      ok, methodOrError = joinParty(actor, leader)
    else
      ok, methodOrError = leaveParty(actor, leader)
    end
    if not ok then
      writeTerminal(pending, false, methodOrError)
      return fail(message, action, requestId, methodOrError, {actor_guid = actor, leader_guid = leader})
    end
    schedulePartyVerification(pending, actor, action == "join_party")
    return succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      actor_resolution = actorResolution,
      leader_guid = leader,
      leader_name = displayName(leader),
      leader_resolution = leaderResolution,
      method = methodOrError,
      pending = pending ~= nil
    })
  end

  if action == "start_combat" or action == "attack" then
    if action == "start_combat" and inCombat then
      return fail(message, action, requestId, "actor_already_in_combat", {actor_guid = actor})
    end
    local target, targetResolution = resolveCharacterTarget(args)
    if not isGuid(target) then
      return fail(message, action, requestId, targetResolution, {actor_guid = actor})
    end
    -- Someone who stood down earlier and now attacks (or is attacked through
    -- BG3AI) must be able to fight.
    endStandDown(actor, action)
    endStandDown(target, action)
    local pending = beginPending(action, requestId, actor, {kind = action, target = target})
    local ok, err
    if action == "attack" then
      ok, err = proc("Attack action", function()
        return Osi.Attack(actor, target, tonumber(args.always_hit) or 0)
      end)
    else
      ok, err = proc("EnterCombat action", function()
        return Osi.EnterCombat(actor, target)
      end)
    end
    if not ok then
      writeTerminal(pending, false, err)
      return fail(message, action, requestId, err, {actor_guid = actor, target_guid = target})
    end
    schedulePendingWatchdog(pending)
    local success, result = succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      actor_resolution = actorResolution,
      target_guid = target,
      target_name = displayName(target),
      target_resolution = targetResolution,
      pending = pending ~= nil
    })
    return success, result
  end

  if action == "end_combat" or action == "leave_combat" then
    if not inCombat then
      return fail(message, action, requestId, "actor_not_in_combat", {actor_guid = actor})
    end
    local combatGuid = tostring(args.combat_guid or "")
    if combatGuid == "" then
      combatGuid = combatGuidFor(actor)
    end
    -- Who is in the fight, read before EndCombat empties it.
    local combatants = nil
    if action == "end_combat" and combatGuid ~= "" and BG3AI.StandDown ~= nil
        and BG3AI.StandDown.Combatants ~= nil then
      local okCombatants, list = pcall(BG3AI.StandDown.Combatants, combatGuid)
      combatants = okCombatants and list or nil
    end
    local ok, err
    local pending = beginPending(action, requestId, actor, {kind = "leave_combat", combat_guid = combatGuid})
    if action == "end_combat" and combatGuid ~= "" then
      ok, err = proc("EndCombat action", function()
        return Osi.EndCombat(combatGuid)
      end)
    else
      ok, err = proc("LeaveCombat action", function()
        return Osi.LeaveCombat(actor)
      end)
    end
    if not ok then
      writeTerminal(pending, false, err)
      return fail(message, action, requestId, err, {actor_guid = actor, combat_guid = combatGuid})
    end

    -- Guard against the base game immediately pulling this actor back into
    -- combat: if they were only persuaded/ordered to stand down while an
    -- ally in the same encounter is still actively fighting, BG3 tends to
    -- re-add them the moment that ally perceives a hostile again. The
    -- EnteredCombat listener below re-issues LeaveCombat while this guard is
    -- active, and CombatEnded clears it once this specific fight is truly
    -- over, so "leaving combat" sticks for the rest of the encounter instead
    -- of being silently undone a round later.
    markRecentCombatLeaver(actor, combatGuid)

    -- Leaving combat alone leaves them hostile and in their combat group, so
    -- the game pulls them back in: make them neutral (StandDownService.lua).
    -- end_combat ends the whole fight, so everyone hostile in it stands down
    -- (bosses excepted), and nobody needs blocking from a fight that is over.
    local source = tostring(args.source or action)
    local stoodDown = standDown(actor, combatGuid, source, {
      block_rejoin = action ~= "end_combat", combatants = combatants
    })
    local othersStoodDown = 0
    if combatants ~= nil then
      for _, other in ipairs(combatants) do
        if not sameCharacter(other, actor)
            and standDown(other, combatGuid, source, {block_rejoin = false, combatants = combatants}) ~= nil then
          othersStoodDown = othersStoodDown + 1
        end
      end
    end

    for _, other in ipairs(combatants or {actor}) do
      noteLeftFight(other, combatGuid)
    end
    scheduleLeaveVerification(pending, actor, combatGuid, action)
    local nowNeutral = stoodDown ~= nil and stoodDown.now_neutral == true
    local success, result = succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      actor_resolution = actorResolution,
      combat_guid = combatGuid,
      pending = pending ~= nil,
      reentry_guarded_until_combat_ends = true,
      now_neutral = nowNeutral or nil,
      others_now_neutral = othersStoodDown > 0 and othersStoodDown or nil,
      summary = displayName(actor) .. (action == "end_combat" and " ended the fight." or " left the fight.")
        .. (nowNeutral and " They are no longer hostile." or "")
    })
    return success, result
  end

  if action == "pick_up_object" or action == "pickup_object" or action == "grab_object" then
    local object, objectResolution, objectData = resolveObjectTarget(actor, args)
    if not isGuid(object) then
      return fail(message, action, requestId, objectResolution, {actor_guid = actor})
    end
    local pending = beginPending(action, requestId, actor, {kind = "entity_event", event_id = eventId, object = object})
    local ok, err = proc("Pickup action", function()
      return Osi.Pickup(actor, object, eventId, tonumber(args.force_pickup_on_failure) or 1)
    end)
    if not ok then
      writeTerminal(pending, false, err)
      return fail(message, action, requestId, err, {actor_guid = actor, object_guid = object})
    end
    schedulePendingWatchdog(pending)
    local success, result = succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      object_guid = object,
      object = objectData,
      object_resolution = objectResolution,
      pending = pending ~= nil
    })
    return success, result
  end

  if action == "use_world_object" or action == "use_object" then
    local object, objectResolution, objectData = resolveObjectTarget(actor, args)
    if not isGuid(object) then
      return fail(message, action, requestId, objectResolution, {actor_guid = actor})
    end
    local pending = beginPending(action, requestId, actor, {kind = "entity_event", event_id = eventId, object = object})
    local ok, err = proc("Use object action", function()
      -- Environmental interactions (doors, buttons, consoles, Touch prompts)
      -- use the interaction path. Inventory-item semantics are opt-in.
      return Osi.Use(actor, object, tonumber(args.use_item) or 0, tonumber(args.is_interaction) or 1, eventId)
    end)
    if not ok then
      writeTerminal(pending, false, err)
      return fail(message, action, requestId, err, {actor_guid = actor, object_guid = object})
    end
    schedulePendingWatchdog(pending)
    local success, result = succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      object_guid = object,
      object = objectData,
      object_resolution = objectResolution,
      use_item = tonumber(args.use_item) or 0,
      is_interaction = tonumber(args.is_interaction) or 1,
      pending = pending ~= nil
    })
    return success, result
  end

  if action == "use_inventory_item" or action == "use_item" then
    local item, itemResolution, itemData = resolveInventoryItem(actor, args)
    if not isGuid(item) then
      return fail(message, action, requestId, itemResolution, {actor_guid = actor})
    end
    local owned = BG3AI.CharacterState ~= nil and BG3AI.CharacterState.IsItemInInventoryOf ~= nil
      and BG3AI.CharacterState.IsItemInInventoryOf(item, actor)
    if not owned then
      owned = queryBool("IsInInventoryOf item preflight", function()
        return Osi.IsInInventoryOf(item, actor)
      end, false)
    end
    if not owned then
      local ownerOk, owner = safeCall("GetInventoryOwner item diagnostics", function()
        return Osi.GetInventoryOwner(item)
      end)
      return fail(message, action, requestId, "item_not_in_actor_inventory", {
        actor_guid = actor, item_guid = item, reported_inventory_owner = ownerOk and tostring(owner or "") or "query_failed"
      })
    end
    if queryBool("GetDisableUse item preflight", function() return Osi.GetDisableUse(item) end, false) then
      return fail(message, action, requestId, "item_use_disabled", {actor_guid = actor, item_guid = item})
    end
    local itemUseKey = tostring(actor) .. "|" .. tostring(item)
    local now = tonumber(Ext.Timer.MonotonicTime()) or 0
    local lastUse = tonumber(Actions.RecentItemUses[itemUseKey]) or -10000
    if now - lastUse < 2000 then
      return fail(message, action, requestId, "duplicate_inventory_use_suppressed", {
        actor_guid = actor, item_guid = item, duplicate_window_ms = 2000
      })
    end
    Actions.RecentItemUses[itemUseKey] = now
    local pending = beginPending(action, requestId, actor, {kind = "use_inventory_item", event_id = eventId, item = item})
    local ok, err = proc("Use inventory item action", function()
      -- Use the documented short overload: its defaults are UseItem=1 and
      -- IsInteraction=0. This guarantees one item-use path instead of also
      -- requesting the optional interaction-animation path.
      return Osi.Use(actor, item, eventId)
    end)
    if not ok then
      writeTerminal(pending, false, err)
      return fail(message, action, requestId, err, {actor_guid = actor, item_guid = item})
    end
    schedulePendingWatchdog(pending)
    local success, result = succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      item_guid = item,
      item = itemData,
      item_resolution = itemResolution,
      use_item = 1,
      is_interaction = 0,
      pending = pending ~= nil
    })
    return success, result
  end

  if action == "drop_item" then
    local item, itemResolution, itemData = resolveInventoryItem(actor, args)
    if not isGuid(item) then
      return fail(message, action, requestId, itemResolution, {actor_guid = actor})
    end
    if not itemIsHeldBy(item, actor) then
      return fail(message, action, requestId, "item_not_in_actor_inventory", {
        actor_guid = actor, item_guid = item, reported_inventory_owner = inventoryOwnerOf(item)
      })
    end

    -- Who should own the item once it's on the ground. Nobody, by default:
    -- anyone can then pick it up without it counting as theft. When the
    -- actor is dropping it *for* someone (beneficiary_guid, a target, or
    -- clear_theft_flag = true for the host), that character becomes the
    -- owner. keep_owner = true leaves ownership untouched.
    local keepOwner = args.keep_owner == true or args.keep_owner == 1
    local beneficiary, beneficiaryResolution = nil, nil
    if isGuid(args.beneficiary_guid) then
      beneficiary, beneficiaryResolution = tostring(args.beneficiary_guid), "guid"
    else
      beneficiary, beneficiaryResolution = resolveCharacterFromKeys(args, {
        "beneficiary", "for_character", "recipient_guid", "recipient", "target_character_guid",
        "target_character", "target_display_name"
      }, item)
    end
    if not isGuid(beneficiary) and (args.clear_theft_flag == true or args.clear_theft_flag == 1)
        and BG3AI.Speech ~= nil and BG3AI.Speech.ResolveSpeaker ~= nil then
      beneficiary, _, beneficiaryResolution = BG3AI.Speech.ResolveSpeaker("host")
    end
    if not isGuid(beneficiary) then
      beneficiary = nil
    end

    local pending = beginPending(action, requestId, actor, {kind = "drop_item", item = item})
    local previousOwner = itemOwnerOf(item)
    local ok, err = proc("Drop item action", function()
      return Osi.Drop(item)
    end)
    if not ok then
      writeTerminal(pending, false, err)
      return fail(message, action, requestId, err, {actor_guid = actor, item_guid = item})
    end
    if pending ~= nil then
      pending.started = true
    end

    if not keepOwner then
      Actions.RecentAiDrops[tostring(item)] = {
        beneficiary = beneficiary,
        expires_at = (tonumber(Ext.Timer.MonotonicTime()) or 0) + 15000
      }
      -- Once now (the drop may already be done), and again once the item is
      -- confirmed out of the inventory, because leaving the inventory can
      -- re-stamp the dropper as owner.
      reassignItemOwnership(item, beneficiary)
    end

    pollUntil(function()
      return not itemIsHeldBy(item, actor)
    end, 4000, function(dropped)
      local cleared, ownerSet = false, nil
      if dropped and not keepOwner then
        cleared, ownerSet = reassignItemOwnership(item, beneficiary)
      end
      local ownerNow = itemOwnerOf(item)
      logItemAction("drop actor=" .. displayName(actor) .. " item=" .. tostring((itemData or {}).name or item)
        .. " dropped=" .. tostring(dropped) .. " owner_before=" .. tostring(previousOwner)
        .. " owner_after=" .. tostring(ownerNow) .. " ownership_cleared=" .. tostring(cleared))
      if dropped then
        writeTerminal(pending, true, nil, {
          item_guid = tostring(item),
          observed_event = "ItemLeftInventory",
          ownership_cleared = cleared,
          owner_set_to = ownerSet == true and beneficiary or nil,
          owner_after = ownerNow
        })
      else
        writeTerminal(pending, false, "item_still_in_inventory_after_drop", {item_guid = tostring(item)})
      end
    end)

    local success, result = succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      item_guid = item,
      item = itemData,
      item_resolution = itemResolution,
      pending = pending ~= nil,
      beneficiary_guid = beneficiary,
      beneficiary_name = beneficiary and displayName(beneficiary) or nil,
      beneficiary_resolution = beneficiaryResolution,
      ownership = keepOwner and "kept" or (beneficiary and "given_to_beneficiary" or "cleared")
    })
    return success, result
  end

  -- Hands an item straight from one character's inventory into another's,
  -- without it touching the ground. transfer_item is the name the app's
  -- drive-roleplay "Transfer Item" uses; give_item_to_player / give_item /
  -- gift_item are the older names (gift detection still uses them).
  --   giver:     from / giver / from_guid ...       (default: the actor)
  --   recipient: recipient / to / target / target_guid ... (default: the
  --              player, but only when no recipient was named at all)
  --   item:      item_guid / item_name / item / template / stat
  --   amount:    amount / quantity / count (default 1)
  if action == "transfer_item" or action == "give_item_to_player" or action == "give_item"
      or action == "gift_item" or action == "hand_item" then
    local query = itemQueryFromArgs(args, action)
    if itemQueryIsEmpty(query) then
      logItemAction(action .. " failed: no item given. args: " .. describeArguments(args))
      return fail(message, action, requestId, "missing_item", {
        actor_guid = actor, received_arguments = describeArguments(args)
      })
    end

    local giver, giverResolution, giverNamed = resolveCharacterFromKeys(args, GIVER_KEYS, query.item_guid)
    if not isGuid(giver) then
      if giverNamed then
        return fail(message, action, requestId, giverResolution or "giver_not_resolved", {
          actor_guid = actor, received_arguments = describeArguments(args)
        })
      end
      giver, giverResolution = actor, "actor"
    end

    local recipient, recipientResolution, recipientNamed = resolveCharacterFromKeys(args, RECIPIENT_KEYS, query.item_guid)
    if not isGuid(recipient) then
      if recipientNamed then
        logItemAction(action .. " failed: recipient not found (" .. tostring(recipientResolution)
          .. "). args: " .. describeArguments(args))
        return fail(message, action, requestId, "recipient_not_resolved", {
          actor_guid = actor, recipient_resolution = recipientResolution,
          received_arguments = describeArguments(args)
        })
      end
      if BG3AI.Speech ~= nil and BG3AI.Speech.ResolveSpeaker ~= nil then
        recipient, _, recipientResolution = BG3AI.Speech.ResolveSpeaker("host")
        recipientResolution = "default_host:" .. tostring((recipientResolution or {}).method or "host")
      end
    end
    if not isGuid(recipient) then
      return fail(message, action, requestId, "recipient_not_resolved", {actor_guid = actor})
    end
    if tostring(recipient) == tostring(giver) then
      return fail(message, action, requestId, "recipient_is_giver", {
        actor_guid = actor, giver_guid = giver, recipient_guid = recipient
      })
    end

    local item, itemData = nil, nil
    if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.ResolveInventoryItem ~= nil then
      item, itemData = BG3AI.CharacterState.ResolveInventoryItem(giver, query)
    end
    if not isGuid(item) then
      local where = isGuid(query.item_guid) and inventoryOwnerOf(query.item_guid) or ""
      logItemAction(action .. " failed: item not in " .. displayName(giver) .. "'s inventory"
        .. " (item_guid=" .. tostring(query.item_guid or "") .. " item_name=" .. tostring(query.item_name or "")
        .. " currently_in=" .. tostring(where) .. "). args: " .. describeArguments(args))
      return fail(message, action, requestId, "item_not_in_giver_inventory", {
        actor_guid = actor, giver_guid = giver, giver_name = displayName(giver),
        requested_item_guid = query.item_guid, requested_item_name = query.item_name,
        item_currently_in = where ~= "" and where or nil,
        received_arguments = describeArguments(args)
      })
    end

    local amount = tonumber(args.amount or args.quantity or args.count) or 1
    local pending = beginPending(action, requestId, actor, {kind = "transfer_item", item = item, target = recipient})
    local ok, err = proc("ToInventory transfer action", function()
      -- ToInventory(item, destination, amount, showNotification, clearOriginalOwner)
      -- -- same 5-argument form the base game uses for hand-overs.
      return Osi.ToInventory(item, recipient, amount,
        tonumber(args.show_notification) or 1, tonumber(args.clear_original_owner) or 1)
    end)
    if not ok then
      writeTerminal(pending, false, err)
      logItemAction(action .. " failed: ToInventory error " .. tostring(err))
      return fail(message, action, requestId, err, {actor_guid = actor, item_guid = item, recipient_guid = recipient})
    end
    if pending ~= nil then
      pending.started = true
    end

    pollUntil(function()
      return itemIsHeldBy(item, recipient)
    end, 4000, function(arrived)
      local cleared, ownerSet = false, nil
      if arrived then
        -- The new holder owns it, so it never reads as stolen.
        cleared, ownerSet = reassignItemOwnership(item, recipient)
      end
      logItemAction(action .. " " .. displayName(giver) .. " -> " .. displayName(recipient)
        .. " item=" .. tostring((itemData or {}).name or item) .. " amount=" .. tostring(amount)
        .. " arrived=" .. tostring(arrived) .. " owner_after=" .. tostring(itemOwnerOf(item)))
      if arrived then
        writeTerminal(pending, true, nil, {
          item_guid = tostring(item),
          observed_event = "ItemArrivedInInventory",
          recipient_guid = recipient,
          ownership_cleared = cleared,
          owner_set_to = ownerSet == true and recipient or nil
        })
      else
        writeTerminal(pending, false, "item_not_received", {
          item_guid = tostring(item), recipient_guid = recipient, item_currently_in = inventoryOwnerOf(item)
        })
      end
    end)

    local success, result = succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      giver_guid = giver,
      giver_name = displayName(giver),
      giver_resolution = giverResolution,
      item_guid = item,
      item = itemData,
      amount = amount,
      target_guid = recipient,
      target_name = displayName(recipient),
      target_resolution = recipientResolution,
      pending = pending ~= nil
    })
    return success, result
  end

  if action == "equip_item" or action == "equip_gear" then
    local item, itemResolution, itemData = resolveInventoryItem(actor, args)
    if not isGuid(item) then
      return fail(message, action, requestId, itemResolution, {actor_guid = actor})
    end
    if not queryBool("IsEquipable item preflight", function() return Osi.IsEquipable(item) end, false) then
      return fail(message, action, requestId, "item_not_equipable", {actor_guid = actor, item_guid = item, item = itemData})
    end
    local pending = beginPending(action, requestId, actor, {kind = "equip_item", item = item})
    local ok, err = proc("Equip action", function()
      return Osi.Equip(actor, item, tonumber(args.add_to_inventory_on_fail) or 1, tonumber(args.show_notification) or 1, tonumber(args.clear_original_owner) or 0)
    end)
    if not ok then
      writeTerminal(pending, false, err)
      return fail(message, action, requestId, err, {actor_guid = actor, item_guid = item})
    end
    schedulePendingWatchdog(pending)
    local success, result = succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      item_guid = item,
      item = itemData,
      item_resolution = itemResolution,
      pending = pending ~= nil
    })
    return success, result
  end

  if action == "unequip_item" or action == "unequip_gear" then
    if BG3AI.CharacterState == nil or BG3AI.CharacterState.ResolveEquippedItem == nil then
      return fail(message, action, requestId, "equipment_validation_unavailable", {actor_guid = actor})
    end
    local item, itemData = BG3AI.CharacterState.ResolveEquippedItem(actor, args)
    if not isGuid(item) then
      return fail(message, action, requestId, "equipped_item_not_resolved", {actor_guid = actor})
    end
    local pending = beginPending(action, requestId, actor, {kind = "unequip_item", item = item})
    local ok, err = proc("Unequip action", function()
      return Osi.Unequip(actor, item)
    end)
    if not ok then
      writeTerminal(pending, false, err)
      return fail(message, action, requestId, err, {actor_guid = actor, item_guid = item})
    end
    schedulePendingWatchdog(pending)
    local success, result = succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      item_guid = item,
      item = itemData,
      pending = pending ~= nil
    })
    return success, result
  end

  if action == "use_spell" or action == "use_skill" or action == "cast_spell" then
    local spell = tostring(args.spell_id or args.spell or args.skill_id or args.skill or "")
    if spell == "" then
      return fail(message, action, requestId, "missing_spell_or_skill", {actor_guid = actor})
    end
    if BG3AI.CharacterState == nil or BG3AI.CharacterState.ResolveAvailableAbility == nil then
      return fail(message, action, requestId, "ability_validation_unavailable", {actor_guid = actor, spell = spell})
    end
    local resolvedSpell, spellData, spellResolution = BG3AI.CharacterState.ResolveAvailableAbility(actor, args)
    if tostring(resolvedSpell or "") == "" then
      return fail(message, action, requestId, spellResolution or "spell_or_skill_unavailable", {actor_guid = actor, spell = spell, ability = spellData})
    end
    spell = tostring(resolvedSpell)
    local pending = beginPending(action, requestId, actor, {spell = spell})
    local position = args.position or args.target_position
    local ok, err
    if type(position) == "table" then
      ok, err = proc("UseSpellAtPosition action", function()
        return Osi.UseSpellAtPosition(actor, spell, tonumber(position.x) or 0.0, tonumber(position.y) or 0.0, tonumber(position.z) or 0.0, tonumber(args.without_move) or 0)
      end)
      if not ok then
        writeTerminal(pending, false, err)
        return fail(message, action, requestId, err, {actor_guid = actor, spell = spell, position = position})
      end
      schedulePendingWatchdog(pending)
      local success, result = succeed(message, action, requestId, {
        actor_guid = actor,
        actor_name = displayName(actor),
        spell = spell,
        position = position,
        ability = spellData,
        pending = pending ~= nil
      })
      return success, result
    end
    local target, targetResolution = resolveCharacterTarget(args)
    if not isGuid(target) then
      local objectTarget, objectResolution = resolveObjectTarget(actor, args)
      target = objectTarget
      targetResolution = objectResolution
    end
    local noTargetSpell = shouldUseNoTargetSpellCall(spellData, args, target, actor)
    if noTargetSpell then
      target = actor
      ok, err = proc("UseSpell self-target action", function()
        return useSpellOnTarget(actor, spell, target)
      end)
      if not ok then
        writeTerminal(pending, false, err)
        return fail(message, action, requestId, err, {actor_guid = actor, spell = spell, target_mode = "none"})
      end
      schedulePendingWatchdog(pending)
      local success, result = succeed(message, action, requestId, {
        actor_guid = actor,
        actor_name = displayName(actor),
        spell = spell,
        ability = spellData,
        target_guid = target,
        target_name = displayName(target),
        target_mode = "self",
        pending = pending ~= nil
      })
      return success, result
    end
    if not isGuid(target) then
      writeTerminal(pending, false, targetResolution or "spell_target_not_resolved")
      return fail(message, action, requestId, targetResolution or "spell_target_not_resolved", {actor_guid = actor, spell = spell})
    end
    ok, err = proc("UseSpell action", function()
      return useSpellOnTarget(actor, spell, target)
    end)
    if not ok then
      writeTerminal(pending, false, err)
      return fail(message, action, requestId, err, {actor_guid = actor, target_guid = target, spell = spell})
    end
    schedulePendingWatchdog(pending)
    local success, result = succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      spell = spell,
      ability = spellData,
      target_guid = target,
      target_name = displayName(target),
      target_resolution = targetResolution,
      pending = pending ~= nil
    })
    return success, result
  end

  if action == "move_to" or action == "navigate_to" then
    local position = args.position or args.target_position
    local ok, err
    local pending = beginPending(action, requestId, actor, {kind = "entity_event", event_id = eventId})
    if type(position) == "table" then
      ok, err = proc("CharacterMoveToPosition action", function()
        return Osi.CharacterMoveToPosition(actor, tonumber(position.x) or 0.0, tonumber(position.y) or 0.0, tonumber(position.z) or 0.0, tostring(args.movement_speed or "Run"), eventId, tonumber(args.move_id) or 0)
      end)
      if not ok then
        writeTerminal(pending, false, err)
        return fail(message, action, requestId, err, {actor_guid = actor, position = position})
      end
      schedulePendingWatchdog(pending)
      local success, result = succeed(message, action, requestId, {
        actor_guid = actor,
        actor_name = displayName(actor),
        position = position,
        pending = pending ~= nil
      })
      return success, result
    end
    local target, targetResolution = resolveCharacterTarget(args)
    if not isGuid(target) then
      local objectTarget, objectResolution = resolveObjectTarget(actor, args)
      target = objectTarget
      targetResolution = objectResolution
    end
    if not isGuid(target) then
      writeTerminal(pending, false, targetResolution or "move_target_not_resolved")
      return fail(message, action, requestId, targetResolution or "move_target_not_resolved", {actor_guid = actor})
    end
    ok, err = proc("CharacterMoveTo action", function()
      return Osi.CharacterMoveTo(actor, target, tostring(args.movement_speed or "Run"), eventId, tonumber(args.move_id) or 0)
    end)
    if not ok then
      writeTerminal(pending, false, err)
      return fail(message, action, requestId, err, {actor_guid = actor, target_guid = target})
    end
    schedulePendingWatchdog(pending)
    local success, result = succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      target_guid = target,
      target_name = displayName(target),
      target_resolution = targetResolution,
      pending = pending ~= nil
    })
    return success, result
  end

  local extraOk, extraResult = executeExtraAction(message, action, requestId, actor, args, inCombat)
  if extraOk ~= nil then
    return extraOk, extraResult
  end

  return fail(message, action, requestId, "unsupported_action", {
    actor_guid = actor, received_arguments = describeArguments(args)
  })
end

local function registerEvent(name, arity, callback)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(name, arity, "after", function(...)
      local callbackOk, callbackErr = pcall(callback, ...)
      if not callbackOk then
        log(name .. " pending-action listener failed: " .. tostring(callbackErr))
      end
    end)
  end)
  if not ok then
    log("failed to register " .. name .. "/" .. tostring(arity) .. ": " .. tostring(err))
  end
end

local function reportNativeApprovalChange(ratingOwner, ratedCharacter, observedApproval)
  local key = approvalKey(ratingOwner, ratedCharacter)
  if approvalIsSettling(key) then
    return
  end
  local approval = tonumber(observedApproval)
  if approval == nil then
    return
  end
  approval = math.max(-100, math.min(100, math.floor(approval)))
  Actions.ApprovalAuthority[key] = {
    version = APPROVAL_AUTHORITY_VERSION,
    rating_owner = ratingOwner,
    rated_character = ratedCharacter,
    desired = approval,
    native = approval,
    source = "base_game",
    updated_at = nowText()
  }
  persistApprovalAuthority()
  log("native approval changed owner=" .. tostring(ratingOwner)
    .. " target=" .. tostring(ratedCharacter)
    .. " approval=" .. tostring(approval))
  if BG3AI.Bridge ~= nil and BG3AI.Bridge.WriteApprovalChanged ~= nil then
    BG3AI.Bridge.WriteApprovalChanged({
      rating_owner_guid = tostring(ratingOwner),
      rating_owner_name = displayName(ratingOwner),
      rated_character_guid = tostring(ratedCharacter),
      rated_character_name = displayName(ratedCharacter),
      approval = approval,
      source = "base_game"
    })
  end
end

registerEvent("ApprovalRatingChanged", 3, function(ratingOwner, ratedCharacter, newApproval)
  reportNativeApprovalChange(ratingOwner, ratedCharacter, newApproval)
end)

registerEvent("UsingSpell", 5, function(caster, spell)
  markPendingStarted(caster, spell)
end)

registerEvent("UsingSpellAtPosition", 8, function(caster, _x, _y, _z, spell)
  markPendingStarted(caster, spell)
end)

registerEvent("UsingSpellOnTarget", 6, function(caster, _target, spell)
  markPendingStarted(caster, spell)
end)

registerEvent("CastSpell", 5, function(caster, spell)
  markPendingStarted(caster, spell)
end)

registerEvent("CastedSpell", 5, function(caster, spell)
  local pending = pendingForActor(caster)
  if pending ~= nil and tostring((pending.expected or {}).spell or "") == tostring(spell or "") then
    observePending(caster, true, nil, {spell = tostring(spell or ""), observed_event = "CastedSpell"})
  end
end)

registerEvent("CastSpellFailed", 5, function(caster, spell)
  local pending = pendingForActor(caster)
  if pending ~= nil and tostring((pending.expected or {}).spell or "") == tostring(spell or "") then
    observePending(caster, false, "cast_spell_failed", {spell = tostring(spell or ""), observed_event = "CastSpellFailed"})
  end
end)

registerEvent("EnteredCombat", 2, function(object, combatGuid)
  local pending = pendingForActor(object)
  if pending ~= nil and tostring((pending.expected or {}).kind or "") == "start_combat" then
    observePending(object, true, nil, {combat_guid = tostring(combatGuid or ""), observed_event = "EnteredCombat"})
  end

  -- Re-add guard: this character was recently taken out of combat via our
  -- own end_combat/leave_combat action (e.g. talked/persuaded out of a
  -- fight, or frightened into fleeing -- see CombatWithdrawalService.lua).
  -- If BG3 turns around and puts them straight back into a combat instance
  -- -- almost always because an ally who shares their group is still
  -- actively fighting nearby -- immediately issue LeaveCombat again rather
  -- than letting that "agreement to stand down" get silently undone a
  -- moment later. This keeps re-firing for as long as the guard is active,
  -- which normally lasts the rest of that fight (see CombatEnded below),
  -- since the base game can retry the re-add every combat round.
  local guard = (Actions.RecentCombatLeavers or {})[actorKey(object)]
  local guardExpiresAt = type(guard) == "table" and tonumber(guard.expires_at) or nil
  if guardExpiresAt ~= nil and approvalNow() < guardExpiresAt then
    local reGuardOk, reGuardErr = proc("LeaveCombat re-add guard", function()
      return Osi.LeaveCombat(object)
    end)
    log("re-add guard: " .. tostring(object) .. " was pulled back into combat " .. tostring(combatGuid)
      .. " while its leave-combat guard is still active (left combat "
      .. tostring(guard.combat_guid) .. ") -- re-issued LeaveCombat (ok=" .. tostring(reGuardOk)
      .. ", result=" .. tostring(reGuardErr) .. ")")
  end
end)

-- Once a combat instance genuinely ends -- everyone in it resolved, not
-- just this one actor -- lift the re-add guard for anyone who left that
-- specific fight early. This is what makes the guard last "as long as the
-- fight lasts" rather than a fixed timer: a character talked/frightened out
-- of a long multi-round encounter stays protected from being dragged back
-- in for the whole rest of that encounter, however long it runs.
registerEvent("CombatEnded", 1, function(combatGuid)
  local combatGuidText = tostring(combatGuid or "")
  if combatGuidText == "" then
    return
  end
  local cleared = {}
  for actorGuid, guard in pairs(Actions.RecentCombatLeavers or {}) do
    if type(guard) == "table" and tostring(guard.combat_guid or "") == combatGuidText then
      Actions.RecentCombatLeavers[actorGuid] = nil
      table.insert(cleared, actorGuid)
    end
  end
  if #cleared > 0 then
    log("combat " .. combatGuidText .. " ended -- cleared leave-combat re-add guard for: "
      .. table.concat(cleared, ", "))
  end
end)

registerEvent("LeftCombat", 2, function(object, combatGuid)
  local pending = pendingForActor(object)
  if pending ~= nil and tostring((pending.expected or {}).kind or "") == "leave_combat" then
    observePending(object, true, nil, {combat_guid = tostring(combatGuid or ""), observed_event = "LeftCombat"})
  end
end)

registerEvent("AttackedBy", 7, function(defender, attackerOwner, attacker)
  local actor = isGuid(attackerOwner) and tostring(attackerOwner) or tostring(attacker or "")
  local pending = pendingForActor(actor)
  if pending ~= nil and tostring((pending.expected or {}).kind or "") == "attack" then
    observePending(actor, true, nil, {target_guid = tostring(defender or ""), observed_event = "AttackedBy"})
  end
end)

registerEvent("CharacterJoinedParty", 1, function(character)
  local pending = pendingForActor(character)
  if pending ~= nil and tostring((pending.expected or {}).kind or "") == "join_party" then
    observePending(character, true, nil, {observed_event = "CharacterJoinedParty", is_party_member = true})
  end
end)

registerEvent("CharacterLeftParty", 1, function(character)
  local pending = pendingForActor(character)
  if pending ~= nil and tostring((pending.expected or {}).kind or "") == "leave_party" then
    observePending(character, true, nil, {observed_event = "CharacterLeftParty", is_party_member = false})
  end
end)

registerEvent("UseStarted", 2, function(character, item)
  local pending = pendingForActor(character)
  if pending ~= nil and tostring((pending.expected or {}).kind or "") == "use_inventory_item"
      and tostring((pending.expected or {}).item or "") == tostring(item or "") then
    markPendingStarted(character, "")
  end
end)

registerEvent("UseFinished", 3, function(character, item, success)
  local pending = pendingForActor(character)
  if pending ~= nil and tostring((pending.expected or {}).kind or "") == "use_inventory_item"
      and tostring((pending.expected or {}).item or "") == tostring(item or "") then
    observePending(character, tonumber(success) == 1, tonumber(success) == 1 and nil or "item_use_failed", {
      item_guid = tostring(item or ""), observed_event = "UseFinished"
    })
  end
end)

registerEvent("DroppedBy", 2, function(object, mover)
  -- An item this mod just dropped: the engine may stamp the dropper as owner
  -- while processing the drop, so clear/reassign once more here.
  local recentDrop = Actions.RecentAiDrops[tostring(object or "")]
  if recentDrop ~= nil then
    Actions.RecentAiDrops[tostring(object or "")] = nil
    if (tonumber(Ext.Timer.MonotonicTime()) or 0) <= (tonumber(recentDrop.expires_at) or 0) then
      reassignItemOwnership(object, recentDrop.beneficiary)
    end
  end
  local pending = pendingForActor(mover)
  if pending ~= nil and tostring((pending.expected or {}).kind or "") == "drop_item"
      and tostring((pending.expected or {}).item or "") == tostring(object or "") then
    observePending(mover, true, nil, {item_guid = tostring(object or ""), observed_event = "DroppedBy"})
  end
end)

registerEvent("Equipped", 2, function(item, character)
  local pending = pendingForActor(character)
  if pending ~= nil and tostring((pending.expected or {}).kind or "") == "equip_item" and tostring((pending.expected or {}).item or "") == tostring(item or "") then
    observePending(character, true, nil, {item_guid = tostring(item or ""), observed_event = "Equipped"})
  end
end)

registerEvent("EquipFailed", 2, function(item, character)
  local pending = pendingForActor(character)
  if pending ~= nil and tostring((pending.expected or {}).kind or "") == "equip_item" and tostring((pending.expected or {}).item or "") == tostring(item or "") then
    observePending(character, false, "equip_failed", {item_guid = tostring(item or ""), observed_event = "EquipFailed"})
  end
end)

registerEvent("Unequipped", 2, function(item, character)
  local pending = pendingForActor(character)
  if pending ~= nil and tostring((pending.expected or {}).kind or "") == "unequip_item" and tostring((pending.expected or {}).item or "") == tostring(item or "") then
    observePending(character, true, nil, {item_guid = tostring(item or ""), observed_event = "Unequipped"})
  end
end)

registerEvent("UnequipFailed", 2, function(item, character)
  local pending = pendingForActor(character)
  if pending ~= nil and tostring((pending.expected or {}).kind or "") == "unequip_item" and tostring((pending.expected or {}).item or "") == tostring(item or "") then
    observePending(character, false, "unequip_failed", {item_guid = tostring(item or ""), observed_event = "UnequipFailed"})
  end
end)

registerEvent("EntityEvent", 2, function(object, eventName)
  for _, pending in pairs(Actions.Pending) do
    if pending.completed ~= true and tostring((pending.expected or {}).event_id or "") == tostring(eventName or "") then
      observePending(pending.actor, true, nil, {object_guid = tostring(object or ""), observed_event = "EntityEvent"})
      return
    end
  end
end)

Ext.Events.SessionLoaded:Subscribe(function()
  Actions.Pending = {}
  Actions.PendingByActor = {}
  Actions.RecentItemUses = {}
  Actions.RecentAiDrops = {}
  Actions.ApprovalWrites = {}
  Actions.ApprovalSettleUntil = {}
  Actions.ApprovalWriteGeneration = {}
  -- V1's unversioned table could contain arbitrary actor pairs and must never
  -- be restored. Godot will repopulate companion-to-Tav authority entries.
  PersistentVars.BG3AIApprovalAuthority = nil
  Actions.ApprovalAuthority = type(PersistentVars.BG3AIApprovalAuthorityV2) == "table" and PersistentVars.BG3AIApprovalAuthorityV2 or {}
end)

Ext.RegisterConsoleCommand("bg3ai_inventory_debug", function(cmd, actorValue, ...)
  local actor = isGuid(actorValue) and tostring(actorValue) or resolveByDisplayName(actorValue)
  if not isGuid(actor) then
    _P("[BG3AI][InventoryDebug] actor not resolved; pass an exact nearby display name or GUID")
    return
  end
  local queryText = table.concat({...}, " ")
  local snapshot, probe = BG3AI.CharacterState.RefreshInventory(actor)
  local item, entry = nil, nil
  if queryText ~= "" then
    item, entry = BG3AI.CharacterState.ResolveInventoryItem(actor, {item_name = queryText})
  end
  _P("[BG3AI][InventoryDebug] actor=" .. tostring(actor)
    .. " name=" .. displayName(actor)
    .. " count=" .. tostring(snapshot and #(snapshot.items or {}) or 0)
    .. " query=" .. tostring(queryText)
    .. " resolved=" .. tostring(item or "")
    .. " owned=" .. tostring(isGuid(item) and BG3AI.CharacterState.IsItemInInventoryOf(item, actor) or false))
  _P("[BG3AI][InventoryDebug] probe=" .. Ext.Json.Stringify(probe or {}))
  if entry ~= nil then
    _P("[BG3AI][InventoryDebug] item=" .. Ext.Json.Stringify(entry))
  end
end)

-- !bg3ai_clear_item_owner <item guid> [new owner guid or name]
-- Frees an item that is still owned by an NPC (picking it up would count as
-- stealing), e.g. one dropped before this fix. GUIDs are in action_result.json
-- or in the [BG3AI][ItemTransfer] console lines.
Ext.RegisterConsoleCommand("bg3ai_clear_item_owner", function(cmd, itemGuid, ...)
  if not isGuid(itemGuid) then
    _P("[BG3AI][ItemTransfer] usage: !bg3ai_clear_item_owner <item guid> [new owner guid or name]")
    return
  end
  local ownerArg = table.concat({...}, " ")
  local newOwner = nil
  if ownerArg ~= "" then
    newOwner = resolveNamedCharacter(ownerArg)
    if not isGuid(newOwner) then
      _P("[BG3AI][ItemTransfer] new owner '" .. ownerArg .. "' not found nearby")
      return
    end
  end
  local before = itemOwnerOf(itemGuid)
  local cleared, ownerSet = reassignItemOwnership(itemGuid, newOwner)
  _P("[BG3AI][ItemTransfer] item=" .. tostring(itemGuid) .. " owner_before=" .. tostring(before)
    .. " cleared=" .. tostring(cleared) .. " owner_set=" .. tostring(ownerSet)
    .. " owner_after=" .. tostring(itemOwnerOf(itemGuid)))
end)

Ext.RegisterConsoleCommand("bg3ai_party_debug", function(cmd, actorValue)
  local actor = isGuid(actorValue) and tostring(actorValue) or resolveByDisplayName(actorValue)
  if not isGuid(actor) then
    _P("[BG3AI][PartyDebug] actor not resolved; pass an exact nearby display name or GUID")
    return
  end
  _P("[BG3AI][PartyDebug] actor=" .. actor .. " name=" .. displayName(actor)
    .. " member=" .. tostring(queryBool("party debug member", function() return Osi.IsPartyMember(actor, 1) end, false))
    .. " follower=" .. tostring(queryBool("party debug follower", function() return Osi.IsPartyFollower(actor) end, false)))
end)

log("registered Osi action execution service")
