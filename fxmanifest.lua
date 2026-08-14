fx_version 'cerulean'
game 'gta5'

name 'lwk_music'
description 'Spotify-style car stereo with positional YouTube audio'
author 'lwkjacob'
version '1.0.0'

shared_scripts {
    '@ox_lib/init.lua',
    'shared/config.lua',
}

client_scripts {
    'client/utils.lua',
    'client/state.lua',
    'client/library.lua',
    -- sync.lua must precede audio.lua: it owns the statebag cache that the volume loop reads.
    'client/sync.lua',
    'client/audio.lua',
    'client/widget.lua',
    'client/radio.lua',
}

server_scripts {
    'server/search.lua',
    'server/main.lua',
    'server/codes.lua',
}

escrow_ignore {
    'shared/config.lua',
    'client/utils.lua',
    'client/state.lua',
    'client/library.lua',
    'client/sync.lua',
    'client/audio.lua',
    'client/widget.lua',
    'client/radio.lua',
    'server/search.lua',
    'server/main.lua',
    'server/codes.lua',
}

ui_page 'nui/index.html'

files {
    'nui/index.html',
    'nui/lwkmusic.png',
    'nui/css/base.css',
    'nui/css/sidebar.css',
    'nui/css/main.css',
    'nui/css/nowplaying.css',
    'nui/css/widget.css',
    'nui/css/anim.css',
    'nui/js/bridge.js',
    'nui/js/store.js',
    'nui/js/engine.js',
    'nui/js/ui/color.js',
    'nui/js/ui/toast.js',
    'nui/js/ui/seekbar.js',
    'nui/js/ui/marquee.js',
    'nui/js/ui/menu.js',
    'nui/js/ui/rows.js',
    'nui/js/ui/nowplaying.js',
    'nui/js/ui/widget.js',
    'nui/js/views/home.js',
    'nui/js/views/search.js',
    'nui/js/views/playlist.js',
    'nui/js/views/queue.js',
    'nui/js/views/settings.js',
    'nui/js/app.js',
    'data/stations.json',
    -- Figtree is not bundled (see the note at the top of nui/css/base.css). Drop the
    -- woff2 files into nui/fonts/ and add them here to enable it.

}

dependencies {
    'ox_lib',
}

exports {
    'IsRadioOpen',
    'GetNowPlaying',
    'IsVehicleRadioActive',
}

server_exports {
    'GetVehicleRadioState',
    'StopVehicleRadio',
}
