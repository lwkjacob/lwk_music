/*
 * widget.js — the in-vehicle now-playing card
 *
 * Entirely driven by Lua: client/widget.lua decides when it is visible and pushes track
 * updates once a second. Nothing here reads the store, because the widget is on screen
 * in situations where the panel has never been opened and the store is still empty.
 */
'use strict';

var Widget = (function () {

    var el = {};
    var currentVideoId = null;
    var duration = 0;

    var editing = false;
    var hint = null;
    var defaultPosition = 'bottom-left';
    // { x, y } as fractions of the viewport for the card's top-left corner, or null to
    // sit in the corner named by defaultPosition.
    var offset = null;

    function applyPosition() {
        var root = el.root;

        if (!offset) {
            root.dataset.position = defaultPosition;
            ['left', 'top', 'right', 'bottom'].forEach(function (prop) {
                root.style.removeProperty(prop);
            });
            return;
        }

        // Re-clamped on every apply, not just on drop. The stored value is a fraction of
        // whatever viewport it was dragged in; on a narrower one the same fraction can
        // put the right edge of the card past the screen.
        var width = root.offsetWidth || 296;
        var height = root.offsetHeight || 78;
        var x = Math.max(0, Math.min(window.innerWidth - width, offset.x * window.innerWidth));
        var y = Math.max(0, Math.min(window.innerHeight - height, offset.y * window.innerHeight));

        root.dataset.position = 'custom';
        root.style.left = x + 'px';
        root.style.top = y + 'px';
        root.style.right = 'auto';
        root.style.bottom = 'auto';
    }

    function readPlacement(msg) {
        if (msg.position) defaultPosition = msg.position;
        offset = (msg.offset && typeof msg.offset.x === 'number') ? msg.offset : null;
        applyPosition();
    }

    function setEditing(value) {
        editing = value;
        el.root.classList.toggle('is-editing', value);

        if (value && !hint) {
            hint = document.createElement('div');
            hint.className = 'widget-hint';
            hint.textContent = 'Drag to move · Esc or Enter when done';
            el.root.appendChild(hint);
        }
    }

    function beginDrag(event) {
        if (!editing) return;
        event.preventDefault();

        var rect = el.root.getBoundingClientRect();
        // Where inside the card the pointer grabbed it, so it does not jump to have its
        // corner under the cursor on the first move.
        var grabX = event.clientX - rect.left;
        var grabY = event.clientY - rect.top;

        el.root.classList.add('is-dragging');

        function move(moveEvent) {
            var x = Math.max(0, Math.min(window.innerWidth - rect.width, moveEvent.clientX - grabX));
            var y = Math.max(0, Math.min(window.innerHeight - rect.height, moveEvent.clientY - grabY));

            el.root.style.left = x + 'px';
            el.root.style.top = y + 'px';
            el.root.style.right = 'auto';
            el.root.style.bottom = 'auto';
            el.root.dataset.position = 'custom';

            offset = { x: x / window.innerWidth, y: y / window.innerHeight };
        }

        function up() {
            document.removeEventListener('pointermove', move);
            document.removeEventListener('pointerup', up);
            el.root.classList.remove('is-dragging');
            // Saved on release rather than continuously: the Lua side debounces KVP
            // writes anyway, and one write per drag is cheaper than one per pixel.
            if (offset) Bridge.post('widgetMoved', offset);
        }

        document.addEventListener('pointermove', move);
        document.addEventListener('pointerup', up);
    }

    function cache() {
        el.root     = document.getElementById('widget');
        el.art      = document.getElementById('widget-art');
        el.title    = document.getElementById('widget-title');
        el.author   = document.getElementById('widget-author');
        el.progress = document.getElementById('widget-progress-fill');
    }

    function setTrack(track) {
        if (!track) return;

        duration = track.duration || 0;

        if (track.videoId !== currentVideoId) {
            currentVideoId = track.videoId;

            Marquee.apply(el.title, track.title);
            el.author.textContent = track.author || '';

            el.art.classList.remove('is-loaded');
            el.art.onload = function () { el.art.classList.add('is-loaded'); };
            el.art.src = track.art || '';

            // The widget shares --accent with the panel. When only the widget is on
            // screen this is the one thing keeping it tied to the artwork.
            ColorExtract.fromArt(track.art, track.videoId);

            // A new track restarts the bar. Without dropping the transition first the
            // fill would spend a second sliding back from wherever it was.
            el.progress.style.transition = 'none';
            el.progress.style.transform = 'scaleX(0)';
            // Forced reflow so the transition-less reset is committed before it is
            // re-enabled; otherwise both style writes collapse into one frame.
            void el.progress.offsetWidth;
            el.progress.style.removeProperty('transition');
        }
    }

    function setProgress(position) {
        if (duration <= 0) {
            el.progress.style.transform = 'scaleX(0)';
            return;
        }
        el.progress.style.transform =
            'scaleX(' + Math.max(0, Math.min(1, position / duration)) + ')';
    }

    function show(msg) {
        readPlacement(msg);
        setTrack(msg.track);
        el.root.classList.toggle('is-paused', msg.paused === true);

        el.root.classList.remove('hidden');
        // The slide-in transition only runs if the element is already laid out when
        // is-visible lands, so the class change is deferred one frame.
        requestAnimationFrame(function () {
            requestAnimationFrame(function () {
                el.root.classList.add('is-visible');
            });
        });
    }

    function hide() {
        el.root.classList.remove('is-visible');
        currentVideoId = null;

        // Matches the widget transition in anim.css; hiding sooner cuts the slide-out.
        setTimeout(function () {
            if (!el.root.classList.contains('is-visible')) {
                el.root.classList.add('hidden');
            }
        }, 340);
    }

    function init() {
        cache();
        el.root.addEventListener('pointerdown', beginDrag);

        // A resolution change moves the corner the card was clamped against, so the
        // stored fraction has to be re-applied against the new viewport.
        window.addEventListener('resize', function () {
            if (offset) applyPosition();
        });
    }

    return {
        init: init,
        show: show,
        hide: hide,
        setEditing: setEditing,
        readPlacement: readPlacement,
        setTrack: setTrack,
        setProgress: setProgress,
        setPaused: function (paused) {
            el.root.classList.toggle('is-paused', paused === true);
        }
    };

})();

/* ── Lua -> widget ─────────────────────────────────────────────────────── */

Bridge.on('widget', function (msg) {
    if (msg.visible) Widget.show(msg);
    else Widget.hide();
});

Bridge.on('widgetEdit', function (msg) {
    Widget.setEditing(msg.editing === true);
    if (msg.editing) Widget.show(msg);
    else Widget.hide();
});

Bridge.on('widgetReset', function (msg) {
    Widget.readPlacement({ position: msg.position, offset: null });
});

Bridge.on('widgetUpdate', function (msg) {
    Widget.setTrack(msg.track);
    Widget.setPaused(msg.paused);
    Widget.setProgress(msg.position || 0);
});
