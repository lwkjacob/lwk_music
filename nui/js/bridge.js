/*
 * bridge.js — NUI <-> Lua transport
 *
 * Every message from Lua carries a `_type` discriminator (the seeker_dual convention);
 * app.js registers one handler per type against Bridge.on. Outbound calls go through
 * Bridge.post, which resolves with whatever the RegisterNUICallback passed to cb().
 */
'use strict';

var Bridge = (function () {

    var handlers = {};

    // GetParentResourceName is injected by CEF, but not when the page is opened in a
    // normal browser for styling work. Falling back keeps the UI inspectable outside
    // the game; posts just fail harmlessly there.
    var RESOURCE = (typeof GetParentResourceName === 'function')
        ? GetParentResourceName()
        : 'lwk_music';

    var IN_GAME = (typeof GetParentResourceName === 'function');

    function post(name, data) {
        if (!IN_GAME) return Promise.resolve(null);

        return fetch('https://' + RESOURCE + '/' + name, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json; charset=UTF-8' },
            body: JSON.stringify(data || {})
        }).then(function (res) {
            return res.json();
        }).catch(function () {
            // A rejected post must never break a UI interaction — the callback either
            // did not exist or the resource is stopping. Callers treat null as "no
            // answer" and leave their optimistic state alone.
            return null;
        });
    }

    function on(type, fn) {
        handlers[type] = fn;
    }

    window.addEventListener('message', function (event) {
        var data = event.data;
        if (!data || typeof data._type !== 'string') return;

        var fn = handlers[data._type];
        if (!fn) return;

        try {
            fn(data);
        } catch (err) {
            console.error('[lwk_music] handler "' + data._type + '" threw:', err);
        }
    });

    return { post: post, on: on, inGame: IN_GAME };

})();
