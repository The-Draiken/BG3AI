BG3AI = BG3AI or {}
BG3AI.EventReporter = BG3AI.EventReporter or {}

local Reporter = BG3AI.EventReporter

local function log(message)
  BG3AI.DebugLog("Events", message)
end

local function nowText()
  return tostring(Ext.Timer.MonotonicTime())
end

local function enabled(eventType, aliases)
  if BG3AI.IsEventEnabled == nil then
    return true
  end
  if BG3AI.IsEventEnabled(eventType) then
    return true
  end
  for _, alias in ipairs(aliases or {}) do
    if BG3AI.IsEventEnabled(alias) then
      return true
    end
  end
  return false
end

local function snapshot(character, forceFresh)
  if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.Capture ~= nil then
    return BG3AI.CharacterState.Capture(character, {
      reason = "event",
      refresh_expensive = false,
      -- HP deltas (see HitpointsChanged below) can legitimately change more
      -- than once inside the short event-snapshot cache window, so that one
      -- caller asks for a guaranteed-fresh read instead of a cached one.
      force_fresh = forceFresh == true
    })
  end
  return nil
end

local function displayName(character)
  local captured = snapshot(character)
  if captured ~= nil then
    return tostring(captured.display_name or ""), captured
  end
  return "", nil
end

local function compactEventSnapshot(captured)
  if type(captured) ~= "table" then
    return captured
  end
  local compact = {}
  local excluded = {
    inventory = true,
    inventory_probe = true,
    skills = true,
    spells = true,
    nearby_objects = true,
    nearby_object_probe = true
  }
  for key, value in pairs(captured) do
    if excluded[key] ~= true then
      compact[key] = value
    end
  end
  return compact
end

local function entitySummary(entity)
  local guid = tostring(entity or "")
  if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.NoteWorldObject ~= nil then
    BG3AI.CharacterState.NoteWorldObject(guid, "event")
  end
  local name = ""
  local stat = ""
  pcall(function()
    local handle = Osi.GetDisplayName(guid)
    if handle ~= nil and handle ~= "" then
      name = BG3AI.Names.Clean(Osi.ResolveTranslatedString(handle))
    end
  end)
  pcall(function()
    stat = tostring(Osi.GetStatString(guid) or "")
  end)
  return {guid = guid, name = name, stat = stat}
end

local function trim(value)
  local text = tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
  return text
end

local NoisyStatusSuffixes = {
  "_OWNER",
  "_REAPPLY"
}

local function endsWith(text, suffix)
  text = tostring(text or "")
  suffix = tostring(suffix or "")
  return suffix ~= "" and string.sub(text, -string.len(suffix)) == suffix
end

local function statusPrefixBlocked(status)
  local text = string.upper(trim(status))
  if text == "" then
    return false
  end
  -- Engine bookkeeping statuses can toggle many times per second. They are
  -- never player-visible roleplay facts, so stop them before snapshot capture,
  -- event batching, bridge I/O, or app-side duplicate handling.
  if string.find(text, "_TECHNICAL", 1, true) ~= nil or string.sub(text, -9) == "TECHNICAL" then
    return true, "TECHNICAL"
  end
  for _, suffix in ipairs(NoisyStatusSuffixes) do
    if endsWith(text, suffix) then
      return true, suffix
    end
  end
  local prefixes = (BG3AI.Config or {}).BannedStatusPrefixes or {}
  if type(prefixes) ~= "table" then
    return false
  end
  for _, rawPrefix in ipairs(prefixes) do
    local prefix = string.upper(trim(rawPrefix))
    if prefix ~= "" and string.sub(text, 1, string.len(prefix)) == prefix then
      return true, prefix
    end
  end
  return false
end

local function nextId(eventType)
  Reporter.Counter = (Reporter.Counter or 0) + 1
  return tostring(eventType) .. "-" .. nowText() .. "-" .. tostring(Reporter.Counter)
end

