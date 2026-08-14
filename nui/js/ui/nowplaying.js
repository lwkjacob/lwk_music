/*
 * nowplaying.js — the bottom transport bar
 *
 * Two update paths, deliberately separate:
 *   - render() runs when the *track* changes. It touches the DOM, re-runs the marquee
 *     and re-extracts the accent colour, and is expensive.
 *   - tick() runs every animation frame to move the seek bar. It writes one transform
 *     and two text nodes and nothing else.
 *
 * Mixing them is how a UI like this ends up re-rendering sixty times a second.
 */
'use strict';

/* Shared by the views loaded after this file. */
function formatTime(seconds) {
    seconds = Math.max(0, Math.floor(seconds || 0));
    var h = Math.floor(seconds / 3600);
    var m = Math.floor((seconds % 3600) / 60);
    var s = seconds % 60;

    if (h > 0) return h + ':' + String(m).padStart(2, '0') + ':' + String(s).padStart(2, '0');
    return m + ':' + String(s).padStart(2, '0');
}

var NowPlaying = (function () {

    var el = {};
    var seekSlider = null;
    var volSlider = null;

    var currentVideoId = null;
    var engineDuration = 0;   // reported by the iframe; search results may not have one
    var muted = false;
    var volumeBeforeMute = 0.6;

    function cache() {
        el.bar       = document.getElementById('nowplaying');
        el.art       = document.getElementById('np-art');
        el.title     = document.getElementById('np-title');
        el.author    = document.getElementById('np-author');
        el.elapsed   = document.getElementById('np-elapsed');
        el.duration  = document.getElementById('np-duration');
        el.seekbar   = document.getElementById('seekbar');
        el.seekFill  = document.getElementById('seek-fill');
        el.seekKnob  = document.getElementById('seek-knob');
        el.seekTip   = document.getElementById('seek-tip');
        el.volbar    = document.getElementById('volbar');
        el.volFill   = document.getElementById('vol-fill');
        el.volKnob   = document.getElementById('vol-knob');
        el.btnPlay   = document.getElementById('btn-play');
        el.btnPrev   = document.getElementById('btn-prev');
        el.btnNext   = document.getElementById('btn-next');
        el.btnLike   = document.getElementById('btn-like');
        el.btnShuffle= document.getElementById('btn-shuffle');
        el.btnRepeat = document.getElementById('btn-repeat');
        el.btnQueue  = document.getElementById('btn-queue');
        el.btnMute   = document.getElementById('btn-mute');
        el.iconPlay  = document.getElementById('icon-play');
        el.iconPause = document.getElementById('icon-pause');
        el.iconVol   = document.getElementById('icon-vol');
        el.iconMuted = document.getElementById('icon-muted');
        el.repeatOne = document.getElementById('repeat-one');
    }

    /* Duration the seek bar should scale against. The iframe is authoritative once it
     * has loaded the video; before that, whatever search gave us. */
    function effectiveDuration() {
        var np = Store.get().nowPlaying;
        if (engineDuration > 0 && Engine.getVideoId() === (np && np.videoId)) {
            return engineDuration;
        }
        return (np && np.duration) || 0;
    }

    /* Where playback actually is. Preferring the iframe over the derived position keeps
     * the bar smooth between the 1 Hz statebag updates. */
    function currentPosition() {
        var np = Store.get().nowPlaying;
        if (!np) return 0;

        if (Engine.getVideoId() === np.videoId) {
            var enginePos = Engine.getPosition();
            if (enginePos > 0) return enginePos;
        }
        return np.position || 0;
    }

    /* ── Render ───────────────────────────────────────────────────────── */

    function render() {
        var state = Store.get();
        var np = state.nowPlaying;

        el.bar.classList.toggle('is-idle', !np);

        // Transport is disabled for passengers and for anyone not in a car. The server
        // rejects these anyway; this is so the UI does not lie about what will work.
        var locked = !np || !state.canControl;
        el.btnPlay.disabled = locked;
        el.btnPrev.disabled = locked;
        el.btnNext.disabled = locked;
        el.btnShuffle.disabled = locked;
        el.btnRepeat.disabled = locked;
        el.seekbar.classList.toggle('is-disabled', locked);

        el.btnLike.disabled = !np;

        if (!np) {
            currentVideoId = null;
            engineDuration = 0;
            Marquee.apply(el.title, 'Nothing playing');
            el.author.textContent = state.inVehicle
                ? 'Search for something to play'
                : 'Get in a vehicle to use the stereo';
            el.art.classList.remove('is-loaded');
            el.art.removeAttribute('src');
            el.duration.textContent = '0:00';
            el.elapsed.textContent = '0:00';
            seekSlider.set(0);
            ColorExtract.reset();
            setPlayIcon(false);
            return;
        }

        var trackChanged = np.videoId !== currentVideoId;
        currentVideoId = np.videoId;

        if (trackChanged) {
            engineDuration = 0;
            Marquee.apply(el.title, np.title);
            el.author.textContent = np.author || '';

            // Fade the new artwork in rather than swapping it, so a slow thumbnail does
            // not flash the previous track's cover.
            el.art.classList.remove('is-loaded');
            el.art.onload = function () { el.art.classList.add('is-loaded'); };
            el.art.src = np.art || '';

            ColorExtract.fromArt(np.art, np.videoId);
        }

        el.btnLike.classList.toggle('is-liked', Store.isLiked(np.videoId));
        el.btnShuffle.classList.toggle('is-active', np.shuffle === true);
        el.btnRepeat.classList.toggle('is-active', np.repeatMode && np.repeatMode !== 'off');
        el.repeatOne.classList.toggle('hidden', np.repeatMode !== 'one');

        setPlayIcon(!np.paused);
    }

    function setPlayIcon(playing) {
        el.iconPlay.classList.toggle('hidden', playing);
        el.iconPause.classList.toggle('hidden', !playing);
        el.btnPlay.title = playing ? 'Pause' : 'Play';
    }

    /* ── Frame tick ───────────────────────────────────────────────────── */

    function tick() {
        var np = Store.get().nowPlaying;

        if (np && !Store.get().scrubbing) {
            var duration = effectiveDuration();
            var position = currentPosition();

            // The iframe only knows its duration once metadata arrives, so this is
            // polled rather than pushed.
            if (engineDuration === 0 && Engine.getVideoId() === np.videoId) {
                var d = Engine.getDuration();
                if (d > 0) {
                    engineDuration = d;
                    el.duration.textContent = formatTime(d);
                }
            }

            if (duration > 0) {
                seekSlider.set(position / duration);
                el.elapsed.textContent = formatTime(position);
                if (el.duration.textContent === '0:00') {
                    el.duration.textContent = formatTime(duration);
                }
            }
        }

        requestAnimationFrame(tick);
    }

    /* ── Wiring ───────────────────────────────────────────────────────── */

    function bindTransport() {
        el.btnPlay.addEventListener('click', function () {
            var np = Store.get().nowPlaying;
            if (!np) return;

            // Optimistic: flip the icon now and let the statebag confirm. Waiting for
            // the round trip makes the button feel broken.
            setPlayIcon(np.paused);
            Bridge.post('setPaused', { paused: !np.paused });
        });

        el.btnNext.addEventListener('click', function () { Bridge.post('skip', {}); });
        el.btnPrev.addEventListener('click', function () { Bridge.post('previous', {}); });

        el.btnLike.addEventListener('click', function () {
            var np = Store.get().nowPlaying;
            if (!np) return;

            Bridge.post('toggleLike', { track: np }).then(function (res) {
                if (!res || !res.ok) return;
                Store.patch({ library: res.library });
                el.btnLike.classList.toggle('is-liked', res.liked);
                Toast.show(res.liked ? 'Added to Liked Songs' : 'Removed from Liked Songs');
            });
        });

        el.btnShuffle.addEventListener('click', function () {
            var np = Store.get().nowPlaying;
            if (!np) return;
            Bridge.post('setMode', { shuffle: !np.shuffle });
        });

        el.btnRepeat.addEventListener('click', function () {
            var np = Store.get().nowPlaying;
            if (!np) return;
            var order = ['off', 'all', 'one'];
            var next = order[(order.indexOf(np.repeatMode || 'off') + 1) % 3];
            Bridge.post('setMode', { repeatMode: next });
        });

        el.btnQueue.addEventListener('click', function () {
            Store.navigate('queue');
        });

        el.btnMute.addEventListener('click', function () {
            muted = !muted;
            el.iconVol.classList.toggle('hidden', muted);
            el.iconMuted.classList.toggle('hidden', !muted);

            if (muted) {
                volumeBeforeMute = Store.get().settings.volume;
                setVolume(0, true);
            } else {
                setVolume(volumeBeforeMute || 0.6, true);
            }
        });
    }

    function setVolume(v, updateSlider) {
        Store.get().settings.volume = v;
        if (updateSlider) volSlider.set(v);
        Bridge.post('setVolume', { volume: v });
    }

    function bindSliders() {
        seekSlider = Slider.create({
            el: el.seekbar,
            fill: el.seekFill,
            knob: el.seekKnob,
            enabled: function () {
                var state = Store.get();
                return !!state.nowPlaying && state.canControl && effectiveDuration() > 0;
            },
            onScrub: function (isScrubbing) {
                Store.get().scrubbing = isScrubbing;
                if (!isScrubbing) el.seekTip.classList.add('hidden');
            },
            onPreview: function (value, clientX, hoverOnly) {
                if (value === null) { el.seekTip.classList.add('hidden'); return; }

                var duration = effectiveDuration();
                if (duration <= 0) return;

                el.seekTip.classList.remove('hidden');
                el.seekTip.textContent = formatTime(value * duration);

                var rect = el.seekbar.getBoundingClientRect();
                el.seekTip.style.left = (clientX - rect.left) + 'px';

                // Dragging also moves the elapsed readout so the two agree while
                // scrubbing; hovering must not.
                if (!hoverOnly) el.elapsed.textContent = formatTime(value * duration);
            },
            onCommit: function (value) {
                var duration = effectiveDuration();
                if (duration <= 0) return;

                var position = value * duration;
                var np = Store.get().nowPlaying;

                // Moved locally first. The server's seek is the authoritative one, but it
                // is a round trip and a statebag replication away; until it lands the bar
                // springs back to where the song still is, which reads as the click having
                // missed. Only when the engine is on this track — out of the car it is
                // playing someone else's stereo, which this must not move.
                if (np && Engine.getVideoId() === np.videoId) Engine.seek(position);

                Bridge.post('seek', { position: position });
            }
        });

        volSlider = Slider.create({
            el: el.volbar,
            fill: el.volFill,
            knob: el.volKnob,
            onPreview: function (value, clientX, hoverOnly) {
                // Volume is local and instant — apply while dragging so it can be set by
                // ear rather than by releasing and listening. Only while dragging, though:
                // the slider previews on hover as well, and acting on that set the volume
                // to wherever the pointer happened to cross the bar.
                if (value === null || hoverOnly) return;
                setVolume(value, false);
            },
            onCommit: function (value) {
                if (value > 0 && muted) {
                    muted = false;
                    el.iconVol.classList.remove('hidden');
                    el.iconMuted.classList.add('hidden');
                }
                setVolume(value, false);
            }
        });
    }

    function init() {
        cache();
        bindSliders();
        bindTransport();

        volSlider.set(Store.get().settings.volume);
        Store.subscribe(['nowPlaying', 'canControl', 'inVehicle', 'library'], render);

        render();
        requestAnimationFrame(tick);
    }

    /* Called by engine.js when it starts a new video, so the bar can pick up a duration
     * the search result did not have. */
    function onEngineTrack() {
        engineDuration = 0;
    }

    function setVolumeFromSettings(v) {
        if (volSlider) volSlider.set(v);
    }

    return {
        init: init,
        render: render,
        onEngineTrack: onEngineTrack,
        setVolumeFromSettings: setVolumeFromSettings
    };

})();
