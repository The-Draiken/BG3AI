-- File: DialogueUI.lua
-- INTENTIONS:
-- Manages the client-side IMGUI interface for player input.
-- Handles the "AI Dialogue Input" window, including text entry, whisper toggles, and message sending.
-- Listens for key presses to toggle window visibility.
-- Receives overhead text requests from the server to display locally.
-- Provides a "Resend Latest" feature to quickly repeat the last command.

local inputWindow = nil
local textInputWidget = nil
local playerInput = ""
local lastSentMessage = ""
local isInputWindowVisible = false
local isWhispering = false
local clientInitialized = false
local MOD_ID = "RoleplayMod"

local Net = Ext.Net.CreateChannel(ModuleUUID, "RoleplayCentral")

local function DisplayOverhead(charGuid, text)
    if not text or text == "" then return end
    Ext.Loca.UpdateTranslatedString("hf6b7fdf4g054dgbd92g85afg1cf0bc1b1f7b", text)
end

if Ext.IsClient() then
    Net:SetHandler(function(payload)
        if payload.Type == "ShowOverhead" then
            DisplayOverhead(payload.Guid, payload.Text)
        end
    end)
end

local function focusInput(widget)
    if widget == nil then return end
    pcall(function() widget:SetFocus() end)
    pcall(function() widget.Focused = true end)
end

local function sendMessage()
    if playerInput and playerInput ~= "" then
        lastSentMessage = playerInput

        Net:SendToServer({
            Type = "ClientInput",
            Text = playerInput,
            IsWhisper = isWhispering
        })

        playerInput = ""
        if textInputWidget then
            textInputWidget.Text = ""
        end
        isWhispering = false
        isInputWindowVisible = false
        if inputWindow then
            inputWindow.Visible = false
        end
    end
end

local function CreateInputWindow()
    if inputWindow then return end

    inputWindow = Ext.IMGUI.NewWindow("AI Dialogue Input")
    inputWindow.Closeable = false
    inputWindow.NoResize = false
    inputWindow.Visible = false

    inputWindow:AddText("Enter your message to the AI:")
    inputWindow:AddSeparator()

    textInputWidget = inputWindow:AddInputText("##MessageInput", "", {
        Multiline = true,
        Height = 150
    })

    local whisperCheckbox = inputWindow:AddCheckbox("Whisper", isWhispering)

    inputWindow:AddSeparator()

    local submitButton = inputWindow:AddButton("Send Message")
    local resendButton = inputWindow:AddButton("Resend Latest")

    inputWindow:AddSpacing()

    local closeButton = inputWindow:AddButton("Close Window")

    inputWindow:AddSeparator()
    inputWindow:AddText("Tip: Press configured keys to toggle this window")

    textInputWidget.OnChange = function()
        playerInput = textInputWidget.Text or ""
    end

    whisperCheckbox.OnChange = function()
        isWhispering = whisperCheckbox.Checked or false
    end

    submitButton.OnClick = function()
        sendMessage()
    end

    resendButton.OnClick = function()
        if lastSentMessage and lastSentMessage ~= "" then
            Net:SendToServer({
                Type = "ClientInput",
                Text = lastSentMessage,
                IsWhisper = isWhispering
            })

            isInputWindowVisible = false
            inputWindow.Visible = false
        else
            print("[RoleplayMod] No previous message to resend.")
        end
    end

    closeButton.OnClick = function()
        isInputWindowVisible = false
        inputWindow.Visible = false
    end
end

local function OnTick()
    if inputWindow and inputWindow.Visible ~= isInputWindowVisible then
        isInputWindowVisible = inputWindow.Visible
    end
end

local function performAction(action)
    if action == "OpenClose" then
        if not inputWindow then CreateInputWindow() end
        if inputWindow then
            isInputWindowVisible = not isInputWindowVisible
            inputWindow.Visible = isInputWindowVisible
        end
    elseif action == "FocusInput" then
        if not inputWindow then CreateInputWindow() end
        if inputWindow then
            isInputWindowVisible = true
            inputWindow.Visible = true
            focusInput(textInputWidget)
        end
    elseif action == "Send" then
        if isInputWindowVisible then
            sendMessage()
        end
    end
end

local function RegisterKeyInputs()
    if clientInitialized then return end

    Ext.Events.KeyInput:Subscribe(function(e)
        if e.Event ~= "KeyDown" then return end

        local mcm = RoleplayMod.MCMClient
        if mcm then
            if mcm.IsKeyboardDisabled(e) then
                pcall(function() e:PreventAction() end)
                return
            end

            for _, action in ipairs({ "OpenClose", "FocusInput", "Send" }) do
                if mcm.IsActionKeyboardPressed(e, action) then
                    performAction(action)
                    if mcm.IsKeyboardOverride(action) then
                        pcall(function() e:PreventAction() end)
                    end
                    return
                end
            end
        end

        if e.Key == "F1" or e.Key == "F2" or e.Key == "F3" or e.Key == "F4" then
            if not inputWindow then
                CreateInputWindow()
            end

            if inputWindow then
                isInputWindowVisible = not isInputWindowVisible
                inputWindow.Visible = isInputWindowVisible
            end
        end

        if e.Key == "Escape" then
            if inputWindow and isInputWindowVisible then
                isInputWindowVisible = false
                inputWindow.Visible = false
            end
        end
    end)

    Ext.Events.Tick:Subscribe(OnTick)
    clientInitialized = true
end

Ext.Events.ControllerButtonInput:Subscribe(function(eventInput)
    local mcm = RoleplayMod.MCMClient
    if mcm then
        mcm.OnControllerButtonInput(eventInput)
        if eventInput.Pressed then
            if mcm.IsControllerDisabled(tostring(eventInput.Button)) then
                pcall(function() eventInput:PreventAction() end)
                return
            end
            for _, action in ipairs({ "OpenClose", "FocusInput", "Send" }) do
                if mcm.IsActionControllerPressed(action) then
                    performAction(action)
                    if mcm.IsControllerOverride(action) then
                        pcall(function() eventInput:PreventAction() end)
                    end
                    return
                end
            end
        end
    end
end)

Ext.Events.ControllerAxisInput:Subscribe(function(eventInput)
    local mcm = RoleplayMod.MCMClient
    if mcm then
        mcm.OnControllerAxisInput(eventInput)
    end
end)

Ext.RegisterConsoleCommand("roleplay_show", function()
    if not inputWindow then CreateInputWindow() end
    isInputWindowVisible = true
    inputWindow.Visible = true
end)

Ext.RegisterConsoleCommand("roleplay_hide", function()
    if inputWindow then
        isInputWindowVisible = false
        inputWindow.Visible = false
    end
end)

Ext.RegisterConsoleCommand("roleplay_status", function()
    print("[RoleplayMod] Client Status:")
    print("  Dialogue window: " .. (inputWindow and "created" or "not created"))
    print("  Window visible: " .. tostring(isInputWindowVisible))
    print("  Whispering: " .. tostring(isWhispering))
    print("  Current input: " .. (playerInput ~= "" and playerInput or "(empty)"))
    print("  Last sent: " .. (lastSentMessage or "(empty)"))
end)

Ext.Events.SessionLoaded:Subscribe(function()
    RegisterKeyInputs()

    print("========================================")
    print("[RoleplayMod] UI system initialized")
    print("[RoleplayMod] Press configured keys to open dialogue window")
    print("========================================")
end)
