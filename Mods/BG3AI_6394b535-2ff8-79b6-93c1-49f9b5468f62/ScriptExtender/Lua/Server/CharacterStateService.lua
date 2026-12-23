BG3AI = BG3AI or {}
BG3AI.CharacterState = BG3AI.CharacterState or {}

local State = BG3AI.CharacterState
local unpackResults = table.unpack or unpack
local INVENTORY_ITERATION_EVENT = "BG3AI_InventoryItem"
local INVENTORY_COMPLETION_EVENT = "BG3AI_InventoryComplete"
local MAX_INVENTORY_ITEMS = 160
local MAX_SPELLBOOK_ENTRIES = 160
local MAX_NEARBY_OBJECTS = 30
local STAT_FIELD_BLOCKLIST = {
  TooltipDescription = true,
  UseCosts2 = true
}
local ACTION_ECONOMY_RESOURCES = {
  ActionPoint = true,
  BonusActionPoint = true,
  ReactionActionPoint = true,
  Movement = true,
  MovementActionPoint = true,
  MovementPoint = true
}

local ABILITIES = {
  STR = "Strength",
  DEX = "Dexterity",
  CON = "Constitution",
  INT = "Intelligence",
  WIS = "Wisdom",
  CHA = "Charisma"
}

-- Canonical BG3 equipment-slot contract. `query` values are the exact
-- EQUIPMENTSLOTNAME strings accepted by Osi.GetEquippedItem; `id`/`key`
-- values match Osi.GetEquipmentSlotForItem's EQUIPMENTSLOT enum. Slots that
-- have no GetEquippedItem name are still recovered from equipped inventory.
local EQUIPMENT_SLOT_DEFINITIONS = {
  {id = 0, key = "Helmet", name = "Helmet", query = "Helmet", category = "armor"},
  {id = 1, key = "Breast", name = "Breast", query = "Breast", category = "armor"},
  {id = 2, key = "Cloak", name = "Cloak", query = "Cloak", category = "clothing"},
  {id = 3, key = "MeleeMainHand", name = "Melee Main Weapon", query = "Melee Main Weapon", category = "weapons"},
  {id = 4, key = "MeleeOffHand", name = "Melee Offhand Weapon", query = "Melee Offhand Weapon", category = "weapons"},
  {id = 5, key = "RangedMainHand", name = "Ranged Main Weapon", query = "Ranged Main Weapon", category = "weapons"},
  {id = 6, key = "RangedOffHand", name = "Ranged Offhand Weapon", query = "Ranged Offhand Weapon", category = "weapons"},
  {id = 7, key = "Ring", name = "Ring", query = "Ring", category = "other"},
  {id = 8, key = "Underwear", name = "Underwear", query = "Underwear", category = "clothing"},
  {id = 9, key = "Boots", name = "Boots", query = "Boots", category = "armor"},
  {id = 10, key = "Gloves", name = "Gloves", query = "Gloves", category = "armor"},
  {id = 11, key = "Amulet", name = "Amulet", query = "Amulet", category = "other"},
  {id = 12, key = "Ring2", name = "Ring 2", query = "Ring2", category = "other"},
  {id = 13, key = "Wings", name = "Wings", category = "other"},
  {id = 14, key = "Horns", name = "Horns", category = "other"},
  {id = 15, key = "Overhead", name = "Overhead", category = "other"},
  {id = 16, key = "MusicalInstrument", name = "Musical Instrument", category = "other"},
  {id = 17, key = "VanityBody", name = "Camp Clothing", query = "VanityBody", category = "clothing"},
  {id = 18, key = "VanityBoots", name = "Camp Shoes", query = "VanityBoots", category = "clothing"}
}

local EQUIPMENT_SLOT_BY_ID = {}
local EQUIPMENT_SLOT_BY_NAME = {}
for _, definition in ipairs(EQUIPMENT_SLOT_DEFINITIONS) do
  EQUIPMENT_SLOT_BY_ID[definition.id] = definition
  for _, value in ipairs({definition.key, definition.name, definition.query}) do
    if value ~= nil then
      local lookup = string.lower(string.gsub(tostring(value), "[^%w]", ""))
      EQUIPMENT_SLOT_BY_NAME[lookup] = definition
    end
  end
end

local LOCATION_ALIASES = {
  TUT_Avernus_C = "Nautiloid",
  TUT_Avernus = "Nautiloid",
  WLD_Main_A = "Wilderness"
}

local function log(message)
  BG3AI.DebugLog("CharacterState", message)
end

local function safeCall(label, callback)
  local results = {pcall(callback)}
  local ok = table.remove(results, 1)
  if not ok then
    log(label .. " failed: " .. tostring(results[1]))
    return false, nil
  end
  return true, unpackResults(results)
end

local function isGuid(value)
  local text = tostring(value or "")
  local nullGuid = (BG3AI.Config and BG3AI.Config.NullGuid) or "NULL_00000000-0000-0000-0000-000000000000"
  return text ~= "" and text ~= nullGuid
end

-- `isGuid` is intentionally permissive for legacy callers. Equipment must be
-- stricter: passing a display name to Osi silently returns an empty snapshot.
local function looksLikeEntityGuid(value)
  local text = tostring(value or "")
  if not isGuid(text) or #text < 36 then
    return false
  end
  return text:match("%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$") ~= nil
end

local function translatedName(object)
  if not isGuid(object) then
    return ""
  end
  local ok, handle = safeCall("GetDisplayName " .. tostring(object), function()
    return Osi.GetDisplayName(object)
  end)
  if not ok or handle == nil or handle == "" then
    return ""
  end
  local resolvedOk, resolved = safeCall("ResolveTranslatedString " .. tostring(handle), function()
    return Osi.ResolveTranslatedString(handle)
  end)
  if resolvedOk and resolved ~= nil then
    return BG3AI.Names.Clean(resolved)
  end
  return ""
end

