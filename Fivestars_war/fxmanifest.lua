-- shared_script '@WaveShield/resource/include.lua'  -- WaveShield is not installed on this Qbox box

-- This line belongs on LIVE (.82) only. The dev box (.83) does not run
-- WaveShield and its server.cfg says never to re-enable it, so the copy there
-- has this commented out. Strip it again if this folder is ever pulled back
-- down to dev.

fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name 'lofi_event'
author 'lofi_boy'
version '1.0.0'
description 'LOFI EVENT — /event squads with a forced uniform and a fixed loadout, and a vault that gives every player their real inventory back'

shared_scripts {
    '@ox_lib/init.lua',
    'config.lua',
}

client_script 'client.lua'

server_scripts {
    '@oxmysql/lib/MySQL.lua',
    'server.lua',
}

ui_page 'web/index.html'

-- Page-to-game requests are only accepted for callbacks this resource registered (defence against forged
-- NUI posts from the browser console / a cheat menu). Needs FiveM build 9549+.
nui_callback_strict_mode 'true'

files {
    'web/index.html',
    'web/style.css',
    'web/app.js',
    'web/fonts.css',
    'web/fivestars.css',
    'web/fx.js',
    'web/hub.js',
    'web/hub.css',
    'web/squad.js',
    'web/squad.css',
    'web/admin.css',
    'web/admindemo.js',
    'web/fonts/*.woff2',
    'web/img/*.webp',
}

dependencies {
    'ox_lib',
    'ox_inventory',
    'oxmysql',
    'qb-core',
    'illenium-appearance',
}
