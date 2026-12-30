-- client/ragdoll: a body that falls as its joints let it (client/corpses.lua makes one for everybody who dies).
--
-- Not Jolt's: 16 points on the bones, held together by distances, with limits for the joints, and moved in steps of 1/60 s
-- whatever the frame rate. Every point is a small ball swept against the world and the props, so none gets through a wall.
-- Nothing pushes back: props and players do not feel a body. The Godot version has the same one with the same numbers
-- (mesta/features/avatar/ragdoll.gd): change both.
--
-- ragdoll.new(world, points, velocity, push) needs no model: the test makes bodies from numbers. ragdoll.rig ties one to an
-- avatar's bones, rig:pose turns the bones.
local ragdoll = {}

local DT = 1 / 60
local GRAVITY = 9.8
local ROUNDS = 8       -- through all distances and limits, each step
local SKIN = 0.003     -- kept between a ball and what it lies on
local STILL = 0.15     -- m/s: a body whose points are all slower for QUIET s sleeps
local QUIET = 0.4
local LONGEST = 10     -- s until it sleeps anyway, if it touches anything
local TOP = 25         -- m/s
ragdoll.DT = DT

-- the points, the radius of the ball and how easily each one moves
local NAMES = { 'pelvis', 'head', 'lArm', 'lElbow', 'lHand', 'rArm', 'rElbow', 'rHand', 'lHip', 'lKnee', 'lFoot', 'lToe', 'rHip', 'rKnee', 'rFoot', 'rToe' }
local RADIUS = { 0.1, 0.12, 0.08, 0.05, 0.05, 0.08, 0.05, 0.05, 0.09, 0.06, 0.05, 0.035, 0.09, 0.06, 0.05, 0.035 }
local EASY = { 0.5, 0.8, 0.6, 1, 1.2, 0.6, 1, 1.2, 0.5, 0.8, 1, 1.4, 0.5, 0.8, 1, 1.4 }
local PELVIS, HEAD, LARM, LELBOW, LHAND, RARM, RELBOW, RHAND, LHIP, LKNEE, LFOOT, LTOE, RHIP, RKNEE, RFOOT, RTOE =
  1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16
ragdoll.NAMES, ragdoll.RADIUS, ragdoll.N = NAMES, RADIUS, #NAMES
local N = #NAMES

-- { a, b, least, most }: times the distance they had
local LINKS = {
  { PELVIS, LHIP, 1, 1 }, { PELVIS, RHIP, 1, 1 }, { LHIP, RHIP, 1, 1 }, { LARM, RARM, 1, 1 }, { PELVIS, LARM, 0.97, 1 }, { PELVIS, RARM, 0.97, 1 },
  { LARM, LHIP, 0.94, 1.03 }, { RARM, RHIP, 0.94, 1.03 }, { LARM, RHIP, 0.94, 1.03 }, { RARM, LHIP, 0.94, 1.03 },
  { HEAD, LARM, 0.9, 1.1 }, { HEAD, RARM, 0.9, 1.1 }, { HEAD, PELVIS, 0.93, 1.01 },
  { LARM, LELBOW, 1, 1 }, { LELBOW, LHAND, 1, 1 }, { RARM, RELBOW, 1, 1 }, { RELBOW, RHAND, 1, 1 },
  { LHIP, LKNEE, 1, 1 }, { LKNEE, LFOOT, 1, 1 }, { RHIP, RKNEE, 1, 1 }, { RKNEE, RFOOT, 1, 1 },
  { LFOOT, LTOE, 1, 1 }, { RFOOT, RTOE, 1, 1 }, { LKNEE, LTOE, 0.96, 1.12 }, { RKNEE, RTOE, 0.96, 1.12 },
}
-- { a, b, metres }: never nearer than that: the flesh in between
local APART = {
  { LKNEE, RKNEE, 0.13 }, { LFOOT, RFOOT, 0.11 }, { LKNEE, RFOOT, 0.12 }, { RKNEE, LFOOT, 0.12 }, { LHAND, PELVIS, 0.17 }, { RHAND, PELVIS, 0.17 },
  { LELBOW, PELVIS, 0.2 }, { RELBOW, PELVIS, 0.2 }, { LHAND, HEAD, 0.15 }, { RHAND, HEAD, 0.15 }, { LHAND, LHIP, 0.12 }, { RHAND, RHIP, 0.12 },
  { LELBOW, RARM, 0.28 }, { RELBOW, LARM, 0.28 }, { LKNEE, LARM, 0.3 }, { RKNEE, RARM, 0.3 }, { LFOOT, LHIP, 0.25 }, { RFOOT, RHIP, 0.25 },
  { LARM, LHAND, 0.18 }, { RARM, RHAND, 0.18 }, { LHAND, RHAND, 0.09 },
}
-- limbs that are also held out in their middle, with the radius there
local MIDDLES = { { LHIP, LKNEE, 0.06 }, { RHIP, RKNEE, 0.06 }, { LKNEE, LFOOT, 0.05 }, { RKNEE, RFOOT, 0.05 }, { PELVIS, LARM, 0.09 }, { PELVIS, RARM, 0.09 },
  { LARM, LELBOW, 0.045 }, { RARM, RELBOW, 0.045 }, { LELBOW, LHAND, 0.04 }, { RELBOW, RHAND, 0.04 } }

