--[[
    lwk_music - authoritative playback state

    One record per vehicle, published on that entity's statebag so it replicates to
    whoever is nearby without this file tracking scope itself.

    Everything a client sends is treated as a request. The server checks that the sender
    is actually the driver of the vehicle they named, that the track is a real YouTube
    ID, and that the queue is a sane size, before any of it becomes state. The panel
    disables controls for passengers, but that is presentation — this is the rule.
]]

--- netId -> playback record. Mirrors what is on the statebag; kept separately so the
--- server can read and mutate a field without decoding the bag every time.
local radios = {}

--- netId -> boolean, engine state as last reported by a client standing next to an
--- unattended car. See the note on lwk_music:reportEngine for why this is not read
--- server-side. No expiry: the engine does not change on its own, so the last thing
--- anybody saw stays true until somebody sees otherwise.
local engineReports = {}

--- Debug print, gated on Config.debug. Mirrors MusicDebug on the client, which this file
--- cannot see — client/utils.lua is not a shared script.
local function MusicDebugSv(fmt, ...)
    if not Config.debug then return end
    local ok, msg = pcall(string.format, fmt, ...)
    print(('[lwk_music] %s'):format(ok and msg or fmt))
end

local function nowMs()
    -- os.time() is second-resolution, which is far too coarse for playback position.
    -- GetGameTimer() on the server is monotonic since server start; clients measure
    -- their offset against it in client/sync.lua, so the origin does not matter.
    return GetGameTimer()
end

local function isBlocked(videoId)
    for _, id in ipairs(Config.blockedVideoIds or {}) do
        if id == videoId then return true end
    end
    return false
end

local function validVideoId(id)
    return type(id) == 'string' and #id == 11 and id:match('^[%w_%-]+$') ~= nil
        and not isBlocked(id)
end

--- Normalizes anything client-supplied into the exact track shape the statebag carries.
--- Returns nil for anything that fails, which every caller treats as "ignore this".
---
--- Note what is not here: artwork. Every thumbnail URL YouTube hands out is derivable
--- from the video id, so carrying one would be ~60 bytes of nothing new per track, on a
--- record that can hold a hundred of them and is replicated to everybody nearby. The
--- client rebuilds them in client/sync.lua as the bag arrives.
local function sanitizeTrack(t)
    if type(t) ~= 'table' or not validVideoId(t.videoId) then return nil end

    local duration = tonumber(t.duration) or 0
    if Config.maxTrackDuration > 0 and duration > Config.maxTrackDuration then
        return nil
    end

    return {
        videoId = t.videoId,
        title = tostring(t.title or 'Unknown title'):sub(1, 200),
        author = tostring(t.author or 'Unknown artist'):sub(1, 200),
        duration = duration,
    }
end

