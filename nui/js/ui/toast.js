/*
 * toast.js — transient messages above the now-playing bar
 */
'use strict';

var Toast = (function () {

    var host = null;
    var DURATION = 2600;
    var MAX = 3;

    function getHost() {
        if (!host) host = document.getElementById('toasts');
        return host;
    }

    function remove(el) {
        if (!el.parentNode) return;
        el.classList.add('is-leaving');
        // Matches the toast-out duration in anim.css; removing before it finishes cuts
        // the animation off mid-way.
        setTimeout(function () {
            if (el.parentNode) el.parentNode.removeChild(el);
        }, 200);
    }

    function show(message, kind) {
        var parent = getHost();
        if (!parent) return;

        // Oldest first, so a burst of errors does not push the newest one off screen.
        while (parent.children.length >= MAX) {
            parent.removeChild(parent.firstChild);
        }

        var el = document.createElement('div');
        el.className = 'toast' + (kind === 'error' ? ' is-error' : '');
        el.textContent = message;
        parent.appendChild(el);

        setTimeout(function () { remove(el); }, DURATION);
    }

    return { show: show };

})();
