/*
 * engine.js — the YouTube IFrame player
 *
 * This is the only thing that actually makes noise. Lua decides *what* plays and *how
 * loud*; this file just carries it out.
 *
 * The iframe is cross-origin, so setVolume() is the entire control surface — there is
 * no way to route this audio into Web Audio for filtering or panning. Distance is sold
 * purely by the volume curve Lua computes in client/audio.lua.
 *
 * Two things the API forces on us:
 *   - It loads asynchronously and calls a global when ready, so commands that arrive
 *     first have to be buffered.
 *   - Volume is 0-100 integers. Fades therefore step, and stepping too finely is wasted
 *     work; FADE_STEP_MS is tuned so a 250 ms crossfade is inaudibly smooth.
 */
'use strict';

var Engine = (function () {

    var player = null;
    var ready = false;
    var pending = null;      // command to run as soon as the API is ready

    var currentVideoId = null;
    var targetVolume = 0;    // 0.0 - 1.0, what Lua last asked for
    var fadeTimer = null;
    var fadeFrom = 0;
    var fadeStart = 0;
    var fadeDuration = 0;

    var FADE_STEP_MS = 25;

    // Set while we are deliberately loading a new video, so the ENDED state that the
    // previous video fires on teardown is not reported as a finished track.
    var switching = false;

    /* ── API bootstrap ────────────────────────────────────────────────── */

    function loadApi() {
        var tag = document.createElement('script');
        tag.src = 'https://www.youtube.com/iframe_api';
        tag.onerror = function () {
            console.error('[lwk_music] could not reach the YouTube IFrame API');
            Toast.show('Could not reach YouTube', 'error');
        };
        document.head.appendChild(tag);
    }

    // The API calls this global by name; it cannot be scoped.
    window.onYouTubeIframeAPIReady = function () {
        player = new YT.Player('yt-player', {
            width: '1',
            height: '1',
            playerVars: {
                autoplay: 0,
                controls: 0,
                disablekb: 1,
                modestbranding: 1,
                playsinline: 1,
                // Without an origin the API refuses to talk to a cfx-nui page.
                origin: window.location.origin,
                rel: 0
            },
            events: {
                onReady: onPlayerReady,
                onStateChange: onStateChange,
                onError: onError
            }
        });
    };

    function onPlayerReady() {
        ready = true;
        player.setVolume(0);

        if (pending) {
            var command = pending;
            pending = null;
            command();
        }
    }

    function onStateChange(event) {
        if (event.data !== YT.PlayerState.ENDED) return;
        if (switching) return;

        Bridge.post('trackEnded', { videoId: currentVideoId });
    }

    function onError(event) {
        // 101/150 are "the uploader disabled embedding", by far the most common failure
        // and the only one worth explaining to the player. 2/5/100 are bad id, HTML5
        // failure and removed video.
        var message = (event.data === 101 || event.data === 150)
            ? 'That video cannot be embedded'
            : 'That video could not be played';

        Toast.show(message, 'error');

        // Report it as ended so the driver's queue advances instead of stalling on a
        // track that will never play.
        Bridge.post('trackEnded', { videoId: currentVideoId });
    }

    /* ── Volume ───────────────────────────────────────────────────────── */

    function applyVolume(v) {
        if (!ready || !player) return;
        try {
            player.setVolume(Math.round(Math.max(0, Math.min(1, v)) * 100));
        } catch (err) { /* player torn down mid-fade */ }
    }

    function stopFade() {
        if (fadeTimer === null) return;
        clearInterval(fadeTimer);
        fadeTimer = null;
    }

    function fadeTo(v, durationMs, onDone) {
        stopFade();

        if (!durationMs || durationMs <= 0) {
            targetVolume = v;
            applyVolume(v);
            if (onDone) onDone();
            return;
        }

        fadeFrom = targetVolume;
        targetVolume = v;
        fadeStart = Date.now();
        fadeDuration = durationMs;

        fadeTimer = setInterval(function () {
            var t = Math.min(1, (Date.now() - fadeStart) / fadeDuration);
            applyVolume(fadeFrom + (targetVolume - fadeFrom) * t);

            if (t >= 1) {
                stopFade();
                if (onDone) onDone();
            }
        }, FADE_STEP_MS);
    }

    /* ── Commands ─────────────────────────────────────────────────────── */

    /* Buffers the command if the API has not finished loading. Only the most recent one
     * is kept — an older play request is always superseded by a newer one. */
    function whenReady(fn) {
        if (ready && player) { fn(); return; }
        pending = fn;
    }

    function play(opts) {
        whenReady(function () {
            var sameTrack = (opts.videoId === currentVideoId);

            if (sameTrack) {
                // Already on this video: just correct the position and volume rather
                // than reloading, which would restart the buffer for no reason.
                if (Math.abs(player.getCurrentTime() - opts.position) > 1.0) {
                    player.seekTo(opts.position, true);
                }
                if (player.getPlayerState() !== YT.PlayerState.PLAYING) player.playVideo();
                fadeTo(opts.volume, opts.fadeMs);
                return;
            }

            switching = true;
            currentVideoId = opts.videoId;

            // Start silent and fade in, so switching between two nearby stereos
            // crossfades instead of cutting.
            applyVolume(0);
            targetVolume = 0;

            player.loadVideoById({
                videoId: opts.videoId,
                startSeconds: Math.max(0, opts.position || 0)
            });
            player.playVideo();

            // loadVideoById fires ENDED for the outgoing video asynchronously; the flag
            // has to outlive this call stack to suppress it.
            setTimeout(function () { switching = false; }, 400);

            fadeTo(opts.volume, opts.fadeMs);
            NowPlaying.onEngineTrack(opts);
        });
    }

    function stop(fadeMs) {
        if (!ready || !player) { pending = null; return; }

        fadeTo(0, fadeMs, function () {
            try { player.pauseVideo(); } catch (err) { /* already gone */ }
            currentVideoId = null;
        });
    }

    function setVolume(v) {
        // A live fade owns the volume until it finishes; overwriting it mid-flight is
        // what produces the zipper noise this is all trying to avoid.
        if (fadeTimer !== null) { targetVolume = v; return; }
        targetVolume = v;
        applyVolume(v);
    }

    function seek(position) {
        whenReady(function () {
            player.seekTo(Math.max(0, position), true);
        });
    }

    /* Where the video actually is. The seek bar reads this every frame, and Lua polls it
     * to detect drift. */
    function getPosition() {
        if (!ready || !player || !currentVideoId) return 0;
        try { return player.getCurrentTime() || 0; } catch (err) { return 0; }
    }

    function getDuration() {
        if (!ready || !player || !currentVideoId) return 0;
        try { return player.getDuration() || 0; } catch (err) { return 0; }
    }

    function getVideoId() {
        return currentVideoId;
    }

    loadApi();

    return {
        play: play,
        stop: stop,
        setVolume: setVolume,
        seek: seek,
        getPosition: getPosition,
        getDuration: getDuration,
        getVideoId: getVideoId
    };

})();

/* ── Lua -> engine ─────────────────────────────────────────────────────── */

Bridge.on('play', function (msg) {
    Engine.play({
        videoId: msg.videoId,
        title: msg.title,
        author: msg.author,
        art: msg.art,
        duration: msg.duration,
        position: msg.position || 0,
        volume: typeof msg.volume === 'number' ? msg.volume : 1,
        fadeMs: msg.fadeMs || 0
    });
});

Bridge.on('stop', function (msg) {
    Engine.stop(msg.fadeMs || 0);
});

Bridge.on('volume', function (msg) {
    Engine.setVolume(msg.value);
});

Bridge.on('seek', function (msg) {
    Engine.seek(msg.position);
});

Bridge.on('queryPosition', function () {
    Bridge.post('reportPosition', {
        videoId: Engine.getVideoId(),
        position: Engine.getPosition()
    });
});
