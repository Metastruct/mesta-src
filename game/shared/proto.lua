-- Network protocol: message ids, channels and the encoders both sides share.
local buf = require 'lib.buf'

local proto = {}

proto.VERSION = 7
proto.DEFAULT_PORT = 27016

-- enet channels
proto.CH_RELIABLE = 0   -- chat, joins, convars, events that must arrive
proto.CH_STATE = 1      -- usercmds and snapshots (unreliable)
proto.CH_VOICE = 2      -- voice (unreliable)
proto.CHANNELS = 3

-- client -> server
proto.C_HELLO = 1
proto.C_CMD = 2
proto.C_CHAT = 3
proto.C_VOICE = 4
proto.C_SETINFO = 5
proto.C_RCON = 6
proto.C_NET = 7          -- net library message (shared/net.lua)

-- server -> client
proto.S_WELCOME = 101
proto.S_SNAPSHOT = 102
proto.S_PLAYERINFO = 103
proto.S_PLAYERLEAVE = 104
proto.S_CHAT = 105
proto.S_VOICE = 106
proto.S_EVENT = 107
proto.S_CONVAR = 108
proto.S_PRINT = 109
proto.S_NET = 110        -- net library message
proto.S_NETSTRINGS = 111 -- u16 count, then (u16 id, str name): network string table entries

-- events
proto.EV_SHOT = 1       -- shooter, from, to, hit kind
proto.EV_DAMAGE = 2     -- victim, attacker, amount, health
proto.EV_DEATH = 3      -- victim, attacker
proto.EV_SPAWN = 4      -- player
proto.EV_RELOAD = 5     -- player, weapon id

-- buttons
proto.IN_ATTACK = 1
proto.IN_ATTACK2 = 2
proto.IN_JUMP = 4
proto.IN_DUCK = 8
proto.IN_SPEED = 16
proto.IN_USE = 32
proto.IN_RELOAD = 64

-- player flags in snapshots
proto.PF_ONGROUND = 1
proto.PF_DEAD = 2
proto.PF_TALKING = 4
proto.PF_DUCKED = 8

-- prop flags in snapshots
proto.PROP_BALL = 1
proto.PROP_HELD = 2     -- carried (hands or physics gun): movement ignores it
proto.PROP_FROZEN = 4   -- frozen in place by the physics gun
proto.PROP_MODEL = 8    -- a model prop: the size byte is the model's index in shared/props.lua
proto.PROP_GHOST = 16   -- touches nothing, floats (text screens, mirrors): server sv.setGhost

-- usercmd: what the client wants to do on one tick
--   seq, buttons, yaw, pitch, forward(-1..1), side(-1..1), weapon, viewTick (for lag compensation),
--   mousex, mousey (raw mouse movement this tick, like GMod's CUserCmd:GetMouseX), wheel (mouse wheel clicks)
function proto.writeCmd(w, c)
  w:u32(c.seq)
  w:u16(c.buttons)
  w:f32(c.yaw)
  w:f32(c.pitch)
  w:i8(math.floor(c.forward * 127 + .5))
  w:i8(math.floor(c.side * 127 + .5))
  w:u8(c.weapon)
  w:f32(c.viewTick or 0)
  w:i16(math.max(-32768, math.min(32767, math.floor(c.mousex or 0))))
  w:i16(math.max(-32768, math.min(32767, math.floor(c.mousey or 0))))
  w:i8(math.max(-127, math.min(127, c.wheel or 0)))
end

function proto.readCmd(r)
  local c = {}
  c.seq = r:u32()
  c.buttons = r:u16()
  c.yaw = r:f32()
  c.pitch = r:f32()
  c.forward = r:i8() / 127
  c.side = r:i8() / 127
  c.weapon = r:u8()
  c.viewTick = r:f32()
  c.mousex, c.mousey, c.wheel = r:i16(), r:i16(), r:i8()
  return c
end

proto.writer = buf.writer
proto.reader = buf.reader

return proto
