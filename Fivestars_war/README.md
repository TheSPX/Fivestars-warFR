# LOFI EVENT

`/event` — raise a squad, everyone wears the leader's outfit, and **joining**
wipes your inventory and hands you the event loadout. When you leave or the squad
ends, your real inventory comes back.

Built for FiveStars Roleplay: QBCore + ox_lib + ox_inventory + oxmysql +
illenium-appearance.

---

## The flow

1. A player runs `/event` → **Create a squad** → name, max members, optional
   password → confirms the loadout → **Whatever they are wearing right then
   becomes the squad outfit**, and they are kitted on the spot like everybody
   else.
2. They **invite** friends (nearby list or by server id), or people join from
   the squad list.
3. Anyone who joins sees the exact loadout, confirms, and is **dressed, stored,
   emptied and kitted in one action.** There is no ready step and no deploy step.
4. **Leave** / **End the squad** → own clothes back immediately, real inventory
   back after `Config.Leave.returnDelay`.

The loadout is not a choice. It is `Config.Loadout` and nothing in game can
change it, so every squad on the server fights with identical kit. The leader
can only **resupply** — top people back up to a full loadout mid-fight.

### Why joining is the kit

The old two-step let somebody sit in a squad *without* being kitted: in the
outfit, on the blips, in the fight, holding their own rifle. Joining and kitting
are one action now, so that state does not exist. If the vault write fails, the
**join** fails — there is no half-joined member whose gear was never stored.

---

## The two ways out, and why they cost something

Handing gear back the instant somebody presses Leave is a weapon swap:

> You are losing the pistol fight. You leave the squad, your real inventory is
> handed straight back, and two seconds later you are in the same firefight with
> your own rifle. Or the **leader** does it for the whole roster at once by
> ending the squad.

Two rules close it, and they only apply to **player**-initiated exits — leave,
kick, stand down, and a leader ending their own squad. Everything in
`/eventadmin` is immediate, because an admin cleaning up a mess must never wait.

| | |
|---|---|
| **Combat lock** (`combatLock`, 30 s) | You cannot leave for 30 s after being in a fight. The server stamps this off the health it already reads from your ped every 1.5 s for the roster, so **a modified client cannot clear it**. Your client additionally reports "I am shooting at people", which catches the aggressor who hasn't been hit — that half is only ever *additive*, so lying about it gains nothing. |
| **Return delay** (`returnDelay`, 60 s) | Leaving empties you **immediately** — the event kit is destroyed and your own gear stays in the vault — and hands your inventory back 60 s later. There is never an instant where leaving upgrades your weapon. |

Consequences worth knowing:

* **Stand down is off** (`Config.AllowStandDown = false`). It was the same
  exploit with a nicer face: take a beating, hand the pistol back, pick your own
  rifle up, and keep the squad seat. Leaving is the only way out.
* **A kick is delayed too.** A leader kicking a teammate mid-fight is the re-arm
  trick with an extra step. The leader is *not* combat-locked from kicking,
  though — removing a griefer has to work exactly when it's needed.
* **Disconnecting doesn't skip the wait.** Log out during the 60 s and the vault
  row is still the receipt: it comes back on your next login, not sooner.
* **Disconnecting isn't a third exit either.** A seat is held for 10 minutes so a
  crash isn't an eviction — but only `Config.RejoinLimit` times (2). Spend both
  and the next disconnect drops you from the squad on the spot. Otherwise a long
  grace is just the combat lock with an ALT+F4 bypass: pull the plug, keep your
  seat *and* your loadout, come back when the fight is over. You're warned on
  the reconnect that uses the last one, and the roster shows `2/2 used` against
  the name so a leader can see who keeps doing it.
* **You can't rejoin while gear is owed.** `/event` shows the countdown instead.

Set either to `0` in `Config.Leave` to turn that half off.

---

## Commands

| Command | Who | What |
|---|---|---|
| `/event` | everyone | the panel — squads, your squad, settings |
| `/eventadmin` | admins | the panel's Admin tab — every squad, held inventories |
| `/eventoutfit` | admins | the same uniform library as the panel's Admin tab |
| `/eventsettings` | everyone | move and resize the squad list and the kill feed |
| `/eventfeed` | admins | draw fake kill-feed rows on your own screen, for testing |
| `/eventmock` | admins | fill your own panel with fake squads, for testing |
| `/eventsim` | admins | stand up fake squads and play a real round against them |

---

## What is guaranteed

**Nobody loses an inventory.** Before a single item is deleted, the whole
inventory — slot for slot, with weapon serials, durability, loaded ammo,
attachments and container contents intact — is written to `lofi_event_vault` and
read straight back to confirm it landed. If that write fails, the wipe does not
happen and that member simply is not kitted.

The vault row is the receipt. While it exists, that player is owed their gear,
and the resource keeps trying to hand it back:

| Situation | What happens |
|---|---|
| Leaves, is kicked, or stands down | emptied at once, returned after `Config.Leave.returnDelay` |
| Leader ends the squad | same — everyone waits out the delay |
| **Admin** ends a squad or restores from `/eventadmin` | returned immediately, no delay |
| Disconnects mid-event | seat held `Config.RejoinGrace` seconds (10 min); gear waits |
| Disconnects more than `Config.RejoinLimit` times | seat **not** held — dropped on the spot, gear returned at next login |
| Disconnects during the return delay | the wait is **not** skipped; returned on next login |
| Reconnects, squad gone, nothing queued | returned automatically ~3 s after they load in |
| Server restarts | boot sweep returns every held inventory |
| Resource stopped | nothing is touched; returned when it starts again |
| Items would not fit | row is **kept**, admin can retry from `/eventadmin` |

The `citizenid` primary key on the vault means a second wipe of an
already-vaulted player is impossible — which is what stops a relog mid-event
from burying somebody's real inventory under an event loadout.

**Nobody is wiped without seeing it first.** Joining opens a dialog listing the
exact kit, the storage promise, and both leave rules. The player presses it
themselves — the consent didn't move, the thing it's attached to did.

**The event cannot print weapons.** While a member is kitted their inventory is
sealed both ways — see Lockdown.

**Nobody fights on duty.** Being kitted takes you off duty, whatever the job.
An on-duty officer in a deathmatch is still on the dispatch list, still on the
police blips and still expected to answer calls they cannot answer — and an
on-duty EMS is worse, because they can revive somebody the round has already
eliminated, which is the one thing the elimination rule exists to prevent.

It happens the moment you **join a squad or create one** — before the loadout,
before anything else. It also fires again on kitting as a backstop, for
somebody readied by an admin or joining on a config where `KitOnJoin` is off.
Calling it twice costs nothing: it reports back that nothing changed when you
are already off duty.

Setting the flag alone would not be enough — the MDT, the dispatch list and the
duty blips all listen for the shift-change events rather than reading player
data, so those are fired too. Without them an "off duty" officer stays on every
one of those lists.

You are **not** put back on duty when you leave. Going on duty is a deliberate
act, and quietly making somebody a working officer again — wherever the event
happened to leave them — is not a favour. `Config.OffDutyOnJoin = false` turns
the whole thing off.

---

## The squad outfit

There is no uniform picker. The squad wears whatever the **leader** had on when
they created it, captured straight off their ped. Anyone who joins is dressed on
the spot.

Face, hair, body and tattoos are never touched — only the slots in
`Config.UniformComponents`. People still look like themselves, they just wear the
same kit. What was in those slots beforehand is snapshotted and put back when
they leave.

It is **forced**: a background check re-applies it every
`Config.EnforceInterval` ms if anything takes it off — a clothing store, a job
outfit, a respawn, a ped swap. The leader is held to it too, so they can't
wander off-uniform.

### Changing it mid-event

Leader menu → **Change squad outfit**. That unlocks their clothes so they can go
to a store. The same button then reads **Save squad outfit** — press it and the
whole squad swaps to what they are now wearing.

### The other body type

Male and female drawable ids are unrelated, so a male leader's numbers do not
render as the same clothes on a female ped. `Config.CrossBodyType` decides:

```lua
Config.CrossBodyType   = 'fallback'  -- 'fallback' | 'apply' | 'skip'
Config.FallbackUniform = false       -- a uniform from /eventoutfit
```

* `fallback` — dress them in `Config.FallbackUniform`'s half for their body
  type; falls through to `apply` if it has none **(recommended)**
* `apply` — use the leader's numbers anyway; the engine clamps out-of-range
  values, so they get *something*, just not the same thing
* `skip` — leave them in their own clothes

Build a fallback with `/eventoutfit save <name>` once on a male character and
once on a female one, then point `Config.FallbackUniform` at it.

---

## Lockdown

Without this, an event is a weapon printer:

> Join → drop the loadout MK2 and its ammo on the floor for a friend who is not
> in the event → leave → your own inventory is handed back. The server is one
> free MK2 richer, repeatable as often as you like.

So while a member is **kitted** their inventory is sealed: items cannot leave it
and cannot enter it. That closes the reverse trick too — carrying a rifle into a
fight everybody else is having with pistols.

It is an `ox_inventory` hook, so it runs inside ox_inventory's own move logic and
covers everything: drops, stashes, trunks, gloveboxes, giving, shops and the
shift-drag shortcuts. Using an item, reloading, the wipe and the vault restore go
through different code paths and are untouched.

```lua
Config.Lockdown = {
    enabled    = true,
    squadTrade = true,   -- ready members of the SAME squad may still trade
    blockShops = true,
}
```

If the hook cannot be registered the resource says so loudly in the console
rather than running an unsealed event quietly.

---

## The loadout

`config.lua`, `Config.Loadouts` + `Config.Loadout`. Item names are ox_inventory
names (weapons are UPPERCASE):

```lua
['standard'] = {
    label = 'Standard',
    items = {
        { name = 'WEAPON_PISTOL_MK2', count = 1,    metadata = { ammo = 12, registered = false } },
        { name = 'ammo-9m',           count = 4000 },
        { name = 'oxy',               count = 30 },
        { name = 'armor',             count = 20 },
    },
    health = false,   -- see below: WaveShield reads a client-side health
    armour = false,   -- increase as god mode. Leave both off.
},
```