local function eventCenter(sourceGuid, targetGuid)
  local source = tostring(sourceGuid or "")
  local target = tostring(targetGuid or "")
  local nullGuid = tostring((BG3AI.Config or {}).NullGuid or "NULL_00000000-0000-0000-0000-000000000000")
  if source ~= "" and source ~= nullGuid then
    return source
  end
  return target
end

local function distanceBetween(left, right)
  local nullGuid = tostring((BG3AI.Config or {}).NullGuid or "NULL_00000000-0000-0000-0000-000000000000")
  local leftGuid = tostring(left or "")
  local rightGuid = tostring(right or "")
  if leftGuid == "" or rightGuid == "" or leftGuid == nullGuid or rightGuid == nullGuid then
    return nil
  end
  local ok, distance = pcall(function()
    return Osi.GetDistanceTo(leftGuid, rightGuid)
  end)
  if ok and distance ~= nil then
    return tonumber(distance)
  end
  return nil
end

local function positiveNumber(value)
  local number = tonumber(value)
  return number ~= nil and number > 0
end

local function eventGameSeconds(event)
  if type(event) ~= "table" or type(event.game_time) ~= "table" then
    return nil
  end
  return tonumber(event.game_time.elapsed_seconds or event.game_time.checkpoint_seconds)
end

local function isGuid(value)
  local text = tostring(value or "")
  local nullGuid = tostring((BG3AI.Config or {}).NullGuid or "NULL_00000000-0000-0000-0000-000000000000")
  return text ~= "" and text ~= nullGuid
end

local function eventInActiveHostScope(eventType, sourceGuid, targetGuid, payload)
  local center = eventCenter(sourceGuid, targetGuid)
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.EventIsInRelevantCombat ~= nil then
    local ok, relevantCombat, combatGuid = pcall(function()
      return BG3AI.GameContext.EventIsInRelevantCombat(sourceGuid, targetGuid, payload)
    end)
    if ok and relevantCombat == true then
      return true, tostring(combatGuid or "")
    elseif not ok then
      log("combat scope check failed for " .. tostring(eventType) .. ": " .. tostring(relevantCombat))
    end
  end
  if not isGuid(center) then
    return true, ""
  end
  if BG3AI.NearbyCharacters == nil or BG3AI.NearbyCharacters.IsRelevantToHost == nil then
    return true, ""
  end
  local ok, relevant, distance, reason = pcall(function()
    return BG3AI.NearbyCharacters.IsRelevantToHost(center, tonumber((BG3AI.Config or {}).NearbyRadius) or 25.0)
  end)
  if not ok then
    log("active-host scope check failed for " .. tostring(eventType) .. ": " .. tostring(relevant))
    return true, ""
  end
  if relevant ~= true then
    log("ignored " .. tostring(eventType)
      .. " outside active host scope center=" .. tostring(center)
      .. " distance=" .. tostring(distance or "n/a")
      .. " reason=" .. tostring(reason or "unknown"))
    return false, ""
  end
  return true, ""
end

function Reporter.WriteBatch()
  if BG3AI.Bridge == nil then
    return false
  end
  local path = BG3AI.Bridge.OutPath(BG3AI.Bridge.GetFileName("Events", "events.json"))
  return BG3AI.Bridge.SaveJson(path, {
    type = "event_batch",
    timestamp = nowText(),
    events = Reporter.Recent or {}
  })
end

function Reporter.ScheduleWriteBatch()
  if Reporter.WriteScheduled then
    return true
  end
  Reporter.WriteScheduled = true
  Ext.Timer.WaitForRealtime(75, function()
    Reporter.WriteScheduled = false
    Reporter.WriteBatch()
  end)
  return true
end

