/*
 * home.js — the landing view: recently played, curated stations, your playlists
 *
 * Stations come from data/stations.json, fetched once. They exist so a fresh player has
 * something to press before they have searched for anything.
 */
'use strict';

var HomeView = (function () {

    var stations = null;
    var stationsLoading = false;

    function loadStations(onDone) {
        if (stations) { onDone(stations); return; }
        if (stationsLoading) return;
        stationsLoading = true;

        fetch('../data/stations.json')
            .then(function (res) { return res.json(); })
            .then(function (data) {
                stations = Array.isArray(data.stations) ? data.stations : [];
                stationsLoading = false;
                onDone(stations);
            })
            .catch(function () {
                // A missing or malformed stations file must not take the view down.
                stations = [];
                stationsLoading = false;
                onDone(stations);
            });
    }

    function greeting() {
        var hour = new Date().getHours();
        if (hour < 12) return 'Good morning';
        if (hour < 18) return 'Good afternoon';
        return 'Good evening';
    }

    function shelf(title, contentEl, onMore) {
        var section = document.createElement('section');
        section.className = 'shelf';

        var head = document.createElement('div');
        head.className = 'shelf-head';

        var heading = document.createElement('h2');
        heading.className = 'shelf-title';
        heading.textContent = title;
        head.appendChild(heading);

        if (onMore) {
            var more = document.createElement('button');
            more.className = 'shelf-more';
            more.textContent = 'Show all';
            more.addEventListener('click', onMore);
            head.appendChild(more);
        }

        section.appendChild(head);
        section.appendChild(contentEl);
        return section;
    }

    function grid(cards) {
        var el = document.createElement('div');
        el.className = 'card-grid stagger';
        cards.forEach(function (card) { el.appendChild(card); });
        return el;
    }

    /* Playing a collection starts its first track and lines the rest up as Next up —
     * not as the queue, which is only ever what the player put there by hand. */
    function playCollection(tracks, name) {
        if (!tracks || !tracks.length) {
            Toast.show('Nothing to play here yet', 'error');
            return;
        }
        Rows.playTrack(tracks[0], { upNext: tracks.slice(1), contextName: name || '' });
    }

    /* Stations list songs as search terms rather than video IDs, so they survive
     * takedowns and can be edited by anyone who can type a song name. That means a
     * lookup before the first note plays — cached server-side, so it is slow once per
     * station and instant afterwards. */
    var resolving = false;

    function playStation(station) {
        if (resolving) return;

        if (!Store.get().canControl) {
            Toast.show('Only the driver can start the stereo', 'error');
            return;
        }

        var songs = station.songs || [];
        if (!songs.length) {
            Toast.show('That station has no songs in it', 'error');
            return;
        }

        resolving = true;
        Toast.show('Loading ' + station.name + '…');

        Bridge.post('resolveStation', { queries: songs }).then(function (res) {
            resolving = false;

            if (!res || !res.ok || !res.tracks || !res.tracks.length) {
                Toast.show((res && res.error) || 'Could not load that station', 'error');
                return;
            }

            playCollection(res.tracks, station.name);
        });
    }

    function playlistCards(state) {
        return (state.library.playlists || []).map(function (playlist) {
            return Rows.card({
                name: playlist.name,
                sub: playlist.tracks.length + (playlist.tracks.length === 1 ? ' track' : ' tracks'),
                // A playlist's cover is its first track's artwork, the way Spotify does it.
                art: playlist.tracks.length ? playlist.tracks[0].art : null,
                onOpen: function () { Store.navigate('playlist', playlist.id); },
                onPlay: function () { playCollection(playlist.tracks, playlist.name); },
                menuItems: function () {
                    return [
                        {
                            label: 'Share with a code',
                            onClick: function () {
                                Rows.shareCollection(playlist.id, playlist.name);
                            }
                        },
                        { separator: true },
                        {
                            label: 'Rename',
                            onClick: function () {
                                Modal.prompt({
                                    title: 'Rename playlist',
                                    value: playlist.name,
                                    onConfirm: function (name) {
                                        Bridge.post('renamePlaylist', { id: playlist.id, name: name })
                                            .then(function (res) {
                                                if (res && res.ok) {
                                                    Store.patch({ library: res.library });
                                                }
                                            });
                                    }
                                });
                            }
                        },
                        {
                            label: 'Delete playlist',
                            danger: true,
                            onClick: function () {
                                Bridge.post('deletePlaylist', { id: playlist.id })
                                    .then(function (res) {
                                        if (!res || !res.ok) return;
                                        Store.patch({ library: res.library });
                                        Toast.show('Playlist deleted');
                                    });
                            }
                        }
                    ];
                }
            });
        });
    }

    function render(container) {
        var state = Store.get();

        var heading = document.createElement('h1');
        heading.className = 'shelf-title';
        heading.style.margin = '10px 0 26px';
        heading.style.fontSize = '31px';
        heading.textContent = greeting();
        container.appendChild(heading);

        // Liked Songs is always present, even when empty — it is a fixed destination,
        // not a result, and hiding it makes the library look broken on a new profile.
        var liked = state.library.liked || [];
        var pinned = [Rows.card({
            name: 'Liked Songs',
            sub: liked.length + (liked.length === 1 ? ' song' : ' songs'),
            art: liked.length ? liked[0].art : null,
            onOpen: function () { Store.navigate('playlist', 'liked'); },
            onPlay: function () { playCollection(liked, 'Liked Songs'); }
        })];

        container.appendChild(shelf('Your library', grid(pinned.concat(playlistCards(state)))));

        var recent = state.library.recent || [];
        if (recent.length) {
            var list = document.createElement('div');
            list.className = 'track-list stagger';

            recent.slice(0, 8).forEach(function (track, i) {
                list.appendChild(Rows.trackRow({
                    index: i + 1,
                    track: track,
                    meta: track.author
                }));
            });

            container.appendChild(shelf('Recently played', list));
        }

        var stationsHost = document.createElement('div');
        stationsHost.className = 'card-grid';
        stationsHost.appendChild(Rows.skeletonRows(1));
        container.appendChild(shelf('Stations', stationsHost));

        loadStations(function (data) {
            // The view may have been navigated away from while the fetch was in flight.
            if (!stationsHost.isConnected) return;

            stationsHost.innerHTML = '';
            stationsHost.className = 'card-grid stagger';

            if (!data.length) {
                stationsHost.appendChild(Rows.emptyState(
                    'No stations configured',
                    'Add entries to data/stations.json to give players something to start from.'
                ));
                return;
            }

            data.forEach(function (station) {
                stationsHost.appendChild(Rows.card({
                    name: station.name,
                    art: station.art,
                    tint: station.color,
                    sub: station.description || (station.songs || []).length + ' songs',
                    onOpen: function () { playStation(station); },
                    onPlay: function () { playStation(station); }
                }));
            });
        });
    }

    return { render: render };

})();
