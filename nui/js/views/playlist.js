/*
 * playlist.js — a single playlist, or the Liked Songs collection
 *
 * Both use the same header and list; Liked Songs is a synthetic playlist with the id
 * 'liked' rather than a special view, so everything below the header is shared.
 */
'use strict';

var PlaylistView = (function () {

    /* Returns a uniform shape for either kind of collection, or null if the id is stale
     * (a playlist deleted from another view while this one was open). */
    function resolve(id) {
        var state = Store.get();

        if (id === 'liked') {
            return {
                id: 'liked',
                kind: 'Playlist',
                name: 'Liked Songs',
                tracks: state.library.liked || [],
                editable: false,
                isLiked: true
            };
        }

        var playlist = Store.findPlaylist(id);
        if (!playlist) return null;

        return {
            id: playlist.id,
            kind: 'Playlist',
            name: playlist.name,
            tracks: playlist.tracks || [],
            editable: true,
            isLiked: false
        };
    }

    function totalDuration(tracks) {
        var total = 0;
        for (var i = 0; i < tracks.length; i++) total += tracks[i].duration || 0;
        return total;
    }

    function durationLabel(seconds) {
        if (seconds <= 0) return '';
        var minutes = Math.round(seconds / 60);
        if (minutes < 60) return 'about ' + minutes + ' min';

        var hours = Math.floor(minutes / 60);
        return 'about ' + hours + ' hr ' + (minutes % 60) + ' min';
    }

    function header(collection) {
        var head = document.createElement('div');
        head.className = 'collection-head';

        var art = document.createElement('div');
        art.className = 'collection-art';

        if (collection.isLiked) {
            art.classList.add('is-liked');
            art.appendChild(Rows.svg(Rows.ICON.heart));
        } else if (collection.tracks.length && collection.tracks[0].art) {
            var img = document.createElement('img');
            img.src = collection.tracks[0].art;
            img.alt = '';
            art.appendChild(img);
        } else {
            art.appendChild(Rows.svg(Rows.ICON.note));
        }
        head.appendChild(art);

        var meta = document.createElement('div');

        var kind = document.createElement('div');
        kind.className = 'collection-kind';
        kind.textContent = collection.kind;
        meta.appendChild(kind);

        var name = document.createElement('h1');
        name.className = 'collection-name';
        // Long names get a smaller size rather than wrapping into the track list.
        if (collection.name.length > 22) name.classList.add('is-long');
        name.textContent = collection.name;

        if (collection.editable) {
            name.style.cursor = 'pointer';
            name.title = 'Rename';
            name.addEventListener('click', function () {
                Modal.prompt({
                    title: 'Rename playlist',
                    value: collection.name,
                    onConfirm: function (value) {
                        Bridge.post('renamePlaylist', { id: collection.id, name: value })
                            .then(function (res) {
                                if (!res || !res.ok) return;
                                Store.patch({ library: res.library });
                            });
                    }
                });
            });
        }
        meta.appendChild(name);

        var sub = document.createElement('div');
        sub.className = 'collection-sub';

        var count = document.createElement('b');
        count.textContent = collection.tracks.length
            + (collection.tracks.length === 1 ? ' song' : ' songs');
        sub.appendChild(count);

        var length = durationLabel(totalDuration(collection.tracks));
        if (length) sub.appendChild(document.createTextNode(', ' + length));

        meta.appendChild(sub);
        head.appendChild(meta);

        return head;
    }

    function actions(collection) {
        var bar = document.createElement('div');
        bar.className = 'collection-actions';

        var play = document.createElement('button');
        play.className = 'play-fab';
        play.title = 'Play';
        play.disabled = !collection.tracks.length || !Store.get().canControl;
        play.appendChild(Rows.svg(Rows.ICON.play));
        play.addEventListener('click', function () {
            Rows.playTrack(collection.tracks[0], {
                upNext: collection.tracks.slice(1),
                contextName: collection.name
            });
        });
        bar.appendChild(play);

        // Shown for Liked Songs too, which is not editable but is still shareable — it
        // is the one collection every player has, so it is the one most worth passing on.
        bar.appendChild(Rows.iconButton(Rows.ICON.more, 'More', function (event) {
            var items = [
                {
                    label: 'Share with a code',
                    onClick: function () {
                        Rows.shareCollection(collection.id, collection.name);
                    }
                }
            ];

            if (collection.editable) {
                items.push({ separator: true });
                items.push(
                    {
                        label: 'Rename',
                        onClick: function () {
                            Modal.prompt({
                                title: 'Rename playlist',
                                value: collection.name,
                                onConfirm: function (value) {
                                    Bridge.post('renamePlaylist', { id: collection.id, name: value })
                                        .then(function (res) {
                                            if (!res || !res.ok) return;
                                            Store.patch({ library: res.library });
                                        });
                                }
                            });
                        }
                    },
                    {
                        label: 'Delete playlist',
                        danger: true,
                        onClick: function () {
                            Bridge.post('deletePlaylist', { id: collection.id })
                                .then(function (res) {
                                    if (!res || !res.ok) return;
                                    // Leave first, then store the library it is missing
                                    // from: the other order redraws this view against a
                                    // playlist that no longer exists, so the deletion
                                    // flashes "That playlist is gone" on the way out.
                                    Store.navigate('home');
                                    Store.patch({ library: res.library });
                                    Toast.show('Playlist deleted');
                                });
                        }
                    }
                );
            }

            Menu.open(event.clientX, event.clientY, items);
        }));

        return bar;
    }

    function render(container) {
        var collection = resolve(Store.get().viewParam);

        if (!collection) {
            container.appendChild(Rows.emptyState(
                'That playlist is gone',
                'It was deleted, or the saved library was reset.'
            ));
            return;
        }

        // Tint the whole panel with this collection's cover while it is open.
        if (collection.tracks.length && collection.tracks[0].art) {
            ColorExtract.fromArt(collection.tracks[0].art, collection.tracks[0].videoId);
        }

        container.appendChild(header(collection));
        container.appendChild(actions(collection));

        if (!collection.tracks.length) {
            container.appendChild(Rows.emptyState(
                collection.isLiked ? 'Songs you like will appear here' : 'This playlist is empty',
                collection.isLiked
                    ? 'Press the heart on anything you are playing to save it.'
                    : 'Find something in Search and add it from the ⋯ menu.'
            ));
            return;
        }

        container.appendChild(Rows.trackHead('Artist'));

        var list = document.createElement('div');
        list.className = 'track-list stagger';

        collection.tracks.forEach(function (track, i) {
            var extra = [];

            if (collection.editable) {
                extra.push({
                    label: 'Remove from this playlist',
                    danger: true,
                    onClick: function () {
                        Bridge.post('removeFromPlaylist', { id: collection.id, index: i + 1 })
                            .then(function (res) {
                                if (!res || !res.ok) return;
                                Store.patch({ library: res.library });
                                Toast.show('Removed from ' + collection.name);
                            });
                    }
                });
            }

            list.appendChild(Rows.trackRow({
                index: i + 1,
                track: track,
                meta: track.author,
                extraMenu: extra,
                onPlay: function () {
                    Rows.playTrack(track, {
                        upNext: collection.tracks.slice(i + 1),
                        contextName: collection.name
                    });
                }
            }));
        });

        container.appendChild(list);
    }

    return { render: render };

})();
