-- RecruitsClient.lua
--
-- The table in the MCM's Party tab: everyone who joined the party as a clone,
-- and for each whether the original stays away once they leave. The list comes
-- from the server and every change goes there (NpcCloneService.lua,
-- Clones.Recruits and Clones.SetOriginalAway); it is kept in the save.
--
-- MCM draws the settings of the Party tab from MCM_blueprint.json; this adds
-- the table below them (InsertModMenuTab with the tab's own id), and asks for
-- the list again whenever the tab, BG3AI's page or the MCM window is opened.

BG3AI = BG3AI or {}
BG3AI.RecruitsClient = BG3AI.RecruitsClient or {}

local Recruits = BG3AI.RecruitsClient

local MOD_UUID = BG3AI.Config ~= nil and BG3AI.Config.ModuleUUID or "6394b535-2ff8-79b6-93c1-49f9b5468f62"
local TAB_ID, TAB_NAME = "party", "Party"
local COLUMNS = {"Recruit", "Where they are", "Original stays away"}
local INTRO = "When a recruit leaves the party, the original normally comes back in their place."
  .. " Tick a recruit here and the original never comes back: the recruit stays where they left the party,"
  .. " with everything they have, and you can ask them to join again."
  .. " You can also change it for someone who has left already."

-- What the table is drawn into, and the line under it.
local holder, note = nil, nil

local function log(message)
  _P("[BG3AI][Recruits] " .. tostring(message))
end

local function setProp(widget, key, value)
  if widget ~= nil then
    pcall(function() widget[key] = value end)
  end
end

local function say(text)
  setProp(note, "Label", tostring(text or ""))
end

local request

local function addRow(grid, row)
  local line = grid:AddRow()
  line:AddCell():AddText(tostring(row.name))
  line:AddCell():AddText(tostring(row.where))
  local box = line:AddCell():AddCheckbox("##bg3ai_original_" .. tostring(row.clone), row.original_away == true)
  box.OnChange = function(widget)
    request({op = "set", clone = row.clone, away = widget.Checked == true})
  end
end

local function draw(rows)
  if holder == nil then
    return
  end
  local old = {}
  for _, child in pairs(holder.Children or {}) do
    old[#old + 1] = child
  end
  for _, child in ipairs(old) do
    child:Destroy()
  end
  if #rows == 0 then
    holder:AddText("Nobody in this save has joined as a clone yet.")
    return
  end
  local grid = holder:AddTable("bg3ai_recruits", #COLUMNS)
  for _, look in ipairs({"Borders", "RowBg", "SizingStretchProp"}) do
    setProp(grid, look, true)
  end
  local head = grid:AddRow()
  setProp(head, "Headers", true)
  for _, title in ipairs(COLUMNS) do
    head:AddCell():AddText(title)
  end
  for _, row in ipairs(rows) do
    addRow(grid, row)
  end
end

-- {op = "list"}, or {op = "set", clone = uuid, away = true or false}.
function request(payload)
  local channel = BG3AI.Channels ~= nil and BG3AI.Channels.Recruits or nil
  if channel == nil or holder == nil then
    return
  end
  local ok, err = pcall(function()
    channel:RequestToServer(payload, function(reply)
      if type(reply) ~= "table" or type(reply.rows) ~= "table" then
        return
      end
      local drawn, problem = pcall(draw, reply.rows)
      if not drawn then
        holder = nil -- the menu was closed for good, such as when loading
        log("drawing the table failed: " .. tostring(problem))
        return
      end
      say(reply.message)
    end)
  end)
  if not ok then
    log("asking the server failed: " .. tostring(err))
  end
end

local function build(tab)
  pcall(function() tab:AddSeparatorText("Recruits and their originals") end)
  setProp(tab:AddText(INTRO), "TextWrapPos", 0)
  holder = tab:AddGroup("bg3ai_recruits_holder")
  note = tab:AddText("")
  setProp(note, "TextWrapPos", 0)
  request({op = "list"})
end

local function register()
  if Recruits.Registered or MCM == nil or MCM.InsertModMenuTab == nil then
    return
  end
  local ok, err = pcall(function()
    MCM.InsertModMenuTab({tabId = TAB_ID, tabName = TAB_NAME, tabCallback = build, modUUID = MOD_UUID})
  end)
  if not ok then
    -- An older MCM finds the tab by its name.
    ok, err = pcall(function() MCM.InsertModMenuTab(TAB_NAME, build, MOD_UUID) end)
  end
  Recruits.Registered = ok
  if not ok then
    log("could not add the table to the MCM: " .. tostring(err))
  end
end

if Ext.ModEvents ~= nil and Ext.ModEvents.BG3MCM ~= nil then
  for _, event in ipairs({"MCM_Mod_Subtab_Activated", "MCM_Mod_Tab_Activated", "MCM_Window_Opened"}) do
    pcall(function()
      Ext.ModEvents.BG3MCM[event]:Subscribe(function(payload)
        if payload == nil or payload.modUUID == nil or payload.modUUID == MOD_UUID then
          request({op = "list"})
        end
      end)
    end)
  end
end

Ext.Events.SessionLoaded:Subscribe(register)
register()

return Recruits
