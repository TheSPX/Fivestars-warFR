/* ═══════════════════════════════════════════════════════════════════════
   lofi_event — FiveStars experience layer

   Listens to the same NUI messages app.js does and turns the round into a
   sequence of moments:
     intro      who is fighting, letterbox, then a ring countdown and GO
     announce   every server announcement as an animated callout
     fx         first blood, streaks, squad wiped (side cards) and your own
                multi-kills (centre punch)
     zone       a card when the circle starts closing
     Eliminated a personal screen
     results    the per-squad statistics board

   Display only: nothing here takes NUI focus or decides anything. The old
   countdown, banner and results board are hidden by fivestars.css.
   ═══════════════════════════════════════════════════════════════════════ */
(function () {
    'use strict';

    var SVG = {
        star: '<path d="M12 2.8l2.75 5.9 6.45.75-4.75 4.4 1.25 6.35L12 17.05l-5.7 3.15 1.25-6.35L2.8 9.45l6.45-.75z" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round" pathLength="80"/>',
        starFill: '<path d="M12 2.8l2.75 5.9 6.45.75-4.75 4.4 1.25 6.35L12 17.05l-5.7 3.15 1.25-6.35L2.8 9.45l6.45-.75z" fill="currentColor"/>',
        crown: '<path d="M3.5 8.5l4.2 3.6L12 5l4.3 7.1 4.2-3.6-1.6 9.5H5.1z" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linejoin="round"/><path d="M5.5 20.5h13" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/>',
        drop: '<path d="M12 3.2s6.2 6.8 6.2 11.2a6.2 6.2 0 0 1-12.4 0C5.8 10 12 3.2 12 3.2z" fill="currentColor"/>',
        bolt: '<path d="M13.2 2.5L5 13.4h6.1l-1.3 8.1 8.2-11.1h-6.1z" fill="currentColor"/>',
        skull: '<path d="M12 3a7.5 7.5 0 0 0-7.5 7.5c0 2.3 1 4.3 2.5 5.7V19a1.5 1.5 0 0 0 1.5 1.5h7A1.5 1.5 0 0 0 17 19v-2.8c1.5-1.4 2.5-3.4 2.5-5.7A7.5 7.5 0 0 0 12 3z" fill="currentColor"/><circle cx="9" cy="11" r="1.7" fill="#0d0b0f"/><circle cx="15" cy="11" r="1.7" fill="#0d0b0f"/><path d="M11 15.2h2" stroke="#0d0b0f" stroke-width="1.4" stroke-linecap="round"/>',
        target: '<circle cx="12" cy="12" r="8" fill="none" stroke="currentColor" stroke-width="1.6"/><circle cx="12" cy="12" r="3" fill="currentColor"/><path d="M12 1.5v4M12 18.5v4M1.5 12h4M18.5 12h4" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/>',
        ring: '<circle cx="12" cy="12" r="8.5" fill="none" stroke="currentColor" stroke-width="1.6" stroke-dasharray="3 2.4"/><circle cx="12" cy="12" r="4" fill="none" stroke="currentColor" stroke-width="1.6"/>',
        flame: '<path d="M12 2.5c1 3.6 5.5 5.6 5.5 10.6a5.5 5.5 0 0 1-11 0c0-2.4 1.1-4 2.3-5.2.2 1.7 1 2.8 2.2 3.4-.4-3.4.3-6.3 1-8.8z" fill="currentColor"/>',
        medal: '<path d="M12 2.5l8.2 4.75v9.5L12 21.5l-8.2-4.75v-9.5z" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round"/>',
        clock: '<circle cx="12" cy="12" r="8.5" fill="none" stroke="currentColor" stroke-width="1.6"/><path d="M12 7.5V12l3 2" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/>'
    };

    function icon(name, cls) {
        return '<svg viewBox="0 0 24 24"' + (cls ? ' class="' + cls + '"' : '') + '>' + (SVG[name] || '') + '</svg>';
    }

    function esc(s) {
        return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
            return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
        });
    }

    function clock(sec) {
        var s = Math.max(0, Math.round(sec || 0));
        return Math.floor(s / 60) + ':' + ('0' + (s % 60)).slice(-2);
    }

    function ordinal(n) {
        var t = n % 100;
        if (t >= 11 && t <= 13) return n + 'th';
        return n + (['th', 'st', 'nd', 'rd'][n % 10] || 'th');
    }

    function tint(hex, a) {
        var v = String(hex || '').replace('#', '');
        if (v.length === 3) v = v[0] + v[0] + v[1] + v[1] + v[2] + v[2];
        if (!/^[0-9a-f]{6}$/i.test(v)) return 'rgba(201,87,122,' + a + ')';
        return 'rgba(' + parseInt(v.slice(0, 2), 16) + ',' + parseInt(v.slice(2, 4), 16) + ',' + parseInt(v.slice(4, 6), 16) + ',' + a + ')';
    }

    /* ── scaffold ─────────────────────────────────────────────────────── */
    var root = document.createElement('div');
    root.className = 'fs';
    root.innerHTML =
        '<div class="fs-intro" id="fsIntro">' +
            '<div class="fs-bar t"></div><div class="fs-bar b"></div>' +
            '<div class="fs-intro-head">' +
                '<div class="fs-intro-kicker mono" id="fsIntroKick">FiveStars Event</div>' +
                '<div class="fs-intro-title" id="fsIntroTitle">Last squad standing</div>' +
                '<div class="fs-intro-line"></div>' +
            '</div>' +
            '<div class="fs-vs" id="fsVs"></div>' +
        '</div>' +
        '<div class="fs-count" id="fsCount">' +
            '<svg viewBox="0 0 120 120"><g class="ticks" id="fsTicks"></g>' +
            '<circle class="trk" cx="60" cy="60" r="52" pathLength="100"/>' +
            '<circle class="arc" id="fsArc" cx="60" cy="60" r="52" pathLength="100"/></svg>' +
            '<div class="fs-count-n" id="fsCountN"></div>' +
        '</div>' +
        '<div class="fs-callout" id="fsCallout">' +
            icon('star', 'fs-callout-star') +
            '<div class="fs-callout-t" id="fsCalloutT"></div>' +
            '<div class="fs-callout-rule"></div>' +
            '<div class="fs-callout-s" id="fsCalloutS"></div>' +
        '</div>' +
        '<div class="fs-cards" id="fsCards"></div>' +
        '<div class="fs-multi" id="fsMulti"><div class="fs-multi-t" id="fsMultiT"></div><div class="fs-multi-n" id="fsMultiN"></div></div>' +
        '<div class="fs-dead" id="fsDead"><div class="fs-dead-c"><div class="fs-dead-t">Eliminated</div><div class="fs-dead-s" id="fsDeadS"></div></div></div>' +
        '<div class="fs-res" id="fsRes"></div>';
    document.body.appendChild(root);

    var $ = function (id) { return document.getElementById(id); };

    // countdown ticks around the ring
    (function () {
        var g = $('fsTicks'), out = '';
        for (var i = 0; i < 60; i++) {
            var a = i / 60 * Math.PI * 2, r1 = 57, r2 = i % 5 === 0 ? 54 : 55.5;
            out += '<line x1="' + (60 + Math.cos(a) * r1).toFixed(2) + '" y1="' + (60 + Math.sin(a) * r1).toFixed(2) +
                '" x2="' + (60 + Math.cos(a) * r2).toFixed(2) + '" y2="' + (60 + Math.sin(a) * r2).toFixed(2) + '"/>';
        }
        g.innerHTML = out;
    }());

    /* ── intro + countdown ────────────────────────────────────────────── */
    var introTimer = null, countTimer = null;

    function intro(fx) {
        var squads = fx.squads || [];
        var vs = $('fsVs');
        var html = '';

        $('fsIntroKick').textContent = 'FiveStars Event · ' + squads.length + ' squads · ' + (fx.players || 0) + ' players';
        $('fsIntroTitle').textContent = 'Last squad standing';

        squads.forEach(function (s, i) {
            if (i > 0) html += '<span class="fs-vs-sep" style="animation-delay:' + (0.9 + i * 0.12) + 's">VS</span>';
            html += '<div class="fs-vs-chip" style="--c:' + esc(s.color || '#c9577a') + ';animation-delay:' + (0.85 + i * 0.12) + 's">' +
                '<b>' + esc(s.name) + '</b><span>' + (s.size || 0) + 'P</span></div>';
        });
        vs.innerHTML = html;

        var el = $('fsIntro');
        el.classList.remove('on');
        void el.offsetWidth;
        el.classList.add('on');

        clearTimeout(introTimer);
        introTimer = setTimeout(function () { el.classList.remove('on'); }, Math.max(3, (fx.seconds || 6)) * 1000 + 600);
    }

    function countdown(seconds) {
        var wrap = $('fsCount'), n = $('fsCountN'), arc = $('fsArc');
        var left = seconds;

        clearInterval(countTimer);
        wrap.classList.remove('go', 'last');
        wrap.classList.add('on');

        function beat() {
            if (left <= 0) {
                clearInterval(countTimer);
                wrap.classList.add('go');
                n.textContent = 'GO';
                arc.classList.remove('tick');
                setTimeout(function () { wrap.classList.remove('on', 'go', 'last'); $('fsIntro').classList.remove('on'); }, 900);
                return;
            }

            wrap.classList.toggle('last', left <= 3);
            n.textContent = left;
            n.classList.remove('beat'); arc.classList.remove('tick');
            void n.offsetWidth;
            n.classList.add('beat'); arc.classList.add('tick');
            left -= 1;
        }

        beat();
        countTimer = setInterval(beat, 1000);
    }

    /* ── callouts (queued, one at a time) ─────────────────────────────── */
    var queue = [], busy = false;

    function callout(title, sub) {
        if (queue.length >= 4) queue.shift();
        queue.push([title, sub]);
        if (!busy) nextCallout();
    }

    function nextCallout() {
        var item = queue.shift();
        if (!item) { busy = false; return; }

        busy = true;
        var el = $('fsCallout');
        $('fsCalloutT').textContent = item[0];
        $('fsCalloutS').textContent = item[1] || '';
        el.classList.remove('on');
        void el.offsetWidth;
        el.classList.add('on');
        setTimeout(nextCallout, 3400);
    }

    /* ── side cards ───────────────────────────────────────────────────── */
    function card(opts) {
        var host = $('fsCards');
        var life = opts.life || 5;
        var el = document.createElement('div');

        el.className = 'fs-card';
        el.style.setProperty('--c', opts.color || '#c9577a');
        el.style.setProperty('--life', life + 's');
        el.innerHTML = '<div class="fs-card-ic">' + icon(opts.icon) + '</div><div>' +
            '<div class="fs-card-k">' + esc(opts.kicker) + '</div>' +
            '<div class="fs-card-t">' + opts.title + '</div>' +
            (opts.sub ? '<div class="fs-card-s">' + esc(opts.sub) + '</div>' : '') + '</div>';
        host.insertBefore(el, host.firstChild);

        while (host.children.length > 4) host.removeChild(host.lastChild);

        setTimeout(function () {
            el.classList.add('out');
            setTimeout(function () { if (el.parentNode) el.parentNode.removeChild(el); }, 420);
        }, life * 1000);
    }

    var MULTI = { 2: 'Double kill', 3: 'Triple kill', 4: 'Quad kill', 5: 'Rampage' };

    function multi(n) {
        var el = $('fsMulti'), pips = '';
        $('fsMultiT').textContent = MULTI[n] || (n >= 5 ? 'Unstoppable' : 'Kill');
        for (var i = 0; i < Math.min(n, 8); i++) pips += '<i style="animation-delay:' + (0.15 + i * 0.07) + 's"></i>';
        $('fsMultiN').innerHTML = pips;
        el.classList.remove('on');
        void el.offsetWidth;
        el.classList.add('on');
    }

    function fx(d) {
        if (!d || !d.type) return;

        if (d.type === 'intro') intro(d);
        else if (d.type === 'firstblood') card({ icon: 'drop', kicker: 'First blood', color: d.color,
            title: '<em>' + esc(d.name) + '</em>', sub: d.squad ? d.squad : '' });
        else if (d.type === 'streak') card({ icon: 'flame', kicker: d.n + ' kill streak', color: d.color,
            title: '<em>' + esc(d.name) + '</em> is on fire', sub: d.squad || '' });
        else if (d.type === 'squadout') card({ icon: 'skull', kicker: 'Squad wiped · ' + ordinal(d.place || 0), color: d.color, life: 6,
            title: '<em>' + esc(d.name) + '</em> eliminated',
            sub: (d.left || 0) + (d.left === 1 ? ' squad' : ' squads') + ' left · ' + (d.kills || 0) + ' kills' });
        else if (d.type === 'multi') multi(d.n || 2);
    }

    /* ── zone: a card when it starts closing ──────────────────────────── */
    var lastZone = null;

    function zone(z) {
        if (z && z.active && z.shrinking && !(lastZone && lastZone.shrinking)) {
            card({ icon: 'ring', kicker: 'Zone ' + (z.phase || 0) + ' of ' + (z.phases || 0), title: 'The circle is <em>closing</em>',
                sub: 'Move inside · ' + clock(z.left), life: 6 });
        }
        lastZone = z && z.active ? z : null;
    }

    /* ── eliminated ───────────────────────────────────────────────────── */
    var deadTimer = null;

    function dead(sub) {
        var el = $('fsDead');
        $('fsDeadS').textContent = sub || '';
        el.classList.remove('on');
        void el.offsetWidth;
        el.classList.add('on');
        clearTimeout(deadTimer);
        deadTimer = setTimeout(function () { el.classList.remove('on'); }, 4500);
    }

    /* ── results: per-squad statistics ────────────────────────────────── */
    var resTimer = null;
    var MEDAL = ['var(--fs-gold)', 'var(--fs-silver)', 'var(--fs-bronze)'];

    function boardFrom(data) {
        if (data.board && data.board.length) return data.board;

        // Older server payload: build what we can from the top lists.
        return (data.squads || []).map(function (s, i) {
            var members = (data.killers || []).filter(function (k) { return k.squad === s.name; }).map(function (k) {
                return { name: k.name, kills: k.kills, deaths: k.deaths || 0, streak: 0, alive: !k.eliminated, survived: data.duration };
            });
            return { place: i + 1, name: s.name, colorHex: s.colorHex, kills: s.kills || 0, alive: s.alive || 0,
                deaths: 0, size: members.length || s.alive || 0, survived: data.duration, members: members };
        });
    }

    function countUp(el, to, delay) {
        to = Number(to) || 0;
        if (to <= 0) { el.textContent = '0'; return; }
        var start = null, dur = 700;
        el.textContent = '0';
        setTimeout(function () {
            function step(t) {
                if (!start) start = t;
                var p = Math.min(1, (t - start) / dur);
                el.textContent = Math.round(to * (1 - Math.pow(1 - p, 3)));
                if (p < 1) requestAnimationFrame(step);
            }
            requestAnimationFrame(step);
        }, delay);
    }

    function results(data) {
        data = data || {};
        var board = boardFrom(data);
        var you = data.you || {};
        var decided = data.decided !== false;
        var won = !!you.won;
        var top = board[0];
        var winColor = (top && top.colorHex) || '#c9577a';
        var el = $('fsRes');
        var life = 30;

        el.classList.toggle('won', won);
        el.style.setProperty('--win-wash', tint(winColor, 0.16));
        el.style.setProperty('--life', life + 's');

        var tag = won ? 'Victory' : decided ? 'Round over' : 'Round stopped';
        var winName = top ? top.name : 'No winner';
        var letters = String(winName).split('').map(function (c, i) {
            return '<span style="animation-delay:' + (0.35 + i * 0.035) + 's">' + (c === ' ' ? '&nbsp;' : esc(c)) + '</span>';
        }).join('');
        var sub = !top ? 'Nobody was left'
            : decided ? 'Last squad standing · ' + (top.alive || 0) + ' survived · ' + (top.kills || 0) + ' kills'
            : 'Leading · ' + (data.standing || 0) + ' squads still standing';

        var totalKills = board.reduce(function (a, s) { return a + (s.kills || 0); }, 0);
        var players = board.reduce(function (a, s) { return a + (s.size || 0); }, 0);

        var metas = [['Duration', clock(data.duration)], ['Squads', data.field || board.length], ['Players', players], ['Kills', totalKills]];

        var html = '<div class="fs-res-in">' +
            '<div class="fs-res-top"><div class="fs-res-brand"><img src="img/logo-256.webp" alt="">' +
                '<div><div class="fs-res-tag">' + tag + '</div><div class="fs-res-win" style="color:' + esc(winColor) + '">' + letters + '</div>' +
                '<div class="fs-res-sub">' + esc(sub) + '</div></div></div>' +
            '<div class="fs-res-meta">' + metas.map(function (m, i) {
                return '<div class="fs-meta" style="animation-delay:' + (0.5 + i * 0.08) + 's"><small>' + m[0] + '</small><b>' + esc(m[1]) + '</b></div>';
            }).join('') + '</div></div>';

        // awards
        var awards = [];
        if (data.mvp) awards.push({ ic: 'crown', k: 'MVP', b: data.mvp.name, s: data.mvp.kills + ' kills · ' + (data.mvp.squad || ''), ac: 'var(--fs-gold)' });
        if (data.firstBlood) awards.push({ ic: 'drop', k: 'First blood', b: data.firstBlood, s: 'Opened the round', ac: 'var(--fs-crimson)' });
        if (data.longest) awards.push({ ic: 'flame', k: 'Best streak', b: data.longest.name, s: data.longest.streak + ' in a row · ' + (data.longest.squad || ''), ac: '#d8ab62' });
        if (you.place) awards.push({ ic: 'target', k: 'Your result', b: ordinal(you.place) + ' of ' + (you.of || board.length), you: true,
            s: (you.kills || 0) + ' kills · ' + (you.deaths || 0) + ' deaths' + (you.streak > 1 ? ' · best streak ' + you.streak : ''), ac: you.colorHex || 'var(--fs-ink)' });

        if (awards.length) {
            html += '<div class="fs-awards">' + awards.map(function (a, i) {
                return '<div class="fs-award' + (a.you ? ' you' : '') + '" style="--ac:' + a.ac + ';animation-delay:' + (0.7 + i * 0.1) + 's">' +
                    '<div class="fs-award-ic">' + icon(a.ic) + '</div><div style="min-width:0"><small>' + esc(a.k) + '</small><b>' + esc(a.b) + '</b><span>' + esc(a.s) + '</span></div></div>';
            }).join('') + '</div>';
        }

        // squad cards: fit the screen, never scroll (there is no focus to scroll with)
        var shown = board.slice(0, 6);
        var cols = (shown.length <= 2 || shown.length === 4) ? 2 : 3;
        var maxRows = shown.length > 4 ? 4 : shown.length === 4 ? 5 : 7;

        html += '<div class="fs-grid" style="--cols:' + cols + '">';
        shown.forEach(function (s, i) {
            var me = you.squad && s.name === you.squad;
            var delay = 0.9 + i * 0.12;
            var medal = i < 3 ? MEDAL[i] : 'var(--fs-muted)';
            var kd = (s.kills || 0) + (s.deaths || 0);
            var status = s.place === 1 && decided ? '<span class="fs-sq-status win">Winner</span>'
                : (s.alive > 0 ? '<span class="fs-sq-status">Standing</span>' : '<span class="fs-sq-status">Wiped</span>');

            html += '<div class="fs-sq' + (me ? ' me' : '') + (i === 0 ? ' first' : '') + '" style="--c:' + esc(s.colorHex || '#c9577a') + ';animation-delay:' + delay + 's">' +
                '<div class="fs-sq-head"><div class="fs-medal" style="--m:' + medal + '">' + icon('medal') + '<b>' + (s.place || i + 1) + '</b></div>' +
                '<div class="fs-sq-name"><b>' + esc(s.name) + '</b><span>' + (s.size || 0) + ' players · lasted ' + clock(s.survived) + (me ? ' · your squad' : '') + '</span></div>' + status + '</div>' +
                '<div class="fs-stats">' +
                    '<div class="fs-stat"><b data-n="' + (s.kills || 0) + '" data-d="' + (delay + 0.3) + '">0</b><small>Kills</small></div>' +
                    '<div class="fs-stat"><b data-n="' + (s.deaths || 0) + '" data-d="' + (delay + 0.35) + '">0</b><small>Deaths</small></div>' +
                    '<div class="fs-stat"><b>' + (s.alive || 0) + '/' + (s.size || 0) + '</b><small>Alive</small></div>' +
                    '<div class="fs-stat"><b>' + ((s.deaths || 0) > 0 ? ((s.kills || 0) / s.deaths).toFixed(1) : (s.kills || 0)) + '</b><small>K/D</small></div>' +
                '</div>' +
                '<div class="fs-kd">' + (kd > 0
                    ? '<i class="k" style="flex:' + (s.kills || 0) + ';animation-delay:' + (delay + 0.4) + 's"></i><i class="d" style="flex:' + (s.deaths || 0) + ';animation-delay:' + (delay + 0.5) + 's"></i>'
                    : '<i class="d" style="flex:1;animation-delay:' + (delay + 0.4) + 's"></i>') + '</div>' +
                '<ul class="fs-mem"><li class="h"><span></span><span>Player</span><span>K</span><span>D</span><span>Str</span><span style="text-align:right">Time</span></li>';

            var members = s.members || [];
            var topKills = members.reduce(function (a, m) { return Math.max(a, m.kills || 0); }, 0);

            members.slice(0, maxRows).forEach(function (m, j) {
                var isMe = me && you.name && m.name === you.name;
                var isMvp = data.mvp && data.mvp.name === m.name && data.mvp.squad === s.name;
                var badge = isMvp ? icon('crown') : m.firstBlood ? icon('drop') : '';
                html += '<li class="' + (isMe ? 'me' : '') + '" style="animation-delay:' + (delay + 0.45 + j * 0.06) + 's">' +
                    '<span class="st' + (m.alive ? '' : ' out') + '"></span>' +
                    '<span class="nm' + (!isMvp && m.firstBlood ? ' blood' : '') + '">' + esc(m.name) + badge + '</span>' +
                    '<span class="n' + (m.kills && m.kills === topKills ? ' hi' : '') + '">' + (m.kills || 0) + '</span>' +
                    '<span class="n">' + (m.deaths || 0) + '</span>' +
                    '<span class="n">' + (m.streak || 0) + '</span>' +
                    '<span class="t">' + clock(m.survived) + '</span></li>';
            });

            if (members.length > maxRows) html += '<li class="more" style="opacity:1">+' + (members.length - maxRows) + ' more</li>';
            html += '</ul></div>';
        });
        html += '</div>';

        if (board.length > shown.length) html += '<div class="fs-res-foot" style="border:0;padding:0;margin:.3em 0 0">+' + (board.length - shown.length) + ' more squads</div>';

        html += '<div class="fs-res-foot"><span><kbd>Backspace</kbd> close</span>' +
            '<span>' + (data.eliminated || 0) + ' eliminated · FiveStars Roleplay</span><span class="fs-res-timer"><i></i></span></div></div>';

        el.innerHTML = html;
        el.classList.remove('on');
        void el.offsetWidth;
        el.classList.add('on');

        Array.prototype.forEach.call(el.querySelectorAll('[data-n]'), function (b) {
            countUp(b, b.getAttribute('data-n'), parseFloat(b.getAttribute('data-d')) * 1000);
        });

        clearTimeout(resTimer);
        resTimer = setTimeout(hideResults, life * 1000);
    }

    function hideResults() {
        clearTimeout(resTimer);
        $('fsRes').classList.remove('on');
    }

    /* ── wiring ───────────────────────────────────────────────────────── */
    function onMessage(m) {
        if (!m || !m.action) return;

        switch (m.action) {
            case 'fx': fx(m.data); break;
            case 'countdown': countdown(m.seconds || 0); break;
            case 'announce':
                if (m.text === 'Eliminated') { dead(m.sub); break; }
                if (/ is out$/.test(m.text || '')) break;           // drawn as a squad-wiped card instead
                callout(m.text, m.sub);
                break;
            case 'zone': zone(m.data); break;
            case 'results': results(m.data); break;
            case 'resultsHide': hideResults(); break;
        }
    }

    window.addEventListener('message', function (e) { onMessage(e.data); });

    /* ── browser preview: index.html?fsdemo=intro|callouts|results ───── */
    var demo = (location.search.match(/fsdemo=(\w+)/) || [])[1];

    if (demo && typeof GetParentResourceName !== 'function') {
        document.body.style.background = 'url(img/timelapse-start.webp) center / cover';
        var S = [
            { name: 'Alpha', color: '#e0646f', size: 4 }, { name: 'Bravo', color: '#6f9fdc', size: 4 },
            { name: 'Cobra', color: '#6fc08a', size: 3 }, { name: 'Delta', color: '#dcc06c', size: 4 }
        ];

        if (demo === 'intro') {
            onMessage({ action: 'fx', data: { type: 'intro', seconds: 10, squads: S, players: 15 } });
            setTimeout(function () { onMessage({ action: 'countdown', seconds: 10 }); }, 400);
        } else if (demo === 'callouts') {
            onMessage({ action: 'announce', text: 'Round live', sub: '4 squads · 15 players' });
            onMessage({ action: 'fx', data: { type: 'firstblood', name: 'Mike Lowrey', squad: 'Alpha', color: '#e0646f' } });
            setTimeout(function () { onMessage({ action: 'fx', data: { type: 'multi', n: 3 } }); }, 300);
            setTimeout(function () { onMessage({ action: 'fx', data: { type: 'streak', name: 'Anna Hale', n: 5, squad: 'Bravo', color: '#6f9fdc' } }); }, 500);
            setTimeout(function () { onMessage({ action: 'fx', data: { type: 'squadout', name: 'Cobra', color: '#6fc08a', left: 3, place: 4, kills: 2 } }); }, 700);
            setTimeout(function () { onMessage({ action: 'zone', data: { active: true, shrinking: true, phase: 2, phases: 8, left: 230 } }); }, 900);
        } else if (demo === 'dead') {
            onMessage({ action: 'announce', text: 'Eliminated', sub: 'Only an admin can put you back in' });
        } else if (demo === 'results') {
            function mem(n, k, d, st, al, t, fb) { return { name: n, kills: k, deaths: d, streak: st, alive: al, survived: t, firstBlood: !!fb }; }
            onMessage({ action: 'results', data: {
                decided: true, duration: 1514, field: 4, eliminated: 11, firstBlood: 'Mike Lowrey',
                mvp: { name: 'Anna Hale', kills: 7, squad: 'Bravo', colorHex: '#6f9fdc' },
                longest: { name: 'Anna Hale', streak: 5, squad: 'Bravo' },
                you: { place: 1, of: 4, kills: 4, deaths: 1, streak: 3, squad: 'Bravo', name: 'Lee Park', colorHex: '#6f9fdc', won: true },
                board: [
                    { place: 1, name: 'Bravo', colorHex: '#6f9fdc', kills: 13, deaths: 2, alive: 2, size: 4, survived: 1514,
                      members: [mem('Anna Hale', 7, 0, 5, true, 1514), mem('Lee Park', 4, 1, 3, true, 1514), mem('John Shaft', 2, 1, 1, false, 1102), mem('Dale Owen', 0, 0, 0, false, 640)] },
                    { place: 2, name: 'Alpha', colorHex: '#e0646f', kills: 6, deaths: 4, alive: 0, size: 4, survived: 1490,
                      members: [mem('Mike Lowrey', 3, 1, 2, false, 1490, true), mem('Chris Bell', 2, 1, 1, false, 1320), mem('Sam Ortiz', 1, 1, 1, false, 900), mem('Tom Reyes', 0, 1, 0, false, 410)] },
                    { place: 3, name: 'Delta', colorHex: '#dcc06c', kills: 3, deaths: 4, alive: 0, size: 4, survived: 980,
                      members: [mem('Nina Cole', 2, 1, 2, false, 980), mem('Ray Diaz', 1, 1, 1, false, 760), mem('Ivy Grant', 0, 1, 0, false, 520), mem('Max Byrne', 0, 1, 0, false, 300)] },
                    { place: 4, name: 'Cobra', colorHex: '#6fc08a', kills: 2, deaths: 3, alive: 0, size: 3, survived: 610,
                      members: [mem('Leo Hart', 2, 1, 2, false, 610), mem('Kai Wells', 0, 1, 0, false, 420), mem('Zoe Lane', 0, 1, 0, false, 200)] }
                ] } });
        }
    }
}());

