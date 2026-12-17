-- Headless self tests:  lovr game --test all|level|move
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

return function(which)
  local ok, err = xpcall(function()
    if which == 'all' then
      tests.buf()
      tests.level()
      tests.move()
    else
      assert(tests[which], 'no test ' .. which)()
    end
  end, debug.traceback)
  if not ok then print('TEST FAILED: ' .. err) end
  lovr.event.quit(ok and 0 or 1)
end
