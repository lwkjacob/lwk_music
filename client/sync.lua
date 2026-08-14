--[[
    lwk_music - playback state replication and clock sync

    The server owns one playback record per vehicle and publishes it on that entity's
    statebag, so it scopes to nearby clients automatically. This file keeps a cache of
    the records currently in scope, works out the server clock offset so every client
    can compute the same playback position from the same `startedAtMs`, and nudges the
    local player back into time when it drifts.

    Loaded before client/audio.lua, which reads MusicSources every tick.
]]

--- netId -> { netId, veh, payload, seenAt }
MusicSources = {}

--- Difference between the server's clock and ours, in ms. Playback position is derived
--- from it, so a bad offset means everyone hears the same song at a different point.
local clockOffset = 0
local clockSynced = false

-- ── Clock ─────────────────────────────────────────────────────────────────

--- Best-of-N round trips. Network jitter is one-sided — a sample can be late but never
--- early — so the lowest-RTT sample is the closest to the truth, and averaging would
--- just fold the outliers back in.
local function syncClock()
    local best = nil

    for _ = 1, Config.clockSamples do
        local sentAt = GetGameTimer()
        local serverMs = lib.callback.await('lwk_music:getTime', false)
        local rtt = GetGameTimer() - sentAt

        if type(serverMs) == 'number' and (not best or rtt < best.rtt) then
            -- The reply was generated roughly halfway through the round trip.
            best = { rtt = rtt, offset = serverMs - (sentAt + rtt / 2) }
        end
        Wait(100)
    end

    if best then
        clockOffset = best.offset
        clockSynced = true
        MusicDebug('clock synced: offset %.0f ms (rtt %d ms)', best.offset, best.rtt)
    end
end

function ServerNowMs()
    return GetGameTimer() + clockOffset
end

function IsClockSynced()
    return clockSynced
end

--- Where a track should be right now, in seconds. Paused records carry their own
--- position so this stays correct for as long as they stay paused.
function ComputePosition(payload)
    if not payload then return 0 end
    if payload.paused then return payload.pausedPos or 0 end

    local pos = (ServerNowMs() - (payload.startedAtMs or 0)) / 1000
    return math.max(0, pos)
end

-- ── Statebag cache ────────────────────────────────────────────────────────

--- Resolving a netId to a local entity can fail briefly while the vehicle is still
--- streaming in, so the entity is looked up lazily rather than cached at change time.
function GetSourceEntity(source)
    if source.veh and source.veh ~= 0 and DoesEntityExist(source.veh) then
        return source.veh
    end
    if not NetworkDoesNetworkIdExist(source.netId) then return 0 end
    source.veh = NetToVeh(source.netId)
    return source.veh
end

--- Puts back the artwork the server left off the wire.
---
--- Every consumer downstream — the widget, the panel, the iframe — reads `art` off these
--- tracks, and this is the one place a record arrives, so filling it in here means none
--- of them has to know it was ever missing.
local function hydrateArt(payload)
    payload.art = ThumbUrl(payload.videoId)

    for _, list in ipairs({ payload.queue, payload.upNext, payload.history }) do
        if type(list) == 'table' then
            for _, track in ipairs(list) do
                if type(track) == 'table' then track.art = ThumbUrl(track.videoId) end
            end
        end
    end
end

AddStateBagChangeHandler(Config.stateBagKey, nil, function(bagName, _, value)
    local netId = tonumber(bagName:match('^entity:(%d+)$'))
    if not netId then return end

    if type(value) ~= 'table' or not value.videoId then
        if MusicSources[netId] then
            MusicDebug('source %d cleared', netId)
            MusicSources[netId] = nil
            TriggerEvent('lwk_music:sourcesChanged')
        end
        return
    end

    hydrateArt(value)

    local existing = MusicSources[netId]
    MusicSources[netId] = {
        netId = netId,
        veh = existing and existing.veh or 0,
        payload = value,
        seenAt = GetGameTimer(),
    }

    MusicDebug('source %d -> %s (%s)', netId, value.videoId, value.title or '?')
    TriggerEvent('lwk_music:sourcesChanged')
end)

