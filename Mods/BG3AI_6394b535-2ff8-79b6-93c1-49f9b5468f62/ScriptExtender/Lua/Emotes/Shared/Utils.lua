function Utils.AddEmoteSpells(target)
    for _, spellContainer in ipairs(EMOTE_CONTAINERS) do
        if Osi.HasSpell(target, spellContainer) == 0 then
            Osi.AddSpell(target, spellContainer, 1, 1)
        end
    end
end

function Utils.RemoveEmoteSpells(target)
    for _, spellContainer in ipairs(EMOTE_CONTAINERS) do
        Osi.RemoveSpell(target, spellContainer)
    end
end

function Utils.ManageEmoteSpells(target)
    if (Osi.IsSummon(target) == 1 or Osi.IsPartyFollower(target) == 1) and (ModVars.SummonsGetEmotes() == nil or ModVars.SummonsGetEmotes() == 0) then

        if Osi.HasSpell(target, EMOTE_CONTAINERS[1]) == 1 then
           Utils.RemoveEmoteSpells(target)
        end
    else
        Utils.AddEmoteSpells(target)
    end

end

-- Can be used to clean up statuses introduced by this mod
function Utils.StopEmotes(target)
    Osi.RemoveSpell(target, "CLA_Emotes_Stop")

    for _, emote in ipairs(EMOTE_STATUSES) do
        Osi.RemoveStatus(target, emote)
    end

    for _, status in ipairs(CONFIGURATION_STATUSES) do
        Osi.RemoveStatus(target, status)
    end

    Osi.StopAnimation(target, 1)
end

function Utils.GetEmote(key, num)
    -- For emotes with random animation
    if num == nil then
        num = math.random(#key)
    end

    local emote
    -- Checks if the emote is part of a table or not
    if type(key) == "table" then
        emote = key[num]
    else
        emote = key
    end
    return emote
end

function Utils.AddVFX(target, spell)
    if VFX[spell] then
        Osi.ApplyStatus(target, VFX[spell], -1)
    end
end

---------------------------- TO DO: Implement better algorithm than iterative -------------------------------------------------
function Utils.RemoveVFX(target)
    for _, effect in ipairs(VFX) do
        Osi.RemoveStatus(target, effect)
    end
end

function Utils.RemoveTimedFX(target)
    
end
------------------------------------------------------------------------------------------------------------------------

function Utils.RemoveOldSpells(target)
    for _, spell in ipairs(OLD) do
        Osi.RemoveSpell(target, spell)
    end
end

function Utils.InitTimer(spell)
    if TIMED_FX[spell] then
        Osi.TimerLaunch(spell, TIMED_FX[SPELL][TIME_START])
    end
end

function Utils.StartTimer(spell)
    if TIMED_FX[spell] then
        Osi.TimerLaunch(spell, TIMED_FX[SPELL][DURATION])
    end
end

------------------------------------------------------------------------------------------------------------------------
--                                                                                                                    --
--                                                       Tables                                                       --
--                                                                                                                    --
------------------------------------------------------------------------------------------------------------------------

function Utils.InsertUniqueValue(tbl, value)
    for _, existingValue in ipairs(tbl) do
        if existingValue == value then
            return  -- Value already exists, do not insert
        end
    end
    table.insert(tbl, value)  -- Insert only if the value is not found in the table
end

--------------------------------------------------- Mod Vars --------------------------------------------------
--[[
function Utils.EnableSummonsEmotes()
    modVars["SummonsGetEmotes"] = 1
end

function Utils.DisableSummonsEmotes()
    modVars["SummonsGetEmotes"] = 0
end

function Utils.SummonsGetEmotes()
    return modVars["SummonsGetEmotes"]
end
]]--
