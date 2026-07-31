--- START OF FILE Paste January 23, 2026 - 12:00PM ---

-- File: MyFirstSEScript.lua
-- INTENTIONS:
-- This script acts as the bridge between the game engine (Osiris) and the external Godot application.
-- It polls game data, listens for events like combat, speech, and item usage, and writes them to JSON files.
-- It also reads JSON files for AI responses and triggers in-game overhead dialogue.
-- It manages character focus tracking to ensure the external app knows which character is currently selected by the player.
-- It handles network communication between the Host and Clients to sync overhead dialogue and player inputs.

local MOD_ID = "RoleplayMod"

local MANUAL_MOD_UUID = "c39edcbb-1d3f-4115-a24a-66b5ec00015c" 

local COMMUNICATION_PATH = "RoleplayMod"
local PLAYER_DATA_FILENAME = COMMUNICATION_PATH .. "/player_data.json"
local LLM_RESPONSE_FILENAME = COMMUNICATION_PATH .. "/llm_response.json"
local CLIENT_HELLO_FILENAME = COMMUNICATION_PATH .. "/client_hello.json"
local EVENT_QUEUE_PATH = COMMUNICATION_PATH .. "/Events"
local DIALOG_TRANSLATED_PATH = COMMUNICATION_PATH .. "/DialogTranslated"

local POLLING_INTERVAL_FRAMES = 90
local HEARTBEAT_INTERVAL_FRAMES = 900 

local IgnoredStatusPrefixes = {
    "WAIT_", "RAGE_", "AI_", "TRAVELBLOCK_", "MAG_", "FIRST_", "INITIAL_", "GLO_", "TUT_", "SGL_", "PVT_", "END_", "COM_", "CL_"
}

local AbilityNames = {"Strength", "Dexterity", "Constitution", "Intelligence", "Wisdom", "Charisma"}

local lastProcessedResponse = ""
local CombatLog = {}
local ActiveDialogs = {}
local ProcessedDialogueHandles = {} 

local frameCounter = 0
local heartbeatFrameCounter = 0
local isPollingActive = false
local pollingTickHandler = nil

local currentFocusedCharacter = nil

-- === WorldClock State ===
-- Tracks in-universe elapsed seconds for this save.
-- Out of combat: real seconds accumulate, frozen while paused.
-- In combat: each CombatRoundStarted adds 6 seconds (D&D 5e rule).
-- Persisted via ModVar so loading an old save restores the old value.
local worldClockSeconds = 0
local worldClockIsPaused = false
local worldClockActiveCombatCount = 0
local worldClockLastMonoTime = nil
local worldClockLastCombatRoundAt = 0
local worldClockTickHandler = nil
local WORLD_CLOCK_ROUND_SECONDS = 6
local WORLD_CLOCK_ROUND_COOLDOWN_MS = 500

-- Register the ModVar that persists WorldClock with each save file.
-- ModVars are always save-scoped; they are restored before SessionLoaded fires.
Ext.Vars.RegisterModVariable(ModuleUUID, "WorldClockSeconds", {
    Server = true,
    Client = false,
    SyncToClient = false
})

-- --- UUID RESOLUTION LOGIC ---
local function GetRoleplayModUUID()
    if MANUAL_MOD_UUID and MANUAL_MOD_UUID ~= "" then
        return MANUAL_MOD_UUID
    end

    if Ext.Mod and Ext.Mod.GetLoadOrder then
        local success, loadOrder = pcall(Ext.Mod.GetLoadOrder)
        if success and loadOrder then
            for _, uuid in pairs(loadOrder) do
                local infoSuccess, info = pcall(function() 
                    if Ext.Mod.GetModInfo then return Ext.Mod.GetModInfo(uuid) end
                    return nil
                end)
                
                if infoSuccess and info then
                    if info.Name == MOD_ID or info.Directory == MOD_ID then
                        return uuid
                    end
                end
            end
        end
    end
    return nil
end

local FoundModuleUUID = GetRoleplayModUUID()
local Net = nil

if FoundModuleUUID then
    local success, channel = pcall(Ext.Net.CreateChannel, FoundModuleUUID, "RoleplayCentral")
    if success then
        Net = channel
        print("[MOD] Network Channel created successfully for UUID: " .. FoundModuleUUID)
    else
        print("[ERROR] Failed to create network channel via Ext.Net.CreateChannel")
    end
else
    print("==================================================================================")
    print("[CRITICAL WARNING] RoleplayMod: Could not resolve Mod UUID.")
    print("Network features (Client/Host sync) will be DISABLED.")
    print("TO FIX: Edit BootstrapServer.lua and paste your UUID into 'MANUAL_MOD_UUID'.")
    print("==================================================================================")
end

-- Forward declaration for state change function used by event writer
local ApplyPollingStateChange

---@summary Wraps a function call in pcall to prevent crashes from engine errors.
local function SafeGet(func, ...)
    local success, result = pcall(func, ...)
    if success then return result end
    return nil
end

-- === WorldClock Helpers ===
local function GetWorldClockVars()
    return Ext.Vars.GetModVariables(ModuleUUID)
end

-- Writes the current worldClockSeconds value into the ModVar so it is
-- captured the next time the game saves. This is a cheap in-memory write.
local function PersistWorldClock()
    local ok, vars = pcall(GetWorldClockVars)
    if ok and vars then
        vars.WorldClockSeconds = worldClockSeconds
    end
end