function Reporter.Publish(eventType, sourceGuid, targetGuid, payload, aliases)
  aliases = aliases or {}
  payload = type(payload) == "table" and payload or {}
  if not enabled(eventType, aliases) then
    return false, "disabled"
  end
  -- Object timers finish constantly. A full snapshot, distance query, and nearby
  -- scan on each one is the ObjectTimerFinished stall (up to several seconds).
  if eventType == "timer" then
    return Reporter.CommitEvent({
      event_id = nextId(eventType),
      timestamp = nowText(),
      type = eventType,
      reaction_types = aliases,
      source = {name = "", kind = "object", guid = tostring(sourceGuid or "")},
      target = {name = "", kind = "none", guid = ""},
      position = {x = 0.0, y = 0.0, z = 0.0},
      location = {},
      radius = 0.0,
      payload = payload
    })
  end
  local inScope, combatGuid = eventInActiveHostScope(eventType, sourceGuid, targetGuid, payload)
  if not inScope then
    return false, "outside_active_host_scope"
  end
  if combatGuid ~= "" then
    payload.combat_guid = combatGuid
    payload.shared_combat_scope = true
  end
  local sourceName, sourceSnapshot = displayName(sourceGuid)
  local targetName, targetSnapshot = displayName(targetGuid)
  sourceSnapshot = compactEventSnapshot(sourceSnapshot)
  targetSnapshot = compactEventSnapshot(targetSnapshot)
  local position = sourceSnapshot and sourceSnapshot.position or (targetSnapshot and targetSnapshot.position) or {x = 0.0, y = 0.0, z = 0.0}
  local location = sourceSnapshot and sourceSnapshot.location or (targetSnapshot and targetSnapshot.location) or {}
  local event = {
    event_id = nextId(eventType),
    timestamp = nowText(),
    type = eventType,
    reaction_types = aliases,
    source = {name = sourceName, kind = "character", guid = tostring(sourceGuid or "")},
    target = {name = targetName, kind = "character", guid = tostring(targetGuid or "")},
    position = position,
    location = location,
    radius = tonumber((BG3AI.Config or {}).NearbyRadius) or 25.0,
    payload = payload,
    source_snapshot = sourceSnapshot,
    target_snapshot = targetSnapshot
  }
  event.payload.event_center_guid = eventCenter(sourceGuid, targetGuid)
  event.payload.source_target_distance_meters = distanceBetween(sourceGuid, targetGuid)
  event.payload.published_monotonic_time = nowText()
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.Attach ~= nil then
    BG3AI.GameContext.Attach(event, eventCenter(sourceGuid, targetGuid))
  end
  if BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.CaptureForEvent ~= nil then
    if BG3AI.NearbyCharacters.CaptureForEvent(event, eventCenter(sourceGuid, targetGuid)) then
      log("started event-centered roll call for " .. eventType .. " id=" .. event.event_id)
      return true, event
    end
  end
  return Reporter.CommitEvent(event)
end

function Reporter.CommitEvent(event)
  if BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.AttachLatest ~= nil then
    local center = eventCenter(event.source and event.source.guid or "", event.target and event.target.guid or "")
    if not (event.payload and type(event.payload.nearby_characters) == "table") then
      BG3AI.NearbyCharacters.AttachLatest(event, center)
    end
  end
  event.payload = type(event.payload) == "table" and event.payload or {}
  local currentSeconds = eventGameSeconds(event)
  if currentSeconds ~= nil and Reporter.LastPublishedGameSeconds ~= nil then
    event.payload.seconds_since_previous_event = currentSeconds - Reporter.LastPublishedGameSeconds
  end
  if currentSeconds ~= nil then
    Reporter.LastPublishedGameSeconds = currentSeconds
  end
  Reporter.Recent = Reporter.Recent or {}
  table.insert(Reporter.Recent, event)
  while #Reporter.Recent > 40 do
    table.remove(Reporter.Recent, 1)
  end
  local scheduled = Reporter.ScheduleWriteBatch()
  log("published " .. tostring(event.type) .. " id=" .. tostring(event.event_id) .. " write_scheduled=" .. tostring(scheduled))
  return scheduled, event
end

