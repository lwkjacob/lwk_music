/*
 * app.js — panel lifecycle, routing, sidebar, keyboard shortcuts
 *
 * The single Lua message router lives here (the seeker_dual `_type` convention); engine
 * and widget messages are handled in their own files.
 */
'use strict';

(function () {

    var el = {};
    var lastEscapeAt = 0;

    /* Overwritten from Config on init. The alphabet is fixed here rather than sent
     * because it is not a setting — it is which characters do not get misread out loud,
     * and server/codes.lua uses the same one. */
    var codeLength = 5;
    var CODE_CHARS = /[^ABCDEFGHJKMNPQRSTUVWXYZ23456789]/g;

    function cache() {
        el.panel      = document.getElementById('panel');
        el.view       = document.getElementById('view');
        el.scroll     = document.getElementById('content-scroll');
        el.navItems   = Array.prototype.slice.call(document.querySelectorAll('.nav-item'));
        el.libraryList= document.getElementById('library-list');
        el.status     = document.getElementById('sidebar-status');
        el.back       = document.getElementById('btn-back');
        el.headSearch = document.getElementById('head-search');
        el.searchInput= document.getElementById('search-input');
        el.searchClear= document.getElementById('search-clear');
        el.headRight  = document.getElementById('head-right');
        el.createPl   = document.getElementById('btn-create-playlist');
        el.useCode    = document.getElementById('btn-use-code');
    }

    /* ── Routing ──────────────────────────────────────────────────────── */

    var VIEWS = {
        home: HomeView,
        search: SearchView,
        playlist: PlaylistView,
        queue: QueueView,
        settings: SettingsView
    };

    /* opts.quiet rebuilds the view in place: the scroll position is kept and the entry
     * animations are suppressed. Navigating is a new destination and should animate;
     * liking a track or renaming a playlist is the same destination redrawn, and playing
     * the arrival animation for that reads as the whole panel reloading itself under a
     * click that was meant to change one row. */
    function renderView(opts) {
        var quiet = opts === true || (opts && opts.quiet === true);

        var state = Store.get();
        var view = VIEWS[state.view] || HomeView;

        // Replacing the node rather than clearing it restarts the view-in animation;
        // an innerHTML wipe leaves the same element and the keyframes never re-run.
        var fresh = document.createElement('div');
        fresh.className = quiet ? 'view no-anim' : 'view';
        fresh.id = 'view';

        var scrollTop = el.scroll.scrollTop;

        el.view.replaceWith(fresh);
        el.view = fresh;

        view.render(fresh);

        // Restored after the content exists, or there is nothing to scroll back through.
        el.scroll.scrollTop = quiet ? scrollTop : 0;

        renderChrome();
    }

    /* Header and sidebar state that depends on the current view. */
    function renderChrome() {
        var state = Store.get();

        el.navItems.forEach(function (item) {
            item.classList.toggle('is-active', item.dataset.view === state.view);
        });

        el.headSearch.classList.toggle('hidden', state.view !== 'search');
        el.back.disabled = !Store.canGoBack();

        if (state.view === 'search') {
            // Focus is deferred so it lands after the view swap; focusing a node that is
            // about to be replaced does nothing.
            requestAnimationFrame(function () { el.searchInput.focus(); });
        }

        renderStatus();
        renderLibrary();
    }

    /* Tells the player why the controls are disabled, rather than leaving them greyed
     * out with no explanation. */
    function renderStatus() {
        var state = Store.get();
        el.headRight.innerHTML = '';

        if (state.canControl) {
            el.status.textContent = 'Nearby players can hear this.';
            el.status.classList.remove('is-warning');
            return;
        }

        var badge = document.createElement('div');
        badge.className = 'head-badge';
        badge.appendChild(Rows.svg('M12 15v2M7 10V7a5 5 0 0 1 10 0v3M5 10h14v10H5z'));

        var text = document.createElement('span');
        text.textContent = state.inVehicle ? 'Driver controls the stereo' : 'Not in a vehicle';
        badge.appendChild(text);
        el.headRight.appendChild(badge);

        el.status.textContent = state.inVehicle
            ? 'You can browse, but only the driver can change what is playing.'
            : 'Get in the driver seat of a vehicle to play music.';
        el.status.classList.add('is-warning');
    }

    function renderLibrary() {
        var state = Store.get();
        el.libraryList.innerHTML = '';

        var liked = state.library.liked || [];
        el.libraryList.appendChild(libraryItem({
            id: 'liked',
            name: 'Liked Songs',
            sub: 'Playlist · ' + liked.length + (liked.length === 1 ? ' song' : ' songs'),
            art: liked.length ? liked[0].art : null,
            isLikedTile: true
        }));

        var playlists = state.library.playlists || [];

        if (!playlists.length) {
            var hint = document.createElement('div');
            hint.className = 'library-empty';
            hint.textContent = 'Create a playlist to keep the tracks you come back to.';
            el.libraryList.appendChild(hint);
            return;
        }

        playlists.forEach(function (playlist) {
            el.libraryList.appendChild(libraryItem({
                id: playlist.id,
                name: playlist.name,
                sub: 'Playlist · ' + playlist.tracks.length
                    + (playlist.tracks.length === 1 ? ' song' : ' songs'),
                art: playlist.tracks.length ? playlist.tracks[0].art : null
            }));
        });
    }

    function libraryItem(opts) {
        var state = Store.get();

        var button = document.createElement('button');
        button.className = 'library-item';
        if (state.view === 'playlist' && state.viewParam === opts.id) {
            button.classList.add('is-active');
        }

        var art = document.createElement('div');
        art.className = 'li-art';
        if (opts.art) {
            var img = document.createElement('img');
            img.src = opts.art;
            img.alt = '';
            img.loading = 'lazy';
            art.appendChild(img);
        } else {
            art.appendChild(Rows.svg(opts.isLikedTile ? Rows.ICON.heart : Rows.ICON.note));
        }
        button.appendChild(art);

        var meta = document.createElement('div');
        meta.className = 'li-meta';

        var name = document.createElement('div');
        name.className = 'li-name';
        name.textContent = opts.name;
        meta.appendChild(name);

        var sub = document.createElement('div');
        sub.className = 'li-sub';
        sub.textContent = opts.sub;
        meta.appendChild(sub);

        button.appendChild(meta);
        button.addEventListener('click', function () {
            Store.navigate('playlist', opts.id);
        });

        return button;
    }

    /* ── Panel open / close ───────────────────────────────────────────── */

    function open(state) {
        Store.patch({
            library: state.library || Store.get().library,
            settings: state.settings || Store.get().settings,
            canControl: state.canControl === true,
            inVehicle: state.inVehicle === true,
            nowPlaying: state.nowPlaying || null
        });

        NowPlaying.setVolumeFromSettings(Store.get().settings.volume);

        // Reopen on the tab they were last on. Only these three: `playlist` needs a
        // viewParam that may since have been deleted, and `search` focuses its input on
        // render, which puts the panel in typing mode — so restoring it would take the
        // car's controls away from someone who only pressed the key to see what was on.
        var last = Store.get().settings.lastView;
        if (last === 'home' || last === 'queue' || last === 'settings') {
            Store.patch({ view: last, viewParam: null, history: [] });
        }

        el.panel.classList.remove('hidden');
        // Two frames: one to commit the layout, one for the transition to have a
        // starting point to animate from.
        requestAnimationFrame(function () {
            requestAnimationFrame(function () {
                el.panel.classList.add('is-open');
            });
        });

        renderView();
    }

    function close() {
        Menu.close();
        Modal.close();

        el.panel.classList.remove('is-open');
        setTimeout(function () {
            if (!el.panel.classList.contains('is-open')) el.panel.classList.add('hidden');
        }, 240);
    }

    function requestClose() {
        Bridge.post('closePanel', {});
        close();
    }

    /* ── Input ────────────────────────────────────────────────────────── */

    var typing = false;
    var typingRelease = null;

    /* Turning typing ON is immediate; turning it OFF waits a tick.
     *
     * Moving focus between two inputs fires focusout then focusin back to back. Acting on
     * the focusout straight away would hand passthrough back to the game and take it away
     * again a millisecond later, and any keystroke landing in that gap goes to the car. */
    function setTyping(value) {
        if (typingRelease) { clearTimeout(typingRelease); typingRelease = null; }

        if (!value) {
            typingRelease = setTimeout(function () {
                typingRelease = null;
                if (!typing) return;
                typing = false;
                Bridge.post('typing', { typing: false });
            }, 0);
            return;
        }

        if (typing) return;
        typing = true;
        Bridge.post('typing', { typing: true });
    }

    function bind() {
        el.navItems.forEach(function (item) {
            item.addEventListener('click', function () {
                Store.navigate(item.dataset.view);
            });
        });

        el.back.addEventListener('click', function () { Store.back(); });

        el.createPl.addEventListener('click', function () {
            Modal.prompt({
                title: 'Create playlist',
                value: 'My Playlist',
                confirmLabel: 'Create',
                onConfirm: function (name) {
                    Bridge.post('createPlaylist', { name: name }).then(function (res) {
                        if (!res || !res.ok) {
                            Toast.show((res && res.error) || 'Could not create playlist', 'error');
                            return;
                        }
                        Store.patch({ library: res.library });
                        Store.navigate('playlist', res.playlistId);
                    });
                }
            });
        });

        el.useCode.addEventListener('click', function () {
            Modal.prompt({
                title: 'Add a playlist',
                value: '',
                placeholder: 'Playlist code',
                confirmLabel: 'Add',
                maxLength: codeLength,
                // Fixed up as it is typed rather than rejected afterwards: these are read
                // out loud, so they arrive lowercase, with spaces, or with the dashes
                // somebody added to make them easier to say.
                transform: function (value) {
                    return value.toUpperCase().replace(CODE_CHARS, '').slice(0, codeLength);
                },
                onConfirm: function (code) {
                    Bridge.post('redeemCode', { code: code }).then(function (res) {
                        if (!res || !res.ok) {
                            Toast.show((res && res.error) || 'Could not add that playlist', 'error');
                            return;
                        }
                        Store.patch({ library: res.library });
                        Store.navigate('playlist', res.playlistId);
                        Toast.show('Added ' + res.name + ' to your library');
                    });
                }
            });
        });

        el.searchInput.addEventListener('input', function () {
            el.searchClear.classList.toggle('hidden', !el.searchInput.value);
            SearchView.onInput(el.searchInput.value);
        });

        el.searchClear.addEventListener('click', function () {
            el.searchInput.value = '';
            el.searchClear.classList.add('hidden');
            SearchView.onInput('');
            el.searchInput.focus();
        });

        // Typing in the search box must not trigger the panel's own shortcuts.
        el.searchInput.addEventListener('keydown', function (event) {
            event.stopPropagation();
            if (event.key === 'Escape') {
                if (el.searchInput.value) {
                    el.searchInput.value = '';
                    el.searchClear.classList.add('hidden');
                    SearchView.onInput('');
                } else {
                    requestClose();
                }
            }
        });

        // Lua leaves input passthrough on so the car stays driveable with the panel up,
        // which means keystrokes reach the game as well as the page. That is wrong the
        // moment a text field has focus, so Lua is told to suspend passthrough for as
        // long as one does. Delegated from the document so the modal's input — which is
        // created and destroyed on demand — is covered without wiring it separately.
        document.addEventListener('focusin', function (event) {
            if (event.target.tagName === 'INPUT') setTyping(true);
        });
        document.addEventListener('focusout', function (event) {
            if (event.target.tagName === 'INPUT') setTyping(false);
        });

        document.addEventListener('keydown', function (event) {
            if (el.panel.classList.contains('hidden')) return;

            if (event.key === 'Escape') { onEscape(); return; }

            if (event.key === ' ') {
                event.preventDefault();
                var np = Store.get().nowPlaying;
                if (np && Store.get().canControl) {
                    Bridge.post('setPaused', { paused: !np.paused });
                }
                return;
            }

            // Ctrl+F / "/" jump to search, matching the desktop client.
            if ((event.ctrlKey && event.key.toLowerCase() === 'f') || event.key === '/') {
                event.preventDefault();
                Store.navigate('search');
            }
        });
    }

    /* Escape arrives twice — once from the browser and once forwarded by Lua, because
     * the game swallows the key while NUI focus is held. Whichever lands first wins and
     * the other is ignored. */
    function onEscape() {
        var now = Date.now();
        if (now - lastEscapeAt < 200) return;
        lastEscapeAt = now;

        if (Modal.isOpen()) { Modal.close(); return; }
        if (Menu.isOpen()) { Menu.close(); return; }

        requestClose();
    }

    /* ── Lua -> panel ─────────────────────────────────────────────────── */

    Bridge.on('init', function (msg) {
        if (msg.codeLength) codeLength = msg.codeLength;
        // Config.showWidget: whether the card exists on this server at all, as opposed to
        // settings.showWidget, which is whether this player wants to see it.
        if (msg.widgetAvailable !== undefined) {
            Store.patch({ widgetAvailable: msg.widgetAvailable === true });
        }
        if (msg.autoplayAvailable !== undefined) {
            Store.patch({ autoplayAvailable: msg.autoplayAvailable === true });
        }
        if (msg.settings) {
            Store.patch({ settings: msg.settings });
            NowPlaying.setVolumeFromSettings(msg.settings.volume);
        }
    });

    Bridge.on('openPanel', function (msg) {
        open(msg.state || {});
    });

    Bridge.on('closePanel', function () {
        close();
    });

    Bridge.on('escape', function () {
        if (el.panel.classList.contains('hidden')) return;
        onEscape();
    });

    /* Pushed whenever the vehicle's playback state or the player's seat changes. */
    Bridge.on('panelState', function (msg) {
        var state = msg.state || {};
        var previous = Store.get().nowPlaying;

        Store.patch({
            canControl: state.canControl === true,
            inVehicle: state.inVehicle === true,
            nowPlaying: state.nowPlaying || null,
            library: state.library || Store.get().library
        });

        // A track change can invalidate what a view is showing (the queue view most
        // obviously), so those re-render; everything else is handled by subscribers.
        var next = Store.get().nowPlaying;
        var trackChanged = (previous && previous.videoId) !== (next && next.videoId);
        // Both lists, since the queue view draws both and either can change on its own.
        var queueChanged = JSON.stringify([
            previous && previous.queue, previous && previous.upNext
        ]) !== JSON.stringify([
            next && next.queue, next && next.upNext
        ]);

        if (Store.get().view === 'queue' && (trackChanged || queueChanged)) {
            // Pushed by the game, not asked for by the player: the queue list should
            // update under them without the view appearing to reload.
            renderView({ quiet: true });
        } else {
            renderChrome();
        }
    });

    /* ── Boot ─────────────────────────────────────────────────────────── */

    document.addEventListener('DOMContentLoaded', function () {
        cache();
        bind();

        Widget.init();
        NowPlaying.init();

        // Wrapped rather than passed directly: subscribers are called with (state, keys),
        // and renderView reads its first argument as options.
        Store.subscribe(['view', 'viewParam'], function () { renderView(); });
        Store.subscribe(['library'], function () {
            renderLibrary();
            // A library change alters what the home and playlist views show, but the
            // player has not gone anywhere — redraw without the arrival animation.
            var view = Store.get().view;
            if (view === 'home' || view === 'playlist') renderView({ quiet: true });
        });
        Store.subscribe(['canControl', 'inVehicle'], renderChrome);

        Bridge.post('nuiReady', {});
    });

})();