-- Resets the monotonic-time reference point so we don't carry stale delta
-- across pause boundaries, combat start/end, or session load.
local function ResetWorldClockTickRef()
    worldClockLastMonoTime = Ext.Utils.MonotonicTime()
end

---@summary Returns the current in-universe elapsed seconds (whole seconds) for this save.
-- math.max(1, ...) ensures we never return 0 during an active session.
-- 0 is reserved as the "legacy / pre-timestamp" sentinel so the C# side
-- can distinguish old entries from entries created during real gameplay.
local function GetWorldSeconds()
    return math.max(1, math.floor(worldClockSeconds))
end

---@summary Resolves the display name of an entity.
local function GetEntityName(guid)
    if not guid then return "Unknown" end
    local name = SafeGet(Osi.GetDisplayName, guid)
    if name then
        local resolved = SafeGet(Osi.ResolveTranslatedString, name)
        if resolved and resolved ~= "" and not string.find(resolved, "|") then return resolved end
    end
    
    if Ext.Entity and Ext.Entity.Get(guid) then
        local entity = Ext.Entity.Get(guid)
        if entity and entity.DisplayName and entity.DisplayName.Name then
            local resolved = SafeGet(Osi.ResolveTranslatedString, entity.DisplayName.Name.Handle.Handle)
            if resolved and resolved ~= "" then return resolved end
        end
    end

    return "Unknown"
end

---@summary Resolves the display name of a status effect.
local function GetStatDisplayName(statId)
    if not statId then return nil end
    
    local upperStat = string.upper(statId)
    for _, prefix in ipairs(IgnoredStatusPrefixes) do
        if string.sub(upperStat, 1, string.len(prefix)) == prefix then
            return nil
        end
    end

    local success, stat = pcall(Ext.Stats.Get, statId)
    if success and stat and stat.DisplayName then
        local resolved = SafeGet(Osi.ResolveTranslatedString, stat.DisplayName)
        if resolved and resolved ~= "" then return resolved end
    end
    return nil
end

---@summary Checks if any non-automated cinematic dialogs are currently active.
local function IsCinematicActive()
    for _, dialogData in pairs(ActiveDialogs) do
        if dialogData and not dialogData.isAutomated then
            return true
        end
    end
    return false
end

---@summary Retrieves a formatted list of classes and levels for an entity.
local function GetEntityClasses(entity)
    local classes = {}
    local ent = Ext.Entity.Get(entity)
    
    if ent and ent.Classes and ent.Classes.Classes then
        for _, cls in pairs(ent.Classes.Classes) do
            if cls.ClassUUID then
                local level = cls.Level or 1
                local className = "Unknown Class"
                
                local success, result = pcall(Osi.ResolveTranslatedString, cls.ClassUUID)
                if success and result and result ~= "" then 
                    className = result 
                end
                
                table.insert(classes, tostring(className) .. " (" .. tostring(level) .. ")") 
            end
        end
    end
    return classes
end

---@summary Compiles all relevant data for a character into a table for export.
local function GetCharacterData(charHandle, hostChar)
    if not charHandle or Osi.Exists(charHandle) ~= 1 then return nil end

    local resolvedName = GetEntityName(charHandle)
    local charIdStr = tostring(charHandle)

    -- Statuses
    local statuses = {}
    local entity = Ext.Entity.Get(charHandle)
    if entity and entity.ServerCharacter and entity.ServerCharacter.StatusManager then
        for _, status in pairs(entity.ServerCharacter.StatusManager.Statuses) do
            if status and status.StatusId then
                local dispName = GetStatDisplayName(status.StatusId)
                if dispName then
                    table.insert(statuses, dispName)
                end
            end
        end
    end
    
    -- Equipment
    local equipment = {}
    local equipmentSlots = {
        "Melee Main Weapon", "Melee Offhand Weapon", "Ranged Main Weapon", "Ranged Offhand Weapon",
        "Helmet", "Breast", "Cloak", "Gloves", "Boots", "Amulet", "Ring", "Ring2"
    }
    for _, slot in ipairs(equipmentSlots) do
        local item = SafeGet(Osi.GetEquippedItem, charHandle, slot)
        if item and Osi.Exists(item) == 1 then
            local itemName = GetEntityName(item)
            if itemName and itemName ~= "" then
                equipment[string.gsub(slot, " ", "")] = itemName
            end
        end
    end

    -- Abilities / Stats
    local abilities = {}
    for _, ab in ipairs(AbilityNames) do
        abilities[ab] = SafeGet(Osi.GetAbility, charHandle, ab) or 10
    end

    local posX, posY, posZ = Osi.GetPosition(charHandle)
    local faction = SafeGet(Osi.GetFaction, charHandle) or "Unknown"
    local archetype = SafeGet(Osi.GetActiveArchetype, charHandle) or "Base"
    local inCombat = (SafeGet(Osi.IsInCombat, charHandle) == 1)

    local classList = GetEntityClasses(charHandle)
    local classStr = ""
    if classList and #classList > 0 then
        classStr = table.concat(classList, ", ")
    end

    local isSelected = false
    if currentFocusedCharacter and charIdStr == tostring(currentFocusedCharacter) then
        isSelected = true
    elseif not currentFocusedCharacter and hostChar and charIdStr == tostring(hostChar) then
        isSelected = true
    end

    return {
        name = resolvedName, 
        id = charIdStr,
        isDead = (SafeGet(Osi.IsDead, charHandle) == 1),
        distance = math.floor((SafeGet(Osi.GetDistanceTo, hostChar, charHandle) or 999.0) * 10) / 10,
        race = SafeGet(Osi.GetRace, charHandle, 0) or "Unknown Race",
        level = SafeGet(Osi.GetLevel, charHandle) or 1,
        hpPercentage = SafeGet(Osi.GetHitpointsPercentage, charHandle) or 0.0,
        currentHP = SafeGet(Osi.GetHitpoints, charHandle) or 0,
        maxHP = SafeGet(Osi.GetMaxHitpoints, charHandle) or 0,
        isPartyMember = (SafeGet(Osi.IsPartyMember, charHandle, 1) == 1),
        isEnemy = (SafeGet(Osi.IsEnemy, charHandle, hostChar) == 1),
        inCombat = inCombat,
        isSelected = isSelected,
        faction = faction,
        archetype = archetype,
        classDetails = classStr,
        statusEffects = statuses, 
        equipment = equipment,
        abilities = abilities,
        position = { x = posX, y = posY, z = posZ }
    }
