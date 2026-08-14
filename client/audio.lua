--[[
    lwk_music - positional volume and source arbitration

    There is exactly one YouTube iframe per client, so exactly one vehicle's stereo can
    be audible at a time. Every tick this file scores each playback source in scope by
    how loud it should be from where the listener is standing, plays the loudest one,
    and crossfades when the winner changes.

    YouTube's iframe is cross-origin, so setVolume() is the only handle we have — no
    filtering, no panning. The falloff curve in Config.falloff is doing all the work of
    selling distance, so it is tuned by ear.
]]

--- netId of the source the engine is currently playing, or nil.
MusicActiveSource = nil

local lastSentVolume = -1
local lastSentVideoId = nil
local driftPending = false

--- `startedAtMs` of the record the engine was last aligned to. A seek re-anchors that
--- without changing the track, so it is the only thing that says the timeline moved.
local lastTimeline = nil

-- ── Volume model ──────────────────────────────────────────────────────────

--- 0.0 (sealed) to 1.0 (fully open). Broken or rolled-down windows, open doors and a
--- dropped convertible roof all let the music out; IsVehicleWindowIntact reports false
--- for both broken and lowered, which is exactly the behaviour we want here.
local function opennessRatio(veh)
    local open, total = 0, 0

    for i = 0, 3 do
        total = total + 1
        if not IsVehicleWindowIntact(veh, i) then open = open + 1 end
    end

    -- Doors 0-3 only: the hood and boot are not how sound escapes a cabin.
    for i = 0, 3 do
        total = total + 1
        if GetVehicleDoorAngleRatio(veh, i) > 0.1 then open = open + 1 end
    end

    -- A dropped roof counts for as much as everything else combined — a convertible
    -- with the top down is effectively an open speaker.
    local roof = GetConvertibleRoofState(veh)
    if roof == 2 or roof == 1 then
        total = total + 8
        open = open + 8
    end

    if total == 0 then return 0.0 end
    return open / total
end

--- How loud this source should be for the local listener, 0.0 - 1.0.
local function volumeFor(source)
    local payload = source.payload
    if not payload or payload.paused then return 0.0 end

    local veh = GetSourceEntity(source)
    if veh == 0 or not DoesEntityExist(veh) then return 0.0 end

    local f = Config.falloff
    local master = GetSettings().volume or Config.defaultVolume

    if veh == Music.vehicle then
        return Clamp(master * f.cabinGain, 0.0, 1.0)
    end

    -- Measured from the camera, not the ped: in a cinematic or hood cam the player's
    -- ears are where they are looking from, and using the ped makes third person feel
    -- wrong as the camera swings out.
    -- Not the player's own stereo, so their preference about other people's music
    -- applies. Checked before the distance maths purely to skip it when muted.
    local settings = GetSettings()
    if settings.muteOthers then return 0.0 end
    local others = tonumber(settings.othersVolume)
    if others == nil then others = 1.0 end
    if others <= 0.0 then return 0.0 end

    local dist = #(GetGameplayCamCoord() - GetEntityCoords(veh))
    if dist >= f.maxDist then return 0.0 end

    local linear = 1.0 - (dist / f.maxDist)
    local v = master * others * f.outsideMax * (linear ^ f.curveExp)

    -- Openness only matters from outside; inside the cabin you already hear everything.
    v = v * Lerp(1.0, f.openBoost, opennessRatio(veh))

    return Clamp(v, 0.0, 1.0)
end

--- Loudest source wins. Ties do not matter in practice — two stereos at identical
--- volume are the same distance away, so either choice sounds the same.
local function pickSource()
    local best, bestVol = nil, 0.0

    for _, source in pairs(MusicSources) do
        local v = volumeFor(source)
        if v > bestVol then
            best, bestVol = source, v
        end
    end

    return best, bestVol
end

-- ── Engine messaging ──────────────────────────────────────────────────────

local function sendVolume(vol)
    if math.abs(vol - lastSentVolume) < Config.volumeEpsilon then return end
    lastSentVolume = vol
    SendNUIMessage({ _type = 'volume', value = vol })
end

