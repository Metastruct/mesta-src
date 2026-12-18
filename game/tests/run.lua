-- Headless self tests:  lovr game --test all|buf|json|assets|level|move|net|socket
local tests = {}

function tests.level()
  local level = require 'shared.level'
  local t0 = lovr.timer.getTime()
  local info = level.load()
  print(string.format('level loaded in %.2fs, trees=%d, colliders=%d', lovr.timer.getTime() - t0, #info.trees, info.world:getColliderCount()))
  local data = info.data
  local transforms = level.nodeWorldTransforms(data)
  for node = 1, data:getNodeCount() do
    local mesh = data:getNodeMesh(node)
    if mesh then
      local v = data:getTriangles(mesh, level.rootTransform(info.def):mul(transforms[node]))
      local mn, mx = { 1e9, 1e9, 1e9 }, { -1e9, -1e9, -1e9 }
      for i = 1, #v, 3 do
        for k = 1, 3 do mn[k] = math.min(mn[k], v[i + k - 1]) mx[k] = math.max(mx[k], v[i + k - 1]) end
      end
      print(string.format('  node %-20s tris=%6d  min=(%.1f %.1f %.1f) max=(%.1f %.1f %.1f)', data:getNodeName(node), #v / 9,
        mn[1], mn[2], mn[3], mx[1], mx[2], mx[3]))
    end
  end
  for i, s in ipairs(info.spawns) do print('  spawn', i, s[1], s[2], s[3]) end
  for _, p in ipairs({ { 0, 0 }, { 50, 0 }, { 0, 50 }, { -100, 30 } }) do
    print('  ground at', p[1], p[2], level.groundAt(info.world, p[1], p[2]))
  end
  return info
end

function tests.move()
  local level = require 'shared.level'
  local pm = require 'shared.pmove'
  local proto = require 'shared.proto'
  local info = level.load()
  local sp = info.spawns[1]
  local s = { x = sp[1], y = sp[2] + 1, z = sp[3], vx = 0, vy = 0, vz = 0 }
  local dt = 1 / 66
  local cmd = { buttons = 0, yaw = 0, pitch = 0, forward = 0, side = 0 }
  local t0 = lovr.timer.getTime()
  for i = 1, 66 do pm.move(info.world, s, cmd, dt) end
  print(string.format('fell to y=%.3f onground=%s (spawn ground %.3f)', s.y, tostring(s.onground), sp[2]))
  cmd.forward = 1
  for i = 1, 66 * 3 do pm.move(info.world, s, cmd, dt) end
  print(string.format('walked 3s: pos=(%.2f %.2f %.2f) speed=%.2f onground=%s', s.x, s.y, s.z, math.sqrt(s.vx ^ 2 + s.vz ^ 2), tostring(s.onground)))
  cmd.buttons = proto.IN_JUMP
  local maxy, y0 = s.y, s.y
  for i = 1, 66 do pm.move(info.world, s, cmd, dt) maxy = math.max(maxy, s.y) cmd.buttons = 0 end
  print(string.format('jump height %.2f, landed onground=%s', maxy - y0, tostring(s.onground)))
  local n = 66 * 20
  local t1 = lovr.timer.getTime()
  cmd.forward, cmd.side = 1, 0.5
  for i = 1, n do cmd.yaw = i * 0.01 pm.move(info.world, s, cmd, dt) end
  print(string.format('%d moves in %.1fms (%.1fus/move), final (%.1f %.1f %.1f)', n, (lovr.timer.getTime() - t1) * 1000, (lovr.timer.getTime() - t1) / n * 1e6, s.x, s.y, s.z))
end

function tests.buf()
  local buf = require 'lib.buf'
  local w = buf.writer(4)
  w:u8(200):i8(-5):u16(60000):i16(-30000):u32(4000000000):f32(1.5):str('hello'):angle(math.pi)
  local r = buf.reader(w:tostring())
  local a = { r:u8(), r:i8(), r:u16(), r:i16(), r:u32(), r:f32(), r:str(), r:angle() }
  print('buf roundtrip', unpack(a))
  assert(a[1] == 200 and a[2] == -5 and a[3] == 60000 and a[4] == -30000 and a[5] == 4000000000 and a[6] == 1.5 and a[7] == 'hello')
end

function tests.json()
  local json = require 'lib.json'
  local v = json.decode('{"a": [1, 2.5, -3e2, true, false, null], "s": "x\\"\\u00e4\\ud83d\\ude00\\n", "o": {}}')
  assert(v.a[1] == 1 and v.a[2] == 2.5 and v.a[3] == -300 and v.a[4] == true and v.a[5] == false and v.a[6] == json.null)
  assert(v.s == 'x"\195\164\240\159\152\128\n', 'string escapes')
  local again = json.decode(json.encode(v, '  '))
  assert(again.s == v.s and again.a[3] == -300 and next(again.o) == nil, 'roundtrip')
  for _, bad in ipairs({ '{', '[1,]', '{"a" 1}', '"abc', '1 2', '{"a":tru}' }) do
    assert(not pcall(json.decode, bad), 'should fail: ' .. bad)
  end
  assert(json.decode('"a\127b"') == 'a\127b', 'DEL is an ordinary character')
  assert(not pcall(json.decode, '"a\1b"'), 'raw control characters are rejected')
  print('json ok')
end

-- every file under assets/ must have credits metadata (see lib/credits.lua)
function tests.assets()
  local credits = require 'lib.credits'
  local entries, problems = credits.scanAll()
  for _, line in ipairs(credits.lines(entries)) do print('  ' .. line) end
  for _, p in ipairs(problems) do print('  PROBLEM ' .. p) end
  print(string.format('assets: %d files credited, %d problems', #entries, #problems))
  assert(#problems == 0, 'asset credits incomplete')
  -- broken metadata must be reported, not crash the scan or the listing
  local dir = 'credits_probe'
  lovr.filesystem.createDirectory(dir .. '/sub')
  lovr.filesystem.write(dir .. '/a.bin', 'x')
  lovr.filesystem.write(dir .. '/a.bin.json', '{"title": "t", "license": "l", "source_url": "u", "submitted_by": null}')
  lovr.filesystem.write(dir .. '/sub/b.bin', 'x')
  lovr.filesystem.write(dir .. '/credits.json', '{"title": "t", "author": "a", "license": "l", "source_url": "u", "files": [{"n": 1}, "sub/b.bin"]}')
  local e2, p2 = credits.scan(dir)
  credits.lines(e2)
  local text = table.concat(p2, '\n')
  assert(text:find('missing "author"') and text:find('must be strings') and text:find('own folder') and text:find('sub/b.bin: no credits'), text)
  for _, f in ipairs({ 'sub/b.bin', 'sub', 'a.bin', 'a.bin.json', 'credits.json' }) do lovr.filesystem.remove(dir .. '/' .. f) end
  lovr.filesystem.remove(dir)
  assert(#entries > 0, 'no assets found')
end

-- net library round trip through a fake transport (server realm writes, then reads its own message)
function tests.net()
  local net = require 'shared.net'
  local oldServer = SERVER
  SERVER = true
  net.Reset()
  local sent
  local me = { id = 3, name = 'tester', ready = true }
  net.transport = { header = 0, send = function(list, data) sent = data end, all = function() return { me } end,
    player = function(id) return id == 3 and me or nil end, playerId = function(p) return p.id end }
  util.AddNetworkString('Test_Msg')
  assert(util.NetworkStringToID('test_msg') == 1)
  net.Start('test_msg')
  net.WriteString('hello\0world')
  net.WriteUInt(300, 9) net.WriteInt(-5, 8) net.WriteInt(-70000, 32) net.WriteBool(true)
  net.WriteFloat(1.5) net.WriteDouble(math.pi) net.WriteVector({ 1, 2, 3 }) net.WriteColor(Color(1, 2, 3, 4))
  net.WritePlayer(me) net.WriteData('\1\2\3')
  net.WriteTable({ a = 1, b = { 'x', true }, [5] = 'five' })
  net.Send(me)
  local got
  net.ReceiveSafe('TEST_MSG', function(len, ply)
    got = { net.ReadString(), net.ReadUInt(9), net.ReadInt(8), net.ReadInt(32), net.ReadBool(), net.ReadFloat(),
      net.ReadDouble(), net.ReadVector(), net.ReadColor(), net.ReadPlayer(), net.ReadData(), net.ReadTable(), ply, len }
  end)
  net.Incoming(sent:sub(2), me)
  assert(got, 'receiver not called')
  assert(got[1] == 'hello\0world' and got[2] == 300 and got[3] == -5 and got[4] == -70000 and got[5] == true, 'scalars')
  assert(got[6] == 1.5 and got[7] == math.pi and got[8][3] == 3 and got[9].a == 4 and got[10] == me, 'values')
  assert(got[11] == '\1\2\3' and got[12].a == 1 and got[12].b[2] == true and got[12][5] == 'five', 'data/table')
  assert(got[13] == me and got[14] > 0, 'sender/len')
  -- safe receiver that leaves data unread is removed
  local quiet = ErrorNoHalt
  local errs = 0
  ErrorNoHalt = function() errs = errs + 1 end
  net.Start('test_msg') net.WriteString('a') net.WriteString('b') net.Send(me)
  net.ReceiveSafe('test_msg', function() net.ReadString() end)
  net.Incoming(sent:sub(2), me)
  assert(errs == 1 and net.Receivers.test_msg == nil, 'unread data should remove the safe receiver')
  -- unknown id and truncated data never throw
  net.Incoming('\255\255', me)
  net.Receive('test_msg', function() net.ReadString() net.ReadString() end)
  net.Incoming(sent:sub(2, 6), me)
  assert(errs == 2, 'underrun should be reported')
  ErrorNoHalt = quiet
  local ok = pcall(net.Start, 'not_registered')
  assert(not ok, 'unregistered names must error')
  net.Reset()
  SERVER = oldServer
  print('net ok')
end

-- TCP and UDP over loopback with lib/socket.lua (luajitsocket)
function tests.socket()
  local socket = require 'socket'
  local server = assert(socket.bind('127.0.0.1', 0))
  local _, port = server:getsockname()
  assert(type(port) == 'number' and port > 0, 'no port: ' .. tostring(port))
  server:settimeout(0)
  local none, err = server:accept()
  assert(not none and err == 'timeout', 'non-blocking accept should time out, got ' .. tostring(err))

  local client = socket.tcp()
  client:settimeout(2)
  assert(client:connect('127.0.0.1', port))
  server:settimeout(2)
  local peer = assert(server:accept())
  peer:settimeout(2)

  assert(client:send('hello\r\nwor') == 10)
  assert(client:send('ld\n12345'))
  assert(peer:receive('*l') == 'hello')
  assert(peer:receive('*l') == 'world')
  assert(peer:receive(3) == '123')
  peer:settimeout(0)
  local line, rerr, partial = peer:receive('*l')
  assert(not line and rerr == 'timeout' and partial == '45', 'partial line: ' .. tostring(rerr) .. ' ' .. tostring(partial))

  -- select sees the readable peer
  client:send('x')
  local readable = socket.select({ peer }, nil, 1)
  assert(readable[peer], 'select should report the peer readable')
  assert(peer:receive(1) == 'x')

  -- big payload in both directions, then '*a' until the client closes
  local big = string.rep('0123456789', 50000)
  peer:settimeout(2)
  assert(client:send(big) == #big)
  assert(peer:receive(#big) == big)
  client:send('tail')
  client:close()
  assert(peer:receive('*a') == 'tail')
  local closed, cerr = peer:receive('*l')
  assert(not closed and cerr == 'closed', 'expected closed, got ' .. tostring(cerr))
  peer:close()
  server:close()

  -- UDP
  local a, b = socket.udp(), socket.udp()
  assert(a:setsockname('127.0.0.1', 0))
  assert(b:setsockname('127.0.0.1', 0))
  local _, bport = b:getsockname()
  b:settimeout(2)
  assert(a:sendto('ping', '127.0.0.1', bport))
  local data, ip = b:receivefrom()
  assert(data == 'ping' and ip == '127.0.0.1', 'udp got ' .. tostring(data) .. ' from ' .. tostring(ip))
  a:close() b:close()

  -- connecting to a closed port fails instead of hanging
  local refused = socket.tcp()
  refused:settimeout(1)
  local ok = refused:connect('127.0.0.1', port)
  assert(not ok, 'connect to a closed port should fail')
  refused:close()
  print('socket ok')
end

return function(which)
  local ok, err = xpcall(function()
    if which == 'all' then
      tests.buf()
      tests.json()
      tests.assets()
      tests.level()
      tests.move()
      tests.net()
      tests.socket()
    else
      assert(tests[which], 'no test ' .. which)()
    end
  end, debug.traceback)
  if not ok then print('TEST FAILED: ' .. err) end
  lovr.event.quit(ok and 0 or 1)
end