end

---@summary Aggregates data for the player and all nearby characters.
local function GetPlayerData(hostCharacter, playerInput, isWhisper)
    local data = {}
    data.name = GetEntityName(hostCharacter) or "Unknown"
    data.regionId = SafeGet(Osi.GetRegion, hostCharacter) or "UnknownRegion"
    data.playerInput = playerInput or ""
    data.isWhisper = isWhisper or false
    data.combatLog = CombatLog
    data.inCinematic = IsCinematicActive()
    data.worldTime = GetWorldSeconds()

    local nearbyCharacters = {}
    local processedChars = {}

    if hostCharacter then
        local hostEntity = Ext.Entity.Get(hostCharacter)
        local hostUuidStr = nil
        
        if hostEntity and hostEntity.Uuid then
            hostUuidStr = tostring(hostEntity.Uuid.EntityUuid)
        else
            hostUuidStr = tostring(hostCharacter)
        end

        local hostData = GetCharacterData(hostCharacter, hostCharacter)
        if hostData then
            table.insert(nearbyCharacters, hostData)
            if hostUuidStr then processedChars[hostUuidStr] = true end
        end
    end

    local allCharsSuccess, allEntities = pcall(Ext.Entity.GetAllEntitiesWithComponent, "ServerCharacter")
    if not allCharsSuccess then allEntities = {} end

    for _, entity in ipairs(allEntities) do
        pcall(function()
            if entity and entity.Uuid then
                local charHandle = entity.Uuid.EntityUuid
                if charHandle then
                    local charUuidStr = tostring(charHandle)
                    
                    if not processedChars[charUuidStr] then
                        local dist = SafeGet(Osi.GetDistanceTo, hostCharacter, charHandle)
                        local isVisible = (SafeGet(Osi.IsInvisible, charHandle) == 0)
                        local inCombat = (SafeGet(Osi.IsInCombat, charHandle) == 1)
                        
                        if (dist and dist <= 30.0 and isVisible) or inCombat then
                            local charData = GetCharacterData(charHandle, hostCharacter)
                            if charData then
                                table.insert(nearbyCharacters, charData)
                                processedChars[charUuidStr] = true
                            end
                        end
                    end
                end
            end
        end)
    end
    data.nearbyCharacters = nearbyCharacters

    return data
end

---@summary Writes the gathered player data to a JSON file.
local function WritePlayerDataToFile(playerData)
    local success, jsonString = pcall(Ext.Json.Stringify, playerData, { Beautify = true })
    if success then
        local saveSuccess, err = pcall(Ext.IO.SaveFile, PLAYER_DATA_FILENAME, jsonString)
        if not saveSuccess then
            print("[ERROR] Failed to save player data: " .. tostring(err))
        end
    else
        print("[ERROR] Failed to stringify player data")
    end
end

---@summary Forces an immediate update of the player data file using the host character.
local function ForcePlayerDataUpdate()
    local hostChar = Osi.GetHostCharacter()
    if hostChar and Osi.Exists(hostChar) == 1 then
        if currentFocusedCharacter == nil then
            currentFocusedCharacter = hostChar
        end
        
        local playerData = GetPlayerData(hostChar, "", false)
        if playerData then
            WritePlayerDataToFile(playerData)
        end
    end
end

---@summary Writes a specific game event to the event queue directory.
local function WriteEventToQueue(eventType, payload)
    ApplyPollingStateChange(true)
    if not isPollingActive then return end

    ForcePlayerDataUpdate()

    local eventData = {
        eventType = eventType,
        timestamp = Ext.Utils.MonotonicTime(),
        worldTime = GetWorldSeconds(),
        inCinematic = IsCinematicActive(),
        payload = payload or {}
    }

    local success, jsonString = pcall(Ext.Json.Stringify, eventData, { Beautify = true })
    if not success then return end

    local filename = string.format("%s/event_%s_%s.json", EVENT_QUEUE_PATH, tostring(eventData.timestamp), tostring(Osi.Random(99999)))
    
    local saveOk, err = pcall(Ext.IO.SaveFile, filename, jsonString)
    if not saveOk then
        print("[ERROR] Could not write event to queue: " .. tostring(err))
    else
        print("[MOD] Event written: " .. eventType)
    end
end

