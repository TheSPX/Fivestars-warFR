-- ═══════════════════════════════════════════════════════════════════════════
--  lofi_event — client
--
--  Menus, the squad outfit, the blips and the squad list. Every decision is the
--  server's: this file asks for state, draws it, and sends button presses back.
--  The one thing it decides on its own is what the player's ped is wearing,
--  because that is the only place the answer lives.
--
--  The outfit is whatever the squad leader had on. It is applied over the
--  player's clothes and never touches face, hair, body or tattoos — only the
--  slots in Config.UniformComponents. What was in those slots beforehand is
--  snapshotted and put back when they leave.
-- ═══════════════════════════════════════════════════════════════════════════

local Squad = nil       -- last roster the server pushed, or nil
local Outfit = nil      -- squad outfit payload, or nil when not wearing one
local Snapshot = nil    -- what the outfit slots held before it went on
local Blips = {}        -- [serverId] = blip handle
local hudVisible = false
local lastShot = 0      -- GetGameTimer() of the last shot we saw ourselves fire

---How long after firing we still report ourselves as in combat. Deliberately
---short and NOT Config.Leave.combatLock: the server stamps its own clock the
---moment we say yes, so reporting a long window here would let one shot keep
---re-stamping the lock and nobody could ever leave.
local COMBAT_REPORT_WINDOW = 5000

local FEMALE = `mp_f_freemode_01`

-- ── Small helpers ─────────────────────────────────────────────────────────

local function notify(type, description, title)
    lib.notify({ type = type, title = title or 'Event', description = description })
end

---Server answers are always { ok = boolean, message = string }.
local function report(result)
    if not result then
        notify('error', 'No response from the server.')
        return false
    end

    notify(result.ok and 'success' or 'error', result.message or (result.ok and 'Done.' or 'That did not work.'))

    return result.ok
end

local function copyList(list)
    local out = {}

    for i = 1, #list do
        local copy = {}
        for k, v in pairs(list[i]) do copy[k] = v end
        out[i] = copy
    end

    return out
end

-- ── UI settings ───────────────────────────────────────────────────────────
--
--  Where the two HUDs sit and how big they are is a matter of what else is on
--  the player's screen, and no two people run the same HUDs. So config.lua is
--  the DEFAULT, not the rule: whatever the player sets in /eventsettings is
--  kept on their own machine and layered over the top.
--
--  Only layout and personal visibility live here. Everything with a rule
--  attached to it — who is allowed to see a kill, how long a row lives before
--  it is a lie, whether the feed exists at all — stays on the server.

local PREFS_KEY = 'lofi_event:ui'

local Prefs = { hud = {}, feed = {} }
local settingsOpen = false

---nil means "not set", which is not the same as false.
local function pick(value, fallback)
    if value == nil then return fallback end
    return value
end

local function clamp(value, low, high, fallback)
    if type(value) ~= 'number' then return fallback end
    return math.max(low, math.min(high, value))
end

---Anything that is not one of the two sides is not a side. A saved preference
---from an older build, or a hand-edited KVP, falls back to the config.
local function sideOf(value, fallback)
    if value == 'left' or value == 'right' then return value end
    return fallback == 'left' and 'left' or 'right'
end

local function hudSettings()
    local base = Config.Hud or {}
    local mine = Prefs.hud or {}

    return {
        enabled = pick(mine.enabled, base.enabled) and true or false,
        side = sideOf(mine.side, base.side),
        -- Percent of screen height, and it places the MIDDLE of the block, not
        -- its top edge — so 50 is centred. 8-92 rather than 0-92 for that
        -- reason: at 0 half the list would sit above the top of the screen.
        top = clamp(mine.top, 8, 92, base.top),
        -- Percent of screen width in from that side, so a HUD can be walked
        -- past somebody else's without having to change sides.
        edge = clamp(mine.edge, 0, 40, 0),
        scale = clamp(mine.scale, 0.6, 1.8, base.scale),
        showHealth = pick(mine.showHealth, base.showHealth) and true or false,
        showInLobby = pick(mine.showInLobby, base.showInLobby) and true or false,
    }
end

local function feedSettings()
    local base = Config.KillFeed or {}
    local mine = Prefs.feed or {}

    local style = mine.style or base.style

    return {
        enabled = pick(mine.enabled, base.enabled) and true or false,
        style = style == 'classic' and 'classic' or 'icons',
        side = sideOf(mine.side, base.side),
        -- The middle of the stack, as above.
        top = clamp(mine.top, 8, 92, base.top),
        edge = clamp(mine.edge, 0, 40, 0),
        scale = clamp(mine.scale, 0.6, 1.8, base.scale),
        rows = math.floor(clamp(mine.rows, 1, 10, base.rows) + 0.5),
        lifetime = clamp(mine.lifetime, 2, 30, base.lifetime),
        highlightMe = pick(mine.highlightMe, base.highlightMe ~= false) and true or false,
    }
end

---Everything the page needs to lay itself out, in one shape. The page holds
---this and applies it on every render, so a roster push cannot undo a slider
---the player is in the middle of dragging.
local function uiSettings()
    return { hud = hudSettings(), feed = feedSettings() }
end

local function pushSettings()
    SendNUIMessage({ action = 'ui', data = uiSettings() })
    SendNUIMessage({ action = 'theme', christmas = Config.Christmas == true })
end

---KVP is the only client-side store there is — a resource cannot write its own
---folder from the client and this must never reach the server. But WaveShield
---sandboxes the global namespace on this server and the KVP natives come back
---NIL in resource scope, so calling one is not a failed write, it is a hard
---error out of whatever thread called it.
---
---That mattered in exactly one place and it was the worst one: savePrefs() sits
---one line ABOVE closeSettings() in the uiSave callback, so an error there ends
---the callback with NUI focus still held — the player cannot move, cannot see
---why, and has nothing to press. Losing the layout between sessions is a
---nuisance; losing the mouse mid-event is not.
local HasKvp = type(GetResourceKvpString) == 'function' and type(SetResourceKvp) == 'function'

local function loadPrefs()
    if not HasKvp then return end

    local got, raw = pcall(GetResourceKvpString, PREFS_KEY)
    if not got or not raw then return end

    local ok, data = pcall(json.decode, raw)
    if not ok or type(data) ~= 'table' then return end

    Prefs.hud = type(data.hud) == 'table' and data.hud or {}
    Prefs.feed = type(data.feed) == 'table' and data.feed or {}
end

---Returns whether it actually persisted, so the panel can tell the player the
---truth rather than claiming a save that did not happen.
local function savePrefs()
    if not HasKvp then return false end

    return (pcall(SetResourceKvp, PREFS_KEY, json.encode(Prefs)))
end

-- ── Dialogs ───────────────────────────────────────────────────────────────
--
--  prism_uipack replaces ox_lib's inputDialog and alertDialog (server.cfg only
--  exempts notify, textUI and radial from its overrides), and both of its
--  implementations latch on a module-local promise:
--
--      function InputDialog(...)  if input then return end  ...
--
--  That promise is cleared by ONE thing: the NUI callback that fires when the
--  box is submitted or cancelled. If a dialog is ever dismissed without that
--  callback landing — a NUI reload, a resource restart with the box open, a
--  focus loss — the latch is stuck forever and every later dialog returns nil
--  the instant it is called. The caller sees "user cancelled", reopens the
--  menu, and to the player absolutely nothing happens.
--
--  Clearing first makes that state unreachable: close* is a no-op when nothing
--  is open, and resolves the stale promise when something is.
--
--  The Wait(0) matters just as much. These run inside a context menu's
--  onSelect, which prism calls immediately after `Utils.resetNuiFocus()` in the
--  same frame. Opening a dialog before that reset has settled can leave the box
--  on screen with no keyboard focus — visible, but it swallows nothing you
--  type. One frame of daylight avoids it.

local function askInput(heading, rows)
    lib.closeInputDialog()
    Wait(0)

    return lib.inputDialog(heading, rows)
end

local function askConfirm(data)
    lib.closeAlertDialog()
    Wait(0)

    return lib.alertDialog(data)
end

local function bodyType()
    return GetEntityModel(PlayerPedId()) == FEMALE and 'female' or 'male'
end

-- ── The squad outfit ──────────────────────────────────────────────────────

---Which half of the payload this player actually wears.
---
---Male and female drawable ids are unrelated, so a leader's numbers do not
---render as the same clothes on the other body type. Config.CrossBodyType says
---what to do about it and the decision is made here, because only the client
---knows which ped model the player is on.
local function outfitHalf()
    if not Outfit then return nil end

    local mine = bodyType()
    local leader = Outfit.leader

    if leader and leader[mine] and leader[mine].components then return leader[mine] end

    local mode = Outfit.mode or 'fallback'

    if mode == 'skip' then return nil end

    if mode == 'fallback' then
        local fallback = Outfit.fallback

        if fallback and fallback[mine] and fallback[mine].components then return fallback[mine] end
        -- No half for this body type: fall through to the leader's numbers
        -- rather than leaving one person out of uniform.
    end

    local other = mine == 'male' and 'female' or 'male'

    return leader and leader[other] or nil
end

---Read the slots the outfit owns straight off the ped. Used to capture the
---leader's clothes, to remember the player's own, and to detect drift.
local function readSlots()
    local ped = PlayerPedId()
    local components, props = {}, {}

    for i = 1, #Config.UniformComponents do
        local id = Config.UniformComponents[i]

        components[#components + 1] = {
            component_id = id,
            drawable = GetPedDrawableVariation(ped, id),
            texture = GetPedTextureVariation(ped, id),
        }
    end

    for i = 1, #Config.UniformProps do
        local id = Config.UniformProps[i]

        props[#props + 1] = {
            prop_id = id,
            drawable = GetPedPropIndex(ped, id),
            texture = GetPedPropTextureIndex(ped, id),
        }
    end

    return { components = components, props = props }
end

local function applyHalf(half)
    if not half then return end

    local ped = PlayerPedId()

    -- illenium-appearance clamps out-of-range values by writing back into the
    -- table it is given, so it gets copies — the outfit itself stays pristine.
    exports['illenium-appearance']:setPedComponents(ped, copyList(half.components or {}))
    exports['illenium-appearance']:setPedProps(ped, copyList(half.props or {}))
end

---True when the ped is not wearing what the outfit says it should be. Cheap
---enough to run on a timer: a handful of natives, no allocation.
local function outfitDrifted(half)
    local ped = PlayerPedId()

    for i = 1, #(half.components or {}) do
        local c = half.components[i]

        if GetPedDrawableVariation(ped, c.component_id) ~= c.drawable
            or GetPedTextureVariation(ped, c.component_id) ~= c.texture then
            return true
        end
    end

    for i = 1, #(half.props or {}) do
        local p = half.props[i]
        local current = GetPedPropIndex(ped, p.prop_id)

        if p.drawable < 0 then
            if current ~= -1 then return true end
        elseif current ~= p.drawable or GetPedPropTextureIndex(ped, p.prop_id) ~= p.texture then
            return true
        end
    end

    return false
end

local function wearOutfit(payload)
    -- Only snapshot the first time — a leader re-capturing mid-event must not
    -- overwrite the player's real clothes with the previous squad outfit.
    if not Snapshot then Snapshot = readSlots() end

    Outfit = payload

    local half = outfitHalf()

    if half then
        applyHalf(half)
    else
        notify('info', 'The squad outfit has nothing for your character\'s body type, so you keep your own clothes.')
    end
end

local function removeOutfit()
    local had = Outfit ~= nil

    Outfit = nil

    if not had then
        Snapshot = nil
        return
    end

    if Config.RestoreMethod == 'snapshot' and Snapshot then
        applyHalf(Snapshot)
    else
        -- Pulls their saved skin back out of the database. Slower, and it undoes
        -- anything they changed without saving, but it cannot get stuck.
        TriggerEvent('illenium-appearance:client:reloadSkin')
    end

    Snapshot = nil
end

---Re-apply the outfit whenever anything takes it off: a clothing store, a job
---outfit, a respawn, a ped swap. This is the difference between the outfit
---being forced and being suggested.
CreateThread(function()
    while true do
        local wait = 1000

        if Outfit and Config.EnforceUniform then
            wait = Config.EnforceInterval

            local half = outfitHalf()

            if half and outfitDrifted(half) then applyHalf(half) end
        end

        Wait(wait)
    end
end)

RegisterNetEvent('lofi_event:outfit', function(payload)
    if payload then wearOutfit(payload) else removeOutfit() end
end)

---The server asks for this when a squad is created or the leader re-captures.
lib.callback.register('lofi_event:captureOutfit', function()
    local slots = readSlots()

    return {
        gender = bodyType(),
        components = slots.components,
        props = slots.props,
    }
end)

RegisterNetEvent('lofi_event:setVitals', function(health, armour)
    local ped = PlayerPedId()

    if health then SetEntityHealth(ped, math.max(100, math.min(200, health))) end
    if armour then SetPedArmour(ped, math.max(0, math.min(100, armour))) end
end)

RegisterNetEvent('lofi_event:notify', function(data)
    if type(data) ~= 'table' then return end

    lib.notify({
        type = data.type or 'info',
        title = data.title or 'Event',
        description = data.description,
    })
end)

-- ── Squad list & blips ────────────────────────────────────────────────────

local function clearBlips()
    for sid, blip in pairs(Blips) do
        if DoesBlipExist(blip) then RemoveBlip(blip) end
        Blips[sid] = nil
    end
end

local function hudPayload()
    if not Squad then return nil end

    local members = {}

    for i = 1, #Squad.members do
        local member = Squad.members[i]

        members[i] = {
            slot = member.slot or i,
            name = member.name,
            sid = member.sid,
            leader = member.leader,
            ready = member.ready,
            online = member.online,
            graceLeft = member.graceLeft,
            me = member.me,
            health = member.health,
            armor = member.armor,
            kills = member.kills,
            dead = member.dead,
            eliminated = member.eliminated,
        }
    end

    -- Layout is NOT sent with the roster any more. The page holds the player's
    -- own settings and applies them on every render, so a push landing while a
    -- slider is being dragged cannot yank the HUD back to the config values.
    return {
        name = Squad.name,
        state = Squad.state,
        color = Squad.colorHex,
        count = Squad.count,
        size = Squad.size,
        members = members,
    }
end

local function refreshHud()
    local hud = hudSettings()

    if not hud.enabled then
        if hudVisible then
            SendNUIMessage({ action = 'hide' })
            hudVisible = false
        end

        return
    end

    local show = Squad ~= nil and (hud.showInLobby or Squad.state == 'active')

    if not show then
        if hudVisible then
            SendNUIMessage({ action = 'hide' })
            hudVisible = false
        end

        return
    end

    SendNUIMessage({ action = 'squad', data = hudPayload() })
    hudVisible = true