local FILTER = 'world prop'
local balls = setmetatable({}, { __mode = 'k' })
local function ball(world, r)
  local b = balls[world]
  if not b then b = {} balls[world] = b end
  if not b[r] then b[r] = lovr.physics.newSphereShape(r) end
  return b[r]
end

-- a ball from a to b: nil, or how far it got (0..1) and the direction away from what it hit. but: colliders to pass through
local function sweep(world, r, ax, ay, az, bx, by, bz, but)
  local c, _, hx, hy, hz, nx, ny, nz, frac
  if but then
    frac = 2
    world:shapecast(ball(world, r), ax, ay, az, bx, by, bz, 0, 0, 1, 0, FILTER, function(c2, _, x, y, z, x2, y2, z2, _, f)
      if not but[c2] and f < frac then c, hx, hy, hz, nx, ny, nz, frac = c2, x, y, z, x2, y2, z2, f end
      return math.min(frac, 1)
    end)
  else
    c, _, hx, hy, hz, nx, ny, nz, _, frac = world:shapecast(ball(world, r), ax, ay, az, bx, by, bz, 0, 0, 1, 0, FILTER)
  end
  if not c then return nil end
  local dx, dy, dz = bx - ax, by - ay, bz - az
  -- a ball is always touched along the way to its centre; on edges Jolt says something else
  local ox, oy, oz = ax + dx * frac - hx, ay + dy * frac - hy, az + dz * frac - hz
  local l = math.sqrt(ox * ox + oy * oy + oz * oz)
  if l > r * 0.5 then nx, ny, nz = ox / l, oy / l, oz / l
  elseif nx * dx + ny * dy + nz * dz > 0 then nx, ny, nz = -nx, -ny, -nz end -- triangles have two sides
  if frac <= 0 and nx * dx + ny * dy + nz * dz >= 0 then return nil end -- on its way out
  return frac, nx, ny, nz, c
end

local Body = {}
Body.__index = Body

