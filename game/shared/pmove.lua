-- Player movement, Quake/Source style. Pure function of (state, cmd, dt, world) so the
-- server (authoritative) and the client (prediction) produce the same result.
--
-- state: { x, y, z (feet), vx, vy, vz, onground, jumpheld, ducked }
-- cmd:   { buttons, yaw, forward, side }
local proto = require 'shared.proto'
local hook = require 'lib.hook'

local pm = {}

pm.RADIUS = 0.3
pm.HEIGHT = 1.8
pm.EYE = 1.62
pm.DUCK_HEIGHT = 1.15 -- crouching (+duck, Ctrl)
pm.DUCK_EYE = 0.98
pm.DUCK_SPEED = 0.4 -- move speed scale while crouched
pm.STEP = 0.4
pm.SKIN = 0.005
pm.FILTER = 'world prop' -- level.load adds 'clip' (walls for people only) on maps from a file

-- Water: the lake is a disc (pm.water, set by level.load from the level def; nil on waterless maps).
-- A body in the water gets buoyancy (pm.SWIM.buoy > 1 floats you), jump swims up, duck sinks, and
-- movement is slower and dragged. It is pure math on the shared state, so server and client
-- prediction agree. Tunables here are not replicated: both sides run the same constants.
pm.water = nil
pm.SWIM = { buoy = 1.3, drag = 2.0, up = 3.0, down = 2.2, speed = 0.5 }

-- Maps from a file (shared/bigmap.lua) bring pools (volumes of water), ladders (boxes) and gates (volume -> where it
-- leads) instead. level.load sets all of them, empty for the other maps.
pm.pools, pm.ladders, pm.gates = {}, {}, {}
pm.CLIMB = 3.0 -- m/s on a ladder

-- does a body from y up to y + tall touch this volume?
local function touches(v, x, y, z, tall, slack)
  return y < v.Y and y + tall > v.y and v:has(x, math.max(v.y, math.min(v.Y, y)), z, slack)
end

-- how high the water stands there for a body (or a prop) with its feet at y, or nil: in no water
function pm.surface(x, y, z, tall)
  local w = pm.water
  if w and y < w.level then
    local dx, dz = x - w.cx, z - w.cz
    if dx * dx + dz * dz < w.radius * w.radius then return w.level end
  end
  local pools = pm.pools
  if #pools == 0 then return nil end
  local top
  for i = 1, #pools do
    local v = pools[i]
    if (not top or v.Y > top) and touches(v, x, y, z, tall or 0) then top = v.Y end
  end
  if not top then return nil end
  for _ = 1, 4 do -- pools stand on each other
    local more = top
    for i = 1, #pools do if pools[i].Y > more and pools[i]:has(x, top + 0.02, z) then more = pools[i].Y end end
    if more == top then break end
    top = more
  end
  return top
end

-- Lifts (the vortex addon): upright cylinders { x, y, z (base center), r, h } that float a body up at about
-- LIFT.up m/s, swirling it around the axis and drawing it gently inward. Also pure math on shared state: the
-- addon keeps pm.lifts the same on the server and every client. Walking or jumping into one lifts you off; near
-- the top it throws you outward; holding duck drops you out.
pm.lifts = {}
pm.LIFT = { up = 3.0, accel = 3.0, swirl = 2.5, pull = 1.2, fling = 4.0 }
local function liftAt(s)
  for _, L in ipairs(pm.lifts) do
    local dx, dz = s.x - L.x, s.z - L.z
    if s.y >= L.y - 0.5 and s.y < L.y + L.h and dx * dx + dz * dz < L.r * L.r then return L, dx, dz end
  end
end

-- tunables (overridden from replicated convars)
pm.params = {
  gravity = 16,
  speed = 4.5,       -- walk
  runspeed = 7.5,    -- +speed (shift)
  accel = 10,
  airaccel = 12,
  airspeedcap = 0.8, -- Source's 30u air wishspeed cap -> strafe jumping works
  friction = 5,
  stopspeed = 2.5,
  jumpspeed = 5.6,
  maxspeed = 30,
  hopspeed = nil,    -- set by addons/bunnyhop: how fast anything but a fall may be instead of maxspeed
}