end

-- Voice indicator for the squad list: who in the squad is talking right now.
-- Only sends when the set changes, so a quiet squad costs one cheap loop.
CreateThread(function()
    local last = ''

    while true do
        if hudVisible and Squad and Squad.members then
            local talking, key = {}, {}

            for i = 1, #Squad.members do
                local sid = Squad.members[i].sid
                if sid then
                    local player = GetPlayerFromServerId(sid)
                    if player ~= -1 and NetworkIsPlayerTalking(player) then
                        talking[#talking + 1] = sid
                        key[#key + 1] = tostring(sid)
                    end
                end
            end

            local sig = table.concat(key, ',')
            if sig ~= last then
                last = sig
                SendNUIMessage({ action = 'squadTalk', data = talking })
            end

            Wait(200)
        else
            last = ''
            Wait(1000)
        end
    end
end)

local function refreshBlips()
    if not Config.Blips.enabled then return clearBlips() end

    if not Squad then return clearBlips() end

    local wanted = {}

    for i = 1, #Squad.members do
        local member = Squad.members[i]
        local show = member.online and member.sid and not member.me
            and (not Config.Blips.onlyWhenReady or member.ready)

        if show then
            local playerId = GetPlayerFromServerId(member.sid)

            if playerId ~= -1 then
                wanted[member.sid] = true

                local blip = Blips[member.sid]

                if not blip or not DoesBlipExist(blip) then
                    blip = AddBlipForEntity(GetPlayerPed(playerId))

                    SetBlipSprite(blip, Config.Blips.sprite)
                    SetBlipScale(blip, Config.Blips.scale + 0.0)
                    SetBlipAsShortRange(blip, false)
                    SetBlipCategory(blip, 7)

                    BeginTextCommandSetBlipName('STRING')
                    AddTextComponentSubstringPlayerName(member.name)
                    EndTextCommandSetBlipName(blip)

                    Blips[member.sid] = blip
                end

                SetBlipColour(blip, Squad.blipColor or 0)
            end
        end
    end

    for sid, blip in pairs(Blips) do
        if not wanted[sid] then
            if DoesBlipExist(blip) then RemoveBlip(blip) end
            Blips[sid] = nil
        end
    end
end

RegisterNetEvent('lofi_event:squad', function(data)
    local had = Squad ~= nil

    Squad = data or nil

    if not Squad then
        clearBlips()

        -- Leaving takes the feed with it. Rows left hanging on screen after the
        -- event is over read as though it is still running.
        if had then SendNUIMessage({ action = 'killclear' }) end
    end

    refreshHud()
    refreshBlips()

    -- Declared further down, so this is nil until the hub section has loaded.
    if NudgeHub then NudgeHub() end
end)

---Health and presence on a faster tick than the full roster, so the bars move
---and the offline countdown ticks without re-rendering the list.
RegisterNetEvent('lofi_event:vitals', function(vitals)
    if not Squad or type(vitals) ~= 'table' then return end

    local presenceChanged = false

    for i = 1, #vitals do
        local entry = vitals[i]
        local member = Squad.members[entry.slot]

        if member then
            if member.online ~= entry.online then presenceChanged = true end

            member.health = entry.health
            member.dead = entry.dead
            member.eliminated = entry.eliminated
            member.online = entry.online
            member.graceLeft = entry.graceLeft
        end
    end

    refreshHud()

    -- Somebody appeared or vanished: their blip has to follow. The roster push
    -- normally covers this, but the tick sees it first.
    if presenceChanged then refreshBlips() end
end)

---Blips follow players in and out of streaming range without the server saying
---anything, so they get a slow tick of their own.
CreateThread(function()
    while true do
        Wait(3000)
        if Squad then refreshBlips() end
    end
end)

-- ── The kill feed ─────────────────────────────────────────────────────────
--
--  Who killed you and with what is written on your own ped and nowhere else —
--  GetPedSourceOfDeath and GetPedCauseOfDeath only answer for a ped this client
--  owns. So the report has to start here. The server treats it as a claim: it
--  confirms you are actually down before anything reaches anybody's screen, and
--  looks the killer's name up itself rather than taking it from us.

---The last thing that hurt us, and when.
---
---GetPedSourceOfDeath only answers once the ped has actually DIED. On this
---server it often has not: p_ambulancejob catches you at low health and puts
---you in the downed state with the ped still alive, so both death natives come
---back empty and the feed would say "DIED" with nobody's name against it.
---
---This is the answer to that. CEventNetworkEntityDamage fires for every hit,
---fatal or not, and its second argument is the attacker — the one index in that
---event everybody agrees on. The weapon still comes from the death natives when
---they have it, and from the attacker's drawn weapon when they do not.
local lastDamage = { attacker = 0, at = 0 }

local DAMAGE_MEMORY = 15000   -- ms a hit still counts as the thing that did it

AddEventHandler('gameEventTriggered', function(name, args)
    if name ~= 'CEventNetworkEntityDamage' then return end
    if not Squad or not Config.KillFeed or not Config.KillFeed.enabled then return end

    local victim, attacker = args[1], args[2]

    if victim ~= PlayerPedId() then return end
    if not attacker or attacker == 0 or not DoesEntityExist(attacker) then return end

    lastDamage.attacker = attacker
    lastDamage.at = GetGameTimer()
end)

---Read the death off our own ped and hand it to the server.
local function reportDeath()
    local ped = PlayerPedId()

    local cause = GetPedCauseOfDeath(ped)
    local killerEntity = GetPedSourceOfDeath(ped)

    -- GetPedSourceOfDeath comes back empty for some kills the network layer
    -- still attributes, so the player-killer native is the second try.
    if killerEntity == 0 or not DoesEntityExist(killerEntity) then
        local fallback = NetworkGetEntityKillerOfPlayer(PlayerId())

        if fallback and fallback ~= 0 and fallback ~= -1 and DoesEntityExist(fallback) then
            killerEntity = fallback
        end
    end

    -- Still nothing: we were downed rather than killed. Whoever hit us last is
    -- the answer, as long as it was recent enough to be this fight.
    if (killerEntity == 0 or not DoesEntityExist(killerEntity))
        and lastDamage.attacker ~= 0
        and (GetGameTimer() - lastDamage.at) < DAMAGE_MEMORY
        and DoesEntityExist(lastDamage.attacker) then
        killerEntity = lastDamage.attacker
    end

    local killerSid

    if killerEntity ~= 0 and DoesEntityExist(killerEntity) then
        -- Run over: the thing that killed you is the car. The name anybody
        -- wants to read is the one behind the wheel.
        if IsEntityAVehicle(killerEntity) then
            local driver = GetPedInVehicleSeat(killerEntity, -1)

            if driver ~= 0 and DoesEntityExist(driver) then killerEntity = driver end
        end

        if IsEntityAPed(killerEntity) and IsPedAPlayer(killerEntity) then
            local index = NetworkGetPlayerIndexFromPed(killerEntity)

            if index and index ~= -1 then killerSid = GetPlayerServerId(index) end
        end

        -- Downed rather than killed, so the death natives had no weapon either.
        -- What the killer is holding is the best answer available, and it is the
        -- right one in every case except a swap in the second after the shot.
        if (not cause or cause == 0) and IsEntityAPed(killerEntity) then
            cause = GetSelectedPedWeapon(killerEntity)
        end
    end

    TriggerServerEvent('lofi_event:death', { killer = killerSid, cause = cause })

    -- Spent. Without this the same hit could be blamed for a later death that
    -- the natives also could not explain.
    lastDamage.attacker = 0
    lastDamage.at = 0
end

---Only ticks while we are in a squad, and only reports the EDGE — the frame we
---go down. A player who lies there downed for a minute is one row, not sixty.
CreateThread(function()
    local wasDead = false

    while true do
        local wait = 1000

        if Squad and Config.KillFeed and Config.KillFeed.enabled then
            -- The same definition of "down" the rest of the resource uses:
            -- p_ambulancejob's statebag as well as the ped itself, because a
            -- downed player is not always a dead one.
            local state = LocalPlayer.state
            local dead = IsPedDeadOrDying(PlayerPedId(), true)
                or state.isDead == true or state.dead == true

            if dead then
                if not wasDead then
                    wasDead = true
                    reportDeath()
                end

                wait = 500
            else
                wasDead = false
                wait = 250
            end
        else
            wasDead = false
        end

        Wait(wait)
    end
end)

RegisterNetEvent('lofi_event:kill', function(row)
    if not Config.KillFeed or not Config.KillFeed.enabled then return end
    if type(row) ~= 'table' then return end

    -- The feed belongs to the event. The server already only sends to people in
    -- a squad, and this is the second lock on the same door: a row that arrives
    -- while we are not in one is not drawn. `test` rows from /eventfeed and the
    -- settings preview are the deliberate exception — they exist precisely to
    -- be looked at when there is no event running.
    if not row.test and not Squad then return end

    -- The sound comes BEFORE the personal feed toggle: somebody who has turned
    -- the rows off has turned off a HUD, not the confirmation that they hit
    -- what they were aiming at.
    if not row.test then
        if row.mine == 'killer' then
            PlaySoundFrontend(-1, 'Hit_Out', 'Player_Switch_Custom_Sound_Set', true)
        elseif row.mine == 'victim' then
            PlaySoundFrontend(-1, 'ScreenFlash', 'WastedSounds', true)
        end
    end

    -- Personal toggle. The server decides who is allowed to see a kill; this
    -- only decides whether this player wants the rows on their screen.
    if not feedSettings().enabled then return end

    SendNUIMessage({ action = 'kill', data = row })
end)

-- ── State the server asks us for ──────────────────────────────────────────

---Watch for us firing, so "I am shooting at people" can be reported alongside
---"I am being shot at", which the server already sees for itself in the health
---it reads off our ped. Only runs while we are actually in a squad, and it is
---two natives per tick — cheaper than the blip refresh next to it.
CreateThread(function()
    while true do
        local wait = 1000

        if Squad then
            -- 100ms rather than something lazier: a single pistol shot only
            -- reads as "shooting" for a few frames, and a burst of one is
            -- exactly what somebody about to run away fires.
            wait = 100

            local ped = PlayerPedId()

            if IsPedShooting(ped) or IsPedInMeleeCombat(ped) then
                lastShot = GetGameTimer()
            end
        end

        Wait(wait)
    end
end)

---The statebags this reads are the ones actually used on this server:
---`isDead` is set by p_ambulancejob, `isCuffed` by origen_police. The extra
---spellings are there so a resource swap does not silently disable the check.
---
---The server checks the same replicated statebags itself before trusting this,
---so a client that lies here still cannot join while it is downed. `inCombat` is
---the same deal: it only ever ADDS to the combat lock, because the stamp that
---actually holds somebody in a fight is made server-side off their health.
lib.callback.register('lofi_event:playerState', function()
    local ped = PlayerPedId()
    local state = LocalPlayer.state

    return {
        dead = IsPedDeadOrDying(ped, true) or state.isDead == true or state.dead == true,
        cuffed = state.isCuffed == true or state.cuffed == true or state.handcuffed == true,
        inVehicle = IsPedInAnyVehicle(ped, false),
        inCombat = (GetGameTimer() - lastShot) < COMBAT_REPORT_WINDOW,
    }
end)

-- ── Menus ─────────────────────────────────────────────────────────────────

local openMenu   -- forward declaration, the submenus reopen the main one
local kitPrompt  -- ditto: create and join both confirm the wipe before sending

local function fetchState()
    return lib.callback.await('lofi_event:getState', false)
end

local function createSquad(state)
    local input = askInput('Create a squad', {
        { type = 'input', label = 'Squad name', required = true, max = Config.NameMaxLength, icon = 'flag' },
        { type = 'number', label = 'Max members', default = state.maxSize, min = 1, max = state.maxSize, icon = 'users' },
        { type = 'input', label = 'Password', description = 'Leave empty for an open squad', password = true, icon = 'lock' },
    })

    if not input then return end

    -- Creating a squad kits the leader too, so the leader agrees to the wipe on
    -- exactly the same terms as everybody they are about to invite.
    if state.kitOnJoin and not kitPrompt(state.loadout, 'Create the squad', 'Create',
        state.returnDelay, state.combatLock) then
        return openMenu()
    end

    report(lib.callback.await('lofi_event:create', false, {
        name = input[1],
        size = input[2],
        password = input[3],
    }))

    openMenu()
end

local function joinList(state)
    local options = {}

    for i = 1, #state.list do
        local squad = state.list[i]
        local full = squad.count >= squad.size

        -- A greyed-out row that does not say WHY is indistinguishable from a
        -- broken one, so the reason goes in the description.
        local why = full and 'FULL' or (not squad.open and 'LOCKED') or nil

        options[i] = {
            title = squad.name,
            description = why
                and ('%s · %d/%d · led by %s'):format(why, squad.count, squad.size, squad.leaderName)
                or ('%d/%d · led by %s%s%s'):format(squad.count, squad.size, squad.leaderName,
                    squad.hasPassword and ' · password' or '',
                    squad.state == 'active' and ' · in the fight' or ''),
            icon = squad.hasPassword and 'lock' or 'user-group',
            iconColor = squad.colorHex,
            disabled = full or not squad.open,
            onSelect = function()
                local password

                if squad.hasPassword then
                    local input = askInput(squad.name, {
                        { type = 'input', label = 'Password', password = true, required = true },
                    })

                    if not input then return openMenu() end

                    password = input[1]
                end

                -- Joining IS the wipe now, so the confirm goes here rather than
                -- on a "Ready up" button that no longer exists.
                if state.kitOnJoin and not kitPrompt(state.loadout, ('Join %s'):format(squad.name), 'Join',
                    state.returnDelay, state.combatLock) then
                    return openMenu()
                end

                report(lib.callback.await('lofi_event:join', false, squad.id, password))
                openMenu()
            end,
        }
    end

    if #options == 0 then
        options[1] = { title = 'No squads yet', description = 'Create one instead', disabled = true }
    end

    lib.registerContext({
        id = 'lofi_event_join',
        title = 'Join a squad',
        menu = 'lofi_event_main',
        options = options,
    })

    lib.showContext('lofi_event_join')
end

---Doubles as the plain roster for members: without the leader's permissions the
---rows are read-only, so nobody is offered a button the server would refuse.
local function roster(state)
    local squad = state.squad
    local isLeader = squad.isLeader
    local options = {}

    for i = 1, #squad.members do
        local member = squad.members[i]

        -- Offline first, and with the countdown: "are they coming back" is the
        -- question, and "Offline" on its own does not answer it.
        local status = not member.online
                and (((member.graceLeft or 0) > 0)
                    and ('OFFLINE · seat held %d:%02d'):format(member.graceLeft // 60, member.graceLeft % 60)
                    or 'OFFLINE · seat expiring')
            or not member.ready and 'Waiting'
            or member.dead and 'DOWN'
            or ('Alive · %d%%'):format(member.health or 100)

        local row = {
            title = ('%d. %s'):format(member.slot, member.name),
            description = ('%s%s'):format(member.leader and 'Leader · ' or '', status),
            icon = member.leader and 'crown'
                or (not member.online and 'plug-circle-xmark')
                or (member.dead and 'skull')
                or 'user',
            iconColor = not member.online and '#8a8a95'
                or member.dead and '#ff4d4d'
                or (member.me and squad.colorHex or nil),
            metadata = { { label = 'Citizen ID', value = member.cid } },
        }

        -- Only shown once somebody has actually relogged. A "0/2" against every
        -- name is noise; a "2/2" against one name is the leader finding out who
        -- keeps pulling the plug when the shooting starts.
        if (member.rejoinLimit or 0) > 0 and (member.rejoins or 0) > 0 then
            row.metadata[#row.metadata + 1] = {
                label = 'Reconnects',
                value = ('%d/%d used'):format(member.rejoins, member.rejoinLimit),
            }
        end

        if isLeader and not member.me then
            row.onSelect = function()
                lib.registerContext({
                    id = 'lofi_event_member',
                    title = member.name,
                    menu = 'lofi_event_roster',
                    options = {
                        {
                            title = 'Make leader',
                            description = 'Hand the squad over',
                            icon = 'crown',
                            disabled = not member.online,
                            onSelect = function()
                                report(lib.callback.await('lofi_event:promote', false, member.cid))
                                openMenu()
                            end,
                        },
                        {
                            title = 'Resupply',
                            description = member.ready and 'Reset them to a full loadout' or 'They have not readied up',
                            icon = 'box-open',
                            disabled = not member.ready or not member.online,
                            onSelect = function()
                                report(lib.callback.await('lofi_event:resupply', false, member.cid))
                                openMenu()
                            end,
                        },
                        {
                            title = 'Remove from squad',
                            description = 'Their own inventory is returned',
                            icon = 'user-minus',
                            onSelect = function()
                                report(lib.callback.await('lofi_event:kick', false, member.cid))
                                openMenu()
                            end,
                        },
                    },
                })

                lib.showContext('lofi_event_member')
            end
        else
            row.readOnly = true
        end

        options[#options + 1] = row
    end

    lib.registerContext({
        id = 'lofi_event_roster',
        title = ('%s — %d/%d'):format(squad.name, squad.count, squad.size),
        menu = 'lofi_event_main',
        options = options,
    })

    lib.showContext('lofi_event_roster')
end

local function invitePlayer()
    local options = {}
    local myCoords = GetEntityCoords(PlayerPedId())

    for _, playerId in ipairs(GetActivePlayers()) do
        if playerId ~= cache.playerId then
            local ped = GetPlayerPed(playerId)

            if ped ~= 0 and DoesEntityExist(ped) then
                local distance = #(GetEntityCoords(ped) - myCoords)

                if distance <= 25.0 then
                    local sid = GetPlayerServerId(playerId)

                    options[#options + 1] = {
                        title = ('[%d] %s'):format(sid, GetPlayerName(playerId)),
                        description = ('%.0f m away'):format(distance),
                        icon = 'user-plus',
                        onSelect = function()
                            report(lib.callback.await('lofi_event:invite', false, sid))
                            openMenu()
                        end,
                    }
                end
            end
        end
    end

    table.insert(options, 1, {
        title = 'Invite by server id',
        description = 'Type the id from the player list',
        icon = 'hashtag',
        onSelect = function()
            local input = askInput('Invite', {
                { type = 'number', label = 'Server id', required = true, min = 1 },
            })

            if not input then return openMenu() end

            report(lib.callback.await('lofi_event:invite', false, input[1]))
            openMenu()
        end,
    })

    if #options == 1 then
        options[2] = { title = 'Nobody nearby', description = 'Nobody within 25 m', disabled = true }
    end

    lib.registerContext({
        id = 'lofi_event_invite',
        title = 'Invite',
        menu = 'lofi_event_main',
        options = options,
    })

    lib.showContext('lofi_event_invite')
end

---The prompt that matters. Nobody's inventory is touched until they have read
---this and pressed the button themselves.
---
---With Config.KitOnJoin the wipe happens as part of joining, so this runs BEFORE
---the join is sent rather than after. The consent did not move — the thing it is
---attached to did.
---@return boolean confirmed
kitPrompt = function(loadout, header, confirmLabel, returnDelay, combatLock)
    local lines = { ('You will be given **%s**:'):format(loadout.label), '' }

    for i = 1, #loadout.summary do
        lines[#lines + 1] = ('- %s'):format(loadout.summary[i])
    end

    lines[#lines + 1] = ''

    if Config.WipeInventory then
        if Config.Vault.enabled then
            lines[#lines + 1] = 'Everything you are carrying now is **stored** and given back when you leave the squad or it ends.'
        else
            lines[#lines + 1] = '⚠ Everything you are carrying now will be **permanently destroyed**.'
        end
    end

    -- Spelled out here rather than discovered later. Somebody who finds out
    -- about the wait at the moment they wanted to run away reads it as the
    -- script being broken; somebody who agreed to it up front does not.
    if (returnDelay or 0) > 0 or (combatLock or 0) > 0 then
        lines[#lines + 1] = ''

        if (combatLock or 0) > 0 then
            lines[#lines + 1] = ('You cannot leave for **%d seconds** after being in a fight.'):format(combatLock)
        end

        if (returnDelay or 0) > 0 then
            lines[#lines + 1] = ('When you do leave, your own inventory comes back **%d seconds** later.'):format(returnDelay)
        end
    end

    local answer = askConfirm({
        header = header,
        content = table.concat(lines, '\n'),
        centered = true,
        cancel = true,
        labels = { confirm = confirmLabel, cancel = 'Not yet' },
    })

    return answer == 'confirm'
end

---Config.KitOnJoin = false only: the old two-step, kept working.
local function readyPrompt(state)
    local squad = state.squad

    if not kitPrompt(squad.loadout, 'Ready up', 'Ready', state.returnDelay, state.combatLock) then
        return openMenu()
    end

    report(lib.callback.await('lofi_event:ready', false, true))
    openMenu()
end

local function adminMenu()
    local data = lib.callback.await('lofi_event:admin:list', false)

    if not data then
        notify('error', 'You are not allowed to do that.')
        return
    end

    local options = {}

    for i = 1, #data.squads do
        local squad = data.squads[i]

        options[#options + 1] = {
            title = ('#%d  %s'):format(squad.id, squad.name),
            description = ('%d alive · %d down · %d waiting   (%d/%d)'):format(
                squad.alive, squad.down, squad.waiting, squad.count, squad.size),
            icon = 'users',
            iconColor = squad.colorHex,
            onSelect = function()
                local rows = {}

                for m = 1, #squad.members do
                    local member = squad.members[m]

                    local status = not member.online and 'OFFLINE'
                        or not member.ready and 'waiting — not kitted'
                        or member.dead and 'DOWN'
                        or ('alive · %d%% health'):format(member.health or 100)

                    rows[#rows + 1] = {
                        title = ('%d. %s%s'):format(member.slot, member.name, member.leader and '  ★' or ''),
                        description = status,
                        icon = member.dead and 'skull' or (member.ready and 'heart-pulse' or 'hourglass-half'),
                        iconColor = member.dead and '#ff4d4d' or (member.ready and '#4ade5e' or '#8a8a95'),
                        metadata = {
                            { label = 'Citizen ID', value = member.cid },
                            { label = 'Server ID', value = member.sid and tostring(member.sid) or 'offline' },
                        },
                        onSelect = function()
                            report(lib.callback.await('lofi_event:admin:restore', false, member.cid))
                            adminMenu()
                        end,
                    }
                end

                rows[#rows + 1] = {
                    title = 'Ready everyone',
                    description = 'Wipe and kit every member who has not readied up',
                    icon = 'bolt',
                    iconColor = '#ffd24d',
                    disabled = squad.waiting == 0,
                    onSelect = function()
                        report(lib.callback.await('lofi_event:admin:readyAll', false, squad.id))
                        adminMenu()
                    end,
                }

                rows[#rows + 1] = {
                    title = 'Resupply the squad',
                    description = 'Reset every kitted member to a full loadout',
                    icon = 'box-open',
                    onSelect = function()
                        report(lib.callback.await('lofi_event:admin:resupply', false, squad.id))
                        adminMenu()
                    end,
                }

                rows[#rows + 1] = {
                    title = 'End this squad',
                    description = 'Everyone gets their own inventory back',
                    icon = 'circle-stop',
                    iconColor = '#ff4d4d',
                    onSelect = function()
                        report(lib.callback.await('lofi_event:admin:end', false, squad.id))
                        adminMenu()
                    end,
                }

                lib.registerContext({
                    id = 'lofi_event_admin_squad',
                    title = ('%s — led by %s'):format(squad.name, squad.leaderName),
                    menu = 'lofi_event_admin',
                    options = rows,
                })

                lib.showContext('lofi_event_admin_squad')
            end,
        }
    end

    if #options == 0 then
        options[1] = { title = 'No live squads', description = 'Nobody has run /event yet', disabled = true }
    end

    options[#options + 1] = {
        title = ('Held inventories (%d)'):format(#data.vaults),
        description = 'Gear the event is holding for somebody',
        icon = 'vault',
        onSelect = function()
            local rows = {}

            for i = 1, #data.vaults do
                local vault = data.vaults[i]

                rows[i] = {
                    title = vault.name ~= '' and vault.name or vault.citizenid,
                    description = ('%d slots · %s%s'):format(vault.slots,
                        vault.squad ~= '' and vault.squad or 'unknown squad',
                        vault.orphan and ' · ORPHANED' or ''),
                    icon = vault.orphan and 'triangle-exclamation' or 'box-archive',
                    iconColor = vault.orphan and '#ffd24d' or nil,
                    metadata = {
                        { label = 'Citizen ID', value = vault.citizenid },
                        { label = 'Stored', value = os.date('%Y-%m-%d %H:%M', vault.stored_at) },
                        { label = 'Online', value = vault.online and 'yes' or 'no' },
                    },
                    onSelect = function()
                        report(lib.callback.await('lofi_event:admin:restore', false, vault.citizenid))
                        adminMenu()
                    end,
                }
            end

            if #rows == 0 then
                rows[1] = { title = 'Nothing held', description = 'Every inventory is where it belongs', disabled = true }
            end

            lib.registerContext({
                id = 'lofi_event_admin_vaults',
                title = 'Held inventories',
                menu = 'lofi_event_admin',
                options = rows,
            })

            lib.showContext('lofi_event_admin_vaults')
        end,
    }

    options[#options + 1] = {
        title = 'End every squad',
        description = 'Shuts the whole event down and returns all gear',
        icon = 'power-off',
        iconColor = '#ff4d4d',
        disabled = #data.squads == 0,
        onSelect = function()
            local answer = askConfirm({
                header = 'End the event',
                content = ('This ends **%d squad(s)** and returns everybody\'s inventory.'):format(#data.squads),
                centered = true,
                cancel = true,
            })

            if answer ~= 'confirm' then return adminMenu() end

            report(lib.callback.await('lofi_event:admin:endAll', false))
            adminMenu()
        end,
    }

    lib.registerContext({
        id = 'lofi_event_admin',
        title = 'Event control',
        options = options,
    })

    lib.showContext('lofi_event_admin')
end

openMenu = function()
    local state = fetchState()

    if not state then
        notify('error', 'No response from the server.')
        return
    end

    local options = {}

    if state.squad then
        local squad = state.squad

        local locked = (squad.combatLeft or 0) > 0

        options[#options + 1] = {
            title = squad.name,
            description = ('%d/%d members · %d kitted · %s'):format(squad.count, squad.size, squad.readyCount, squad.colorName),
            icon = 'flag',
            iconColor = squad.colorHex,
            readOnly = true,
            metadata = {
                { label = 'Leader', value = squad.leaderName },
                { label = 'Loadout', value = table.concat(squad.loadout.summary, ', ') },
            },
        }

        -- With Config.KitOnJoin everybody is kitted from the moment they join,
        -- so the "Ready up" branch is unreachable and "Stand down" is off by
        -- config — leaving is the only way out, and it costs the return delay.
        if squad.ready then
            if state.allowStandDown then
                options[#options + 1] = {
                    title = 'Stand down',
                    description = locked
                        and ('In a fight — %d second(s) before you can'):format(squad.combatLeft)
                        or ((state.returnDelay or 0) > 0
                            and ('Your own inventory comes back %ds later'):format(state.returnDelay)
                            or 'Hands your own inventory straight back'),
                    icon = 'circle-check',
                    iconColor = locked and '#ff4d4d' or '#4ade5e',
                    disabled = locked,
                    onSelect = function()
                        report(lib.callback.await('lofi_event:ready', false, false))
                        openMenu()
                    end,
                }
            end
        else
            options[#options + 1] = {
                title = 'Ready up',
                description = 'Stores your gear and hands you the event loadout',
                icon = 'bolt',
                iconColor = '#ffd24d',
                onSelect = function() readyPrompt(state) end,
            }
        end

        options[#options + 1] = {
            title = 'Squad',
            description = ('%d member(s) — who is up, who is down'):format(squad.count),
            icon = 'users',
            onSelect = function() roster(state) end,
        }

        if squad.isLeader then
            options[#options + 1] = {
                title = 'Invite a player',
                icon = 'user-plus',
                disabled = squad.count >= squad.size,
                onSelect = function() invitePlayer() end,
            }

            options[#options + 1] = {
                title = 'Resupply the squad',
                description = squad.readyCount > 0
                    and ('Reset all %d ready member(s) to a full loadout'):format(squad.readyCount)
                    or 'Nobody has readied up yet',
                icon = 'box-open',
                disabled = squad.readyCount == 0,
                onSelect = function()
                    report(lib.callback.await('lofi_event:resupply', false))
                    openMenu()
                end,
            }

            options[#options + 1] = {
                title = squad.recapturing and 'Save squad outfit' or 'Change squad outfit',
                description = squad.recapturing
                    and 'Saves what you are wearing now onto the whole squad'
                    or 'Unlocks your clothes so you can go and change',
                icon = 'shirt',
                iconColor = squad.recapturing and '#4ade5e' or nil,
                onSelect = function()
                    report(lib.callback.await('lofi_event:recapture', false))
                    openMenu()
                end,
            }

            options[#options + 1] = {
                title = squad.open and 'Lock the squad' or 'Unlock the squad',
                description = squad.open and 'Nobody else can join' or 'Anyone can join again',
                icon = squad.open and 'lock' or 'lock-open',
                onSelect = function()
                    report(lib.callback.await('lofi_event:lock', false, not squad.open))
                    openMenu()
                end,
            }

            options[#options + 1] = {
                title = 'End the squad',
                description = locked
                    and ('In a fight — %d second(s) before you can'):format(squad.combatLeft)
                    or 'Everyone gets their own gear back',
                icon = 'circle-stop',
                iconColor = '#ff4d4d',
                disabled = locked,
                onSelect = function()
                    local answer = askConfirm({
                        header = 'End the squad',
                        content = (state.returnDelay or 0) > 0
                            and ('Every member is released and their own inventory is returned to them **%d seconds** later.\n\nThe event kit is destroyed straight away, so nobody is holding anything in the meantime.'):format(state.returnDelay)
                            or 'Every member is released and their stored inventory is returned.',
                        centered = true,
                        cancel = true,
                    })

                    if answer ~= 'confirm' then return openMenu() end

                    report(lib.callback.await('lofi_event:disband', false))
                    openMenu()
                end,
            }
        end

        options[#options + 1] = {
            title = 'Leave the squad',
            -- The wait is on the label, not a surprise in a notification after
            -- they have already pressed it.
            description = locked
                and ('In a fight — you can leave in %d second(s)'):format(squad.combatLeft)
                or ((state.returnDelay or 0) > 0
                    and ('Your own inventory comes back %d second(s) later'):format(state.returnDelay)
                    or (squad.ready and 'Your own gear is returned' or 'Back out of the squad')),
            icon = 'right-from-bracket',
            iconColor = locked and '#ff4d4d' or nil,
            disabled = locked,
            onSelect = function()
                report(lib.callback.await('lofi_event:leave', false))
                openMenu()
            end,
        }
    else
        local owed = state.pendingReturn or 0

        -- Shown as its own row because it is the difference between "the script
        -- ate my inventory" and "my inventory is on its way".
        if owed > 0 then
            options[#options + 1] = {
                title = 'Your inventory is on its way',
                description = ('It lands in %d second(s) — you can go anywhere, it finds you'):format(owed),
                icon = 'box-archive',
                iconColor = '#ffd24d',
                readOnly = true,
            }
        elseif state.cooldown > 0 then
            options[#options + 1] = {
                title = 'On cooldown',
                description = ('You can join again in %d second(s)'):format(state.cooldown),
                icon = 'hourglass-half',
                readOnly = true,
            }
        end

        local blocked = state.cooldown > 0 or owed > 0

        options[#options + 1] = {
            title = 'Create a squad',
            description = state.kitOnJoin
                and 'Your outfit becomes the squad outfit, and you are kitted on the spot'
                or 'Your outfit becomes the squad outfit',
            icon = 'flag',
            disabled = not state.canCreate or blocked,
            metadata = { { label = 'Loadout', value = table.concat(state.loadout.summary, ', ') } },
            onSelect = function() createSquad(state) end,
        }

        options[#options + 1] = {
            title = 'Join a squad',
            description = ('%d squad(s) live'):format(#state.list),
            icon = 'user-group',
            disabled = blocked,
            metadata = state.kitOnJoin
                and { { label = 'Joining gives you', value = table.concat(state.loadout.summary, ', ') } }
                or nil,
            onSelect = function() joinList(state) end,
        }
    end

    if state.isAdmin then
        options[#options + 1] = {
            title = 'Event control',
            description = 'Admin — squads, who is alive, held inventories',
            icon = 'screwdriver-wrench',
            iconColor = '#ff9440',
            onSelect = function() adminMenu() end,
        }
    end

    lib.registerContext({
        id = 'lofi_event_main',
        title = 'Event',
        options = options,
    })

    lib.showContext('lofi_event_main')
end

---`/event`. Config.HubMenu decides which one answers it: the NUI panel, or
---the original ox_lib menus, which are untouched and still here. If the panel
---misbehaves in a live event, flip that one value and the old menu is back —
---no other change and no restart of anything else.
RegisterNetEvent('lofi_event:openMenu', function()
    if Config.HubMenu == false then return openMenu() end

    OpenHub('squads')
end)

RegisterNetEvent('lofi_event:openAdmin', function()
    if Config.HubMenu == false then return adminMenu() end

    OpenAdminPanel()
end)

RegisterNetEvent('lofi_event:invited', function(data)
    if type(data) ~= 'table' then return end

    local lines = { ('**%s** invited you to **%s**.'):format(data.from or 'Someone', data.name or 'a squad'), '' }

    -- The invite box doubles as the consent prompt: with Config.KitOnJoin,
    -- pressing Join IS the wipe, so what they get and what happens to what they
    -- are holding has to be on this screen and not the one after it.
    if data.kitOnJoin and data.loadout then
        lines[#lines + 1] = ('Joining puts you in the squad outfit and gives you **%s**:'):format(data.loadout.label)
        lines[#lines + 1] = ''

        for i = 1, #(data.loadout.summary or {}) do
            lines[#lines + 1] = ('- %s'):format(data.loadout.summary[i])
        end

        lines[#lines + 1] = ''
        lines[#lines + 1] = 'Everything you are carrying now is **stored** and given back when you leave.'

        if (data.combatLock or 0) > 0 then
            lines[#lines + 1] = ('You cannot leave for **%d seconds** after being in a fight.'):format(data.combatLock)
        end

        if (data.returnDelay or 0) > 0 then
            lines[#lines + 1] = ('When you do leave, your own inventory comes back **%d seconds** later.'):format(data.returnDelay)
        end
    else
        lines[#lines + 1] = 'Joining puts you in the squad outfit right away. Your inventory is untouched until you ready up.'
    end

    -- The invite is HELD, not thrown at a dialog box.
    --
    --  The old path put the consent prompt in an ox_lib alert, which on this
    --  server is prism_uipack's override — the one with the latch that stops
    --  every later dialog dead. That put the single most consequential screen
    --  in the resource, the one where pressing yes empties your inventory, on
    --  the most fragile surface in it.
    --
    --  Now it becomes a card at the top of the Squads tab. An invite that
    --  arrives mid-fight is still there when the fight is over, and accepting
    --  goes through the panel's own confirmation.
    PendingInvite = {
        id = data.id,
        name = data.name,
        from = data.from,
        needsPassword = data.needsPassword and true or false,
        text = table.concat(lines, '\n'),
        expires = GetGameTimer() + (Config.InviteTimeout or 120) * 1000,
    }

    notify('inform', ('%s invited you to "%s". Open /event to accept.'):format(
        data.from or 'Someone', data.name or 'a squad'), 'Squad invite')

    -- Already looking at the panel: the card should appear under them rather
    -- than waiting for the next thing that happens to refresh it.
    if NudgeHub then NudgeHub() end
end)

-- ── Fallback uniform library ──────────────────────────────────────────────
--
--  Nothing here is ever picked by a squad — a squad wears its leader. This only
--  fills Config.FallbackUniform, which dresses members whose body type the
--  leader's numbers cannot render on.

local function captureUniform(name)
    if Outfit then
        notify('error', 'Take the squad outfit off first — leave the squad, then capture.')
        return
    end

    if not name or name == '' then
        local input = askInput('Save fallback uniform', {
            { type = 'input', label = 'Uniform name', required = true, description = 'Run it again on the other body type to fill both halves' },
        })

        if not input then return end

        name = input[1]
    end

    local slots = readSlots()

    report(lib.callback.await('lofi_event:saveUniform', false, name, {
        gender = bodyType(),
        components = slots.components,
        props = slots.props,
    }))
end

local function uniformManager()
    local list = lib.callback.await('lofi_event:listUniforms', false)

    if not list then
        notify('error', 'You are not allowed to do that.')
        return
    end

    local options = {
        {
            title = 'Save what I am wearing',
            description = 'Captures this body type\'s half of a fallback uniform',
            icon = 'camera',
            onSelect = function() captureUniform() end,
        },
    }

    for i = 1, #list do
        local uniform = list[i]
        local halves = {}

        if uniform.male then halves[#halves + 1] = 'male' end
        if uniform.female then halves[#halves + 1] = 'female' end

        options[#options + 1] = {
            title = uniform.label .. (uniform.active and '  ✓ in use' or ''),
            description = ('%s · %s'):format(
                #halves > 0 and table.concat(halves, ' + ') or 'EMPTY',
                uniform.saved and 'saved in-game' or 'from config.lua'),
            icon = 'shirt',
            iconColor = uniform.active and '#4ade5e' or nil,
            metadata = { { label = 'Key', value = uniform.key },
                         { label = 'Use it', value = "Config.FallbackUniform = '" .. uniform.key .. "'" } },
            onSelect = function()
                if not uniform.saved then
                    notify('info', 'That one lives in config.lua — edit it there.')
                    return uniformManager()
                end

                local answer = askConfirm({
                    header = uniform.label,
                    content = 'Delete this uniform?',
                    centered = true,
                    cancel = true,
                })

                if answer ~= 'confirm' then return uniformManager() end

                report(lib.callback.await('lofi_event:deleteUniform', false, uniform.key))
                uniformManager()
            end,
        }
    end

    lib.registerContext({
        id = 'lofi_event_uniforms',
        title = 'Fallback uniforms',
        options = options,
    })

    lib.showContext('lofi_event_uniforms')
end

RegisterNetEvent('lofi_event:outfitCommand', function(action, name)
    action = action and action:lower() or nil

    if action == 'save' then
        captureUniform(name)
    elseif action == 'delete' then
        if not name or name == '' then
            notify('error', ('Usage: /%s delete <name>'):format(Config.OutfitCommand))
            return
        end

        report(lib.callback.await('lofi_event:deleteUniform', false, name:lower()))
    else
        uniformManager()
    end
end)

-- ── The settings panel ────────────────────────────────────────────────────
--
--  Positioning a HUD against an empty corner is guesswork, so opening the panel
--  puts something in both corners to aim at: a demo roster if you are not in a
--  squad, and three demo rows in the feed. They are marked `test`, they are
--  drawn on this screen only, and they are cleared when the panel closes.
--
--  Live preview is done entirely in the page — a slider moves the HUD with no
--  round trip to Lua — so the draft lives in JS until Save. Cancel just asks
--  Lua for the stored settings again, which puts everything back.

local previewing = false

local function previewStart()
    -- Called every time the Settings tab is entered, so it has to be safe to
    -- call twice: without this, switching away and back stacks another three
    -- demo rows on top of the first three.
    if previewing then return end

    previewing = true

    if not Squad then
        SendNUIMessage({ action = 'squad', data = {
            name = 'BRAVO',
            state = 'active',
            color = (Config.Colors[3] or Config.Colors[1]).hex,
            count = 4,
            size = 10,
            members = {
                { slot = 1, name = 'Mike Lowrey', leader = true, ready = true, online = true, me = true, health = 100 },
                { slot = 2, name = 'John Shaft', ready = true, online = true, health = 62 },
                { slot = 3, name = 'Anna Hale', ready = true, online = true, health = 18, dead = true },
                { slot = 4, name = 'Lee Park', ready = false, online = true },
            },
        } })
    end

    local mine = (Config.Colors[3] or Config.Colors[1]).hex
    local theirs = (Config.Colors[1] or Config.Colors[1]).hex

    -- One of each shape, so both styles have something to show: a weapon with
    -- a picture, a drawn vector, and a marker.
    local demo = {
        { victim = 'Lee Park', victimColor = theirs, killer = 'Mike Lowrey', killerColor = mine,
          label = 'CARBINE RIFLE', image = 'WEAPON_CARBINERIFLE', glyph = 'gun',
          kind = 'kill', mine = 'killer' },
        { victim = 'Anna Hale', victimColor = mine,
          label = 'DROWNED', icon = '≈', glyph = 'drown', kind = 'environment' },
        { victim = 'John Shaft', victimColor = theirs, killer = 'Dale Owen', killerColor = mine,
          label = 'BEATEN', icon = '✊', glyph = 'fist', kind = 'kill', teamkill = true },
    }

    for i = 1, #demo do
        local row = demo[i]

        row.test = true
        row.id = -i
        -- Long enough to outlive any session with the panel open. They are
        -- cleared on close, not by expiry.
        row.lifetime = 86400

        SendNUIMessage({ action = 'kill', data = row })
    end
end

local function previewStop()
    if not previewing then return end

    previewing = false

    SendNUIMessage({ action = 'killclear' })

    if Squad then
        refreshHud()
    else
        SendNUIMessage({ action = 'hide' })
        hudVisible = false
    end
end

---@param tab string|nil 'squads' | 'squad' | 'settings'
local function openSettings(tab)
    if settingsOpen then return end

    -- One panel at a time. Two of them fighting over NUI focus is a player who
    -- cannot move and cannot see why.
    if AdminPanelOpen then
        AdminPanelOpen = false
        SendNUIMessage({ action = 'admin:close' })
    end

    settingsOpen = true

    -- The preview is driven by the page, not by which tab we opened on: it has
    -- to appear when Settings is REACHED, including by clicking the tab, and
    -- go away again on the way out. See the uiPreview callback.
    SetNuiFocus(true, true)
    SendNUIMessage({ action = 'settings', data = uiSettings(), view = tab or 'squads' })
end

local function closeSettings()
    if not settingsOpen then return end

    settingsOpen = false

    SetNuiFocus(false, false)
    SendNUIMessage({ action = 'settings:close' })

    previewStop()
end

---Exposed as a global on purpose: the `/event` handler sits further up the
---file than this local, and the alternative is a forward declaration two
---hundred lines away from what it declares.
OpenHub = openSettings

RegisterNetEvent('lofi_event:openSettings', function(tab)
    openSettings(tab or 'settings')
end)

-- ── The admin window ──────────────────────────────────────────────────────
--
--  Its own panel, not a tab on the player one. They are used at different
--  moments by different people, and the admin surface had outgrown a 470 px
--  column shared with a squad list.
--
--  Only one is ever open at a time: two NUI panels fighting over focus is a
--  player who cannot move and cannot see why.

---Global, so the cleanup handler at the bottom of the file can see it.
AdminPanelOpen = false

local function openAdminPanel()
    if AdminPanelOpen then return end

    -- The player panel gets out of the way first.
    if settingsOpen then
        settingsOpen = false
        SendNUIMessage({ action = 'settings:close' })
        previewStop()
    end

    AdminPanelOpen = true

    SetNuiFocus(true, true)
    SendNUIMessage({ action = 'admin:open' })
end

local function closeAdminPanel()
    if not AdminPanelOpen then return end

    AdminPanelOpen = false

    SetNuiFocus(false, false)
    SendNUIMessage({ action = 'admin:close' })
end

OpenAdminPanel = openAdminPanel

RegisterNUICallback('adminClose', function(_, cb)
    closeAdminPanel()
    cb(1)
end)

-- ── The hub ───────────────────────────────────────────────────────────────
--
--  The panel draws the event; it does not decide any of it. Every action is
--  forwarded to the SAME server callback the ox_lib menus used and the same
--  { ok, message } comes back, so nothing about what is allowed has moved —
--  only what it looks like.
--
--  In particular the admin surface is NOT here. Admin still runs through
--  /eventadmin, and when it does move into this panel the server will keep
--  checking isAdmin on every action regardless of what the panel drew.

---Actions the panel is allowed to invoke, and how many arguments each takes.
---A whitelist rather than a passthrough: without it the page could name any
---callback in the resource.
local HUB_ACTIONS = {
    create = 1,
    join = 2,
    leave = 0,
    disband = 0,
    kick = 1,
    promote = 1,
    lock = 1,
    recapture = 0,
    invite = 1,
    resupply = 1,
    gunsmith = 0,
    gunsmithSet = 1,

    -- Admin. Listed here only so the panel can reach them; every one of these
    -- checks isAdmin on the server before it does anything, so a client that
    -- forces the tab open gets a page of buttons that all refuse.
    ['admin:end'] = 1,
    ['admin:endAll'] = 0,
    ['admin:bring'] = 1,
    ['admin:roundStart'] = 0,
    ['admin:roundStop'] = 0,
    ['admin:revive'] = 1,
    ['admin:announce'] = 1,
    ['admin:freeze'] = 2,
    ['admin:eliminate'] = 1,
    ['admin:zoneSet'] = 1,
    ['admin:dropMap'] = 1,
    ['admin:dropCall'] = 1,
    ['admin:dropClear'] = 0,
    ['admin:zoneStart'] = 0,
    ['admin:zoneStop'] = 0,
    ['admin:zoneNext'] = 0,
    ['admin:eyes'] = 1,
    ['admin:ctfSetFlag'] = 1,
    ['admin:ctfClear'] = 1,
    ['admin:ctfSetCountry'] = 2,
    ['admin:ctfSetTest'] = 0,
    ['admin:ctfSolo'] = 0,
    ['admin:ctfGoto'] = 1,
    ['admin:ctfPreview'] = 1,
    ['admin:ctfOptions'] = 1,
    ['admin:ctfStart'] = 0,
    ['admin:ctfStop'] = 0,
    ['admin:goto'] = 1,
    ['admin:kill'] = 1,
    ['admin:invite'] = 2,
    ['admin:readyAll'] = 1,
    ['admin:resupply'] = 1,
    ['admin:restore'] = 1,
}

-- ── The round ─────────────────────────────────────────────────────────────
--
--  Everything here is told to us by the server. The client counts nothing and
--  decides nothing — it draws a number, plays a sound, and holds the player
--  still when it is asked to.

RegisterNetEvent('lofi_event:announce', function(text, sub)
    if type(text) ~= 'string' then return end

    SendNUIMessage({ action = 'announce', text = text, sub = sub })
    PlaySoundFrontend(-1, 'Menu_Accept', 'Phone_SoundSet_Default', true)
end)

RegisterNetEvent('lofi_event:countdown', function(seconds, freeze)
    if type(seconds) ~= 'number' or seconds <= 0 then return end

    SendNUIMessage({ action = 'countdown', seconds = seconds })

    CreateThread(function()
        local ped = PlayerPedId()

        if freeze then FreezeEntityPosition(ped, true) end

        for i = seconds, 1, -1 do
            -- The last three tick differently, which is the whole point of a
            -- countdown: you can hear when to go without watching the number.
            PlaySoundFrontend(-1, i <= 3 and 'Beep_Red' or 'Beep_White',
                'DLC_HEIST_HACKING_SNAKE_SOUNDS', true)
            Wait(1000)
        end

        PlaySoundFrontend(-1, '1st', 'GTAO_FM_Events_Soundset', true)

        -- Released whatever happens: a countdown that fails to unfreeze
        -- everybody is worse than no countdown at all.
        FreezeEntityPosition(PlayerPedId(), false)
    end)
end)

-- Per-squad reveal cutscene: a camera orbits each squad's spawn in turn while the page draws a name card.
RegisterNetEvent('lofi_event:reveal', function(list, per, mine, freeze)
    if type(list) ~= 'table' or #list == 0 then return end
    CreateThread(function()
        local ped = PlayerPedId()
        FreezeEntityPosition(ped, true)
        local cam = CreateCamWithParams('DEFAULT_SCRIPTED_CAMERA', 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 55.0, false, 2)
        SetCamActive(cam, true)
        RenderScriptCams(true, false, 0, true, true)
        DisplayRadar(false)
        SendNUIMessage({ action = 'revealBars', on = true })
        local skipped = false
        for i, sq in ipairs(list) do
            if skipped then break end
            SendNUIMessage({ action = 'reveal', data = { name = sq.name, color = sq.color, members = sq.members,
                index = i, total = #list, mine = mine and i == #list, seconds = per } })
            local t0 = GetGameTimer()
            local span = per * 1000
            while GetGameTimer() - t0 < span do
                local k = (GetGameTimer() - t0) / span
                local a = math.rad(sq.h + 150.0 + k * 55.0)          -- slow quarter-turn around the squad
                local r = 6.5 - k * 1.2
                SetCamCoord(cam, sq.x + math.sin(a) * r, sq.y - math.cos(a) * r, sq.z + 1.6 + k * 0.5)
                PointCamAtCoord(cam, sq.x, sq.y, sq.z + 0.9)
                if IsControlJustPressed(0, 22) then skipped = true break end   -- Space
                Wait(0)
            end
        end
        SendNUIMessage({ action = 'revealBars', on = false })
        RenderScriptCams(false, false, 0, true, true)
        DestroyCam(cam, false)
        DisplayRadar(true)
        if not freeze then FreezeEntityPosition(PlayerPedId(), false) end   -- the countdown keeps them frozen when it should
    end)
end)

---An admin killing somebody. Done on their own ped, because that is what a
---real death is — and anticheats watch for health going UP without cause, not
---down, so this is the one direction that needs no special handling.
RegisterNetEvent('lofi_event:downMe', function()
    local ped = PlayerPedId()

    if IsPedDeadOrDying(ped, true) then return end

    -- Through the damage system for the same reason the zone is: setting
    -- health to zero leaves a ped that reads as dead and behaves as alive.
    ApplyDamageToPed(ped, 5000, false)
end)

RegisterNetEvent('lofi_event:freeze', function(frozen)
    FreezeEntityPosition(PlayerPedId(), frozen and true or false)

    notify(frozen and 'inform' or 'success',
        frozen and 'An admin has held you in place.' or 'You can move again.', 'Event')
end)

-- FiveStars experience layer: first blood, multi-kills, streaks, squad-outs and
-- the round intro. Display only; the page draws them, nothing here decides.
RegisterNetEvent('lofi_event:fx', function(fx)
    if type(fx) ~= 'table' then return end

    SendNUIMessage({ action = 'fx', data = fx })

    if fx.type == 'multi' then
        PlaySoundFrontend(-1, 'MEDAL_UP', 'HUD_MINI_GAME_SOUNDSET', true)
    elseif fx.type == 'firstblood' then
        PlaySoundFrontend(-1, 'CHECKPOINT_PERFECT', 'HUD_MINI_GAME_SOUNDSET', true)
    end
end)

RegisterNetEvent('lofi_event:eliminated', function()
    SendNUIMessage({ action = 'announce', text = 'Eliminated', sub = 'Only an admin can put you back in' })
    PlaySoundFrontend(-1, 'ScreenFlash', 'WastedSounds', true)
end)

RegisterNetEvent('lofi_event:results', function(results)
    if type(results) ~= 'table' then return end

    SendNUIMessage({ action = 'results', data = results })

    -- Winning sounds different from placing. It is the cheapest way to make a
    -- result land before anybody has read a word of it.
    if results.you and results.you.won then
        PlaySoundFrontend(-1, 'Mission_Pass_Notify', 'DLC_HEISTS_GENERAL_FRONTEND_SOUNDS', true)
    else
        PlaySoundFrontend(-1, 'ScreenFlash', 'MissionFailedSounds', true)
    end

    -- The board holds no NUI focus — it must never take the mouse off a player
    -- who is still standing in a firefight. So the dismiss key is read as a
    -- game control instead, which needs no focus at all.
    CreateThread(function()
        local until_ = GetGameTimer() + 20000

        while GetGameTimer() < until_ do
            if IsControlJustPressed(0, 177) then      -- Backspace / cancel
                SendNUIMessage({ action = 'resultsHide' })
                return
            end

            Wait(0)
        end
    end)
end)

-- ── The zone ──────────────────────────────────────────────────────────────
--
--  Drawn here, decided on the server. This file never tells the server where
--  it is or whether it is inside the circle — it is told, and it draws what it
--  is told. The damage arrives as a fact, not a request.
--
--  Two blips: the circle you are in, and where the next one is going. A wall
--  of markers along the nearest arc, because drawing the whole circumference
--  at 400 m would be thousands of markers for a boundary you cannot see the
--  far side of anyway.

local Zone = nil
local ZoneBlip, NextBlip = nil, nil

---What is actually DRAWN, chasing what the server last said.
---
---Declared up here with Zone, not down beside the function that uses it: the
---zone event handler below clears it, and a local declared after that handler
---would leave it writing to a global instead — the same trap that has already
---cost this resource a working teardown once.
local ZoneDraw = nil

---Global so the cleanup handler at the bottom of the file can reach it: this
---block sits below it, and an orphan radius blip outlives the resource.
function ClearZoneBlips()
    for _, blip in ipairs({ ZoneBlip, NextBlip }) do
        if blip and DoesBlipExist(blip) then RemoveBlip(blip) end
    end

    ZoneBlip, NextBlip = nil, nil
end

local clearZoneBlips = ClearZoneBlips

local function paintZoneBlips()
    if not Zone or not Zone.active then return clearZoneBlips() end

    -- The circle you are standing in, filled.
    if not ZoneBlip or not DoesBlipExist(ZoneBlip) then
        ZoneBlip = AddBlipForRadius(Zone.x, Zone.y, Zone.z or 0.0, Zone.radius)
        SetBlipHighDetail(ZoneBlip, true)
        SetBlipColour(ZoneBlip, 1)
        SetBlipAlpha(ZoneBlip, 64)
    else
        SetBlipCoords(ZoneBlip, Zone.x, Zone.y, Zone.z or 0.0)
        SetBlipScale(ZoneBlip, Zone.radius * 1.0)
    end

    -- Where it is going, outlined in white — the thing you actually navigate
    -- by. Red is the ground you are on; white is the ground you have to reach.
    local moving = Zone.next and Zone.next > 0
        and not (Config.Zone and Config.Zone.showNext == false)

    if moving then
        if not NextBlip or not DoesBlipExist(NextBlip) then
            NextBlip = AddBlipForRadius(Zone.nx, Zone.ny, Zone.z or 0.0, Zone.next)
            SetBlipHighDetail(NextBlip, true)
            SetBlipColour(NextBlip, 0)
            SetBlipAlpha(NextBlip, 96)
        else
            SetBlipCoords(NextBlip, Zone.nx, Zone.ny, Zone.z or 0.0)
            SetBlipScale(NextBlip, Zone.next * 1.0)
        end
    elseif NextBlip and DoesBlipExist(NextBlip) then
        RemoveBlip(NextBlip)
        NextBlip = nil
    end
end

---Every player in the event on an admin's map. Separate from the squad blips
---above: those are your teammates, these are everybody, and an admin usually
---wants to see both at once.
local Eyes = {}

RegisterNetEvent('lofi_event:eyes', function(list)
    if type(list) ~= 'table' then
        for sid, blip in pairs(Eyes) do
            if DoesBlipExist(blip) then RemoveBlip(blip) end
            Eyes[sid] = nil
        end

        return
    end

    local wanted = {}

    for i = 1, #list do
        local entry = list[i]
        local playerId = GetPlayerFromServerId(entry.sid)

        -- Only players the game has actually streamed in can carry a blip.
        if playerId ~= -1 and playerId ~= PlayerId() then
            wanted[entry.sid] = true

            local blip = Eyes[entry.sid]

            if not blip or not DoesBlipExist(blip) then
                blip = AddBlipForEntity(GetPlayerPed(playerId))
                Eyes[entry.sid] = blip
            end

            SetBlipSprite(blip, entry.dead and 274 or 1)
            SetBlipColour(blip, entry.dead and 40 or (entry.blip or 0))
            SetBlipScale(blip, 0.75)
            SetBlipAsShortRange(blip, false)

            BeginTextCommandSetBlipName('STRING')
            AddTextComponentSubstringPlayerName(('%s · %s'):format(entry.name, entry.squad))
            EndTextCommandSetBlipName(blip)
        end
    end

    for sid, blip in pairs(Eyes) do
        if not wanted[sid] then
            if DoesBlipExist(blip) then RemoveBlip(blip) end
            Eyes[sid] = nil
        end
    end
end)

RegisterNetEvent('lofi_event:zone', function(data)
    Zone = (type(data) == 'table' and data.active) and data or nil

    -- Forgotten with the zone, so the next one does not slide in from where
    -- the last one happened to be.
    if not Zone then ZoneDraw = nil end

    paintZoneBlips()
    SendNUIMessage({ action = 'zone', data = Zone })
end)

---Being hurt by it.
---
---The server decides that this player is outside and how much it costs; the
---damage is applied HERE, on the ped this client owns. A server-side
---SetEntityHealth on somebody else's ped is quietly dropped, which is why the
---zone used to do nothing at all.
RegisterNetEvent('lofi_event:zoneHurt', function(amount)
    if type(amount) ~= 'number' or amount <= 0 then return end

    local ped = PlayerPedId()

    if IsPedDeadOrDying(ped, true) then return end

    -- ApplyDamageToPed, NOT SetEntityHealth.
    --
    -- Writing the health number directly does not hurt anybody — it sets a
    -- value. The game never runs its death handling, so the ped keeps walking
    -- at zero while the server, which reads that same number, has already
    -- declared them eliminated. That is exactly the "dead but still moving"
    -- state this produced.
    --
    -- Damage put through the game's own system kills properly, ragdolls
    -- properly, and lets p_ambulancejob see it like any other death.
    ApplyDamageToPed(ped, math.floor(amount), false)

    SetFlash(0, 0, 100, 400, 100)
    PlaySoundFrontend(-1, 'Beep_Red', 'DLC_HEIST_HACKING_SNAKE_SOUNDS', true)
end)

---A civilian who has walked into a live arena. They cannot see the zone, so
---this is the only warning they get.
RegisterNetEvent('lofi_event:zoneTrespass', function(grace)
    notify('error', grace and grace > 0
        and ('You are inside a live event area. Leave within %d seconds.'):format(grace)
        or 'You walked into a live event area.', 'Event')

    PlaySoundFrontend(-1, 'Beep_Red', 'DLC_HEIST_HACKING_SNAKE_SOUNDS', true)
end)

---The wall. Only the arc nearest the player, and only when they are close
---enough to it to care — the far side of a 400 m circle is not something
---anybody can see, and drawing it would be thousands of markers a frame.
local zoneOutside = false

local zoneColor = (Config.Zone and Config.Zone.wallColor) or { 220, 30, 90, 90 }

---ONE marker: a sphere of the zone's own radius, centred on it. A ring of
---cylinders was a wall made of visible pieces and read as exactly that — a lot
---of circles. This is one continuous dome that shrinks as the zone does, and
---being centred it is in view from anywhere inside.
---
---Defined ONCE, out here, rather than as a closure inside the render loop:
---this runs every frame while a zone is up, and a fresh function object per
---frame is sixty allocations a second for nothing.
---
---The last three arguments are textureDict, textureName and drawOnEnts, and
---they must be nil — NOT ''. An empty string sends the native looking for a
---dictionary called "", which throws.
---The server pushes the zone once a SECOND while it closes, so drawing its
---numbers straight would step the circle a metre or two at a time, once a
---second, forever. Smoothing towards them turns that into a continuous
---creep — the circle is always moving, which is the whole feeling of a zone.
local function drawZoneSphere()
    if not Zone then return end

    local draw = ZoneDraw

    if not draw then
        draw = { x = Zone.x, y = Zone.y, z = Zone.z or 0.0, radius = Zone.radius }
        ZoneDraw = draw
    end

    -- Snapped rather than slid when the change is too big to be a shrink: a
    -- zone placed somewhere else entirely should appear there, not glide
    -- across the map over the next two seconds.
    if ((Zone.x - draw.x) ^ 2 + (Zone.y - draw.y) ^ 2) > 90000        -- 300 m
        or math.abs(Zone.radius - draw.radius) > 200.0 then
        draw.x, draw.y = Zone.x, Zone.y
        draw.z = Zone.z or draw.z
        draw.radius = Zone.radius
    else
        -- Exponential chase: fast enough never to lag visibly behind the
        -- server, slow enough that the per-second steps disappear.
        local t = 0.14

        draw.x = draw.x + (Zone.x - draw.x) * t
        draw.y = draw.y + (Zone.y - draw.y) * t
        draw.z = draw.z + ((Zone.z or draw.z) - draw.z) * t
        draw.radius = draw.radius + (Zone.radius - draw.radius) * t
    end

    DrawMarker(28, draw.x, draw.y, draw.z,
        0.0, 0.0, 0.0,
        0.0, 0.0, 0.0,
        draw.radius, draw.radius, draw.radius,
        zoneColor[1], zoneColor[2], zoneColor[3], zoneColor[4],
        false, false, 0, false, nil, nil, false)
end

CreateThread(function()
    while true do
        local wait = 500

        if Zone and Zone.active then
            local pos = GetEntityCoords(PlayerPedId())
            local dx, dy = pos.x - Zone.x, pos.y - Zone.y
            local dist = math.sqrt(dx * dx + dy * dy)
            local outside = dist > Zone.radius

            -- Told once, when it changes — not shouted every frame.
            if outside ~= zoneOutside then
                zoneOutside = outside
                SendNUIMessage({ action = 'zoneOut', out = outside })
            end

            -- ONE marker, drawn always.
            --
            -- The ring of cylinders was a wall made of visible pieces, and it
            -- read as exactly that: a lot of circles. A single sphere of the
            -- zone's own radius is one continuous dome that shrinks as the
            -- zone does — the thing itself rather than an impression of it —
            -- and being centred on the middle it is in view from anywhere
            -- inside, which the arc never was.
            --
            -- Guarded, because an error thrown in a render loop kills the
            -- THREAD, not just the frame: that is how one bad argument
            -- previously took the wall, the warning and the outside banner all
            -- at once with nothing on screen to explain it.
            wait = 0

            pcall(drawZoneSphere)
        elseif zoneOutside then
            zoneOutside = false
            SendNUIMessage({ action = 'zoneOut', out = false })
        end

        Wait(wait)
    end
end)

-- ── Being moved ───────────────────────────────────────────────────────────
--
--  WaveShield runs its teleport detection on the MOVED player's own client, so
--  a forced move looks like that player cheating — they get banned, not the
--  admin who moved them. A move made while the screen is faded out reads as
--  authorised instead.
--
--  So the fade is not a transition, it is the mechanism. Everything here is in
--  the order it is for that reason: fade fully out, confirm it, leave the
--  vehicle, freeze, move, wait for collision, unfreeze, fade in. Shortening it
--  to feel snappier is what gets people banned.
--
--  Lifted from lofi_jailrelease, which uses the same pattern on this server.

local transporting = false

local function loadCollision(coords)
    local timeout = GetGameTimer() + 10000

    while GetGameTimer() < timeout do
        RequestCollisionAtCoord(coords.x, coords.y, coords.z)

        if HasCollisionLoadedAroundEntity(PlayerPedId()) then return end

        Wait(50)
    end
end

RegisterNetEvent('lofi_event:transport', function(dest)
    if transporting or type(dest) ~= 'table' then return end

    transporting = true

    CreateThread(function()
        local fadeOut = (Config.Teleport and Config.Teleport.fadeOut) or 800
        local fadeIn = (Config.Teleport and Config.Teleport.fadeIn) or 1000

        DoScreenFadeOut(fadeOut)

        -- Confirmed, not assumed: moving before the screen is actually black
        -- is the same as moving with no fade at all.
        local timeout = GetGameTimer() + 3000

        while not IsScreenFadedOut() and GetGameTimer() < timeout do Wait(0) end

        local ped = PlayerPedId()

        -- Warping a ped out of a moving vehicle leaves the vehicle behind with
        -- the physics still attached to it.
        if IsPedInAnyVehicle(ped, false) then
            TaskLeaveVehicle(ped, GetVehiclePedIsIn(ped, false), 16)
            Wait(250)
            ped = PlayerPedId()
        end

        FreezeEntityPosition(ped, true)
        SetEntityCoordsNoOffset(ped, dest.x, dest.y, dest.z, false, false, false)
        SetEntityHeading(ped, dest.w or 0.0)

        loadCollision(dest)
        Wait(500)

        FreezeEntityPosition(ped, false)
        SetGameplayCamRelativeHeading(0.0)
        DoScreenFadeIn(fadeIn)

        notify('inform', dest.msg or 'An admin brought you to the event.', 'Event')

        transporting = false
    end)
end)

-- ── Demo mode ─────────────────────────────────────────────────────────────
--
--  Both tabs need other people in them to be worth looking at, and the person
--  building the event is usually the only one on the server. So `/eventmock`
--  feeds the panel invented state.
--
--  It is DRAW-ONLY. While it is on, hubAction refuses everything locally, so
--  clicking Join on a squad that does not exist cannot reach the server and
--  cannot leave a real cooldown or a real vault row behind.

local Mock = false

---The invite waiting to be answered, or nil. Global because the handler that
---receives it sits further up the file than this block.
PendingInvite = nil

local function mockState()
    local colors = Config.Colors

    local function hex(i)
        return (colors[((i - 1) % #colors) + 1] or colors[1]).hex
    end

    return {
        demo = true,
        isAdmin = true,
        canCreate = true,
        cooldown = 0,
        pendingReturn = 0,
        kitOnJoin = Config.KitOnJoin and true or false,
        allowStandDown = Config.AllowStandDown and true or false,
        returnDelay = Config.Leave and Config.Leave.returnDelay or 0,
        combatLock = Config.Leave and Config.Leave.combatLock or 0,
        maxSize = Config.MaxSquadSize,
        loadout = {
            label = 'Standard',
            summary = { '1× Pistol MK2', '4000× 9mm', '30× Oxy', '20× Armour' },
        },
        list = {
            { id = 1, name = 'Bravo', count = 4, size = 10, open = true, hasPassword = false,
              state = 'active', colorHex = hex(3), leaderName = 'Mike Lowrey' },
            { id = 2, name = 'Kilo', count = 2, size = 6, open = true, hasPassword = true,
              state = 'lobby', colorHex = hex(1), leaderName = 'Anna Hale' },
            { id = 3, name = 'Sierra', count = 6, size = 6, open = true, hasPassword = false,
              state = 'active', colorHex = hex(2), leaderName = 'Dale Owen' },
            { id = 4, name = 'Tango', count = 1, size = 8, open = false, hasPassword = false,
              state = 'lobby', colorHex = hex(6), leaderName = 'Lee Park' },
        },
        squad = {
            id = 1,
            name = 'Bravo',
            state = 'active',
            size = 10,
            count = 5,
            open = true,
            hasPassword = false,
            colorHex = hex(3),
            isLeader = true,
            recapturing = false,
            combatLeft = 0,
            members = {
                { slot = 1, cid = 'DEMO1', name = 'Mike Lowrey', leader = true, ready = true,
                  online = true, health = 100, dead = false, me = true },
                { slot = 2, cid = 'DEMO2', name = 'John Shaft', ready = true, online = true, health = 62 },
                { slot = 3, cid = 'DEMO3', name = 'Anna Hale', ready = true, online = true, health = 18 },
                { slot = 4, cid = 'DEMO4', name = 'Chris Bell', ready = true, online = true, health = 0, dead = true },
                { slot = 5, cid = 'DEMO5', name = 'Lee Park', ready = false, online = false },
            },
        },
    }
end

RegisterNetEvent('lofi_event:mock', function()
    Mock = not Mock

    notify(Mock and 'inform' or 'success',
        Mock and 'Demo squads on. Nothing you press is sent to the server.'
            or 'Demo squads off.',
        'Event')

    if settingsOpen then SendNUIMessage({ action = 'hub:refresh' }) end
end)

---The invite, if there is one and it has not lapsed. Cleared on read rather
---than on a timer: nothing has to sweep it, and it cannot linger past its
---welcome on a screen nobody is looking at.
local function pendingInvite()
    if not PendingInvite then return nil end

    if GetGameTimer() > PendingInvite.expires then
        PendingInvite = nil
        return nil
    end

    return {
        id = PendingInvite.id,
        name = PendingInvite.name,
        from = PendingInvite.from,
        needsPassword = PendingInvite.needsPassword,
        text = PendingInvite.text,
        left = math.max(0, math.floor((PendingInvite.expires - GetGameTimer()) / 1000)),
    }
end

RegisterNUICallback('hubState', function(_, cb)
    if Mock then
        local state = mockState()

        state.invite = {
            id = 2, name = 'Kilo', from = 'Anna Hale', needsPassword = true,
            text = 'Anna Hale invited you to Kilo.', left = 84,
        }

        return cb(state)
    end

    local state = lib.callback.await('lofi_event:getState', false) or {}

    -- An invite means nothing once you are already in a squad; the join would
    -- only be refused. Dropped rather than hidden, so it is not waiting again
    -- the moment they leave.
    if state.squad then
        PendingInvite = nil
    else
        state.invite = pendingInvite()
    end

    cb(state)
end)

---Turning an invite down is a local act: the server was never waiting on an
---answer, so declining is just forgetting it.
RegisterNUICallback('hubInviteClear', function(_, cb)
    PendingInvite = nil
    cb(1)
end)

---Everybody online who is not in a squad — the list an admin picks a
---latecomer out of.
RegisterNUICallback('hubFree', function(_, cb)
    if Mock then
        return cb({
            { sid = 55, name = 'Ray Vance' },
            { sid = 61, name = 'Kim Ortiz' },
            { sid = 73, name = 'Sam Doyle' },
        })
    end

    cb(lib.callback.await('lofi_event:admin:free', false) or {})
end)

---Who is standing close enough to invite. The server measures it.
RegisterNUICallback('hubNearby', function(_, cb)
    if Mock then
        return cb({
            { sid = 12, name = 'John Shaft', distance = 4 },
            { sid = 27, name = 'Anna Hale', distance = 11 },
            { sid = 41, name = 'Dale Owen', distance = 22 },
        })
    end

    cb(lib.callback.await('lofi_event:nearby', false) or {})
end)

---Saving a fallback uniform reads the ped HERE, which is the only place that
---answer lives, and then hands it to the same server callback /eventoutfit
---used. Listing them rides along with the admin state instead of having a
---callback of its own — see hubAdmin.
RegisterNUICallback('hubOutfitSave', function(data, cb)
    if Mock then return cb({ ok = false, message = 'Demo squads — nothing is sent to the server.' }) end

    local name = type(data) == 'table' and data.name or nil

    if type(name) ~= 'string' or name == '' then
        return cb({ ok = false, message = 'Give it a name.' })
    end

    -- The squad outfit is worn over your own clothes, so capturing while it is
    -- on would save the uniform back over itself.
    if Outfit then
        return cb({ ok = false, message = 'Take the squad outfit off first — leave the squad, then capture.' })
    end

    local slots = readSlots()

    cb(lib.callback.await('lofi_event:saveUniform', false, name, {
        gender = bodyType(),
        components = slots.components,
        props = slots.props,
    }) or { ok = false, message = 'No response from the server.' })
end)

RegisterNUICallback('hubOutfitDelete', function(data, cb)
    if Mock then return cb({ ok = false, message = 'Demo squads — nothing is sent to the server.' }) end

    local key = type(data) == 'table' and data.key or nil

    if type(key) ~= 'string' or key == '' then
        return cb({ ok = false, message = 'Bad request.' })
    end

    cb(lib.callback.await('lofi_event:deleteUniform', false, key:lower())
        or { ok = false, message = 'No response from the server.' })
end)

---The admin view. Returns nil for a non-admin, which the panel draws as a
---refusal rather than an empty page.
RegisterNUICallback('hubAdmin', function(_, cb)
    if Mock then
        local state = mockState()

        return cb({
            demo = true,
            squads = {
                {
                    id = 1, name = 'Bravo', state = 'active', count = 5, size = 10,
                    alive = 3, down = 1, waiting = 1,
                    leaderName = 'Mike Lowrey', colorHex = state.squad.colorHex,
                    members = state.squad.members,
                },
            },
            vaults = {
                { citizenid = 'DEMO4', name = 'Chris Bell', squad = 'Bravo', slots = 14, orphan = false, online = true },
                { citizenid = 'DEMO9', name = 'Ray Vance', squad = 'Kilo', slots = 9, orphan = true, online = false },
            },
            outfits = {
                { key = 'patrol', label = 'Patrol', male = true, female = true, saved = true, active = true },
                { key = 'riot', label = 'Riot', male = true, female = false, saved = true, active = false },
            },
        })
    end

    local state = lib.callback.await('lofi_event:admin:list', false)

    -- Fetched in the SAME round trip as everything else on this tab. As its
    -- own request it arrived a beat late, so every refresh wiped the uniform
    -- list and put it back — which read as a flicker every two seconds.
    if state then
        state.outfits = lib.callback.await('lofi_event:listUniforms', false) or {}
    end

    cb(state)
end)

RegisterNUICallback('hubAction', function(data, cb)
    -- The seal on demo mode. Nothing gets past here to the server while the
    -- panel is showing squads that do not exist.
    if Mock then
        return cb({ ok = false, message = 'Demo squads — nothing is sent to the server.' })
    end

    local action = type(data) == 'table' and data.action or nil
    local arity = action and HUB_ACTIONS[action]

    if not arity then
        return cb({ ok = false, message = 'Unknown action.' })
    end

    local args = type(data.args) == 'table' and data.args or {}
    local result

    if action == 'gunsmithSet' then print(('[Fivestars_war] gunsmithSet from the panel: %s'):format(json.encode(args))) end

    if arity == 0 then
        result = lib.callback.await('lofi_event:' .. action, false)
    elseif arity == 1 then
        result = lib.callback.await('lofi_event:' .. action, false, args[1])
    else
        result = lib.callback.await('lofi_event:' .. action, false, args[1], args[2])
    end

    cb(result or { ok = false, message = 'No response from the server.' })
end)

---A roster push while the panel is open means what it is showing is already
---stale. Cheap: one message, and only while the page has something open.
function NudgeHub()
    if settingsOpen then SendNUIMessage({ action = 'hub:refresh' }) end
end

---The handshake. The page asks for its settings as soon as it loads, which
---covers the one race a pushed message cannot: the page not existing yet when
---the resource starts.
RegisterNUICallback('uiReady', function(_, cb)
    cb(uiSettings())
end)

---Sent by the page whenever the Settings tab is entered or left. The demo
---roster and demo feed rows are what the sliders are aimed at, so they follow
---the tab rather than the panel.
RegisterNUICallback('uiPreview', function(data, cb)
    if type(data) == 'table' and data.on then previewStart() else previewStop() end

    cb(1)
end)

RegisterNUICallback('uiSave', function(data, cb)
    if type(data) == 'table' then
        if type(data.hud) == 'table' then Prefs.hud = data.hud end
        if type(data.feed) == 'table' then Prefs.feed = data.feed end
    end

    local stored = savePrefs()

    closeSettings()

    -- Re-push what was actually stored rather than what was sent: the getters
    -- clamp, so this is the page's confirmation that its draft was accepted.
    pushSettings()

    -- The layout is live either way — only whether it survives a relog changes.
    notify(stored and 'success' or 'inform',
        stored and 'Layout saved on this machine.' or 'Layout applied, but it will not survive a relog.',
        'Event HUD')

    cb(1)
end)

RegisterNUICallback('uiReset', function(_, cb)
    Prefs.hud, Prefs.feed = {}, {}

    savePrefs()
    pushSettings()

    notify('inform', 'Back to the server defaults.', 'Event HUD')

    cb(uiSettings())
end)

---Cancel. Nothing was written, so handing the stored settings back is all it
---takes to undo every slider the player moved.
RegisterNUICallback('uiClose', function(_, cb)
    closeSettings()
    pushSettings()

    cb(1)
end)

CreateThread(function()
    loadPrefs()

    -- Belt and braces with the uiReady handshake: whichever arrives first wins
    -- and they agree, because both send the same shape.
    Wait(1000)
    pushSettings()
end)

-- ── Cleanup ───────────────────────────────────────────────────────────────

AddEventHandler('onResourceStop', function(resource)
    if resource ~= GetCurrentResourceName() then return end

    clearBlips()

    -- Radius blips are not owned by the resource that made them: stop without
    -- removing these and the circle stays painted on the map until the player
    -- reconnects, which is a long time to look at a dead event.
    if ClearZoneBlips then ClearZoneBlips() end

    -- A resource that stops holding NUI focus leaves the player unable to move
    -- with no way to get it back. Either panel counts.
    if settingsOpen or AdminPanelOpen then SetNuiFocus(false, false) end

    if Outfit then removeOutfit() end
end)

-- ================================================================ IN-ROUND HUD EXTRAS
RegisterNetEvent('lofi_event:roundHud', function(p)
    SendNUIMessage({ action = 'roundHud', data = p })
end)

-- Teammate nameplates: name + health + armour over each living squad-mate, drawn natively (no NUI traffic).
CreateThread(function()
    local npHex, npR, npG, npB
    local function hexRgb(h)
        h = tostring(h or '#c9577a'):gsub('#', '')
        return tonumber(h:sub(1, 2), 16) or 201, tonumber(h:sub(3, 4), 16) or 87, tonumber(h:sub(5, 6), 16) or 122
    end
    while true do
        local cfg = Config.Nameplates
        if cfg and cfg.enabled and hudVisible and Squad and Squad.members then
            local me = PlayerPedId()
            local mp = GetEntityCoords(me)
            -- the colour only changes with the squad, so parse it once, not every frame
            if npHex ~= Squad.colorHex then
                npHex = Squad.colorHex
                npR, npG, npB = hexRgb(npHex)
            end
            local r, g, b = npR, npG, npB
            local drew = false
            for i = 1, #Squad.members do
                local m = Squad.members[i]
                if m.sid and not m.me and not m.eliminated and m.online ~= false then
                    local pl = GetPlayerFromServerId(m.sid)
                    if pl ~= -1 then
                        local ped = GetPlayerPed(pl)
                        if ped ~= 0 and DoesEntityExist(ped) then
                            local pc = GetEntityCoords(ped)
                            if #(mp - pc) <= cfg.distance then
                                local on, sx, sy = GetScreenCoordFromWorldCoord(pc.x, pc.y, pc.z + 1.05)
                                if on then
                                    drew = true
                                    local hp = math.max(0.0, math.min(1.0, (GetEntityHealth(ped) - 100) / math.max(1, GetEntityMaxHealth(ped) - 100)))
                                    local ar = math.max(0.0, math.min(1.0, GetPedArmour(ped) / 100.0))
                                    SetTextFont(4); SetTextScale(0.0, 0.30); SetTextColour(r, g, b, 255); SetTextOutline(); SetTextCentre(true)
                                    BeginTextCommandDisplayText('STRING'); AddTextComponentSubstringPlayerName(m.name or '?')
                                    EndTextCommandDisplayText(sx, sy - 0.024)
                                    local w = 0.034
                                    DrawRect(sx, sy, w + 0.002, 0.007, 0, 0, 0, 170)
                                    DrawRect(sx - (w * (1 - hp)) / 2, sy, w * hp, 0.004, 236, 232, 238, 230)
                                    if ar > 0 then
                                        DrawRect(sx, sy - 0.0065, w + 0.002, 0.0035, 0, 0, 0, 150)
                                        DrawRect(sx - (w * (1 - ar)) / 2, sy - 0.0065, w * ar, 0.002, r, g, b, 230)
                                    end
                                end
                            end
                        end
                    end
                end
            end
            Wait(drew and 0 or 150)
        else
            Wait(500)
        end
    end
end)

-- ================================================================ SUPPLY DROPS
-- The server decides everything (where, what, who may open it). This only DRAWS it: a blip for the event, and
-- a local (non-networked) crate + parachute that falls and lands, created only while the player is near it.
FSDropC = { cur = nil }

local function dropBlips(c, on)
    if not on then
        if c.blipR and DoesBlipExist(c.blipR) then RemoveBlip(c.blipR) end
        if c.blipP and DoesBlipExist(c.blipP) then RemoveBlip(c.blipP) end
        c.blipR, c.blipP = nil, nil
        return
    end

    -- the area circle is only for a drop that is still worth running to; a looted one is just its grey case
    if not c.looted then
        c.blipR = AddBlipForRadius(c.x, c.y, c.z or 0.0, c.radius or 70.0)
        SetBlipColour(c.blipR, 5)
        SetBlipAlpha(c.blipR, 120)
    end

    c.blipP = AddBlipForCoord(c.x, c.y, c.z or 0.0)
    SetBlipSprite(c.blipP, 568)
    SetBlipColour(c.blipP, c.looted and 40 or 5)
    SetBlipScale(c.blipP, 0.9)
    SetBlipAsShortRange(c.blipP, false)
    BeginTextCommandSetBlipName('STRING')
    AddTextComponentSubstringPlayerName('Supply drop')
    EndTextCommandSetBlipName(c.blipP)
end

local function dropProps(c)
    if c.chuteObj and DoesEntityExist(c.chuteObj) then DeleteEntity(c.chuteObj) end
    if c.crate and DoesEntityExist(c.crate) then DeleteEntity(c.crate) end
    if c.flare then StopParticleFxLooped(c.flare, false) end
    if c.point then c.point:remove() end
    if c.textUi then lib.hideTextUI() end

    c.crate, c.chuteObj, c.flare, c.point, c.textUi, c.landed = nil, nil, nil, nil, nil, nil
end

local function dropClean(c)
    if not c then return end

    dropBlips(c, false)
    dropProps(c)
end

local function dropLoad(model)
    local hash = type(model) == 'number' and model or joaat(model)

    if not IsModelInCdimage(hash) then return nil end

    RequestModel(hash)

    local t = GetGameTimer() + 4000

    while not HasModelLoaded(hash) and GetGameTimer() < t do Wait(25) end

    return HasModelLoaded(hash) and hash or nil
end

local function dropGround(c)
    RequestCollisionAtCoord(c.x, c.y, (c.z or 0.0))

    local found, gz = GetGroundZFor_3dCoord(c.x, c.y, (c.z or 0.0) + 300.0, false)

    return found and gz or ((c.z or 0.0) - 1.0)
end

local function dropLanded(c)
    if c.landed then return end

    c.landed = true

    if c.chuteObj and DoesEntityExist(c.chuteObj) then DeleteEntity(c.chuteObj) end
    c.chuteObj = nil

    if c.crate and DoesEntityExist(c.crate) then
        SetEntityCoordsNoOffset(c.crate, c.x, c.y, c.gz, false, false, false)
        PlaceObjectOnGroundProperly(c.crate)
        FreezeEntityPosition(c.crate, true)
    end

    -- a flare so it can be seen from a distance
    RequestNamedPtfxAsset('core')

    local t = GetGameTimer() + 1500

    while not HasNamedPtfxAssetLoaded('core') and GetGameTimer() < t do Wait(25) end

    if not c.looted and HasNamedPtfxAssetLoaded('core') then
        UseParticleFxAsset('core')
        c.flare = StartParticleFxLoopedAtCoord('exp_grd_flare', c.x, c.y, c.gz + 0.3, 0.0, 0.0, 0.0, 1.6, false, false, false, false)
    end

    c.point = lib.points.new({
        coords = vec3(c.x, c.y, c.gz),
        distance = c.openRadius or 3.0,
        onEnter = function()
            lib.showTextUI('[E]  Open the supply drop')
            c.textUi = true
        end,
        onExit = function()
            lib.hideTextUI()
            c.textUi = nil
        end,
        nearby = function()
            if IsControlJustReleased(0, 38) and not c.opening then
                c.opening = true

                local res = lib.callback.await('lofi_event:dropOpen', false)

                if res and not res.ok and res.message then notify('error', res.message, 'Supply drop') end

                SetTimeout(800, function() c.opening = false end)
            end
        end,
    })
end

RegisterNetEvent('lofi_event:drop', function(v)
    if type(v) ~= 'table' then return end

    dropClean(FSDropC.cur)

    local now = GetGameTimer()

    FSDropC.cur = {
        id = v.id, x = v.x + 0.0, y = v.y + 0.0, z = (v.z or 0.0) + 0.0,
        landAt = now + (v.fallLeft or 0), fallMs = v.fallMs or 25000, height = v.height or 220.0,
        radius = v.radius, openRadius = v.openRadius, crateModel = v.crate, chuteModel = v.chute,
        looted = v.looted and true or false,
    }

    dropBlips(FSDropC.cur, true)

    if (v.fallLeft or 0) > 0 then
        notify('inform', ('A supply drop is coming down. It lands in %d s, marked on your map.'):format(math.ceil(v.fallLeft / 1000)), 'Supply drop')
    else
        notify('inform', 'A supply drop is waiting, marked on your map.', 'Supply drop')
    end
end)

RegisterNetEvent('lofi_event:dropLooted', function(id)
    local c = FSDropC.cur

    if not c or c.id ~= id or c.looted then return end

    c.looted = true

    -- no more area circle, the case icon goes grey, the flare burns out
    if c.blipR and DoesBlipExist(c.blipR) then RemoveBlip(c.blipR) end
    c.blipR = nil

    if c.blipP and DoesBlipExist(c.blipP) then SetBlipColour(c.blipP, 40) end

    if c.flare then
        StopParticleFxLooped(c.flare, false)
        c.flare = nil
    end

    notify('inform', 'The supply drop has been looted.', 'Supply drop')
end)

RegisterNetEvent('lofi_event:dropEnd', function(id)
    local c = FSDropC.cur

    if not c or c.id ~= id then return end

    dropClean(c)
    FSDropC.cur = nil

    notify('inform', 'The supply drop is gone.', 'Supply drop')
end)

AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then dropClean(FSDropC.cur) end
end)

-- One cheap loop: idle (1 s) with no drop; with one, it only creates the crate when the player is within 450 m
-- and only runs per frame while that crate is actually falling.
CreateThread(function()
    while true do
        local c = FSDropC.cur

        if not c then
            Wait(1000)
        else
            local pos = GetEntityCoords(PlayerPedId())
            local dist = #(vec2(pos.x, pos.y) - vec2(c.x, c.y))
            local now = GetGameTimer()

            if dist < 450.0 and not c.crate and not c.spawning then
                c.spawning = true

                local crateHash = dropLoad(c.crateModel or 'prop_drop_armscrate_01')

                if crateHash then
                    c.gz = dropGround(c)

                    local falling = now < c.landAt
                    local startZ = c.gz + c.height
                    local t = falling and math.max(0.0, math.min(1.0, 1.0 - ((c.landAt - now) / c.fallMs))) or 1.0
                    local z = startZ - (startZ - c.gz) * t

                    c.crate = CreateObjectNoOffset(crateHash, c.x, c.y, z, false, false, false)
                    SetEntityAsMissionEntity(c.crate, true, true)
                    SetModelAsNoLongerNeeded(crateHash)
                    c.startZ = startZ

                    if falling then
                        local chuteHash = dropLoad(c.chuteModel or 'p_cargo_chute_s')

                        if chuteHash then
                            c.chuteObj = CreateObjectNoOffset(chuteHash, c.x, c.y, z, false, false, false)
                            AttachEntityToEntity(c.chuteObj, c.crate, 0, 0.0, 0.0, 0.1, 0.0, 0.0, 0.0, false, false, false, false, 2, true)
                            SetModelAsNoLongerNeeded(chuteHash)
                        end
                    else
                        dropLanded(c)
                    end
                end

                c.spawning = false
            end

            if c.crate and not c.landed then
                if now >= c.landAt then
                    dropLanded(c)
                else
                    local t = 1.0 - ((c.landAt - now) / c.fallMs)

                    SetEntityCoordsNoOffset(c.crate, c.x, c.y, c.startZ - (c.startZ - c.gz) * t, false, false, false)
                    Wait(0)
                end
            elseif dist > 700.0 and c.crate then
                -- walked far away: the local props go, and come back when they do
                dropProps(c)
                Wait(500)
            else
                Wait(c.crate and 500 or 750)
            end
        end
    end
end)

-- ══════════════════════════════════════════════════════════════════════════
--  STEAL THE FLAG: what the player sees. The server decides everything (who holds what, who scored); this only
--  draws it: map blips, a marker on flags that are close, and it keeps the carrier out of vehicles.
--  Global table, not locals: this file is close to Lua's local limit.
-- ══════════════════════════════════════════════════════════════════════════
CTF = { carrying = false, state = nil, blips = {}, near = {}, hold = nil }

function CTF.rgb(hex)
    hex = tostring(hex or '#c9577a'):gsub('#', '')
    return tonumber(hex:sub(1, 2), 16) or 201, tonumber(hex:sub(3, 4), 16) or 87, tonumber(hex:sub(5, 6), 16) or 122
end

function CTF.clearBlips()
    for _, set in pairs(CTF.blips) do
        for _, b in pairs(set) do
            if b and DoesBlipExist(b) then RemoveBlip(b) end
        end
    end

    CTF.blips = {}
end

function CTF.makeBlip(x, y, z, sprite, colour, scale, name, pulse)
    local b = AddBlipForCoord(x + 0.0, y + 0.0, z + 0.0)

    SetBlipSprite(b, sprite)
    SetBlipColour(b, colour or 0)
    SetBlipScale(b, scale + 0.0)
    SetBlipAsShortRange(b, false)
    if pulse then SetBlipFlashes(b, true) end

    BeginTextCommandSetBlipName('STRING')
    AddTextComponentSubstringPlayerName(name)
    EndTextCommandSetBlipName(b)

    return b
end

---Rebuilt from the server's state each time it changes (it only sends on change), so there is no per-frame work.
function CTF.refreshBlips()
    CTF.clearBlips()

    local s = CTF.state

    if not s or not s.active then return end

    for i = 1, #s.flags do
        local f = s.flags[i]
        local set = {}

        -- the base
        set.home = CTF.makeBlip(f.hx, f.hy, f.hz, 38, f.blip, 0.9, f.name .. ' flag (base)', false)

        -- a flag that is away from home: on the carrier (revealed to everybody) or on the ground
        if f.state == 'carried' and s.reveal ~= false then
            set.moving = CTF.makeBlip(f.x, f.y, f.z, 126, f.blip, 1.1, f.name .. ' flag: ' .. (f.by or 'carrier'), true)
        elseif f.state == 'dropped' then
            set.moving = CTF.makeBlip(f.x, f.y, f.z, 126, f.blip, 1.0, f.name .. ' flag (dropped)', true)
        end

        CTF.blips[f.id] = set
    end
end

RegisterNetEvent('lofi_event:ctf:state', function(p)
    if type(p) ~= 'table' then return end

    if not p.active and not p.final then
        CTF.state, CTF.near = nil, {}
        CTF.clearBlips()
        SendNUIMessage({ action = 'ctfHud', data = false })
        return
    end

    CTF.state = p
    CTF.refreshBlips()
    SendNUIMessage({ action = 'ctfHud', data = (not p.preview) and p or false })

    if p.final then CTF.near = {} end

    CreateThread(CTF.syncProps)
end)

RegisterNetEvent('lofi_event:ctf:carry', function(on)
    CTF.carrying = on and true or false

    if not CTF.carrying then return end

    notify('inform', 'You have the flag. Take it to your own flag, or press ' .. (Config.CTF and Config.CTF.dropKey or 'G') .. ' to drop it.', 'Steal the Flag')

    -- a flag cannot ride in a car: out you get
    local ped = PlayerPedId()

    if IsPedInAnyVehicle(ped, false) then TaskLeaveVehicle(ped, GetVehiclePedIsIn(ped, false), 16) end
end)

-- Keep the carrier on foot: only runs while carrying, so it costs nothing the rest of the time.
CreateThread(function()
    while true do
        if CTF.carrying then
            DisableControlAction(0, 23, true)    -- enter vehicle
            Wait(0)
        else
            Wait(500)
        end
    end
end)

-- Slow discovery: which flags are within 150 m. Only these are drawn per frame.
CreateThread(function()
    while true do
        local s = CTF.state

        if s and s.active then
            local me = GetEntityCoords(PlayerPedId())
            local near = {}

            for i = 1, #s.flags do
                local f = s.flags[i]

                if f.state ~= 'carried' then
                    local at = vector3(f.x, f.y, f.z)

                    if #(me - at) <= 150.0 then
                        local r, g, b = CTF.rgb(f.hex)
                        near[#near + 1] = { x = f.x, y = f.y, z = f.z, r = r, g = g, b = b, name = f.name, home = f.state == 'home' }
                    end
                end
            end

            CTF.near = near
            Wait(500)
        else
            CTF.near = {}
            Wait(1000)
        end
    end
end)

-- Per-frame drawing, only while a flag is close.
CreateThread(function()
    while true do
        local near = CTF.near

        if #near == 0 then
            Wait(500)
        else
            for i = 1, #near do
                local f = near[i]

                -- ground ring (the pickup / capture area)
                DrawMarker(1, f.x, f.y, f.z - 0.95, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 4.0, 4.0, 0.6, f.r, f.g, f.b, 110, false, false, 2, false, nil, nil, false)

                local on, sx, sy = GetScreenCoordFromWorldCoord(f.x, f.y, f.z + 1.6)

                if on then
                    SetTextFont(4); SetTextScale(0.0, 0.34); SetTextColour(f.r, f.g, f.b, 255); SetTextOutline(); SetTextCentre(true)
                    BeginTextCommandDisplayText('STRING')
                    AddTextComponentSubstringPlayerName((f.name or '?'):upper() .. (f.home and ' FLAG' or ' FLAG - DROPPED'))
                    EndTextCommandDisplayText(sx, sy)
                end
            end

            Wait(0)
        end
    end
end)

-- ── the flag props ─────────────────────────────────────────────────────────
-- Local objects, one per flag, made and deleted here (never networked). A flag at home or on the ground is planted
-- at its spot while you are within 250 m. A carried flag is attached to the carrier's back, on every client that has
-- the carrier in scope. The server only says where each flag is and who holds it.
CTF.props = {}
CTF.syncing = false

function CTF.carryCfg()
    return (Config.CTF and Config.CTF.carry) or { bone = 24816, x = 0.0, y = -0.18, z = 0.0, rx = 0.0, ry = 0.0, rz = 0.0 }
end

function CTF.loadModel(name)
    local hash = joaat(name)

    if not IsModelInCdimage(hash) then return nil end

    RequestModel(hash)

    local t = GetGameTimer() + 3000

    while not HasModelLoaded(hash) and GetGameTimer() < t do Wait(25) end

    return HasModelLoaded(hash) and hash or nil
end

function CTF.dropProp(id)
    local p = CTF.props[id]

    if p and p.obj and DoesEntityExist(p.obj) then
        DetachEntity(p.obj, true, true)
        DeleteEntity(p.obj)
    end

    if p and p.hash then SetModelAsNoLongerNeeded(p.hash) end

    CTF.props[id] = nil
end

---Stand a flag on the ground. The model's pivot is not at its foot, so the lowest point of the model (from its
---dimensions) is put on the ground height instead of the pivot, and it is kept upright. Returns true once the
---ground was actually found (collision is not loaded far away, so a far flag is fixed again when you get close).
function CTF.ground(obj, hash, x, y, z)
    local found, gz = GetGroundZFor_3dCoord(x + 0.0, y + 0.0, z + 3.0, false)
    local minDim = GetModelDimensions(hash)
    local base = found and gz or z
    local lift = minDim and -minDim.z or 0.0

    SetEntityRotation(obj, 0.0, 0.0, 0.0, 2, true)
    SetEntityCoordsNoOffset(obj, x + 0.0, y + 0.0, base + lift, false, false, false)
    FreezeEntityPosition(obj, true)

    return found and true or false
end

function CTF.attach(obj, ped)
    local k = CTF.carryCfg()

    AttachEntityToEntity(obj, ped, GetPedBoneIndex(ped, k.bone or 24816), k.x + 0.0, k.y + 0.0, k.z + 0.0,
        k.rx + 0.0, k.ry + 0.0, k.rz + 0.0, true, true, false, false, 2, true)
end

---Make the props match the state. Only one pass runs at a time.
function CTF.syncProps()
    if CTF.syncing then return end

    CTF.syncing = true

    local s = CTF.state
    local want = {}

    if s and s.active and s.flags then
        local me = GetEntityCoords(PlayerPedId())

        for i = 1, #s.flags do
            local f = s.flags[i]

            if f.state == 'carried' and f.sid then
                local pl = GetPlayerFromServerId(f.sid)
                local ped = pl ~= -1 and GetPlayerPed(pl) or 0

                if ped ~= 0 and DoesEntityExist(ped) then
                    want[f.id] = { mode = 'carry', model = f.carryModel or f.model, ped = ped, key = 'c' .. f.sid }
                end
            elseif #(me - vector3(f.x, f.y, f.z)) <= 250.0 then
                want[f.id] = { mode = 'ground', model = f.model, x = f.x, y = f.y, z = f.z,
                    key = ('g%.0f:%.0f'):format(f.x, f.y) }
            end
        end
    end

    for id, p in pairs(CTF.props) do
        local w = want[id]

        if not w or w.key ~= p.key or w.model ~= p.model or (p.obj and not DoesEntityExist(p.obj)) then CTF.dropProp(id) end
    end

    for id, p in pairs(CTF.props) do
        if p.mode == 'ground' and not p.grounded and p.obj and DoesEntityExist(p.obj) then
            local me = GetEntityCoords(PlayerPedId())

            if #(me - vector3(p.x, p.y, p.z)) <= 80.0 then
                p.grounded = CTF.ground(p.obj, p.hash, p.x, p.y, p.z)
            end
        end
    end

    for id, w in pairs(want) do
        if not CTF.props[id] and w.model then
            local hash = CTF.loadModel(w.model)

            if hash then
                local obj, grounded

                if w.mode == 'carry' then
                    local at = GetEntityCoords(w.ped)
                    obj = CreateObject(hash, at.x, at.y, at.z, false, false, false)
                    SetEntityCollision(obj, false, false)
                    CTF.attach(obj, w.ped)
                else
                    obj = CreateObject(hash, w.x, w.y, w.z, false, false, false)
                    SetEntityCollision(obj, false, false)
                    grounded = CTF.ground(obj, hash, w.x, w.y, w.z)
                end

                CTF.props[id] = { obj = obj, key = w.key, model = w.model, hash = hash, mode = w.mode,
                    x = w.x, y = w.y, z = w.z, grounded = grounded }
            end
        end
    end

    CTF.syncing = false
end

-- Keeps props in step with players moving in and out of range, and carriers streaming in and out.
CreateThread(function()
    while true do
        if CTF.state and CTF.state.active then
            CTF.syncProps()
            Wait(750)
        else
            if next(CTF.props) then CTF.syncProps() end
            Wait(1500)
        end
    end
end)

-- /ctfoffset x y z rx ry rz : move the carried flag on your own back to find the right fit, then copy it into config.lua.
RegisterCommand('ctfoffset', function(_, args)
    local k = CTF.carryCfg()

    if #args >= 3 then
        k.x, k.y, k.z = tonumber(args[1]) or k.x, tonumber(args[2]) or k.y, tonumber(args[3]) or k.z
        k.rx, k.ry, k.rz = tonumber(args[4]) or k.rx or 0.0, tonumber(args[5]) or k.ry or 0.0, tonumber(args[6]) or k.rz or 0.0

        for id, p in pairs(CTF.props) do
            if p.key and p.key:sub(1, 1) == 'c' and p.obj and DoesEntityExist(p.obj) then
                local pl = GetPlayerFromServerId(tonumber(p.key:sub(2)))
                if pl ~= -1 then CTF.attach(p.obj, GetPlayerPed(pl)) end
            end
        end
    end

    print(('ctf carry offset: x=%.2f y=%.2f z=%.2f  rx=%.1f ry=%.1f rz=%.1f'):format(k.x, k.y, k.z, k.rx or 0, k.ry or 0, k.rz or 0))
    notify('inform', ('Carry offset: %.2f %.2f %.2f / %.0f %.0f %.0f'):format(k.x, k.y, k.z, k.rx or 0, k.ry or 0, k.rz or 0), 'Steal the Flag')
end, false)

-- Drop the flag you are carrying. The server checks you really are the carrier.
RegisterCommand('dropflag', function()
    if CTF.carrying then TriggerServerEvent('lofi_event:ctf:dropReq') end
end, false)

RegisterKeyMapping('dropflag', 'Steal the Flag: drop the flag', 'keyboard', (Config.CTF and Config.CTF.dropKey) or 'G')

AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end

    for id in pairs(CTF.props) do CTF.dropProp(id) end

    CTF.clearBlips()
end)
