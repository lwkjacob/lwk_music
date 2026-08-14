/*
 * color.js — pulls an accent colour out of the album art
 *
 * Spotify tints its playlist headers with a colour taken from the artwork. This does
 * the same: draw the thumbnail into a tiny offscreen canvas, average the pixels that
 * actually carry colour, and write the result to --accent.
 *
 * Averaging *saturated* pixels rather than all of them is the whole trick. YouTube
 * thumbnails are mostly letterboxing, skin tones and grey backgrounds; a flat average
 * of those is always the same muddy brown. Weighting by saturation finds the colour a
 * person would have picked.
 */
'use strict';

var ColorExtract = (function () {

    var SIZE = 16;                 // enough to average; a full-size read is wasted work
    var cache = {};                // videoId -> 'r, g, b'
    var canvas = null;
    var ctx = null;

    var DEFAULT = '29, 185, 84';   // Spotify green, used on failure and at cold start

    function getContext() {
        if (!ctx) {
            canvas = document.createElement('canvas');
            canvas.width = SIZE;
            canvas.height = SIZE;
            // Reading pixels back repeatedly is faster without GPU readback overhead.
            ctx = canvas.getContext('2d', { willReadFrequently: true });
        }
        return ctx;
    }

    function analyse(img) {
        var context = getContext();
        context.clearRect(0, 0, SIZE, SIZE);
        context.drawImage(img, 0, 0, SIZE, SIZE);

        var data;
        try {
            data = context.getImageData(0, 0, SIZE, SIZE).data;
        } catch (err) {
            // Tainted canvas — i.ytimg.com serves permissive CORS headers so this should
            // not happen, but a proxy or a cached opaque response can still trip it.
            return null;
        }

        var rTotal = 0, gTotal = 0, bTotal = 0, weightTotal = 0;

        for (var i = 0; i < data.length; i += 4) {
            var r = data[i], g = data[i + 1], b = data[i + 2], a = data[i + 3];
            if (a < 128) continue;

            var max = Math.max(r, g, b);
            var min = Math.min(r, g, b);

            // Near-black and near-white pixels carry no usable hue, and letterbox bars
            // are a large fraction of a 16:9 thumbnail.
            if (max < 32 || min > 232) continue;

            var saturation = max === 0 ? 0 : (max - min) / max;

            // Squared so a genuinely colourful pixel outweighs a slightly tinted grey by
            // a lot rather than a little.
            var weight = saturation * saturation;
            if (weight < 0.02) continue;

            rTotal += r * weight;
            gTotal += g * weight;
            bTotal += b * weight;
            weightTotal += weight;
        }

        // An image with nothing saturated in it (a black-and-white cover) has no accent
        // worth using; the caller falls back.
        if (weightTotal < 1) return null;

        var out = [
            Math.round(rTotal / weightTotal),
            Math.round(gTotal / weightTotal),
            Math.round(bTotal / weightTotal)
        ];

        return boost(out);
    }

    /* Averaging always pulls toward grey, and the result sits behind white text, so the
     * colour is re-saturated and clamped into a usable lightness band. */
    function boost(rgb) {
        var r = rgb[0] / 255, g = rgb[1] / 255, b = rgb[2] / 255;
        var max = Math.max(r, g, b), min = Math.min(r, g, b);
        var l = (max + min) / 2;
        var d = max - min;

        var h = 0;
        var s = 0;

        if (d !== 0) {
            s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
            if (max === r)      h = ((g - b) / d + (g < b ? 6 : 0)) / 6;
            else if (max === g) h = ((b - r) / d + 2) / 6;
            else                h = ((r - g) / d + 4) / 6;
        }

        s = Math.min(1, s * 1.5);
        // Too dark and the gradient is invisible; too light and white text on it fails.
        l = Math.min(0.62, Math.max(0.34, l));

        return hslToRgb(h, s, l);
    }

    function hslToRgb(h, s, l) {
        if (s === 0) {
            var v = Math.round(l * 255);
            return [v, v, v];
        }

        var q = l < 0.5 ? l * (1 + s) : l + s - l * s;
        var p = 2 * l - q;

        function hue(t) {
            if (t < 0) t += 1;
            if (t > 1) t -= 1;
            if (t < 1 / 6) return p + (q - p) * 6 * t;
            if (t < 1 / 2) return q;
            if (t < 2 / 3) return p + (q - p) * (2 / 3 - t) * 6;
            return p;
        }

        return [
            Math.round(hue(h + 1 / 3) * 255),
            Math.round(hue(h) * 255),
            Math.round(hue(h - 1 / 3) * 255)
        ];
    }

    function apply(rgbString) {
        var root = document.documentElement;
        root.style.setProperty('--accent', 'rgb(' + rgbString + ')');
        root.style.setProperty('--accent-soft', 'rgba(' + rgbString + ', 0.25)');
    }

    /* Public entry point. Safe to call on every track change — repeat tracks come
     * straight from the cache with no canvas work at all. */
    function fromArt(url, videoId) {
        if (!url) { apply(DEFAULT); return; }

        if (videoId && cache[videoId]) {
            apply(cache[videoId]);
            return;
        }

        var img = new Image();
        img.crossOrigin = 'anonymous';

        img.onload = function () {
            var rgb = analyse(img);
            var value = rgb ? rgb.join(', ') : DEFAULT;
            if (videoId) cache[videoId] = value;
            apply(value);
        };

        img.onerror = function () {
            apply(DEFAULT);
        };

        img.src = url;
    }

    function reset() {
        apply(DEFAULT);
    }

    return { fromArt: fromArt, reset: reset };

})();