> **`armor`, not `armour`.** This server's `items.lua` has both. `armour`
> (line 312, 3 kg) has no server export and does nothing when used; `armor`
> (line 2033, 5 kg) is wired to `lofi_meds.armor` and is the one that actually
> gives a vest. That makes the standard loadout ~129 kg over 4 slots, which is
> why `Config.EventWeight` is 150000 — the server's own `inventory:weight` is
> 100000 and the kit does **not** fit inside it.

`metadata` goes straight to ox_inventory. Useful keys:

* `ammo = 12` — the magazine the weapon spawns with
* `registered = false` — no serial and no owner name; an event gun leaves no
  paper trail for PD to run
* `durability = 100` — condition

Define as many loadouts as you like; only `Config.Loadout` is ever used, so
switching events is a one-line edit.

### The boot check

Validated at start, with problems printed and the fix named:

* an item ox_inventory has never heard of
* a weapon whose ammo type is not in the loadout (**the gun would never
  reload**)
* a loadout heavier than the carry limit, or needing more slots than players
  have

A clean start prints the active loadout back to you.

> **Note on `ammo-9`.** On this server `WEAPON_PISTOL_MK2` is set to
> `ammoname = 'ammo-9m'` in `ox_inventory/data/weapons.lua`. `ammo-9` is the
> round for the base `WEAPON_PISTOL`. The shipped config uses `ammo-9m` so the
> MK2 actually reloads; the `ammo-9` line is right underneath it, commented out.

---

## The squad list

Modelled on the squad HUDs in Battlefield, PUBG and Squad — a coloured rail,
numbered slots, condensed uppercase names, a hairline health bar. No panel and
no background: it reads over the world on text shadow, the way a game HUD does,
instead of sitting in a box like a menu.

```
│ SQUAD  BRAVO            4/10
│ ▮1  MIKE LOWREY  ★
│     ▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁
│ ▮2  JOHN SHAFT
│     ▁▁▁▁▁▁▁▁▁▁▁▁▁▁
│ ✕3  ~~ANNA HALE~~
│ ▯4  LEE PARK
```

* **Filled slot number** = kitted · **hollow** = still in the lobby ·
  **red ✕** = down
* Health bar only appears once they are kitted, and shifts green → amber → red
* Offline members fade back to a whisper
* ★ marks the leader, your own row is tinted in the squad colour

```lua
Config.Hud = {
    enabled = true,
    side  = 'left',   -- 'left' | 'right'
    top   = 50,       -- % of screen height — the MIDDLE of the block, so 50 is centred
    scale = 1.2,
    showHealth  = true,
    showInLobby = true,
}
```

Health is read **on the server** from each player's ped, so the bars are correct
for a teammate on the other side of the map — a client could only report on
people inside its own streaming range.

---

## The kill feed

Every death in the event, in the opposite corner from the squad list and in the
same language — no panel, condensed uppercase, the angled chip off the OFF
badge, and the squad-coloured rail reused as a tick in front of each name.

```
MIKE LOWREY   [rifle]   JOHN SHAFT
ANNA HALE     [fist] TK LEE PARK
              [wave]    CHRIS BELL
       SELF   [bomb]    DALE OWEN
```

Reads **killer → weapon → victim**, the order every shooter's feed uses. The
victim is struck through, exactly like a downed row in the squad list.

The killer's name is drawn **in their squad's colour** — the name carries the
affiliation, not a rule in front of it. An earlier version put a coloured tick
before every name; two marks per name read as scaffolding rather than
information, so the tick is gone and the colour moved onto the text.

A death with nobody to blame drops the killer half and leads with the cause, so
`DROWNED  ANNA HALE` still parses at a glance:

| Row | When |
|---|---|
| **killer · weapon · victim** | somebody shot them; weapon is ox_inventory's own label for it |
| **cause · victim** (hollow chip) | the world did it — drowned, fell, burned, run over, electrocuted, mauled |
| **SELF · weapon · victim** (red chip) | their own ped was the source of death |
| **· TK** on an amber chip | the killer was in the victim's own squad |
| no killer, weapon chip | an NPC, or a killer who has since disconnected |

Rows you are in — either seat — get a glow and an outlined chip.

**Only people in the event ever see it.** The server sends rows to squad
members and nobody else, and the client draws nothing while you are not in a
squad — two locks on the same door, so a row cannot leak to a bystander because
of a bug in either half. `/eventfeed` rows and the `/eventsettings` preview are
the deliberate exception: they are marked as test rows, and they only ever
reach the screen of whoever asked for them.

`scope` decides how wide "the event" is: `event` (default) is every live squad,
`squad` narrows it to your own roster only.

```lua
Config.KillFeed = {
    enabled  = true,
    scope    = 'event',   -- 'event' = every squad's deaths · 'squad' = only yours
    side     = 'right',
    top      = 50,
    scale    = 1.2,
    rows     = 5,
    lifetime = 8,
    showSelfDeaths = true,
    highlightMe    = true,
    log            = false,
}
```

`log = true` also writes every death to `lofi_event_log` and the Discord
webhook. It is off because a busy event produces far more deaths than joins and
would bury everything else in the log.

### Testing it on your own

A kill feed normally needs two people shooting each other, which is exactly what
you do not have while you are building one. `/eventfeed` draws the rows on your
own screen instead — no squad, no vault, nobody else's screen touched.

