-- Tests of maps from a file (shared/mapfile.lua, shared/bigmap.lua, shared/pmove.lua).
--   bigmap       a small made-up map: reading, refusing damaged ones, stairs, ladder, pool, teleport, clip wall, doors
--   mapsend      a server sends its map to a client that lacks it
--   metastruct   the real one, all over it; skipped where maps/metastruct.mmap is not (it is never in git)
local ffi = require 'ffi'
local bit = require 'bit'
local json = require 'lib.json'
local mapfile = require 'shared.mapfile'
local level = require 'shared.level'
local pm = require 'shared.pmove'
local proto = require 'shared.proto'

local M = {}
local DT = 1 / 66

---------------------------------------------------------------------------
-- writing one
---------------------------------------------------------------------------
local function writer()
  local f = { blocks = {}, at = 0 }
  function f.put(ctype, values)
    local a = ffi.new(ctype .. '[?]', #values, values)
    local size = ffi.sizeof(a)
    local packed = mapfile.pack(a, size)
    f.blocks[#f.blocks + 1] = packed
    f.at = f.at + #packed
    return { f.at - #packed, #packed, size }
  end
  function f.write(path, head)
    local text = json.encode(head)
    local packed = mapfile.pack(text)
    local n = ffi.new('uint32_t[3]', mapfile.VERSION, #packed, #text)
    local out = assert(io.open(path, 'wb'))
    out:write('MMAP', ffi.string(n, 12), packed, table.concat(f.blocks))
    out:close()
  end
  return f
end

local function corners(sx, sy, sz)
  local p = {}
  for i = 0, 7 do
    p[#p + 1] = (bit.band(i, 1) * 2 - 1) * sx / 2
    p[#p + 1] = (bit.band(i, 2) - 1) * sy / 2
    p[#p + 1] = (bit.band(i, 4) / 2 - 1) * sz / 2
  end
  return p
end

-- change(head, f): what to break before it is written
local function small(path, change)
  local f = writer()
  local counts, points, use, clip, bodies = {}, {}, {}, {}, {}
  local function box(x, y, z, sx, sy, sz, isClip) -- from its lower corner
    counts[#counts + 1] = 8
    for _, v in ipairs(corners(sx, sy, sz)) do points[#points + 1] = v end
    for _, v in ipairs({ #counts - 1, 1, 0, 0, 0, 1, 0, 0, 0, 1, x + sx / 2, y + sy / 2, z + sz / 2 }) do use[#use + 1] = v end
    bodies[#bodies + 1], clip[#clip + 1] = 1, isClip and 1 or 0
  end
  for i = 1, 10 do box(5, 0, -i * 0.3, 2, i * 0.2, 0.3) end -- stairs up along -z
  box(5, 0, -8, 2, 2, 5) -- and what they lead to
  box(-1, 0, -7, 2, 4, 1) -- a wall with a ladder in front of it
  box(15, 0, -3, 0.5, 3, 6, true)
  local function sheet() return f.put('uint8_t', { 255, 255, 255, 255 }) end
  -- one triangle to look at
  local v = ffi.new('struct { float p[9]; uint16_t n[6]; }')
  v.p[3], v.p[8] = 1, 1
  for i = 0, 5 do v.n[i] = 32768 end
  local bytes = {}
  for i = 0, ffi.sizeof(v) - 1 do bytes[i + 1] = ffi.cast('uint8_t*', v)[i] end
  local glass = {}
  for i = 1, 24 do glass[i] = 128 end
  local surface = { format = 0, vertices = 3, indices = 3, box = { 0, 0, 0, 1, 0, 1 }, v = f.put('uint8_t', bytes), a = f.put('uint8_t', glass),
    i = f.put('uint16_t', { 0, 1, 2 }) }
  local cells = { 0, 1 }
  local air = {}
  for i = 1, 64 do air[i] = 200 end
  local head = {
    name = 'small', bottom = -30, light = 4,
    sheet = { w = 1, h = 1, data = sheet() },
    pieces = { { corner = surface }, { glass = surface, small = true } },
    views = { at = { -16, -16, -16 }, cell = 32, size = { 1, 1, 2 }, bytes = 1, which = f.put('int32_t', cells), sets = f.put('uint8_t', { 3 }),
      air = f.put('uint8_t', air) },
    shapes = { counts = f.put('int32_t', counts), points = f.put('double', points) },
    bodies = { counts = bodies, clip = clip, use = f.put('double', use) },
    ground = { f.put('double', { -30, 0, -30, -30, 0, 30, 30, 0, 30, -30, 0, -30, 30, 0, 30, 30, 0, -30 }) },
    movers = {
      { x = { 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 1, 6 }, class = 'func_door', name = 'pair', seconds = 0.5, move = { 0, 2, 0 }, hulls = { f.put('double', corners(2, 2, 0.1)) } },
      { x = { 1, 0, 0, 0, 1, 0, 0, 0, 1, 2, 1, 6 }, class = 'func_door', name = 'pair', seconds = 0.5, move = { 0, 2, 0 }, hulls = { f.put('double', corners(2, 2, 0.1)) } },
      { x = { 0, 0, -1, 0, 1, 0, 1, 0, 0, -20, 1, 0 }, class = 'prop_door_rotating', name = 'x', seconds = 0.5, axis = { 0, 1, 0 }, degrees = 90, swing = true,
        hulls = { (function()
          local p = corners(1, 2, 0.05)
          for i = 1, #p, 3 do p[i] = p[i] + 0.5 end -- hinged at its side
          return f.put('double', p)
        end)() } },
    },
    water = { { box = { -12, 0, -2, 4, 3, 4 } }, { box = { -12, 3, -2, 4, 1, 4 }, planes = { 1, 0, 0, -9 } } },
    ladders = { { -0.5, 0, -6, 1, 4, 0.1 } },
    zones = {},
    teleports = { { to = { 1, 0, 0, 0, 1, 0, 0, 0, 1, -15, 0.1, 15 }, parts = { { box = { 10, 0, 10, 1, 2, 1 } } } } },
    spawns = { { 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0 } },
  }
  if change then change(head, f) end
  f.write(path, head)
end

---------------------------------------------------------------------------
-- walking
---------------------------------------------------------------------------
local function state(x, y, z) return { x = x, y = y, z = z, vx = 0, vy = 0, vz = 0, onground = false } end
local function walk(world, s, ticks, cmd, each)
  cmd.buttons, cmd.yaw, cmd.pitch, cmd.forward, cmd.side = cmd.buttons or 0, cmd.yaw or 0, cmd.pitch or 0, cmd.forward or 0, cmd.side or 0
  for i = 1, ticks do
    pm.move(world, s, cmd, DT)
    if each and each(i) then break end
  end
  return s
end

local function near(a, b, slack, what) assert(math.abs(a - b) <= slack, string.format('%s: %.3f, not %.3f', what, a, b)) end

function M.bigmap()
  if not mapfile.zstd() then print('bigmap skipped (no zstd library here)') return end
  local path = os.tmpname()
  small(path)
  local info = level.load('small', path)
  local big, world = info.big, info.world
  assert(#big.movers == 3 and #pm.pools == 2 and #pm.ladders == 1 and #pm.gates == 1 and info.bottom == -30, 'what is in it')
  near(info.spawns[1][2], 0.05, 1e-6, 'spawn')

  local s = walk(world, state(6, 0.05, 1), 100, { forward = 1 })
  assert(s.y > 1.95 and s.z < -3, 'stairs: ' .. s.y)
  s = state(0, 0.05, -5.3)
  walk(world, s, 200, { forward = 1 }, function() return s.z < -6.2 end)
  assert(s.y > 3.9 and s.z < -6, 'ladder up: ' .. s.y)
  s = walk(world, state(0, 2, -5.6), 20, { forward = 1, pitch = -1 })
  assert(s.y < 1.5, 'ladder down')
  s = walk(world, state(0, 2, -5.6), 20, {})
  near(s.y, 2, 0.01, 'one holds on to a ladder')

  near(pm.surface(-8.5, 1, 0, 1.8), 3, 0, 'the lower pool alone')
  near(pm.surface(-11.5, 1, 0, 1.8), 4, 0, 'pools on each other')
  assert(not pm.surface(-20, 1, 0, 1.8) and not pm.surface(-10, 4.5, 0, 1), 'dry')
  s = walk(world, state(-11.5, 0.05, 0), 60, { buttons = proto.IN_JUMP })
  assert(s.y > 1, 'swims up')

  s = walk(world, state(10.5, 0.05, 13), 200, { forward = 1 }, function() return false end)
  assert(s.x < -14, 'teleport')
  s = state(10.5, 0.05, 11.5)
  local warped = 0
  walk(world, s, 60, { forward = 1 }, function() if s.warped then warped = warped + 1 end end)
  assert(warped == 1, 'warped once: ' .. warped)

  s = walk(world, state(13, 0.05, 0), 200, { side = 1 })
  near(s.x, 14.7, 0.05, 'a clip wall stops people')
  assert(not world:raycast(13, 1, 0, 17, 1, 0, 'world prop'), 'but no shots')
  local ball = world:newSphereCollider(13, 1, 0, 0.3)
  ball:setTag('prop')
  ball:setLinearVelocity(15, 0, 0)
  for _ = 1, 30 do world:update(DT) end
  assert(ball:getPosition() > 16, 'nor props')
  ball:destroy()

  s = walk(world, state(0, 0.05, 8), 100, { forward = 1 })
  near(s.z, 6.35, 0.05, 'a shut door')
  assert(#big:leaves(1) == 2 and #big:leaves(3) == 1, 'leaves')
  for _, i in ipairs(big:leaves(1)) do big:setOpen(i, true) end
  for _ = 1, 40 do big:tick(DT) end
  assert(big.movers[2].part == 1 and not next(big.moving), 'it opens')
  s = walk(world, state(0, 0.05, 8), 60, { forward = 1 })
  assert(s.z < 5, 'an open door')
  local c = world:raycast(0, 3, 8, 0, 3, 4, 'world prop')
  assert(require('shared.bigmap').moverOf(c) == big.movers[1], 'found by a ray where it is now')
  local x, _, z = big:middle(big.movers[3])
  near(x, -20, 1e-6, 'hinge x') near(z, -0.5, 1e-6, 'hinge z')
  local a, b = big:awayFrom(3, -19, 0, -0.5), big:awayFrom(3, -21, 0, -0.5)
  assert(a == -b, 'a hinged door opens away from people')
  big:setOpen(3, true, a, 1)
  c = world:raycast(-20 - 0.5, 3, 0, -20 - 0.5, 0.5, 0, 'world')
  assert(c == big.movers[3].body, 'to the side away from who stands at +x')

  -- the parts of it that come over the network
  local whole = assert(io.open(path, 'rb')):read('*a')
  local sum, size = mapfile.sha256(path)
  assert(size == #whole and sum == require('lib.sha256').hex(whole), 'its hash')
  world:destroy()
  big.file:close()

  -- damaged ones are refused, not loaded and not a crash
  local function refused(what, change)
    small(path, change)
    local f = mapfile.open(path)
    assert(f, what .. ': opens')
    local why = f:check()
    f:close()
    assert(why, what .. ' was let through')
  end
  local function bad(what, text)
    local f = assert(io.open(path, 'wb'))
    f:write(text) f:close()
    assert(not mapfile.open(path), what .. ' was opened')
  end
  bad('an empty file', '')
  bad('a cut head', whole:sub(1, 60))
  bad('another format', 'MMAP\2' .. whole:sub(6))
  bad('noise', 'MMAP' .. whole:sub(5, 20):rep(20))
  do
    local f = assert(io.open(path, 'wb'))
    f:write(whole:sub(1, #whole - 40)) f:close()
    local m = mapfile.open(path)
    assert(m and m:check(), 'a cut file was let through')
    m:close()
  end
  refused('no spawns', function(h) h.spawns = {} end)
  refused('a wrong shape number', function(h, f)
    h.bodies = { counts = { 1 }, clip = { 0 }, use = f.put('double', { 99, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0 }) }
  end)
  refused('a bent body', function(h, f)
    h.bodies = { counts = { 1 }, clip = { 0 }, use = f.put('double', { 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0 }) }
  end)
  refused('ground that is no number', function(h, f) h.ground = { f.put('double', { 0 / 0, 0, 0, 1, 0, 0, 0, 0, 1 }) } end)
  refused('an index too far', function(h, f) h.pieces[1].corner.i = f.put('uint16_t', { 0, 1, 3 }) end)
  refused('a block outside', function(h) h.sheet.data[1] = 1e9 end)
  refused('a block of a wrong size', function(h) h.sheet.data[3] = 8 end)
  refused('a set that is not there', function(h, f) h.views.which = f.put('int32_t', { 0, 2 }) end)
  refused('too few cells', function(h) h.views.size = { 1, 2, 2 } end)
  refused('a door without a way', function(h) h.movers[1].move = nil end)
  refused('a volume without a box', function(h) h.water[1] = {} end)
  refused('a door that brings a box', function(h) h.movers[1].box = 'x' end)
  refused('a door of a lift', function(h) h.movers[1].class = 'lift_door' end)
  refused('text for a number', function(h) h.light = 'x' end)
  os.remove(path)
  os.remove(path .. '.json')
  assert(not mapfile.find('../maps/metastruct') and not mapfile.nameOk('A') and not mapfile.nameOk(''), 'names')
  assert(not pcall(level.load, 'no_such_map'), 'a map that is not there')
  level.load()
  assert(#pm.pools == 0 and #pm.gates == 0 and pm.water and pm.FILTER == 'world prop', 'nothing is left of it')
  print('bigmap ok')
end

---------------------------------------------------------------------------
-- a server that has the map and a client that lacks it, without a network in between
---------------------------------------------------------------------------
function M.mapsend()
  if not mapfile.zstd() then print('mapsend skipped (no zstd library here)') return end
  local folder = lovr.filesystem.getSaveDirectory() .. '/maps/'
  lovr.filesystem.createDirectory('maps')
  lovr.filesystem.createDirectory(mapfile.DOWNLOADS)
  local name = 'test_sent_map'
  local path, got = folder .. name .. '.mmap', lovr.filesystem.getSaveDirectory() .. '/' .. mapfile.DOWNLOADS .. '/' .. name .. '.mmap'
  for _, f in ipairs({ got, got .. '.json' }) do os.remove(f) end
  small(path)
  local f = assert(io.open(path, 'ab')) -- longer than a few pieces; the reader does not mind what comes after the blocks
  local junk = {}
  for i = 1, 200000 do junk[i] = string.char(math.random(0, 255)) end
  f:write(table.concat(junk))
  f:close()
  f = assert(io.open(path .. '.json', 'wb'))
  f:write('{"title":"sent","author":"nobody","license":"CC0"}')
  f:close()

  local oldServer = SERVER
  SERVER = true
  local server = require 'server.bigmap'
  SERVER = oldServer
  local fetch = require 'client.mapfetch'
  local toClient, said = {}, {}
  local p = { name = 'x', peer = { disconnect_later = function() end } }
  local sv = { time = 0, players = { p }, level = { name = name, path = path, big = { tick = function() end } },
    send = function(_, data) toClient[#toClient + 1] = data end, msgPrint = function(_, text) said[#said + 1] = text end }
  local loaded, joined
  local cl = { state = 'connecting', loadLevel = function(n, where) loaded = { n, where } end }
  function cl.send(data)
    local r = proto.reader(data)
    assert(r:u8() == proto.C_MAP)
    if server.receive(p, r) then joined = true end
  end
  function cl.disconnect() fetch.reset() cl.state = 'disconnected' end
  fetch.init(cl)
  server.init(sv)

  -- plays the packets until nothing more happens; change(data): what arrives instead
  local function play(change)
    cl.state, cl.problem, loaded, joined = 'connecting', nil, nil, nil
    p.mapWait, p.hasMap, p.refused, toClient = nil, nil, nil, {}
    assert(server.hold(p, true), 'the client has to show first that it has the map')
    for _ = 1, 400 do
      for _, data in ipairs(toClient) do
        data = change and change(data) or data
        local r = proto.reader(data)
        local t = r:u8()
        if cl.state == 'connecting' then
          if t == proto.S_MAPINFO then fetch.info(r) elseif t == proto.S_MAPDATA then fetch.data(r) end
        end
      end
      toClient = {}
      sv.time = sv.time + DT
      hook.Run('Tick', DT)
    end
  end

  -- asking for nothing that exists does not keep the place
  assert(server.hold(p, true) and server.patient(p), 'time to answer')
  local till = p.mapWait.till
  for _ = 1, 100 do server.receive(p, proto.reader(proto.writer(8):u8(1):u32(1e6):tostring())) end
  assert(p.mapWait.till == till, 'no more time for nothing')
  p.mapWait, toClient = nil, {}
  assert(server.hold(p, false) and p.refused and said[1]:find(name, 1, true), 'an old client is told')
  -- the server's folder is the client's as well: found there, not sent
  play()
  assert(joined and loaded and loaded[2] == path, 'found on the disk: ' .. tostring(cl.problem))
  local hidden = mapfile.findAll
  mapfile.findAll = function() return {} end
  play()
  assert(joined and loaded and loaded[2] == got, 'sent: ' .. tostring(cl.problem))
  assert(mapfile.sha256(got) == mapfile.sha256(path), 'the same file')
  assert(io.open(got .. '.json')):close()
  -- a byte that changed on the way
  os.remove(got)
  play(function(data)
    if data:byte(1) == proto.S_MAPDATA then return data:sub(1, 50) .. string.char((data:byte(51) + 1) % 256) .. data:sub(52) end
  end)
  assert(not joined and cl.problem and cl.problem:find('whole', 1, true) and not io.open(got), 'a damaged one is not kept')
  -- one that is too large to be fetched without being asked for
  local size = proto.writer(4):u32(300 * 1024 * 1024):tostring()
  play(function(data)
    if data:byte(1) == proto.S_MAPINFO then return data:sub(1, 3 + #name) .. size .. data:sub(8 + #name) end
    assert(data:byte(1) ~= proto.S_MAPDATA, 'nothing was asked for')
  end)
  assert(not joined and cl.problem and cl.problem:find('too large', 1, true) and cl.problem:find(name .. '.mmap', 1, true), 'too large: ' .. tostring(cl.problem))
  con.get('sv_allowdownload'):set(0)
  play()
  assert(not joined and cl.problem and cl.problem:find(name .. '.mmap', 1, true), 'told what is missing')
  con.get('sv_allowdownload'):set(1)
  mapfile.findAll = hidden

  sv.level, sv.players = {}, {} -- the hooks do nothing any more
  for _, file in ipairs({ path, path .. '.json', got, got .. '.json' }) do os.remove(file) end
  print('mapsend ok')
end

---------------------------------------------------------------------------
-- the real one
---------------------------------------------------------------------------
function M.metastruct()
  if not mapfile.zstd() or not mapfile.find('metastruct') then print('metastruct skipped (no maps/metastruct.mmap here)') return end
  local t0, before = lovr.timer.getTime(), collectgarbage('count')
  local info = level.load('metastruct')
  local world, big = info.world, info.big
  print(string.format('  loaded in %.2f s: %d colliders, %d movers, %d lifts, %d pools, %d ladders, %d teleports, Lua memory +%.0f MB',
    lovr.timer.getTime() - t0, world:getColliderCount(), #big.movers, #big.lifts, #pm.pools, #pm.ladders, #pm.gates,
    (collectgarbage('count') - before) / 1024))
  local ALL = 'world prop'
  -- a place where one can stand near there
  local function floorAt(x, y, z, down)
    local c, _, _, hy, _, _, ny = world:raycast(x, y, z, x, y - (down or 16), z, ALL)
    if not c or math.abs(ny) < 0.75 then return end
    local s = state(x, hy + 0.05, z)
    pm.move(world, s, { buttons = 0, yaw = 0, pitch = 0, forward = 0, side = 0 }, DT)
    if (s.x - x) ^ 2 + (s.z - z) ^ 2 > 0.01 or not s.onground or math.abs(s.y - hy) > 0.1 then return end
    return x, s.y, z
  end
  -- inside: something above, below and on every side
  local function inside(x, y, z)
    if not world:raycast(x, y + 1, z, x, y + 900, z, ALL) or not world:raycast(x, y + 1, z, x, y - 900, z, ALL) then return false end
    for k = 0, 7 do
      local a = k * math.pi / 4
      if not world:raycast(x, y + 1, z, x + math.cos(a) * 900, y + 1, z + math.sin(a) * 900, ALL) then return false end
    end
    return true
  end
  for _, s in ipairs(info.spawns) do assert(floorAt(s[1], s[2] + 1, s[3]), 'a spawn') end

  -- people all over the map walk about for 5 s
  local v = big.file.head.views
  local which = big.file:block(v.which, 'int32_t')
  local rng = lovr.math.newRandomGenerator(11)
  local places = {}
  for _ = 1, 100000 do
    if #places >= 120 then break end
    local i, j, k = rng:random(0, v.size[1] - 1), rng:random(0, v.size[2] - 1), rng:random(0, v.size[3] - 1)
    if which[(i * v.size[2] + j) * v.size[3] + k] ~= 0 then
      local x, y, z = floorAt(v.at[1] + (i + rng:random()) * v.cell, v.at[2] + (j + rng:random()) * v.cell, v.at[3] + (k + rng:random()) * v.cell)
      if x and inside(x, y, z) then places[#places + 1] = { x, y, z } end
    end
  end
  assert(#places == 120, 'places to stand: ' .. #places)
  local fell, moved, moves, t = 0, 0, 0, lovr.timer.getTime()
  for i, p in ipairs(places) do
    local s = state(p[1], p[2], p[3])
    local through = false
    for n = 0, 329 do
      local ox, oy, oz = s.x, s.y + 0.9, s.z
      pm.move(world, s, { buttons = i % 2 == 0 and proto.IN_SPEED or 0, yaw = i + math.floor(n / 110) * 2, pitch = 0, forward = 1, side = 0 }, DT)
      moves = moves + 1
      if not s.warped and n % 3 == 0 and world:raycast(ox, oy, oz, s.x, s.y + 0.9, s.z, 'world') then through = true end
    end
    if (s.x - p[1]) ^ 2 + (s.y - p[2]) ^ 2 + (s.z - p[3]) ^ 2 > 1 then moved = moved + 1 end
    if through or s.y < info.bottom or not world:raycast(s.x, s.y + 1, s.z, s.x, s.y - 900, s.z, ALL) then
      fell = fell + 1
      print(string.format('  out of the map from %.1f %.1f %.1f, now %.1f %.1f %.1f', p[1], p[2], p[3], s.x, s.y, s.z))
    end
  end
  print(string.format('  120 walks: %d fell out, %d got somewhere, %.0f us a move', fell, moved, (lovr.timer.getTime() - t) / moves * 1e6))
  assert(fell == 0, 'people fell out of the map')
  assert(moved > 100, 'most get somewhere: ' .. moved)

  local climbed = 0
  for _, b in ipairs(pm.ladders) do
    local best = 0
    for k = 0, 3 do -- the map does not say from which side
      local yaw = k * math.pi / 2
      local fx, fz = pm.forward(yaw)
      local cx, cz = (b.x + b.X) / 2, (b.z + b.Z) / 2
      local out = (math.abs(fx) * (b.X - b.x) + math.abs(fz) * (b.Z - b.z)) / 2 + 0.34
      local x, y, z = floorAt(cx - fx * out, b.y + 1, cz - fz * out, 3)
      if x then
        local s = walk(world, state(x, y, z), 132, { forward = 1, yaw = yaw, pitch = 0.3 })
        best = math.max(best, s.y - y)
      end
    end
    if best > math.min(1.5, (b.Y - b.y) * 0.6) then climbed = climbed + 1 end
  end
  print(string.format('  %d of %d ladders climbed', climbed, #pm.ladders))
  assert(climbed >= #pm.ladders * 0.6, 'ladders')

  local swam = 0
  for _, p in ipairs(pm.pools) do
    local x, z = (p.x + p.X) / 2, (p.z + p.Z) / 2
    if p.Y - p.y > 2.5 and p:has(x, (p.y + p.Y) / 2, z) then
      local s = state(x, p.Y - 2.2, z)
      local top = pm.surface(x, s.y, z, 1.8)
      assert(top and top >= p.Y and not pm.surface(x, top + 0.05, z, 0), 'a surface')
      if top == p.Y then
        walk(world, s, 40, { buttons = proto.IN_JUMP })
        if s.y > p.Y - 1.9 then swam = swam + 1 end
      end
    end
  end
  print(string.format('  swam up in %d pools', swam))
  assert(swam > 2, 'pools')

  for i, g in ipairs(pm.gates) do
    local p = g.volume
    local s = state((p.x + p.X) / 2, (p.y + p.Y) / 2 - 0.9, (p.z + p.Z) / 2)
    walk(world, s, 1, {})
    assert(math.abs(s.x - g.x) + math.abs(s.y - g.y) + math.abs(s.z - g.z) < 1, 'teleport ' .. i)
    walk(world, s, 60, {})
    assert(s.onground and math.abs(s.x - g.x) + math.abs(s.z - g.z) < 3, 'stays where it leads ' .. i)
  end

  -- doors: shut they stop a ray, open they are elsewhere, and shut again they are where they were
  local works = 0
  for i, m in ipairs(big.movers) do
    big:setOpen(i, true)
    for _ = 1, 5 do big:tick(m.data.seconds / 4) end
    assert(m.part == 1, 'a door that never opens')
    if math.abs(m.px - m.x) + math.abs(m.py - m.y) + math.abs(m.pz - m.z) > 0.01 or math.abs(m.rx - m.qx) + math.abs(m.ry - m.qy) + math.abs(m.rz - m.qz) > 0.01 then works = works + 1 end
    big:setOpen(i, false, 1, 0)
    near(m.px, m.x, 1e-9, 'shut') near(m.ry, m.qy, 1e-9, 'shut')
  end
  print(string.format('  %d of %d doors move', works, #big.movers))
  assert(works >= #big.movers * 0.95, 'doors')

  -- the stairs up from the build area: open steps of 20 cm. From a stand and slowly, too
  for _, w in ipairs { { 0, 1, 0 }, { 0.4, 1, 0 }, { -0.8, 1, 0.5 }, { 0, 0.3, 0 }, { 0.4, 0.3, 0 }, { 0, 1, -2 } } do
    local s = state(-120.4636 + w[1], -347.7, -71.878 + math.min(w[3], 0))
    for _ = 1, 700 do pm.move(world, s, { buttons = 0, yaw = math.pi + math.max(w[3], 0), pitch = 0, forward = w[2], side = 0 }, DT) end
    assert(s.y > -347.7 + (w[2] == 1 and 9 or 2), string.format('the stairs %s %s %s: only %.2f m up', w[1], w[2], w[3], s.y + 347.7))
  end

  assert(#big.lifts >= 15, 'lifts')
  local a = big.lifts[1]
  for _, l in ipairs(big.lifts) do
    assert(#l.doors == 2, 'a lift without doors: ' .. l.place)
    local _, y = floorAt(l.x + 0.6, l.y, l.z + 0.4, 4)
    local _, y1 = floorAt(a.x + 0.6, a.y, a.z + 0.4, 4)
    assert(y and y1 and math.abs((y - l.y) - (y1 - a.y)) < 0.02, 'the floor of the lift ' .. l.place)
    -- the walls, the back and the ceiling are where the pattern counts from the lift's middle, else it jumps in a ride
    for _, d in ipairs { { 1, 0, 0, 1 }, { -1, 0, 0, 1 }, { 0, 0, -1, 3 }, { 0, 1, 0, 2 } } do
      for _, up in ipairs { -0.9, 0.6 } do
        local x, y2, z = l.x + 0.9 * math.abs(d[3]), l.y + up, l.z
        local c, _, hx, hy, hz = world:raycast(x, y2, z, x + d[1] * 5, y2 + d[2] * 5, z + d[3] * 5, 'world')
        local far = c and math.abs(d[4] == 1 and hx - l.x or d[4] == 2 and hy - l.y or hz - l.z)
        assert(far and far < l.size[d[4]] / 2 + require('shared.bigmap').LIFT_MORE[d[4]], 'a wall outside the pattern of the lift ' .. l.place .. ' ' .. d[4] .. ' ' .. tostring(far))
      end
    end
  end
  world:destroy()
  big.file:close()
  level.load()
  print('metastruct ok')
end

return M
