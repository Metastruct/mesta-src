-- Headless dedicated server: authoritative movement, physics (Jolt), hitscan with lag compensation,
-- chat + voice relay over ENet. Run:  lovr game --server [+sv_port 27016] [+sv_tickrate 66]
local enet = require 'enet'
local con = require 'shared.convar'
local proto = require 'shared.proto'
local pm = require 'shared.pmove'
local level = require 'shared.level'
local vars = require 'shared.vars'
local weapons = require 'shared.weapons'
local net = require 'shared.net'
local netdebug = require 'shared.netdebug'
local util = require 'shared.util'
local grab = require 'server.grab'
local props = require 'shared.props'
local http = require 'server.http' -- at load time, so server.cfg can set its sv_http_* convars
local geoip = require 'server.geoip' -- at load time, so server.cfg can set sv_geoip_url
local playercolor = require 'shared.playercolor'
local bigmap = require 'server.bigmap'
local screens = require 'server.screens'

local sv = {
  players = {},      -- by id
  props = {},
  tick = 0,
  time = 0,
  startTime = 0,
  stats = { ticks = 0, tickrate = 0, frameMs = 0, frameMsMax = 0, inBytes = 0, outBytes = 0 },
}
SV = sv -- for the REPL and server addons (sv.grab, sv.trace, sv.damage, sv.addBot, ... below)
grab.init(sv)
sv.grab = grab

local port = con.var({ name = 'sv_port', default = proto.DEFAULT_PORT, help = 'UDP port (set on the command line)' })
local mapname = con.var({ name = 'sv_mapname', default = level.default, help = 'Map to load (a key of level.defs in shared/level.lua, or a file maps/<name>.mmap)' })
local hostname = con.var({ name = 'hostname', default = 'Mesta server', flags = { replicated = true }, help = 'Server name' })
local maxplayers = con.var({ name = 'sv_maxplayers', default = 32, help = 'Max players' })
local snaprate = con.var({ name = 'sv_snapshotrate', default = 0, help = 'Snapshots per second (0 = every tick)' })
local lagcomp = con.var({ name = 'sv_lagcompensation', default = 1, help = 'Rewind players for hitscan' })
local maxunlag = con.var({ name = 'sv_maxunlag', default = 1, help = 'Max seconds of lag compensation' })
local maxprops = con.var({ name = 'sbox_maxprops', default = 30, min = 0, max = 400, flags = { replicated = true }, help = 'Max props each player can spawn' })
local maxpropsTotal = con.var({ name = 'sv_maxprops_total', default = 250, min = 0, max = 2000, help = 'Max physics props on the server (level props included)' })
local voiceRange = con.var({ name = 'sv_voice_range', default = 0, help = 'Voice range in meters (0 = everyone hears everyone)' })
local rconPassword = con.var({ name = 'rcon_password', default = '', help = 'Password for rcon (empty = disabled)' })
local respawnTime = con.var({ name = 'sv_respawn_time', default = 1, help = 'Seconds before you can respawn (press jump)' })
local forceRespawn = con.var({ name = 'sv_forcerespawn_time', default = 0, help = 'Respawn automatically after N seconds (0 = only on jump)' })

