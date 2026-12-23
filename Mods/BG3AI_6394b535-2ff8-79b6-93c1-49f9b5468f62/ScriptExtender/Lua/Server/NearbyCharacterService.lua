BG3AI = BG3AI or {}
BG3AI.NearbyCharacters = BG3AI.NearbyCharacters or {}

local Nearby = BG3AI.NearbyCharacters
local unpackResults = table.unpack or unpack
local ITERATION_EVENT = "BG3AI_NearbyCharacter"
local COMPLETION_EVENT = "BG3AI_NearbyCharacterComplete"
local PLAYER_ITERATION_EVENT = "BG3AI_PlayerCharacter"
local PLAYER_COMPLETION_EVENT = "BG3AI_PlayerCharacterComplete"
local ITERATION_TIMEOUT_MS = 1500
local STALE_IN_FLIGHT_SKIP_LIMIT = 3

local function log(message)
  BG3AI.DebugLog("Nearby", message)
end

local function getConfig()
  return BG3AI and BG3AI.Config or {}
end

local function gameIsRunning()
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.IsGameRunning ~= nil then
    return BG3AI.GameContext.IsGameRunning()
  end
  local ok, state = pcall(function()
    return Ext.Utils.GetGameState()
  end)
  return ok and string.lower(tostring(state or "")) == "running"
end

local function normalizeName(value)
  local text = string.lower(tostring(value or ""))
  text = string.gsub(text, "'", "")
  text = string.gsub(text, "^%s+", "")
  text = string.gsub(text, "%s+$", "")
  return text
end

local function safeCall(label, callback)
  local results = {pcall(callback)}
  local ok = table.remove(results, 1)
  if not ok then
    log(label .. " failed: " .. tostring(results[1]))
    return false, results[1]
  end

  return true, unpackResults(results)
end

local function isGuid(value)
  local text = tostring(value or "")
  return text ~= "" and text ~= (getConfig().NullGuid or "NULL_00000000-0000-0000-0000-000000000000")
end

