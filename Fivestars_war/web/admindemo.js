/* FiveStars admin console: browser preview only (index.html?admindemo). Sample data. */
(function () {
    'use strict';
    if (!/[?&]admindemo/.test(location.search) || window.GetParentResourceName) return;

    function m(slot, name, o) { var x = { slot: slot, cid: 'c' + name, name: name, sid: slot + 10, ready: true, online: true, health: 100, kills: 0, deaths: 0 }; for (var k in o) x[k] = o[k]; return x; }
    var state = {
        round: { enabled: true, active: true, standing: 3 },
        zone: { active: true, placed: true, phase: 2, phases: 5, radius: 240 },
        scores: [
            { name: 'Anna Hale', kills: 7, deaths: 1, colorHex: '#6f9fdc' }, { name: 'Mike Lowrey', kills: 5, deaths: 2, colorHex: '#e0646f' },
            { name: 'Lee Park', kills: 4, deaths: 0, colorHex: '#6f9fdc' }, { name: 'Nina Cole', kills: 3, deaths: 1, colorHex: '#dcc06c' },
            { name: 'Dale Owen', kills: 0, deaths: 1, eliminated: true, colorHex: '#6fc08a' }
        ],
        squads: [
            { id: 1, name: 'Alpha', count: 4, size: 6, alive: 3, down: 1, waiting: 0, colorHex: '#e0646f', members: [
                m(1, 'Mike Lowrey', { leader: true, health: 88, kills: 5, deaths: 2 }), m(2, 'Rosa Diaz', { health: 41, kills: 1 }),
                m(3, 'Theo Park', { health: 0, dead: true, deaths: 1 }), m(4, 'Kai Wells', { health: 100 })] },
            { id: 2, name: 'Bravo', count: 4, size: 6, alive: 3, down: 0, waiting: 1, colorHex: '#6f9fdc', members: [
                m(1, 'Lee Park', { leader: true, health: 92, kills: 4 }), m(2, 'Anna Hale', { health: 18, kills: 7, deaths: 1 }),
                m(3, 'John Shaft', { ready: false, health: null }), m(4, 'Chris Bell', { online: false, health: null })] },
            { id: 3, name: 'Delta', count: 2, size: 8, alive: 1, down: 0, waiting: 0, colorHex: '#dcc06c', members: [
                m(1, 'Nina Cole', { leader: true, health: 70, kills: 3, deaths: 1 }), m(2, 'Dale Owen', { eliminated: true, health: 0, dead: true, deaths: 1 })] }
        ],
        ctf: { enabled: true, active: false, live: false, left: 0, solo: true, testPlaced: false, countries: [{ id: 'us', label: 'United States' }, { id: 'france', label: 'France' }, { id: 'germany', label: 'Germany' }], opts: { duration: 15, countdown: 10, respawnDelay: 5, safeSpawnDistance: 100, flagReturnSeconds: 30, pickupRadius: 3, captureRadius: 4 },
            squads: [
                { id: 1, name: 'Alpha', hex: '#e0646f', flag: { x: 1, y: 2, z: 3 }, country: 'france', caps: 0 },
                { id: 2, name: 'Bravo', hex: '#6f9fdc', flag: { x: 1, y: 2, z: 3 }, caps: 0 },
                { id: 3, name: 'Delta', hex: '#dcc06c', caps: 0 }] },
        vaults: [
            { name: 'Mike Lowrey', citizenid: 'AB12', squad: 'Alpha', slots: 14, online: true },
            { name: 'Ghost Player', citizenid: 'ZZ99', squad: null, slots: 6, online: false, orphan: true }
        ],
        outfits: [{ key: 'black', label: 'Black ops', male: true, female: true, saved: true, active: true }, { key: 'red', label: 'Red team', male: true, saved: true }]
    };

    var realFetch = window.fetch;
    window.fetch = function (url) {
        var hit = String(url).match(/^https:\/\/lofi_event\/(\w+)/);
        if (!hit) return realFetch.apply(this, arguments);
        var body = hit[1] === 'hubAdmin' ? state : {};
        return Promise.resolve({ json: function () { return Promise.resolve(body); } });
    };

    document.addEventListener('DOMContentLoaded', function () {
        document.body.style.background = 'url(img/timelapse-start.webp) center / cover';
        setTimeout(function () { window.postMessage({ action: 'admin:open' }, '*'); }, 150);
    });
}());
