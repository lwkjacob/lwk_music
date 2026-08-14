/*
 * search.js — YouTube search and link pasting
 *
 * Requests are debounced and versioned. Debouncing keeps the server-side rate limiter
 * from rejecting a fast typist; versioning means a slow response for "dr" can never
 * overwrite the results for "drake" that came back first.
 */
'use strict';

var SearchView = (function () {

    var DEBOUNCE_MS = 320;

    var timer = null;
    var requestId = 0;
    var container = null;

    /* Anything that parses as a YouTube link is resolved directly instead of searched —
     * a pasted URL is a specific request, not a query. */
    function looksLikeLink(text) {
        return /youtu\.be\/|youtube\.com\//i.test(text);
    }

    /* A link with a list= on it. Checked before the video case because a link copied from
     * inside a playlist carries both, and the playlist is the more useful reading of it —
     * the video is the first row of what comes back either way.
     *
     * The auto-generated mixes (RD…, UL…) and the private Liked/Watch Later lists are
     * excluded here as well as in Lua: they cannot be read anonymously, so treating one
     * as a playlist would mean a round trip to be told it is empty. */
    function looksLikePlaylist(text) {
        var match = /[?&]list=([\w-]+)/.exec(text);
        if (!match) return false;

        var id = match[1];
        return id !== 'LL' && id !== 'WL' && !/^RD/.test(id) && !/^UL/.test(id);
    }

    /* `attempt` is only ever set by the rate-limit retry below; callers omit it. */
    function run(query, attempt) {
        var id = ++requestId;
        attempt = attempt || 0;

        if (!query) {
            Store.patch({
                searchResults: [], searchLoading: false, searchQuery: '', searchPlaylist: null
            });
            return;
        }

        Store.patch({ searchQuery: query, searchLoading: true, searchPlaylist: null });
        renderInto(container);

        if (looksLikePlaylist(query)) {
            Bridge.post('resolvePlaylist', { url: query }).then(function (res) {
                if (id !== requestId) return;

                if (!res || !res.ok || !res.tracks || !res.tracks.length) {
                    Store.patch({ searchResults: [], searchLoading: false });
                    renderInto(container);
                    Toast.show((res && res.error) || 'Could not load that playlist', 'error');
                    return;
                }

                Store.patch({
                    searchResults: res.tracks,
                    searchLoading: false,
                    searchPlaylist: {
                        name: res.name || 'YouTube playlist',
                        tracks: res.tracks,
                        // What the playlist actually holds, which is not always what we
                        // brought back — see the banner.
                        total: res.total || res.tracks.length
                    }
                });
                renderInto(container);
            });
            return;
        }

        if (looksLikeLink(query)) {
            Bridge.post('resolve', { url: query }).then(function (res) {
                if (id !== requestId) return;

                if (!res || !res.ok) {
                    Store.patch({ searchResults: [], searchLoading: false });
                    renderInto(container);
                    Toast.show((res && res.error) || 'Could not load that link', 'error');
                    return;
                }

                Store.patch({ searchResults: [res.track], searchLoading: false });
                renderInto(container);
            });
            return;
        }

        Bridge.post('search', { query: query }).then(function (res) {
            if (id !== requestId) return;

            // Rate limited. The server says how long is left, so this waits it out and
            // asks again rather than showing the player an empty result set. One retry
            // only, and the id check drops it if they have typed on in the meantime.
            if (res && res.retryAfter && attempt === 0) {
                setTimeout(function () {
                    if (id === requestId) run(query, 1);
                }, res.retryAfter + 50);
                return;
            }

            if (!res || !res.ok) {
                Store.patch({ searchResults: [], searchLoading: false });
                renderInto(container);
                if (res && res.error) Toast.show(res.error, 'error');
                return;
            }

            Store.patch({ searchResults: res.results || [], searchLoading: false });
            renderInto(container);
        });
    }

    function onInput(value) {
        if (timer) clearTimeout(timer);

        var query = value.trim();
        if (!query) {
            requestId++;   // cancels anything in flight
            Store.patch({
                searchResults: [], searchLoading: false, searchQuery: '', searchPlaylist: null
            });
            renderInto(container);
            return;
        }

        timer = setTimeout(function () { run(query); }, DEBOUNCE_MS);
    }

    function renderInto(host) {
        if (!host || !host.isConnected) return;
        host.innerHTML = '';

        var state = Store.get();

        if (state.searchLoading) {
            host.appendChild(Rows.skeletonRows(8));
            return;
        }

        if (!state.searchQuery) {
            host.appendChild(Rows.emptyState(
                'Search for something to play',
                'Type an artist or a song, or paste a YouTube link — a playlist link brings '
                    + 'the whole playlist in. Whatever you pick plays on the car stereo and '
                    + 'anyone nearby will hear it.',
                'M11 4a7 7 0 1 0 0 14 7 7 0 0 0 0-14zm9 16-4-4'
            ));
            return;
        }

        if (!state.searchResults.length) {
            host.appendChild(Rows.emptyState(
                'No results for "' + state.searchQuery + '"',
                'Try a different spelling, or paste the YouTube link directly.'
            ));
            return;
        }

        var playlist = state.searchPlaylist;
        if (playlist) host.appendChild(playlistBanner(playlist));

        var contextName = playlist ? playlist.name : 'Search results';

        var list = document.createElement('div');
        list.className = 'track-list stagger';

        state.searchResults.forEach(function (track, i) {
            list.appendChild(Rows.trackRow({
                index: i + 1,
                track: track,
                meta: track.author,
                // Playing a result lines up everything below it as Next up, so picking
                // the first hit gives you a session rather than one song and silence.
                onPlay: function () {
                    Rows.playTrack(track, {
                        upNext: state.searchResults.slice(i + 1),
                        contextName: contextName
                    });
                }
            }));
        });

        host.appendChild(list);
    }

    /* Shown above the results when they came from a pasted playlist link. Importing is
     * offered rather than done: a link is often pasted to hear one thing off it, and a
     * playlist appearing in the library uninvited every time somebody does that would be
     * a mess to clean up. Playing works without importing — the rows below already do. */
    function playlistBanner(playlist) {
        var bar = document.createElement('div');
        bar.className = 'import-banner';

        var text = document.createElement('div');
        text.className = 'import-text';

        var name = document.createElement('div');
        name.className = 'import-name';
        name.textContent = playlist.name;
        text.appendChild(name);

        var sub = document.createElement('div');
        sub.className = 'import-sub';
        // A long playlist is cut off at the import limit, and saying so is the difference
        // between a limit and a list that quietly lost half of itself. Private, deleted
        // and live entries are counted by YouTube but cannot be played, so the two
        // numbers can differ by a few without anything being wrong.
        var count = playlist.tracks.length;
        var total = playlist.total || count;

        sub.textContent = total > count
            ? 'YouTube playlist · first ' + count + ' of ' + total + ' tracks'
            : 'YouTube playlist · ' + count + (count === 1 ? ' track' : ' tracks');
        text.appendChild(sub);

        bar.appendChild(text);

        var play = document.createElement('button');
        play.className = 'btn btn-ghost';
        play.textContent = 'Play';
        play.addEventListener('click', function () {
            Rows.playTrack(playlist.tracks[0], {
                upNext: playlist.tracks.slice(1),
                contextName: playlist.name
            });
        });
        bar.appendChild(play);

        var save = document.createElement('button');
        save.className = 'btn btn-primary';
        save.textContent = 'Add to library';
        save.addEventListener('click', function () {
            save.disabled = true;
            Bridge.post('importPlaylist', { name: playlist.name, tracks: playlist.tracks })
                .then(function (res) {
                    if (!res || !res.ok) {
                        save.disabled = false;
                        Toast.show((res && res.error) || 'Could not save that playlist', 'error');
                        return;
                    }
                    Store.patch({ library: res.library });
                    Store.navigate('playlist', res.playlistId);
                    Toast.show('Added ' + res.name + ' to your library');
                });
        });
        bar.appendChild(save);

        return bar;
    }

    function render(host) {
        container = host;
        renderInto(host);
    }

    return { render: render, onInput: onInput };

})();
