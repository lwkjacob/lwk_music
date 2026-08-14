--[[
    lwk_music - playlist share codes

    A player shares a playlist and gets back a five-character code; anyone who types that
    code gets a copy of the playlist in their own library.

    The code has to live somewhere both players can reach, and playlists live in each
    player's KVP, which nobody else can read. So the snapshot is stored here, on the
    server, in data/codes.json — the one piece of this resource that is not per-machine.
    It is a copy, not a link: editing the playlist afterwards does not change what someone
    who already redeemed the code has, and re-sharing refreshes the snapshot in place
    rather than burning a second code.

    Codes are server-local. A code from another server means nothing here, which is the
    same as it being wrong.
]]

--- No I, L, O, 0 or 1 — every pair of those is something somebody reads out wrong over
--- voice. 31 characters over five places is still ~28 million codes.
local CODE_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'

local STORE_FILE = 'data/codes.json'
local SAVE_DEBOUNCE_MS = 2000
local CREATE_COOLDOWN_MS = 3000
local REDEEM_COOLDOWN_MS = 1500

--- CODE -> { name, owner, source, tracks, createdAt, uses }
--- `source` is the owner's local playlist id, so re-sharing the same playlist finds the
--- code it already has instead of making another.
local codes = {}

local saveQueued = false
local lastCreate = {}
local lastRedeem = {}

math.randomseed(os.time())

local function nowSec()
    return os.time()
end

local function nowMs()
    return GetGameTimer()
end

-- ── Storage ───────────────────────────────────────────────────────────────

--- Debounced: sharing is rare, but a burst of players sharing at once should not be a
--- burst of whole-file writes.
local function save()
    if saveQueued then return end
    saveQueued = true
    SetTimeout(SAVE_DEBOUNCE_MS, function()
        saveQueued = false
        SaveResourceFile(GetCurrentResourceName(), STORE_FILE, json.encode(codes), -1)
    end)
end

local function load()
    local raw = LoadResourceFile(GetCurrentResourceName(), STORE_FILE)
    if not raw or raw == '' then return end

    local ok, decoded = pcall(json.decode, raw)
    if not ok or type(decoded) ~= 'table' then
        print('[lwk_music] data/codes.json was unreadable — starting with no share codes')
        return
    end

    codes = decoded
end

--- Codes only expire if the server operator asked for it. Run on load and hourly, and
--- checked again on redeem so a code that expired between sweeps is still refused.
local function expired(entry)
    if Config.shareCodeTtlDays <= 0 then return false end
    return nowSec() - (entry.createdAt or 0) > Config.shareCodeTtlDays * 86400
end

local function sweep()
    if Config.shareCodeTtlDays <= 0 then return end

    local removed = 0
    for code, entry in pairs(codes) do
        if expired(entry) then
            codes[code] = nil
            removed = removed + 1
        end
    end

    if removed > 0 then
        print(('[lwk_music] expired %d share code(s)'):format(removed))
        save()
    end
end

-- ── Helpers ───────────────────────────────────────────────────────────────

local function identifierOf(src)
    if GetPlayerIdentifierByType then
        local license = GetPlayerIdentifierByType(src, 'license')
        if license then return license end
    end
    return GetPlayerIdentifier(src, 0)
end

local function isBlocked(videoId)
    for _, id in ipairs(Config.blockedVideoIds or {}) do
        if id == videoId then return true end
    end
    return false
end

--- The same shape server/main.lua puts on a statebag, minus the duration cap: a code is
--- a library entry, not something being played, and a track too long to play is still
--- worth carrying across so it is there if the cap ever changes.
local function sanitizeTrack(t)
    if type(t) ~= 'table' then return nil end

    local id = t.videoId
    if type(id) ~= 'string' or #id ~= 11 or not id:match('^[%w_%-]+$') then return nil end
    if isBlocked(id) then return nil end

    return {
        videoId = id,
        title = tostring(t.title or 'Unknown title'):sub(1, 200),
        author = tostring(t.author or 'Unknown artist'):sub(1, 200),
        art = type(t.art) == 'string' and t.art:sub(1, 400) or nil,
        duration = tonumber(t.duration) or 0,
    }
end