-- points: { { x, y, z }, ... } as in NAMES, in metres. velocity: { x, y, z } of the whole body. push: { x, z }, m/s at the
-- head and none at the feet, so that somebody who stood still falls over too
function ragdoll.new(world, points, velocity, push)
  local b = setmetatable({ x = {}, y = {}, z = {}, ox = {}, oy = {}, oz = {}, vx = {}, vy = {}, vz = {}, fx = {}, fy = {}, fz = {}, plane = {}, rest = {}, due = 0, age = 0, quiet = 0,
    asleep = false, touching = 0, checked = 0 }, Body)
  local low, high = math.huge, -math.huge
  for i = 1, N do low, high = math.min(low, points[i][2]), math.max(high, points[i][2]) end
  b.bottom = low - 300
  for i, l in ipairs(LINKS) do
    local p, q = points[l[1]], points[l[2]]
    b.rest[i] = math.sqrt((p[1] - q[1]) ^ 2 + (p[2] - q[2]) ^ 2 + (p[3] - q[3]) ^ 2)
  end
  -- who dies in a car is inside of its hull: they fall through that
  if world then
    local p = points[PELVIS]
    world:overlapShape(ball(world, 0.02), p[1], p[2], p[3], 0, 0, 1, 0, 0, 'prop', function(c)
      b.but = b.but or {}
      b.but[c] = true
    end)
  end
  -- a hand may have been in a wall: every point starts where its ball gets to from the middle of the body
  local cx, cz = points[PELVIS][1], points[PELVIS][3]
  for i = 1, N do
    local p = points[i]
    local x, y, z = p[1], p[2], p[3]
    if world and i ~= PELVIS then
      local sx, sy, sz = cx, math.max(y, low + 0.15), cz
      local f = sweep(world, RADIUS[i], sx, sy, sz, x, y, z, b.but)
      if f then
        local len = math.sqrt((x - sx) ^ 2 + (y - sy) ^ 2 + (z - sz) ^ 2)
        f = math.max(0, f - SKIN / math.max(len, 1e-6))
        x, y, z = sx + (x - sx) * f, sy + (y - sy) * f, sz + (z - sz) * f
      end
    end
    local up = high > low and (p[2] - low) / (high - low) or 0
    b.x[i], b.y[i], b.z[i] = x, y, z
    b.ox[i], b.oy[i], b.oz[i] = x, y, z
    b.vx[i], b.vy[i], b.vz[i] = velocity[1] + push[1] * up, velocity[2], velocity[3] + push[2] * up
    b.plane[i] = false
  end
  return b
end

local function cross(ax, ay, az, bx, by, bz) return ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx end

-- the joint at b bends only one way: c is kept on that side of the line a-b, seen from the side s. way 1: forward, -1: back;
-- least: how far on that side (times the length of b-c)
function Body:_bend(a, b, c, sx, sy, sz, way, least)
  local x, y, z = self.x, self.y, self.z
  local ux, uy, uz = x[b] - x[a], y[b] - y[a], z[b] - z[a]
  local fx, fy, fz = cross(sx, sy, sz, ux, uy, uz)
  local ul, fl = math.sqrt(ux * ux + uy * uy + uz * uz), math.sqrt(fx * fx + fy * fy + fz * fz)
  if ul < 1e-6 or fl < 0.35 * ul then return end
  fx, fy, fz = fx / fl * way, fy / fl * way, fz / fl * way
  local wx, wy, wz = x[c] - x[b], y[c] - y[b], z[c] - z[b]
  local e = least * math.sqrt(wx * wx + wy * wy + wz * wz) - (wx * fx + wy * fy + wz * fz)
  if e <= 0 then return end
  local k = e * 0.25
  x[c], y[c], z[c] = x[c] + fx * k * 2, y[c] + fy * k * 2, z[c] + fz * k * 2
  x[b], y[b], z[b] = x[b] - fx * k, y[b] - fy * k, z[b] - fz * k
end

