-- A map from a file (shared/mapfile.lua) in the physics world, on the server and on every client: what is solid,
-- doors, lifts, and what shared/pmove.lua needs to know (pools, ladders, teleports). Drawing is client/bigmap.lua, E on
-- doors and the lifts' rides are server/bigmap.lua.
-- - Walls: thousands of convex pieces in some hundred colliders, tag 'world'. Those that stop only people have the tag
--   'clip', which nothing but pmove's casts asks for.
-- - Movers (doors, what slides): colliders of their own, also tagged 'world' so that every ray and cast that knows walls
--   knows them. That tag is a static one, so they are put in place every tick and do not push.
local pm = require 'shared.pmove'
local mapfile = require 'shared.mapfile'

local bigmap = {}

bigmap.USE_RANGE = 2.2 -- metres: E on a door

local floor, sqrt, sin, cos, abs, max, min = math.floor, math.sqrt, math.sin, math.cos, math.abs, math.max, math.min

-- quaternion (x, y, z, w) of a basis given as three columns
local function basisQuat(b, o)
  o = o or 1
  local xx, xy, xz, yx, yy, yz, zx, zy, zz = b[o], b[o + 1], b[o + 2], b[o + 3], b[o + 4], b[o + 5], b[o + 6], b[o + 7], b[o + 8]
  local x, y, z, w
  local t = xx + yy + zz
  if t > 0 then
    local s = sqrt(t + 1) * 2
    x, y, z, w = (yz - zy) / s, (zx - xz) / s, (xy - yx) / s, s / 4
  elseif xx > yy and xx > zz then
    local s = sqrt(1 + xx - yy - zz) * 2
    x, y, z, w = s / 4, (yx + xy) / s, (zx + xz) / s, (yz - zy) / s
  elseif yy > zz then
    local s = sqrt(1 + yy - xx - zz) * 2
    x, y, z, w = (yx + xy) / s, s / 4, (zy + yz) / s, (zx - xz) / s
  else
    local s = sqrt(1 + zz - xx - yy) * 2
    x, y, z, w = (zx + xz) / s, (zy + yz) / s, s / 4, (xy - yx) / s
  end
  local l = sqrt(x * x + y * y + z * z + w * w)
  return x / l, y / l, z / l, w / l
end
bigmap.basisQuat = basisQuat

local function axisAngle(x, y, z, w)
  if w < 0 then x, y, z, w = -x, -y, -z, -w end
  local s = sqrt(x * x + y * y + z * z)
  if s < 1e-9 then return 0, 0, 1, 0 end
  return 2 * math.atan2(s, w), x / s, y / s, z / s
end

local function quatMul(ax, ay, az, aw, bx, by, bz, bw)
  return aw * bx + ax * bw + ay * bz - az * by, aw * by - ax * bz + ay * bw + az * bx,
    aw * bz + ax * by - ay * bx + az * bw, aw * bw - ax * bx - ay * by - az * bz
end

local function rotate(qx, qy, qz, qw, x, y, z)
  local tx, ty, tz = 2 * (qy * z - qz * y), 2 * (qz * x - qx * z), 2 * (qx * y - qy * x)
  return x + qw * tx + qy * tz - qz * ty, y + qw * ty + qz * tx - qx * tz, z + qw * tz + qx * ty - qy * tx
end

---------------------------------------------------------------------------
-- walls
---------------------------------------------------------------------------
local function solid(file, world)
  local h = file.head
  local hulls = {}
  if h.shapes.counts then
    local counts, n = file:block(h.shapes.counts, 'int32_t')
    local points = file:block(h.shapes.points, 'double')
    local at = 0
    for i = 0, n - 1 do
      local p = {}
      for k = 1, counts[i] * 3 do p[k] = points[at] at = at + 1 end
      hulls[i] = lovr.physics.newConvexShape(p)
    end
  end
  local use = h.bodies.use and file:block(h.bodies.use, 'double')
  local at, b = 0, {}
  for i, count in ipairs(h.bodies.counts) do
    if count > 0 then
      local c = world:newCollider(0, 0, 0)
      c:setKinematic(true)
      c:setAutomaticMass(false) -- it would work out the mass again with every shape
      for _ = 1, count do
        for k = 1, 12 do b[k] = use[at + k] end
        local s = lovr.physics.newConvexShape(hulls[use[at]], 1) -- shares the hull
        s:setOffset(b[10], b[11], b[12], axisAngle(basisQuat(b)))
        c:addShape(s)
        at = at + 13
      end
      local clip = h.bodies.clip[i]
      c:setTag((clip == true or clip == 1) and 'clip' or 'world')
      c:setFriction(0.8)
    end
  end
  for _, ref in ipairs(h.ground) do
    local p, n = file:block(ref, 'double')
    local v, idx = {}, {}
    for i = 1, n do v[i] = p[i - 1] end
    for i = 1, n / 3 do idx[i] = i end
    local c = world:newMeshCollider(v, idx)
    c:setTag('world')
    c:setFriction(0.9)
  end
