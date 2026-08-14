/*
 * settings.js — the Settings view
 *
 * Everything here is a per-machine preference stored in KVP by client/library.lua, not
 * anything the vehicle or the server knows about. Each change is written straight
 * through: there is no Save button, because there is nothing here that is only half
 * meaningful until some other field is filled in.
 *
 * The store copy is patched alongside the post so the panel agrees with itself if the
 * player leaves and comes back — nothing sends the settings record back. Controls update
 * themselves in place rather than through a re-render on that patch: replacing the switch
 * in the same tick as the click throws away the knob's travel, which is the part of the
 * switch that actually reads as on or off.
 */
'use strict';

var SettingsView = (function () {

    function update(key, value) {
        var settings = Store.get().settings;

        // A fresh object rather than a mutation: Store.patch compares by identity, so
        // editing the one already in the store notifies nobody and the view never redraws.
        var next = {};
        for (var k in settings) {
            if (Object.prototype.hasOwnProperty.call(settings, k)) next[k] = settings[k];
        }
        next[key] = value;

        Store.patch({ settings: next });
        Bridge.post('saveSetting', { key: key, value: value });
    }

    /* Dragging a slider fires on every pixel, and every one of those is a fetch to Lua.
       CEF allows six connections to a host at a time, so a dragged slider can starve
       everything else on the page; the value is applied on a short trailing timer
       instead, which is still faster than anyone can hear. */
    var pending = {};

    function updateSoon(key, value) {
        var settings = Store.get().settings;
        var next = {};
        for (var k in settings) {
            if (Object.prototype.hasOwnProperty.call(settings, k)) next[k] = settings[k];
        }
        next[key] = value;
        Store.patch({ settings: next });

        if (pending[key]) clearTimeout(pending[key]);
        pending[key] = setTimeout(function () {
            pending[key] = null;
            Bridge.post('saveSetting', { key: key, value: value });
        }, 120);
    }

    function section(title) {
        var head = document.createElement('h2');
        head.className = 'settings-section';
        head.textContent = title;
        return head;
    }

    /* One preference: a name, an explanation, and whatever changes it on the right. */
    function row(name, sub, control) {
        var el = document.createElement('div');
        el.className = 'setting-row';

        var text = document.createElement('div');
        text.className = 'setting-text';

        var label = document.createElement('div');
        label.className = 'setting-name';
        label.textContent = name;
        text.appendChild(label);

        if (sub) {
            var hint = document.createElement('div');
            hint.className = 'setting-sub';
            hint.textContent = sub;
            text.appendChild(hint);
        }

        el.appendChild(text);

        var side = document.createElement('div');
        side.className = 'setting-control';
        side.appendChild(control);
        el.appendChild(side);

        return el;
    }

    function toggle(on, disabled, onChange) {
        var button = document.createElement('button');
        button.className = 'switch' + (on ? ' is-on' : '');
        button.setAttribute('role', 'switch');
        button.setAttribute('aria-checked', on ? 'true' : 'false');
        button.disabled = disabled === true;

        var knob = document.createElement('span');
        knob.className = 'switch-knob';
        button.appendChild(knob);

        button.addEventListener('click', function () {
            // The class is flipped here as well as by the re-render: the switch animates
            // its knob, and waiting a frame for the redraw makes the travel look dropped.
            var next = !button.classList.contains('is-on');
            button.classList.toggle('is-on', next);
            button.setAttribute('aria-checked', next ? 'true' : 'false');
            onChange(next);
        });

        return button;
    }

    /* A slider with the value beside it, since a bare handle says nothing about where
       it is. Returns the wrapper; the caller keeps hold of it to enable and disable. */
    function slider(value, disabled, onInput) {
        var wrap = document.createElement('div');
        wrap.className = 'setting-slider';

        var input = document.createElement('input');
        input.type = 'range';
        input.min = '0';
        input.max = '100';
        input.step = '5';
        input.value = String(Math.round(value * 100));
        input.disabled = disabled === true;

        var read = document.createElement('span');
        read.className = 'setting-readout';
        read.textContent = input.value + '%';

        input.addEventListener('input', function () {
            read.textContent = input.value + '%';
            onInput(Number(input.value) / 100);
        });

        wrap.appendChild(input);
        wrap.appendChild(read);
        wrap.setDisabled = function (off) {
            input.disabled = off;
            wrap.classList.toggle('is-disabled', off);
        };
        wrap.setDisabled(disabled === true);
        return wrap;
    }

    function smallButton(label, disabled, onClick) {
        var button = document.createElement('button');
        button.className = 'btn btn-ghost setting-btn';
        button.textContent = label;
        button.disabled = disabled === true;
        button.addEventListener('click', onClick);
        return button;
    }

    function render(container) {
        var state = Store.get();
        var settings = state.settings || {};

        var heading = document.createElement('h1');
        heading.className = 'shelf-title';
        heading.style.margin = '10px 0 24px';
        heading.style.fontSize = '31px';
        heading.textContent = 'Settings';
        container.appendChild(heading);

        // The server can switch the card off for everybody. When it has, the controls
        // are shown disabled rather than hidden, so the answer to "where did the card
        // go" is on screen instead of missing.
        var available = state.widgetAvailable !== false;
        var shown = available && settings.showWidget !== false;

        container.appendChild(section('Now playing card'));

        // Placement is meaningless with the card switched off, so those two follow the
        // switch immediately rather than staying live until the view is next drawn.
        var move = smallButton('Move', !shown, function () {
            // Closes the panel and hands the cursor to the card, so there is nothing
            // more for this view to do.
            Bridge.post('moveWidget', {});
        });
        var reset = smallButton('Reset', !shown, function () {
            Bridge.post('resetWidget', {});
            Toast.show('Card moved back to its default corner');
        });

        container.appendChild(row(
            'Show the card while driving',
            available
                ? 'The small player in the corner of the screen. It only appears with the radio closed — the panel already shows what is playing.'
                : 'The card is turned off on this server.',
            toggle(shown, !available, function (on) {
                update('showWidget', on);
                move.disabled = !on;
                reset.disabled = !on;
                Toast.show(on ? 'Now-playing card on' : 'Now-playing card hidden');
            })
        ));

        var place = document.createElement('div');
        place.style.display = 'flex';
        place.style.gap = '10px';
        place.appendChild(move);
        place.appendChild(reset);

        container.appendChild(row(
            'Where the card sits',
            'Move closes the radio and lets you drag the card anywhere; drop it, then press Esc.',
            place
        ));

        container.appendChild(section('Other players'));

        // Your own car has the volume control on the player bar. This is everybody
        // else's, and it is a separate number on purpose: one slider for both means
        // either your own music is quiet or the street is loud, never both ways round.
        var muted = settings.muteOthers === true;
        var others = typeof settings.othersVolume === 'number' ? settings.othersVolume : 1;

        var level = slider(others, muted, function (value) {
            updateSoon('othersVolume', value);
        });

        container.appendChild(row(
            'Mute other players\' music',
            'Silences every stereo except the one in the car you are in.',
            toggle(muted, false, function (on) {
                update('muteOthers', on);
                level.setDisabled(on);
                Toast.show(on ? 'Other stereos muted' : 'Other stereos unmuted');
            })
        ));

        container.appendChild(row(
            'How loud other cars are',
            'Scales every stereo but your own. Distance still applies on top of this.',
            level
        ));

        container.appendChild(section('Playback'));

        // Same arrangement as the card: the server decides whether the feature is here
        // at all, and the switch is shown disabled rather than hidden when it is not.
        var canAutoplay = state.autoplayAvailable !== false;

        container.appendChild(row(
            'Keep playing when the queue ends',
            canAutoplay
                ? 'Picks something similar to the last track instead of stopping. Applies to the car you are in.'
                : 'Turned off on this server.',
            toggle(canAutoplay && settings.autoplay !== false, !canAutoplay, function (on) {
                update('autoplay', on);
                Toast.show(on ? 'Autoplay on' : 'Autoplay off');
            })
        ));

        container.appendChild(section('Commands'));

        // The command sits on the right, in the slot the switch and buttons use above, so
        // the descriptions stay in one readable column instead of each hanging off a
        // differently sized name.
        [
            ['/radio', 'Open this panel. Also on the keybind in your FiveM settings.'],
            ['/radiotoggle', 'Pause or resume without opening anything.'],
            ['/radioskip', 'Skip to the next track.'],
            ['/radiowidget', 'Move the now-playing card. Add "reset" to put it back.'],
            ['/radiocode', 'Add a playlist somebody shared with you by code.']
        ].forEach(function (pair) {
            var name = document.createElement('code');
            name.className = 'setting-cmd';
            name.textContent = pair[0];
            container.appendChild(row(pair[1], null, name));
        });
    }

    return { render: render };

})();
