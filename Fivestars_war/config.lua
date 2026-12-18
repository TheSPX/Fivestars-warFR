-- ═══════════════════════════════════════════════════════════════════════════
--  lofi_event — config
--
--  How it works:
--    1. A player runs /event and creates a squad. Whatever the LEADER is
--       wearing at that moment becomes the squad's outfit.
--    2. JOINING IS THE WHOLE THING. The moment somebody joins — or creates —
--       they put the outfit on, their inventory is stored in the database,
--       emptied, and refilled with the loadout below. There is no ready step
--       and no deploy step, because a member sitting in a squad holding their
--       own guns is exactly the loophole this resource exists to close.
--    3. Leaving gives them their real inventory back — but not instantly, and
--       not while they are being shot at. See Config.Leave.
--
--  The loadout is not a choice. It is set here and nowhere else, so every
--  squad on the server fights with exactly the same kit.
-- ═══════════════════════════════════════════════════════════════════════════

Config = {}

-- ── Commands & access ─────────────────────────────────────────────────────

Config.Command       = 'event'        -- the squad menu, for everyone
Config.AdminCommand  = 'eventadmin'   -- event control panel, admins only
Config.OutfitCommand = 'eventoutfit'  -- manage the fallback uniform library

-- Everyone. Opens the panel on its Settings tab. `false` removes the command;
-- the tab is still reachable from /event.
Config.SettingsCommand = 'eventsettings'

-- true  = /event opens the NUI panel (squads, your squad, settings)
-- false = /event opens the original ox_lib menus, which are still in the file
--
-- The escape hatch. If the panel misbehaves mid-event, flip this and the old
-- menu answers /event again — nothing else changes and nothing else restarts.
-- /eventadmin is unaffected either way: admin has NOT moved into the panel yet.
Config.HubMenu = true

-- Admin command that fills the panel with fake squads and a fake roster, so
-- both tabs can be looked at without four other people online. `false` removes
-- it.
--
-- It is a DRAW-ONLY mode: while it is on, the panel is fed invented state and
-- every button is refused locally, so nothing can reach the server by accident
-- while you are clicking around a squad that does not exist.
Config.MockCommand = 'eventmock'

-- Admin command that stands up fake squads of fake members and then plays a
-- round out against them, one elimination at a time.
--
-- Unlike /eventmock this is NOT a drawing. The squads are real entries in the
-- real squad table and the real round code runs on them: real eliminations,
-- real squad-falls, real announcements, real results. It exists because a
-- last-squad-standing round cannot otherwise be tested by one person.
--
-- The fake members have no player behind them, so nothing is ever sent to
-- them; they are only there to be knocked over.
Config.SimCommand = 'eventsim'

-- SOLO TEST MODE. A round normally needs two squads and ends when one is left. With this on you can start a round
-- alone (one squad, even one player): it never ends by itself, and an admin stops it with the Stop button. Toggle it
-- in game with the command below; the value here is only what it starts as after a restart.
Config.SoloCommand = 'eventsolo'

-- In-round HUD extras (display only).
-- Seasonal look for the event panel: falling snow, snow on the panel and tab bar, string lights, a Santa
-- hat on the logo. Panel only, never the in-round HUD, and it costs nothing while the panel is shut (the
-- snow animation only runs while the panel is open). false = off.
Config.Christmas  = true

-- ── Supply drops ──────────────────────────────────────────────────────────
--
--  An admin opens /eventadmin -> Zone -> Supply drop, clicks a spot on the map of the arena, lists the items
--  (any ox_inventory item + count) and calls it. A crate with a parachute then falls from the sky onto that
--  spot; every player in the event is told where and when, and anyone in the event who reaches it can open
--  it. One drop at a time. Everything is decided on the server; the crate itself is drawn by each client as a
--  local prop only while the player is near it, so it costs nothing when nobody is close.
Config.Drops = {
    enabled = true,

    fallSeconds = 25,        -- from the sky to the ground
    height = 220.0,          -- metres above the ground it starts falling from
    lifetimeSeconds = 600,   -- after it lands the crate stays this long, then it is removed (items too)
    openRadius = 3.0,        -- metres: how close a player must stand to open it
    blipRadius = 70.0,       -- the circle players see on their map

    maxItems = 12,           -- rows an admin may add to one drop
    maxCount = 2000,         -- per row
    slots = 40,
    maxWeight = 400000,      -- grams

    crateModel = 'prop_drop_armscrate_01',
    chuteModel = 'p_cargo_chute_s',
}

Config.RoundHud   = true                                  -- top-centre bar: squads left + round time
Config.Nameplates = { enabled = true, distance = 60.0 }  -- teammate name, health and armour over their heads
Config.SoloDefault = false
Config.SimInterval = 4      -- seconds between simulated eliminations

-- The ace that counts as an event admin. REQUIRED, for everybody, always.
--
-- 'god' = qbcore god, and nothing below it. server.cfg line 104 is
-- `add_ace qbcore.god god allow`, so this is a real ace OBJECT and the check
-- behaves: a player who is not a god is denied, and if that ace line is ever
-- deleted the check denies rather than opening up.
--
-- WAS 'group.admin' until 2026-10-24, and that was broken in the worst
-- direction. group.admin is only ever a PRINCIPAL on this server
-- (`add_principal qbcore.god group.admin`), never an ace object, and FiveM
-- allows an UNDEFINED ace object by default -- so IsPlayerAceAllowed(src,
-- 'group.admin') returned TRUE FOR EVERY PLAYER. The licence list below was
-- added on 2026-10-11 to work around exactly that; the gate itself is fixed now.
--
-- Does NOT accept qbcore.admin or qbcore.mod: server.cfg's inheritance runs
-- god -> admin -> mod (lines 109-110), so a god holds `admin` but an admin never
-- holds `god`. Gods promoted from the DB pass too -- lofi_adminperms maps
-- admin_group owner/head_administrator/developer onto god.
Config.AdminPermission = 'admin'  -- this box: group.admin holds the 'admin' ace

