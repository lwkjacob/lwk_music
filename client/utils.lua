--[[
    lwk_music - shared client helpers

    Loaded first so every other client file can rely on these. Everything here is a
    global on purpose: FiveM gives each file its own chunk, so a `local` would not be
    visible to the files that come after it in fxmanifest.
]]

--- NUI POST body: table (parsed JSON) or raw string depending on client; normalize to table.
--- Copied from seeker_dual — CEF is inconsistent about this and a raw string reaching
--- code that indexes it is the single most common NUI callback crash.
function ParseNuiJsonData(data)
    if data == nil then return nil end
    if type(data) == 'table' then return data end
    if type(data) == 'string' then
        local ok, decoded = pcall(json.decode, data)
        if ok and type(decoded) == 'table' then return decoded end
    end
    return nil
end

function Clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

function Lerp(a, b, t)
    return a + (b - a) * t
end

--- Debug print, gated on Config.debug so the tick loops can log freely.
function MusicDebug(fmt, ...)
    if not Config.debug then return end
    local ok, msg = pcall(string.format, fmt, ...)
    print(('[lwk_music] %s'):format(ok and msg or fmt))
end

--- YouTube IDs are exactly 11 chars of [A-Za-z0-9_-]. Anything else must never reach a
--- statebag or an iframe src. Mirrored server-side in server/search.lua — both sides
--- validate, because either side can be the one being lied to.
function IsValidVideoId(id)
    return type(id) == 'string' and #id == 11 and id:match('^[%w_%-]+$') ~= nil
end

--- Accepts a bare ID, a youtu.be link, or any youtube.com URL with a v= parameter.
function ExtractVideoId(input)
    if type(input) ~= 'string' then return nil end
    input = input:gsub('%s+', '')
    if IsValidVideoId(input) then return input end

    local patterns = {
        '[?&]v=([%w_%-]+)',      -- youtube.com/watch?v=ID
        'youtu%.be/([%w_%-]+)',  -- youtu.be/ID
        '/embed/([%w_%-]+)',     -- youtube.com/embed/ID
        '/shorts/([%w_%-]+)',    -- youtube.com/shorts/ID
    }
    for _, pattern in ipairs(patterns) do
        local id = input:match(pattern)
        if IsValidVideoId(id) then return id end
    end
    return nil
end

--- The `list=` of a YouTube URL, if it is one that can actually be read.
---
--- Two kinds are rejected rather than tried. `RD…`, `UL…` and friends are the mixes
--- YouTube generates for you as you listen — they are not stored lists and browsing one
--- returns nothing. `LL` and `WL` are the signed-in user's Liked and Watch Later, which
--- are private and belong to whoever's browser produced the link, not to this server.
--- Both would come back empty; saying why is better than an empty playlist.
function ExtractPlaylistId(input)
    if type(input) ~= 'string' then return nil end
    input = input:gsub('%s+', '')

    local id = input:match('[?&]list=([%w_%-]+)')
    if not id then return nil end
    if #id < 2 or #id > 64 then return nil end
    if id == 'LL' or id == 'WL' then return nil end
    if id:match('^RD') or id:match('^UL') then return nil end

    return id
end

--- The thumbnail for a video id.
---
--- Artwork is never replicated: the URL is a fixed scheme, so a statebag carrying one
--- would be sixty-odd bytes of derivable text per track, times a hundred-track queue,
--- times everybody in range. The server strips it and this puts it back. Mirrors
--- thumbUrl in server/search.lua, which is where tracks that never touch a statebag —
--- search results, playlists in KVP — get theirs.
function ThumbUrl(videoId)
    if not IsValidVideoId(videoId) then return nil end
    return ('https://i.ytimg.com/vi/%s/mqdefault.jpg'):format(videoId)
end

--- Seconds -> "m:ss" / "h:mm:ss". Used for anything Lua-side that logs a position.
function FormatTime(seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    local h = math.floor(seconds / 3600)
    local m = math.floor((seconds % 3600) / 60)
    local s = seconds % 60
    if h > 0 then
        return ('%d:%02d:%02d'):format(h, m, s)
    end
    return ('%d:%02d'):format(m, s)
end

--- Whether this vehicle is allowed to run a stereo at all.
function IsVehicleAllowed(veh)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return false end
    local blocked = Config.blockedVehicleClasses
    if not blocked or #blocked == 0 then return true end
    local class = GetVehicleClass(veh)
    for _, c in ipairs(blocked) do
        if c == class then return false end
    end
    return true
end
