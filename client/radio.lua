--[[
    lwk_music - panel, input and the NUI callback surface

    The focus model is lifted from seeker_dual/client/radar.lua: cursor up with
    SetNuiFocusKeepInput(true) so the car stays driveable, and the handful of controls
    the mouse would otherwise hijack disabled per-frame instead. Changing music while
    driving is the entire point of a car stereo, so this must not lock the player out.
]]

local lastNuiFocusKey = nil

-- True while a text field in the panel has focus. Input passthrough has to be switched
-- off for the duration, otherwise every letter of a search is also a game control —
-- typing a song with a W in it drives the car forward.
local nuiTyping = false

-- ── NUI focus ─────────────────────────────────────────────────────────────

local function forceNuiFocusOff()
    lastNuiFocusKey = nil
    nuiTyping = false
    if SetNuiFocusKeepInput then SetNuiFocusKeepInput(false) end
    SetNuiFocus(false, false)
end

local function syncNuiFocus()
    -- Three states, not two: closed, open-and-driveable, open-and-typing. Widget move
    -- mode counts as open — the card is click-through and the page has no cursor
    -- otherwise, so there would be nothing to drag it with.
    local key
    if not (Music.panelOpen or Music.widgetEditing) then
        -- Cleared here rather than trusting a focusout to arrive: hiding the panel does
        -- not reliably blur its input, and a stale flag would open the panel next time
        -- with the car's controls dead.
        nuiTyping = false
        key = 'off'
    elseif nuiTyping then
        key = 'typing'
    else
        key = 'on'
    end

    if key == lastNuiFocusKey then return end
    lastNuiFocusKey = key

    if key == 'off' then
        if SetNuiFocusKeepInput then SetNuiFocusKeepInput(false) end
        SetNuiFocus(false, false)
    else
        SetNuiFocus(true, true)
        -- Passthrough on: cursor for the panel, but the game still gets input so the car
        -- stays driveable. What the mouse would hijack is disabled per-frame below.
        -- Passthrough off while typing: the keyboard belongs to the text field.
        if SetNuiFocusKeepInput then SetNuiFocusKeepInput(key == 'on') end
    end
end

--- Enters or leaves widget move mode: the card becomes draggable and holds the cursor.
--- Defined here rather than in widget.lua because focus lives here; widget.lua owns only
--- what the card shows.
local function setWidgetEditing(editing)
    if Music.widgetEditing == editing then return end
    Music.widgetEditing = editing
    SendWidgetEdit(editing)
    syncNuiFocus()
end

--- Posted by app.js whenever focus enters or leaves a text field in the panel.
RegisterNUICallback('typing', function(data, cb)
    cb('ok')
    local parsed = ParseNuiJsonData(data)
    nuiTyping = parsed and parsed.typing == true or false
    syncNuiFocus()
end)

--- Controls suppressed while the cursor is up with input passthrough on. Driving is
--- deliberately untouched: steering, throttle, brake, handbrake and exit all stay live.
local NUI_PASSTHROUGH_BLOCKED = {
    1,   -- LOOK_LR — moving the cursor would spin the camera with it
    2,   -- LOOK_UD
    24,  -- ATTACK — clicking a UI button would also fire
    25,  -- AIM
    106, -- VEH_MOUSE_CONTROL_OVERRIDE — in a vehicle the mouse otherwise steers
    -- The scroll wheel belongs to the track list. It is bound to two separate sets of
    -- controls, and being in a vehicle is exactly when the second set is live — blocking
    -- only the weapon-wheel half left scrolling the panel flipping the car's own radio.
    14,  -- WEAPON_WHEEL_NEXT
    15,  -- WEAPON_WHEEL_PREV
    16,  -- SELECT_NEXT_WEAPON
    17,  -- SELECT_PREV_WEAPON
    81,  -- VEH_NEXT_RADIO
    82,  -- VEH_PREV_RADIO
    83,  -- VEH_NEXT_RADIO_TRACK
    84,  -- VEH_PREV_RADIO_TRACK
    85,  -- VEH_RADIO_WHEEL — the hold-to-open station wheel
    200, -- FRONTEND_PAUSE_ALTERNATE — ESC belongs to the panel; P (199) still pauses
}