```
/eventfeed            every row type, one every 0.7 s
/eventfeed drown      just that one
```

Cases: `all` · `kill` · `mykill` · `other` · `tk` · `suicide` · `drown` ·
`fall` · `car` · `unknown`. The default run deliberately sends more rows than
`Config.KillFeed.rows`, so it also shows the stack filling up and the oldest row
dropping off the end.

Weapon labels go through the **same lookup a real death uses**, so a missing or
wrong ox_inventory label shows up here rather than only in a live fight.

Admin only, and `Config.KillFeed.testCommand = false` removes it.

To test the real path solo, `/event` a squad of your own — creating one kits you
— and then drown, jump off something, or shoot yourself. Those are the three
death types that need nobody else, and they exercise the full chain: the client
reading its own ped, the server confirming you are down, and the broadcast
coming back.

### Two styles

Each player picks their own in `/eventsettings`; `Config.KillFeed.style` is the
default they start on.

**Icons** — the weapon's own picture, and a drawn vector for the deaths that
have no weapon. The vectors are all one colour (`--glyph`, hot purple): they
are the only drawn marks in the row, so a single strong hue reads as "this is
the cause". Tinting them per kind instead just made the feed look like it had
a legend.

```
MIKE LOWREY   [rifle]   JOHN SHAFT
ANNA HALE     [fist] TK LEE PARK
              [wave]    CHRIS BELL
       SELF   [bomb]    DALE OWEN
```

**Classic** — the text chip, which is what the feed shipped as:

```
MIKE LOWREY    PISTOL MK2    JOHN SHAFT
ANNA HALE      UNARMED · TK  LEE PARK
               ≈ DROWNED     CHRIS BELL
               SELF · GRENADE DALE OWEN
```

Switching redraws the rows already on screen, so the change shows immediately
rather than on the next kill.

### Where the icons come from

**No icon library, and no second set of art to keep in step with the server.**
ox_inventory already ships a picture for every item, names each file after the
item (`web/images/WEAPON_CARBINERIFLE.png`) and lists `web/images/*.png` in its
own manifest — so this page reads them straight over `nui://ox_inventory/…`.
Add a weapon to the server and its icon appears in the feed for free.

