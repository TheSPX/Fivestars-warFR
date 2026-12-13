<div align="center">

<img src="assets/banner.svg" alt="FIVESTARS WAR - last squad standing" width="100%"/>

<br/>

![FiveM](https://img.shields.io/badge/FiveM-resource-ff2e88?style=for-the-badge&labelColor=0a0610)
![Qbox](https://img.shields.io/badge/Qbox%20%2F%20QBCore-ready-9d4dff?style=for-the-badge&labelColor=0a0610)
![Lua](https://img.shields.io/badge/Lua-5.4-e11d2e?style=for-the-badge&labelColor=0a0610)
![NUI](https://img.shields.io/badge/NUI-HUD%20%2B%20panel-ff2e88?style=for-the-badge&labelColor=0a0610)

**Raise a squad. Wear the same kit. Outlive everyone else.**

</div>

<img src="assets/divider.svg" alt="" width="100%"/>

## What is this

**Fivestars War** is the event resource behind the FiveStars Roleplay deathmatch nights. Players run `/event`, form squads, get dressed in the leader's outfit and handed an identical loadout. A shrinking circle pushes everyone together. The last squad alive wins.

Nobody loses their real inventory, nobody fights with a better gun than anyone else, and an admin can run the whole night from one panel.

| Folder | What it is |
|---|---|
| [`Fivestars_war`](Fivestars_war) | The event resource. Full documentation is in its own [README](Fivestars_war/README.md). |

<img src="assets/divider.svg" alt="" width="100%"/>

## The life of a player

<img src="assets/flow.svg" alt="/event, join, kit, fight, leave" width="100%"/>

1. **`/event`** - create a squad. Whatever the leader is wearing becomes the squad outfit.
2. **Join** - joining *is* the kit. Outfit on, inventory vaulted, event loadout in hand, in one action. There is no ready step and no half-joined state.
3. **Fight** - same weapons, same ammo, same armor for every squad. Inventories are sealed both ways, so the event cannot print guns.
4. **Leave** - own clothes back at once, real inventory back after a 60 second delay, and never while you are in a fight (30 second combat lock).

<img src="assets/divider.svg" alt="" width="100%"/>

## The HUD

<table>
<tr>
<td width="40%" align="center">
<img src="assets/squad-hud.svg" alt="Squad list HUD" width="100%"/>
<br/><sub><b>Squad list</b> - coloured rail, numbered slots, server-side health bars</sub>
</td>
<td width="60%" align="center">
<img src="assets/killfeed.svg" alt="Kill feed" width="100%"/>
<br/><sub><b>Kill feed</b> - killer, weapon, victim. Visible only to people in the event.</sub>
</td>
</tr>
</table>

* Health is read **on the server** from each ped, so a teammate across the map still shows correctly.
* Weapon icons come straight from `ox_inventory`. Add a weapon to the server and its icon appears in the feed.
* Each player moves and resizes both HUDs with `/eventsettings`. Nothing leaves their machine.

<img src="assets/divider.svg" alt="" width="100%"/>

## The circle

<img src="assets/zone-phases.svg" alt="Eight shrinking zone phases over one hour" width="100%"/>

A battle-royale zone with eight phases across one hour. Early on, being caught outside is a jog back. By the last circle it is thirty seconds to live.

* Phases are **ratios, not metres**, so the same curve fits any arena you place.
* Damage is decided and applied **on the server**. A client cannot opt out of it.
* The map shows two circles: the red one you stand on, and the white outline where the next one goes.
* Civilians who wander into a live arena are removed on the spot.

<img src="assets/divider.svg" alt="" width="100%"/>

## Supply drops

<table>
<tr>
<td width="50%" align="center"><img src="assets/supply-drop.svg" alt="Supply drop parachuting in" width="100%"/></td>
<td width="50%" valign="middle">

An admin picks a spot on the arena map, lists the items, and calls it in.

* A parachute crate falls for 25 seconds onto that spot.
* Everyone in the event is told where and when.
* Reach it, stand within 3 m, open it.
* The crate and its contents are removed after 10 minutes.
* One drop at a time, decided entirely on the server.

</td>
</tr>
</table>

<img src="assets/divider.svg" alt="" width="100%"/>

## Rules the resource enforces

| Rule | Why |
|---|---|
| **Joining is the kit** | A squad member holding their own rifle in a pistol fight is the loophole this resource exists to close. |
| **Vault first, wipe second** | The inventory is written to the vault and read back before anything is deleted. If that fails, the join fails. |
| **Leaving costs something** | Combat lock plus a return delay stops the "lose the fight, leave, grab your own rifle" swap. |
| **Disconnecting is not a third exit** | A seat is held for 10 minutes, but only twice. After that the next disconnect drops you from the squad. |
| **Sealed inventories** | Nothing can leave or enter a kitted inventory, so the event cannot duplicate weapons. |
| **Off duty on join** | An on-duty officer or medic in a deathmatch is on dispatch lists and can revive the eliminated. |
| **Death is final** | In a live round, going down eliminates you. Only an admin can put you back. Elimination is decided from server-read health. |
| **Consent first** | Joining shows the exact kit, the storage promise and both leave rules. The player presses the button. |

<img src="assets/divider.svg" alt="" width="100%"/>

## Commands

| Command | Who | What |
|---|---|---|
| `/event` | everyone | Squads, your squad, settings |
| `/eventsettings` | everyone | Move and resize the squad list and kill feed |
| `/eventadmin` | admins | Run the event: rounds, zone, drops, squads, held inventories |
| `/eventoutfit` | admins | Fallback uniform library |
| `/eventsim` | admins | Stand up fake squads and play a real round against them |
| `/eventmock` | admins | Fill your own panel with fake squads (draw only) |
| `/eventfeed` | admins | Draw fake kill-feed rows on your own screen |
| `/eventsolo` | admins | Solo test mode, run a round alone |

<img src="assets/divider.svg" alt="" width="100%"/>

## Install

Requires `qb-core`, `ox_lib`, `ox_inventory`, `oxmysql` and `illenium-appearance`.

```bash
cd resources/[x7]
git clone https://github.com/TheSPX/fivestars-resources.git
```

```cfg
# server.cfg, after the dependencies
ensure Fivestars_war
```

The database tables are created automatically on first start. To update: `git pull`, then restart the resource.

Admins are set by Rockstar licence in `Config.AdminLicenses`. Run `/eventid` in game and read the licence from the server console.

## Credits

* Built for **FiveStars Roleplay**.
* Non-weapon kill-feed icons are by Lorc, Delapouite, Sbed and Carl Olsen from [game-icons.net](https://game-icons.net), used under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). Per-icon credits are in the header of `Fivestars_war/web/app.js`.

<br/>

<img src="assets/footer.svg" alt="Last squad standing" width="100%"/>