---@summary Triggers overhead text on a specific character.
function ShowOverheadDialogue(characterGuid, text, animation)
    if not Ext.Net.IsHost() then return end
    if not characterGuid or characterGuid == "" then return end
    
    pcall(function()
        if Osi.Exists(characterGuid) ~= 1 then return end
        Ext.Loca.UpdateTranslatedString("hf6b7fdf4g054dgbd92g85afg1cf0bc1b1f7b", text)
        Osi.QRY_StartDialog_Fixed("97638fa9-04e2-7f22-d570-f6fd5aa0b72e", characterGuid)

        if animation and animation ~= "" then
            Osi.PlayAnimation(characterGuid, animation, "")
        end
    end)
end

---@summary Polls the LLM response file for incoming dialogue instructions from the app.
local function PollLLMResponse()
    local success, content = pcall(Ext.IO.LoadFile, LLM_RESPONSE_FILENAME)
    if not success or not content or content == "" or content == "{}" or content == lastProcessedResponse then return end
    lastProcessedResponse = content

    local parseSuccess, response = pcall(Ext.Json.Parse, content)
    if not parseSuccess or not response then
        pcall(Ext.IO.SaveFile, LLM_RESPONSE_FILENAME, "")
        return
    end

    if response.respondingNpcId and response.dialogue then
        local animation = response.animation or ""
        
        ShowOverheadDialogue(response.respondingNpcId, response.dialogue, animation)
        
        if Net then
            Net:Broadcast({
                Type = "ShowOverhead",
                Guid = response.respondingNpcId,
                Text = response.dialogue,
                Anim = animation
            })
        end
        
        pcall(Ext.IO.SaveFile, LLM_RESPONSE_FILENAME, "")
    end
end

---@summary Writes a translated dialogue line to a file for the app to read.
local function WriteSingleDialogLine(nodeId, speakerName, textHandle, textContent)
    if ProcessedDialogueHandles[textHandle] then return end
    ProcessedDialogueHandles[textHandle] = true

    local payload = {
        nodeId = nodeId,
        speaker = speakerName,
        handle = textHandle,
        text = textContent,
        worldTime = GetWorldSeconds(),
        inCinematic = IsCinematicActive()
    }

    local success, jsonString = pcall(Ext.Json.Stringify, payload, { Beautify = true })
    if not success or not jsonString then return end

    local filename = string.format("%s/translated_response_%s_%s.json", DIALOG_TRANSLATED_PATH, tostring(Ext.Utils.MonotonicTime()), tostring(Osi.Random(9999)))
    
    local saveSuccess, err = pcall(Ext.IO.SaveFile, filename, jsonString)
    if not saveSuccess then
        print("[ERROR] Failed to save dialogue file: " .. tostring(err))
    end
end

---@summary Scans all nodes to find which node points to the targetNodeUUID as a child.
--- This is necessary to detect Player Choices (Parent) that led to the Current Node (Child).
local function FindParentNode(allNodes, targetNodeUUID)
    if not allNodes or not targetNodeUUID then return nil end

    for uuid, node in pairs(allNodes) do
        if node.Children then
            for _, childRef in pairs(node.Children) do
                -- Handle raw string UUIDs (as seen in recent game versions)
                if type(childRef) == "string" and childRef == targetNodeUUID then
                    return node
                end
                -- Handle object wrappers (legacy support)
                if type(childRef) == "table" and childRef.UUID and tostring(childRef.UUID) == targetNodeUUID then
                    return node
                end
            end
        end
    end
    return nil
end

---@summary Checks if a node is a player question
local function IsPlayerQuestion(node)
    if not node then return false end
    
    local c = node.ConstructorID or node.Constructor or node.constructor
    
    -- FIXED: Removed "TagAnswer" because that is for NPC/Narrator lines.
    -- Including it caused the script to label Narrator lines as "Player" when looking up parents.
    if c and c == "TagQuestion" then
        return true
    end
    
    return false
end

---@summary Processes text from a specific node using TaggedTexts
---@param forceSpeakerName string|nil Optional override for the speaker name (e.g. "Player")
local function ProcessNodeTaggedText(node, nodeId, dialogInstance, forceSpeakerName)
    if not node or not node.TaggedTexts then return end
    
    local speakerName = "Narrator"

    if forceSpeakerName then
        speakerName = forceSpeakerName
    else
        -- Determine NPC speaker name from dialog instance
        local speakerIndex = SafeGet(function() return node.Speaker end)
        if speakerIndex and speakerIndex >= 0 and dialogInstance.Speakers and dialogInstance.Speakers[speakerIndex + 1] then
            local speakerEntity = dialogInstance.Speakers[speakerIndex + 1]
            if speakerEntity and speakerEntity.Uuid and speakerEntity.Uuid.EntityUuid then
                local guid = tostring(speakerEntity.Uuid.EntityUuid)
                local name = SafeGet(function() return Osi.ResolveTranslatedString(Osi.GetDisplayName(guid)) end)
                speakerName = name or "Narrator"
            end
        end
    end
    
    -- Process all tagged texts in this node
    pcall(function()
        for _, taggedTextEntry in ipairs(node.TaggedTexts) do
            if taggedTextEntry.Lines then
                for _, line in ipairs(taggedTextEntry.Lines) do
                    if line.TagText and line.TagText.Handle and line.TagText.Handle.Handle then
                        local handleStr = tostring(line.TagText.Handle.Handle)
                        
                        if handleStr ~= "ls::TranslatedStringRepository::s_HandleUnknown" and not ProcessedDialogueHandles[handleStr] then
                            local translated = Ext.Loca.GetTranslatedString(handleStr)
                            
                            if translated and translated ~= "" and not string.find(translated, "ls::") then
                                WriteSingleDialogLine(nodeId, speakerName, handleStr, translated)
                                print(string.format("[RoleplayMod][%s]: \"%s\"", speakerName, translated))
                            end
                        end
                    end
                end 
            end
        end
    end)
