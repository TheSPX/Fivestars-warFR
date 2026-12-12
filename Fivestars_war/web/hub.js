/* ═══════════════════════════════════════════════════════════════════════
   lofi_event — FiveStars hub components

   Draws the two server views of the /event panel (Squads, My squad) and the
   kit consent card with FiveStars components. app.js still owns the data:
   it polls, diffs, and calls FSHub.squads / FSHub.squad only when the state
   actually changed, passing an api object (act, ask, post, ...). Nothing in
   here talks to the server except through that api.

   Classes app.js rewrites in place are kept: .js-leave (leave countdown),
   .js-block (blocker text), .js-invite-left (invite timer).
   ═══════════════════════════════════════════════════════════════════════ */
(function () {
    'use strict';

    var P = {
        star: 'M12 2.8l2.75 5.9 6.45.75-4.75 4.4 1.25 6.35L12 17.05l-5.7 3.15 1.25-6.35L2.8 9.45l6.45-.75z',
        plus: 'M12 5v14M5 12h14',
        users: 'M16 20v-1.5a3.5 3.5 0 0 0-3.5-3.5h-5A3.5 3.5 0 0 0 4 18.5V20M10 11.5a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM20 20v-1.5a3.5 3.5 0 0 0-2.5-3.35M15.5 4.6a3.5 3.5 0 0 1 0 6.8',
        lock: 'M6.5 10.5h11a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1h-11a1 1 0 0 1-1-1v-8a1 1 0 0 1 1-1zM8.5 10.5V7.5a3.5 3.5 0 0 1 7 0v3',
        unlock: 'M6.5 10.5h11a1 1 0 0 1 1 1v8a1 1 0 0 1-1 1h-11a1 1 0 0 1-1-1v-8a1 1 0 0 1 1-1zM8.5 10.5V7.5a3.5 3.5 0 0 1 6.8-1.2',
        crown: 'M3.5 8.5l4.2 3.6L12 5l4.3 7.1 4.2-3.6-1.6 9.5H5.1zM5.5 20.5h13',
        send: 'M21 3L10 14M21 3l-7 18-4-7-7-4z',
        box: 'M3.5 7.5L12 3l8.5 4.5v9L12 21l-8.5-4.5zM3.5 7.5L12 12l8.5-4.5M12 12v9',
        shirt: 'M8 3.5L3.5 6.5l2 4 2-1V20.5h9V9.5l2 1 2-4L16 3.5c-.6 1.6-2.2 2.5-4 2.5s-3.4-.9-4-2.5z',
        flag: 'M5 21V4M5 4h11l-2 4 2 4H5',
        exit: 'M14 4h4a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2h-4M9 16l-4-4 4-4M5 12h11',
        kick: 'M16 20v-1.5a3.5 3.5 0 0 0-3.5-3.5h-5A3.5 3.5 0 0 0 4 18.5V20M10 11.5a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM17 9l4 4M21 9l-4 4',
        heart: 'M20.4 4.6a5.4 5.4 0 0 0-7.6 0L12 5.4l-.8-.8a5.4 5.4 0 1 0-7.6 7.6l8.4 8.4 8.4-8.4a5.4 5.4 0 0 0 0-7.6z',
        shield: 'M12 3l7.5 3v5.6c0 4.6-3.2 8.2-7.5 9.4-4.3-1.2-7.5-4.8-7.5-9.4V6z',
        clock: 'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM12 7.5V12l3 2',
        info: 'M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM12 16v-4.5M12 8h.01',
        check: 'M20 6L9 17l-5-5',
        x: 'M18 6L6 18M6 6l12 12',
        skull: 'M12 3a7.5 7.5 0 0 0-7.5 7.5c0 2.3 1 4.3 2.5 5.7V19a1.5 1.5 0 0 0 1.5 1.5h7A1.5 1.5 0 0 0 17 19v-2.8c1.5-1.4 2.5-3.4 2.5-5.7A7.5 7.5 0 0 0 12 3zM9.5 12.5h.01M14.5 12.5h.01',
        wifi: 'M2 8.8a15 15 0 0 1 20 0M5 12.4a10 10 0 0 1 14 0M8.5 15.9a5 5 0 0 1 7 0M12 19.5h.01',
        target: 'M12 20a8 8 0 1 0 0-16 8 8 0 0 0 0 16zM12 14.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5zM12 1.5v3M12 19.5v3M1.5 12h3M19.5 12h3'
    };

    function svg(name, cls) {
        var s = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
        s.setAttribute('viewBox', '0 0 24 24');
        s.setAttribute('class', 'fx-ic' + (cls ? ' ' + cls : ''));
        var p = document.createElementNS('http://www.w3.org/2000/svg', 'path');
        p.setAttribute('d', P[name] || P.info);
        p.setAttribute('fill', 'none');
        p.setAttribute('stroke', 'currentColor');
        p.setAttribute('stroke-width', '1.7');
        p.setAttribute('stroke-linecap', 'round');
        p.setAttribute('stroke-linejoin', 'round');
        s.appendChild(p);
        return s;
    }

    function h(tag, cls, parent, text) {
        var n = document.createElement(tag);
        if (cls) n.className = cls;
        if (text !== undefined && text !== null) n.textContent = text;
        if (parent) parent.appendChild(n);
        return n;
    }

    /* A FiveStars button: angled corners, icon, label, optional hint. The
       label is the LAST child on purpose: app.js rewrites leave.lastChild. */
    function button(parent, opts) {
        var b = h('button', 'fx-btn ' + (opts.kind || 'ghost') + (opts.cls ? ' ' + opts.cls : ''), parent);
        b.type = 'button';
        if (opts.icon) b.appendChild(svg(opts.icon));
        if (opts.hint) h('small', null, b, opts.hint);
        h('span', null, b, opts.label);
        if (opts.disabled) b.disabled = true;
        if (opts.onClick) b.addEventListener('click', opts.onClick);
        return b;
    }

    function pips(parent, count, size, color) {
        var row = h('div', 'fx-pips', parent);
        for (var i = 0; i < size; i++) {
            var p = h('i', i < count ? 'on' : '', row);
            if (i < count && color) p.style.background = color;
        }
        return row;
    }

    function badge(parent, text, kind) {
        return h('span', 'fx-badge' + (kind ? ' ' + kind : ''), parent, text);
    }

    function head(parent, kicker, title) {
        var w = h('div', 'fx-head', parent);
        h('span', 'fx-kicker', w, kicker);
        if (title) h('h2', null, w, title);
        return w;
    }

    function itemImage(name) {
        return 'nui://ox_inventory/web/images/' + name + '.png';
    }

    function loadoutRow(parent, loadout, compact) {
        var items = (loadout && loadout.items) || [];
        var wrap = h('div', 'fx-items' + (compact ? ' compact' : ''), parent);

        if (!items.length) {
            ((loadout && loadout.summary) || []).forEach(function (line) { h('div', 'fx-item text', wrap, line); });
            return wrap;
        }

        items.forEach(function (it, i) {
            var cell = h('div', 'fx-item', wrap);
            cell.style.animationDelay = (i * 0.04) + 's';
            var pic = h('div', 'fx-item-pic', cell);
            var img = h('img', null, pic);
            img.alt = '';
            img.src = itemImage(it.name);
            img.onerror = function () { img.remove(); pic.appendChild(svg('box')); };
            h('b', 'fx-item-n', cell, 'x' + it.count);
            h('span', 'fx-item-l', cell, it.label || it.name);
        });
        return wrap;
    }

    /* The consent card: what you get, what happens to what you hold. */
    function kitNode(hub) {
        var n = h('div', 'fx-kit');
        h('div', 'fx-kit-k', n, (hub.loadout && hub.loadout.label ? hub.loadout.label + ' loadout' : 'Event loadout'));
        loadoutRow(n, hub.loadout, true);

        var rules = h('ul', 'fx-rules', n);
        function rule(icon, text) { var li = h('li', null, rules); li.appendChild(svg(icon)); h('span', null, li, text); }

        rule('shirt', 'You are dressed in the squad outfit.');
        rule('shield', 'Your own inventory is stored first and handed back when you leave.');
        if (hub.returnDelay > 0) rule('clock', 'It returns ' + hub.returnDelay + 's after you leave, not instantly.');
        if (hub.combatLock > 0) rule('target', 'You cannot leave for ' + hub.combatLock + 's after being in a fight.');
        return n;
    }

    function kitPrompt(api, title, confirm, done) {
        api.ask({ title: title, node: kitNode(api.hub), confirm: confirm, wide: true }, done);
    }

    function passwordThen(api, name, needs, then) {
        if (!needs) return then('');
        api.ask({
            title: name,
            text: 'This squad is password protected.',
            confirm: 'Continue',
            fields: [{ key: 'password', label: 'Password', type: 'password' }]
        }, function (v) { then(v.password); });
    }

    /* ── header status (called on every poll) ────────────────────────── */
    var statusEl = null;

    function status(hub) {
        if (!statusEl) {
            var headEl = document.querySelector('#settings .sheet-head');
            if (!headEl) return;
            statusEl = h('div', 'fx-status');
            headEl.insertBefore(statusEl, headEl.querySelector('.dot-dirty'));
        }

        statusEl.innerHTML = '';
        if (!hub) return;

        var live = hub.round && hub.round.active;
        var s1 = h('span', 'fx-chip' + (live ? ' live' : ''), statusEl);
        h('i', null, s1);
        h('span', null, s1, live ? 'Round live · ' + (hub.round.standing || 0) + ' standing' : 'Lobby open');

        if (hub.squad) {
            var s2 = h('span', 'fx-chip', statusEl);
            s2.style.setProperty('--c', hub.squad.colorHex || '');
            h('i', 'sq', s2);
            h('span', null, s2, hub.squad.name);
        } else {
            h('span', 'fx-chip', statusEl, (hub.list || []).length + ' squads');
        }
    }

    /* ── Squads view (not in a squad) ────────────────────────────────── */
    function squads(root, api) {
        var hub = api.hub;
        var stop = api.blocker();

        // hero
        var hero = h('section', 'fx-hero', root);
        var heroText = h('div', 'fx-hero-text', hero);
        h('span', 'fx-kicker', heroText, 'FiveStars event');
        h('h2', null, heroText, 'Raise a squad. Fight for the last circle.');
        h('p', null, heroText, 'Joining stores your inventory and hands you the event kit. Everyone fights with the same gear.');

        var heroActs = h('div', 'fx-hero-acts', heroText);
        if (hub.canCreate) {
            button(heroActs, {
                kind: 'primary', icon: 'plus', label: 'Create a squad', hint: 'Your outfit becomes the uniform',
                disabled: !!stop,
                onClick: function () {
                    api.ask({
                        title: 'Create a squad',
                        text: 'Whatever you are wearing right now becomes the squad outfit.',
                        confirm: 'Continue',
                        fields: [
                            { key: 'name', label: 'Squad name', maxlength: 24, placeholder: 'e.g. Bravo' },
                            { key: 'size', label: 'Max members', type: 'number', value: hub.maxSize, min: 1, max: hub.maxSize },
                            { key: 'password', label: 'Password (optional)', type: 'password' }
                        ]
                    }, function (values) {
                        var go = function () { api.act('create', [values]); };
                        if (hub.kitOnJoin) kitPrompt(api, 'Create ' + (values.name || 'the squad'), 'Create and kit up', go); else go();
                    });
                }
            });
        }

        var kitBox = h('div', 'fx-hero-kit', hero);
        h('span', 'fx-kicker', kitBox, 'You will carry');
        loadoutRow(kitBox, hub.loadout, true);

        // blocker
        if (stop) {
            var note = h('div', 'fx-notice', root);
            note.appendChild(svg('clock'));
            h('span', 'js-block', note, stop);
        }

        // invite ticket
        var inv = hub.invite;
        if (inv) {
            var t = h('section', 'fx-ticket', root);
            var tl = h('div', 'fx-ticket-l', t);
            tl.appendChild(svg('send'));
            var tb = h('div', 'fx-ticket-b', t);
            h('span', 'fx-kicker', tb, 'Squad invite');
            h('b', null, tb, inv.name);
            h('small', 'js-invite-left', tb, 'From ' + (inv.from || 'someone') + ' · lapses in ' + inv.left + 's');
            var ta = h('div', 'fx-ticket-a', t);
            button(ta, { kind: 'ghost', label: 'Decline', onClick: function () { api.post('hubInviteClear', {}, function () { api.refreshHub(); }); } });
            button(ta, {
                kind: 'primary', icon: 'check', label: 'Accept', disabled: !!stop,
                onClick: function () {
                    passwordThen(api, inv.name, inv.needsPassword, function (pw) {
                        kitPrompt(api, 'Join ' + inv.name, 'Join and kit up', function () {
                            api.act('join', [inv.id, pw || ''], function (r) { if (r && r.ok) api.post('hubInviteClear', {}); });
                        });
                    });
                }
            });
        }

        // squad grid
        var list = hub.list || [];
        head(root, 'Open squads · ' + list.length);

        if (!list.length) {
            var empty = h('div', 'fx-empty', root);
            empty.appendChild(svg('users'));
            h('b', null, empty, 'No squads yet');
            h('span', null, empty, hub.canCreate ? 'Create the first one and invite your crew.' : 'Wait for a leader to raise one.');
            return;
        }

        var grid = h('div', 'fx-grid', root);
        list.forEach(function (sq, i) {
            var full = sq.count >= sq.size;
            var tile = h('div', 'fx-tile' + (full || !sq.open ? ' closed' : ''), grid);
            tile.style.setProperty('--c', sq.colorHex || '#c9577a');
            tile.style.animationDelay = (i * 0.05) + 's';

            var top = h('div', 'fx-tile-top', tile);
            h('b', 'fx-tile-name', top, sq.name);
            if (sq.hasPassword) top.appendChild(svg('lock', 'lock'));
            badge(top, sq.state === 'active' ? 'Active' : 'Lobby', sq.state === 'active' ? 'live' : '');

            var meta = h('div', 'fx-tile-meta', tile);
            var lead = h('span', null, meta);
            lead.appendChild(svg('crown'));
            h('span', null, lead, sq.leaderName);
            h('span', 'fx-count', meta, sq.count + '/' + sq.size);

            pips(tile, sq.count, Math.min(sq.size, 12), sq.colorHex);

            button(tile, {
                kind: full || !sq.open ? 'ghost' : 'solid', cls: 'wide',
                label: full ? 'Full' : !sq.open ? 'Locked' : 'Join squad',
                icon: full || !sq.open ? 'lock' : 'plus',
                disabled: !!stop || !sq.open || full,
                onClick: function () {
                    passwordThen(api, sq.name, sq.hasPassword, function (pw) {
                        var go = function () { api.act('join', [sq.id, pw || '']); };
                        if (hub.kitOnJoin) kitPrompt(api, 'Join ' + sq.name, 'Join and kit up', go); else go();
                    });
                }
            });
        });
    }

    /* ── My squad view ───────────────────────────────────────────────── */
    function memberState(m) {
        if (m.eliminated) return ['Out', 'bad'];
        if (!m.online) return [m.graceLeft > 0 ? 'Reconnecting ' + m.graceLeft + 's' : 'Offline', 'off'];
        if (m.dead) return ['Down', 'bad'];
        if (m.ready) return ['Kitted', 'ok'];
        return ['Lobby', ''];
    }

    function hpBar(parent, value) {
        var bar = h('div', 'fx-hp', parent);
        var v = Math.max(0, Math.min(100, value || 0));
        for (var i = 0; i < 10; i++) {
            var seg = h('i', null, bar);
            var fill = Math.max(0, Math.min(1, (v - i * 10) / 10));
            seg.style.setProperty('--f', fill);
        }
        bar.classList.toggle('bad', v <= 25);
        bar.classList.toggle('warn', v > 25 && v <= 55);
        return bar;
    }

    function squad(root, api) {
        var hub = api.hub;
        var sq = hub.squad;
        var color = sq.colorHex || '#c9577a';
        var mine = null;

        root.style.setProperty('--c', color);

        // banner
        var ban = h('section', 'fx-sq', root);
        var left = h('div', 'fx-sq-l', ban);
        h('span', 'fx-kicker', left, (sq.colorName ? sq.colorName + ' squad' : 'Your squad') + (sq.isLeader ? ' · you lead' : ''));
        h('h2', null, left, sq.name);
        var line = h('div', 'fx-sq-line', left);
        badge(line, sq.state === 'active' ? 'Active' : 'Lobby', sq.state === 'active' ? 'live' : '');
        badge(line, sq.open ? 'Open' : 'Locked', sq.open ? '' : 'muted');
        if (sq.hasPassword) badge(line, 'Password', 'muted');
        if (sq.recapturing) badge(line, 'Editing outfit', 'warn');

        var right = h('div', 'fx-sq-r', ban);
        var big = h('div', 'fx-sq-count', right);
        h('b', null, big, sq.count);
        h('span', null, big, '/' + sq.size);
        h('small', null, right, (sq.readyCount || 0) + ' kitted');
        pips(right, sq.count, Math.min(sq.size, 12), color);

        // roster
        head(root, 'Roster');
        var roster = h('div', 'fx-roster', root);

        (sq.members || []).forEach(function (m, i) {
            if (m.me) mine = m;
            var st = memberState(m);
            var slot = h('div', 'fx-slot s-' + (st[1] || 'lobby') + (m.me ? ' me' : ''), roster);
            slot.style.animationDelay = (i * 0.04) + 's';

            var num = h('div', 'fx-slot-n', slot);
            h('b', null, num, m.slot);

            var body = h('div', 'fx-slot-b', slot);
            var nm = h('div', 'fx-slot-name', body);
            h('span', null, nm, m.name);
            if (m.leader) nm.appendChild(svg('crown', 'crown'));
            if (m.me) h('em', null, nm, 'you');

            var sub = h('div', 'fx-slot-sub', body);
            badge(sub, st[0], st[1]);
            if ((m.kills || 0) + (m.deaths || 0) > 0 || m.eliminated) h('span', 'kd', sub, (m.kills || 0) + 'K  ' + (m.deaths || 0) + 'D');
            if (m.rejoinLimit > 0 && m.rejoins > 0) h('span', 'kd', sub, m.rejoins + '/' + m.rejoinLimit + ' rejoins');

            if (typeof m.health === 'number' && m.online && !m.eliminated) hpBar(body, m.health);

            if (sq.isLeader && !m.me) {
                var acts = h('div', 'fx-slot-a', slot);
                var pr = h('button', 'fx-icon', acts); pr.type = 'button'; pr.title = 'Make leader'; pr.appendChild(svg('crown'));
                pr.addEventListener('click', function () {
                    api.ask({ title: 'Make ' + m.name + ' leader?', text: 'You stay in the squad as a member.', confirm: 'Promote' },
                        function () { api.act('promote', [m.cid]); });
                });
                var kk = h('button', 'fx-icon bad', acts); kk.type = 'button'; kk.title = 'Remove from squad'; kk.appendChild(svg('kick'));
                kk.addEventListener('click', function () {
                    api.ask({ title: 'Remove ' + m.name + '?', text: 'Their gear comes back after the return delay, same as leaving.', confirm: 'Remove', danger: true },
                        function () { api.act('kick', [m.cid]); });
                });
            }
        });

        // empty seats
        for (var e = (sq.members || []).length; e < Math.min(sq.size, 12); e++) {
            var es = h('div', 'fx-slot empty', roster);
            h('div', 'fx-slot-n', es).appendChild(svg('plus'));
            h('div', 'fx-slot-b', es, 'Open seat');
        }

        if (mine && !mine.ready) {
            var note = h('div', 'fx-notice', root);
            note.appendChild(svg('info'));
            h('span', null, note, 'You are in the squad but not kitted yet.');
        }

        // command deck
        if (sq.isLeader) {
            head(root, 'Leader commands');
            var deck = h('div', 'fx-deck', root);

            function cmd(icon, label, hint, fn, cls) {
                var c = h('button', 'fx-cmd' + (cls ? ' ' + cls : ''), deck);
                c.type = 'button';
                c.appendChild(svg(icon));
                h('b', null, c, label);
                h('small', null, c, hint);
                c.addEventListener('click', fn);
            }

            cmd('send', 'Invite', 'Nearby or by id', function () {
                api.post('hubNearby', {}, function (near) {
                    api.ask({
                        title: 'Invite a player',
                        text: 'Anyone within ' + Math.round(hub.inviteRange || 25) + ' m who is not in a squad.',
                        confirm: 'Invite by id',
                        list: (near || []).map(function (p) { return { label: p.name, sub: p.distance + ' m', value: p.sid }; }),
                        emptyText: 'Nobody nearby.',
                        onPick: function (sid) { api.act('invite', [sid]); },
                        fields: [{ key: 'id', label: 'Or a server id', type: 'number', min: 1 }]
                    }, function (v) { if (v.id) api.act('invite', [v.id]); });
                });
            });
            cmd('box', 'Resupply', 'Top everyone up', function () { api.act('resupply', []); });
            cmd(sq.open ? 'lock' : 'unlock', sq.open ? 'Lock' : 'Unlock', sq.open ? 'Stop new joins' : 'Allow joins', function () { api.act('lock', [!sq.open]); });
            cmd('shirt', sq.recapturing ? 'Save outfit' : 'Outfit', sq.recapturing ? 'Apply what you wear' : 'Change the uniform', function () { api.act('recapture', []); }, sq.recapturing ? 'warn' : '');
            cmd('flag', 'Disband', 'End the squad', function () {
                api.ask({ title: 'Disband ' + sq.name + '?', text: 'Everyone is emptied now and gets their own inventory back after the return delay.', confirm: 'Disband', danger: true },
                    function () { api.act('disband', []); });
            }, 'bad');
        }

        // loadout + leave
        var foot = h('section', 'fx-sq-foot', root);
        var kit = h('div', 'fx-sq-kit', foot);
        h('span', 'fx-kicker', kit, 'Squad kit');
        loadoutRow(kit, sq.loadout || hub.loadout, true);

        var wait = sq.combatLeft || 0;
        var leave = button(foot, {
            kind: 'danger', icon: 'exit', cls: 'js-leave' + (wait > 0 ? '' : ' on'),
            label: wait > 0 ? 'Leave (' + wait + 's)' : 'Leave',
            disabled: wait > 0,
            onClick: function () {
                api.ask({
                    title: 'Leave ' + sq.name + '?',
                    text: hub.returnDelay > 0 ? 'You are emptied immediately and your own inventory returns ' + hub.returnDelay + 's later.' : 'Your own inventory comes back.',
                    confirm: 'Leave', danger: true
                }, function () { api.act('leave', []); });
            }
        });
        return leave;
    }

    /* ── Q / E tab switching, bumper caps and the key-hint bar ──────── */
    function decorate() {
        var tabs = document.querySelector('#settings .tabs');
        if (!tabs || !tabs.querySelector('button')) return;

        if (!tabs.querySelector('.fx-bumper.q')) {
            var q = h('span', 'fx-bumper q', null, 'Q');
            tabs.insertBefore(q, tabs.querySelector('button'));
        }
        if (!tabs.querySelector('.fx-bumper.e')) h('span', 'fx-bumper e', tabs, 'E');

        var foot = document.querySelector('#settings .sheet-foot');
        if (foot && !foot.querySelector('.fx-hint')) {
            var hint = h('span', 'fx-hint');
            h('kbd', null, hint, 'Q');
            h('kbd', null, hint, 'E');
            h('span', null, hint, 'Switch tab');
            foot.insertBefore(hint, foot.children[1] || null);
        }
        return true;
    }

    function cycle(dir) {
        var buttons = Array.prototype.filter.call(document.querySelectorAll('#settings .tabs button'), function (b) {
            return b.style.display !== 'none';
        });
        if (buttons.length < 2) return;
        var at = 0;
        buttons.forEach(function (b, i) { if (b.classList.contains('on')) at = i; });
        buttons[(at + dir + buttons.length) % buttons.length].click();
    }

    document.addEventListener('keydown', function (e) {
        var panel = document.getElementById('settings');
        if (!panel || panel.classList.contains('hidden')) return;
        if (document.querySelector('#settings .modal.open')) return;
        var t = e.target && e.target.tagName;
        if (t === 'INPUT' || t === 'TEXTAREA') return;

        var k = (e.key || '').toLowerCase();
        if (k === 'q') { e.preventDefault(); cycle(-1); }
        else if (k === 'e') { e.preventDefault(); cycle(1); }
    });

    // The tab buttons are built by app.js the first time the panel opens.
    // Stops watching once decorated, so HUD and feed updates cost nothing here.
    var watcher = new MutationObserver(function () { if (decorate()) watcher.disconnect(); });
    watcher.observe(document.getElementById('settings') || document.documentElement, { childList: true, subtree: true });

    window.FSHub = { squads: squads, squad: squad, status: status, kitNode: kitNode };

    /* ── browser preview: index.html?hubdemo=squads|squad|kit ─────────── */
    var demo = (location.search.match(/hubdemo=(\w+)/) || [])[1];
    if (!demo || window.GetParentResourceName) return;

    var items = [
        { name: 'WEAPON_PISTOL_MK2', count: 1, label: 'Pistol MK2' }, { name: 'ammo-9', count: 4000, label: '9mm Ammo' },
        { name: 'oxy', count: 30, label: 'Oxy' }, { name: 'armour', count: 20, label: 'Bulletproof Vest' },
        { name: 'radio', count: 1, label: 'Radio' }, { name: 'sandwich', count: 50, label: 'Sandwich' }, { name: 'water', count: 50, label: 'Water' }
    ];
    var loadout = { label: 'Standard', items: items, summary: [] };
    var base = { canCreate: true, cooldown: 0, pendingReturn: 0, kitOnJoin: true, returnDelay: 60, combatLock: 30, maxSize: 10,
        inviteRange: 25, loadout: loadout, round: { enabled: true, active: demo === 'squad', standing: 3 } };
    var state = demo === 'squad' ? Object.assign({}, base, {
        squad: { id: 1, name: 'Bravo', state: 'active', size: 6, count: 5, readyCount: 4, open: true, hasPassword: false, colorHex: '#6f9fdc',
            colorName: 'Blue', isLeader: true, combatLeft: 12, loadout: loadout, members: [
                { slot: 1, cid: 'A', name: 'Lee Park', leader: true, ready: true, online: true, health: 92, kills: 3, deaths: 0, me: true },
                { slot: 2, cid: 'B', name: 'Anna Hale', ready: true, online: true, health: 48, kills: 5, deaths: 1 },
                { slot: 3, cid: 'C', name: 'John Shaft', ready: true, online: true, health: 18, kills: 1, deaths: 1 },
                { slot: 4, cid: 'D', name: 'Dale Owen', ready: true, online: true, health: 0, dead: true, eliminated: true, kills: 0, deaths: 1 },
                { slot: 5, cid: 'E', name: 'Chris Bell', ready: false, online: false, graceLeft: 340, rejoins: 1, rejoinLimit: 2 }
            ] } }) : Object.assign({}, base, {
        invite: { id: 3, name: 'Delta', from: 'Nina Cole', left: 84, needsPassword: false },
        list: [
            { id: 1, name: 'Alpha', count: 4, size: 6, open: true, state: 'lobby', colorHex: '#e0646f', leaderName: 'Mike Lowrey' },
            { id: 2, name: 'Bravo', count: 6, size: 6, open: true, state: 'active', colorHex: '#6f9fdc', leaderName: 'Lee Park' },
            { id: 3, name: 'Delta', count: 2, size: 8, open: true, hasPassword: true, state: 'lobby', colorHex: '#dcc06c', leaderName: 'Nina Cole' },
            { id: 4, name: 'Cobra', count: 3, size: 4, open: false, state: 'lobby', colorHex: '#6fc08a', leaderName: 'Leo Hart' }
        ] });

    var realFetch = window.fetch;
    window.fetch = function (url, opts) {
        var m = String(url).match(/^https:\/\/lofi_event\/(\w+)/);
        if (!m) return realFetch.apply(this, arguments);
        var body = m[1] === 'hubState' ? state : m[1] === 'uiReady' ? {} : m[1] === 'hubNearby' ? [{ name: 'Kai Wells', distance: 6, sid: 12 }] : { ok: true };
        return Promise.resolve({ json: function () { return Promise.resolve(body); } });
    };

    document.addEventListener('DOMContentLoaded', function () {
        document.body.style.background = 'url(img/timelapse-start.webp) center / cover';
        setTimeout(function () {
            window.postMessage({ action: 'settings', data: {}, view: demo === 'squad' ? 'squad' : 'squads' }, '*');
            if (demo === 'kit') setTimeout(function () { document.querySelector('.fx-hero .fx-btn.primary').click(); }, 700);
        }, 100);
    });
}());
