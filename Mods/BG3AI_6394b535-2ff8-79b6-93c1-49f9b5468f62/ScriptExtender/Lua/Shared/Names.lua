BG3AI = BG3AI or {}
BG3AI.Names = BG3AI.Names or {}

-- A display name from the game can hold more than the name. NPCs changed by
-- another mod come back as "Alfira\nREALMS RESTORED - [2] Heads": the name,
-- then the mod's name on a second line. The app makes file and folder names
-- from character names and Windows refuses a line break in them, so those
-- NPCs never got a card ("Could not create directory ... backups/Alfira").
-- Keep the first non-empty line only.
function BG3AI.Names.Clean(value)
  if value == nil then
    return ""
  end
  local text = tostring(value)
  if string.find(text, "[%c<]") == nil then
    return (text:gsub("^%s+", ""):gsub("%s+$", ""))
  end
  text = text:gsub("<[Bb][Rr]%s*/?>", "\n"):gsub("\r", "\n")
  for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
    local cleaned = line:gsub("%c", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if cleaned ~= "" then
      return cleaned
    end
  end
  return ""
end

local function endsWithName(key)
  return type(key) == "string" and string.find(string.lower(key), "names?$") ~= nil
end

local function cleanNameFields(value, inNameList, depth, seen)
  if depth > 16 or seen[value] then
    return
  end
  seen[value] = true
  for key, item in pairs(value) do
    local itemType = type(item)
    if itemType == "string" then
      if (inNameList or endsWithName(key)) and string.find(item, "%c") ~= nil then
        value[key] = BG3AI.Names.Clean(item)
      end
    elseif itemType == "table" then
      local isNameList = type(key) == "string" and string.find(string.lower(key), "names$") ~= nil
      cleanNameFields(item, isNameList, depth + 1, seen)
    end
  end
end

-- Last check before a message is written for the app: any string under a key
-- ending in "name" (speaker_name, display_name, ...) or in a list under a key
-- ending in "names" gets the same treatment. Only values with a control
-- character are touched, so this costs almost nothing.
function BG3AI.Names.CleanNameFields(payload)
  if type(payload) == "table" then
    cleanNameFields(payload, false, 0, {})
  end
  return payload
end
