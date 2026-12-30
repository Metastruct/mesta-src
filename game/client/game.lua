-- Client game state + networking: connection, prediction/reconciliation of the local player,
-- interpolation of everything else (Source style: render cl_interp behind the newest snapshot).
local enet = require 'enet'
local con = require 'shared.convar'
local proto = require 'shared.proto'
local pm = require 'shared.pmove'
local level = require 'shared.level'
local vars = require 'shared.vars'
local util = require 'shared.util'
local weapons = require 'shared.weapons'
local emoji = require 'shared.emoji'
local input = require 'client.input'
local voice = require 'client.voice'
local net = require 'shared.net'
local netdebug = require 'shared.netdebug'
local footsteps = require 'client.footsteps'
local avatar = require 'client.avatar'
local props = require 'shared.props'
local sounds = require 'client.sounds'
local playercolor = require 'shared.playercolor'
local mapfetch = require 'client.mapfetch'

local cl = {
  state = 'disconnected',
  address = nil,
  myId = nil,
  tickrate = 66,
  players = {},
  useBlockers = {}, -- addon -> true: it takes the E key this frame
  attackBlockers = {}, -- name -> true: it takes the attack button this frame (client/worldui.lua)
  props = {},
  cmdSeq = 0,
  cmds = {},
  tickAccum = 0,
  estTick = nil,
  renderTick = 0,
  latestTick = 0,
  weapon = 1,
  lastWeapon = 1,
  health = 100,
  dead = false,
  effects = {},      -- tracers, impacts
  events = {},       -- callbacks set by hud/view
  chat = {},
  killfeed = {},
  stats = { inBytes = 0, outBytes = 0, snapshots = 0, predErrors = 0, lost = 0, snapTimes = {}, frameTimes = {} },
  serverStats = { tickrate = 0, frameMs = 0 },
  errorX = 0, errorY = 0, errorZ = 0,
  hostname = '',
}
CL = cl
mapfetch.init(cl)

