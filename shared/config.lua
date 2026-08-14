Config = {}

-- ── Keybinds ──────────────────────────────────────────────────────────────
-- Set any of these to '' to disable. All of them are also available as plain
-- commands (/radio, /radiotoggle, /radioskip) whether or not a key is bound.

Config.keybind = 'J'                   -- open/close the full panel
Config.keybindPlayPause = ''            -- play/pause without opening the panel
Config.keybindSkip = ''                 -- skip to the next queued track

-- ── General ───────────────────────────────────────────────────────────────

-- Vehicle classes allowed to run a stereo. Empty table = every vehicle.
-- 13 = cycles, 14 = boats, 15/16 = air, 21 = trains — usually worth excluding.
Config.blockedVehicleClasses = { 13, 14, 15, 16, 21 }

-- Only the driver can control the stereo. Passengers get a read-only panel.
-- This is enforced server-side as well; flipping it here alone does nothing.
Config.driverOnly = true

-- What happens to the music when the driver gets out. The stereo keeps its track and
-- its queue either way — getting back in always picks up where you left off — these
-- only decide whether it is still playing while the car sits there empty.
Config.unattendedPlayback = true         -- an empty car keeps playing, heard from outside
Config.unattendedRequiresEngine = true   -- ...but only while its engine is running

-- When the queue and Next up both run dry, keep going with something YouTube says is
-- similar to the last track, instead of stopping. Players can turn this off for their own
-- car in the panel's Settings tab; this is the default a stereo starts with.
Config.autoplay = true
Config.autoplayCooldownMs = 3000        -- floor between related lookups for one vehicle

Config.maxQueue = 100                   -- tracks a single vehicle may queue
Config.maxPlaylists = 50                -- per player, stored client-side in KVP
Config.maxTrackDuration = 900           -- seconds; 0 disables the cap (900 = 15 min)

-- ── Positional audio ──────────────────────────────────────────────────────
-- YouTube plays inside a cross-origin iframe, so the only thing we can control
-- is its volume — no filtering is possible. The curve below is what sells the
-- distance, so it is worth tuning by ear rather than by numbers.

Config.falloff = {
    maxDist    = 32.0,   -- metres at which the music is fully silent
    curveExp   = 2.2,    -- >1 makes the drop-off steeper near the edge
    outsideMax = 0.55,   -- loudest the stereo gets from outside the car
    cabinGain  = 1.0,    -- multiplier while you are sitting in the vehicle
    openBoost  = 1.6,    -- multiplier when doors/windows/roof are open
}

-- How often the volume loop runs, and how much the volume has to move before we
-- bother telling CEF about it. Both exist purely to keep NUI message churn down.
Config.volumeTickMs = 100
Config.volumeEpsilon = 0.005

-- Milliseconds to crossfade when the nearest audible stereo changes. Only one
-- vehicle can be audible at a time — see the README.
Config.sourceSwitchFadeMs = 250

-- ── Sync ──────────────────────────────────────────────────────────────────

Config.clockSamples = 5                 -- round trips used to measure server clock offset
Config.driftCheckMs = 5000              -- how often playback position is compared
Config.driftToleranceSec = 1.0          -- resync only past this much drift; seeking is audible

-- ── Search ────────────────────────────────────────────────────────────────

-- Leave blank to use our method (unlimited, no setup, but depends on YouTube's
-- page markup). Supplying a YouTube Data API v3 key makes results structured and
-- stable at the cost of a ~100 searches/day quota.
Config.youtubeApiKey = ''

Config.searchResultLimit = 20
Config.searchCooldownMs = 1500          -- per player
Config.searchCacheTtlMs = 600000        -- 10 minutes

-- Video IDs that must never play, whatever anyone pastes.
Config.blockedVideoIds = {}

-- ── Playlist share codes ──────────────────────────────────────────────────
-- Sharing a playlist stores a snapshot of it on the server and hands back a short
-- code anyone on this server can type to get a copy. Codes live in data/codes.json.

Config.shareCodeLength = 5              -- characters; 5 is ~28 million codes
Config.shareMaxTracks = 100             -- tracks carried by one code
Config.shareMaxCodes = 20               -- codes one player may have out at once
Config.shareCodeTtlDays = 30            -- days before a code stops working; 0 = never

-- ── UI ────────────────────────────────────────────────────────────────────

Config.defaultVolume = 0.6              -- 0.0 – 1.0, overridden by the saved setting
Config.showWidget = true                -- the small in-vehicle now-playing card
Config.widgetPosition = 'bottom-right'  -- 'bottom-left' | 'bottom-right' | 'top-left' | 'top-right'

-- ── Debug ─────────────────────────────────────────────────────────────────

Config.debug = false                    -- prints volume/sync decisions to the console

-- ── Don't edit below here ─────────────────────────────────────────────────

Config.kvpLibrary  = 'lwk_music_library'   -- playlists, likes, recently played
Config.kvpSettings = 'lwk_music_settings'  -- volume and UI preferences
Config.kvpVersion  = 1                     -- bumped when the saved schema changes

Config.stateBagKey = 'lwkMusic'            -- Entity(veh).state key holding playback