CreateThread(function()
    while true do
        if Music.panelOpen or Music.widgetEditing then
            for _, control in ipairs(NUI_PASSTHROUGH_BLOCKED) do
                DisableControlAction(0, control, true)
            end
            -- The game swallows ESC while focused, so the panel is told about it
            -- directly. app.js de-dupes this against its own keydown.
            if IsDisabledControlJustReleased(0, 200) then
                if Music.widgetEditing then
                    setWidgetEditing(false)
                else
                    SendNUIMessage({ _type = 'escape' })
                end
            end
            -- Enter also confirms, which is what most people reach for first. Not in the
            -- blocked list, so it is read undisabled and only while moving the widget.
            if Music.widgetEditing and IsControlJustReleased(0, 201) then
                setWidgetEditing(false)
            end
            Wait(0)
        else
            Wait(200)
        end
    end
end)

--- Everything that asks the server a question goes through this.
---
--- lib.callback.await raises if the server has no such callback registered, and that
--- happens for real: a server file that failed to load, or one side restarted without
--- the other. Unguarded, the error escapes the NUI callback before cb() runs — and a
--- callback that never answers is far worse than one that answers badly. CEF allows six
--- concurrent connections per host, so six unanswered posts and the panel cannot talk to
--- Lua at all: volume drags, typing and transport presses queue up behind them and the
--- whole UI goes to treacle.
local function serverCallback(name, ...)
    local ok, reply = pcall(lib.callback.await, name, false, ...)
    if ok then return reply end

    print(('[lwk_music] server callback %s failed: %s'):format(name, tostring(reply)))
    return nil
end

-- ── Panel ─────────────────────────────────────────────────────────────────

--- Everything the panel needs to draw itself from cold: the player's library, their
--- settings, the curated stations, and whatever the vehicle they are in is playing.
local function buildPanelState()
    -- Always the vehicle the player is sitting in: the panel does not open on foot, so
    -- there is no other stereo it could be describing.
    local payload = GetLocalVehiclePayload()

    return {
        library = GetLibrary(),
        settings = GetSettings(),
        canControl = CanControlStereo(),
        inVehicle = Music.vehicle ~= 0,
        nowPlaying = payload and {
            videoId = payload.videoId,
            title = payload.title,
            author = payload.author,
            art = payload.art,
            duration = payload.duration,
            paused = payload.paused == true,
            position = ComputePosition(payload),
            -- Two lists: what the player queued by hand, and the rest of whatever
            -- collection is playing. See startTrack in server/main.lua.
            queue = payload.queue or {},
            upNext = payload.upNext or {},
            contextName = payload.contextName or '',
            shuffle = payload.shuffle == true,
            repeatMode = payload.repeatMode or 'off',
        } or nil,
    }
end

function OpenPanel()
    if Music.panelOpen then return end
    -- The stereo belongs to a vehicle, so the panel only exists inside one. Pressing the
    -- keybind on foot does nothing at all — no toast, no error; there is nothing to fix.
    -- Music.vehicle is already 0 for a vehicle that cannot have a stereo (see
    -- client/state.lua), so a bicycle counts as being on foot here.
    if Music.vehicle == 0 then return end

    Music.panelOpen = true

    SendNUIMessage({ _type = 'openPanel', state = buildPanelState() })
    syncNuiFocus()
    SyncWidget()
end

function ClosePanel()
    if not Music.panelOpen then return end
    Music.panelOpen = false

    SendNUIMessage({ _type = 'closePanel' })
    syncNuiFocus()
    SyncWidget()
end

function TogglePanel()
    if Music.panelOpen then ClosePanel() else OpenPanel() end
end

-- ── Commands and keybinds ─────────────────────────────────────────────────