function pm.height(s) return s and s.ducked and pm.DUCK_HEIGHT or pm.HEIGHT end
function pm.eye(s) return s and s.ducked and pm.DUCK_EYE or pm.EYE end

local shapes = setmetatable({}, { __mode = 'k' })
local duckShapes = setmetatable({}, { __mode = 'k' })
local function capsule(world, ducked)
  local cache = ducked and duckShapes or shapes
  local s = cache[world]
  if not s then
    s = lovr.physics.newCapsuleShape(pm.RADIUS, (ducked and pm.DUCK_HEIGHT or pm.HEIGHT) - 2 * pm.RADIUS)
    cache[world] = s
  end
  return s
end
pm.capsule = capsule

local HALF, DUCK_HALF = pm.HEIGHT / 2, pm.DUCK_HEIGHT / 2
local ROT_A, ROT_X, ROT_Y, ROT_Z = math.pi / 2, 1, 0, 0 -- lovr capsules are Z aligned; stand it up

-- cast the player capsule from feet position by (dx,dy,dz). returns fraction, nx, ny, nz, collider
local function cast(world, x, y, z, dx, dy, dz, ducked)
  local half = ducked and DUCK_HALF or HALF
  local collider, shape, px, py, pz, nx, ny, nz, tri, frac = world:shapecast(capsule(world, ducked),
    x, y + half, z, x + dx, y + half + dy, z + dz, ROT_A, ROT_X, ROT_Y, ROT_Z, pm.FILTER)
  if not collider then return 1 end
  -- normals of mesh triangles can face either way; make it oppose the motion
  if nx * dx + ny * dy + nz * dz > 0 then nx, ny, nz = -nx, -ny, -nz end
  -- On the edge of a solid piece the normal may be that of its other face: the top of a wall, or the underside of a
  -- ladder's rung, while we rise along it, or the front of a step we come down on, and it would hold us there. A round
  -- body touches along the way from the contact to its axis: when the normal is not that way, that way is the normal.
  local ax, ay, az = x + dx * frac - px, y + dy * frac + pm.RADIUS - py, z + dz * frac - pz
  ay = ay + math.max(0, math.min(2 * half - 2 * pm.RADIUS, -ay))
  local l = math.sqrt(ax * ax + ay * ay + az * az)
  if l > 1e-4 and nx * ax + ny * ay + nz * az < 0.97 * l and shape:getType() ~= 'mesh' then nx, ny, nz = ax / l, ay / l, az / l end
  return frac, nx, ny, nz, collider, px, py, pz
end
pm.cast = cast

-- push the capsule out of anything it overlaps (spawning inside props etc)
local function unstick(world, s)
  for _ = 1, 4 do
    local collider, shape, px, py, pz, nx, ny, nz, tri, depth = world:overlapShape(capsule(world, s.ducked),
      s.x, s.y + (s.ducked and DUCK_HALF or HALF), s.z, ROT_A, ROT_X, ROT_Y, ROT_Z, 0, pm.FILTER)
    if not collider or not depth or depth <= 1e-4 then return end
    -- penetration axis moves shape 2 out; we move ourselves the other way
    local len = math.sqrt(nx * nx + ny * ny + nz * nz)
    if len < 1e-6 then nx, ny, nz, len = 0, 1, 0, 1 end
    s.x = s.x - nx / len * (depth + pm.SKIN)
    s.y = s.y - ny / len * (depth + pm.SKIN)
    s.z = s.z - nz / len * (depth + pm.SKIN)
  end
end
pm.unstick = unstick

-- would a standing (or crouched) player at feet x,y,z overlap anything?
local function blocked(world, x, y, z, ducked)
  local collider, _, _, _, _, _, _, _, _, depth = world:overlapShape(capsule(world, ducked),
    x, y + (ducked and DUCK_HALF or HALF), z, ROT_A, ROT_X, ROT_Y, ROT_Z, 0, pm.FILTER)
  return collider ~= nil and (depth or 1) > 1e-3