function Body:_solve()
  local x, y, z, rest = self.x, self.y, self.z, self.rest
  for i = 1, #LINKS do
    local l = LINKS[i]
    local a, b, r = l[1], l[2], rest[i]
    local dx, dy, dz = x[b] - x[a], y[b] - y[a], z[b] - z[a]
    local d = math.sqrt(dx * dx + dy * dy + dz * dz)
    local want = d < r * l[3] and r * l[3] or d > r * l[4] and r * l[4] or nil
    if want and d > 1e-6 then
      local wa, wb = EASY[a], EASY[b]
      local k = (d - want) / d / (wa + wb)
      x[a], y[a], z[a] = x[a] + dx * k * wa, y[a] + dy * k * wa, z[a] + dz * k * wa
      x[b], y[b], z[b] = x[b] - dx * k * wb, y[b] - dy * k * wb, z[b] - dz * k * wb
    end
  end
  for i = 1, #APART do
    local l = APART[i]
    local a, b, least = l[1], l[2], l[3]
    local dx, dy, dz = x[b] - x[a], y[b] - y[a], z[b] - z[a]
    local d2 = dx * dx + dy * dy + dz * dz
    if d2 < least * least and d2 > 1e-8 then
      local d = math.sqrt(d2)
      local k = (d - least) / d * 0.25 -- softly: somebody may have died with crossed arms
      x[a], y[a], z[a] = x[a] + dx * k, y[a] + dy * k, z[a] + dz * k
      x[b], y[b], z[b] = x[b] - dx * k, y[b] - dy * k, z[b] - dz * k
    end
  end
  -- to the right through the hips and through the shoulders
  local sx, sy, sz = x[RHIP] - x[LHIP], y[RHIP] - y[LHIP], z[RHIP] - z[LHIP]
  local l = math.sqrt(sx * sx + sy * sy + sz * sz)
  if l > 1e-6 then
    sx, sy, sz = sx / l, sy / l, sz / l
    self:_bend(LHIP, LKNEE, LFOOT, sx, sy, sz, -1, -0.03)
    self:_bend(RHIP, RKNEE, RFOOT, sx, sy, sz, -1, -0.03)
    self:_bend(LKNEE, LFOOT, LTOE, sx, sy, sz, 1, 0.3)
    self:_bend(RKNEE, RFOOT, RTOE, sx, sy, sz, 1, 0.3)
    -- the thighs go back only a little: seen as a joint at the hip after the spine
    for k = 0, 1 do
      local arm, hip, knee = LARM + k * 3, LHIP + k * 4, LKNEE + k * 4
      self:_bend(arm, hip, knee, sx, sy, sz, 1, -0.3)
    end
  end
  sx, sy, sz = x[RARM] - x[LARM], y[RARM] - y[LARM], z[RARM] - z[LARM]
  l = math.sqrt(sx * sx + sy * sy + sz * sz)
  if l > 1e-6 then
    sx, sy, sz = sx / l, sy / l, sz / l
    self:_bend(LARM, LELBOW, LHAND, sx, sy, sz, 1, -0.03)
    self:_bend(RARM, RELBOW, RHAND, sx, sy, sz, 1, -0.03)
  end
  -- what lies on something stays above it
  for i = 1, N do
    local p = self.plane[i]
    if p then
      local e = p[4] - (x[i] * p[1] + y[i] * p[2] + z[i] * p[3])
      if e > 0 then x[i], y[i], z[i] = x[i] + p[1] * e, y[i] + p[2] * e, z[i] + p[3] * e end
    end
  end
end

-- every ball goes from fx, fy, fz (free) toward where the body wants it and slides along what is in the way. True when
-- something was hit that it did not lie on before
function Body:_place(world, fx, fy, fz)
  if not world then return false end
  local x, y, z, plane = self.x, self.y, self.z, self.plane
  local new = false
  for i = 1, N do
    local r = RADIUS[i]
    local tx, ty, tz = x[i], y[i], z[i]
    local cx, cy, cz = fx[i], fy[i], fz[i]
    local old, hit = plane[i], nil
    for turn = 1, 3 do
      local gx, gy, gz = tx, ty, tz
      -- what touched is looked for a little deeper, or it would let go every other step
      if turn == 1 and old then gx, gy, gz = tx - old[1] * SKIN * 3, ty - old[2] * SKIN * 3, tz - old[3] * SKIN * 3 end
      local dx, dy, dz = gx - cx, gy - cy, gz - cz
      local len = math.sqrt(dx * dx + dy * dy + dz * dz)
      if len < 1e-7 then break end
      local f, nx, ny, nz = sweep(world, r, cx, cy, cz, gx, gy, gz, self.but)
      if not f then
        cx, cy, cz = tx, ty, tz
        break
      end
      local go = math.max(0, f * len - SKIN) / len
      cx, cy, cz = cx + dx * go, cy + dy * go, cz + dz * go
      if f == 0 then cx, cy, cz = cx + nx * 0.002, cy + ny * 0.002, cz + nz * 0.002 end -- in it already: out, step by step
      if not hit or ny > hit[2] then hit = { nx, ny, nz, cx * nx + cy * ny + cz * nz } end
      if not old or old[1] * nx + old[2] * ny + old[3] * nz < 0.9 then new = true end
      local e = (tx - cx) * nx + (ty - cy) * ny + (tz - cz) * nz
      if e < 0 then tx, ty, tz = tx - nx * e, ty - ny * e, tz - nz * e end
    end
    x[i], y[i], z[i] = cx, cy, cz
    plane[i] = hit or false
  end
  return new
end

