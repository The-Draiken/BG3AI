-- Emote gameplay from CLA's Emotes mod (claravel), folded into BG3AI.
-- Spell ids stay CLA_* so existing saves still have the same actions.
local CANCELABLE_POSE_FAMILIES = {
    Sit = true,
    Coy = true,
    Kneel = true,
    Stand = true,
    Mosh = true,
    TPose = true,
    IllithidFloat = true,
    FistsUp = true,
    Floating = true,
    Misc = true,
    Romance = true,
    Laying = true
}

local function IsCancelablePoseSpell(spell)
    local family = string.match(spell, "^CLA_Emotes_Pose_(%a+)")
    return family ~= nil and CANCELABLE_POSE_FAMILIES[family] == true
end

function OnSessionLoaded()
    
    -- Adds spells to all party members
    Ext.Osiris.RegisterListener("LevelGameplayStarted", 2, "after", function(_, _)
        local party = Osi.DB_PartyMembers:Get(nil)
        for i = #party, 1, -1 do
            local character = party[i][1]
            Utils.ManageEmoteSpells(character)
            Utils.RemoveOldSpells(character) -- sigh, renamed spell container data so must remove old ones 
        end
    end)

    -- Adds spells when new party member joins
    Ext.Osiris.RegisterListener("CharacterJoinedParty", 1, "after", function(character)
        Utils.ManageEmoteSpells(character)
        Utils.RemoveOldSpells(character)
    end)

    ------------------------------------------------- No targets --------------------------------------
    -- Had to use StatusApplied instead of UsingSpell for this
    -- -- maybe because spell hasn't "finished" casting yet? 
    Ext.Osiris.RegisterListener("StatusApplied", 4, "after", function(target, statusID, _, _)
        if statusID == "CLA_SIT" then
            Osi.SitOnGround(target)
        elseif statusID == "CLA_LIE" then
            Osi.LieOnGround(target)
        end
    end)
    
    -------------------------------------------------- Targets ----------------------------------------
    Ext.Osiris.RegisterListener("UsingSpellOnTarget", 6, "after", function(caster, target, spell, _, _, _)
        if spell == "Target_CLA_SitOnTarget" then
            Osi.SitOnEntity(caster, target)
        elseif spell == "Target_CLA_LieOnTarget" then
            Osi.LieOnEntity(caster, target)
        end
    end)

    ------------------------------------------------ Walk --------------------------------------------
    Ext.Osiris.RegisterListener("UsingSpell", 5, "after", function(caster, spell, _, _, _)
        if spell == "CLA_Emotes_Walk" then
            if Osi.HasActiveStatus(caster, "CLA_WALK") == 0 then
                Osi.ApplyStatus(caster, "CLA_WALK", -1)
            else
                Osi.RemoveStatus(caster, "CLA_WALK")
            end
        end
    end)

    -------------------------------------------- Group Walk ------------------------------------------
    Ext.Osiris.RegisterListener("UsingSpell", 5, "after", function(caster, spell, _, _, _)
        if spell == "CLA_Emotes_GroupWalk" then
            local party = Osi.DB_PartyMembers:Get(nil)
            if Osi.HasActiveStatus(caster, "CLA_WALK") == 0 then     
                for i = #party, 1, -1 do 
                    Osi.ApplyStatus(party[i][1], "CLA_WALK", -1)
                end
            else
                for i = #party, 1, -1 do 
                    Osi.RemoveStatus(party[i][1], "CLA_WALK")
                end
            end
        end
    end)

    ----------------------------------------- Stop Emotes --------------------------------------------
    Ext.Osiris.RegisterListener("UsingSpell", 5, "after", function(_, spell, _, _, _)
        if spell == "CLA_Emotes_Stop"
            or spell == "Shout_CLA_Emotes_Stop"
            or spell == "Shout_CLA_StopEmotes" then
            local party = Osi.DB_PartyMembers:Get(nil)
            for i = #party, 1, -1 do 
                Utils.StopEmotes(party[i][1])
            end
        end
    end)

    --------------------------------------- Save Cleanup ---------------------------------------------
    Ext.Events.GameStateChanged:Subscribe(function(e)
        if e.FromState == "Running" and e.ToState == "Save" then
            local party = Osi.DB_IsOrWasInParty:Get(nil)
            for i = #party, 1, -1 do
                local character = party[i][1]
                Utils.StopEmotes(character)
                Utils.RemoveOldSpells(character)
            end
        end
    end)

    --------------------------------------- Stealth Cancelling ---------------------------------------
    -- Allows user to not have to untoggle stealth after canceling an animation
    Ext.Osiris.RegisterListener("UsingSpell", 5, "after", function(caster, spell, _, _, _)
        if Osi.HasActiveStatus(caster, "CLA_ANIMATION") == 1 and spell == "Shout_Hide" then
            Osi.RemoveStatus(caster, "SNEAKING")
            Osi.RemoveStatus(caster, "CLA_ANIMATION")
            Osi.RemoveSpell(caster, "CLA_Emotes_Stop")
            Utils.RemoveVFX(caster)
        end
    end)

    Ext.Osiris.RegisterListener("StatusRemoved", 4, "after", function(target, statusID, _, _)
        if statusID == "CLA_ANIMATION" then
            Osi.RemoveSpell(target, "CLA_Emotes_Stop")
        end
    end)

    --------------------------------------------- End pose ------------------------------------------
    Ext.Osiris.RegisterListener("PingRequested", 1, "after", function(character)
        -- Third param does not matter, so "jello" it is
        if Osi.HasActiveStatus(character, "CLA_ANIMATION") == 1 then
            Osi.PlayLoopingAnimation(character, "", "jello", "", "", "", "", "")
        end
    end)

    ------------------------------------- Remove All Emote Spells -----------------------------------
    local removeSpellUseCount = 0

    Ext.Osiris.RegisterListener("UsingSpell", 5, "after", function(caster, spell, _, _, _)
        if spell == "CLA_Emotes_ZRemoveSpells" then
            Osi.TimerLaunch("REMOVE_SPELLS", 5000)
            removeSpellUseCount = removeSpellUseCount + 1

            -- If RemoveSpells spell is used more than twice in 5 seconds, then remove spells from all members
            if removeSpellUseCount > 1 then
                local party = Osi.DB_IsOrWasInParty:Get(nil)
                for i = #party, 1, -1 do
                    local character = party[i][1]
                    Utils.StopEmotes(character)
                    Utils.RemoveEmoteSpells(character)
                    Utils.RemoveOldSpells(character)
                end
            end

        end
    end)

    Ext.Osiris.RegisterListener("TimerFinished", 1, "after", function(timer)
        if timer == "REMOVE_SPELLS" then
            removeSpellUseCount = 0
        end
    end)

    ------------------------------------------- Summons Emotes ----------------------------------------
    Ext.Osiris.RegisterListener("UsingSpell", 5, "after", function(caster, spell, _, _, _)
        if spell == "CLA_Emotes_ZEnableSummons" then
            ModVars.EnableSummonsEmotes()
            local party = Osi.DB_PartyMembers:Get(nil)
            for i = #party, 1, -1 do
                local character = party[i][1]
                if Osi.IsSummon(character) == 1 then
                    Utils.AddEmoteSpells(character)
                end
            end
        elseif spell == "CLA_Emotes_ZDisableSummons" then
            ModVars.DisableSummonsEmotes()
            local party = Osi.DB_PartyMembers:Get(nil)
            for i = #party, 1, -1 do
                local character = party[i][1]
                if Osi.IsSummon(character) == 1 then
                    Utils.RemoveEmoteSpells(character)
                end
            end
        end
    end)

    --------------------------------------------------------------------------------------------------

    --                                               Poses                                          --
    
    --------------------------------------------------------------------------------------------------

    ------------------------------------------- Animations --------------------------------------------
    Ext.Osiris.RegisterListener("UsingSpell", 5, "after", function(caster, spell, _, _, _)
        if string.match(spell, "^CLA_Emotes_Animation_%a+") then
            local poseType = string.match(spell, "^CLA_Emotes_Animation_(%a+)")
            local num = tonumber(string.match(spell, "^CLA_Emotes_Animation_%a+0*(%d+)$"))
            local emote = Utils.GetEmote(EMOTES[poseType], num)

            Osi.ApplyStatus(caster, "CLA_ANIMATION", -1) -- Flag to allow for smoother Hide anim cancelling
            Osi.PlayAnimation(caster, emote)
        end
    end)

    -------------------------------------- Looping Animations -----------------------------------------
    Ext.Osiris.RegisterListener("UsingSpell", 5, "after", function(caster, spell, _, _, _)
        if string.match(spell, "^CLA_Emotes_Pose_%a+%d*$") then
            local poseType = string.match(spell, "^CLA_Emotes_Pose_(%a+)%d*$")
            local num = tonumber(string.match(spell, "^CLA_Emotes_Pose_%a+0*(%d+)$"))
            local emote = Utils.GetEmote(POSE_EMOTES[poseType], num)

            Osi.ApplyStatus(caster, "CLA_ANIMATION", -1) -- Flag to allow for smoother Hide anim cancelling
            if IsCancelablePoseSpell(spell) then
                Osi.AddSpell(caster, "CLA_Emotes_Stop", 1, 1)
            end
            Utils.AddVFX(caster, spell) -- only adds VFX if applicable
            Osi.PlayLoopingAnimation(caster, "", emote, "", "", "", "", "")
        end
    end)

    ------------------------------------ Mark of Inquisition -----------------------------------------
    Ext.Osiris.RegisterListener("UsingSpell", 5, "after", function(caster, spell, _, _, _)
        if spell == "CLA_Emotes_Inquisition" then 
            Osi.PlayLoopingAnimation(caster, "", INQUISITION, "", "", "", "", "")
            Osi.ApplyStatus(caster, "CLA_ANIMATION", -1)
            Osi.ApplyStatus(caster, "CLA_EMOTES_INQUISITION", -1)
        end
    end)

    --------------------------------------------------------------------------------------------------

    --                                            Voicebarks                                        --
    
    --------------------------------------------------------------------------------------------------
    Ext.Osiris.RegisterListener("UsingSpell", 5, "after", function(caster, spell, _, _, _)
        if string.match(spell, "CLA_Emotes_VoiceBarks%d+") then
            local num = tonumber(string.match(spell, "CLA_Emotes_VoiceBarks(%d+)"))
            local voicebark = VOICEBARKS[num]

            -- Tell BG3AI (if installed) this voice bark is a line the character
            -- chose to say, so it is logged as dialogue rather than a spell.
            if BG3AIEmoteProvider ~= nil then
                BG3AIEmoteProvider.ExpectVoiceLine(caster, voicebark, num)
            end
            Osi.StartVoiceBark(voicebark, caster)
        end
    end)
    

end
Ext.Events.SessionLoaded:Subscribe(OnSessionLoaded)