end

-- Source style crouch: on the ground the head comes down; in the air the feet come up (crouch jumps).
-- Standing up needs room above (or, in the air, below).
local function duck(world, s, want)
  local diff = pm.HEIGHT - pm.DUCK_HEIGHT
  if want and not s.ducked then
    s.ducked = true
    if not s.onground then s.y = s.y + diff end
  elseif not want and s.ducked then
    if not s.onground and not blocked(world, s.x, s.y - diff, s.z, false) then
      s.ducked = false
      s.y = s.y - diff
    elseif not blocked(world, s.x, s.y, s.z, false) then
      s.ducked = false
    end
  end
end
pm.duck = duck

local function clip(vx, vy, vz, nx, ny, nz, overbounce)
  local back = (vx * nx + vy * ny + vz * nz) * overbounce
  return vx - nx * back, vy - ny * back, vz - nz * back
end

-- Move with collide-and-slide for dt. Returns list of touched colliders.
local function slideMove(world, s, dt, touched)
  local timeLeft = dt
  local planes = {}
  local ovx, ovy, ovz = s.vx, s.vy, s.vz
  for bump = 1, 4 do
    local dx, dy, dz = s.vx * timeLeft, s.vy * timeLeft, s.vz * timeLeft
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len < 1e-7 then break end
    local frac, nx, ny, nz, collider = cast(world, s.x, s.y, s.z, dx, dy, dz, s.ducked)
    -- a cast that starts touching a surface we move along (not into) reports a hit at 0: that contact
    -- must not block, or we hang in the air next to a crate (the stuck-on-crate bug)
    if frac < 1 and (nx * dx + ny * dy + nz * dz) / len > -0.02 then frac = 1 end
    if frac >= 1 then
      s.x, s.y, s.z = s.x + dx, s.y + dy, s.z + dz
      break
    end
    if touched and collider then touched[#touched + 1] = { collider, nx, ny, nz } end
    -- move up to the hit, keeping a small skin distance
    local move = math.max(0, frac * len - pm.SKIN) / len
    s.x, s.y, s.z = s.x + dx * move, s.y + dy * move, s.z + dz * move
    timeLeft = timeLeft * (1 - frac)

    -- the same plane again (Quake 3: "nudge" out along it) instead of a zero-length crease that stops us
    local same = false
    for i = 1, #planes do
      local p = planes[i]
      if nx * p[1] + ny * p[2] + nz * p[3] > 0.99 then same = true break end
    end
    if same then
      s.vx, s.vy, s.vz = s.vx + nx * 0.05, s.vy + ny * 0.05, s.vz + nz * 0.05
      ovx, ovy, ovz = s.vx, s.vy, s.vz
      goto continue
    end
    planes[#planes + 1] = { nx, ny, nz }
    -- clip velocity against all planes (Quake PM_SlideMove)
    local vx, vy, vz = clip(ovx, ovy, ovz, nx, ny, nz, 1.001)
    for i = 1, #planes - 1 do
      local p = planes[i]
      if vx * p[1] + vy * p[2] + vz * p[3] < 0 then
        -- crease between two planes: slide along their cross product
        local cx = ny * p[3] - nz * p[2]
        local cy = nz * p[1] - nx * p[3]
        local cz = nx * p[2] - ny * p[1]
        local cl = math.sqrt(cx * cx + cy * cy + cz * cz)
        if cl < 1e-6 then vx, vy, vz = 0, 0, 0 break end
        cx, cy, cz = cx / cl, cy / cl, cz / cl
        local d = ovx * cx + ovy * cy + ovz * cz
        vx, vy, vz = cx * d, cy * d, cz * d
        break
      end
    end
    s.vx, s.vy, s.vz = vx, vy, vz
    ovx, ovy, ovz = vx, vy, vz
    if vx * vx + vy * vy + vz * vz < 1e-8 then break end
    ::continue::
  end
end

-- Quake's step-slide: try normal move, and try stepping up STEP then down; keep the farther one.
local function stepSlideMove(world, s, dt, touched)
  local sx, sy, sz, svx, svy, svz = s.x, s.y, s.z, s.vx, s.vy, s.vz
  slideMove(world, s, dt, touched)
  local dx, dz = s.x - sx, s.z - sz
  local downDist = dx * dx + dz * dz
  local dnx, dny, dnz, dnvx, dnvy, dnvz = s.x, s.y, s.z, s.vx, s.vy, s.vz

  if not s.onground then return end

  -- step up
  local up = cast(world, sx, sy, sz, 0, pm.STEP, 0, s.ducked)
  local stepUp = math.max(0, up * pm.STEP - pm.SKIN)
  if stepUp < 0.02 then return end
  local t = { x = sx, y = sy + stepUp, z = sz, vx = svx, vy = svy, vz = svz, ducked = s.ducked }
  slideMove(world, t, dt, nil)
  -- step back down
  local down, nx, ny, nz = cast(world, t.x, t.y, t.z, 0, -(stepUp + pm.STEP), 0, s.ducked)
  if down < 1 and ny < 0.7 then
    -- The rounded bottom came down on the edge of a step, and that looks like a steep slope: at a walk's speed one never got
    -- up a stair whose steps are that high. Some centimetres further on it stands on the step itself.
    local l = math.sqrt(svx * svx + svz * svz)
    for d = 0.03, 0.121, 0.03 do
      if l < 0.01 then break end
      local f = { x = t.x, y = t.y, z = t.z, vx = svx / l * d / dt, vy = 0, vz = svz / l * d / dt, ducked = s.ducked }
      slideMove(world, f, dt, nil)
      local d2, nx2, ny2, nz2 = cast(world, f.x, f.y, f.z, 0, -(stepUp + pm.STEP), 0, s.ducked)
      if d2 < 1 and ny2 >= 0.7 and t.y - d2 * (stepUp + pm.STEP) > sy + 0.02 then t.x, t.z, down, nx, ny, nz = f.x, f.z, d2, nx2, ny2, nz2 break end
    end
  end
  if down < 1 then
    if ny < 0.7 then return end -- would land on a steep slope, keep the plain move
    t.y = t.y - math.max(0, down * (stepUp + pm.STEP) - pm.SKIN)
  else
    t.y = t.y - (stepUp + pm.STEP)
  end
  local ux, uz = t.x - sx, t.z - sz
  if ux * ux + uz * uz > downDist + 1e-6 then
    s.x, s.y, s.z = t.x, t.y, t.z
    s.vx, s.vz = t.vx, t.vz
  else
    s.x, s.y, s.z, s.vx, s.vy, s.vz = dnx, dny, dnz, dnvx, dnvy, dnvz
  end
end

local function categorize(world, s)
  s.edgeX, s.edgeZ = nil, nil
  if s.vy > 2.5 then s.onground = false return end
  local frac, nx, ny, nz, collider = cast(world, s.x, s.y, s.z, 0, -0.06, 0, s.ducked)
  -- the rounded bottom resting on a prop's edge gives a slanted normal: still standing on it
  -- (otherwise you hover there, unable to jump or fall off: the old stuck-on-a-crate bug)
  local minNy = (collider and collider:getTag() == 'prop') and 0.3 or 0.7
  if frac < 1 and ny < minNy and ny > 0.02 then
    -- resting on an edge too steep to stand on: remember which way is off it (pm.move slides us off)
    local hl = math.sqrt(nx * nx + nz * nz)
    if hl > 1e-4 then s.edgeX, s.edgeZ = nx / hl, nz / hl end
  end
  if frac < 1 and ny >= minNy then
    s.onground = true
    s.gnx, s.gny, s.gnz = nx, ny, nz
    s.groundCollider = collider
    -- settle onto the ground
    s.y = s.y - math.max(0, frac * 0.06 - pm.SKIN)
  else
    s.onground = false
    s.groundCollider = nil
  end
end
pm.categorize = categorize

local function accelerate(s, wx, wz, wishspeed, accel, dt)
  local current = s.vx * wx + s.vz * wz
  local add = wishspeed - current
  if add <= 0 then return end
  local amount = math.min(accel * dt * wishspeed, add)
  s.vx = s.vx + amount * wx
  s.vz = s.vz + amount * wz
end

local function airAccelerate(s, wx, wz, wishspeed, accel, dt, cap)
  local wishspd = math.min(wishspeed, cap)
  local current = s.vx * wx + s.vz * wz
  local add = wishspd - current
  if add <= 0 then return end
  local amount = math.min(accel * wishspeed * dt, add)
  s.vx = s.vx + amount * wx
  s.vz = s.vz + amount * wz
end

local function friction(s, dt, p)
  local speed = math.sqrt(s.vx * s.vx + s.vz * s.vz)
  if speed < 0.01 then s.vx, s.vz = 0, 0 return end
  local control = math.max(speed, p.stopspeed)
  local drop = control * p.friction * dt
  local newspeed = math.max(0, speed - drop) / speed
  s.vx, s.vz = s.vx * newspeed, s.vz * newspeed
end

-- forward vector for yaw (yaw 0 looks down -Z, positive yaw turns left like lovr's quat(yaw, 0,1,0))
function pm.forward(yaw) return -math.sin(yaw), -math.cos(yaw) end
function pm.right(yaw) return math.cos(yaw), -math.sin(yaw) end

-- Run one tick of movement. Returns list of touched colliders (server pushes props).
-- where a player's shots and use start: the eye, or the VR hand (cmd.aimx/y/z, up to a meter and a bit from the eye)
function pm.aimOrigin(s, cmd)
  local x, y, z = s.x, s.y + pm.eye(s), s.z
  if cmd and cmd.aimx then x, y, z = x + cmd.aimx, y + cmd.aimy, z + cmd.aimz end
  return x, y, z
end

pm.ROOM_MAX = 0.12 -- meters of room-scale walking per tick (8 m/s at 66 ticks): more is dropped

-- VR room-scale: the head walked (dx, dz) in the room this tick. Move the player along, sliding along and stepping
-- up like walking, so walls still stop them (the client then pulls the view back).
local function roomMove(world, s, dx, dz, dt, touched)
  local l = math.sqrt(dx * dx + dz * dz)
  if l < 1e-5 or l > pm.ROOM_MAX then return end
  if s.noclip then s.x, s.z = s.x + dx, s.z + dz return end
  local vx, vy, vz = s.vx, s.vy, s.vz
  s.vx, s.vy, s.vz = dx / dt, 0, dz / dt
  if s.onground then stepSlideMove(world, s, dt, touched) else slideMove(world, s, dt, touched) end
  s.vx, s.vy, s.vz = vx, vy, vz
end

local function ladderAt(s)
  local reach = pm.RADIUS + 0.05
  for _, b in ipairs(pm.ladders) do
    if s.y < b.Y and s.y + pm.height(s) > b.y and s.x > b.x - reach and s.x < b.X + reach and s.z > b.z - reach and s.z < b.Z + reach then
      return b
    end
  end
end
pm.ladderAt = ladderAt

-- on a ladder: forward climbs, or goes down when looking down; jumping lets go. False: walk as usual
local function climb(world, s, cmd, wx, wz, dt, p, touched)
  if #pm.ladders == 0 or bit.band(cmd.buttons, proto.IN_JUMP) ~= 0 then return false end
  local b = ladderAt(s)
  if not b then return false end
  local look = math.sin(cmd.pitch or 0)
  if cmd.pose then look = 2 * (cmd.pose[7] * cmd.pose[4] - cmd.pose[5] * cmd.pose[6]) end -- VR: the pitch is the hand's; look with the head
  local up = cmd.forward * (look < -0.35 and -1 or 1) * pm.CLIMB
  if s.onground then
    local tx, tz = (b.x + b.X) / 2 - s.x, (b.z + b.Z) / 2 - s.z
    if up <= 0 or wx * tx + wz * tz <= 0 then return false end -- walks past, or steps off
    s.onground = false
  end
  local speed = math.min(p.speed, 1.5)
  s.vx, s.vy, s.vz = wx * speed, up, wz * speed
  slideMove(world, s, dt, touched)
  return true
end

-- the map's teleports, here so that the client knows as soon as the server. s.warped: it happened in this move
local function passGates(s)
  for _, g in ipairs(pm.gates) do
    if touches(g.volume, s.x, s.y, s.z, pm.height(s), pm.RADIUS) then
      s.x, s.y, s.z = g.x, g.y, g.z
      s.vx, s.vy, s.vz = 0, 0, 0
      s.onground = false
      s.warped = true
      return
    end
  end
end

-- who: the player on the server, nil on the client (there it is always the local player)
function pm.move(world, s, cmd, dt, p, who)
  p = p or pm.params
  local touched = {}
  s.warped = nil

  if s.dead then s.ducked = false return touched end

  if s.noclip then
    if cmd.roomx then roomMove(world, s, cmd.roomx, cmd.roomz, dt, touched) end
    local fx, fz = pm.forward(cmd.yaw)
    local rx, rz = pm.right(cmd.yaw)
    local cp = math.cos(cmd.pitch or 0)
    local sp = math.sin(cmd.pitch or 0)
    local speed = (bit.band(cmd.buttons, proto.IN_SPEED) ~= 0) and p.runspeed * 3 or p.runspeed
    s.vx = (fx * cp * cmd.forward + rx * cmd.side) * speed
    s.vz = (fz * cp * cmd.forward + rz * cmd.side) * speed
    s.vy = sp * cmd.forward * speed
    if bit.band(cmd.buttons, proto.IN_JUMP) ~= 0 then s.vy = s.vy + speed end
    s.x, s.y, s.z = s.x + s.vx * dt, s.y + s.vy * dt, s.z + s.vz * dt
    s.onground = false
    s.ducked = false
    return touched
  end

  duck(world, s, bit.band(cmd.buttons, proto.IN_DUCK) ~= 0)
  unstick(world, s)
  categorize(world, s)
  -- water: the fraction of the body under its surface (0 dry, 1 fully under). Feet are s.y
  local sub = 0
  local h = pm.height(s)
  local top = pm.surface(s.x, s.y, s.z, h)
  if top then sub = math.max(0, math.min(1, (top - s.y) / h)) end
  if cmd.roomx then roomMove(world, s, cmd.roomx, cmd.roomz, dt, touched) end

  -- wish direction
  local fx, fz = pm.forward(cmd.yaw)
  local rx, rz = pm.right(cmd.yaw)
  local wx = fx * cmd.forward + rx * cmd.side
  local wz = fz * cmd.forward + rz * cmd.side
  local wl = math.sqrt(wx * wx + wz * wz)
  local running = bit.band(cmd.buttons, proto.IN_SPEED) ~= 0
  local wishspeed = (running and p.runspeed or p.speed) * math.min(wl, 1)
  if s.ducked then wishspeed = wishspeed * pm.DUCK_SPEED end
  if sub > 0 then wishspeed = wishspeed * (1 - pm.SWIM.speed * sub) end
  if wl > 1e-6 then wx, wz = wx / wl, wz / wl end

  local jump = bit.band(cmd.buttons, proto.IN_JUMP) ~= 0
  local duckHeld = bit.band(cmd.buttons, proto.IN_DUCK) ~= 0

  if climb(world, s, cmd, wx, wz, dt, p, touched) then
    s.jumpheld = jump
    if #pm.gates > 0 then passGates(s) end
    return touched
  end

  local lift, ldx, ldz = liftAt(s)
  if duckHeld then lift = nil end -- duck drops you out
  if lift and s.onground then
    s.onground = false
    s.vy = math.max(s.vy, 1)
  end

  -- GMod's Move: addons may change the state before the jump and the friction. The client runs it again for every
  -- unconfirmed command, so change nothing but the state here; the Tick and PlayerPostMove hooks see each move once
  hook.Run('Move', who, s, cmd, world)

  if s.onground then
    if jump and not s.jumpheld then
      s.onground = false
      s.vy = p.jumpspeed
      s.jumpheld = true
    else
      friction(s, dt, p)
    end
  end
  if not jump then s.jumpheld = false end

  if s.onground then
    accelerate(s, wx, wz, wishspeed, p.accel, dt)
    s.vy = 0
    -- follow the ground plane so we don't bounce down slopes
    local gnx, gny, gnz = s.gnx or 0, s.gny or 1, s.gnz or 0
    s.vy = -(s.vx * gnx + s.vz * gnz) / gny
    stepSlideMove(world, s, dt, touched)
    -- stick to ground when walking down
    if s.vy <= 0.5 then
      local frac, nx, ny, nz = cast(world, s.x, s.y, s.z, 0, -pm.STEP, 0, s.ducked)
      if frac < 1 and ny >= 0.7 then
        s.y = s.y - math.max(0, frac * pm.STEP - pm.SKIN)
      end
    end
    s.vy = 0
  else
    if s.edgeX and s.vy <= 0 then
      -- hanging on a steep edge (the slide code can pin us in the crease): push off it
      local out = s.vx * s.edgeX + s.vz * s.edgeZ
      if out < 1.5 then s.vx, s.vz = s.vx + s.edgeX * (1.5 - out), s.vz + s.edgeZ * (1.5 - out) end
    end
    airAccelerate(s, wx, wz, wishspeed, p.airaccel, dt, p.airspeedcap)
    -- vertical acceleration: gravity in air; in water, buoyancy minus gravity, jump swims up,
    -- duck sinks, and water drag settles you into a bobbing float at the surface
    local ay = -p.gravity
    if sub > 0 then
      ay = p.gravity * (pm.SWIM.buoy * sub - 1)
      if jump then s.vy = pm.SWIM.up
      elseif duckHeld then s.vy = -pm.SWIM.down
      end
    end
    if lift then
      -- ease the vertical speed toward the lift's (gravity is cancelled), swirl around the axis, drift inward
      local L = pm.LIFT
      ay = (L.up - s.vy) * L.accel
      local d = math.sqrt(ldx * ldx + ldz * ldz)
      if d > 0.05 then
        -- around the axis at L.swirl m/s and inward at up to L.pull m/s (more at the rim), both eased toward
        local tx, tz = -ldz / d, ldx / d
        local nx, nz = -ldx / d, -ldz / d
        local kt = ((L.swirl - (s.vx * tx + s.vz * tz)) * L.accel) * dt
        -- near the top the vortex throws you out instead (otherwise you would bob up there forever)
        local inward = (s.y - lift.y) / lift.h > 0.85 and -L.fling or L.pull * d / lift.r
        local kn = ((inward - (s.vx * nx + s.vz * nz)) * L.accel) * dt
        s.vx, s.vz = s.vx + tx * kt + nx * kn, s.vz + tz * kt + nz * kn
      end
    end
    s.vy = s.vy + ay * dt * 0.5
    if sub > 0 then
      s.vy = s.vy / (1 + pm.SWIM.drag * dt)
      local kh = 1 / (1 + pm.SWIM.drag * 0.5 * dt)
      s.vx, s.vz = s.vx * kh, s.vz * kh
    end
    slideMove(world, s, dt, touched)
    s.vy = s.vy + ay * dt * 0.5
    if sub > 0 then s.vy = s.vy / (1 + pm.SWIM.drag * dt) end
  end

  -- clamp
  local sp = math.sqrt(s.vx * s.vx + s.vy * s.vy + s.vz * s.vz)
  local most = p.hopspeed and math.max(p.hopspeed, p.maxspeed) or p.maxspeed
  if sp > most then
    local k = most / sp
    s.vx, s.vy, s.vz = s.vx * k, s.vy * k, s.vz * k
  end
  if s.vy < -p.maxspeed then s.vy = -p.maxspeed end -- falls end at the same speed as ever

  if #pm.gates > 0 then passGates(s) end
  categorize(world, s)
  return touched
end

function pm.copy(s, into)
  into = into or {}
  for k, v in pairs(s) do into[k] = v end
  return into
end

return pm
