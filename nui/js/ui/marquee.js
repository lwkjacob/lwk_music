/*
 * marquee.js — scrolls a title only when it actually overflows
 *
 * A title that fits should sit still. Anything else is motion for its own sake and gets
 * annoying fast on a display the player is looking at while driving.
 *
 * The scroll distance and duration are derived from the real overflow so a title that
 * is barely too long moves slowly and briefly, rather than every title taking the same
 * time regardless of length.
 */
'use strict';

var Marquee = (function () {

    var PX_PER_SECOND = 34;   // reading pace, not a scroll speed
    var MIN_DURATION = 7;
    var MAX_DURATION = 22;

    /* el is the inline .marquee-inner; its parent is the clipping box. */
    function apply(el, text) {
        if (!el) return;

        el.classList.remove('is-scrolling');
        el.style.removeProperty('--marquee-shift');
        el.style.removeProperty('--marquee-duration');
        el.textContent = text || '';

        if (!text) return;

        // The element has just been written to, so layout has to settle before the
        // measurement means anything. rAF is enough — CEF flushes layout before paint.
        requestAnimationFrame(function () {
            var parent = el.parentElement;
            if (!parent) return;

            var overflow = el.scrollWidth - parent.clientWidth;
            // A couple of pixels is measurement noise, not overflow.
            if (overflow <= 2) return;

            // Shift is a percentage of the element's own width so the keyframes in
            // anim.css stay generic.
            var shiftPercent = (overflow / el.scrollWidth) * 100;

            var duration = overflow / PX_PER_SECOND;
            // The keyframes spend roughly half their time paused at the two ends, so
            // the total has to be about double the travel time.
            duration = Math.min(MAX_DURATION, Math.max(MIN_DURATION, duration * 2.4));

            el.style.setProperty('--marquee-shift', '-' + shiftPercent.toFixed(2) + '%');
            el.style.setProperty('--marquee-duration', duration.toFixed(1) + 's');
            el.classList.add('is-scrolling');
        });
    }

    return { apply: apply };

})();