--- Hands the engine a new track. `position` is where playback should start, which for
--- a track already in progress on someone else's stereo is mid-song.
local function loadTrack(payload, position, vol)
    lastSentVideoId = payload.videoId
    lastSentVolume = vol
    -- Loading already starts at the right place, so the tick must not immediately
    -- follow it with a seek to the same position.
    lastTimeline = payload.startedAtMs
    SendNUIMessage({
        _type = 'play',
        videoId = payload.videoId,
        title = payload.title,
        author = payload.author,
        art = payload.art,
        duration = payload.duration,
        position = position,
        volume = vol,
        fadeMs = Config.sourceSwitchFadeMs,
    })
end

local function stopEngine()
    if not lastSentVideoId then return end
    lastSentVideoId = nil
    lastSentVolume = -1
    lastTimeline = nil
    SendNUIMessage({ _type = 'stop', fadeMs = Config.sourceSwitchFadeMs })
end

--- Asks the engine where it actually is. Answered by the reportPosition NUI callback
--- below, because the iframe API cannot be read synchronously from Lua.
function RequestDriftCheck()
    if driftPending then return end
    driftPending = true
    SendNUIMessage({ _type = 'queryPosition' })
end

RegisterNUICallback('reportPosition', function(data, cb)
    cb('ok')
    driftPending = false

    local parsed = ParseNuiJsonData(data)
    if not parsed or not MusicActiveSource then return end

    local source = MusicSources[MusicActiveSource]
    if not source or not source.payload then return end
    if source.payload.videoId ~= parsed.videoId then return end

    local expected = ComputePosition(source.payload)
    local actual = tonumber(parsed.position) or 0
    local drift = expected - actual

    -- Seeking is audible, so anything inside tolerance is left alone. A track that has
    -- run past its own duration is a finished track, not drift — the server advances
    -- the queue for that.
    if source.payload.duration and source.payload.duration > 0
        and expected > source.payload.duration then
        return
    end

    if math.abs(drift) > Config.driftToleranceSec then
        MusicDebug('drift %.2fs, resyncing to %.2f', drift, expected)
        SendNUIMessage({ _type = 'seek', position = expected })
    end
end)

--- The engine reports a track ending so the driver's client can ask the server to
--- advance. Only the driver does this: if every listener reported it, the server would
--- get one advance request per player in earshot.
RegisterNUICallback('trackEnded', function(data, cb)
    cb('ok')

    local parsed = ParseNuiJsonData(data)
    if not parsed or not MusicActiveSource then return end
    if not Music.isDriver or Music.vehicle == 0 then return end
    if not NetworkGetEntityIsNetworked(Music.vehicle) then return end
    if VehToNet(Music.vehicle) ~= MusicActiveSource then return end

    TriggerServerEvent('lwk_music:trackEnded', MusicActiveSource, parsed.videoId)
end)

-- ── Tick ──────────────────────────────────────────────────────────────────

CreateThread(function()
    while true do
        Wait(Config.volumeTickMs)

        -- Positions are meaningless before the clock is measured; starting playback
        -- with a bad offset means seeking again a second later.
        if IsClockSynced() then
            local source, vol = pickSource()

            if not source then
                if MusicActiveSource then
                    MusicActiveSource = nil
                    stopEngine()
                end
            else
                local payload = source.payload
                local switched = MusicActiveSource ~= source.netId
                local retracked = payload.videoId ~= lastSentVideoId

                if switched or retracked then
                    MusicActiveSource = source.netId
                    loadTrack(payload, ComputePosition(payload), vol)
                    TriggerEvent('lwk_music:nowPlayingChanged', payload)
                else
                    -- A seek moves the track without changing which track it is, so
                    -- neither check above notices and the engine keeps playing from where
                    -- it was. Only the drift check used to catch that, up to
                    -- Config.driftCheckMs later — which is what made clicking ahead in a
                    -- song feel like it had been ignored. Restarting the current track
                    -- with `previous` re-anchors the same way and lands here too.
                    if payload.startedAtMs ~= lastTimeline then
                        lastTimeline = payload.startedAtMs
                        local position = ComputePosition(payload)
                        MusicDebug('timeline moved on source %d, seeking to %.2f',
                            source.netId, position)
                        SendNUIMessage({ _type = 'seek', position = position })
                    end
                    sendVolume(vol)
                end
            end
        end
    end
end)

--- Nothing should keep playing once the resource is gone.
AddEventHandler('onResourceStop', function(resource)
    if resource ~= GetCurrentResourceName() then return end
    MusicActiveSource = nil
end)
