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
    return tostring(translated)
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
    return tostring(direct), "guid"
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
    return resolved, "display_name"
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
    return tostring(direct), "guid"
  end
  local name = args.target or args.target_character or args.victim or args.target_display_name
  local resolved = resolveByDisplayName(name)
  if isGuid(resolved) then
    return resolved, "display_name"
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
  if Actions.PendingByActor[pending.actor] == pending.request_id then
    Actions.PendingByActor[pending.actor] = nil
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
  local existingId = Actions.PendingByActor[actor]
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
  Actions.PendingByActor[actor] = requestId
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

local function pendingForActor(actor)
  local requestId = Actions.PendingByActor[tostring(actor or "")]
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

local function leaveParty(actor, leader)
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
    return false, npcError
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
    schedulePendingWatchdog(pending)
    local success, result = succeed(message, action, requestId, {
      actor_guid = actor,
      actor_name = displayName(actor),
      actor_resolution = actorResolution,
      combat_guid = combatGuid,
      pending = pending ~= nil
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
    local owned = BG3AI.CharacterState ~= nil and BG3AI.CharacterState.IsItemInInventoryOf ~= nil
      and BG3AI.CharacterState.IsItemInInventoryOf(item, actor)
    if not owned then
      owned = queryBool("IsInInventoryOf drop preflight", function()
        return Osi.IsInInventoryOf(item, actor)
      end, false)
    end
    if not owned then
      local ownerOk, owner = safeCall("GetInventoryOwner drop diagnostics", function()
        return Osi.GetInventoryOwner(item)
      end)
      return fail(message, action, requestId, "item_not_in_actor_inventory", {
        actor_guid = actor, item_guid = item, reported_inventory_owner = ownerOk and tostring(owner or "") or "query_failed"
      })
    end
    local pending = beginPending(action, requestId, actor, {kind = "drop_item", item = item})
    local ok, err = proc("Drop item action", function()
      return Osi.Drop(item)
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

  return fail(message, action, requestId, "unsupported_action", {actor_guid = actor})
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