-- Who actually gets /eventadmin and the admin panel.
--
-- ROCKSTAR LICENCES, not citizenids or names. A licence is the PERSON: it
-- follows them onto every character they own, and it does not change when they
-- reroll. A name can be worn by anybody and a citizenid is one character out
-- of several.
--
-- With or without the `license:` prefix — both are accepted, and case does not
-- matter.
--
-- While this list is EMPTY, Config.AdminPermission above decides, exactly as
-- before. Put anything in it and it becomes the only thing that decides —
-- group.admin no longer opens the panel, which is what makes it a lock rather
-- than another way in.
--
-- Run /eventid in game to read your own licence, and paste it here.
-- LOCKED 2026-10-11. This list is now the ONLY way in, because the ACE fallback
-- was proved open to everyone: Config.AdminPermission ('group.admin') is handed to
-- IsPlayerAceAllowed as an ace OBJECT, but server.cfg only ever uses group.admin as a
-- PRINCIPAL (`add_principal qbcore.god group.admin` / `add_ace group.admin <obj> allow`).
-- The object is undefined, FiveM allows an undefined object by default, so isAdmin()
-- returned true for every player. Proven live on 2026-10-11: `yard robinson` and
-- `COLMEN LMARNISSSI`, both admin_group NULL, each ran the admin-only `bring`.
-- With the list filled and AdminAceFallback = false, isAdmin returns BEFORE it ever
-- reaches IsPlayerAceAllowed, so the ACL bug cannot be reached at all.
-- Add more with /eventid (prints the player's licence to the server console).
-- EMPTIED 2026-10-24 (user request: "only the qbgod admin can do it"). The gate
-- is now Config.AdminPermission = 'god' on its own, which is a real ace and
-- cannot fail open the way 'group.admin' did -- so the list is no longer needed
-- to hold the door shut, and keeping it filled would mean a NEWLY promoted god
-- is refused with no message at all (refusals are silent now), which is a
-- miserable thing to debug.
--
-- Both names that were here are qbcore.god in server.cfg already, so neither
-- lost anything: HARDVIBZ is line 144 and lofi/3ayel is line 133. Paste them
-- back only if you want to narrow the panel to SOME gods -- filled, the rule
-- becomes god AND on this list.
--   'license:a1c7cb21bc17435c7426f2e852fdbabf1a2c5593',   -- HARDVIBZ / Mark Geragos (runs the event)
--   'license:02fa48057f6b7394b8824fd2596a70e78cb6ec0f',   -- lofi / 3ayel (owner-dev, server.cfg god)
Config.AdminLicenses = {}

-- DEAD since 2026-10-24 and read by nothing. It used to let the ACE in as a
-- fallback when the licence list was filled; the ace is now the hard floor
-- instead of a fallback, so there is nothing left for it to switch. Kept only so
-- an old copy of this file does not read as if a setting went missing.
Config.AdminAceFallback = false

-- Who may CREATE a squad. false = anybody with the command. Set to an ace
-- string ('group.admin', 'event.host', …) to make squads an admin-run thing
-- while /event stays open to everyone for joining.
Config.CreatePermission = false

-- ── Squad shape ───────────────────────────────────────────────────────────

-- How far the invite list looks for people to offer. Measured on the SERVER
-- from the leader's ped, so it cannot be stretched by a modified client.
Config.InviteRange = 25.0

-- How long an invite waits on the Squads tab before it lapses. An invite is a
-- card, not a popup, so it outlives the fight it arrived in — but not the
-- event it was for.
Config.InviteTimeout = 120

-- The whole roster, LEADER INCLUDED — they occupy a slot like anybody else, so
-- 10 is ten players in the squad, not ten plus a leader.
Config.MaxSquadSize  = 10   -- hard ceiling; a leader may pick anything up to this
Config.MaxSquads     = 20   -- live squads at once, 0 = unlimited
Config.NameMaxLength = 24

-- Seconds a player must wait after leaving/being kicked before joining again.
-- Stops squad-hopping. 0 = no cooldown.
Config.Cooldown = 30

-- A member who disconnects keeps their seat for this long, so a crash is not an
-- eviction. After it expires they are dropped and their gear is returned the
-- next time they log in. 0 = drop immediately on disconnect.
Config.RejoinGrace = 600   -- 10 minutes

-- How many times ONE member may use that grace in a single squad. The seat is
-- held for the first N disconnects; the one after that drops them on the spot.
--
-- This exists because a generous grace is otherwise a combat-log button: you are
-- losing the fight, you pull the plug, and you keep your seat AND your loadout
-- until you feel like coming back. Config.Leave.combatLock stops you walking out
-- through the menu mid-fight — this is what stops you doing it with ALT+F4.
--
-- Nothing is lost when it runs out: they are simply out of the squad, and their
-- real inventory is handed back the next time they log in, exactly like anybody
-- whose grace expired. Counted per squad, so joining a new one starts fresh.
--
-- 0 = unlimited reconnects (the old behaviour).
Config.RejoinLimit = 2

-- Where a player may be standing when they create or join.
-- Each `true` is a state that BLOCKS the action.
Config.Block = {
    dead      = true,   -- downed or dead
    cuffed    = true,   -- handcuffed
    inVehicle = false,  -- sitting in a vehicle
}

-- ── The loadout ───────────────────────────────────────────────────────────
--
--  Handed out the moment a member joins. `name` is an ox_inventory item
--  name (weapons are UPPERCASE) and `metadata` is passed straight through.
--
--  Weapon metadata worth knowing:
--    ammo = 12          the magazine the weapon spawns with
--    registered = false no serial, no owner name — an event gun leaves no trail
--    durability = 100   condition, defaults to the item's own setting
--
--  Checked at boot: every item must exist and every weapon must be handed its
--  own ammo type. Anything wrong prints to the console with the fix, so a typo
--  never turns into "the gun does not reload".

Config.Loadouts = {

    ['standard'] = {
        label = 'Standard',
        items = {
            { name = 'WEAPON_PISTOL_MK2', count = 1,    metadata = { ammo = 12, registered = false } },

            -- NOTE — you asked for `ammo-9`. On this server WEAPON_PISTOL_MK2
            -- is set to `ammoname = 'ammo-9m'` (9mm MK2) in ox_inventory's
            -- weapons.lua, so `ammo-9` sits in the inventory and the gun never
            -- reloads off it. `ammo-9m` is the round it actually chambers.
            -- Swap the two lines if you want the base 9mm instead — but then
            -- also swap the weapon to WEAPON_PISTOL, which does take `ammo-9`.
            { name = 'ammo-9m',           count = 4000 },
         -- { name = 'ammo-9',            count = 2000 },

            { name = 'oxy',               count = 30 },
            { name = 'armor',            count = 20 },
            { name = 'radio',            count = 1 },
            { name = 'sandwich',            count = 50 },
            { name = 'water',          count = 50 },

        },

        -- Ped state applied the moment they are kitted. false = leave alone.
        --
        -- BOTH ARE OFF ON PURPOSE. Setting these makes the client call
        -- SetEntityHealth / SetPedArmour on itself, and the live server runs
        -- WaveShield (server.cfg line 174), which treats an unexplained
        -- client-side health increase as a god-mode hack. Turning `health` on
        -- would hand every player who readies up a ban for using the script.
        --
        -- Nothing is really lost: the loadout carries 20 vests that players
        -- apply themselves through ox_inventory, which is a normal item use and
        -- draws no attention. Only turn these on for a server with no
        -- anticheat, or after whitelisting this resource in WaveShield.
        health = false,   -- 100–200 (200 = full)
        armour = false,   -- 0–100, the worn vest
    },

    -- Define as many as you like. Only the one named by Config.Loadout is ever
    -- used — switching events is a one-line edit, not an in-game menu.
    ['pistols'] = {
        label = 'Pistols Only',
        items = {
            { name = 'WEAPON_PISTOL_MK2', count = 1,   metadata = { ammo = 12, registered = false } },
            { name = 'ammo-9m',           count = 250 },
            { name = 'oxy',           count = 10 },
        },
        health = false,   -- see the note above — WaveShield
        armour = false,
    },
}

-- The active loadout. Nobody in game can change this.
Config.Loadout = 'standard'

-- ── Gunsmith (pistol attachments, Call of Duty "Pick 10" style) ───────────
--
--  Joining a squad issues the whole loadout EXCEPT the pistol. The player opens
--  the Gunsmith tab of the panel, builds the pistol (drag attachments onto the
--  weapon), and presses Equip: only then is the pistol handed over, with the
--  build fitted. Until then they carry everything else but no gun.
--
--  Every attachment costs points; a build may not cost more than `budget`.
--  One attachment per slot. While no round is running they can come back and
--  re-equip a different build. Builds live in memory only and start empty on
--  every join: restarting the resource clears them too.
--
--  Everything is decided on the SERVER. The client only sends which item it
--  wants per slot, and anything not listed below is refused. The pistol is
--  handed out through ox_inventory (metadata.components), never with a client
--  native, so WaveShield sees a normal inventory change.
--
--  `item` is an ox_inventory component item (data/weapons.lua, Components); only
--  items that fit the Pistol MK2 are listed. `img` is a file in
--  ox_inventory/web/images (shown in the menu); `swatch` is a colour used when
--  there is no picture (camos). Costs are yours to tune.
Config.Gunsmith = {
    enabled = true,
    weapon = 'WEAPON_PISTOL_MK2',
    budget = 10,
    chooseFirst = true,       -- the pistol is NOT in the kit: it is issued when the player presses Equip
    lockDuringRound = true,   -- once equipped, no rebuilding while a round is running

    slots = {
        { key = 'muzzle', label = 'Muzzle', options = {
            { item = 'at_suppressor_light', label = 'Suppressor',   cost = 4, img = 'at_suppressor.png',      desc = 'Quieter shots' },
            { item = 'at_compensator',      label = 'Compensator',  cost = 2, img = 'at_muzzle_slanted.png',  desc = 'Less recoil' },
        } },
        { key = 'sight', label = 'Optic', options = {
            { item = 'at_scope_holo',       label = 'Holo Sight',   cost = 3, img = 'at_scope_holo.png',      desc = 'Clear red-dot sight' },
        } },
        { key = 'under', label = 'Rail', options = {
            { item = 'at_flashlight',       label = 'Flashlight',   cost = 2, img = 'at_flashlight.png',      desc = 'Light up dark rooms' },
        } },
        { key = 'mag', label = 'Magazine', options = {
            { item = 'at_clip_extended_pistol', label = 'Extended Mag', cost = 3, img = 'at_clip_extended.png', desc = 'More rounds before reloading' },
        } },
        { key = 'camo', label = 'Camo', options = {
            { item = 'at_skin_camo',        label = 'Camo',        cost = 0, swatch = '#6f7b4a', desc = 'Cosmetic' },
            { item = 'at_skin_woodland',    label = 'Woodland',    cost = 0, swatch = '#4f6b3a', desc = 'Cosmetic' },
            { item = 'at_skin_skull',       label = 'Skull',       cost = 0, swatch = '#d9d4cc', desc = 'Cosmetic' },
            { item = 'at_skin_leopard',     label = 'Leopard',     cost = 0, swatch = '#c48a3a', desc = 'Cosmetic' },
            { item = 'at_skin_geometric',   label = 'Geometric',   cost = 0, swatch = '#5a7bd6', desc = 'Cosmetic' },
        } },
    },
}

-- ── When the kit is handed out ────────────────────────────────────────────
--
--  true  = joining IS the kit. Store, wipe, hand out the loadout, all in the
--          one action. Nobody is ever sitting in a squad holding their own
--          guns, so there is no moment to exploit.  (recommended)
--  false = the old two-step: join, then press "Ready up" when you are ready.
--
--  With this on, the loadout and the "your gear is stored" promise are shown in
--  a confirm box BEFORE the join is sent, so nobody is still wiped without
--  seeing it first — the prompt just moved one step earlier.
Config.KitOnJoin = true

-- Whether a member may hand the kit back and sit in the squad in their own
-- clothes and their own gear.
--
-- OFF, because "stand down" is the abuse in a nicer hat: take a beating in the
-- pistol fight, stand down, get your rifle back, keep shooting. The only way
-- out of a squad is to leave it, which costs you Config.Leave.returnDelay.
Config.AllowStandDown = false

-- Empty the member's inventory before handing out the loadout. Turning this off
-- makes the kit purely additive — which also means people fight with their own
-- guns. Leave it on.
Config.WipeInventory = true

-- Items that survive the wipe. ox_inventory item names. Everything else, cash
-- included, goes.
--
-- These four are here because on this server they are all real ox_inventory
-- items: with an empty list a squad has no phone, no radio and no ID for the
-- whole event, which breaks 911, squad comms and every PD interaction. They are
-- sealed by the lockdown like everything else, so keeping them hands nobody an
-- advantage.
Config.KeepItems = { 'phone', 'radio', 'id_card', 'driver_license' }

-- Take anybody who joins the event OFF DUTY, whatever their job.
--
-- An on-duty officer in a deathmatch is a problem for everybody: they are
-- still on the dispatch list, still on the police blips, still expected to
-- answer calls they cannot answer. An on-duty EMS is worse — they can revive
-- somebody the round has already eliminated, which is the one thing the round
-- rule exists to prevent.
--
-- They are NOT put back on duty when they leave. Going on duty is a deliberate
-- act, and quietly making somebody a working officer again — wherever the
-- event happened to leave them — is not a favour.
Config.OffDutyOnJoin = true

-- ── The vault ─────────────────────────────────────────────────────────────
--
--  The safety net: the wiped inventory is written to the database BEFORE
--  anything is deleted, and handed back when the member leaves or the squad
--  ends. If the vault write fails, that member is NOT wiped — and with
--  Config.KitOnJoin on, they are not joined either.
--
--  Turning this off makes /event destroy inventories permanently. Don't.
Config.Vault = {
    enabled        = true,
    restoreOnLeave = true,   -- leave / kicked / stood down -> gear comes back
    restoreOnEnd   = true,   -- squad ends -> gear comes back
}

-- ── Leaving: the anti-abuse rules ─────────────────────────────────────────
--
--  The hole these close:
--
--      You are in the pistol fight and losing it. You open /event, leave the
--      squad, your real inventory is handed straight back, and two seconds
--      later you are standing in the same firefight with your own rifle. Or
--      the LEADER does it for everybody at once by ending the squad.
--
--  Two rules, and they only bite on a PLAYER-initiated exit — leave, kick,
--  stand down, and the leader ending their own squad. Admin actions in
--  /eventadmin are always immediate, because an admin cleaning up a mess must
--  never have to wait.
--
--  1. COMBAT LOCK. You cannot leave for this many seconds after being in a
--     fight. Two signals feed it, and only one of them is trusted:
--       · the server watches the health it already reads off your ped every
--         1.5s for the roster, and stamps you the moment it drops. A modified
--         client cannot touch this.
--       · your own client also reports "I am shooting at people", which catches
--         the aggressor who has not been hit yet. This one is only ever
--         additive — a client that lies about it still cannot clear the stamp
--         the server made.
--     0 = leave whenever you like.
--
--  2. RETURN DELAY. Leaving empties you immediately — the event kit is gone AND
--     your own gear is still held — and hands your inventory back this many
--     seconds later. So there is never an instant where leaving upgrades your
--     weapon, and walking out of a fight costs you the fight either way.
--     Disconnecting during the wait does not skip it: the vault row is still
--     the receipt and it is returned on your next login.
--     0 = hand it back the moment they leave (the old behaviour).
Config.Leave = {
    combatLock  = 30,
    returnDelay = 60,
}

-- While kitted out, the member's carry limits are raised to these so the
-- loadout always fits, then put back to the server's own `inventory:weight` /
-- `inventory:slots` the moment they leave. false = leave them alone.
--
-- These are set rather than left false ON PURPOSE. Weighed against this
-- server's own items.lua, the standard loadout is 165 kg across 7 slots:
--
--   20 armor       @ 5000 g  = 100,000    (the bulk of it)
--   4000 ammo-9m   @    7 g  =  28,000
--   50 water       @  500 g  =  25,000
--   50 sandwich    @  200 g  =  10,000
--   1 PISTOL_MK2   @ 1000 g  =   1,000
--   1 radio        @ 1000 g  =   1,000
--   30 oxy         @    0 g  =       0
--
-- plus ~1.2 kg of Config.KeepItems (phone + their own radio) that survive the
-- wipe and are already sitting there when the kit lands.
--
-- This server runs `setr inventory:weight 100000` — which the loadout does NOT
-- fit inside — and ox_inventory's own default is 30000. Pinning it here makes
-- the loadout fit regardless of what the host server is configured for, and the
-- lockdown means the extra capacity cannot be used to haul anything: nothing
-- can enter or leave a kitted inventory anyway.
--
-- 200000 rather than a snug 170000 so that adding a consumable to the loadout
-- later does not silently push the LAST item in the list back over the edge —
-- ox_inventory refuses the whole AddItem, so an overweight loadout does not
-- fail loudly, it just hands out everything except the tail of the list.
Config.EventWeight = 200000  -- grams, while kitted
Config.EventSlots  = 60      -- slots, while kitted

-- ── The squad outfit ──────────────────────────────────────────────────────
--
--  There is no uniform picker. The squad wears whatever the LEADER had on when
--  they created it, captured on the spot. The leader can change it later with
--  "Change squad outfit" in the menu.
--
--  Face, hair, body and tattoos are never touched — people still look like
--  themselves, they just wear the same kit.

-- Re-apply the outfit if it drifts — a clothing store, a job outfit, a
-- respawn, a ped swap. This is what makes it FORCED rather than suggested.
-- Interval is milliseconds; 2000 is invisible and costs nothing.
Config.EnforceUniform  = true
Config.EnforceInterval = 2000

-- Male and female drawable ids are unrelated, so a leader's numbers do not
-- render as the same clothes on the other body type. Pick what happens to a
-- member whose body type is not the leader's:
--
--   'fallback' dress them in Config.FallbackUniform's half for their body type,
--              and fall through to 'apply' if it has none        (recommended)
--   'apply'    use the leader's numbers anyway — the engine clamps anything
--              out of range, so they get *something*, just not the same thing
--   'skip'     leave them in their own clothes
Config.CrossBodyType = 'fallback'

-- A uniform from Config.Uniforms or uniforms.json, used only by 'fallback'.
-- Capture one with `/eventoutfit save <name>` on a male character and again on
-- a female one, then name it here. false = no fallback.
Config.FallbackUniform = false

-- Which slots the outfit owns. Anything not listed is left as the player had
-- it, and is neither captured nor enforced.
--   1 mask · 3 arms · 4 legs · 5 bag · 6 shoes · 7 accessory
--   8 undershirt · 9 kevlar · 10 badge · 11 top
-- (0 face and 2 hair are deliberately absent — illenium-appearance refuses to
--  set them on freemode peds anyway.)
Config.UniformComponents = { 1, 3, 4, 5, 6, 7, 8, 9, 10, 11 }

--   0 hat · 1 glasses · 2 ears · 6 watch · 7 bracelet
Config.UniformProps = { 0, 1, 2, 6, 7 }

-- How the player's own clothes come back when they leave.
--   'snapshot' — put back exactly what they had on when they joined
--   'reload'   — ask illenium-appearance to reload their saved skin from the DB
-- Snapshot is closer to what they were wearing; reload is closer to what they
-- last SAVED. Snapshot falls back to reload if the snapshot is missing.
Config.RestoreMethod = 'snapshot'

-- The fallback uniform library, managed in game with /eventoutfit. Nothing in
-- here is ever picked by a squad — it exists only for Config.FallbackUniform.
Config.Uniforms = {}

-- ── Lockdown ──────────────────────────────────────────────────────────────
--
--  Without this, an event is a weapon printer. A kitted player drops the
--  loadout pistol and its ammo on the floor for a friend who is not in the
--  event, leaves, gets their own inventory handed back — and the server is one
--  free MK2 richer, repeatable as often as they like. The same trick in reverse
--  lets somebody carry a rifle into a pistols-only fight.
--
--  So while a member is kitted their inventory is sealed: items cannot leave it
--  and cannot enter it. Using items, reloading, and the wipe/restore itself are
--  all unaffected — this only blocks moving things between inventories.

Config.Lockdown = {
    enabled = true,

    -- Kitted members of the SAME squad may still pass items to each other.
    -- Nothing can enter or leave the event as a whole either way.
    --
    -- Leave this ON unless you mean it: the same-inventory case (a player just
    -- dragging an item between their own two slots) reads as a squad trade too,
    -- so turning it off also stops kitted players tidying their own hotbar.
    squadTrade = true,

    -- Kitted members cannot buy from shops.
    blockShops = true,
}

-- ── Squad presentation ────────────────────────────────────────────────────

-- One colour per live squad, handed out in order. `blip` is a GTA blip colour
-- id, `hex` drives the HUD.
Config.Colors = {
    { name = 'Red',    blip = 1,  hex = '#e0646f' },
    { name = 'Green',  blip = 2,  hex = '#6fc08a' },
    { name = 'Blue',   blip = 3,  hex = '#6f9fdc' },
    { name = 'Yellow', blip = 5,  hex = '#dcc06c' },
    { name = 'Orange', blip = 47, hex = '#df9a63' },
    { name = 'Purple', blip = 83, hex = '#a687dc' },
    { name = 'Pink',   blip = 8,  hex = '#d97fae' },
    { name = 'Cyan',   blip = 26, hex = '#62c4c4' },
}

-- Members see each other on the map in the squad colour.
Config.Blips = {
    enabled = true,
    sprite  = 1,
    scale   = 0.8,
    onlyWhenReady = false,   -- true = no blips until they are kitted
}

-- The squad list on screen. Modelled on the squad HUDs in Battlefield / PUBG /
-- Squad: a left rail, numbered slots, thin health bars, and NO panel behind it.
Config.Hud = {
    enabled = true,

    -- 'left' | 'right', and `top` is a percentage of screen height that places
    -- the MIDDLE of the list, not its top edge — so 50 is dead centre, which is
    -- also why the list no longer walks down the screen as people join.
    side = 'left',
    top  = 50,          -- centre-left

    scale = 1.2,        -- 0.8 = smaller, 1.2 = bigger
    showHealth = true,  -- the thin bar under each name
    showInLobby = true, -- false = the list only appears once you are kitted
}

-- The kill feed. Same visual language as the squad list — no panel, condensed
-- uppercase, the squad colour — stacked in the opposite corner so the two HUDs
-- never fight for the same space.
Config.KillFeed = {
    enabled = true,

    -- Who gets the kill is decided by the SERVER (it asks the game who the source of death was), not by the
    -- victim's client. Only when the game cannot say is the client's claim used, and then only if the claimed
    -- killer is a real player within `claimRange` metres of the victim. false = old behaviour (trust the client).
    verifyKiller = true,
    claimRange = 150.0,

    -- Whose deaths you see:
    --   'event' — every death in every live squad (what an event wants)
    --   'squad' — only your own squad's
    scope = 'event',

    -- How a row is drawn. Each player can switch this for themselves in
    -- /eventsettings; this is the default they start on.
    --
    --   'icons'   — the weapon's own picture, taken straight from
    --               ox_inventory's item images, with a drawn vector for the
    --               deaths that are not a weapon (drowning, falling, fire).
    --               A missing image quietly falls back to the vector.
    --   'classic' — the text chip: CARBINE RIFLE, ≈ DROWNED.
    style = 'icons',

    -- 'left' | 'right', and `top` is the MIDDLE of the stack as it is for the
    -- squad list above — 50 is centre, and the feed opens evenly around it
    -- rather than hanging off a fixed top edge.
    side = 'right',
    top  = 50,          -- centre-right, opposite the squad list

    scale    = 1.2,
    rows     = 5,    -- most rows on screen at once; older ones drop off the end
    lifetime = 8,    -- seconds a row lives before it fades out

    -- Deaths with nobody to blame: drowning, falling, fire, a suicide. Off
    -- makes the feed purely a record of who killed whom.
    showSelfDeaths = true,

    highlightMe = true,   -- tint the rows you are in

    -- Also write every death to `lofi_event_log` and the Discord webhook. Off by
    -- default: a busy event produces far more deaths than it does joins, and it
    -- would bury everything else in the log.
    log = false,

    -- Admin command that draws fake rows on your OWN screen, so the feed can be
    -- checked without a second player to shoot. `false` removes the command.
    --
    --     /eventfeed            every row type, one every 0.7 s
    --     /eventfeed drown      just that one
    --
    -- Cases: all · kill · mykill · other · tk · suicide · drown · fall · car ·
    -- unknown. Safe to leave on — it only ever draws on the caller's screen and
    -- touches no squad, no vault and nobody else.
    testCommand = 'eventfeed',
}

-- Death causes that are not a weapon in somebody's hands. Keys are the game's
-- own weapon names and are turned into hashes at runtime, so there are no magic
-- numbers here to go stale. `kind` is what the feed draws:
--
--   'environment' — the world killed them, there is no killer name
--   'weapon'      — anything not listed falls through to this, labelled with
--                   ox_inventory's own label for the weapon that did it
--
-- `icon` is the character the CLASSIC style puts in front of the label.
-- `glyph` names the vector drawn by the ICONS style — one of:
--
--     drown · fall · fire · burst · car · bolt · claw · fist · skull · gun
--
-- Add a line here to rename any of them; delete one and it falls back to the
-- weapon label like everything else.
Config.DeathCauses = {
    WEAPON_DROWNING            = { label = 'DROWNED',      icon = '≈', glyph = 'drown' },
    WEAPON_DROWNING_IN_VEHICLE = { label = 'DROWNED',      icon = '≈', glyph = 'drown' },
    WEAPON_FALL                = { label = 'FELL',         icon = '↓', glyph = 'fall' },
    WEAPON_EXPLOSION           = { label = 'EXPLOSION',    icon = '✸', glyph = 'burst' },
    WEAPON_FIRE                = { label = 'BURNED',       icon = '▲', glyph = 'fire' },
    WEAPON_ELECTRIC_FENCE      = { label = 'ELECTROCUTED', icon = '⌁', glyph = 'bolt' },
    WEAPON_RAMMED_BY_CAR       = { label = 'RUN OVER',     icon = '⊐', glyph = 'car' },
    WEAPON_RUN_OVER_BY_CAR     = { label = 'RUN OVER',     icon = '⊐', glyph = 'car' },
    WEAPON_HELI_CRASH          = { label = 'CRASHED',      icon = '⊐', glyph = 'burst' },
    WEAPON_ANIMAL              = { label = 'MAULED',       icon = '✦', glyph = 'claw' },
    WEAPON_COUGAR              = { label = 'MAULED',       icon = '✦', glyph = 'claw' },
    WEAPON_BARBED_WIRE         = { label = 'BARBED WIRE',  icon = '✦', glyph = 'claw' },
    WEAPON_EXHAUSTION          = { label = 'EXHAUSTION',   icon = '✦', glyph = 'skull' },
    WEAPON_HIT_BY_WATER_CANNON = { label = 'WATER CANNON', icon = '≈', glyph = 'drown' },
    WEAPON_BLEEDING            = { label = 'BLED OUT',     icon = '✦', glyph = 'skull' },
    WEAPON_UNARMED             = { label = 'BEATEN',       icon = '✊', glyph = 'fist' },
}

-- Admin "Bring squad here".
--
-- The screen fade is NOT decoration. WaveShield runs its teleport detection on
-- the MOVED player's own client, so a forced move looks like that player
-- cheating — they get banned, not the admin. A move made while the screen is
-- faded out reads as authorised. Do not strip the fade to make it feel
-- snappier; that is the whole mechanism.
Config.Teleport = {
    enabled = true,

    -- Metres. They land on a ring around the admin rather than all on one
    -- spot, which otherwise shoves everybody through each other.
    spread = 2.5,

    fadeOut = 800,
    fadeIn = 1000,

    -- OPTIONAL second layer, and only useful if WaveShield on the live box is
    -- configured to ignore violations for players carrying a given state bag.
    -- ac_eventwar used `eventTeam` for exactly this; that resource is no
    -- longer installed here, so whether the exemption still exists in
    -- WaveShield's config is something to CHECK before switching this on.
    --
    -- false = off. A string = the bag name to set.
    --
    -- ORDERING IS THE WHOLE POINT: the flag goes on BEFORE the move and comes
    -- off well AFTER it finishes. ac_eventwar banned its entire event once by
    -- clearing the flag first and warping second.
    exemptBag = false,
    exemptClearDelay = 15,
}

-- ── Rounds ────────────────────────────────────────────────────────────────
--
--  A round turns a set of squads into a match: last squad standing wins.
--
--  The rule that shapes everything else is that DEATH IS FINAL. Once the round
--  is running, going down puts you out and nothing in the world puts you back
--  — not an EMS, not a medkit, not a respawn. Only an admin, from the Admin
--  tab, using the button that exists for exactly that.
--
--  Without that rule a last-squad-standing round is decided by whoever has a
--  paramedic friend.
Config.Round = {
    enabled = true,

    -- Seconds counted down on everyone's screen before a round starts. 0 to
    -- start the moment the admin presses it.
    countdown = 10,

    -- Per-squad reveal cutscene before the countdown: a camera visits each squad's spawn with a name card, your own
    -- squad last. Seconds per squad; 0 turns the cutscene off. Space skips it for the player pressing it.
    revealSeconds = 4,

    -- Everyone is frozen through the countdown and released on zero, so a
    -- round cannot be won by whoever pressed W first.
    freezeDuringCountdown = true,

    -- Take an eliminated player's loadout off them at the moment they are
    -- eliminated.
    --
    -- OFF by default, and this is a judgement call worth making yourself: on,
    -- an eliminated player cannot be revived by an EMS and carry on shooting,
    -- which is the hole the elimination rule exists to close. Off, they keep
    -- the gear and the scoreboard simply stops counting them — which is
    -- gentler, and relies on people playing along.
    stripOnEliminate = false,

    -- How many places the end-of-round results list.
    topSquads = 3,
    topKillers = 3,
}

-- ── The zone ──────────────────────────────────────────────────────────────
--
--  A shrinking circle, the way a battle royale does it. It is what stops a
--  last-squad-standing round being decided by whoever hid furthest away.
--
--  Damage is decided and applied on the SERVER. The client draws the wall and
--  flashes the warning, but it is never asked whether it is inside — a client
--  that lied about that would simply be immune.
Config.Zone = {
    enabled = true,

    -- Where it starts, if an admin has not placed one by hand.
    --
    -- 1500 m is a 3 km arena — a real chunk of the map. It has to be this big
    -- for an hour-long round: on a 400 m circle everybody is on top of each
    -- other in the first five minutes and the remaining fifty-five are a
    -- stalemate.
    radius = 1500.0,

    -- Each phase holds, then shrinks to `radius` over `shrink` seconds, and
    -- hurts anybody outside for `damage` a second while it does.
    --
    -- The damage climbing as the circle closes is the point: early on, being
    -- caught out is a inconvenience you can run off; at the end it is a death
    -- sentence. That gradient is what pushes a fight together.
    -- ONE HOUR, to the second: the holds and shrinks below add up to 3600.
    --
    -- `to` is a FRACTION OF THE CURRENT RADIUS, not a number of metres. That
    -- is the important part: written as absolute metres, the schedule only
    -- ever suited the one arena it was written for. Place a 1000 m circle
    -- against a phase targeting 250 m and it dumps 750 metres in a single
    -- shrink; place a 300 m one and the first four phases do nothing at all
    -- for forty minutes. As ratios, the same curve fits any arena.
    --
    -- Gentle at first — each phase takes about 70% off — then sharper, so the
    -- last two close hard. From the default 1500 m that is:
    --
    --   phase  holds  closes over   down to   damage   ends at
    --     1     8:00      4:20      1050 m       1      12:20
    --     2     7:00      3:50       745 m       2      23:10
    --     3     6:00      3:20       515 m       3      32:30
    --     4     5:00      2:50       345 m       5      40:20
    --     5     4:00      2:20       217 m       8      46:40
    --     6     3:20      2:00       119 m      11      52:00
    --     7     2:40      1:40        55 m      15      56:20
    --     8     2:10      1:30        14 m      20      60:00
    --
    -- EIGHT phases rather than five. Stretching five over an hour would leave
    -- twelve-minute stretches where nothing moves at all; more phases means
    -- the circle is always either about to close or closing, which is what
    -- keeps an hour from turning into a stalemate with a countdown.
    --
    -- The holds shorten as it goes and the damage climbs. Early on, being
    -- caught out is a jog back; by phase 8 it is thirty seconds to live.
    --
    -- `radius` still works instead of `to` if a phase should be a fixed size
    -- regardless of the arena. Either way it is clamped so a circle can never
    -- grow.
    phases = {
        { hold = 480, shrink = 260, to = 0.70, damage = 1 },
        { hold = 420, shrink = 230, to = 0.71, damage = 2 },
        { hold = 360, shrink = 200, to = 0.69, damage = 3 },
        { hold = 300, shrink = 170, to = 0.67, damage = 5 },
        { hold = 240, shrink = 140, to = 0.63, damage = 8 },
        { hold = 200, shrink = 120, to = 0.55, damage = 11 },
        { hold = 160, shrink = 100, to = 0.46, damage = 15 },
        { hold = 130, shrink = 90,  to = 0.25, damage = 20 },
    },

    -- The circle never closes tighter than this, however small the arena or
    -- however many phases are left. A ratio applied to a 200 m arena eight
    -- times over lands somewhere unusable otherwise.
    minRadius = 10.0,

    -- Each shrink re-centres somewhere inside the circle that is closing, so
    -- the final ground is not always the middle. 0 keeps it centred.
    drift = 0.45,

    -- The WHITE circle on the map: where the next one is going.
    --
    -- Two circles is the battle-royale convention — the filled red one is the
    -- ground you are standing on, the white outline is the ground you need to
    -- reach before it closes. The white one is the one you navigate by.
    -- `false` draws only the red one.
    showNext = false,

    -- Non-participants caught inside the arena: killed on the spot.
    --
    -- They cannot see the zone, so this is a line they cross without warning.
    -- Set `outsiderInstant = false` to warn them and give them
    -- `outsiderGrace` seconds to leave instead.
    outsiderInstant = true,
    outsiderGrace = 6,
    outsiderDamage = 25,

    -- The wall in the world. `wallDistance` is how far from the edge you have
    -- to be before it is drawn at all — big, because the whole point is
    -- watching it close on you from a distance.
    wallDistance = 220.0,
    wallHeight = 100.0,
    wallStep = 4.0,        -- metres between segments; smaller is denser
    wallColor = { 220, 30, 90, 110 },
}

-- ── Logging ───────────────────────────────────────────────────────────────

-- Every create/join/leave/return is printed to the server console and written
-- to `lofi_event_log`. A webhook mirrors it to Discord.
Config.Webhook      = ''            -- Discord webhook URL, '' to disable
Config.WebhookName  = 'lofi_event'
Config.WebhookColor = 3447003       -- blue

-- Print a line for every outfit re-apply and vault write. Noisy; for when
-- something is misbehaving.
Config.Debug = false

-- ── Steal the Flag ────────────────────────────────────────────────────────
--
--  A second game mode. Every squad gets a base and a flag. Steal an enemy flag and carry it back to your OWN flag
--  (your flag has to be at home) to score. Most captures when the clock runs out wins.
--  Death is not final here: you respawn at your own base after a short delay, on the spawn point furthest from the
--  enemy, with your kit refreshed. A flag you were carrying drops where you died.
--
--  Admins place each squad's flag and spawn points, change the timers and start or stop it from
--  /eventadmin > Steal the Flag. The commands /ctfstart, /ctfstop and /ctfspot still work.
Config.CTF = {
    enabled = true,

    command     = 'ctfstart',
    stopCommand = 'ctfstop',
    spotCommand = 'ctfspot',

    duration  = 900,     -- seconds the round runs once it is live (15 min)
    countdown = 10,      -- seconds of frozen countdown after everybody is moved to their base

    respawnDelay        = 5,       -- seconds between going down and standing up at base
    safeSpawnDistance   = 100.0,   -- a spawn point must be at least this far from every enemy, else the furthest one is used
    resupplyOnRespawn   = true,    -- clear and re-issue the loadout on respawn
    returnOnEnd         = true,    -- move everybody back to where they stood when the round started

    -- The flag prop. `id` is what the admin picks per squad in the panel, `model` is planted at the base,
    -- `carryModel` is the one that rides on a carrier's back (the small variant of the same flag).
    flags = {
        { id = 'us',       label = 'United States', model = 'prop_flag_us',       carryModel = 'prop_flag_us_s' },
        { id = 'uk',       label = 'United Kingdom', model = 'prop_flag_uk',      carryModel = 'prop_flag_uk_s' },
        { id = 'france',   label = 'France',        model = 'prop_flag_france',   carryModel = 'prop_flag_france_s' },
        { id = 'germany',  label = 'Germany',       model = 'prop_flag_german',   carryModel = 'prop_flag_german_s' },
        { id = 'russia',   label = 'Russia',        model = 'prop_flag_russia',   carryModel = 'prop_flag_russia_s' },
        { id = 'japan',    label = 'Japan',         model = 'prop_flag_japan',    carryModel = 'prop_flag_japan_s' },
        { id = 'mexico',   label = 'Mexico',        model = 'prop_flag_mexico',   carryModel = 'prop_flag_mexico_s' },
        { id = 'canada',   label = 'Canada',        model = 'prop_flag_canada',   carryModel = 'prop_flag_canada_s' },
        { id = 'ireland',  label = 'Ireland',       model = 'prop_flag_ireland',  carryModel = 'prop_flag_ireland_s' },
        { id = 'scotland', label = 'Scotland',      model = 'prop_flag_scotland', carryModel = 'prop_flag_scotland_s' },
        { id = 'eu',       label = 'European Union', model = 'prop_flag_eu',      carryModel = 'prop_flag_eu_s' },
        { id = 'sa',       label = 'San Andreas',   model = 'prop_flag_sa',       carryModel = 'prop_flag_sa_s' },
    },

    -- How the carried flag sits on the back (bone 24816 = upper spine). Tune live in game with
    -- /ctfoffset x y z rx ry rz, then copy the numbers here.
    carry = { bone = 24816, x = 0.0, y = -0.18, z = 0.0, rx = 0.0, ry = 0.0, rz = 0.0 },

    dropKey          = 'G',       -- default key to drop a carried flag (also /dropflag). Players can rebind it.
    pickupImmunity   = 5,         -- seconds a player who dropped a flag cannot lift that same flag again
    baseRadius        = 8.0,       -- metres: the squad spawns in a ring this far around its flag
    pickupRadius      = 3.0,       -- metres to lift an enemy flag (or recover your own dropped one)
    captureRadius     = 4.0,       -- metres from your own flag to score
    needOwnFlagHome   = true,      -- you cannot score while your own flag is stolen or on the ground
    flagReturnSeconds = 30,        -- a dropped flag goes home by itself after this long
    revealCarrier     = true,      -- the carrier is shown on every squad's map

    -- Bases are placed in the admin panel (/eventadmin > Steal the Flag): stand where the flag goes and press
    -- the button for that squad (placed in the admin panel, saved in ctf_setup.json). Optional fallback for squads
    -- nobody placed a flag for: spots dealt at random from this list. /ctfspot prints a line to paste here.
    bases = {},
}
