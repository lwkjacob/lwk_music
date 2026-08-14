/*
 * queue.js — what is playing now, what is queued, and what is up next after that
 *
 * Two lists, deliberately. "Queue" is only ever what somebody added by hand and it plays
 * first; "Next up" is the rest of the playlist or station that is running. They used to
 * be one list, which meant starting a playlist buried anything you queued under thirty
 * tracks you had not asked for. They are rendered apart, reordered apart, and the server
 * drains the queue before it touches Next up.
 *
 * The reorder is pointer-driven rather than HTML5 drag-and-drop: native DnD in CEF
 * gives no control over the drag image and drops the cursor, both of which are obvious
 * on an overlay sitting on top of a game.
 *
 * Rows are a fixed height, so the target index is arithmetic on the pointer offset and
 * the rows in between are displaced with a transform. Nothing is measured per frame and
 * nothing is re-rendered until the drop.
 */
'use strict';

var QueueView = (function () {

    var ROW_HEIGHT = 56;   // must match .track-row in main.css

    // How far the pointer has to travel before this counts as a drag rather than a click.
    // The whole row is the handle, so without a threshold every click-to-play would lift
    // the row and every drop would look like a misfire.
    var DRAG_THRESHOLD = 4;

    var drag = null;
    /* drag = { rows, el, fromIndex, toIndex, startY, list, onCommit, active } */

    function beginDrag(event, index, rows, list, onCommit) {
        // Buttons inside the row own their own gestures.
        if (event.button !== 0 || event.target.closest('.icon-btn')) return;

        event.preventDefault();
        event.stopPropagation();

        var el = rows[index];
        el.setPointerCapture(event.pointerId);

        drag = {
            rows: rows,
            el: el,
            fromIndex: index,
            toIndex: index,
            startY: event.clientY,
            list: list,
            onCommit: onCommit,
            pointerId: event.pointerId,
            active: false
        };
    }

    /* Turns a held pointer into an actual drag, once it has moved far enough to mean it. */
    function activateDrag() {
        drag.active = true;
        drag.el.classList.add('row-dragging');

        // The lifted row must not animate — it follows the pointer directly.
        drag.el.style.transition = 'none';
        drag.el.style.zIndex = '2';
        drag.el.style.position = 'relative';

        drag.rows.forEach(function (row) {
            if (row !== drag.el) row.classList.add('flip-move');
        });
    }

    function moveDrag(event) {
        if (!drag) return;

        var dy = event.clientY - drag.startY;

        if (!drag.active) {
            if (Math.abs(dy) < DRAG_THRESHOLD) return;
            activateDrag();
        }

        drag.el.style.transform = 'translate3d(0, ' + dy + 'px, 0)';

        var target = drag.fromIndex + Math.round(dy / ROW_HEIGHT);
        target = Math.max(0, Math.min(drag.rows.length - 1, target));
        if (target === drag.toIndex) return;

        drag.toIndex = target;

        // Everything between the origin and the target slides one slot to make room.
        drag.rows.forEach(function (row, i) {
            if (row === drag.el) return;

            var shift = 0;
            if (drag.fromIndex < target && i > drag.fromIndex && i <= target) {
                shift = -ROW_HEIGHT;
            } else if (drag.fromIndex > target && i >= target && i < drag.fromIndex) {
                shift = ROW_HEIGHT;
            }

            row.style.transform = shift ? 'translate3d(0, ' + shift + 'px, 0)' : '';
        });
    }

    function endDrag(event) {
        if (!drag) return;

        var current = drag;
        drag = null;

        try { current.el.releasePointerCapture(current.pointerId); } catch (err) { /* gone */ }

        current.rows.forEach(function (row) {
            row.classList.remove('row-dragging', 'flip-move');
            row.style.transform = '';
            row.style.transition = '';
            row.style.zIndex = '';
            row.style.position = '';
        });

        if (!current.active) return;

        // The row is still under the pointer, so releasing it fires a click on the row —
        // which plays the track and truncates the queue to everything after it. Nobody
        // who just dropped a row meant to do that, so the click that belongs to this
        // gesture is swallowed. Capture phase, because the listener it has to beat is on
        // the row itself.
        var swallowClick = function (clickEvent) {
            clickEvent.stopPropagation();
            clickEvent.preventDefault();
        };
        document.addEventListener('click', swallowClick, true);
        setTimeout(function () {
            document.removeEventListener('click', swallowClick, true);
        }, 0);

        if (current.toIndex === current.fromIndex) return;

        var next = current.list.slice();
        var moved = next.splice(current.fromIndex, 1)[0];
        next.splice(current.toIndex, 0, moved);

        current.onCommit(next);
    }

    document.addEventListener('pointermove', moveDrag);
    document.addEventListener('pointerup', endDrag);
    document.addEventListener('pointercancel', endDrag);

    /* `kind` is 'queue' or 'upNext' — the field on nowPlaying, the key setQueue expects,
     * and the key into listEls, all the same string so none of them can drift. Only the
     * list that changed is sent; the server leaves the other one alone. */
    function commitList(kind, list) {
        var message = {};
        message[kind] = list;
        Bridge.post('setQueue', message);

        // Optimistic: the statebag round trip is fast but not instant, and the list
        // sitting in the old order after a drop looks broken.
        //
        // Written as a fresh nowPlaying rather than an edit to the one in the store, and
        // the list is rebuilt here rather than left to a subscriber. Both matter: nothing
        // re-renders a view on 'nowPlaying' alone, and app.js decides whether the arriving
        // statebag is worth re-rendering by comparing the queue it had against the queue
        // that came back — so mutating the old object in place makes that comparison see
        // no change and skip the render too. Between them, a reorder used to reach the
        // server and never reach the screen.
        var np = Store.get().nowPlaying;
        if (!np) return;

        var next = {};
        for (var key in np) {
            if (Object.prototype.hasOwnProperty.call(np, key)) next[key] = np[key];
        }
        next[kind] = list;

        Store.patch({ nowPlaying: next });

        if (!list.length) {
            // The section itself goes away when its list empties, so the whole view has
            // to be redrawn rather than just the list swapped.
            Store.notify(['view']);
            return;
        }
        rebuildList(kind, list);
    }

    function section(title, subtitle) {
        var head = document.createElement('div');
        head.className = 'shelf-head';
        head.style.marginBottom = '10px';

        var heading = document.createElement('h2');
        heading.className = 'shelf-title';
        heading.style.fontSize = '17px';
        heading.textContent = title;
        head.appendChild(heading);

        if (subtitle) {
            var sub = document.createElement('span');
            sub.className = 'shelf-more';
            sub.style.pointerEvents = 'none';
            sub.textContent = subtitle;
            head.appendChild(sub);
        }

        return head;
    }

    /* Each list is kept as its own node so a reorder can swap it for a freshly numbered
     * one without re-rendering the view around it — a full renderView() resets the scroll
     * position and replays the entry animation, which after a drop reads as the panel
     * having jumped rather than the row having moved. */
    var listEls = { queue: null, upNext: null };

    function buildList(kind, list, canControl) {
        var el = document.createElement('div');
        el.className = 'track-list';
        var rows = [];

        list.forEach(function (track, i) {
            var extra = [{
                label: kind === 'queue' ? 'Remove from queue' : 'Remove from Next up',
                danger: true,
                onClick: function () {
                    var next = list.slice();
                    next.splice(i, 1);
                    commitList(kind, next);
                }
            }];

            var row = Rows.trackRow({
                index: i + 1,
                track: track,
                meta: track.author,
                extraMenu: extra,
                onPlay: function () {
                    // Jumping ahead drops everything above it in the list it was in, and
                    // leaves the other list alone — skipping into the middle of a playlist
                    // must not throw away what somebody queued, and playing a queued track
                    // must not end the playlist it was queued during.
                    var np = Store.get().nowPlaying || {};

                    if (kind === 'queue') {
                        Rows.playTrack(track, {
                            queue: list.slice(i + 1),
                            upNext: np.upNext || [],
                            contextName: np.contextName || ''
                        });
                    } else {
                        Rows.playTrack(track, {
                            upNext: list.slice(i + 1),
                            contextName: np.contextName || ''
                        });
                    }
                }
            });

            if (canControl) {
                // The whole row is the handle. It used to be the artwork alone, on the
                // grounds that it is the only part of the row with no click of its own —
                // but nothing on screen said so, so the answer to "drag to reorder" was
                // a 40 px target nobody could find. Click-to-play still works: a press
                // only becomes a drag once it has moved DRAG_THRESHOLD.
                row.style.cursor = 'grab';
                row.addEventListener('pointerdown', function (event) {
                    beginDrag(event, i, rows, list, function (next) {
                        commitList(kind, next);
                    });
                });
            }

            rows.push(row);
            el.appendChild(row);
        });

        listEls[kind] = el;
        return el;
    }

    /* Swaps one list for a freshly numbered one. No-op if the view has moved on —
     * document.contains rather than parentNode, because renderView() replaces the view
     * wrapper wholesale and the old list stays happily parented inside the detached one. */
    function rebuildList(kind, list) {
        var old = listEls[kind];
        if (!old || !document.contains(old)) return;
        old.replaceWith(buildList(kind, list, Store.get().canControl));
    }

    function render(container) {
        var state = Store.get();
        var np = state.nowPlaying;

        listEls = { queue: null, upNext: null };
        // A re-render mid-drag (a track change arriving, say) detaches the rows being
        // dragged. Committing after that would post the queue as it looked before the
        // change, so the gesture is abandoned instead.
        drag = null;

        if (!np) {
            container.appendChild(Rows.emptyState(
                'Nothing in the queue',
                state.inVehicle
                    ? 'Play something and whatever comes next will show up here.'
                    : 'Get in a vehicle to use the stereo.',
                Rows.ICON.queue
            ));
            return;
        }

        var heading = document.createElement('h1');
        heading.className = 'shelf-title';
        heading.style.margin = '10px 0 24px';
        heading.style.fontSize = '31px';
        heading.textContent = 'Queue';
        container.appendChild(heading);

        container.appendChild(section('Now playing'));

        var current = document.createElement('div');
        current.className = 'track-list';
        current.appendChild(Rows.trackRow({
            index: 1,
            track: np,
            meta: np.author,
            onPlay: function () { /* already playing */ }
        }));
        container.appendChild(current);

        var queue = np.queue || [];
        var upNext = np.upNext || [];
        var reorderHint = state.canControl ? 'Drag to reorder' : '';

        if (!queue.length && !upNext.length) {
            var empty = document.createElement('div');
            empty.style.marginTop = '30px';
            empty.appendChild(Rows.emptyState(
                'Nothing up next',
                'Add tracks from Search or a playlist with the ⋯ menu.',
                Rows.ICON.queue
            ));
            container.appendChild(empty);
            return;
        }

        // The queue comes first because it plays first. It is only shown when it has
        // something in it — an empty section every time would suggest the playlist below
        // is somehow in it, which is exactly the confusion the split is here to end.
        if (queue.length) {
            // Named for how it got there rather than "Queue", which is also the title of
            // this whole page — the distinction the player needs is between what they
            // put there and what the playlist put there.
            container.appendChild(section('Next in queue', reorderHint));
            container.appendChild(buildList('queue', queue, state.canControl));
        }

        if (upNext.length) {
            var head = np.contextName
                ? 'Next up from ' + np.contextName
                : 'Next up';

            var spacer = document.createElement('div');
            spacer.style.height = queue.length ? '26px' : '0';
            container.appendChild(spacer);

            container.appendChild(section(head, reorderHint));
            container.appendChild(buildList('upNext', upNext, state.canControl));
        }
    }

    return { render: render };

})();