local function sanitizeQueue(q)
    local out = {}
    if type(q) ~= 'table' then return out end
    for _, entry in ipairs(q) do
        local track = sanitizeTrack(entry)
        if track then
            out[#out + 1] = track
            if #out >= Config.maxQueue then break end
        end
    end
    return out
end

--- The one place state reaches clients. Writing nil clears the bag, which is what the
--- client treats as "this vehicle has no stereo".
local function publish(netId)
    local entity = NetworkGetEntityFromNetworkId(netId)
    if entity == 0 or not DoesEntityExist(entity) then
        radios[netId] = nil
        return
    end
    Entity(entity).state:set(Config.stateBagKey, radios[netId], true)
end

--- Resolves the vehicle a player is claiming to control, or nil with a reason.
--- Every state-changing event routes through this; it is the whole authority check.
local function authorize(src, netId)
    netId = tonumber(netId)
    if not netId then return nil end

    local entity = NetworkGetEntityFromNetworkId(netId)
    if entity == 0 or not DoesEntityExist(entity) then return nil end
    if GetEntityType(entity) ~= 2 then return nil end  -- 2 = vehicle

    local ped = GetPlayerPed(src)
    if ped == 0 then return nil end

    if Config.driverOnly then
        if GetVehiclePedIsIn(ped, false) ~= entity then return nil end
        if GetPedInVehicleSeat(entity, -1) ~= ped then return nil end
    else
        if GetVehiclePedIsIn(ped, false) ~= entity then return nil end
    end

    return netId, entity
end

--- Starts `track` at position 0 right now. `startedAtMs` is the server clock instant
--- that position 0 corresponds to, so any client can derive the current position
--- without the server broadcasting ticks.
---
--- `lists` is { queue, upNext, contextName }, each optional; anything omitted is carried
--- over from the record being replaced. The two lists are kept apart on purpose:
---
---   queue   what somebody deliberately queued. Nothing else ever writes to it, it is
---           drained first and in order, and starting a new playlist leaves it alone.
---   upNext  the rest of whatever collection is playing. Replaced wholesale when a new
---           one starts, and the only list shuffle is allowed to reorder.
---
--- Before this split, playing a playlist dropped the whole thing into one queue, so a
--- song you queued sat behind thirty you did not.
local function startTrack(netId, track, lists, previous)
    local existing = radios[netId]
    lists = lists or {}

    -- Written out rather than folded into the table below: `a and a.x or default` reads
    -- a stored false as unset, and false is the whole point of this one.
    local autoplay = Config.autoplay == true
    if existing and existing.autoplay ~= nil then autoplay = existing.autoplay end

    radios[netId] = {
        videoId = track.videoId,
        title = track.title,
        author = track.author,
        duration = track.duration,
        startedAtMs = nowMs(),
        paused = false,
        pausedPos = 0,
        queue = lists.queue or (existing and existing.queue) or {},
        upNext = lists.upNext or (existing and existing.upNext) or {},
        -- '' is a real value here — it is how "this is not playing from anything" is
        -- said, as opposed to nil meaning "keep whatever it was playing from".
        contextName = lists.contextName ~= nil and lists.contextName
            or (existing and existing.contextName) or nil,
        history = previous or (existing and existing.history) or {},
        shuffle = existing and existing.shuffle or false,
        repeatMode = existing and existing.repeatMode or 'off',
        autoplay = autoplay,
    }
    publish(netId)
end

--- Freezes playback where it currently is. Returns true if anything changed, so callers
--- can skip publishing a record nobody would read differently.
local function pauseRadio(radio)
    if radio.paused then return false end
    radio.pausedPos = (nowMs() - radio.startedAtMs) / 1000
    radio.paused = true
    return true
end

--- Re-anchors the origin so playback picks up where it stopped rather than jumping
--- forward by however long the pause lasted.
local function resumeRadio(radio)
    if not radio.paused then return false end

    local resumeAt = radio.pausedPos or 0

    -- A queue that ran out parks paused at the end of the last track. Resuming from
    -- there would end it again instantly, so pressing play on a finished playlist
    -- replays that track instead of doing nothing.
    if radio.duration and radio.duration > 0 and resumeAt >= radio.duration - 1 then
        resumeAt = 0
    end

    radio.startedAtMs = nowMs() - math.floor(resumeAt * 1000)
    radio.pausedPos = resumeAt
    radio.paused = false
    return true
end

--- Pushes whatever is playing onto the history stack so `previous` has somewhere to go
--- back to. Capped because this record is replicated to every nearby client.
local function pushHistory(radio)
    if not radio.videoId then return end
    radio.history = radio.history or {}
    table.insert(radio.history, 1, {
        videoId = radio.videoId, title = radio.title,
        author = radio.author, duration = radio.duration,
    })
    while #radio.history > 20 do table.remove(radio.history) end
end

-- ── Events ────────────────────────────────────────────────────────────────

--- `lists` is { upNext, contextName, queue } from the panel. Third-party callers that
--- pass a plain array still work: it is read as the collection to play through.
RegisterNetEvent('lwk_music:play', function(netId, track, lists)
    local src = source
    local id, entity = authorize(src, netId)
    if not id then return end

    local clean = sanitizeTrack(track)
    if not clean then return end

    local existing = radios[id]
    local history = existing and existing.history or {}

    -- Whatever was playing goes onto the history stack so `previous` has somewhere to
    -- go back to. Capped because this record is replicated to every nearby client.
    if existing and existing.videoId then
        table.insert(history, 1, {
            videoId = existing.videoId, title = existing.title,
            author = existing.author, duration = existing.duration,
        })
        while #history > 20 do table.remove(history) end
    end

    if type(lists) ~= 'table' then lists = {} end
    if lists[1] ~= nil then lists = { upNext = lists } end

    startTrack(id, clean, {
        -- A new collection replaces Next up and never touches the queue: somebody who
        -- queued three songs and then started a playlist still hears their three first.
        upNext = lists.upNext and sanitizeQueue(lists.upNext) or nil,
        contextName = lists.upNext
            and (type(lists.contextName) == 'string' and lists.contextName:sub(1, 80) or '')
            or nil,
        -- Only the queue view sends this, to drop the tracks it just jumped over.
        queue = lists.queue and sanitizeQueue(lists.queue) or nil,
    }, history)
end)

RegisterNetEvent('lwk_music:setPaused', function(netId, paused)
    local src = source
    local id = authorize(src, netId)
    if not id or not radios[id] then return end

    local radio = radios[id]
    -- nil means toggle: the /radiotoggle command has no idea what the current state is.
    if paused == nil then paused = not radio.paused end
    paused = paused == true
    if paused == radio.paused then return end

    -- A deliberate transport press outranks anything the unattended rules did, in both
    -- directions: pausing by hand must not be undone by getting back in the car, and
    -- pressing play must not be re-paused as if the engine were still off.
    radio.autoPaused = nil

    if paused then pauseRadio(radio) else resumeRadio(radio) end

    publish(id)
end)

RegisterNetEvent('lwk_music:seek', function(netId, position)
    local src = source
    local id = authorize(src, netId)
    if not id or not radios[id] then return end

    local radio = radios[id]
    position = math.max(0, tonumber(position) or 0)
    if radio.duration and radio.duration > 0 then
        position = math.min(position, radio.duration)
    end

    if radio.paused then
        radio.pausedPos = position
    else
        radio.startedAtMs = nowMs() - math.floor(position * 1000)
    end
    publish(id)
end)

--- Takes whatever plays next, removing it from the list it came from.
---
--- The queue always wins, and always in the order it was built: those tracks are there
--- because somebody put them there one at a time, so shuffle has no business reordering
--- them. Shuffle is a property of the collection, and only Next up is one.
local function takeNext(radio)
    local queue = radio.queue or {}
    radio.queue = queue
    if #queue > 0 then
        return table.remove(queue, 1)
    end

    local upNext = radio.upNext or {}
    radio.upNext = upNext
    if #upNext == 0 then return nil end

    local index = 1
    if radio.shuffle and #upNext > 1 then
        index = math.random(#upNext)
    end
    return table.remove(upNext, index)
end

--- netId -> true while a related lookup is out, and netId -> ms of the last one.
---
--- Both exist to keep one car to one lookup. A stereo that runs dry can be told to
--- advance repeatedly — the skip button, and the unattended poll noticing a finished
--- track every second — and without these each of those would fire its own HTTP request
--- for the same video, then race to start a different answer.
local autoplayPending = {}
local lastAutoplay = {}

--- Keeps a stereo that has run out of tracks playing, with something YouTube says is
--- similar to the one that just ended.
---
--- Called from the park branch of advance() and not instead of it: the lookup is a round
--- trip to YouTube, so the stereo parks properly first and this either replaces that a
--- moment later or leaves it parked, which is what it would have been anyway.
local function tryAutoplay(id)
    local radio = radios[id]
    if not radio or not radio.videoId then return end
    if not Config.autoplay or radio.autoplay == false then return end
    if autoplayPending[id] then return end

    if nowMs() - (lastAutoplay[id] or 0) < Config.autoplayCooldownMs then return end
    lastAutoplay[id] = nowMs()
    autoplayPending[id] = true

    -- What the record looked like when the lookup went out. If any of it has changed by
    -- the time the answer lands, somebody has been at the stereo in the meantime and
    -- this answer is no longer wanted.
    local seedId = radio.videoId

    FetchRelated(seedId, function(candidates)
        autoplayPending[id] = nil

        local current = radios[id]
        if not current or current.videoId ~= seedId then return end

        -- Still parked, still empty. Pressing play on the finished track, or queueing
        -- something by hand, are both answers to "what next" that outrank ours.
        if not current.paused or #(current.queue or {}) > 0 or #(current.upNext or {}) > 0 then
            return
        end

        -- Anything already heard this session is skipped, so autoplay moves outward
        -- instead of bouncing between two videos that each recommend the other.
        local heard = { [seedId] = true }
        for _, entry in ipairs(current.history or {}) do heard[entry.videoId] = true end

        for _, candidate in ipairs(candidates) do
            if not heard[candidate.videoId] then
                local clean = sanitizeTrack(candidate)
                if clean then
                    MusicDebugSv('source %d autoplaying %s', id, clean.videoId)
                    pushHistory(current)
                    startTrack(id, clean, { contextName = 'Autoplay' }, current.history)
                    return
                end
            end
        end

        MusicDebugSv('source %d found nothing to autoplay', id)
    end)
end

--- Pulls the next track off the queue and starts it. Shared by the skip event and the
--- driver's end-of-track report so both behave identically.
local function advance(id)
    local radio = radios[id]
    if not radio then return end

    if radio.repeatMode == 'one' and radio.videoId then
        radio.startedAtMs = nowMs()
        radio.paused = false
        radio.pausedPos = 0
        publish(id)
        return
    end

    local nextTrack = takeNext(radio)

    if not nextTrack then
        if radio.repeatMode == 'all' and #(radio.history or {}) > 0 then
            -- Repeat-all with both lists empty: refill Next up from history, oldest
            -- first, so the session loops rather than stopping. It goes to Next up and
            -- not the queue because it is the session repeating itself, not anything
            -- the player asked for a second time.
            local refill = {}
            for i = #radio.history, 1, -1 do
                refill[#refill + 1] = radio.history[i]
            end
            if radio.videoId then
                refill[#refill + 1] = {
                    videoId = radio.videoId, title = radio.title,
                    author = radio.author, duration = radio.duration,
                }
            end
            radio.upNext = refill
            radio.history = {}
            advance(id)
            return
        end

        -- Queue exhausted with repeat off. The record is deliberately kept rather than
        -- cleared: wiping it makes the panel and the widget go blank, which reads as the
        -- stereo having broken rather than the playlist having ended. Parking on the last
        -- track, paused at its end, leaves something to press play on.
        radio.paused = true
        radio.pausedPos = radio.duration or 0
        radio.queue = {}
        radio.upNext = {}
        publish(id)

        -- ...and if autoplay is on, this is where it takes over. After the publish, so
        -- the stereo is in a correct parked state for however long the lookup takes.
        tryAutoplay(id)
        return
    end

    -- takeNext already removed it from whichever list it came from; both are passed
    -- through so the record startTrack builds carries the shortened ones.
    startTrack(id, nextTrack, { queue = radio.queue, upNext = radio.upNext }, radio.history)
end

RegisterNetEvent('lwk_music:skip', function(netId)
    local src = source
    local id = authorize(src, netId)
    if not id or not radios[id] then return end

    pushHistory(radios[id])
    advance(id)
end)

RegisterNetEvent('lwk_music:previous', function(netId)
    local src = source
    local id = authorize(src, netId)
    if not id or not radios[id] then return end

    local radio = radios[id]

    -- Same convention as every other player: past the first few seconds, "previous"
    -- restarts the current track instead of going back one.
    local position = radio.paused and (radio.pausedPos or 0)
        or (nowMs() - radio.startedAtMs) / 1000

    if position > 3 or #(radio.history or {}) == 0 then
        radio.startedAtMs = nowMs()
        radio.pausedPos = 0
        publish(id)
        return
    end

    local previous = table.remove(radio.history, 1)
    if not previous then return end

    -- The track being displaced goes back to the front of Next up so skipping forward
    -- again returns to it. Not the queue: stepping back through a playlist must not
    -- start putting things in a list the player is the only one allowed to write to.
    local upNext = radio.upNext or {}
    if radio.videoId then
        table.insert(upNext, 1, {
            videoId = radio.videoId, title = radio.title,
            author = radio.author, duration = radio.duration,
        })
    end

    startTrack(id, previous, { upNext = upNext }, radio.history)
end)

--- Replaces one or both lists: `lists` is { queue, upNext }, either may be omitted, and
--- omitting one leaves it alone — the panel reorders and removes within a single list at
--- a time. A plain array is read as the queue, which is what this event used to take.
RegisterNetEvent('lwk_music:setQueue', function(netId, lists)
    local src = source
    local id = authorize(src, netId)
    if not id or not radios[id] then return end
    if type(lists) ~= 'table' then return end

    if lists[1] ~= nil then lists = { queue = lists } end

    if lists.queue ~= nil then radios[id].queue = sanitizeQueue(lists.queue) end
    if lists.upNext ~= nil then radios[id].upNext = sanitizeQueue(lists.upNext) end
    publish(id)
end)

--- Appends one track to the queue.
---
--- Deliberately an append rather than the panel sending back a queue with one more track
--- on it: that read-modify-write races with the stereo advancing, and losing that race
--- puts a track that just finished back on the end of the list.
RegisterNetEvent('lwk_music:addToQueue', function(netId, track)
    local src = source
    local id = authorize(src, netId)
    if not id or not radios[id] then return end

    local clean = sanitizeTrack(track)
    if not clean then return end

    local radio = radios[id]
    radio.queue = radio.queue or {}
    if #radio.queue >= Config.maxQueue then return end

    radio.queue[#radio.queue + 1] = clean
    publish(id)
end)

--- `opts` is { shuffle, repeatMode, autoplay }; anything omitted is left as it was.
---
--- One table rather than three arguments because a nil in the middle of an event's
--- arguments does not survive the trip reliably — sending only a repeat mode used to
--- arrive as a shuffle. The old three-argument form is still read, for anything outside
--- this resource that calls the event.
RegisterNetEvent('lwk_music:setMode', function(netId, opts, legacyRepeat)
    local src = source
    local id = authorize(src, netId)
    if not id or not radios[id] then return end

    if type(opts) ~= 'table' then
        opts = { shuffle = opts, repeatMode = legacyRepeat }
    end

    local radio = radios[id]
    if opts.shuffle ~= nil then radio.shuffle = opts.shuffle == true end
    if opts.autoplay ~= nil then radio.autoplay = opts.autoplay == true end

    if opts.repeatMode ~= nil then
        local mode = tostring(opts.repeatMode)
        if mode == 'off' or mode == 'all' or mode == 'one' then
            radio.repeatMode = mode
        end
    end
    publish(id)
end)

--- Reported by the driver's client when the iframe says the video finished. Only the
--- driver sends it, but it is still validated and cross-checked against the track the
--- server thinks is playing — a stale report from a track that already advanced would
--- otherwise skip a second one.
RegisterNetEvent('lwk_music:trackEnded', function(netId, videoId)
    local src = source
    local id = authorize(src, netId)
    if not id or not radios[id] then return end
    if radios[id].videoId ~= videoId then return end

    pushHistory(radios[id])
    advance(id)
end)

lib.callback.register('lwk_music:getTime', function()
    return nowMs()
end)

-- ── Unattended playback ───────────────────────────────────────────────────

--- Is this vehicle's engine running?
---
--- A client report wins over the server-side native, which is the opposite of what you
--- would expect and is deliberate: on the builds that expose GET_IS_VEHICLE_ENGINE_RUNNING
--- at all it answers from vehicle sync data that is not populated for a car nobody is
--- sitting in, so it reports a running engine as off and every abandoned stereo goes
--- quiet. The client report comes from a machine with the car actually streamed in.
---
--- An engine nobody has ever seen counts as off, so a car whose driver disconnected
--- mid-drive goes quiet rather than playing to an empty street forever.
local function engineRunning(netId, entity)
    local reported = engineReports[netId]
    if reported ~= nil then return reported end

    if GetIsVehicleEngineRunning then
        local ok, running = pcall(GetIsVehicleEngineRunning, entity)
        if ok and running ~= nil then return running == true end
    end
    return false
end

--- Decides what an empty driver seat means for this radio.
---
--- The record itself is never dropped here — that is the whole point. Leaving the car
--- used to delete the stereo, which both cut the music dead the instant you stepped out
--- and threw away the queue, so getting back in meant reopening the panel and starting
--- over. Now an unattended stereo keeps its state and only its transport changes: it
--- plays on while the engine runs, parks itself where it was when the engine stops, and
--- picks straight back up when somebody gets in.
local function syncUnattended(netId, entity)
    local radio = radios[netId]
    if not radio then return end

    local function resumeAuto()
        if not radio.autoPaused then return end
        radio.autoPaused = nil
        MusicDebugSv('source %d unparked', netId)
        if resumeRadio(radio) then publish(netId) end
    end

    if GetPedInVehicleSeat(entity, -1) ~= 0 then
        -- Someone is driving again, so anything we parked on their behalf picks back up.
        -- The stored engine report is deliberately left alone rather than cleared as
        -- stale: it is not consulted while the seat is occupied, and clearing it here
        -- would throw away the report that arrives during the exit animation, while the
        -- server still has the ped in the seat.
        resumeAuto()
        return
    end

    local keepPlaying = Config.unattendedPlayback
        and (not Config.unattendedRequiresEngine or engineRunning(netId, entity))

    if not keepPlaying then
        if not radio.paused then
            MusicDebugSv('source %d parked: unattended, engine=%s',
                netId, tostring(engineReports[netId]))
            pauseRadio(radio)
            radio.autoPaused = true
            publish(netId)
        end
        return
    end

    resumeAuto()

    -- End of track. The usual report comes from the driver's client, and there is no
    -- driver, so an unattended stereo has to advance its own queue or it would sit on
    -- a finished video until someone got in.
    if not radio.paused and radio.duration and radio.duration > 0 then
        if (nowMs() - radio.startedAtMs) / 1000 >= radio.duration then
            pushHistory(radio)
            advance(netId)
        end
    end
end

--- Posted by a client that has just stepped out of a car with a stereo running, and
--- then repeated while it watches that car. The engine is not readable server-side on
--- every build, and this is the only thing deciding whether an empty car keeps playing,
--- so it comes from the people who can actually see it.
---
--- Trusted no further than it needs to be: the reporter has to be standing next to the
--- car, and either the driver seat is empty or they are the one in it. The worst a liar
--- achieves is silencing, or failing to silence, a stereo they are close enough to walk
--- over and switch off by hand.
---
--- That second clause is what makes the hand-off work. The client reports the moment it
--- sees itself out of the vehicle, which is during the exit animation — the server still
--- has the ped in the driver seat for a beat afterwards, and rejecting the report on that
--- basis dropped the only one that mattered: the client sends on change, so having lost
--- it, it had nothing new to say, and the car went quiet with its engine running.
RegisterNetEvent('lwk_music:reportEngine', function(netId, running)
    local src = source
    netId = tonumber(netId)
    if not netId or not radios[netId] then return end

    local entity = NetworkGetEntityFromNetworkId(netId)
    if entity == 0 or not DoesEntityExist(entity) then return end

    local ped = GetPlayerPed(src)
    if ped == 0 then return end

    local driver = GetPedInVehicleSeat(entity, -1)
    if driver ~= 0 and driver ~= ped then return end
    if #(GetEntityCoords(ped) - GetEntityCoords(entity)) > 30.0 then return end

    engineReports[netId] = running == true
    MusicDebugSv('engine report from %s: source %d running=%s', src, netId, tostring(running))

    -- Applied immediately rather than on the next tick, so switching the engine off next
    -- to the car stops the music when you switch it off. Skipped while the seat still
    -- looks occupied — the poll will pick it up a moment later, once it is not.
    if driver == 0 then
        syncUnattended(netId, entity)
    end
end)

-- ── Lifecycle ─────────────────────────────────────────────────────────────

--- Polled rather than event-driven: there is no server-side event for leaving a seat,
--- and this also catches disconnects and vehicle deletion. Deleting the vehicle is the
--- only thing that still destroys a record.
CreateThread(function()
    while true do
        Wait(1000)

        for netId in pairs(radios) do
            local entity = NetworkGetEntityFromNetworkId(netId)

            if entity == 0 or not DoesEntityExist(entity) then
                radios[netId] = nil
                engineReports[netId] = nil
                lastAutoplay[netId] = nil
            else
                syncUnattended(netId, entity)
            end
        end
    end
end)

-- ── Exports ───────────────────────────────────────────────────────────────

exports('GetVehicleRadioState', function(netId)
    return radios[tonumber(netId) or 0]
end)

exports('StopVehicleRadio', function(netId)
    netId = tonumber(netId)
    if not netId or not radios[netId] then return false end
    radios[netId] = nil
    engineReports[netId] = nil
    lastAutoplay[netId] = nil
    publish(netId)
    return true
end)

AddEventHandler('onResourceStop', function(resource)
    if resource ~= GetCurrentResourceName() then return end
    for netId in pairs(radios) do
        radios[netId] = nil
        publish(netId)
    end
end)
