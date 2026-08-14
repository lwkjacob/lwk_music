/*
 * menu.js — right-click context menus and the text-prompt modal
 *
 * Both are built on demand and torn down on dismiss rather than living in the DOM. They
 * are rare, and a permanently-mounted overlay is one more thing that can end up
 * intercepting clicks when it should not.
 */
'use strict';

var Menu = (function () {

    var host = null;

    function getHost() {
        if (!host) host = document.getElementById('ctx-host');
        return host;
    }

    function close() {
        var parent = getHost();
        parent.innerHTML = '';
        parent.classList.add('hidden');
    }

    function isOpen() {
        return !getHost().classList.contains('hidden');
    }

    /*
     * items: array of { label, onClick, danger } | { separator: true } | { label, header: true }
     * Positioned at the pointer, then nudged back inside the viewport — a menu opened
     * near the bottom-right edge would otherwise render off screen.
     */
    function open(x, y, items) {
        var parent = getHost();
        parent.innerHTML = '';
        parent.classList.remove('hidden');

        var menu = document.createElement('div');
        menu.className = 'ctx-menu';

        items.forEach(function (item) {
            if (item.separator) {
                var sep = document.createElement('div');
                sep.className = 'ctx-sep';
                menu.appendChild(sep);
                return;
            }

            if (item.header) {
                var label = document.createElement('div');
                label.className = 'ctx-label';
                label.textContent = item.label;
                menu.appendChild(label);
                return;
            }

            var button = document.createElement('button');
            button.className = 'ctx-item' + (item.danger ? ' is-danger' : '');
            button.textContent = item.label;
            button.addEventListener('click', function (event) {
                event.stopPropagation();
                close();
                if (item.onClick) item.onClick();
            });
            menu.appendChild(button);
        });

        menu.style.left = x + 'px';
        menu.style.top = y + 'px';
        parent.appendChild(menu);

        // Measured after mounting; the height depends on the item count.
        var rect = menu.getBoundingClientRect();
        if (rect.right > window.innerWidth - 10) {
            menu.style.left = (x - rect.width) + 'px';
        }
        if (rect.bottom > window.innerHeight - 10) {
            menu.style.top = Math.max(10, y - rect.height) + 'px';
        }
    }

    // Any click on the backdrop dismisses. Bound once, on the host itself, so it cannot
    // outlive the menu it belongs to.
    document.addEventListener('DOMContentLoaded', function () {
        getHost().addEventListener('pointerdown', function (event) {
            if (event.target === getHost()) close();
        });
    });

    return { open: open, close: close, isOpen: isOpen };

})();