end

---------------------------------------------------------------------------
-- doors and what slides
---------------------------------------------------------------------------
local Big = {}
Big.__index = Big

local function addMover(big, d, shapes, middle)
  local m = { index = #big.movers + 1, data = d, part = 0, was = 0, open = false, side = 1, x = d.x[10], y = d.x[11], z = d.x[12], middle = middle }
  m.qx, m.qy, m.qz, m.qw = basisQuat(d.x)
  if not d.move then
    local a = d.axis
    local l = sqrt(a[1] ^ 2 + a[2] ^ 2 + a[3] ^ 2)
    m.ax, m.ay, m.az = a[1] / l, a[2] / l, a[3] / l
  end
  m.px, m.py, m.pz, m.rx, m.ry, m.rz, m.rw = m.x, m.y, m.z, m.qx, m.qy, m.qz, m.qw -- where it is now
  if #shapes > 0 then
    local c = big.world:newCollider(m.x, m.y, m.z)
    c:setKinematic(true)
    c:setAutomaticMass(false)
    for _, s in ipairs(shapes) do c:addShape(s) end
    c:setTag('world')
    c:setUserData(m)
    c:setOrientation(axisAngle(m.qx, m.qy, m.qz, m.qw))
    m.body = c
  end
  big.movers[m.index] = m
  return m
end

local function moverFromFile(big, d)
  local shapes = {}
  local lo, hi = { math.huge, math.huge, math.huge }, { -math.huge, -math.huge, -math.huge }
  for i, ref in ipairs(d.hulls) do
    local p, n = big.file:block(ref, 'double')
    local t = {}
    for k = 1, n do
      t[k] = p[k - 1]
      local a = (k - 1) % 3 + 1
      lo[a], hi[a] = min(lo[a], t[k]), max(hi[a], t[k])
    end
    shapes[i] = lovr.physics.newConvexShape(t)
  end
  local middle = #shapes > 0 and { (lo[1] + hi[1]) / 2, (lo[2] + hi[2]) / 2, (lo[3] + hi[3]) / 2 } or { 0, 0, 0 }
  return addMover(big, d, shapes, middle)
end

-- where a mover is that has gone `part` of its way: position, quaternion
function bigmap.pose(m, part)
  local d = m.data
  if d.move then
    return m.x + d.move[1] * part, m.y + d.move[2] * part, m.z + d.move[3] * part, m.qx, m.qy, m.qz, m.qw
  end
  local a = math.rad(d.degrees) * part * m.side / 2
  local s = sin(a)
  return m.x, m.y, m.z, quatMul(m.qx, m.qy, m.qz, m.qw, m.ax * s, m.ay * s, m.az * s, cos(a))
end

local function place(m)
  m.px, m.py, m.pz, m.rx, m.ry, m.rz, m.rw = bigmap.pose(m, m.part)
  local c = m.body
  if c then c:setPose(m.px, m.py, m.pz, axisAngle(m.rx, m.ry, m.rz, m.rw)) end
end

-- which: a mover's number. side: 1 or -1, which way a hinged one swings. part: where it is now (a joining client), or
-- nil to go there from where it is
function Big:setOpen(which, open, side, part)
  local m = self.movers[which]
  if not m then return end
  m.open = open
  if m.part == 0 then m.side = side == -1 and -1 or 1 end
  if part then
    m.part = max(0, min(1, part))
    m.was = m.part
    place(m)
  end
  if m.part ~= (open and 1 or 0) then self.moving[m] = true else self.moving[m] = nil end
end

function Big:tick(dt)
  for m in pairs(self.settled) do m.was = m.part self.settled[m] = nil end
  for m in pairs(self.moving) do
    local to = m.open and 1 or 0
    m.was = m.part -- where it was a tick ago, for drawing in between
    local step = dt / max(m.data.seconds, 0.05)
    m.part = m.part < to and min(to, m.part + step) or max(to, m.part - step)
    place(m)
    if m.part == to then self.moving[m] = nil self.settled[m] = true end
  end
end

-- a mover and those that belong to it (both halves of a door carry one name)
function Big:leaves(which)
  local m = self.movers[which]
  local out = { which }
  if m.data.name == '' or m.data.class:sub(1, 5) ~= 'func_' then return out end
  for i, o in ipairs(self.movers) do
    if i ~= which and o.data.name == m.data.name and o.data.class == m.data.class
      and (o.x - m.x) ^ 2 + (o.y - m.y) ^ 2 + (o.z - m.z) ^ 2 < 64 then out[#out + 1] = i end
  end
  return out
end

-- the middle of a mover at rest, in the world
function Big:middle(m)
  local x, y, z = rotate(m.qx, m.qy, m.qz, m.qw, m.middle[1], m.middle[2], m.middle[3])
  return m.x + x, m.y + y, m.z + z
end

-- which way a hinged door swings so that it does not hit who opens it
function Big:awayFrom(which, x, y, z)
  local m = self.movers[which]
  if m.data.move or not m.data.swing or m.data.swing == 0 then return 1 end
  local a = math.rad(m.data.degrees > 0 and 20 or -20) / 2
  local qx, qy, qz, qw = quatMul(m.qx, m.qy, m.qz, m.qw, m.ax * sin(a), m.ay * sin(a), m.az * sin(a), cos(a))
  local tx, ty, tz = rotate(qx, qy, qz, qw, m.middle[1], m.middle[2], m.middle[3])
  tx, ty, tz = tx + m.x, ty + m.y, tz + m.z
  local cx, cy, cz = self:middle(m)
  return (tx - x) ^ 2 + (ty - y) ^ 2 + (tz - z) ^ 2 > (cx - x) ^ 2 + (cy - y) ^ 2 + (cz - z) ^ 2 and 1 or -1
end

-- the mover a collider belongs to
function bigmap.moverOf(collider)
  local d = collider and collider:getUserData()
  return type(d) == 'table' and d.middle and d.index and d or nil
end

---------------------------------------------------------------------------
-- Metres: the side walls (0.07) and the ceiling (0.12) of a lift lie outside the size the map gives. The pattern on them has to
-- count from the middle too (client/bigmap.lua); nothing else is that near
bigmap.LIFT_MORE = { 0.2, 0.3, 0.06 }

-- lifts: rooms that are all alike. The file says where they are, the doorway is measured
---------------------------------------------------------------------------
local function addLifts(big)
  local function ray(x, y, z, dx, dy, dz)
    local c, _, hx, hy, hz = big.world:raycast(x, y, z, x + dx, y + dy, z + dz, 'world')
    if c then return { hx, hy, hz } end
  end
  for i, d in ipairs(big.file.head.lifts or {}) do
    local l = { index = i, place = d.place, name = d.name, x = d.at[1], y = d.at[2], z = d.at[3], size = d.size,
      hidden = d.hidden == true, doors = {} }
    big.lifts[i] = l
    local inner = ray(l.x + l.size[1] / 2 - 0.6, l.y, l.z, 0, 0, 4) -- the wall next to the doorway
    if inner then
      local z = inner[3] + 0.12
      local left, right = ray(l.x, l.y, z, -2.5, 0, 0), ray(l.x, l.y, z, 2.5, 0, 0)
      local low, high = ray(l.x, l.y, z, 0, -2.5, 0), ray(l.x, l.y, z, 0, 2.5, 0)
      if left and right and low and high then
        local w, h = (right[1] - left[1]) / 2, high[2] - low[2]
        if w > 0.1 and h > 0.1 then
          for side = -1, 1, 2 do
            local m = addMover(big, { class = 'lift_door', name = l.place, move = { -side * w, 0, 0 }, seconds = 1.6, box = { w, h, 0.06 },
              x = { 1, 0, 0, 0, 1, 0, 0, 0, 1, (left[1] + right[1]) / 2 + side * w * 1.5, (low[2] + high[2]) / 2, z } },
              { lovr.physics.newBoxShape(w, h, 0.06) }, { 0, 0, 0 })
            l.doors[#l.doors + 1] = m.index
          end
        end
      end
    end
    local wall = ray(l.x - 0.762, l.y + 0.17, l.z, 0, 0, -4) -- where the panel hangs
    l.wall = wall and wall[3] or l.z - l.size[3] / 2
  end
end

function bigmap.inLift(l, x, y, z)
  local s = l.size
  return abs(x - l.x) < s[1] / 2 and y > l.y - s[2] / 2 - 0.3 and y < l.y + s[2] / 2 and abs(z - l.z) < s[3] / 2
end
function Big:liftAt(x, y, z)
  for _, l in ipairs(self.lifts) do if bigmap.inLift(l, x, y, z) then return l end end
end

---------------------------------------------------------------------------
-- file: an open and checked map file
function bigmap.build(file, world)
  local h = file.head
  local big = setmetatable({ file = file, world = world, movers = {}, moving = {}, settled = {}, lifts = {}, spawns = {}, bottom = h.bottom or -1000 }, Big)
  solid(file, world)
  for _, s in ipairs(h.spawns) do big.spawns[#big.spawns + 1] = { s[10], s[11] + 0.05, s[12] } end
  for _, d in ipairs(h.movers) do moverFromFile(big, d) end
  addLifts(big)
  -- for shared/pmove.lua
  big.pools, big.ladders, big.gates = {}, {}, {}
  for i, v in ipairs(h.water) do big.pools[i] = mapfile.volume(v) end
  for i, l in ipairs(h.ladders) do big.ladders[i] = { x = l[1], y = l[2], z = l[3], X = l[1] + l[4], Y = l[2] + l[5], Z = l[3] + l[6] } end
  for _, t in ipairs(h.teleports) do
    for _, p in ipairs(t.parts) do big.gates[#big.gates + 1] = { volume = mapfile.volume(p), x = t.to[10], y = t.to[11], z = t.to[12] } end
  end
  return big
end

return bigmap
