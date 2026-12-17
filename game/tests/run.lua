-- Headless self tests:  lovr game --test all|buf|json|assets|level|move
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
  local entries, problems = credits.scan('assets')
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

return function(which)
  local ok, err = xpcall(function()
    if which == 'all' then
      tests.buf()
      tests.json()
      tests.assets()
      tests.level()
      tests.move()
    else
      assert(tests[which], 'no test ' .. which)()
    end
  end, debug.traceback)
  if not ok then print('TEST FAILED: ' .. err) end
  lovr.event.quit(ok and 0 or 1)
end
