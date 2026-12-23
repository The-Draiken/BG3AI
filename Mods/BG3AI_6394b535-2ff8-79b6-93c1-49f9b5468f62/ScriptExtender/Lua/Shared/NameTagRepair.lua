BG3AI = BG3AI or {}
BG3AI.NameTagRepair = BG3AI.NameTagRepair or {}

local Repair = BG3AI.NameTagRepair

-- Some NPC names reach the game as "Alfira\nREALMS RESTORED - [2] Heads": the
-- name, then the name of a mod on a second line, and the game shows both over
-- their heads. No mod ships that text (Realms Restored Heads, Aesthetics,
-- Swaps and NPC Names were all checked), so it is put together while the game
-- runs. This puts the plain name back in the game's text table once a level
-- has loaded, and again every few minutes in case it comes back.
--
-- Only a line that is exactly the name of an installed mod is removed. A name
-- with any other extra line is left alone and listed in the report, so a real
-- two-line name is never cut.
--
-- Report: BG3AIApp/Out/name_repair_server.json and name_repair_client.json in
-- the Script Extender folder. Console: !bg3ai_fixnames runs it at once.

local SETTING_ID = "remove_mod_names_from_npc_names"
local CHECK_DELAYS_MS = {2000, 15000, 45000}
local RECHECK_EVERY_MS = 120000
local REPORT_LIMIT = 200

local isServer = false
if Ext.IsServer ~= nil then
  isServer = Ext.IsServer() == true
else
  isServer = Osi ~= nil  -- Osiris only exists on the server
end
local contextName = isServer and "server" or "client"
local modNames = nil
local modNameCount = 0
local reportedOther = {}
local recheckStarted = false
local totalRepaired = 0

local function log(message)
  _P("[BG3AI][Names][" .. contextName .. "] " .. message)
end

local function trim(value)
  return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function moduleUuid()
  local config = BG3AI.Config or {}
  return config.ModuleUUID or "6394b535-2ff8-79b6-93c1-49f9b5468f62"
end

-- On unless the MCM switch is turned off. Without MCM it stays on.
function Repair.Enabled()
  local value = nil
  pcall(function()
    if MCM ~= nil and MCM.Get ~= nil then
      value = MCM.Get(SETTING_ID)
    end
  end)
  if value == nil then
    pcall(function()
      if Mods ~= nil and Mods.BG3MCM ~= nil and Mods.BG3MCM.MCMAPI ~= nil then
        value = Mods.BG3MCM.MCMAPI:GetSettingValue(SETTING_ID, moduleUuid())
      end
    end)
  end
  return value ~= false
end

local function installedModNames()
  if modNames ~= nil then
    return modNames
  end
  local names = {}
  local count = 0
  pcall(function()
    for _, uuid in ipairs(Ext.Mod.GetLoadOrder()) do
      local okMod, mod = pcall(Ext.Mod.GetMod, uuid)
      local name = ""
      if okMod and mod ~= nil then
        pcall(function()
          name = trim(mod.Info.Name)
        end)
      end
      if name ~= "" and names[string.lower(name)] == nil then
        names[string.lower(name)] = name
        count = count + 1
      end
    end
  end)
  if count > 0 then
    modNames = names  -- the load order cannot change during a session
    modNameCount = count
  end
  return names
end

local function nameLines(text)
  local normalized = tostring(text or ""):gsub("<[Bb][Rr]%s*/?>", "\n"):gsub("\r", "\n")
  local lines = {}
  for line in string.gmatch(normalized .. "\n", "([^\n]*)\n") do
    local cleaned = trim(line)
    if cleaned ~= "" then
      table.insert(lines, cleaned)
    end
  end
  return lines
end

-- Returns "repair", plain name, removed lines   when every extra line is a mod name
--         "other", nil, extra lines             when an extra line is something else
--         nil                                   for an ordinary one-line name
local function analyse(text)
  if type(text) ~= "string" or string.find(text, "[\r\n<]") == nil then
    return nil
  end
  local lines = nameLines(text)
  if #lines < 2 then
    return nil
  end
  local mods = installedModNames()
  local removed, other = {}, {}
  for index = 2, #lines do
    if mods[string.lower(lines[index])] ~= nil then
      table.insert(removed, lines[index])
    else
      table.insert(other, lines[index])
    end
  end
  if #other > 0 then
    return "other", nil, other
  end
  return "repair", lines[1], removed
end

local function handleOf(translated)
  local handle = nil
  pcall(function()
    handle = translated.Handle.Handle
  end)
  if type(handle) == "string" and handle ~= "" then
    return handle
  end
  return nil
end

-- The text handles a character's name can come from: its DisplayName
-- component (field names differ between Script Extender versions) and, on the
-- server, what Osiris reports.
local function nameHandles(entity, guid)
  local handles = {}
  local component = nil
  pcall(function()
    component = entity.DisplayName
  end)
  if component ~= nil then
    for _, field in ipairs({"Name", "NameKey"}) do
      local value = nil
      pcall(function()
        value = component[field]
      end)
      local handle = handleOf(value)
      if handle ~= nil then
        handles[handle] = field
      end
    end
  end
  if isServer and guid ~= "" then
    local key = nil
    pcall(function()
      key = Osi.GetDisplayName(guid)
    end)
    if type(key) == "string" and key ~= "" then
      key = key:gsub(";%d+$", "")
      handles[key] = handles[key] or "Osi.GetDisplayName"
    end
  end
  return handles
