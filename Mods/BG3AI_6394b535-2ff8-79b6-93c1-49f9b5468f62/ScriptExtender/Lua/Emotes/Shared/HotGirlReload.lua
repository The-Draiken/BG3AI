-- Reloads emote shout stats after a Script Extender reset.
-- The stats live in this mod's public folder now.
local STATS_PATH = "Public/BG3AI_6394b535-2ff8-79b6-93c1-49f9b5468f62/Stats/Generated/Data/"
local FILES_TO_RELOAD = {
    "Spell_Shout.txt"
}

local function OnReset()
    for _, filename in ipairs(FILES_TO_RELOAD) do
        if filename ~= nil and filename ~= "" then
            Ext.Stats.LoadStatsFile(STATS_PATH .. filename, false)
        end
    end
end

Ext.Events.ResetCompleted:Subscribe(OnReset)
