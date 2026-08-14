--[[
    lwk_music - client-side library and settings persistence

    Everything lives in KVP, matching the rest of this server. Two keys, deliberately
    split: settings are a property of the machine (volume, UI prefs) and the library is
    a property of the player (playlists, likes, history).

    Both records carry a `version` so a future schema change can migrate instead of
    throwing the player's playlists away. Writes are debounced — the UI saves on every
    like and reorder, and KVP writes hit disk.
]]

local SAVE_DEBOUNCE_MS = 1000

local library = nil    -- { version, playlists = {}, liked = {}, recent = {} }
local settings = nil   -- { version, volume, shuffle, repeatMode, lastView, showWidget }

local librarySaveQueued = false
local settingsSaveQueued = false

local function defaultLibrary()
    return {
        version = Config.kvpVersion,
        playlists = {},  -- { id, name, createdAt, tracks = { {videoId,title,author,art,duration} } }
        liked = {},      -- same track shape, newest first
        recent = {},     -- same track shape, newest first, capped
    }
end

local function defaultSettings()
    return {
        version = Config.kvpVersion,
        volume = Config.defaultVolume,
        shuffle = false,
        repeatMode = 'off',  -- 'off' | 'all' | 'one'
        lastView = 'home',
        -- Whether the in-vehicle now-playing card is drawn at all. Separate from
        -- Config.showWidget, which is the server saying the card exists: this is one
        -- player saying they would rather not have it on their screen, and it can only
        -- turn the card off, never on.
        showWidget = true,
        -- Where the player dragged the widget, as { x, y } fractions of the viewport, or
        -- false to use Config.widgetPosition. Fractions rather than pixels so the card
        -- lands in the same place after a resolution change instead of off screen.
        widgetOffset = false,
        -- How loud everybody else's car is, as a multiplier on top of the distance
        -- falloff. Separate from `volume`, which is the stereo the player is in charge
        -- of: turning the street down is not the same request as turning your own car
        -- down, and doing it with one slider means quiet music of your own or none of
        -- anyone else's. 1.0 is the behaviour before this existed.
        othersVolume = 1.0,
        muteOthers = false,
        -- Keep playing something similar when the queue runs dry. Pushed to whatever
        -- vehicle the player is in, since the server is what acts on it; false only ever
        -- turns it off, so a server with Config.autoplay disabled stays that way.
        autoplay = true,
    }
end

--- Reads a KVP JSON blob, falling back to the default on anything unexpected. A player
--- with a corrupt record gets a clean library rather than a resource that fails to start.
local function loadRecord(key, fallback)
    local raw = GetResourceKvpString(key)
    if not raw or raw == '' then return fallback() end

    local ok, decoded = pcall(json.decode, raw)
    if not ok or type(decoded) ~= 'table' then
        MusicDebug('KVP %s was unreadable, resetting', key)
        return fallback()
    end

    -- Only one schema version exists so far. When that changes, migrate here rather
    -- than discarding: decoded.version < Config.kvpVersion -> upgrade in place.
    if decoded.version ~= Config.kvpVersion then
        decoded.version = Config.kvpVersion
    end

    local base = fallback()
    for k, v in pairs(base) do
        if decoded[k] == nil then decoded[k] = v end
    end
    return decoded
end

function GetLibrary()
    if not library then library = loadRecord(Config.kvpLibrary, defaultLibrary) end
    return library
end

function GetSettings()
    if not settings then settings = loadRecord(Config.kvpSettings, defaultSettings) end
    return settings
end