/* Per-squad reveal cutscene: cinematic bars and one name card per squad (driven by lofi_event:reveal). */
(function () {
    var bars = document.createElement('div');
    bars.className = 'rv-bars';
    bars.innerHTML = '<i></i><i></i>';
    var card = document.createElement('div');
    card.className = 'rv-card';
    document.body.appendChild(bars);
    document.body.appendChild(card);
    var esc = function (t) { return String(t == null ? '' : t).replace(/[&<>"]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]; }); };
    window.addEventListener('message', function (e) {
        var d = e.data || {};
        if (d.action === 'revealBars') {
            bars.classList.toggle('on', !!d.on);
            if (!d.on) card.classList.remove('on');
        } else if (d.action === 'reveal' && d.data) {
            var r = d.data;
            card.style.setProperty('--c', r.color || '#c9577a');
            card.style.setProperty('--rvd', Math.max(1, (r.seconds || 4) - 0.5) + 's');
            card.innerHTML = '<span class="rv-n">SQUAD ' + r.index + ' / ' + r.total + (r.mine ? ' &middot; YOUR SQUAD' : '') + '</span>' +
                '<b class="rv-t">' + esc(r.name) + '</b>' +
                '<span class="rv-m">' + (r.members || []).map(esc).join('<em>/</em>') + '</span>';
            card.classList.remove('on');
            void card.offsetWidth;
            card.classList.add('on');
        }
    });
})();

/* Round bar (squads left + time) Driven by lofi_event:roundHud. */
(function () {
    var bar = document.createElement('div');
    bar.className = 'rhud';
    bar.innerHTML = '<span class="rh-l">SQUADS</span><b id="rhSq">0 / 0</b><i></i><span class="rh-l">TIME</span><b id="rhT">0:00</b><em id="rhSolo">SOLO TEST</em>';
    document.body.appendChild(bar);
    var sq = bar.querySelector('#rhSq'), tm = bar.querySelector('#rhT'), solo = bar.querySelector('#rhSolo');
    var st = null, at = 0;
    function fmt(sec) { sec = Math.max(0, Math.floor(sec)); return Math.floor(sec / 60) + ':' + String(sec % 60).padStart(2, '0'); }
    function tick() { if (st && st.active) tm.textContent = fmt(st.elapsed + (Date.now() - at) / 1000); }
    setInterval(tick, 500);
    var esc = function (t) { return String(t == null ? '' : t).replace(/[&<>"]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]; }); };
    window.addEventListener('message', function (e) {
        var d = e.data || {};
        if (d.action === 'roundHud' && d.data) {
            st = d.data; at = Date.now();
            bar.classList.toggle('on', !!st.active);
            document.body.classList.toggle('rhud-on', !!st.active);
            sq.textContent = st.standing + ' / ' + st.field;
            solo.style.display = st.solo ? 'inline' : 'none';
            tick();
        }
    });
})();

/* Christmas theme for the event panel (Config.Christmas -> `theme` message). Panel only.
   Cost control: snow is ONE small canvas, 40 flakes, 30 fps, and it only runs while the panel is open,
   not while the HUD is being previewed, and not while the tab is hidden. Everything else (snow caps, string
   lights, the hat) is static markup + CSS; the bulbs blink by changing opacity only. */
(function () {
    var root = document.getElementById('settings');
    if (!root) return;

    var NS = 'http://www.w3.org/2000/svg';
    var canvas = null, ctx = null, flakes = [], raf = 0, last = 0, enabled = false, built = false;
    var W = 0, H = 0;

    function build() {
        if (built) return;
        built = true;

        var sheet = root.querySelector('.sheet');
        var head = root.querySelector('.sheet-head');
        var tabs = root.querySelector('.tabs');

        // snow piled on top of the tab bar, like the nav pill on the reference site
        var cap = document.createElement('div');
        cap.className = 'xm-cap';
        if (tabs) tabs.appendChild(cap); else sheet.insertBefore(cap, sheet.firstChild);

        // string lights strung along the top of the tab bar (inside it: the sheet is a grid, an extra
        // child of the sheet would become a row of its own)
        if (tabs) {
            var lights = document.createElement('div');
            lights.className = 'xm-lights';
            lights.appendChild(document.createElement('i'));
            tabs.appendChild(lights);
        }

        // Santa hat on the logo
        canvas = document.createElement('canvas');
        canvas.className = 'xm-snow';
        root.appendChild(canvas);
        ctx = canvas.getContext('2d');
    }

    function size() {
        W = root.clientWidth || 1280;
        H = root.clientHeight || 720;
        canvas.width = W;
        canvas.height = H;
    }

    function seed() {
        flakes = [];

        for (var i = 0; i < 40; i++) {
            flakes.push({ x: Math.random() * W, y: Math.random() * H, r: 1 + Math.random() * 1.8,
                          v: 16 + Math.random() * 30, p: Math.random() * 6.28, s: 8 + Math.random() * 14 });
        }
    }

    function running() {
        return enabled && !document.hidden && root.classList.contains('shown') && !root.classList.contains('previewing');
    }

    function frame(now) {
        raf = 0;

        if (!running()) return;

        var dt = now - last;

        if (dt >= 33) {                 // ~30 fps is plenty for snow
            dt = Math.min(dt, 100) / 1000;
            last = now;

            ctx.clearRect(0, 0, W, H);
            ctx.fillStyle = 'rgba(255,255,255,.85)';
            ctx.beginPath();

            for (var i = 0; i < flakes.length; i++) {
                var f = flakes[i];

                f.y += f.v * dt;
                f.p += dt;
                f.x += Math.sin(f.p) * f.s * dt;

                if (f.y > H + 4) { f.y = -4; f.x = Math.random() * W; }
                if (f.x > W + 4) f.x = -4; else if (f.x < -4) f.x = W + 4;

                ctx.moveTo(f.x + f.r, f.y);
                ctx.arc(f.x, f.y, f.r, 0, 6.2832);
            }

            ctx.fill();
        }

        raf = requestAnimationFrame(frame);
    }

    function sync() {
        if (!enabled) return;

        if (running()) {
            if (!raf) {
                size();
                if (!flakes.length) seed();
                last = performance.now();
                raf = requestAnimationFrame(frame);
            }
        } else if (ctx) {
            if (raf) { cancelAnimationFrame(raf); raf = 0; }
            ctx.clearRect(0, 0, W, H);
        }
    }

    function apply(on) {
        enabled = !!on;

        if (enabled) build();

        root.classList.toggle('xmas', enabled);
        sync();
    }

    new MutationObserver(sync).observe(root, { attributes: true, attributeFilter: ['class'] });
    document.addEventListener('visibilitychange', sync);

    window.addEventListener('message', function (e) {
        var d = e.data;

        if (d && d.action === 'theme') apply(d.christmas);
    });
})();

/* Steal the Flag bar: time left, a chip per squad (captures + where its flag is). Driven by lofi_event:ctf:state
   (sent only on change). The countdown runs locally from the `left` the server last sent. */
(function () {
    var bar = document.createElement('div');
    bar.className = 'ctfhud';
    bar.innerHTML = '<div class="ctf-top"><span class="ctf-l">STEAL THE FLAG</span><b class="ctf-t">15:00</b></div><div class="ctf-row"></div><div class="ctf-win"></div>';
    document.body.appendChild(bar);

    var tm = bar.querySelector('.ctf-t'), row = bar.querySelector('.ctf-row'), win = bar.querySelector('.ctf-win');
    var st = null, at = 0, hideTimer = 0, tickTimer = 0;

    function esc(t) { return String(t == null ? '' : t).replace(/[&<>"]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]; }); }
    function fmt(sec) { sec = Math.max(0, Math.floor(sec)); return Math.floor(sec / 60) + ':' + String(sec % 60).padStart(2, '0'); }
    function tick() { if (st && st.live) tm.textContent = fmt(st.left - (Date.now() - at) / 1000); }

    function render() {
        var status = {};
        (st.flags || []).forEach(function (f) { status[f.id] = f; });

        row.innerHTML = (st.scores || []).map(function (s) {
            var f = status[s.id], note = '';
            if (f && f.state === 'carried') note = '<u>STOLEN' + (f.by ? ' BY ' + esc(f.by) : '') + '</u>';
            else if (f && f.state === 'dropped') note = '<u>DROPPED</u>';
            return '<span class="ctf-c" style="--c:' + esc(s.hex) + '"><i></i>' + esc(s.name) + '<b>' + s.caps + '</b>' + note + '</span>';
        }).join('');

        tm.textContent = st.live ? fmt(st.left) : 'GET READY';
        bar.classList.toggle('wait', !st.live);
    }

    window.addEventListener('message', function (e) {
        var d = e.data || {};

        if (d.action !== 'ctfHud') return;

        clearTimeout(hideTimer);
        clearInterval(tickTimer);

        if (!d.data) {
            bar.classList.remove('on', 'final');
            document.body.classList.remove('ctf-on');
            win.textContent = '';
            return;
        }

        st = d.data; at = Date.now();
        bar.classList.add('on');
        document.body.classList.add('ctf-on');
        render();

        if (st.final) {
            bar.classList.add('final');
            win.textContent = st.winner ? (st.winner + ' WIN') : 'DRAW';
            tm.textContent = 'FINAL';
            hideTimer = setTimeout(function () {
                bar.classList.remove('on', 'final');
                document.body.classList.remove('ctf-on');
            }, 20000);
        } else {
            bar.classList.remove('final');
            win.textContent = '';
            tickTimer = setInterval(tick, 500);
        }
    });
})();