local function equipmentBySlot(equipment)
  local bySlot = {}
  local items = type(equipment) == "table" and equipment.items or nil
  if type(items) == "table" and #items > 0 then
    for _, item in ipairs(items) do
      if type(item) == "table" then
        local slot = tostring(item.slot_key or item.slot or item.category or "unknown")
        bySlot[slot] = item
      end
    end
  else
    -- Schema-v1 compatibility for persisted cards/events during migration.
    for _, category in ipairs({"weapons", "armor", "clothing", "other"}) do
      local legacyItems = type(equipment) == "table" and equipment[category] or nil
      for _, item in ipairs(type(legacyItems) == "table" and legacyItems or {}) do
        if type(item) == "table" then
          local slot = tostring(item.slot_key or item.slot or category)
          bySlot[slot] = item
        end
      end
    end
  end
  return bySlot
end

local function itemIdentity(item)
  if type(item) ~= "table" then
    return ""
  end
  return table.concat({tostring(item.template or ""), tostring(item.stat or ""), tostring(item.name or "")}, "|")
end

function Reporter.ReportEquipmentSnapshot(characterSnapshot, nearbyCharacters)
  if type(characterSnapshot) ~= "table" or not enabled("equipment_changed") then
    return false
  end
  local guid = tostring(characterSnapshot.guid or "")
  if guid == "" then
    return false
  end
  Reporter.LastEquipment = Reporter.LastEquipment or {}
  local current = equipmentBySlot(characterSnapshot.equipment)
  local previous = Reporter.LastEquipment[guid]
  Reporter.LastEquipment[guid] = current
  if type(previous) ~= "table" then
    return false
  end

  local equipped = {}
  local unequipped = {}
  local changes = {}
  local slots = {}
  for slot in pairs(previous) do slots[slot] = true end
  for slot in pairs(current) do slots[slot] = true end
  for slot in pairs(slots) do
    local oldItem = previous[slot]
    local newItem = current[slot]
    if itemIdentity(oldItem) ~= itemIdentity(newItem) then
      if type(oldItem) == "table" then table.insert(unequipped, oldItem) end
      if type(newItem) == "table" then table.insert(equipped, newItem) end
      table.insert(changes, {slot = slot, removed = oldItem, added = newItem})
    end
  end
  if #changes == 0 then
    return false
  end

  local event = {
    event_id = nextId("equipment_changed"),
    timestamp = nowText(),
    type = "equipment_changed",
    reaction_types = {},
    source = {name = tostring(characterSnapshot.display_name or characterSnapshot.name or ""), kind = "character", guid = guid},
    target = {name = tostring(characterSnapshot.display_name or characterSnapshot.name or ""), kind = "character", guid = guid},
    position = characterSnapshot.position or {x = 0.0, y = 0.0, z = 0.0},
    location = characterSnapshot.location or {},
    radius = tonumber((BG3AI.Config or {}).NearbyRadius) or 25.0,
    payload = {
      equipped = equipped,
      unequipped = unequipped,
      changes = changes,
      equipment = characterSnapshot.equipment or {},
      nearby_characters = nearbyCharacters or {}
    },
    source_snapshot = characterSnapshot,
    target_snapshot = characterSnapshot
  }
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.Attach ~= nil then
    BG3AI.GameContext.Attach(event, guid)
  end
  Reporter.CommitEvent(event)
  return true
end

local function registerEvent(name, arity, callback)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(name, arity, "after", callback)
  end)
  if ok then
    log("registered " .. name)
  else
    log("failed to register " .. name .. ": " .. tostring(err))
  end
end