function Body:_step(world)
  local x, y, z, ox, oy, oz, vx, vy, vz, plane = self.x, self.y, self.z, self.ox, self.oy, self.oz, self.vx, self.vy, self.vz, self.plane
  -- in the air it flies, on the ground limbs are heavy, and after a while it has to come to rest
  local slow = self.touching == 0 and 0.998 or math.max(0.7, 0.97 - math.max(0, self.age - 3) * 0.06)
  for i = 1, N do
    ox[i], oy[i], oz[i] = x[i], y[i], z[i]
    vy[i] = vy[i] - GRAVITY * DT
    vx[i], vy[i], vz[i] = vx[i] * slow, vy[i] * slow, vz[i] * slow
    x[i], y[i], z[i] = x[i] + vx[i] * DT, y[i] + vy[i] * DT, z[i] + vz[i] * DT
  end
  for _ = 1, ROUNDS do self:_solve() end
  -- the middles of the limbs: what holds them back holds both ends
  if world then
    for _, m in ipairs(MIDDLES) do
      local a, b = m[1], m[2]
      local ax, ay, az = (ox[a] + ox[b]) / 2, (oy[a] + oy[b]) / 2, (oz[a] + oz[b]) / 2
      local bx, by, bz = (x[a] + x[b]) / 2, (y[a] + y[b]) / 2, (z[a] + z[b]) / 2
      local f, nx, ny, nz = sweep(world, m[3], ax, ay, az, bx, by, bz, self.but)
      if f then
        local e = -((bx - ax) * nx + (by - ay) * ny + (bz - az) * nz) * (1 - f) + (f == 0 and 0.002 or 0)
        if e > 0 then
          x[a], y[a], z[a] = x[a] + nx * e, y[a] + ny * e, z[a] + nz * e
          x[b], y[b], z[b] = x[b] + nx * e, y[b] + ny * e, z[b] + nz * e
        end
      end
    end
  end
  -- a point that something stops all at once holds back the rest of the body: then once more, from where they are
  if self:_place(world, ox, oy, oz) then
    local fx, fy, fz = self.fx, self.fy, self.fz
    for i = 1, N do fx[i], fy[i], fz[i] = x[i], y[i], z[i] end
    for _ = 1, ROUNDS do self:_solve() end
    self:_place(world, fx, fy, fz)
  end
  self.touching = 0
  local fastest = 0
  for i = 1, N do
    local wx, wy, wz = (x[i] - ox[i]) / DT, (y[i] - oy[i]) / DT, (z[i] - oz[i]) / DT
    local hit = plane[i]
    if hit then
      self.touching = self.touching + 1
      local nx, ny, nz = hit[1], hit[2], hit[3]
      local vn = wx * nx + wy * ny + wz * nz
      wx, wy, wz = wx - nx * vn, wy - ny * vn, wz - nz * vn
      local along = math.sqrt(wx * wx + wy * wy + wz * wz)
      local keep = along < 0.2 and ny > 0.7 and 0 or 0.75
      wx, wy, wz = wx * keep, wy * keep, wz * keep
    end
    local v = math.sqrt(wx * wx + wy * wy + wz * wz)
    if v > TOP then wx, wy, wz = wx / v * TOP, wy / v * TOP, wz / v * TOP end
    if v > fastest then fastest = v end
    vx[i], vy[i], vz[i] = wx, wy, wz
  end
  -- The limits of the joints push, and would throw a body up again that has just come down: it never has more energy than before
  local moving, high = 0, 0
  for i = 1, N do
    local m = 1 / EASY[i]
    moving, high = moving + m * (vx[i] * vx[i] + vy[i] * vy[i] + vz[i] * vz[i]) / 2, high + m * GRAVITY * y[i]
  end
  if self.energy and moving + high > self.energy and moving > 0 then
    local k = math.sqrt(math.max(0, self.energy - high) / moving)
    for i = 1, N do vx[i], vy[i], vz[i] = vx[i] * k, vy[i] * k, vz[i] * k end
    moving = moving * k * k
  end
  self.energy = moving + high
  self.age = self.age + DT
  self.quiet = fastest < STILL and self.quiet + DT or 0
  if self.touching > 0 and (self.quiet > QUIET or self.age > LONGEST) or y[PELVIS] < self.bottom then self.asleep = true end
