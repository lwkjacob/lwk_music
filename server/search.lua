--[[
    lwk_music - YouTube search and metadata resolution

    Two paths, in order of preference:
      1. Config.youtubeApiKey set -> Data API v3. Structured and stable, but the free
         quota is ~100 searches a day, which a populated server burns through fast.
      2. No key -> scrape the results page. Unlimited and needs no setup, but it reads
         YouTube's `ytInitialData` blob, so a markup change can break it. Every failure
         path here returns an empty result set rather than erroring, so a broken parser
         degrades to "no results" instead of a Lua error in everyone's console.

    Single-video metadata always uses oEmbed, which is a documented endpoint and needs
    no key. It does not return duration; the iframe reports that once the video loads.
]]

local cache = {}         -- normalized query -> { at, results }
local playlistCache = {} -- playlist id -> { at, name, tracks, total }
local relatedCache = {}  -- video id -> { at, tracks }
local lastSearch = {}    -- src -> ms
local lastStation = {}   -- src -> ms
local lastPlaylist = {}  -- src -> ms

-- Resolving a station is many searches in one call, so it gets its own, longer cooldown
-- and a hard cap on how many tracks one request may look up.
local STATION_COOLDOWN_MS = 5000
local STATION_MAX = 40

-- How many of a station's lookups may be in flight at once, and how long the whole
-- resolve is allowed to take before the player gets whatever finished in time.
local STATION_CONCURRENCY = 5
local STATION_TIMEOUT_MS = 30000

-- Importing a playlist is one request, so it is cheap — but it is one request per paste,
-- and the reply can be a hundred tracks, so it gets a cooldown of its own.
local PLAYLIST_COOLDOWN_MS = 3000

-- How many tracks one import may bring in. A playlist can be thousands of entries long,
-- but every one of them ends up on a statebag replicated to everybody nearby, so this
-- matches Config.maxQueue rather than taking whatever arrives.
local PLAYLIST_MAX = 100

-- One request returns roughly 80 entries, so a 100-track import is usually two of them.
-- The cap is what stops a 4000-video channel uploads list from turning one paste into a
-- long chain of half-megabyte responses: whatever PLAYLIST_MAX is, this many pages is
-- all the effort we will spend reaching it.
local PLAYLIST_PAGE_MAX = 4

local function nowMs()
    return GetGameTimer()
end

local function urlEncode(str)
    return (tostring(str):gsub('[^%w%-%._~]', function(c)
        return ('%%%02X'):format(string.byte(c))
    end))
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