local function generateCode()
    -- Bounded rather than a while loop: at 28 million codes this never runs twice, and
    -- if the table ever did fill up this returns nil instead of hanging the callback.
    for _ = 1, 50 do
        local out = {}
        for i = 1, Config.shareCodeLength do
            local n = math.random(#CODE_ALPHABET)
            out[i] = CODE_ALPHABET:sub(n, n)
        end

        local code = table.concat(out)
        if not codes[code] then return code end
    end
    return nil
end

--- Codes get read out loud and retyped, so spaces and dashes are dropped and the case is
--- fixed before anything is compared. Anything left that is not in the alphabet means
--- they mistyped it, which is the same answer as a code that does not exist.
local function normalizeCode(raw)
    if type(raw) ~= 'string' then return nil end

    local code = raw:upper():gsub('[%s%-_]', '')
    if #code ~= Config.shareCodeLength then return nil end

    for i = 1, #code do
        if not CODE_ALPHABET:find(code:sub(i, i), 1, true) then return nil end
    end
    return code
end

local function countOwned(owner)
    local n = 0
    for _, entry in pairs(codes) do
        if entry.owner == owner then n = n + 1 end
    end
    return n
end

local function findExisting(owner, source)
    for code, entry in pairs(codes) do
        if entry.owner == owner and entry.source == source then return code, entry end
    end
    return nil
end

-- ── Callbacks ─────────────────────────────────────────────────────────────

--- payload: { source = local playlist id, name = string, tracks = { track } }
lib.callback.register('lwk_music:createCode', function(src, payload)
    if type(payload) ~= 'table' then return { ok = false, error = 'Nothing to share' } end

    local last = lastCreate[src] or 0
    if nowMs() - last < CREATE_COOLDOWN_MS then
        return { ok = false, error = 'One moment…' }
    end
    lastCreate[src] = nowMs()

    local owner = identifierOf(src)
    if not owner then return { ok = false, error = 'Could not identify you' } end

    local tracks = {}
    if type(payload.tracks) == 'table' then
        for _, raw in ipairs(payload.tracks) do
            local track = sanitizeTrack(raw)
            if track then
                tracks[#tracks + 1] = track
                if #tracks >= Config.shareMaxTracks then break end
            end
        end
    end

    if #tracks == 0 then
        return { ok = false, error = 'That playlist is empty' }
    end

    local name = tostring(payload.name or 'Shared Playlist'):sub(1, 80)
    local source = tostring(payload.source or ''):sub(1, 64)

    -- Sharing the same playlist again refreshes the code it already has. The alternative
    -- is a second code for the same thing, which makes the first one a lie the moment the
    -- playlist changes and fills the store with dead entries.
    local code, entry = findExisting(owner, source)

    if code and entry then
        entry.name = name
        entry.tracks = tracks
        entry.createdAt = nowSec()
        save()
        return { ok = true, code = code, name = name, count = #tracks, refreshed = true }
    end

    if countOwned(owner) >= Config.shareMaxCodes then
        return {
            ok = false,
            error = ('You have %d codes out already'):format(Config.shareMaxCodes),
        }
    end

    code = generateCode()
    if not code then return { ok = false, error = 'Could not make a code' } end

    codes[code] = {
        name = name,
        owner = owner,
        source = source,
        tracks = tracks,
        createdAt = nowSec(),
        uses = 0,
    }
    save()

    if Config.debug then
        print(('[lwk_music] %s shared "%s" (%d tracks) as %s'):format(src, name, #tracks, code))
    end

    return { ok = true, code = code, name = name, count = #tracks }
end)

lib.callback.register('lwk_music:redeemCode', function(src, raw)
    local last = lastRedeem[src] or 0
    if nowMs() - last < REDEEM_COOLDOWN_MS then
        return { ok = false, error = 'One moment…' }
    end
    lastRedeem[src] = nowMs()

    local code = normalizeCode(raw)
    if not code then
        return { ok = false, error = 'That is not a valid code' }
    end

    local entry = codes[code]
    if not entry then
        return { ok = false, error = 'No playlist with that code' }
    end

    if expired(entry) then
        codes[code] = nil
        save()
        return { ok = false, error = 'That code has expired' }
    end

    entry.uses = (entry.uses or 0) + 1
    save()

    return { ok = true, code = code, name = entry.name, tracks = entry.tracks }
end)

--- Retires a code the player owns. Anyone who already redeemed it keeps their copy —
--- the copy is theirs, this only stops new ones.
lib.callback.register('lwk_music:revokeCode', function(src, raw)
    local code = normalizeCode(raw)
    if not code or not codes[code] then return { ok = false } end

    if codes[code].owner ~= identifierOf(src) then return { ok = false } end

    codes[code] = nil
    save()
    return { ok = true }
end)

-- ── Lifecycle ─────────────────────────────────────────────────────────────

AddEventHandler('playerDropped', function()
    lastCreate[source] = nil
    lastRedeem[source] = nil
end)

CreateThread(function()
    load()
    sweep()

    while true do
        Wait(3600000)
        sweep()
    end
end)

--- The debounce would otherwise lose a code created in the last couple of seconds before
--- a restart.
AddEventHandler('onResourceStop', function(resource)
    if resource ~= GetCurrentResourceName() then return end
    SaveResourceFile(GetCurrentResourceName(), STORE_FILE, json.encode(codes), -1)
end)