registerEvent("StatusApplied", 4, function(object, status, causee, storyActionID)
  local blocked, prefix = statusPrefixBlocked(status)
  if blocked then
    log("ignored status_applied blocked_prefix=" .. tostring(prefix) .. " status=" .. tostring(status))
    return
  end
  Reporter.Publish("status_applied", causee, object, {status = tostring(status), story_action_id = storyActionID})
end)
registerEvent("StatusRemoved", 4, function(object, status, causee, storyActionID)
  local blocked, prefix = statusPrefixBlocked(status)
  if blocked then
    log("ignored status_removed blocked_prefix=" .. tostring(prefix) .. " status=" .. tostring(status))
    return
  end
  Reporter.Publish("status_removed", causee, object, {status = tostring(status), story_action_id = storyActionID})
end)
registerEvent("AttackedBy", 7, function(defender, attackerOwner, attacker, damageType, damageAmount, damageCause, storyActionID)
  if not positiveNumber(damageAmount) then
    log("ignored damage_received zero_or_negative amount=" .. tostring(damageAmount))
    return
  end
  Reporter.Publish("damage_received", attackerOwner, defender, {
    attacker = tostring(attacker or ""), damage_type = tostring(damageType), damage_amount = damageAmount,
    damage_cause = tostring(damageCause), story_action_id = storyActionID
  }, {"damage_dealt"})
end)
registerEvent("HitpointsChanged", 2, function(entity, percentage)
  -- This fires for EVERY hit point change in the game (outside fights, items, burning furniture).
  -- snapshot() is expensive (57-99 ms on average, 6 s worst case in profiling), so run the cheap
  -- enabled / active-host-scope checks first and skip everything that Publish would reject anyway.
  if not enabled("health_changed") then
    return
  end
  if not eventInActiveHostScope("health_changed", entity, entity, {}) then
    return
  end
  local captured = snapshot(entity, true)
  local stats = captured and captured.stats or {}
  local currentHp = tonumber(stats.hp) or 0
  local previousHp = (Reporter.LastHitpoints or {})[tostring(entity)]
  Reporter.LastHitpoints = Reporter.LastHitpoints or {}
  Reporter.LastHitpoints[tostring(entity)] = currentHp
  Reporter.Publish("health_changed", entity, entity, {
    hp = currentHp,
    max_hp = tonumber(stats.max_hp) or 0,
    hp_percent = tonumber(percentage) or tonumber(stats.hp_percent) or 0.0,
    hp_delta = previousHp ~= nil and (currentHp - previousHp) or nil,
    direction = previousHp ~= nil and (currentHp < previousHp and "damage" or (currentHp > previousHp and "healing" or "unchanged")) or "unknown"
  })
end)
registerEvent("EnteredCombat", 2, function(character, combatGuid)
  local partyMember = false
  pcall(function()
    partyMember = Osi.IsPartyMember(character, 1) == 1
  end)
  if partyMember then
    Reporter.Publish("combat_started", character, "", {combat_guid = tostring(combatGuid)})
  end
end)
registerEvent("CombatRoundStarted", 2, function(combatGuid, round)
  local activeEntity = ""
  pcall(function()
    activeEntity = tostring(Osi.CombatGetActiveEntity(combatGuid) or "")
  end)
  Reporter.Publish("combat_round_started", activeEntity, "", {
    combat_guid = tostring(combatGuid),
    round = tonumber(round) or 0,
    active_entity = activeEntity
  })
end)
registerEvent("LeftCombat", 2, function(character, combatGuid)
  local partyMember = false
  pcall(function()
    partyMember = Osi.IsPartyMember(character, 1) == 1
  end)
  if partyMember then
    Reporter.Publish("combat_ended", character, "", {combat_guid = tostring(combatGuid)})
  end
end)
registerEvent("CriticalHitBy", 4, function(defender, attackOwner, attacker, storyActionID)
  Reporter.Publish("critical_hit", attackOwner, defender, {attacker = tostring(attacker or ""), story_action_id = storyActionID})
end)
registerEvent("DroppedBy", 2, function(object, mover)
  Reporter.Publish("item_dropped", mover, "", {item = entitySummary(object)})
end)
registerEvent("OnStartCarrying", 7, function(carriedObject, carriedObjectTemplate, carrier, storyActionID, x, y, z)
  Reporter.Publish("item_pickup", carrier, "", {
    item = entitySummary(carriedObject),
    item_template = tostring(carriedObjectTemplate), story_action_id = storyActionID,
    pickup_position = {x = x, y = y, z = z}
  })
end)
registerEvent("GoldChanged", 2, function(inventoryHolder, changeAmount)
  Reporter.Publish("gold_changed", inventoryHolder, "", {change_amount = changeAmount})
end)
registerEvent("HitProxy", 5, function(proxy, target, attackerOwner, attacker, storyActionID)
  Reporter.Publish("projectile_impact", attackerOwner, target, {
    proxy = tostring(proxy), attacker = tostring(attacker), story_action_id = storyActionID
  })
end)
registerEvent("DestroyedBy", 4, function(item, destroyer, destroyerOwner, storyActionID)
  Reporter.Publish("destroyed_by", item, destroyer, {
    item = entitySummary(item),
    destroyed = entitySummary(item),
    destroyer = entitySummary(destroyer),
    destroyer_owner = entitySummary(destroyerOwner),
    story_action_id = tostring(storyActionID)
  }, {"destroyed_by", "destroyed", "object_destroyed"})
end)
registerEvent("ObjectTimerFinished", 2, function(object, timer)
  Reporter.Publish("timer", object, "", {timer = tostring(timer)})
end)
registerEvent("LeveledUp", 1, function(character)
  Reporter.Publish("level_up", character, "", {phase = "completed", can_level_up = false})
end)
registerEvent("Died", 1, function(character)
  Reporter.Publish("death", character, character, {})
end)
registerEvent("Resurrected", 1, function(character)
  Reporter.Publish("resurrected", character, character, {})
end)
registerEvent("DownedChanged", 2, function(character, isDowned)
  Reporter.Publish("downed", character, character, {is_downed = isDowned})
end)
registerEvent("CastSpell", 5, function(caster, spell, spellType, spellElement, storyActionID)
  -- Emote "spells" (animations, poses, voice lines) are
  -- not spells to the story: EmoteService turns them into "*action*" lines
  -- or captured dialogue instead of a spell_cast event.
  if BG3AI.Emotes ~= nil and BG3AI.Emotes.OnEmoteSpell ~= nil then
    local ok, handled = pcall(BG3AI.Emotes.OnEmoteSpell, caster, spell)
    if ok and handled == true then
      return
    end
  end
  -- BG3SX launcher spells open a scene. The pose itself is narrated by
  -- SexSceneService when the animation actually starts.
  if BG3AI.SexScenes ~= nil and BG3AI.SexScenes.OnSexSpell ~= nil then
    local ok, handled = pcall(BG3AI.SexScenes.OnSexSpell, caster, spell)
    if ok and handled == true then
      return
    end
  end
  Reporter.Publish("spell_cast", caster, "", {
    spell = tostring(spell), spell_type = tostring(spellType), spell_element = tostring(spellElement), story_action_id = storyActionID
  })
end)
registerEvent("UseFinished", 3, function(character, item, success)
  Reporter.Publish("item_used", character, "", {item = entitySummary(item), success = success})
end)

