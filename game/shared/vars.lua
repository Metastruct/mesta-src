-- Replicated gameplay convars. The server owns them; clients receive the values (S_CONVAR)
-- so prediction runs with the same movement parameters.
local con = require 'shared.convar'
local pm = require 'shared.pmove'

local vars = {}

local function movevar(name, key, help)
  return con.var({
    name = name, default = pm.params[key], help = help, flags = { replicated = true },
    onchange = function(v) pm.params[key] = tonumber(v.value) or pm.params[key] end,
  })
end

vars.gravity = movevar('sv_gravity', 'gravity', 'Gravity, m/s^2')
vars.speed = movevar('sv_speed', 'speed', 'Walk speed, m/s')
vars.runspeed = movevar('sv_runspeed', 'runspeed', 'Run (+speed) speed, m/s')
vars.accel = movevar('sv_accelerate', 'accel', 'Ground acceleration')
vars.airaccel = movevar('sv_airaccelerate', 'airaccel', 'Air acceleration')
vars.friction = movevar('sv_friction', 'friction', 'Ground friction')
vars.jumpspeed = movevar('sv_jumpspeed', 'jumpspeed', 'Jump launch speed, m/s')

vars.tickrate = con.var({ name = 'sv_tickrate', default = 66, min = 10, max = 256, flags = { replicated = true }, help = 'Server simulation ticks per second' })
vars.sky = con.var({ name = 'sv_skyname', default = 'night', flags = { replicated = true }, help = 'Sky shader (clients may override with r_sky)' })
vars.cheats = con.var({ name = 'sv_cheats', default = 0, flags = { replicated = true }, help = 'Allow cheat commands' })
vars.noclip = con.var({ name = 'sbox_noclip', default = 1, flags = { replicated = true }, help = 'Allow players to noclip (V); addons can still refuse with the PlayerNoClip hook' })
-- FastDL (client/fastdl.lua): where clients download content they need only sometimes (radio music)
vars.downloadurl = con.var({ name = 'sv_downloadurl', flags = { replicated = true },
  default = 'https://raw.githubusercontent.com/Metastruct/mesta-src/main/game/', -- (the http plugin refuses jsDelivr's '@' URLs)
  help = 'Base URLs (space separated, ending in /) clients download content from, like addons/radio/music/*.ogg' })

-- GMod move types (same values as GMod); players use MOVETYPE_WALK or MOVETYPE_NOCLIP
MOVETYPE_NONE, MOVETYPE_WALK, MOVETYPE_NOCLIP = 0, 2, 8

return vars
