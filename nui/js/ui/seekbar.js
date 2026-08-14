/*
 * seekbar.js — draggable slider used by both the seek bar and the volume bar
 *
 * Shared because they behave identically: click to set, drag to scrub, and keep
 * tracking the pointer after it leaves the element (a drag that runs off the end of the
 * bar should pin to 0 or 1, not stop responding).
 *
 * Fills are driven with scaleX rather than width so an update never triggers layout —
 * the seek bar redraws every animation frame while a track plays.
 */
'use strict';

var Slider = (function () {

    /*
     * opts:
     *   el        container element
     *   fill      element scaled to represent the value
     *   knob      element translated to the value position (optional)
     *   onPreview called with (value, clientX) while hovering or dragging (optional)
     *   onCommit  called with (value) when the drag ends or the bar is clicked
     *   onScrub   called with (isScrubbing) at the start and end of a drag (optional)
     *   enabled   function returning whether the slider currently accepts input
     */
    function create(opts) {
        var el = opts.el;
        var dragging = false;
        var value = 0;

        function isEnabled() {
            return !opts.enabled || opts.enabled();
        }

        function valueFromEvent(event) {
            var rect = el.getBoundingClientRect();
            if (rect.width === 0) return 0;
            return Math.max(0, Math.min(1, (event.clientX - rect.left) / rect.width));
        }

        /* Called from rAF while playing, so it must stay allocation-free and must not
         * read layout. */
        function render(v) {
            value = Math.max(0, Math.min(1, v || 0));
            opts.fill.style.transform = 'scaleX(' + value + ')';
            if (opts.knob) {
                // Percent of the track, not pixels: no getBoundingClientRect needed.
                opts.knob.style.transform = 'translateX(' + (value * 100) + '%)';
                opts.knob.style.left = '0';
                opts.knob.style.marginLeft = '';
            }
        }

        /* The knob is positioned by translating within the track's width, which requires
         * the track width — done with a CSS custom property set once per pointer move
         * instead, to keep render() layout-free. */
        function renderKnobPx(v) {
            if (!opts.knob) return;
            var width = el.getBoundingClientRect().width;
            opts.knob.style.transform = 'translateX(' + (v * width) + 'px)';
        }

        el.addEventListener('pointerdown', function (event) {
            if (!isEnabled()) return;
            event.preventDefault();

            dragging = true;
            el.classList.add('is-scrubbing');
            // Capture keeps events coming even when the pointer leaves the bar, which is
            // what makes a fast drag past the end behave.
            el.setPointerCapture(event.pointerId);

            if (opts.onScrub) opts.onScrub(true);

            var v = valueFromEvent(event);
            render(v);
            renderKnobPx(v);
            if (opts.onPreview) opts.onPreview(v, event.clientX);
        });

        el.addEventListener('pointermove', function (event) {
            if (!isEnabled()) return;

            var v = valueFromEvent(event);

            if (dragging) {
                render(v);
                renderKnobPx(v);
                if (opts.onPreview) opts.onPreview(v, event.clientX);
            } else if (opts.onPreview) {
                // Hover preview: show where a click would land without moving the fill.
                opts.onPreview(v, event.clientX, true);
            }
        });

        function endDrag(event) {
            if (!dragging) return;
            dragging = false;
            el.classList.remove('is-scrubbing');

            try { el.releasePointerCapture(event.pointerId); } catch (err) { /* already released */ }

            if (opts.onScrub) opts.onScrub(false);
            if (opts.onCommit) opts.onCommit(value);
        }

        el.addEventListener('pointerup', endDrag);
        el.addEventListener('pointercancel', endDrag);

        el.addEventListener('pointerleave', function () {
            if (!dragging && opts.onPreview) opts.onPreview(null, null, true);
        });

        // Keyboard access. Arrow keys nudge, Home/End jump — the panel is usable without
        // ever touching the mouse, which matters when the player is also driving.
        el.addEventListener('keydown', function (event) {
            if (!isEnabled()) return;

            var step = event.shiftKey ? 0.1 : 0.02;
            var next = null;

            if (event.key === 'ArrowRight') next = value + step;
            else if (event.key === 'ArrowLeft') next = value - step;
            else if (event.key === 'Home') next = 0;
            else if (event.key === 'End') next = 1;
            else return;

            event.preventDefault();
            next = Math.max(0, Math.min(1, next));
            render(next);
            renderKnobPx(next);
            if (opts.onCommit) opts.onCommit(next);
        });

        return {
            /* Ignored while dragging: the pointer owns the value until it lets go, or the
             * playback position would fight the user's own scrub. */
            set: function (v) {
                if (dragging) return;
                render(v);
                renderKnobPx(v);
            },
            get: function () { return value; },
            isDragging: function () { return dragging; }
        };
    }

    return { create: create };

})();