end

---@summary Polls active dialogs using NodeCustomData to capture dialogue
local function PollDialogNodes()
    if not next(ActiveDialogs) then return end

    local success, dialogManager = pcall(Ext.Utils.GetDialogManager)
    if not success or not dialogManager or not dialogManager.Dialogs then return end

    for instanceId, dialogData in pairs(ActiveDialogs) do
        local dialogInstance = dialogManager.Dialogs[instanceId]
        if not dialogInstance then goto continue end
        
        -- Check if we have NodeCustomData
        if not dialogInstance.NodeCustomData then goto continue end
        
        -- Get all nodes from ActiveDialog
        if not dialogInstance.ActiveDialog or not dialogInstance.ActiveDialog.Nodes then goto continue end
        local allNodes = dialogInstance.ActiveDialog.Nodes
        
        -- Process NodeCustomData entries
        pcall(function()
            for nodeUUID, nodeValue in pairs(dialogInstance.NodeCustomData) do
                -- Only process if the value is non-zero (Active node)
                if nodeValue and nodeValue ~= 0 then
                    local nodeIdStr = tostring(nodeUUID)
                    local currentNode = allNodes[nodeIdStr]
                    
                    if currentNode then
                        -- 1. PROCESS PARENT NODE FIRST (Player Choice)
                        -- We look for the node that led us here (the question/choice) before processing the result (the answer)
                        local parentNode = FindParentNode(allNodes, nodeIdStr)
                        if parentNode and IsPlayerQuestion(parentNode) then
                            ProcessNodeTaggedText(parentNode, tostring(parentNode.UUID), dialogInstance, "Player")
                        end

                        -- 2. PROCESS CURRENT NODE SECOND (NPC/Narrator)
                        -- Now we process the actual active node (the response)
                        if not IsPlayerQuestion(currentNode) then
                             ProcessNodeTaggedText(currentNode, nodeIdStr, dialogInstance, nil)
                        end
                    end
                end
            end
        end)

        ::continue::
    end
end

---@summary Checks if the client app has sent a hello handshake.
local function CheckForClientHello()
    local success, content = pcall(Ext.IO.LoadFile, CLIENT_HELLO_FILENAME)
    if success and content and content ~= "" then
        print("[MOD] Client handshake received. Syncing data.")
        ForcePlayerDataUpdate()
        pcall(Ext.IO.SaveFile, CLIENT_HELLO_FILENAME, "")
    end
end

---@summary The main game tick loop for polling and data writing.
local function PollingLoop_OnTick()
    if not isPollingActive then return end
    
    if currentFocusedCharacter == nil then
        pcall(function() currentFocusedCharacter = Osi.GetHostCharacter() end)
    end

    xpcall(CheckForClientHello, debug.traceback)
    xpcall(PollDialogNodes, debug.traceback)
    
    frameCounter = frameCounter + 1
    if frameCounter >= POLLING_INTERVAL_FRAMES then
        xpcall(PollLLMResponse, debug.traceback)
        frameCounter = 0
    end

    heartbeatFrameCounter = heartbeatFrameCounter + 1
    if heartbeatFrameCounter >= HEARTBEAT_INTERVAL_FRAMES then
        local hostChar = Osi.GetHostCharacter()
        if hostChar and Osi.Exists(hostChar) == 1 then
            local playerData = GetPlayerData(hostChar, "", false)
            if playerData then
                WritePlayerDataToFile(playerData)
            end
        end
        heartbeatFrameCounter = 0
    end
end

---@summary Activates or deactivates the polling loop.
function ApplyPollingStateChange(newState)
    if isPollingActive == newState then return end
    isPollingActive = newState
    if isPollingActive then
        print("[POLLING] Polling has been ACTIVATED.")
        frameCounter = 0
        heartbeatFrameCounter = 0
        if not pollingTickHandler then
            pollingTickHandler = Ext.Events.Tick:Subscribe(PollingLoop_OnTick)
        end
    else
        print("[POLLING] Polling has been DEACTIVATED.")
        if pollingTickHandler then
            pollingTickHandler:Unsubscribe()
            pollingTickHandler = nil
        end
    end
end