end

local function entityGuid(entity)
  local guid = ""
  pcall(function()
    guid = tostring(entity.Uuid.EntityUuid or "")
  end)
  return guid
end

local function characterEntities()
  local componentName = isServer and "ServerCharacter" or "ClientCharacter"
  local list = {}
  pcall(function()
    list = Ext.Entity.GetAllEntitiesWithComponent(componentName) or {}
  end)
  return list
end

local function saveReport(report)
  pcall(function()
    local text = Ext.Json.Stringify(report, {Beautify = true, StringifyInternalTypes = true})
    Ext.IO.SaveFile("BG3AIApp/Out/name_repair_" .. contextName .. ".json", text)
  end)
end

-- verbose: print a line and save the report even when nothing was found.
function Repair.Run(reason, verbose)
  if not Repair.Enabled() then
    if verbose then
      log("off in MCM (BG3AI > Compatibility). Nothing changed.")
    end
    return 0
  end
  installedModNames()
  local report = {
    context = contextName,
    reason = tostring(reason or ""),
    unix_time = 0,
    installed_mod_names = modNameCount,
    characters_checked = 0,
    names_checked = 0,
    repaired = {},
    failed = {},
    other_extra_lines = {},
  }
  pcall(function()
    report.unix_time = Ext.Timer.ClockEpoch()
  end)
  local checked = {}
  for _, entity in ipairs(characterEntities()) do
    report.characters_checked = report.characters_checked + 1
    local guid = entityGuid(entity)
    for handle, source in pairs(nameHandles(entity, guid)) do
      if not checked[handle] then
        checked[handle] = true
        report.names_checked = report.names_checked + 1
        local text = ""
        pcall(function()
          text = Ext.Loca.GetTranslatedString(handle, "") or ""
        end)
        local verdict, plain, lines = analyse(text)
        if verdict == "repair" then
          local okUpdate, updated = pcall(Ext.Loca.UpdateTranslatedString, handle, plain)
          local entry = {guid = guid, handle = handle, from = source, before = text, after = plain, removed = lines}
          if okUpdate and updated ~= false then
            if #report.repaired < REPORT_LIMIT then
              table.insert(report.repaired, entry)
            end
            report.repaired_count = (report.repaired_count or 0) + 1
          else
            entry.error = tostring(updated)
            table.insert(report.failed, entry)
          end
        elseif verdict == "other" and not reportedOther[handle] then
          reportedOther[handle] = true
          if #report.other_extra_lines < REPORT_LIMIT then
            table.insert(report.other_extra_lines, {guid = guid, handle = handle, from = source, text = text, extra = lines})
          end
        end
      end
    end
  end
  local repaired = report.repaired_count or 0
  totalRepaired = totalRepaired + repaired
  if repaired > 0 or #report.failed > 0 or #report.other_extra_lines > 0 or verbose then
    local example = report.repaired[1]
    local message = string.format("%s: checked %d characters, removed a mod name from %d names",
      report.reason, report.characters_checked, repaired)
    if example ~= nil then
      message = message .. string.format(" (e.g. %s: %s)", example.after, table.concat(example.removed, ", "))
    end
    if #report.failed > 0 then
      message = message .. string.format("; %d could not be changed", #report.failed)
    end
    if #report.other_extra_lines > 0 then
      message = message .. string.format("; %d with a second line that is not a mod name, left alone", #report.other_extra_lines)
    end
    if modNameCount == 0 then
      message = message .. "; could not read the mod list, so nothing was removed"
    end
    log(message .. ". Report: Script Extender/BG3AIApp/Out/name_repair_" .. contextName .. ".json")
    saveReport(report)
  end
  return repaired
end

local function runSafely(reason, verbose)
  local ok, err = pcall(Repair.Run, reason, verbose)
  if not ok then
    log("check failed: " .. tostring(err))
  end
end

local function startRecheck()
  if recheckStarted then
    return
  end
  recheckStarted = true
  local function tick()
    runSafely("recheck", false)
    Ext.Timer.WaitForRealtime(RECHECK_EVERY_MS, tick)
  end
  Ext.Timer.WaitForRealtime(RECHECK_EVERY_MS, tick)
end

function Repair.Schedule(reason)
  for _, delay in ipairs(CHECK_DELAYS_MS) do
    Ext.Timer.WaitForRealtime(delay, function()
      runSafely(reason, false)
    end)
  end
  startRecheck()
end

if isServer then
  pcall(function()
    Ext.Osiris.RegisterListener("LevelGameplayStarted", 2, "after", function(levelName)
      Repair.Schedule("level " .. tostring(levelName) .. " loaded")
    end)
  end)
else
  pcall(function()
    Ext.Events.GameStateChanged:Subscribe(function(event)
      if event ~= nil and tostring(event.ToState) == "Running" then
        Repair.Schedule("game running")
      end
    end)
  end)
end

Ext.RegisterConsoleCommand("bg3ai_fixnames", function()
  runSafely("console command", true)
end)