--- "4:31" / "1:02:07" -> seconds. Returns 0 for live streams, which have no duration
--- text at all — and 0 is exactly right for them, since they never end.
local function parseDuration(text)
    if type(text) ~= 'string' then return 0 end
    local parts = {}
    for chunk in text:gmatch('%d+') do parts[#parts + 1] = tonumber(chunk) end

    if #parts == 2 then return parts[1] * 60 + parts[2] end
    if #parts == 3 then return parts[1] * 3600 + parts[2] * 60 + parts[3] end
    return 0
end

--- YouTube thumbnails follow a fixed URL scheme, so this avoids digging the right
--- resolution out of the response and avoids storing a 400-char URL in a statebag.
local function thumbUrl(videoId)
    return ('https://i.ytimg.com/vi/%s/mqdefault.jpg'):format(videoId)
end

-- ── Scrape path ───────────────────────────────────────────────────────────

--- Walks an arbitrarily nested decoded table collecting every `videoRenderer` it finds.
--- Deliberately structure-agnostic: YouTube moves these between
--- `twoColumnSearchResultsRenderer`, shelf renderers and reel shelves regularly, and a
--- hardcoded path breaks every time they do.
local function collectVideoRenderers(node, out, depth)
    if type(node) ~= 'table' or #out >= Config.searchResultLimit or depth > 30 then
        return
    end

    local renderer = node.videoRenderer
    if type(renderer) == 'table' and validVideoId(renderer.videoId) then
        local title = renderer.title and renderer.title.runs
            and renderer.title.runs[1] and renderer.title.runs[1].text
        local author = renderer.ownerText and renderer.ownerText.runs
            and renderer.ownerText.runs[1] and renderer.ownerText.runs[1].text
        local length = renderer.lengthText and renderer.lengthText.simpleText

        -- Live streams have no lengthText. They play fine but cannot be seeked or
        -- queued sensibly, so they are skipped rather than shown as 0:00.
        if title and length then
            out[#out + 1] = {
                videoId = renderer.videoId,
                title = title,
                author = author or 'Unknown artist',
                art = thumbUrl(renderer.videoId),
                duration = parseDuration(length),
            }
        end
    end

    for _, child in pairs(node) do
        if type(child) == 'table' then
            collectVideoRenderers(child, out, depth + 1)
        end
    end
end

--- Browser identity, sent on both paths. Without a UA YouTube serves a consent
--- interstitial; Accept-Language pins the duration text to a format parseDuration reads;
--- the cookies pre-accept consent, which a request from a server IP otherwise gets
--- redirected to.
local BROWSER_HEADERS = {
    ['User-Agent'] = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        .. '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    ['Accept-Language'] = 'en-US,en;q=0.9',
    ['Cookie'] = 'CONSENT=YES+cb; SOCS=CAI',
}

-- EgIQAQ%3D%3D filters to videos only, which keeps channels and playlists out of the
-- results without having to identify and drop them afterwards.
local VIDEOS_ONLY = 'EgIQAQ%3D%3D'

--- The key the YouTube web player itself ships with. It is a public client identifier
--- baked into youtube.com's own JavaScript, not a credential — it grants nothing beyond
--- what an anonymous browser already has, and is not Config.youtubeApiKey.
local INNERTUBE_KEY = 'AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8'

--- Primary path: the JSON endpoint youtube.com's own front end calls.
---
--- Preferred over scraping the results page because it returns a few hundred KB of clean
--- JSON instead of a couple of megabytes of HTML with the data buried in a script tag.
--- FiveM's HTTP client is the reason that matters — large HTML responses are where the
--- "YouTube did not respond" failures come from.
local function innertubeSearch(query, done)
    local url = ('https://www.youtube.com/youtubei/v1/search?key=%s&prettyPrint=false')
        :format(INNERTUBE_KEY)

    local payload = json.encode({
        context = {
            client = {
                clientName = 'WEB',
                clientVersion = '2.20240101.00.00',
                hl = 'en',
                gl = 'US',
            },
        },
        query = query,
        params = VIDEOS_ONLY,
    })

    local headers = {
        ['Content-Type'] = 'application/json',
        ['User-Agent'] = BROWSER_HEADERS['User-Agent'],
        ['Accept-Language'] = BROWSER_HEADERS['Accept-Language'],
        ['Origin'] = 'https://www.youtube.com',
        ['Referer'] = 'https://www.youtube.com/',
    }

    PerformHttpRequest(url, function(status, body)
        if status ~= 200 or type(body) ~= 'string' then
            print(('[lwk_music] innertube search failed (HTTP %s, %d bytes)')
                :format(tostring(status), type(body) == 'string' and #body or 0))
            done(nil, 'innertube')
            return
        end

        local ok, decoded = pcall(json.decode, body)
        if not ok or type(decoded) ~= 'table' then
            print('[lwk_music] innertube response did not decode')
            done(nil, 'innertube')
            return
        end

        local results = {}
        collectVideoRenderers(decoded, results, 0)

        if Config.debug then
            print(('[lwk_music] innertube "%s" -> %d results'):format(query, #results))
        end

        done(results)
    end, 'POST', payload, headers)
end

--- Fallback: the results page itself. Kept because it fails differently — if the JSON
--- endpoint moves or starts demanding a signed context, this still works.
local function scrapeSearch(query, done)
    local url = ('https://www.youtube.com/results?search_query=%s&sp=%s')
        :format(urlEncode(query), VIDEOS_ONLY)

    PerformHttpRequest(url, function(status, body)
        if status ~= 200 or type(body) ~= 'string' then
            print(('[lwk_music] scrape search failed (HTTP %s, %d bytes)')
                :format(tostring(status), type(body) == 'string' and #body or 0))
            done(nil, 'YouTube did not respond')
            return
        end

        local blob = body:match('ytInitialData%s*=%s*(%b{})')
        if not blob then
            if body:find('consent.youtube.com', 1, true) then
                print('[lwk_music] YouTube served its consent page instead of results')
            else
                print(('[lwk_music] no ytInitialData in %d bytes — the scraper needs updating')
                    :format(#body))
            end
            done(nil, 'Search is not working right now')
            return
        end

        local ok, decoded = pcall(json.decode, blob)
        if not ok or type(decoded) ~= 'table' then
            print('[lwk_music] ytInitialData did not decode')
            done(nil, 'Search is not working right now')
            return
        end

        local results = {}
        collectVideoRenderers(decoded, results, 0)

        if Config.debug then
            print(('[lwk_music] scrape "%s" -> %d results'):format(query, #results))
        end

        done(results)
    end, 'GET', '', BROWSER_HEADERS)
end

--- Tries the JSON endpoint, falls back to the results page if it fails or comes back
--- empty. Only the fallback's error reaches the player, since it is the last word.
local function freeSearch(query, done)
    innertubeSearch(query, function(results, err)
        if results and #results > 0 then
            done(results)
            return
        end

        if err then
            print('[lwk_music] falling back to the results page scrape')
        end
        scrapeSearch(query, done)
    end)
end

-- ── Playlist import ───────────────────────────────────────────────────────

--- YouTube writes text as either { simpleText } or { runs = { { text }, ... } }, and
--- which one you get for the same field varies by response. Both are read here.
local function readText(node)
    if type(node) ~= 'table' then return nil end
    if type(node.simpleText) == 'string' then return node.simpleText end

    if type(node.runs) == 'table' then
        local parts = {}
        for _, run in ipairs(node.runs) do
            if type(run) == 'table' and type(run.text) == 'string' then
                parts[#parts + 1] = run.text
            end
        end
        if #parts > 0 then return table.concat(parts) end
    end
    return nil
end

--- Same approach as collectVideoRenderers and for the same reason: walk the whole tree
--- looking for the renderer rather than following a path YouTube reshuffles regularly.
---
--- `seen` deduplicates by video id. The panel wraps some entries in a
--- playlistPanelVideoWrapperRenderer that carries the same track twice — once as the
--- primary and once as a "counterpart" — and a playlist may simply list the same song
--- more than once, which is not something anybody wants queued twice either.
local function collectPlaylistVideos(node, out, seen, depth)
    if type(node) ~= 'table' or #out >= PLAYLIST_MAX or depth > 30 then return end

    local renderer = node.playlistPanelVideoRenderer
    if type(renderer) == 'table' and validVideoId(renderer.videoId)
        and not seen[renderer.videoId] then

        local title = readText(renderer.title)
        local author = readText(renderer.shortBylineText)

        -- Deleted and private entries stay in a playlist as placeholders with a title
        -- like "[Private video]" and no length at all, and live streams have no length
        -- either. Both are skipped rather than imported as rows that never play.
        local duration = parseDuration(renderer.lengthText and renderer.lengthText.simpleText)

        if title and duration > 0 then
            seen[renderer.videoId] = true
            out[#out + 1] = {
                videoId = renderer.videoId,
                title = title,
                author = author or 'Unknown artist',
                art = thumbUrl(renderer.videoId),
                duration = duration,
            }
        end
    end

    for _, child in pairs(node) do
        if type(child) == 'table' then
            collectPlaylistVideos(child, out, seen, depth + 1)
        end
    end
end

--- The up-next panel itself, which carries the playlist's name and its true length
--- alongside the page of entries. Only the first response has one; continuation pages
--- return the entries on their own.
local function findPlaylistPanel(node, depth)
    if type(node) ~= 'table' or depth > 14 then return nil end

    local panel = node.playlist
    if type(panel) == 'table' and type(panel.contents) == 'table' then return panel end

    for _, child in pairs(node) do
        local found = findPlaylistPanel(child, depth + 1)
        if found then return found end
    end
    return nil
end

--- The playlist's own name. On this response it is a plain string on the panel rather
--- than the usual { simpleText } wrapper, so both are accepted. Purely cosmetic — it
--- seeds the name of the imported playlist — so failing to find one is not an error.
local function panelName(panel)
    if type(panel) ~= 'table' then return nil end
    if type(panel.title) == 'string' then return panel.title end
    return readText(panel.title)
end

--- The token that asks for the next page of entries.
---
--- Walked for rather than read off a path, because it sits on the panel in the first
--- response and several levels inside `continuationContents` in every one after that.
--- Comment threads paginate too, but they use `continuationItemRenderer` /
--- `continuationEndpoint` — this shape belongs to the playlist panel alone, so a walk
--- cannot pick up the wrong one.
local function findContinuation(node, depth)
    if type(node) ~= 'table' or depth > 20 then return nil end

    local data = node.nextContinuationData
    if type(data) == 'table' and type(data.continuation) == 'string'
        and data.continuation ~= '' then
        return data.continuation
    end

    for _, child in pairs(node) do
        local found = findContinuation(child, depth + 1)
        if found then return found end
    end
    return nil
end

--- Fetches a playlist through the watch page's JSON endpoint.
---
--- `next` rather than `browse`: browsing VL<id> now returns a page with no videos on it
--- at all, because the web player loads the grid lazily and the continuation token in
--- that first response belongs to the related-playlists shelf. `next` is what the watch
--- page asks for the up-next panel, and that panel is the playlist — it comes back
--- complete, in order, with titles, channels and lengths already on it.
---
--- There is no scrape fallback: the playlist page is several megabytes of HTML, which is
--- exactly the response size FiveM's HTTP client is worst at, and a failed import is a
--- paste the player can retry rather than a broken feature.
---
--- One request only ever returns the first ~80 entries, so anything longer is walked a
--- page at a time through the continuation token, up to PLAYLIST_MAX tracks or
--- PLAYLIST_PAGE_MAX requests. `seen` is shared across pages: it is what keeps the
--- boundary between two pages from importing the same song twice.
local function innertubePlaylist(playlistId, done)
    local tracks, seen = {}, {}
    local name, total = nil, nil
    local finished = false

    --- `done` is handed to a chain of HTTP callbacks, so guard it: a page that both
    --- fails and has already answered would otherwise resolve the promise twice.
    local function finish(err)
        if finished then return end
        finished = true

        if #tracks == 0 then
            -- A real playlist with no readable entries is almost always a private one:
            -- the request is anonymous, so anything not public looks empty from here.
            done(nil, err or 'That playlist is empty or private')
            return
        end

        -- A partial import is still a good import: if the third page fails, the player
        -- gets the tracks that did arrive rather than an error about the ones that
        -- did not.
        done(tracks, nil, name, total)
    end

    local fetchPage
    fetchPage = function(token, page)
        local url = ('https://www.youtube.com/youtubei/v1/next?key=%s&prettyPrint=false')
            :format(INNERTUBE_KEY)

        local body = {
            context = {
                client = {
                    clientName = 'WEB',
                    clientVersion = '2.20240101.00.00',
                    hl = 'en',
                    gl = 'US',
                },
            },
        }
        if token then body.continuation = token else body.playlistId = playlistId end

        local headers = {
            ['Content-Type'] = 'application/json',
            ['User-Agent'] = BROWSER_HEADERS['User-Agent'],
            ['Accept-Language'] = BROWSER_HEADERS['Accept-Language'],
            ['Origin'] = 'https://www.youtube.com',
            ['Referer'] = 'https://www.youtube.com/',
        }

        PerformHttpRequest(url, function(status, res)
            if status ~= 200 or type(res) ~= 'string' then
                print(('[lwk_music] playlist page %d failed (HTTP %s, %d bytes)')
                    :format(page, tostring(status), type(res) == 'string' and #res or 0))
                finish('Could not load that playlist')
                return
            end

            local ok, decoded = pcall(json.decode, res)
            if not ok or type(decoded) ~= 'table' then
                print(('[lwk_music] playlist page %d did not decode'):format(page))
                finish('Could not read that playlist')
                return
            end

            local before = #tracks
            collectPlaylistVideos(decoded, tracks, seen, 0)

            local panelToken = nil
            if page == 1 then
                local panel = findPlaylistPanel(decoded, 0)
                name = panelName(panel)
                total = panel and tonumber(panel.totalVideos) or nil

                -- Read straight off the panel where it exists, rather than walked for:
                -- the first response is the one that also carries the comment thread and
                -- the related shelf, and this is unambiguously the playlist's own.
                panelToken = panel and findContinuation(panel.continuations, 0) or nil
            end

            if Config.debug then
                print(('[lwk_music] playlist %s page %d -> +%d (%d total)')
                    :format(playlistId, page, #tracks - before, #tracks))
            end

            -- A page that added nothing means the walk has stopped finding entries it
            -- can use; following the token again would only cost another round trip.
            local nextToken = panelToken or findContinuation(decoded, 0)
            if #tracks >= PLAYLIST_MAX or page >= PLAYLIST_PAGE_MAX
                or #tracks == before or not nextToken then
                finish()
                return
            end

            fetchPage(nextToken, page + 1)
        end, 'POST', json.encode(body), headers)
    end

    fetchPage(nil, 1)
end

lib.callback.register('lwk_music:resolvePlaylist', function(src, playlistId)
    if type(playlistId) ~= 'string' or not playlistId:match('^[%w_%-]+$')
        or #playlistId < 2 or #playlistId > 64 then
        return { ok = false, error = 'Not a YouTube playlist link', tracks = {} }
    end

    -- Cached before the cooldown, same as search: re-pasting a link that was just
    -- resolved costs nothing, so it should not be made to wait.
    local hit = playlistCache[playlistId]
    if hit and nowMs() - hit.at < Config.searchCacheTtlMs then
        return {
            ok = true, name = hit.name, tracks = hit.tracks,
            total = hit.total, cached = true,
        }
    end

    local last = lastPlaylist[src] or 0
    if nowMs() - last < PLAYLIST_COOLDOWN_MS then
        return { ok = false, error = 'One moment…', tracks = {} }
    end
    lastPlaylist[src] = nowMs()

    local p = promise.new()

    innertubePlaylist(playlistId, function(tracks, err, name, total)
        if not tracks then
            p:resolve({ ok = false, error = err or 'Could not load that playlist', tracks = {} })
            return
        end

        name = type(name) == 'string' and name:sub(1, 60) or 'YouTube playlist'

        -- The playlist's real length, so the import banner can say "first 100 of 436"
        -- rather than silently presenting a truncated list as the whole thing. Only
        -- trusted when it is at least what we actually read: the panel counts private
        -- and deleted entries that were skipped, but it should never come back short.
        total = tonumber(total)
        if not total or total < #tracks then total = #tracks end

        playlistCache[playlistId] = { at = nowMs(), name = name, tracks = tracks, total = total }

        if Config.debug then
            print(('[lwk_music] playlist %s "%s" -> %d of %d tracks')
                :format(playlistId, name, #tracks, total))
        end

        p:resolve({ ok = true, name = name, tracks = tracks, total = total })
    end)

    return Citizen.Await(p)
end)

-- ── Related tracks ────────────────────────────────────────────────────────

--- Candidates for "what would come next", from the same watch-page response the playlist
--- import uses. `endScreenVideoRenderer` is what the player draws over the last few
--- seconds of a video — the same list, and the only one of the three shapes that still
--- arrives with full metadata attached. `compactVideoRenderer`, which the sidebar used
--- to use, no longer appears in this response at all.
local function collectEndScreenVideos(node, out, seen, depth)
    if type(node) ~= 'table' or #out >= 20 or depth > 30 then return end

    local renderer = node.endScreenVideoRenderer
    if type(renderer) == 'table' and validVideoId(renderer.videoId)
        and not seen[renderer.videoId] then

        local title = readText(renderer.title)

        -- lengthInSeconds is on this renderer directly, so the text is only a fallback.
        -- Either way a zero means a live stream, which never ends and so never hands
        -- playback on to the track after it.
        local duration = tonumber(renderer.lengthInSeconds)
            or parseDuration(renderer.lengthText and renderer.lengthText.simpleText)

        if title and duration and duration > 0 then
            seen[renderer.videoId] = true
            out[#out + 1] = {
                videoId = renderer.videoId,
                title = title,
                author = readText(renderer.shortBylineText) or 'Unknown artist',
                art = thumbUrl(renderer.videoId),
                duration = duration,
            }
        end
    end

    for _, child in pairs(node) do
        if type(child) == 'table' then
            collectEndScreenVideos(child, out, seen, depth + 1)
        end
    end
end

--- The video YouTube itself would roll into if you sat there and let the countdown run.
--- It comes as a bare id with no title or length, so it is used to order the list above
--- rather than played on its own.
local function findAutoplayId(node, depth)
    if type(node) ~= 'table' or depth > 20 then return nil end

    local sets = node.autoplay and node.autoplay.sets
    if type(sets) == 'table' then
        for _, set in ipairs(sets) do
            local id = set.autoplayVideo and set.autoplayVideo.watchEndpoint
                and set.autoplayVideo.watchEndpoint.videoId
            if validVideoId(id) then return id end
        end
    end

    for _, child in pairs(node) do
        local found = findAutoplayId(child, depth + 1)
        if found then return found end
    end
    return nil
end

--- Tracks similar to `videoId`, best first. Global because autoplay lives in main.lua.
---
--- Calls back with a list, or an empty one — never nil. Autoplay is a nicety, and the
--- caller's only sensible response to a failure is to stop, which is what it was going
--- to do anyway.
function FetchRelated(videoId, done)
    if not validVideoId(videoId) then done({}) return end

    local hit = relatedCache[videoId]
    if hit and nowMs() - hit.at < Config.searchCacheTtlMs then
        done(hit.tracks)
        return
    end

    local url = ('https://www.youtube.com/youtubei/v1/next?key=%s&prettyPrint=false')
        :format(INNERTUBE_KEY)

    local payload = json.encode({
        context = {
            client = {
                clientName = 'WEB',
                clientVersion = '2.20240101.00.00',
                hl = 'en',
                gl = 'US',
            },
        },
        videoId = videoId,
    })

    local headers = {
        ['Content-Type'] = 'application/json',
        ['User-Agent'] = BROWSER_HEADERS['User-Agent'],
        ['Accept-Language'] = BROWSER_HEADERS['Accept-Language'],
        ['Origin'] = 'https://www.youtube.com',
        ['Referer'] = 'https://www.youtube.com/',
    }

    PerformHttpRequest(url, function(status, body)
        if status ~= 200 or type(body) ~= 'string' then
            print(('[lwk_music] related lookup failed (HTTP %s)'):format(tostring(status)))
            done({})
            return
        end

        local ok, decoded = pcall(json.decode, body)
        if not ok or type(decoded) ~= 'table' then
            done({})
            return
        end

        local tracks = {}
        collectEndScreenVideos(decoded, tracks, { [videoId] = true }, 0)

        -- YouTube's own pick is moved to the front rather than used alone, so the list
        -- behind it is still there when that video turns out to be unplayable.
        local preferred = findAutoplayId(decoded, 0)
        if preferred then
            for i, track in ipairs(tracks) do
                if track.videoId == preferred and i > 1 then
                    table.remove(tracks, i)
                    table.insert(tracks, 1, track)
                    break
                end
            end
        end

        relatedCache[videoId] = { at = nowMs(), tracks = tracks }

        if Config.debug then
            print(('[lwk_music] related %s -> %d candidates'):format(videoId, #tracks))
        end

        done(tracks)
    end, 'POST', payload, headers)
end

-- ── API path ──────────────────────────────────────────────────────────────

local function apiSearch(query, done)
    local url = ('https://www.googleapis.com/youtube/v3/search'
        .. '?part=snippet&type=video&maxResults=%d&q=%s&key=%s')
        :format(Config.searchResultLimit, urlEncode(query), urlEncode(Config.youtubeApiKey))

    PerformHttpRequest(url, function(status, body)
        if status ~= 200 or type(body) ~= 'string' then
            print(('[lwk_music] API search failed (HTTP %s) — check the key and quota')
                :format(tostring(status)))
            done(nil, status == 403 and 'Search quota exhausted' or 'Search is not working right now')
            return
        end

        local ok, decoded = pcall(json.decode, body)
        if not ok or type(decoded) ~= 'table' or type(decoded.items) ~= 'table' then
            done(nil, 'Search is not working right now')
            return
        end

        local results = {}
        for _, item in ipairs(decoded.items) do
            local videoId = item.id and item.id.videoId
            if validVideoId(videoId) and item.snippet then
                results[#results + 1] = {
                    videoId = videoId,
                    title = item.snippet.title or 'Unknown title',
                    author = item.snippet.channelTitle or 'Unknown artist',
                    art = thumbUrl(videoId),
                    -- search.list does not return duration; a second videos.list call
                    -- would double the quota cost, so the iframe supplies it instead.
                    duration = 0,
                }
            end
        end
        done(results)
    end, 'GET', '', { ['Accept'] = 'application/json' })
end

-- ── Callbacks ─────────────────────────────────────────────────────────────

lib.callback.register('lwk_music:search', function(src, query)
    if type(query) ~= 'string' then return { ok = false, results = {} } end

    query = query:gsub('^%s+', ''):gsub('%s+$', ''):sub(1, 120)
    if query == '' then return { ok = true, results = {} } end

    -- Cache before cooldown: a cached answer costs nothing, so rate-limiting it would
    -- only punish someone retyping a query they just ran.
    local key = query:lower()
    local hit = cache[key]
    if hit and nowMs() - hit.at < Config.searchCacheTtlMs then
        return { ok = true, results = hit.results, cached = true }
    end

    local last = lastSearch[src] or 0
    local since = nowMs() - last
    if since < Config.searchCooldownMs then
        -- Not an error the player should ever see. A normal typist can easily land two
        -- distinct queries inside the window, so the client is told how long to wait and
        -- retries rather than being shown an empty result set.
        return {
            ok = false,
            retryAfter = Config.searchCooldownMs - since,
            results = {},
        }
    end
    lastSearch[src] = nowMs()

    local p = promise.new()

    --- `results` nil means the lookup itself failed, as opposed to succeeding with
    --- nothing. Only real results are cached — caching a failure would keep that query
    --- broken for the whole TTL even after the cause cleared.
    local finish = function(results, err)
        if not results then
            p:resolve({ ok = false, error = err or 'Search is not working right now', results = {} })
            return
        end
        cache[key] = { at = nowMs(), results = results }
        p:resolve({ ok = true, results = results })
    end

    if Config.youtubeApiKey ~= '' then
        apiSearch(query, finish)
    else
        freeSearch(query, finish)
    end

    return Citizen.Await(p)
end)

--- Resolves a list of "artist - title" strings to real tracks, used by the stations in
--- data/stations.json.
---
--- Stations are written as search terms rather than video IDs on purpose: a hardcoded ID
--- is one takedown away from being a dead entry nobody notices, and nobody wants to hunt
--- IDs by hand to add a song. The cost is this lookup, which is why results are cached
--- and the whole station is resolved in one call rather than one search per track.
lib.callback.register('lwk_music:resolveStation', function(src, queries)
    if type(queries) ~= 'table' then return { ok = false, tracks = {} } end

    local last = lastStation[src] or 0
    if nowMs() - last < STATION_COOLDOWN_MS then
        return { ok = false, error = 'One moment…', tracks = {} }
    end
    lastStation[src] = nowMs()

    -- slots is keyed by the song's position in the station so results can come back in
    -- any order without shuffling the station. It is deliberately sparse — a song that
    -- fails to resolve leaves a hole, which is closed when the list is compacted below.
    local slots = {}
    local pending = {}

    for i, raw in ipairs(queries) do
        if i > STATION_MAX then break end

        local query = tostring(raw):gsub('^%s+', ''):gsub('%s+$', ''):sub(1, 120)

        if query ~= '' then
            local key = query:lower()
            local hit = cache[key]

            if hit and nowMs() - hit.at < Config.searchCacheTtlMs then
                slots[i] = hit.results[1]
            else
                pending[#pending + 1] = { index = i, query = query, key = key }
            end
        end
    end

    if #pending > 0 then
        -- Lookups run several at a time rather than one after another. Strictly
        -- sequential meant a 30-song station was 30 round trips end to end, which is
        -- the better part of a minute of staring at a toast. A small fixed number of
        -- workers keeps that to a few seconds while still being nothing like 30
        -- simultaneous requests from one IP, which is what gets a server blocked.
        local total = #pending
        local cursor, inflight, completed = 0, 0, 0
        local settled = false
        local done = promise.new()

        local function finishAll()
            if settled then return end
            settled = true
            done:resolve(true)
        end

        local pump
        pump = function()
            while inflight < STATION_CONCURRENCY and cursor < total do
                cursor = cursor + 1

                local job = pending[cursor]
                inflight = inflight + 1

                local onResult = function(results)
                    if results then cache[job.key] = { at = nowMs(), results = results } end
                    slots[job.index] = results and results[1] or nil

                    inflight = inflight - 1
                    completed = completed + 1

                    if completed >= total then finishAll() else pump() end
                end

                if Config.youtubeApiKey ~= '' then
                    apiSearch(job.query, onResult)
                else
                    freeSearch(job.query, onResult)
                end
            end
        end

        -- Watchdog. The client waits on this callback with no timeout of its own, so a
        -- single HTTP callback that never fires would hang that player's panel until
        -- they reconnect. Whatever has resolved by the deadline is what they get.
        CreateThread(function()
            Wait(STATION_TIMEOUT_MS)
            if not settled then
                print(('[lwk_music] station resolve timed out with %d/%d done')
                    :format(completed, total))
                finishAll()
            end
        end)

        pump()
        Citizen.Await(done)
    end

    local tracks = {}
    for i = 1, STATION_MAX do
        if slots[i] then tracks[#tracks + 1] = slots[i] end
    end

    if Config.debug then
        print(('[lwk_music] station resolve -> %d/%d tracks'):format(#tracks, #queries))
    end

    if #tracks == 0 then
        return { ok = false, error = 'Could not load that station', tracks = {} }
    end

    return { ok = true, tracks = tracks }
end)

--- Metadata for a single video, used when a player pastes a link. oEmbed is a public
--- documented endpoint, so this path does not depend on the scraper holding up.
lib.callback.register('lwk_music:resolve', function(_, videoId)
    if not validVideoId(videoId) then
        return { ok = false, error = 'Invalid or blocked video' }
    end

    local p = promise.new()
    local url = ('https://www.youtube.com/oembed?url=https://www.youtube.com/watch?v=%s&format=json')
        :format(videoId)

    PerformHttpRequest(url, function(status, body)
        if status ~= 200 or type(body) ~= 'string' then
            -- oEmbed 401s on private videos and 404s on deleted ones; both mean the
            -- same thing to the player.
            p:resolve({ ok = false, error = 'That video is unavailable' })
            return
        end

        local ok, decoded = pcall(json.decode, body)
        if not ok or type(decoded) ~= 'table' then
            p:resolve({ ok = false, error = 'Could not read that video' })
            return
        end

        p:resolve({
            ok = true,
            track = {
                videoId = videoId,
                title = decoded.title or 'Unknown title',
                author = decoded.author_name or 'Unknown artist',
                art = thumbUrl(videoId),
                duration = 0,  -- filled in by the iframe once loaded
            },
        })
    end, 'GET', '', { ['Accept'] = 'application/json' })

    return Citizen.Await(p)
end)

AddEventHandler('playerDropped', function()
    lastSearch[source] = nil
    lastStation[source] = nil
    lastPlaylist[source] = nil
end)

--- The cache is unbounded otherwise; queries are player-supplied so it would grow with
--- every distinct search anyone ever runs.
CreateThread(function()
    while true do
        Wait(Config.searchCacheTtlMs)
        local cutoff = nowMs() - Config.searchCacheTtlMs
        for key, entry in pairs(cache) do
            if entry.at < cutoff then cache[key] = nil end
        end
        -- Playlists are cached whole, so this one is the larger of the two by a long way.
        for key, entry in pairs(playlistCache) do
            if entry.at < cutoff then playlistCache[key] = nil end
        end
        for key, entry in pairs(relatedCache) do
            if entry.at < cutoff then relatedCache[key] = nil end
        end
    end
end)