RegisterCommand('radio', function()
    TogglePanel()
end, false)

if Config.keybind and Config.keybind ~= '' then
    RegisterKeyMapping('radio', 'Open car stereo', 'keyboard', Config.keybind)
end

RegisterCommand('radiotoggle', function()
    if not CanControlStereo() then return end
    TriggerServerEvent('lwk_music:setPaused', VehToNet(Music.vehicle), nil)
end, false)

if Config.keybindPlayPause and Config.keybindPlayPause ~= '' then
    RegisterKeyMapping('radiotoggle', 'Stereo: play/pause', 'keyboard', Config.keybindPlayPause)
end

RegisterCommand('radioskip', function()
    if not CanControlStereo() then return end
    TriggerServerEvent('lwk_music:skip', VehToNet(Music.vehicle))
end, false)

if Config.keybindSkip and Config.keybindSkip ~= '' then
    RegisterKeyMapping('radioskip', 'Stereo: next track', 'keyboard', Config.keybindSkip)
end

--- Redeems a share code without opening the panel — which matters, because the panel is
--- car-only and somebody reading a code out to you is not a reason to go and find a car.
RegisterCommand('radiocode', function(_, args)
    local code = args[1]

    if not code or code == '' then
        lib.notify({
            title = 'Playlist codes',
            description = 'Use /radiocode <code> to add a shared playlist to your library.',
            type = 'inform',
        })
        return
    end

    CreateThread(function()
        local reply = serverCallback('lwk_music:redeemCode', code)

        if not reply or not reply.ok then
            lib.notify({
                title = 'Playlist codes',
                description = (reply and reply.error) or 'Could not redeem that code',
                type = 'error',
            })
            return
        end

        local playlist = ImportPlaylist(reply.name, reply.tracks)
        if not playlist then
            lib.notify({
                title = 'Playlist codes',
                description = 'Your playlist limit is full',
                type = 'error',
            })
            return
        end

        lib.notify({
            title = 'Playlist added',
            description = ('%s — %d tracks'):format(playlist.name, #playlist.tracks),
            type = 'success',
        })

        -- The panel reads the library from the state it was handed, so an import made
        -- from the console has to be pushed into it or it stays invisible until reopened.
        if Music.panelOpen then
            SendNUIMessage({ _type = 'panelState', state = buildPanelState() })
        end
    end)
end, false)

--- /radiowidget        drag the now-playing card somewhere else
--- /radiowidget reset  put it back at Config.widgetPosition
RegisterCommand('radiowidget', function(_, args)
    if not Config.showWidget then return end

    -- Moving a card that has been switched off would drag something that vanishes on
    -- the next resync, so say so instead of showing a ghost.
    if not WidgetEnabled() then
        lib.notify({
            title = 'Now-playing card is off',
            description = 'Turn it back on in the radio\'s Settings tab.',
            type = 'error',
        })
        return
    end

    if args[1] == 'reset' then
        GetSettings().widgetOffset = false
        SaveSettings()
        -- Redrawn immediately if the card is on screen, so the reset is visible rather
        -- than only taking effect the next time the widget happens to appear.
        if Music.widgetEditing then
            SendWidgetEdit(true)
        else
            SendNUIMessage({ _type = 'widgetReset', position = Config.widgetPosition })
        end
        return
    end

    setWidgetEditing(not Music.widgetEditing)
end, false)

-- ── NUI callbacks ─────────────────────────────────────────────────────────
-- Every handler calls cb() exactly once, and control actions re-check
-- CanControlStereo() rather than trusting the panel's disabled state — CEF is not a
-- trust boundary, and the server checks again anyway.

--- Resolves the vehicle a control action applies to, or nil if the player has no
--- business issuing one.
local function controlTarget()
    if not CanControlStereo() then return nil end
    if not NetworkGetEntityIsNetworked(Music.vehicle) then return nil end
    return VehToNet(Music.vehicle)
end

RegisterNUICallback('nuiReady', function(_, cb)
    cb('ok')
    -- Push config the page cannot know on its own. The panel state itself is sent on
    -- open, not here — the page is loaded long before anyone presses the keybind.
    SendNUIMessage({
        _type = 'init',
        settings = GetSettings(),
        widgetPosition = Config.widgetPosition,
        widgetAvailable = Config.showWidget == true,
        autoplayAvailable = Config.autoplay == true,
        maxQueue = Config.maxQueue,
        codeLength = Config.shareCodeLength,
    })
end)

RegisterNUICallback('closePanel', function(_, cb)
    cb('ok')
    ClosePanel()
end)

--- Tells a vehicle whether to keep going once its queue runs out.
---
--- The setting is the player's and lives in KVP; the flag it drives lives on the vehicle,
--- because the server is the one that has to act on it and it has to survive the player
--- walking away from a car that is still playing.
function PushAutoplay(netId)
    if not netId then return end
    TriggerServerEvent('lwk_music:setMode', netId, {
        autoplay = GetSettings().autoplay ~= false,
    })
end

RegisterNUICallback('play', function(data, cb)
    cb('ok')
    local parsed = ParseNuiJsonData(data)
    local netId = controlTarget()
    if not parsed or not netId then return end

    local track = SanitizeTrack(parsed.track)
    if not track then return end

    PushRecent(track)

    -- `upNext` is the rest of the collection this came from and replaces whatever was
    -- there; `queue` is only sent by the queue view jumping ahead. Both are forwarded as
    -- sent, including absent, because the server treats absent as "leave that list".
    TriggerServerEvent('lwk_music:play', netId, track, {
        upNext = parsed.upNext,
        contextName = parsed.contextName,
        queue = parsed.queue,
    })

    -- Autoplay is stored on the vehicle, but it is this player's preference, so it is
    -- re-asserted on every start rather than left to whatever the last driver wanted.
    -- Safe to send immediately: events from one client arrive in order, so the record
    -- this refers to has already been created by the play above.
    PushAutoplay(netId)
end)

RegisterNUICallback('setPaused', function(data, cb)
    cb('ok')
    local parsed = ParseNuiJsonData(data)
    local netId = controlTarget()
    if not netId then return end
    TriggerServerEvent('lwk_music:setPaused', netId, parsed and parsed.paused)
end)

RegisterNUICallback('skip', function(_, cb)
    cb('ok')
    local netId = controlTarget()
    if netId then TriggerServerEvent('lwk_music:skip', netId) end
end)

RegisterNUICallback('previous', function(_, cb)
    cb('ok')
    local netId = controlTarget()
    if netId then TriggerServerEvent('lwk_music:previous', netId) end
end)

RegisterNUICallback('seek', function(data, cb)
    cb('ok')
    local parsed = ParseNuiJsonData(data)
    local netId = controlTarget()
    if not parsed or not netId then return end
    TriggerServerEvent('lwk_music:seek', netId, tonumber(parsed.position) or 0)
end)

RegisterNUICallback('setQueue', function(data, cb)
    cb('ok')
    local parsed = ParseNuiJsonData(data)
    local netId = controlTarget()
    if not parsed or not netId then return end
    -- One table rather than two arguments: the panel only ever changes one of the lists,
    -- so the other is nil, and a nil argument in the middle of an event does not survive
    -- the trip reliably.
    TriggerServerEvent('lwk_music:setQueue', netId, {
        queue = parsed.queue,
        upNext = parsed.upNext,
    })
end)

RegisterNUICallback('addToQueue', function(data, cb)
    cb('ok')
    local parsed = ParseNuiJsonData(data)
    local netId = controlTarget()
    if not parsed or not netId then return end
    TriggerServerEvent('lwk_music:addToQueue', netId, parsed.track)
end)

RegisterNUICallback('setMode', function(data, cb)
    cb('ok')
    local parsed = ParseNuiJsonData(data)
    if not parsed then return end

    -- Shuffle and repeat are stored in two places on purpose: on the vehicle so the
    -- server can advance the queue correctly, and in settings so they persist as the
    -- player's preference across cars.
    local settings = GetSettings()
    if parsed.shuffle ~= nil then settings.shuffle = parsed.shuffle == true end
    if parsed.repeatMode ~= nil then settings.repeatMode = tostring(parsed.repeatMode) end
    SaveSettings()

    local netId = controlTarget()
    if netId then
        -- One table, for the same reason setQueue takes one: only the control that was
        -- pressed is present, and a nil in the middle of an event's arguments does not
        -- survive the trip reliably.
        TriggerServerEvent('lwk_music:setMode', netId, {
            shuffle = parsed.shuffle,
            repeatMode = parsed.repeatMode,
            autoplay = parsed.autoplay,
        })
    end
end)

--- Master volume is purely local — it scales the falloff curve, it is not part of the
--- shared playback state. Two people in the same car can run different volumes.
RegisterNUICallback('setVolume', function(data, cb)
    cb('ok')
    local parsed = ParseNuiJsonData(data)
    if not parsed then return end

    GetSettings().volume = Clamp(tonumber(parsed.volume) or Config.defaultVolume, 0.0, 1.0)
    SaveSettings()
end)

RegisterNUICallback('search', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    local query = parsed and tostring(parsed.query or '') or ''

    if query == '' then
        cb({ ok = true, results = {} })
        return
    end

    -- Answered through the callback rather than a SendNUIMessage so the panel can tie
    -- the response to the request that asked for it and drop stale ones.
    local results = serverCallback('lwk_music:search', query)
    cb(results or { ok = false, error = 'no response', results = {} })
end)

--- Turns a station's list of search terms into real tracks. See the note on
--- lwk_music:resolveStation for why stations are written as terms and not video IDs.
RegisterNUICallback('resolveStation', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    local queries = parsed and parsed.queries

    if type(queries) ~= 'table' or #queries == 0 then
        cb({ ok = false, error = 'That station is empty', tracks = {} })
        return
    end

    local reply = serverCallback('lwk_music:resolveStation', queries)
    cb(reply or { ok = false, error = 'no response', tracks = {} })
end)

RegisterNUICallback('resolve', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    local id = parsed and ExtractVideoId(parsed.url or parsed.videoId)

    if not id then
        cb({ ok = false, error = 'Not a YouTube link' })
        return
    end

    local track = serverCallback('lwk_music:resolve', id)
    cb(track or { ok = false, error = 'Could not load that video' })
end)

--- A pasted link with a list= on it. Answered with the tracks rather than saved anywhere:
--- the player decides whether it becomes a playlist of theirs or is just played through
--- once, and that decision is `importPlaylist` below.
RegisterNUICallback('resolvePlaylist', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    local id = parsed and ExtractPlaylistId(parsed.url)

    if not id then
        cb({ ok = false, error = 'Not a YouTube playlist link', tracks = {} })
        return
    end

    local reply = serverCallback('lwk_music:resolvePlaylist', id)
    cb(reply or { ok = false, error = 'Could not load that playlist', tracks = {} })
end)


-- ── Library callbacks ─────────────────────────────────────────────────────
-- These only touch KVP, so they answer immediately with the updated library and the
-- panel re-renders from it. Returning the whole record avoids the UI and the store
-- drifting apart after a partial update.

local function libraryReply(cb, extra)
    local reply = { ok = true, library = GetLibrary() }
    if extra then
        for k, v in pairs(extra) do reply[k] = v end
    end
    cb(reply)
end

RegisterNUICallback('toggleLike', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    local liked = parsed and ToggleLiked(parsed.track) or false
    libraryReply(cb, { liked = liked })
end)

RegisterNUICallback('createPlaylist', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    local playlist = CreatePlaylist(parsed and parsed.name)
    if not playlist then
        cb({ ok = false, error = 'Playlist limit reached' })
        return
    end
    libraryReply(cb, { playlistId = playlist.id })
end)

RegisterNUICallback('renamePlaylist', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    if parsed then RenamePlaylist(parsed.id, parsed.name) end
    libraryReply(cb)
end)

RegisterNUICallback('deletePlaylist', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    if parsed then DeletePlaylist(parsed.id) end
    libraryReply(cb)
end)

RegisterNUICallback('addToPlaylist', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    if parsed then AddToPlaylist(parsed.id, parsed.track) end
    libraryReply(cb)
end)

RegisterNUICallback('removeFromPlaylist', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    if parsed then RemoveFromPlaylist(parsed.id, parsed.index) end
    libraryReply(cb)
end)

RegisterNUICallback('reorderPlaylist', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    if parsed then ReorderPlaylist(parsed.id, parsed.order) end
    libraryReply(cb)
end)

--- Saves an already-resolved YouTube playlist into the library. The tracks came from the
--- server a moment ago, but they arrive here by way of the page, so ImportPlaylist
--- re-sanitizes every one of them rather than trusting the round trip.
RegisterNUICallback('importPlaylist', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    local tracks = parsed and parsed.tracks

    if type(tracks) ~= 'table' or #tracks == 0 then
        cb({ ok = false, error = 'That playlist is empty' })
        return
    end

    local playlist = ImportPlaylist(parsed.name, tracks)
    if not playlist then
        cb({ ok = false, error = 'Playlist limit reached' })
        return
    end

    libraryReply(cb, { playlistId = playlist.id, name = playlist.name })
end)

-- ── Share codes ───────────────────────────────────────────────────────────
-- The playlist itself never leaves this machine except as the snapshot behind a code.
-- These two are the only paths that put a library out where another player can see it.

RegisterNUICallback('sharePlaylist', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    local id = parsed and tostring(parsed.id or '')

    -- Liked Songs is a real collection to the player, so it shares like a playlist even
    -- though it is not one in the record.
    local name, tracks
    if id == 'liked' then
        name, tracks = 'Liked Songs', GetLibrary().liked
    else
        local playlist = FindPlaylist(id)
        if playlist then name, tracks = playlist.name, playlist.tracks end
    end

    if not tracks then
        cb({ ok = false, error = 'That playlist is gone' })
        return
    end

    local reply = serverCallback('lwk_music:createCode', {
        source = id,
        name = name,
        tracks = tracks,
    })

    cb(reply or { ok = false, error = 'Sharing is not available right now' })
end)

RegisterNUICallback('revokeCode', function(data, cb)
    local parsed = ParseNuiJsonData(data)
    local reply = serverCallback('lwk_music:revokeCode', parsed and parsed.code)
    cb(reply or { ok = false })
end)

RegisterNUICallback('redeemCode', function(data, cb)
    local parsed = ParseNuiJsonData(data)

    local reply = serverCallback('lwk_music:redeemCode', parsed and parsed.code)
    if not reply or not reply.ok then
        cb(reply or { ok = false, error = 'Playlist codes are not available right now' })
        return
    end

    local playlist = ImportPlaylist(reply.name, reply.tracks)
    if not playlist then
        cb({ ok = false, error = 'Playlist limit reached' })
        return
    end

    libraryReply(cb, { playlistId = playlist.id, name = playlist.name })
end)

RegisterNUICallback('saveSetting', function(data, cb)
    cb('ok')
    local parsed = ParseNuiJsonData(data)
    if not parsed or type(parsed.key) ~= 'string' then return end

    -- Whitelisted so the page cannot write arbitrary keys into the saved record.
    local ALLOWED = {
        lastView = true, shuffle = true, repeatMode = true,
        showWidget = 'boolean', muteOthers = 'boolean', othersVolume = 'unit',
        autoplay = 'boolean',
    }
    local allowed = ALLOWED[parsed.key]
    if not allowed then return end

    -- Anything declared with a type is coerced to it. `showWidget` is read back as a
    -- strict `~= false`, so a string 'false' arriving from CEF would read as on, and a
    -- volume is multiplied into the falloff curve, where a string or a 40 would be a
    -- Lua error or a very loud surprise.
    local value = parsed.value
    if allowed == 'boolean' then
        value = value == true
    elseif allowed == 'unit' then
        value = Clamp(tonumber(value) or 1.0, 0.0, 1.0)
    end

    GetSettings()[parsed.key] = value
    SaveSettings()

    -- The card is hidden while the panel is up, so this only matters once the panel
    -- closes — but ClosePanel resyncs anyway, and doing it here too means the setting
    -- also lands when the panel is somehow not the thing that changed it.
    if parsed.key == 'showWidget' then SyncWidget() end

    -- Whereas this one has to reach the car now: the switch is most likely being flipped
    -- because the stereo is about to run out, not before the next thing is played.
    if parsed.key == 'autoplay' then PushAutoplay(controlTarget()) end
end)

--- Both posted by the Settings view, which is the only place the card's position can be
--- changed without knowing the command exists.
RegisterNUICallback('moveWidget', function(_, cb)
    cb('ok')
    if not WidgetEnabled() then return end

    -- The panel has to go first: it covers the screen the card is being placed on, and
    -- move mode wants the cursor for the drag.
    ClosePanel()
    setWidgetEditing(true)
end)

RegisterNUICallback('resetWidget', function(_, cb)
    cb('ok')
    GetSettings().widgetOffset = false
    SaveSettings()
    SendNUIMessage({ _type = 'widgetReset', position = Config.widgetPosition })
end)

--- Posted on every drag release. The page is not trusted with the value: anything
--- unparseable is dropped, and the fraction is clamped so a bad number cannot park the
--- card off screen where nothing but /radiowidget reset could retrieve it.
RegisterNUICallback('widgetMoved', function(data, cb)
    cb('ok')
    local parsed = ParseNuiJsonData(data)
    if not parsed then return end

    local x, y = tonumber(parsed.x), tonumber(parsed.y)
    if not x or not y then return end

    local function clamp01(v)
        if v < 0 then return 0 end
        if v > 1 then return 1 end
        return v
    end

    GetSettings().widgetOffset = { x = clamp01(x), y = clamp01(y) }
    SaveSettings()
end)

RegisterNUICallback('widgetEditDone', function(_, cb)
    cb('ok')
    setWidgetEditing(false)
end)

-- ── Live updates into an open panel ───────────────────────────────────────

AddEventHandler('lwk_music:sourcesChanged', function()
    if not Music.panelOpen then return end
    SendNUIMessage({ _type = 'panelState', state = buildPanelState() })
end)

OnVehicleChanged(function()
    if not Music.panelOpen then return end

    -- Getting out closes the panel, for the same reason the keybind will not open it out
    -- there: there is no stereo to be looking at. Leaving it up would also hold the
    -- cursor over a player who is now on foot.
    if Music.vehicle == 0 then
        ClosePanel()
        return
    end

    SendNUIMessage({ _type = 'panelState', state = buildPanelState() })
end)

-- ── Exports ───────────────────────────────────────────────────────────────

function IsRadioOpen()
    return Music.panelOpen
end

function GetNowPlaying()
    return GetLocalVehiclePayload()
end

function IsVehicleRadioActive(veh)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return false end
    if not NetworkGetEntityIsNetworked(veh) then return false end
    local source = MusicSources[VehToNet(veh)]
    return source ~= nil and source.payload ~= nil and source.payload.paused ~= true
end

exports('IsRadioOpen', IsRadioOpen)
exports('GetNowPlaying', GetNowPlaying)
exports('IsVehicleRadioActive', IsVehicleRadioActive)

-- ── Teardown ──────────────────────────────────────────────────────────────

AddEventHandler('onResourceStop', function(resource)
    if resource ~= GetCurrentResourceName() then return end
    -- A stuck cursor survives the resource dying, so this has to run unconditionally.
    forceNuiFocusOff()
    FlushSaves()
end)