end

-- dt seconds go by. True when anything may have moved
function Body:update(world, dt)
  if self.asleep then
    -- does it still lie on something? A crate may have been taken away
    self.checked = self.checked + dt
    if self.checked < 0.5 or not world or self.y[PELVIS] < self.bottom then return false end
    self.checked = 0
    for i = 1, N do
      if self.plane[i] and sweep(world, RADIUS[i] * 0.9, self.x[i], self.y[i], self.z[i], self.x[i], self.y[i] - 0.06, self.z[i], self.but) then return false end
    end
    self.asleep, self.age, self.quiet, self.due, self.energy = false, 0, 0, 0, nil
    for i = 1, N do self.vx[i], self.vy[i], self.vz[i] = 0, 0, 0 end
  end
  self.due = math.min(self.due + dt, DT * 4)
  while self.due >= DT and not self.asleep do
    self.due = self.due - DT
    self:_step(world)
  end
  return true
end

-- where a point is now, between two steps
function Body:at(i)
  local k = self.asleep and 1 or self.due / DT
  return self.ox[i] + (self.x[i] - self.ox[i]) * k, self.oy[i] + (self.y[i] - self.oy[i]) * k, self.oz[i] + (self.z[i] - self.oz[i]) * k
end

---------------------------------------------------------------------------
-- on an avatar
---------------------------------------------------------------------------
local BONES = { pelvis = 'hips', head = 'head', lArm = 'lArm', lElbow = 'lForeArm', lHand = 'lHand', rArm = 'rArm', rElbow = 'rForeArm', rHand = 'rHand',
  lHip = 'lUpLeg', lKnee = 'lLeg', lFoot = 'lFoot', rHip = 'rUpLeg', rKnee = 'rLeg', rFoot = 'rFoot' }

local Rig = {}
Rig.__index = Rig

local function vector(t) return vec3(t[1], t[2], t[3]) end
local function frame(right, up) -- the rotation whose x is right and whose y is nearest to up
  local r = right:normalize()
  local b = r:cross(up):normalize()
  local u = b:cross(r)
  return quat(mat4(r.x, r.y, r.z, 0, u.x, u.y, u.z, 0, b.x, b.y, b.z, 0, 0, 0, 0, 1):getOrientation())
end
local function keep(q) return { q.x, q.y, q.z, q.w } end
local function q4(t) return quat.pack(t[1], t[2], t[3], t[4]) end

-- one avatar takes the pose another one of the same model has
function ragdoll.copyPose(from, to)
  for i = 1, from.model:getNodeCount() do to.model:setNodeTransform(i, mat4(from.model:getNodeTransform(i, 'parent'))) end
end

