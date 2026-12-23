BG3AI = BG3AI or {}

local lastSignature = ""
local netReadyAfter = math.huge

local function clientGameStateName(value)
  local numeric = tonumber(value)
  if numeric == 16 then
    return "Paused"
  elseif numeric == 18 then
    return "Running"
  elseif numeric == 21 then
    return "Save"
  end
  return tostring(value or "")
end

local function monotonicTime()
  local ok, value = pcall(function()
    return Ext.Timer.MonotonicTime()
  end)
  return ok and tonumber(value) or 0.0
end

local function pauseChannelCanSend()
  if netReadyAfter ~= nil and monotonicTime() < netReadyAfter then
    return false
  end
  if Ext.Net ~= nil and Ext.Net.IsHost ~= nil then
    local ok, isHost = pcall(function()
      return Ext.Net.IsHost()
    end)
    if ok and isHost ~= true then
      return false
    end
  end
  return true
end

local function publishState(state, pausedOverride, details)
  if BG3AI.Channels == nil or BG3AI.Channels.PauseState == nil then
    return
  end
  details = type(details) == "table" and details or {}
  local text = clientGameStateName(state)
  local paused = pausedOverride
  if paused == nil then
    paused = string.find(string.lower(text), "pause", 1, true) ~= nil
      or string.lower(text) ~= "running"
  end
  local signature = table.concat({
    text,
    tostring(paused == true),
    tostring(details.reason or ""),
    tostring(math.min(tonumber(details.stalled_samples) or 0, 2)),
    tostring(math.floor((tonumber(details.game_time) or 0.0) * 2.0))
  }, "|")
  if signature == lastSignature then
    return
  end
  if not pauseChannelCanSend() then
    return
  end
  local ok = pcall(function()
    BG3AI.Channels.PauseState:SendToServer({
      state = text,
      paused = paused == true,
      reason = tostring(details.reason or ""),
      game_time = details.game_time,
      stalled_samples = tonumber(details.stalled_samples) or 0
    })
  end)
  if ok then
    lastSignature = signature
  else
    netReadyAfter = monotonicTime() + 5.0
  end
end

-- Use the supported public event. The internal EclLuaGameStateChanged alias
-- is a truthy nonexistent-event proxy on Script Extender v30.
Ext.Events.GameStateChanged:Subscribe(function(event)
  publishState(event.ToState, nil, {reason = "game_state_changed"})
end)

local function startPausePoll()
  if BG3AI.GamePausePollStarted then
    return
  end
  BG3AI.GamePausePollStarted = true
  local lastGameTime = nil
  local stalledSamples = 0

  local function tick()
    local stateOk, state = pcall(function()
      return Ext.Utils.GetGameState()
    end)
    local gameTimeOk, gameTime = pcall(function()
      return Ext.Timer.GameTime()
    end)
    local stateText = stateOk and clientGameStateName(state) or ""
    local gameTimeNumber = tonumber(gameTime)
    if gameTimeOk and gameTimeNumber ~= nil and lastGameTime ~= nil and math.abs(gameTimeNumber - lastGameTime) < 0.0001 then
      stalledSamples = stalledSamples + 1
    else
      stalledSamples = 0
    end
    if gameTimeOk and gameTimeNumber ~= nil then
      lastGameTime = gameTimeNumber
    end
    local pausedByState = string.lower(stateText) ~= "running"
    local pausedByClock = stalledSamples >= 2
    local reason = pausedByState and "game_state_not_running" or (pausedByClock and "game_clock_stalled" or "running")
    publishState(stateText, pausedByState or pausedByClock, {
      reason = reason,
      game_time = gameTimeNumber,
      stalled_samples = stalledSamples
    })
    Ext.Timer.WaitForRealtime(250, tick)
  end

  Ext.Timer.WaitForRealtime(250, tick)
end

Ext.Events.SessionLoaded:Subscribe(function()
  netReadyAfter = monotonicTime() + 3.0
  Ext.Timer.WaitForRealtime(3000, startPausePoll)
end)