---@summary Registers listeners for all tracked gameplay events (Osiris).
local function RegisterGameplayEventListeners()
    Ext.Osiris.RegisterListener("AttackedBy", 7, "after", function(defender, attackerOwner, attacker2, damageType, damageAmount, damageCause, storyActionID)
        if Osi.Exists(defender) ~= 1 or Osi.IsCharacter(defender) ~= 1 then return end
        
        local sourceName = GetEntityName(attackerOwner)
        local toolName = "Unknown Attack"
        
        if attacker2 and attacker2 ~= "NULL_00000000-0000-0000-0000-000000000000" then
             toolName = GetEntityName(attacker2)
        end
        
        WriteEventToQueue("CHARACTER_DAMAGED", {
            targetName = GetEntityName(defender),
            sourceName = sourceName,
            toolName = toolName,
            amount = math.abs(damageAmount), 
            type = damageType
        })
    end)

    Ext.Osiris.RegisterListener("CastedSpell", 5, "after", function(caster, spell, spellType, spellElement, storyActionID)
        local spellName = spell
        local display = GetStatDisplayName(spell)
        if display then spellName = display end

        WriteEventToQueue("SPELL_CAST", {
            casterName = GetEntityName(caster),
            spellName = spellName,
            spellType = spellType
        })
    end)
    
    Ext.Osiris.RegisterListener("UsingSpell", 5, "after", function(caster, spell, spellType, spellElement, storyActionID)
        local spellName = spell
        local display = GetStatDisplayName(spell)
        if display then spellName = display end

        WriteEventToQueue("SPELL_CAST_STARTED", {
            casterName = GetEntityName(caster),
            spellName = spellName,
            spellType = spellType
        })
    end)

    Ext.Osiris.RegisterListener("UsingSpellOnTarget", 6, "after", function(caster, target, spell, spellType, spellElement, storyActionID)
        local spellName = spell
        local display = GetStatDisplayName(spell)
        if display then spellName = display end

        WriteEventToQueue("SPELL_CAST_STARTED", {
            casterName = GetEntityName(caster),
            targetName = GetEntityName(target),
            spellName = spellName,
            spellType = spellType
        })
    end)

    Ext.Osiris.RegisterListener("UsingSpellAtPosition", 8, "after", function(caster, x, y, z, spell, spellType, spellElement, storyActionID)
        local spellName = spell
        local display = GetStatDisplayName(spell)
        if display then spellName = display end

        WriteEventToQueue("SPELL_CAST_STARTED", {
            casterName = GetEntityName(caster),
            x = x,
            y = y,
            z = z,
            spellName = spellName,
            spellType = spellType
        })
    end)

    Ext.Osiris.RegisterListener("MissedBy", 4, "after", function(defender, attackerOwner, attacker, storyActionID)
        if Osi.Exists(defender) ~= 1 or Osi.IsCharacter(defender) ~= 1 then return end
        WriteEventToQueue("CHARACTER_MISSED", {
            targetName = GetEntityName(defender),
            attackerName = GetEntityName(attackerOwner)
        })
    end)

    Ext.Osiris.RegisterListener("CriticalHitBy", 4, "after", function(defender, attackerOwner, attacker, storyActionID)
        if Osi.Exists(defender) ~= 1 or Osi.IsCharacter(defender) ~= 1 then return end
        WriteEventToQueue("CRITICAL_HIT", {
            targetName = GetEntityName(defender),
            attackerName = GetEntityName(attackerOwner)
        })
    end)

    Ext.Osiris.RegisterListener("KilledBy", 4, "after", function(defender, attackerOwner, attacker, storyActionID)
        if Osi.Exists(defender) ~= 1 or Osi.IsCharacter(defender) ~= 1 then return end
        WriteEventToQueue("CHARACTER_KILLED", {
            victimName = GetEntityName(defender),
            killerName = GetEntityName(attackerOwner)
        })
    end)

    Ext.Osiris.RegisterListener("StatusApplied", 4, "after", function(object, status, causee, storyActionID)
        if Osi.Exists(object) ~= 1 or Osi.IsCharacter(object) ~= 1 then return end
        local statusDisplay = GetStatDisplayName(status)
        if statusDisplay then
            WriteEventToQueue("STATUS_APPLIED", {
                targetName = GetEntityName(object),
                statusId = status,
                description = statusDisplay,
                succeeded = true
            })
        end
    end)

    Ext.Osiris.RegisterListener("StatusRemoved", 4, "after", function(object, status, causee, storyActionID)
        if Osi.Exists(object) ~= 1 or Osi.IsCharacter(object) ~= 1 then return end
        local statusDisplay = GetStatDisplayName(status)
        if statusDisplay then
            WriteEventToQueue("STATUS_REMOVED", {
                targetName = GetEntityName(object),
                statusId = status,
                description = statusDisplay
            })
        end
    end)

    Ext.Osiris.RegisterListener("CombatStarted", 1, "after", function(combatGuid)
        worldClockActiveCombatCount = worldClockActiveCombatCount + 1
        ResetWorldClockTickRef()
        WriteEventToQueue("COMBAT_STARTED", {})
    end)

    Ext.Osiris.RegisterListener("CombatEnded", 1, "after", function(combatGuid)
        worldClockActiveCombatCount = math.max(0, worldClockActiveCombatCount - 1)
        ResetWorldClockTickRef()
        WriteEventToQueue("COMBAT_ENDED", {})
    end)

    -- Each new combat round advances the in-universe clock by 6 seconds (D&D 5e rule).
    -- A cooldown window prevents double-counting when multiple simultaneous combats
    -- fire CombatRoundStarted within the same game tick.
    Ext.Osiris.RegisterListener("CombatRoundStarted", 2, "after", function(combatGuid, round)
        local now = Ext.Utils.MonotonicTime()
        if (now - worldClockLastCombatRoundAt) >= WORLD_CLOCK_ROUND_COOLDOWN_MS then
            worldClockLastCombatRoundAt = now
            worldClockSeconds = worldClockSeconds + WORLD_CLOCK_ROUND_SECONDS
            PersistWorldClock()
            print("[RoleplayMod] WorldClock +6s (combat round " .. tostring(round) .. "): " .. GetWorldSeconds() .. "s total")
        end
    end)

    Ext.Osiris.RegisterListener("LeveledUp", 1, "after", function(character)
        if Osi.Exists(character) ~= 1 or Osi.IsCharacter(character) ~= 1 then return end
        
        local classList = GetEntityClasses(character)
        local classStr = table.concat(classList, ", ")
        
        WriteEventToQueue("CHARACTER_LEVELED_UP", {
            characterName = GetEntityName(character),
            classDetails = classStr
        })
    end)

    Ext.Osiris.RegisterListener("DestroyedBy", 4, "after", function(item, destroyer, destroyerOwner, storyActionID)
        if Osi.Exists(item) ~= 1 then return end
        
        WriteEventToQueue("ITEM_DESTROYED", {
            itemName = GetEntityName(item),
            destroyerName = GetEntityName(destroyer)
        })
    end)

    Ext.Osiris.RegisterListener("GoldChanged", 2, "after", function(inventoryHolder, changeAmount)
        if Osi.Exists(inventoryHolder) ~= 1 then return end
        WriteEventToQueue("GOLD_CHANGED", {
            inventoryHolder = GetEntityName(inventoryHolder),
            amount = changeAmount
        })
    end)
    
    Ext.Osiris.RegisterListener("AutoSave", 0, "after", function()
        WriteEventToQueue("GAME_SAVED", {})
    end)
    
    Ext.Osiris.RegisterListener("ShapeshiftChanged", 4, "after", function(character, race, gender, shapeshiftStatus)
        if Osi.Exists(character) ~= 1 then return end
        WriteEventToQueue("SHAPESHIFT_CHANGED", {
            characterName = GetEntityName(character),
            race = race,
            shapeshiftStatus = shapeshiftStatus
        })
    end)

    Ext.Osiris.RegisterListener("ShortRested", 1, "after", function(character)
        if Osi.Exists(character) ~= 1 then return end
        WriteEventToQueue("SHORT_REST", {
            characterName = GetEntityName(character)
        })
    end)

    Ext.Osiris.RegisterListener("TeleportedToCamp", 1, "after", function(character)
        if Osi.Exists(character) ~= 1 then return end
        WriteEventToQueue("TELEPORT_TO_CAMP", {
            characterName = GetEntityName(character)
        })
    end)

    Ext.Osiris.RegisterListener("TeleportedFromCamp", 1, "after", function(character)
        if Osi.Exists(character) ~= 1 then return end
        WriteEventToQueue("TELEPORT_FROM_CAMP", {
            characterName = GetEntityName(character)
        })
    end)

    Ext.Osiris.RegisterListener("Equipped", 2, "after", function(item, character)
        if Osi.Exists(character) ~= 1 or Osi.Exists(item) ~= 1 then return end
        WriteEventToQueue("EQUIPPED", {
            characterName = GetEntityName(character),
            itemName = GetEntityName(item)
        })
    end)

    Ext.Osiris.RegisterListener("Unequipped", 2, "after", function(item, character)
        if Osi.Exists(character) ~= 1 or Osi.Exists(item) ~= 1 then return end
        WriteEventToQueue("UNEQUIPPED", {
            characterName = GetEntityName(character),
            itemName = GetEntityName(item)
        })
    end)

    Ext.Osiris.RegisterListener("DroppedBy", 2, "after", function(object, mover)
        if Osi.Exists(object) ~= 1 or Osi.Exists(mover) ~= 1 then return end
        WriteEventToQueue("ITEM_DROPPED", {
            itemName = GetEntityName(object),
            dropperName = GetEntityName(mover)
        })
    end)

    Ext.Osiris.RegisterListener("CharacterJoinedParty", 1, "after", function(character)
        if Osi.Exists(character) ~= 1 then return end
        WriteEventToQueue("PARTY_JOINED", {
            characterName = GetEntityName(character)
        })
    end)

    Ext.Osiris.RegisterListener("CharacterLeftParty", 1, "after", function(character)
        if Osi.Exists(character) ~= 1 then return end
        WriteEventToQueue("PARTY_LEFT", {
            characterName = GetEntityName(character)
        })
    end)

    Ext.Osiris.RegisterListener("DialogStarted", 2, "after", function(dialogResource, instanceID)
        if not instanceID or not dialogResource then return end
        ApplyPollingStateChange(true)
        ActiveDialogs[instanceID] = {
            resourceId = tostring(dialogResource),
            lastNodeUUID = "",
            isAutomated = false
        }
        ForcePlayerDataUpdate() 
    end)

    Ext.Osiris.RegisterListener("DialogEnded", 2, "after", function(dialogResource, instanceID)
        if instanceID and ActiveDialogs[instanceID] then
            ActiveDialogs[instanceID] = nil
        end
        ForcePlayerDataUpdate() 
    end)
    
    Ext.Osiris.RegisterListener("AutomatedDialogStarted", 2, "after", function(dialogResource, instanceID)
        if not instanceID or not dialogResource then return end
        ApplyPollingStateChange(true)
        ActiveDialogs[instanceID] = {
            resourceId = tostring(dialogResource),
            lastNodeUUID = "",
            isAutomated = true
        }
        Ext.OnNextTick(function() xpcall(PollDialogNodes, debug.traceback) end)
    end)

    Ext.Osiris.RegisterListener("AutomatedDialogEnded", 2, "after", function(dialogResource, instanceID)
        if instanceID and ActiveDialogs[instanceID] then
            ActiveDialogs[instanceID] = nil
        end
    end)

    Ext.Osiris.RegisterListener("VoiceBarkStarted", 2, "after", function(barkResource, instanceID)
        if not instanceID or not barkResource then return end
        ApplyPollingStateChange(true)
        ActiveDialogs[instanceID] = {
            resourceId = tostring(barkResource),
            lastNodeUUID = "",
            isAutomated = true
        }
        Ext.OnNextTick(function() xpcall(PollDialogNodes, debug.traceback) end)
    end)

    Ext.Osiris.RegisterListener("VoiceBarkEnded", 2, "after", function(barkResource, instanceID)
        if instanceID and ActiveDialogs[instanceID] then
            ActiveDialogs[instanceID] = nil
        end
    end)
    
    Ext.Osiris.RegisterListener("CharacterSelectedForUser", 2, "after", function(character, userID)
        currentFocusedCharacter = character
        ForcePlayerDataUpdate()
    end)