The deaths that are **not** a weapon have no such picture, so they come from
**[game-icons.net](https://game-icons.net)** — a set drawn for games, which has
literal icons for these rather than approximations. They are inlined as single
filled paths in `app.js`, one per `glyph` named in `Config.DeathCauses`:
`drown`, `fall`, `fire`, `burst`, `car`, `bolt`, `claw`, `fist`, `skull`,
`gun`. They inherit the row's colour and scale with `Config.KillFeed.scale`
like everything else.

They are **filled silhouettes, not outlines**, and deliberately so: outline
icons beside the rendered weapon art read as two products bolted together, and
a thin stroke breaks up at kill-feed size anyway.

> **Attribution.** The non-weapon icons are by **Lorc**, **Delapouite**,
> **Sbed** and **Carl Olsen**, from [game-icons.net](https://game-icons.net),
> used under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). The
> per-icon credits are in the header of `web/app.js`. Keep that block if you
> pass this resource on — it is the licence condition.

A weapon whose picture is missing (or shipped with a `.PNG` extension) falls
back to the `gun` vector on the image's own error, so a row always draws
something. The boot check warns if ox_inventory has no `web/images` at all,
which is the one case that would silently turn every weapon into a vector.

There is no tile or plate behind the icon — it sits on the same text shadow the
names do, so a row stays a HUD rather than becoming a strip of buttons.

### Weapon names come from your item list

`Config.DeathCauses` names the deaths that are **not** a weapon in somebody's
hands — drowning, falling, fire, being run over. Everything else is labelled
with ox_inventory's own label for the weapon, read out of the live item list
the first time anybody dies. A weapon added to the server shows up in the feed
without touching this resource.

### What is trusted, and what is not

Who killed you and with what is written on your own ped and nowhere else —
`GetPedSourceOfDeath` and `GetPedCauseOfDeath` only answer for a ped the client
owns. So the report has to start on the victim's client, and it is treated as a
claim:

* the victim must be a **kitted member of a live squad**
* the server **reads their ped itself** and only broadcasts once it sees them
  down — so a modified client cannot print a kill for a player who is standing
  up. It checks twice, 750 ms apart, because the report can beat the ped's own
  health across the network
* **one death per player per 3 seconds**, claimed the moment a report is
  accepted rather than when it is confirmed, so a second report inside the
  confirmation window cannot broadcast the same death twice
* the killer arrives as a **server id**, and the name is looked up in the
  server's own records — never taken from the payload

What is *not* guaranteed is the victim naming the wrong killer. That is the one
thing only their client can see. The feed is cosmetic, so it is accepted — the
death itself stays verified either way.

### Downed is not dead

`GetPedSourceOfDeath` only answers once the ped has actually died, and on this
server it frequently has not: `p_ambulancejob` catches you at low health and
puts you in the downed state with the ped still alive. Both death natives come
back empty and the feed would read `DIED` with nobody's name against it.

So the client also watches `CEventNetworkEntityDamage`, which fires on every
hit whether it kills or not, and remembers the last thing that hurt it for 15
seconds. When the death natives have nothing, that hit is the answer, and the
weapon is read off what the killer is holding. Only the attacker is taken from
that event — the one argument in it everybody agrees on — never the weapon
index.

---

## The panel

`/event` opens one panel with three tabs:

| Tab | |
|---|---|
| **Squads** | every open squad, and the button to create one. Replaced when you are in a squad |
| **My squad** | the roster, and everything you can do to it |
| **Admin** | every squad on the server, and every held inventory. Only drawn for admins |
| **Settings** | the HUD layout, below |

`/eventsettings` and `/eventadmin` open the same panel on their own tab.

**An invite arrives as a card** at the top of the Squads tab, not as a popup —
so one that lands mid-fight is still waiting when the fight is over, and a
missed one is not a lost one. It lapses after `Config.InviteTimeout` seconds,
and accepting goes through the panel's own confirmation carrying the same
consent text: the kit, the storage promise, both leave rules.

> It used to be an ox_lib alert, which on this server is prism_uipack's
> override — the one whose latch can stop every later dialog dead. That put the
> most consequential screen in the resource, the one where pressing yes empties
> your inventory, on its most fragile surface. A wrong password no longer costs
> you the invite either; it is only forgotten once the join actually succeeds.

**Inviting** offers everyone within `Config.InviteRange` who is not already in a
squad, nearest first, with a box for a server id underneath for anybody out of
range. The range is measured **on the server** off the peds, not scanned on the
leader's client, so it cannot be stretched into an invite-anyone list. People
already in a squad are left out — the invite would only be refused, and a list
of names that do not work is worse than a short list.

The Admin tab also carries the **fallback uniform library** that `/eventoutfit`
used to own — save what you are wearing, see which uniforms have both body-type
halves and which only have one, and which one `Config.FallbackUniform` is
actually pointing at. A uniform with one half silently falls through to
`Config.CrossBodyType` and nobody can see why, so the list says so outright.

**The Admin tab is drawn on the server's word and only that.** The tab
disappears for a non-admin as a convenience; every admin action calls a
`lofi_event:admin:*` callback that checks `isAdmin` again before it does
anything. A client that forces the tab open gets a page of buttons that all
refuse.

The panel **draws** the event; it decides none of it. Every button forwards to
the same `lofi_event:*` server callback the old menus used and shows the same
`{ ok, message }` that comes back, so nothing about what is allowed has changed
— only what it looks like. The client can only invoke actions on a fixed
whitelist, so the page cannot name an arbitrary callback in the resource.

The kit confirmation is still a **confirmation**: the loadout, the storage
promise and both leave rules, read and pressed before anything is wiped. It
moved surface, not meaning.

### Looking at it on your own

Both tabs need other people in them to be worth looking at, and whoever is
building the event is usually the only one on the server. `/eventmock` toggles
the panel onto invented state: four squads in different conditions — open,
password-locked, full, closed — and a five-person roster with someone kitted,
someone hurt, someone down and someone offline. Both tabs stay available, which
they never are for real, since the server sends no squad list to somebody
already in a squad.

It is **draw-only**. While it is on the client refuses every action before it
leaves the machine, so clicking Join on a squad that does not exist cannot
reach the server and cannot leave a real cooldown or a real vault row behind. A
**Demo** chip sits in the header the whole time so a fake roster can never be
mistaken for a real one.

> **`Config.HubMenu = false` puts the old menus back.** The original ox_lib
> code is untouched and still in `client.lua`. If the panel misbehaves during a
> live event, flip that one value — nothing else changes and nothing else has
> to restart.

### Why it stopped being an ox_lib menu

`prism_uipack` overrides ox_lib's dialogs on this server, and its implementation
latches on a module-local promise that only the NUI callback clears. A dialog
dismissed without that callback landing — a NUI reload, a resource restart with
a box open, a lost focus — leaves the latch stuck, and **every later dialog
returns nil forever**. To the player, `/event` simply stops doing anything.
There is a workaround for it at the top of `client.lua`; the panel removes the
dependency instead.

---

## Rounds

**Start round** on the Admin tab turns a set of squads into a match. Last squad
standing wins.

One rule shapes everything else: **death is final.** From the moment the round
goes live, going down puts a player out, and nothing in the world puts them
back — not an EMS, not a medkit, not a respawn. Only an admin, from the Admin
tab, with the button that exists for exactly that. Without that rule a
last-squad-standing round is decided by whoever has a paramedic friend.

That means **elimination is decided on the server**, off the health this
resource already reads from every ped every 1.5 seconds — not off the client's
death report. A client can crash before it reports, or lie about it; it cannot
hide from the server reading its own ped. The client report is still used, but
only for **who** killed them, which is the one thing only that client knows.

| | |
|---|---|
| **Countdown** | `Config.Round.countdown` seconds on everybody's screen, frozen through it if `freezeDuringCountdown`, released on zero. The round is not live until it hits zero, or the first second decides the match |
| **A squad falls** | when its last living member is eliminated — announced to everyone, with how many squads are left |
| **The round ends** | when one squad is left standing. Results go up on every participant's screen |
| **Results** | top `topSquads` squads, worked out from the order they fell backwards, and the top `topKillers` by kills |

The results board is **tailored per player**. "Bravo wins" is the headline;
"3rd of 5 · 4 kills" is the line each person is actually looking for, and it is
different for every one of them, so it is built per recipient rather than
broadcast identically. Squads list what they did — survivors if any are left,
kills otherwise — because a placing with nothing beside it is just a list of
names. Winning sounds different from placing, which lands before anybody has
read a word.

It holds **no NUI focus**: it must never take the mouse off somebody still
standing in a firefight. Backspace dismisses it, read as a game control rather
than a key event for that reason, and it clears itself after 20 seconds
regardless.

Kills go to whoever the victim's client named, and only when somebody else
actually did it — a teamkill or a grenade at your own feet is not a point.

`Config.Round.stripOnEliminate` is a judgement call worth making yourself. On,
an eliminated player loses the kit, so an EMS cannot pick them up and send them
back into the fight — which is the hole the elimination rule exists to close.
Off (the default), they keep the gear and the scoreboard simply stops counting
them, which is gentler and relies on people playing along.

### Running a round on your own

A last-squad-standing round cannot be tested by one person — you need squads to
fall. `/eventsim` stands some up:

```
/event                    create a squad of your own first, so you are in the field
/eventsim                 3 fake squads of 3, or /eventsim start 4 2
Admin tab → Start round   countdown, then it plays itself out
/eventsim clear           remove them
```

**These are not a drawing, unlike `/eventmock`.** They are real entries in the
real squad table, and the real round code runs on them: real eliminations, real
squad-falls, real announcements, real results. One fake member is knocked over
every `Config.SimInterval` seconds, with the kill credited to somebody in
another squad so the top-killers table fills in too.

Each simulated death also produces a **real kill-feed row**, drawn from a mix
of weapons plus the occasional fall, drowning and run-over — so the feed being
tested is the actual feed, weapon pictures, drawn vectors, no-killer rows and
all, rather than a mock-up of one. The rows go to everyone in the event and to
whoever started the simulation, so they draw even for an admin watching from
outside the field.

They have no player behind them, so nothing is ever sent to them — every path
in the resource checks `member.src` before it triggers anything, and theirs is
nil. They are not joinable either. Create your own squad first and you will be
the squad left standing, which is the only way to see the results board the way
a player sees it.

## Who gets admin

`Config.AdminLicenses` is a list of **Rockstar licences** — the person, not the
character and not the name. A licence follows them onto every character they
own and does not change when they reroll; a name can be worn by anybody.

```lua
Config.AdminLicenses = {
    'license:0000…',   -- Lofi
    'license:1111…',   -- Hardzives
    'license:2222…',   -- Yamato
}

Config.AdminAceFallback = false
```

The `license:` prefix is optional and case does not matter — paste the
identifier however you have it.

Run **`/eventid`** in game and it prints to the **server console**. A licence is
forty characters of hex; nobody is reading one off a chat box and typing it
back correctly, so the console is where it goes and the player just gets told
to look there.

While the list is **empty**, `Config.AdminPermission` decides exactly as
before — an unconfigured install behaves normally rather than locking everyone
out at once. Put anything in it and it becomes the **only** thing that decides:
`group.admin` stops opening the panel. `AdminAceFallback = true` hands it back
to everyone with the ACE, which defeats the point of the list.

The admin commands are **not** ACE-restricted, deliberately: somebody on that
list is not necessarily in `group.admin`, and gating the command on the ACE
would lock out the very people the list exists to admit. The check happens
inside the command, and it is the same `isAdmin` every admin callback runs
before it does anything — so the panel appearing is a courtesy and that
function is the actual boundary.

The boot line says which mode it is in.

## The admin window

`/eventadmin` opens its **own panel**, not a tab on `/event`. The two are used
at different moments by different people, and the admin surface had outgrown a
470px column shared with a squad list. It is 780px wide and nearly full height,
with Round and Zone side by side at the top and squads two abreast below.

Only one panel is open at a time — two NUI windows fighting over focus is a
player who cannot move and cannot see why. Opening either closes the other.

`/event` is now purely the player's: **Squads / My squad** and **Settings**.

Each area is its own block — round control, the zone, the scoreboard, the
squads and the stored things. Run down one column under hairlines they read as
one long list, and the scoreboard in particular vanished into the squads above
it.

Per member, on hover:

| | |
|---|---|
| **Return** | hand their own inventory back, no delay |
| **Revive** | on anybody down or out — the only route back into a running round |
| **Go to** | teleport yourself to them, behind them. The fade runs on *your* client, since you are the one moving |
| **Take out** | mark them eliminated without touching them. They stay standing; the round stops counting them |
| **Kill** | kill them where they stand, which eliminates them like any other death |

Take-out and kill are deliberately separate. One is a ruling, the other is a
bullet, and an admin usually wants the first and reaches for the second by
mistake.

**Invite a player** picks a latecomer out of everyone online who is not already
in a squad, then a squad to put them in. It sends them the same invite a leader
would, with the same prompt — an **invite, never a shove.** Joining wipes an
inventory, and the one rule this resource has never bent is that nobody is
wiped without reading what happens and pressing the button themselves. An admin
can reach anybody and pick any squad; they still cannot answer for them.

### The zone

A shrinking circle, the way a battle royale does it. It is what stops a
last-squad-standing round being decided by whoever hid furthest away.

```
Admin tab → Zone → Place here      stand in the middle of the arena, set a radius
                 → Raise zone      or just start a round; it goes up with it
                 → Close now       skip the wait and start shrinking
                 → Drop zone       take it down
```

Each phase holds, then closes to a smaller radius, and hurts anybody outside
for a little more each time. **That gradient is the point:** early on, being
caught out is a jog back; by the last circle it is thirty seconds to live. That
is what pushes a fight together instead of letting it spread out.

**The default schedule runs one hour to the second** — eight phases, each
taking a percentage off whatever the circle currently is:

| Phase | Holds | Closes over | Takes off | Damage/s | Ends at | From 1500 m |
|---|---|---|---|---|---|---|
| 1 | 8:00 | 4:20 | 30% | 1 | 12:20 | 1050 m |
| 2 | 7:00 | 3:50 | 29% | 2 | 23:10 | 745 m |
| 3 | 6:00 | 3:20 | 31% | 3 | 32:30 | 515 m |
| 4 | 5:00 | 2:50 | 33% | 5 | 40:20 | 345 m |
| 5 | 4:00 | 2:20 | 37% | 8 | 46:40 | 217 m |
| 6 | 3:20 | 2:00 | 45% | 11 | 52:00 | 119 m |
| 7 | 2:40 | 1:40 | 54% | 15 | 56:20 | 55 m |
| 8 | 2:10 | 1:30 | 75% | 20 | 60:00 | 14 m |

**Phases are ratios, not metres** (`to = 0.70`), and that matters more than it
sounds. Written as absolute sizes the schedule only ever suited the one arena
it was written for: place a 1000 m circle against a phase targeting 250 m and
it dumps 750 metres in a single shrink, and place a 300 m one and the first
four phases do nothing at all for forty minutes. As ratios the same curve fits
any arena you place. `radius` still works for a phase that should be a fixed
size regardless.

Gentle first — about 30% a phase — then sharper, so the last two close hard.
Eight phases rather than five because stretching five over an hour leaves
twelve-minute stretches where nothing moves; more phases means the circle is
always either about to close or closing.

That is the **zone's** clock, not the round's — the round ends when one squad
is left, which is usually sooner. After the last phase the circle stops where
it is and stays there, still doing 20 a second outside; it never closes to
nothing, and never goes tighter than `Config.Zone.minRadius`.

Each shrink re-centres somewhere inside the circle that is closing
(`Config.Zone.drift`), so the final ground is not always the middle of wherever
it was placed.

**Damage is decided and applied on the server.** The client draws the wall and
flashes the warning, and is never asked whether it is inside — a client that
lied about that would simply be immune to the entire idea, which is the one
thing a zone cannot survive.

| | |
|---|---|
| **On the map** | **two circles.** The filled red one is the ground you are standing on; the **white outline is where the next one is going**, and it is the one you navigate by. That is the battle-royale convention and the reason both are drawn at once. `Config.Zone.showNext = false` leaves only the red |
| **In the world** | a wall of tall overlapping cylinders along the arc nearest you, drawn from `wallDistance` (220 m) so you can watch it close on you. Only the near arc: the far side of a 400 m circle is behind you and out of draw range, and drawing the whole circumference would be thousands of markers a frame |
| **On screen** | a bar at the top with the phase and the countdown, and a flashing **OUTSIDE THE ZONE** while you are out of it |
| **Only participants see it** | the blips and the wall are drawn for the event, nobody else |

### Civilians who wander in

**Killed on the spot.** The arena is not a place to walk through while a round
is running. They get a notification telling them what happened, but not a
chance to leave — `Config.Zone.outsiderInstant = false` swaps that for a
warning and `outsiderGrace` seconds if you ever want the softer version.

**A round always gets a zone.** If nobody placed one, it goes up centred on the
average position of everyone kitted — around the fight, rather than around
wherever an admin last happened to stand.

The zone comes up **with** the round, not before it — a circle closing on people
still frozen for the countdown would be hurting them before they could move —
and it comes down when the round ends. It has no meaning once nobody is
fighting, and leaving it up would keep hurting people over nothing.

### Also on the Admin tab

* **Announce** — a line on every participant's screen. Running an event is
  mostly talking to people
* **Hold / Release** — freeze a squad for a briefing or on a start line
* **Revive** on any member who is down or out — the only route back into a
  running round, and it goes through `p_ambulancejob`'s own revive rather than
  a raw native, for the same reason the teleport goes through a screen fade
* **Scoreboard** — kills and deaths, worst state first, once anybody has scored

---

## Moving the HUDs

The Settings tab, or `/eventsettings` to open straight onto it.

No two people run the same HUDs, so where the squad list and the kill feed
should sit is not something config.lua can know — on a screen that already has
a bank balance in the top right, the feed lands straight on top of it. The
config values are therefore the **default**, not the rule. Whatever a player
sets in the panel is kept on their own machine and layered over the top.

Two tabs, one category at a time — **Squad list** and **Kill feed**. Both in one
column made the panel tall enough to cover the HUDs it exists to position, which
rather defeated the point. The underline slides between them, and the dot on
each tab says whether that HUD is currently switched on without having to open
it.

Per HUD: a master switch, then **side**, **height**, **inset** and **size**. The
squad list adds health bars and whether it shows before you are kitted; the
feed adds its style, rows on screen, row lifetime and whether your own kills are
highlighted. Turning the master switch off fades and disables everything under
it rather than leaving live controls beneath a HUD that is not on screen.

**There is no scrim and no full-screen blur.** Both hid the two HUDs being
positioned and turned every slider into a guess. The sheet carries its own
blur and shadow instead, so the corners of the screen stay sharp and fully lit
while they are being moved.

Some notes on the panel itself, since it is the only real interface in the
resource:

* **Pink is an accent, not a theme.** It appears on active states, the filled
  part of a slider, the primary button and the tab underline. Body labels are
  neutral. A panel where everything is the brand colour has no hierarchy left
  to spend.
* **Icons are 16px outline, one weight**, drawn inline — a different set from
  the kill feed's filled silhouettes on purpose. Those belong to the world
  layer and would be far too loud in a form.
* **Value readouts sit in a fixed column with tabular figures**, so a number
  never shifts its row while a slider is being dragged.
* **Save stays subdued until something actually changed**, and a dot appears in
  the header when it has. The panel never claims there is something to save
  when there is not.
* Sliders take arrow keys, and **shift+arrow for a fifth of a step**.

*Inset* is the one worth knowing about — it walks the HUD in from its side by a
percentage of screen width, so you can slide past somebody else's HUD without
having to move to the other side of the screen entirely.

Everything applies **live** as you drag it, with no round trip to the server.
Opening the panel puts a demo roster and three demo rows on screen if the event
is not running, so you are aiming at something rather than at an empty corner.

* **Save** writes it to your own machine (a KVP, not the database — it never
  reaches the server and nobody else's screen changes)
* **Cancel** or **ESC** puts everything back
* **Defaults** drops your settings and returns to the server's

`Config.SettingsCommand = false` removes the command, and the config values
become fixed for everybody.

---

## Admin

`/eventadmin`

* Every live squad with a one-line count: **N alive · N down · N waiting**
* Open one for the full roster — per member: alive with health %, DOWN, waiting
  (not kitted), or OFFLINE, plus their citizen id and server id. Click a member
  to return their held inventory
* **Ready everyone** — force the wipe-and-kit on anybody still waiting
* **Resupply the squad** · **End this squad**
* **Bring here** — every online member lands in a ring around you
* **Held inventories** — every open vault row, with **ORPHANED** flagged for
  gear whose event is already over. Click to hand it straight back
* **End every squad** — whole event down, all gear returned

### Bringing a squad without getting them banned

**The screen fade is the mechanism, not a transition.** WaveShield runs its
teleport detection on the *moved* player's own client, so a forced move looks
like that player cheating — they get banned, the admin does not. A move made
while their screen is faded out reads as authorised.

So the order in the client handler is load-bearing: fade fully out, **confirm
it is actually black**, leave any vehicle, freeze, move, wait for collision to
load, unfreeze, fade in. Roughly two and a half seconds. Shortening it to feel
snappier is what gets people banned. It is the same pattern `lofi_jailrelease`
uses on this server.

`Config.Teleport.exemptBag` is an optional second layer: if WaveShield is
configured to ignore violations for players carrying a named state bag, set the
bag name here and it goes on before the move and comes off
`exemptClearDelay` seconds after. `ac_eventwar` used `eventTeam` for this and
is no longer installed, so **check WaveShield's config before switching it on**
— a bag it does not know about does nothing.

> If you ever change this code: the flag goes on **before** the move and comes
> off **after**. ac_eventwar banned its entire event once by clearing it first
> and warping second.

An admin who is *inside* a squad can also deploy, kick, promote, lock and
disband it from the normal `/event` menu without being the leader.

---

## Install

1. Drop the folder in `resources/[activities]/lofi_event`.
2. Add to `server.cfg`, after `qb-core`, `ox_lib`, `ox_inventory` and
   `illenium-appearance`:

   ```
   ensure lofi_event
   ```

3. Restart. The two tables are created automatically — importing
   `sql/lofi_event.sql` is optional.

Admins are covered by the existing `add_ace group.admin command allow` in
`server.cfg`, which resolves `command.eventadmin` and `command.eventoutfit`.

### Files

```
config.lua        everything configurable, and the only place to configure it
server.lua        squad list, vault, loadout, lockdown, logging
client.lua        menus, outfit enforcement, blips, squad list
web/              the squad list and kill feed (display only), plus the
                  layout panel — the one part that takes focus, and only
                  while it is open
uniforms.json     fallback uniforms captured with /eventoutfit
sql/              the same DDL the resource creates itself
```

---

## Recovering a stuck inventory

`/eventadmin` → **Held inventories**, or click the member directly in a squad's
roster. Anything marked **ORPHANED** belongs to a player who is no longer in any
live squad.

If a restore reports that some items would not fit, the row is deliberately kept
and nothing is lost. Have the player empty some slots and run it again.
