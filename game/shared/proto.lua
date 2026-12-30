-- Network protocol: message ids, channels and the encoders both sides share.
local buf = require 'lib.buf'

local proto = {}

proto.VERSION = 13 -- 12: bunny hopping (both sides must move alike). 13: dropped weapons, !tp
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
proto.C_MAP = 8          -- before joining: u8 1 + u32 piece (send me that piece of the map file), u8 2 (the map is loaded)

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
proto.S_WEAPONLIST = 112 -- u16 count, then count x str weapon names, in server weapon id order (ids are 1-based)
proto.S_MAPINFO = 114    -- before the welcome, only when the map is a file: str name, u32 size, str sha256 (hex), str credits (JSON), u8 may be asked for
proto.S_MAPDATA = 115    -- u32 piece, then up to 16 KB of the map file (server/bigmap.lua, client/mapfetch.lua)
proto.S_ADDONMANIFEST = 113 -- u16 count, then count x (str path, u32 size): the server's addon files, for clients to download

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
proto.PF_VR = 16 -- a VR player: the snapshot carries the head and hand poses (proto.writePose)

-- prop flags in snapshots
proto.PROP_BALL = 1
proto.PROP_HELD = 2     -- carried (hands or physics gun): movement ignores it
proto.PROP_FROZEN = 4   -- frozen in place by the physics gun
proto.PROP_MODEL = 8    -- a model prop: the size byte is the model's index in shared/props.lua
proto.PROP_GHOST = 16   -- touches nothing, floats (text screens, mirrors): server sv.setGhost

-- usercmd: what the client wants to do on one tick
--   seq, buttons, yaw, pitch, forward(-1..1), side(-1..1), weapon, viewTick (for lag compensation),
--   mousex, mousey (raw mouse movement this tick, like GMod's CUserCmd:GetMouseX), wheel (mouse wheel clicks),
--   VR (only when set): roomx, roomz (meters the head walked in the room this tick, world axes) and
--   aimx, aimy, aimz (where shots and use start, relative to the eye: the hand holding the gun),
--   pose (the head and both hands for the avatar, proto.writePose)

-- VR body pose: 25 numbers, the head, the left hand and the right hand, each a position relative to the player's feet
-- (world axes, meters) and a world orientation quaternion (x, y, z, w), then how far each finger is curled (0..1):
-- left thumb, index, middle, ring, little, then the right hand's (proto.FINGERS). 52 bytes.
proto.POSE_SIZE = 31
proto.FINGERS = { 'thumb', 'index', 'middle', 'ring', 'little' }
function proto.writePose(w, pose)
  for i = 0, 2 do
    local b = i * 7
    w:fx16(pose[b + 1], 1000):fx16(pose[b + 2], 1000):fx16(pose[b + 3], 1000)
    w:fx16(pose[b + 4], 32767):fx16(pose[b + 5], 32767):fx16(pose[b + 6], 32767):fx16(pose[b + 7], 32767)
  end
  for i = 22, 31 do w:u8(math.max(0, math.min(255, math.floor((pose[i] or 0) * 255 + .5)))) end
end

function proto.readPose(r)
  local pose = {}
  for i = 0, 2 do
    local b = i * 7
    pose[b + 1], pose[b + 2], pose[b + 3] = r:fx16(1000), r:fx16(1000), r:fx16(1000)
    pose[b + 4], pose[b + 5], pose[b + 6], pose[b + 7] = r:fx16(32767), r:fx16(32767), r:fx16(32767), r:fx16(32767)
  end
  for i = 22, 31 do pose[i] = r:u8() / 255 end
  return pose
end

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
  local vr = c.roomx or c.aimx
  w:u8((vr and 1 or 0) + (c.pose and 2 or 0))
  if vr then
    local function mm(v) return math.max(-32768, math.min(32767, math.floor((v or 0) * 1000 + .5))) end
    local function cm(v) return math.max(-127, math.min(127, math.floor((v or 0) * 100 + .5))) end
    w:i16(mm(c.roomx)) w:i16(mm(c.roomz))
    w:i8(cm(c.aimx)) w:i8(cm(c.aimy)) w:i8(cm(c.aimz))
  end
  if c.pose then proto.writePose(w, c.pose) end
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
  local f = r:u8()
  if bit.band(f, 1) ~= 0 then
    c.roomx, c.roomz = r:i16() / 1000, r:i16() / 1000
    c.aimx, c.aimy, c.aimz = r:i8() / 100, r:i8() / 100, r:i8() / 100
  end
  if bit.band(f, 2) ~= 0 then c.pose = proto.readPose(r) end
  return c
end

proto.writer = buf.writer
proto.reader = buf.reader

return proto