-- inst: an avatar that has the pose of the moment (its own copy), matrix: how it is drawn. nil without the bones for it
function ragdoll.rig(world, inst, matrix, velocity, push)
  local e, model = inst.e, inst.model
  local rig = e.rig
  for _, bone in pairs(BONES) do if not rig[bone] then return nil end end
  local m = mat4(matrix)
  local size = m:getScale()
  local mq = quat(m:getOrientation())
  local points = {}
  for i, name in ipairs(NAMES) do
    if BONES[name] then points[i] = { (m * vec3(model:getNodePosition(rig[BONES[name]], 'root'))):unpack() } end
  end
  -- the ball of the head is around its middle, the bone is where the neck ends
  local up = mq * quat(model:getNodeOrientation(rig.head, 'root')) * e.rest.head.wq:conjugate() * vec3(0, 1, 0)
  local neck = points[HEAD]
  local hx, hy, hz = neck[1] + up.x * 0.1, neck[2] + up.y * 0.1, neck[3] + up.z * 0.1
  points[HEAD] = { hx, hy, hz }
  -- the toes: ahead of the ankle and as low as they are at rest
  for k = 0, 1 do
    local key = k == 0 and 'lFoot' or 'rFoot'
    local q = mq * quat(model:getNodeOrientation(rig[key], 'root')) * e.rest[key].wq:conjugate()
    local _, ay = e.template:getNodePosition(rig[key], 'root')
    local o = q * vec3(0, -math.max(0, ay * size + (e.footOffset or 0) * size / e.scale - 0.045), (e.forward or 1) * 0.13)
    local f = points[LFOOT + k * 4]
    points[LTOE + k * 4] = { f[1] + o.x, f[2] + o.y, f[3] + o.z }
  end
  local r = setmetatable({ inst = inst, matrix = lovr.math.newMat4(m), points = points }, Rig)
  r.inverse = lovr.math.newMat4(mat4(m):invert())
  r.turn = keep(mq)
  r.was = {}
  for _, key in ipairs { 'hips', 'spine', 'chest', 'neck', 'head', 'lArm', 'lForeArm', 'rArm', 'rForeArm', 'lUpLeg', 'lLeg', 'lFoot', 'rUpLeg', 'rLeg', 'rFoot' } do
    if rig[key] then r.was[key] = keep(mq * quat(model:getNodeOrientation(rig[key], 'root'))) end
  end
  -- the hips are the only bone that is moved: from the body's space to that of their parent
  local own = mat4(model:getNodeTransform(rig.hips, 'parent'))
  r.hipsIn = lovr.math.newMat4(own * mat4(model:getNodeTransform(rig.hips, 'root')):invert() * r.inverse)
  r.body = ragdoll.new(world, points, velocity, push)
  local P = function(i) return vector(points[i]) end
  local spine = (P(LARM) + P(RARM)) / 2 - P(PELVIS)
  r.pelvis0, r.chest0 = keep(frame(P(RHIP) - P(LHIP), spine)), keep(frame(P(RARM) - P(LARM), spine))
  r:pose()
  return r
end

-- turn a bone to an orientation in the world, whatever its parents do
local function set(self, key, q)
  local model, node = self.inst.model, self.inst.e.rig[key]
  if not node or not self.was[key] then return end
  local parent = quat(model:getNodeOrientation(node, 'root')) * quat(model:getNodeOrientation(node, 'parent')):conjugate()
  local l = (q4(self.turn) * parent):conjugate() * q * q4(self.was[key])
  model:setNodeOrientation(node, { l.x, l.y, l.z, l.w })
end

function Rig:pose()
  local b, points = self.body, self.points
  local P = function(i) return vec3(b:at(i)) end
  local W = function(i) return vector(points[i]) end
  local spine = (P(LARM) + P(RARM)) / 2 - P(PELVIS)
  local pelvis = frame(P(RHIP) - P(LHIP), spine) * q4(self.pelvis0):conjugate()
  local chest = frame(P(RARM) - P(LARM), spine) * q4(self.chest0):conjugate()
  local at = self.hipsIn * P(PELVIS)
  self.inst.model:setNodePosition(self.inst.e.rig.hips, at.x, at.y, at.z)
  set(self, 'hips', pelvis)
  set(self, 'spine', quat(pelvis):slerp(chest, 0.5))
  set(self, 'chest', chest)
  -- each limb turns with what it hangs on and then the shortest way to where it points
  local function limb(from, i, j)
    local was, now = from * (W(j) - W(i)):normalize(), (P(j) - P(i)):normalize()
    return quat.between(was, now) * from
  end
  local mid, mid0 = (P(LARM) + P(RARM)) / 2, (W(LARM) + W(RARM)) / 2
  local head = quat.between(chest * (W(HEAD) - mid0):normalize(), (P(HEAD) - mid):normalize()) * chest
  set(self, 'neck', quat(chest):slerp(head, 0.5))
  set(self, 'head', head)
  for k = 0, 1 do
    local side = k == 0 and 'l' or 'r'
    local a, h = LARM + k * 3, LHIP + k * 4
    local arm = limb(chest, a, a + 1)
    set(self, side .. 'Arm', arm)
    set(self, side .. 'ForeArm', limb(arm, a + 1, a + 2))
    local thigh = limb(pelvis, h, h + 1)
    set(self, side .. 'UpLeg', thigh)
    local shin = limb(thigh, h + 1, h + 2)
    set(self, side .. 'Leg', shin)
    set(self, side .. 'Foot', limb(shin, h + 2, h + 3))
  end
end

function Rig:update(world, dt) if self.body:update(world, dt) then self:pose() end end

return ragdoll
