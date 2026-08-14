/*
 * store.js — application state and change notification
 *
 * One mutable object plus a subscriber list. Views subscribe to the slices they care
 * about and re-render on change, which keeps render logic out of the message handlers.
 *
 * Deliberately not reactive-by-property: mutations go through set()/patch() so a batch
 * of related changes produces one notification instead of five renders.
 */
'use strict';

var Store = (function () {

    var state = {
        // Playback, mirrored from the vehicle's statebag via Lua.
        // queue is what the player added by hand; upNext is the rest of the collection
        // playing, named by contextName. See startTrack in server/main.lua.
        nowPlaying: null,     // { videoId, title, author, art, duration, paused, position,
                              //   queue, upNext, contextName, shuffle, repeatMode }
        canControl: false,    // driver of a vehicle that can have a stereo
        inVehicle: false,

        // Local, from KVP.
        library: { playlists: [], liked: [], recent: [] },
        settings: {
            volume: 0.6, shuffle: false, repeatMode: 'off', lastView: 'home',
            showWidget: true, othersVolume: 1, muteOthers: false, autoplay: true
        },

        // Config.showWidget, sent once on init: whether this server draws the in-vehicle
        // card at all. settings.showWidget is the player's own answer on top of it.
        widgetAvailable: true,
        // Config.autoplay, same arrangement: the server decides whether the feature
        // exists, settings.autoplay is whether this player wants it.
        autoplayAvailable: true,

        // UI only.
        view: 'home',
        viewParam: null,      // playlist id when view === 'playlist'
        history: [],          // view stack for the back button
        searchQuery: '',
        searchResults: [],
        searchLoading: false,
        // Set when the results came from a pasted playlist link rather than a search:
        // { name, tracks }. Drives the import banner above the results.
        searchPlaylist: null,
        muted: false,
        // Position is tracked separately from nowPlaying because it ticks every frame
        // and must not trigger a full re-render.
        position: 0,
        scrubbing: false
    };

    var subscribers = [];

    function get() {
        return state;
    }

    function notify(keys) {
        for (var i = 0; i < subscribers.length; i++) {
            var sub = subscribers[i];
            if (!sub.keys) { sub.fn(state, keys); continue; }

            for (var k = 0; k < keys.length; k++) {
                if (sub.keys.indexOf(keys[k]) !== -1) { sub.fn(state, keys); break; }
            }
        }
    }

    /* Shallow-merges a patch and notifies once with the changed keys. */
    function patch(changes) {
        var keys = [];
        for (var key in changes) {
            if (!Object.prototype.hasOwnProperty.call(changes, key)) continue;
            if (state[key] === changes[key]) continue;
            state[key] = changes[key];
            keys.push(key);
        }
        if (keys.length) notify(keys);
        return keys.length > 0;
    }

    /* keys: array of state keys to watch, or null to hear about everything. */
    function subscribe(keys, fn) {
        subscribers.push({ keys: keys, fn: fn });
    }

    /* Navigation keeps its own stack so Back returns to where you actually were,
     * including back through search results into a playlist. */
    function navigate(view, param) {
        if (state.view === view && state.viewParam === param) return;

        state.history.push({ view: state.view, param: state.viewParam });
        if (state.history.length > 20) state.history.shift();

        state.view = view;
        state.viewParam = param || null;
        notify(['view', 'viewParam']);

        Bridge.post('saveSetting', { key: 'lastView', value: view });
    }

    function back() {
        var previous = state.history.pop();
        if (!previous) return false;

        state.view = previous.view;
        state.viewParam = previous.param;
        notify(['view', 'viewParam']);
        return true;
    }

    function canGoBack() {
        return state.history.length > 0;
    }

    /* Is this track in Liked Songs? Used by both the now-playing heart and track rows. */
    function isLiked(videoId) {
        var liked = state.library.liked || [];
        for (var i = 0; i < liked.length; i++) {
            if (liked[i].videoId === videoId) return true;
        }
        return false;
    }

    function findPlaylist(id) {
        var playlists = state.library.playlists || [];
        for (var i = 0; i < playlists.length; i++) {
            if (playlists[i].id === id) return playlists[i];
        }
        return null;
    }

    return {
        get: get,
        patch: patch,
        subscribe: subscribe,
        notify: notify,
        navigate: navigate,
        back: back,
        canGoBack: canGoBack,
        isLiked: isLiked,
        findPlaylist: findPlaylist
    };

})();
