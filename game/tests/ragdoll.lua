-- Tests of client/ragdoll.lua: bodies made from numbers fall on a floor, against a wall, down stairs, a slope and a ledge.
local ragdoll = require 'client.ragdoll'

local M = {}

-- somebody 1.7 m tall at x, y, z who looks along -z, the left foot a little ahead (right is +x)
local STAND = { { 0, 0.95, 0 }, { 0, 1.55, 0 }, { -0.17, 1.38, 0 }, { -0.24, 1.1, 0.02 }, { -0.27, 0.85, -0.05 }, { 0.17, 1.38, 0 }, { 0.24, 1.1, 0.02 },
  { 0.27, 0.85, -0.05 }, { -0.09, 0.9, 0 }, { -0.1, 0.5, -0.08 }, { -0.1, 0.09, -0.05 }, { -0.1, 0.045, -0.17 }, { 0.09, 0.9, 0 }, { 0.1, 0.5, -0.03 },
  { 0.1, 0.09, 0.05 }, { 0.1, 0.045, -0.07 } }
local function stand(x, y, z, yaw)
  local out, c, s = {}, math.cos(yaw or 0), math.sin(yaw or 0)
  for i, p in ipairs(STAND) do out[i] = { x + p[1] * c + p[3] * s, y + p[2], z - p[1] * s + p[3] * c } end
  return out
end

local LIMBS = { { 3, 4 }, { 4, 5 }, { 6, 7 }, { 7, 8 }, { 9, 10 }, { 10, 11 }, { 13, 14 }, { 14, 15 }, { 3, 6 }, { 9, 13 } }