--- Both save paths debounce through a one-shot thread: the UI fires a save on every
--- drag step, and writing the whole library to disk on each of those would stutter.
function SaveLibrary()
    GetLibrary()
    if librarySaveQueued then return end
    librarySaveQueued = true
    SetTimeout(SAVE_DEBOUNCE_MS, function()
        librarySaveQueued = false
        SetResourceKvp(Config.kvpLibrary, json.encode(library))
        MusicDebug('library saved (%d playlists, %d liked)', #library.playlists, #library.liked)
    end)
end

function SaveSettings()
    GetSettings()
    if settingsSaveQueued then return end
    settingsSaveQueued = true
    SetTimeout(SAVE_DEBOUNCE_MS, function()
        settingsSaveQueued = false
        SetResourceKvp(Config.kvpSettings, json.encode(settings))
    end)
end

--- Flushes any pending debounce immediately. Called on resource stop so a like made in
--- the last second before a /restart is not lost.
function FlushSaves()
    if library then SetResourceKvp(Config.kvpLibrary, json.encode(library)) end
    if settings then SetResourceKvp(Config.kvpSettings, json.encode(settings)) end
end

-- ── Mutations ─────────────────────────────────────────────────────────────
-- The NUI owns presentation; these keep the stored shape honest so a malformed
-- payload from CEF cannot corrupt the record.

local function sanitizeTrack(t)
    if type(t) ~= 'table' then return nil end
    local id = ExtractVideoId(t.videoId)
    if not id then return nil end
    return {
        videoId = id,
        title = tostring(t.title or 'Unknown title'):sub(1, 200),
        author = tostring(t.author or 'Unknown artist'):sub(1, 200),
        art = type(t.art) == 'string' and t.art:sub(1, 400) or nil,
        duration = tonumber(t.duration) or 0,
    }
end

SanitizeTrack = sanitizeTrack

--- Removes every copy of a videoId from a list, in place. Used before an insert so
--- liking or replaying something moves it to the top instead of duplicating it.
local function removeById(list, videoId)
    for i = #list, 1, -1 do
        if list[i].videoId == videoId then table.remove(list, i) end
    end
end

function ToggleLiked(track)
    local t = sanitizeTrack(track)
    if not t then return false end

    local lib = GetLibrary()
    for i, existing in ipairs(lib.liked) do
        if existing.videoId == t.videoId then
            table.remove(lib.liked, i)
            SaveLibrary()
            return false
        end
    end

    table.insert(lib.liked, 1, t)
    SaveLibrary()
    return true
end

function PushRecent(track)
    local t = sanitizeTrack(track)
    if not t then return end

    local lib = GetLibrary()
    removeById(lib.recent, t.videoId)
    table.insert(lib.recent, 1, t)

    local MAX_RECENT = 30
    while #lib.recent > MAX_RECENT do
        table.remove(lib.recent)
    end
    SaveLibrary()
end

function CreatePlaylist(name)
    local lib = GetLibrary()
    if #lib.playlists >= Config.maxPlaylists then return nil end

    local playlist = {
        id = ('pl_%d_%d'):format(GetGameTimer(), math.random(1000, 9999)),
        name = tostring(name or 'New Playlist'):sub(1, 80),
        -- Not os.time(): the `os` library is stripped from FiveM's client Lua sandbox, so
        -- touching it here is a nil index rather than a missing function. GetCloudTimeAsInt
        -- is the client-side wall clock; the guard covers it returning nothing before the
        -- game has synced, in which case a monotonic stamp is good enough for a sort key.
        createdAt = GetCloudTimeAsInt and GetCloudTimeAsInt() or GetGameTimer(),
        tracks = {},
    }
    table.insert(lib.playlists, playlist)
    SaveLibrary()
    return playlist
end

--- Copies a shared playlist into the library as a new one of the player's own. The
--- tracks come off a share code, which came from another player's KVP by way of the
--- server, so every one of them is re-sanitized here rather than trusted.
function ImportPlaylist(name, tracks)
    local playlist = CreatePlaylist(name)
    if not playlist then return nil end

    for _, raw in ipairs(tracks or {}) do
        local track = sanitizeTrack(raw)
        if track then playlist.tracks[#playlist.tracks + 1] = track end
    end

    SaveLibrary()
    return playlist
end

function FindPlaylist(id)
    for _, p in ipairs(GetLibrary().playlists) do
        if p.id == id then return p end
    end
    return nil
end

function DeletePlaylist(id)
    local lib = GetLibrary()
    for i, p in ipairs(lib.playlists) do
        if p.id == id then
            table.remove(lib.playlists, i)
            SaveLibrary()
            return true
        end
    end
    return false
end

function RenamePlaylist(id, name)
    local p = FindPlaylist(id)
    if not p then return false end
    p.name = tostring(name or p.name):sub(1, 80)
    SaveLibrary()
    return true
end

function AddToPlaylist(id, track)
    local p = FindPlaylist(id)
    local t = sanitizeTrack(track)
    if not p or not t then return false end
    -- Spotify allows duplicates in a playlist, so this deliberately does not dedupe.
    table.insert(p.tracks, t)
    SaveLibrary()
    return true
end

function RemoveFromPlaylist(id, index)
    local p = FindPlaylist(id)
    index = tonumber(index)
    if not p or not index or not p.tracks[index] then return false end
    table.remove(p.tracks, index)
    SaveLibrary()
    return true
end

--- Replaces a playlist's track order wholesale. The NUI does drag-reorder locally and
--- sends the finished order, which avoids trying to replay individual moves.
function ReorderPlaylist(id, order)
    local p = FindPlaylist(id)
    if not p or type(order) ~= 'table' then return false end

    local reordered = {}
    for _, idx in ipairs(order) do
        local track = p.tracks[tonumber(idx) or 0]
        if track then reordered[#reordered + 1] = track end
    end
    -- Only accept an order that accounts for every track; a partial list would silently
    -- delete whatever it left out.
    if #reordered ~= #p.tracks then return false end

    p.tracks = reordered
    SaveLibrary()
    return true
end