local cl_interp = con.var({ name = 'cl_interp', default = 0.1, min = 0, max = 0.5, flags = { archive = true }, help = 'Interpolation delay, seconds' })
local cl_interp_ratio = con.var({ name = 'cl_interp_ratio', default = 2, min = 1, max = 5, flags = { archive = true }, help = 'Snapshots to buffer (interp = max(cl_interp, ratio/updaterate))' })
local cl_predict = con.var({ name = 'cl_predict', default = 1, help = 'Client-side movement prediction' })
local cl_smoothtime = con.var({ name = 'cl_smoothtime', default = 0.1, help = 'Seconds to smooth out prediction errors' })
local cl_extrapolate = con.var({ name = 'cl_extrapolate_amount', default = 0.25, help = 'Max seconds to extrapolate when snapshots are late' })
local cl_showerror = con.var({ name = 'cl_showerror', default = 0, help = 'Print prediction errors' })
local nameVar = con.var({ name = 'name', default = 'player', flags = { archive = true }, help = 'Your name' })
local modelVar = con.var({ name = 'cl_playermodel', default = 'cosmicperson', flags = { archive = true }, help = 'Player model (see models)' })
-- your colour (name tag, scoreboard avatar, the default avatar's tint): "r g b", 0-1 or 0-255; empty = one from your name
local colorVar = con.var({ name = 'cl_playercolor', default = '', flags = { archive = true, multiword = true },
  help = 'Your colour: "r g b" (0-1 or 0-255) or #rrggbb; empty = from your name' })
local rconPassword = con.var({ name = 'rcon_password', default = '', help = 'Password for rcon' })
local fakelag = con.var({ name = 'net_fakelag', default = 0, help = 'Simulated extra latency in ms (both ways)' })
local fakeloss = con.var({ name = 'net_fakeloss', default = 0, help = 'Simulated packet loss % for unreliable traffic' })

local W = proto.writer(1024)

---------------------------------------------------------------------------
-- sending
---------------------------------------------------------------------------
local lagQueue = {}

local function rawSend(data, channel, flag)
  if not cl.peer then return end
  cl.stats.outBytes = cl.stats.outBytes + #data
  netdebug.engine('->', data, 'server')
  cl.peer:send(data, channel, flag)
end

local function send(data, channel, flag)
  channel, flag = channel or proto.CH_RELIABLE, flag or 'reliable'
  if flag ~= 'reliable' and fakeloss:num() > 0 and lovr.math.random() * 100 < fakeloss:num() then return end
  if fakelag:num() > 0 then
    lagQueue[#lagQueue + 1] = { t = lovr.timer.getTime() + fakelag:num() / 1000, data = data, channel = channel, flag = flag }
  else
    rawSend(data, channel, flag)
  end
end
cl.send = send

---------------------------------------------------------------------------
-- level
---------------------------------------------------------------------------
-- path, hash: of a map from a file (client/mapfetch.lua)
function cl.loadLevel(name, path, hash)
  if cl.level and cl.level.name == name and cl.level.hash == hash then return end
  local old = cl.level
  cl.level = level.load(name, path)
  cl.level.hash = hash
  if old and old.big then old.big.file:close() end
  cl.world = cl.level.world
  if cl.events.levelLoaded then
    local ok, err = pcall(cl.events.levelLoaded, cl.level)
    if not ok then -- not half of it: the next try starts anew
      cl.level, cl.world = nil, nil
      error(err, 0)
    end
  end
end

---------------------------------------------------------------------------
-- connection
---------------------------------------------------------------------------
function cl.connect(address)
  cl.disconnect()
  net.Reset() -- ids come from the new server
  address = address or 'localhost'
  if not address:find(':') then address = address .. ':' .. proto.DEFAULT_PORT end
  cl.address = address
  cl.host = enet.host_create(nil, 1, proto.CHANNELS)
  local ok, peer = pcall(cl.host.connect, cl.host, address, proto.CHANNELS)
  if not ok or not peer then
    con.print('connect failed: ' .. tostring(peer))
    cl.host = nil
    return
  end
  cl.peer = peer
  cl.state = 'connecting'
  cl.connectStart = lovr.timer.getTime()
  cl.answered = false
  cl.problem = nil
  con.printf('Connecting to %s...', address)
end

-- after a lost connection or no answer: try again by itself, after 5 s and then less often, up to 30 s. Any connect
-- or disconnect of the player's own ends that (cl.retryAt).
local retryWait = 5
local function retryLater()
  cl.retryAt = lovr.timer.getTime() + retryWait
  con.printf('Trying again in %d s', retryWait)
  retryWait = math.min(30, retryWait * 1.5)
end

function cl.disconnect(reason)
  cl.retryAt = nil
  mapfetch.reset()
  if cl.peer then
    cl.peer:disconnect_now(0)
    cl.host:flush()
  end
  for id in pairs(cl.players) do voice.removeSpeaker(id) end
  footsteps.reset()
  for _, pr in pairs(cl.props) do if pr.collider then pr.collider:destroy() end end
  cl.peer, cl.host = nil, nil
  if cl.state ~= 'disconnected' then con.print('Disconnected' .. (reason and (': ' .. reason) or '')) end
  cl.state = 'disconnected'
  cl.players, cl.props = {}, {}
  cl.myId = nil
  cl.estTick = nil
  cl.pred, cl.predPrev = nil, nil
  -- addons drop what they mirrored from the server (cl.connect starts with this too)
  hook.Run('ClientDisconnected')
end

local function sendHello()
  send(W:reset():u8(proto.C_HELLO):u16(proto.VERSION):str(nameVar.value):str(modelVar.value):u8(1):tostring()) -- 1: can load maps from a file
end

local function setInfo(key, value)
  if cl.state == 'connected' then send(W:reset():u8(proto.C_SETINFO):str(key):str(value):tostring()) end
end
cl.setInfo = setInfo
nameVar.onchange = function(v) setInfo('name', v.value) end
modelVar.onchange = function(v) setInfo('model', v.value) end
-- the colour goes out a moment after the last change (clicking through swatches sends one update)
local function sendColor()
  local r, g, b = playercolor.parse(colorVar.value)
  setInfo('color', r and playercolor.format(r, g, b) or '')
end
colorVar.onchange = function() timer.Create('cl_playercolor', 0.4, 1, sendColor) end

-- a player's colour as 0-1 floats: the one they set, else one from their name
function cl.playerColor(p)
  local c = p and p.color
  if c then return c[1] / 255, c[2] / 255, c[3] / 255 end
  local r, g, b = playercolor.default(p and p.name or '')
  return r / 255, g / 255, b / 255
end

-- this machine's UTC offset in minutes (positive = east of UTC): the scoreboard shows every
-- player's local time, and a player's own clock is the only honest source for their offset
local function tzOffsetMinutes()
  local now = os.time()
  return math.floor(os.difftime(now, os.time(os.date('!*t', now))) / 60 + 0.5)
end

---------------------------------------------------------------------------
-- players / snapshots
---------------------------------------------------------------------------
local function getPlayer(id)
  local p = cl.players[id]
  if not p then
    p = { id = id, name = '?', model = 'cosmicperson', snaps = {}, health = 100, kills = 0, deaths = 0, ping = 0 }
    cl.players[id] = p
    -- someone joining while we play (not everyone already there when we connect): events.playerJoined
    -- fires at their first known position
    if cl.myId and id ~= cl.myId and cl.connectedAt and lovr.timer.getTime() - cl.connectedAt > 2 then p.joinPending = true end
  end
  return p
end
cl.getPlayer = getPlayer

local function pushSnap(list, snap, maxCount)
  list[#list + 1] = snap
  while #list > (maxCount or 64) do table.remove(list, 1) end
end

-- interpolate a snapshot list at tick t. returns table or nil
local function sample(list, t)
  local n = #list
  if n == 0 then return nil end
  if t <= list[1].tick then return list[1], list[1], 0 end
  for i = n, 2, -1 do
    local a, b = list[i - 1], list[i]
    if a.tick <= t and t <= b.tick then
      return a, b, (t - a.tick) / math.max(b.tick - a.tick, 1e-6)
    end
  end
  return list[n], list[n], (t - list[n].tick) -- beyond the end: frac is ticks past
end
cl.sample = sample

local handlers = {}
handlers[proto.S_MAPINFO] = mapfetch.info
handlers[proto.S_MAPDATA] = mapfetch.data

handlers[proto.S_WELCOME] = function(r)
  cl.myId = r:u16()
  cl.tickrate = r:u16()
  local tick = r:u32()
  local levelName = r:str()
  cl.hostname = r:str()
  if not (cl.level and cl.level.big and cl.level.name == levelName) then cl.loadLevel(levelName) end
  cl.state = 'connected'
  retryWait = 5
  cl.connectedAt = lovr.timer.getTime()
  setInfo('tz', tostring(tzOffsetMinutes())) -- for the scoreboard's local time column
  if colorVar.value ~= '' then sendColor() end
  cl.estTick = tick
  cl.cmdSeq, cl.cmds = 0, {}
  con.printf('Connected to "%s" (map %s, tickrate %d, you are #%d)', cl.hostname, levelName, cl.tickrate, cl.myId)
end

handlers[proto.S_CONVAR] = function(r)
  local name, value = r:str(), r:str()
  -- a server may set only what the game declares replicated, plus names this client does not know (an addon's
  -- server-side setting). Never a client setting: cl_allow_any_url and friends are archived, so a server could
  -- otherwise switch off the client's protections here and in config.cfg for every server after it.
  local v = con.vars[name]
  if v and not v.flags.replicated then
    con.printf('ignored the server setting %s: it is a client setting', name)
    return
  end
  v = v or con.var({ name = name, default = value, flags = { replicated = true } })
  v:set(value, true)
  if name == 'sv_tickrate' then cl.tickrate = tonumber(value) or cl.tickrate end
end

handlers[proto.S_PLAYERINFO] = function(r)
  local id = r:u16()
  local p = getPlayer(id)
  local oldModel = p.model
  p.name, p.model = r:str(), r:str()
  -- trailing fields (country, UTC offset in minutes): newer servers only, guarded so an old
  -- server's shorter message still parses (see docs/agents-development.md: no proto bump needed)
  if r:remaining() >= 2 then
    local c = r:str()
    p.country = c ~= '' and c or nil
  end
  if r:remaining() >= 2 then
    local tz = r:i16()
    p.tzOff = tz > -32768 and tz or nil
  end
  if r:remaining() >= 4 then -- cl_playercolor: a flag, then r, g, b (0-255)
    local has, cr, cg, cb = r:u8(), r:u8(), r:u8(), r:u8()
    p.color = has == 1 and { cr, cg, cb } or nil
  end
  if oldModel ~= p.model or not p.avatar then p.avatar, p.fpAvatar = avatar.new(p.model), nil end
end

handlers[proto.S_PLAYERLEAVE] = function(r)
  local id = r:u16()
  local p = cl.players[id]
  if p and cl.events.playerLeft then
    local last = p.snaps[#p.snaps]
    local x, y, z = p.rx, p.ry, p.rz
    if not x and last then x, y, z = last.x, last.y, last.z end
    if x then cl.events.playerLeft(id, x, y, z) end
  end
  cl.players[id] = nil
  voice.removeSpeaker(id)
  footsteps.forget(id)
end

handlers[proto.S_CHAT] = function(r)
  local id, text = r:u16(), r:str()
  local p = cl.players[id]
  local name = id == 0 and 'Server' or (p and p.name or ('#' .. id))
  if hook.Run('OnPlayerChat', p, text, id == 0) == true then return end
  -- a dead player's line carries a ghost in front of their name (their state when it arrives)
  if id ~= 0 and ((id == cl.myId and cl.dead) or (p and p.dead)) then name = '\u{1F47B} ' .. name end
  table.insert(cl.chat, { time = lovr.timer.getTime(), name = name, text = text, server = id == 0 })
  if #cl.chat > 50 then table.remove(cl.chat, 1) end
  con.printf('%s: %s', name, text)
end

-- the server's messages to you: one-liners also show as a notification (client/notify.lua), longer ones (rcon
-- output and the like) only in the console
handlers[proto.S_PRINT] = function(r)
  local text = r:str()
  if #text <= 120 and not text:find('\n') then require('client.notify').add(text, 'hint') else con.print(text) end
end

-- net library (shared/net.lua)
handlers[proto.S_NETSTRINGS] = function(r)
  for _ = 1, r:u16() do
    local id = r:u16()
    net.SetNetworkString(id, r:str())
  end
end
-- server's weapon id table: names in server id order. After this, wire ids (usercmds, snapshots,
-- events) are the server's; weapons.wireId/wireToLocal translate at the boundaries (shared/weapons.lua)
handlers[proto.S_WEAPONLIST] = function(r)
  local names = {}
  for i = 1, r:u16() do names[i] = r:str() end
  weapons.SetServerList(names)
end
-- the server's addon files: download whatever the client is missing (client/addondl.lua)
handlers[proto.S_ADDONMANIFEST] = function(r) require('client.addondl').process(r) end
handlers[proto.S_NET] = function(r) net.Incoming(r:rest(), nil) end
net.transport = {
  header = proto.C_NET,
  toServer = function(data, unreliable)
    if unreliable then send(data, proto.CH_STATE, 'unreliable') else send(data, proto.CH_RELIABLE, 'reliable') end
  end,
  player = function(id) return cl.players[id] end,
  playerId = function(p) return p.id end,
}

handlers[proto.S_VOICE] = function(r)
  local id, seq = r:u16(), r:u16()
  voice.receive(id, r:rest(), seq) -- seq's high bit marks Opus packets (client/voice.lua)
end

handlers[proto.S_EVENT] = function(r)
  local kind = r:u8()
  if kind == proto.EV_SHOT then
    local shooter = r:u16()
    local ox, oy, oz, tx, ty, tz = r:f32(), r:f32(), r:f32(), r:f32(), r:f32(), r:f32()
    local hit = r:u8()
    if cl.events.shot then cl.events.shot(shooter, ox, oy, oz, tx, ty, tz, hit) end
  elseif kind == proto.EV_DAMAGE then
    local victim, attacker, amount, health = r:u16(), r:u16(), r:u8(), r:u8()
    if cl.events.damage then cl.events.damage(victim, attacker, amount, health) end
  elseif kind == proto.EV_DEATH then
    local victim, attacker = r:u16(), r:u16()
    local v, a = cl.players[victim], cl.players[attacker]
    local entry = { time = lovr.timer.getTime(), victim = v and v.name or '?', attacker = a and a.name or nil }
    table.insert(cl.killfeed, entry)
    if #cl.killfeed > 6 then table.remove(cl.killfeed, 1) end
    if cl.events.death then cl.events.death(victim, attacker) end
  elseif kind == proto.EV_RELOAD then
    local id, wid = r:u16(), r:u8()
    if cl.events.reload then cl.events.reload(id, weapons.wireToLocal(wid)) end
  elseif kind == proto.EV_SPAWN then
    local id = r:u16()
    local p = cl.players[id]
    if p then p.snaps = {} end -- don't interpolate across a teleport
    if id == cl.myId then cl.pred = nil end
  end
end

-- apply authoritative state + replay unacknowledged commands
local function reconcile(s, ack)
  if not cl.world then return end
  local new = { x = s.x, y = s.y, z = s.z, vx = s.vx, vy = s.vy, vz = s.vz, onground = s.onground, jumpheld = s.jumpheld, dead = s.dead, noclip = s.noclip, ducked = s.ducked }
  local interval = 1 / cl.tickrate
  if cl_predict:bool() and not new.dead then
    for seq = ack + 1, cl.cmdSeq do
      local cmd = cl.cmds[seq % 256]
      if cmd and cmd.seq == seq then pm.move(cl.world, new, cmd, interval) end
    end
  end
  local old = cl.pred
  -- the snapshot has no ground entity; keep the predicted one so the surface (e.g. standing on a prop) is known
  if new.groundCollider == nil and new.onground and old and old.onground then new.groundCollider = old.groundCollider end
  if old and not old.dead and not new.dead then
    local dx, dy, dz = old.x - new.x, old.y - new.y, old.z - new.z
    local d2 = dx * dx + dy * dy + dz * dz
    if d2 > 1e-6 then
      cl.stats.predErrors = cl.stats.predErrors + 1
      if cl_showerror:bool() then con.printf('prediction error %.3fm (ack %d)', math.sqrt(d2), ack) end
      if d2 < 4 then
        cl.errorX, cl.errorY, cl.errorZ = cl.errorX + dx, cl.errorY + dy, cl.errorZ + dz
      end
      if cl.predPrev then
        cl.predPrev.x, cl.predPrev.y, cl.predPrev.z = cl.predPrev.x - dx, cl.predPrev.y - dy, cl.predPrev.z - dz
      end
    end
  else
    cl.predPrev = pm.copy(new)
  end
  cl.pred = new
end

handlers[proto.S_SNAPSHOT] = function(r)
  local tick = r:u32()
  local ack = r:u32()
  if tick <= cl.latestTick and cl.latestTick - tick < 1000 then return end -- old
  if cl.latestTick > 0 and tick > cl.latestTick + 1 then cl.stats.lost = cl.stats.lost + 0 end
  local now = lovr.timer.getTime()
  local st = cl.stats.snapTimes
  st[#st + 1] = { t = now, tick = tick, gap = tick - cl.latestTick }
  while #st > 0 and now - st[1].t > 2 do table.remove(st, 1) end
  cl.latestTick = tick
  cl.stats.snapshots = cl.stats.snapshots + 1
  cl.serverStats.tickrate = r:f32()
  cl.serverStats.frameMs = r:f32()

  -- clock: keep our estimate of the server tick near the newest snapshot
  if not cl.estTick or math.abs(cl.estTick - tick) > cl.tickrate * 0.5 then
    cl.estTick = tick
  else
    cl.estTick = cl.estTick + (tick - cl.estTick) * 0.1
  end

  local own = { x = r:f32(), y = r:f32(), z = r:f32(), vx = r:f32(), vy = r:f32(), vz = r:f32() }
  local flags = r:u8()
  own.onground = bit.band(flags, 1) ~= 0
  own.jumpheld = bit.band(flags, 2) ~= 0
  own.dead = bit.band(flags, 4) ~= 0
  own.noclip = bit.band(flags, 8) ~= 0
  own.ducked = bit.band(flags, 16) ~= 0
  cl.health = r:u8()
  cl.clip, cl.reserve, cl.reloading = r:u8(), r:u16(), r:u8() == 1
  if cl.clip == 255 then cl.clip = nil end
  local heldId = r:u16()
  if heldId ~= 0 then
    local h = cl.held
    if not h or h.id ~= heldId then
      h = { id = heldId, ex = 0, ey = 0, ez = 0 }
      cl.held = h
    end
    h.mode = r:u8() == 1 and 'physgun' or 'hands'
    h.dist = r:f32()
    h.ox, h.oy, h.oz = r:fx16(1000), r:fx16(1000), r:fx16(1000)
    h.relQ = quaternion.pack(r:fx16(32767), r:fx16(32767), r:fx16(32767), r:fx16(32767))
    h.tex, h.tey, h.tez = r:fx16(1000), r:fx16(1000), r:fx16(1000) -- smoothed toward in view.lua
  else
    cl.held = nil
  end
  cl.dead = own.dead
  cl.lastAck = ack
  reconcile(own, ack)

  local count = r:u8()
  local seen = {}
  for _ = 1, count do
    local id = r:u16()
    local s = { tick = tick }
    s.x, s.y, s.z = r:f32(), r:f32(), r:f32()
    s.vx, s.vy, s.vz = r:fx16(100), r:fx16(100), r:fx16(100)
    s.yaw, s.pitch = r:angle(), r:fx16(10000)
    s.flags, s.weapon, s.health = r:u8(), r:u8(), r:u8()
    local kills, deaths, ping = r:u16(), r:u16(), r:u16()
    s.held, s.heldMode = r:u16(), r:u8()
    if bit.band(s.flags, proto.PF_VR) ~= 0 then s.pose = proto.readPose(r) end
    local p = getPlayer(id)
    p.kills, p.deaths, p.ping, p.health = kills, deaths, ping, s.health
    p.dead = bit.band(s.flags, proto.PF_DEAD) ~= 0
    p.talking = bit.band(s.flags, proto.PF_TALKING) ~= 0
    p.ducked = bit.band(s.flags, proto.PF_DUCKED) ~= 0
    p.weapon = weapons.wireToLocal(s.weapon)
    p.heldProp = s.held ~= 0 and s.held or nil
    p.heldMode = s.heldMode == 1 and 'physgun' or 'hands'
    pushSnap(p.snaps, s)
    seen[id] = true
    if p.joinPending then
      p.joinPending = nil
      if cl.events.playerJoined then cl.events.playerJoined(id, s.x, s.y, s.z) end
    end
  end

  local nprops = r:u16()
  local seenProps = {}
  for _ = 1, nprops do
    local id, pflags, sizeByte = r:u16(), r:u8(), r:u8()
    local size = sizeByte / 100
    local kind = bit.band(pflags, proto.PROP_BALL)
    local model = bit.band(pflags, proto.PROP_MODEL) ~= 0 and props.models[sizeByte] or nil
    local s = { tick = tick, x = r:f32(), y = r:f32(), z = r:f32() }
    s.qx, s.qy, s.qz, s.qw = r:fx16(32767), r:fx16(32767), r:fx16(32767), r:fx16(32767)
    seenProps[id] = true
    local pr = cl.props[id]
    if not pr then
      pr = { id = id, kind = model and 'model' or (kind == 1 and 'ball' or 'crate'), size = size, model = model, snaps = {} }
      if model then pr.size = math.max(model.half[1], model.half[2], model.half[3]) * 2 end
      if cl.world then
        if model then pr.collider = cl.world:newConvexCollider(s.x, s.y, s.z, model.shape)
        elseif pr.kind == 'ball' then pr.collider = cl.world:newSphereCollider(s.x, s.y, s.z, size / 2)
        else pr.collider = cl.world:newBoxCollider(s.x, s.y, s.z, size, size, size) end
        pr.collider:setKinematic(true)
        pr.collider:setTag('prop')
        pr.collider:setUserData(pr)
      end
      cl.props[id] = pr
    end
    pr.held = bit.band(pflags, proto.PROP_HELD) ~= 0
    pr.frozen = bit.band(pflags, proto.PROP_FROZEN) ~= 0
    pr.ghost = bit.band(pflags, proto.PROP_GHOST) ~= 0
    -- same tag as on the server, so prediction ignores carried props the same way
    if pr.collider then
      local tag = pr.ghost and 'ghost' or (pr.held and 'held' or 'prop')
      if pr.collider:getTag() ~= tag then pr.collider:setTag(tag) end
    end
    pushSnap(pr.snaps, s, 32)
    -- prediction collides with the newest known prop positions
    if pr.collider then
      -- the snapshot's 16-bit quaternion is only nearly unit length: Jolt wants it exact
      local ql = math.sqrt(s.qx * s.qx + s.qy * s.qy + s.qz * s.qz + s.qw * s.qw)
      if ql < 1e-6 then ql = 1 end
      pr.collider:setPose(s.x, s.y, s.z, quaternion.pack(s.qx / ql, s.qy / ql, s.qz / ql, s.qw / ql))
    end
  end
  -- props the server removed (snapshots always list every prop)
  for id, pr in pairs(cl.props) do
    if not seenProps[id] then
      if pr.collider then pr.collider:destroy() end
      cl.props[id] = nil
      if cl.held and cl.held.id == id then cl.held = nil end
    end
  end
end

local function onReceive(data)
  cl.stats.inBytes = cl.stats.inBytes + #data
  netdebug.engine('<-', data, 'server')
  local r = proto.reader(data)
  local ok, err = pcall(function()
    local t = r:u8()
    local h = handlers[t]
    if h then h(r) end
  end)
  if not ok then con.print('bad packet: ' .. tostring(err)) end
end

---------------------------------------------------------------------------
-- per frame
---------------------------------------------------------------------------
local recvQueue = {}

function cl.poll()
  local now = lovr.timer.getTime()
  if not cl.host then
    if cl.retryAt and now >= cl.retryAt then cl.connect(cl.address) end
    return
  end
  -- fake lag (outgoing)
  while #lagQueue > 0 and lagQueue[1].t <= now do
    local q = table.remove(lagQueue, 1)
    rawSend(q.data, q.channel, q.flag)
  end
  local ok, event = pcall(cl.host.service, cl.host, 0)
  while ok and event do
    if event.type == 'connect' then
      con.print('Connection established, joining...')
      cl.answered = true
      sendHello()
    elseif event.type == 'disconnect' then
      cl.disconnect('connection lost')
      -- 2: another protocol version, 3: kicked (server/main.lua); the server said why, and asking again won't help
      if event.data ~= 2 and event.data ~= 3 then retryLater() end
      return
    elseif event.type == 'receive' then
      if fakelag:num() > 0 then
        recvQueue[#recvQueue + 1] = { t = now + fakelag:num() / 1000, data = event.data }
      else
        onReceive(event.data)
      end
    end
    if not cl.host then return end
    ok, event = pcall(cl.host.service, cl.host, 0)
  end
  while #recvQueue > 0 and recvQueue[1].t <= now do
    onReceive(table.remove(recvQueue, 1).data)
  end
  if cl.state == 'connecting' and now - cl.connectStart > (cl.progress and 30 or 10) then
    if cl.answered then
      con.printf('%s answers, but not as a LOVR mesta server: another version, or the Godot one', tostring(cl.address))
    else
      con.print('Connection timed out')
    end
    cl.disconnect()
    retryLater()
  end
end

function cl.interpTicks()
  local t = math.max(cl_interp:num(), cl_interp_ratio:num() / math.max(cl.updateRate or cl.tickrate, 1))
  return t * cl.tickrate
end

-- build one usercmd from input
local function makeCmd()
  local fwd, side = 0, 0
  if input.down('+forward') then fwd = fwd + 1 end
  if input.down('+back') then fwd = fwd - 1 end
  if input.down('+moveright') then side = side + 1 end
  if input.down('+moveleft') then side = side - 1 end
  -- analog movement (a VR thumbstick, client/vr.lua)
  local a = input.analog
  if a then
    fwd = math.max(-1, math.min(1, fwd + a.forward))
    side = math.max(-1, math.min(1, side + a.side))
  end
  local buttons = 0
  if input.down('+jump') then buttons = bit.bor(buttons, proto.IN_JUMP) end
  if input.down('+speed') then buttons = bit.bor(buttons, proto.IN_SPEED) end
  if input.down('+duck') then buttons = bit.bor(buttons, proto.IN_DUCK) end
  -- cl.useBlockers[addon] = true: that addon uses the key itself this frame (a chui panel under the crosshair)
  local useBlocked = cl.useEnabled == false
  for _, b in pairs(cl.useBlockers) do if b then useBlocked = true end end
  if input.down('+use') and not useBlocked then buttons = bit.bor(buttons, proto.IN_USE) end
  if input.down('+reload') then buttons = bit.bor(buttons, proto.IN_RELOAD) end
  -- cl.attackBlockers[name] = true: something else takes the click this frame (a world UI panel under the pointer)
  local attackBlocked = false
  for _, b in pairs(cl.attackBlockers) do if b then attackBlocked = true end end
  if cl.attackEnabled ~= false and not attackBlocked then
    if input.down('+attack') then buttons = bit.bor(buttons, proto.IN_ATTACK) end
    if input.down('+attack2') then buttons = bit.bor(buttons, proto.IN_ATTACK2) end
    -- VR melee: swinging the hand hard is the stab; a held-still knife hurts nobody
    local mw = weapons.byId[cl.weapon]
    if mw and mw.melee and input.handSpeed() >= input.SWING_SPEED then buttons = bit.bor(buttons, proto.IN_ATTACK) end
  end
  cl.cmdSeq = cl.cmdSeq + 1
  local mx, my, wheel = input.takeMouse()
  local cmd = {
    seq = cl.cmdSeq, buttons = buttons, yaw = input.yaw, pitch = input.pitch,
    forward = fwd, side = side, weapon = weapons.wireId(cl.weapon), viewTick = cl.renderTick,
    mousex = mx, mousey = my, wheel = wheel,
  }
  if cl.fillCmd then cl.fillCmd(cmd) end -- VR: room-scale walking and the hand's aim (client/vr.lua)
  -- GMod's CreateMove: addons may change the usercmd before it is predicted and sent (the pen addon drops attack
  -- while a pen is held; the server's StartCommand hook does the same)
  hook.Run('CreateMove', cmd)
  return cmd
end

function cl.update(dt)
  cl.poll()
  require('client.addondl').update() -- collect finished addon downloads (server-driven addon sync)

  -- updaterate estimate from snapshot arrivals
  local st = cl.stats.snapTimes
  if #st > 2 then cl.updateRate = (#st - 1) / math.max(st[#st].t - st[1].t, 1e-3) end

  if cl.state ~= 'connected' then voice.idle() return end
  if cl.estTick then cl.estTick = cl.estTick + dt * cl.tickrate end
  cl.renderTick = (cl.estTick or 0) - cl.interpTicks()

  -- fixed tick: create, predict and send usercmds
  local interval = 1 / cl.tickrate
  cl.tickAccum = cl.tickAccum + dt
  if cl.tickAccum > 0.25 then cl.tickAccum = interval end
  local made = 0
  while cl.tickAccum >= interval do
    cl.tickAccum = cl.tickAccum - interval
    local cmd = makeCmd()
    cl.cmds[cmd.seq % 256] = cmd
    if cl.pred and cl.world and cl_predict:bool() then
      cl.predPrev = pm.copy(cl.pred, cl.predPrev)
      local wasDucked, wasGround = cl.pred.ducked or false, cl.pred.onground
      pm.move(cl.world, cl.pred, cmd, interval)
      if cl.pred.warped then -- through one of the map's teleports: no sweeping across the map
        cl.predPrev = pm.copy(cl.pred, cl.predPrev)
        cl.errorX, cl.errorY, cl.errorZ = 0, 0, 0
      end
      -- crouching / standing in the air moves the feet by the height difference in one tick: move the
      -- previous state too, so the blend between the two (localPosition) doesn't sweep across it
      if (cl.pred.ducked or false) ~= wasDucked and not wasGround then
        local diff = pm.HEIGHT - pm.DUCK_HEIGHT
        cl.predPrev.y = cl.predPrev.y + (cl.pred.ducked and diff or -diff)
      end
    end
    if cl.events.cmd then cl.events.cmd(cmd) end
    hook.Run('Tick', cmd)
    -- send this cmd plus the two before it (loss tolerance)
    W:reset():u8(proto.C_CMD)
    local n = math.min(3, cmd.seq)
    W:u8(n)
    for s = cmd.seq - n + 1, cmd.seq do proto.writeCmd(W, cl.cmds[s % 256]) end
    send(W:tostring(), proto.CH_STATE, 'unreliable')
    made = made + 1
  end

  -- decay prediction error smoothing
  local k = math.exp(-dt / math.max(cl_smoothtime:num(), 1e-3) * 3)
  cl.errorX, cl.errorY, cl.errorZ = cl.errorX * k, cl.errorY * k, cl.errorZ * k

  -- voice
  voice.update(dt, input.down('+voicerecord'), function(seq, payload)
    send(W:reset():u8(proto.C_VOICE):u16(seq):raw(payload):tostring(), proto.CH_VOICE, 'unreliable')
  end)
end

-- local player's render position (interpolated between predicted ticks + error smoothing)
function cl.localPosition()
  local p, q = cl.pred, cl.predPrev
  if not p then
    local me = cl.players[cl.myId]
    if me and #me.snaps > 0 then local s = me.snaps[#me.snaps] return s.x, s.y, s.z end
    return 0, 0, 0
  end
  q = q or p
  local t = cl.tickAccum * cl.tickrate
  return util.lerp(q.x, p.x, t) + cl.errorX, util.lerp(q.y, p.y, t) + cl.errorY, util.lerp(q.z, p.z, t) + cl.errorZ
end

-- interpolated remote player state at renderTick
function cl.playerState(p)
  local a, b, t = sample(p.snaps, cl.renderTick)
  if not a then return nil end
  if a == b then
    -- extrapolate a little if snapshots are late
    local secs = math.min(t / cl.tickrate, cl_extrapolate:num())
    if secs < 0 then secs = 0 end
    return a.x + a.vx * secs, a.y + (bit.band(a.flags, proto.PF_ONGROUND) ~= 0 and 0 or a.vy * secs), a.z + a.vz * secs, a.yaw, a.pitch, a
  end
  -- through a teleport or a lift: there at once, not across the map
  if (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2 > 64 then return b.x, b.y, b.z, b.yaw, b.pitch, b end
  return util.lerp(a.x, b.x, t), util.lerp(a.y, b.y, t), util.lerp(a.z, b.z, t),
    util.lerpAngle(a.yaw, b.yaw, t), util.lerp(a.pitch, b.pitch, t), b
end

function cl.propPose(pr)
  local a, b, t = sample(pr.snaps, cl.renderTick)
  if not a then return nil end
  if a == b then return a.x, a.y, a.z, quaternion.pack(a.qx, a.qy, a.qz, a.qw) end
  local qa, qb = quaternion.pack(a.qx, a.qy, a.qz, a.qw), quaternion.pack(b.qx, b.qy, b.qz, b.qw)
  return util.lerp(a.x, b.x, t), util.lerp(a.y, b.y, t), util.lerp(a.z, b.z, t), qa:slerp(qb, t)
end

---------------------------------------------------------------------------
-- commands
---------------------------------------------------------------------------
con.cmd('connect', function(args) cl.connect(args[1]) end, 'connect <host[:port]>')
con.cmd('disconnect', function() cl.disconnect('user') end, 'Leave the server')
con.cmd('retry', function() if cl.address then cl.connect(cl.address) end end, 'Reconnect to the last server')
-- GMod-style player library over the players this client knows (the server has its own)
player = {}
function player.GetAll()
  local t = {}
  for _, p in pairs(cl.players) do t[#t + 1] = p end
  table.sort(t, function(a, b) return a.id < b.id end)
  return t
end
function player.GetByID(id) return cl.players[id] end
function player.GetCount() return #player.GetAll() end
function player.IsPlayer(v) return type(v) == 'table' and type(v.id) == 'number' and cl.players[v.id] == v end
function player.Find(q)
  q = tostring(q or ''):lower()
  local n = tonumber(q)
  if n and cl.players[n] then return cl.players[n] end
  for _, p in ipairs(player.GetAll()) do if (p.name or ''):lower():find(q, 1, true) then return p end end
end
function LocalPlayer() return cl.players[cl.myId] end

-- a chat line only this client sees (name shown like a player's)
function cl.chatLocal(name, text)
  table.insert(cl.chat, { time = lovr.timer.getTime(), name = name, text = text, server = true })
  if #cl.chat > 50 then table.remove(cl.chat, 1) end
end

-- a private message from one player (addons/pm routes it here): drawn in magenta, never bubbled
function cl.chatPM(name, text)
  table.insert(cl.chat, { time = lovr.timer.getTime(), name = name, text = text, pm = true })
  if #cl.chat > 50 then table.remove(cl.chat, 1) end
end

-- a local-chat line heard only near the speaker (addons/localchat routes it here): drawn in teal
function cl.chatLocalChat(name, text, dead)
  if dead then name = '\u{1F47B} ' .. name end
  table.insert(cl.chat, { time = lovr.timer.getTime(), name = name, text = text, localchat = true })
  if #cl.chat > 50 then table.remove(cl.chat, 1) end
end

-- the one place the local weapon changes: remembers the old one and rustles
function cl.setWeapon(id)
  if id == cl.weapon or weapons.gone[id] then return end
  cl.lastWeapon = cl.weapon
  cl.weapon = id
  sounds.play('rustle')
end

-- send a chat message (may contain line breaks: the chat box sends Shift+Enter lines).
-- Hook ChatSend(text): return true to not send it.
function cl.say(text)
  if text == '' then return end
  if cl.state ~= 'connected' then return con.print('not connected') end
  text = emoji.expand(text) -- :shortcode: becomes the code point on send; the wire stays plain text
  if hook.Run('ChatSend', text) == true then return end
  send(W:reset():u8(proto.C_CHAT):str(text):tostring())
end
con.cmd('say', function(args, rest) cl.say(con.unquote(rest)) end, 'Send a chat message')
con.cmd('kill', function() setInfo('cmd', 'kill') end, 'Suicide')
con.cmd('noclip', function() setInfo('cmd', 'noclip') end, 'Toggle flying through walls (V; sbox_noclip)')
con.cmd('rcon', function(args, rest)
  if cl.state ~= 'connected' then return con.print('not connected') end
  send(W:reset():u8(proto.C_RCON):str(rconPassword.value):str(rest):tostring())
end, 'rcon <command>: run a command on the server (needs rcon_password)')
con.cmd('lua_sv', function(args, rest)
  con.exec('rcon lua ' .. rest)
end, 'Run Lua on the server via rcon')
con.cmd('status', function()
  con.printf('%s  map %s  tick %d  %s', cl.hostname, cl.level and cl.level.name or '-', cl.latestTick, cl.state)
  for id, p in pairs(cl.players) do
    con.printf('#%-3d %-20s ping %-4d hp %-3d %d/%d%s', id, p.name, p.ping or 0, p.health or 0, p.kills or 0, p.deaths or 0, id == cl.myId and '  (you)' or '')
  end
end, 'List players')
con.cmd('models', function() con.print(table.concat(avatar.list(), ', ')) end, 'List player models')
con.cmd('model', function(args)
  if args[1] then modelVar:set(args[1]) else con.print('model <name>: ' .. table.concat(avatar.list(), ', ')) end
end, 'Change player model')

return cl
