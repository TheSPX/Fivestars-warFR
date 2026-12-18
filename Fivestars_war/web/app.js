/* ═══════════════════════════════════════════════════════════════════════
   lofi_event — squad list, kill feed and the layout panel

   The two HUDs are display only: messages in, nothing out, no focus. The
   layout panel is the one part that talks back, and everything it can say
   is about this player's own HUD — where it sits, how big it is, whether
   they want it. Nothing here can reach a squad, a vault or another player.

   Roster rows are reused between updates rather than rebuilt, so the health
   bars animate instead of snapping and the slot-in animation only plays when
   somebody actually joins. Feed rows are the opposite: a stream, each one
   built and expired on its own timer.
   ═══════════════════════════════════════════════════════════════════════ */

(function () {
    'use strict';

    var root = document.getElementById('squad');
    var nameEl = document.getElementById('name');
    var countEl = document.getElementById('count');
    var rowsEl = document.getElementById('rows');

    var rows = [];   // reused row elements, one per slot

    /** Character names are player-supplied — they go in as text, never HTML. */
    function text(node, value) {
        node.textContent = value === undefined || value === null ? '' : String(value);
    }

    function hide() {
        root.classList.remove('shown');
        root.classList.add('hidden');
    }

    function buildRow() {
        var row = document.createElement('div');
        row.className = 'row';

        var slot = document.createElement('span');
        slot.className = 'slot';

        var who = document.createElement('span');
        who.className = 'who';

        var n = document.createElement('span');
        n.className = 'n';

        var bar = document.createElement('span');
        bar.className = 'bar';

        var fill = document.createElement('i');
        bar.appendChild(fill);

        who.appendChild(n);
        who.appendChild(bar);

        // Sits on the name line, not under it: an offline teammate is a fact you
        // need while glancing at the list mid-fight, not something to hunt for.
        var off = document.createElement('span');
        off.className = 'off';

        var crown = document.createElement('span');
        crown.className = 'crown';
        crown.textContent = '★';   // ★

        row.appendChild(slot);
        row.appendChild(who);
        row.appendChild(off);
        row.appendChild(crown);

        rowsEl.appendChild(row);

        return { row: row, slot: slot, name: n, bar: bar, fill: fill, crown: crown, off: off };
    }

    /** 245 -> "4:05". The seat-held countdown, so people know whether to wait. */
    function clock(seconds) {
        var s = Math.max(0, Math.floor(seconds));
        return Math.floor(s / 60) + ':' + ('0' + (s % 60)).slice(-2);
    }

    function paint(ref, member, showHealth) {
        var state = 'row';

        // Out of the round outranks everything else: being alive again after
        // an EMS picked you up does not put you back in, and the row must not
        // suggest it did.
        if (member.eliminated) {
            state += ' out';
        } else if (!member.online) {
            state += ' offline';
        } else if (member.dead) {
            state += ' dead';
        } else if (member.ready) {
            state += ' ready';
        } else {
            state += ' waiting';
        }

        if (member.me) state += ' me';

        if (ref.row.className !== state) ref.row.className = state;

        // ✕ down · ⌁ disconnected · otherwise the slot number. Offline outranks
        // dead on the marker: "they are not here" is the more useful fact, and a
        // player who disconnects while downed is not coming back to be revived.
        text(ref.slot, member.eliminated ? '✕' : !member.online ? '⌁' : member.dead ? '✕' : member.slot);
        text(ref.name, member.name);

        // "OFF" alone answers "did they crash?"; "OFF 4:05" also answers "is it
        // worth holding the slot for them?" — which is the question a squad
        // actually asks. The countdown is the rejoin grace running out.
        if (member.online) {
            ref.off.style.display = 'none';
        } else {
            ref.off.style.display = '';
            text(ref.off, typeof member.graceLeft === 'number' && member.graceLeft > 0
                ? 'OFF ' + clock(member.graceLeft)
                : 'OFF');
        }

        ref.crown.style.display = member.leader ? '' : 'none';

        // The bar only exists once they are kitted. In the lobby an empty
        // track would read as "nearly dead" when they are simply waiting.
        var hasBar = showHealth && member.online && member.ready && !member.eliminated;

        ref.bar.style.display = hasBar ? '' : 'none';

        if (!hasBar) return;

        var hp = typeof member.health === 'number' ? member.health : 100;

        if (member.dead) hp = 100;   // the CSS flattens it to a dim red sliver

        ref.fill.style.transform = 'scaleX(' + Math.max(0, Math.min(100, hp)) / 100 + ')';

        var tone = hp <= 25 ? 'bar bad' : hp <= 55 ? 'bar warn' : 'bar';

        if (ref.bar.className !== tone) ref.bar.className = tone;
    }

    /* Layout does NOT come with the roster. It comes from the player's own
       settings, held here and re-applied on every render — so a roster push
       landing mid-drag cannot yank the HUD back to the server's defaults. */
    /* `top` is the MIDDLE of each block — see the anchoring note on .squad in
       style.css — so 50 is centred on the screen, and these match config.lua's
       own defaults. They are only ever used for the frame or two before the
       client's first `ui` message lands. */
    var ui = {
        hud: { enabled: true, side: 'left', top: 50, edge: 0, scale: 1.2, showHealth: true, showInLobby: true },
        feed: { enabled: true, style: 'icons', side: 'right', top: 50, edge: 0, scale: 1.2, rows: 5, lifetime: 8, highlightMe: true }
    };

    function applyUi() {
        root.style.setProperty('--scale', ui.hud.scale || 1);
        root.style.setProperty('--edge', (ui.hud.edge || 0) + '%');
        root.style.top = (typeof ui.hud.top === 'number' ? ui.hud.top : 50) + '%';

        root.classList.remove('left', 'right');
        root.classList.add(ui.hud.side === 'right' ? 'right' : 'left');

        feedEl.style.setProperty('--fscale', ui.feed.scale || 1);
        feedEl.style.setProperty('--edge', (ui.feed.edge || 0) + '%');
        feedEl.style.top = (typeof ui.feed.top === 'number' ? ui.feed.top : 50) + '%';

        feedEl.classList.remove('left', 'right');
        feedEl.classList.add(ui.feed.side === 'left' ? 'left' : 'right');

        // Hidden, not emptied. Toggling the feed off and on again in the panel
        // should bring the preview rows back rather than leave an empty corner
        // with nothing to aim at.
        feedEl.classList.toggle('off', !ui.feed.enabled);
    }

    /* Merged in place, never reassigned. Each generated control closes over
       its own ui.hud / ui.feed object, so swapping those out for new ones
       would leave every slider writing into an object nothing reads. */
    function merge(target, source) {
        for (var key in source) {
            if (Object.prototype.hasOwnProperty.call(source, key)) target[key] = source[key];
        }
    }

    function setUi(next) {
        if (!next) return;

        if (next.hud) merge(ui.hud, next.hud);
        if (next.feed) merge(ui.feed, next.feed);

        applyUi();
    }

    function render(data) {
        // Visibility is checked against the settings held HERE, not only in
        // Lua. While the panel is open the draft is unsaved, so Lua still
        // thinks the HUD is on and its 1.5 s vitals push would switch it back
        // on a second after the player turned it off.
        if (!data || !ui.hud.enabled) return hide();

        var accent = data.color || '#4d9dff';
        var members = data.members || [];

        root.style.setProperty('--accent', accent);

        applyUi();

        // FiveStars squad list (web/squad.js) draws the roster itself.
        if (window.FSSquad) {
            window.FSSquad.render(root, data, ui.hud);
            root.classList.remove('hidden');
            requestAnimationFrame(function () { root.classList.add('shown'); });
            return;
        }

        text(nameEl, data.name);
        text(countEl, (data.count || 0) + '/' + (data.size || 0));

        // Grow or shrink the pool to match the roster.
        while (rows.length < members.length) rows.push(buildRow());

        while (rows.length > members.length) {
            var dead = rows.pop();
            rowsEl.removeChild(dead.row);
        }

        for (var i = 0; i < members.length; i++) {
            paint(rows[i], members[i], ui.hud.showHealth !== false);
        }

        root.classList.remove('hidden');

        // Next frame, so the fade actually plays on first show.
        requestAnimationFrame(function () {
            root.classList.add('shown');
        });
    }

    /* ── Kill feed ───────────────────────────────────────────────────────
       Rows are built, not pooled: unlike the roster this is a stream, every
       row is new, and each one carries its own expiry timer.

       Newest goes on top and the stack grows downward. Nothing here is ever
       assigned as HTML — character names are player-supplied. */

    var feedEl = document.getElementById('feed');
    var feed = [];   // [{ el, timer }] newest first

    function drop(entry, immediate) {
        var i = feed.indexOf(entry);

        if (i !== -1) feed.splice(i, 1);
        if (entry.timer) clearTimeout(entry.timer);

        if (immediate) {
            if (entry.el.parentNode) feedEl.removeChild(entry.el);
            return;
        }

        entry.el.classList.add('out');

        setTimeout(function () {
            if (entry.el.parentNode) feedEl.removeChild(entry.el);
        }, 450);
    }

    function clearFeed() {
        while (feed.length) drop(feed[feed.length - 1], true);
    }

    /** Redraw every row on screen in the current style, in place. */
    function restyleFeed() {
        for (var i = 0; i < feed.length; i++) {
            var entry = feed[i];
            var fresh = killRow(entry.kill, ui.feed.highlightMe !== false);

            // No slide-in: these rows are not arriving, they are being redrawn.
            fresh.style.animation = 'none';

            feedEl.replaceChild(fresh, entry.el);
            entry.el = fresh;
        }
    }

    /** A small word beside the icon — SELF, TK — where the classic style
        would have folded it into the chip's text. */
    function marker(kind, value) {
        var node = document.createElement('span');

        node.className = 'mk ' + kind;
        text(node, value);

        return node;
    }

    function person(cls, value) {
        var node = document.createElement('span');

        node.className = cls;
        text(node, value);

        return node;
    }

    /* ── Cause icons ─────────────────────────────────────────────────────
       A weapon draws its OWN picture: ox_inventory names every item image
       after the item, and web/images/*.png is in its manifest, so the file
       is readable over nui:// with no copying and no second icon set to keep
       in step with the server's weapons.

       The deaths that are not a weapon have no such picture, so they are
       drawn from the set below.

       ─────────────────────────────────────────────────────────────────────
       Icons from game-icons.net, CC BY 3.0. Filled silhouettes on a 512
       grid, which is what makes them sit beside the rendered weapon art as
       one set — an outline icon set next to that art reads as two products
       bolted together.

           drowning ............. Lorc
           falling .............. Sbed
           flame ................ Carl Olsen
           explosive-materials .. Lorc
           lightning-arc ........ Lorc
           city-car ............. Delapouite
           claws ................ Delapouite
           punch ................ Lorc
           skull-crossed-bones .. Lorc
           autogun .............. Lorc

       https://game-icons.net · https://creativecommons.org/licenses/by/3.0/
       ───────────────────────────────────────────────────────────────────── */

    var SVG_NS = 'http://www.w3.org/2000/svg';

    var GLYPHS = {
        drown: 'M195.78 21.25c.558 3.56 1.4 7.026 2.5 10.375-10.494 7.93-17.31 20.482-17.31 34.563 0 23.834 19.54 43.374 43.374 43.374 21.168 0 38.917-15.417 42.625-35.562 25.962-4.582 46.306-26.02 50.436-52.75h-19c-4.337 20.21-21.453 35-41.812 35-20.36 0-37.476-14.79-41.813-35h-19zm175.064 13.938c-25.434 0-46.25 20.815-46.25 46.25 0 19.075 11.697 35.546 28.28 42.593-7.11 9.418-11.312 21.134-11.312 33.782 0 7.75 1.605 15.145 4.47 21.875-12.57 5.384-21.438 17.91-21.438 32.375 0 19.32 15.837 35.157 35.156 35.157 18.684 0 34.16-14.802 35.156-33.25.955.048 1.908.06 2.875.06 30.937 0 56.22-25.28 56.22-56.218 0-26.182-18.118-48.315-42.438-54.5 3.53-6.522 5.532-13.976 5.532-21.874 0-25.434-20.816-46.25-46.25-46.25zm-163.97 13.5c9.535 13.508 24.047 23.037 40.814 25.562-3.3 9.72-12.44 16.625-23.344 16.625-13.734 0-24.688-10.953-24.688-24.688 0-6.883 2.746-13.05 7.22-17.5zm157.657 5.906c-1.73 2.925-2.75 6.323-2.75 9.968 0 10.838 8.79 19.626 19.626 19.626 6.814 0 12.826-3.478 16.344-8.75.42 1.927.656 3.938.656 6 0 8.38-3.65 15.838-9.47 20.874-6.774 1.082-13.154 3.37-18.905 6.657-14.95-.423-26.75-12.47-26.75-27.532 0-13.163 9.002-24.028 21.25-26.844zm-77.31 53.812c-19.32 0-35.19 15.868-35.19 35.188s15.87 35.187 35.19 35.187c19.318 0 35.186-15.867 35.186-35.186 0-19.32-15.868-35.188-35.187-35.188zm110.56 11.875c3.978 0 7.788.622 11.376 1.75-8.97 3.188-15.406 11.75-15.406 21.814 0 12.78 10.376 23.125 23.156 23.125 7.517 0 14.18-3.574 18.406-9.126-.016 20.82-16.705 37.5-37.53 37.5-2.595 0-5.122-.257-7.563-.75-5.147-8.898-14.05-15.376-24.5-17.188-3.473-5.694-5.47-12.39-5.47-19.594 0-12.556 6.06-23.605 15.438-30.406 7.315-.77 14.12-3.26 20.03-7.062.685-.037 1.37-.063 2.063-.063zm-110.56 6.845c9.217 0 16.5 7.25 16.5 16.47 0 9.218-7.282 16.5-16.5 16.5-9.22 0-16.5-7.282-16.5-16.5 0-9.22 7.28-16.47 16.5-16.47zM193.936 154.5c-28.534 0-51.875 23.34-51.875 51.875 0 27.282 21.344 49.764 48.157 51.688-9.678 17.452-15.47 39.067-15.47 62.5-.002 30.41 9.606 58.155 24.844 77.25l10.03 12.562-15.874 2.5c-31.947 5.028-52.09 14.733-65.375 28.344-11.19 11.464-17.854 26.476-21.97 45.342H400.75c-4.88-18.106-12.076-32.644-23.156-43.906-13.31-13.53-32.53-23.205-61.656-28.687l-15.594-2.94 10.156-12.186c15.99-19.265 26.47-47.184 26.47-78.28 0-29.982-9.56-56.965-24.5-76.095-14.943-19.132-34.85-30.314-56.626-30.314-3.65 0-7.25.324-10.78.938.484-2.84.75-5.747.75-8.72 0-28.534-23.34-51.874-51.876-51.874zm-9.156 19.938c-1.747 3.255-2.75 6.982-2.75 10.937 0 12.78 10.377 23.125 23.157 23.125 8.837 0 16.508-4.938 20.407-12.22 1 3.18 1.53 6.57 1.53 10.095 0 6.337-1.743 12.238-4.78 17.25-6.165 3.686-11.928 8.405-17.22 14-3.486 1.23-7.257 1.906-11.186 1.906-18.435 0-33.157-14.72-33.157-33.155 0-15.252 10.084-27.995 24-31.938zm171.75 21.437c5.43 5.877 12.062 10.598 19.533 13.75.114.795.187 1.607.187 2.438 0 9.218-7.28 16.468-16.5 16.468-9.22 0-16.47-7.25-16.47-16.468 0-8.112 5.623-14.716 13.25-16.187zM224.47 266.75c4.943.072 9.195 2.03 11.343 5.75 3.818 6.613-.49 16.256-9.625 21.53-9.137 5.276-19.62 4.208-23.438-2.405-3.817-6.612.49-16.256 9.625-21.53 3.997-2.31 8.248-3.4 12.094-3.345zm60.81 0c3.847-.056 8.13 1.036 12.126 3.344 9.136 5.275 13.443 14.92 9.625 21.53-3.817 6.614-14.33 7.682-23.467 2.407-9.137-5.274-13.444-14.917-9.625-21.53 2.147-3.72 6.4-5.678 11.343-5.75zm-30.56 58.97c22.9-.08 45.62 14.087 54.31 42.75-36.916-23.654-71.587-24.153-109.624 0 9.35-28.35 32.412-42.673 55.313-42.75z',

        fall: 'M221.313 16a23.682 23.695 0 0 0-23.688 23.688v106.406a23.682 23.695 0 0 0 2.156 9.72 23.682 23.695 0 0 0 3.157 13.81l41.75 71.626-79 55.438 6.094-48.625a23.682 23.695 0 0 0-8.186-20.97l-66.28-81.937a23.682 23.695 0 0 0-33.314-3.5l-9.188 7.438a23.682 23.695 0 0 0-3.53 33.344l59.78 73.906-11.25 89.937a23.682 23.695 0 0 0 12.47 23.876l37.468 53.47a23.695 23.682 1.57 0 0 2.344 2.812 23.682 23.695 0 0 0 13.594 20.062L262 491.53a23.682 23.695 0 0 0 9.97 2.22 23.682 23.695 0 0 0 23.53-2.063l87.156-60.937a23.682 23.695 0 0 0 5.844-33l-6.78-9.688a23.682 23.695 0 0 0-32.97-5.875l-72.406 50.657-59.063-27.625 120.595-84.626a23.695 23.682 1.57 0 0 5.53-5.5 23.682 23.695 0 0 0 14.626-13.594l37.22-91.53 87.813-44.845a23.694 23.682 1.18 0 0 10.312-31.875L488 122.687a23.694 23.682 1.18 0 0-31.875-10.343l-94.688 48.375a23.694 23.682 1.18 0 0-9.843 9.436 23.682 23.695 0 0 0-8.344 10.47l-27.375 67.31-5.22-7.436a23.682 23.695 0 0 0-3-8.844l-50.81-87.094V39.688A23.682 23.695 0 0 0 233.154 16h-11.843zM77.75 376A59.994 60 0 0 0 16 436a59.994 60 0 1 0 120 0 59.994 60 0 0 0-58.25-60z',

        fire: 'M245.05 15.514c34.29 48.815-23.535 320.54-90.302 136.72C106.796 325.11 38.956 332.518 38.876 252.55c-71.6 79.31 43.824 220.767 87.376 243.935h52.127c-45.92-40.016-76.784-78-82.176-135.968 47.312 9.423 71.855 20.96 81.263-62.048 60.736 86.59 100.944-49.376 137.184-107.12-1.647 40.32-3.343 93.456 22.848 129.888 8.736 12.143 33.232 16.11 54.736 15.807-9.92 16.08-44.848 69.376-17.008 89.2 27.84 19.824 33.072-.384 25.856 16.176-13.264 20.88-22.992 39.375-59.072 54.063h56.064c59.44-18.72 111.807-91.663 94.607-135.535-22.015 18.657-43.774 30.897-61.294 29.537 49.12-72.08 37.84-145.903 14.752-221.342-20.224 72.383-33.488 82.495-54.576 99.52 29.104-68.657-85.44-214.448-146.51-253.15z',

        burst: 'M16.504 12.025v151.26l54.93 177.096c-.248.088-.49.187-.737.276l90.278 47.748-32.21 40.035 28.817 38.04 89.61 27.946H361.08l-196.783-37.424c2.446-3.86 4.57-7.94 6.326-12.22l325.95 18.11V413.25l-321.627 17.313c.957-4.734 1.49-9.623 1.563-14.627l320.062-60.504v-50.81l-320.8 99.216c-.693-5.032-1.873-9.9-3.463-14.578l324.263-170.49v-65.41L167.35 377.767c-2.26-4.262-4.905-8.283-7.88-12.032L496.567 62.836v-50.81l-.002.005H456.27L148.533 354.456c-3.74-3.154-7.778-5.96-12.068-8.38L364.578 12.032H298l-172.725 328.83c-3.336-1.24-6.783-2.25-10.318-3.037l101.28-325.793H168.35l-60.963 324.473c-3.043-.37-6.14-.567-9.282-.584l17.1-323.89h-44.97l17.812 324.466c-3.38.41-6.693 1.03-9.926 1.85L16.505 12.025zm22.642 349.84c-12.633 13.97-20.314 32.506-20.314 52.897 0 43.655 35.188 78.843 78.844 78.843 19.185 0 36.72-6.81 50.36-18.136l-54.415-39.784 29.425-32.424-83.9-41.397z',

        bolt: 'M192.063 20.375l-44.625 98.563-36.344-13.657 40.312 47.22 29.47-50.656 17.093 159.437 88.874-159.936 7.906 138.22 74.72-140.408 32.905 9.094-32.594-57.28-58.75 91.343L300.657 27.28 216.75 153.657l-24.688-133.28zM61.25 100.813c-22.213 0-40.03 17.785-40.03 40 0 22.214 17.817 40.03 40.03 40.03.558 0 1.104-.04 1.656-.062l19.5 72.814-27.812 7.437 4.843 18.064 27.813-7.47 6.656 24.876-27.812 7.438L70.938 322l27.812-7.438 7.156 26.782-27.78 7.437 4.81 18.033 27.814-7.438 6.906 25.813-27.78 7.437 4.843 18.063 27.78-7.438 7.188 26.75-27.813 7.47 4.844 18.06 27.81-7.467 12.25 45.78h19.345l-13.563-50.593 27.813-7.47-4.844-18.06-27.81 7.467-7.157-26.78 27.78-7.438-4.812-18.064-27.81 7.438-6.907-25.813 27.78-7.436-4.812-18.063-27.81 7.47-7.157-26.78 27.78-7.44-4.843-18.06-27.78 7.436-6.657-24.875 27.78-7.436-4.843-18.03-27.78 7.436-19.564-73.03c12.173-6.842 20.344-19.858 20.344-34.907 0-22.215-17.787-40-40-40zm391.188 0c-22.213 0-40.032 17.785-40.032 40 0 15.052 8.19 28.066 20.375 34.906l-19.56 73.03-27.814-7.438-4.844 18.032 27.813 7.47-6.656 24.842-27.814-7.437-4.844 18.06 27.813 7.44-7.156 26.78-27.814-7.47-4.844 18.064 27.813 7.437-6.906 25.814-27.814-7.438-4.844 18.063 27.813 7.436-7.156 26.78-27.845-7.467-4.813 18.06 27.813 7.47-13.563 50.594h19.313l12.25-45.78 27.813 7.467 4.843-18.06-27.81-7.47 7.186-26.75 27.813 7.438 4.842-18.063L396 385.187l6.906-25.812 27.813 7.438 4.842-18.032-27.812-7.467 7.156-26.75L442.72 322l4.842-18.063-27.812-7.437 6.656-24.875 27.813 7.47 4.842-18.064-27.812-7.436 19.5-72.813c.562.024 1.12.064 1.688.064 22.212 0 40-17.817 40-40.03 0-22.216-17.788-40-40-40z',

        car: 'M188.287 169.428c-28.644-.076-60.908 2.228-98.457 8.01-4.432.62-47.132 24.977-58.644 41.788-11.512 16.812-15.45 48.813-15.45 48.813-3.108 13.105-1.22 34.766-.353 36.872 1.17 4.56 7.78 8.387 19.133 11.154C35.84 295.008 53.29 278.6 74.39 278.574c22.092 0 40 17.91 40 40-.014 1.764-.145 3.525-.392 5.272.59.008 1.26.024 1.82.03l239.266 1.99c-.453-2.405-.685-4.845-.693-7.292 0-22.09 17.91-40 40-40 22.092 0 40 17.91 40 40 0 2.668-.266 5.33-.796 7.944l62.186.517c1.318-22.812 6.86-46.77-7.024-66.72-5.456-7.84-31.93-22.038-99.03-32.66-34.668-17.41-68.503-37.15-105.35-48.462-28.41-5.635-59.26-9.668-96.09-9.765zm-17.197 11.984c5.998.044 11.5.29 16.014.81l7.287 48.352c-41.43-5.093-83.647-9.663-105.964-27.5.35-5.5 7.96-13.462 16.506-16.506 4.84-1.724 40.167-5.346 66.158-5.156zm34.625.348c25.012.264 62.032 2.69 87.502 13.94 12.202 5.65 35.174 18.874 50.537 30.55l-6.35 10.535c-41.706-1.88-97.288-4.203-120.1-6.78l-11.59-48.245zM74.39 294.574a24 24 0 0 0-24 24 24 24 0 0 0 24 24 24 24 0 0 0 24-24 24 24 0 0 0-24-24zm320 0a24 24 0 0 0-24 24 24 24 0 0 0 24 24 24 24 0 0 0 24-24 24 24 0 0 0-24-24z',

        claw: 'M134.3 25c-3.4 4.84-16.5 23.75-33.3 50.76-19.11 30.74-40.34 68.54-48.59 94.44-5.1 16-8.12 43.7-9.54 66.8-.16 2.5-.26 4.7-.38 7 3.37-1.1 6.84-1.6 10.37-1.7 6.1-.2 12.37.8 18.5 2.4 12.25 3.2 24.54 9.1 35.74 15.5 2.3 1.3 4.5 2.6 6.7 3.9 1.1-1.2 2.3-2.3 3.5-3.6 17.3-17.8 36.7-40.5 44.6-56.3h.1c7.8-15.7 25-52.2 39.2-90.1 12.5-33.31 22.1-68.58 22.3-89.1h-89.2zm154.2 0c.2 20.52 9.8 55.79 22.3 89.1 14.2 37.9 31.4 74.4 39.2 90.1h.1c7.9 15.8 27.3 38.5 44.6 56.3 1.2 1.3 2.4 2.4 3.5 3.6 2.2-1.3 4.4-2.6 6.7-3.9 11.2-6.4 23.5-12.3 35.7-15.5 6.1-1.6 12.4-2.6 18.5-2.4 3.5.1 7.1.7 10.5 1.7-.2-2.3-.3-4.5-.4-7-1.5-23.1-4.5-50.8-9.6-66.8-8.3-25.9-29.5-63.7-48.6-94.44-16.8-27.01-29.9-45.92-33.3-50.76h-89.2zM53.66 260.4c-3.79.1-6.97.8-9.4 2.2-5.7 3.3-10.44 10.8-13.52 21.7-3.07 10.9-4.36 24.6-4.53 37.8-.09 6.3.04 12 .28 17.2 32.82-26.6 60.25-44.6 85.41-55-4.1-2.7-8.6-5.6-13.74-8.5-10.34-5.9-21.56-11.1-31.38-13.7-4.3-1.1-8.21-1.7-11.67-1.7h-1.45zm403.14 0c-3.4 0-7.3.6-11.6 1.7-9.8 2.6-21 7.8-31.4 13.7-5.1 2.9-9.7 5.8-13.8 8.4 25.2 10.5 52.7 28.5 85.5 55.2.3-5.3.4-11 .3-17.3-.2-13.2-1.4-26.9-4.5-37.8-3.1-10.9-7.9-18.4-13.6-21.7-2.4-1.4-5.6-2.1-9.4-2.2h-1.5zm-303.4 31c-35.5 4.3-75.8 27.2-136.11 79.2 1.3 11.5 8.39 22.3 16.35 34.3 38.19-37.8 99.06-75.4 156.06-91.6-10.9-10.9-21.3-19.7-36.3-21.9zm205.2 0c-15 2.2-25.4 11-36.3 21.9 57 16.2 117.9 53.8 156 91.6 8-12 15.1-22.8 16.4-34.3-60.3-52-100.6-74.9-136.1-79.2zm-164.3 39.3c-22.7 6.6-46.7 17.1-69.4 29.8 28.6 12.4 52.3 34.6 69.3 59.2 16.3 23.4 27.3 48.8 30.6 71.6 10.8-25.1 15.2-59 9.6-90.2-4-22.3-12.8-43-26.3-58.1-4.1-4.6-8.7-8.7-13.8-12.3zm123.4 0c-5.1 3.6-9.7 7.7-13.8 12.3-13.5 15.1-22.3 35.8-26.3 58.1-5.6 31.2-1.2 65.1 9.6 90.2 3.3-22.8 14.3-48.2 30.6-71.6 17-24.6 40.7-46.8 69.4-59.2-22.8-12.7-46.8-23.2-69.5-29.8zm-212.8 41.6c-19.8 12.5-37.97 26.2-52.75 39.9 9.16 18.9 29.92 42 57.25 58.6 28.1 17 62 27.5 95.6 23.8-25.6-13.6-47.8-33.8-65.2-56.4-16.1-20.8-28-43.7-34.9-65.9zm302.2 0c-6.9 22.2-18.8 45.1-34.9 65.9-17.4 22.6-39.6 42.8-65.2 56.4 33.6 3.7 67.5-6.8 95.6-23.8 27.3-16.6 48.1-39.6 57.3-58.6-14.8-13.6-33-27.4-52.8-39.9z',

        fist: 'M198.844 64.75c-.985 0-1.974.03-2.97.094-15.915 1.015-32.046 11.534-37.78 26.937-34.072 91.532-51.085 128.865-61.5 222.876 14.633 13.49 31.63 26.45 50.25 38.125l66.406-196.467 17.688 5.968L163.28 362.5c19.51 10.877 40.43 20.234 62 27.28l75.407-201.53 17.5 6.53-74.937 200.282c19.454 5.096 39.205 8.2 58.78 8.875L381.345 225.5l17.094 7.594-75.875 170.656c21.82-1.237 43.205-5.768 63.437-14.28 43.317-53.844 72.633-109.784 84.5-172.69 5.092-26.992-14.762-53.124-54.22-54.81l-6.155-.282-2.188-5.75c-8.45-22.388-19.75-30.093-31.5-32.47-11.75-2.376-25.267 1.535-35.468 7.376l-13.064 7.47-.906-15c-.99-16.396-10.343-29.597-24.313-35.626-13.97-6.03-33.064-5.232-54.812 9.906l-10.438 7.25-3.812-12.125c-6.517-20.766-20.007-27.985-34.78-27.97zM103.28 188.344C71.143 233.448 47.728 299.56 51.407 359.656c27.54 21.84 54.61 33.693 80.063 35.438 14.155.97 27.94-1.085 41.405-6.438-35.445-17.235-67.36-39.533-92.594-63.53l-3.343-3.157.5-4.595c5.794-54.638 13.946-91.5 25.844-129.03z',

        skull: 'M425.344 22.22c-9.027.085-18.7 5.826-24.344 19.405-11.143 26.803-31.93 59.156-58.563 93.47 10.57 8.694 19.85 18.92 27.5 30.31 35.1-26.57 68.882-46.81 98.125-56.75 44.6-15.16 12.02-69.72-35.343-35.343 26.91-27.842 11.107-51.27-7.376-51.093zm-341.22.03c-18.5.378-37.604 23.962-16.343 49.875C31.523 38.635-.802 85.48 37.095 102.813c28.085 12.844 62.54 35.66 99.062 64.343 8.125-12.5 18.207-23.61 29.78-32.937-26.782-35.743-48.44-69.835-61.78-98.47-4.515-9.69-12.22-13.66-20.03-13.5zm169.5 99.688c-67.104 0-121.31 54.21-121.31 121.312 0 44.676 24.04 83.613 59.905 104.656v56.406h18.718v-47.468c5.203 1.95 10.576 3.552 16.093 4.78v42.688h18.69v-40.03c2.614.167 5.247.25 7.905.25 2.637 0 5.25-.086 7.844-.25v40.03h18.686v-42.687c5.52-1.226 10.89-2.834 16.094-4.78v47.467h18.688V347.97c35.92-21.03 60-60.003 60-104.72 0-67.105-54.208-121.313-121.313-121.313zm-66.874 88.218c19.88 0 36 16.12 36 36s-16.12 36-36 36-36-16.12-36-36 16.12-36 36-36zm133.563 0c19.878 0 36 16.12 36 36s-16.122 36-36 36c-19.88 0-36-16.12-36-36s16.12-36 36-36zm-66.72 52.344l29.938 48.188h-59.874l29.938-48.188zm-107.28 70.563c-40.263 32.472-78.546 58.41-109.22 72.437-37.896 17.334-5.57 64.146 30.688 30.656-30.237 36.854 21.167 69.05 36.376 36.406 15.072-32.352 40.727-71.7 72.438-112.5-11.352-7.506-21.564-16.603-30.28-27zm213.156 1.718c-8.155 9.415-17.542 17.72-27.908 24.69 31.846 39.39 56.82 76.862 69.438 107.217 17.203 41.383 71.774 9.722 31.72-31.718 47.363 34.376 79.94-20.185 35.342-35.345-32.146-10.926-69.758-34.3-108.593-64.844z',

        gun: 'M208.563 24.813c-30.575 0-55.344 24.77-55.344 55.343 0 6.072 1.006 11.908 2.81 17.375l-39.28 45.626h51.063v-25.562c10.114 11.014 24.617 17.937 40.75 17.937V88.28h58.593V69.595h-58.594v-44.78zM47.03 161.843v79.563l28.032 16.375c1.528-36.73 31.968-66.217 69.063-66.217 38.065 0 69.125 31.06 69.125 69.125 0 24.73-13.126 46.498-32.75 58.718l26.813 15.656h52.843V161.845H47.03zm330.064 44.813v83.438h62.937v-83.438h-62.936zm-232.97 3.594c-27.964 0-50.436 22.472-50.436 50.438 0 11.272 3.652 21.655 9.843 30.03l-22.593 26.47c5.946 2.36 11.307 5.876 15.844 10.25l20.5-24.032c7.77 4.875 16.95 7.72 26.845 7.72 27.965 0 50.438-22.473 50.438-50.438 0-27.966-22.473-50.438-50.438-50.438zm134.72 12.094v52.062h79.562v-52.062h-79.562zm179.875 0v52.062h25.967v-52.062H458.72zM144.593 228c17.964 0 32.72 14.786 32.72 32.75s-14.755 32.72-32.72 32.72c-17.965 0-32.75-14.756-32.75-32.72S126.63 228 144.594 228zm0 18.688c-7.865 0-14.063 6.197-14.063 14.062 0 7.865 6.2 14.03 14.064 14.03s14.03-6.165 14.03-14.03c0-7.865-6.166-14.063-14.03-14.063zm-81.47 85.78c-16.628 0-29.905 13.278-29.905 29.907 0 16.63 13.276 29.906 29.905 29.906 16.63 0 29.906-13.276 29.906-29.905 0-16.63-13.276-29.906-29.905-29.906zm30.595 67.594c-5.02 4.087-10.88 7.2-17.25 9.032l34.843 36.375c-7.837 8.395-13.984 18.42-17.876 29.5H54.5v18.686h34.688c-.002.01 0 .02 0 .03l19.718.002c4.553-31.235 31.577-55.375 64.03-55.375 32.456 0 59.453 24.14 64 55.375h19.75c0-.01.003-.02.002-.032h35.125V474.97h-39.375c-11.52-32.797-42.69-56.22-79.5-56.22-17.618 0-33.94 5.345-47.438 14.53l-31.78-33.217zM172.937 457c-22.322 0-40.812 15.68-45.094 36.688H218C213.718 472.68 195.26 457 172.937 457z'
    };

    function glyphIcon(name) {
        var svg = document.createElementNS(SVG_NS, 'svg');
        var path = document.createElementNS(SVG_NS, 'path');

        svg.setAttribute('viewBox', '0 0 512 512');
        svg.setAttribute('fill', 'currentColor');

        path.setAttribute('d', GLYPHS[name] || GLYPHS.skull);
        svg.appendChild(path);

        return svg;
    }

    /** The weapon's picture, with the drawn vector standing by if it 404s. */
    function causeIcon(kill) {
        var tile = document.createElement('span');

        tile.className = 'ic';

        if (!kill.image) {
            tile.appendChild(glyphIcon(kill.glyph));
            return tile;
        }

        var img = document.createElement('img');

        img.src = 'nui://ox_inventory/web/images/' + kill.image + '.png';
        img.alt = '';

        // Some items ship no picture at all, and one or two use a .PNG
        // extension. Either way the row still has to draw something.
        img.addEventListener('error', function () {
            tile.removeChild(img);
            tile.classList.add('drawn');
            tile.appendChild(glyphIcon(kill.glyph));
        });

        tile.appendChild(img);

        return tile;
    }

    function killRow(kill, highlightMe) {
        var row = document.createElement('div');
        var kind = kill.kind === 'environment' || kill.kind === 'suicide' ? kill.kind : 'kill';
        var icons = ui.feed.style !== 'classic';
        var cls = 'kill ' + kind + (icons ? ' icons' : ' classic');

        if (kill.teamkill) cls += ' teamkill';
        if (highlightMe && kill.mine) cls += ' me';

        row.className = cls;

        // A killer half only exists when somebody else did it. Everything
        // else leads with the cause.
        //
        // The squad colour is carried by the NAME, not by a rule in front of
        // it. The old coloured tick was a second mark doing the same job, and
        // two marks per name read as scaffolding rather than information.
        if (kind === 'kill' && kill.killer) {
            var killer = person('k', kill.killer);

            if (kill.killerColor) killer.style.color = kill.killerColor;

            row.appendChild(killer);
        }

        if (icons) {
            // SELF and TK have no picture of their own, so they stay as small
            // markers beside the weapon rather than replacing it.
            if (kind === 'suicide') row.appendChild(marker('self', 'SELF'));

            row.appendChild(causeIcon(kill));

            if (kill.teamkill) row.appendChild(marker('tk', 'TK'));
        } else {
            var chip = document.createElement('span');

            chip.className = 'c';

            var label = kill.label || 'KILLED';

            if (kill.icon) label = kill.icon + ' ' + label;
            if (kind === 'suicide') label = 'SELF · ' + label;
            if (kill.teamkill) label = label + ' · TK';

            text(chip, label);
            row.appendChild(chip);
        }

        // The victim keeps the red strike-through rather than a squad colour:
        // "who died" is the fact the row exists to deliver, and it has to read
        // before any question of which squad they were in.
        row.appendChild(person('v', kill.victim));

        return row;
    }

    function pushKill(kill) {
        if (!kill || !kill.victim) return;

        // Same reason as render(): an unsaved "off" in the panel has to hold
        // even though Lua is still sending rows.
        if (!ui.feed.enabled) return;

        applyUi();

        var row = killRow(kill, ui.feed.highlightMe !== false);

        // The row's data is kept, not just its element: switching style in the
        // panel has to rebuild what is already on screen.
        var entry = { el: row, timer: null, kill: kill };

        feedEl.insertBefore(row, feedEl.firstChild);
        feed.unshift(entry);

        // A preview row carries its own very long lifetime; everything else
        // uses whatever the player set.
        var seconds = kill.test && kill.lifetime > 60
            ? kill.lifetime
            : (ui.feed.lifetime > 0 ? ui.feed.lifetime : 8);

        entry.timer = setTimeout(function () { drop(entry, false); }, seconds * 1000);

        // Oldest off the end once the stack is full. Removed outright rather
        // than faded: a row shoved off by newer kills is not expiring, and
        // the fade would read as though it were.
        var max = ui.feed.rows > 0 ? ui.feed.rows : 5;

        while (feed.length > max) drop(feed[feed.length - 1], true);
    }

    /* ── Round furniture ─────────────────────────────────────────────────
       Countdown, announcement banner, results board. Display only, outside
       the panel, because they are for everybody in the event rather than for
       whoever happens to have the panel open. */

    // NOT countEl: that name is already taken by the squad list's member
    // counter above, and a second `var countEl` in the same scope silently
    // reassigns it — the roster count and the countdown were writing into the
    // same element, which is why the number appeared in the HUD header.
    var roundCountEl = document.getElementById('roundCount');
    var sayEl = document.getElementById('say');
    var sayText = document.getElementById('sayText');
    var saySub = document.getElementById('saySub');
    var resultsEl = document.getElementById('results');
    var sayTimer = null;
    var countTimer = null;

    function say(text, sub) {
        sayText.textContent = text;
        saySub.textContent = sub || '';
        sayEl.classList.add('show');

        clearTimeout(sayTimer);
        sayTimer = setTimeout(function () { sayEl.classList.remove('show'); }, 5000);
    }

    function countdown(seconds) {
        clearInterval(countTimer);

        var left = seconds;

        function beat() {
            roundCountEl.classList.remove('beat');
            roundCountEl.classList.toggle('go', left <= 0);

            // Reflow, or the animation will not replay on the next number.
            void roundCountEl.offsetWidth;

            roundCountEl.textContent = left > 0 ? String(left) : 'GO';
            roundCountEl.classList.add('beat');

            if (left <= 0) {
                clearInterval(countTimer);
                countTimer = null;
                return;
            }

            left -= 1;
        }

        beat();
        countTimer = setInterval(beat, 1000);
    }

    /** 1st, 2nd, 3rd, 4th — because "place 3" reads like a database field. */
    function ordinal(n) {
        var tens = n % 100;

        if (tens >= 11 && tens <= 13) return n + 'th';

        return n + (['th', 'st', 'nd', 'rd'][n % 10] || 'th');
    }

    function clock(seconds) {
        var s = Math.max(0, Math.round(seconds || 0));

        return Math.floor(s / 60) + ':' + ('0' + (s % 60)).slice(-2);
    }

    /** '#c9577a' -> 'rgba(255,45,120,.22)'.

        Computed here rather than with CSS color-mix(): FiveM's CEF version is
        not something this file gets to know, and an unsupported colour
        function does not degrade — the whole declaration is dropped and the
        wash simply never appears, with nothing to explain why. */
    function tint(hex, alpha) {
        var value = String(hex || '').replace('#', '');

        if (value.length === 3) {
            value = value[0] + value[0] + value[1] + value[1] + value[2] + value[2];
        }

        if (!/^[0-9a-f]{6}$/i.test(value)) return 'rgba(201,87,122,' + alpha + ')';

        return 'rgba(' + parseInt(value.slice(0, 2), 16) +
            ',' + parseInt(value.slice(2, 4), 16) +
            ',' + parseInt(value.slice(4, 6), 16) + ',' + alpha + ')';
    }

    var resultsTimer = null;

    function hideResults() {
        resultsEl.classList.remove('show');
        clearTimeout(resultsTimer);
    }

    /* The zone bar. The server sends a snapshot on every change, including the
       seconds left in the current hold or shrink — so the countdown here is
       just the last number received, ticked down locally between messages. */

    var zoneEl = document.getElementById('zone');
    var zoneTextEl = document.getElementById('zoneText');
    var zoneOutEl = document.getElementById('zoneOut');
    var zoneTimer = null;
    var zoneState = null;

    function paintZone() {
        if (!zoneState) {
            zoneEl.classList.remove('show', 'closing');
            return;
        }

        var left = Math.max(0, zoneState.left || 0);
        var mins = Math.floor(left / 60);
        var secs = ('0' + (left % 60)).slice(-2);

        zoneEl.classList.add('show');
        zoneEl.classList.toggle('closing', !!zoneState.shrinking);

        zoneTextEl.textContent = zoneState.shrinking
            ? 'Closing · ' + mins + ':' + secs
            : 'Zone ' + zoneState.phase + '/' + zoneState.phases + ' · ' + mins + ':' + secs;
    }

    function zone(data) {
        zoneState = data && data.active ? data : null;

        clearInterval(zoneTimer);
        zoneTimer = null;

        if (!zoneState) {
            zoneOutEl.classList.remove('show');
            paintZone();
            return;
        }

        paintZone();

        // Ticked locally between server messages so the number moves every
        // second rather than every time the server happens to push.
        zoneTimer = setInterval(function () {
            if (!zoneState) return;

            zoneState.left = Math.max(0, (zoneState.left || 0) - 1);
            paintZone();
        }, 1000);
    }

    function results(data) {
        var squads = (data && data.squads) || [];
        var killers = (data && data.killers) || [];
        var you = data && data.you;
        var won = !!(you && you.won);

        var tag = document.getElementById('resultsTag');
        var win = document.getElementById('resultsWin');
        var card = document.getElementById('resultsCard');
        var top = squads[0];
        var decided = data.decided !== false;

        // A stopped round has a leader, not a winner. Saying "wins" over a
        // three-way tie is the board telling a story the match did not.
        tag.textContent = won ? 'Victory' : decided ? 'Round over' : 'Round stopped';
        resultsEl.classList.toggle('won', won);

        // The winner's colour drives the bar, the sub-line and the wash behind
        // the top of the card — one hue, used three times, rather than three.
        var winColor = (top && top.colorHex) || '#c9577a';

        card.style.setProperty('--win', winColor);
        card.style.setProperty('--win-wash', tint(winColor, .22));
        card.style.setProperty('--win-glow', tint(winColor, .55));

        win.textContent = top ? top.name : 'No winner';

        var did = [];

        if (top) {
            if (top.alive > 0) did.push(top.alive + ' left standing');
            if (top.kills > 0) did.push(top.kills + (top.kills === 1 ? ' kill' : ' kills'));
        }

        var lead = decided ? 'Wins' : 'Leading · ' + (data.standing || 0) + ' squads still standing';

        document.getElementById('winSub').textContent = top
            ? (did.length ? lead + ' · ' + did.join(' · ') : lead)
            : 'Nobody was left';

        // Your own line, and it leads with the number.
        var youEl = document.getElementById('resultsYou');

        if (you && you.place) {
            youEl.style.display = '';
            youEl.style.setProperty('--mine', you.colorHex || '#fff');
            youEl.style.setProperty('--mine-soft', tint(you.colorHex, .1));
            youEl.style.setProperty('--mine-edge', tint(you.colorHex, .38));

            document.getElementById('youPlace').textContent = ordinal(you.place);
            document.getElementById('youText').textContent =
                you.squad + ' of ' + you.of + ' · ' +
                you.kills + (you.kills === 1 ? ' kill' : ' kills');
        } else {
            youEl.style.display = 'none';
        }

        var one = document.getElementById('resultsSquads');
        var two = document.getElementById('resultsKills');

        one.innerHTML = '';
        two.innerHTML = '';

        // The same two glyphs the Squads and Admin tabs use. Icons here are
        // worth it only because they are already the language of the panel —
        // a new set invented for this one screen would just be decoration.
        var heads = resultsEl.querySelectorAll('.results-cols h3');

        if (heads[0] && !heads[0].querySelector('svg')) {
            heads[0].insertBefore(uiIcon('users', 13), heads[0].firstChild);
        }

        if (heads[1] && !heads[1].querySelector('svg')) {
            heads[1].insertBefore(uiIcon('skull', 13), heads[1].firstChild);
        }

        // Staggered, so the board reads top to bottom instead of arriving all
        // at once — the difference between a results screen and a table.
        function stagger(li, index) {
            li.style.animationDelay = (0.34 + index * 0.07) + 's';
        }

        squads.forEach(function (squad, index) {
            var li = el('li', null, one);
            var name = el('span', null, li);

            name.textContent = squad.name;
            name.style.color = squad.colorHex || '';

            // Both facts, not one or the other: how many are left AND what
            // they took down is the whole picture of how a squad did.
            var bits = [];

            if (squad.alive > 0) bits.push(squad.alive + ' left');
            if (squad.kills > 0) bits.push(squad.kills + 'k');

            el('em', null, li).textContent = bits.length ? bits.join(' · ') : 'wiped';

            stagger(li, index);
        });

        // Three names all on zero is not a leaderboard, it is a list of people
        // who were present.
        var scored = killers.filter(function (person) { return person.kills > 0; });
        var best = scored.length ? scored[0].kills : 0;

        if (!scored.length) {
            var none = el('li', 'none', two);

            el('span', null, none).textContent = 'No kills recorded';
            stagger(none, 0);
        }

        scored.forEach(function (person, index) {
            var li = el('li', null, two);
            var name = el('span', null, li);

            name.textContent = person.name;
            name.style.color = person.colorHex || '';

            el('em', null, li).textContent = person.kills;

            // A bar behind the row, proportional to the leader. Turns three
            // numbers into a shape you read without counting.
            var bar = el('i', 'kbar', li);

            bar.style.width = Math.round((person.kills / best) * 100) + '%';
            bar.style.background = tint(person.colorHex, .22);

            stagger(li, index);
        });

        document.getElementById('resultsFoot').textContent =
            clock(data.duration) + ' · ' + (data.eliminated || 0) + ' eliminated · ' +
            (data.field || squads.length) + ' squads';

        resultsEl.classList.add('show');

        clearTimeout(resultsTimer);
        resultsTimer = setTimeout(hideResults, 20000);
    }

    /* ── Layout panel ────────────────────────────────────────────────────
       The controls are generated from this schema, so adding a setting is
       one line here rather than a block of markup, a listener and a getter.

       Everything is applied live and locally — a slider moves the HUD with
       no round trip. Nothing is written until Save; Cancel simply asks Lua
       for the stored settings again, which puts it all back. */

    /* Panel icons. A separate set from the kill feed's: this is interface
       chrome, so it is 16px outline in one weight — Lucide's geometry, drawn
       inline. The feed's filled silhouettes belong to the world layer and
       would be far too loud in a form. */
    var UI_ICONS = {
        layout:    ['M4 3h16a1 1 0 0 1 1 1v16a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1z', 'M3 9h18', 'M9 21V9'],
        users:     ['M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2', 'M13 7a4 4 0 1 1-8 0 4 4 0 0 1 8 0',
                    'M22 21v-2a4 4 0 0 0-3-3.87', 'M16 3.13a4 4 0 0 1 0 7.75'],
        skull:     ['M12 2a8 8 0 0 0-8 8c0 2.4 1 4.5 2.6 6V19a2 2 0 0 0 2 2h6.8a2 2 0 0 0 2-2v-3A8 8 0 0 0 12 2z',
                    'M10.5 11a1.5 1.5 0 1 1-3 0 1.5 1.5 0 0 1 3 0', 'M16.5 11a1.5 1.5 0 1 1-3 0 1.5 1.5 0 0 1 3 0',
                    'M10 17v4', 'M14 17v4'],
        eye:       ['M2 12s3.6-7 10-7 10 7 10 7-3.6 7-10 7-10-7-10-7z', 'M15 12a3 3 0 1 1-6 0 3 3 0 0 1 6 0'],
        alignH:    ['M4 3v18', 'M20 3v18', 'M9 8h6a1 1 0 0 1 1 1v6a1 1 0 0 1-1 1H9a1 1 0 0 1-1-1V9a1 1 0 0 1 1-1z'],
        moveV:     ['M12 3v18', 'M8 7l4-4 4 4', 'M8 17l4 4 4-4'],
        moveH:     ['M3 12h18', 'M7 8l-4 4 4 4', 'M17 8l4 4-4 4'],
        maximize:  ['M15 3h6v6', 'M9 21H3v-6', 'M21 3l-7 7', 'M3 21l7-7'],
        heart:     ['M20.4 4.6a5.4 5.4 0 0 0-7.6 0L12 5.4l-.8-.8a5.4 5.4 0 1 0-7.6 7.6l.8.8 7.6 7.6 7.6-7.6.8-.8a5.4 5.4 0 0 0 0-7.6z',
                    'M3.4 12.6h3.9l1.4-2.9 2.2 5.7 1.6-3.6h4.1'],
        userCheck: ['M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2', 'M13 7a4 4 0 1 1-8 0 4 4 0 0 1 8 0', 'M16 11l2 2 4-4'],
        layoutList:['M4 4h5a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1z',
                    'M4 14h5a1 1 0 0 1 1 1v4a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1v-4a1 1 0 0 1 1-1z',
                    'M14 5h7', 'M14 10h7', 'M14 15h7', 'M14 20h7'],
        box:       ['M21 8l-9-5-9 5v8l9 5 9-5z', 'M3 8l9 5 9-5', 'M12 13v8'],
        crosshair: ['M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0', 'M22 12h-4', 'M6 12H2', 'M12 6V2', 'M12 22v-4'],
        list:      ['M8 6h13', 'M8 12h13', 'M8 18h13', 'M3 6h.01', 'M3 12h.01', 'M3 18h.01'],
        timer:     ['M10 2h4', 'M12 14l3-3', 'M20 14a8 8 0 1 1-16 0 8 8 0 0 1 16 0'],
        star:      ['M12 3.5l2.4 5.4 5.6.6-4.2 3.9 1.2 5.9-5-2.9-5 2.9 1.2-5.9L4 9.5l5.6-.6z'],
        rotate:    ['M3 12a9 9 0 1 0 2.6-6.4L3 8', 'M3 3v5h5'],
        check:     ['M20 6L9 17l-5-5'],
        info:      ['M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0', 'M12 16v-4', 'M12 8h.01']
    };

    function uiIcon(name, size) {
        var svg = document.createElementNS(SVG_NS, 'svg');
        var paths = UI_ICONS[name] || UI_ICONS.info;
        var px = (size || 16) + '';

        svg.setAttribute('viewBox', '0 0 24 24');
        svg.setAttribute('width', px);
        svg.setAttribute('height', px);
        svg.setAttribute('fill', 'none');
        svg.setAttribute('stroke', 'currentColor');
        svg.setAttribute('stroke-width', '1.5');
        svg.setAttribute('stroke-linecap', 'round');
        svg.setAttribute('stroke-linejoin', 'round');

        for (var i = 0; i < paths.length; i++) {
            var path = document.createElementNS(SVG_NS, 'path');

            path.setAttribute('d', paths[i]);
            svg.appendChild(path);
        }

        return svg;
    }

    /* Rows are grouped, and a hairline is drawn only BETWEEN groups — a rule
       under every row turns a short form into a table. `master` is the row
       that governs everything below it. */
    var SCHEMA = [
        {
            key: 'hud',
            name: 'Squad list',
            icon: 'users',
            master: { key: 'enabled', label: 'Show the squad list', icon: 'eye' },
            groups: [
                [
                    { key: 'side', label: 'Side', icon: 'alignH', type: 'choice',
                      options: [{ value: 'left', label: 'Left' }, { value: 'right', label: 'Right' }] },
                    // 8-92 rather than 0-92: the block is centred on this value
                    // now, so 0 would hang half of it off the top of the screen.
                    { key: 'top', label: 'Height', icon: 'moveV', type: 'range', min: 8, max: 92, step: 1, unit: '%',
                      hint: '50% is the middle of the screen' },
                    { key: 'edge', label: 'Inset', icon: 'moveH', type: 'range', min: 0, max: 40, step: 1, unit: '%',
                      hint: 'Pushes it in from that side, past your other HUDs' },
                    { key: 'scale', label: 'Size', icon: 'maximize', type: 'range', min: 0.6, max: 1.8, step: 0.05, unit: '×' }
                ],
                [
                    { key: 'showHealth', label: 'Health bars', icon: 'heart', type: 'switch' },
                    { key: 'showInLobby', label: 'Show before kitting', icon: 'userCheck', type: 'switch',
                      hint: 'Keep the list up while the squad is still filling' }
                ]
            ]
        },
        {
            key: 'feed',
            name: 'Kill feed',
            icon: 'skull',
            master: { key: 'enabled', label: 'Show the kill feed', icon: 'eye' },
            groups: [
                [
                    { key: 'style', label: 'Style', icon: 'layoutList', type: 'choice',
                      options: [{ value: 'icons', label: 'Icons' }, { value: 'classic', label: 'Classic' }],
                      hint: 'Weapon pictures, or the plain text chip' }
                ],
                [
                    { key: 'side', label: 'Side', icon: 'alignH', type: 'choice',
                      options: [{ value: 'left', label: 'Left' }, { value: 'right', label: 'Right' }] },
                    { key: 'top', label: 'Height', icon: 'moveV', type: 'range', min: 8, max: 92, step: 1, unit: '%',
                      hint: '50% is the middle of the screen' },
                    { key: 'edge', label: 'Inset', icon: 'moveH', type: 'range', min: 0, max: 40, step: 1, unit: '%',
                      hint: 'Pushes it in from that side, past your other HUDs' },
                    { key: 'scale', label: 'Size', icon: 'maximize', type: 'range', min: 0.6, max: 1.8, step: 0.05, unit: '×' }
                ],
                [
                    { key: 'rows', label: 'Rows on screen', icon: 'list', type: 'range', min: 1, max: 10, step: 1, unit: '' },
                    { key: 'lifetime', label: 'Row lifetime', icon: 'timer', type: 'range', min: 2, max: 30, step: 1, unit: 's' },
                    { key: 'highlightMe', label: 'Highlight my kills', icon: 'star', type: 'switch' }
                ]
            ]
        }
    ];

    var settingsEl = document.getElementById('settings');
    var sheetEl = settingsEl.querySelector('.sheet');
    var groupsEl = document.getElementById('settingsGroups');
    var subtabsEl = document.getElementById('subtabs');
    var tabsEl = document.getElementById('tabs');
    var tabLineEl = document.getElementById('tabLine');
    var escVerbEl = document.getElementById('escVerb');
    var scrollEl = document.getElementById('sheetBody');
    var subEl = settingsEl.querySelector('.head-sub');
    var subIndicator = null;
    var built = false;
    var groups = {};   // [groupKey] = { el, tab, controls: [refresh()] }
    var activeTab = SCHEMA[0].key;

    function resourceName() {
        return window.GetParentResourceName ? window.GetParentResourceName() : 'lofi_event';
    }

    function post(name, data, done) {
        fetch('https://' + resourceName() + '/' + name, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json; charset=UTF-8' },
            body: JSON.stringify(data || {})
        })
            .then(function (response) { return response.json(); })
            .then(function (body) { if (done) done(body); })
            .catch(function () { /* offline in a browser tab; nothing to do */ });
    }

    function el(tag, cls, parent) {
        var node = document.createElement(tag);

        if (cls) node.className = cls;
        if (parent) parent.appendChild(node);

        return node;
    }

    /** Slider handle diameter, and the CSS has to agree with it. */
    var THUMB = 14;

    /* One tooltip for the whole panel, parented to the sheet. A tooltip that
       lives inside the row is clipped away by .sheet-body's scrolling — which
       hid it completely for whichever row happened to be at the top. */

    var tipEl = document.getElementById('tip');

    function showTip(anchor, text) {
        var sheet = sheetEl.getBoundingClientRect();
        var mark = anchor.getBoundingClientRect();

        tipEl.textContent = text;
        tipEl.classList.add('show');

        var width = tipEl.offsetWidth;
        var height = tipEl.offsetHeight;

        // Centred on the icon, then pulled back inside the sheet if that would
        // hang it off either edge.
        var left = (mark.left - sheet.left) + mark.width / 2 - width / 2;

        left = Math.max(8, Math.min(sheet.width - width - 8, left));

        // Above by default, below when there is no room — the first row on
        // screen has nothing above it.
        var above = (mark.top - sheet.top) - height - 8;

        tipEl.style.left = left + 'px';
        tipEl.style.top = (above >= 8 ? above : (mark.bottom - sheet.top) + 8) + 'px';
    }

    function hideTip() {
        tipEl.classList.remove('show');
    }

    /** Rounded for display only — 1.15 as a size, 30 as a percentage. */
    function shown(control, value) {
        if (control.step && control.step < 1) return (Math.round(value * 100) / 100).toFixed(2);
        return String(Math.round(value));
    }

    /** Anything that changes a value goes through here, so the dirty flag and
        the live preview can never drift apart. */
    function touched(group, control) {
        applyUi();
        markDirty();

        // The health bars and the lobby rule are read at paint time, so the
        // roster has to be drawn again to show the change.
        if (group.key === 'hud') repaint();

        // Rows already on screen were built in the other style, so switching
        // has to redraw them — otherwise it only shows on the next kill.
        if (control && control.key === 'style') restyleFeed();

        // Fewer rows than are on screen: drop the overflow as it happens, so
        // the slider shows the real result rather than the next kill's.
        if (group.key === 'feed' && control && control.key === 'rows') {
            while (feed.length > ui.feed.rows) drop(feed[feed.length - 1], true);
        }
    }

    function buildControl(group, control, into) {
        var row = el('div', 'ctl', into);
        var state = ui[group.key];

        el('span', 'ctl-ic', row).appendChild(uiIcon(control.icon, 16));

        var label = el('span', 'ctl-label', row);

        // The text is its OWN element, not a bare text node: a row is a fixed
        // 44px, and a raw text node in a flex container cannot be told to
        // ellipsis — "Show before kitting" wrapped to two lines and pushed the
        // row out of its height.
        el('span', 'ctl-text', label).textContent = control.label;

        // One line, on hover, only where a label genuinely leaves a question
        // open. Not a caption under every row.
        if (control.hint) {
            var help = el('span', 'help', label);

            help.appendChild(uiIcon('info', 12));

            help.addEventListener('mouseenter', function () { showTip(help, control.hint); });
            help.addEventListener('mouseleave', hideTip);
        }

        var field = el('div', 'ctl-field', row);

        if (control.type === 'switch') {
            var sw = el('button', 'sw', field);

            sw.type = 'button';
            sw.setAttribute('aria-label', control.label);
            el('i', null, sw);

            sw.addEventListener('click', function () {
                state[control.key] = !state[control.key];
                sw.classList.toggle('on', !!state[control.key]);
                touched(group, control);
            });

            // Empty, but present: it holds the right-hand column so every row
            // in the panel lines up whatever control it carries.
            el('span', 'ctl-value', row);

            return function () { sw.classList.toggle('on', !!state[control.key]); };
        }

        if (control.type === 'choice') {
            var seg = el('div', 'seg', field);
            var indicator = el('span', 'seg-ind', seg);
            var buttons = [];

            control.options.forEach(function (option) {
                var button = el('button', null, seg);

                button.type = 'button';
                button.textContent = option.label;
                buttons.push({ button: button, value: option.value });

                button.addEventListener('click', function () {
                    if (state[control.key] === option.value) return;

                    state[control.key] = option.value;
                    paintSeg();
                    touched(group, control);
                });
            });

            /** The indicator is one element sliding behind the labels. */
            function paintSeg() {
                for (var i = 0; i < buttons.length; i++) {
                    var on = state[control.key] === buttons[i].value;

                    buttons[i].button.classList.toggle('on', on);

                    if (on) {
                        indicator.style.width = buttons[i].button.offsetWidth + 'px';
                        indicator.style.transform = 'translateX(' + (buttons[i].button.offsetLeft - 3) + 'px)';
                    }
                }
            }

            el('span', 'ctl-value', row);

            return paintSeg;
        }

        /* The track, the fill and the knob are all drawn HERE, and the real
           <input> sits invisible on top of them purely to be dragged and to
           carry keyboard focus.

           The native thumb and a CSS gradient are two different systems
           positioning two different things, and they drifted apart — the fill
           ended nowhere near the handle. Now one expression places both, so
           they cannot disagree by construction. */
        var slider = el('div', 'slider', field);
        var track = el('span', 'slider-track', slider);
        var fill = el('i', 'slider-fill', track);
        var knob = el('span', 'slider-knob', slider);
        var input = el('input', null, slider);
        var value = el('span', 'ctl-value', row);

        input.type = 'range';
        input.min = control.min;
        input.max = control.max;
        input.step = control.step;
        input.setAttribute('aria-label', control.label);

        function paintInput() {
            var current = state[control.key];
            var span = control.max - control.min;
            var pct = span > 0 ? (current - control.min) / span : 0;

            pct = Math.max(0, Math.min(1, pct));

            // The knob's centre travels from half its width to the track width
            // minus half — never to the very edges — so the fill has to stop
            // at exactly the same place. Same string, both elements.
            var at = 'calc(' + pct + ' * (100% - ' + THUMB + 'px) + ' + (THUMB / 2) + 'px)';

            fill.style.width = at;
            knob.style.left = at;

            value.textContent = shown(control, current) + control.unit;
        }

        input.addEventListener('input', function () {
            state[control.key] = parseFloat(input.value);
            paintInput();
            touched(group, control);
        });

        // Shift+arrow for a fifth of a step. A range input gives arrows for
        // free but only ever at the coarse step.
        input.addEventListener('keydown', function (event) {
            if (!event.shiftKey) return;

            var direction = event.key === 'ArrowRight' || event.key === 'ArrowUp' ? 1
                : event.key === 'ArrowLeft' || event.key === 'ArrowDown' ? -1
                : 0;

            if (!direction) return;

            event.preventDefault();

            var fine = control.step / 5;
            var next = Math.max(control.min, Math.min(control.max, state[control.key] + fine * direction));

            state[control.key] = Math.round(next * 1000) / 1000;
            input.value = state[control.key];

            paintInput();
            touched(group, control);
        });

        return paintInput;
    }

    function refreshGroup(key) {
        var group = groups[key];

        if (!group) return;

        var active = key === activeTab;

        group.el.classList.toggle('off', !ui[key].enabled);
        group.el.classList.toggle('active', active);
        group.tab.classList.toggle('on', active);

        for (var i = 0; i < group.controls.length; i++) group.controls[i]();

        if (active && subIndicator) {
            subIndicator.style.width = group.tab.offsetWidth + 'px';
            subIndicator.style.transform = 'translateX(' + (group.tab.offsetLeft - 3) + 'px)';
        }
    }

    function showTab(key) {
        activeTab = key;
        refreshAll();
    }

    /* ── Views ───────────────────────────────────────────────────────────
       One panel, three destinations. Squads and My squad are server state
       and are re-fetched every time they are shown; Settings is local and
       needs no round trip. */

    /* Admin is NOT here. It lives in its own window, opened with /eventadmin —
       it had outgrown sharing a panel with this one, and the two are used at
       completely different moments by completely different people. */
    var VIEWS = [
        { key: 'squads', name: 'Squads', icon: 'users', el: 'viewSquads' },
        { key: 'squad', name: 'My squad', icon: 'userCheck', el: 'viewSquad' },
        { key: 'gunsmith', name: 'Gunsmith', icon: 'crosshair', el: 'viewGunsmith' },
        { key: 'settings', name: 'Settings', icon: 'layout', el: 'viewSettings' }
    ];

    var view = 'squads';
    var viewTabs = {};
    var hub = null;      // last state from the server

    function slideTabLine(tab) {
        tabLineEl.style.width = tab.offsetWidth + 'px';
        tabLineEl.style.transform = 'translateX(' + tab.offsetLeft + 'px)';
    }

    function paintTabs() {
        sheetEl.setAttribute('data-view', view);
        escVerbEl.textContent = view === 'settings' ? 'cancel' : 'close';

        // The subtitle follows the tab. The panel stopped being only a HUD
        // layout screen the moment it grew three more destinations.
        VIEWS.forEach(function (entry) {
            if (entry.key === view) subEl.textContent = entry.key === 'settings' ? 'HUD layout' : entry.name;
        });

        VIEWS.forEach(function (entry) {
            var tab = viewTabs[entry.key];

            if (!tab) return;

            var on = entry.key === view;

            tab.classList.toggle('on', on);
            document.getElementById(entry.el).classList.toggle('active', on);

            if (on) slideTabLine(tab);
        });
    }

    /** My squad only exists while you are in one — the two swap places, since
        the server sends no squad list to somebody already in a squad.

        Demo mode is the exception: it invents both so both can be looked at. */
    function tabsVisible() {
        var inSquad = !!(hub && hub.squad);
        var demo = !!(hub && hub.demo);

        settingsEl.classList.toggle('demo', demo);

        viewTabs.squad.style.display = inSquad ? '' : 'none';
        viewTabs.squad.classList.toggle('live', inSquad);
        viewTabs.squads.style.display = inSquad && !demo ? 'none' : '';

        var gsOn = inSquad && !!hub.squad.gunsmith;

        if (viewTabs.gunsmith) viewTabs.gunsmith.style.display = gsOn ? '' : 'none';
        if (view === 'gunsmith' && !gsOn) view = inSquad ? 'squad' : 'squads';

        if (demo) return;

        if (view === 'squad' && !inSquad) view = 'squads';
        if (view === 'squads' && inSquad) view = 'squad';
    }

    function showView(key) {
        view = key;
        paintTabs();
        hideTip();

        // Each tab starts at the top. Carrying the scroll across from a long
        // tab leaves a short one apparently blank.
        scrollEl.scrollTop = 0;

        // The demo roster and demo feed rows belong to the Settings tab, not
        // to the panel: reaching Settings by clicking the tab has to raise
        // them just as opening straight onto it does.
        post('uiPreview', { on: key === 'settings' });

        if (key === 'settings') {
            // Everything in Settings that is positioned by measurement — the
            // segmented pills, the slider fills — reads zero while the view is
            // display:none. paintTabs has only just made it visible, so the
            // measuring has to wait for the next frame or the pills come out
            // zero-width and their active label goes dark on dark.
            requestAnimationFrame(refreshAll);
            return;
        }

        if (key === 'gunsmith') loadGunsmith();

        refreshHub();
    }

    /* ── Dirty state ─────────────────────────────────────────────────────
       A snapshot is taken when the panel opens. SAVE stays subdued and the
       header dot stays hidden until the draft actually differs from it, so
       the panel never claims there is something to save when there is not. */

    var baseline = null;

    function snapshot() {
        return JSON.stringify([ui.hud, ui.feed]);
    }

    function markDirty() {
        settingsEl.classList.toggle('dirty', baseline !== null && snapshot() !== baseline);
    }

    function refreshAll() {
        for (var key in groups) {
            if (Object.prototype.hasOwnProperty.call(groups, key)) refreshGroup(key);
        }
    }

    /** Redraw the roster with the current settings, without waiting for a push. */
    var lastSquad = null;

    function repaint() {
        if (lastSquad) render(lastSquad);
    }

    function buildPanel() {
        built = true;

        // Top level: the three destinations.
        VIEWS.forEach(function (entry) {
            var tab = el('button', null, tabsEl);

            tab.type = 'button';
            tab.appendChild(uiIcon(entry.icon, 16));
            tab.appendChild(document.createTextNode(entry.name));

            // Only My squad has a state worth a dot — the other two are always
            // there, and a permanently grey dot is just noise.
            if (entry.key === 'squad') el('span', 'state', tab);

            tab.addEventListener('click', function () { showView(entry.key); });

            viewTabs[entry.key] = tab;
        });

        // Inside Settings: which HUD. A choice within one view, not two more
        // top-level destinations.
        var seg = el('div', 'seg', subtabsEl);

        subIndicator = el('span', 'seg-ind', seg);

        SCHEMA.forEach(function (group) {
            var tab = el('button', null, seg);

            tab.type = 'button';
            tab.textContent = group.name;

            tab.addEventListener('click', function () { showTab(group.key); });

            var section = el('section', 'group', groupsEl);
            var refreshers = [];

            // The master row, then everything it governs. Both are ordinary
            // rows — the switch that turns the HUD off is the same component
            // as the one that turns its health bars off.
            var masterSet = el('div', 'grp', section);
            var master = group.master;

            refreshers.push(buildControl(group, {
                key: master.key,
                label: master.label,
                icon: master.icon,
                type: 'switch'
            }, masterSet));

            var deps = el('div', 'deps', section);

            group.groups.forEach(function (rows) {
                var set = el('div', 'grp', deps);

                rows.forEach(function (control) {
                    refreshers.push(buildControl(group, control, set));
                });
            });

            groups[group.key] = { el: section, tab: tab, controls: refreshers };
        });
    }

    /* ── Modal and toast ─────────────────────────────────────────────────
       Both live inside the sheet. A confirmation that opens a second window
       can be lost behind the first; one that is part of the panel cannot. */

    var modalEl = document.getElementById('modal');
    var modalTitle = document.getElementById('modalTitle');
    var modalText = document.getElementById('modalText');
    var modalFields = document.getElementById('modalFields');
    var modalYes = document.getElementById('modalYes');
    var modalNo = document.getElementById('modalNo');
    var toastEl = document.getElementById('toast');

    var adminModal = document.getElementById('adminModal');
    var adminModalTitle = document.getElementById('adminModalTitle');
    var adminModalText = document.getElementById('adminModalText');
    var adminModalFields = document.getElementById('adminModalFields');
    var adminModalYes = document.getElementById('adminModalYes');
    var adminModalNo = document.getElementById('adminModalNo');
    var adminToastEl = document.getElementById('adminToast');

    var toastTimer = null;
    var modalDone = null;

    /* Each panel owns its own modal and toast, because each is positioned
       inside its own sheet — the event panel's would be invisible while the
       admin window is the one on screen. This picks whichever is open. */
    function onAdmin() {
        return !document.getElementById('adminpanel').classList.contains('hidden');
    }

    /* NOT called `box`: ask() declares a `var box` inside an if-block for its
       pick list, and `var` is function-scoped — it hoists to the top of ask()
       as undefined and shadows this for the whole body, including the call on
       the first line. `box is not a function`, with nothing at the call site
       to suggest why. */
    function activeBox() {
        if (onAdmin()) {
            return { el: adminModal, title: adminModalTitle, text: adminModalText,
                fields: adminModalFields, yes: adminModalYes };
        }

        return { el: modalEl, title: modalTitle, text: modalText,
            fields: modalFields, yes: modalYes };
    }

    function toast(message, bad) {
        if (!message) return;

        var node = onAdmin() ? adminToastEl : toastEl;

        node.textContent = message;
        node.classList.toggle('bad', !!bad);
        node.classList.add('show');

        clearTimeout(toastTimer);
        toastTimer = setTimeout(function () {
            toastEl.classList.remove('show');
            adminToastEl.classList.remove('show');
        }, 3200);
    }

    function closeModal() {
        modalEl.classList.remove('open');
        adminModal.classList.remove('open');
        modalFields.innerHTML = '';
        adminModalFields.innerHTML = '';
        modalDone = null;
    }

    /**
     * @param spec {title, text, confirm, danger, fields:[{key,label,type,value,max,min}]}
     * @param done called with a map of field values, or not at all if cancelled
     */
    function ask(spec, done) {
        var m = activeBox();
        var modalEl = m.el;
        var modalTitle = m.title;
        var modalText = m.text;
        var modalFields = m.fields;
        var modalYes = m.yes;

        modalTitle.textContent = spec.title;
        modalText.textContent = spec.text || '';
        modalText.style.display = spec.text ? '' : 'none';
        modalFields.innerHTML = '';
        modalEl.classList.toggle('wide', !!spec.wide);

        // Custom content (hub.js): the kit consent card, the invite picker.
        if (spec.node) modalFields.appendChild(spec.node);

        // A pick list resolves on click, before the confirm button is ever
        // reached — choosing a name IS the answer. The fields below it stay,
        // as the way to name somebody the list does not know about.
        if (spec.list) {
            var picks = el('div', 'picklist', modalFields);

            if (!spec.list.length) {
                el('p', 'pick-empty', picks).textContent = spec.emptyText || 'Nothing to show.';
            }

            spec.list.forEach(function (item) {
                var pick = el('button', 'pick', picks);

                pick.type = 'button';
                el('span', 'pick-name', pick).textContent = item.label;
                el('span', 'pick-sub', pick).textContent = item.sub || '';

                pick.addEventListener('click', function () {
                    closeModal();
                    spec.onPick(item.value);
                });
            });
        }

        var inputs = [];

        (spec.fields || []).forEach(function (field) {
            var wrap = el('div', 'field', modalFields);

            el('label', null, wrap).textContent = field.label;

            var input = el('input', null, wrap);

            input.type = field.type || 'text';
            if (field.value !== undefined) input.value = field.value;
            if (field.max !== undefined) input.max = field.max;
            if (field.min !== undefined) input.min = field.min;
            if (field.maxlength) input.maxLength = field.maxlength;
            if (field.placeholder) input.placeholder = field.placeholder;

            inputs.push({ key: field.key, input: input, type: field.type });
        });

        modalYes.textContent = spec.confirm || 'Confirm';
        modalYes.classList.toggle('danger', !!spec.danger);
        modalYes.classList.toggle('primary', !spec.danger);

        modalDone = function () {
            var out = {};

            for (var i = 0; i < inputs.length; i++) {
                var raw = inputs[i].input.value;

                out[inputs[i].key] = inputs[i].type === 'number' ? parseFloat(raw) : raw;
            }

            closeModal();
            done(out);
        };

        modalEl.classList.add('open');

        if (inputs.length) setTimeout(function () { inputs[0].input.focus(); }, 30);
    }

    modalYes.addEventListener('click', function () { if (modalDone) modalDone(); });
    modalNo.addEventListener('click', closeModal);
    adminModalYes.addEventListener('click', function () { if (modalDone) modalDone(); });
    adminModalNo.addEventListener('click', closeModal);

    /* ── Hub state ───────────────────────────────────────────────────────
       Every action goes out as {action, args} and comes back as the same
       {ok, message} the ox_lib menus used, so the server contract has not
       moved an inch — only what draws it. */

    var squadsEl = document.getElementById('viewSquads');
    var squadEl = document.getElementById('viewSquad');

    function act(action, args, done) {
        post('hubAction', { action: action, args: args || [] }, function (result) {
            if (result && result.message) toast(result.message, !result.ok);
            if (done) done(result);

            refreshHub();
        });
    }

    /* ── Gunsmith ────────────────────────────────────────────────────────
       Pick-10 pistol builder. The concept: the weapon sits in the middle, every
       slot is a socket on a dashed leader line, and the attachments wait in a
       tray underneath. Drag one onto its socket to fit it, drag it off the
       weapon to remove it (a plain click on a tile does the same).

       The server owns every rule (slots, costs, the budget, the lock) and is
       the only thing that hands out the pistol; this only draws the menu and
       sends back one item per slot. It is NOT part of the two-second poll: it
       loads when the tab opens and redraws when you act, so nothing moves under
       the cursor. */

    var gunEl = document.getElementById('viewGunsmith');
    var gun = null;          // last reply from the server
    var gunDraft = {};       // slot key -> chosen item (not yet equipped)
    var gunBusy = false;
    var gunSnap = null;      // item that was just fitted (plays the snap animation)
    var gunDrag = null;      // drag in progress
    var gunBound = false;
    var gunMoved = false;    // true right after a real drag, so its trailing click is ignored

    // Where each slot's leader line starts on the weapon and where its socket
    // sits, in % of the weapon box: [pointX, pointY, socketX, socketY].
    var GS_LAYOUT = {
        muzzle: [82, 22, 112, 6],
        sight:  [46, 12, 26, -10],
        under:  [64, 48, 114, 64],
        mag:    [32, 80, 2, 108],
        camo:   [56, 58, 70, 116]
    };
    var GS_SPARE = [[50, 50, 50, 120], [50, 50, 50, -14], [50, 50, -12, 50], [50, 50, 112, 30]];

    /** An empty Lua table comes over as [] (an array). Named properties on an array vanish in
        JSON.stringify, which is what made every build arrive empty. Always work on a plain object. */
    function gunPlain(src) {
        var out = {};

        if (src && !Array.isArray(src)) {
            Object.keys(src).forEach(function (k) { out[k] = src[k]; });
        }

        return out;
    }

    function gunImg(name) {
        return (window.FS_IMG_BASE || 'nui://ox_inventory/web/images/') + name;
    }

    function gunSlotOf(item) {
        for (var i = 0; i < gun.slots.length; i++) {
            for (var j = 0; j < gun.slots[i].options.length; j++) {
                if (gun.slots[i].options[j].item === item) return { slot: gun.slots[i], opt: gun.slots[i].options[j] };
            }
        }
        return null;
    }

    function gunOption(slot, item) {
        for (var i = 0; i < slot.options.length; i++) if (slot.options[i].item === item) return slot.options[i];
        return null;
    }

    function gunUsed(draft) {
        var used = 0;

        gun.slots.forEach(function (slot) {
            var opt = draft[slot.key] ? gunOption(slot, draft[slot.key]) : null;
            if (opt) used += opt.cost;
        });

        return used;
    }

    function gunSame(a, b) {
        return gun.slots.every(function (slot) { return (a[slot.key] || null) === (b[slot.key] || null); });
    }

    /** Fit or remove one attachment. One per slot; refused when it would pass the budget. */
    function gunSet(item, fit) {
        var hit = gunSlotOf(item);

        if (!hit || gun.locked || gunBusy) return;

        if (fit) {
            var current = gunDraft[hit.slot.key] ? gunOption(hit.slot, gunDraft[hit.slot.key]) : null;
            var next = gunUsed(gunDraft) - (current ? current.cost : 0) + hit.opt.cost;

            if (next > gun.budget) {
                toast('Not enough points left for that.', true);
                return;
            }

            gunDraft[hit.slot.key] = item;
            gunSnap = item;
        } else if (gunDraft[hit.slot.key] === item) {
            delete gunDraft[hit.slot.key];
            gunSnap = null;
        }

        renderGunsmith();
    }

    function loadGunsmith() {
        post('hubAction', { action: 'gunsmith', args: [] }, function (res) {
            if (!res || !res.ok) {
                gun = null;
                gunEl.textContent = '';
                el('p', 'note', gunEl).textContent = (res && res.message) || 'The gunsmith is not available.';
                return;
            }

            gun = res;
            res.build = gunPlain(res.build);
            gun = res;
            gunDraft = gunPlain(res.build);
            gunSnap = null;
            renderGunsmith();
        });
    }

    function gunVisual(parent, opt) {
        if (opt.img) {
            var img = el('img', null, parent);

            img.src = gunImg(opt.img);
            img.alt = '';
            img.draggable = false;
            return img;
        }

        var sw = el('span', 'gs-sw', parent);

        sw.style.background = opt.swatch || '#6b6b6b';
        return sw;
    }

    function renderGunsmith() {
        if (!gun) return;

        var used = gunUsed(gunDraft);
        var locked = !!gun.locked;
        var dirty = !gunSame(gunDraft, gun.build || {});

        gunEl.textContent = '';

        var root = el('div', 'gs', gunEl);

        // Top bar: what you are building, and the Pick-N meter.
        var top = el('div', 'gs-top', root);
        var title = el('div', 'gs-name', top);

        el('small', null, title).textContent = 'Gunsmith // Pistol';
        el('b', null, title).textContent = gun.weapon;

        var meter = el('div', 'gs-meter', top);

        el('span', 'gs-pick', meter).textContent = 'PICK ' + gun.budget;

        var pips = el('span', 'gs-pips', meter);

        for (var p = 0; p < gun.budget; p++) el('i', p < used ? 'on' : '', pips);

        el('b', null, meter).textContent = used + ' / ' + gun.budget;

        if (locked) el('p', 'gs-note warn', root).textContent = gun.locked;
        else if (!gun.has) el('p', 'gs-note', root).textContent = 'You have no pistol yet. Build it below, then press Equip.';

        // Stage: the weapon, a socket per slot, a dashed line from each to its spot on the gun.
        var stage = el('div', 'gs-stage', root);
        var box = el('div', 'gs-gun', stage);
        var weapon = el('img', 'gs-weapon', box);

        // A 100 px inventory icon blown up to 300 px is blurry, so the weapon has a pre-upscaled
        // copy in web/img (gs_<name>.webp). Anything without one falls back to the inventory icon.
        var gunFile = gun.image || 'WEAPON_PISTOL_MK2.png';

        weapon.onerror = function () { weapon.onerror = null; weapon.src = gunImg(gunFile); };
        weapon.src = 'img/gs_' + gunFile.replace(/\.png$/i, '') + '.webp';
        weapon.alt = gun.weapon;
        weapon.draggable = false;

        var layout = gun.slots.map(function (slot, i) { return GS_LAYOUT[slot.key] || GS_SPARE[i % GS_SPARE.length]; });
        var svg = document.createElementNS(SVG_NS, 'svg');

        svg.setAttribute('class', 'gs-lines');
        svg.setAttribute('viewBox', '0 0 100 100');
        svg.setAttribute('preserveAspectRatio', 'none');
        svg.setAttribute('aria-hidden', 'true');
        box.appendChild(svg);

        layout.forEach(function (pt) {
            var line = document.createElementNS(SVG_NS, 'line');

            line.setAttribute('x1', pt[0]); line.setAttribute('y1', pt[1]);
            line.setAttribute('x2', pt[2]); line.setAttribute('y2', pt[3]);
            svg.appendChild(line);

            var dot = document.createElementNS(SVG_NS, 'rect');

            dot.setAttribute('x', pt[0] - 1); dot.setAttribute('y', pt[1] - 1);
            dot.setAttribute('width', 2); dot.setAttribute('height', 2);
            svg.appendChild(dot);
        });

        gun.slots.forEach(function (slot, i) {
            var pt = layout[i];
            var chosen = gunDraft[slot.key] ? gunOption(slot, gunDraft[slot.key]) : null;
            var sock = el('div', 'gs-socket' + (chosen ? ' full' : '') + (chosen && gunSnap === chosen.item ? ' snap' : ''), box);

            sock.dataset.slot = slot.key;
            sock.style.left = pt[2] + '%';
            sock.style.top = pt[3] + '%';

            if (chosen) {
                var fitted = gunVisual(sock, chosen);

                fitted.dataset.item = chosen.item;
                fitted.dataset.from = 'socket';
                fitted.title = chosen.label;
                fitted.addEventListener('click', function () {
                    if (gunMoved) { gunMoved = false; return; }
                    gunSet(chosen.item, false);
                });
            } else {
                el('span', 'gs-plus', sock);
            }

            el('small', null, sock).textContent = slot.label;
        });

        // Tray: every attachment, fitted ones lit.
        var tray = el('div', 'gs-tray', root);

        el('p', 'gs-hint', tray).textContent = 'Drag an attachment onto its slot. Drag it off the weapon to remove it.';

        var tiles = el('div', 'gs-tiles', tray);

        gun.slots.forEach(function (slot) {
            slot.options.forEach(function (opt) {
                var on = gunDraft[slot.key] === opt.item;
                var cur = gunDraft[slot.key] ? gunOption(slot, gunDraft[slot.key]) : null;
                var over = !on && (used - (cur ? cur.cost : 0) + opt.cost > gun.budget);
                var t = el('button', 'gs-tile' + (on ? ' on' : '') + (over ? ' over' : ''), tiles);

                t.type = 'button';
                t.dataset.item = opt.item;
                t.dataset.from = 'tray';
                t.disabled = locked || gunBusy;
                if (opt.desc) t.title = opt.desc;

                gunVisual(t, opt);
                el('b', null, t).textContent = opt.label;
                el('small', null, t).textContent = slot.label + ' · ' + (opt.cost > 0 ? opt.cost + ' pts' : 'free');

                // A plain click fits or removes. (A drag that just ended swallows its own click.)
                t.addEventListener('click', function () {
                    if (gunMoved) { gunMoved = false; return; }
                    gunSet(opt.item, !on);
                });
            });
        });

        var acts = el('div', 'gs-acts', root);
        var reset = el('button', 'btn', acts);

        reset.type = 'button';
        reset.textContent = 'Reset';
        reset.disabled = !dirty || gunBusy;
        reset.addEventListener('click', function () {
            gunDraft = gunPlain(gun.build);
            gunSnap = null;
            renderGunsmith();
        });

        var go = el('button', 'btn primary' + ((!gun.has || dirty) && !locked ? ' on' : ''), acts);

        go.type = 'button';
        go.textContent = gun.has ? 'Apply build' : 'Equip pistol';
        go.disabled = (gun.has && !dirty) || locked || gunBusy;
        go.addEventListener('click', function () {
            gunBusy = true;
            renderGunsmith();

            post('hubAction', { action: 'gunsmithSet', args: [JSON.stringify(gunDraft)] }, function (res) {
                gunBusy = false;

                if (res && res.message) toast(res.message, !res.ok);

                // Re-read from the server so what is drawn is what is really on the gun.
                loadGunsmith();
            });
        });

        // Press on a tile or a fitted attachment: a drag starts once the pointer has moved.
        gunEl.querySelectorAll('[data-item]').forEach(function (node) {
            node.addEventListener('mousedown', function (e) {
                if (e.button !== 0 || gun.locked || gunBusy) return;

                e.preventDefault();

                var hit = gunSlotOf(node.dataset.item);
                var pic = node.tagName === 'IMG' ? node : node.querySelector('img');

                gunDrag = { item: node.dataset.item, from: node.dataset.from, slot: hit && hit.slot.key,
                            x: e.clientX, y: e.clientY, src: pic ? pic.src : null, sw: hit && hit.opt.swatch, ghost: null };
            });
        });
    }

    // One set of window listeners for the drag: the view is redrawn on every change, these stay.
    function gunOver(e) {
        var hit = document.elementFromPoint(e.clientX, e.clientY);

        return hit && hit.closest ? hit.closest('.gs-socket') : null;
    }

    function gunBind() {
        if (gunBound) return;
        gunBound = true;

        window.addEventListener('mousemove', function (e) {
            var d = gunDrag;

            if (!d) return;

            if (!d.ghost) {
                if (Math.hypot(e.clientX - d.x, e.clientY - d.y) < 6) return;   // still a click

                d.ghost = d.src ? document.createElement('img') : document.createElement('span');
                d.ghost.className = 'gs-ghost';
                if (d.src) d.ghost.src = d.src; else d.ghost.style.background = d.sw || '#6b6b6b';
                document.body.appendChild(d.ghost);
                document.body.classList.add('gs-dragging');

                gunEl.querySelectorAll('.gs-socket').forEach(function (s) {
                    s.classList.add(s.dataset.slot === d.slot ? 'hot' : 'cold');
                });
            }

            d.ghost.style.transform = 'translate(' + (e.clientX - 40) + 'px,' + (e.clientY - 40) + 'px)';

            var over = gunOver(e);

            gunEl.querySelectorAll('.gs-socket.over').forEach(function (s) { if (s !== over) s.classList.remove('over'); });
            if (over && over.dataset.slot === d.slot) over.classList.add('over');
        });

        window.addEventListener('mouseup', function (e) {
            var d = gunDrag;

            gunDrag = null;

            if (!d) return;

            // No drag happened: this was a plain click, and the click handler on the tile does the work.
            if (!d.ghost) return;

            gunMoved = true;
            setTimeout(function () { gunMoved = false; }, 80);   // in case the click never arrives (released elsewhere)

            d.ghost.remove();
            document.body.classList.remove('gs-dragging');
            gunEl.querySelectorAll('.gs-socket').forEach(function (s) { s.classList.remove('hot', 'cold', 'over'); });

            var over = gunOver(e);

            if (over && over.dataset.slot === d.slot) gunSet(d.item, true);    // dropped on its own slot: fitted
            else if (d.from === 'socket') gunSet(d.item, false);               // pulled off the weapon: removed
        });
    }

    gunBind();

    /* The panel re-reads itself every two seconds, and a view rebuilt from
       innerHTML every two seconds is unusable: the scroll snaps back to the
       top, and a row you are reaching for is replaced under the cursor just as
       you click it.

       So a render only happens when the state ACTUALLY changed, and the scroll
       position is carried across when it does. Idle — which is most of the
       time — nothing in the DOM moves at all. */

    var lastHub = null;
    var lastAdmin = null;

    function keepScroll(render) {
        var keep = scrollEl.scrollTop;

        render();

        scrollEl.scrollTop = keep;
    }

    /* A clock ticking is not a change worth rebuilding a page for. The
       countdowns are stripped out of the comparison and written straight into
       their own elements instead — otherwise every second of a combat lock
       would redraw the whole roster, which is precisely the screen somebody is
       staring at while they wait for it. */
    function stampOf(state) {
        if (!state) return 'null';

        return JSON.stringify(state, function (key, value) {
            // Reduced to "is it still running", not erased. 5 → 3 is not worth
            // a rebuild; 1 → 0 is, because that is a banner disappearing and a
            // button becoming pressable.
            if (key === 'cooldown' || key === 'pendingReturn' || key === 'combatLeft' || key === 'left') {
                return value > 0;
            }

            return value;
        });
    }

    function patchCounters() {
        if (!hub) return;

        var leave = squadEl.querySelector('.js-leave');
        var wait = hub.squad ? (hub.squad.combatLeft || 0) : 0;

        if (leave) {
            leave.lastChild.textContent = wait > 0 ? 'Leave (' + wait + 's)' : 'Leave';
            leave.disabled = wait > 0;
            leave.classList.toggle('on', wait <= 0);
        }

        var block = squadsEl.querySelector('.js-block');

        if (block) block.textContent = blocker() || '';

        var left = squadsEl.querySelector('.js-invite-left');

        if (left && hub.invite) {
            left.textContent = 'From ' + (hub.invite.from || 'someone') +
                ' · lapses in ' + hub.invite.left + 's';
        }
    }

    function refreshHub() {
        post('hubState', {}, function (state) {
            hub = state || null;

            if (window.FSHub && window.FSHub.status) window.FSHub.status(hub);

            tabsVisible();
            paintTabs();

            var stamp = stampOf(state);

            if (stamp !== lastHub) {
                lastHub = stamp;

                keepScroll(function () {
                    renderSquads();
                    renderSquad();
                });
            } else {
                patchCounters();
            }

            // Armed here rather than inside the renderers, which no longer run
            // on every poll and so cannot be trusted to keep the clock going.
            tick(counting());
        });
    }

    /** Is anything on screen counting down? Those need a faster tick. */
    function counting() {
        if (!hub) return false;

        return (hub.pendingReturn || 0) > 0
            || (hub.cooldown || 0) > 0
            || !!(hub.invite)
            || !!(hub.squad && (hub.squad.combatLeft || 0) > 0);
    }

    function refreshAdmin() {
        post('hubAdmin', {}, function (state) {
            var stamp = stampOf(state);

            if (stamp !== lastAdmin) {
                lastAdmin = stamp;

                var keep = adminScrollEl.scrollTop;

                renderAdmin(state);
                adminScrollEl.scrollTop = keep;
            }

            adminTick();
        });
    }

    function empty(into, icon, message) {
        var box = el('div', 'empty', into);

        box.appendChild(uiIcon(icon, 34));
        el('p', null, box).textContent = message;
    }

    /** Anything stopping this player joining or creating, said plainly. */
    function blocker() {
        if (!hub) return null;
        if (hub.pendingReturn > 0) {
            return 'Your inventory from the last event lands in ' + hub.pendingReturn +
                's. You cannot join another until it does.';
        }
        if (hub.cooldown > 0) return 'You can join again in ' + hub.cooldown + 's.';

        return null;
    }

    function banner(into, message, live) {
        var box = el('div', 'banner', into);

        el('span', 'bi', box).appendChild(uiIcon('info', 16));

        // `live` marks the text as something patchCounters rewrites in place
        // rather than something a re-render replaces.
        var text = el('span', live ? 'js-block' : null, box);

        text.textContent = message;
    }

    function loadoutText() {
        var summary = hub && hub.loadout && hub.loadout.summary;

        return summary && summary.length ? summary.join('\n') : 'Nothing listed.';
    }

    /** The consent screen. Nothing is wiped until this has been read. */
    function kitPrompt(title, confirmLabel, done) {
        var lines = [
            'You will be dressed in the squad outfit and given this loadout:',
            '',
            loadoutText(),
            '',
            'Your own inventory is stored first and handed back when you leave.'
        ];

        if (hub.returnDelay > 0) lines.push('It returns ' + hub.returnDelay + 's after you leave, not instantly.');
        if (hub.combatLock > 0) lines.push('You cannot leave for ' + hub.combatLock + 's after being in a fight.');

        ask({
            title: title,
            text: lines.join('\n'),
            confirm: confirmLabel
        }, done);
    }

    /* An invite is a CARD at the top of the list, not a popup.
       It used to be an ox_lib alert — which on this server is prism_uipack's
       override, the one whose latch can stop every later dialog dead. That put
       the most consequential screen in the resource, the one where pressing
       yes empties your inventory, on its most fragile surface.

       As a card it survives arriving mid-fight, and the same consent text goes
       through the panel's own confirmation. */
    function renderInvite(blocked) {
        var invite = hub && hub.invite;

        if (!invite) return;

        var card = el('div', 'card invite', squadsEl);

        el('span', 'card-rail', card).style.setProperty('--squad', 'var(--brand)');

        var body = el('div', 'card-body', card);
        var name = el('div', 'card-name', body);

        name.appendChild(document.createTextNode(invite.name));

        var tag = el('span', 'tagx live', name);

        tag.textContent = 'Invite';

        el('div', 'card-meta js-invite-left', body).textContent =
            'From ' + (invite.from || 'someone') + ' · lapses in ' + invite.left + 's';

        var no = el('button', 'btn', card);

        no.type = 'button';
        no.textContent = 'Decline';
        no.addEventListener('click', function () {
            post('hubInviteClear', {}, function () { refreshHub(); });
        });

        var yes = el('button', 'btn primary on', card);

        yes.type = 'button';
        yes.textContent = 'Accept';

        if (blocked) yes.disabled = true;

        yes.addEventListener('click', function () {
            var send = function (password) {
                ask({
                    title: 'Join ' + invite.name,
                    text: invite.text,
                    confirm: 'Join and kit up'
                }, function () {
                    act('join', [invite.id, password || ''], function (result) {
                        // Only forget it once it actually worked — a wrong
                        // password should not cost you the invite.
                        if (result && result.ok) post('hubInviteClear', {});
                    });
                });
            };

            if (invite.needsPassword) {
                ask({
                    title: invite.name,
                    text: 'This squad is password protected.',
                    confirm: 'Continue',
                    fields: [{ key: 'password', label: 'Password', type: 'password' }]
                }, function (values) { send(values.password); });
            } else {
                send('');
            }
        });
    }

    /* FiveStars hub: web/hub.js draws the two server views with its own
       components. Everything it needs from here goes through this object, so
       the server contract, polling and confirmations stay exactly as they are. */
    function hubApi() {
        return { hub: hub, act: act, ask: ask, post: post, blocker: blocker, refreshHub: refreshHub,
            toast: toast, el: el, icon: uiIcon, closeModal: closeModal };
    }

    function renderSquads() {
        squadsEl.innerHTML = '';

        if (!hub) return;

        if (window.FSHub) return window.FSHub.squads(squadsEl, hubApi());

        var stop = blocker();

        if (stop) banner(squadsEl, stop, true);

        renderInvite(stop);

        if (hub.canCreate) {
            var acts = el('div', 'actions', squadsEl);
            var create = el('button', 'btn primary on', acts);

            create.type = 'button';
            create.appendChild(uiIcon('users', 16));
            create.appendChild(document.createTextNode('Create a squad'));

            if (stop) {
                create.disabled = true;
                create.classList.remove('on');
            }

            create.addEventListener('click', function () {
                ask({
                    title: 'Create a squad',
                    text: 'Whatever you are wearing right now becomes the squad outfit.',
                    confirm: 'Continue',
                    fields: [
                        { key: 'name', label: 'Squad name', maxlength: 24 },
                        { key: 'size', label: 'Max members', type: 'number', value: hub.maxSize, min: 1, max: hub.maxSize },
                        { key: 'password', label: 'Password (optional)', type: 'password' }
                    ]
                }, function (values) {
                    var go = function () { act('create', [values]); };

                    if (hub.kitOnJoin) { kitPrompt('Create the squad', 'Create', go); } else { go(); }
                });
            });
        }

        var list = hub.list || [];

        if (!list.length) {
            empty(squadsEl, 'users', 'No squads running. Create one to start the event.');
            return;
        }

        el('div', 'sect', squadsEl).appendChild(document.createTextNode('Open squads'));

        var cards = el('div', 'cards', squadsEl);

        list.forEach(function (entry) {
            var card = el('div', 'card', cards);

            el('span', 'card-rail', card).style.setProperty('--squad', entry.colorHex);

            var body = el('div', 'card-body', card);
            var name = el('div', 'card-name', body);

            name.appendChild(document.createTextNode(entry.name));

            var tag = el('span', 'tagx', name);

            tag.textContent = entry.state === 'active' ? 'Active' : 'Lobby';
            tag.classList.toggle('live', entry.state === 'active');

            if (entry.hasPassword) el('span', 'card-lock', name).appendChild(uiIcon('eye', 13));

            el('div', 'card-meta', body).textContent = 'Led by ' + entry.leaderName;
            el('span', 'card-count', card).textContent = entry.count + '/' + entry.size;

            var join = el('button', 'btn', card);

            join.type = 'button';
            join.textContent = 'Join';

            if (stop || !entry.open || entry.count >= entry.size) join.disabled = true;

            join.addEventListener('click', function () {
                var send = function (password) {
                    var go = function () { act('join', [entry.id, password || '']); };

                    if (hub.kitOnJoin) { kitPrompt('Join ' + entry.name, 'Join and kit up', go); } else { go(); }
                };

                if (entry.hasPassword) {
                    ask({
                        title: entry.name,
                        text: 'This squad is password protected.',
                        confirm: 'Continue',
                        fields: [{ key: 'password', label: 'Password', type: 'password' }]
                    }, function (values) { send(values.password); });
                } else {
                    send('');
                }
            });
        });
    }

    function renderSquad() {
        squadEl.innerHTML = '';

        if (!hub || !hub.squad) return;

        if (window.FSHub) return window.FSHub.squad(squadEl, hubApi());

        var squad = hub.squad;
        var mine = null;

        el('div', 'sect', squadEl).appendChild(document.createTextNode(
            squad.name + ' · ' + squad.count + '/' + squad.size + ' · ' + (squad.state === 'active' ? 'Active' : 'Lobby')));

        var list = el('div', 'rlist', squadEl);

        (squad.members || []).forEach(function (member) {
            if (member.me) mine = member;

            var row = el('div', 'rrow', list);

            row.className = 'rrow' + (member.eliminated ? ' down' : !member.online ? ' offline'
                : member.dead ? ' down' : member.ready ? ' ready' : '');

            el('span', 'rslot', row).textContent = member.eliminated ? '✕'
                : !member.online ? '·' : member.dead ? '×' : member.slot;

            var name = el('span', 'rname', row);

            name.textContent = member.name + (member.leader ? ' ★' : '');

            // K/D sits where the health bar would be for anybody out of the
            // round, since a health bar for somebody eliminated is a lie.
            if (member.eliminated || (member.kills || 0) > 0) {
                el('span', 'rmeta', row).textContent =
                    (member.kills || 0) + ' / ' + (member.deaths || 0);
            }

            if (typeof member.health === 'number' && member.online && !member.eliminated) {
                var bar = el('span', 'rhp', row);
                var fill = el('i', null, bar);

                fill.style.width = Math.max(0, Math.min(100, member.health)) + '%';
                bar.className = 'rhp' + (member.health <= 25 ? ' bad' : member.health <= 55 ? ' warn' : '');
            }

            // Leader-only, and the server checks again anyway.
            if (squad.isLeader && !member.me) {
                var acts = el('span', 'ract', row);

                var promote = el('button', 'iconbtn', acts);

                promote.type = 'button';
                promote.title = 'Make leader';
                promote.appendChild(uiIcon('star', 15));
                promote.addEventListener('click', function () {
                    act('promote', [member.cid]);
                });

                var kick = el('button', 'iconbtn warn', acts);

                kick.type = 'button';
                kick.title = 'Remove from squad';
                kick.appendChild(uiIcon('rotate', 15));
                kick.addEventListener('click', function () {
                    ask({
                        title: 'Remove ' + member.name + '?',
                        text: 'Their gear comes back after the return delay, same as leaving.',
                        confirm: 'Remove',
                        danger: true
                    }, function () { act('kick', [member.cid]); });
                });
            }
        });

        var acts = el('div', 'actions', squadEl);

        function action(label, icon, handler, cls) {
            var button = el('button', 'btn' + (cls ? ' ' + cls : ''), acts);

            button.type = 'button';
            button.appendChild(uiIcon(icon, 15));
            button.appendChild(document.createTextNode(label));
            button.addEventListener('click', handler);

            return button;
        }

        if (squad.isLeader) {
            action('Resupply', 'heart', function () { act('resupply', []); });
            action('Invite', 'userCheck', function () {
                // Fetched when the box opens, not held from the last roster
                // push: people move, and an invite list that is thirty seconds
                // old offers names who have walked away.
                post('hubNearby', {}, function (near) {
                    var list = (near || []).map(function (person) {
                        return {
                            label: person.name,
                            sub: person.distance + ' m',
                            value: person.sid
                        };
                    });

                    ask({
                        title: 'Invite a player',
                        text: 'Anyone within ' + Math.round(hub.inviteRange || 25) +
                            ' m who is not already in a squad.',
                        confirm: 'Invite by id',
                        list: list,
                        emptyText: 'Nobody nearby.',
                        onPick: function (sid) { act('invite', [sid]); },
                        fields: [{ key: 'id', label: 'Or a server id', type: 'number', min: 1 }]
                    }, function (values) {
                        if (values.id) act('invite', [values.id]);
                    });
                });
            });
            action(squad.open ? 'Lock squad' : 'Unlock squad', 'layout', function () {
                act('lock', [!squad.open]);
            });
            action(squad.recapturing ? 'Save outfit' : 'Change outfit', 'maximize', function () {
                act('recapture', []);
            });
            action('Disband', 'skull', function () {
                ask({
                    title: 'Disband ' + squad.name + '?',
                    text: 'Everyone is emptied now and gets their own inventory back after the return delay.',
                    confirm: 'Disband',
                    danger: true
                }, function () { act('disband', []); });
            }, 'danger on');
        }

        var wait = squad.combatLeft || 0;
        var leave = action(wait > 0 ? 'Leave (' + wait + 's)' : 'Leave', 'moveH', function () {
            ask({
                title: 'Leave ' + squad.name + '?',
                text: hub.returnDelay > 0
                    ? 'You are emptied immediately and your own inventory returns ' + hub.returnDelay + 's later.'
                    : 'Your own inventory comes back.',
                confirm: 'Leave',
                danger: true
            }, function () { act('leave', []); });
        }, 'danger on');

        // Marked so patchCounters can rewrite the countdown without the whole
        // roster being rebuilt underneath it.
        leave.classList.add('js-leave');

        if (wait > 0) {
            leave.disabled = true;
            leave.classList.remove('on');
        }

        if (mine && !mine.ready) banner(squadEl, 'You are in the squad but not kitted yet.');
    }

    /* The panel is a live view of a fight, so it re-reads while it is open:
       health moves, people go down, squads fill up, and the server only pushes
       a roster when something CHANGES — a countdown ticking down is not a
       change, so nothing would ever arrive.

       Only while open, and never on Settings, which is entirely local. Two
       seconds normally, one while something is actually counting down. */

    var ticker = null;

    function idle() {
        return settingsEl.classList.contains('hidden') || view === 'settings';
    }

    function stopTick() {
        if (ticker) { clearTimeout(ticker); ticker = null; }
    }

    function tick(fast) {
        stopTick();

        if (idle()) return;

        ticker = setTimeout(function () {
            ticker = null;

            if (idle()) return;

            refreshHub();
        }, fast ? 1000 : 2000);
    }

    /* The admin window keeps its own clock. It is a separate panel now, opened
       at different times to the player one, and the round it is watching moves
       whether or not anybody has /event up. */

    var adminPanelEl = document.getElementById('adminpanel');
    var adminScrollEl = document.getElementById('adminBody');
    var adminTicker = null;

    function adminIdle() {
        return adminPanelEl.classList.contains('hidden');
    }

    function adminTick() {
        if (adminTicker) { clearTimeout(adminTicker); adminTicker = null; }

        if (adminIdle()) return;

        adminTicker = setTimeout(function () {
            adminTicker = null;

            if (adminIdle()) return;

            refreshAdmin();
        }, 2000);
    }

    /* ── Admin ───────────────────────────────────────────────────────────
       Every squad on the server, and every inventory the vault is still
       holding. Nothing here is decided by the panel: each button calls an
       admin:* callback that checks isAdmin again before it acts. */

    var adminEl = document.getElementById('viewAdmin');

    // Held in the page rather than read back from the server: it is a per-admin
    // view preference, not event state, and nothing else needs to know.
    var adminEyes = false;

    function openAdmin() {
        adminPanelEl.classList.remove('hidden');

        requestAnimationFrame(function () {
            adminPanelEl.classList.add('shown');
        });

        lastAdmin = null;
        refreshAdmin();
    }

    function closeAdminPanel() {
        closeDrops();
        adminPanelEl.classList.remove('shown');

        if (adminTicker) { clearTimeout(adminTicker); adminTicker = null; }

        lastAdmin = null;
        adminModal.classList.remove('open');

        setTimeout(function () { adminPanelEl.classList.add('hidden'); }, 180);
    }

    document.getElementById('btnAdminClose').addEventListener('click', function () {
        post('adminClose', {});
    });

    document.getElementById('adminBadge').appendChild(uiIcon('skull', 16));

    function memberRow(into, member, onClick, title) {
        var row = el('div', 'rrow', into);

        row.className = 'rrow' + (member.eliminated ? ' down' : !member.online ? ' offline'
            : member.dead ? ' down' : member.ready ? ' ready' : '');

        el('span', 'rslot', row).textContent = member.slot || '';

        var name = el('span', 'rname', row);

        name.textContent = member.name;
        if (member.leader) row.classList.add('lead');

        // FiveStars admin: health gauge and K/D under the name.
        if (member.online && member.ready && !member.eliminated && typeof member.health === 'number') {
            var gauge = el('span', 'rhp' + (member.health <= 25 ? ' bad' : member.health <= 50 ? ' warn' : ''), row);
            gauge.style.setProperty('--f', Math.max(0, Math.min(100, member.health)) / 100);
            row.classList.add('hashp');
        }

        if (member.kills || member.deaths) {
            el('span', 'rkd', row).textContent = (member.kills || 0) + ' / ' + (member.deaths || 0);
        }

        var meta = el('span', 'rmeta', row);

        // Out beats every other state: it is the one you cannot come back from
        // on your own.
        meta.textContent = member.eliminated ? 'Out'
            : !member.online ? 'Offline'
            : member.dead ? 'Down'
            : !member.ready ? 'Waiting'
            : (typeof member.health === 'number' ? member.health + '%' : 'Alive');

        if (onClick) {
            var button = el('button', 'iconbtn', el('span', 'ract', row));

            button.type = 'button';
            button.title = title;
            button.appendChild(uiIcon('rotate', 15));
            button.addEventListener('click', onClick);
        }

        return row;
    }

    /* Each area of the Admin tab is its own panel rather than another run of
       rows under another hairline. Round control, the scoreboard, the squads
       and the stored things are four different jobs, and reading down a single
       column made them look like one long one. */
    function block(title, sub, into) {
        var box = el('section', 'block', into || adminEl);
        var head = el('div', 'block-head', box);

        el('span', 'block-name', head).textContent = title;

        if (sub) el('span', 'block-sub', head).textContent = sub;

        return el('div', 'block-body', box);
    }

    /** Second half of inviting a latecomer: which squad to put them in. */
    function pickSquadFor(sid, squads) {
        var open = (squads || []).filter(function (squad) { return squad.count < squad.size; });

        ask({
            title: 'Which squad?',
            text: 'They get the same invite a leader would send, and the same prompt before anything is wiped.',
            confirm: 'Cancel',
            list: open.map(function (squad) {
                return {
                    label: squad.name,
                    sub: squad.count + '/' + squad.size,
                    value: squad.id
                };
            }),
            emptyText: 'Every squad is full.',
            onPick: function (id) { act2('admin:invite', [sid, id]); }
        }, function () { /* the confirm button is just a way out */ });
    }

    /* ── Steal the Flag (admin) ─────────────────────────────────────────
       The admin walks to where a flag should go and presses the button for that squad: the server reads the admin's
       own position, so this only sends which squad. Everything else (timers, scoring) is decided server-side. */
    function countryLabel(ctf, id) {
        var list = ctf.countries || [];

        for (var i = 0; i < list.length; i++) if (list[i].id === id) return list[i].label;

        return id ? id : 'auto flag';
    }

    function renderCtfAdmin(ctf) {
        if (!ctf || !ctf.enabled) return;

        var o = ctf.opts || {};
        var sub = ctf.active
            ? (ctf.live ? Math.floor(ctf.left / 60) + ':' + String(ctf.left % 60).padStart(2, '0') + ' left' : 'Starting')
            : 'Not running';
        var body = block('Steal the Flag', sub);
        var acts = el('div', 'actions', body);

        function ctfBtn(parent, label, icon, cls, run) {
            var b = el('button', 'btn' + (cls ? ' ' + cls : ''), parent);

            b.type = 'button';
            if (icon) b.appendChild(uiIcon(icon, 15));
            b.appendChild(document.createTextNode(label));
            b.addEventListener('click', run);

            return b;
        }

        if (!ctf.active) {
            ctfBtn(acts, 'Start', 'check', 'primary on', function () {
                ask({
                    title: 'Start Steal the Flag?',
                    text: 'Every kitted squad is moved to its own flag and the countdown begins. Dying does not eliminate anyone: players respawn at their base. Squads with no base placed cannot play.',
                    confirm: 'Start'
                }, function () { act2('admin:ctfStart', []); });
            });
        } else {
            ctfBtn(acts, 'Stop', 'rotate', 'danger on', function () {
                ask({
                    title: 'Stop Steal the Flag?',
                    text: 'The round ends now. The squad with the most captures wins.',
                    confirm: 'Stop',
                    danger: true
                }, function () { act2('admin:ctfStop', []); });
            });
        }

        ctfBtn(acts, 'Settings', 'info', '', function () {
            ask({
                title: 'Steal the Flag settings',
                text: 'Saved on the server. They apply to the next round.',
                confirm: 'Save',
                fields: [
                    { key: 'duration', label: 'Round length (minutes)', type: 'number', value: o.duration, min: 1, max: 180 },
                    { key: 'countdown', label: 'Countdown (seconds)', type: 'number', value: o.countdown, min: 0, max: 60 },
                    { key: 'respawnDelay', label: 'Respawn delay (seconds)', type: 'number', value: o.respawnDelay, min: 1, max: 60 },
                    { key: 'baseRadius', label: 'Base size: spawn ring radius (m)', type: 'number', value: o.baseRadius, min: 3, max: 40 },
                    { key: 'safeSpawnDistance', label: 'Keep spawns this far from enemies (m)', type: 'number', value: o.safeSpawnDistance, min: 0, max: 1000 },
                    { key: 'flagReturnSeconds', label: 'Dropped flag returns after (seconds)', type: 'number', value: o.flagReturnSeconds, min: 5, max: 600 },
                    { key: 'pickupRadius', label: 'Pick-up radius (m)', type: 'number', value: o.pickupRadius, min: 1, max: 15 },
                    { key: 'captureRadius', label: 'Capture radius (m)', type: 'number', value: o.captureRadius, min: 1, max: 20 }
                ]
            }, function (values) { act2('admin:ctfOptions', [values]); });
        });

        if (!ctf.active) {
            // Solo test: the same switch as /eventsolo. One kitted squad plays against a made-up team's flag.
            ctfBtn(acts, ctf.solo ? 'Solo test: on' : 'Solo test: off', 'users', ctf.solo ? 'primary on' : '', function () { act2('admin:ctfSolo', []); });

            if (ctf.solo) {
                ctfBtn(acts, ctf.testPlaced ? 'Move test flag here' : 'Place test flag here', 'maximize', '', function () { act2('admin:ctfSetTest', []); });
            }

            ctfBtn(acts, 'Show flags', 'eye', '', function () { act2('admin:ctfPreview', [true]); });
            ctfBtn(acts, 'Hide flags', 'eye', '', function () { act2('admin:ctfPreview', [false]); });
        }

        var squads = ctf.squads || [];

        if (!squads.length) {
            el('p', 'quiet', body).textContent = 'No squads yet. Squads appear here as they are created, so each one can be given a flag.';
            return;
        }

        if (!ctf.active) {
            el('p', 'quiet', body).textContent =
                'Stand where a squad\'s base should be and press Place base here. The flag goes there and the squad spawns around it when the round starts.';
        }

        var list = el('div', 'ctf-list', body);

        squads.forEach(function (squad) {
            var row = el('div', 'ctf-row', list);

            row.style.setProperty('--c', squad.hex || '#c9577a');
            el('span', 'ctf-name', row).textContent = squad.name;

            el('span', 'ctf-meta', row).textContent = ctf.active
                ? squad.caps + ' capture(s)' + (squad.state && squad.state !== 'home' ? ' · flag ' + squad.state : '')
                : (squad.flag ? 'Base placed' : 'No base placed') + ' · ' + countryLabel(ctf, squad.country);

            if (ctf.active) return;

            var cell = el('span', 'ctf-acts', row);

            [
                [squad.flag ? 'Move base here' : 'Place base here', 'admin:ctfSetFlag', 'primary on'],
                ['Flag: ' + countryLabel(ctf, squad.country), 'country', ''],
                ['Go to base', 'admin:ctfGoto', ''],
                ['Remove', 'admin:ctfClear', 'danger on']
            ].forEach(function (spec) {
                var b = el('button', 'btn sm' + (spec[2] ? ' ' + spec[2] : ''), cell);

                b.type = 'button';
                b.textContent = spec[0];
                b.addEventListener('click', function () {
                    if (spec[1] !== 'country') return act2(spec[1], [squad.id]);

                    ask({
                        title: squad.name + ': which flag?',
                        text: 'The flag planted at the base, and the one carried on the back.',
                        confirm: 'Cancel',
                        list: (ctf.countries || []).map(function (ctry) { return { label: ctry.label, sub: '', value: ctry.id }; }),
                        emptyText: 'No flags are listed in Config.CTF.flags.',
                        onPick: function (id) { act2('admin:ctfSetCountry', [squad.id, id]); }
                    }, function () { /* the confirm button is only a way out */ });
                });
            });
        });
    }

    function renderAdmin(state) {
        adminEl.innerHTML = '';

        if (!state) {
            empty(adminEl, 'skull', 'The server did not grant admin access.');
            return;
        }

        var squads = state.squads || [];
        var vaults = state.vaults || [];

        // Running the round comes first: it is what an admin opens this panel
        // to do once an event is under way.
        var round = state.round || {};

        // The header says where things stand without having to read the page.
        document.getElementById('adminSub').textContent = round.active
            ? 'Round running · ' + round.standing + ' squads left'
            : squads.length ? squads.length + ' squads waiting' : 'No event running';

        document.getElementById('adminChip').textContent = squads.reduce(function (n, squad) {
            return n + (squad.count || 0);
        }, 0);

        // Round and Zone side by side: the two you work with continuously.
        var pair = el('div', 'admin-row', adminEl);

        if (round.enabled) {
            var roundBody = block('Round',
                round.active ? round.standing + ' squad(s) left' : 'Not running', pair);

            var control = el('div', 'actions', roundBody);

            if (!round.active) {
                var go = el('button', 'btn primary on', control);

                go.type = 'button';
                go.appendChild(uiIcon('check', 15));
                go.appendChild(document.createTextNode('Start round'));
                go.addEventListener('click', function () {
                    ask({
                        title: 'Start the round?',
                        text: 'Kills and eliminations reset to zero. From the moment it goes live, going down puts a player OUT — an EMS reviving them does not put them back, only you can.',
                        confirm: 'Start'
                    }, function () { act2('admin:roundStart', []); });
                });
            } else {
                var stopIt = el('button', 'btn danger on', control);

                stopIt.type = 'button';
                stopIt.appendChild(uiIcon('rotate', 15));
                stopIt.appendChild(document.createTextNode('Stop round'));
                stopIt.addEventListener('click', function () {
                    ask({
                        title: 'Stop the round?',
                        text: 'Results are worked out from where things stand right now.',
                        confirm: 'Stop',
                        danger: true
                    }, function () { act2('admin:roundStop', []); });
                });
            }

            var shout = el('button', 'btn', control);

            shout.type = 'button';
            shout.appendChild(uiIcon('info', 15));
            shout.appendChild(document.createTextNode('Announce'));
            shout.addEventListener('click', function () {
                ask({
                    title: 'Announce to the event',
                    text: 'Shown on every participant\'s screen.',
                    confirm: 'Say it',
                    fields: [{ key: 'text', label: 'Message', maxlength: 140 }]
                }, function (values) {
                    if (values.text) act2('admin:announce', [values.text]);
                });
            });
        }

        // The arena. Placing it and starting it are separate on purpose: you
        // walk to the middle of where the fight should happen and set it, then
        // start the round from wherever you like.
        var zoneInfo = state.zone || {};

        if (round.enabled) {
            var zoneBody = block('Zone',
                zoneInfo.active
                    ? 'Phase ' + zoneInfo.phase + '/' + zoneInfo.phases + ' · ' +
                      Math.round(zoneInfo.radius) + 'm'
                    : zoneInfo.placed ? Math.round(zoneInfo.radius) + 'm, not running' : 'Not placed',
                pair);

            var zoneActs = el('div', 'actions', zoneBody);

            function zoneButton(label, icon, spec, action, args, cls) {
                var button = el('button', 'btn' + (cls ? ' ' + cls : ''), zoneActs);

                button.type = 'button';
                button.appendChild(uiIcon(icon, 15));
                button.appendChild(document.createTextNode(label));
                button.addEventListener('click', function () {
                    if (!spec) return act2(action, args);

                    ask(spec, function (values) {
                        act2(action, values && values.radius ? [values.radius] : args);
                    });
                });
            }

            zoneButton('Place here', 'maximize', {
                title: 'Put the arena here?',
                text: 'Centred on where you are standing. Everyone in the event will see the circle; nobody else will.',
                confirm: 'Place it',
                fields: [{ key: 'radius', label: 'Radius in metres', type: 'number',
                    value: Math.round(zoneInfo.radius || 400), min: 20, max: 2000 }]
            }, 'admin:zoneSet', [400]);

            var dropBtn = el('button', 'btn', zoneActs);

            dropBtn.type = 'button';
            dropBtn.appendChild(uiIcon('box', 15));
            dropBtn.appendChild(document.createTextNode('Supply drop'));
            dropBtn.addEventListener('click', function () { openDrops(); });

            if (!zoneInfo.active) {
                zoneButton('Raise zone', 'check', null, 'admin:zoneStart', []);
            } else {
                zoneButton('Close now', 'moveH', null, 'admin:zoneNext', []);
                zoneButton('Drop zone', 'rotate', null, 'admin:zoneStop', [], 'danger on');
            }

            if (!zoneInfo.placed) {
                el('p', 'quiet', zoneBody).textContent =
                    'Stand where the middle of the fight should be, then place it. It goes up on its own when a round starts.';
            }
        }

        renderCtfAdmin(state.ctf);

        // Scoreboard first and on its own: who is winning is the question an
        // admin opens this tab with, and it was buried under four squads.
        var scoreRows = (state.scores || []).filter(function (row) {
            return row.kills > 0 || row.deaths > 0 || row.eliminated;
        });

        if (scoreRows.length) {
            var scoreBody = block('Scoreboard', 'kills / deaths');
            var board = el('div', 'rlist', scoreBody);

            scoreRows.slice(0, 12).forEach(function (row, index) {
                var line = el('div', 'rrow' + (row.eliminated ? ' down' : ''), board);

                el('span', 'rslot', line).textContent = index + 1;

                var who = el('span', 'rname', line);

                who.textContent = row.name;
                who.style.color = row.colorHex || '';

                el('span', 'rmeta', line).textContent = row.kills + ' / ' + row.deaths;
            });
        }

        var squadsBody = block('Squads', squads.length ? squads.length + ' running' : 'none running');

        var top = el('div', 'actions', squadsBody);

        // Everybody in the event on your map, colour-coded by squad. A toggle
        // rather than a setting — you want it while you are running a round,
        // not for the rest of the day.
        var eyes = el('button', 'btn', top);

        eyes.type = 'button';
        eyes.appendChild(uiIcon('eye', 15));
        eyes.appendChild(document.createTextNode('Player blips'));
        eyes.classList.toggle('primary', adminEyes);
        eyes.classList.toggle('on', adminEyes);
        eyes.addEventListener('click', function () {
            adminEyes = !adminEyes;
            act2('admin:eyes', [adminEyes]);
        });

        var late = el('button', 'btn', top);

        // Latecomers. An invite, never a shove — joining wipes an inventory
        // and that has always needed the player's own hand on the button.
        late.type = 'button';
        late.appendChild(uiIcon('userCheck', 15));
        late.appendChild(document.createTextNode('Invite a player'));
        late.disabled = !squads.length;
        late.addEventListener('click', function () {
            post('hubFree', {}, function (free) {
                var people = (free || []).map(function (person) {
                    return { label: person.name, sub: '#' + person.sid, value: person.sid };
                });

                ask({
                    title: 'Invite to a squad',
                    text: 'Everyone online who is not already in a squad.',
                    confirm: 'Next',
                    list: people,
                    emptyText: 'Everybody online is already in a squad.',
                    onPick: function (sid) { pickSquadFor(sid, squads); },
                    fields: [{ key: 'id', label: 'Or a server id', type: 'number', min: 1 }]
                }, function (values) {
                    if (values.id) pickSquadFor(values.id, squads);
                });
            });
        });

        var endAll = el('button', 'btn danger on', top);

        endAll.type = 'button';
        endAll.appendChild(uiIcon('skull', 15));
        endAll.appendChild(document.createTextNode('End every squad'));
        endAll.addEventListener('click', function () {
            ask({
                title: 'End every squad?',
                text: 'Every member is emptied and every held inventory is returned immediately — no delay, because an admin clearing up a mess must never wait.',
                confirm: 'End all',
                danger: true
            }, function () { act2('admin:endAll', []); });
        });

        if (!squads.length) {
            empty(squadsBody, 'users', 'No squads running.');
        }

        var grid = el('div', 'admin-squads', adminEl);

        squads.forEach(function (squad) {
            var body = block(squad.name,
                squad.alive + ' alive · ' + squad.down + ' down · ' + squad.waiting + ' waiting',
                grid);

            body.parentNode.classList.add('squadblock');
            body.parentNode.style.setProperty('--c', squad.colorHex || '#d9d9d9');

            var list = el('div', 'rlist', body);

            (squad.members || []).forEach(function (member) {
                var row = memberRow(list, member, function () {
                    ask({
                        title: 'Return ' + member.name + '\'s inventory?',
                        text: 'Hands their own gear straight back, with no return delay.',
                        confirm: 'Return it'
                    }, function () { act2('admin:restore', [member.cid]); });
                }, 'Return their inventory');

                // The only way back into a running round. Offered on anybody
                // who is down or out, since an admin reviving somebody who is
                // merely unconscious is useful too.
                var tools = row.querySelector('.ract');

                // Go to them, rather than dragging them to you. The fade runs
                // on YOUR client, since you are the one moving.
                if (member.online) {
                    var go = el('button', 'iconbtn', tools);

                    go.type = 'button';
                    go.title = 'Teleport to them';
                    go.appendChild(uiIcon('moveH', 15));
                    go.addEventListener('click', function () {
                        act2('admin:goto', [member.cid]);
                    });
                }

                if (member.online && (member.eliminated || member.dead)) {
                    var back = el('button', 'iconbtn', tools);

                    back.type = 'button';
                    back.title = member.eliminated ? 'Revive and put back in the round' : 'Revive';
                    back.appendChild(uiIcon('heart', 15));
                    back.addEventListener('click', function () {
                        ask({
                            title: 'Bring ' + member.name + ' back?',
                            text: member.eliminated
                                ? 'Revives them and undoes their elimination. This is the only thing that can.'
                                : 'Revives them where they are.',
                            confirm: 'Revive'
                        }, function () { act2('admin:revive', [member.cid]); });
                    });
                }

                // Two different things, deliberately kept apart. Out is a
                // ruling; killed is a bullet. An admin usually wants the first
                // and reaches for the second by mistake.
                if (round.active && !member.eliminated) {
                    var out = el('button', 'iconbtn warn', tools);

                    out.type = 'button';
                    out.title = 'Take them out of the round';
                    out.appendChild(uiIcon('skull', 15));
                    out.addEventListener('click', function () {
                        ask({
                            title: 'Take ' + member.name + ' out?',
                            text: 'Marks them eliminated without touching them. They stay standing; the round stops counting them.',
                            confirm: 'Take them out',
                            danger: true
                        }, function () { act2('admin:eliminate', [member.cid]); });
                    });
                }

                if (member.online && !member.dead) {
                    var down = el('button', 'iconbtn warn', tools);

                    down.type = 'button';
                    down.title = 'Kill them';
                    down.appendChild(uiIcon('bolt', 15));
                    down.addEventListener('click', function () {
                        ask({
                            title: 'Kill ' + member.name + '?',
                            text: round.active
                                ? 'Kills them where they stand, which eliminates them like any other death.'
                                : 'Kills them where they stand.',
                            confirm: 'Kill',
                            danger: true
                        }, function () { act2('admin:kill', [member.cid]); });
                    });
                }
            });

            var acts = el('div', 'actions', body);

            function adminAction(label, icon, spec, action, args, cls) {
                var button = el('button', 'btn' + (cls ? ' ' + cls : ''), acts);

                button.type = 'button';
                button.appendChild(uiIcon(icon, 15));
                button.appendChild(document.createTextNode(label));
                button.addEventListener('click', function () {
                    if (!spec) return act2(action, args);

                    ask(spec, function () { act2(action, args); });
                });
            }

            adminAction('Ready everyone', 'userCheck', {
                title: 'Ready everyone in ' + squad.name + '?',
                text: 'Forces the wipe and kit on anybody still waiting. Their inventories are vaulted first, exactly as if they had pressed it themselves.',
                confirm: 'Ready them'
            }, 'admin:readyAll', [squad.id]);

            adminAction('Resupply', 'heart', null, 'admin:resupply', [squad.id]);

            adminAction('Hold', 'alignH', null, 'admin:freeze', [squad.id, true]);
            adminAction('Release', 'moveV', null, 'admin:freeze', [squad.id, false]);

            adminAction('Bring here', 'moveH', {
                title: 'Bring ' + squad.name + ' to you?',
                text: 'Everyone online in the squad lands in a ring around you. Each one is moved behind a screen fade on their own client, which is what stops the anticheat reading it as them teleporting.',
                confirm: 'Bring them'
            }, 'admin:bring', [squad.id]);

            adminAction('End squad', 'rotate', {
                title: 'End ' + squad.name + '?',
                text: 'Everyone is emptied and their own gear returns immediately.',
                confirm: 'End it',
                danger: true
            }, 'admin:end', [squad.id], 'danger on');
        });

        var vaultBody = block('Held inventories', vaults.length + ' stored');

        if (!vaults.length) {
            el('p', 'quiet', vaultBody).textContent = 'Nothing held. Every inventory is where it belongs.';
            renderOutfits(state.outfits);
            return;
        }

        var held = el('div', 'cards', vaultBody);

        vaults.forEach(function (row) {
            var card = el('div', 'card', held);

            el('span', 'card-rail', card).style.setProperty('--squad',
                row.orphan ? '#ffc24d' : 'rgba(255,255,255,.2)');

            var body = el('div', 'card-body', card);
            var name = el('div', 'card-name', body);

            name.appendChild(document.createTextNode(row.name || row.citizenid));

            if (row.orphan) {
                var tag = el('span', 'tagx warnx', name);

                tag.textContent = 'Orphaned';
            }

            el('div', 'card-meta', body).textContent =
                (row.squad || 'unknown squad') + ' · ' + (row.slots || 0) + ' slots · ' +
                (row.online ? 'online' : 'offline');

            var give = el('button', 'btn', card);

            give.type = 'button';
            give.textContent = 'Return';

            if (!row.online) give.disabled = true;

            give.addEventListener('click', function () {
                act2('admin:restore', [row.citizenid]);
            });
        });

        renderOutfits(state.outfits);
    }

    /* The fallback uniform library — what /eventoutfit used to be, and the
       last thing in the resource that still needed a command of its own.

       A uniform needs BOTH halves: male drawable ids and female drawable ids
       are unrelated numbers, so one capture only ever fills the body type you
       were standing in. The list says which halves exist, because a uniform
       with one half silently falls through to Config.CrossBodyType and nobody
       can see why. */
    function renderOutfits(outfits) {
        var list = outfits || [];

        (function () {
            var body = block('Fallback uniforms', list.length + ' saved');

            var acts = el('div', 'actions', body);
            var save = el('button', 'btn', acts);

            save.type = 'button';
            save.appendChild(uiIcon('userCheck', 15));
            save.appendChild(document.createTextNode('Save what I am wearing'));
            save.addEventListener('click', function () {
                ask({
                    title: 'Save fallback uniform',
                    text: 'Captures the outfit you have on now, for your body type. Run it again on the other body type to fill the second half.',
                    confirm: 'Save',
                    fields: [{ key: 'name', label: 'Uniform name', maxlength: 24 }]
                }, function (values) {
                    if (!values.name) return;

                    post('hubOutfitSave', { name: values.name }, function (result) {
                        if (result && result.message) toast(result.message, !result.ok);

                        refreshAdmin();
                    });
                });
            });

            if (!list.length) {
                el('p', 'quiet', body).textContent =
                    'None saved. Config.FallbackUniform has nothing to point at.';
                return;
            }

            var cards = el('div', 'cards', body);

            list.forEach(function (outfit) {
                var card = el('div', 'card', cards);
                var both = outfit.male && outfit.female;

                el('span', 'card-rail', card).style.setProperty('--squad',
                    both ? 'rgba(255,255,255,.2)' : '#ffc24d');

                var body = el('div', 'card-body', card);
                var name = el('div', 'card-name', body);

                name.appendChild(document.createTextNode(outfit.label || outfit.key));

                // Which one Config.FallbackUniform actually points at is the
                // single most useful fact here — the rest are just stored.
                if (outfit.active) {
                    var live = el('span', 'tagx live', name);

                    live.textContent = 'In use';
                }

                if (!both) {
                    var tag = el('span', 'tagx warnx', name);

                    tag.textContent = 'Half';
                }

                el('div', 'card-meta', body).textContent = both
                    ? 'Male and female'
                    : outfit.male ? 'Male only — no female half' : 'Female only — no male half';

                var drop = el('button', 'iconbtn warn', card);

                drop.type = 'button';
                drop.title = outfit.saved ? 'Delete' : 'Defined in config — not deletable here';
                drop.disabled = !outfit.saved;
                drop.appendChild(uiIcon('rotate', 15));
                drop.addEventListener('click', function () {
                    ask({
                        title: 'Delete "' + (outfit.label || outfit.key) + '"?',
                        text: outfit.active
                            ? 'This is the one Config.FallbackUniform points at. Deleting it leaves that setting resolving to nothing.'
                            : 'Both halves go.',
                        confirm: 'Delete',
                        danger: true
                    }, function () {
                        post('hubOutfitDelete', { key: outfit.key }, function (result) {
                            if (result && result.message) toast(result.message, !result.ok);

                            refreshAdmin();
                        });
                    });
                });
            });
        }());
    }

    /** Same as act(), but refreshes the admin view rather than the roster. */
    function act2(action, args) {
        post('hubAction', { action: action, args: args || [] }, function (result) {
            if (result && result.message) toast(result.message, !result.ok);

            refreshAdmin();
        });
    }

    /* ── Supply drop planner ─────────────────────────────────────────────
       A map of the arena (schematic radar: the zone circle, a grid, live dots for the players), click to choose
       where the crate comes down, a list of items, Call. The server owns every rule; this only draws and sends.
       It has its OWN container and its own 2 s poll while it is open: the admin page rebuilds itself when the
       event changes, and that must never wipe an item list that is half typed. */

    var DR = { open: false, data: null, spot: null, rows: [{ name: '', count: 1 }], timer: 0, dots: null, built: false, catalog: [] };
    var drEl = null;

    function drWorldToMap(zone, wx, wy) {
        var s = 170 / zone.radius;

        return [200 + (wx - zone.x) * s, 200 - (wy - zone.y) * s];
    }

    function drMapToWorld(zone, mx, my) {
        var s = 170 / zone.radius;

        return [zone.x + (mx - 200) / s, zone.y - (my - 200) / s];
    }

    function drSvg(tag, attrs, parent) {
        var n = document.createElementNS(SVG_NS, tag);

        for (var k in attrs) if (Object.prototype.hasOwnProperty.call(attrs, k)) n.setAttribute(k, attrs[k]);
        if (parent) parent.appendChild(n);

        return n;
    }

    function drFmtTime(ms) {
        var s = Math.max(0, Math.round(ms / 1000));

        return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0');
    }

    function buildDrops() {
        if (DR.built) return;
        DR.built = true;

        drEl = el('div', 'dr-panel hidden', adminPanelEl.querySelector('.sheet'));

        var head = el('div', 'dr-head', drEl);
        var back = el('button', 'btn', head);

        back.type = 'button';
        back.textContent = 'Back';
        back.addEventListener('click', closeDrops);

        var title = el('div', 'dr-title', head);

        el('small', null, title).textContent = 'Zone // Airdrop';
        el('b', null, title).textContent = 'Supply drop';

        DR.status = el('div', 'dr-status', head);

        var body = el('div', 'dr-body', drEl);
        var left = el('div', 'dr-left', body);
        var right = el('div', 'dr-right', body);

        // map
        DR.svg = drSvg('svg', { viewBox: '0 0 400 400', 'class': 'dr-map' }, left);
        DR.mapLayer = drSvg('g', {}, DR.svg);
        DR.dotLayer = drSvg('g', {}, DR.svg);
        DR.spotLayer = drSvg('g', {}, DR.svg);
        DR.read = el('div', 'dr-read', left);

        DR.svg.addEventListener('click', function (e) {
            var zone = DR.data && DR.data.zone;

            if (!zone || !zone.placed || DR.data.drop) return;

            var pt = DR.svg.createSVGPoint();

            pt.x = e.clientX;
            pt.y = e.clientY;

            var m = pt.matrixTransform(DR.svg.getScreenCTM().inverse());
            var w = drMapToWorld(zone, m.x, m.y);
            var dist = Math.hypot(w[0] - zone.x, w[1] - zone.y);

            if (dist > zone.radius) { toast('That spot is outside the zone.', true); return; }

            DR.spot = { x: Math.round(w[0] * 10) / 10, y: Math.round(w[1] * 10) / 10 };
            drPaintSpot();
            drUpdateButtons();
        });

        // items
        el('h3', 'dr-h', right).textContent = 'Crate contents';
        DR.list = el('div', 'dr-items', right);

        var add = el('button', 'btn dr-add', right);

        add.type = 'button';
        add.textContent = '+ Add item';
        add.addEventListener('click', function () {
            if (DR.rows.length >= ((DR.data && DR.data.limits && DR.data.limits.maxItems) || 12)) return toast('That is the most rows a drop can hold.', true);

            DR.rows.push({ name: '', count: 1 });
            drPaintRows();
        });

        DR.datalist = el('datalist', null, right);
        DR.datalist.id = 'drItemNames';

        DR.note = el('p', 'dr-note', right);

        var acts = el('div', 'dr-acts', right);

        DR.callBtn = el('button', 'btn primary', acts);
        DR.callBtn.type = 'button';
        DR.callBtn.appendChild(uiIcon('box', 15));
        DR.callBtn.appendChild(document.createTextNode('Call the drop'));
        DR.callBtn.addEventListener('click', drCall);

        DR.clearBtn = el('button', 'btn danger', acts);
        DR.clearBtn.type = 'button';
        DR.clearBtn.textContent = 'Cancel the drop';
        DR.clearBtn.addEventListener('click', function () {
            post('hubAction', { action: 'admin:dropClear', args: [] }, function (res) {
                if (res && res.message) toast(res.message, !res.ok);
                drPoll();
            });
        });
    }

    function drPaintRows() {
        DR.list.textContent = '';

        DR.rows.forEach(function (row, i) {
            var line = el('div', 'dr-row', DR.list);
            var name = el('input', 'dr-name', line);
            var count = el('input', 'dr-count', line);
            var del = el('button', 'iconbtn warn', line);

            name.type = 'text';
            name.placeholder = 'item name (e.g. armor, WEAPON_CARBINERIFLE)';
            name.value = row.name;
            name.setAttribute('list', 'drItemNames');
            name.autocomplete = 'off';
            name.spellcheck = false;
            name.addEventListener('input', function () { row.name = name.value; drUpdateButtons(); });

            count.type = 'number';
            count.min = 1;
            count.value = row.count;
            count.addEventListener('input', function () { row.count = parseInt(count.value, 10) || 0; });

            del.type = 'button';
            del.title = 'Remove';
            del.textContent = '\u00d7';
            del.addEventListener('click', function () {
                DR.rows.splice(i, 1);
                if (!DR.rows.length) DR.rows.push({ name: '', count: 1 });
                drPaintRows();
                drUpdateButtons();
            });
        });
    }

    function drPaintMap() {
        var data = DR.data;

        DR.mapLayer.textContent = '';

        if (!data || !data.zone || !data.zone.placed) return;

        var z = data.zone;
        var step = z.radius > 1200 ? 500 : z.radius > 500 ? 250 : z.radius > 200 ? 100 : 50;
        var s = 170 / z.radius;

        drSvg('circle', { cx: 200, cy: 200, r: 170, 'class': 'dr-zone' }, DR.mapLayer);

        for (var g = -Math.floor(z.radius / step) * step; g <= z.radius; g += step) {
            var off = g * s;
            var half = Math.sqrt(Math.max(0, 170 * 170 - off * off));

            drSvg('line', { x1: 200 + off, y1: 200 - half, x2: 200 + off, y2: 200 + half, 'class': 'dr-grid' }, DR.mapLayer);
            drSvg('line', { x1: 200 - half, y1: 200 + off, x2: 200 + half, y2: 200 + off, 'class': 'dr-grid' }, DR.mapLayer);
        }

        drSvg('line', { x1: 200, y1: 30, x2: 200, y2: 370, 'class': 'dr-axis' }, DR.mapLayer);
        drSvg('line', { x1: 30, y1: 200, x2: 370, y2: 200, 'class': 'dr-axis' }, DR.mapLayer);

        var lab = drSvg('text', { x: 200, y: 22, 'class': 'dr-cap', 'text-anchor': 'middle' }, DR.mapLayer);

        lab.textContent = 'N  ·  ' + Math.round(z.radius) + ' m radius  ·  grid ' + step + ' m';
    }

    function drPaintDots() {
        var data = DR.data;

        DR.dotLayer.textContent = '';

        if (!data || !data.zone || !data.zone.placed) return;

        (data.players || []).forEach(function (p) {
            var m = drWorldToMap(data.zone, p.x, p.y);

            if (Math.hypot(m[0] - 200, m[1] - 200) > 178) return;

            var dot = drSvg('circle', { cx: m[0], cy: m[1], r: 3.6, fill: p.c || '#fff', 'class': 'dr-dot' + (p.d ? ' out' : '') }, DR.dotLayer);
            var t = drSvg('title', {}, dot);

            t.textContent = p.n || '';
        });

        if (data.me) {
            var me = drWorldToMap(data.zone, data.me.x, data.me.y);

            drSvg('circle', { cx: me[0], cy: me[1], r: 6, 'class': 'dr-me' }, DR.dotLayer);
        }

        if (data.drop) {
            var dm = drWorldToMap(data.zone, data.drop.x, data.drop.y);

            drSvg('circle', { cx: dm[0], cy: dm[1], r: 10, 'class': 'dr-live' }, DR.dotLayer);
        }
    }

    function drPaintSpot() {
        DR.spotLayer.textContent = '';

        var z = DR.data && DR.data.zone;

        if (!DR.spot || !z) {
            DR.read.textContent = z && z.placed ? 'Click the map to choose where it lands.' : 'Place the zone first (Place here), then come back.';
            return;
        }

        var m = drWorldToMap(z, DR.spot.x, DR.spot.y);

        drSvg('circle', { cx: m[0], cy: m[1], r: 13, 'class': 'dr-spot-ring' }, DR.spotLayer);
        drSvg('line', { x1: m[0] - 18, y1: m[1], x2: m[0] + 18, y2: m[1], 'class': 'dr-spot' }, DR.spotLayer);
        drSvg('line', { x1: m[0], y1: m[1] - 18, x2: m[0], y2: m[1] + 18, 'class': 'dr-spot' }, DR.spotLayer);

        var away = Math.round(Math.hypot(DR.spot.x - z.x, DR.spot.y - z.y));

        DR.read.textContent = 'Drop at X ' + DR.spot.x.toFixed(1) + '  Y ' + DR.spot.y.toFixed(1) + '  ·  ' + away + ' m from the centre';
    }

    function drUpdateButtons() {
        var data = DR.data || {};
        var live = !!data.drop;
        var ready = !!(DR.spot && data.zone && data.zone.placed && DR.rows.some(function (r) { return r.name.trim(); }));

        DR.callBtn.disabled = live || !ready;
        DR.callBtn.classList.toggle('on', !live && ready);
        DR.clearBtn.style.display = live ? '' : 'none';

        if (live) {
            var d = data.drop;

            DR.status.textContent = d.fallLeft > 0 ? 'Falling · lands in ' + drFmtTime(d.fallLeft) : (d.looted ? 'Looted' : 'Landed') + ' · gone in ' + drFmtTime(d.lifeLeft);
            DR.status.classList.add('on');
            DR.note.textContent = 'One drop at a time. Cancel this one to call another.';
        } else {
            DR.status.textContent = 'No drop out';
            DR.status.classList.remove('on');
            DR.note.textContent = 'Anyone in the event can open it once it lands. The drop is announced to them with a marker on their map.';
        }
    }

    function drPoll() {
        if (!DR.open) return;

        post('hubAction', { action: 'admin:dropMap', args: [DR.catalog.length ? false : true] }, function (res) {
            if (!DR.open) return;

            if (!res || !res.ok) {
                DR.data = null;
                DR.read.textContent = (res && res.message) || 'No answer from the server.';
                return;
            }

            var firstZone = !DR.data || !DR.data.zone || DR.data.zone.x !== res.zone.x || DR.data.zone.y !== res.zone.y || DR.data.zone.radius !== res.zone.radius || DR.data.zone.placed !== res.zone.placed;

            DR.data = res;

            if (res.items && res.items.length) {
                DR.catalog = res.items;
                DR.datalist.textContent = '';
                res.items.forEach(function (n) { el('option', null, DR.datalist).value = n; });
            }

            if (firstZone) { drPaintMap(); drPaintSpot(); }

            drPaintDots();
            drUpdateButtons();
        });
    }

    function drCall() {
        var items = DR.rows.filter(function (r) { return r.name.trim(); }).map(function (r) {
            return { name: r.name.trim(), count: r.count };
        });

        post('hubAction', { action: 'admin:dropCall', args: [JSON.stringify({ x: DR.spot.x, y: DR.spot.y, items: items })] }, function (res) {
            if (res && res.message) toast(res.message, !res.ok);
            drPoll();
        });
    }

    function openDrops() {
        buildDrops();
        DR.open = true;
        DR.data = null;
        DR.spot = null;
        drPaintRows();
        DR.read.textContent = 'Loading the map…';
        drEl.classList.remove('hidden');
        drPoll();
        clearInterval(DR.timer);
        DR.timer = setInterval(drPoll, 2000);
    }

    function closeDrops() {
        DR.open = false;
        clearInterval(DR.timer);
        if (drEl) drEl.classList.add('hidden');
    }

    function openSettings(settings, startView) {
        setUi(settings);

        if (!built) buildPanel();

        if (startView) view = startView;

        settingsEl.classList.remove('hidden');

        // Measured after the panel is displayable: the sliding tab underline
        // and the segmented indicator both need real widths, and everything
        // reads as 0 while the panel is display:none.
        requestAnimationFrame(function () {
            // A failure while measuring must never leave the panel invisible with the cursor captured:
            // show it first, log whatever went wrong (F8 console), then carry on.
            settingsEl.classList.add('shown');

            try {
                // Tabs FIRST: refreshAll measures the segmented pills, and it can
                // only do that once paintTabs has decided which view is visible.
                paintTabs();
                refreshAll();

                baseline = snapshot();
                markDirty();
            } catch (err) {
                console.error('[Fivestars_war] panel paint failed:', err && err.stack || err);
            }

            post('uiPreview', { on: view === 'settings' });

            // Always, even when opening straight onto Settings: the tab bar
            // has to know whether you are in a squad before it can decide
            // which of Squads / My squad to show.
            try { refreshHub(); } catch (err2) { console.error('[Fivestars_war] hub refresh failed:', err2 && err2.stack || err2); }
        });
    }

    function closeSettings() {
        settingsEl.classList.remove('previewing');
        settingsEl.classList.remove('shown');
        settingsEl.classList.remove('dirty');

        closeModal();
        hideTip();
        stopTick();

        // Forgotten on close, so reopening always draws rather than deciding
        // nothing has changed since a session that ended an hour ago.
        lastHub = null;
        lastAdmin = null;
        baseline = null;

        setTimeout(function () { settingsEl.classList.add('hidden'); }, 180);
    }

    var saveBtn = document.getElementById('btnSave');
    var resetBtn = document.getElementById('btnReset');

    saveBtn.insertBefore(uiIcon('check', 16), saveBtn.firstChild);
    resetBtn.insertBefore(uiIcon('rotate', 16), resetBtn.firstChild);

    document.getElementById('headBadge').appendChild(uiIcon('layout', 16));
    document.getElementById('noteIcon').appendChild(uiIcon('info', 14));

    saveBtn.addEventListener('click', function () {
        post('uiSave', ui);
    });

    document.getElementById('btnCancel').addEventListener('click', function () {
        post('uiClose', {});
    });

    resetBtn.addEventListener('click', function () {
        post('uiReset', {}, function (defaults) {
            setUi(defaults);
            refreshAll();
            markDirty();
            repaint();
            restyleFeed();
        });
    });

    document.getElementById('btnClose').addEventListener('click', function () {
        post('uiClose', {});
    });

    /* ── Preview HUD ─────────────────────────────────────────────────────
       Hides the panel so the HUD (and the demo roster and feed that Settings already raises) can be
       judged on its own. Nothing is sent to the server and nothing is created per frame: it is one
       class on the panel. The sliders keep working behind it, Esc or the pill brings the panel back. */
    var previewBtn = document.getElementById('btnPreview');
    var pvExit = el('button', 'pv-exit', settingsEl);

    previewBtn.insertBefore(uiIcon('eye', 16), previewBtn.firstChild);
    pvExit.type = 'button';
    pvExit.appendChild(uiIcon('eye', 15));
    pvExit.appendChild(document.createTextNode('Previewing HUD'));
    el('small', null, pvExit).textContent = 'Click or press Esc to return';

    function isPreviewing() { return settingsEl.classList.contains('previewing'); }

    function endPreview() {
        settingsEl.classList.remove('previewing');
    }

    previewBtn.addEventListener('click', function () {
        hideTip();
        settingsEl.classList.add('previewing');
    });
    pvExit.addEventListener('click', endPreview);

    document.addEventListener('keyup', function (event) {
        if (event.key !== 'Escape') return;

        // The supply drop planner closes before anything under it does.
        if (DR.open) return closeDrops();

        // Previewing the HUD: Esc only brings the panel back, it does not close it.
        if (isPreviewing()) return endPreview();

        // The results board takes Esc first, so it can be dismissed without
        // waiting out its twenty seconds.
        if (resultsEl.classList.contains('show')) return hideResults();

        // Then whichever panel is open, form first.
        if (!adminPanelEl.classList.contains('hidden')) {
            if (adminModal.classList.contains('open')) return closeModal();

            return post('adminClose', {});
        }

        if (settingsEl.classList.contains('hidden')) return;

        // Esc backs out one level: an open form first, then the panel.
        if (modalEl.classList.contains('open')) return closeModal();

        post('uiClose', {});
    });

    document.addEventListener('keydown', function (event) {
        if (event.key === 'Enter' && adminModal.classList.contains('open')) {
            event.preventDefault();

            if (modalDone) modalDone();
            return;
        }

        if (settingsEl.classList.contains('hidden')) return;
        if (isPreviewing()) return;

        if (event.key === 'Enter' && modalEl.classList.contains('open')) {
            event.preventDefault();

            if (modalDone) modalDone();
            return;
        }

        // 1-4 jump straight to a tab. Not while a form is open, and not while
        // the caret is in a field — typing a squad size should type a squad
        // size.
        if (modalEl.classList.contains('open')) return;
        if (event.target && event.target.tagName === 'INPUT') return;
        if (event.key < '1' || event.key > '9') return;

        var open = VIEWS.filter(function (entry) {
            var tab = viewTabs[entry.key];

            return tab && tab.style.display !== 'none';
        });

        var pick = open[parseInt(event.key, 10) - 1];

        if (pick) {
            event.preventDefault();
            showView(pick.key);
        }
    });

    window.addEventListener('message', function (event) {
        var message = event.data || {};

        if (message.action === 'squad') {
            lastSquad = message.data;
            render(message.data);
        } else if (message.action === 'hide') {
            hide();
        } else if (message.action === 'kill') {
            pushKill(message.data);
        } else if (message.action === 'killclear') {
            clearFeed();
        } else if (message.action === 'ui') {
            setUi(message.data);

            if (built) refreshAll();
        } else if (message.action === 'settings') {
            try {
                openSettings(message.data, message.view);
            } catch (err) {
                console.error('[Fivestars_war] openSettings failed:', err && err.stack || err);
                settingsEl.classList.remove('hidden');
                settingsEl.classList.add('shown');
            }
        } else if (message.action === 'settings:close') {
            closeSettings();
        } else if (message.action === 'admin:open') {
            openAdmin();
        } else if (message.action === 'admin:close') {
            closeAdminPanel();
        } else if (message.action === 'announce') {
            say(message.text, message.sub);
        } else if (message.action === 'countdown') {
            countdown(message.seconds);
        } else if (message.action === 'zone') {
            zone(message.data);
        } else if (message.action === 'zoneOut') {
            zoneOutEl.classList.toggle('show', !!message.out);
        } else if (message.action === 'results') {
            results(message.data);
        } else if (message.action === 'resultsHide') {
            hideResults();
        } else if (message.action === 'hub:refresh') {
            // The server changed something under us — somebody joined, a squad
            // ended — so the open panel re-reads rather than showing a roster
            // that is already wrong.
            if (!settingsEl.classList.contains('hidden') && view !== 'settings') refreshHub();
        }
    });

    // The handshake. A message pushed before this page existed is lost, so the
    // page asks for its settings itself the moment it can.
    post('uiReady', {}, function (settings) {
        setUi(settings);

        if (built) refreshAll();
    });
}());
