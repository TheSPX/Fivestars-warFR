/* ═══════════════════════════════════════════════════════════════════════
   FiveStars in-combat squad list

   No frame, no panel: one line per teammate, read straight off the game.
     [mic]  (n)  NAME   kills
   · mic      lights up while that teammate is talking (client sends squadTalk)
   · badge    numbered circle in the teammate's colour; its outer ring is the
              health gauge and turns red when low, flashes on a hit
   · states   DOWNED (red badge, pulsing), ELIMINATED (grey, struck name),
              DISCONNECTED (hollow badge + reconnect timer), lobby (hollow ring)
   app.js keeps positioning and settings; it hands each push to FSSquad.render.
   Names go in as text, never HTML.
   ═══════════════════════════════════════════════════════════════════════ */
(function () {
    'use strict';

    // [fill, ring] per slot: soft pastels with a deeper ring, like the reference.
    var SLOT = [
        ['#f1e58c', '#8f8330'], ['#9fdcae', '#3f7f52'], ['#e7a9dc', '#8c4c80'], ['#9cc4f0', '#3d6896'],
        ['#f3b78f', '#94593a'], ['#c5b2f2', '#62509a'], ['#94dcdc', '#367a7a'], ['#e0e0e0', '#7a7a7a'],
        ['#f0c9a0', '#8a6a42'], ['#b4d68c', '#5a7a36'], ['#f2a5a5', '#8e4848'], ['#a8b8f0', '#4a5a96']
    ];

    var NS = 'http://www.w3.org/2000/svg';
    var MIC = 'M12 3a3 3 0 0 0-3 3v5a3 3 0 0 0 6 0V6a3 3 0 0 0-3-3zM6 11a6 6 0 0 0 12 0M12 17v4M9 21h6';
    var SLASH = 'M4 4l16 16';
    var WAVE = 'M19.5 7.5a6 6 0 0 1 0 7M4.5 7.5a6 6 0 0 0 0 7';
    var KILL = 'M12 3v4M12 17v4M3 12h4M17 12h4M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z';

    function svg(cls, paths) {
        var s = document.createElementNS(NS, 'svg');
        s.setAttribute('viewBox', '0 0 24 24');
        s.setAttribute('class', cls);
        var out = {};
        for (var k in paths) {
            var p = document.createElementNS(NS, 'path');
            p.setAttribute('d', paths[k]);
            p.setAttribute('fill', 'none');
            p.setAttribute('stroke', 'currentColor');
            p.setAttribute('stroke-width', '2');
            p.setAttribute('stroke-linecap', 'round');
            p.setAttribute('stroke-linejoin', 'round');
            p.setAttribute('class', k);
            s.appendChild(p);
            out[k] = p;
        }
        return s;
    }

    function h(tag, cls, parent) {
        var n = document.createElement(tag);
        if (cls) n.className = cls;
        if (parent) parent.appendChild(n);
        return n;
    }

    function setText(node, v) {
        v = v === undefined || v === null ? '' : String(v);
        if (node.textContent !== v) node.textContent = v;
    }

    function clock(s) {
        s = Math.max(0, Math.floor(s || 0));
        return Math.floor(s / 60) + ':' + ('0' + (s % 60)).slice(-2);
    }

    var list = null, pool = [], talking = {}, last = [];

    function ensure(root) {
        if (list && list.parentNode === root) return;
        list = h('div', 'sl', root);
        root.classList.add('fs-squadlist');
    }

    function buildRow() {
        var r = { prevHp: null };
        r.el = h('div', 'sl-row', list);
        r.mic = svg('sl-mic', { m: MIC, w: WAVE, x: SLASH });
        r.el.appendChild(r.mic);
        r.badge = h('div', 'sl-badge', r.el);
        r.dot = h('div', 'sl-dot', r.badge);
        r.num = h('b', null, r.dot);
        r.name = h('span', 'sl-name', r.el);
        r.state = h('span', 'sl-state', r.el);
        r.kills = h('span', 'sl-k', r.el);
        r.kills.appendChild(svg('sl-ki', { k: KILL }));
        r.killsN = h('b', null, r.kills);
        return r;
    }

    function paint(r, m, showHealth, i) {
        var slot = Number(m.slot) || i + 1;
        var col = SLOT[(slot - 1) % SLOT.length];
        var state = m.eliminated ? 'out' : !m.online ? 'off' : m.dead ? 'down' : m.ready ? 'live' : 'lobby';
        var talk = m.online && m.sid != null && talking[m.sid] && state !== 'out';

        var cls = 'sl-row s-' + state + (m.me ? ' me' : '') + (m.leader ? ' lead' : '') + (talk ? ' talk' : '');
        var hit = r.el.classList.contains('hit');
        if (r.el.className !== cls + (hit ? ' hit' : '')) r.el.className = cls + (hit ? ' hit' : '');

        r.el.style.setProperty('--fill', col[0]);
        r.el.style.setProperty('--ring', col[1]);
        setText(r.num, slot);
        setText(r.name, m.name);
        setText(r.state, state === 'down' ? 'DOWN'
            : state === 'out' ? 'OUT'
            : state === 'off' ? (m.graceLeft > 0 ? clock(m.graceLeft) : 'OFFLINE')
            : '');

        var k = Number(m.kills) || 0;
        r.kills.style.display = k > 0 && state !== 'off' ? '' : 'none';
        setText(r.killsN, k);

        // Health ring around the badge.
        var hp = typeof m.health === 'number' ? Math.max(0, Math.min(100, m.health)) : 100;
        if (state === 'down' || state === 'out') hp = 0;
        var gauge = showHealth && state === 'live';
        var ring = hp <= 25 ? '#e06c6c' : hp <= 50 ? '#e9c46a' : col[1];
        r.badge.style.background = gauge
            ? 'conic-gradient(' + ring + ' ' + hp + '%, rgba(0,0,0,.55) 0)'
            : '';

        if (gauge && r.prevHp !== null && hp < r.prevHp - 1) {
            r.el.classList.remove('hit');
            void r.el.offsetWidth;
            r.el.classList.add('hit');
            clearTimeout(r.hitT);
            r.hitT = setTimeout(function () { r.el.classList.remove('hit'); }, 600);
        }
        r.prevHp = hp;
    }

    function render(root, data, hud) {
        ensure(root);
        var members = data.members || [];
        last = [root, data, hud];

        while (pool.length < members.length) pool.push(buildRow());
        while (pool.length > members.length) {
            var gone = pool.pop();
            if (gone.el.parentNode) gone.el.parentNode.removeChild(gone.el);
        }
        for (var i = 0; i < members.length; i++) paint(pool[i], members[i], !hud || hud.showHealth !== false, i);
    }

    // Voice: the client posts the server ids that are talking, only on change.
    window.addEventListener('message', function (e) {
        var msg = e.data;
        if (!msg || msg.action !== 'squadTalk') return;
        talking = {};
        (msg.data || []).forEach(function (sid) { talking[sid] = true; });
        if (last[0]) render(last[0], last[1], last[2]);
    });

    window.FSSquad = { render: render };

    /* browser preview: index.html?sldemo  (sample roster, animated) */
    if (/[?&]sldemo/.test(location.search) && !window.GetParentResourceName) {
        document.addEventListener('DOMContentLoaded', function () {
            document.body.style.background = 'url(img/timelapse-start.webp) center / cover';
            var root = document.getElementById('squad');
            var t = 0;
            var data = { name: 'Bravo', members: [
                { slot: 1, sid: 11, name: 'JackFrags', leader: true, ready: true, online: true, me: true, health: 92, kills: 3 },
                { slot: 2, sid: 12, name: 'Ciquine', ready: true, online: true, health: 64, kills: 5 },
                { slot: 3, sid: 13, name: 'Nero', ready: true, online: true, health: 18, kills: 1 },
                { slot: 4, sid: 14, name: 'Dale Owen', ready: true, online: true, health: 0, dead: true },
                { slot: 5, sid: 15, name: 'Anna Hale', ready: true, online: true, eliminated: true },
                { slot: 6, name: 'Chris Bell', ready: true, online: false, graceLeft: 245 }
            ] };
            root.style.top = '50%';
            root.classList.add('left');
            render(root, data, { showHealth: true });
            root.classList.remove('hidden'); root.classList.add('shown');
            window.postMessage({ action: 'squadTalk', data: [12] }, '*');
            setInterval(function () {
                t++;
                data.members[1].health = t % 2 ? 38 : 64;
                window.postMessage({ action: 'squadTalk', data: t % 3 ? [12] : [11] }, '*');
                render(root, data, { showHealth: true });
            }, 1500);
        });
    }
}());