--- Statebags do not fire a change when an entity simply leaves scope, so stale sources
--- have to be swept out. Without this, a car that despawned 200 m away stays in the
--- arbitration list forever and can win it once the player walks back to where it was.
CreateThread(function()
    while true do
        Wait(2000)
        local dirty = false
        for netId, source in pairs(MusicSources) do
            if not NetworkDoesNetworkIdExist(netId) then
                MusicSources[netId] = nil
                dirty = true
            else
                source.veh = 0  -- force a re-resolve; the handle changes across streaming
            end
        end
        if dirty then TriggerEvent('lwk_music:sourcesChanged') end
    end
end)

--- Playback state for the vehicle the player is currently in, or nil.
function GetLocalVehiclePayload()
    if Music.vehicle == 0 then return nil end
    if not NetworkGetEntityIsNetworked(Music.vehicle) then return nil end

    local netId = VehToNet(Music.vehicle)
    local source = MusicSources[netId]
    return source and source.payload or nil
end

-- ── Engine reporting ──────────────────────────────────────────────────────
--
-- Whether a car you have stepped out of keeps playing depends on whether you left the
-- engine running, and the server cannot count on being able to read that. So the person
-- who just got out tells it: once on the way out, and then on repeat for as long as that
-- car is still in scope with a live stereo. Repeating matters twice over — an engine that
-- cuts out later has to stop the music too, and a single report is a single point of
-- failure (see REPORT_INTERVAL_MS).

-- Re-sent on this cadence even when the answer has not changed. A report can be dropped
-- at the far end — during the exit animation the server may still have the ped in the
-- driver seat — and a protocol that only ever speaks on change has no way back from
-- that: it has already said the one thing it had to say.
local REPORT_INTERVAL_MS = 2000

local watchedNetId = nil
local watchedEngine = nil
local watchedAt = 0
local wasDriver = false

local function reportEngine(netId, running)
    local now = GetGameTimer()
    if watchedEngine == running and (now - watchedAt) < REPORT_INTERVAL_MS then return end

    watchedEngine = running
    watchedAt = now
    MusicDebug('engine report: source %d running=%s', netId, tostring(running))
    TriggerServerEvent('lwk_music:reportEngine', netId, running)
end

local function stopWatching()
    watchedNetId = nil
    watchedEngine = nil
    watchedAt = 0
end

OnVehicleChanged(function(veh, driver, previous)
    -- Only the driver reports. A passenger getting out of a car someone else is still
    -- driving has nothing to say about its engine, and the server would reject it anyway.
    if wasDriver and previous ~= 0 and previous ~= veh
        and DoesEntityExist(previous) and NetworkGetEntityIsNetworked(previous) then
        watchedNetId = VehToNet(previous)
        watchedEngine = nil
        reportEngine(watchedNetId, GetIsVehicleEngineRunning(previous))
    end

    -- Getting into anything hands the engine back to whoever is driving it.
    if veh ~= 0 then stopWatching() end

    wasDriver = driver
end)

CreateThread(function()
    while true do
        -- Faster than the report cadence: a normal tap-to-exit shuts the engine off a
        -- moment after the ped is clear of the door, and that turns into how long the
        -- music keeps playing out of a car you meant to switch off.
        Wait(500)

        if watchedNetId then
            local source = MusicSources[watchedNetId]
            local veh = source and GetSourceEntity(source) or 0

            if veh == 0 or not DoesEntityExist(veh) then
                -- Car gone, or its stereo was cleared: nothing left to report on.
                stopWatching()
            else
                reportEngine(watchedNetId, GetIsVehicleEngineRunning(veh))
            end
        end
    end
end)

CreateThread(function()
    -- Give the session a moment to settle; callbacks fired during the join storm come
    -- back with wildly inflated RTTs and would poison the offset.
    Wait(3000)
    syncClock()

    -- Drift is measured against whatever the audio engine reports it is actually
    -- playing. The engine answers asynchronously, so this only asks; the correction
    -- happens in client/audio.lua when the answer arrives.
    while true do
        Wait(Config.driftCheckMs)
        if clockSynced and MusicActiveSource then
            RequestDriftCheck()
        end
    end
end)

--- Periodic re-sync. Client and server clocks drift apart over a long session, and a
--- player who joined during a hitch may have a poor initial offset.
CreateThread(function()
    while true do
        Wait(300000)  -- 5 minutes
        syncClock()
    end
end)