end

-- Networking Handler (Host Only)
if Ext.IsServer() then
    if Net then
        Net:SetHandler(function(payload, fromPeerId)
            if payload.Type == "ClientInput" then
                print("[MOD] Received Client Input: " .. (payload.Text or ""))
                ApplyPollingStateChange(true)
                
                local userID = 0
                if fromPeerId < 65536 then
                     userID = (fromPeerId << 16) | 1
                else
                     userID = (fromPeerId & 0xffff0000) | 0x0001
                end

                local player = Osi.GetCurrentCharacter(userID)
                local text = payload.Text or ""
                local isWhisper = payload.IsWhisper or false

                if player and text ~= "" then
                    ShowOverheadDialogue(player, text, nil)
                    Net:Broadcast({
                        Type = "ShowOverhead",
                        Guid = player,
                        Text = text
                    })

                    local playerData = GetPlayerData(player, text, isWhisper)
                    if playerData then
                        WritePlayerDataToFile(playerData)
                    else
                        print("[ERROR] GetPlayerData returned nil during network handling")
                    end
                else
                    print("[ERROR] Player not found or Text empty. Player: " .. tostring(player))
                end
            end
        end)
    end
end

-- WorldClock: freeze real-time accumulation while the game is paused.
-- GameMasterPause covers GM mode; Paused covers the regular spacebar pause.
-- We reset the tick reference on every state change so no delta bleeds across.
Ext.Events.GameStateChanged:Subscribe(function(e)
    local toState = tostring(e.ToState)
    if toState == "Paused" or toState == "GameMasterPause" then
        worldClockIsPaused = true
        ResetWorldClockTickRef()
    elseif toState == "Running" then
        worldClockIsPaused = false
        ResetWorldClockTickRef()
    end
end)

