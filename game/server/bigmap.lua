-- What a map from a file (shared/bigmap.lua) needs from the server:
--   the file for clients that lack it: they ask for it in pieces before they join (client/mapfetch.lua)
--   E on a door, and the lifts' rides: the doors shut, whoever and whatever is in the two lifts changes places, the
--   doors open (times as in Metastruct's own lua, metastruct/elevator/sv_sequences.lua)
-- Net (net library, to those who joined):
--   mover   u16 number, bool open, bool swings the other way, f32 where it is (below 0: it goes from where it is)
--   lift    server: u8 from, u8 to, u8 step (LIFT_*); client: u8 where to (0: where this lift went last)
local proto = require 'shared.proto'
local pm = require 'shared.pmove'
local net = require 'shared.net'
local mapfile = require 'shared.mapfile'
local bigmap = require 'shared.bigmap'

local allow = con.var({ name = 'sv_allowdownload', default = 1, min = 0, max = 1,
  help = 'Send the map file (maps/<name>.mmap) to clients that do not have it' })
local rate = con.var({ name = 'sv_maprate', default = 4000, min = 50, max = 100000,
  help = 'KB per second for sending the map file, for all clients together' })

local server = {}
local sv -- set by init
local offer -- { file, size, sha256, credits }

util.AddNetworkString('mover')
util.AddNetworkString('lift')

---------------------------------------------------------------------------
-- the file
---------------------------------------------------------------------------
server.PIECE = 16384
local QUEUE = 64 -- pieces a client may ask for ahead
local SLOWEST = 20000 -- bytes per second a client has to manage, or it loses its place

-- after the level is loaded
function server.init(sv_)
  sv = sv_
  local big = sv.level.big
  if not big then return end
  local path = sv.level.path
  local sha, size = mapfile.sha256(path)
  local credits = ''
  local f = io.open(path .. '.json', 'rb')
  if f then credits = f:read(32768) or '' f:close() end
  offer = { file = assert(io.open(path, 'rb')), sha256 = sha, size = size, credits = credits }
end

-- a client said hello. True: it has to show first that it has the map; it is told which (S_MAPINFO)
function server.hold(p, knows)
  if not offer or p.hasMap then return false end
  if not knows then
    sv.msgPrint(p, string.format('This server plays the map "%s", which this version of the game cannot load. Please update.', sv.level.name))
    p.peer:disconnect_later(2)
    p.refused = true
    return true
  end
  sv.send(p, proto.writer(512):u8(proto.S_MAPINFO):str(sv.level.name):u32(offer.size):str(offer.sha256):str(offer.credits)
    :bool(allow:bool()):tostring())
  p.mapWait = { queue = {}, till = sv.time + 60, asked = 0 }
  return true
end

-- how long this client may take for the handshake
function server.patient(p) return p.mapWait ~= nil and sv.time < p.mapWait.till end

-- u8 1, u32 piece: send that one; u8 2: ready. True: it is ready now
function server.receive(p, r)
  local w = p.mapWait
  if not w then return false end
  local what = r:u8()
  if what == 2 then
    p.mapWait, p.hasMap = nil, true
    return true
  end
  local piece = r:u32()
  if what == 1 and allow:bool() and piece * server.PIECE < offer.size and #w.queue < QUEUE and w.asked * server.PIECE < offer.size then
    w.queue[#w.queue + 1] = piece
    w.asked = w.asked + 1 -- each piece once
    w.till = w.till + server.PIECE / SLOWEST
  end
  return false
end

local budget = 0
local function sendPieces(dt)
  local waiting = {}
  for _, p in pairs(sv.players) do if p.mapWait and #p.mapWait.queue > 0 then waiting[#waiting + 1] = p end end
  if #waiting == 0 then budget = 0 return end
  budget = math.min(budget + rate:num() * 1024 * dt, server.PIECE * 32)
  while budget > 0 and #waiting > 0 do
    for i = #waiting, 1, -1 do
      local p = waiting[i]
      local piece = table.remove(p.mapWait.queue, 1)
      offer.file:seek('set', piece * server.PIECE)
      local data = offer.file:read(server.PIECE) or ''
      sv.send(p, proto.writer(#data + 8):u8(proto.S_MAPDATA):u32(piece):raw(data):tostring())
      budget = budget - #data - 1
      if #p.mapWait.queue == 0 then table.remove(waiting, i) end
    end
  end
  for _, p in ipairs(waiting) do p.mapWait.till = p.mapWait.till + dt end -- they wait for us
end

---------------------------------------------------------------------------
-- doors
---------------------------------------------------------------------------
local PAUSE = 0.3 -- seconds before the same door listens again

local function writeMover(m, part)
  net.WriteUInt(m.index, 16)
  net.WriteBool(m.open)
  net.WriteBool(m.side == -1)
  net.WriteFloat(part)
end

function server.turn(which, open, side)
  local big = sv.level.big
  for _, i in ipairs(big:leaves(which)) do
    big:setOpen(i, open, side)
    net.Start('mover')
    writeMover(big.movers[i], -1)
    net.Broadcast()
  end
end

-- E: did it go to a door?
function server.use(p, cmd)
  local big = sv.level.big
  if not big then return false end
  local hit = sv.trace(p, cmd, bigmap.USE_RANGE)
  local m = hit and bigmap.moverOf(hit.collider)
  if not m or m.data.class == 'lift_door' then return false end
  if m.used and sv.time - m.used < PAUSE then return true end
  m.used = sv.time
  local s = p.state
  server.turn(m.index, not m.open, big:awayFrom(m.index, s.x, s.y, s.z))
  return true
end

hook.Add('PlayerInitialSpawn', 'bigmap', function(p)
  local big = sv and sv.level.big
  if not big then return end
  for _, m in ipairs(big.movers) do
    if m.open or m.part > 0 then
      net.Start('mover')
      writeMover(m, m.part)
      net.Send(p)
    end
  end
end)

---------------------------------------------------------------------------
-- lifts
---------------------------------------------------------------------------
server.LIFT_GO, server.LIFT_HUM, server.LIFT_BELL, server.LIFT_FREE = 1, 2, 3, 4
local CLOSE, HUM, SWAP, OPEN, FREE = 1.2, 4.0, 6.0, 7.6, 9.1 -- seconds after the button
local CLEAR = 0.5 -- metres from the middle of the doors
local LARGEST = 1.9 -- metres: a larger prop stays behind
local rides, lastRide = {}, {}
server.rides = rides

local function tell(r, step)
  net.Start('lift')
  net.WriteUInt(r.from.index, 8)
  net.WriteUInt(r.to.index, 8)
  net.WriteUInt(step, 8)
  net.Broadcast()
end

local function rideOf(l) for _, r in ipairs(rides) do if r.from == l or r.to == l then return r end end end

-- to: a lift's number, 0 for where this one went last. Returns true, or false and what to tell them
function server.ride(p, to)
  local big, s = sv.level.big, p.state
  if not big or not s or s.dead then return false end
  local from = big:liftAt(s.x, s.y + 0.1, s.z)
  if not from then return false, 'You need to be in the lift to use it' end
  local target = to == 0 and lastRide[from] or big.lifts[to]
  if not target or target == from or (target.hidden and to ~= 0) or #from.doors ~= 2 or #target.doors ~= 2 then return false end
  if rideOf(from) then return false, 'This lift is on its way. Try again in a moment.' end
  if rideOf(target) then return false, target.name .. ' is on its way. Try again in a moment.' end
  local r = { from = from, to = target, began = sv.time, step = 0 }
  rides[#rides + 1] = r
  lastRide[from] = target
  tell(r, server.LIFT_GO)
  return true
end

net.Receive('lift', function(_, p)
  if not p or not p.ready then return end
  local to = net.ReadUInt(8)
  if p.liftAsked and sv.time - p.liftAsked < 0.2 then return end
  p.liftAsked = sv.time
  local ok, why = server.ride(p, to)
  if not ok and why then sv.notify(p, why, 'error') end
end)

-- a lift's doors rest open, so for them "open" means shut
local function doors(r, shut)
  for _, l in ipairs({ r.from, r.to }) do for _, i in ipairs(l.doors) do server.turn(i, shut, 1) end end
end

-- nobody gets shut in between: whoever stands in the doorway goes to the side they are nearer to
local function clearDoorway(big, l)
  local z = big.movers[l.doors[1]].z
  for _, p in pairs(sv.players) do
    local s = p.state
    if p.ready and s and math.abs(s.z - z) < CLEAR and math.abs(s.x - l.x) < 1.5 and math.abs(s.y - l.y) < 2 then
      s.z = z + (s.z > z and CLEAR or -CLEAR)
    end
  end
end

local function swap(big, a, b)
  local moves = {} -- first all of them, or some would go there and back
  for _, pair in ipairs({ { a, b }, { b, a } }) do
    local from, to = pair[1], pair[2]
    local dx, dy, dz = to.x - from.x, to.y - from.y, to.z - from.z
    for _, p in pairs(sv.players) do
      local s = p.state
      if p.ready and s and bigmap.inLift(from, s.x, s.y + 0.1, s.z) then
        moves[#moves + 1] = function()
          s.x, s.y, s.z = s.x + dx, s.y + dy, s.z + dz
        end
      end
    end
    for _, pr in ipairs(sv.props) do
      local x, y, z = pr.collider:getPosition()
      local fits = bigmap.inLift(from, x, y, z) and (pr.size or 1) <= LARGEST
      local by = pr.heldBy -- goes with who holds it, or is let go when it cannot
      local comes = by and by.state and bigmap.inLift(from, by.state.x, by.state.y + 0.1, by.state.z)
      if by and not comes then fits = false end
      for _, w in ipairs(pr.welds) do -- tied to something that stays
        local o = w.a == pr and w.b or w.a
        if not o then fits = false else fits = fits and bigmap.inLift(from, o.collider:getPosition()) end
      end
      if fits then
        moves[#moves + 1] = function()
          pr.collider:setPosition(x + dx, y + dy, z + dz)
          pr.collider:setAwake(true)
        end
      elseif comes then moves[#moves + 1] = function() sv.grab.stop(by) end
      end
    end
  end
  for _, go in ipairs(moves) do go() end
end

local function tickLifts(big)
  for i = #rides, 1, -1 do
    local r = rides[i]
    local t = sv.time - r.began
    if r.step == 1 or r.step == 2 then clearDoorway(big, r.from) clearDoorway(big, r.to) end
    if r.step == 0 and t >= CLOSE then doors(r, true)
    elseif r.step == 1 and t >= HUM then tell(r, server.LIFT_HUM)
    elseif r.step == 2 and t >= SWAP then
      swap(big, r.from, r.to)
      tell(r, server.LIFT_BELL)
    elseif r.step == 3 and t >= OPEN then doors(r, false)
    elseif r.step == 4 and t >= FREE then
      table.remove(rides, i)
      tell(r, server.LIFT_FREE)
    else goto continue end
    r.step = r.step + 1
    ::continue::
  end
end

---------------------------------------------------------------------------
hook.Add('Tick', 'bigmap', function(dt)
  local big = sv and sv.level.big
  if not big then return end
  sendPieces(dt)
  tickLifts(big)
  big:tick(dt)
end)

-- resetprops: the doors shut as well
hook.Add('PropsSpawned', 'bigmap', function()
  local big = sv and sv.level.big
  if not big then return end
  for _, m in ipairs(big.movers) do if m.open and m.data.class ~= 'lift_door' then server.turn(m.index, false) end end
end)

return server
