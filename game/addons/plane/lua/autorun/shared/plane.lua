-- Flyable plane: a prop you get into with E (press E near it, E again to leave), same mounting
-- pattern as the vehicles addon. The server drives it from the rider's look and keys: W/S throttle
-- and reverse thrust, the mouse (or headset) flies - the nose turns toward where you look, rate
-- limited by airflow so a parked plane has no controls - lift cancels gravity at CRUISE speed
-- (below it the plane sinks, so speed is how you climb and dive), jump air-brakes. The model is
-- registered by this shared file in both realms, so the prop snapshot matches; the mesh is
-- tools/make_plane.py's low-poly boxy airframe (addons/plane/assets/models/plane.glb).
local con = require 'shared.convar'
local proto = require 'shared.proto'
local props = require 'shared.props'
local su = require 'shared.util'

local planeModel = props.model('addons/plane/assets/models/plane.glb', 4.2)

-- tuning (forces are scaled by the collider's mass, so these are accelerations)
local PLANE_MASS = 600   -- kg; pinned like the car's, so collisions shape feel but not acceleration
local THRUST = 8         -- m/s^2 along the nose while W is held
local MAX_SPEED = 26      -- thrust cuts out above this
local CRUISE = 14        -- speed at which lift exactly cancels gravity
local DRAG = 0.10        -- 1/s velocity damping in air
local TURN_RATE = 3.0     -- nose-follows-the-look torque scale
local LEVEL_RATE = 2.5    -- wings-level torque scale
local ANG_DAMP = 1.5      -- angular velocity damping
local BRAKE = 3           -- jump-brake damping
local MOUNT_RANGE = 6.0   -- how close to press E to get in
local SEAT = { 0, 0.24, -0.55 } -- rider's feet in collider-local space: on the spine behind the wing
local G = 16 -- the world's gravity (server/main.lua runs the physics at -16, not 9.81)

if SERVER then
  util.AddNetworkString('plane_spawn')

  local planes = {}
  local lastButtons = {} -- player id -> buttons of the previous tick, for press edges (vehicles' pattern)

  local function spawnPlane(p, x, y, z, yaw)
    local pr, err = SV.spawnProp('model', nil, x, y, z, { model = planeModel, owner = p })
    if not pr then return nil, err end
    -- the model's front is +Z; the player's view at yaw looks along (-sin yaw, 0, -cos yaw),
    -- so face the plane the way they look: yaw + pi (the car's convention)
    pr.collider:setOrientation((yaw or 0) + math.pi, 0, 1, 0)
    pr.collider:setFriction(0.1)
    pr.collider:setAutomaticMass(false)
    pr.collider:setMass(PLANE_MASS)
    pr.printName = 'Plane'
    local v = { pr = pr, rider = nil }
    pr.plane = v
    planes[#planes + 1] = v
    return v
  end

  net.Receive('plane_spawn', function(len, p)
    local s = p.state
    if s.dead then return end
    local dx, dy, dz = su.viewDir(p.yaw or 0, 0)
    local v, err = spawnPlane(p, s.x + dx * 4, s.y + 0.6, s.z + dz * 4, p.yaw or 0)
    if not v then SV.notify(p, err, 'error') end
  end)

  con.cmd('spawnplane', function(args, str)
    -- console/rcon: in front of the named player (args[1]), else the first ready player, else the origin
    local p
    if args[1] then
      for _, o in pairs(SV.players) do if o.name:lower():find(args[1]:lower(), 1, true) then p = o break end end
    else
      for _, o in pairs(SV.players) do if o.ready and not o.bot and not o.state.dead then p = o break end end
    end
    local x, y, z, yaw = 0, 0.6, 0, 0
    if p then
      local dx, dy, dz = su.viewDir(p.yaw or 0, 0)
      x, y, z = p.state.x + dx * 4, p.state.y + 0.6, p.state.z + dz * 4
      yaw = p.yaw or 0
    end
    local v, err = spawnPlane(nil, x, y, z, yaw)
    if not v then con.print('Error: ' .. tostring(err)) end
  end, 'Spawn a flyable plane in front of the first player')

  hook.Add('PropRemoved', 'plane', function(pr)
    local v = pr.plane
    if not v then return end
    for i, vv in ipairs(planes) do if vv == v then table.remove(planes, i) break end end
    if v.rider then v.rider.plane = nil v.rider = nil end
  end)

  hook.Add('PlayerDisconnected', 'plane', function(p)
    lastButtons[p.id] = nil
    for _, v in ipairs(planes) do if v.rider == p then v.rider = nil end end
  end)

  -- E on a plane is handled by the Tick hook below (mount/leave on the press edge); returning true
  -- here also stops main.lua from picking the plane up as a carried prop on the same press
  hook.Add('PlayerUse', 'plane', function(p, pr)
    if pr.plane then return true end
  end)

  local function dismount(p, why)
    local v = p.plane
    if not v then return end
    p.plane = nil
    v.rider = nil
    if why then SV.notify(p, why, 'info') end
  end

  hook.Add('Tick', 'plane', function(dt)
    -- mount / leave on the E press edge (the vehicles addon's edge pattern)
    for _, p in pairs(SV.players) do
      local b = p.buttons or 0
      local prev = lastButtons[p.id] or 0
      lastButtons[p.id] = b
      if bit.band(b, proto.IN_USE) ~= 0 and bit.band(prev, proto.IN_USE) == 0 and not p.state.dead then
        if p.plane then
          dismount(p, 'Left the plane')
        else
          local best, bestD
          local s = p.state
          for _, v in ipairs(planes) do
            local c = v.pr and v.pr.collider
            if c and not c:isDestroyed() then
              local cx, cy, cz = c:getPose()
              local d = math.sqrt((cx - s.x) ^ 2 + (cy - s.y) ^ 2 + (cz - s.z) ^ 2)
              if d < MOUNT_RANGE and (not bestD or d < bestD) then best, bestD = v, d end
            end
          end
          if best then
            best.rider = p
            p.plane = best
            SV.notify(p, 'Plane: W/S throttle, look to fly, jump brakes, E leaves', 'info')
          end
        end
      end
    end

    -- fly every ridden plane from the rider's last usercmd
    for _, v in ipairs(planes) do
      local p = v.rider
      local c = v.pr and v.pr.collider
      if p and p.state.dead then dismount(p) end -- died mid-flight: drop the rider
      p = v.rider
      if p and c and not c:isDestroyed() then
        local cmd = p.lastVcmd
        local throttle = cmd and cmd.forward or 0
        local brake = bit.band(p.buttons or 0, proto.IN_JUMP) ~= 0
        local mass = c:getMass()
        -- Jolt puts a resting body to sleep and applyForce does not wake it: keep it awake while ridden
        c:setAwake(true)
        local fx, fy, fz = c:getWorldVector(0, 0, 1) -- the nose
        local vx, vy, vz = c:getLinearVelocity()
        local sp = math.sqrt(vx * vx + vy * vy + vz * vz)
        local fspeed = vx * fx + vy * fy + vz * fz

        -- grounded takeoff assist: convex hulls on the terrain mesh shed their contacts when the
        -- drive force goes on, so while throttle is held and the ground is under the hull, lift
        -- cancels gravity and adds a climb; once airborne the normal flight model takes over
        local px, py, pz = c:getPosition()
        local ground = SV.world:raycast(px, py + 0.5, pz, px, py - 2.5, pz, 'world')
        local grounded = ground ~= nil and throttle > 0.1
        if grounded then
          c:applyForce(0, mass * (G + 2), 0)
        end

        if throttle > 0.1 then
          if fspeed < MAX_SPEED then c:applyForce(fx * THRUST * mass, fy * THRUST * mass, fz * THRUST * mass) end
        elseif throttle < -0.1 then
          c:applyForce(-fx * THRUST * 0.6 * mass, -fy * THRUST * 0.6 * mass, -fz * THRUST * 0.6 * mass)
        end
        -- lift cancels gravity at CRUISE speed and less below it (a stall sinks), plus air drag
        local lift = math.min(1, sp / CRUISE)
        c:applyForce(0, mass * G * lift, 0)
        c:applyForce(-vx * mass * DRAG, -vy * mass * DRAG, -vz * mass * DRAG)
        if brake then c:applyForce(-vx * mass * BRAKE, -vy * mass * BRAKE, -vz * mass * BRAKE) end

        if cmd then
          -- the nose follows the look: a torque about cross(nose, look) turns it that way,
          -- rate-limited by airflow (a parked plane has no controls)
          local air = math.min(1, sp / 6)
          local tx, ty, tz = su.viewDir(cmd.yaw or 0, cmd.pitch or 0)
          local ax = fy * tz - fz * ty
          local ay = fz * tx - fx * tz
          local az = fx * ty - fy * tx
          c:applyTorque(ax * TURN_RATE * mass * air, ay * TURN_RATE * mass * air, az * TURN_RATE * mass * air)
          -- wings level: the plane's right vector's height is the roll error
          local _, ry = c:getWorldVector(1, 0, 0)
          c:applyTorque(fx * ry * LEVEL_RATE * mass, fy * ry * LEVEL_RATE * mass, fz * ry * LEVEL_RATE * mass)
          local wx, wy, wz = c:getAngularVelocity()
          c:applyTorque(-wx * mass * ANG_DAMP, -wy * mass * ANG_DAMP, -wz * mass * ANG_DAMP)
        end
      end
    end
  end)

  -- the rider rides: override their position to the seat; remember their cmd for the fly
  hook.Add('PlayerTeleported', 'plane', function(p) dismount(p) end) -- or the seat would take them back
  hook.Add('PlayerPostMove', 'plane', function(p, cmd, dt)
    p.lastVcmd = cmd
    local v = p.plane
    if not v then return end
    local c = v.pr and v.pr.collider
    if not c or c:isDestroyed() then dismount(p) return end
    if p.state.dead then dismount(p) return end
    local wx, wy, wz = c:getWorldPoint(vec3(SEAT[1], SEAT[2], SEAT[3]))
    local s = p.state
    s.x, s.y, s.z = wx, wy, wz
    s.vx, s.vy, s.vz = 0, 0, 0
  end)
end

if CLIENT then
  local cl = require 'client.game'
  hook.Add('ChatSend', 'plane', function(text)
    if not text:match('^[!/%.]plane%s*$') then return end
    if cl.state ~= 'connected' then return end
    net.Start('plane_spawn')
    net.SendToServer()
    return true
  end)
end