Ext.Events.SessionLoaded:Subscribe(function(e)
    print("[MOD] Session Loaded. Initializing communication directories.")
    
    pcall(Ext.IO.CreateDirectory, COMMUNICATION_PATH)
    pcall(Ext.IO.CreateDirectory, EVENT_QUEUE_PATH)
    pcall(Ext.IO.CreateDirectory, DIALOG_TRANSLATED_PATH)
    
    pcall(Ext.IO.SaveFile, CLIENT_HELLO_FILENAME, "{\"status\": \"loaded\"}")

    ProcessedDialogueHandles = {}

    -- Restore WorldClock from this save's ModVar.
    -- ModVars are guaranteed to be restored before SessionLoaded fires, so
    -- loading an old save gives us the old value, not the current session's value.
    local ok, vars = pcall(GetWorldClockVars)
    if ok and vars and type(vars.WorldClockSeconds) == "number" then
        worldClockSeconds = vars.WorldClockSeconds
    else
        worldClockSeconds = 0
    end
    worldClockActiveCombatCount = 0
    worldClockIsPaused = false
    worldClockLastCombatRoundAt = 0
    ResetWorldClockTickRef()
    print("[RoleplayMod] WorldClock restored: " .. GetWorldSeconds() .. " in-universe seconds")

    -- Always-on Tick for real-time accumulation (separate from the polling tick,
    -- so the clock advances even when polling is inactive).
    if not worldClockTickHandler then
        worldClockTickHandler = Ext.Events.Tick:Subscribe(function()
            -- Do nothing while paused, in combat (combat uses CombatRoundStarted),
            -- or before the tick reference is initialized.
            if worldClockIsPaused or worldClockActiveCombatCount > 0 or worldClockLastMonoTime == nil then
                ResetWorldClockTickRef()
                return
            end
            local now = Ext.Utils.MonotonicTime()
            local deltaMs = now - worldClockLastMonoTime
            worldClockLastMonoTime = now
            local deltaSec = deltaMs / 1000.0
            -- Sanity cap: ignore any single tick larger than 5 seconds
            -- (handles loading hiccups, debugger pauses, etc.)
            if deltaSec > 0 and deltaSec <= 5.0 then
                worldClockSeconds = worldClockSeconds + deltaSec
                PersistWorldClock()
            end
        end)
    end
    
    Ext.OnNextTick(function() 
        pcall(function()
            currentFocusedCharacter = Osi.GetHostCharacter()
            RegisterGameplayEventListeners()
            if not pollingTickHandler then
                pollingTickHandler = Ext.Events.Tick:Subscribe(PollingLoop_OnTick)
            end
            ApplyPollingStateChange(true)
        end)
    end)
end)