---------------------------------------------------------------------------
-- output
---------------------------------------------------------------------------
local rconCapture
con.printer = function(line)
  io.write(line, '\n')
  io.flush()
  if rconCapture then rconCapture[#rconCapture + 1] = line end
end

local W = proto.writer(4096)

local function send(p, data, channel, flag)
  sv.stats.outBytes = sv.stats.outBytes + #data
  netdebug.engine('->', data, p)
  p.peer:send(data, channel or proto.CH_RELIABLE, flag or 'reliable')
end

local function broadcast(data, channel, flag, except)
  for _, p in pairs(sv.players) do
    if p ~= except and p.ready then send(p, data, channel, flag) end
  end
end

local function msgPrint(p, text)
  send(p, W:reset():u8(proto.S_PRINT):str(text):tostring())
end

local function chatAll(fromId, text)
  broadcast(W:reset():u8(proto.S_CHAT):u16(fromId):str(text):tostring())
end

-- a server chat line for one player
function sv.chatTo(p, text)
  send(p, W:reset():u8(proto.S_CHAT):u16(0):str(text):tostring())
end

local function serverSay(text)
  con.print('[say] ' .. text)
  chatAll(0, text)
end

---------------------------------------------------------------------------
-- replicated convars
---------------------------------------------------------------------------
local function convarMsg(v) return W:reset():u8(proto.S_CONVAR):str(v.name):str(v.value):tostring() end

table.insert(con.changeHooks, function(v, value, old)
  if v.flags.replicated then
    broadcast(convarMsg(v))
    if sv.world then con.printf('%s changed to %s', v.name, value) end
  end
end)

---------------------------------------------------------------------------
-- world / props
---------------------------------------------------------------------------
-- prop ids are never reused (until they wrap at 65535), so clients never mistake a new prop for an old one
local nextPropId = 0

-- spawn a physics prop. kind 'crate' | 'ball', size in meters (0.1 - 2.5), or kind 'model' with opts.model
-- (a model from shared/props.lua: props.model(path, size)). Returns the prop or nil, error.
-- opts: spawn (respawn point when it falls out of the world; without one it is removed), owner (player)
function sv.spawnProp(kind, size, x, y, z, opts)
  opts = opts or {}
  if #sv.props >= maxpropsTotal:int() then return nil, 'server prop limit reached (sv_maxprops_total)' end
  if opts.owner and sv.propCount(opts.owner) >= maxprops:int() then
    return nil, 'you reached the prop limit (sbox_maxprops ' .. maxprops:int() .. ')'
  end
  local c, model
  if kind == 'model' then
    model = opts.model
    if not model then return nil, 'no model' end
    size = math.max(model.half[1], model.half[2], model.half[3]) * 2
    c = sv.world:newConvexCollider(x, y, z, model.shape)
    c:setMass(model.mass)
    if model.com then c:setCenterOfMass(model.com[1], model.com[2], model.com[3]) end
  else
    size = util.clamp(tonumber(size) or 0.8, 0.1, 2.5)
    kind = kind == 'ball' and 'ball' or 'crate'
    if kind == 'ball' then
      c = sv.world:newSphereCollider(x, y, z, size / 2)
    else
      c = sv.world:newBoxCollider(x, y, z, size, size, size)
    end
    c:setMass(20 * size ^ 3 + 2)
  end
  c:setTag('prop')
  c:setContinuous(true) -- fast props (thrown, shot, flung) don't pass through the thin ground mesh
  c:setFriction(0.8)
  c:setRestitution(0.2)
  c:setLinearDamping(0.05)
  c:setAngularDamping(0.1)
  repeat nextPropId = nextPropId % 65535 + 1 until not sv.propById(nextPropId)
  local pr = { id = nextPropId, kind = kind, size = size, model = model, collider = c, spawn = opts.spawn, owner = opts.owner,
    welds = {}, nocollide = {} }
  c:setUserData(pr)
  sv.props[#sv.props + 1] = pr
  hook.Run('PropCreated', pr) -- every new prop, map props too (addons/propowner tells clients who owns it)
  return pr
end

-- a ghost prop touches nothing (players, props and the world pass through it; bullets too) but tools, E and
-- the physics gun still aim at it. It has no gravity and stops quickly when pushed or let go (air friction).
function sv.setGhost(pr)
  pr.ghost = true
  local c = pr.collider
  c:setTag(pr.heldBy and c:getTag() or 'ghost')
  c:setGravityScale(0)
  c:setLinearDamping(4)
  c:setAngularDamping(6)
  c:setAwake(true)
end

-- how many props a player owns
function sv.propCount(p)
  local n = 0
  for _, pr in ipairs(sv.props) do if pr.owner == p then n = n + 1 end end
  return n
end

function sv.propById(id)
  for _, pr in ipairs(sv.props) do if pr.id == id then return pr end end
end

-- weld two props together, or a prop to the world (b = nil). Returns the joint.
function sv.weld(a, b)
  if a == b then return nil, 'same prop' end
  local joint = lovr.physics.newWeldJoint(b and b.collider or nil, a.collider)
  local w = { joint = joint, a = a, b = b }
  a.welds[#a.welds + 1] = w
  if b then b.welds[#b.welds + 1] = w end
  return joint
end

-- remove every weld on a prop; returns how many. keep(other prop): true keeps the weld to that prop (the tool gun
-- keeps those to props the player may not touch)
function sv.unweld(pr, keep)
  local n, kept = 0, {}
  for _, w in ipairs(pr.welds) do
    local other = w.a == pr and w.b or w.a
    if keep and other and keep(other) then
      kept[#kept + 1] = w
    else
      n = n + 1
      if not w.joint:isDestroyed() then w.joint:destroy() end
      if other then
        for i = #other.welds, 1, -1 do if other.welds[i] == w then table.remove(other.welds, i) end end
      end
    end
  end
  pr.welds = kept
  return n
end

-- stop two props from colliding with each other (the nocollide tool); see the world filter in setupWorld
function sv.nocollide(a, b)
  if a == b then return false end
  a.nocollide[b], b.nocollide[a] = true, true
  a.collider:setAwake(true) b.collider:setAwake(true)
  return true
end

-- let a prop collide with everything again; returns how many pairs were removed. keep(other prop): true keeps
-- that pair (as in sv.unweld)
function sv.clearNocollide(pr, keep)
  local n, kept = 0, {}
  for other in pairs(pr.nocollide) do
    if keep and keep(other) then
      kept[other] = true
    else
      other.nocollide[pr] = nil
      n = n + 1
    end
  end
  pr.nocollide = kept
  return n
end

-- physics collision sounds (placeholder): Jolt reports a contact only when at least one body is
-- dynamic, and the clients' worlds are kinematic mirrors of the server's props, so the server listens
-- for hard hits here and tells everyone. Net 'impact': f32 x, y, z + u8 sound index + u8 volume.
-- Sound files: game/assets/sounds/impacts/ (Kenney, CC0; the client picks the index the server sends).
net.AddNetworkString('impact')
local IMPACT_COUNT = 4
local lastHit = {} -- collider id (its prop table, or tag) -> time of its last sound
local windowT, windowN = 0, 0
local MAX_HITS_PER_WINDOW = 6 -- global cap per 0.1 s: a pile of props settling must not machine-gun
local function colliderId(c)
  local ud = c:getUserData()
  return type(ud) == 'table' and ud or (c:getTag() or '?')
end
hook.Add('PropRemoved', 'impacts', function(pr) lastHit[pr] = nil end)

-- contacts between two props marked with sv.nocollide are ignored
local function setupWorld(world)
  world:setCallbacks({
    filter = function(a, b)
      local pa, pb = a:getUserData(), b:getUserData()
      if type(pa) == 'table' and type(pb) == 'table' and pa.nocollide and pa.nocollide[pb] then return false end
      return true
    end,
    enter = function(a, b)
      -- impact strength = the faster body's speed (kinematic ones report 0; props are the dynamic ones)
      local va = { a:getLinearVelocity() }
      local vb = { b:getLinearVelocity() }
      local speed = math.max(math.sqrt(va[1] * va[1] + va[2] * va[2] + va[3] * va[3]),
        math.sqrt(vb[1] * vb[1] + vb[2] * vb[2] + vb[3] * vb[3]))
      if speed < 2 then return end
      local now = lovr.timer.getTime()
      local ia, ib = colliderId(a), colliderId(b)
      if (lastHit[ia] and now - lastHit[ia] < 0.15) or (lastHit[ib] and now - lastHit[ib] < 0.15) then return end
      if now - windowT > 0.1 then windowT, windowN = now, 0 end
      if windowN >= MAX_HITS_PER_WINDOW then return end
      lastHit[ia], lastHit[ib], windowN = now, now, windowN + 1
      local ax, ay, az = a:getPosition()
      local bx, by, bz = b:getPosition()
      net.Start('impact', true)
      net.WriteFloat((ax + bx) / 2)
      net.WriteFloat((ay + by) / 2 + 0.1)
      net.WriteFloat((az + bz) / 2)
      net.WriteUInt(lovr.math.random(IMPACT_COUNT) - 1, 8)
      net.WriteUInt(math.min(255, math.floor(60 + speed * 18)), 8)
      net.Broadcast()
    end,
  })
end

function sv.removeProp(pr)
  for i, o in ipairs(sv.props) do
    if o == pr then
      if pr.heldBy then grab.stop(pr.heldBy) end
      sv.unweld(pr)
      sv.clearNocollide(pr)
      pr.collider:destroy()
      table.remove(sv.props, i)
      pr.removed = true
      hook.Run('PropRemoved', pr)
      return true
    end
  end
  return false
end

local function spawnProps()
  for _, p in pairs(sv.players) do grab.stop(p) end
  for i = #sv.props, 1, -1 do sv.removeProp(sv.props[i]) end
  for _, s in ipairs(sv.level.propSpawns) do
    sv.spawnProp(s.kind, s.size, s.x, s.y + 1, s.z, { spawn = s })
  end
  -- the map's fixed props (level def startProps, by spawn-list name; addons add their entries before this runs)
  for _, sp in ipairs(sv.level.def.startProps or {}) do
    local entry
    for _, e in ipairs(props.spawnlist) do if e.name == sp.name then entry = e break end end
    if entry and entry.model then
      local model = props.model(entry.model, entry.size, entry.com)
      local y = (level.groundAt(sv.world, sp.x, sp.z) or 0) + props.offset(entry, 0, 1, 0)
      local pr = sv.spawnProp('model', nil, sp.x, y, sp.z, { model = model })
      if pr then
        pr.collider:setOrientation(sp.yaw or 0, 0, 1, 0)
        pr.startProp = sp
        hook.Run('PropSpawned', pr, entry)
      end
    elseif not entry then
      con.printf('map prop %q is not in the spawn list', tostring(sp.name))
    end
  end
  hook.Run('PropsSpawned') -- the map's props are (re)spawned: addons add their own fixed ones (the mirror)
end

local function pickSpawn()
  local spawns = sv.level.spawns
  local best, bestDist = spawns[1], -1
  for _, s in ipairs(spawns) do
    local d = math.huge
    for _, p in pairs(sv.players) do
      if p.state and not p.state.dead then
        local dx, dz = p.state.x - s[1], p.state.z - s[3]
        d = math.min(d, dx * dx + dz * dz)
      end
    end
    d = d + lovr.math.random() * 0.5
    if d > bestDist then best, bestDist = s, d end
  end
  return best
end

-- GMod-style player methods (FindMetaTable('Player')): ply:Nick(), ply:SetMoveType(MOVETYPE_NOCLIP), ...
local PLAYER = {}
PLAYER.__index = PLAYER
PLAYER.MetaName = 'Player'
function PLAYER:Nick() return self.name end
PLAYER.Name, PLAYER.GetName = PLAYER.Nick, PLAYER.Nick
function PLAYER:UserID() return self.id end
PLAYER.EntIndex = PLAYER.UserID
function PLAYER:IsBot() return self.bot == true end
function PLAYER:IsPlayer() return true end
function PLAYER:IsValid() return sv.players[self.id] == self end
function PLAYER:Alive() return self.state ~= nil and not self.state.dead end
function PLAYER:Health() return self.health end
function PLAYER:GetPos() local s = self.state if s then return s.x, s.y, s.z end end
function PLAYER:GetMoveType() return self.state and self.state.noclip and MOVETYPE_NOCLIP or MOVETYPE_WALK end
function PLAYER:SetMoveType(mt)
  if self.state then self.state.noclip = mt == MOVETYPE_NOCLIP end
end
function PLAYER:SetPos(x, y, z) sv.teleport(self, x, y, z) end
function PLAYER:ChatPrint(text) sv.chatTo(self, text) end -- in their chat, as a server line
function PLAYER:Kill() sv.damage(self, self, 1000) end
local metas = { Player = PLAYER }
function FindMetaTable(name) return metas[name] end

local function spawnPlayer(p)
  local s = pickSpawn()
  p.state = { x = s[1], y = s[2], z = s[3], vx = 0, vy = 0, vz = 0, onground = false, dead = false, noclip = p.state and p.state.noclip or false }
  p.health = 100
  p.history = {}
  p.ammo = {}
  for _, w in ipairs(weapons.list) do
    if w.clip then p.ammo[w.id] = { clip = w.clip, reserve = w.ammo } end
  end
  p.reloadUntil = nil
  broadcast(W:reset():u8(proto.S_EVENT):u8(proto.EV_SPAWN):u16(p.id):tostring())
  hook.Run('PlayerSpawn', p)
end

---------------------------------------------------------------------------
-- players
---------------------------------------------------------------------------
local function playerInfoMsg(p)
  -- trailing country (ISO alpha-2, '' when unknown) and UTC offset in minutes (-32768 = unknown):
  -- the scoreboard's flag and local time columns. Old clients stop reading after the model and
  -- never see them; a new client on an old server guards on remaining() (no proto bump needed).
  -- Then cl_playercolor: a flag (1 = set) and r, g, b (0-255), read when 4 bytes remain.
  local c = p.color
  return W:reset():u8(proto.S_PLAYERINFO):u16(p.id):str(p.name):str(p.model)
    :str(p.geo and p.geo.country or ''):i16(p.tzOff or -32768)
    :u8(c and 1 or 0):u8(c and c[1] or 0):u8(c and c[2] or 0):u8(c and c[3] or 0):tostring()
end

-- a player by id, else by name: exact, then case-insensitive, then the start of a name, then anywhere in it
local function findPlayer(q)
  q = tostring(q or ''):match('^%s*(.-)%s*$')
  if q == '' then return nil end
  local n = tonumber(q)
  if n and sv.players[n] then return sv.players[n] end
  local l = q:lower()
  local tests = {
    function(p) return p.name == q end,
    function(p) return p.name:lower() == l end,
    function(p) return p.name:lower():sub(1, #l) == l end,
    function(p) return p.name:lower():find(l, 1, true) ~= nil end,
  }
  for _, test in ipairs(tests) do
    for _, p in pairs(sv.players) do
      if test(p) then return p end
    end
  end
end

-- GMod-style player library (also on the client, over the players it knows)
player = {}
function player.GetAll()
  local t = {}
  for _, p in pairs(sv.players) do t[#t + 1] = p end
  table.sort(t, function(a, b) return a.id < b.id end)
  return t
end
function player.GetByID(id) return sv.players[id] end
function player.GetCount() return #player.GetAll() end
function player.Find(q) return findPlayer(q) end
function player.IsPlayer(v) return type(v) == 'table' and getmetatable(v) == PLAYER end

local function onConnect(peer)
  local id = peer:index()
  local count = 0
  for _ in pairs(sv.players) do count = count + 1 end
  if count >= maxplayers:int() then
    peer:disconnect_later(1)
    return
  end
  -- one host can't take every slot: at most 4 connections per IP (ENet allows thousands)
  local ip = tostring(peer):match('^(.*):%d+$') or tostring(peer)
  local same = 0
  for _, o in pairs(sv.players) do if o.ip == ip then same = same + 1 end end
  if same >= 4 then
    peer:disconnect_later(1)
    return
  end
  peer:timeout(32, 5000, 15000)
  local p = {
    id = id, peer = peer, name = 'player' .. id, model = 'cosmicperson', ready = false,
    cmds = {}, lastSeq = 0, weapon = 1, health = 100, nextFire = 0, simTime = 0,
    voiceUntil = 0, kills = 0, deaths = 0, joinTime = sv.time, ip = ip, cmdBudget = 8,
  }
  setmetatable(p, PLAYER)
  sv.players[id] = p
  -- the join line waits for the country/ASN lookup: instant on localhost, plain when the service is off
  geoip.lookup(ip, function(info)
    p.geo = info
    con.printf('client %d connecting from %s%s', id, tostring(peer), geoip.suffix(info))
    if p.ready then broadcast(playerInfoMsg(p)) end -- so everyone's scoreboard gets the flag
  end)
end

local function onDisconnect(peer)
  local id = peer:index()
  local p = sv.players[id]
  if not p then return end
  sv.players[id] = nil
  grab.stop(p)
  if p.collider then p.collider:destroy() end
  con.printf('%s (%d) left', p.name, id)
  hook.Run('PlayerDisconnected', p)
  -- their props leave with them, unless an addon keeps them for a while: addons/propowner sets p.keepProps and
  -- removes them after sv_prop_autoremove seconds (or gives them back when the player returns)
  if not p.keepProps then
    for i = #sv.props, 1, -1 do
      local pr = sv.props[i]
      if pr and pr.owner == p then sv.removeProp(pr) end
    end
  end
  if p.ready then
    broadcast(W:reset():u8(proto.S_PLAYERLEAVE):u16(id):tostring())
    chatAll(0, p.name .. ' left the server')
  end
end
function sv.removePlayer(p) onDisconnect(p.peer) end

local function sanitizeName(s)
  s = (s or ''):gsub('[%c]', ''):sub(1, 32)
  if s:match('^%s*$') then s = 'player' end
  return s
end

local function sanitizeModel(s)
  s = (s or ''):gsub('[^%w_%-%.]', ''):sub(1, 64)
  if s == '' then s = 'cosmicperson' end
  return s
end

local join
local function onHello(p, r)
  if p.mapWait or p.refused then return end -- said already
  local version = r:u16()
  local name, model = r:str(), r:str()
  if version ~= proto.VERSION then
    msgPrint(p, string.format('Protocol mismatch: server %d, client %d', proto.VERSION, version))
    p.peer:disconnect_later(2)
    return
  end
  p.name, p.model = sanitizeName(name), sanitizeModel(model)
  -- newer clients end their hello with a byte: 1 = I can load maps from a file
  if not bigmap.hold(p, r:remaining() > 0 and r:u8() >= 1) then join(p) end
end

-- after the hello; on a map from a file once the client has loaded it (server/bigmap.lua)
function join(p)
  -- player collider (kinematic, pushes props; ignored by movement casts)
  p.collider = sv.world:newCapsuleCollider(0, -100, 0, pm.RADIUS, pm.HEIGHT - 2 * pm.RADIUS)
  p.collider:setKinematic(true)
  p.collider:setTag('player')
  spawnPlayer(p)

  -- welcome: id, tickrate, tick, level
  send(p, W:reset():u8(proto.S_WELCOME):u16(p.id):u16(vars.tickrate:int()):u32(sv.tick):str(sv.level.name):str(hostname.value):tostring())
  for name, v in pairs(con.vars) do
    if v.flags.replicated then send(p, convarMsg(v)) end
  end
  for _, other in pairs(sv.players) do
    if other.ready then send(p, playerInfoMsg(other)) end
  end
  -- net library string table
  do
    local ids = {}
    for id in pairs(net.names) do ids[#ids + 1] = id end
    table.sort(ids)
    local w = W:reset():u8(proto.S_NETSTRINGS):u16(#ids)
    for _, id in ipairs(ids) do w:u16(id):str(net.names[id]) end
    send(p, w:tostring())
  end
  -- weapon id table: the server's own ids, in id order; clients map their local weapon ids to
  -- these by name, so everyone's usercmds and snapshots carry ids the server understands
  do
    local w = W:reset():u8(proto.S_WEAPONLIST):u16(#weapons.list)
    for i = 1, #weapons.list do w:str(weapons.list[i].name) end
    send(p, w:tostring())
  end
  -- addon file manifest: everything under the server's addons/, so clients can download the files
  -- they are missing (client/addondl.lua + client/fastdl.lua)
  do
    local manifest = require('lib.addons').manifest()
    local w = W:reset():u8(proto.S_ADDONMANIFEST):u16(#manifest)
    for _, e in ipairs(manifest) do w:str(e.path):u32(e.size) end
    send(p, w:tostring())
  end
  p.ready = true
  broadcast(playerInfoMsg(p))
  con.printf('%s (%d) joined', p.name, p.id)
  hook.Run('PlayerInitialSpawn', p)
  chatAll(0, p.name .. ' joined the server')
end

---------------------------------------------------------------------------
-- bots: real players without a client. Something else (the bots addon) feeds them usercmds by appending to
-- p.cmds in the 'Tick' hook; they then go through the same movement, weapons and snapshots as everyone else.
---------------------------------------------------------------------------
local nextBotId = 200 -- above any ENet peer index
function sv.addBot(name, model)
  if not sv.world then return nil, 'the level is not loaded yet' end
  local count = 0
  for _ in pairs(sv.players) do count = count + 1 end
  if count >= math.min(maxplayers:int(), 250) then return nil, 'server is full (sv_maxplayers)' end
  local id = nextBotId
  nextBotId = nextBotId + 1
  local p
  local peer = {
    send = function() end,
    round_trip_time = function() return 0 end,
    timeout = function() end,
    index = function() return id end,
    disconnect_now = function() sv.removePlayer(p) end,
  }
  peer.disconnect_later = peer.disconnect_now
  setmetatable(peer, { __tostring = function() return 'bot' end })
  p = {
    id = id, peer = peer, bot = true, name = sanitizeName(name or ('bot' .. (id - 199))), model = sanitizeModel(model),
    ready = false, cmds = {}, lastSeq = 0, weapon = 1, health = 100, nextFire = 0, simTime = 0,
    voiceUntil = 0, kills = 0, deaths = 0, joinTime = sv.time, ip = 'bot', cmdBudget = 8,
  }
  setmetatable(p, PLAYER)
  sv.players[id] = p
  p.collider = sv.world:newCapsuleCollider(0, -100, 0, pm.RADIUS, pm.HEIGHT - 2 * pm.RADIUS)
  p.collider:setKinematic(true)
  p.collider:setTag('player')
  spawnPlayer(p)
  p.ready = true
  broadcast(playerInfoMsg(p))
  con.printf('%s (%d) joined (bot)', p.name, p.id)
  hook.Run('PlayerInitialSpawn', p)
  chatAll(0, p.name .. ' joined the server')
  return p
end

---------------------------------------------------------------------------
-- weapons / hitscan with lag compensation
---------------------------------------------------------------------------
local function positionAt(p, tick)
  local h = p.history
  if not h or #h == 0 then return p.state.x, p.state.y, p.state.z end
  if tick >= h[#h].tick then local e = h[#h] return e.x, e.y, e.z end
  for i = #h, 2, -1 do
    local a, b = h[i - 1], h[i]
    if a.tick <= tick and tick <= b.tick then
      local t = (tick - a.tick) / math.max(b.tick - a.tick, 1e-6)
      if a.dead or b.dead then return b.x, b.y, b.z, b.dead end
      return util.lerp(a.x, b.x, t), util.lerp(a.y, b.y, t), util.lerp(a.z, b.z, t)
    end
  end
  local e = h[1]
  return e.x, e.y, e.z, e.dead
end

local function damage(victim, attacker, amount)
  if victim.state.dead then return end
  victim.health = math.max(0, victim.health - amount)
  hook.Run('PlayerHurt', victim, attacker, amount, victim.health)
  broadcast(W:reset():u8(proto.S_EVENT):u8(proto.EV_DAMAGE):u16(victim.id):u16(attacker and attacker.id or 0):u8(amount):u8(victim.health):tostring())
  if victim.health <= 0 then
    victim.state.dead = true
    victim.respawnAt = sv.time + respawnTime:num()
    victim.deaths = victim.deaths + 1
    if attacker and attacker ~= victim then attacker.kills = attacker.kills + 1 end
    broadcast(W:reset():u8(proto.S_EVENT):u8(proto.EV_DEATH):u16(victim.id):u16(attacker and attacker.id or 0):tostring())
    con.printf('%s killed %s', attacker and attacker.name or 'world', victim.name)
    hook.Run('PlayerDeath', victim, attacker)
  end
end

-- what a player's view ray hits (for tools): world/props, and players rewound like hitscan.
-- Returns { player =, collider =, prop =, x, y, z, nx, ny, nz, dist } or nil when nothing is in range.
function sv.trace(p, cmd, range)
  local s = p.state
  local ox, oy, oz = pm.aimOrigin(s, cmd)
  local dx, dy, dz = util.viewDir(cmd.yaw, cmd.pitch)
  range = range or 200
  local hit = { dist = range }
  local c, _, hx, hy, hz, nx, ny, nz = sv.world:raycast(ox, oy, oz, ox + dx * range, oy + dy * range, oz + dz * range, 'world prop held ghost')
  if c then
    hit.dist, hit.collider, hit.prop = math.sqrt((hx - ox) ^ 2 + (hy - oy) ^ 2 + (hz - oz) ^ 2), c, grab.propOf(c)
    hit.nx, hit.ny, hit.nz = nx, ny, nz
  end
  local viewTick = sv.tick
  if lagcomp:bool() and cmd.viewTick and cmd.viewTick > 0 then
    viewTick = util.clamp(cmd.viewTick, sv.tick - maxunlag:num() * vars.tickrate:num(), sv.tick)
  end
  for _, o in pairs(sv.players) do
    if o ~= p and o.ready and not o.state.dead then
      local x, y, z, wasDead = positionAt(o, viewTick)
      if not wasDead then
        local t = util.rayCapsule(ox, oy, oz, dx, dy, dz, hit.dist, x, y + pm.RADIUS, y + pm.height(o.state) - pm.RADIUS, z, pm.RADIUS + 0.05)
        if t and t < hit.dist then hit.dist, hit.player, hit.collider, hit.prop = t, o, nil, nil hit.nx, hit.ny, hit.nz = -dx, -dy, -dz end
      end
    end
  end
  if not hit.collider and not hit.player then return nil end
  hit.x, hit.y, hit.z = ox + dx * hit.dist, oy + dy * hit.dist, oz + dz * hit.dist
  return hit
end

-- Move a player's feet to x, y, z at once (aowl's !goto / !bring, the blink weapon, ply:SetPos). Velocity is zeroed
-- and a carried prop dropped. Their own client needs nothing more: its next snapshot carries the new position and
-- prediction replays the unacknowledged usercmds from there (a jump of 2 m or more is not smoothed, it snaps).
-- Hook PlayerTeleported(p, x, y, z, fromx, fromy, fromz) runs after (addons/blink plays the whoosh there).
function sv.teleport(p, x, y, z)
  local s = p.state
  if not s then return end
  local fx, fy, fz = s.x, s.y, s.z
  s.x, s.y, s.z = x, y, z
  s.vx, s.vy, s.vz = 0, 0, 0
  s.onground = false
  if p.held then grab.stop(p) end -- let go of what they carried
  hook.Run('PlayerTeleported', p, x, y, z, fx, fy, fz)
end

-- One hitscan of a shot: world + players (lag-compensated rewind), damage / impulse, EV_SHOT
-- broadcast. A scattergun (w.pellets) calls this once per pellet with its own spread; the viewTick
-- rewind is computed once per trigger pull in fire() below.
local function fireShot(p, w, ox, oy, oz, dx, dy, dz, range, viewTick)

  -- world + props
  local ex, ey, ez = ox + dx * range, oy + dy * range, oz + dz * range
  local hitDist, hitCollider, nx, ny, nz = range, nil, 0, 0, 0
  local c, shape, hx, hy, hz, hnx, hny, hnz = sv.world:raycast(ox, oy, oz, ex, ey, ez, 'world prop held')
  if c then
    hitDist = math.sqrt((hx - ox) ^ 2 + (hy - oy) ^ 2 + (hz - oz) ^ 2)
    hitCollider, nx, ny, nz = c, hnx, hny, hnz
  end

  -- players, rewound to what the shooter saw
  local hitPlayer
  for _, o in pairs(sv.players) do
    if o ~= p and o.ready and not o.state.dead then
      local x, y, z, wasDead = positionAt(o, viewTick)
      if not wasDead then
        local t = util.rayCapsule(ox, oy, oz, dx, dy, dz, hitDist, x, y + pm.RADIUS, y + pm.height(o.state) - pm.RADIUS, z, pm.RADIUS + 0.05)
        if t and t < hitDist then hitDist, hitPlayer = t, o end
      end
    end
  end

  local kind = 0
  if hitPlayer then
    kind = 2
    local headY = select(2, positionAt(hitPlayer, viewTick)) + pm.height(hitPlayer.state) - 0.25
    local amount = w.damage
    if oy + dy * hitDist > headY then amount = amount * 2 end -- headshot
    damage(hitPlayer, p, math.floor(amount))
  elseif hitCollider then
    kind = 1
    local hitProp = grab.propOf(hitCollider)
    -- CanDamageProp(p, prop, weapon): false = the shot doesn't push it (addons/propprotect: someone else's prop)
    if hitProp and hook.Run('CanDamageProp', p, hitProp, w) ~= false then
      -- melee pushes along the floor (a hit from above would only press the prop into the ground)
      local ix, iy, iz = dx, dy, dz
      if w.melee then
        local hl = math.sqrt(dx * dx + dz * dz)
        if hl > 0.01 then ix, iy, iz = dx / hl, 0.3, dz / hl end
      end
      local force = w.force or 25
      hitCollider:applyLinearImpulse(ix * force, iy * force, iz * force, ox + dx * hitDist, oy + dy * hitDist, oz + dz * hitDist)
    end
  end
  local tx, ty, tz = ox + dx * hitDist, oy + dy * hitDist, oz + dz * hitDist
  broadcast(W:reset():u8(proto.S_EVENT):u8(proto.EV_SHOT):u16(p.id)
    :f32(ox):f32(oy):f32(oz):f32(tx):f32(ty):f32(tz):u8(kind):tostring(), proto.CH_RELIABLE)
end

local function fire(p, cmd, w)
  local s = p.state
  local ox, oy, oz = pm.aimOrigin(s, cmd)
  local spread = w.spread or 0
  local range = w.range or 200
  -- rewind to what the shooter saw, for hit compensation
  local viewTick = sv.tick
  if lagcomp:bool() and cmd.viewTick and cmd.viewTick > 0 then
    local minTick = sv.tick - maxunlag:num() * vars.tickrate:num()
    viewTick = util.clamp(cmd.viewTick, minTick, sv.tick)
  end
  local pellets = w.pellets or 1
  for _ = 1, pellets do
    local yaw = cmd.yaw + (lovr.math.random() - .5) * spread * 2
    local pitch = cmd.pitch + (lovr.math.random() - .5) * spread * 2
    local dx, dy, dz = util.viewDir(yaw, pitch)
    fireShot(p, w, ox, oy, oz, dx, dy, dz, range, viewTick)
  end
end

---------------------------------------------------------------------------
-- usercmd processing
---------------------------------------------------------------------------
local function runCmd(p, cmd, dt)
  -- GMod's StartCommand: addons may change the usercmd before it runs (the pen addon drops attack while a pen is held)
  hook.Run('StartCommand', p, cmd)
  local s = p.state
  local w = weapons.byId[cmd.weapon]
  if w then p.weapon = cmd.weapon end
  p.yaw, p.pitch = cmd.yaw, util.clamp(cmd.pitch, -1.55, 1.55)
  p.aimx, p.aimy, p.aimz = cmd.aimx, cmd.aimy, cmd.aimz -- VR: shots and use start at the hand (pm.aimOrigin)
  p.pose = cmd.pose -- VR: head and hands, passed on to everyone for the avatar (fixed point off the wire: bounded)
  p.buttons = cmd.buttons
  p.simTime = p.simTime + dt

  if s.dead then
    if bit.band(cmd.buttons, proto.IN_JUMP) ~= 0 and p.respawnAt and sv.time >= p.respawnAt then
      p.respawnAt = nil
      spawnPlayer(p)
    end
    return
  end

  local fx, fy, fz = s.x, s.y, s.z
  local touched = pm.move(sv.world, s, cmd, dt, nil, p)
  if s.warped then -- one of the map's own teleports
    if p.held then grab.stop(p) end
    hook.Run('PlayerTeleported', p, s.x, s.y, s.z, fx, fy, fz)
  end
  hook.Run('PlayerPostMove', p, cmd, dt) -- addons move/lock the player after the server-authoritative move
  -- shove props we walked into
  for _, t in ipairs(touched) do
    local c = t[1]
    -- only what we walk into, not the prop we stand on (that kept nudging it under our feet)
    if c:getTag() == 'prop' and math.abs(t[3]) < 0.7 then
      local speed = math.min(math.sqrt(s.vx * s.vx + s.vz * s.vz), pm.params.maxspeed) + 1 -- a bunny hop is no cannonball
      c:applyLinearImpulse(-t[2] * speed * 4, 0.5, -t[4] * speed * 4)
    end
  end

  -- carrying with hands (+use works with any weapon, like GMod): use or attack2 drops, attack throws,
  -- holding reload turns it with the mouse (the client keeps the view still meanwhile)
  local pressed = bit.band(cmd.buttons, bit.bnot(p.lastButtons or 0))
  p.lastButtons = cmd.buttons
  local carrying = p.held and p.held.mode == 'hands'
  if bit.band(cmd.buttons, proto.IN_ATTACK) == 0 then p.attackSuppress = nil end
  if carrying then
    if bit.band(pressed, proto.IN_ATTACK) ~= 0 then
      p.attackSuppress = true -- this click throws; don't let it fire the weapon once the prop is gone
      local c = p.held.prop.collider
      local speed = util.clamp(300 / c:getMass(), 4, 16)
      local dx, dy, dz = util.viewDir(p.yaw, p.pitch)
      grab.stop(p, dx * speed + s.vx * 0.5, dy * speed + s.vy * 0.5, dz * speed + s.vz * 0.5)
      c:setAngularVelocity((lovr.math.random() - .5) * 4, (lovr.math.random() - .5) * 4, (lovr.math.random() - .5) * 4)
    elseif bit.band(pressed, proto.IN_USE + proto.IN_ATTACK2) ~= 0 then
      grab.stop(p)
    end
    if p.held and bit.band(cmd.buttons, proto.IN_RELOAD) ~= 0 and (cmd.mousex ~= 0 or cmd.mousey ~= 0) then
      grab.rotate(p, cmd.mousex * grab.ROTATE_SPEED, cmd.mousey * grab.ROTATE_SPEED)
    end
    -- these presses were for the carried prop, not for the weapon (the physics gun would grab it right back)
    pressed = bit.band(pressed, bit.bnot(proto.IN_ATTACK + proto.IN_ATTACK2 + proto.IN_USE + proto.IN_RELOAD))
  elseif bit.band(pressed, proto.IN_USE) ~= 0 and bigmap.use(p, cmd) then
    pressed = bit.band(pressed, bit.bnot(proto.IN_USE)) -- a door of the map
  elseif bit.band(pressed, proto.IN_USE) ~= 0 then
    -- E on a player: addons react through the PlayerUsed hook (the bots addon cycles a bot's mode,
    -- the player_use addon makes a player look at whoever used them)
    local hit = sv.trace(p, cmd, grab.HANDS_RANGE)
    if hit and hit.player then hook.Run('PlayerUsed', p, hit.player) end
    local pr, dist = grab.trace(p, grab.HANDS_RANGE)
    -- addons can make E do something else with their prop (hook PlayerUse(p, prop): true = handled, no pickup)
    if pr and hook.Run('PlayerUse', p, pr) == true then
      pressed = bit.band(pressed, bit.bnot(proto.IN_USE))
      pr = nil
    end
    if pr then
      local ok, why = grab.start(p, pr, 'hands')
      if not ok and why == 'too heavy' then msgPrint(p, 'That is too heavy to carry') end
      if ok then pressed = bit.band(pressed, bit.bnot(proto.IN_USE)) end
    end
  end

  -- weapons
  w = weapons.byId[p.weapon]
  -- addon weapons can run their own server logic (the physics gun): w.OnCmd(p, cmd, dt, pressed, sv)
  if w and w.OnCmd then
    local ok, err = pcall(w.OnCmd, p, cmd, dt, pressed, sv)
    if not ok then ErrorNoHalt(err) end
  end
  local ammo = w and p.ammo and p.ammo[w.id]
  if p.reloadWeapon and p.reloadWeapon ~= p.weapon then p.reloadUntil, p.reloadWeapon = nil, nil end
  if p.reloadUntil and p.simTime >= p.reloadUntil then
    local a = p.ammo[p.reloadWeapon]
    local take = math.min(weapons.byId[p.reloadWeapon].clip - a.clip, a.reserve)
    a.clip, a.reserve = a.clip + take, a.reserve - take
    p.reloadUntil, p.reloadWeapon = nil, nil
  end
  -- pressing reload always reloads, even with a full magazine (it just plays the animation); an empty
  -- magazine reloads by itself while there is ammo left
  local pressedReload = bit.band(pressed, proto.IN_RELOAD) ~= 0
  local autoReload = ammo and ammo.clip == 0 and ammo.reserve > 0
  if ammo and (pressedReload or autoReload) and not p.reloadUntil then
    -- reloading a full magazine throws its round away (the reload then takes one from the reserve)
    if ammo.clip >= w.clip then ammo.clip = ammo.clip - 1 end
    p.reloadUntil, p.reloadWeapon = p.simTime + w.reload, w.id
    broadcast(W:reset():u8(proto.S_EVENT):u8(proto.EV_RELOAD):u16(p.id):u8(w.id):tostring())
  end
  local attack = bit.band(cmd.buttons, proto.IN_ATTACK) ~= 0 and not carrying and not p.attackSuppress
  -- semi-automatic weapons with holddelay keep firing while the button is held, every holddelay seconds
  local held = p.attackHeld and not w.automatic
  if w and w.damage and attack and p.simTime >= p.nextFire
    and (not held or (w.holddelay and p.simTime >= (p.lastShot or 0) + w.holddelay))
    and not p.reloadUntil and (not ammo or ammo.clip > 0) then
    p.nextFire = p.simTime + w.delay
    p.lastShot = p.simTime
    if ammo then ammo.clip = ammo.clip - 1 end
    fire(p, cmd, w)
  end
  p.attackHeld = attack
end

-- untrusted floats: NaN/inf would end up in the player's position and in everyone's snapshots
local function finite(v, lo, hi, default)
  if v ~= v or v == math.huge or v == -math.huge then return default end
  if lo and v < lo then return lo end
  if hi and v > hi then return hi end
  return v
end

-- token bucket flood limit per player and kind: burst, then rate per second
local function allow(p, kind, burst, rate)
  p.limits = p.limits or {}
  local b = p.limits[kind]
  if not b then b = { tokens = burst, t = sv.time } p.limits[kind] = b end
  b.tokens = math.min(burst, b.tokens + (sv.time - b.t) * rate)
  b.t = sv.time
  if b.tokens < 1 then return false end
  b.tokens = b.tokens - 1
  return true
end

local function onCmds(p, r)
  local n = r:u8()
  for _ = 1, n do
    local cmd = proto.readCmd(r)
    cmd.yaw = finite(cmd.yaw, nil, nil, 0) % (2 * math.pi)
    cmd.pitch = finite(cmd.pitch, -1.57, 1.57, 0)
    cmd.viewTick = finite(cmd.viewTick, 0, nil, 0)
    if cmd.seq > p.lastSeq and #p.cmds < 64 then -- seq only grows, so the queue stays sorted
      p.cmds[#p.cmds + 1] = cmd
      p.lastSeq = cmd.seq
    end
  end
end

---------------------------------------------------------------------------
-- messages
---------------------------------------------------------------------------
local handlers = {}

handlers[proto.C_CMD] = onCmds

handlers[proto.C_CHAT] = function(p, r)
  -- line breaks (Shift+Enter in the chat box) are kept, at most 8 lines; other control characters go
  local text = r:str():gsub('\r\n?', '\n'):gsub('[%z\1-\9\11-\31\127]', ''):sub(1, 400)
  text = text:gsub('\n\n\n+', '\n\n'):gsub('^%s+', ''):gsub('%s+$', '')
  local lines = 1
  text = text:gsub('\n', function() lines = lines + 1 return lines <= 8 and '\n' or ' ' end)
  if text == '' then return end
  if not allow(p, 'chat', 5, 1) then msgPrint(p, 'You are sending messages too fast') return end
  local replaced = hook.Run('PlayerSay', p, text)
  if replaced == '' or replaced == false then return end
  if type(replaced) == 'string' then text = replaced end
  con.printf('%s: %s', p.name, text)
  chatAll(p.id, text)
end

handlers[proto.C_VOICE] = function(p, r)
  local seq = r:u16()
  local payload = r:rest()
  -- one 20 ms mu-law frame is 320 bytes; drop oversized or too frequent packets instead of relaying them to everyone
  if #payload > 640 or not allow(p, 'voice', 25, 60) then return end
  p.voiceUntil = sv.time + 0.25
  local msg = W:reset():u8(proto.S_VOICE):u16(p.id):u16(seq):raw(payload):tostring()
  local range = voiceRange:num()
  for _, o in pairs(sv.players) do
    if o ~= p and o.ready then
      local ok = true
      if range > 0 then
        local dx, dy, dz = o.state.x - p.state.x, o.state.y - p.state.y, o.state.z - p.state.z
        ok = dx * dx + dy * dy + dz * dz < range * range
      end
      if ok then send(o, msg, proto.CH_VOICE, 'unreliable') end
    end
  end
end

handlers[proto.C_SETINFO] = function(p, r)
  local key, value = r:str(), r:str()
  -- the colour has its own budget: clicking through swatches shouldn't eat the name's
  if key == 'color' then
    if not allow(p, 'setcolor', 4, 1) then return end
  elseif not allow(p, 'setinfo', 5, 0.5) then return end
  if key == 'name' then
    local old = p.name
    p.name = sanitizeName(value)
    if old ~= p.name then chatAll(0, old .. ' is now known as ' .. p.name) end
  elseif key == 'model' then
    p.model = sanitizeModel(value)
  elseif key == 'color' then
    -- cl_playercolor, "r g b" (0-1 or 0-255) or #rrggbb; anything else clears it (a colour from the name)
    local r, g, b = playercolor.parse(value)
    p.color = r and { r, g, b } or nil
  elseif key == 'tz' then
    -- the player's UTC offset in minutes (their local time on the scoreboard); garbage or absent = unknown
    local n = tonumber(value)
    p.tzOff = n and math.max(-12 * 60, math.min(14 * 60, math.floor(n + 0.5))) or nil
  elseif key == 'cmd' then
    -- client-issued server commands (kill, noclip)
    if value == 'kill' then damage(p, p, 1000)
    elseif value == 'noclip' then
      -- like GMod: sbox_noclip (or sv_cheats) allows it, then the PlayerNoClip hook may refuse
      local desired = not p.state.noclip
      if desired and p.state.dead then return end
      if desired and not (vars.noclip:bool() or vars.cheats:bool()) then
        msgPrint(p, 'noclip is disabled on this server (sbox_noclip 0)')
      elseif hook.Run('PlayerNoClip', p, desired) ~= false then
        p:SetMoveType(desired and MOVETYPE_NOCLIP or MOVETYPE_WALK)
      end
    end
    return
  end
  broadcast(playerInfoMsg(p))
end

handlers[proto.C_RCON] = function(p, r)
  local pass, cmd = r:str(), r:str()
  local ok, why = require('server.admin').checkPassword(p, pass) -- shared lockout with lua_run
  if not ok then
    msgPrint(p, 'rcon: ' .. why)
    con.printf('refused rcon from %s: %s', p.name, why)
    return
  end
  local out = sv.rcon(cmd, p.name)
  if out ~= '' then msgPrint(p, out) end
end

-- run a console command for rcon (game or web) and return what it printed
function sv.rcon(cmd, who)
  -- don't write passwords into logs/journald
  local shown = cmd:find('rcon_password', 1, true) and '(command with rcon_password, not logged)' or cmd
  con.printf('rcon from %s: %s', who, shown)
  local outer = rconCapture
  rconCapture = {}
  local ok, err = pcall(con.exec, cmd, 'rcon')
  if not ok then rconCapture[#rconCapture + 1] = tostring(err) end
  local out = table.concat(rconCapture, '\n')
  rconCapture = outer
  return out
end

-- net library transport
net.transport = {
  header = proto.S_NET,
  send = function(list, data, unreliable)
    local ch, flag = proto.CH_RELIABLE, 'reliable'
    if unreliable then ch, flag = proto.CH_STATE, 'unreliable' end
    if list == nil then
      for _, p in pairs(sv.players) do if p.ready then send(p, data, ch, flag) end end
    else
      for _, p in ipairs(list) do if p.ready and sv.players[p.id] == p then send(p, data, ch, flag) end end
    end
  end,
  all = function()
    local out = {}
    for _, p in pairs(sv.players) do if p.ready then out[#out + 1] = p end end
    return out
  end,
  player = function(id) return sv.players[id] end,
  playerId = function(p) return p.id end,
  onNewString = function(id, name)
    for _, p in pairs(sv.players) do
      if p.ready then send(p, W:reset():u8(proto.S_NETSTRINGS):u16(1):u16(id):str(name):tostring()) end
    end
  end,
}
handlers[proto.C_NET] = function(p, r) net.Incoming(r:rest(), p) end

local function onReceive(peer, data)
  sv.stats.inBytes = sv.stats.inBytes + #data
  local p = sv.players[peer:index()]
  if not p then return end
  if #data > 65536 then return end -- nothing legitimate is this big (net messages cap at 64 KB)
  netdebug.engine('<-', data, p)
  local r = proto.reader(data)
  local ok, err = pcall(function()
    local t = r:u8()
    if t == proto.C_HELLO then
      if not p.ready then onHello(p, r) end
    elseif t == proto.C_MAP then
      if not p.ready and bigmap.receive(p, r) then join(p) end
    elseif p.ready and handlers[t] then
      handlers[t](p, r)
    end
  end)
  if not ok then con.printf('bad packet from %d: %s', p.id, tostring(err)) end
end

---------------------------------------------------------------------------
-- snapshots
---------------------------------------------------------------------------
local function writeSnapshot(w, p)
  w:reset():u8(proto.S_SNAPSHOT):u32(sv.tick):u32(p.lastProcessed or 0)
  w:f32(sv.stats.tickrate):f32(sv.stats.frameMs)
  -- own authoritative movement state (full precision for prediction)
  local s = p.state
  w:f32(s.x):f32(s.y):f32(s.z):f32(s.vx):f32(s.vy):f32(s.vz)
  local own = (s.onground and 1 or 0) + (s.jumpheld and 2 or 0) + (s.dead and 4 or 0) + (s.noclip and 8 or 0) + (s.ducked and 16 or 0)
  w:u8(own):u8(p.health)
  local am = p.ammo and p.ammo[p.weapon]
  w:u8(am and am.clip or 255):u16(am and am.reserve or 0):u8(p.reloadUntil and 1 or 0)
  -- what we carry, so the holder can draw it smoothly at their predicted view: id, distance, grab point,
  -- rotation relative to view yaw, and how far the server's prop is from where it should be
  local h = p.held
  w:u16(h and h.prop.id or 0)
  if h then
    w:u8(h.mode == 'physgun' and 1 or 0)
    local q = h.relQ
    local ex, ey, ez = grab.error(p)
    w:f32(h.dist):fx16(h.offset[1], 1000):fx16(h.offset[2], 1000):fx16(h.offset[3], 1000)
    w:fx16(q.x, 32767):fx16(q.y, 32767):fx16(q.z, 32767):fx16(q.w, 32767)
    w:fx16(ex, 1000):fx16(ey, 1000):fx16(ez, 1000)
  end
  -- everyone (including self, for consistency)
  local count = 0
  for _, o in pairs(sv.players) do if o.ready then count = count + 1 end end
  w:u8(count)
  for _, o in pairs(sv.players) do
    if o.ready then
      local os = o.state
      local flags = (os.onground and proto.PF_ONGROUND or 0) + (os.dead and proto.PF_DEAD or 0) + (sv.time < o.voiceUntil and proto.PF_TALKING or 0)
        + (os.ducked and proto.PF_DUCKED or 0) + (o.pose and proto.PF_VR or 0)
      w:u16(o.id):f32(os.x):f32(os.y):f32(os.z)
      w:fx16(os.vx, 100):fx16(os.vy, 100):fx16(os.vz, 100)
      w:angle(o.yaw or 0):fx16(o.pitch or 0, 10000)
      w:u8(flags):u8(o.weapon or 1):u8(o.health or 0)
      w:u16(o.kills):u16(o.deaths)
      w:u16(math.min(65535, math.floor((o.peer:round_trip_time() or 0))))
      w:u16(o.held and o.held.prop.id or 0):u8(o.held and o.held.mode == 'physgun' and 1 or 0)
      if o.pose then proto.writePose(w, o.pose) end
    end
  end
  w:u16(#sv.props)
  for _, pr in ipairs(sv.props) do
    local x, y, z, a, ax, ay, az = pr.collider:getPose()
    local q = quat(a, ax, ay, az)
    local flags = (pr.kind == 'ball' and proto.PROP_BALL or 0) + (pr.heldBy and proto.PROP_HELD or 0) + (pr.frozen and proto.PROP_FROZEN or 0)
      + (pr.model and proto.PROP_MODEL or 0) + (pr.ghost and proto.PROP_GHOST or 0)
    -- model props send their model index (shared/props.lua) instead of the size
    w:u16(pr.id):u8(flags):u8(pr.model and pr.model.index or math.floor(pr.size * 100))
    w:f32(x):f32(y):f32(z)
    w:fx16(q.x, 32767):fx16(q.y, 32767):fx16(q.z, 32767):fx16(q.w, 32767)
  end
  return w:tostring()
end

---------------------------------------------------------------------------
-- tick
---------------------------------------------------------------------------
local function simulate(dt)
  sv.tick = sv.tick + 1
  sv.time = sv.time + dt
  timer.update(sv.time)
  hook.Run('Tick', dt)

  for _, p in pairs(sv.players) do
    if p.ready then
      -- run queued commands. Each runs a full tick, so each costs one unit of a budget that refills by one per tick:
      -- on average one command per tick (no speedhack), with up to 8 at once to catch up after a lag spike
      p.cmdBudget = math.min(8, p.cmdBudget + 1)
      local n = 0
      while n < #p.cmds and p.cmdBudget >= 1 do
        n = n + 1
        local cmd = p.cmds[n]
        runCmd(p, cmd, dt)
        p.lastProcessed = cmd.seq
        p.cmdBudget = p.cmdBudget - 1
      end
      if n > 0 then
        local rest = {}
        for i = n + 1, #p.cmds do rest[#rest + 1] = p.cmds[i] end
        p.cmds = rest
      end
      if #p.cmds > 16 then p.cmds = {} end

      if p.state.dead and p.respawnAt and forceRespawn:num() > 0 and sv.time >= p.respawnAt + forceRespawn:num() then
        p.respawnAt = nil
        spawnPlayer(p)
      end
      if p.state.y < sv.level.bottom then spawnPlayer(p) end

      local s = p.state
      if p.collider then
        -- while riding, the rider's capsule gets the 'rider' tag, which ignores props: a kinematic
        -- capsule sitting inside the ridden hull shoves it around (Jolt kinematic-vs-dynamic contacts),
        -- which is what sank mounted planes. Walkers keep the normal 'player' physics (bulldozing crates).
        local rideTag = (p.plane or p.vehicle) and 'rider' or 'player'
        if p.collider:getTag() ~= rideTag then p.collider:setTag(rideTag) end
        if s.dead or s.noclip then
          p.collider:setPosition(0, -1000 - p.id * 3, 0)
        else
          local ducked = s.ducked == true
          if p.colliderDucked ~= ducked then
            -- crouching: shorter body for props to collide with
            p.colliderDucked = ducked
            local shape = p.collider:getShape()
            if shape and shape.setLength then shape:setLength(pm.height(s) - 2 * pm.RADIUS) end
          end
          p.collider:moveKinematic(s.x, s.y + pm.height(s) / 2, s.z, math.pi / 2, 1, 0, 0, dt)
        end
      end
    elseif sv.time - p.joinTime > 15 and not bigmap.patient(p) then
      -- connected but never finished the handshake: free the slot
      p.joinTime = math.huge
      p.peer:disconnect_later(0)
    end
  end

  for _, p in pairs(sv.players) do
    if p.held then
      local ok, err = pcall(grab.update, p, dt)
      if not ok then ErrorNoHalt('grab: ' .. tostring(err)) pcall(grab.stop, p) p.held = nil end
    end
  end
  -- water: buoyancy + drag for props in the lake or a pool (pm.surface). Forces go on
  -- before the world steps; a prop's submerged fraction comes from its vertical half-extent.
  if pm.water or #pm.pools > 0 then
    for _, pr in ipairs(sv.props) do
      if not pr.frozen and not pr.heldBy and not pr.ghost then
        local c = pr.collider
        local x, y, z = c:getPosition()
        local halfH = (pr.model and pr.model.half[2] or pr.size / 2)
        local top = pm.surface(x, y - halfH, z, 2 * halfH)
        local inWater = top ~= nil
        if inWater then
          local m = c:getMass()
          local sub = (top - (y - halfH)) / (2 * halfH)
          sub = sub < 0 and 0 or (sub > 1 and 1 or sub)
          if sub > 0 then
            -- buoyancy lifts (1.35x weight when fully submerged, so props rise and bob), water
            -- drag settles them; gravity itself is the world's (-16), this force is on top of it
            local vx, vy, vz = c:getLinearVelocity()
            c:applyForce(-m * 1.5 * vx, m * 16 * 1.35 * sub - m * 1.5 * vy, -m * 1.5 * vz)
          end
        end
        if pr.waterDamp ~= inWater then
          pr.waterDamp = inWater
          c:setAngularDamping(inWater and 1.5 or 0.1)
        end
      end
    end
  end
  sv.world:update(dt)

  local big = sv.level.big
  local bottom = big and sv.level.bottom or -60
  for i = #sv.props, 1, -1 do
    local pr = sv.props[i]
    local x, y, z = pr.collider:getPosition()
    -- pushed under the ground: the level is one thin triangle mesh, so a prop squeezed past its surface (pushed by
    -- a player, held into it, stacked on) ends up underneath and falls. A prop with no ground below it but ground
    -- above goes back on top (a prop inside the house has its floor below, so it's never moved).
    -- Each prop is checked about 3 times a second. Not on maps from a file: "above" may be another storey there.
    if not big and (sv.tick + i) % 20 == 0 and y > -60 and not pr.heldBy and not pr.ghost and not pr.frozen
      and pr.collider:isAwake() and not sv.world:raycast(x, y, z, x, y - 300, z, 'world') then
      local gy = level.groundAt(sv.world, x, z)
      if gy and gy > y then
        local up = (pr.size or 1) * 0.6 + 0.05
        local vx, _, vz = pr.collider:getLinearVelocity()
        pr.collider:setPosition(x, gy + up, z)
        pr.collider:setLinearVelocity(vx * 0.5, 0, vz * 0.5)
        y = gy + up
      end
    end
    if y < bottom then
      if not pr.spawn then
        sv.removeProp(pr)
      else
        if pr.heldBy then grab.stop(pr.heldBy) end
        sv.unweld(pr)
        pr.collider:setPosition(pr.spawn.x, pr.spawn.y + 2, pr.spawn.z)
        pr.collider:setLinearVelocity(0, 0, 0)
        pr.collider:setAngularVelocity(0, 0, 0)
      end
    end
  end

  -- history for lag compensation
  local keep = math.ceil(maxunlag:num() * vars.tickrate:num()) + 4
  for _, p in pairs(sv.players) do
    if p.ready then
      local h = p.history
      h[#h + 1] = { tick = sv.tick, x = p.state.x, y = p.state.y, z = p.state.z, dead = p.state.dead }
      while #h > keep do table.remove(h, 1) end
    end
  end

  -- snapshots
  local every = 1
  if snaprate:num() > 0 then every = math.max(1, math.floor(vars.tickrate:num() / snaprate:num() + .5)) end
  if sv.tick % every == 0 then
    local w = proto.writer(2048)
    for _, p in pairs(sv.players) do
      if p.ready and not p.bot then send(p, writeSnapshot(w, p), proto.CH_STATE, 'unreliable') end
    end
  end
end

---------------------------------------------------------------------------
-- console commands
---------------------------------------------------------------------------
con.luaenv = setmetatable({ sv = sv, con = con, players = sv.players }, { __index = _G })
require 'server.admin'

con.cmd('status', function()
  con.printf('hostname: %s', hostname.value)
  con.printf('map     : %s   tick %d   tickrate %.1f/%d   frame %.2fms (max %.2fms)', sv.level.name, sv.tick, sv.stats.tickrate, vars.tickrate:int(), sv.stats.frameMs, sv.stats.frameMsMax)
  con.printf('uptime  : %s   net in %.1f KB/s out %.1f KB/s', util.fmtTime(sv.time), sv.stats.inRate or 0, sv.stats.outRate or 0)
  con.printf('%-4s %-20s %-6s %-6s %-5s %s', 'id', 'name', 'ping', 'hp', 'k/d', 'address')
  for id, p in pairs(sv.players) do
    con.printf('%-4d %-20s %-6d %-6d %d/%d  %s', id, p.name, p.peer:round_trip_time() or 0, p.health or 0, p.kills, p.deaths, tostring(p.peer))
  end
end, 'Show server status')

con.cmd('say', function(args, rest) serverSay(con.unquote(rest)) end, 'Chat as the server')

-- for server addons
sv.send, sv.broadcast, sv.msgPrint, sv.chatAll = send, broadcast, msgPrint, chatAll
sv.notify = require 'server.notify' -- sv.notify(p, text, kind): a notification at the bottom right of their HUD
sv.damage, sv.spawnPlayer, sv.findPlayer, sv.positionAt = damage, spawnPlayer, findPlayer, positionAt

con.cmd('kick', function(args)
  local p = findPlayer(args[1] or '')
  if not p then return con.print('no such player') end
  msgPrint(p, 'Kicked: ' .. (args[2] or 'bye'))
  p.peer:disconnect_later(3)
end, 'kick <id|name> [reason]')

con.cmd('slay', function(args)
  local p = findPlayer(args[1] or '')
  if p then damage(p, nil, 1000) end
end, 'slay <id|name>')

con.cmd('resetprops', function() spawnProps() end, 'Respawn physics props')
con.cmd('shot_test', function(args)
  -- debug: fire one trigger pull of a weapon from the first ready player's aim
  local w = weapons.byName[args[1] or 'shotgun']
  if not w then return con.print('shot_test: no weapon ' .. tostring(args[1])) end
  local p
  for _, o in pairs(sv.players) do if o.ready and not o.bot then p = o break end end
  if not p then return con.print('shot_test: no player') end
  fire(p, { yaw = p.yaw, pitch = p.pitch, viewTick = 0 }, w)
  con.print('shot_test: fired ' .. w.name .. ' (' .. tostring(w.pellets or 1) .. ' pellets) from ' .. p.name
    .. ', aim ' .. tostring(p.yaw) .. '/' .. tostring(p.pitch))
end, 'Fire a weapon once from the first player (debug)')

con.cmd('quit', function() lovr.event.quit(0) end, 'Stop the server')
con.cmds.exit = con.cmds.quit

---------------------------------------------------------------------------
-- stdin REPL thread
---------------------------------------------------------------------------
local stdinThread = [[
  local lovr = { thread = require 'lovr.thread' }
  local channel = lovr.thread.getChannel('stdin')
  while true do
    local line = io.read('*l')
    if not line then break end
    channel:push(line)
  end
]]

---------------------------------------------------------------------------
-- main loop (overrides lovr.run: no graphics, fixed tick)
---------------------------------------------------------------------------
function lovr.load(args)
  -- +convar value pairs on the command line, Source style
  local i = 1
  local pending = {}
  while i <= #args do
    local a = args[i]
    if a:sub(1, 1) == '+' then
      local parts = { a:sub(2) }
      i = i + 1
      while i <= #args and args[i]:sub(1, 1) ~= '+' and args[i]:sub(1, 1) ~= '-' do parts[#parts + 1] = args[i] i = i + 1 end
      pending[#pending + 1] = table.concat(parts, ' ')
    else
      i = i + 1
    end
  end
  if lovr.filesystem.isFile('cfg/server.cfg') then con.exec('exec server') end
  for _, line in ipairs(pending) do con.exec(line, 'server') end

  sv.level = level.load(mapname.value)
  sv.world = sv.level.world
  setupWorld(sv.world)
  bigmap.init(sv)
  screens.init(sv.level.path)
  vars.sky:set(sv.level.def.sky or vars.sky.value)
  spawnProps()

  local addr = '*:' .. port:int()
  local host, err = enet.host_create(addr, 64, proto.CHANNELS)
  if not host then error('could not listen on ' .. addr .. ': ' .. tostring(err)) end
  sv.host = host
  local build = (lovr.filesystem.read('BUILD') or ''):match('%S+') -- written by the build scripts and CI
  con.printf('mesta server "%s" on UDP %s, tickrate %d, map %s%s', hostname.value, addr, vars.tickrate:int(), sv.level.name,
    build and (', build ' .. build) or '')
  con.print('type "help" or "status"; "lua <code>" / "= expr" for a Lua REPL')
  http.start(sv)

  local ok = pcall(function() lovr.thread.newThread(stdinThread):start() end)
  if not ok then con.print('(no stdin console)') end
end

function lovr.run()
  if lovr.load then lovr.load(arg) end
  local timer = lovr.timer
  local stdin = lovr.thread.getChannel('stdin')
  local nextTick = timer.getTime()
  local secondStart, ticksThisSecond, frameAccum, frameMax = timer.getTime(), 0, 0, 0
  local lastIn, lastOut = 0, 0

  return function()
    -- events from lovr (quit)
    for name, a, b in lovr.event.poll() do
      if name == 'threaderror' then con.print('thread error: ' .. tostring(b)) end
      if name == 'quit' then
        for _, p in pairs(sv.players) do p.peer:disconnect_now(0) end
        sv.host:flush()
        return a or 0
      end
    end

    -- console input
    local line = stdin:pop()
    while line do
      local ok, err = pcall(con.exec, line, 'server')
      if not ok then con.print(err) end
      line = stdin:pop()
    end

    local interval = 1 / vars.tickrate:num()
    -- network: wait until the next tick is due
    local now = timer.getTime()
    local waitMs = math.floor((nextTick - now) * 1000)
    local event = sv.host:service(math.max(0, math.min(waitMs, 5)))
    while event do
      if event.type == 'connect' then onConnect(event.peer)
      elseif event.type == 'disconnect' then onDisconnect(event.peer)
      elseif event.type == 'receive' then onReceive(event.peer, event.data) end
      event = sv.host:service(0)
    end
    http.poll()
    geoip.poll()

    now = timer.getTime()
    if now >= nextTick then
      local t0 = now
      simulate(interval)
      sv.host:flush()
      local ms = (timer.getTime() - t0) * 1000
      frameAccum = frameAccum + ms
      frameMax = math.max(frameMax, ms)
      ticksThisSecond = ticksThisSecond + 1
      nextTick = nextTick + interval
      -- fell way behind (debugger, hitch): don't try to catch up forever
      if now - nextTick > 0.25 then nextTick = now + interval end
    end

    if now - secondStart >= 1 then
      local elapsed = now - secondStart
      sv.stats.tickrate = ticksThisSecond / elapsed
      sv.stats.frameMs = ticksThisSecond > 0 and frameAccum / ticksThisSecond or 0
      sv.stats.frameMsMax = frameMax
      sv.stats.inRate = (sv.stats.inBytes - lastIn) / 1024 / elapsed
      sv.stats.outRate = (sv.stats.outBytes - lastOut) / 1024 / elapsed
      lastIn, lastOut = sv.stats.inBytes, sv.stats.outBytes
      secondStart, ticksThisSecond, frameAccum, frameMax = now, 0, 0, 0
    end
  end
end