local function normalizedCharacterName(value)
  return string.lower(tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function resolveEquipmentCharacter(value)
  local requested = tostring(value or "")
  if looksLikeEntityGuid(requested) then
    return requested, "guid"
  end

  if BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.ResolveGuidByDisplayName ~= nil then
    local resolved = tostring(BG3AI.NearbyCharacters.ResolveGuidByDisplayName(requested) or "")
    if looksLikeEntityGuid(resolved) then
      return resolved, "nearby_display_name"
    end
  end

  local ok, host = safeCall("GetHostCharacter equipment resolution", function()
    return Osi.GetHostCharacter()
  end)
  host = ok and tostring(host or "") or ""
  if looksLikeEntityGuid(host) then
    local wanted = normalizedCharacterName(requested)
    local configuredTav = normalizedCharacterName((BG3AI.Config or {}).SelectedTavDisplayName)
    local hostName = normalizedCharacterName(translatedName(host))
    if wanted ~= "" and (wanted == configuredTav or wanted == hostName) then
      return host, "host_display_name"
    end
  end
  return "", "unresolved"
end

local function numberCall(label, callback, fallback)
  local ok, value = safeCall(label, callback)
  if ok and value ~= nil then
    return tonumber(value) or fallback
  end
  return fallback
end

local function boolCall(label, callback)
  local ok, value = safeCall(label, callback)
  return ok and (value == true or tonumber(value) == 1)
end

local function tavApprovalState(character)
  local hostOk, host = safeCall("GetHostCharacter approval probe", function()
    return Osi.GetHostCharacter()
  end)
  host = hostOk and tostring(host or "") or ""
  if not isGuid(host) or tostring(character) == host then
    return false, nil, host
  end
  local approvalOk, approval = safeCall("GetApprovalRating Tav probe " .. tostring(character), function()
    return Osi.GetApprovalRating(character, host)
  end)
  if not approvalOk or tonumber(approval) == nil then
    return false, nil, host
  end
  return true, math.floor(tonumber(approval)), host
end

local function isCharacterGuid(object)
  if not isGuid(object) then
    return false
  end
  return boolCall("IsCharacter " .. tostring(object), function()
    return Osi.IsCharacter(object)
  end)
end

local function readField(object, field)
  if object == nil then
    return nil
  end
  local ok, value = pcall(function()
    return object[field]
  end)
  if ok then
    return value
  end
  return nil
end

local function firstField(object, fields)
  for _, field in ipairs(fields) do
    local value = readField(object, field)
    if value ~= nil and tostring(value) ~= "" then
      return value
    end
  end
  return nil
end

local function readStatField(object, field)
  if object == nil or STAT_FIELD_BLOCKLIST[field] == true then
    return nil
  end
  State.UnsupportedStatFields = State.UnsupportedStatFields or {}
  if State.UnsupportedStatFields[field] == true then
    return nil
  end
  local ok, value = pcall(function()
    return object[field]
  end)
  if ok then
    return value
  end
  State.UnsupportedStatFields[field] = true
  log("disabled unsupported stat attribute after read failure: " .. tostring(field) .. " error=" .. tostring(value))
  return nil
end

local function firstStatField(object, fields)
  for _, field in ipairs(fields) do
    local value = readStatField(object, field)
    if value ~= nil and tostring(value) ~= "" then
      return value
    end
  end
  return nil
end

local function hasStatus(character, status)
  return boolCall("HasActiveStatus " .. status .. " " .. tostring(character), function()
    return Osi.HasActiveStatus(character, status)
  end)
end

-- Down and rolling death saves?
function State.IsDowned(character)
  for _, status in ipairs((BG3AI.Config or {}).DownedStatuses or {"DOWNED"}) do
    if hasStatus(character, status) then
      return true
    end
  end
  return false
end

local DEFAULT_STATUS_PROBES = {
  "SILENCED",
  "STUNNED",
  "PARALYZED",
  "PARALYSED",
  "SLEEPING",
  "SLEEP",
  "KNOCKED_OUT",
  "DOWNED",
  "PETRIFIED",
  "BANISHED"
}

local function trim(value)
  local text = tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
  return text
end

local function isActionEconomyResource(resourceName)
  return ACTION_ECONOMY_RESOURCES[tostring(resourceName or "")] == true
end

local function normalizedStatusId(value)
  local text = string.upper(trim(value))
  text = text:gsub("%s+", "_"):gsub("%-", "_"):gsub("'", "")
  return text
end

local function compactStatusId(value)
  local text = normalizedStatusId(value):gsub("_", "")
  return text
end

local function statusTextMatchesPrefix(value, prefix)
  local valueId = normalizedStatusId(value)
  local prefixId = normalizedStatusId(prefix)
  if valueId == "" or prefixId == "" then
    return false
  end
  return string.sub(valueId, 1, string.len(prefixId)) == prefixId
    or string.sub(compactStatusId(value), 1, string.len(compactStatusId(prefix))) == compactStatusId(prefix)
end

local function resolveTranslatedValue(raw)
  if raw == nil then
    return ""
  end
  local rawText = tostring(raw)
  local candidates = {raw, rawText}
  local embeddedHandle = string.match(rawText, "TranslatedString%s*%(([0-9A-Fa-f]+)%)")
  if embeddedHandle ~= nil and embeddedHandle ~= "" then
    table.insert(candidates, embeddedHandle)
  end
  for _, field in ipairs({"Handle", "handle", "Key", "key"}) do
    local value = readField(raw, field)
    if value ~= nil and trim(value) ~= "" then
      table.insert(candidates, value)
    end
  end
  for _, candidate in ipairs(candidates) do
    if Ext.Loca ~= nil and Ext.Loca.GetTranslatedString ~= nil then
      local locaOk, localized = pcall(function()
        return Ext.Loca.GetTranslatedString(candidate)
      end)
      if locaOk and localized ~= nil and trim(localized) ~= "" then
        return trim(localized)
      end
    end
    local osiOk, localized = pcall(function()
      return Osi.ResolveTranslatedString(candidate)
    end)
    if osiOk and localized ~= nil and trim(localized) ~= "" then
      return trim(localized)
    end
  end
  if string.find(rawText, "TranslatedString", 1, true) ~= nil
    or string.find(rawText, "00000000-0000-0000-0000-000000000000", 1, true) ~= nil then
    return ""
  end
  return trim(raw)
end

local function resolveStatusDisplayName(statusId)
  if Ext == nil or Ext.Stats == nil or Ext.Stats.Get == nil then
    return ""
  end
  local ok, stat = pcall(function()
    return Ext.Stats.Get(statusId)
  end)
  if not ok or stat == nil then
    return ""
  end
  return resolveTranslatedValue(firstField(stat, {"DisplayName", "DisplayNameRef", "Name"}))
end

-- The app's lists hold the start of a status name, and "DOWNED" is also the
-- start of DOWNED5E_ACTIVE_TURN: a marker that Skynet and Downed Condition 5E
-- keep on healthy party members, all the time outside fights. The whole party
-- counted as unable to think or speak because of it. So what "DOWNED" finds
-- only counts if it is of the game's downed kind.
local function isDownedMarker(statusId, listEntry)
  if string.find(normalizedStatusId(listEntry), "DOWNED", 1, true) == nil then
    return false
  end
  local ok, kind = pcall(function()
    return Ext.Stats.Get(statusId).StatusType
  end)
  return not ok or string.find(string.upper(tostring(kind or "")), "DOWNED", 1, true) == nil
end

local function addStatusProbe(probes, seen, raw, source)
  local displayName = trim(raw)
  if displayName == "" then
    return
  end
  local variants = {
    displayName,
    string.upper(displayName),
    normalizedStatusId(displayName)
  }
  for _, candidate in ipairs(variants) do
    local id = trim(candidate)
    if id ~= "" and seen[id] ~= true then
      seen[id] = true
      table.insert(probes, {
        id = id,
        display_name = displayName,
        source = source
      })
    end
  end
end

local function configuredStatusProbes()
  local config = BG3AI.Config or {}
  local signatureParts = {}
  for _, key in ipairs({"CannotReactStatusPrefixes", "CannotPerceiveStatusPrefixes"}) do
    table.insert(signatureParts, key)
    for _, prefix in ipairs(type(config[key]) == "table" and config[key] or {}) do
      table.insert(signatureParts, normalizedStatusId(prefix))
    end
  end
  local signature = table.concat(signatureParts, "|")
  if State.StatusProbeCacheSignature == signature and type(State.StatusProbeCache) == "table" then
    return State.StatusProbeCache
  end

  local probes = {}
  local seen = {}
  for _, status in ipairs(DEFAULT_STATUS_PROBES) do
    addStatusProbe(probes, seen, status, "default")
  end
  local configuredPrefixes = {}
  for _, key in ipairs({"CannotReactStatusPrefixes", "CannotPerceiveStatusPrefixes"}) do
    local prefixes = config[key]
    if type(prefixes) == "table" then
      for _, status in ipairs(prefixes) do
        addStatusProbe(probes, seen, status, key)
        table.insert(configuredPrefixes, {prefix = trim(status), source = key})
      end
    end
  end

  -- Settings contain user-facing names as well as internal status IDs. Resolve
  -- StatusData once per settings revision so names such as "Sapped" are mapped
  -- to every real internal ID before HasActiveStatus is called.
  if Ext ~= nil and Ext.Stats ~= nil and Ext.Stats.GetStats ~= nil then
    local ok, statusIds = pcall(function()
      return Ext.Stats.GetStats("StatusData")
    end)
    if ok and type(statusIds) == "table" then
      for _, rawStatusId in ipairs(statusIds) do
        local statusId = trim(rawStatusId)
        local displayName = resolveStatusDisplayName(statusId)
        for _, configured in ipairs(configuredPrefixes) do
          if statusTextMatchesPrefix(statusId, configured.prefix) or statusTextMatchesPrefix(displayName, configured.prefix) then
            if statusId ~= "" and seen[statusId] ~= true and not isDownedMarker(statusId, configured.prefix) then
              seen[statusId] = true
              table.insert(probes, {
                id = statusId,
                internal_id = statusId,
                display_name = displayName ~= "" and displayName or configured.prefix,
                source = configured.source
              })
            end
            break
          end
        end
      end
    end
  end
  State.StatusProbeCacheSignature = signature
  State.StatusProbeCache = probes
  return probes
end

local function captureConfiguredStatuses(character)
  local matched = {}
  local seen = {}
  for _, probe in ipairs(configuredStatusProbes()) do
    if hasStatus(character, probe.id) and seen[probe.id] ~= true then
      seen[probe.id] = true
      table.insert(matched, {
        id = probe.id,
        internal_id = probe.internal_id or probe.id,
        display_name = probe.display_name,
        source = probe.source
      })
    end
  end
  return matched
end

local function matchedStatusHasConfiguredPrefix(matchedStatuses, settingKey)
  local configured = (BG3AI.Config or {})[settingKey]
  if type(configured) ~= "table" then
    return false
  end
  for _, matched in ipairs(matchedStatuses or {}) do
    for _, prefix in ipairs(configured) do
      if statusTextMatchesPrefix(matched.id, prefix)
        or statusTextMatchesPrefix(matched.internal_id, prefix)
        or statusTextMatchesPrefix(matched.display_name, prefix) then
        return true
      end
    end
  end
  return false
end

local function capturePosition(character)
  local ok, x, y, z = safeCall("GetPosition " .. tostring(character), function()
    return Osi.GetPosition(character)
  end)
  if not ok then
    return {x = 0.0, y = 0.0, z = 0.0}
  end
  return {x = tonumber(x) or 0.0, y = tonumber(y) or 0.0, z = tonumber(z) or 0.0}
end

local function readableLocationCode(code)
  local text = tostring(code or "")
  if text == "" then
    return ""
  end
  if LOCATION_ALIASES[text] ~= nil then
    return LOCATION_ALIASES[text]
  end
  local lower = string.lower(text)
  if string.find(lower, "tut_avernus", 1, true) or string.find(lower, "nautiloid", 1, true) then
    return "Nautiloid"
  end
  if string.find(lower, "wld_main", 1, true) then
    return "Wilderness"
  end
  return text
end

local function captureLocation(character, position)
  local region = ""
  local ok, value = safeCall("GetRegion " .. tostring(character), function()
    return Osi.GetRegion(character)
  end)
  if ok and value ~= nil then
    region = tostring(value)
  end
  local levelName = tostring(State.CurrentLevelName or "")
  local localName = tostring((State.NamedLocations or {})[tostring(character)] or "")
  local name = localName
  local source = "named_trigger"
  if name == "" then
    name = readableLocationCode(region)
    source = "region"
  end
  if name == "" then
    name = readableLocationCode(levelName)
    source = "level"
  end
  if name == "" then
    name = "Unknown area"
    source = "coordinates"
  end
  return {
    name = name,
    local_name = localName,
    region = region,
    level = levelName,
    source = source,
    position = position,
    key = table.concat({levelName, region, localName}, "|")
  }
end

local function captureItem(item, slot)
  if not isGuid(item) then
    return nil
  end
  local statName = ""
  local statOk, statValue = safeCall("GetStatString " .. tostring(item), function()
    return Osi.GetStatString(item)
  end)
  if statOk and statValue ~= nil then
    statName = tostring(statValue)
  end
  local template = ""
  local templateOk, templateValue = safeCall("GetTemplate " .. tostring(item), function()
    return Osi.GetTemplate(item)
  end)
  if templateOk and templateValue ~= nil then
    template = tostring(templateValue)
  end
  return {
    guid = tostring(item),
    slot = slot,
    name = translatedName(item),
    stat = statName,
    template = template,
    can_pick_up = boolCall("GetCanPickUp " .. tostring(item), function()
      return Osi.GetCanPickUp(item)
    end),
    disable_use = boolCall("GetDisableUse " .. tostring(item), function()
      return Osi.GetDisableUse(item)
    end),
    use_remotely = boolCall("GetUseRemotely " .. tostring(item), function()
      return Osi.GetUseRemotely(item)
    end),
    is_equipped = boolCall("IsEquipped " .. tostring(item), function()
      return Osi.IsEquipped(item)
    end),
    is_in_inventory = boolCall("IsInInventory " .. tostring(item), function()
      return Osi.IsInInventory(item)
    end)
  }
end

function State.DescribeObject(object, source)
  if not isGuid(object) then
    return nil
  end
  local position = capturePosition(object)
  local captured = captureItem(object, "")
  captured = captured or {
    guid = tostring(object),
    name = translatedName(object),
    stat = "",
    template = ""
  }
  captured.position = position
  captured.source = tostring(source or captured.source or "")
  captured.inventory_owner = ""
  if captured.source == "inventory" then
    captured.is_in_inventory = true
  end
  captured.is_world_object = true
  captured.entity_type = "world_object"
  local ownerOk, owner = safeCall("GetInventoryOwner " .. tostring(object), function()
    return Osi.GetInventoryOwner(object)
  end)
  if ownerOk and isGuid(owner) then
    captured.inventory_owner = tostring(owner)
  end
  return captured
end

local function objectMatchesQuery(entry, query)
  if type(entry) ~= "table" or type(query) ~= "table" then
    return false
  end
  local wantedGuid = tostring(query.guid or query.item_guid or query.object_guid or query.target_guid or "")
  if wantedGuid ~= "" and tostring(entry.guid or "") == wantedGuid then
    return true
  end
  local wantedTemplate = string.lower(tostring(query.template or query.item_template or query.object_template or ""))
  if wantedTemplate ~= "" and string.lower(tostring(entry.template or "")) == wantedTemplate then
    return true
  end
  local wantedStat = string.lower(tostring(query.stat or query.item_stat or query.object_stat or ""))
  if wantedStat ~= "" and string.lower(tostring(entry.stat or "")) == wantedStat then
    return true
  end
  local wantedSlot = string.lower(tostring(query.slot or query.equipment_slot or ""))
  if wantedSlot ~= "" and string.lower(tostring(entry.slot or "")) == wantedSlot then
    return true
  end
  local wantedName = string.lower(trim(query.name or query.item_name or query.object_name or query.target_name or ""))
  if wantedName ~= "" then
    local entryName = string.lower(trim(entry.name or entry.display_name or ""))
    if entryName == wantedName or string.find(entryName, wantedName, 1, true) ~= nil then
      return true
    end
  end
  return false
end

local captureEquipment
local captureInventoryEcs

local function isInInventoryOf(item, holder)
  if not isGuid(item) or not isGuid(holder) then
    return false
  end
  if boolCall("IsInInventoryOf " .. tostring(item) .. " -> " .. tostring(holder), function()
    return Osi.IsInInventoryOf(item, holder)
  end) == true then
    return true
  end
  -- GetInventoryOwner may return an intermediate bag/container rather than the
  -- character. Walk that chain so items inside nested containers remain owned.
  local current = tostring(item)
  local seen = {}
  for _ = 1, 12 do
    if seen[current] == true then
      break
    end
    seen[current] = true
    local ok, owner = safeCall("GetInventoryOwner chain " .. current, function()
      return Osi.GetInventoryOwner(current)
    end)
    if not ok or not isGuid(owner) then
      break
    end
    if tostring(owner) == tostring(holder) then
      return true
    end
    current = tostring(owner)
  end
  return false
end

function State.IsItemInInventoryOf(item, holder)
  return isInInventoryOf(item, holder)
end

function State.ResolveInventoryItem(holder, query)
  holder = tostring(holder or "")
  if not isGuid(holder) then
    return nil
  end
  query = type(query) == "table" and query or {}
  local directGuid = tostring(query.guid or query.item_guid or "")
  if isGuid(directGuid) and isInInventoryOf(directGuid, holder) then
    return directGuid, State.DescribeObject(directGuid, "direct_guid")
  end
  if State.RefreshInventory ~= nil then
    State.RefreshInventory(holder)
  end
  local cached = ((State.InventoryCache or {})[holder] or {}).items or {}
  for _, entry in ipairs(cached) do
    if isInInventoryOf(entry.guid, holder) and objectMatchesQuery(entry, query) then
      return tostring(entry.guid or ""), entry
    end
  end
  -- A stale app GUID must not prevent a fresh name/stat/template match.
  if isGuid(directGuid) then
    local fallbackQuery = {}
    for key, value in pairs(query) do
      if key ~= "guid" and key ~= "item_guid" and key ~= "object_guid" and key ~= "target_guid" then
        fallbackQuery[key] = value
      end
    end
    for _, entry in ipairs(cached) do
      if isInInventoryOf(entry.guid, holder) and objectMatchesQuery(entry, fallbackQuery) then
        return tostring(entry.guid or ""), entry
      end
    end
  end
  return nil
end

function State.ResolveEquippedItem(holder, query)
  holder = tostring(holder or "")
  if not isGuid(holder) then
    return nil
  end
  query = type(query) == "table" and query or {}
  local directGuid = tostring(query.guid or query.item_guid or query.equipment_guid or "")
  if isGuid(directGuid) then
    local described = State.DescribeObject(directGuid, "direct_guid")
    if described ~= nil and described.is_equipped == true then
      return directGuid, described
    end
    return nil
  end
  if State.RefreshInventory ~= nil then
    State.RefreshInventory(holder)
  end
  local equipment = captureEquipment(holder, (State.InventoryCache or {})[holder])
  local equippedItems = equipment.items or {}
  if #equippedItems == 0 then
    for _, category in ipairs({"weapons", "armor", "clothing", "other"}) do
      for _, entry in ipairs(equipment[category] or {}) do
        table.insert(equippedItems, entry)
      end
    end
  end
  for _, entry in ipairs(equippedItems) do
    if objectMatchesQuery(entry, query) then
      return tostring(entry.guid or ""), entry
    end
  end
  return nil
end

function State.ResolveNearbyObject(actor, query)
  actor = tostring(actor or "")
  query = type(query) == "table" and query or {}
  local directGuid = tostring(query.guid or query.object_guid or query.item_guid or query.target_guid or "")
  if isGuid(directGuid) then
    return directGuid, State.DescribeObject(directGuid, "direct_guid")
  end
  local nearby = {}
  if isGuid(actor) then
    nearby = State.CaptureNearbyObjects(actor)
  end
  for _, entry in ipairs(nearby) do
    if objectMatchesQuery(entry, query) then
      return tostring(entry.guid or ""), entry
    end
  end
  return nil
end

function State.NoteWorldObject(object, source)
  if not isGuid(object) then
    return nil
  end
  State.WorldObjects = State.WorldObjects or {}
  local captured = State.DescribeObject(object, source)
  if captured ~= nil then
    captured.last_seen_at = tostring(Ext.Timer.MonotonicTime())
    State.WorldObjects[tostring(object)] = captured
  end
  return captured
end

local function equipmentDefinitionForSlot(value)
  local numeric = tonumber(value)
  if numeric ~= nil and EQUIPMENT_SLOT_BY_ID[numeric] ~= nil then
    return EQUIPMENT_SLOT_BY_ID[numeric]
  end
  local lookup = string.lower(string.gsub(tostring(value or ""), "[^%w]", ""))
  return EQUIPMENT_SLOT_BY_NAME[lookup]
end

local function equipmentSlotForItem(item)
  local ok, slot = safeCall("GetEquipmentSlotForItem " .. tostring(item), function()
    return Osi.GetEquipmentSlotForItem(item)
  end)
  local definition = ok and equipmentDefinitionForSlot(slot) or nil
  if definition ~= nil then
    return definition, "osi_item_slot", tostring(slot)
  end

  local ecsOk, ecsSlot = safeCall("Ext.Entity.Get Equipable " .. tostring(item), function()
    local entity = Ext.Entity.Get(item)
    local equipable = readField(entity, "Equipable")
    return readField(equipable, "Slot")
  end)
  definition = ecsOk and equipmentDefinitionForSlot(ecsSlot) or nil
  return definition, definition ~= nil and "ecs_equipable_slot" or "unresolved", tostring(ecsSlot or slot or "")
end

captureEquipment = function(character, inventorySnapshot)
  local equipment = {
    schema_version = 2,
    captured_at = tostring(Ext.Timer.MonotonicTime()),
    source = "canonical_equipment_slots",
    items = {},
    slots = {},
    weapons = {},
    armor = {},
    clothing = {},
    other = {},
    probe = {
      character_guid = tostring(character or ""),
      character_name = translatedName(character),
      query_slots = 0,
      query_hits = 0,
      inventory_equipped_candidates = 0,
      inventory_recoveries = 0,
      unresolved_slots = 0,
      item_count = 0
    }
  }
  if not looksLikeEntityGuid(character) then
    equipment.probe.error = "invalid_character_guid"
    equipment.source = "capture_error"
    return equipment
  end
  local seen = {}

  local function addItem(item, definition, source, rawSlot)
    local captured = captureItem(item, definition and definition.name or tostring(rawSlot or ""))
    if captured == nil or seen[captured.guid] == true then
      return false
    end
    seen[captured.guid] = true
    definition = definition or equipmentDefinitionForSlot(captured.slot)
    local category = definition and definition.category or "other"
    captured.slot = definition and definition.name or (captured.slot ~= "" and captured.slot or "Unknown Slot")
    captured.slot_key = definition and definition.key or "Unknown"
    captured.slot_id = definition and definition.id or -1
    captured.category = category
    captured.equipment_source = tostring(source or "")
    captured.raw_slot = tostring(rawSlot or "")
    captured.is_equipped = true
    table.insert(equipment.items, captured)
    table.insert(equipment[category], captured)
    table.insert(equipment.slots, {
      slot_id = captured.slot_id,
      slot_key = captured.slot_key,
      slot_name = captured.slot,
      category = category,
      item = captured
    })
    return true
  end

  -- Query only the exact names defined by BG3's EQUIPMENTSLOTNAME contract.
  for _, definition in ipairs(EQUIPMENT_SLOT_DEFINITIONS) do
    if definition.query ~= nil then
      equipment.probe.query_slots = equipment.probe.query_slots + 1
      local ok, item = safeCall("GetEquippedItem " .. definition.query .. " " .. tostring(character), function()
        return Osi.GetEquippedItem(character, definition.query)
      end)
      if ok and isGuid(item) and addItem(item, definition, "osi_get_equipped_item", definition.query) then
        equipment.probe.query_hits = equipment.probe.query_hits + 1
      end
    end
  end

  -- The synchronous ECS inventory is the exhaustive fallback for non-queryable
  -- slots and any transient GetEquippedItem miss. IsEquipped establishes state;
  -- GetEquipmentSlotForItem supplies the canonical enum slot.
  for _, item in ipairs((inventorySnapshot or {}).items or {}) do
    if item.is_equipped == true and seen[tostring(item.guid or "")] ~= true then
      equipment.probe.inventory_equipped_candidates = equipment.probe.inventory_equipped_candidates + 1
      local definition, source, rawSlot = equipmentSlotForItem(item.guid)
      if definition == nil then
        equipment.probe.unresolved_slots = equipment.probe.unresolved_slots + 1
      end
      if addItem(item.guid, definition, source, rawSlot) then
        equipment.probe.inventory_recoveries = equipment.probe.inventory_recoveries + 1
      end
    end
  end

  equipment.probe.item_count = #equipment.items
  State.LastEquipmentCounts = State.LastEquipmentCounts or {}
  local previousCount = State.LastEquipmentCounts[tostring(character)]
  if previousCount ~= #equipment.items then
    State.LastEquipmentCounts[tostring(character)] = #equipment.items
    log("equipment snapshot " .. tostring(character)
      .. " items=" .. tostring(#equipment.items)
      .. " direct=" .. tostring(equipment.probe.query_hits)
      .. " recovered=" .. tostring(equipment.probe.inventory_recoveries)
      .. " unresolved=" .. tostring(equipment.probe.unresolved_slots))
  end
  return equipment
end

function State.CaptureEquipment(character, inventorySnapshot)
  local resolved, resolution = resolveEquipmentCharacter(character)
  local equipment = captureEquipment(resolved, inventorySnapshot)
  equipment.probe.resolution = resolution
  equipment.probe.requested_character = tostring(character or "")
  return equipment
end

local fixedStringValue
local shouldRefreshHeartbeatCache

local function classEntryExists(entries, id)
  for _, entry in ipairs(entries) do
    if tostring(entry.id or "") == tostring(id or "") then
      return true
    end
  end
  return false
end

local function staticDataName(resourceId, managers)
  if resourceId == "" or Ext == nil or Ext.StaticData == nil or Ext.StaticData.Get == nil then
    return "", ""
  end
  for _, manager in ipairs(managers) do
    local ok, data = pcall(function()
      return Ext.StaticData.Get(resourceId, manager)
    end)
    if ok and data ~= nil then
      local name = resolveTranslatedValue(firstField(data, {"DisplayName", "Name", "NameKey", "Title"}))
      if name == "" then
        name = fixedStringValue(firstField(data, {"Name", "Title"}))
      end
      if string.find(name, "TranslatedString", 1, true) ~= nil
        or string.find(name, "00000000-0000-0000-0000-000000000000", 1, true) ~= nil then
        name = ""
      end
      return name, manager
    end
  end
  return "", ""
end

local function appendClassCandidate(result, raw, kind, source)
  local id = fixedStringValue(raw)
  if id == "" or string.len(id) < 3 then
    return
  end
  local bucketName = kind == "subclass" and "subclasses" or "classes"
  if classEntryExists(result[bucketName], id) then
    return
  end
  local name, manager = staticDataName(id, {"ClassDescription", "Progression"})
  if name == "" then
    result.probe.unresolved = result.probe.unresolved or {}
    table.insert(result.probe.unresolved, {id = id, kind = kind, source = source})
    return
  end
  table.insert(result[bucketName], {
    id = id,
    name = name,
    manager = manager,
    source = source
  })
end

local function scanClassValue(result, value, path, depth)
  if depth > 3 or value == nil then
    return
  end
  local pathLower = string.lower(tostring(path or ""))
  if type(value) == "string" or type(value) == "number" then
    if string.find(pathLower, "subclass", 1, true) then
      appendClassCandidate(result, value, "subclass", path)
    elseif string.find(pathLower, "class", 1, true) or string.find(pathLower, "progression", 1, true) then
      appendClassCandidate(result, value, "class", path)
    end
    return
  end
  pcall(function()
    for key, child in pairs(value) do
      local childPath = tostring(path or "") .. "." .. tostring(key)
      local childLower = string.lower(childPath)
      if string.find(childLower, "class", 1, true) or string.find(childLower, "progression", 1, true) then
        scanClassValue(result, child, childPath, depth + 1)
      elseif depth < 2 and (type(child) == "table" or type(child) == "userdata") then
        scanClassValue(result, child, childPath, depth + 1)
      end
    end
  end)
end

local function captureClassInfo(character)
  local result = {
    classes = {},
    subclasses = {},
    probe = {
      source = "Ext.Entity class/progression components",
      components = {}
    }
  }
  local ok, entity = safeCall("Ext.Entity.Get class info " .. tostring(character), function()
    return Ext.Entity.Get(character)
  end)
  if not ok or entity == nil then
    result.probe.error = "entity_unavailable"
    return result
  end
  for _, componentName in ipairs({"Classes", "Class", "ClassInfo", "Progression", "ProgressionMeta", "ProgressionContainer", "LevelUp"}) do
    local component = readField(entity, componentName)
    if component == nil then
      local componentOk, fetched = pcall(function()
        return entity:GetComponent(componentName)
      end)
      if componentOk then
        component = fetched
      end
    end
    if component ~= nil then
      table.insert(result.probe.components, componentName)
      scanClassValue(result, component, componentName, 0)
    end
  end
  if #result.classes == 0 and #result.subclasses == 0 then
    pcall(function()
      for _, componentName in pairs(entity:GetAllComponentNames()) do
        local text = tostring(componentName)
        local lower = string.lower(text)
        if string.find(lower, "class", 1, true) or string.find(lower, "progression", 1, true) then
          table.insert(result.probe.components, text)
        end
      end
    end)
  end
  local names = {}
  for _, entry in ipairs(result.classes) do
    table.insert(names, tostring(entry.name or entry.id or ""))
  end
  if #names > 0 then
    result.display_name = table.concat(names, " / ")
  end
  return result
end

local function captureClassInfoForSnapshot(character, options)
  local shouldRefresh, reason = shouldRefreshHeartbeatCache(options, "ClassInfoPollHeartbeatInterval", 10)
  State.ClassInfoCache = State.ClassInfoCache or {}
  if shouldRefresh then
    local captured = captureClassInfo(character)
    captured.probe = type(captured.probe) == "table" and captured.probe or {}
    captured.probe.poll_reason = reason
    captured.probe.cache_used = false
    State.ClassInfoCache[character] = captured
    return captured
  end
  local cached = State.ClassInfoCache[character]
  if type(cached) == "table" then
    cached.probe = type(cached.probe) == "table" and cached.probe or {}
    cached.probe.cache_used = true
    cached.probe.skipped_reason = reason
    return cached
  end
  return captureClassInfo(character)
end

fixedStringValue = function(value)
  if value == nil then
    return ""
  end
  local text = trim(value)
  if text == "" or string.find(text, "TranslatedString", 1, true) ~= nil
    or string.find(text, "table:", 1, true) == 1 or string.find(text, "userdata:", 1, true) == 1 then
    return ""
  end
  local wrapped = string.match(text, "^[%w_]+%s*%(([^%)]+)%)$")
  if wrapped ~= nil and wrapped ~= "" and wrapped ~= "00000000-0000-0000-0000-000000000000" then
    return wrapped
  end
  if string.find(text, " (", 1, true) ~= nil then
    return ""
  end
  return text
end

local function cleanLocalizedDescription(value)
  local text = trim(value)
  text = text:gsub("<[Bb][Rr]%s*/?>", " ")
  text = text:gsub("<[^>]+>", "")
  text = text:gsub("%s+", " ")
  return trim(text)
end

local function isSpellPrototype(value)
  local text = fixedStringValue(value)
  if text == "" or Ext == nil or Ext.Stats == nil or Ext.Stats.Get == nil then
    return false
  end
  local ok, stat = pcall(function()
    return Ext.Stats.Get(text, nil, false)
  end)
  return ok and stat ~= nil and (readStatField(stat, "SpellType") ~= nil or readStatField(stat, "SpellFlags") ~= nil)
end

local copySpellStatField
local captureSpellResourceAvailability

local function spellPrototypeId(spell)
  local directSpell = fixedStringValue(spell)
  if isSpellPrototype(directSpell) then
    return directSpell
  end
  for _, field in ipairs({"Id", "SpellId", "SpellID", "Prototype", "Name"}) do
    local value = readField(spell, field)
    local direct = fixedStringValue(value)
    if isSpellPrototype(direct) then
      return direct
    end
    for _, nestedField in ipairs({"Prototype", "SpellId", "SpellID", "Id", "Name"}) do
      local nested = fixedStringValue(readField(value, nestedField))
      if isSpellPrototype(nested) then
        return nested
      end
    end
    pcall(function()
      for _, nestedValue in pairs(value) do
        local nested = fixedStringValue(nestedValue)
        if isSpellPrototype(nested) then
          direct = nested
          break
        end
      end
    end)
    if direct ~= "" and isSpellPrototype(direct) then
      return direct
    end
  end
  return ""
end

local function appendCapturedSpell(result, seen, character, spell, fallback, source)
  if #result.spells >= MAX_SPELLBOOK_ENTRIES then
    return false
  end
  local spellId = spellPrototypeId(spell)
  local spellRecord = spell
  if spellId == "" then
    spellId = spellPrototypeId(fallback)
    if spellId ~= "" then
      spellRecord = fallback
    end
  end
  if spellId == "" or seen[spellId] == true then
    return false
  end

  seen[spellId] = true
  -- Emote "spells" are roleplay animations/voice lines, not abilities.
  -- Leaving them out keeps the AI from treating "Stay Back!" or "Kneel 7"
  -- as castable spells and keeps them from crowding real spells out of the
  -- capped list.
  if (BG3AI.Config or {}).HideEmoteSpellsFromSpellbook ~= false
      and BG3AI.Emotes ~= nil and BG3AI.Emotes.IsEmoteSpell ~= nil then
    local emoteOk, isEmote = pcall(BG3AI.Emotes.IsEmoteSpell, spellId)
    if emoteOk and isEmote == true then
      return false
    end
  end
  -- BG3SX scene launchers and position spells are not abilities.
  if (BG3AI.Config or {}).HideSexSpellsFromSpellbook ~= false
      and BG3AI.SexScenes ~= nil and BG3AI.SexScenes.IsSexSpell ~= nil then
    local sexOk, isSex = pcall(BG3AI.SexScenes.IsSexSpell, spellId)
    if sexOk and isSex == true then
      return false
    end
  end
  local entry = {
    id = spellId,
    name = spellId,
    source = source or "spellbook"
  }
  local statsOk, statsEntry = pcall(function()
    return Ext.Stats.Get(spellId, nil, false)
  end)
  if statsOk and statsEntry ~= nil then
    local displayName = resolveTranslatedValue(firstStatField(statsEntry, {"DisplayName", "DisplayNameRef", "Name"}))
    if displayName ~= "" then
      entry.name = displayName
    end
    copySpellStatField(entry, "type", statsEntry, {"SpellType", "Type"}, false)
    copySpellStatField(entry, "school", statsEntry, {"SpellSchool", "School"}, false)
    copySpellStatField(entry, "level", statsEntry, {"Level", "SpellLevel"}, false)
    copySpellStatField(entry, "costs", statsEntry, {"UseCosts", "UseCosts2"}, false)
    copySpellStatField(entry, "range", statsEntry, {"Range", "TargetRadius"}, false)
    copySpellStatField(entry, "area_radius", statsEntry, {"AreaRadius"}, false)
    copySpellStatField(entry, "cooldown", statsEntry, {"Cooldown", "CooldownType"}, false)
    copySpellStatField(entry, "damage", statsEntry, {"TooltipDamageList", "SpellRoll"}, false)
  end
  local usedCharges = readField(spellRecord, "UsedCharges")
  local totalCharges = readField(spellRecord, "NumCharges")
  if usedCharges ~= nil then
    entry.used_charges = tonumber(usedCharges) or 0
  end
  if totalCharges ~= nil then
    entry.total_charges = tonumber(totalCharges) or 0
  end
  local castingAbility = fixedStringValue(readField(spellRecord, "SpellCastingAbility"))
  if castingAbility ~= "" then
    entry.casting_ability = castingAbility
  end
  if (tonumber(entry.total_charges) or 0) > 0 and (tonumber(entry.used_charges) or 0) >= (tonumber(entry.total_charges) or 0) then
    entry.available = false
    entry.unavailable_reason = "no_remaining_charges"
  else
    captureSpellResourceAvailability(character, entry)
  end
  table.insert(result.spells, entry)
  table.insert(result.skills, entry)
  return true
end

local function appendProbeText(list, value, limit)
  if value == nil or #list >= limit then
    return
  end
  local text = tostring(value)
  if text ~= "" then
    table.insert(list, text)
  end
end

local function captureSpellCollection(result, seen, character, collection, source)
  local before = #result.spells
  local probe = {source = tostring(source or "spellbook"), ipairs = false, pairs = false}

  appendCapturedSpell(result, seen, character, collection, nil, probe.source)

  local okIpairs, ipairsErr = pcall(function()
    for index, spell in ipairs(collection) do
      probe.ipairs = true
      appendCapturedSpell(result, seen, character, spell, index, probe.source)
      if #result.spells >= MAX_SPELLBOOK_ENTRIES then
        break
      end
    end
  end)
  if not okIpairs then
    probe.ipairs_error = tostring(ipairsErr)
  end

  if #result.spells < MAX_SPELLBOOK_ENTRIES then
    local okPairs, pairsErr = pcall(function()
      for key, spell in pairs(collection) do
        probe.pairs = true
        appendCapturedSpell(result, seen, character, spell, key, probe.source)
        if #result.spells >= MAX_SPELLBOOK_ENTRIES then
          break
        end
      end
    end)
    if not okPairs then
      probe.pairs_error = tostring(pairsErr)
    end
  end

  probe.added = #result.spells - before
  return probe
end

copySpellStatField = function(entry, outputKey, statsEntry, fields, translated)
  local value = firstStatField(statsEntry, fields)
  if translated then
    value = cleanLocalizedDescription(resolveTranslatedValue(value))
  elseif value ~= nil then
    value = fixedStringValue(value)
  end
  if value ~= nil and trim(value) ~= "" then
    entry[outputKey] = value
  end
end

captureSpellResourceAvailability = function(character, entry)
  entry.available = true
  entry.resource_availability = {}
  local costs = trim(entry.costs or "")
  if costs == "" then
    return
  end
  local inCombat = boolCall("IsInCombat spell resource " .. tostring(character), function()
    return Osi.IsInCombat(character)
  end)
  for cost in string.gmatch(costs, "[^;]+") do
    local parts = {}
    for part in string.gmatch(cost, "[^:]+") do
      table.insert(parts, trim(part))
    end
    local resourceName = tostring(parts[1] or "")
    local required = tonumber(parts[2]) or 0
    local resourceLevel = tonumber(parts[3]) or 0
    if resourceName ~= "" and required > 0 then
      local maximumLevel = resourceName == "SpellSlot" and (tonumber(parts[4]) or resourceLevel) or resourceLevel
      local known = false
      local remaining = 0
      local availableLevel = nil
      for level = resourceLevel, math.max(resourceLevel, maximumLevel) do
        local ok, value = safeCall("GetActionResourceValuePersonal " .. resourceName, function()
          return Osi.GetActionResourceValuePersonal(character, resourceName, level)
        end)
        if ok and tonumber(value) ~= nil then
          known = true
          remaining = math.max(remaining, tonumber(value) or 0)
          if (tonumber(value) or 0) >= required and availableLevel == nil then
            availableLevel = level
          end
        end
      end
      local detail = {
        resource = resourceName,
        required = required,
        level = resourceLevel,
        maximum_level = maximumLevel,
        known = known
      }
      if detail.known then
        detail.remaining = remaining
        detail.available_level = availableLevel
        if availableLevel == nil then
          if not inCombat and isActionEconomyResource(resourceName) then
            detail.available = true
            detail.ignored_outside_combat = true
          else
            detail.available = false
            entry.available = false
            entry.unavailable_reason = "insufficient_" .. resourceName
          end
        else
          detail.available = true
        end
      end
      table.insert(entry.resource_availability, detail)
    end
  end
end

local function captureSpellbook(character)
  local result = {
    spells = {},
    skills = {},
    probe = {
      spellbook_available = false,
      source = "Ext.Entity.SpellBook"
    }
  }
  local ok, entity = safeCall("Ext.Entity.Get spellbook " .. tostring(character), function()
    return Ext.Entity.Get(character)
  end)
  if not ok or entity == nil then
    result.probe.error = "entity_unavailable"
    return result
  end
  local spellbook = readField(entity, "SpellBook")
  if spellbook == nil then
    local componentOk, component = pcall(function()
      return entity:GetComponent("SpellBook")
    end)
    if componentOk then
      spellbook = component
    end
  end
  if spellbook == nil then
    result.probe.error = "spellbook_component_missing"
    result.probe.component_names = {}
    pcall(function()
      for _, componentName in pairs(entity:GetAllComponentNames()) do
        if string.find(tostring(componentName), "Spell", 1, true) ~= nil then
          appendProbeText(result.probe.component_names, componentName, 12)
        end
      end
    end)
    return result
  end
  result.probe.spellbook_available = true
  result.probe.collections = {}
  local seen = {}

  for _, field in ipairs({"Spells", "Skills", "SpellContainer", "AddedSpells", "LearnedSpells", "AlwaysPreparedSpells"}) do
    if #result.spells >= MAX_SPELLBOOK_ENTRIES then
      break
    end
    local collection = readField(spellbook, field)
    if collection ~= nil then
      table.insert(result.probe.collections, captureSpellCollection(result, seen, character, collection, "SpellBook." .. field))
    end
  end

  if #result.spells == 0 then
    local okFields, fieldsErr = pcall(function()
      for field, value in pairs(spellbook) do
        if #result.spells >= MAX_SPELLBOOK_ENTRIES then
          break
        end
        table.insert(result.probe.collections, captureSpellCollection(result, seen, character, value, "SpellBook." .. tostring(field)))
      end
    end)
    if not okFields then
      result.probe.component_pairs_error = tostring(fieldsErr)
    end
  end

  result.probe.spell_count = #result.spells
  if #result.spells == 0 then
    result.probe.error = "spellbook_empty"
  end
  return result
end

local function captureOptions(options)
  return type(options) == "table" and options or {}
end

local function captureReason(options)
  return tostring((options or {}).reason or "snapshot")
end

local function heartbeatSequence(options)
  return tonumber((options or {}).heartbeat_sequence) or tonumber((BG3AI.NearbyCharacters or {}).HeartbeatSequence) or 0
end

shouldRefreshHeartbeatCache = function(options, configKey, defaultInterval)
  local reason = captureReason(options)
  if (options or {}).refresh_expensive == false then
    return false, reason .. "_cached"
  end
  if reason ~= "heartbeat" then
    return true, reason
  end
  local config = BG3AI.Config or {}
  local interval = math.max(1, tonumber(config[configKey]) or defaultInterval or 1)
  local sequence = heartbeatSequence(options)
  return sequence <= 1 or (sequence % interval) == 0, reason
end

local function shallowCopy(value)
  local copy = {}
  if type(value) == "table" then
    for key, item in pairs(value) do
      copy[key] = item
    end
  end
  return copy
end

local function shouldCaptureSpellbookForSnapshot(character, options)
  local config = BG3AI.Config or {}
  local mode = tostring(config.SpellPollMode or "every_n_heartbeats")
  local reason = captureReason(options)
  if (options or {}).refresh_expensive == false then
    return false, reason .. "_cached"
  end
  if mode == "disabled" then
    return false, reason
  end
  if reason == "dialogue" or reason == "manual" or reason == "manual_speech" or reason == "base_game_dialogue" then
    return config.SpellPollOnDialogue == true, reason
  end
  if reason == "event" or reason == "events" then
    return config.SpellPollOnEvents == true, reason
  end
  if reason == "heartbeat" then
    if mode == "every_heartbeat" then
      return true, reason
    end
    if mode == "every_n_heartbeats" then
      local interval = math.max(1, tonumber(config.SpellPollHeartbeatInterval) or 3)
      local sequence = heartbeatSequence(options)
      return sequence <= 1 or (sequence % interval) == 0, reason
    end
    return false, reason
  end
  return mode == "every_heartbeat", reason
end

local function cachedSpellbookResult(character, reason)
  State.AbilityCache = State.AbilityCache or {}
  local cached = State.AbilityCache[character]
  if type(cached) == "table" then
    cached.probe = type(cached.probe) == "table" and cached.probe or {}
    cached.probe.cache_used = true
    cached.probe.skipped_reason = reason
    return cached
  end
  return {
    spells = {},
    skills = {},
    probe = {
      spellbook_available = false,
      skipped = true,
      skipped_reason = reason,
      error = "spell_poll_skipped_no_cache"
    }
  }
end

local function captureSpellbookForSnapshot(character, options)
  local shouldCapture, reason = shouldCaptureSpellbookForSnapshot(character, options)
  if shouldCapture then
    local captured = captureSpellbook(character)
    captured.probe = type(captured.probe) == "table" and captured.probe or {}
    captured.probe.poll_reason = reason
    captured.probe.cache_used = false
    State.AbilityCache = State.AbilityCache or {}
    State.AbilityCache[character] = captured
    return captured
  end
  return cachedSpellbookResult(character, reason)
end

function State.CaptureAbilities(character)
  return captureSpellbook(tostring(character or ""))
end

-- In-game name of a spell ("Kneel 9: Hand on Heart"), "" if unknown. Same
-- lookup the spellbook capture uses; EmoteService relies on it.
function State.SpellDisplayName(spellId)
  local ok, statsEntry = pcall(function()
    return Ext.Stats.Get(tostring(spellId or ""), nil, false)
  end)
  if not ok or statsEntry == nil then
    return ""
  end
  return resolveTranslatedValue(firstStatField(statsEntry, {"DisplayName", "DisplayNameRef", "Name"}))
end

function State.ResolveAvailableAbility(character, query)
  query = type(query) == "table" and query or {}
  local wanted = trim(query.spell_id or query.spell or query.skill_id or query.skill or "")
  if wanted == "" then
    return nil, nil, "missing_spell_or_skill"
  end
  local wantedLower = string.lower(wanted)
  local captured = captureSpellbook(tostring(character or ""))
  for _, entry in ipairs(captured.spells or {}) do
    if string.lower(trim(entry.id or "")) == wantedLower or string.lower(trim(entry.name or "")) == wantedLower then
      local totalCharges = tonumber(entry.total_charges) or 0
      local usedCharges = tonumber(entry.used_charges) or 0
      if totalCharges > 0 and usedCharges >= totalCharges then
        return nil, entry, "spell_or_skill_has_no_remaining_charges"
      end
      if entry.available == false then
        return nil, entry, tostring(entry.unavailable_reason or "spell_or_skill_resources_unavailable")
      end
      return tostring(entry.id or ""), entry, "spellbook"
    end
  end
  return nil, nil, "spell_or_skill_not_in_current_spellbook"
end

local function entityFromReference(reference)
  if Ext == nil or Ext.Entity == nil or Ext.Entity.Get == nil or reference == nil then
    return nil
  end
  local ok, entity = pcall(function()
    return Ext.Entity.Get(reference)
  end)
  return ok and entity or nil
end

local function entityUuid(entity)
  if entity == nil then
    return ""
  end
  local uuidComponent = readField(entity, "Uuid")
  return trim(firstField(uuidComponent, {"EntityUuid", "Uuid", "UUID"}))
end

local function referenceUuid(reference)
  local entity = entityFromReference(reference)
  local guid = entityUuid(entity)
  if guid ~= "" then
    return guid, entity
  end
  local text = trim(reference)
  if text ~= "" and string.find(text, " (", 1, true) == nil and string.find(text, "EntityHandle", 1, true) == nil then
    return text, entityFromReference(text)
  end
  return "", entity
end

captureInventoryEcs = function(character)
  local probe = {source = "Ext.Entity.InventoryContainer", available = false, inventories = 0, items = 0}
  local holderEntity = entityFromReference(character)
  local owner = readField(holderEntity, "InventoryOwner")
  if owner == nil then
    probe.error = "inventory_owner_component_missing"
    return nil, probe
  end
  local inventoryReferences = {}
  local seenInventories = {}
  local function addInventory(reference)
    if reference == nil then
      return
    end
    local key = trim(reference)
    if key ~= "" and seenInventories[key] ~= true then
      seenInventories[key] = true
      table.insert(inventoryReferences, reference)
    end
  end
  addInventory(readField(owner, "PrimaryInventory"))
  pcall(function()
    for key, value in pairs(readField(owner, "Inventories") or {}) do
      addInventory(value)
      if type(key) ~= "number" then
        addInventory(key)
      end
    end
  end)
  local items = {}
  local seenItems = {}
  for _, inventoryReference in ipairs(inventoryReferences) do
    local inventoryEntity = entityFromReference(inventoryReference)
    local container = readField(inventoryEntity, "InventoryContainer")
    if container ~= nil then
      probe.available = true
      probe.inventories = probe.inventories + 1
      pcall(function()
        for _, slotData in pairs(readField(container, "Items") or {}) do
          local itemReference = readField(slotData, "Item") or slotData
          -- Inventory items may themselves be bags/containers. Queue every
          -- item reference for a component check; seenInventories prevents
          -- cycles and ordinary non-container items are skipped cheaply.
          addInventory(itemReference)
          local guid = referenceUuid(itemReference)
          if guid ~= "" and seenItems[guid] ~= true then
            seenItems[guid] = true
            local captured = captureItem(guid, "")
            if captured ~= nil then
              captured.is_in_inventory = true
              table.insert(items, captured)
              probe.items = probe.items + 1
            end
          end
          if #items >= MAX_INVENTORY_ITEMS then
            break
          end
        end
      end)
    end
    if #items >= MAX_INVENTORY_ITEMS then
      break
    end
  end
  if not probe.available then
    probe.error = "inventory_container_component_missing"
    return nil, probe
  end
  return {
    holder = tostring(character),
    items = items,
    pending = false,
    source = probe.source,
    captured_at = tostring(Ext.Timer.MonotonicTime())
  }, probe
end

function State.RefreshInventory(character)
  character = tostring(character or "")
  if not isGuid(character) then
    return nil, {error = "invalid_character"}
  end
  local snapshot, probe = captureInventoryEcs(character)
  State.InventoryProbes = State.InventoryProbes or {}
  State.InventoryProbes[character] = probe
  if snapshot ~= nil then
    State.InventoryCache = State.InventoryCache or {}
    State.InventoryCache[character] = snapshot
    return snapshot, probe
  end
  State.RequestInventory(character)
  return (State.InventoryCache or {})[character], probe
end

local function inventoryForSnapshot(character, options)
  State.InventoryProbes = State.InventoryProbes or {}
  State.InventoryCache = State.InventoryCache or {}
  local shouldRefresh, reason = shouldRefreshHeartbeatCache(options, "InventoryPollHeartbeatInterval", 3)
  if shouldRefresh or State.InventoryCache[character] == nil then
    local _, probe = State.RefreshInventory(character)
    local snapshot = State.InventoryCache[character]
    if snapshot == nil then
      snapshot = {
        holder = character,
        items = {},
        pending = true
      }
    end
    return snapshot, probe
  end
  local probe = shallowCopy(State.InventoryProbes[character] or {})
  probe.cache_used = true
  probe.skipped_reason = reason
  return State.InventoryCache[character], probe
end

local function entityIsWorldObject(entity, guid)
  if entity == nil or readField(entity, "ServerCharacter") ~= nil then
    return false
  end
  if readField(entity, "ServerItem") ~= nil or readField(entity, "IsItem") ~= nil or readField(entity, "UseAction") ~= nil then
    return true
  end
  if guid ~= "" then
    local ok, value = pcall(function()
      return Osi.IsItem(guid)
    end)
    return ok and (value == true or tonumber(value) == 1)
  end
  return false
end

local function discoverVisibleWorldObjects(character)
  local probe = {
    source = "ecs_viewshed",
    visible_references = 0,
    item_references = 0,
    cached = 0,
    viewshed_available = false,
    tile_query_available = Ext ~= nil and Ext.Level ~= nil and Ext.Level.GetEntitiesOnTile ~= nil
  }
  local actorEntity = entityFromReference(character)
  if actorEntity == nil then
    probe.error = "actor_entity_unavailable"
    return probe
  end
  local references = {}
  local seenReferences = {}
  local function appendReference(reference)
    if reference == nil or type(reference) == "boolean" then
      return
    end
    local key = trim(reference)
    if key == "" or seenReferences[key] == true then
      return
    end
    seenReferences[key] = true
    table.insert(references, reference)
  end
  local function appendCollection(collection)
    if collection == nil then
      return
    end
    pcall(function()
      for key, value in pairs(collection) do
        appendReference(value)
        if type(key) ~= "number" then
          appendReference(key)
        end
      end
    end)
  end

  local sight = readField(actorEntity, "SightEntityViewshed")
  if sight ~= nil then
    probe.viewshed_available = true
    appendCollection(readField(sight, "Viewshed"))
  end
  local serverSight = readField(actorEntity, "ServerViewshedParticipant")
  if serverSight ~= nil then
    probe.viewshed_available = true
    appendCollection(readField(serverSight, "CanSee"))
  end

  -- Supplement the viewshed with the actor's immediate nav tiles. This catches
  -- close buttons, consoles, doors, and ground items that are usable but not
  -- represented in the sight set on a particular extender build.
  if probe.tile_query_available then
    local position = capturePosition(character)
    for _, dx in ipairs({-3.0, 0.0, 3.0}) do
      for _, dz in ipairs({-3.0, 0.0, 3.0}) do
        local ok, entities = pcall(function()
          return Ext.Level.GetEntitiesOnTile({position.x + dx, position.y, position.z + dz})
        end)
        if ok then
          appendCollection(entities)
        end
      end
    end
  end

  probe.visible_references = #references
  State.WorldObjects = State.WorldObjects or {}
  local radius = tonumber((BG3AI.Config or {}).NearbyRadius) or 25.0
  for _, reference in ipairs(references) do
    local guid, entity = referenceUuid(reference)
    if guid ~= "" and guid ~= tostring(character) and entityIsWorldObject(entity, guid) then
      probe.item_references = probe.item_references + 1
      local captured = State.DescribeObject(guid, "ecs_viewshed")
      if captured ~= nil and tostring(captured.inventory_owner or "") == "" then
        local distance = numberCall("GetDistanceTo visible object " .. guid, function()
          return Osi.GetDistanceTo(character, guid)
        end, nil)
        if distance ~= nil and distance <= radius + 0.25 then
          captured.distance = distance
          captured.last_seen_at = tostring(Ext.Timer.MonotonicTime())
          State.WorldObjects[guid] = captured
          probe.cached = probe.cached + 1
        end
      end
    end
  end
  return probe
end

function State.CaptureNearbyObjects(character, refreshDiscovery)
  local output = {}
  if not isGuid(character) then
    return output
  end
  State.WorldObjectProbes = State.WorldObjectProbes or {}
  if refreshDiscovery ~= false then
    State.WorldObjectProbes[tostring(character)] = discoverVisibleWorldObjects(character)
  else
    local probe = shallowCopy(State.WorldObjectProbes[tostring(character)] or {})
    probe.cache_used = true
    probe.skipped_reason = "heartbeat"
    State.WorldObjectProbes[tostring(character)] = probe
  end
  local radius = tonumber((BG3AI.Config or {}).NearbyRadius) or 25.0
  State.WorldObjects = State.WorldObjects or {}
  for guid, entry in pairs(State.WorldObjects) do
    if isGuid(guid) and type(entry) == "table" then
      local distance = numberCall("GetDistanceTo object " .. tostring(guid), function()
        return Osi.GetDistanceTo(character, guid)
      end, nil)
      if distance ~= nil and distance <= radius + 0.25 then
        local current = State.DescribeObject(guid, entry.source or "world_cache") or entry
        current.distance = distance
        table.insert(output, current)
        if #output >= MAX_NEARBY_OBJECTS then
          break
        end
      end
    end
  end
  table.sort(output, function(left, right)
    return (tonumber(left.distance) or 0.0) < (tonumber(right.distance) or 0.0)
  end)
  return output
end

function State.RequestInventory(character)
  character = tostring(character or "")
  if not isGuid(character) then
    return false, "invalid_character"
  end
  State.InventoryCache = State.InventoryCache or {}
  if State.InventoryInFlight ~= nil then
    State.InventoryQueue = State.InventoryQueue or {}
    if State.InventoryQueue[character] ~= true then
      State.InventoryQueue[character] = true
      table.insert(State.InventoryQueue, character)
    end
    return false, "inventory_iteration_in_flight"
  end
  State.InventoryInFlight = {
    holder = character,
    items = {},
    seen = {}
  }
  local ok, err = safeCall("IterateInventory " .. character, function()
    return Osi.IterateInventory(character, INVENTORY_ITERATION_EVENT, INVENTORY_COMPLETION_EVENT)
  end)
  if not ok then
    State.InventoryInFlight = nil
    return false, tostring(err or "iterate_failed")
  end
  return true, "started"
end

local function finishInventoryIteration()
  local iteration = State.InventoryInFlight
  State.InventoryInFlight = nil
  if iteration == nil then
    return
  end
  State.InventoryCache = State.InventoryCache or {}
  State.InventoryCache[iteration.holder] = {
    holder = iteration.holder,
    items = iteration.items,
    captured_at = tostring(Ext.Timer.MonotonicTime()),
    pending = false
  }
  State.InventoryQueue = State.InventoryQueue or {}
  local nextHolder = table.remove(State.InventoryQueue, 1)
  if nextHolder ~= nil then
    State.InventoryQueue[nextHolder] = nil
    Ext.Timer.WaitForRealtime(1, function()
      State.RequestInventory(nextHolder)
    end)
  end
end

function State.SetLevelName(levelName)
  State.CurrentLevelName = tostring(levelName or "")
end

function State.NoteEnteredTrigger(character, trigger)
  local name = translatedName(trigger)
  if name == "" or string.find(name, "00000000-", 1, true) then
    return
  end
  State.NamedLocations = State.NamedLocations or {}
  State.NamedLocations[tostring(character)] = name
  log("named location " .. tostring(character) .. " -> " .. name)
end

-- Every Osiris combat event (StatusApplied/StatusRemoved fire constantly in
-- 5e combat, even for routine per-turn bookkeeping) triggers a full,
-- ~15-Osiris-call character snapshot for its source and target. On top of
-- that, the debounced bridge write (Reporter.ScheduleWriteBatch, ~75ms) and
-- the nearby-roll-call ("who's around this event") each independently
-- re-capture every combat participant from scratch, with no awareness that
-- another call site captured the same character a few milliseconds earlier.
-- During a busy fight this adds up to thousands of redundant full captures
-- of the same 3-6 characters within the same instant, which is the direct
-- cause of the "the mod is calling so many times" stutter. This short-lived
-- cache lets any capture within EventSnapshotCacheWindowMs of a previous one
-- for the same character reuse it instead of recomputing everything. Only
-- call sites that need a guaranteed-fresh read (see options.force_fresh)
-- bypass it.
local function cachedEventSnapshot(character, options)
  if (options or {}).force_fresh == true then
    return nil
  end
  if captureReason(options) == "heartbeat" then
    return nil
  end
  local windowMs = tonumber((BG3AI.Config or {}).EventSnapshotCacheWindowMs)
  if windowMs == nil or windowMs <= 0 then
    return nil
  end
  State.EventSnapshotCache = State.EventSnapshotCache or {}
  local entry = State.EventSnapshotCache[character]
  if type(entry) ~= "table" or type(entry.snapshot) ~= "table" then
    return nil
  end
  local now = tonumber(Ext.Timer.MonotonicTime()) or 0
  if now - (tonumber(entry.capturedAtMs) or 0) > windowMs then
    return nil
  end
  return entry.snapshot
end

local function storeEventSnapshot(character, snapshot)
  State.EventSnapshotCache = State.EventSnapshotCache or {}
  State.EventSnapshotCache[character] = {
    snapshot = snapshot,
    capturedAtMs = tonumber(Ext.Timer.MonotonicTime()) or 0
  }
end

function State.Capture(character, options)
  if not isGuid(character) then
    return nil
  end
  options = captureOptions(options)
  character = tostring(character)
  if not isCharacterGuid(character) then
    return nil
  end
  local cached = cachedEventSnapshot(character, options)
  if cached ~= nil then
    return cached
  end
  local position = capturePosition(character)
  local dead = boolCall("IsDead " .. character, function()
    return Osi.IsDead(character)
  end)
  local sleeping = hasStatus(character, "SLEEPING") or hasStatus(character, "SLEEP")
  local knockedOut = hasStatus(character, "KNOCKED_OUT") or State.IsDowned(character)
  local paralyzed = hasStatus(character, "PARALYZED") or hasStatus(character, "PARALYSED")
  local stunned = hasStatus(character, "STUNNED")
  local silenced = hasStatus(character, "SILENCED")
  local matchedStatuses = captureConfiguredStatuses(character)
  local cannotPerceive = matchedStatusHasConfiguredPrefix(matchedStatuses, "CannotPerceiveStatusPrefixes")
  local cannotReact = matchedStatusHasConfiguredPrefix(matchedStatuses, "CannotReactStatusPrefixes")
  local stats = {}
  for shortName, osiName in pairs(ABILITIES) do
    stats[shortName] = numberCall("GetAbility " .. osiName .. " " .. character, function()
      return Osi.GetAbility(character, osiName)
    end, 0)
  end
  stats.level = numberCall("GetLevel " .. character, function()
    return Osi.GetLevel(character)
  end, 0)
  stats.hp = numberCall("GetHitpoints " .. character, function()
    return Osi.GetHitpoints(character)
  end, 0)
  stats.max_hp = numberCall("GetMaxHitpoints " .. character, function()
    return Osi.GetMaxHitpoints(character)
  end, 0)
  stats.hp_percent = numberCall("GetHitpointsPercentage " .. character, function()
    return Osi.GetHitpointsPercentage(character)
  end, 0.0)
  local inventorySnapshot, inventoryProbe = inventoryForSnapshot(character, options)
  local equipmentSnapshot = captureEquipment(character, inventorySnapshot)
  local actionSkills = captureSpellbookForSnapshot(character, options)
  local refreshWorldObjects = shouldRefreshHeartbeatCache(options, "WorldObjectPollHeartbeatInterval", 3)
  local nearbyObjects = State.CaptureNearbyObjects(character, refreshWorldObjects)
  local classInfo = captureClassInfoForSnapshot(character, options)
  local hasTavApproval, tavApproval, approvalTavGuid = tavApprovalState(character)
  local canLevelUp = false
  local availableLevel = nil
  pcall(function()
    local entity = Ext.Entity.Get(character)
    canLevelUp = entity ~= nil and readField(entity, "CanLevelUp") ~= nil
    local available = readField(entity, "AvailableLevel")
    availableLevel = available and tonumber(readField(available, "Level")) or nil
  end)

  local combatGuid = ""
  local combatOk, combatValue = safeCall("CombatGetGuidFor " .. character, function()
    return Osi.CombatGetGuidFor(character)
  end)
  if combatOk and combatValue ~= nil then
    combatGuid = tostring(combatValue)
    if combatGuid == tostring((BG3AI.Config or {}).NullGuid or "") then
      combatGuid = ""
    end
  end

  local result = {
    guid = character,
    is_character = true,
    entity_type = "character",
    name = translatedName(character),
    display_name = translatedName(character),
    position = position,
    location = captureLocation(character, position),
    stats = stats,
    class_info = classInfo,
    equipment = equipmentSnapshot,
    equipment_probe = equipmentSnapshot.probe,
    inventory = inventorySnapshot,
    inventory_probe = inventoryProbe,
    skills = actionSkills,
    spells = actionSkills.spells or {},
    nearby_objects = nearbyObjects,
    nearby_object_probe = (State.WorldObjectProbes or {})[character] or {},
    statuses = matchedStatuses,
    state = {
      dead = dead,
      sleeping = sleeping,
      knocked_out = knockedOut,
      paralyzed = paralyzed,
      stunned = stunned,
      silenced = silenced,
      statuses = matchedStatuses,
      matched_statuses = matchedStatuses,
      cannot_perceive = cannotPerceive,
      cannot_react = cannotReact,
      combat_guid = combatGuid,
      in_combat = boolCall("IsInCombat " .. character, function()
        return Osi.IsInCombat(character)
      end),
      can_level_up = canLevelUp,
      available_level = availableLevel,
      is_party_member = boolCall("IsPartyMember " .. character, function()
        return Osi.IsPartyMember(character, 1)
      end),
      is_party_follower = boolCall("IsPartyFollower " .. character, function()
        return Osi.IsPartyFollower(character)
      end),
      has_tav_approval = hasTavApproval,
      tav_approval = tavApproval,
      approval_tav_guid = approvalTavGuid,
      can_think = not dead and not sleeping and not knockedOut and not cannotPerceive,
      can_speak = not dead and not sleeping and not knockedOut and not paralyzed and not stunned and not silenced and not cannotPerceive and not cannotReact
    }
  }
  storeEventSnapshot(character, result)
  return result
end

local function registerEvent(name, arity, callback)
  local ok, err = pcall(function()
    Ext.Osiris.RegisterListener(name, arity, "after", callback)
  end)
  if not ok then
    log("failed to register " .. name .. ": " .. tostring(err))
  end
end

registerEvent("LevelLoaded", 1, function(levelName)
  State.SetLevelName(levelName)
end)
registerEvent("LevelGameplayStarted", 2, function(levelName)
  State.SetLevelName(levelName)
end)
registerEvent("EnteredTrigger", 2, function(character, trigger)
  State.NoteEnteredTrigger(character, trigger)
end)
registerEvent("EntityEvent", 2, function(object, eventName)
  if eventName == INVENTORY_ITERATION_EVENT and State.InventoryInFlight ~= nil and isGuid(object) then
    local guid = tostring(object)
    if State.InventoryInFlight.seen[guid] ~= true then
      State.InventoryInFlight.seen[guid] = true
      local captured = State.DescribeObject(guid, "inventory")
      if captured ~= nil then
        table.insert(State.InventoryInFlight.items, captured)
      end
      if #State.InventoryInFlight.items >= MAX_INVENTORY_ITEMS then
        finishInventoryIteration()
      end
    end
  elseif eventName == INVENTORY_COMPLETION_EVENT then
    finishInventoryIteration()
  end
end)

Ext.Events.SessionLoaded:Subscribe(function()
  State.NamedLocations = {}
  State.InventoryCache = {}
  State.InventoryQueue = {}
  State.InventoryInFlight = nil
  State.InventoryProbes = {}
  State.AbilityCache = {}
  State.ClassInfoCache = {}
  State.UnsupportedStatFields = {}
  State.WorldObjects = {}
  State.WorldObjectProbes = {}
  State.LastEquipmentCounts = {}
  State.EventSnapshotCache = {}
end)

Ext.RegisterConsoleCommand("bg3ai_equipment_debug", function(cmd, character)
  local requested = tostring(character or "")
  local resolution
  character, resolution = resolveEquipmentCharacter(requested)
  if not looksLikeEntityGuid(character) then
    _P("[BG3AI][EquipmentDebug] requested=" .. requested
      .. " resolution=unresolved; pass an exact nearby display name or GUID")
    return
  end
  local inventory = State.RefreshInventory(character)
  local equipment = captureEquipment(character, inventory)
  equipment.probe.resolution = resolution
  equipment.probe.requested_character = requested
  _P("[BG3AI][EquipmentDebug] requested=" .. requested .. " character=" .. character
    .. " name=" .. translatedName(character) .. " resolution=" .. resolution
    .. " equipment=" .. Ext.Json.Stringify(equipment))
end)

Ext.RegisterConsoleCommand("bg3ai_class_debug", function(cmd, character)
  character = tostring(character or "")
  if not isGuid(character) and BG3AI.NearbyCharacters ~= nil and BG3AI.NearbyCharacters.ResolveGuidByDisplayName ~= nil then
    character = tostring(BG3AI.NearbyCharacters.ResolveGuidByDisplayName(character) or "")
  end
  if not isGuid(character) then
    _P("[BG3AI][ClassDebug] character not resolved; pass an exact nearby display name or GUID")
    return
  end
  _P("[BG3AI][ClassDebug] character=" .. character .. " name=" .. translatedName(character)
    .. " class_info=" .. Ext.Json.Stringify(captureClassInfo(character)))
end)

log("registered authoritative character-state capture")