local levelAvailabilityOk, levelAvailabilityError = pcall(function()
  local subscribe = Ext.Entity.OnCreateDeferred or Ext.Entity.OnCreate
  if subscribe == nil then
    error("Ext.Entity component creation hooks unavailable")
  end
  subscribe("CanLevelUp", function(entityHandle)
    local guid = ""
    local availableLevel = nil
    pcall(function()
      local entity = Ext.Entity.Get(entityHandle)
      local uuid = entity and entity.Uuid or nil
      guid = tostring(uuid and (uuid.EntityUuid or uuid.Uuid or uuid.UUID) or "")
      local available = entity and entity.AvailableLevel or nil
      availableLevel = available and tonumber(available.Level) or nil
    end)
    if guid ~= "" then
      Reporter.Publish("level_up_available", guid, "", {
        phase = "available",
        can_level_up = true,
        available_level = availableLevel
      })
    end
  end)
end)
if not levelAvailabilityOk then
  log("CanLevelUp component listener unavailable: " .. tostring(levelAvailabilityError))
end

Ext.Events.SessionLoaded:Subscribe(function()
  Reporter.Recent = {}
  Reporter.Counter = 0
  Reporter.LastHitpoints = {}
  Reporter.LastEquipment = {}
  Reporter.WriteScheduled = false
  Reporter.WriteBatch()
end)

log("registered Osi event reporting")
