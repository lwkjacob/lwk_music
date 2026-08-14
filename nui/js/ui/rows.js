/*
 * rows.js — shared builders for track rows, cards and empty states
 *
 * Every view renders the same three things, so they are built here once. Rows are
 * created with DOM calls rather than innerHTML: titles and channel names are
 * attacker-controlled strings from YouTube, and textContent is the only assignment that
 * cannot become markup.
 */
'use strict';

var Rows = (function () {

    var ICON = {
        play:  'M8 5v14l11-7z',
        heart: 'M12 20s-7-4.5-7-9.2A4 4 0 0 1 12 8a4 4 0 0 1 7 2.8C19 15.5 12 20 12 20z',
        more:  'M12 6h.01M12 12h.01M12 18h.01',
        note:  'M9 18V6l10-2v12M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0zm10-2a3 3 0 1 1-6 0 3 3 0 0 1 6 0z',
        queue: 'M4 6h11M4 12h11M4 18h7M17 13v6M17 13l4-1v6',
        share: 'M18 8a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5zM6 15a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5z'
             + 'M18 21.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5zM8.2 11.3l7.6-3.9M8.2 13.7l7.6 3.9'
    };

    function svg(path, className) {
        var node = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
        node.setAttribute('viewBox', '0 0 24 24');
        node.setAttribute('aria-hidden', 'true');
        if (className) node.setAttribute('class', className);

        var p = document.createElementNS('http://www.w3.org/2000/svg', 'path');
        p.setAttribute('d', path);
        node.appendChild(p);
        return node;
    }

    function iconButton(path, title, onClick, className) {
        var button = document.createElement('button');
        button.className = 'icon-btn' + (className ? ' ' + className : '');
        button.title = title;
        button.appendChild(svg(path));
        button.addEventListener('click', function (event) {
            event.stopPropagation();
            onClick(event);
        });
        return button;
    }

    /* Menu offered on the ⋯ button and on right-click. Shared so both give the same
     * options, which is what people expect once they have found one of them. */
    function trackMenuItems(track, extra) {
        var state = Store.get();
        var items = [];

        if (state.canControl) {
            items.push({
                label: 'Add to queue',
                onClick: function () {
                    var np = state.nowPlaying;
                    // Nothing playing yet, so there is no queue to go on the end of.
                    // "Add to queue" on a silent stereo means play it.
                    if (!np) { playTrack(track); return; }

                    if ((np.queue || []).length >= 100) {
                        Toast.show('The queue is full', 'error');
                        return;
                    }

                    // The server appends. Sending back a copy of the queue with one more
                    // track on it loses whatever it advanced past in the meantime.
                    Bridge.post('addToQueue', { track: track });
                    Toast.show('Added to queue');
                }
            });
        }

        items.push({
            label: Store.isLiked(track.videoId) ? 'Remove from Liked Songs' : 'Save to Liked Songs',
            onClick: function () {
                Bridge.post('toggleLike', { track: track }).then(function (res) {
                    if (!res || !res.ok) return;
                    // patch() notifies on its own — the library that comes back is always
                    // a fresh object, so it never compares equal and never silently skips.
                    // Notifying again on top of it rendered every one of these twice.
                    Store.patch({ library: res.library });
                    Toast.show(res.liked ? 'Added to Liked Songs' : 'Removed from Liked Songs');
                });
            }
        });

        var playlists = state.library.playlists || [];
        if (playlists.length) {
            items.push({ separator: true });
            items.push({ label: 'Add to playlist', header: true });

            playlists.forEach(function (playlist) {
                items.push({
                    label: playlist.name,
                    onClick: function () {
                        Bridge.post('addToPlaylist', { id: playlist.id, track: track })
                            .then(function (res) {
                                if (!res || !res.ok) return;
                                Store.patch({ library: res.library });
                                Toast.show('Added to ' + playlist.name);
                            });
                    }
                });
            });
        }

        if (extra && extra.length) {
            items.push({ separator: true });
            extra.forEach(function (item) { items.push(item); });
        }

        return items;
    }

    /*
     * Starts a track on the vehicle stereo. Everything that plays something goes through
     * here so the permission check lives in one place.
     *
     * opts:
     *   upNext       the rest of the collection this came from. It becomes Next up,
     *                replacing whatever was there — playing something new replaces what
     *                it is playing through. The player's own queue is never touched.
     *   contextName  what to call that collection in the queue view.
     *   queue        replacement for the player's queue. Only the queue view sends it,
     *                to drop the tracks it just jumped over.
     *
     * An array in place of opts is read as upNext, which is how most callers use it.
     */
    function playTrack(track, opts) {
        if (!Store.get().canControl) {
            Toast.show(Store.get().inVehicle
                ? 'Only the driver can change the music'
                : 'Get in a vehicle to play music', 'error');
            return;
        }

        if (Array.isArray(opts)) opts = { upNext: opts };
        opts = opts || {};

        var payload = {
            track: track,
            upNext: opts.upNext || [],
            contextName: opts.contextName || ''
        };
        if (opts.queue) payload.queue = opts.queue;

        Bridge.post('play', payload);
    }

    /*
     * opts:
     *   index      1-based number shown in the left column
     *   track
     *   meta       middle column text (channel, date added, ...)
     *   onPlay     defaults to playing on the vehicle stereo
     *   extraMenu  additional context-menu items
     *   draggable  enables the drag handle used by the queue view
     */
    function trackRow(opts) {
        var track = opts.track;
        var row = document.createElement('div');
        row.className = 'track-row';
        row.dataset.videoId = track.videoId;

        var np = Store.get().nowPlaying;
        if (np && np.videoId === track.videoId) row.classList.add('is-playing');

        // Index column, swapped for a play glyph on hover by main.css.
        var indexCell = document.createElement('div');
        indexCell.className = 'track-index';

        var number = document.createElement('span');
        number.className = 'idx-num';
        number.textContent = opts.index;
        indexCell.appendChild(number);
        indexCell.appendChild(svg(ICON.play, 'idx-play'));
        row.appendChild(indexCell);

        // Artwork and text.
        var main = document.createElement('div');
        main.className = 'track-main';

        var art = document.createElement('div');
        art.className = 'track-art';
        if (track.art) {
            var img = document.createElement('img');
            img.src = track.art;
            img.alt = '';
            img.loading = 'lazy';
            // Otherwise a press on the artwork starts Chromium's own image drag, which
            // cancels the pointer stream the queue's reorder is riding on.
            img.draggable = false;
            art.appendChild(img);
        }
        main.appendChild(art);

        var text = document.createElement('div');
        text.className = 'track-text';

        var title = document.createElement('div');
        title.className = 'track-title';
        title.textContent = track.title || 'Unknown title';
        title.title = track.title || '';

        var author = document.createElement('div');
        author.className = 'track-author';
        author.textContent = track.author || '';

        text.appendChild(title);
        text.appendChild(author);
        main.appendChild(text);
        row.appendChild(main);

        var meta = document.createElement('div');
        meta.className = 'track-meta';
        meta.textContent = opts.meta || '';
        row.appendChild(meta);

        // Like, duration, overflow menu.
        var actions = document.createElement('div');
        actions.className = 'track-actions';

        var like = iconButton(ICON.heart, 'Save to Liked Songs', function () {
            Bridge.post('toggleLike', { track: track }).then(function (res) {
                if (!res || !res.ok) return;
                like.classList.toggle('is-liked', res.liked);
                Store.patch({ library: res.library });
            });
        });
        like.classList.toggle('is-liked', Store.isLiked(track.videoId));
        actions.appendChild(like);

        var time = document.createElement('span');
        time.className = 'track-time';
        // Search results from the Data API path have no duration; a dash is honest,
        // 0:00 would look like a broken track.
        time.textContent = track.duration > 0 ? formatTime(track.duration) : '–:––';
        actions.appendChild(time);

        actions.appendChild(iconButton(ICON.more, 'More', function (event) {
            Menu.open(event.clientX, event.clientY, trackMenuItems(track, opts.extraMenu));
        }));

        row.appendChild(actions);

        row.addEventListener('click', function () {
            if (opts.onPlay) opts.onPlay();
            else playTrack(track);
        });

        row.addEventListener('contextmenu', function (event) {
            event.preventDefault();
            Menu.open(event.clientX, event.clientY, trackMenuItems(track, opts.extraMenu));
        });

        return row;
    }

    /* Grid card used for playlists, stations and the Liked Songs tile. */
    function card(opts) {
        var el = document.createElement('button');
        el.className = 'card';

        var art = document.createElement('div');
        art.className = 'card-art';

        if (opts.art) {
            var img = document.createElement('img');
            img.src = opts.art;
            img.alt = '';
            img.loading = 'lazy';
            art.appendChild(img);
        } else if (opts.tint) {
            // Stations have no cover to show — their songs aren't looked up until one is
            // played. A flat colour tile reads as a deliberate genre card; a grid of
            // identical grey placeholders reads as broken artwork.
            art.classList.add('is-tinted');
            art.style.background = 'linear-gradient(145deg, ' + opts.tint + ', #101010)';
            art.appendChild(svg(ICON.note));
        } else {
            art.classList.add('is-empty');
            art.appendChild(svg(ICON.note));
        }
        el.appendChild(art);

        var name = document.createElement('div');
        name.className = 'card-name';
        name.textContent = opts.name || '';
        name.title = opts.name || '';
        el.appendChild(name);

        var sub = document.createElement('div');
        sub.className = 'card-sub';
        sub.textContent = opts.sub || '';
        el.appendChild(sub);

        if (opts.onPlay) {
            var play = document.createElement('button');
            play.className = 'card-play';
            play.title = 'Play';
            play.appendChild(svg(ICON.play));
            play.addEventListener('click', function (event) {
                event.stopPropagation();
                opts.onPlay();
            });
            el.appendChild(play);
        }

        if (opts.onOpen) el.addEventListener('click', opts.onOpen);

        if (opts.menuItems) {
            el.addEventListener('contextmenu', function (event) {
                event.preventDefault();
                Menu.open(event.clientX, event.clientY, opts.menuItems());
            });
        }

        return el;
    }

    function emptyState(title, subtitle, iconPath) {
        var el = document.createElement('div');
        el.className = 'empty-state';
        el.appendChild(svg(iconPath || ICON.note));

        var heading = document.createElement('div');
        heading.className = 'empty-title';
        heading.textContent = title;
        el.appendChild(heading);

        var sub = document.createElement('div');
        sub.className = 'empty-sub';
        sub.textContent = subtitle;
        el.appendChild(sub);

        return el;
    }

    function skeletonRows(count) {
        var wrap = document.createElement('div');
        for (var i = 0; i < count; i++) {
            var row = document.createElement('div');
            row.className = 'skeleton-row';

            var art = document.createElement('div');
            art.className = 'skeleton sk-art';
            row.appendChild(art);

            var lines = document.createElement('div');
            lines.className = 'sk-lines';

            var a = document.createElement('div');
            a.className = 'skeleton sk-line';
            var b = document.createElement('div');
            b.className = 'skeleton sk-line short';

            lines.appendChild(a);
            lines.appendChild(b);
            row.appendChild(lines);
            wrap.appendChild(row);
        }
        return wrap;
    }

    /* Column headings above a track list. */
    function trackHead(metaLabel) {
        var head = document.createElement('div');
        head.className = 'track-head';

        ['#', 'Title', metaLabel || '', ''].forEach(function (label, i) {
            var cell = document.createElement('div');
            cell.textContent = label;
            if (i === 3) cell.appendChild(svg(ICON.queue));
            head.appendChild(cell);
        });

        return head;
    }

    /* Shares a collection and shows the code. Lives here rather than in a view because
     * both the home cards and the playlist header offer it, and the two must not drift
     * into telling the player different things about what sharing does. */
    function shareCollection(id, name) {
        Bridge.post('sharePlaylist', { id: id }).then(function (res) {
            if (!res || !res.ok) {
                Toast.show((res && res.error) || 'Could not share that playlist', 'error');
                return;
            }

            Modal.code({
                title: 'Share "' + (res.name || name) + '"',
                code: res.code,
                hint: res.count + (res.count === 1 ? ' track' : ' tracks')
                    + '. Anyone on this server can add a copy with this code — '
                    + 'in the panel, or with /radiocode ' + res.code + '.',
                // Sharing again refreshes the same code rather than issuing a new one, so
                // this is the only way to take one back.
                onRevoke: function () {
                    Bridge.post('revokeCode', { code: res.code }).then(function (done) {
                        if (done && done.ok) Toast.show('Code retired');
                        else Toast.show('Could not retire that code', 'error');
                    });
                }
            });
        });
    }

    return {
        ICON: ICON,
        shareCollection: shareCollection,
        svg: svg,
        iconButton: iconButton,
        trackRow: trackRow,
        trackHead: trackHead,
        card: card,
        emptyState: emptyState,
        skeletonRows: skeletonRows,
        playTrack: playTrack,
        trackMenuItems: trackMenuItems
    };

})();
