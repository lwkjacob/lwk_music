--[[
    lwk_music - in-vehicle now-playing widget

    A non-interactive overlay card. It never takes NUI focus, so it can be on screen
    while the player drives without stealing the cursor.

    Visible only when: the widget is enabled, the player has not turned it off, the
    player is in a vehicle, that vehicle has an active track, and the full panel is
    closed (the panel shows the same information in its now-playing bar, so both at once
    is just clutter).
]]

local widgetVisible = false

--- Config.showWidget is the server's answer and the player's setting is theirs; the card
--- appears only if both say yes. Kept in one place because move mode and the Settings
--- view both need to ask the same question.
function WidgetEnabled()
    if not Config.showWidget then return false end
    return GetSettings().showWidget ~= false
end

local function shouldShow()
    if not WidgetEnabled() then return false end
    if Music.panelOpen then return false end
    if Music.vehicle == 0 then return false end

    local payload = GetLocalVehiclePayload()
    return payload ~= nil and payload.videoId ~= nil
end

--- Idempotent, and cheap enough to call from anything that might have changed the
--- answer. Only an actual transition reaches CEF.
function SyncWidget()
    -- Move mode holds the card on screen unconditionally. Without this, getting into or
    -- out of a car mid-drag would hide the thing being dragged.
    if Music.widgetEditing then return end

    local target = shouldShow()
    if target == widgetVisible then return end
    widgetVisible = target

    if target then
        local payload = GetLocalVehiclePayload()
        SendNUIMessage({
            _type = 'widget',
            visible = true,
            position = Config.widgetPosition,
            offset = GetSettings().widgetOffset or false,
            track = {
                videoId = payload.videoId,
                title = payload.title,
                author = payload.author,
                art = payload.art,
                duration = payload.duration,
            },
            paused = payload.paused == true,
        })
    else
        SendNUIMessage({ _type = 'widget', visible = false })
    end
end

--- Move mode. Normally the card is hidden while the panel is open and while the player is
--- out of a vehicle; positioning it has to override both, or the only way to move it would
--- be to be driving with music playing at the time.
---
--- Called by client/radio.lua, which owns NUI focus — the card is click-through and the
--- page has no cursor otherwise, so dragging is impossible without borrowing focus.
function SendWidgetEdit(editing)
    if not editing then
        -- Cleared before the resync so SyncWidget re-evaluates from scratch and puts the
        -- card back exactly as the normal rules want it, rather than seeing no change.
        widgetVisible = false
        SendNUIMessage({ _type = 'widgetEdit', editing = false })
        SyncWidget()
        return
    end

    local payload = GetLocalVehiclePayload()
    widgetVisible = true

    SendNUIMessage({
        _type = 'widgetEdit',
        editing = true,
        position = Config.widgetPosition,
        offset = GetSettings().widgetOffset or false,
        -- A stand-in when nothing is playing. It carries realistic text on purpose: a
        -- card laid out around an empty title is a different size, so it would move
        -- once a real track arrived.
        track = payload and {
            videoId = payload.videoId,
            title = payload.title,
            author = payload.author,
            art = payload.art,
            duration = payload.duration,
        } or {
            videoId = 'preview',
            title = 'Drag me anywhere',
            author = 'Esc or Enter when done',
            duration = 0,
        },
        paused = payload and payload.paused == true or false,
    })
end

--- Pushes fresh track details into an already-visible widget without replaying the
--- slide-in animation.
local function refreshWidget()
    if not widgetVisible then return end
    local payload = GetLocalVehiclePayload()
    if not payload then return end

    SendNUIMessage({
        _type = 'widgetUpdate',
        track = {
            videoId = payload.videoId,
            title = payload.title,
            author = payload.author,
            art = payload.art,
            duration = payload.duration,
        },
        paused = payload.paused == true,
        position = ComputePosition(payload),
    })
end

OnVehicleChanged(function()
    SyncWidget()
end)

AddEventHandler('lwk_music:sourcesChanged', function()
    SyncWidget()
    refreshWidget()
end)

--- The progress bar needs a heartbeat; the statebag only changes on track or transport
--- changes, not as the song plays. 1 Hz is plenty for a 2 px bar.
CreateThread(function()
    while true do
        Wait(1000)
        if widgetVisible then refreshWidget() end
    end
end)