var Modal = (function () {

    var host = null;

    function getHost() {
        if (!host) host = document.getElementById('modal-host');
        return host;
    }

    function close() {
        var parent = getHost();
        parent.innerHTML = '';
        parent.classList.add('hidden');
    }

    function isOpen() {
        return !getHost().classList.contains('hidden');
    }

    /* Builds the empty modal shell and shows the host. Both dialogs below fill it. */
    function shell(title) {
        var parent = getHost();
        parent.innerHTML = '';
        parent.classList.remove('hidden');

        var modal = document.createElement('div');
        modal.className = 'modal';

        var heading = document.createElement('h2');
        heading.textContent = title || '';
        modal.appendChild(heading);

        // Bound once for the life of the page. The host outlives every dialog opened in
        // it, so binding per dialog stacks a fresh backdrop listener on each open.
        if (!parent.dataset.bound) {
            parent.dataset.bound = '1';
            parent.addEventListener('pointerdown', function (event) {
                if (event.target === parent) close();
            });
        }

        return modal;
    }

    /*
     * opts: { title, value, placeholder, confirmLabel, maxLength, transform, onConfirm(value) }
     * Resolves nothing — the caller acts in onConfirm. Escape and the backdrop cancel.
     * `transform` rewrites what is typed as it is typed; the code dialog uses it to
     * uppercase and strip so a code read out over voice can be entered however it lands.
     */
    function prompt(opts) {
        var parent = getHost();
        var modal = shell(opts.title);

        var input = document.createElement('input');
        input.type = 'text';
        input.value = opts.value || '';
        input.placeholder = opts.placeholder || '';
        input.spellcheck = false;
        input.maxLength = opts.maxLength || 80;

        if (opts.transform) {
            input.addEventListener('input', function () {
                var next = opts.transform(input.value);
                if (next !== input.value) input.value = next;
            });
        }

        modal.appendChild(input);

        var actions = document.createElement('div');
        actions.className = 'modal-actions';

        var cancel = document.createElement('button');
        cancel.className = 'btn btn-ghost';
        cancel.textContent = 'Cancel';
        cancel.addEventListener('click', close);

        var confirm = document.createElement('button');
        confirm.className = 'btn btn-primary';
        confirm.textContent = opts.confirmLabel || 'Save';

        function submit() {
            var value = input.value.trim();
            if (!value) { input.focus(); return; }
            close();
            if (opts.onConfirm) opts.onConfirm(value);
        }

        confirm.addEventListener('click', submit);
        input.addEventListener('keydown', function (event) {
            // Stopped from bubbling so the panel's own Escape/space shortcuts do not
            // fire while the player is typing a playlist name.
            event.stopPropagation();
            if (event.key === 'Enter') submit();
            else if (event.key === 'Escape') close();
        });

        actions.appendChild(cancel);
        actions.appendChild(confirm);
        modal.appendChild(actions);
        parent.appendChild(modal);

        input.focus();
        input.select();
    }

    /*
     * opts: { title, code, hint, onRevoke }
     * Shows a share code big enough to read off the screen to someone in a voice call,
     * which is how most of these will actually be passed along. Copy is offered as well
     * and is allowed to fail — CEF does not always grant clipboard access, and a code
     * you can see is still a code you can use.
     */
    function code(opts) {
        var parent = getHost();
        var modal = shell(opts.title || 'Playlist code');

        var box = document.createElement('div');
        box.className = 'modal-code';
        box.textContent = opts.code;
        modal.appendChild(box);

        if (opts.hint) {
            var hint = document.createElement('p');
            hint.className = 'modal-hint';
            hint.textContent = opts.hint;
            modal.appendChild(hint);
        }

        var actions = document.createElement('div');
        actions.className = 'modal-actions';

        if (opts.onRevoke) {
            var revoke = document.createElement('button');
            revoke.className = 'btn btn-ghost is-danger';
            revoke.textContent = 'Stop sharing';
            revoke.addEventListener('click', function () {
                close();
                opts.onRevoke();
            });
            actions.appendChild(revoke);
        }

        var copy = document.createElement('button');
        copy.className = 'btn btn-ghost';
        copy.textContent = 'Copy';
        copy.addEventListener('click', function () {
            copyText(opts.code, function (ok) {
                copy.textContent = ok ? 'Copied' : 'Copy failed';
            });
        });
        actions.appendChild(copy);

        var done = document.createElement('button');
        done.className = 'btn btn-primary';
        done.textContent = 'Done';
        done.addEventListener('click', close);
        actions.appendChild(done);

        modal.appendChild(actions);
        parent.appendChild(modal);
    }

    /* execCommand is the fallback rather than the primary: it is deprecated everywhere,
     * but the async clipboard API needs a permission CEF does not always hand out. */
    function copyText(text, done) {
        if (navigator.clipboard && navigator.clipboard.writeText) {
            navigator.clipboard.writeText(text)
                .then(function () { done(true); })
                .catch(function () { done(execCopy(text)); });
            return;
        }
        done(execCopy(text));
    }

    function execCopy(text) {
        var scratch = document.createElement('textarea');
        scratch.value = text;
        scratch.style.position = 'fixed';
        scratch.style.opacity = '0';
        document.body.appendChild(scratch);
        scratch.select();

        var ok = false;
        try { ok = document.execCommand('copy'); } catch (e) { ok = false; }

        document.body.removeChild(scratch);
        return ok;
    }

    return { prompt: prompt, code: code, close: close, isOpen: isOpen };

})();