local function getDisplayName(character)
  local ok, handle = safeCall("GetDisplayName " .. tostring(character), function()
    return Osi.GetDisplayName(character)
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

local getDistance

local function getHeartbeatHostGuid()
  if isGuid(Nearby.HostGuid) then
    return Nearby.HostGuid
  end

  local ok, host = safeCall("GetHostCharacter heartbeat center", function()
    return Osi.GetHostCharacter()
  end)
  if ok and isGuid(host) then
    Nearby.HostGuid = tostring(host)
    Nearby.HostDisplayName = getDisplayName(Nearby.HostGuid)
    log("cached heartbeat host=" .. tostring(Nearby.HostDisplayName) .. " guid=" .. tostring(Nearby.HostGuid))
    return Nearby.HostGuid
  end

  return nil
end

function Nearby.GetHostGuid()
  return getHeartbeatHostGuid()
end

function Nearby.DistanceFromHost(character)
  local host = getHeartbeatHostGuid()
  if not isGuid(host) or not isGuid(character) then
    return nil
  end
  return getDistance(host, character)
end

function Nearby.ShouldCaptureDialogue(character, radius)
  return Nearby.IsRelevantToHost(character, radius)
end

local function getPosition(character)
  local ok, x, y, z = safeCall("GetPosition " .. tostring(character), function()
    return Osi.GetPosition(character)
  end)
  if not ok or x == nil or y == nil or z == nil then
    return nil
  end

  return {x = tonumber(x) or 0.0, y = tonumber(y) or 0.0, z = tonumber(z) or 0.0}
end

local function captureCharacter(character, options)
  if BG3AI.CharacterState ~= nil and BG3AI.CharacterState.Capture ~= nil then
    return BG3AI.CharacterState.Capture(character, options)
  end
  return nil
end

local function compactEventSnapshot(snapshot)
  if type(snapshot) ~= "table" then
    return snapshot
  end
  local compact = {}
  local excluded = {
    inventory = true,
    inventory_probe = true,
    skills = true,
    spells = true,
    equipment = true,
    equipment_probe = true,
    class_info = true,
    nearby_objects = true,
    nearby_object_probe = true
  }
  for key, value in pairs(snapshot) do
    if excluded[key] ~= true then
      compact[key] = value
    end
  end
  return compact
end

Nearby.CompactEventSnapshot = compactEventSnapshot

getDistance = function(center, character)
  local ok, distance = safeCall("GetDistanceTo " .. tostring(character), function()
    return Osi.GetDistanceTo(center, character)
  end)
  if ok and distance ~= nil then
    return tonumber(distance) or 0.0
  end

  return nil
end

local function verticalLimit()
  local value = tonumber(getConfig().NearbyVerticalLimit)
  if value == nil then
    return 6.0
  end
  if value < 1.0 then
    return 1.0
  end
  return value
end

local function horizontalDistance(fromPos, toPos)
  local dx = (tonumber(fromPos.x) or 0.0) - (tonumber(toPos.x) or 0.0)
  local dz = (tonumber(fromPos.z) or 0.0) - (tonumber(toPos.z) or 0.0)
  return math.sqrt(dx * dx + dz * dz)
end

-- Ground distance to the nearest anchor, ignoring people on another elevation.
-- A 25m sphere was treating the beach under a cliff as standing next to the party.
local function groundDistance(position, anchors, radius)
  if type(position) ~= "table" or type(anchors) ~= "table" then
    return nil
  end
  local limit = (tonumber(radius) or 25.0) + 0.25
  local maxDy = verticalLimit()
  local best = nil
  for _, anchor in ipairs(anchors) do
    if type(anchor) == "table" then
      local dy = math.abs((tonumber(position.y) or 0.0) - (tonumber(anchor.y) or 0.0))
      if dy <= maxDy then
        local horiz = horizontalDistance(position, anchor)
        if horiz <= limit and (best == nil or horiz < best) then
          best = horiz
        end
      end
    end
  end
  return best
end

local function boolCall(label, callback)
  local ok, value = safeCall(label, callback)
  if ok and value ~= nil then
    return value == true or tonumber(value) == 1
  end
  return nil
end

local function isCharacterGuid(object)
  if not isGuid(object) then
    return false
  end
  local value = boolCall("IsCharacter " .. tostring(object), function()
    return Osi.IsCharacter(object)
  end)
  return value == true
end

local function captureAwareness(center, character, distance)
  local awareness = {
    center_guid = tostring(center or ""),
    distance_to_center = distance
  }
  if not isGuid(center) or not isGuid(character) then
    return awareness
  end

  local canSeeCenter = boolCall("CanSee " .. tostring(character) .. " -> " .. tostring(center), function()
    return Osi.CanSee(character, center)
  end)
  if canSeeCenter ~= nil then
    awareness.can_see_center = canSeeCenter
  end

  local centerCanSee = boolCall("CanSee " .. tostring(center) .. " -> " .. tostring(character), function()
    return Osi.CanSee(center, character)
  end)
  if centerCanSee ~= nil then
    awareness.center_can_see = centerCanSee
  end

  local lineOfSight = boolCall("HasLineOfSight " .. tostring(character) .. " -> " .. tostring(center), function()
    return Osi.HasLineOfSight(character, center)
  end)
  if lineOfSight ~= nil then
    awareness.line_of_sight_to_center = lineOfSight
  end

  local centerLineOfSight = boolCall("HasLineOfSight " .. tostring(center) .. " -> " .. tostring(character), function()
    return Osi.HasLineOfSight(center, character)
  end)
  if centerLineOfSight ~= nil then
    awareness.center_line_of_sight = centerLineOfSight
  end

  return awareness
end

local writeHeartbeat
local startPlayerFallback

local function partyRelatedToCenter(center, character)
  if not isGuid(center) or not isGuid(character) then
    return false
  end
  local sameParty = boolCall("IsInPartyWith " .. tostring(center) .. " -> " .. tostring(character), function()
    return Osi.IsInPartyWith(center, character)
  end)
  if sameParty ~= nil then
    return sameParty == true
  end
  local partyMember = boolCall("IsPartyMember " .. tostring(character), function()
    return Osi.IsPartyMember(character, 1)
  end)
  return partyMember == true
end

function Nearby.IsRelevantToHost(character, radius)
  local guid = tostring(character or "")
  if not isGuid(guid) then
    return false, nil, "invalid_character"
  end
  local host = getHeartbeatHostGuid()
  if not isGuid(host) then
    return true, nil, "host_unavailable"
  end
  local maximum = tonumber(radius) or tonumber(getConfig().NearbyRadius) or 25.0
  if guid == tostring(host) then
    return true, 0.0, "host"
  end
  local hostPos = getPosition(host)
  local characterPos = getPosition(guid)
  if hostPos ~= nil and characterPos ~= nil then
    local ground = groundDistance(characterPos, {hostPos}, maximum)
    if ground ~= nil then
      return true, ground, "distance"
    end
    local dy = math.abs((tonumber(characterPos.y) or 0.0) - (tonumber(hostPos.y) or 0.0))
    if dy > verticalLimit() then
      return false, horizontalDistance(hostPos, characterPos), "different_elevation"
    end
    return false, horizontalDistance(hostPos, characterPos), "distance"
  end
  local distance = getDistance(host, guid)
  if distance ~= nil then
    return distance <= maximum + 0.25, distance, "distance"
  end
  for _, entry in ipairs(Nearby.LastCharacters or {}) do
    if type(entry) == "table" and tostring(entry.guid or "") == guid then
      return true, tonumber(entry.distance), "latest_roster"
    end
  end
  return false, nil, "distance_unavailable_not_in_latest_roster"
end

local function addCharacter(character)
  if Nearby.Iteration == nil or not isGuid(character) then
    return
  end

  local guid = tostring(character)
  if not isCharacterGuid(guid) then
    log("skipped non-character nearby entity=" .. guid)
    return
  end
  if guid == Nearby.Iteration.host_guid then
    return
  end
  if Nearby.Iteration.seen[guid] then
    return
  end

  local displayName = getDisplayName(guid)
  if displayName == "" then
    return
  end

  local distance = getDistance(Nearby.Iteration.host_guid, guid)
  local partyFallback = Nearby.Iteration.mode == "player_fallback"
  if distance == nil and partyFallback and partyRelatedToCenter(Nearby.Iteration.host_guid, guid) then
    distance = 0.0
  end
  if distance == nil or (distance > Nearby.Iteration.radius + 0.25 and not partyFallback) then
    return
  end
  if partyFallback and distance > Nearby.Iteration.radius + 0.25 and not partyRelatedToCenter(Nearby.Iteration.host_guid, guid) then
    return
  end

  Nearby.Iteration.seen[guid] = true
  local captureOptions = {
    reason = tostring(Nearby.Iteration.kind or "heartbeat"),
    heartbeat_sequence = tonumber(Nearby.Iteration.heartbeat_sequence) or ((Nearby.HeartbeatSequence or 0) + 1),
    refresh_expensive = Nearby.Iteration.kind ~= "event"
  }
  local entry = captureCharacter(guid, captureOptions) or {
    guid = guid,
    name = displayName,
    display_name = displayName,
    position = getPosition(guid)
  }
  entry.guid = guid
  entry.name = displayName
  entry.display_name = displayName
  entry.distance = distance
  entry.nearby_capture_method = tostring(Nearby.Iteration.mode or "radius")
  entry.awareness = captureAwareness(Nearby.Iteration.host_guid, guid, distance)
  if BG3AI.GameContext ~= nil and BG3AI.GameContext.DispositionBetween ~= nil then
    entry.disposition_to_center = BG3AI.GameContext.DispositionBetween(Nearby.Iteration.host_guid, guid)
  end
  if Nearby.Iteration.kind == "event" then
    entry = compactEventSnapshot(entry)
  end
  table.insert(Nearby.Iteration.characters, entry)
end

local function iterationDiagnostics(iteration)
  return {
    method = tostring(iteration.mode or "radius"),
    fallback_reason = tostring(iteration.fallback_reason or ""),
    fallback_error = tostring(iteration.fallback_error or ""),
    timeout = tostring(iteration.timeout or "")
  }
end

writeHeartbeat = function()
  local iteration = Nearby.Iteration
  Nearby.Iteration = nil
  Nearby.IterationInFlight = false
  if iteration == nil or BG3AI.Bridge == nil then
    return false
  end

  if iteration.kind == "heartbeat" and #iteration.characters == 0 and type(Nearby.GetLatest) == "function" then
    local latest = Nearby.GetLatest(iteration.host_guid, "heartbeat", tonumber(iteration.heartbeat_sequence) or ((Nearby.HeartbeatSequence or 0) + 1))
    if #latest > 0 then
      iteration.characters = latest
      iteration.fallback_reason = tostring(iteration.fallback_reason or "") ~= ""
        and (tostring(iteration.fallback_reason) .. "; reused_latest_nonempty")
        or "reused_latest_nonempty"
      log("heartbeat radius returned empty; reused latest distance-checked roster count=" .. tostring(#latest))
    end
  end

  table.sort(iteration.characters, function(left, right)
    return (tonumber(left.distance) or 0.0) < (tonumber(right.distance) or 0.0)
  end)

  if iteration.kind == "event" and type(iteration.event) == "table" then
    iteration.event.payload = type(iteration.event.payload) == "table" and iteration.event.payload or {}
    iteration.event.payload.host_guid = getHeartbeatHostGuid()
    iteration.event.payload.host_display_name = Nearby.HostDisplayName or getDisplayName(getHeartbeatHostGuid())
    iteration.event.payload.tav_display_name = tostring(getConfig().SelectedTavDisplayName or "")
    iteration.event.payload.host_snapshot = compactEventSnapshot(captureCharacter(getHeartbeatHostGuid(), {
      reason = "event",
      refresh_expensive = false
    }))
    iteration.event.payload.nearby_characters = iteration.characters
    iteration.event.payload.nearby_capture = iterationDiagnostics(iteration)
    if BG3AI.EventReporter ~= nil and BG3AI.EventReporter.CommitEvent ~= nil then
      BG3AI.EventReporter.CommitEvent(iteration.event)
      log("event roll call committed type=" .. tostring(iteration.event.type) .. " nearby=" .. tostring(#iteration.characters))
      return true
    end
  end

  local heartbeatSequence = tonumber(iteration.heartbeat_sequence) or ((Nearby.HeartbeatSequence or 0) + 1)
  Nearby.LastCharacters = iteration.characters
  Nearby.LastHostSnapshot = captureCharacter(iteration.host_guid, {reason = "heartbeat", heartbeat_sequence = heartbeatSequence})
  Nearby.HeartbeatSequence = heartbeatSequence

  if BG3AI.EventReporter ~= nil and BG3AI.EventReporter.ReportEquipmentSnapshot ~= nil then
    BG3AI.EventReporter.ReportEquipmentSnapshot(Nearby.LastHostSnapshot, iteration.characters)
    for _, characterSnapshot in ipairs(iteration.characters) do
      BG3AI.EventReporter.ReportEquipmentSnapshot(characterSnapshot, iteration.characters)
    end
  end

  local payload = {
    timestamp = tostring(Ext.Timer.MonotonicTime()),
    type = "heartbeat",
    source = {
      name = iteration.host_display_name,
      kind = "character",
      guid = iteration.host_guid
    },
    payload = {
      heartbeat_sequence = Nearby.HeartbeatSequence,
      host_guid = iteration.host_guid,
      host_display_name = iteration.host_display_name,
      tav_display_name = tostring(getConfig().SelectedTavDisplayName or ""),
      radius = iteration.radius,
      host_snapshot = Nearby.LastHostSnapshot,
      location = Nearby.LastHostSnapshot and Nearby.LastHostSnapshot.location or {},
      nearby_characters = iteration.characters,
      nearby_capture = iterationDiagnostics(iteration)
    }
  }

  local path = BG3AI.Bridge.OutPath(BG3AI.Bridge.GetFileName("Heartbeat", "heartbeat.json"))
  local saved, changed = BG3AI.Bridge.SaveJsonIfChanged(path, payload, {
    timestamp = true,
    game_time = true,
    captured_at = true,
    last_seen_at = true
  })
  log("heartbeat host=" .. tostring(iteration.host_display_name) .. " nearby=" .. tostring(#iteration.characters)
    .. " saved=" .. tostring(saved) .. " changed=" .. tostring(changed))
  return saved
end

local function scheduleIterationTimeout(token, mode)
  Ext.Timer.WaitForRealtime(ITERATION_TIMEOUT_MS, function()
    if not Nearby.IterationInFlight or Nearby.Iteration == nil or Nearby.Iteration.token ~= token or Nearby.Iteration.mode ~= mode then
      return
    end
    if mode == "radius" then
      log("radius iterator timed out; falling back to player-character iterator")
      startPlayerFallback("radius_timeout")
    elseif mode == "event" then
      Nearby.Iteration.timeout = "event_radius_timeout"
      Nearby.Iteration.characters = Nearby.GetLatest(Nearby.Iteration.host_guid, "event")
      writeHeartbeat()
    elseif mode == "player_fallback" then
      Nearby.Iteration.timeout = "player_iterator_timeout"
      writeHeartbeat()
    end
  end)
end

startPlayerFallback = function(reason)
  if Nearby.Iteration == nil then
    return false, "no_iteration"
  end
  Nearby.Iteration.mode = "player_fallback"
  Nearby.Iteration.fallback_reason = tostring(reason or "")
  local token = Nearby.Iteration.token
  local ok, errorValue = safeCall("IteratePlayerCharacters fallback", function()
    return Osi.IteratePlayerCharacters(PLAYER_ITERATION_EVENT, PLAYER_COMPLETION_EVENT)
  end)
  if not ok then
    Nearby.Iteration.fallback_error = tostring(errorValue or "iterate_player_failed")
    writeHeartbeat()
    return false, Nearby.Iteration.fallback_error
  end
  scheduleIterationTimeout(token, "player_fallback")
  return true, "started"
end


function Nearby.GetLatest(center, reason, heartbeatSequence)
  local output = {}
  local captureOptions = {
    reason = tostring(reason or "latest"),
    heartbeat_sequence = tonumber(heartbeatSequence) or tonumber(Nearby.HeartbeatSequence) or 0
  }
  local radius = tonumber(getConfig().NearbyRadius) or 25.0
  if not isGuid(center) then
    center = getHeartbeatHostGuid()
  end
  local centerPos = getPosition(center)
  local hostGuid = getHeartbeatHostGuid()
  if isGuid(hostGuid) and tostring(hostGuid) ~= tostring(center) then
    local hostPos = getPosition(hostGuid)
    local hostDistance = nil
    if centerPos ~= nil and hostPos ~= nil then
      hostDistance = groundDistance(hostPos, {centerPos}, radius)
    else
      hostDistance = getDistance(center, hostGuid)
      if hostDistance ~= nil and hostDistance > radius + 0.25 then
        hostDistance = nil
      end
    end
    if hostDistance ~= nil then
      captureOptions.refresh_expensive = reason == "heartbeat"
      local hostEntry = captureCharacter(hostGuid, captureOptions)
      if hostEntry ~= nil then
        hostEntry.distance = hostDistance
        hostEntry.awareness = captureAwareness(center, hostGuid, hostDistance)
        table.insert(output, reason == "heartbeat" and hostEntry or compactEventSnapshot(hostEntry))
      end
    end
  end
  for _, oldEntry in ipairs(Nearby.LastCharacters or {}) do
    local guid = tostring(oldEntry.guid or "")
    if isGuid(guid) and guid ~= tostring(center or "") then
      local oldPos = type(oldEntry.position) == "table" and oldEntry.position or nil
      local distance = nil
      if centerPos ~= nil then
        distance = groundDistance(getPosition(guid) or oldPos, {centerPos}, radius)
      else
        distance = getDistance(center, guid)
        if distance ~= nil and distance > radius + 0.25 then
          distance = nil
        end
      end
      if distance ~= nil then
        captureOptions.refresh_expensive = reason == "heartbeat"
        local entry = captureCharacter(guid, captureOptions) or oldEntry
        entry.distance = distance
        entry.awareness = captureAwareness(center, guid, distance)
        table.insert(output, reason == "heartbeat" and entry or compactEventSnapshot(entry))
      end
    end
  end
  table.sort(output, function(left, right)
    return (tonumber(left.distance) or 0.0) < (tonumber(right.distance) or 0.0)
  end)
  return output
end


function Nearby.AttachLatest(message, center)
  if type(message) ~= "table" then
    return message
  end
  message.payload = type(message.payload) == "table" and message.payload or {}
  local hostGuid = getHeartbeatHostGuid()
  if not isGuid(center) then
    center = hostGuid
  end
  message.payload.host_guid = hostGuid
  message.payload.host_display_name = Nearby.HostDisplayName or getDisplayName(hostGuid)
  message.payload.tav_display_name = tostring(getConfig().SelectedTavDisplayName or "")
  message.payload.nearby_characters = Nearby.GetLatest(center, "event")
  message.payload.host_snapshot = compactEventSnapshot(captureCharacter(hostGuid, {
    reason = "event",
    refresh_expensive = false
  }))
  return message
end

function Nearby.ResolveGuidByDisplayName(displayName)
  local wanted = normalizeName(displayName)
  if wanted == "" then
    return nil
  end

  local hostGuid = getHeartbeatHostGuid()
  local hostName = Nearby.HostDisplayName or getDisplayName(hostGuid)
  if isGuid(hostGuid) and normalizeName(hostName) == wanted then
    return hostGuid
  end

  local hostSnapshot = Nearby.LastHostSnapshot
  if type(hostSnapshot) == "table"
      and isGuid(hostSnapshot.guid)
      and normalizeName(hostSnapshot.display_name or hostSnapshot.name) == wanted then
    return tostring(hostSnapshot.guid)
  end

  for _, entry in ipairs(Nearby.LastCharacters or {}) do
    if type(entry) == "table"
        and isGuid(entry.guid)
        and normalizeName(entry.display_name or entry.name) == wanted then
      return tostring(entry.guid)
    end
  end

  return nil
end

local function rememberGuid(list, seen, guid)
  guid = tostring(guid or "")
  if isGuid(guid) and seen[guid] ~= true then
    seen[guid] = true
    list[#list + 1] = guid
  end
end

local function partyGuids(hostGuid)
  local list, seen = {}, {}
  rememberGuid(list, seen, hostGuid)
  for _, dbName in ipairs({ "DB_PartyMembers", "DB_Players", "DB_Avatars" }) do
    pcall(function()
      local db = Osi[dbName]
      if db == nil or db.Get == nil then
        return
      end
      local rows = db:Get(nil)
      if type(rows) ~= "table" then
        return
      end
      for _, row in ipairs(rows) do
        rememberGuid(list, seen, type(row) == "table" and row[1] or row)
      end
    end)
  end
  return list, seen
end

local function readTranslate(translate)
  if translate == nil then
    return nil
  end
  local x = tonumber(translate.x or translate[1])
  local y = tonumber(translate.y or translate[2])
  local z = tonumber(translate.z or translate[3])
  if x == nil or y == nil or z == nil then
    return nil
  end
  return x, y, z
end

-- World position from the entity, so a heartbeat does not call Osiris once per
-- character in the level. GetDistanceTo on every ServerCharacter is what froze
-- the game for multiple seconds (WCC: NearbyCharacterService tick).
-- Translate is the same layout BG3SX uses for its in-range scan: index 1 and
-- index 3 are the ground plane, index 2 is the height. Comparing those numbers
-- to Osi.GetPosition put Dammon far away and people on another ledge nearby.
local function entityPosition(entity)
  local foundX, foundY, foundZ
  pcall(function()
    local transform = entity.Transform
    local inner = transform and (transform.Transform or transform)
    local x, y, z = readTranslate(inner and (inner.Translate or inner.Position))
    if x ~= nil then
      foundX, foundY, foundZ = x, y, z
    end
  end)
  if foundX ~= nil then
    return foundX, foundY, foundZ
  end
  pcall(function()
    local x, y, z = readTranslate(entity.Translation and entity.Translation.Position)
    if x ~= nil then
      foundX, foundY, foundZ = x, y, z
    end
  end)
  return foundX, foundY, foundZ
end

local function entityForGuid(guid)
  local ok, entity = pcall(function()
    return Ext.Entity.Get(guid)
  end)
  if ok and entity ~= nil then
    return entity
  end
  return nil
end

local function translatePosition(guid)
  local entity = entityForGuid(guid)
  if entity == nil then
    return nil
  end
  local x, y, z = entityPosition(entity)
  if x == nil then
    return nil
  end
  return {x = x, y = y, z = z}
end

function Nearby.CaptureNow()
  if Nearby.IterationInFlight then
    Nearby.InFlightSkipCount = (Nearby.InFlightSkipCount or 0) + 1
    if Nearby.InFlightSkipCount >= STALE_IN_FLIGHT_SKIP_LIMIT then
      log("heartbeat iterator remained in-flight for " .. tostring(Nearby.InFlightSkipCount)
        .. " ticks; force-finishing partial capture")
      if Nearby.Iteration ~= nil then
        writeHeartbeat()
      else
        Nearby.IterationInFlight = false
      end
      Nearby.InFlightSkipCount = 0
    else
      return false, "iteration_already_in_flight"
    end
  end

  local hostGuid = getHeartbeatHostGuid()
  if not isGuid(hostGuid) then
    return false, "host_not_available"
  end

  local hostName = Nearby.HostDisplayName or getDisplayName(hostGuid)
  if hostName == "" then
    return false, "host_display_name_not_available"
  end

  local radius = tonumber(getConfig().NearbyRadius) or 25.0
  if radius < 1.0 then
    radius = 1.0
  end

  -- Party comes from the party databases. The old pass called IsPartyMember and
  -- GetDistanceTo on every character in the level, which is the multi-second hitch.
  local partyList, partySeen = partyGuids(hostGuid)
  local hostPosition = translatePosition(hostGuid)
  local positionsMatch = hostPosition ~= nil
  if hostPosition == nil then
    hostPosition = getPosition(hostGuid)
  end
  if hostPosition == nil then
    return false, "host_position_unavailable"
  end

  local characters = {}
  local seen = {}
  local anchors = {}

  local function includeCharacter(charGuid, isParty, distance)
    if seen[charGuid] or not isGuid(charGuid) then
      return
    end
    -- The hidden one of an NPC and its clone (NpcCloneService.lua): the same
    -- name twice would confuse the app.
    if BG3AI.Clones ~= nil and BG3AI.Clones.IsHiddenTwin ~= nil then
      local hiddenOk, hidden = pcall(BG3AI.Clones.IsHiddenTwin, charGuid)
      if hiddenOk and hidden == true then
        seen[charGuid] = true
        return
      end
    end
    local snapshot = captureCharacter(charGuid, "heartbeat")
    if snapshot == nil then
      return
    end
    snapshot.distance = tonumber(distance) or 0.0
    if isParty then
      snapshot.is_party_member = true
    end
    characters[#characters + 1] = snapshot
    seen[charGuid] = true
  end

  for _, charGuid in ipairs(partyList) do
    local pos = positionsMatch and translatePosition(charGuid) or getPosition(charGuid)
    if pos ~= nil then
      anchors[#anchors + 1] = pos
    end
    if tostring(charGuid) == tostring(hostGuid) then
      includeCharacter(charGuid, true, 0.0)
    elseif pos ~= nil then
      local ground = groundDistance(pos, {hostPosition}, radius)
      if ground ~= nil then
        includeCharacter(charGuid, true, ground)
      end
    end
  end
  if #anchors == 0 then
    anchors[1] = hostPosition
  end

  if positionsMatch then pcall(function()
    local allEntities = Ext.Entity.GetAllEntitiesWithComponent("ServerCharacter")
    if allEntities == nil then
      return
    end
    local positioned = 0
    for _, entity in ipairs(allEntities) do
      local charOk, charGuid = pcall(function()
        return entity.Uuid and entity.Uuid.EntityUuid
      end)
      if charOk and charGuid then
        charGuid = tostring(charGuid)
        if seen[charGuid] ~= true and partySeen[charGuid] ~= true and isGuid(charGuid) then
          local x, y, z = entityPosition(entity)
          if x ~= nil then
            positioned = positioned + 1
            local ground = groundDistance({x = x, y = y, z = z}, anchors, radius)
            if ground ~= nil then
              includeCharacter(charGuid, false, ground)
            end
          end
        end
      end
    end
    if positioned == 0 and #allEntities > 0 and Nearby.PositionReadWarned ~= true then
      Nearby.PositionReadWarned = true
      log("heartbeat found no entity positions; nearby list is party-only until positions can be read")
    end
  end) end

  Nearby.Iteration = nil
  Nearby.IterationInFlight = false

  if #characters == 0 and type(Nearby.GetLatest) == "function" then
    local latest = Nearby.GetLatest(hostGuid, "heartbeat", (Nearby.HeartbeatSequence or 0) + 1)
    if #latest > 0 then
      characters = latest
      log("no party-proximate characters found; reused latest roster count=" .. tostring(#latest))
    end
  end

  table.sort(characters, function(left, right)
    return (tonumber(left.distance) or 0.0) < (tonumber(right.distance) or 0.0)
  end)

  local heartbeatSequence = (Nearby.HeartbeatSequence or 0) + 1
  Nearby.LastCharacters = characters
  Nearby.LastHostSnapshot = captureCharacter(hostGuid, {reason = "heartbeat", heartbeat_sequence = heartbeatSequence})
  Nearby.HeartbeatSequence = heartbeatSequence

  if BG3AI.EventReporter ~= nil and BG3AI.EventReporter.ReportEquipmentSnapshot ~= nil then
    BG3AI.EventReporter.ReportEquipmentSnapshot(Nearby.LastHostSnapshot, characters)
    for _, characterSnapshot in ipairs(characters) do
      BG3AI.EventReporter.ReportEquipmentSnapshot(characterSnapshot, characters)
    end
  end

  local payload = {
    timestamp = tostring(Ext.Timer.MonotonicTime()),
    type = "heartbeat",
    source = {
      name = hostName,
      kind = "character",
      guid = hostGuid
    },
    payload = {
      heartbeat_sequence = heartbeatSequence,
      host_guid = hostGuid,
      host_display_name = hostName,
      tav_display_name = tostring(getConfig().SelectedTavDisplayName or ""),
      radius = radius,
      host_snapshot = Nearby.LastHostSnapshot,
      location = Nearby.LastHostSnapshot and Nearby.LastHostSnapshot.location or {},
      nearby_characters = characters,
      nearby_capture = {
        method = "party_member_radius",
        party_member_count = #partyList,
        fallback_reason = "",
        fallback_error = "",
        timeout = ""
      }
    }
  }

  local path = BG3AI.Bridge.OutPath(BG3AI.Bridge.GetFileName("Heartbeat", "heartbeat.json"))
  local saved, changed = BG3AI.Bridge.SaveJsonIfChanged(path, payload, {
    timestamp = true,
    game_time = true,
    captured_at = true,
    last_seen_at = true
  })
  log("heartbeat host=" .. tostring(hostName) .. " party=" .. tostring(#partyList) .. " nearby=" .. tostring(#characters)
    .. " saved=" .. tostring(saved) .. " changed=" .. tostring(changed))
  return saved
end


function Nearby.CaptureForEvent(event, center)
  if Nearby.IterationInFlight or not isGuid(center) then
    return false
  end
  local radius = tonumber(getConfig().NearbyRadius) or 25.0
  if radius < 1.0 then
    radius = 1.0
  end
  Nearby.IterationInFlight = true
  Nearby.IterationToken = (Nearby.IterationToken or 0) + 1
  Nearby.Iteration = {
    kind = "event",
    event = event,
    mode = "event",
    token = Nearby.IterationToken,
    heartbeat_sequence = Nearby.HeartbeatSequence or 0,
    host_guid = tostring(center),
    host_display_name = getDisplayName(center),
    radius = radius,
    characters = {},
    seen = {}
  }
  local ok = safeCall("IterateCharactersAround event", function()
    return Osi.IterateCharactersAround(center, radius, ITERATION_EVENT, COMPLETION_EVENT)
  end)
  if not ok then
    Nearby.Iteration = nil
    Nearby.IterationInFlight = false
    return false
  end
  scheduleIterationTimeout(Nearby.IterationToken, "event")
  return true
end

function Nearby.Start()
  if Nearby.Running then
    return false
  end

  Nearby.Running = true
  Nearby.Generation = (Nearby.Generation or 0) + 1
  local generation = Nearby.Generation

  local function tick()
    if not Nearby.Running or generation ~= Nearby.Generation then
      return
    end

    local tickOk, tickError = pcall(function()
      if gameIsRunning() then
        local ok, reason = Nearby.CaptureNow()
        if not ok and reason ~= "host_not_available" and reason ~= "iteration_already_in_flight" then
          _P("[BG3AI][Nearby] capture skipped: " .. tostring(reason))
        end
      end
    end)
    if not tickOk then
      _P("[BG3AI][Nearby] heartbeat error: " .. tostring(tickError))
    end

    local intervalMs = tonumber(getConfig().HeartbeatIntervalMs) or 3000
    if intervalMs < 500 then
      intervalMs = 500
    end
    Ext.Timer.WaitForRealtime(intervalMs, tick)
  end

  Ext.Timer.WaitForRealtime(250, tick)
  log("heartbeat service started")
  return true
end

function Nearby.Stop()
  Nearby.Running = false
  Nearby.Generation = (Nearby.Generation or 0) + 1
  Nearby.Iteration = nil
  Nearby.IterationInFlight = false
end

local listenerOk, listenerError = pcall(function()
  Ext.Osiris.RegisterListener("EntityEvent", 2, "after", function(character, eventName)
    if eventName == ITERATION_EVENT or eventName == PLAYER_ITERATION_EVENT then
      addCharacter(character)
    elseif eventName == COMPLETION_EVENT and Nearby.IterationInFlight and Nearby.Iteration ~= nil and Nearby.Iteration.mode == "radius" then
      if #(Nearby.Iteration.characters or {}) == 0 then
        log("radius iterator completed with zero characters; falling back to player-character iterator")
        startPlayerFallback("radius_empty")
      else
        writeHeartbeat()
      end
    elseif eventName == COMPLETION_EVENT and Nearby.IterationInFlight and Nearby.Iteration ~= nil and Nearby.Iteration.mode == "event" then
      writeHeartbeat()
    elseif eventName == PLAYER_COMPLETION_EVENT and Nearby.IterationInFlight and Nearby.Iteration ~= nil and Nearby.Iteration.mode == "player_fallback" then
      writeHeartbeat()
    end
  end)
end)
if not listenerOk then
  log("EntityEvent listener registration failed: " .. tostring(listenerError))
end

Ext.Events.SessionLoaded:Subscribe(function()
  Nearby.Stop()
  Nearby.HostGuid = nil
  Nearby.HostDisplayName = nil
  Nearby.LastCharacters = {}
  Nearby.LastHostSnapshot = nil
  Nearby.IterationToken = 0
  Nearby.HeartbeatSequence = 0
  Nearby.Start()
end)

Ext.RegisterConsoleCommand("bg3ai_nearby_now", function()
  local ok, reason = Nearby.CaptureNow()
  _P("[BG3AI][Nearby] capture success=" .. tostring(ok) .. " reason=" .. tostring(reason))
end)

Ext.RegisterConsoleCommand("bg3ai_nearby_status", function()
  _P("[BG3AI][Nearby] running=" .. tostring(Nearby.Running == true)
    .. " in_flight=" .. tostring(Nearby.IterationInFlight == true)
    .. " mode=" .. tostring((Nearby.Iteration or {}).mode or "")
    .. " radius=" .. tostring(getConfig().NearbyRadius or 25.0)
    .. " interval_ms=" .. tostring(getConfig().HeartbeatIntervalMs or 3000)
    .. " sequence=" .. tostring(Nearby.HeartbeatSequence or 0)
    .. " last_count=" .. tostring(#(Nearby.LastCharacters or {})))
end)

log("registered nearby-character heartbeat service")
