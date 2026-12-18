-- ═══════════════════════════════════════════════════════════════════════════
--  lofi_event — server
--
--  The squad list lives here and nowhere else. The client sends button presses;
--  it never sends its own citizenid, its squad, its loadout or its outfit, and
--  every callback re-derives all of that from the QB player object. A spoofed
--  payload can at most name a squad id that already exists.
--
--  Two tables:
--    lofi_event_vault  one row per player whose real inventory is being held.
--                      The row IS the receipt — while it exists that player is
--                      owed their gear back, and the resource will keep trying
--                      to give it to them across disconnects and restarts.
--    lofi_event_log    append-only audit trail.
--
--  The order of operations when a member readies is deliberate and must not be
--  reshuffled:
--      snapshot -> write vault to DB -> verify write -> wipe -> give loadout
--  If the DB write fails the wipe never happens, so a database problem costs a
--  member their kit, never their inventory.
-- ═══════════════════════════════════════════════════════════════════════════

local QBCore = exports['qb-core']:GetCoreObject()
local RESOURCE = GetCurrentResourceName()

-- ── Schema ────────────────────────────────────────────────────────────────
-- Created at boot so a fresh install needs no manual import. sql/lofi_event.sql
-- carries the same DDL for anyone who would rather read it first.

local SCHEMA = {
    [[CREATE TABLE IF NOT EXISTS `lofi_event_vault` (
        `citizenid`  VARCHAR(50)   NOT NULL,
        `name`       VARCHAR(100)  NOT NULL DEFAULT '',
        `squad`      VARCHAR(64)   NOT NULL DEFAULT '',
        `stored_at`  INT UNSIGNED  NOT NULL,
        `slots`      INT UNSIGNED  NOT NULL DEFAULT 0,
        `items`      LONGTEXT      NOT NULL,
        PRIMARY KEY (`citizenid`),
        KEY `stored_at` (`stored_at`)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci]],

    [[CREATE TABLE IF NOT EXISTS `lofi_event_log` (
        `id`        INT UNSIGNED  NOT NULL AUTO_INCREMENT,
        `at`        INT UNSIGNED  NOT NULL,
        `action`    VARCHAR(24)   NOT NULL,
        `squad`     VARCHAR(64)   NULL,
        `citizenid` VARCHAR(50)   NULL,
        `name`      VARCHAR(100)  NULL,
        `note`      TEXT          NULL,
        PRIMARY KEY (`id`),
        KEY `at` (`at`),
        KEY `citizenid` (`citizenid`)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci]],
}

local dbReady = false

-- ── Fallback uniform library ──────────────────────────────────────────────
-- Squads never pick from this. It exists purely so a member whose body type is
-- not the leader's has something sensible to wear — see Config.CrossBodyType.
-- Config.Uniforms is the hand-written set; uniforms.json is what /eventoutfit
-- writes, and it wins on a name clash.

local UNIFORM_FILE = 'uniforms.json'
local SavedUniforms = {}

local function loadUniforms()
    local raw = LoadResourceFile(RESOURCE, UNIFORM_FILE)
    if not raw or raw == '' then return end

    local ok, decoded = pcall(json.decode, raw)

    if ok and type(decoded) == 'table' then
        SavedUniforms = decoded
    else
        print(('[%s] ^3%s is not valid JSON — ignoring it^0'):format(RESOURCE, UNIFORM_FILE))
    end
end

local function saveUniforms()
    return SaveResourceFile(RESOURCE, UNIFORM_FILE, json.encode(SavedUniforms, { indent = true }), -1)
end

local function allUniforms()
    local out = {}

    for key, data in pairs(Config.Uniforms) do out[key] = data end
    for key, data in pairs(SavedUniforms) do out[key] = data end

    return out
end

local function getUniform(key)
    if not key then return nil end
    return SavedUniforms[key] or Config.Uniforms[key]
end

-- ── Item helpers ──────────────────────────────────────────────────────────

local itemCache = {}

local function itemData(name)
    local cached = itemCache[name]
    if cached ~= nil then return cached or nil end

    local ok, item = pcall(function() return exports.ox_inventory:Items(name) end)

    itemCache[name] = (ok and item) or false

    return itemCache[name] or nil
end

local function itemLabel(name)
    local item = itemData(name)
    return item and item.label or name
end

local function activeLoadout()
    return Config.Loadouts[Config.Loadout]
end

local function loadoutSummary()
    local loadout = activeLoadout()
    if not loadout then return {} end

    local out = {}

    for i = 1, #(loadout.items or {}) do
        local entry = loadout.items[i]
        out[i] = ('%dx %s'):format(entry.count, itemLabel(entry.name))
    end

    return out
end

---The loadout as {name, count, label} rows, so the panel can draw each item
---with ox_inventory's own picture instead of a line of text.
local function loadoutItems()
    local loadout = activeLoadout()
    if not loadout then return {} end

    local out = {}

    for i = 1, #(loadout.items or {}) do
        local entry = loadout.items[i]
        out[i] = { name = entry.name, count = entry.count, label = itemLabel(entry.name) }
    end

    return out
end

-- ── Boot check ────────────────────────────────────────────────────────────

---A loadout that names an item ox_inventory has never heard of fails silently
---at hand-out time: the player just gets less than they should and nobody
---notices until mid-event. Same for a weapon whose ammo type is missing — the
---gun is there, it just never reloads. Both are cheap to catch here.
local function validateConfig()
    local problems = 0

    local function warn(fmt, ...)
        problems = problems + 1
        print(('[%s] ^3config:^0 ' .. fmt):format(RESOURCE, ...))
    end

    if not activeLoadout() then
        warn("Config.Loadout is '%s' but no such loadout exists", tostring(Config.Loadout))
    end

    if Config.CrossBodyType == 'fallback' and Config.FallbackUniform and not getUniform(Config.FallbackUniform) then
        warn("Config.FallbackUniform is '%s' but no such uniform exists — capture it with /%s save %s",
            tostring(Config.FallbackUniform), Config.OutfitCommand, tostring(Config.FallbackUniform))
    end

    for key, loadout in pairs(Config.Loadouts) do
        local given, weapons = {}, {}
        local weight, slots = 0, 0

        for i = 1, #(loadout.items or {}) do
            local entry = loadout.items[i]
            local item = itemData(entry.name)

            if not item then
                warn("loadout '%s' item %d: '%s' is not an ox_inventory item", key, i, tostring(entry.name))
                goto continue
            end

            if type(entry.count) ~= 'number' or entry.count < 1 then
                warn("loadout '%s' item '%s': count must be a positive number", key, entry.name)
                goto continue
            end

            weight = weight + (item.weight or 0) * entry.count
            slots = slots + (item.stack and 1 or entry.count)
            given[entry.name] = true

            if item.weapon and item.ammoname then
                weapons[#weapons + 1] = { name = entry.name, ammo = item.ammoname }
            end

            ::continue::
        end

        for i = 1, #weapons do
            if not given[weapons[i].ammo] then
                warn("loadout '%s': %s chambers '%s' but the loadout does not include it — the weapon will not reload",
                    key, weapons[i].name, weapons[i].ammo)
            end
        end

        local maxWeight = Config.EventWeight or GetConvarInt('inventory:weight', 30000)
        local maxSlots = Config.EventSlots or GetConvarInt('inventory:slots', 50)

        if weight > maxWeight then
            warn("loadout '%s' weighs %.1f kg but the carry limit is %.1f kg — set Config.EventWeight",
                key, weight / 1000, maxWeight / 1000)
        end

        if slots > maxSlots then
            warn("loadout '%s' needs %d slots but players have %d — set Config.EventSlots", key, slots, maxSlots)
        end
    end

    -- The feed is cosmetic, so a bad value here must never stop the resource —
    -- it is only ever worth a line in the console.
    if Config.KillFeed and Config.KillFeed.enabled then
        local feed = Config.KillFeed

        if feed.scope ~= 'event' and feed.scope ~= 'squad' then
            warn("Config.KillFeed.scope is '%s' — expected 'event' or 'squad', falling back to 'event'",
                tostring(feed.scope))
        end

        if feed.side ~= 'left' and feed.side ~= 'right' then
            warn("Config.KillFeed.side is '%s' — expected 'left' or 'right', falling back to 'right'",
                tostring(feed.side))
        end

        if feed.side == Config.Hud.side and Config.Hud.enabled then
            warn('Config.KillFeed.side and Config.Hud.side are both %s — the squad list and the feed will overlap',
                tostring(feed.side))
        end

        if type(feed.lifetime) ~= 'number' or feed.lifetime <= 0 then
            warn('Config.KillFeed.lifetime must be a positive number of seconds')
        end

        if feed.style ~= 'icons' and feed.style ~= 'classic' then
            warn("Config.KillFeed.style is '%s' — expected 'icons' or 'classic', falling back to 'icons'",
                tostring(feed.style))
        end

        -- The icon style reads ox_inventory's item pictures over nui://, which
        -- only works while they are in ITS manifest. A stripped-down or
        -- repacked ox_inventory is the one thing that silently breaks it, and
        -- the rows fall back to drawn vectors with no clue as to why.
        if feed.style == 'icons' and not LoadResourceFile('ox_inventory', 'web/images/WEAPON_PISTOL.png') then
            warn('kill feed: ox_inventory has no web/images — the icon style will draw vectors for every weapon')
        end
    end

    -- Which way the admin lock is set is not something to have to guess at.
    local named = #(Config.AdminLicenses or {})

    if named > 0 then
        print(('[%s] admin: ace "%s" AND one of %d named licence(s)'):format(RESOURCE,
            tostring(Config.AdminPermission), named))
    else
        print(('[%s] admin: anyone holding the ace "%s" (qbcore god). Add licences to '
            .. 'Config.AdminLicenses to narrow it further.'):format(
            RESOURCE, tostring(Config.AdminPermission)))
    end

    if problems == 0 then
        local loadout = activeLoadout()

        print(('[%s] config OK — loadout "%s": %s'):format(RESOURCE,
            loadout and loadout.label or Config.Loadout, table.concat(loadoutSummary(), ', ')))
    end
end

-- ── State ─────────────────────────────────────────────────────────────────

local Squads = {}       -- [id]  = squad
local Members = {}      -- [cid] = squad id
local Kitted = {}       -- [src] = squad id, kitted members only — the lockdown reads this
local Cooldowns = {}    -- [cid] = os.time() when they may join again
local Pending = {}      -- [cid] = { due, reason, name } — gear owed, on the clock
local nextSquadId = 0

local function getPlayer(src)
    return src and src > 0 and QBCore.Functions.GetPlayer(src) or nil
end

local function cidOf(src)
    local Player = getPlayer(src)
    return Player and Player.PlayerData.citizenid or nil
end

---The other direction, for the paths that only know a citizenid: a delayed
---return, and the admin restore button. Deliberately re-resolved every time
---rather than cached, because the whole point of a delayed return is that it
---outlives the server id it was queued against.
local function srcOfCid(cid)
    if not cid then return nil end

    for _, Player in pairs(QBCore.Functions.GetQBPlayers()) do
        if Player.PlayerData.citizenid == cid then
            return Player.PlayerData.source
        end
    end

    return nil
end

local function nameOf(Player)
    local info = Player and Player.PlayerData and Player.PlayerData.charinfo
    if not info then return 'Unknown' end

    return ('%s %s'):format(info.firstname or '?', info.lastname or '?')
end

---A player's Rockstar licence, bare and lowercased.
---
---Read by walking the identifier list rather than asking for the type: it
---works on every build, and the one thing this must not do is quietly return
---nothing on a server where the tidier native is missing — that would unlock
---the panel for everybody.
local function licenseOf(src)
    if not src or src == 0 then return nil end

    for i = 0, GetNumPlayerIdentifiers(src) - 1 do
        local id = GetPlayerIdentifier(src, i)

        if id and id:sub(1, 8) == 'license:' then
            return id:sub(9):lower()
        end
    end

    return nil
end

---Built once from the config so the check below is a table lookup rather than
---a walk of the list on every admin action, of which there are many. The
---`license:` prefix is optional in the config and stripped here, so a pasted
---identifier works either way round.
local AdminLicenses = {}
local AdminLocked = false

for i = 1, #(Config.AdminLicenses or {}) do
    local id = Config.AdminLicenses[i]

    if type(id) == 'string' and id ~= '' then
        AdminLicenses[(id:gsub('^[Ll]icense:', '')):lower()] = true
        AdminLocked = true
    end
end

---Who gets the admin panel and every admin action behind it.
---
---Named LICENCES first: with Config.AdminLicenses filled, that list is the
---only way in and group.admin stops mattering. Empty, it falls back to the ACE
---check so an unconfigured install behaves exactly as it always did rather
---than locking everybody out at once.
---
---This is the function every admin callback calls before it does anything, so
---the panel appearing is a courtesy and this is the actual gate.
---Take somebody off duty as they enter the event.
---
---SetJobDuty alone is not enough. It changes the player's own data and nothing
---else — the MDT, the dispatch list, the duty blips and every other resource
---watching for a shift change are all listening for the two events below, and
---without them a "off duty" officer is still on every one of those lists.
---
---Returns whether anything actually changed, so the player is only told when
---it did.
local function goOffDuty(src)
    if not Config.OffDutyOnJoin then return false end

    local Player = getPlayer(src)
    if not Player then return false end

    local job = Player.PlayerData.job

    if not job or not job.onduty then return false end

    Player.Functions.SetJobDuty(false)

    TriggerEvent('QBCore:Server:SetDuty', src, false)
    TriggerClientEvent('QBCore:Client:SetDuty', src, false)

    return true, job.label or job.name
end

---2026-10-24 (user request): qbcore GOD and nothing else.
---
---`god` is a real ace OBJECT -- server.cfg line 104, `add_ace qbcore.god god
---allow` -- and that is the whole reason this check works where the old one did
---not. 'group.admin' is only ever a PRINCIPAL on this server, FiveM allows an
---UNDEFINED ace object by default, so the old
---IsPlayerAceAllowed(src, 'group.admin') said yes to every player alive (proven
---live 2026-10-11, see the Config.AdminLicenses note in config.lua). Asking for
---'god' cannot fail open: delete the ace line and this starts DENYING instead.
---
---admin and mod do NOT pass. server.cfg's inheritance runs god -> admin -> mod
---(lines 109-110), so a god holds `admin` but an admin never holds `god`.
---
---DB-promoted gods pass too, not just the identities hard-listed in server.cfg:
---lofi_adminperms maps admin_group owner/head_administrator/developer onto god,
---and qb-core's AddPermission turns that into
---`add_principal player.<src> qbcore.god`, which resolves the same ace.
---
---The `command.eventadmin` path is gone on purpose. server.cfg carries a blanket
---`add_ace group.admin command allow` (line 120); leaving that path in would mean
---any future principal added to group.admin silently inherits the event panel.
---
---Config.AdminLicenses, if filled, NARROWS this further: god AND on the list.
---Empty = every god admin.
local function isAdmin(src)
    if src == 0 then return true end

    if not IsPlayerAceAllowed(src, Config.AdminPermission) then return false end

    if AdminLocked then
        local id = licenseOf(src)

        return (id and AdminLicenses[id]) == true
    end

    return true
end

local function canCreate(src)
    if not Config.CreatePermission then return true end
    return isAdmin(src) or IsPlayerAceAllowed(src, Config.CreatePermission)
end

local function notify(src, type, description, title)
    if not src then return end

    TriggerClientEvent('lofi_event:notify', src, {
        type = type,
        title = title,
        description = description,
    })
end

local function debug(fmt, ...)
    if Config.Debug then
        print(('[%s] ' .. fmt):format(RESOURCE, ...))
    end
end

-- ── Vitals ────────────────────────────────────────────────────────────────
--
--  Read on the SERVER, not guessed on the client. With OneSync the server can
--  ask any player's ped for its health directly, so the roster is accurate for
--  a teammate on the other side of the map — a client could only report on
--  people inside its own streaming range.

---@param src number
---@return integer percent 0 = down, 1-100 = alive with that much health left
local function vitalsOf(src)
    if not src then return 0 end

    local ped = GetPlayerPed(src)

    if not ped or ped == 0 then return 0 end

    local health = GetEntityHealth(ped)

    -- A downed player still reads ~100 health, so the ambulance statebag is the
    -- authority on "dead" and health is only the bar.
    local bag = Player(src).state

    if bag.isDead == true or bag.dead == true or health <= 100 then return 0 end

    -- Freemode peds run 100 (empty) to 200 (full).
    return math.floor(math.max(1, math.min(100, health - 100)))
end

-- ── Combat lock ───────────────────────────────────────────────────────────
--
--  Leaving a squad hands somebody their real inventory back, so "leave" is a
--  weapon swap unless it costs something. This is the half that stops you doing
--  it mid-fight; Config.Leave.returnDelay is the half that stops it being
--  instant even when you are allowed to.
--
--  The stamp is made SERVER-SIDE off health we are already reading for the
--  roster, so a modified client cannot clear it. See noteDamage.

---Stamp a member as having just been in a fight. Called from the vitals thread
---when their health drops, and from the client's own combat report.
local function noteDamage(member)
    if member then member.lastHit = os.time() end
end

---Seconds a disconnected member's seat is still held for. nil when they are
---online — which is what the HUD and the roster read to say "OFF" against a
---name instead of just fading it out and leaving people guessing whether that
---teammate crashed or is about to walk round the corner.
local function graceLeftOf(member)
    if not member or member.src or not member.offline then return nil end
    if Config.RejoinGrace <= 0 then return 0 end

    local left = (member.offline + Config.RejoinGrace) - os.time()

    return left > 0 and left or 0
end

---Seconds left on a member's combat lock, 0 when they are free to go.
local function combatLeft(member)
    local lock = Config.Leave and Config.Leave.combatLock or 0

    if lock <= 0 or not member or not member.lastHit then return 0 end

    local left = (member.lastHit + lock) - os.time()

    return left > 0 and left or 0
end

-- ── Logging ───────────────────────────────────────────────────────────────

local function postWebhook(action, squad, name, note)
    if Config.Webhook == '' then return end

    PerformHttpRequest(Config.Webhook, function() end, 'POST', json.encode({
        username = Config.WebhookName,
        embeds = { {
            title = ('Event · %s'):format(action),
            color = Config.WebhookColor,
            description = note or '',
            fields = {
                { name = 'Squad',  value = squad or '—', inline = true },
                { name = 'Player', value = name or '—',  inline = true },
            },
            footer = { text = os.date('%Y-%m-%d %H:%M:%S') },
        } },
    }), { ['Content-Type'] = 'application/json' })
end

local function log(action, squad, cid, name, note)
    print(('[%s] %s | squad=%s player=%s%s'):format(RESOURCE, action, squad or '-', name or cid or '-',
        note and (' | ' .. note) or ''))

    if dbReady then
        MySQL.insert('INSERT INTO `lofi_event_log` (`at`, `action`, `squad`, `citizenid`, `name`, `note`) VALUES (?, ?, ?, ?, ?, ?)',
            { os.time(), action, squad, cid, name, note })
    end

    postWebhook(action, squad, name, note)
end

---Off duty, told, logged.
---
---Safe to call more than once — goOffDuty reports that nothing changed when
---they are already off — which is what lets it sit on every way into the event
---without each caller having to work out whether one of the others got there
---first.
local function offDutyForEvent(src, squad, cid, name)
    local changed, jobLabel = goOffDuty(src)

    if not changed then return end

    notify(src, 'inform', ('You are off duty as %s for the event.'):format(jobLabel), 'Event')
    log('offduty', squad and squad.name or nil, cid, name, jobLabel)
end

-- ── Squad plumbing ────────────────────────────────────────────────────────

local function colorFor()
    local used = {}

    for _, squad in pairs(Squads) do used[squad.color] = true end

    for i = 1, #Config.Colors do
        if not used[i] then return i end
    end

    return math.random(1, #Config.Colors)
end

local function squadCount()
    local n = 0
    for _ in pairs(Squads) do n = n + 1 end
    return n
end

local function memberCount(squad)
    local n = 0
    for _ in pairs(squad.members) do n = n + 1 end
    return n
end

local function readyCount(squad)
    local n = 0
    for _, member in pairs(squad.members) do
        if member.ready then n = n + 1 end
    end
    return n
end

---'lobby' until somebody is kitted, then 'active'. Purely for display.
local function squadState(squad)
    return readyCount(squad) > 0 and 'active' or 'lobby'
end

---Squad as the members see it: roster, state, and live vitals. Used for both
---the menu and the HUD so the two can never disagree.
local function squadView(squad, forCid)
    local color = Config.Colors[squad.color] or Config.Colors[1]
    local members = {}

    for i = 1, #squad.order do
        local cid = squad.order[i]
        local member = squad.members[cid]

        if member then
            local health = member.ready and member.src and vitalsOf(member.src) or nil
            local armor = nil

            if member.ready and member.src then
                local ped = GetPlayerPed(member.src)
                if ped and ped ~= 0 then armor = GetPedArmour(ped) end
            end

            members[#members + 1] = {
                slot = #members + 1,
                cid = cid,
                name = member.name,
                sid = member.src,
                leader = cid == squad.leader,
                ready = member.ready or false,
                online = member.src ~= nil,
                graceLeft = graceLeftOf(member),
                rejoins = member.rejoins or 0,
                rejoinLimit = Config.RejoinLimit or 0,
                health = health,
                armor = armor,
                dead = health ~= nil and health <= 0 or false,
                eliminated = member.eliminated or false,
                kills = member.kills or 0,
                deaths = member.deaths or 0,
                me = cid == forCid,
            }
        end
    end

    local me = forCid and squad.members[forCid]
    local loadout = activeLoadout()

    return {
        id = squad.id,
        name = squad.name,
        state = squadState(squad),
        size = squad.size,
        count = #members,
        readyCount = readyCount(squad),
        open = squad.open,
        hasPassword = squad.password ~= nil,
        colorHex = color.hex,
        colorName = color.name,
        blipColor = color.blip,
        leader = squad.leader,
        leaderName = squad.members[squad.leader] and squad.members[squad.leader].name or '—',
        isLeader = forCid == squad.leader,
        recapturing = squad.recapture or false,
        loadout = {
            label = loadout and loadout.label or Config.Loadout,
            summary = loadoutSummary(), items = loadoutItems(),
        },
        members = members,
        ready = me and me.ready or false,
        combatLeft = combatLeft(me),   -- seconds still to sit out, 0 = free to go
        kitOnJoin = Config.KitOnJoin and true or false,
        gunsmith = (Config.Gunsmith and Config.Gunsmith.enabled) and true or false,
        allowStandDown = Config.AllowStandDown and true or false,
        returnDelay = Config.Leave and Config.Leave.returnDelay or 0,
    }
end

---Push the roster to everyone in the squad. Called after every mutation, so
---nobody is ever looking at a stale member list.
local function pushSquad(squad)
    for cid, member in pairs(squad.members) do
        if member.src then
            TriggerClientEvent('lofi_event:squad', member.src, squadView(squad, cid))

            -- The zone rides along with every roster push. Somebody who joins
            -- mid-round has to be given the circle immediately, and this is
            -- the one message that is guaranteed to reach them when they do.
            if ZonePushTo then ZonePushTo(member.src) end
        end
    end
end

local function pushClear(src)
    if not src then return end

    TriggerClientEvent('lofi_event:squad', src, false)

    -- And it goes away with them. Leaving the event should not leave a circle
    -- painted on somebody's map.
    TriggerClientEvent('lofi_event:zone', src, { active = false })
end

-- ── The vault ─────────────────────────────────────────────────────────────

---Read the player's live inventory into a plain list of slots. Metadata is
---copied as-is: weapon serials, durability, loaded ammo, attached components,
---container ids — all of it rides along and comes back untouched.
local function snapshotInventory(src)
    local items = exports.ox_inventory:GetInventoryItems(src)
    if type(items) ~= 'table' then return nil end

    local out = {}

    for slot, item in pairs(items) do
        if item and item.name and item.count and item.count > 0 then
            out[#out + 1] = {
                slot = tonumber(slot) or item.slot,
                name = item.name,
                count = item.count,
                metadata = item.metadata,
            }
        end
    end

    return out
end

---Put the member's carry limits back to whatever this server is configured for.
---Idempotent and cheap, so it is called from every path that takes somebody out
---of the kit rather than being trusted to one of them — a player left on the
---event's raised limits could carry a car home.
local function resetLimits(src)
    if not src then return end

    if Config.EventWeight then exports.ox_inventory:SetMaxWeight(src, GetConvarInt('inventory:weight', 30000)) end
    if Config.EventSlots then exports.ox_inventory:SetSlotCount(src, GetConvarInt('inventory:slots', 50)) end
end

local function hasVault(cid)
    if not dbReady then return false end

    return MySQL.scalar.await('SELECT 1 FROM `lofi_event_vault` WHERE `citizenid` = ?', { cid }) ~= nil
end

---Write the inventory to the DB. Returns false if anything at all went wrong,
---and the caller must then NOT wipe. One row per citizenid — a second store
---while a vault is already open is refused rather than overwriting it, which is
---what stops a relog mid-event from burying somebody's real gear.
local function storeVault(cid, name, squadName, items)
    if not dbReady then return false, 'the database is not ready' end

    if hasVault(cid) then
        return false, 'you already have gear held by an event — stand down first'
    end

    local ok, err = pcall(MySQL.insert.await,
        'INSERT INTO `lofi_event_vault` (`citizenid`, `name`, `squad`, `stored_at`, `slots`, `items`) VALUES (?, ?, ?, ?, ?, ?)',
        { cid, name, squadName, os.time(), #items, json.encode(items) })

    if not ok then
        print(('[%s] ^1vault write failed for %s:^0 %s'):format(RESOURCE, cid, err))
        return false, 'the vault could not be written — nothing was taken'
    end

    -- Read it straight back. An insert that "succeeded" against a connection
    -- that then dropped is exactly the case that would eat an inventory.
    if not hasVault(cid) then
        return false, 'the vault did not persist — nothing was taken'
    end

    debug('vaulted %d slots for %s', #items, name)

    return true
end

---Empty the player and put the vault back, exactly slot for slot. Safe to call
---for somebody with no vault: it is then a no-op that returns false.
local function restoreVault(src, cid, reason)
    if not dbReady or not cid then return false end

    -- SEALED FOR THE DURATION, and this is load-bearing rather than tidy.
    --
    -- The row has to be read before we know whether to clear anything, and that
    -- read is a database round trip. Every caller that gets here immediately —
    -- an admin ending a squad, the manual restore button, Config.Leave.
    -- returnDelay set to 0 — has already dropped the player's lockdown key by
    -- this point, so without a seal they spend that round trip holding a full
    -- event loadout with nothing stopping them dropping the MK2 on the floor for
    -- a friend, right before being handed their own inventory back. That is the
    -- exact weapon printer the lockdown exists to prevent, running in the one
    -- window the lockdown was not covering.
    --
    -- `-1` is deliberately not a real squad id: moves within their own inventory
    -- still match (from == to) and are allowed, moves to anyone else cannot
    -- match and are refused. The restore itself uses AddItem, which does not go
    -- through the swapItems hook, so the seal costs it nothing.
    local sealed = src ~= nil and Kitted[src] == nil

    if sealed then Kitted[src] = -1 end

    local function unseal(result)
        if sealed then Kitted[src] = nil end
        return result
    end

    local row = MySQL.single.await('SELECT * FROM `lofi_event_vault` WHERE `citizenid` = ?', { cid })
    if not row then return unseal(false) end

    if not src then return unseal(false) end   -- offline: the row waits for their next login

    local ok, items = pcall(json.decode, row.items)

    if not ok or type(items) ~= 'table' then
        print(('[%s] ^1vault for %s is corrupt — row kept for manual recovery^0'):format(RESOURCE, cid))
        return unseal(false)
    end

    -- Clear the event kit before putting the real gear back, otherwise a full
    -- loadout can occupy the slots the vault wants. Doing it this way also
    -- makes a retry idempotent: clear, then re-add everything.
    exports.ox_inventory:ClearInventory(src)

    local restored, failed = 0, 0

    for i = 1, #items do
        local entry = items[i]

        if exports.ox_inventory:AddItem(src, entry.name, entry.count, entry.metadata, entry.slot) then
            restored = restored + 1
        elseif exports.ox_inventory:AddItem(src, entry.name, entry.count, entry.metadata) then
            -- Second chance with no slot preference — the only realistic cause
            -- is the preferred slot being taken by a kept item.
            restored = restored + 1
        else
            failed = failed + 1
            print(('[%s] ^1could not restore %dx %s to %s^0'):format(RESOURCE, entry.count, entry.name, cid))
        end
    end

    -- Only drop the row once the gear is actually back. If some of it would not
    -- fit, the row stays so an admin can retry with /eventadmin.
    --
    -- Unsealed before this DELETE, not after: their own gear is already in their
    -- hands by now, so there is nothing left worth holding them for, and the
    -- DELETE is another round trip to be stuck through.
    unseal(nil)

    if failed == 0 then
        MySQL.update.await('DELETE FROM `lofi_event_vault` WHERE `citizenid` = ?', { cid })
    end

    resetLimits(src)

    log('restore', row.squad, cid, row.name,
        ('%d/%d slots returned (%s)'):format(restored, #items, reason or 'unknown'))

    if failed > 0 then
        notify(src, 'error', ('%d of your items would not fit and are still held. Ask an admin to run the restore again once you have room.'):format(failed), 'Event')
    else
        notify(src, 'success', 'Your inventory has been returned.', 'Event')
    end

    return failed == 0
end

-- ── The delayed return ────────────────────────────────────────────────────
--
--  Handing somebody their real inventory back the instant they press "Leave" is
--  the whole exploit: you are losing the pistol fight, you leave, and two
--  seconds later you are back in it holding your own rifle. The leader can do it
--  for ten people at once by ending the squad.
--
--  So a player-initiated exit empties them FIRST — the event kit is destroyed
--  and their own gear stays in the vault — and hands the vault back
--  Config.Leave.returnDelay seconds later. There is no instant where leaving
--  upgrades your weapon; leaving a fight costs you the fight.
--
--  Nothing is at risk during the wait. The vault row is still the receipt: if
--  they disconnect, if the resource stops, if the server restarts, the row
--  outlives all of it and the existing login / boot sweep hands it back.

---Seconds left on a pending return, 0 when nothing is owed.
local function pendingLeft(cid)
    local entry = cid and Pending[cid]
    if not entry then return 0 end

    local left = entry.due - os.time()

    return left > 0 and left or 0
end

---Take the kit off them now, give the real gear back later.
---@param immediate? boolean skip the wait — admin actions only
local function queueReturn(src, cid, name, reason, immediate)
    if not Config.Vault.enabled then return end

    local delay = Config.Leave and Config.Leave.returnDelay or 0

    -- No delay configured, nobody to hand anything to, or an admin cleaning up:
    -- the old immediate path. An admin sorting out a mess must never be told to
    -- wait, and an offline player has nothing to wait for — their row simply
    -- stays put until they log in.
    if immediate or delay <= 0 or not src then
        restoreVault(src, cid, reason)
        return
    end

    -- Emptied on the way out, keeping only what the config says survives a wipe
    -- (phone, radio, ID). restoreVault clears again before it refills, so
    -- nothing kept here can end up duplicated when the gear lands.
    local keep = (#Config.KeepItems > 0) and Config.KeepItems or nil

    exports.ox_inventory:ClearInventory(src, keep)
    resetLimits(src)

    Pending[cid] = { due = os.time() + delay, reason = reason, name = name }

    notify(src, 'info',
        ('You are out of the event. Your own inventory comes back in %d second(s) — stay put, it lands wherever you are.'):format(delay),
        'Event')

    log('return-queued', nil, cid, name, ('%ds (%s)'):format(delay, reason or 'unknown'))
end

---Hand back everything whose clock has run out. Re-resolves the server id every
---time, so a player who reconnects during the wait still gets their gear.
local function flushReturns()
    if not next(Pending) then return end

    local now = os.time()
    local due = {}

    for cid, entry in pairs(Pending) do
        if now >= entry.due then due[#due + 1] = cid end
    end

    for i = 1, #due do
        local cid = due[i]
        local entry = Pending[cid]

        -- Re-checked rather than trusted: restoreVault yields on the database,
        -- and an admin pressing the manual restore button during that yield
        -- clears the queue entry for somebody further down this list. Without
        -- the check that admin's fix would blow up here instead of finishing.
        if entry then
            -- Cleared before the restore, not after, for the same reason: a
            -- second pass landing mid-yield would hand the same inventory out
            -- twice.
            Pending[cid] = nil

            local src = srcOfCid(cid)

            -- Offline: the row keeps waiting. QBCore:Server:PlayerLoaded returns
            -- it the moment they come back.
            if src then restoreVault(src, cid, entry.reason) end
        end
    end
end

-- ── Handing out the loadout ───────────────────────────────────────────────

-- ── Gunsmith ──────────────────────────────────────────────────────────────
-- Per-player pistol builds (Config.Gunsmith). A GLOBAL table on purpose: this
-- file sits at Lua's 200-local limit, so no new top-level locals. Builds are
-- kept by citizenid and only live until the resource restarts.
FSGun = { builds = {}, last = {} }

function FSGun.cfg()
    local c = Config.Gunsmith
    return (c and c.enabled) and c or nil
end

function FSGun.option(slot, item)
    for i = 1, #slot.options do
        if slot.options[i].item == item then return slot.options[i] end
    end
end

---Validate whatever a client sent. Returns { [slotKey] = item }, cost — or nil, reason.
function FSGun.clean(build)
    local cfg = FSGun.cfg()
    if not cfg then return nil, 'The gunsmith is off.' end
    if type(build) ~= 'table' then return nil, 'Bad build.' end

    local clean, cost = {}, 0

    for i = 1, #cfg.slots do
        local slot = cfg.slots[i]
        local pick = build[slot.key]

        if pick ~= nil and pick ~= false and pick ~= '' then
            if type(pick) ~= 'string' then return nil, 'Bad build.' end

            local opt = FSGun.option(slot, pick)
            if not opt then return nil, ('%s: that attachment is not available.'):format(slot.label) end

            clean[slot.key] = pick
            cost = cost + (opt.cost or 0)
        end
    end

    if cost > cfg.budget then
        return nil, ('That build costs %d points, the limit is %d.'):format(cost, cfg.budget)
    end

    return clean, cost
end

function FSGun.components(build)
    local cfg = FSGun.cfg()
    local list = {}
    if not cfg or not build then return list end

    for i = 1, #cfg.slots do
        local pick = build[cfg.slots[i].key]
        if pick then list[#list + 1] = pick end
    end

    return list
end

---Called by giveLoadout for every item: the configured weapon gets the player's build.
function FSGun.apply(src, name, metadata)
    local cfg = FSGun.cfg()
    if not cfg or name ~= cfg.weapon then return metadata end

    local cid = cidOf(src)
    local comps = FSGun.components(cid and FSGun.builds[cid])
    if #comps == 0 then return metadata end

    metadata = metadata or {}
    metadata.components = comps

    return metadata
end

---The pistol as the loadout defines it (ammo etc.), so an equipped pistol matches the rest of the kit.
function FSGun.baseMeta()
    local cfg = FSGun.cfg()
    local loadout = activeLoadout()
    local meta = { registered = false }

    for i = 1, #(loadout and loadout.items or {}) do
        local entry = loadout.items[i]

        if entry.name == cfg.weapon and entry.metadata then
            meta = json.decode(json.encode(entry.metadata))
            break
        end
    end

    return meta
end

---Hand the pistol over with `build` fitted. Already carrying one: it is holstered, taken, and
---replaced in the same slot (same ammo and condition). Not carrying one: it is issued fresh.
---Returns true, componentsNowOnTheGun — or false, reason.
function FSGun.give(src, build)
    local cfg = FSGun.cfg()
    local inv = exports.ox_inventory
    local found = inv:Search(src, 'slots', cfg.weapon)
    local old = found and found[1]
    local meta = FSGun.baseMeta()

    meta.components = FSGun.components(build)

    if old then
        local om = old.metadata or {}
        meta.ammo = om.ammo or meta.ammo
        meta.durability = om.durability

        -- Put the old pistol away on the client FIRST. Replacing the item while it is still in the
        -- ped's hand leaves the old attachments on it until it is holstered, which is exactly the
        -- "I keep getting the old one" symptom.
        TriggerClientEvent('ox_inventory:disarm', src, true)
        Wait(250)

        if not inv:RemoveItem(src, cfg.weapon, 1, nil, old.slot) then return false, 'Could not take your old pistol.' end

        if not inv:AddItem(src, cfg.weapon, 1, meta, old.slot) then
            inv:AddItem(src, cfg.weapon, 1, om, old.slot)   -- put the old one back
            return false, 'The new pistol did not fit in your inventory.'
        end
    elseif not inv:AddItem(src, cfg.weapon, 1, meta) then
        return false, 'No room in your inventory for the pistol.'
    end

    -- Read it back: report what is REALLY on the gun, not what was asked for.
    local now = inv:Search(src, 'slots', cfg.weapon)
    local fitted = now and now[1] and now[1].metadata and now[1].metadata.components or {}
    local wanted = meta.components or {}

    -- ox_inventory handed back a pistol without the attachments that were asked for: write them
    -- straight onto the slot instead of trusting AddItem to have kept them.
    if #wanted > 0 and #fitted == 0 and now and now[1] then
        local md = now[1].metadata or {}

        md.components = wanted
        inv:SetMetadata(src, now[1].slot, md)

        now = inv:Search(src, 'slots', cfg.weapon)
        fitted = now and now[1] and now[1].metadata and now[1].metadata.components or {}

        print(('[%s] ^3gunsmith: AddItem dropped the components, forced them with SetMetadata -> %d fitted^0'):format(RESOURCE, #fitted))
    end

    print(('[%s] gunsmith: %s pistol for %s, components: %s'):format(RESOURCE, old and 'rebuilt' or 'issued', tostring(src), #fitted > 0 and table.concat(fitted, ', ') or 'none'))

    return true, fitted
end

---Is the pistol being held back until the player has built it?
function FSGun.skip(src, name)
    local cfg = FSGun.cfg()
    if not cfg or not cfg.chooseFirst or name ~= cfg.weapon then return false end

    local cid = cidOf(src)

    return not (cid and FSGun.builds[cid])
end

AddEventHandler('playerDropped', function() FSGun.last[source] = nil end)

-- A typo in the config must show up at boot, not as an attachment that never appears.
CreateThread(function()
    Wait(6000)
    local cfg = FSGun.cfg()
    if not cfg then return end

    if not exports.ox_inventory:Items(cfg.weapon) then
        print(('[%s] ^1Config.Gunsmith.weapon "%s" is not an ox_inventory item^0'):format(RESOURCE, cfg.weapon))
    end

    for i = 1, #cfg.slots do
        for j = 1, #cfg.slots[i].options do
            local item = cfg.slots[i].options[j].item
            if not exports.ox_inventory:Items(item) then
                print(('[%s] ^1Config.Gunsmith: "%s" is not an ox_inventory item^0'):format(RESOURCE, item))
            end
        end
    end
end)

local function giveLoadout(src)
    local loadout = activeLoadout()
    if not loadout then return false end

    if Config.EventWeight then exports.ox_inventory:SetMaxWeight(src, Config.EventWeight) end
    if Config.EventSlots then exports.ox_inventory:SetSlotCount(src, Config.EventSlots) end

    local given, missed = 0, {}
    local skippedGun = false

    for i = 1, #(loadout.items or {}) do
        local entry = loadout.items[i]

        if FSGun.skip(src, entry.name) then
            skippedGun = true
            goto continue
        end

        local metadata = entry.metadata and json.decode(json.encode(entry.metadata)) or nil
        metadata = FSGun.apply(src, entry.name, metadata)

        if exports.ox_inventory:AddItem(src, entry.name, entry.count, metadata) then
            given = given + 1
        else
            missed[#missed + 1] = ('%dx %s'):format(entry.count, entry.name)
        end

        ::continue::
    end

    if skippedGun then
        notify(src, 'inform', 'Your pistol is not issued yet: open the event panel, pick the Gunsmith tab, build it and press Equip.', 'Event')
    end

    if loadout.health or loadout.armour then
        TriggerClientEvent('lofi_event:setVitals', src, loadout.health, loadout.armour)
    end

    if #missed > 0 then
        print(('[%s] ^3loadout %s: could not give %s^0'):format(RESOURCE, Config.Loadout, table.concat(missed, ', ')))
        notify(src, 'error', ('Some of your loadout would not fit: %s'):format(table.concat(missed, ', ')), 'Event')
    end

    return given > 0
end

-- ── The squad outfit ──────────────────────────────────────────────────────
--
--  There is no uniform picker. The squad wears whatever the leader had on when
--  they made it, captured straight off their ped.
--
--  Both halves and the fallback go to the client, which picks — only the client
--  knows which ped model the player is actually on, and asking it once is
--  cheaper than tracking gender server-side.

local function pushOutfit(src, squad)
    if not src then return end

    if not squad or not squad.outfit then
        TriggerClientEvent('lofi_event:outfit', src, false)
        return
    end

    local fallback = Config.CrossBodyType == 'fallback' and getUniform(Config.FallbackUniform) or nil

    TriggerClientEvent('lofi_event:outfit', src, {
        squad = squad.name,
        leader = squad.outfit,                  -- { male = {...} } or { female = {...} }
        fallback = fallback and { male = fallback.male, female = fallback.female } or nil,
        mode = Config.CrossBodyType,
    })
end

local function clearOutfit(src)
    if src then TriggerClientEvent('lofi_event:outfit', src, false) end
end

---Ask a player's client what it is wearing right now. Returns
---{ male = {components, props} } or { female = ... }, keyed by their body type.
local function captureOutfit(src)
    local capture = lib.callback.await('lofi_event:captureOutfit', src)

    if type(capture) ~= 'table' or type(capture.gender) ~= 'string' then return nil end
    if capture.gender ~= 'male' and capture.gender ~= 'female' then return nil end

    return { [capture.gender] = { components = capture.components or {}, props = capture.props or {} } }
end

-- ── Lockdown ──────────────────────────────────────────────────────────────
--
--  A ready member's inventory is sealed. Without this the event is a weapon
--  printer: drop the loadout MK2 and 2000 rounds for a friend outside the
--  event, stand down, get your own gear handed back, repeat. It also stops the
--  reverse — carrying a rifle in to a pistols-only fight.
--
--  This is an ox_inventory hook, so it runs inside ox_inventory's own move
--  logic and covers everything that moves an item between inventories: drops,
--  stashes, trunks, gloveboxes, giving, and the shift-drag shortcuts. Using an
--  item, reloading, the wipe and the vault restore all go through different
--  code paths and are untouched.
--
--  It must be a table lookup and nothing else — a hook that yields or takes
--  more than a millisecond slows every inventory action on the server.

local function lockdownAllows(payload)
    -- The supply drop is meant to be looted by kitted players: taking items OUT of the live drop crate is
    -- allowed. Nothing goes the other way (a player cannot stash loadout gear in it).
    local drop = FSDrop and FSDrop.cur
    if drop and payload.fromType == 'stash' and payload.fromInventory == drop.id and payload.toType == 'player' then
        if not drop.checking then
            drop.checking = true
            SetTimeout(500, function()
                drop.checking = nil
                FSDrop.check()
            end)
        end

        return true
    end

    local from = payload.fromType == 'player' and Kitted[payload.fromInventory] or nil
    local to = payload.toType == 'player' and Kitted[payload.toInventory] or nil

    if not from and not to then return true end                      -- nothing to do with us
    if from and from == to then return Config.Lockdown.squadTrade end -- teammate handing over a mag

    return false
end

local function registerLockdown()
    if not Config.Lockdown.enabled then return end

    local ok, err = pcall(function()
        exports.ox_inventory:registerHook('swapItems', function(payload)
            if lockdownAllows(payload) then return end

            TriggerClientEvent('lofi_event:notify', payload.source, {
                type = 'error',
                title = 'Event',
                description = 'Nothing goes in or out of an event loadout.',
            })

            return false
        end)

        if Config.Lockdown.blockShops then
            exports.ox_inventory:registerHook('buyItem', function(payload)
                if not Kitted[payload.source] then return end

                TriggerClientEvent('lofi_event:notify', payload.source, {
                    type = 'error',
                    title = 'Event',
                    description = 'You cannot shop while you are kitted out.',
                })

                return false
            end)
        end
    end)

    if not ok then
        print(('[%s] ^1could not register the ox_inventory lockdown hook:^0 %s'):format(RESOURCE, err))
        print(('[%s] ^1ready players will be able to move loadout items out of the event^0'):format(RESOURCE))
    end
end

-- ── Squad operations ──────────────────────────────────────────────────────

local function squadOf(cid)
    local id = cid and Members[cid]
    return id and Squads[id] or nil
end

local function onCooldown(cid)
    local until_ = Cooldowns[cid]
    if not until_ then return 0 end

    local left = until_ - os.time()

    if left <= 0 then
        Cooldowns[cid] = nil
        return 0
    end

    return left
end

---May this member walk out right now, or are they mid-fight?
---
---Returns a message when they are locked, false when they are free to go.
---Only ever consulted for PLAYER-initiated exits — an admin ending a squad from
---/eventadmin does not ask.
local function leaveBlocked(squad, cid)
    local lock = Config.Leave and Config.Leave.combatLock or 0
    if lock <= 0 then return false end

    local member = squad.members[cid]
    if not member or not member.src then return false end

    -- The server's own stamp (health dropping, seen in the vitals thread) is the
    -- authority. This asks the client one extra question on top: "are you
    -- shooting at people right now?", which catches an aggressor who has not
    -- been hit yet. It is only ever additive — a client that lies still cannot
    -- clear a stamp the server made, so the worst a cheat achieves is the
    -- protection this file already had without it.
    local state = lib.callback.await('lofi_event:playerState', member.src)

    if state and state.inCombat then noteDamage(member) end

    local left = combatLeft(member)

    if left > 0 then
        return ('You are still in the fight — you can leave in %d second(s).'):format(left)
    end

    return false
end

---Is the player somewhere they are allowed to create / join from?
---
---Two sources, and either one is enough to block. The replicated statebags are
---authoritative — `isDead` is set server-side by p_ambulancejob and `isCuffed`
---by origen_police, so a modified client cannot clear them. The client callback
---then covers what no statebag knows (sitting in a vehicle) and catches a death
---the statebag has not caught up with yet.
local function stateBlocked(src)
    if not Config.Block.dead and not Config.Block.cuffed and not Config.Block.inVehicle then
        return false
    end

    local bag = Player(src).state

    if Config.Block.dead and (bag.isDead == true or bag.dead == true) then
        return 'You cannot do that while you are down.'
    end

    if Config.Block.cuffed and (bag.isCuffed == true or bag.cuffed == true or bag.handcuffed == true) then
        return 'You cannot do that while you are cuffed.'
    end

    local state = lib.callback.await('lofi_event:playerState', src)

    if not state then return 'Could not read your state, try again.' end
    if Config.Block.dead and state.dead then return 'You cannot do that while you are down.' end
    if Config.Block.cuffed and state.cuffed then return 'You cannot do that while you are cuffed.' end
    if Config.Block.inVehicle and state.inVehicle then return 'Get out of the vehicle first.' end

    return false
end

-- ── The round ─────────────────────────────────────────────────────────────
--
--  Last squad standing. The rule that shapes the rest of this block is that
--  DEATH IS FINAL: once the round is running, going down puts a player out and
--  nothing in the world puts them back — not an EMS, not a medkit, not a
--  respawn. Only an admin, deliberately, from the Admin tab.
--
--  So elimination is decided HERE, off the health this file already reads from
--  every ped every 1.5 seconds — not from the client's death report. A client
--  can crash before it reports, or lie about it; it cannot hide from the
--  server reading its own ped. The client report is still used, but only for
--  WHO killed them, which is the one thing only that client knows.

---Forward declaration. endRound takes the zone down with it, but the zone
---block sits below this one — without this, `zoneStop` there resolves to a
---global that is never set and ending a round throws.
local zoneStop

local Round = {
    active = false,
    started = nil,
    -- Squad ids in the order they were knocked out. Reversed, this is the
    -- results table: the last one to fall came second, and whoever is left
    -- standing when the list is one short of the field has won.
    fallen = {},
    solo = Config.SoloDefault and true or false,   -- admin switch: allow a one-squad round (see /eventsolo)
    soloRun = false,                               -- the running round was started alone: it never ends by itself
}

local function roundOn()
    return Config.Round and Config.Round.enabled and Round.active
end

---Everyone still in it, by squad.
local function livingCount(squad)
    local n = 0

    for _, member in pairs(squad.members) do
        if not member.eliminated then n = n + 1 end
    end

    return n
end

local function announce(text, sub)
    for _, squad in pairs(Squads) do
        for _, member in pairs(squad.members) do
            if member.src then
                TriggerClientEvent('lofi_event:announce', member.src, text, sub)
            end
        end
    end

    print(('[%s] announce | %s%s'):format(RESOURCE, text, sub and (' — ' .. sub) or ''))
end

---Every player still in a squad, kills first. Used for the results and for the
---scoreboard the panel draws mid-round.
local function killTable()
    local out = {}

    for _, squad in pairs(Squads) do
        for cid, member in pairs(squad.members) do
            out[#out + 1] = {
                cid = cid,
                name = member.name,
                squad = squad.name,
                colorHex = (Config.Colors[squad.color] or Config.Colors[1]).hex,
                kills = member.kills or 0,
                deaths = member.deaths or 0,
                eliminated = member.eliminated or false,
            }
        end
    end

    table.sort(out, function(a, b)
        if a.kills ~= b.kills then return a.kills > b.kills end
        return a.name < b.name
    end)

    return out
end

local function squadKills(squad)
    local n = 0

    for _, member in pairs(squad.members) do n = n + (member.kills or 0) end

    return n
end

-- ── FiveStars experience: callouts and round stats ────────────────────────
--  Display only. Nothing here decides anything: it reads the kills the round
--  already credits and turns them into on-screen moments (first blood,
--  multi-kills, streaks) and the per-squad stats board at the end.

local MULTI_WINDOW = 10   -- seconds between kills that still count as one multi-kill

local function fxAll(payload)
    for _, squad in pairs(Squads) do
        for _, member in pairs(squad.members) do
            if member.src then TriggerClientEvent('lofi_event:fx', member.src, payload) end
        end
    end
end

local function squadHex(squad)
    return squad and (Config.Colors[squad.color] or Config.Colors[1]).hex or nil
end

---Call once per credited kill (after killer.kills was incremented).
---@param killer table|nil   the credited member, nil when nobody is credited
---@param killerSquad table|nil
---@param victim table|nil
local function noteKill(killer, killerSquad, victim)
    if victim then victim.streak = 0 end
    if not killer then return end

    local now = os.time()

    killer.streak = (killer.streak or 0) + 1
    killer.bestStreak = math.max(killer.bestStreak or 0, killer.streak)
    killer.multi = (killer.lastKillAt and now - killer.lastKillAt <= MULTI_WINDOW) and (killer.multi or 1) + 1 or 1
    killer.lastKillAt = now

    if not Round.active then return end

    local color = squadHex(killerSquad)

    if not Round.firstBlood then
        Round.firstBlood = killer.name
        killer.firstBlood = true
        fxAll({ type = 'firstblood', name = killer.name, squad = killerSquad and killerSquad.name, color = color })
    end

    if killer.multi >= 2 and killer.src then
        TriggerClientEvent('lofi_event:fx', killer.src, { type = 'multi', n = killer.multi })
    end

    if killer.streak == 3 or killer.streak == 5 or killer.streak == 8 or killer.streak == 12 then
        fxAll({ type = 'streak', name = killer.name, n = killer.streak, squad = killerSquad and killerSquad.name, color = color })
    end
end

---Squads worst-to-best becomes best-to-worst.
---
---Anything still alive shares the top, which only happens when a round is
---stopped before it finished. Those are sorted on kills and then survivors,
---because `pairs()` order is a hash order — it looked like a result and was
---not one, and the first squad the table happened to yield was being crowned.
local function squadStandings()
    local out = {}
    local placed = {}
    local living = {}

    for _, squad in pairs(Squads) do
        if livingCount(squad) > 0 then living[#living + 1] = squad end
    end

    table.sort(living, function(a, b)
        local ak, bk = squadKills(a), squadKills(b)

        if ak ~= bk then return ak > bk end

        local al, bl = livingCount(a), livingCount(b)

        if al ~= bl then return al > bl end

        return a.id < b.id
    end)

    for i = 1, #living do
        local squad = living[i]

        out[#out + 1] = { id = squad.id, name = squad.name,
            colorHex = (Config.Colors[squad.color] or Config.Colors[1]).hex }
        placed[squad.id] = true
    end

    for i = #Round.fallen, 1, -1 do
        local squad = Squads[Round.fallen[i]]

        if squad and not placed[squad.id] then
            out[#out + 1] = { id = squad.id, name = squad.name,
                colorHex = (Config.Colors[squad.color] or Config.Colors[1]).hex }
            placed[squad.id] = true
        end
    end

    return out
end

local function endRound(reason)
    if FSCTF and FSCTF.active then return FSCTF.finish(reason) end
    if not Round.active then return end

    Round.active = false
    Round.soloRun = false
    if Round.hud then Round.hud() end

    local order = squadStandings()      -- best first
    local killers = killTable()
    local place = {}                    -- [squadId] = finishing position
    local outTotal = 0

    for i = 1, #order do
        place[order[i].id] = i

        -- A placing with nothing beside it is just a list of names. What a
        -- squad did — how many they took down, how many of them were left —
        -- is the part worth reading.
        local squad = Squads[order[i].id]
        local kills, alive = 0, 0

        if squad then
            for _, member in pairs(squad.members) do
                kills = kills + (member.kills or 0)

                if member.eliminated then outTotal = outTotal + 1 else alive = alive + 1 end
            end
        end

        order[i].kills = kills
        order[i].alive = alive
    end

    local top = Config.Round.topSquads or 3
    local best = Config.Round.topKillers or 3

    -- The full stats board: every squad, every member. The FiveStars results
    -- screen draws one card per squad from this.
    local roundTime = Round.started and (os.time() - Round.started) or 0
    local board, mvp, longest = {}, nil, nil

    for i = 1, #order do
        local squad = Squads[order[i].id]
        local entry = { place = i, name = order[i].name, colorHex = order[i].colorHex,
            kills = order[i].kills or 0, alive = order[i].alive or 0, deaths = 0, size = 0,
            survived = 0, members = {} }

        if squad then
            for _, m in pairs(squad.members) do
                local survived = (m.eliminatedAt and Round.started) and math.max(0, m.eliminatedAt - Round.started) or roundTime
                local row = { name = m.name, kills = m.kills or 0, deaths = m.deaths or 0,
                    streak = m.bestStreak or 0, alive = not m.eliminated, survived = survived,
                    firstBlood = m.firstBlood or false }

                entry.members[#entry.members + 1] = row
                entry.size = entry.size + 1
                entry.deaths = entry.deaths + row.deaths
                entry.survived = math.max(entry.survived, survived)

                if not mvp or row.kills > mvp.kills or (row.kills == mvp.kills and row.survived > mvp.survived) then
                    mvp = { name = row.name, kills = row.kills, survived = row.survived, squad = entry.name, colorHex = entry.colorHex }
                end

                if row.streak > 1 and (not longest or row.streak > longest.streak) then
                    longest = { name = row.name, streak = row.streak, squad = entry.name, colorHex = entry.colorHex }
                end
            end

            table.sort(entry.members, function(a, b)
                if a.kills ~= b.kills then return a.kills > b.kills end
                if a.survived ~= b.survived then return a.survived > b.survived end
                return (a.name or '') < (b.name or '')
            end)
        end

        board[i] = entry
    end

    -- How many squads were still standing when it stopped. One is a winner;
    -- more than one is a round that did not finish, and calling the top of
    -- that list "the winner" is a lie the board used to tell.
    local standing = 0

    for _, squad in pairs(Squads) do
        if livingCount(squad) > 0 then standing = standing + 1 end
    end

    local results = {
        squads = {},
        killers = {},
        reason = reason,
        decided = standing <= 1,
        standing = standing,
        duration = Round.started and (os.time() - Round.started) or 0,
        eliminated = outTotal,
        field = #order,
        board = board,
        mvp = (mvp and mvp.kills > 0) and mvp or nil,
        firstBlood = Round.firstBlood,
        longest = longest,
    }

    for i = 1, math.min(top, #order) do results.squads[i] = order[i] end
    for i = 1, math.min(best, #killers) do results.killers[i] = killers[i] end

    -- Tailored per recipient. "Bravo wins" is the headline; "you came third
    -- with four kills" is the bit each player actually wants, and it is
    -- different for every one of them.
    for _, squad in pairs(Squads) do
        for _, member in pairs(squad.members) do
            if member.src then
                local copy = {}

                for k, v in pairs(results) do copy[k] = v end

                copy.you = {
                    place = place[squad.id],
                    of = #order,
                    kills = member.kills or 0,
                    deaths = member.deaths or 0,
                    squad = squad.name,
                    name = member.name,
                    streak = member.bestStreak or 0,
                    colorHex = (Config.Colors[squad.color] or Config.Colors[1]).hex,
                    -- Only a won round has a winner. Coming top of a stopped
                    -- one is not the same thing and should not feel like it.
                    won = results.decided and place[squad.id] == 1,
                }

                TriggerClientEvent('lofi_event:results', member.src, copy)
            end
        end
    end

    -- The zone belongs to the round. It has no meaning once nobody is
    -- fighting, and leaving it up would keep hurting people over nothing.
    zoneStop(true)

    local winner = results.squads[1]

    log('round-end', winner and winner.name or nil, nil, nil,
        ('%s | winner=%s | %ds | %d eliminated'):format(
            reason or 'ended', winner and winner.name or 'nobody', results.duration, outTotal))

    if winner and results.decided then
        announce(winner.name .. ' wins', 'Last squad standing')
    elseif winner then
        announce('Round stopped', ('%d squads still standing'):format(standing))
    end
end

---Pushes the round bar (squads left, elapsed) to everyone in a squad. Kept on the Round table: this file is near
---Lua's 200-local limit, so no new top-level local.
Round.hud = function()
    if not Config.RoundHud then return end
    local field, standing = 0, 0
    for _, squad in pairs(Squads) do
        local any = false
        for _, m in pairs(squad.members) do if m.ready then any = true break end end
        if any then
            field = field + 1
            if livingCount(squad) > 0 then standing = standing + 1 end
        end
    end
    local payload = { active = Round.active and true or false, elapsed = Round.started and (os.time() - Round.started) or 0,
        standing = standing, field = field, solo = Round.soloRun and true or false }
    for _, squad in pairs(Squads) do
        for _, m in pairs(squad.members) do
            if m.src then TriggerClientEvent('lofi_event:roundHud', m.src, payload) end
        end
    end
end

---Called every time somebody is eliminated. Checks whether that emptied their
---squad, and whether that left only one squad standing.
local function afterElimination()
    if not Round.active then return end

    local standing = {}

    for _, squad in pairs(Squads) do
        if livingCount(squad) > 0 then
            standing[#standing + 1] = squad
        else
            -- Recorded once, the first time it empties.
            local already = false

            for i = 1, #Round.fallen do
                if Round.fallen[i] == squad.id then already = true break end
            end

            if not already then
                Round.fallen[#Round.fallen + 1] = squad.id
                announce(squad.name .. ' is out', ('%d squad(s) left'):format(#standing))
                fxAll({ type = 'squadout', name = squad.name, color = squadHex(squad),
                    left = #standing, place = #standing + 1, kills = squadKills(squad) })
                log('squad-out', squad.name, nil, nil, 'all members eliminated')
            end
        end
    end

    Round.hud()
    if #standing <= 1 and not Round.soloRun then endRound('last squad standing') end
end

---@param member table
---@param squad table
local function eliminate(member, squad)
    -- Steal the Flag: nobody is eliminated, they respawn at their base (FSCTF is defined at the end of this file)
    if FSCTF and FSCTF.active then return FSCTF.onDown(member, squad) end

    if member.eliminated then return end

    member.eliminated = true
    member.eliminatedAt = os.time()

    if member.src then
        TriggerClientEvent('lofi_event:eliminated', member.src)

        -- Optional and off by default: taking the kit away is what stops an
        -- eliminated player being revived by a passing EMS and carrying on.
        if Config.Round.stripOnEliminate then
            exports.ox_inventory:ClearInventory(member.src)
        end
    end

    log('eliminated', squad.name, member.cid, member.name, 'round elimination')

    afterElimination()
end

-- ── The zone ──────────────────────────────────────────────────────────────
--
--  A shrinking circle. Everything about it is decided here: where it is, how
--  big, which phase it is in, and who is being hurt by it. The client draws a
--  wall and flashes a warning, and is never asked whether it is inside —
--  a client that lied about that would simply be immune to the whole idea.

local Zone = {
    active = false,
    x = 0.0, y = 0.0, z = 0.0,
    radius = 0.0,
    target = 0.0,           -- what it is shrinking towards
    fromRadius = 0.0,
    nx = 0.0, ny = 0.0,     -- where the next circle is centred
    fx = 0.0, fy = 0.0,     -- where it started this phase
    phase = 0,
    damage = 0,
    shrinking = false,
    -- GetGameTimer() in MILLISECONDS, not os.clock(): os.clock returns
    -- processor time, which is not wall time and drifts against it under load.
    -- A zone timed on it closes early, late, or not at all.
    until_ = 0,
    placed = false,         -- an admin has chosen a centre
}

local function zoneView()
    if not Zone.active then return { active = false, placed = Zone.placed,
        x = Zone.x, y = Zone.y, radius = Zone.radius } end

    return {
        active = true,
        placed = true,
        x = Zone.x, y = Zone.y, z = Zone.z,
        radius = Zone.radius,
        nx = Zone.nx, ny = Zone.ny,
        next = Zone.target,
        phase = Zone.phase,
        phases = #(Config.Zone.phases or {}),
        damage = Zone.damage,
        shrinking = Zone.shrinking,
        left = math.max(0, math.floor((Zone.until_ - GetGameTimer()) / 1000)),
    }
end

---Exposed as a global because pushSquad sits several hundred lines above this
---block and needs it — a forward declaration that far from its definition is
---worse than the global.
function ZonePushTo(src)
    if src then TriggerClientEvent('lofi_event:zone', src, zoneView()) end
end

---Admins who have touched the zone. They are not necessarily IN the event —
---an admin running a round from the sidelines has no squad, so the roster loop
---below would never reach them and the circle they just placed would be
---invisible to the one person who needs to see it.
local ZoneWatchers = {}

---Everyone who is in the event, plus those watchers. Sent on every change
---rather than polled.
local function pushZone()
    local view = zoneView()
    local sent = {}

    for _, squad in pairs(Squads) do
        for _, member in pairs(squad.members) do
            if member.src and not sent[member.src] then
                sent[member.src] = true
                TriggerClientEvent('lofi_event:zone', member.src, view)
            end
        end
    end

    for src in pairs(ZoneWatchers) do
        if not sent[src] then
            if GetPlayerName(src) then
                TriggerClientEvent('lofi_event:zone', src, view)
            else
                ZoneWatchers[src] = nil   -- they have gone
            end
        end
    end
end

---Assigns to the forward-declared local above, NOT a new one — `local function
---zoneStop` here would shadow it and leave endRound calling nil.
function zoneStop(quiet)
    if not Zone.active then return end

    Zone.active = false
    Zone.shrinking = false

    -- Cleared for EVERYONE, not just participants: somebody who left the squad
    -- mid-round still has the blips on their map.
    TriggerClientEvent('lofi_event:zone', -1, { active = false, placed = Zone.placed,
        x = Zone.x, y = Zone.y, radius = Zone.radius })

    ZoneWatchers = {}

    if not quiet then announce('The zone is down', nil) end
end

---Pick where the next circle sits: somewhere inside the one that is closing,
---so the last ground is not always the middle of the map.
local function zoneAim(target)
    local drift = Config.Zone.drift or 0

    if drift <= 0 or target >= Zone.radius then
        Zone.nx, Zone.ny = Zone.x, Zone.y
        return
    end

    local room = (Zone.radius - target) * drift
    local angle = math.random() * math.pi * 2
    local dist = math.random() * room

    Zone.nx = Zone.x + math.cos(angle) * dist
    Zone.ny = Zone.y + math.sin(angle) * dist
end

local function zoneNextPhase()
    local phases = Config.Zone.phases or {}

    Zone.phase = Zone.phase + 1

    local phase = phases[Zone.phase]

    if not phase then
        -- Out of phases: the circle stays where it is and keeps hurting.
        Zone.shrinking = false
        Zone.until_ = GetGameTimer() + 86400000

        announce('The zone has closed', nil)
        pushZone()

        return
    end

    Zone.damage = phase.damage or 1

    -- `to` is a fraction of where the circle is NOW, so the same schedule fits
    -- any arena: a 1500 m one and a 300 m one both lose about 30% a phase
    -- rather than the small one sitting still while the big one drops 750
    -- metres in a single shrink. `radius` is still honoured as an absolute
    -- override for a phase that should be a fixed size.
    local target

    if phase.to then
        target = Zone.radius * phase.to
    elseif phase.radius then
        target = phase.radius
    else
        target = Zone.radius
    end

    -- Never bigger than it already is — the interpolation runs happily in both
    -- directions, so an unclamped target would EXPAND a hand-placed circle —
    -- and never tighter than the floor.
    Zone.target = math.max(Config.Zone.minRadius or 10.0, math.min(target, Zone.radius))
    Zone.fromRadius = Zone.radius
    Zone.fx, Zone.fy = Zone.x, Zone.y
    Zone.shrinking = false
    Zone.until_ = GetGameTimer() + (phase.hold or 30) * 1000

    zoneAim(Zone.target)
    pushZone()

    announce(('Zone %d of %d'):format(Zone.phase, #phases),
        ('Closing in %d seconds'):format(phase.hold or 30))
end

---Put the arena around the people who are about to fight in it.
---
---Used when a round starts and nobody placed one by hand. Centring on the
---average of everyone kitted means the circle is always around the fight
---rather than around wherever an admin last stood.
local function zoneAuto()
    local sx, sy, sz, n = 0.0, 0.0, 0.0, 0

    for _, squad in pairs(Squads) do
        for _, member in pairs(squad.members) do
            if member.src and member.ready then
                local ped = GetPlayerPed(member.src)

                if ped and ped ~= 0 then
                    local pos = GetEntityCoords(ped)

                    sx, sy, sz, n = sx + pos.x, sy + pos.y, sz + pos.z, n + 1
                end
            end
        end
    end

    if n == 0 then return false end

    Zone.x, Zone.y, Zone.z = sx / n, sy / n, sz / n
    Zone.radius = Config.Zone.radius or 400.0
    Zone.placed = true

    return true
end

local function zoneStart(x, y, z, radius)
    if not Config.Zone or not Config.Zone.enabled then return false end

    Zone.x, Zone.y, Zone.z = x, y, z
    Zone.radius = radius or Config.Zone.radius or 400.0
    Zone.phase = 0
    Zone.active = true
    Zone.placed = true

    zoneNextPhase()

    return true
end

-- ── The kill feed ─────────────────────────────────────────────────────────
--
--  The victim's client is the only place that knows who killed it and with
--  what — GetPedSourceOfDeath / GetPedCauseOfDeath read off its own ped. So the
--  report has to come from the client, and everything a client says has to be
--  treated as a claim rather than a fact.
--
--  What is checked here:
--
--    * the victim is a kitted member of a live squad
--    * the server independently sees them as DOWN before the row is broadcast,
--      so nobody can print a fake kill for a player who is standing up
--    * one report per member per DEATH_COOLDOWN, so a modified client cannot
--      spam the feed
--    * the killer is resolved from the server id to a real player, and their
--      name comes from the server's own record, never from the payload
--
--  What is NOT guaranteed: the victim naming the wrong killer. That is the one
--  thing only their client can see, and the feed is cosmetic, so it is accepted
--  and the death itself stays verified.

local Causes = {}       -- [hash] = { label = string, icon = string?, kind = string }
local causesBuilt = false
local nextFeedId = 0

---Built once, on the first death, so ox_inventory is certainly up by then.
---
---Config.DeathCauses goes in first and wins, then every weapon ox_inventory
---knows about is added under its OWN label — so the feed says whatever the
---item list says, and a weapon added to the server shows up here for free.
local function buildCauses()
    causesBuilt = true

    for name, cause in pairs(Config.DeathCauses or {}) do
        Causes[joaat(name)] = {
            label = (cause.label or name):upper(),
            icon = cause.icon,
            glyph = cause.glyph or 'skull',
            kind = 'environment',
        }
    end

    local ok, items = pcall(function() return exports.ox_inventory:Items() end)

    if not ok or type(items) ~= 'table' then
        print(('[%s] kill feed: could not read the ox_inventory item list — weapons will show as KILLED.'):format(RESOURCE))
        return
    end

    local weapons, named = 0, 0

    for _ in pairs(Config.DeathCauses or {}) do named = named + 1 end

    for name, item in pairs(items) do
        if type(name) == 'string' and name:sub(1, 7) == 'WEAPON_' then
            local hash = joaat(name)

            if not Causes[hash] then
                Causes[hash] = {
                    label = (item.label or name):upper(),
                    -- ox_inventory names its item pictures after the item, so
                    -- the key IS the file: web/images/<name>.png. The page
                    -- reads them over nui:// and falls back to the gun vector
                    -- if one is missing.
                    image = name,
                    glyph = 'gun',
                    kind = 'weapon',
                }

                weapons = weapons + 1
            end
        end
    end

    debug('kill feed: %d weapon labels + %d named causes', weapons, named)
end

local function causeOf(hash)
    if not causesBuilt then buildCauses() end

    if not hash or hash == 0 then
        return { label = 'DIED', glyph = 'skull', kind = 'unknown' }
    end

    return Causes[hash] or { label = 'KILLED', glyph = 'gun', kind = 'weapon' }
end

---One death per player per 3 s. Two deaths that close together is a bug or a
---cheat, never a fight.
local DEATH_COOLDOWN = 3

---Send one row to everybody who should see it, tagging each copy with what the
---recipient's own part in it was so the client never has to work it out.
local function broadcastKill(row, victimSquad)
    local scope = Config.KillFeed.scope == 'squad' and 'squad' or 'event'

    for _, squad in pairs(Squads) do
        if scope == 'event' or squad.id == victimSquad.id then
            for cid, member in pairs(squad.members) do
                if member.src then
                    local copy = {}
                    for k, v in pairs(row) do copy[k] = v end

                    copy.mine = (cid == row.victimCid and 'victim')
                        or (cid == row.killerCid and 'killer')
                        or nil

                    TriggerClientEvent('lofi_event:kill', member.src, copy)
                end
            end
        end
    end
end

---The victim's client reporting its own death. `payload.killer` is a server id
---or nil, `payload.cause` the weapon hash the game gave them.
-- ── Who really killed them ────────────────────────────────────────────────
-- The victim's client used to be trusted for the killer's id, so a cheater (or two friends) could credit
-- kills to anybody or frame a rival. The server now asks the game itself who the source of death was.
-- Result: playerSrc|nil, certain. `certain` = the server could tell for itself.
FSKill = {}

function FSKill.cfg()
    local c = Config.KillFeed or {}

    return c.verifyKiller ~= false, tonumber(c.claimRange) or 150.0
end

function FSKill.resolve(victimSrc, claimedSrc)
    local verify, range = FSKill.cfg()

    if not verify then return claimedSrc, false end

    local ok, killer, certain = pcall(function()
        local vped = GetPlayerPed(victimSrc)

        if not vped or vped == 0 then return nil, false end

        local sod = GetPedSourceOfDeath(vped)

        if sod and sod ~= 0 then
            -- killed by a vehicle: the driver did it
            if GetEntityType(sod) == 2 then
                local driver = GetPedInVehicleSeat(sod, -1)
                if driver and driver ~= 0 then sod = driver end
            end

            if GetEntityType(sod) == 1 then
                for _, id in ipairs(GetPlayers()) do
                    local n = tonumber(id)

                    if n and GetPlayerPed(n) == sod then return n, true end
                end
            end

            -- an NPC, an object, the world: nobody gets the kill
            return nil, true
        end

        -- The game does not say. Accept the client's claim only for a real player who is actually near the victim.
        if claimedSrc and claimedSrc > 0 and claimedSrc ~= victimSrc then
            local kped = GetPlayerPed(claimedSrc)

            if kped and kped ~= 0 and #(GetEntityCoords(kped) - GetEntityCoords(vped)) <= range then
                return claimedSrc, false
            end
        end

        return nil, false
    end)

    if not ok then return claimedSrc, false end    -- a native missing on this build: keep the old behaviour

    return killer, certain
end

RegisterNetEvent('lofi_event:death', function(payload)
    local src = source

    if not Config.KillFeed or not Config.KillFeed.enabled then return end
    if type(payload) ~= 'table' then return end

    local cid = cidOf(src)
    if not cid then return end

    local squad = squadOf(cid)
    if not squad then return end

    local member = squad.members[cid]
    if not member or not member.ready then return end

    local now = os.time()

    if member.lastDeath and (now - member.lastDeath) < DEATH_COOLDOWN then return end

    local cause = causeOf(tonumber(payload.cause))

    -- The killer is looked up, never taken from the payload. A server id that
    -- is not a player, or is the victim, means nobody else did it.
    local killerCid, killerName, killerSquad
    local killerSrc = tonumber(payload.killer)

    if killerSrc and killerSrc > 0 and killerSrc ~= src then
        killerCid = cidOf(killerSrc)

        if killerCid then
            local Player = getPlayer(killerSrc)
            killerName = Player and nameOf(Player) or nil
            killerSquad = squadOf(killerCid)
        end
    end

    -- Their own ped was the source of death. NOT "we could not resolve a
    -- killer" — an NPC, or a player who has since disconnected, leaves us
    -- without a name but is nobody's suicide.
    local suicide = killerSrc ~= nil and killerSrc == src

    if cause.kind == 'environment' or suicide then
        if not Config.KillFeed.showSelfDeaths then return end
    end

    -- Claimed the moment the report is accepted, not when it is confirmed.
    -- The confirm below can wait up to 1.5 s, and without this a second report
    -- landing inside that window passes the cooldown check — which is still
    -- unset — and broadcasts the same death twice.
    if member.deathPending then return end

    member.deathPending = true

    -- The guard. Trust the client for who and with what; trust ourselves for
    -- whether they are actually down. A death the server cannot see does not
    -- reach the feed. Checked twice because the report can beat the ped's own
    -- health across the network by a frame or two.
    local function confirm(attempt)
        if vitalsOf(src) > 0 then
            if attempt < 2 then
                return SetTimeout(750, function() confirm(attempt + 1) end)
            end

            member.deathPending = nil
            debug('kill feed: discarded a death report from %s — they are not down', member.name)
            return
        end

        member.deathPending = nil

        if member.lastDeath and (os.time() - member.lastDeath) < DEATH_COOLDOWN then return end

        -- Replace what the client claimed with what the server can see.
        do
            local realSrc, certain = FSKill.resolve(src, killerSrc)

            if realSrc ~= killerSrc then
                debug('kill feed: %s claimed %s as the killer, the server says %s%s', member.name, tostring(killerSrc), tostring(realSrc),
                    certain and '' or ' (not certain)')
            end

            killerSrc = realSrc
            killerCid, killerName, killerSquad = nil, nil, nil

            if killerSrc and killerSrc > 0 and killerSrc ~= src then
                killerCid = cidOf(killerSrc)

                if killerCid then
                    local KillerPlayer = getPlayer(killerSrc)
                    killerName = KillerPlayer and nameOf(KillerPlayer) or nil
                    killerSquad = squadOf(killerCid)
                end
            end

            suicide = killerSrc ~= nil and killerSrc == src
        end

        member.lastDeath = os.time()
        member.deaths = (member.deaths or 0) + 1

        -- The kill goes to whoever the victim's client named, and only when
        -- somebody else actually did it. A teamkill or a grenade at your own
        -- feet is not a point. killerSquad was already resolved above.
        if killerCid and killerSquad and not suicide and killerSquad.id ~= squad.id then
            local killer = killerSquad.members[killerCid]

            if killer then
                killer.kills = (killer.kills or 0) + 1
                noteKill(killer, killerSquad, member)
            else
                noteKill(nil, nil, member)
            end
        else
            noteKill(nil, nil, member)
        end

        nextFeedId = nextFeedId + 1

        local kind = cause.kind == 'environment' and 'environment'
            or suicide and 'suicide'
            or killerCid and 'kill'
            or 'unknown'

        local row = {
            id = nextFeedId,
            victim = member.name,
            victimCid = cid,
            victimSquad = squad.name,
            victimColor = (Config.Colors[squad.color] or Config.Colors[1]).hex,
            killer = killerName,
            killerCid = killerCid,
            killerSquad = killerSquad and killerSquad.name or nil,
            killerColor = killerSquad and (Config.Colors[killerSquad.color] or Config.Colors[1]).hex or nil,
            -- A teamkill is worth seeing at a glance: same squad, and it was not
            -- the world or their own hand that did it.
            teamkill = (killerSquad ~= nil and killerSquad.id == squad.id) or false,
            label = cause.label,
            icon = cause.icon,      -- classic style: the character before the label
            image = cause.image,    -- icons style: the ox_inventory picture
            glyph = cause.glyph,    -- icons style: the drawn fallback
            kind = kind,
            lifetime = Config.KillFeed.lifetime or 8,
        }

        broadcastKill(row, squad)

        if Config.KillFeed.log then
            log('death', squad.name, cid, member.name, killerName
                and ('killed by %s (%s)'):format(killerName, cause.label)
                or cause.label)
        end
    end

    confirm(1)
end)

---Vault, wipe, loadout. Every failure path leaves the member exactly as they
---were. With Config.KitOnJoin this runs as part of joining, so there is no
---window in which somebody sits in a squad holding their own guns.
local function kitMember(squad, cid)
    local member = squad.members[cid]
    if not member or not member.src then return false, 'They are not here.' end
    if member.ready then return false, 'You are already kitted.' end

    local src = member.src

    -- SEALED BEFORE THE SNAPSHOT, not after the wipe, and the order is the whole
    -- point. storeVault makes three database round trips between reading their
    -- inventory and emptying it. With the seal applied afterwards, a player
    -- spends those round trips already recorded in the vault and still free to
    -- move things out — drop a rifle on the floor in that window and it is on
    -- the ground AND in the vault, and the restore duplicates it for you.
    --
    -- The window is not theoretical: it is however long oxmysql takes to answer
    -- three queries, which on a loaded server is long enough to drag an item.
    --
    -- `owned` so that only whoever actually applied the seal can lift it. Two
    -- kit attempts can overlap on one player (a join in flight while an admin
    -- presses "Ready everyone"); the second one loses the vault's primary key
    -- and fails, and without this its cleanup would unseal the first one
    -- mid-flight, leaving a kitted player with no lockdown at all.
    local owned = Kitted[src] == nil

    if owned then Kitted[src] = squad.id end

    ---Every failure path has to give the seal back, or a member whose vault
    ---write failed is left with an inventory nothing can move in or out of.
    local function fail(message)
        if owned then Kitted[src] = nil end
        return false, message
    end

    if Config.Vault.enabled and Config.WipeInventory then
        local items = snapshotInventory(src)

        if not items then
            return fail('Your inventory could not be read — nothing was taken.')
        end

        local ok, err = storeVault(cid, member.name, squad.name, items)

        if not ok then
            log('kit-fail', squad.name, cid, member.name, err)
            return fail(err or 'Your gear could not be stored — nothing was taken.')
        end
    end

    -- storeVault yields on the database, and a squad can end inside that yield.
    -- Bail rather than kitting somebody into a table nothing points at any more
    -- — their vault row is written, so the login sweep still hands it back.
    if not Squads[squad.id] or squad.members[cid] ~= member then
        return fail('The squad ended while you were joining — your gear is safe and comes back shortly.')
    end

    if Config.WipeInventory then
        local keep = (#Config.KeepItems > 0) and Config.KeepItems or nil
        exports.ox_inventory:ClearInventory(src, keep)
    end

    if FSGun.cfg() and FSGun.cfg().chooseFirst then FSGun.builds[cid] = nil end   -- a fresh kit chooses its pistol again

    giveLoadout(src)

    member.ready = true
    member.lastHit = nil

    -- A fresh kit is a fresh life: the last death and any report still waiting
    -- on confirmation belong to the one before it.
    member.lastDeath = nil
    member.deathPending = nil

    -- A backstop, not the main path. Joining already does this — but somebody
    -- kitted by an admin's "Ready everyone", or joining on a config where
    -- KitOnJoin is off, would otherwise reach the loadout still on shift.
    offDutyForEvent(src, squad, cid, member.name)
    Kitted[src] = squad.id   -- re-asserted: `owned` may have been false above

    log('kit', squad.name, cid, member.name, ('loadout=%s'):format(Config.Loadout))

    return true
end

---Stand down: hand the kit back and sit in the squad in your own gear. Only
---reachable when Config.AllowStandDown is on — see the config for why it is off.
local function unkitMember(squad, cid, reason, immediate)
    local member = squad.members[cid]
    if not member or not member.ready then return false end

    if member.src then
        Kitted[member.src] = nil
        resetLimits(member.src)
    end

    member.ready = false

    queueReturn(member.src, cid, member.name, reason or 'stood down', immediate)

    log('standdown', squad.name, cid, member.name, reason)

    return true
end

---Take one member out of the squad entirely: kit gone, clothes back, HUD gone,
---real gear owed.
---@param immediate? boolean hand the gear straight back instead of queueing it —
---admin paths only, everything a player presses goes through the delay
local function releaseMember(squad, cid, reason, restore, immediate)
    local member = squad.members[cid]
    if not member then return end

    local src = member.src

    if src then
        Kitted[src] = nil
        resetLimits(src)
        clearOutfit(src)
        pushClear(src)
    end

    if restore and Config.Vault.enabled then
        queueReturn(src, cid, member.name, reason, immediate)
    end

    member.ready = false
    squad.members[cid] = nil
    Members[cid] = nil

    for i = 1, #squad.order do
        if squad.order[i] == cid then
            table.remove(squad.order, i)
            break
        end
    end

    if Config.Cooldown > 0 then
        Cooldowns[cid] = os.time() + Config.Cooldown
    end

    log(reason or 'leave', squad.name, cid, member.name)
end

---@param immediate? boolean true for an admin ending it, false/nil when a leader
---does — otherwise "end the squad" is the mid-fight re-arm exploit for ten
---people at once instead of one.
local function endSquad(squad, reason, immediate)
    -- Copy the roster first: releaseMember mutates squad.members as it goes.
    local cids = {}
    for i = 1, #squad.order do cids[i] = squad.order[i] end

    -- Drop it from the live list before releasing anybody. releaseMember yields
    -- on the vault, and a squad that is still findable mid-teardown can be
    -- joined by somebody who then never gets released.
    Squads[squad.id] = nil

    for i = 1, #cids do
        releaseMember(squad, cids[i], reason or 'end', Config.Vault.restoreOnEnd, immediate)
    end

    log('disband', squad.name, nil, nil, reason)
end

---Leader left or dropped: hand the squad to the next in line rather than
---stranding everyone mid-event.
local function promoteLeader(squad)
    for i = 1, #squad.order do
        local cid = squad.order[i]
        local member = squad.members[cid]

        if member and member.src then
            squad.leader = cid
            notify(member.src, 'info', 'You are now the squad leader.', 'Event')
            return true
        end
    end

    if #squad.order > 0 then
        squad.leader = squad.order[1]
        return true
    end

    return false
end

-- ── Callbacks ─────────────────────────────────────────────────────────────

-- ── Rate limits ───────────────────────────────────────────────────────────
-- Every player-facing callback below gets a minimum gap per player. Admin callbacks are permission-gated and
-- left alone; getState is read by the panel on open and is cheap. State is one number per player per callback
-- and is wiped when the player leaves, so it cannot grow.
local RATE_MS = {
    ['lofi_event:nearby']    = 1000,
    ['lofi_event:resupply']  = 3000,
    ['lofi_event:create']    = 2000,
    ['lofi_event:join']      = 750,
    ['lofi_event:leave']     = 750,
    ['lofi_event:ready']     = 500,
    ['lofi_event:disband']   = 1500,
    ['lofi_event:kick']      = 500,
    ['lofi_event:promote']   = 500,
    ['lofi_event:lock']      = 500,
    ['lofi_event:recapture'] = 1500,
    ['lofi_event:invite']    = 750,
}
local RateLast = {}   -- [src] = { [callback] = GetGameTimer() }

AddEventHandler('playerDropped', function() RateLast[source] = nil end)

local _register = lib.callback.register

lib.callback.register = function(name, fn)
    local gap = RATE_MS[name]

    if not gap then return _register(name, fn) end

    return _register(name, function(source, ...)
        local now = GetGameTimer()
        local mine = RateLast[source]

        if not mine then mine = {}; RateLast[source] = mine end

        if mine[name] and now - mine[name] < gap then
            if name == 'lofi_event:nearby' then return {} end

            return { ok = false, message = 'Slow down.' }
        end

        mine[name] = now

        return fn(source, ...)
    end)
end

lib.callback.register('lofi_event:getState', function(source)
    local Player = getPlayer(source)
    if not Player then return end

    local cid = Player.PlayerData.citizenid
    local squad = squadOf(cid)
    local list = {}

    if not squad then
        for _, other in pairs(Squads) do
            list[#list + 1] = {
                id = other.id,
                name = other.name,
                count = memberCount(other),
                size = other.size,
                open = other.open,
                hasPassword = other.password ~= nil,
                state = squadState(other),
                colorHex = (Config.Colors[other.color] or Config.Colors[1]).hex,
                leaderName = other.members[other.leader] and other.members[other.leader].name or '—',
            }
        end

        table.sort(list, function(a, b) return a.id < b.id end)
    end

    local loadout = activeLoadout()

    return {
        isAdmin = isAdmin(source),
        canCreate = canCreate(source),
        cooldown = onCooldown(cid),
        pendingReturn = pendingLeft(cid),
        kitOnJoin = Config.KitOnJoin and true or false,
        allowStandDown = Config.AllowStandDown and true or false,
        returnDelay = Config.Leave and Config.Leave.returnDelay or 0,
        combatLock = Config.Leave and Config.Leave.combatLock or 0,
        maxSize = Config.MaxSquadSize,
        inviteRange = Config.InviteRange or 25.0,
        loadout = {
            label = loadout and loadout.label or Config.Loadout,
            summary = loadoutSummary(), items = loadoutItems(),
        },
        squad = squad and squadView(squad, cid) or nil,
        list = list,
        round = {
            enabled = Config.Round and Config.Round.enabled or false,
            active = Round.active,
            standing = Round.active and #squadStandings() or 0,
        },
    }
end)

---Shared by create and join: you cannot walk back into an event while the last
---one still owes you your gear. Without this the vault's own citizenid primary
---key refuses the second store with a message about standing down, which is
---true but tells the player nothing about the clock they are actually waiting
---on.
local function returnPending(cid)
    local left = pendingLeft(cid)

    if left > 0 then
        return ('Your inventory from the last event lands in %d second(s) — wait for it before joining another.'):format(left)
    end

    return false
end

lib.callback.register('lofi_event:create', function(source, data)
    local Player = getPlayer(source)
    if not Player then return { ok = false, message = 'No character loaded.' } end
    if type(data) ~= 'table' then return { ok = false, message = 'Bad request.' } end

    local cid = Player.PlayerData.citizenid

    if not canCreate(source) then return { ok = false, message = 'You are not allowed to create squads.' } end
    if squadOf(cid) then return { ok = false, message = 'You are already in a squad.' } end

    local wait = onCooldown(cid)
    if wait > 0 then return { ok = false, message = ('Wait %d more second(s).'):format(wait) } end

    local owed = returnPending(cid)
    if owed then return { ok = false, message = owed } end

    if Config.MaxSquads > 0 and squadCount() >= Config.MaxSquads then
        return { ok = false, message = 'The server is at its squad limit.' }
    end

    local blocked = stateBlocked(source)
    if blocked then return { ok = false, message = blocked } end

    local name = tostring(data.name or ''):gsub('%s+', ' '):gsub('^%s*(.-)%s*$', '%1')

    if name == '' then name = ('%s\'s Squad'):format(Player.PlayerData.charinfo.firstname or 'Squad') end
    if #name > Config.NameMaxLength then name = name:sub(1, Config.NameMaxLength) end

    for _, other in pairs(Squads) do
        if other.name:lower() == name:lower() then
            return { ok = false, message = 'A squad with that name already exists.' }
        end
    end

    -- The outfit IS the leader, read off their ped right now. Do it before the
    -- squad exists so a client that fails to answer costs nothing.
    local outfit = captureOutfit(source)

    if not outfit then
        return { ok = false, message = 'Could not read what you are wearing — try again.' }
    end

    local size = tonumber(data.size) or Config.MaxSquadSize
    size = math.floor(math.max(1, math.min(Config.MaxSquadSize, size)))

    local password = data.password
    if type(password) ~= 'string' or password == '' then password = nil end

    nextSquadId = nextSquadId + 1

    local squad = {
        id = nextSquadId,
        name = name,
        color = colorFor(),
        leader = cid,
        outfit = outfit,
        size = size,
        open = true,
        password = password,
        created = os.time(),
        members = {},
        order = {},
    }

    squad.members[cid] = {
        cid = cid,
        src = source,
        name = nameOf(Player),
        ready = false,
        joined = os.time(),
        rejoins = 0,        -- times they have used the rejoin grace in THIS squad
    }
    squad.order[1] = cid

    Squads[squad.id] = squad
    Members[cid] = squad.id

    offDutyForEvent(source, squad, cid, nameOf(Player))

    -- The leader wears it too, which is what stops them wandering off-uniform
    -- halfway through. Visually it is a no-op — it is already their outfit.
    pushOutfit(source, squad)

    -- The leader is kitted like everybody else. A leader sitting in their own
    -- squad holding their own rifle while the members fight with pistols is the
    -- exact thing this resource exists to stop, and "I made the squad" is not an
    -- exemption.
    if Config.KitOnJoin then
        local ok, err = kitMember(squad, cid)

        if not ok then
            -- Undo the whole squad. A squad whose leader could not be kitted is
            -- worse than no squad: it is a lobby with one armed player in it.
            Squads[squad.id] = nil
            Members[cid] = nil
            clearOutfit(source)
            pushClear(source)

            log('create-fail', name, cid, nameOf(Player), err)

            return { ok = false, message = err }
        end
    end

    pushSquad(squad)

    log('create', squad.name, cid, squad.members[cid].name, ('size=%d'):format(size))

    return {
        ok = true,
        message = Config.KitOnJoin
            and ('Squad "%s" created. Your gear is stored and you are on the event loadout.'):format(name)
            or ('Squad "%s" created. Your outfit is now the squad outfit.'):format(name),
    }
end)

lib.callback.register('lofi_event:join', function(source, id, password)
    local Player = getPlayer(source)
    if not Player then return { ok = false, message = 'No character loaded.' } end

    local cid = Player.PlayerData.citizenid

    if squadOf(cid) then return { ok = false, message = 'You are already in a squad.' } end

    local wait = onCooldown(cid)
    if wait > 0 then return { ok = false, message = ('Wait %d more second(s).'):format(wait) } end

    local owed = returnPending(cid)
    if owed then return { ok = false, message = owed } end

    local squad = Squads[tonumber(id) or 0]
    if not squad then return { ok = false, message = 'That squad no longer exists.' } end
    if not squad.open then return { ok = false, message = 'That squad is locked.' } end
    if memberCount(squad) >= squad.size then return { ok = false, message = 'That squad is full.' } end

    if squad.password and squad.password ~= password then
        -- Also logged, so a failed join is distinguishable from a join that
        -- never reached the server at all.
        log('join-deny', squad.name, cid, nameOf(Player),
            password == nil and 'no password supplied' or 'wrong password')

        return { ok = false, message = 'Wrong password.' }
    end

    local blocked = stateBlocked(source)
    if blocked then return { ok = false, message = blocked } end

    -- Re-checked after stateBlocked, because that asks the client a question and
    -- waits for the answer. Two people pressing Join at the same moment both
    -- pass the check above and both land in the yield; without this the second
    -- one walks into a squad that filled up while they were being asked whether
    -- they were sitting in a car.
    if not Squads[squad.id] then return { ok = false, message = 'That squad no longer exists.' } end
    if memberCount(squad) >= squad.size then return { ok = false, message = 'That squad is full.' } end
    if squadOf(cid) then return { ok = false, message = 'You are already in a squad.' } end

    squad.members[cid] = {
        cid = cid,
        src = source,
        name = nameOf(Player),
        ready = false,
        joined = os.time(),
        rejoins = 0,        -- times they have used the rejoin grace in THIS squad
    }
    squad.order[#squad.order + 1] = cid
    Members[cid] = squad.id

    offDutyForEvent(source, squad, cid, nameOf(Player))

    -- Dressed the moment they walk in, no button to press.
    pushOutfit(source, squad)

    -- And kitted in the same breath. This is the change that closes the hole:
    -- there is no "in the squad but not kitted" state to sit in, so nobody is
    -- ever in an event holding the guns they walked in with.
    if Config.KitOnJoin then
        local ok, err = kitMember(squad, cid)

        if not ok then
            -- The join is rolled back rather than half-completed. kitMember only
            -- fails when the vault could not be written, and a member in a squad
            -- whose gear was never stored is one we can never safely wipe later.
            squad.members[cid] = nil
            Members[cid] = nil

            -- Searched rather than popped: kitMember yields on the database and
            -- somebody else may have joined behind us in that window.
            for i = #squad.order, 1, -1 do
                if squad.order[i] == cid then
                    table.remove(squad.order, i)
                    break
                end
            end

            clearOutfit(source)
            pushClear(source)
            pushSquad(squad)

            log('join-fail', squad.name, cid, nameOf(Player), err)

            return { ok = false, message = err }
        end
    end

    pushSquad(squad)

    log('join', squad.name, cid, squad.members[cid].name)

    return {
        ok = true,
        message = Config.KitOnJoin
            and ('Joined "%s". Your gear is stored and you are on the event loadout.'):format(squad.name)
            or ('Joined "%s" — you are now in the squad outfit.'):format(squad.name),
    }
end)

lib.callback.register('lofi_event:leave', function(source)
    local cid = cidOf(source)
    local squad = squadOf(cid)

    if not squad then return { ok = false, message = 'You are not in a squad.' } end

    local locked = leaveBlocked(squad, cid)
    if locked then return { ok = false, message = locked } end

    local wasLeader = squad.leader == cid
    local delay = Config.Leave and Config.Leave.returnDelay or 0

    releaseMember(squad, cid, 'leave', Config.Vault.restoreOnLeave)

    if memberCount(squad) == 0 then
        Squads[squad.id] = nil
        log('disband', squad.name, nil, nil, 'last member left')
    else
        if wasLeader then promoteLeader(squad) end
        pushSquad(squad)
    end

    return {
        ok = true,
        message = delay > 0
            and ('You left the squad. Your own inventory comes back in %d second(s).'):format(delay)
            or 'You left the squad.',
    }
end)

---Kit up / stand down. With Config.KitOnJoin both halves are unreachable from
---the menu — joining kits you and leaving is the only way out — but the callback
---still honours the config so flipping it back needs no code change.
lib.callback.register('lofi_event:ready', function(source, state)
    local cid = cidOf(source)
    local squad = squadOf(cid)

    if not squad then return { ok = false, message = 'You are not in a squad.' } end

    local member = squad.members[cid]

    if state then
        if member.ready then return { ok = false, message = 'You are already kitted.' } end

        local blocked = stateBlocked(source)
        if blocked then return { ok = false, message = blocked } end

        local ok, err = kitMember(squad, cid)

        pushSquad(squad)

        if not ok then return { ok = false, message = err } end

        return { ok = true, message = 'You are kitted. Your own gear is held and comes back when you leave.' }
    end

    -- Standing down is the same exploit wearing a nicer hat: take a beating,
    -- hand the pistol back, pick your own rifle up, keep shooting — without even
    -- losing your seat in the squad. Off by default.
    if not Config.AllowStandDown then
        return { ok = false, message = 'You cannot stand down in an event — leave the squad instead.' }
    end

    if not member.ready then return { ok = false, message = 'You are not kitted.' } end

    local locked = leaveBlocked(squad, cid)
    if locked then return { ok = false, message = locked } end

    local delay = Config.Leave and Config.Leave.returnDelay or 0

    unkitMember(squad, cid, 'stood down')
    pushSquad(squad)

    return {
        ok = true,
        message = delay > 0
            and ('You stood down. Your inventory comes back in %d second(s).'):format(delay)
            or 'You stood down — your inventory is back.',
    }
end)

lib.callback.register('lofi_event:disband', function(source)
    local cid = cidOf(source)
    local squad = squadOf(cid)

    if not squad then return { ok = false, message = 'You are not in a squad.' } end
    if squad.leader ~= cid and not isAdmin(source) then return { ok = false, message = 'Only the squad leader can end it.' } end

    -- Ending the squad is the same re-arm exploit as leaving, except it does it
    -- for the whole roster at once, so the leader is held to the same combat
    -- lock. An admin ending somebody else's squad from /eventadmin is not: that
    -- path is lofi_event:admin:end and it does not come through here.
    local admin = isAdmin(source)

    if not admin then
        local locked = leaveBlocked(squad, cid)
        if locked then return { ok = false, message = locked } end
    end

    local name = squad.name
    local delay = (not admin) and (Config.Leave and Config.Leave.returnDelay or 0) or 0

    for _, member in pairs(squad.members) do
        if member.src and member.cid ~= cid then
            notify(member.src, 'info', ('"%s" has ended.'):format(name), 'Event')
        end
    end

    -- Everyone waits out the return delay, leader included. Without that, "end
    -- the squad" is simply the fast way to hand ten people their real loadouts
    -- in the middle of a fight.
    endSquad(squad, 'leader ended it', admin)

    return {
        ok = true,
        message = delay > 0
            and ('"%s" ended. Everyone gets their gear back in %d second(s).'):format(name, delay)
            or ('"%s" ended, everyone has their gear back.'):format(name),
    }
end)

lib.callback.register('lofi_event:kick', function(source, targetCid)
    local cid = cidOf(source)
    local squad = squadOf(cid)

    if not squad then return { ok = false, message = 'You are not in a squad.' } end
    if squad.leader ~= cid and not isAdmin(source) then return { ok = false, message = 'Only the squad leader can kick.' } end
    if targetCid == cid then return { ok = false, message = 'Use "Leave the squad" instead.' } end

    local member = squad.members[targetCid]
    if not member then return { ok = false, message = 'They are not in this squad.' } end

    local name = member.name

    if member.src then notify(member.src, 'error', ('You were removed from "%s".'):format(squad.name), 'Event') end

    -- Deliberately NOT immediate. A leader kicking a teammate mid-fight is the
    -- re-arm exploit with an extra step, so a kick costs the same wait a leave
    -- does. The leader is not combat-locked though — removing a griefer has to
    -- work in the middle of a fight, which is exactly when it is needed.
    releaseMember(squad, targetCid, 'kick', Config.Vault.restoreOnLeave)
    pushSquad(squad)

    return { ok = true, message = ('%s removed.'):format(name) }
end)

lib.callback.register('lofi_event:promote', function(source, targetCid)
    local cid = cidOf(source)
    local squad = squadOf(cid)

    if not squad then return { ok = false, message = 'You are not in a squad.' } end
    if squad.leader ~= cid and not isAdmin(source) then return { ok = false, message = 'Only the squad leader can do that.' } end

    local member = squad.members[targetCid]
    if not member then return { ok = false, message = 'They are not in this squad.' } end
    if not member.src then return { ok = false, message = 'They are offline.' } end

    squad.leader = targetCid
    pushSquad(squad)

    notify(member.src, 'info', 'You are now the squad leader.', 'Event')
    log('promote', squad.name, targetCid, member.name)

    return { ok = true, message = ('%s is now the leader.'):format(member.name) }
end)

lib.callback.register('lofi_event:lock', function(source, open)
    local cid = cidOf(source)
    local squad = squadOf(cid)

    if not squad then return { ok = false, message = 'You are not in a squad.' } end
    if squad.leader ~= cid and not isAdmin(source) then return { ok = false, message = 'Only the squad leader can do that.' } end

    squad.open = open and true or false
    pushSquad(squad)

    return { ok = true, message = squad.open and 'Squad unlocked.' or 'Squad locked.' }
end)

---Two-step, because the leader is wearing the squad outfit and cannot go
---shopping while it is enforced. First press unlocks them; second press
---captures whatever they changed into and puts the whole squad in it.
lib.callback.register('lofi_event:recapture', function(source)
    local cid = cidOf(source)
    local squad = squadOf(cid)

    if not squad then return { ok = false, message = 'You are not in a squad.' } end
    if squad.leader ~= cid then return { ok = false, message = 'Only the squad leader can do that.' } end

    if not squad.recapture then
        squad.recapture = true
        clearOutfit(source)
        pushSquad(squad)

        return {
            ok = true,
            message = 'Outfit unlocked. Go and change, then run /event and press "Save squad outfit".',
        }
    end

    local outfit = captureOutfit(source)

    if not outfit then
        return { ok = false, message = 'Could not read what you are wearing — try again.' }
    end

    squad.outfit = outfit
    squad.recapture = false

    for _, member in pairs(squad.members) do
        if member.src then pushOutfit(member.src, squad) end
    end

    pushSquad(squad)
    log('outfit', squad.name, cid, squad.members[cid].name, 're-captured from the leader')

    return { ok = true, message = 'The whole squad is now wearing what you have on.' }
end)

---Who a leader can invite right now, and how far away they are.
---
---Measured HERE, off the peds, not scanned on the leader's client: with
---OneSync the server can read anybody's position, so the range cannot be
---stretched by a modified client into an invite-anyone-on-the-server list.
---
---People already in a squad are left out. The invite would only be refused,
---and a list of names that do not work is worse than a shorter list.
lib.callback.register('lofi_event:nearby', function(source)
    local cid = cidOf(source)
    local squad = squadOf(cid)

    if not squad or squad.leader ~= cid then return {} end

    local ped = GetPlayerPed(source)
    if not ped or ped == 0 then return {} end

    local origin = GetEntityCoords(ped)
    local range = Config.InviteRange or 25.0
    local out = {}

    for _, Player in pairs(QBCore.Functions.GetQBPlayers()) do
        local src = Player.PlayerData.source

        if src ~= source and not squadOf(Player.PlayerData.citizenid) then
            local other = GetPlayerPed(src)

            if other and other ~= 0 then
                local distance = #(origin - GetEntityCoords(other))

                if distance <= range then
                    out[#out + 1] = {
                        sid = src,
                        name = nameOf(Player),
                        distance = math.floor(distance + 0.5),
                    }
                end
            end
        end
    end

    table.sort(out, function(a, b) return a.distance < b.distance end)

    return out
end)

lib.callback.register('lofi_event:invite', function(source, targetSrc)
    local cid = cidOf(source)
    local squad = squadOf(cid)

    if not squad then return { ok = false, message = 'You are not in a squad.' } end
    if squad.leader ~= cid then return { ok = false, message = 'Only the squad leader can invite.' } end
    if memberCount(squad) >= squad.size then return { ok = false, message = 'The squad is full.' } end

    targetSrc = tonumber(targetSrc)
    local target = getPlayer(targetSrc)

    if not target then return { ok = false, message = 'No player with that id.' } end
    if targetSrc == source then return { ok = false, message = 'You are already in it.' } end
    if squadOf(target.PlayerData.citizenid) then return { ok = false, message = 'They are already in a squad.' } end

    local loadout = activeLoadout()

    TriggerClientEvent('lofi_event:invited', targetSrc, {
        id = squad.id,
        name = squad.name,
        from = squad.members[cid].name,
        needsPassword = squad.password ~= nil,

        -- The kit rides along so the invite box can double as the consent
        -- prompt. With Config.KitOnJoin, accepting an invite IS the wipe, and
        -- "yes" has to be pressed against the actual list of what they get and
        -- what happens to what they are holding.
        kitOnJoin = Config.KitOnJoin and true or false,
        loadout = { label = loadout and loadout.label or Config.Loadout, summary = loadoutSummary(), items = loadoutItems() },
        returnDelay = Config.Leave and Config.Leave.returnDelay or 0,
        combatLock = Config.Leave and Config.Leave.combatLock or 0,
    })

    -- Logged so that "I invited them and nothing happened" is answerable from
    -- the console: a line here means the invite left the server and the problem
    -- is on the invitee's screen, no line means it never got this far.
    log('invite', squad.name, cid, squad.members[cid].name,
        ('sent to %s [%d]'):format(nameOf(target), targetSrc))

    return { ok = true, message = ('Invite sent to %s.'):format(nameOf(target)) }
end)

---Top somebody back up mid-fight. Leader-gated so it cannot be spammed by
---everyone, and it re-kits rather than re-wiping the vault.
lib.callback.register('lofi_event:resupply', function(source, targetCid)
    local cid = cidOf(source)
    local squad = squadOf(cid)

    if not squad then return { ok = false, message = 'You are not in a squad.' } end
    if squad.leader ~= cid and not isAdmin(source) then return { ok = false, message = 'Only the squad leader can resupply.' } end

    local targets = {}

    if targetCid then
        local member = squad.members[targetCid]
        if not member or not member.src then return { ok = false, message = 'They are not here.' } end
        if not member.ready then return { ok = false, message = 'They have not readied up yet.' } end
        targets[1] = member
    else
        for _, member in pairs(squad.members) do
            if member.src and member.ready then targets[#targets + 1] = member end
        end
    end

    if #targets == 0 then return { ok = false, message = 'Nobody in the squad is ready yet.' } end

    -- One resupply per squad at a time: ClearInventory + giveLoadout yield, and two overlapping runs on the
    -- same player interleave a clear with a half-finished give.
    if squad.resupplying then return { ok = false, message = 'A resupply is already running.' } end
    squad.resupplying = true

    local okRun, runErr = pcall(function()
        for i = 1, #targets do
            -- the member may have left or dropped while an earlier one was being kitted
            if targets[i].src and targets[i].ready then
                exports.ox_inventory:ClearInventory(targets[i].src)
                giveLoadout(targets[i].src)
                notify(targets[i].src, 'success', 'Resupplied.', 'Event')
            end
        end
    end)

    squad.resupplying = nil

    if not okRun then
        print(('[%s] resupply failed: %s'):format(RESOURCE, tostring(runErr)))
        return { ok = false, message = 'Resupply failed. Tell an admin.' }
    end

    log('resupply', squad.name, cid, squad.members[cid].name, ('%d member(s)'):format(#targets))

    return { ok = true, message = ('Resupplied %d member(s).'):format(#targets) }
end)

-- ── Supply drops (Config.Drops) ───────────────────────────────────────────
-- A GLOBAL table on purpose: this file sits at Lua's 200-local limit. One drop at a time.
FSDrop = { cur = nil, last = {}, catalog = nil }

function FSDrop.cfg()
    local c = Config.Drops
    return (c and c.enabled) and c or nil
end

---Everybody who is in a squad right now (the whole event).
function FSDrop.audience()
    local out, seen = {}, {}

    for _, squad in pairs(Squads) do
        for _, member in pairs(squad.members) do
            if member.src and not seen[member.src] then
                seen[member.src] = true
                out[#out + 1] = member.src
            end
        end
    end

    return out
end

function FSDrop.isMember(src)
    for _, squad in pairs(Squads) do
        for _, member in pairs(squad.members) do
            if member.src == src then return true end
        end
    end

    return false
end

---What the clients get. Times are REMAINING milliseconds, so somebody who gets it late still lands in sync.
function FSDrop.view()
    local cur = FSDrop.cur
    if not cur then return nil end

    local cfg = FSDrop.cfg()
    local now = GetGameTimer()

    return {
        id = cur.pub, x = cur.x, y = cur.y, z = cur.z,    -- the PUBLIC token; the stash id never leaves the server
        fallLeft = math.max(0, cur.landAt - now),
        fallMs = cfg.fallSeconds * 1000,
        lifeLeft = math.max(0, cur.endAt - now),
        height = cfg.height,
        radius = cfg.blipRadius,
        crate = cfg.crateModel, chute = cfg.chuteModel,
        openRadius = cfg.openRadius,
        items = #cur.items,
        looted = cur.looted and true or false,
    }
end

function FSDrop.cleanItems(list)
    local cfg = FSDrop.cfg()

    if type(list) ~= 'table' or #list == 0 then return nil, 'Add at least one item.' end
    if #list > cfg.maxItems then return nil, ('At most %d item rows per drop.'):format(cfg.maxItems) end

    local out = {}

    for i = 1, #list do
        local row = list[i]
        if type(row) ~= 'table' then return nil, 'Bad item list.' end

        local name = type(row.name) == 'string' and row.name:match('^%s*([%w_%-]+)%s*$') or nil
        local count = math.floor(tonumber(row.count) or 0)

        if not name then return nil, ('Row %d: type an item name.'):format(i) end

        local item = exports.ox_inventory:Items(name)
        if not item then return nil, ('"%s" is not an item on this server.'):format(name) end

        if count < 1 or count > cfg.maxCount then
            return nil, ('%s: the amount must be 1 to %d.'):format(item.label or item.name, cfg.maxCount)
        end

        out[#out + 1] = { name = item.name, count = count, label = item.label or item.name }
    end

    return out
end

function FSDrop.finish(why)
    local cur = FSDrop.cur
    if not cur then return end

    FSDrop.cur = nil

    pcall(function() exports.ox_inventory:ClearInventory(cur.id) end)

    for _, src in ipairs(FSDrop.audience()) do TriggerClientEvent('lofi_event:dropEnd', src, cur.pub, why) end
    if cur.by and GetPlayerPing(cur.by) > 0 then TriggerClientEvent('lofi_event:dropEnd', cur.by, cur.pub, why) end

    print(('[%s] drop %s ended (%s)'):format(RESOURCE, cur.id, why or 'done'))
end

---Called a moment after something left the crate: if it is empty now, it has been looted. The blip turns grey
---for everybody and the zone circle goes; the crate itself stays until its time is up.
function FSDrop.check()
    local cur = FSDrop.cur
    if not cur or cur.looted then return end

    local items = exports.ox_inventory:GetInventoryItems(cur.id)

    if items and next(items) then return end

    cur.looted = true

    for _, src in ipairs(FSDrop.audience()) do TriggerClientEvent('lofi_event:dropLooted', src, cur.pub) end
    if cur.by and GetPlayerPing(cur.by) > 0 then TriggerClientEvent('lofi_event:dropLooted', cur.by, cur.pub) end

    print(('[%s] drop %s looted'):format(RESOURCE, cur.id))
end

function FSDrop.catalogNames()
    if FSDrop.catalog then return FSDrop.catalog end

    local names = {}

    for name, item in pairs(exports.ox_inventory:Items() or {}) do
        if type(name) == 'string' and type(item) == 'table' and not item.component and not item.tint then
            names[#names + 1] = name
        end
    end

    table.sort(names)
    FSDrop.catalog = names

    return names
end

lib.callback.register('lofi_event:admin:dropMap', function(source, withCatalog)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if not FSDrop.cfg() then return { ok = false, message = 'Supply drops are switched off in the config.' } end

    local players = {}

    for _, squad in pairs(Squads) do
        local hex = (Config.Colors[squad.color] or Config.Colors[1]).hex

        for _, member in pairs(squad.members) do
            if member.src then
                local ped = GetPlayerPed(member.src)

                if ped and ped ~= 0 then
                    local p = GetEntityCoords(ped)
                    players[#players + 1] = { x = p.x, y = p.y, c = hex, n = member.name, d = member.eliminated and true or false }
                end
            end
        end
    end

    local me
    local ped = GetPlayerPed(source)

    if ped and ped ~= 0 then
        local p = GetEntityCoords(ped)
        me = { x = p.x, y = p.y }
    end

    return {
        ok = true,
        zone = { placed = Zone.placed, x = Zone.x, y = Zone.y, z = Zone.z, radius = Zone.radius },
        me = me,
        players = players,
        drop = FSDrop.view(),
        items = withCatalog and FSDrop.catalogNames() or nil,
        limits = { maxItems = FSDrop.cfg().maxItems, maxCount = FSDrop.cfg().maxCount },
    }
end)

lib.callback.register('lofi_event:admin:dropCall', function(source, payload)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end

    local cfg = FSDrop.cfg()
    if not cfg then return { ok = false, message = 'Supply drops are switched off in the config.' } end
    if FSDrop.cur then return { ok = false, message = 'A drop is already out there. Cancel it first.' } end
    if not Zone.placed then return { ok = false, message = 'Place the zone first: the drop has to land inside it.' } end

    -- The panel sends a JSON string (nested tables do not survive the trip from the page reliably).
    if type(payload) == 'string' then
        local ok, decoded = pcall(json.decode, payload)
        payload = ok and decoded or nil
    end

    if type(payload) ~= 'table' then return { ok = false, message = 'Bad request.' } end

    local x, y = tonumber(payload.x), tonumber(payload.y)
    if not x or not y or x ~= x or y ~= y or math.abs(x) > 20000 or math.abs(y) > 20000 then
        return { ok = false, message = 'Click a spot on the map first.' }
    end

    if #(vector2(x, y) - vector2(Zone.x, Zone.y)) > Zone.radius * 1.05 then
        return { ok = false, message = 'That spot is outside the zone.' }
    end

    local items, err = FSDrop.cleanItems(payload.items)
    if not items then return { ok = false, message = err } end

    -- The stash id is secret and the stash is registered for a group nobody holds: a client cannot open it
    -- through ox_inventory's own open callback, whether it guesses the id or not. Only the server can, with
    -- forceOpenInventory, after the checks in lofi_event:dropOpen.
    math.randomseed(os.time() + GetGameTimer())

    local id = ('fsdrop_%x%x%x%x'):format(math.random(0, 0x7fffffff), math.random(0, 0x7fffffff), math.random(0, 0x7fffffff), GetGameTimer())
    local pub = math.random(100000, 2000000000)

    exports.ox_inventory:RegisterStash(id, 'Supply drop', cfg.slots, cfg.maxWeight, false, { fsdrop_nobody = 0 })
    exports.ox_inventory:ClearInventory(id)

    local failed = {}

    for i = 1, #items do
        if not exports.ox_inventory:AddItem(id, items[i].name, items[i].count) then
            failed[#failed + 1] = items[i].label
        end
    end

    if #failed > 0 then
        exports.ox_inventory:ClearInventory(id)
        return { ok = false, message = 'Would not fit in the crate: ' .. table.concat(failed, ', ') .. '. Lower the amounts.' }
    end

    local now = GetGameTimer()

    FSDrop.cur = {
        id = id, pub = pub, x = x, y = y, z = Zone.z,
        landAt = now + cfg.fallSeconds * 1000,
        endAt = now + (cfg.fallSeconds + cfg.lifetimeSeconds) * 1000,
        items = items, by = source,
    }

    local view = FSDrop.view()

    for _, src in ipairs(FSDrop.audience()) do TriggerClientEvent('lofi_event:drop', src, view) end
    TriggerClientEvent('lofi_event:drop', source, view)

    SetTimeout((cfg.fallSeconds + cfg.lifetimeSeconds) * 1000, function()
        if FSDrop.cur and FSDrop.cur.id == id then FSDrop.finish('expired') end
    end)

    local rows = {}
    for i = 1, #items do rows[i] = ('%dx %s'):format(items[i].count, items[i].name) end

    log('drop-call', nil, cidOf(source), nameOf(getPlayer(source)),
        ('%.0f, %.0f | %s'):format(x, y, table.concat(rows, ', ')))

    announce('Supply drop incoming', ('Lands in %d seconds. Check your map.'):format(cfg.fallSeconds))

    return { ok = true, message = ('Drop called: %d item row(s), landing in %d s.'):format(#items, cfg.fallSeconds) }
end)

lib.callback.register('lofi_event:admin:dropClear', function(source)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if not FSDrop.cur then return { ok = false, message = 'There is no drop.' } end

    FSDrop.finish('cancelled by an admin')

    return { ok = true, message = 'Drop cancelled and removed.' }
end)

---A player at the crate asks to open it. The server checks everything: in the event, landed, close enough.
lib.callback.register('lofi_event:dropOpen', function(source)
    local cur, cfg = FSDrop.cur, FSDrop.cfg()
    if not cur or not cfg then return { ok = false, message = 'There is no drop.' } end

    local now = GetGameTimer()
    if FSDrop.last[source] and now - FSDrop.last[source] < 1000 then return { ok = false, message = 'Slow down.' } end
    FSDrop.last[source] = now

    if not FSDrop.isMember(source) and not isAdmin(source) then
        return { ok = false, message = 'Only players in the event can open it.' }
    end

    if now < cur.landAt then return { ok = false, message = 'It has not landed yet.' } end

    local ped = GetPlayerPed(source)
    if not ped or ped == 0 then return { ok = false, message = 'Could not read your position.' } end

    local p = GetEntityCoords(ped)

    if #(vector2(p.x, p.y) - vector2(cur.x, cur.y)) > cfg.openRadius + 3.0 or math.abs(p.z - cur.z) > 80.0 then
        return { ok = false, message = 'Get closer to the crate.' }
    end

    exports.ox_inventory:forceOpenInventory(source, 'stash', cur.id)

    return { ok = true }
end)

AddEventHandler('playerDropped', function() FSDrop.last[source] = nil end)

AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() and FSDrop.cur then
        pcall(function() exports.ox_inventory:ClearInventory(FSDrop.cur.id) end)
    end
end)

-- ── Gunsmith callbacks (panel tab) ────────────────────────────────────────

---(Defined here, after `Round` exists, so it does not read a nil global.) Once they have equipped, a round freezes the build.
function FSGun.locked(cid)
    local cfg = FSGun.cfg()

    return cfg and cfg.lockDuringRound and Round.active and FSGun.builds[cid] ~= nil
end

lib.callback.register('lofi_event:gunsmith', function(source)
    local cfg = FSGun.cfg()
    if not cfg then return { ok = false, message = 'The gunsmith is off.' } end

    local cid = cidOf(source)
    if not cid or not squadOf(cid) then return { ok = false, message = 'Join a squad first.' } end

    local slots = {}

    for i = 1, #cfg.slots do
        local options = {}

        for j = 1, #cfg.slots[i].options do
            local o = cfg.slots[i].options[j]
            options[j] = { item = o.item, label = o.label, cost = o.cost or 0, desc = o.desc, img = o.img, swatch = o.swatch }
        end

        slots[i] = { key = cfg.slots[i].key, label = cfg.slots[i].label, options = options }
    end

    local weapon = exports.ox_inventory:Items(cfg.weapon)
    local held = exports.ox_inventory:Search(source, 'count', cfg.weapon)

    return {
        ok = true,
        weapon = weapon and weapon.label or cfg.weapon,
        image = cfg.weapon .. '.png',
        budget = cfg.budget,
        slots = slots,
        build = FSGun.builds[cid] or {},
        has = (held or 0) > 0,
        locked = FSGun.locked(cid) and 'Your build is locked while a round is running.' or false,
    }
end)

lib.callback.register('lofi_event:gunsmithSet', function(source, build)
    local cfg = FSGun.cfg()
    if not cfg then return { ok = false, message = 'The gunsmith is off.' } end

    local cid = cidOf(source)
    local squad = cid and squadOf(cid)
    if not squad then return { ok = false, message = 'Join a squad first.' } end

    local now = GetGameTimer()
    if FSGun.last[source] and now - FSGun.last[source] < 1500 then return { ok = false, message = 'Slow down.' } end
    FSGun.last[source] = now

    if FSGun.locked(cid) then return { ok = false, message = 'Your build is locked while a round is running.' } end

    -- The panel sends the build as a JSON string (a nested table did not survive the trip from the
    -- page: the server kept receiving an empty one).
    if type(build) == 'string' then
        if #build > 1000 then return { ok = false, message = 'Bad build.' } end

        local ok, decoded = pcall(json.decode, build)
        build = ok and decoded or {}
    end

    print(('[%s] gunsmith: %s sent %s'):format(RESOURCE, tostring(source), json.encode(build)))

    local clean, cost = FSGun.clean(build)
    if not clean then return { ok = false, message = cost } end

    local member = squad.members[cid]

    -- Kitted: the pistol is issued (or rebuilt) right now. Not kitted yet: the build is kept
    -- and used when the loadout is handed out.
    if member and member.ready then
        local blocked = stateBlocked(source)
        if blocked then return { ok = false, message = blocked } end

        local ok, result = FSGun.give(source, clean)
        if not ok then return { ok = false, message = result } end

        local names = {}

        for _, comp in ipairs(result) do
            local item = exports.ox_inventory:Items(comp)
            names[#names + 1] = item and item.label or comp
        end

        FSGun.builds[cid] = clean

        if #names == 0 then
            return { ok = true, message = 'Pistol equipped, but with NO attachments (the build is empty or the server dropped them).' }
        end

        return { ok = true, message = ('Pistol equipped (%d / %d points): %s.'):format(cost, cfg.budget, table.concat(names, ', ')) }
    end

    FSGun.builds[cid] = clean

    return { ok = true, message = ('Build saved: %d / %d points.'):format(cost, cfg.budget) }
end)

-- ── Admin callbacks ───────────────────────────────────────────────────────

lib.callback.register('lofi_event:admin:list', function(source)
    if not isAdmin(source) then return end

    local squads = {}

    for _, squad in pairs(Squads) do
        local members = {}
        local alive, down, waiting = 0, 0, 0

        for i = 1, #squad.order do
            local member = squad.members[squad.order[i]]

            if member then
                local health = member.src and vitalsOf(member.src) or nil
                local dead = health ~= nil and health <= 0

                if not member.ready then
                    waiting = waiting + 1
                elseif dead then
                    down = down + 1
                else
                    alive = alive + 1
                end

                members[#members + 1] = {
                    slot = #members + 1,
                    cid = member.cid,
                    name = member.name,
                    sid = member.src,
                    leader = member.cid == squad.leader,
                    ready = member.ready,
                    online = member.src ~= nil,
                    health = health,
                    dead = dead,
                    eliminated = member.eliminated or false,
                    kills = member.kills or 0,
                    deaths = member.deaths or 0,
                }
            end
        end

        squads[#squads + 1] = {
            id = squad.id,
            name = squad.name,
            state = squadState(squad),
            count = #members,
            size = squad.size,
            alive = alive,
            down = down,
            waiting = waiting,
            leaderName = squad.members[squad.leader] and squad.members[squad.leader].name or '—',
            colorHex = (Config.Colors[squad.color] or Config.Colors[1]).hex,
            members = members,
        }
    end

    table.sort(squads, function(a, b) return a.id < b.id end)

    local vaults = dbReady and MySQL.query.await(
        'SELECT `citizenid`, `name`, `squad`, `stored_at`, `slots` FROM `lofi_event_vault` ORDER BY `stored_at` ASC') or {}

    -- A vault whose owner is no longer in any live squad is gear held by an
    -- event that is already over.
    for i = 1, #vaults do
        vaults[i].orphan = Members[vaults[i].citizenid] == nil
        vaults[i].online = false

        for _, Player in pairs(QBCore.Functions.GetQBPlayers()) do
            if Player.PlayerData.citizenid == vaults[i].citizenid then
                vaults[i].online = true
                vaults[i].sid = Player.PlayerData.source
                break
            end
        end
    end

    return {
        squads = squads,
        vaults = vaults,
        loadout = loadoutSummary(),
        round = {
            enabled = Config.Round and Config.Round.enabled or false,
            active = Round.active,
            countdown = Config.Round and Config.Round.countdown or 0,
            standing = #squadStandings(),
        },
        scores = killTable(),
        zone = zoneView(),
        ctf = FSCTF and FSCTF.view() or nil,
    }
end)

lib.callback.register('lofi_event:admin:end', function(source, id)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end

    local squad = Squads[tonumber(id) or 0]
    if not squad then return { ok = false, message = 'No such squad.' } end

    local name = squad.name

    for _, member in pairs(squad.members) do
        if member.src then notify(member.src, 'info', ('"%s" was ended by an admin.'):format(name), 'Event') end
    end

    -- immediate: an admin shutting a squad down is not somebody dodging a
    -- firefight, and being told "everyone's gear lands in a minute" while you
    -- are trying to fix something is useless.
    endSquad(squad, 'admin ended it', true)

    return { ok = true, message = ('"%s" ended.'):format(name) }
end)

lib.callback.register('lofi_event:admin:endAll', function(source)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end

    local ids = {}
    for id in pairs(Squads) do ids[#ids + 1] = id end

    for i = 1, #ids do
        local squad = Squads[ids[i]]

        if squad then
            for _, member in pairs(squad.members) do
                if member.src then notify(member.src, 'info', 'The event has been ended.', 'Event') end
            end

            endSquad(squad, 'admin ended all', true)
        end
    end

    return { ok = true, message = ('Ended %d squad(s).'):format(#ids) }
end)

---Force everyone in a squad through the ready step, for when people are slow.
lib.callback.register('lofi_event:admin:readyAll', function(source, id)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end

    local squad = Squads[tonumber(id) or 0]
    if not squad then return { ok = false, message = 'No such squad.' } end

    local kitted, failed = 0, 0

    for i = 1, #squad.order do
        local cid = squad.order[i]
        local member = squad.members[cid]

        if member and member.src and not member.ready then
            if kitMember(squad, cid) then kitted = kitted + 1 else failed = failed + 1 end
        end
    end

    pushSquad(squad)

    return {
        ok = kitted > 0 or failed == 0,
        message = failed > 0
            and ('Kitted %d, %d failed — check the console.'):format(kitted, failed)
            or ('Kitted %d member(s).'):format(kitted),
    }
end)

lib.callback.register('lofi_event:admin:resupply', function(source, id)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end

    local squad = Squads[tonumber(id) or 0]
    if not squad then return { ok = false, message = 'No such squad.' } end

    local n = 0

    for _, member in pairs(squad.members) do
        if member.src and member.ready then
            exports.ox_inventory:ClearInventory(member.src)
            giveLoadout(member.src)
            notify(member.src, 'success', 'Resupplied.', 'Event')
            n = n + 1
        end
    end

    return { ok = true, message = ('Resupplied %d member(s).'):format(n) }
end)

---Manual vault return. The one button that has to work when everything else has
---gone wrong, so it does not care about squads at all — just citizenid and row.
---Bring a squad to the admin.
---
---The move itself happens on each member's own client behind a screen fade —
---see the client handler for why that matters. This end only decides who moves
---and where they land.
lib.callback.register('lofi_event:admin:bring', function(source, id)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if not Config.Teleport or not Config.Teleport.enabled then
        return { ok = false, message = 'Teleporting is switched off in the config.' }
    end

    local squad = Squads[id]
    if not squad then return { ok = false, message = 'No such squad.' } end

    local ped = GetPlayerPed(source)
    if not ped or ped == 0 then return { ok = false, message = 'Could not read your position.' } end

    local origin = GetEntityCoords(ped)
    local heading = GetEntityHeading(ped)

    -- Who is actually movable: online, and not the admin themselves.
    local targets = {}

    for _, member in pairs(squad.members) do
        if member.src and member.src ~= source then targets[#targets + 1] = member end
    end

    if #targets == 0 then return { ok = false, message = 'Nobody in that squad is online.' } end

    local spread = Config.Teleport.spread or 2.5
    local bag = Config.Teleport.exemptBag

    for i = 1, #targets do
        local member = targets[i]
        local angle = (i - 1) * (math.pi * 2 / #targets)

        -- Same Z as the admin: they are standing on ground that loaded, which
        -- is a far better bet than guessing a height.
        local dest = {
            x = origin.x + math.cos(angle) * spread,
            y = origin.y + math.sin(angle) * spread,
            z = origin.z,
            w = heading,
        }

        -- The exemption goes on BEFORE the move and is cleared on a timer well
        -- after it lands. Clearing it first and moving second is what banned a
        -- whole event on this server once.
        if bag then
            Player(member.src).state:set(bag, true, true)

            local src = member.src

            SetTimeout((Config.Teleport.exemptClearDelay or 15) * 1000, function()
                if src then Player(src).state:set(bag, nil, true) end
            end)
        end

        TriggerClientEvent('lofi_event:transport', member.src, dest)
    end

    log('bring', squad.name, cidOf(source), nameOf(getPlayer(source)),
        ('brought %d member(s)'):format(#targets))

    return { ok = true, message = ('Brought %d member(s) of %s.'):format(#targets, squad.name) }
end)

-- ── Running a round ───────────────────────────────────────────────────────

lib.callback.register('lofi_event:admin:roundStart', function(source)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if not Config.Round or not Config.Round.enabled then
        return { ok = false, message = 'Rounds are switched off in the config.' }
    end
    if Round.active then return { ok = false, message = 'A round is already running.' } end

    -- An admin starting a round from the sidelines has no squad, so nothing
    -- else would ever send them the circle they are about to raise.
    ZoneWatchers[source] = true

    local squads, players = 0, 0

    for _, squad in pairs(Squads) do
        local fielded, here = 0, 0

        for _, member in pairs(squad.members) do
            -- A clean slate: last round's deaths and eliminations do not carry.
            member.eliminated = nil
            member.eliminatedAt = nil
            member.kills = 0
            member.deaths = 0
            member.streak, member.bestStreak, member.multi = 0, 0, 0
            member.lastKillAt, member.firstBlood = nil, nil

            -- A squad is fielded if it has kitted members, whether or not they
            -- are all connected this second: somebody mid-reconnect still
            -- holds their seat and their gear is still in the vault. Being
            -- online is counted separately, for the announcement.
            if member.ready then fielded = fielded + 1 end
            if member.src and member.ready then here = here + 1 end
        end

        if fielded > 0 then
            squads = squads + 1
            players = players + here
        end
    end

    if squads < 2 then
        if not Round.solo then
            return { ok = false, message = ('Need at least two squads with somebody kitted. To test alone, turn on solo mode with /%s.'):format(Config.SoloCommand or 'eventsolo') }
        end
        Round.soloRun = true
    else
        Round.soloRun = false
    end

    Round.fallen = {}
    Round.firstBlood = nil

    local count = Config.Round.countdown or 0
    local lead, reveal, per = 0, {}, 0

    -- The intro card: who is fighting, shown over the countdown.
    do
        local field = {}

        for _, squad in pairs(Squads) do
            local size = 0
            for _, member in pairs(squad.members) do if member.ready then size = size + 1 end end
            if size > 0 then field[#field + 1] = { name = squad.name, color = squadHex(squad), size = size } end
        end

        table.sort(field, function(a, b) return a.name < b.name end)

        -- Cutscene data: one entry per squad that has somebody online to film.
        if count > 0 and (Config.Round.revealSeconds or 0) > 0 then
            for _, squad in pairs(Squads) do
                local names, at = {}, nil
                for _, member in pairs(squad.members) do
                    if member.ready then names[#names + 1] = member.name end
                    if member.ready and member.src and not at then
                        local ped = GetPlayerPed(member.src)
                        if ped and ped ~= 0 then at = { GetEntityCoords(ped), GetEntityHeading(ped) } end
                    end
                end
                if at then
                    table.sort(names)
                    reveal[#reveal + 1] = { id = squad.id, name = squad.name, color = squadHex(squad), members = names,
                        x = at[1].x, y = at[1].y, z = at[1].z, h = at[2] }
                end
            end
            table.sort(reveal, function(a, b) return a.name < b.name end)
            if #reveal > 0 then
                per = math.min(Config.Round.revealSeconds, 40 / #reveal)
                lead = math.ceil(per * #reveal)
            end
        end

        if lead == 0 then fxAll({ type = 'intro', seconds = count, squads = field, players = players }) end
    end

    log('round-start', nil, cidOf(source), nameOf(getPlayer(source)),
        ('%d squads, %d players'):format(squads, players))

    if count > 0 then
        for _, squad in pairs(Squads) do
            for _, member in pairs(squad.members) do
                if member.src then
                    local freeze = Config.Round.freezeDuringCountdown and true or false
                    if lead > 0 then
                        -- own squad last, so the shot you end on is yours
                        local list = {}
                        for _, r in ipairs(reveal) do if r.id ~= squad.id then list[#list + 1] = r end end
                        for _, r in ipairs(reveal) do if r.id == squad.id then list[#list + 1] = r end end
                        local mine = #list > 0 and list[#list].id == squad.id
                        TriggerClientEvent('lofi_event:reveal', member.src, list, per, mine, freeze)
                        local target = member.src
                        SetTimeout(lead * 1000, function()
                            TriggerClientEvent('lofi_event:countdown', target, count, freeze)
                        end)
                    else
                        TriggerClientEvent('lofi_event:countdown', member.src, count, freeze)
                    end
                end
            end
        end

        -- The round is not live until the count reaches zero, or the first
        -- second of it decides the match.
        SetTimeout((count + lead) * 1000, function()
            Round.active = true
            Round.started = os.time()
            Round.hud()

            -- The zone comes up WITH the round, not before it: a circle
            -- closing on people who are still frozen for the countdown would
            -- start hurting them before they could move.
            -- A round always gets a zone. If nobody placed one, it goes up
            -- around whoever is about to fight in it.
            if not Zone.active and (Zone.placed or zoneAuto()) then
                zoneStart(Zone.x, Zone.y, Zone.z, Zone.radius)
            end

            announce(Round.soloRun and 'Solo test live' or 'Round live', Round.soloRun and 'Stop it from the admin panel when you are done' or ('%d squads · %d players'):format(squads, players))
        end)

        return { ok = true, message = ('Round starts in %d seconds.'):format(count + lead) }
    end

    Round.active = true
    Round.started = os.time()
    Round.hud()

    if not Zone.active and (Zone.placed or zoneAuto()) then
        zoneStart(Zone.x, Zone.y, Zone.z, Zone.radius)
    end

    announce(Round.soloRun and 'Solo test live' or 'Round live', Round.soloRun and 'Stop it from the admin panel when you are done' or ('%d squads · %d players'):format(squads, players))

    return { ok = true, message = 'Round started.' }
end)

---Put the arena where the admin is standing. Placing it and starting it are
---separate on purpose: you walk to the middle of where the fight should happen
---and set it, then start the round from wherever you like.
lib.callback.register('lofi_event:admin:zoneSet', function(source, radius)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if not Config.Zone or not Config.Zone.enabled then
        return { ok = false, message = 'The zone is switched off in the config.' }
    end

    local ped = GetPlayerPed(source)
    if not ped or ped == 0 then return { ok = false, message = 'Could not read your position.' } end

    local pos = GetEntityCoords(ped)

    Zone.x, Zone.y, Zone.z = pos.x, pos.y, pos.z
    Zone.radius = math.max(20.0, math.min(2000.0, tonumber(radius) or Config.Zone.radius or 400.0))
    Zone.placed = true

    -- Live: moving the arena mid-round is a thing an admin does when a fight
    -- has ended up somewhere the circle was never going to reach.
    if Zone.active then
        Zone.fromRadius = Zone.radius
        Zone.fx, Zone.fy = Zone.x, Zone.y
        Zone.nx, Zone.ny = Zone.x, Zone.y
    end

    ZoneWatchers[source] = true
    pushZone()

    log('zone-set', nil, cidOf(source), nameOf(getPlayer(source)),
        ('%.0fm at %.0f, %.0f'):format(Zone.radius, Zone.x, Zone.y))

    return { ok = true, message = ('Zone placed here, %.0f m across.'):format(Zone.radius * 2) }
end)

lib.callback.register('lofi_event:admin:zoneStart', function(source)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if Zone.active then return { ok = false, message = 'The zone is already up.' } end
    if not Zone.placed then
        return { ok = false, message = 'Place the zone first — stand where the middle should be.' }
    end

    ZoneWatchers[source] = true

    zoneStart(Zone.x, Zone.y, Zone.z, Zone.radius)
    log('zone-start', nil, cidOf(source), nameOf(getPlayer(source)), nil)

    return { ok = true, message = 'Zone up.' }
end)

lib.callback.register('lofi_event:admin:zoneStop', function(source)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if not Zone.active then return { ok = false, message = 'No zone is running.' } end

    zoneStop(false)
    log('zone-stop', nil, cidOf(source), nameOf(getPlayer(source)), nil)

    return { ok = true, message = 'Zone down.' }
end)

---Push the zone to the end of whatever it is currently doing.
---
---Pressed while it is HOLDING, it starts closing. Pressed while it is CLOSING,
---it finishes the shrink and moves to the next phase. Both come from the same
---line, because the tick treats a deadline in the past as "this is over" in
---either state.
---
---So pressing it twice steps a whole phase. On an hour-long schedule that is
---the only sane way to test one, and live it is how an admin rescues a round
---that is dragging.
lib.callback.register('lofi_event:admin:zoneNext', function(source)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if not Zone.active then return { ok = false, message = 'No zone is running.' } end

    local wasShrinking = Zone.shrinking

    Zone.until_ = GetGameTimer()

    return { ok = true, message = wasShrinking
        and 'Skipped to the end of this phase.'
        or 'Closing now.' }
end)

lib.callback.register('lofi_event:admin:roundStop', function(source)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if not Round.active then return { ok = false, message = 'No round is running.' } end

    endRound('stopped by an admin')

    return { ok = true, message = 'Round stopped.' }
end)

---Bring somebody back into a running round.
---
---The ONLY way an eliminated player returns. It goes through p_ambulancejob's
---own revive rather than a raw native, for the same reason the teleport goes
---through a screen fade: WaveShield reads a forced heal on the healed player's
---client as that player cheating.
lib.callback.register('lofi_event:admin:revive', function(source, cid)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end

    local squad = squadOf(cid)
    if not squad then return { ok = false, message = 'They are not in a squad.' } end

    local member = squad.members[cid]
    if not member then return { ok = false, message = 'They are not in a squad.' } end
    if not member.src then return { ok = false, message = 'They are offline.' } end

    TriggerClientEvent('p_ambulancejob/client/death/revive', member.src)

    local wasOut = member.eliminated

    member.eliminated = nil
    member.eliminatedAt = nil

    -- Their gear went when they were eliminated, so bring it back with them.
    if wasOut and Config.Round.stripOnEliminate then giveLoadout(member.src) end

    notify(member.src, 'success', 'An admin brought you back into the round.', 'Event')
    log('revive', squad.name, cid, member.name, wasOut and 'un-eliminated' or 'revived')

    return { ok = true, message = ('%s is back in.'):format(member.name) }
end)

---Take somebody out without shooting them. For a disqualification, or for
---somebody who has wandered off and is holding a round open.
lib.callback.register('lofi_event:admin:eliminate', function(source, cid)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if not Round.active then return { ok = false, message = 'No round is running.' } end

    local squad = squadOf(cid)
    if not squad then return { ok = false, message = 'They are not in a squad.' } end

    local member = squad.members[cid]

    if not member then return { ok = false, message = 'They are not in a squad.' } end
    if member.eliminated then return { ok = false, message = 'They are already out.' } end

    eliminate(member, squad)

    return { ok = true, message = ('%s is out.'):format(member.name) }
end)

---Actually kill them, rather than just marking them out.
---
---Done on their own client, because that is what a real death is. Anticheats
---watch for health going UP without cause, not down — this is the one
---direction that needs no special handling.
lib.callback.register('lofi_event:admin:kill', function(source, cid)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end

    local squad = squadOf(cid)
    if not squad then return { ok = false, message = 'They are not in a squad.' } end

    local member = squad.members[cid]

    if not member then return { ok = false, message = 'They are not in a squad.' } end
    if not member.src then return { ok = false, message = 'They are offline.' } end

    TriggerClientEvent('lofi_event:downMe', member.src)
    log('admin-kill', squad.name, cid, member.name, 'killed by an admin')

    return { ok = true, message = ('Killed %s.'):format(member.name) }
end)

---Everybody online who is not already in a squad. The list an admin picks a
---latecomer out of.
lib.callback.register('lofi_event:admin:free', function(source)
    if not isAdmin(source) then return {} end

    local out = {}

    for _, Player in pairs(QBCore.Functions.GetQBPlayers()) do
        local cid = Player.PlayerData.citizenid

        if not squadOf(cid) then
            out[#out + 1] = { sid = Player.PlayerData.source, name = nameOf(Player) }
        end
    end

    table.sort(out, function(a, b) return a.name < b.name end)

    return out
end)

---Put a latecomer into any squad, without being its leader.
---
---An INVITE, not a shove. Joining wipes an inventory, and the one rule this
---resource has never bent is that nobody is wiped without reading what happens
---and pressing the button themselves. An admin can reach anybody and pick any
---squad; they still cannot answer for them.
lib.callback.register('lofi_event:admin:invite', function(source, targetSrc, id)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end

    local squad = Squads[id]
    if not squad then return { ok = false, message = 'No such squad.' } end
    if memberCount(squad) >= squad.size then return { ok = false, message = 'That squad is full.' } end

    targetSrc = tonumber(targetSrc)

    local target = getPlayer(targetSrc)
    if not target then return { ok = false, message = 'No player with that id.' } end
    if squadOf(target.PlayerData.citizenid) then
        return { ok = false, message = 'They are already in a squad.' }
    end

    local loadout = activeLoadout()

    TriggerClientEvent('lofi_event:invited', targetSrc, {
        id = squad.id,
        name = squad.name,
        from = ('%s (admin)'):format(nameOf(getPlayer(source))),
        needsPassword = squad.password ~= nil,
        kitOnJoin = Config.KitOnJoin and true or false,
        loadout = { label = loadout and loadout.label or Config.Loadout, summary = loadoutSummary(), items = loadoutItems() },
        returnDelay = Config.Leave and Config.Leave.returnDelay or 0,
        combatLock = Config.Leave and Config.Leave.combatLock or 0,
    })

    log('admin-invite', squad.name, cidOf(source), nameOf(getPlayer(source)),
        ('sent to %s [%d]'):format(nameOf(target), targetSrc))

    return { ok = true, message = ('Invited %s to %s.'):format(nameOf(target), squad.name) }
end)

---Every player in the event on the admin's map, colour-coded by squad.
---
---An overview, and a toggle rather than a setting: an admin wants it while
---they are running a round and does not want twenty extra blips the rest of
---the time.
local AdminEyes = {}

lib.callback.register('lofi_event:admin:eyes', function(source, on)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end

    if not on then
        AdminEyes[source] = nil
        TriggerClientEvent('lofi_event:eyes', source, false)

        return { ok = true, message = 'Player blips off.' }
    end

    AdminEyes[source] = true

    return { ok = true, message = 'Player blips on.' }
end)

---Pushed on a slow tick: blips only have to be roughly right, and every admin
---watching costs one message every two seconds.
CreateThread(function()
    while true do
        Wait(2000)

        for src in pairs(AdminEyes) do
            if not GetPlayerName(src) then
                AdminEyes[src] = nil
            else
                local list = {}

                for _, squad in pairs(Squads) do
                    local hex = (Config.Colors[squad.color] or Config.Colors[1])

                    for _, member in pairs(squad.members) do
                        if member.src then
                            list[#list + 1] = {
                                sid = member.src,
                                name = member.name,
                                squad = squad.name,
                                blip = hex.blip,
                                dead = member.eliminated or false,
                            }
                        end
                    end
                end

                TriggerClientEvent('lofi_event:eyes', src, list)
            end
        end
    end
end)

lib.callback.register('lofi_event:admin:announce', function(source, text)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end

    text = type(text) == 'string' and text:sub(1, 140) or ''

    if text == '' then return { ok = false, message = 'Nothing to say.' } end

    announce(text, nil)
    log('announce', nil, cidOf(source), nameOf(getPlayer(source)), text)

    return { ok = true, message = 'Announced.' }
end)

lib.callback.register('lofi_event:admin:freeze', function(source, id, frozen)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end

    local squad = Squads[id]
    if not squad then return { ok = false, message = 'No such squad.' } end

    local n = 0

    for _, member in pairs(squad.members) do
        if member.src then
            TriggerClientEvent('lofi_event:freeze', member.src, frozen and true or false)
            n = n + 1
        end
    end

    log(frozen and 'freeze' or 'unfreeze', squad.name, cidOf(source), nameOf(getPlayer(source)), nil)

    return { ok = true, message = ('%s %d member(s).'):format(frozen and 'Froze' or 'Released', n) }
end)

---Go to a player, rather than dragging them to you.
---
---The admin is the one who moves, so the fade runs on THEIR client — same
---reason as "Bring here": a position change without one reads as a teleport to
---the anticheat, and it does not care which of you is the admin.
lib.callback.register('lofi_event:admin:goto', function(source, cid)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end

    local squad = squadOf(cid)
    if not squad then return { ok = false, message = 'They are not in a squad.' } end

    local member = squad.members[cid]

    if not member then return { ok = false, message = 'They are not in a squad.' } end
    if not member.src then return { ok = false, message = 'They are offline.' } end

    local ped = GetPlayerPed(member.src)
    if not ped or ped == 0 then return { ok = false, message = 'Could not find them.' } end

    local pos = GetEntityCoords(ped)
    local heading = GetEntityHeading(ped)

    -- A step behind them rather than inside them.
    local back = math.rad(heading + 180.0)

    TriggerClientEvent('lofi_event:transport', source, {
        x = pos.x + math.sin(-back) * 1.5,
        y = pos.y + math.cos(-back) * 1.5,
        z = pos.z,
        w = heading,
    })

    log('admin-goto', squad.name, cidOf(source), nameOf(getPlayer(source)),
        ('to %s'):format(member.name))

    return { ok = true, message = ('Going to %s.'):format(member.name) }
end)

lib.callback.register('lofi_event:admin:restore', function(source, cid)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if type(cid) ~= 'string' or cid == '' then return { ok = false, message = 'Bad citizenid.' } end

    local targetSrc = srcOfCid(cid)

    if not targetSrc then
        return { ok = false, message = 'They are offline — the vault returns automatically when they next log in.' }
    end

    -- Cancel any delayed return first. This button hands the gear back right
    -- now; leaving the queue entry would let the flush hand it back a second
    -- time once the clock ran out.
    Pending[cid] = nil

    local squad = squadOf(cid)

    if squad then
        releaseMember(squad, cid, 'admin restore', false, true)

        if memberCount(squad) == 0 then
            Squads[squad.id] = nil
            log('disband', squad.name, nil, nil, 'last member restored out')
        else
            if not squad.members[squad.leader] then promoteLeader(squad) end
            pushSquad(squad)
        end
    end

    if restoreVault(targetSrc, cid, 'admin restore') then
        return { ok = true, message = 'Inventory returned.' }
    end

    return { ok = false, message = 'Nothing was returned — check the server console.' }
end)

-- ── Fallback uniform management ───────────────────────────────────────────

lib.callback.register('lofi_event:saveUniform', function(source, name, data)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if type(name) ~= 'string' or name == '' then return { ok = false, message = 'Give the uniform a name.' } end
    if type(data) ~= 'table' or type(data.gender) ~= 'string' then return { ok = false, message = 'Bad capture.' } end

    local key = name:lower():gsub('[^%w_%-]', '')
    if key == '' then return { ok = false, message = 'That name has no usable characters.' } end

    local existing = SavedUniforms[key] or Config.Uniforms[key]

    local uniform = {
        label = (existing and existing.label) or name,
        male = existing and existing.male or nil,
        female = existing and existing.female or nil,
    }

    uniform[data.gender] = { components = data.components or {}, props = data.props or {} }

    SavedUniforms[key] = uniform

    if not saveUniforms() then
        return { ok = false, message = 'Could not write uniforms.json — check file permissions.' }
    end

    log('uniform', nil, cidOf(source), nameOf(getPlayer(source)), ('saved %s (%s half)'):format(key, data.gender))

    local half = uniform.male and uniform.female and 'both halves'
        or (uniform.male and 'male half only — run it again on a female character')
        or 'female half only — run it again on a male character'

    return { ok = true, message = ('Uniform "%s" saved, %s. Point Config.FallbackUniform at it to use it.'):format(key, half) }
end)

lib.callback.register('lofi_event:deleteUniform', function(source, key)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if not SavedUniforms[key] then
        return { ok = false, message = Config.Uniforms[key]
            and 'That one is defined in config.lua — remove it there.'
            or 'No saved uniform by that name.' }
    end

    SavedUniforms[key] = nil
    saveUniforms()

    return { ok = true, message = ('Uniform "%s" deleted.'):format(key) }
end)

lib.callback.register('lofi_event:listUniforms', function(source)
    if not isAdmin(source) then return end

    local out = {}

    for key, uniform in pairs(allUniforms()) do
        out[#out + 1] = {
            key = key,
            label = uniform.label or key,
            male = uniform.male ~= nil,
            female = uniform.female ~= nil,
            saved = SavedUniforms[key] ~= nil,
            active = Config.FallbackUniform == key,
        }
    end

    table.sort(out, function(a, b) return a.label < b.label end)

    return out
end)

-- ── Commands ──────────────────────────────────────────────────────────────

---Admin commands are registered HERE instead of through lib.addCommand, and the
---reason is ox_lib rather than taste.
---
---ox_lib/imports/addCommand/server.lua pushes EVERY command it registers into
---`chat:addSuggestions` and broadcasts that to -1, then again to each player on
---playerJoining. It does that whether the command is `restricted` or not, and
---there is no per-command way to opt out -- so an admin-only command registered
---through it still types itself out in every player's chat box. These five go
---through RegisterCommand directly, and the suggestion is pushed to admins only,
---by pushAdminSuggestions() below.
---
---RegisterCommand's own `restricted` argument is deliberately FALSE. Set it true
---and FiveM answers an unauthorised player with "Access denied for command
---eventadmin" in their F8 console, which confirms the command exists. isAdmin is
---the gate, and a refusal here is SILENT: a player who guesses the name gets
---nothing back at all -- no chat line, no notification, no console error.
local AdminSuggestions = {}
local lastDenyLog = {}

---ox_lib's parseArguments, minus everything these five commands do not use.
---Every param they declare is a string or a number and every one is optional, so
---a value that does not fit is passed as nil and the handler falls back to its
---own default -- the same end state as ox_lib refusing the argument, without the
---console trace ox_lib writes on the way.
local function parseAdminArgs(args, params)
    if not params then return args end

    for i = 1, #params do
        local param = params[i]
        local arg = args[i]
        local value

        if arg ~= nil then
            if param.type == 'number' then
                value = tonumber(arg)
            elseif param.type == 'string' then
                value = not tonumber(arg) and arg or nil
            else
                value = arg
            end
        end

        args[param.name] = value
        args[i] = nil
    end

    return args
end

---Not shown to the player, written to the server console: somebody fishing for
---the command is worth knowing about, and the silence is for them, not for the
---owner. Throttled per player so leaning on the key cannot flood the log.
local function logDeny(src)
    local now = GetGameTimer()

    if lastDenyLog[src] and (now - lastDenyLog[src]) < 60000 then return end

    lastDenyLog[src] = now

    print(('[%s] admin command refused: %s (id %s) is not a qbcore god'):format(
        RESOURCE, GetPlayerName(src) or '?', tostring(src)))
end

local function addAdminCommand(name, properties, cb)
    local hints

    if properties.params then
        hints = {}

        for i = 1, #properties.params do
            local param = properties.params[i]

            hints[i] = { name = param.name, help = param.help }
        end
    end

    AdminSuggestions[#AdminSuggestions + 1] = {
        name = ('/%s'):format(name),
        help = properties.help,
        params = hints,
    }

    RegisterCommand(name, function(source, args, raw)
        local src = tonumber(source) or 0

        if not isAdmin(src) then
            if src > 0 then logDeny(src) end

            return
        end

        local success, resp = pcall(cb, src, parseAdminArgs(args, properties.params), raw)

        if not success then
            print(('[%s] command /%s failed: %s'):format(RESOURCE, name, resp))
        end
    end, false)
end

---Autocomplete for the people allowed to type it, and for nobody else.
---
---Delayed, because the ace is not necessarily there the moment the player loads.
---A god listed in server.cfg is a static principal and resolves immediately, but
---one promoted from players.admin_group only becomes a god once lofi_adminperms
---has run its own PlayerLoaded handler and called AddPermission. Ten seconds is
---well after both and still inside the loading screen for most people.
local function pushAdminSuggestions(src)
    if #AdminSuggestions == 0 then return end
    if not src or not GetPlayerName(src) then return end
    if not isAdmin(src) then return end

    TriggerClientEvent('chat:addSuggestions', src, AdminSuggestions)
end

AddEventHandler('QBCore:Server:PlayerLoaded', function(Player)
    local src = Player.PlayerData.source

    SetTimeout(10000, function() pushAdminSuggestions(src) end)
end)

---A resource restart does not re-run anybody's PlayerLoaded, so without this an
---admin who was already online loses the autocomplete until they relog.
AddEventHandler('onResourceStart', function(resource)
    if resource ~= RESOURCE then return end

    SetTimeout(5000, function()
        local players = GetPlayers()

        for i = 1, #players do
            pushAdminSuggestions(tonumber(players[i]))
        end
    end)
end)

lib.addCommand(Config.Command, {
    help = 'Create or join an event squad',
    restricted = false,
}, function(source)
    TriggerClientEvent('lofi_event:openMenu', source)
end)

---Hidden and silent, 2026-10-24 (user request): it is not in any player's chat
---autocomplete and a non-god who types it gets no answer at all. See
---addAdminCommand above for why that cannot be done through lib.addCommand.
addAdminCommand(Config.AdminCommand, {
    help = 'Event control — round, zone, squads, held inventories',
}, function(source)
    TriggerClientEvent('lofi_event:openAdmin', source)
end)

---Your own licence, so it can be pasted into Config.AdminLicenses.
---
---Printed to the SERVER CONSOLE as well as to the player: a licence is forty
---characters of hex and nobody is going to read one off a chat box and type it
---correctly. Collecting three of them is three commands and one copy from the
---console.
lib.addCommand('eventid', {
    help = 'Show your own Rockstar licence',
    restricted = false,
}, function(source)
    local id = licenseOf(source)

    if not id then
        return notify(source, 'error', 'Could not read your licence.', 'Licence')
    end

    notify(source, 'inform', 'Your licence is in the server console.', 'Licence')

    print(('[%s] eventid | %s = license:%s'):format(RESOURCE, GetPlayerName(source), id))
end)

addAdminCommand(Config.OutfitCommand, {
    help = 'Manage the fallback uniform library',
    params = {
        { name = 'action', type = 'string', help = 'save | list | delete', optional = true },
        { name = 'name', type = 'string', help = 'uniform name', optional = true },
    },
}, function(source, args)
    TriggerClientEvent('lofi_event:outfitCommand', source, args.action, args.name)
end)

---Everyone's own HUD, so this is not restricted. It writes nothing on the
---server and touches nothing but the caller's screen — the settings live in the
---player's own KVP store on their machine.
if Config.SettingsCommand then
    lib.addCommand(Config.SettingsCommand, {
        help = 'Move and resize the squad list and the kill feed',
        restricted = false,
    }, function(source)
        TriggerClientEvent('lofi_event:openSettings', source)
    end)
end

---Fills the panel with invented squads so both tabs can be looked at without
---four other people online. Draw-only: the client refuses every action while
---it is on, so nothing reaches this file.
if Config.MockCommand then
    addAdminCommand(Config.MockCommand, {
        help = 'Toggle fake squads in your own /event panel (testing)',
    }, function(source)
        TriggerClientEvent('lofi_event:mock', source)
    end)
end

---Fake rows, to your own screen only. A kill feed needs two people shooting each
---other to test properly, which is exactly what you do not have while you are
---building it — so this draws every row the real thing can produce without
---anybody having to die.
---
---Nothing here touches a squad, the vault or anybody else's screen: the rows are
---sent straight to the caller. The weapon label is looked up through the SAME
---path a real death uses, so a wrong or missing ox_inventory label shows up here
---too rather than only in a live fight.
if Config.KillFeed and Config.KillFeed.testCommand then
    local function hex(i)
        local color = Config.Colors[((i - 1) % #Config.Colors) + 1] or Config.Colors[1]
        return color.hex
    end

    ---@param case string
    ---@param me string the caller's character name, so their own rows highlight
    local function testRows(case, me)
        local mine = hex(1)     -- "your" squad colour
        local theirs = hex(3)   -- the other squad's

        ---Copy a real cause onto a fake row: label, the classic-style
        ---character, the ox_inventory image name and the drawn fallback. The
        ---test rows therefore exercise the same icon lookup a real death does.
        local function from(row, weapon)
            local cause = causeOf(joaat(weapon))

            row.label = cause.label
            row.icon = cause.icon
            row.image = cause.image
            row.glyph = cause.glyph

            return row
        end

        local pistol = 'WEAPON_PISTOL_MK2'
        local rifle = 'WEAPON_CARBINERIFLE'

        local all = {
            -- Somebody else killed you: your name struck through, theirs in
            -- their squad colour, and the row highlighted because you are in it.
            kill = from({
                victim = me, victimColor = mine, killer = 'JOHN SHAFT', killerColor = theirs,
                kind = 'kill', mine = 'victim',
            }, pistol),
            -- You killed somebody. Same row, other seat.
            mykill = from({
                victim = 'LEE PARK', victimColor = theirs, killer = me, killerColor = mine,
                kind = 'kill', mine = 'killer',
            }, rifle),
            -- Two other people, no highlight — what most of the feed looks like.
            other = from({
                victim = 'CHRIS BELL', victimColor = theirs, killer = 'DALE OWEN', killerColor = mine,
                kind = 'kill',
            }, rifle),
            -- Amber marker, and the drawn fist: WEAPON_UNARMED has no picture.
            tk = from({
                victim = 'ANNA HALE', victimColor = mine, killer = 'MIKE LOWREY', killerColor = mine,
                kind = 'kill', teamkill = true,
            }, 'WEAPON_UNARMED'),
            -- SELF marker, no killer half.
            suicide = from({
                victim = me, victimColor = mine, kind = 'suicide', mine = 'victim',
            }, 'WEAPON_GRENADE'),
            -- The three drawn vectors, which is where the icon style earns it.
            drown = from({
                victim = 'ANNA HALE', victimColor = theirs, kind = 'environment',
            }, 'WEAPON_DROWNING'),
            fall = from({
                victim = 'CHRIS BELL', victimColor = mine, kind = 'environment',
            }, 'WEAPON_FALL'),
            car = from({
                victim = 'LEE PARK', victimColor = theirs, killer = 'DALE OWEN', killerColor = mine,
                kind = 'environment',
            }, 'WEAPON_RUN_OVER_BY_CAR'),
            -- An NPC, or a killer who has since disconnected: the weapon with
            -- nobody's name in front of it.
            unknown = from({
                victim = me, victimColor = mine, kind = 'unknown', mine = 'victim',
            }, rifle),
        }

        if case and case ~= 'all' then
            local row = all[case]
            return row and { row } or nil
        end

        -- Deliberately more rows than Config.KillFeed.rows, so `all` also shows
        -- the stack filling and the oldest dropping off the end.
        local order = { 'kill', 'mykill', 'other', 'tk', 'suicide', 'drown', 'fall', 'car', 'unknown' }
        local out = {}

        for i = 1, #order do out[i] = all[order[i]] end

        return out
    end

    addAdminCommand(Config.KillFeed.testCommand, {
        help = 'Draw fake kill-feed rows on your own screen (nobody else sees them)',
        params = {
            { name = 'case', type = 'string', optional = true,
              help = 'all | kill | mykill | other | tk | suicide | drown | fall | car | unknown' },
        },
    }, function(source, args)
        local src = source

        if not Config.KillFeed.enabled then
            return notify(src, 'error', 'Config.KillFeed.enabled is false — turn it on first.', 'Kill feed')
        end

        local Player = getPlayer(src)
        local me = Player and nameOf(Player) or 'YOU'
        local rows = testRows(args.case, me)

        if not rows then
            return notify(src, 'error', ('No such case "%s".'):format(tostring(args.case)), 'Kill feed')
        end

        local lifetime = Config.KillFeed.lifetime or 8

        for i = 1, #rows do
            local row = rows[i]

            nextFeedId = nextFeedId + 1
            row.id = nextFeedId
            row.lifetime = lifetime

            -- Lets the client draw it while the caller is not in a squad, which
            -- is the whole point of the command. Real rows never carry it.
            row.test = true

            -- Staggered, because a feed is a stream: dumping nine rows in one
            -- frame tests the layout but not the thing you actually want to
            -- look at, which is how they arrive, stack and expire.
            if i == 1 then
                TriggerClientEvent('lofi_event:kill', src, row)
            else
                SetTimeout((i - 1) * 700, function()
                    TriggerClientEvent('lofi_event:kill', src, row)
                end)
            end
        end
    end)
end

---Fake squads, and a round played out against them.
---
---A last-squad-standing round cannot be tested by one person: you need squads
---to fall. So this stands up real entries in the real squad table, filled with
---members who have no player behind them, and then knocks them over one at a
---time. The round code does not know the difference — the eliminations, the
---squad-falls, the announcements and the results are all the real thing.
---
---Nothing is ever sent to a fake member: every path in this file checks
---`member.src` before it triggers anything, and theirs is nil.
if Config.SimCommand then
    local SIM_NAMES = {
        'Mike Lowrey', 'John Shaft', 'Anna Hale', 'Lee Park', 'Chris Bell', 'Dale Owen',
        'Ray Vance', 'Kim Ortiz', 'Sam Doyle', 'Nina Cruz', 'Otis Grant', 'Vera Lang',
    }

    -- Bumped on every setup and teardown, so a play thread from a previous run
    -- stops the moment a new one starts.
    local simToken = 0

    -- Whoever started it, so the feed still draws for an admin watching a
    -- simulated round from outside the field.
    local simWatcher = nil

    local function clearSim()
        local removed = 0

        for id, squad in pairs(Squads) do
            if squad.sim then
                Squads[id] = nil
                removed = removed + 1
            end
        end

        simToken = simToken + 1

        return removed
    end

    -- NOT named squadCount / memberCount: squadCount is already a function in
    -- this file, and shadowing it with a number is exactly the sort of thing
    -- that bites six months later.
    local function buildSim(howMany, howBig)
        local pool = 0

        for s = 1, howMany do
            nextSquadId = nextSquadId + 1

            local squad = {
                id = nextSquadId,
                name = ('SIM %s'):format(string.char(64 + s)),
                color = colorFor(),
                leader = nil,
                outfit = nil,
                size = howBig,
                -- Not joinable. They are something to watch fall, not
                -- something to walk into.
                open = false,
                password = nil,
                created = os.time(),
                members = {},
                order = {},
                sim = true,
            }

            for m = 1, howBig do
                pool = pool + 1

                local cid = ('SIM-%d-%d'):format(squad.id, m)

                -- ready = true without going near kitMember: there is no
                -- inventory to vault and no client to dress.
                squad.members[cid] = {
                    cid = cid,
                    src = nil,
                    name = SIM_NAMES[((pool - 1) % #SIM_NAMES) + 1],
                    ready = true,
                    joined = os.time(),
                    rejoins = 0,
                    kills = 0,
                    deaths = 0,
                }

                squad.order[#squad.order + 1] = cid

                if not squad.leader then squad.leader = cid end
            end

            Squads[squad.id] = squad
        end
    end

    -- What the simulated deaths are made of. Mostly weapons, because that is
    -- what a fight looks like, with the odd fall or drowning so the drawn
    -- vectors and the no-killer row get exercised too.
    local SIM_CAUSES = {
        { weapon = 'WEAPON_PISTOL_MK2' },
        { weapon = 'WEAPON_CARBINERIFLE' },
        { weapon = 'WEAPON_ASSAULTRIFLE' },
        { weapon = 'WEAPON_PUMPSHOTGUN' },
        { weapon = 'WEAPON_SNIPERRIFLE' },
        { weapon = 'WEAPON_UNARMED' },
        { weapon = 'WEAPON_GRENADE' },
        { weapon = 'WEAPON_FALL', lonely = true },
        { weapon = 'WEAPON_DROWNING', lonely = true },
        { weapon = 'WEAPON_RUN_OVER_BY_CAR', lonely = true },
    }

    ---A real feed row for a simulated death, so the thing being tested is the
    ---actual kill feed and not a drawing of one. `test` is set so it draws for
    ---an admin who is watching without being in a squad.
    local function simKill(victim, killer, killerSquad)
        local pick = SIM_CAUSES[math.random(#SIM_CAUSES)]
        local cause = causeOf(joaat(pick.weapon))

        nextFeedId = nextFeedId + 1

        local row = {
            id = nextFeedId,
            test = true,
            victim = victim.member.name,
            victimCid = victim.member.cid,
            victimSquad = victim.squad.name,
            victimColor = (Config.Colors[victim.squad.color] or Config.Colors[1]).hex,
            label = cause.label,
            icon = cause.icon,
            image = cause.image,
            glyph = cause.glyph,
            kind = pick.lonely and 'environment' or 'kill',
            lifetime = Config.KillFeed and Config.KillFeed.lifetime or 8,
        }

        -- A fall or a drowning has no killer, which is the whole point of
        -- having them in the mix.
        if killer and not pick.lonely then
            row.killer = killer.name
            row.killerCid = killer.cid
            row.killerSquad = killerSquad.name
            row.killerColor = (Config.Colors[killerSquad.color] or Config.Colors[1]).hex
            row.teamkill = killerSquad.id == victim.squad.id
        end

        -- Everyone in the event, plus whoever is watching from outside it.
        local sent = {}

        for _, squad in pairs(Squads) do
            for _, member in pairs(squad.members) do
                if member.src and not sent[member.src] then
                    sent[member.src] = true
                    TriggerClientEvent('lofi_event:kill', member.src, row)
                end
            end
        end

        if simWatcher and not sent[simWatcher] then
            TriggerClientEvent('lofi_event:kill', simWatcher, row)
        end
    end

    ---Knock one fake member over every SimInterval, crediting the kill to
    ---somebody in another squad so the top-killers table fills in too.
    local function playSim(token)
        CreateThread(function()
            local delay = math.max(1, Config.SimInterval or 4) * 1000

            while token == simToken do
                Wait(delay)

                if token ~= simToken then return end
                if not Round.active then return end

                local living, others = {}, {}

                for _, squad in pairs(Squads) do
                    if squad.sim then
                        for _, member in pairs(squad.members) do
                            if not member.eliminated then
                                living[#living + 1] = { squad = squad, member = member }
                            end
                        end
                    end
                end

                if #living == 0 then return end

                local victim = living[math.random(#living)]

                for i = 1, #living do
                    if living[i].squad.id ~= victim.squad.id then others[#others + 1] = living[i] end
                end

                local killer, killerSquad

                if #others > 0 then
                    local pick = others[math.random(#others)]

                    killer = pick.member
                    killerSquad = pick.squad
                    killer.kills = (killer.kills or 0) + 1
                end

                victim.member.deaths = (victim.member.deaths or 0) + 1
                noteKill(killer, killerSquad, victim.member)

                simKill(victim, killer, killerSquad)
                eliminate(victim.member, victim.squad)
                pushSquad(victim.squad)
            end
        end)
    end

    if Config.SoloCommand then
        addAdminCommand(Config.SoloCommand, {
            help = 'Toggle solo test mode: start a round with only one squad (it never ends by itself)',
        }, function(source)
            Round.solo = not Round.solo
            notify(source, Round.solo and 'success' or 'inform',
                Round.solo and 'Solo test mode ON. You can start a round with one squad; stop it from the admin panel.' or 'Solo test mode OFF. Two squads are required again.', 'Event')
        end)
    end

    addAdminCommand(Config.SimCommand, {
        help = 'Stand up fake squads and play a round against them (testing)',
        params = {
            { name = 'action', type = 'string', optional = true, help = 'start | clear' },
            { name = 'squads', type = 'number', optional = true, help = 'how many fake squads (default 3)' },
            { name = 'members', type = 'number', optional = true, help = 'members each (default 3)' },
        },
    }, function(source, args)
        local src = source

        if args.action == 'clear' then
            local removed = clearSim()

            if Round.active then endRound('simulation cleared') end

            return notify(src, 'success', ('Removed %d simulated squad(s).'):format(removed), 'Event')
        end

        clearSim()

        simWatcher = src

        local howMany = math.floor(math.max(2, math.min(6, args.squads or 3)))
        local howBig = math.floor(math.max(1, math.min(6, args.members or 3)))

        buildSim(howMany, howBig)

        -- Whatever the admin is standing in stays in the field, so they can
        -- watch it from the inside rather than only from the Admin tab.
        local mine = squadOf(cidOf(src))

        local total = howMany * howBig

        notify(src, 'inform', ('%d fake squads, %d members each%s. Start the round from the Admin tab.'):format(
            howMany, howBig, mine and (', plus your own squad "' .. mine.name .. '"') or ''), 'Event')

        if not mine then
            notify(src, 'inform',
                'You are not in a squad, so you will watch from the Admin tab. Create one first to see it from the inside.',
                'Event')
        end

        log('sim', nil, cidOf(src), nameOf(getPlayer(src)),
            ('%d squads, %d members'):format(howMany, total))

        -- The play thread waits for the round to actually go live, so the
        -- admin controls when it starts and the countdown still runs.
        simToken = simToken + 1

        local token = simToken

        CreateThread(function()
            local timeout = GetGameTimer() + 300000

            while token == simToken and not Round.active and GetGameTimer() < timeout do
                Wait(500)
            end

            if token == simToken and Round.active then playSim(token) end
        end)
    end)
end

-- ── Lifecycle ─────────────────────────────────────────────────────────────

AddEventHandler('playerDropped', function()
    local src = source
    local cid

    for memberCid, squadId in pairs(Members) do
        local squad = Squads[squadId]
        local member = squad and squad.members[memberCid]

        if member and member.src == src then
            cid = memberCid
            break
        end
    end

    if not cid then return end

    local squad = squadOf(cid)
    if not squad then return end

    local member = squad.members[cid]

    Kitted[src] = nil
    member.src = nil
    member.offline = os.time()

    -- Has this member already spent their reconnects? The grace is what makes a
    -- crash survivable, but an unlimited grace is a combat-log button — drop the
    -- fight, keep the seat and the loadout, come back when it is over. After
    -- Config.RejoinLimit uses the seat is not held any more.
    local limit = Config.RejoinLimit or 0
    local burned = limit > 0 and (member.rejoins or 0) >= limit

    if burned or Config.RejoinGrace <= 0 then
        -- restore = false: there is nobody to hand anything to. The vault row
        -- stays and their next login returns it, exactly like a grace that ran
        -- out on the prune thread.
        releaseMember(squad, cid, burned and 'rejoin-limit' or 'disconnect', false)

        if memberCount(squad) == 0 then
            Squads[squad.id] = nil
            log('disband', squad.name, nil, nil, 'last member dropped')
        else
            if not squad.members[squad.leader] then promoteLeader(squad) end
            pushSquad(squad)
        end

        log('disconnect', squad.name, cid, member.name, burned
            and ('dropped — %d/%d reconnects already used'):format(member.rejoins or 0, limit)
            or 'dropped, no grace configured')

        return
    end

    if squad.leader == cid then promoteLeader(squad) end

    pushSquad(squad)

    log('disconnect', squad.name, cid, member.name, limit > 0
        and ('seat held for %ds (%d/%d reconnects used)'):format(Config.RejoinGrace, member.rejoins or 0, limit)
        or ('seat held for %ds'):format(Config.RejoinGrace))
end)

---Coming back: either they still have a seat (reattach and re-dress them), or
---the event moved on without them and they are owed their gear.
AddEventHandler('QBCore:Server:PlayerLoaded', function(Player)
    local src = Player.PlayerData.source
    local cid = Player.PlayerData.citizenid

    SetTimeout(3000, function()
        if not GetPlayerName(src) then return end

        local squad = squadOf(cid)

        if squad then
            local member = squad.members[cid]
            member.src = src
            member.offline = nil
            member.name = nameOf(Player)
            member.rejoins = (member.rejoins or 0) + 1

            -- The health baseline goes with the old ped. Left alone, the first
            -- reading on the new one looks like a drop and the combat lock fires
            -- against somebody who has just walked back through the door.
            member.lastHealth = nil

            if member.ready then
                -- Their server id is new, so the lockdown has to be re-keyed to
                -- it or they come back with an unsealed inventory.
                Kitted[src] = squad.id

                -- Their inventory was rebuilt from the database under this new
                -- id, which means it is back on the server's normal carry limits
                -- — and the loadout is heavier than those. Without this a
                -- reconnected member is permanently overweight and the resupply
                -- button quietly stops fitting.
                if Config.EventWeight then exports.ox_inventory:SetMaxWeight(src, Config.EventWeight) end
                if Config.EventSlots then exports.ox_inventory:SetSlotCount(src, Config.EventSlots) end
            end

            if not (squad.recapture and squad.leader == cid) then
                pushOutfit(src, squad)
            end

            pushSquad(squad)

            -- Say it out loud on the last one. Somebody who loses their seat to
            -- a genuine third crash should have been told it was coming.
            local limit = Config.RejoinLimit or 0
            local left = limit > 0 and (limit - member.rejoins) or nil

            if left and left <= 0 then
                notify(src, 'error', ('You are still in "%s", but you have used all %d reconnects — dropping again removes you from the squad.'):format(squad.name, limit), 'Event')
            elseif left then
                notify(src, 'info', ('You are still in "%s". %d reconnect(s) left.'):format(squad.name, left), 'Event')
            else
                notify(src, 'info', ('You are still in "%s".'):format(squad.name), 'Event')
            end

            log('reconnect', squad.name, cid, member.name,
                limit > 0 and ('%d/%d reconnects used'):format(member.rejoins, limit) or 'reattached')

            return
        end

        -- No seat, but a return is already on the clock: leave it alone. Logging
        -- out and back in is otherwise a free way to skip the wait, which is the
        -- one thing the wait exists to prevent. flushReturns picks them up on
        -- their new server id when the timer is actually up.
        if pendingLeft(cid) > 0 then
            notify(src, 'info',
                ('Your inventory from the event lands in %d second(s).'):format(pendingLeft(cid)), 'Event')
            return
        end

        -- No seat and nothing queued. If a vault row survives, the event ended
        -- while they were away — give it back now, unprompted.
        if Config.Vault.enabled and hasVault(cid) then
            restoreVault(src, cid, 'returned after the event')
        end
    end)
end)

AddEventHandler('onResourceStop', function(resource)
    if resource ~= RESOURCE then return end

    -- Deliberately NO vault restore here. A restore is clear-then-refill, and
    -- the DELETE that closes the vault row is an async query that a stopping
    -- resource is not guaranteed to finish — a half-run restore would leave the
    -- row behind and the boot sweep below would hand the same gear out twice.
    --
    -- So a stop only takes the outfit off and hides the panel. The gear is
    -- still safely in the vault, and the sweep in the boot thread returns it
    -- the moment the resource comes back.
    --
    -- The Pending queue goes with it, and that is fine for the same reason: a
    -- queued return is just a vault row with a clock on it. Losing the clock
    -- loses nothing — the row is the receipt, and the boot sweep hands it back.
    for _, squad in pairs(Squads) do
        for _, member in pairs(squad.members) do
            if member.src then
                clearOutfit(member.src)
                pushClear(member.src)
            end
        end
    end
end)

CreateThread(function()
    -- Before anything else, and regardless of whether the database is healthy:
    -- a running event with no lockdown is worse than an event that cannot start.
    registerLockdown()

    for i = 1, #SCHEMA do
        local ok, err = pcall(MySQL.query.await, SCHEMA[i])

        if not ok then
            print(('[%s] ^1schema setup failed:^0 %s'):format(RESOURCE, err))
            return
        end
    end

    dbReady = true

    loadUniforms()
    validateConfig()

    -- Vault rows that outlived a server restart. Their squads are gone (the
    -- list is memory-only), so everyone holding one is owed their gear. Online
    -- players get it immediately; the rest on their next login.
    local orphans = MySQL.query.await('SELECT `citizenid`, `name` FROM `lofi_event_vault`') or {}

    if #orphans > 0 then
        print(('[%s] %d held inventor%s from before the restart — returning them'):format(
            RESOURCE, #orphans, #orphans == 1 and 'y' or 'ies'))

        for i = 1, #orphans do
            for _, Player in pairs(QBCore.Functions.GetQBPlayers()) do
                if Player.PlayerData.citizenid == orphans[i].citizenid then
                    restoreVault(Player.PlayerData.source, orphans[i].citizenid, 'server restarted')
                    break
                end
            end
        end
    end
end)

---Push live health to every squad so the roster's bars move, stamp the combat
---lock off the same reading, and tick the "seat held for another N seconds"
---countdown against anybody who is offline. An idle server does nothing but one
---empty table walk a second.
---
---Reading health here is what makes the combat lock un-cheatable: it is the
---server looking at the player's ped, not the player telling us how they are
---doing. A client can lie about "am I in combat"; it cannot lie about the health
---we read off it ourselves.
CreateThread(function()
    while true do
        Wait(1500)

        for _, squad in pairs(Squads) do
            do
                local vitals = {}

                -- EVERY member, not just the kitted and online ones. The row for
                -- somebody who has disconnected still has to update, or their
                -- grace countdown freezes at whatever it read when the roster was
                -- last pushed and the HUD quietly starts lying.
                for i = 1, #squad.order do
                    local cid = squad.order[i]
                    local member = squad.members[cid]

                    if member then
                        local health = (member.ready and member.src) and vitalsOf(member.src) or nil

                        -- Health went down since the last tick, and they are not
                        -- simply dead: somebody is shooting at them. Start the
                        -- clock they have to sit out before they can leave.
                        if health and health > 0 and member.lastHealth and health < member.lastHealth then
                            noteDamage(member)
                        end

                        if health then member.lastHealth = health end

                        -- Elimination is decided HERE, off health the server
                        -- read itself — not off the client's death report,
                        -- which can be lost to a crash or simply never sent.
                        if roundOn() and health ~= nil and health <= 0 and not member.eliminated then
                            eliminate(member, squad)
                        end

                        vitals[#vitals + 1] = {
                            slot = i,
                            health = health,
                            dead = health ~= nil and health <= 0 or false,
                            eliminated = member.eliminated or false,
                            online = member.src ~= nil,
                            graceLeft = graceLeftOf(member),
                        }
                    end
                end

                for _, member in pairs(squad.members) do
                    if member.src then
                        TriggerClientEvent('lofi_event:vitals', member.src, vitals)
                    end
                end
            end
        end
    end
end)

---The zone: shrink it, and hurt whoever is on the wrong side of it.
---
---Both halves run here rather than on the clients. A client draws the wall and
---flashes the warning, but it is never asked whether it is inside — a client
---that lied about that would be immune to the entire idea, which is the one
---thing a zone cannot survive.
---How many ticks a full sweep of non-participants is spread across.
local TRESPASS_SWEEP = 3

CreateThread(function()
    local outsiders = {}   -- [src] = GetGameTimer() when they walked in
    local sweep = 0

    while true do
        Wait(1000)

        if Zone.active then
            local now = GetGameTimer()

            -- Shrinking, or waiting to.
            if Zone.shrinking then
                local phase = (Config.Zone.phases or {})[Zone.phase]
                local span = ((phase and phase.shrink) or 30) * 1000
                local left = Zone.until_ - now
                local done = math.max(0, math.min(1, 1 - (left / span)))

                Zone.radius = Zone.fromRadius + (Zone.target - Zone.fromRadius) * done
                Zone.x = Zone.fx + (Zone.nx - Zone.fx) * done
                Zone.y = Zone.fy + (Zone.ny - Zone.fy) * done

                if left <= 0 then
                    Zone.radius = Zone.target
                    Zone.x, Zone.y = Zone.nx, Zone.ny

                    zoneNextPhase()
                else
                    pushZone()
                end
            elseif now >= Zone.until_ then
                local phase = (Config.Zone.phases or {})[Zone.phase]

                if phase then
                    Zone.shrinking = true
                    Zone.fromRadius = Zone.radius
                    Zone.fx, Zone.fy = Zone.x, Zone.y
                    Zone.until_ = now + (phase.shrink or 30) * 1000

                    announce('The zone is closing', nil)
                    pushZone()
                end
            end

            -- Who is where. Participants are hurt for being OUT; everybody
            -- else is hurt for being IN, because the arena is not a place to
            -- wander through while a round is running.
            --
            -- PARTICIPANTS are checked every tick — being caught outside is
            -- the whole mechanic and it has to bite immediately.
            --
            -- EVERYBODY ELSE is checked in slices. Reading a ped's position
            -- from the server is not free, and on a 300-slot box a full sweep
            -- every second is three hundred of them for the sake of catching
            -- the occasional passer-by. Spread over TRESPASS_SWEEP ticks it is
            -- a third of that, and the only cost is that somebody wandering in
            -- has up to three seconds before the zone notices. They are not
            -- the ones playing.
            local inEvent = {}

            for _, squad in pairs(Squads) do
                for _, member in pairs(squad.members) do
                    if member.src then inEvent[member.src] = member end
                end
            end

            sweep = (sweep + 1) % TRESPASS_SWEEP

            local index = 0

            for _, Player in pairs(QBCore.Functions.GetQBPlayers()) do
                local src = Player.PlayerData.source

                index = index + 1

                -- In the event, or this tick's slice of everyone else.
                local check = inEvent[src] ~= nil or (index % TRESPASS_SWEEP) == sweep
                local ped = check and GetPlayerPed(src) or nil

                if ped and ped ~= 0 then
                    local pos = GetEntityCoords(ped)
                    local flat = #(vector2(pos.x, pos.y) - vector2(Zone.x, Zone.y))
                    local member = inEvent[src]

                    -- The SERVER decides who is outside; the CLIENT applies
                    -- the damage to its own ped.
                    --
                    -- Not a trust decision — a working one. SetEntityHealth
                    -- from the server on a player's ped is unreliable: the
                    -- client owns that entity, and the write is quietly
                    -- dropped. It was why nothing was taking damage. Position
                    -- is still read here, so a client cannot lie about being
                    -- inside; the worst it can do is refuse to hurt itself,
                    -- which is true of any damage in this game.
                    if member then
                        outsiders[src] = nil

                        if flat > Zone.radius and not member.eliminated then
                            TriggerClientEvent('lofi_event:zoneHurt', src, Zone.damage)
                        end
                    elseif flat <= Zone.radius then
                        -- Somebody who is not in the event, standing in the
                        -- arena. The arena is not a place to walk through
                        -- while a round is running.
                        if Config.Zone.outsiderInstant then
                            if not outsiders[src] then
                                outsiders[src] = now
                                TriggerClientEvent('lofi_event:zoneTrespass', src, 0)
                                TriggerClientEvent('lofi_event:downMe', src)
                            end
                        else
                            if not outsiders[src] then
                                outsiders[src] = now
                                TriggerClientEvent('lofi_event:zoneTrespass', src,
                                    Config.Zone.outsiderGrace or 0)
                            end

                            if (now - outsiders[src]) >= (Config.Zone.outsiderGrace or 0) * 1000 then
                                TriggerClientEvent('lofi_event:zoneHurt', src, Config.Zone.outsiderDamage or 25)
                            end
                        end
                    else
                        outsiders[src] = nil
                    end
                end
            end
        end
    end
end)

---Hand back the inventories whose delay has run out. Two seconds is fine —
---nobody can tell a 60s wait from a 61s one, and the loop does nothing at all
---while the queue is empty.
CreateThread(function()
    while true do
        Wait(2000)
        flushReturns()
    end
end)

---Prune members who disconnected and never came back, and squads that emptied
---out. Runs cheaply once a minute.
CreateThread(function()
    while true do
        Wait(60000)

        do
            -- NOT gated on `Config.RejoinGrace > 0`. It used to be, which made 0
            -- mean "hold the seat forever" — the exact opposite of the documented
            -- "drop immediately on disconnect", because nothing else ever expires
            -- a member. With 0 the comparison below is true on the next sweep.
            local now = os.time()

            for _, squad in pairs(Squads) do
                local expired = {}

                for cid, member in pairs(squad.members) do
                    if not member.src and member.offline and (now - member.offline) >= Config.RejoinGrace then
                        expired[#expired + 1] = cid
                    end
                end

                for i = 1, #expired do
                    -- No src to restore to; the row stays and their next login
                    -- returns it.
                    releaseMember(squad, expired[i], 'timeout', false)
                end

                if #expired > 0 then
                    if memberCount(squad) == 0 then
                        Squads[squad.id] = nil
                        log('disband', squad.name, nil, nil, 'everyone timed out')
                    else
                        if not squad.members[squad.leader] then promoteLeader(squad) end
                        pushSquad(squad)
                    end
                end
            end
        end
    end
end)

-- ══════════════════════════════════════════════════════════════════════════
--  STEAL THE FLAG  (Config.CTF)
--
--  Every squad gets a base with a flag. Steal an enemy flag, carry it back to YOUR flag while your own flag is
--  home, and the squad scores. Most captures when the clock runs out wins. Death is not final: you respawn at
--  your own base, on the spawn point furthest from the enemy, and a flag you carried drops where you fell.
--
--  Everything is decided here from positions the server reads itself; the client only draws.
--  This file sits at the Lua local limit, so the whole mode lives on the global table FSCTF — no top-level locals.
-- ══════════════════════════════════════════════════════════════════════════
FSCTF = FSCTF or {}
FSCTF.active, FSCTF.live = false, false
FSCTF.flags, FSCTF.scores, FSCTF.watch = {}, {}, {}
FSCTF.sig, FSCTF.token = '', 0
FSCTF.endsAt = 0

-- Options an admin changes from the panel override Config.CTF until the resource restarts (and are saved to ctf_setup.json).
FSCTF.opts = {}
FSCTF.setup = {}          -- [squad name] = { flag = {x,y,z}, spawns = { {x,y,z,w}, ... } }
FSCTF.FILE = 'ctf_setup.json'
FSCTF.CFGMT = { __index = function(_, k)
    local o = FSCTF.opts[k]
    if o ~= nil then return o end
    return (Config.CTF or {})[k]
end }

function FSCTF.cfg() return setmetatable({}, FSCTF.CFGMT) end

function FSCTF.load()
    local raw = LoadResourceFile(RESOURCE, FSCTF.FILE)
    local ok, data = pcall(json.decode, raw or '{}')

    if ok and type(data) == 'table' then
        FSCTF.opts = type(data.opts) == 'table' and data.opts or {}
        FSCTF.setup = type(data.setup) == 'table' and data.setup or {}
    end
end

function FSCTF.save()
    SaveResourceFile(RESOURCE, FSCTF.FILE, json.encode({ opts = FSCTF.opts, setup = FSCTF.setup }, { indent = true }), -1)
end

FSCTF.load()

---Every kitted member with a connection: fn(member, squad, cid).
function FSCTF.each(fn)
    for _, squad in pairs(Squads) do
        for cid, member in pairs(squad.members) do
            if member.src and member.ready then fn(member, squad, cid) end
        end
    end
end

function FSCTF.send(event, payload)
    local sent = {}

    FSCTF.each(function(m) sent[m.src] = true; TriggerClientEvent(event, m.src, payload) end)

    for src in pairs(FSCTF.watch) do
        if not sent[src] then
            if GetPlayerName(src) then TriggerClientEvent(event, src, payload) else FSCTF.watch[src] = nil end
        end
    end
end

---Horizontal distance with a vertical allowance, so a flag placed at a player's feet is still reachable.
function FSCTF.near(a, b, r)
    local dx, dy = a.x - b.x, a.y - b.y

    return (dx * dx + dy * dy) <= r * r and math.abs(a.z - b.z) <= math.max(r, 4.0)
end

function FSCTF.countries()
    return FSCTF.cfg().flags or {}
end

function FSCTF.countryById(id)
    for _, ctry in ipairs(FSCTF.countries()) do
        if ctry.id == id then return ctry end
    end
end

---The squad's own choice if nobody else has it, otherwise the first one still free.
function FSCTF.pickCountry(want, used)
    local c = want and FSCTF.countryById(want)

    if c and not used[c.id] then used[c.id] = true return c end

    for _, ctry in ipairs(FSCTF.countries()) do
        if not used[ctry.id] then used[ctry.id] = true return ctry end
    end

    return FSCTF.countries()[1] or { id = 'none', label = 'Flag', model = 'prop_flag_us', carryModel = 'prop_flag_us_s' }
end

function FSCTF.say(text, sub)
    announce(text, sub)
end

-- ── what the clients see ──────────────────────────────────────────────────

function FSCTF.payload(final)
    local scores, flags = {}, {}

    for sid, f in pairs(FSCTF.flags) do
        local sc = FSCTF.scores[sid] or {}
        local p, state, who, csid = f.pos, 'home', nil, nil

        scores[#scores + 1] = { id = sid, name = f.name, hex = f.hex, caps = sc.caps or 0 }

        if f.carrier then
            local sq = squadOf(f.carrier)
            local m = sq and sq.members[f.carrier]

            state = 'carried'
            p = (m and m.ctfPos) or f.pos
            who = m and m.name or nil
            csid = m and m.src or nil
        elseif f.droppedAt then
            state = 'dropped'
        end

        flags[#flags + 1] = {
            id = sid, name = f.name, hex = f.hex, blip = f.blip, state = state, by = who, sid = csid,
            model = f.model, carryModel = f.carryModel, country = f.countryLabel,
            x = p.x, y = p.y, z = p.z, hx = f.home.x, hy = f.home.y, hz = f.home.z,
        }
    end

    table.sort(scores, function(a, b)
        if a.caps ~= b.caps then return a.caps > b.caps end
        return a.name < b.name
    end)

    local left = FSCTF.live and math.max(0, FSCTF.endsAt - os.time()) or (FSCTF.cfg().duration or 900)

    return { active = FSCTF.active, live = FSCTF.live, left = left, scores = scores, flags = flags, final = final or false,
        reveal = FSCTF.cfg().revealCarrier ~= false }
end

---Sent only when something a player can see changed (state, 3 m grid for a moving carrier, score).
function FSCTF.push(force, final)
    local p = FSCTF.payload(final)
    local parts = {}

    for i = 1, #p.flags do
        local f = p.flags[i]
        parts[#parts + 1] = ('%s:%s:%d:%d'):format(f.id, f.state, math.floor(f.x / 3), math.floor(f.y / 3))
    end

    for i = 1, #p.scores do parts[#parts + 1] = p.scores[i].id .. '=' .. p.scores[i].caps end

    parts[#parts + 1] = FSCTF.live and 'L' or 'W'

    local sig = table.concat(parts, ',')

    if not force and sig == FSCTF.sig then return end

    FSCTF.sig = sig
    FSCTF.send('lofi_event:ctf:state', p)
end

-- ── flag actions ──────────────────────────────────────────────────────────

function FSCTF.memberOf(cid)
    local sq = cid and squadOf(cid)

    return sq and sq.members[cid] or nil, sq
end

function FSCTF.returnFlag(f, why)
    if f.carrier then
        local m = FSCTF.memberOf(f.carrier)
        if m then
            m.carrying = nil
            if m.src then TriggerClientEvent('lofi_event:ctf:carry', m.src, false) end
        end
    end

    f.carrier, f.droppedAt, f.pos = nil, nil, f.home

    if why then FSCTF.say(f.name .. ' flag returned', why) end
end

function FSCTF.drop(f, at, why)
    local m = FSCTF.memberOf(f.carrier)

    if m then
        m.carrying = nil
        if m.src then TriggerClientEvent('lofi_event:ctf:carry', m.src, false) end
    end

    f.carrier = nil
    f.pos = at or f.pos
    f.droppedAt = os.time()

    FSCTF.say(f.name .. ' flag dropped', why)
end

function FSCTF.pickup(member, squad, f)
    f.carrier = member.cid
    f.droppedAt = nil
    member.carrying = f.sid

    TriggerClientEvent('lofi_event:ctf:carry', member.src, true)
    FSCTF.say(f.name .. ' flag stolen', ('%s (%s)'):format(member.name, squad.name))
    log('ctf-steal', squad.name, member.cid, member.name, f.name .. ' flag')
end

function FSCTF.capture(member, squad, f)
    local sc = FSCTF.scores[squad.id]

    if not sc then return end

    sc.caps = sc.caps + 1
    sc.last = os.time()
    member.caps = (member.caps or 0) + 1

    FSCTF.returnFlag(f)
    FSCTF.say(squad.name .. ' captured ' .. f.name .. "'s flag", ('%s  -  %d capture(s)'):format(member.name, sc.caps))
    log('ctf-capture', squad.name, member.cid, member.name, f.name .. ' flag')
end

-- ── spawning ──────────────────────────────────────────────────────────────

---The base's spawn points: the ones listed in the config, or a ring of six around the flag.
function FSCTF.spawnsOf(base)
    if base.spawnList then return base.spawnList end

    local out = {}

    if base.spawns and #base.spawns > 0 then
        for i = 1, #base.spawns do out[i] = base.spawns[i] end
    else
        -- the base is ONE area: the flag in the middle, the squad spawns in a ring around it
        local r = FSCTF.cfg().baseRadius or 8.0

        for i = 0, 7 do
            local a = i * math.pi / 4
            out[#out + 1] = vector4(base.flag.x + math.cos(a) * r, base.flag.y + math.sin(a) * r, base.flag.z + 1.0, math.deg(a) + 180.0)
        end
    end

    base.spawnList = out

    return out
end

---Where the other squads are right now (alive, kitted, connected).
function FSCTF.enemyPositions(mySquadId)
    local out = {}

    FSCTF.each(function(m, sq)
        if sq.id ~= mySquadId and not m.ctfDown then
            local ped = GetPlayerPed(m.src)

            if ped and ped ~= 0 then out[#out + 1] = GetEntityCoords(ped) end
        end
    end)

    return out
end

---A spawn point at least `safeSpawnDistance` from every enemy; if none qualifies, the one furthest from them.
function FSCTF.pickSpawn(squad)
    local list = FSCTF.spawnsOf(squad.ctfBase)
    local enemies = FSCTF.enemyPositions(squad.id)
    local safe = FSCTF.cfg().safeSpawnDistance or 100.0
    local good, best, bestD = {}, list[1], -1.0

    for i = 1, #list do
        local p = list[i]
        local at = vector3(p.x, p.y, p.z)
        local minD = 1e9

        for j = 1, #enemies do
            local d = #(at - enemies[j])
            if d < minD then minD = d end
        end

        if minD >= safe then good[#good + 1] = p end
        if minD > bestD then best, bestD = p, minD end
    end

    if #good > 0 then return good[math.random(#good)] end

    return best
end

function FSCTF.move(member, p, msg)
    TriggerClientEvent('lofi_event:transport', member.src, { x = p.x, y = p.y, z = p.z, w = p.w or 0.0, msg = msg })
end

---Called every time the round code would have eliminated somebody. In this mode nobody is out: they respawn.
function FSCTF.onDown(member, squad)
    if not FSCTF.active or not member.src or member.ctfDown then return end

    local cfg = FSCTF.cfg()
    local delay = math.max(1, cfg.respawnDelay or 5)

    member.ctfDown = true
    member.deaths = member.deaths or 0

    -- a carried flag falls where its carrier did
    if member.carrying then
        local f = FSCTF.flags[member.carrying]
        local ped = GetPlayerPed(member.src)
        local at = (ped and ped ~= 0) and GetEntityCoords(ped) or member.ctfPos

        if f then FSCTF.drop(f, at, member.name .. ' was killed') end
        member.carrying = nil
    end

    notify(member.src, 'inform', ('Respawning at your base in %d seconds.'):format(delay), 'Steal the Flag')

    local token = FSCTF.token

    SetTimeout(delay * 1000, function()
        if token ~= FSCTF.token or not FSCTF.active or not member.src then member.ctfDown = nil return end
        if not squad.ctfBase then member.ctfDown = nil return end

        local spawn = FSCTF.pickSpawn(squad)

        TriggerClientEvent('p_ambulancejob/client/death/revive', member.src)

        -- let the revive land before the move, or the move is done to a ped that is still on the ground
        SetTimeout(1500, function()
            if token ~= FSCTF.token or not FSCTF.active or not member.src then member.ctfDown = nil return end

            FSCTF.move(member, spawn, 'Respawned at your base.')

            if cfg.resupplyOnRespawn ~= false then
                pcall(function()
                    exports.ox_inventory:ClearInventory(member.src)
                    giveLoadout(member.src)
                end)
            end

            -- stays flagged through the move so the health watcher does not read the old death twice
            SetTimeout(3000, function() member.ctfDown = nil end)
        end)
    end)
end

-- ── the loop ──────────────────────────────────────────────────────────────

function FSCTF.tick()
    local cfg = FSCTF.cfg()
    local now = os.time()
    local pickR = cfg.pickupRadius or 3.0
    local capR = cfg.captureRadius or 4.0

    -- squads that no longer exist take their flag with them
    local alive = 0

    for sid, f in pairs(FSCTF.flags) do
        local sq = Squads[sid]
        local any = sid < 0     -- the solo test flag has no squad behind it

        if sq then
            for _, m in pairs(sq.members) do if m.ready then any = true break end end
        end

        if not any then
            if f.carrier then FSCTF.returnFlag(f) end
            FSCTF.flags[sid] = nil
            FSCTF.say(f.name .. ' left the round')
        else
            alive = alive + 1
        end
    end

    if alive < 2 then return FSCTF.finish('not enough squads left') end

    FSCTF.each(function(member, squad)
        local ped = GetPlayerPed(member.src)

        if not ped or ped == 0 then return end

        local pos = GetEntityCoords(ped)

        member.ctfPos = pos

        if member.ctfDown then return end
        if not FSCTF.live then return end

        local carrying = member.carrying and FSCTF.flags[member.carrying]

        if carrying then
            local own = FSCTF.flags[squad.id]

            if own and FSCTF.near(pos, own.home, capR) then
                if cfg.needOwnFlagHome == false or (not own.carrier and not own.droppedAt) then
                    FSCTF.capture(member, squad, carrying)
                elseif now - (member.ctfHint or 0) >= 8 then
                    member.ctfHint = now
                    notify(member.src, 'error', 'Your own flag has to be at home to score. Get it back first.', 'Steal the Flag')
                end
            end
        elseif GetVehiclePedIsIn(ped, false) == 0 then
            for sid, f in pairs(FSCTF.flags) do
                if not f.carrier and FSCTF.near(pos, f.pos, pickR)
                    and not (member.noPickFlag == sid and (member.noPickUntil or 0) > now) then
                    if sid ~= squad.id then
                        FSCTF.pickup(member, squad, f)
                        break
                    elseif f.droppedAt then
                        FSCTF.returnFlag(f, member.name .. ' recovered it')
                    end
                end
            end
        end
    end)

    -- a carrier who left, or who is no longer playing, drops it where they last stood
    for _, f in pairs(FSCTF.flags) do
        if f.carrier then
            local m = FSCTF.memberOf(f.carrier)

            if not m or not m.src or not m.ready then
                FSCTF.drop(f, m and m.ctfPos or f.pos, (m and m.name or 'The carrier') .. ' disconnected')
            end
        elseif f.droppedAt and now - f.droppedAt >= (cfg.flagReturnSeconds or 30) then
            FSCTF.returnFlag(f, 'nobody picked it up')
        end
    end

    FSCTF.push(false)

    if FSCTF.live and now >= FSCTF.endsAt then FSCTF.finish('time is up') end
end

-- ── starting and finishing ────────────────────────────────────────────────

function FSCTF.start(source)
    local cfg = FSCTF.cfg()

    if not cfg.enabled then return false, 'Steal the Flag is switched off in the config.' end
    if FSCTF.active or Round.active then return false, 'A round is already running.' end

    local squads = {}

    for _, squad in pairs(Squads) do
        local here = 0
        for _, m in pairs(squad.members) do if m.src and m.ready then here = here + 1 end end
        if here > 0 then squads[#squads + 1] = squad end
    end

    local solo = false

    if #squads < 2 then
        if #squads == 1 and Round.solo then
            solo = true
        else
            return false, 'Need at least two squads with somebody kitted. To test alone, turn on solo mode (/eventsolo, or Solo in the panel) with one kitted squad.'
        end
    end

    table.sort(squads, function(x, y) return x.id < y.id end)

    -- Each squad's base is whatever the admin placed for it (panel > Steal the Flag). A squad with nothing placed
    -- draws from Config.CTF.bases, if any are listed.
    local pool = {}

    for i, b in ipairs(cfg.bases or {}) do pool[i] = b end

    for i = #pool, 2, -1 do
        local j = math.random(i)
        pool[i], pool[j] = pool[j], pool[i]
    end

    local bases, missing = {}, {}

    for i, squad in ipairs(squads) do
        local set = FSCTF.setup[squad.name]

        if set and set.flag then
            bases[i] = { name = squad.name .. ' base', flag = vector3(set.flag.x, set.flag.y, set.flag.z) }
        elseif #pool > 0 then
            bases[i] = table.remove(pool)
        else
            missing[#missing + 1] = squad.name
        end
    end

    if #missing > 0 then
        return false, ('No flag placed for: %s. Place one in /%s > Steal the Flag.'):format(table.concat(missing, ', '), Config.AdminCommand or 'eventadmin')
    end

    FSCTF.flags, FSCTF.scores, FSCTF.sig = {}, {}, ''
    FSCTF.token = FSCTF.token + 1
    FSCTF.active, FSCTF.live = true, false

    local token = FSCTF.token
    local count = math.max(0, cfg.countdown or 10)
    local used = {}

    for i, squad in ipairs(squads) do
        local base = bases[i]
        local color = Config.Colors[squad.color] or Config.Colors[1]
        local home = vector3(base.flag.x, base.flag.y, base.flag.z)

        squad.ctfBase = base
        local ctry = FSCTF.pickCountry(FSCTF.setup[squad.name] and FSCTF.setup[squad.name].country, used)

        FSCTF.flags[squad.id] = { sid = squad.id, name = squad.name, hex = color.hex, blip = color.blip,
            home = home, pos = home, base = base.name, country = ctry.id, countryLabel = ctry.label,
            model = ctry.model, carryModel = ctry.carryModel or ctry.model }
        FSCTF.scores[squad.id] = { caps = 0, last = 0 }

        local spawns = FSCTF.spawnsOf(base)
        local n = 0

        for _, member in pairs(squad.members) do
            member.eliminated, member.eliminatedAt = nil, nil
            member.kills, member.deaths, member.caps = 0, 0, 0
            member.streak, member.bestStreak, member.multi = 0, 0, 0
            member.lastKillAt, member.firstBlood = nil, nil
            member.carrying, member.ctfDown, member.ctfHint = nil, nil, nil

            if member.src and member.ready then
                n = n + 1

                local ped = GetPlayerPed(member.src)

                if ped and ped ~= 0 then
                    local at = GetEntityCoords(ped)
                    member.ctfOrigin = { x = at.x, y = at.y, z = at.z, w = GetEntityHeading(ped) }
                end

                FSCTF.move(member, spawns[((n - 1) % #spawns) + 1], ('Your base: %s. Steal their flag.'):format(base.name))
                TriggerClientEvent('lofi_event:countdown', member.src, count + 4, true)
            end
        end
    end

    -- Solo test: a made-up second team whose flag you can steal. Nobody defends it and it never steals back.
    FSCTF.solo = solo

    if solo then
        local set = FSCTF.setup.__test
        local mine = bases[1].flag
        local home = (set and set.flag) and vector3(set.flag.x, set.flag.y, set.flag.z) or vector3(mine.x + 40.0, mine.y, mine.z)
        local ctry = FSCTF.pickCountry(nil, used)

        FSCTF.flags[-1] = { sid = -1, name = 'Test Team', hex = '#8a8f98', blip = 3, home = home, pos = home, base = 'Test flag',
            country = ctry.id, countryLabel = ctry.label, model = ctry.model, carryModel = ctry.carryModel or ctry.model }
        FSCTF.scores[-1] = { caps = 0, last = 0 }
    end

    -- the old round bar (squads left) means nothing here; the CTF bar replaces it
    FSCTF.oldHud = Round.hud
    Round.hud = function() FSCTF.push(true) end
    Round.active, Round.soloRun, Round.started = true, false, os.time()
    Round.fallen, Round.firstBlood = {}, nil

    if source and source > 0 then FSCTF.watch[source] = true end

    log('ctf-start', nil, source and cidOf(source) or nil, source and nameOf(getPlayer(source)) or nil,
        ('%d squads'):format(#squads))

    FSCTF.say('Steal the Flag', ('%d squads  -  %d minutes'):format(#squads, math.floor((cfg.duration or 900) / 60)))
    FSCTF.push(true)

    -- 4 s for the fade and the move, then the shared countdown
    SetTimeout((count + 4) * 1000, function()
        if token ~= FSCTF.token or not FSCTF.active then return end

        FSCTF.live = true
        FSCTF.endsAt = os.time() + (cfg.duration or 900)
        Round.started = os.time()

        FSCTF.say('GO', 'Steal their flag. Bring it home.')
        FSCTF.push(true)
    end)

    CreateThread(function()
        while token == FSCTF.token and FSCTF.active do
            local ok, err = pcall(FSCTF.tick)

            if not ok then print(('[%s] ctf tick failed: %s'):format(RESOURCE, tostring(err))) end

            Wait(500)
        end
    end)

    return true, ('Steal the Flag started with %d squads.'):format(#squads)
end

function FSCTF.finish(reason)
    if not FSCTF.active then return end

    local cfg = FSCTF.cfg()
    local order = {}

    for sid, f in pairs(FSCTF.flags) do
        local sc = FSCTF.scores[sid] or { caps = 0, last = 0 }
        if f.carrier then FSCTF.returnFlag(f) end
        order[#order + 1] = { id = sid, name = f.name, caps = sc.caps, last = sc.last }
    end

    -- most captures; on a tie, whoever got there first
    table.sort(order, function(a, b)
        if a.caps ~= b.caps then return a.caps > b.caps end
        if a.last ~= b.last then
            if a.last == 0 then return false end
            if b.last == 0 then return true end
            return a.last < b.last
        end
        return a.name < b.name
    end)

    local top = order[1]
    local draw = (not top) or top.caps == 0

    FSCTF.active, FSCTF.live, FSCTF.solo = false, false, false
    FSCTF.token = FSCTF.token + 1

    Round.active, Round.started = false, nil
    if FSCTF.oldHud then Round.hud = FSCTF.oldHud; FSCTF.oldHud = nil end

    -- final scoreboard stays up for a while
    local p = FSCTF.payload(true)
    p.active, p.winner = false, (not draw) and top.name or nil
    FSCTF.send('lofi_event:ctf:state', p)

    if draw then
        FSCTF.say('Steal the Flag is over', 'Nobody captured a flag: draw')
    else
        FSCTF.say(top.name .. ' win Steal the Flag', ('%d capture(s)  -  %s'):format(top.caps, reason or ''))
    end

    log('ctf-end', top and top.name or nil, nil, nil, ('%s | %s'):format(reason or '', draw and 'draw' or (top.name .. ' ' .. top.caps)))

    FSCTF.each(function(member)
        member.carrying, member.ctfDown = nil, nil

        TriggerClientEvent('lofi_event:ctf:carry', member.src, false)
        TriggerClientEvent('p_ambulancejob/client/death/revive', member.src)

        if cfg.returnOnEnd ~= false and member.ctfOrigin then
            local o = member.ctfOrigin
            SetTimeout(1500, function()
                if member.src then FSCTF.move(member, o, 'The round is over. Back where you were.') end
            end)
        end

        member.ctfOrigin = nil
    end)

    for _, squad in pairs(Squads) do squad.ctfBase = nil end

    FSCTF.flags, FSCTF.scores = {}, {}
end

-- ── commands ──────────────────────────────────────────────────────────────

if Config.CTF and Config.CTF.enabled then
    addAdminCommand(Config.CTF.command or 'ctfstart', {
        help = 'Start Steal the Flag with the squads that are kitted',
    }, function(source)
        local ok, msg = FSCTF.start(source)
        notify(source, ok and 'success' or 'error', msg, 'Steal the Flag')
    end)

    addAdminCommand(Config.CTF.stopCommand or 'ctfstop', {
        help = 'Stop Steal the Flag now and score what is on the board',
    }, function(source)
        if not FSCTF.active then return notify(source, 'error', 'Steal the Flag is not running.', 'Steal the Flag') end
        FSCTF.finish('stopped by an admin')
    end)

    addAdminCommand(Config.CTF.spotCommand or 'ctfspot', {
        help = 'Print your position as a Config.CTF.bases entry to paste into config.lua',
    }, function(source)
        local ped = GetPlayerPed(source)
        if not ped or ped == 0 then return end

        local at = GetEntityCoords(ped)
        local line = ("{ name = 'Spot', flag = vector3(%.2f, %.2f, %.2f) },"):format(at.x, at.y, at.z - 1.0)

        print(('[%s] base spot: %s'):format(RESOURCE, line))
        notify(source, 'inform', 'Printed in the server console: ' .. line, 'Steal the Flag')
    end)
end

AddEventHandler('onResourceStop', function(resource)
    if resource ~= RESOURCE or not FSCTF.active then return end

    FSCTF.token = FSCTF.token + 1
    FSCTF.send('lofi_event:ctf:state', { active = false, final = false, flags = {}, scores = {} })
    FSCTF.send('lofi_event:ctf:carry', false)
end)

-- ── Steal the Flag: admin panel (/eventadmin > Steal the Flag) ───────────────
-- The admin walks to a spot and presses a button; the server reads the admin's own position, so nothing a client
-- sends can place a flag somewhere it was not standing. Placements are stored by squad name in ctf_setup.json.

function FSCTF.adminPos(src)
    local ped = GetPlayerPed(src)

    if not ped or ped == 0 then return nil end

    local at = GetEntityCoords(ped)

    return { x = at.x, y = at.y, z = at.z - 1.0, w = GetEntityHeading(ped) }
end

function FSCTF.squadByID(id)
    return Squads[tonumber(id) or 0]
end

function FSCTF.entry(squad)
    local e = FSCTF.setup[squad.name]

    if not e then e = { spawns = {} }; FSCTF.setup[squad.name] = e end
    e.spawns = e.spawns or {}

    return e
end

---Shows the placed flags on the admin's own screen and map, outside a round.
function FSCTF.preview(src, on)
    if FSCTF.active then return end

    if not on then
        TriggerClientEvent('lofi_event:ctf:state', src, { active = false, flags = {}, scores = {} })
        return
    end

    local flags = {}

    for _, squad in pairs(Squads) do
        local e = FSCTF.setup[squad.name]

        if e and e.flag then
            local c = Config.Colors[squad.color] or Config.Colors[1]
            local ctry = FSCTF.countryById(e.country) or FSCTF.countries()[1] or {}
            flags[#flags + 1] = { id = squad.id, name = squad.name, hex = c.hex, blip = c.blip, state = 'home',
                model = ctry.model, country = ctry.label,
                x = e.flag.x, y = e.flag.y, z = e.flag.z, hx = e.flag.x, hy = e.flag.y, hz = e.flag.z }
        end
    end

    TriggerClientEvent('lofi_event:ctf:state', src, { active = true, preview = true, live = false, left = 0, flags = flags, scores = {} })
end

function FSCTF.view()
    local squads = {}

    for _, squad in pairs(Squads) do
        local e = FSCTF.setup[squad.name]
        local sc = FSCTF.scores[squad.id]
        local c = Config.Colors[squad.color] or Config.Colors[1]
        local f = FSCTF.flags[squad.id]

        squads[#squads + 1] = {
            id = squad.id, name = squad.name, hex = c.hex,
            flag = e and e.flag or nil,
            country = e and e.country or nil,
            caps = sc and sc.caps or 0,
            state = f and (f.carrier and 'carried' or f.droppedAt and 'dropped' or 'home') or nil,
        }
    end

    table.sort(squads, function(a, b) return a.name < b.name end)

    local cfg = FSCTF.cfg()

    return {
        enabled = cfg.enabled and true or false,
        active = FSCTF.active, live = FSCTF.live,
        left = FSCTF.live and math.max(0, FSCTF.endsAt - os.time()) or 0,
        squads = squads,
        solo = Round.solo and true or false,
        testPlaced = FSCTF.setup.__test and FSCTF.setup.__test.flag and true or false,
        countries = (function()
            local out = {}
            for _, ctry in ipairs(FSCTF.countries()) do out[#out + 1] = { id = ctry.id, label = ctry.label } end
            return out
        end)(),
        opts = {
            duration = math.floor((cfg.duration or 900) / 60),
            countdown = cfg.countdown or 10,
            respawnDelay = cfg.respawnDelay or 5,
            safeSpawnDistance = cfg.safeSpawnDistance or 100,
            flagReturnSeconds = cfg.flagReturnSeconds or 30,
            pickupRadius = cfg.pickupRadius or 3.0,
            captureRadius = cfg.captureRadius or 4.0,
            baseRadius = cfg.baseRadius or 8.0,
        },
    }
end

---nil when allowed, otherwise the reply to send back.
function FSCTF.guard(source)
    if not isAdmin(source) then return { ok = false, message = 'Not allowed.' } end
    if not FSCTF.cfg().enabled then return { ok = false, message = 'Steal the Flag is switched off in the config.' } end
end

---Shared shape of the four placement callbacks: admin, round not running, squad exists.
function FSCTF.edit(source, id, fn)
    local deny = FSCTF.guard(source)
    if deny then return deny end
    if FSCTF.active then return { ok = false, message = 'Wait for the round to end.' } end

    local squad = FSCTF.squadByID(id)
    if not squad then return { ok = false, message = 'No such squad.' } end

    return fn(squad)
end

lib.callback.register('lofi_event:admin:ctfSetFlag', function(source, id)
    return FSCTF.edit(source, id, function(squad)
        local at = FSCTF.adminPos(source)
        if not at then return { ok = false, message = 'Could not read your position.' } end

        FSCTF.entry(squad).flag = { x = at.x, y = at.y, z = at.z }
        FSCTF.save()
        FSCTF.preview(source, true)

        return { ok = true, message = ('%s flag placed here.'):format(squad.name) }
    end)
end)

lib.callback.register('lofi_event:admin:ctfClear', function(source, id)
    return FSCTF.edit(source, id, function(squad)
        FSCTF.setup[squad.name] = nil
        FSCTF.save()
        FSCTF.preview(source, true)

        return { ok = true, message = squad.name .. ': flag and spawn points removed.' }
    end)
end)

lib.callback.register('lofi_event:admin:ctfGoto', function(source, id)
    local deny = FSCTF.guard(source)
    if deny then return deny end

    local squad = FSCTF.squadByID(id)
    local e = squad and FSCTF.setup[squad.name]

    if not e or not e.flag then return { ok = false, message = 'No flag placed for that squad yet.' } end

    TriggerClientEvent('lofi_event:transport', source, { x = e.flag.x, y = e.flag.y, z = e.flag.z + 1.0, w = 0.0, msg = squad.name .. ' flag.' })

    return { ok = true, message = 'Going there.' }
end)

lib.callback.register('lofi_event:admin:ctfPreview', function(source, on)
    local deny = FSCTF.guard(source)
    if deny then return deny end

    FSCTF.preview(source, on and true or false)

    return { ok = true, message = on and 'Showing the placed flags.' or 'Preview hidden.' }
end)

lib.callback.register('lofi_event:admin:ctfOptions', function(source, o)
    local deny = FSCTF.guard(source)
    if deny then return deny end
    if type(o) ~= 'table' then return { ok = false, message = 'Bad request.' } end

    local function num(v, lo, hi)
        v = tonumber(v)
        if not v or v ~= v then return nil end
        return math.max(lo, math.min(hi, v))
    end

    local d = num(o.duration, 1, 180)
    local c = num(o.countdown, 0, 60)
    local r = num(o.respawnDelay, 1, 60)
    local s = num(o.safeSpawnDistance, 0, 1000)
    local f = num(o.flagReturnSeconds, 5, 600)
    local pr = num(o.pickupRadius, 1, 15)
    local cr = num(o.captureRadius, 1, 20)
    local br = num(o.baseRadius, 3, 40)

    if d then FSCTF.opts.duration = math.floor(d * 60) end
    if c then FSCTF.opts.countdown = math.floor(c) end
    if r then FSCTF.opts.respawnDelay = math.floor(r) end
    if s then FSCTF.opts.safeSpawnDistance = s end
    if f then FSCTF.opts.flagReturnSeconds = math.floor(f) end
    if pr then FSCTF.opts.pickupRadius = pr end
    if cr then FSCTF.opts.captureRadius = cr end
    if br then FSCTF.opts.baseRadius = br end

    FSCTF.save()

    return { ok = true, message = 'Steal the Flag settings saved.' }
end)

lib.callback.register('lofi_event:admin:ctfStart', function(source)
    local deny = FSCTF.guard(source)
    if deny then return deny end

    local ok, msg = FSCTF.start(source)

    return { ok = ok, message = msg }
end)

lib.callback.register('lofi_event:admin:ctfStop', function(source)
    local deny = FSCTF.guard(source)
    if deny then return deny end
    if not FSCTF.active then return { ok = false, message = 'Steal the Flag is not running.' } end

    FSCTF.finish('stopped by an admin')

    return { ok = true, message = 'Stopped.' }
end)

-- ── Steal the Flag: country, solo test flag, dropping the flag ───────────────

lib.callback.register('lofi_event:admin:ctfSetCountry', function(source, id, country)
    return FSCTF.edit(source, id, function(squad)
        local ctry = FSCTF.countryById(country)

        if not ctry then return { ok = false, message = 'Unknown flag.' } end

        FSCTF.entry(squad).country = ctry.id
        FSCTF.save()
        FSCTF.preview(source, true)

        return { ok = true, message = ('%s now carries the %s flag.'):format(squad.name, ctry.label) }
    end)
end)

---Where the made-up enemy flag stands in a solo test.
lib.callback.register('lofi_event:admin:ctfSetTest', function(source)
    local deny = FSCTF.guard(source)
    if deny then return deny end
    if FSCTF.active then return { ok = false, message = 'Wait for the round to end.' } end

    local at = FSCTF.adminPos(source)
    if not at then return { ok = false, message = 'Could not read your position.' } end

    FSCTF.setup.__test = { flag = { x = at.x, y = at.y, z = at.z } }
    FSCTF.save()

    return { ok = true, message = 'Solo test flag placed here.' }
end)

---Same switch as /eventsolo.
lib.callback.register('lofi_event:admin:ctfSolo', function(source)
    local deny = FSCTF.guard(source)
    if deny then return deny end

    Round.solo = not Round.solo

    return { ok = true, message = Round.solo and 'Solo test mode ON: one squad can start, against a test flag.' or 'Solo test mode OFF.' }
end)

---A carrier lets go of the flag where they stand.
RegisterNetEvent('lofi_event:ctf:dropReq', function()
    local src = source

    if not FSCTF.active or not FSCTF.live then return end

    local cid = cidOf(src)
    local member, squad = FSCTF.memberOf(cid)

    if not member or not member.ready or not member.carrying or member.ctfDown then return end

    local f = FSCTF.flags[member.carrying]
    local ped = GetPlayerPed(src)

    if not f or not ped or ped == 0 then return end

    local sid = member.carrying

    FSCTF.drop(f, GetEntityCoords(ped), member.name .. ' dropped it')

    member.noPickFlag = sid
    member.noPickUntil = os.time() + (FSCTF.cfg().pickupImmunity or 5)
end)