function M.ragdoll()
  local world = lovr.physics.newWorld({ tags = { 'world', 'prop', 'clip' } })
  local function box(x, y, z, w, h, d, angle, tag)
    local c = world:newBoxCollider(x, y, z, w, h, d)
    c:setKinematic(true) c:setTag(tag or 'world') c:setOrientation(angle or 0, 1, 0, 0)
    return c
  end
  box(0, -0.5, 0, 200, 1, 40)
  box(20, 1.5, -1, 6, 3, 0.4)                                                     -- a wall in front of them
  for i = 0, 9 do box(40, 0.1 + i * 0.2 - 0.6, 1 - i * 0.3, 4, 1.4, 0.3) end        -- stairs up along -z
  box(60, 2, 0, 6, 0.4, 12, math.rad(25))                                          -- a slope
  local crate = box(80, 0.5, 0, 1, 1, 1, 0, 'prop')
  local mesh = world:newMeshCollider({ -5, 0, -5, 5, 0, -5, 5, 0, 5, -5, 0, 5 }, { 1, 3, 2, 1, 4, 3 })
  mesh:setPosition(-30, 3, 0) mesh:setTag('world')

  local function floorOf(x, z, y) -- the height of whatever is below
    local c, _, _, hy = world:raycast(x, y + 0.02, z, x, y - 50, z, 'world prop')
    return c and hy
  end
  local function fall(name, x, y, z, yaw, velocity, push, fps, inside)
    local points = stand(x, y, z, yaw)
    local b = ragdoll.new(world, points, velocity, push)
    local t, longest, through = 0, 0, 0
    while t < 12 and not b.asleep do
      b:update(world, 1 / fps) t = t + 1 / fps
      for i = 1, ragdoll.N do
        assert(b.x[i] == b.x[i] and math.abs(b.x[i]) + math.abs(b.y[i]) < 1e4, name .. ': not a number')
        local c, _, _, _, _, _, _, _, _, deep = world:overlapShape(lovr.physics.newSphereShape(ragdoll.RADIUS[i] * 0.8), b.x[i], b.y[i], b.z[i], 0, 0, 1, 0, 0, 'world prop')
        if c then through = math.max(through, math.abs(deep or 0)) end
      end
      if t > 0.3 then
        for _, l in ipairs(LIMBS) do
          local p, q = l[1], l[2]
          local now = math.sqrt((b.x[p] - b.x[q]) ^ 2 + (b.y[p] - b.y[q]) ^ 2 + (b.z[p] - b.z[q]) ^ 2)
          local was = math.sqrt((points[p][1] - points[q][1]) ^ 2 + (points[p][2] - points[q][2]) ^ 2 + (points[p][3] - points[q][3]) ^ 2)
          longest = math.max(longest, math.abs(now / was - 1))
        end
      end
    end
    local top, bottom = -1e9, 1e9
    for i = 1, ragdoll.N do
      top, bottom = math.max(top, b.y[i]), math.min(bottom, b.y[i])
      if not inside then assert(floorOf(b.x[i], b.z[i], b.y[i]), name .. ': nothing below ' .. ragdoll.NAMES[i]) end
    end
    print(string.format('  %-22s asleep after %4.1f s, %.2f to %.2f m high, limbs off by %4.1f %%, %4.1f mm deep, moved %.2f %.2f', name, t, bottom, top,
      longest * 100, through * 1000, b.x[1] - x, b.z[1] - z))
    assert(b.asleep, name .. ': does not come to rest')
    assert(longest < 0.3, name .. ': limbs stretch')
    assert(through < 0.02, name .. ': in the ground')
    return b, t, top
  end
  local N0 = { 0, 0, 0 }
  for k = 0, 7 do
    local a = k * math.pi / 4
    local _, t, top = fall('floor ' .. k, -10, 0, 0, 0, N0, { math.sin(a) * 1.2, math.cos(a) * 1.2 }, 60)
    assert(top < 0.7, 'still stands: ' .. top)
    assert(t < 8, 'slow to rest')
  end
  fall('running', -10, 0, 5, 0, { 0, 0, -7 }, { 0.5, 0 }, 60)
  fall('falling fast', -10, 12, 0, 1, { 3, -20, 0 }, { 0.5, 0 }, 60)
  fall('against the wall', 20, 0, 0, 0, { 0, 0, -9 }, { 0, 0 }, 60)
  fall('hands in the wall', 20, 0, -0.6, 0, N0, { 0, 1 }, 60)
  fall('stairs', 40, 1.65, -1, math.pi, { 0, 0, 2 }, { 0, 1 }, 60)
  fall('stairs, sideways', 40, 1.65, -1, 0, { 0, 0, 1 }, { 0.5, 1 }, 60)
  fall('slope', 60, 2.3, 0, 0, N0, { 0.3, 1 }, 60)
  fall('on a triangle mesh', -30, 3, 0, 0, N0, { 1, 0.5 }, 60)
  fall('off a ledge', -34.8, 3, 0, 0, { -1, 0, 0 }, { -1, 0 }, 60)
  -- the same whatever the frame rate
  local a = fall('at 60', -10, 0, 0, 0, N0, { 1, 0.4 }, 60)
  local c = fall('at 144', -10, 0, 0, 0, N0, { 1, 0.4 }, 144)
  assert(math.abs(a.x[2] - c.x[2]) < 0.05 and math.abs(a.z[2] - c.z[2]) < 0.05, 'depends on the frame rate')

  -- who lies on a crate falls when it is gone
  local b = fall('on a crate', 80, 1, 0, 0, N0, { 0, 0.4 }, 60)
  crate:destroy()
  for _ = 1, 400 do b:update(world, 1 / 60) end
  assert(b.asleep and b.y[1] < 0.3, 'hangs in the air: ' .. b.y[1])

  -- who dies in a car is inside of its hull: through it to the ground, and at rest there
  box(95, 0.9, 0, 2, 1.6, 4, 0, 'prop')
  b = ragdoll.new(world, stand(95, 0.1, 0), N0, { 0, 1 })
  local fell = 0
  while not b.asleep and fell < 9 do b:update(world, 1 / 60) fell = fell + 1 / 60 end
  assert(b.asleep and fell < 8 and b.y[1] < 0.3, ('in a car: %.2f m high after %.1f s'):format(b.y[1], fell))

  -- nothing below: it stops some time
  b = ragdoll.new(world, stand(500, 0, 0), N0, { 0, 1 })
  for _ = 1, 60 * 40 do b:update(world, 1 / 60) end
  assert(b.asleep, 'falls for ever')

  local all = {}
  for i = 1, 48 do all[i] = ragdoll.new(world, stand(-90 + i, 0, 10), N0, { math.sin(i) * 1.2, math.cos(i) * 1.2 }) end
  local worst, t0 = 0, lovr.timer.getTime()
  for _ = 1, 120 do
    local t1 = lovr.timer.getTime()
    for _, r in ipairs(all) do r:update(world, 1 / 60) end
    worst = math.max(worst, lovr.timer.getTime() - t1)
  end
  local each = (lovr.timer.getTime() - t0) / 120
  for _ = 1, 900 do for _, r in ipairs(all) do r:update(world, 1 / 60) end end
  t0 = lovr.timer.getTime()
  for _ = 1, 120 do for _, r in ipairs(all) do r:update(world, 1 / 60) end end
  print(string.format('  48 falling bodies: %.2f ms a frame, worst %.2f; asleep %.3f ms', each * 1000, worst * 1000, (lovr.timer.getTime() - t0) / 120 * 1000))
  world:destroy()
  print('ragdoll ok')
end

return M
