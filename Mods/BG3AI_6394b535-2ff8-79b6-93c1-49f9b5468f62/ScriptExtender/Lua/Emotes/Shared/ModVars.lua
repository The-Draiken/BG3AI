-- Summons-get-emotes preference. Stored on BG3AI now that the emote
-- gameplay lives in this mod. A save that still has the value on CLA's old
-- Emotes mod (UUID below) is copied across the first time this runs.

local BG3AI_MOD_UUID = "6394b535-2ff8-79b6-93c1-49f9b5468f62"
local LEGACY_EMOTES_UUID = "5c0962bc-f6c9-43db-b88e-5836d5edef3a"

function OnSessionLoaded()

    Ext.Vars.RegisterModVariable(BG3AI_MOD_UUID, "SummonsGetEmotes", {})

    local modVars = Ext.Vars.GetModVariables(BG3AI_MOD_UUID)
    if not modVars then
        modVars = {}
    end

    if modVars["SummonsGetEmotes"] == nil then
        local legacyValue = nil
        pcall(function()
            local legacy = Ext.Vars.GetModVariables(LEGACY_EMOTES_UUID)
            if legacy ~= nil then
                legacyValue = legacy["SummonsGetEmotes"]
            end
        end)
        if legacyValue ~= nil then
            modVars["SummonsGetEmotes"] = legacyValue
            _P("[BG3AI][Emotes] Kept the summons emotes setting from the old Emotes mod.")
        else
            modVars["SummonsGetEmotes"] = 0
        end
    end

    function ModVars.EnableSummonsEmotes()
        modVars["SummonsGetEmotes"] = 1
        _P("Summons will now receive emotes.")
    end

    function ModVars.DisableSummonsEmotes()
        modVars["SummonsGetEmotes"] = 0
        _P("SummonsGetEmotes will no longer receive emotes.")
    end

    function ModVars.SummonsGetEmotes()
        return modVars["SummonsGetEmotes"]
    end

end

Ext.Events.SessionLoaded:Subscribe(OnSessionLoaded)
