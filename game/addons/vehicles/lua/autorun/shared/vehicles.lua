-- Driveable vehicles: a car prop you get into with E (press E near it, E again to leave).
-- The server drives the chassis from the rider's usercmd: W/S throttle and reverse, A/D steer,
-- jump brakes, lateral grip keeps it on the road, a roll torque keeps it upright. The rider's
-- position is overridden to the seat every tick (the sit addon's pattern), so they ride along and
-- see through their own eyes. Spawn one with "!car" in chat or "spawnvehicle" from the console/rcon.
-- The car model is registered by this shared file in both realms, so the prop snapshot matches.
local con = require 'shared.convar'
local proto = require 'shared.proto'
local props = require 'shared.props'
local su = require 'shared.util'

local carModel = props.model('assets/models/car.glb', 2.4, 0.4)

-- tuning (forces are scaled by the collider's mass, so these are accelerations)
local CAR_MASS = 1000    -- kg; deliberate, see spawnVehicle (Jolt would otherwise auto-compute ~4362)
local ACCEL = 9          -- throttle acceleration (m/s^2)
local REVERSE = 5        -- reverse acceleration
local MAX_SPEED = 14     -- throttle cuts out above this
local GRIP = 3           -- lateral velocity damping (1/s)
local BRAKE = 4          -- jump-brake damping (1/s)
local TURN_TORQUE = 7    -- steering torque scale
local ROLL_TORQUE = 25   -- uprighting torque scale
local ANG_DAMP = 3       -- angular velocity damping
local MOUNT_RANGE = 5.0  -- how close to press E to get in
local SEAT = { 0, 0.74, -0.42 } -- rider's feet in collider-local space: on the cabin roof

if SERVER then
  util.AddNetworkString('veh_spawn')

  local vehicles = {}
  local lastButtons = {} -- player id -> buttons of the previous tick, for press edges (sit addon's pattern)

  local function spawnVehicle(p, x, y, z, yaw)
    local pr, err = SV.spawnProp('model', nil, x, y, z, { model = carModel, owner = p })
    if not pr then return nil, err end
    -- the model's front is +Z; the player's view at yaw looks along (-sin yaw, 0, -cos yaw),
    -- so face the car the way they look: yaw + pi
    pr.collider:setOrientation((yaw or 0) + math.pi, 0, 1, 0)
    -- low friction: the prop default (0.8) combined with the ground (0.9, sqrt-combined by Jolt)
    -- eats the drive force whole; 0.1 leaves ~6 m/s^2 of net acceleration on the flat
    pr.collider:setFriction(0.1)
    -- deliberate mass: spawnProp's setModel set the catalog mass, but the setCenterOfMass call inside
    -- spawnProp re-enables Jolt's automatic mass and recomputes it from the hull (~4362 kg). Turn that
    -- off and pin the mass we want (acceleration is mass-independent; this only shapes collisions)
    pr.collider:setAutomaticMass(false)
    pr.collider:setMass(CAR_MASS)
    pr.printName = 'Car'
    local v = { pr = pr, rider = nil }
    pr.vehicle = v
    vehicles[#vehicles + 1] = v
    return v
  end

  net.Receive('veh_spawn', function(len, p)
    local s = p.state
    if s.dead then return end
    local dx, dy, dz = su.viewDir(p.yaw or 0, 0)
    local v, err = spawnVehicle(p, s.x + dx * 2.5, s.y + 0.9, s.z + dz * 2.5, p.yaw or 0)
    if not v then SV.notify(p, err, 'error') end
  end)

  con.cmd('spawnvehicle', function(args, str)
    -- console/rcon: in front of the named player (args[1]), else the first ready player, else the origin
    local p
    if args[1] then
      for _, o in pairs(SV.players) do if o.name:lower():find(args[1]:lower(), 1, true) then p = o break end end
    else
      for _, o in pairs(SV.players) do if o.ready and not o.state.dead then p = o break end end
    end
    local x, y, z, yaw = 0, 3, 0, 0
    if p then
      local dx, dy, dz = su.viewDir(p.yaw or 0, 0)
      x, y, z = p.state.x + dx * 2.5, p.state.y + 0.9, p.state.z + dz * 2.5
      yaw = p.yaw or 0
    end
    local v, err = spawnVehicle(nil, x, y, z, yaw)
    if not v then con.print('Error: ' .. tostring(err)) end
  end, 'Spawn a driveable car in front of the first player')

  hook.Add('PropRemoved', 'vehicles', function(pr)
    local v = pr.vehicle
    if not v then return end
    for i, vv in ipairs(vehicles) do if vv == v then table.remove(vehicles, i) break end end
    if v.rider then v.rider.vehicle = nil v.rider = nil end
  end)

  hook.Add('PlayerDisconnected', 'vehicles', function(p)
    lastButtons[p.id] = nil
    for _, v in ipairs(vehicles) do if v.rider == p then v.rider = nil end end
  end)

  -- E on a car is handled by the Tick hook below (mount/leave on the press edge); returning true
  -- here also stops main.lua from picking the car up as a carried prop on the same press
  hook.Add('PlayerUse', 'vehicles', function(p, pr)
    if pr.vehicle then return true end
  end)

  local function dismount(p, why)
    local v = p.vehicle
    if not v then return end
    p.vehicle = nil
    v.rider = nil
    if why then SV.notify(p, why, 'info') end
  end

  hook.Add('Tick', 'vehicles', function(dt)
    -- mount / leave on the E press edge (the sit addon's edge pattern)
    for _, p in pairs(SV.players) do
      local b = p.buttons or 0
      local prev = lastButtons[p.id] or 0
      lastButtons[p.id] = b
      if bit.band(b, proto.IN_USE) ~= 0 and bit.band(prev, proto.IN_USE) == 0 and not p.state.dead then
        if p.vehicle then
          dismount(p, 'Left the car')
        else
          local best, bestD
          local s = p.state
          for _, v in ipairs(vehicles) do
            local c = v.pr and v.pr.collider
            if c and not c:isDestroyed() then
              local cx, cy, cz = c:getPose()
              local d = math.sqrt((cx - s.x) ^ 2 + (cy - s.y) ^ 2 + (cz - s.z) ^ 2)
              if d < MOUNT_RANGE and (not bestD or d < bestD) then best, bestD = v, d end
            end
          end
          if best then
            best.rider = p
            p.vehicle = best
            SV.notify(p, 'Car: W/S drive, A/D steer, jump brakes, E leaves', 'info')
          end
        end
      end
    end

    -- drive every ridden car from the rider's last usercmd
    for _, v in ipairs(vehicles) do
      local p = v.rider
      local c = v.pr and v.pr.collider
      if p and p.state.dead then dismount(p) end -- died mid-ride: drop the rider
      p = v.rider
      if p and c and not c:isDestroyed() then
        local cmd = p.lastVcmd
        local throttle, steer = 0, 0
        if cmd then throttle, steer = cmd.forward or 0, cmd.side or 0 end
        local brake = bit.band(p.buttons or 0, proto.IN_JUMP) ~= 0
        local mass = c:getMass()
        -- horizontal forward of the car
        local fx, fy, fz = c:getWorldVector(0, 0, 1)
        fy = 0
        local fl = math.sqrt(fx * fx + fz * fz)
        if fl > 1e-4 then fx, fz = fx / fl, fz / fl end
        local rx, rz = -fz, fx -- car's right (cross of forward and world up, flattened)
        local vx, vy, vz = c:getLinearVelocity()
        local fspeed = vx * fx + vz * fz
        local lspeed = vx * rx + vz * rz

        local force = 0
        if throttle > 0.1 then
          if fspeed < MAX_SPEED then force = ACCEL end
        elseif throttle < -0.1 then
          force = fspeed > 0.5 and -ACCEL or -REVERSE
        end
        c:applyForce(fx * force * mass, 0, fz * force * mass)
        -- grip: kill sideways sliding
        c:applyForce(-rx * lspeed * mass * GRIP, 0, -rz * lspeed * mass * GRIP)
        if brake then c:applyForce(-vx * mass * BRAKE, 0, -vz * mass * BRAKE) end
        -- steering: a yaw torque while moving, reversed when reversing.
        -- cmd.side is +1 for D (right); a negative Y torque turns the car right.
        local dir = fspeed >= -0.1 and 1 or -1
        c:applyTorque(0, -steer * TURN_TORQUE * mass * math.min(1, math.abs(fspeed) / 2.5) * dir, 0)
        -- upright: roll torque towards world up, plus angular damping
        local ux, uy, uz = c:getWorldVector(0, 1, 0)
        c:applyTorque(-uz * mass * ROLL_TORQUE, 0, ux * mass * ROLL_TORQUE)
        local ax, ay, az = c:getAngularVelocity()
        c:applyTorque(-ax * mass * ANG_DAMP, -ay * mass * ANG_DAMP, -az * mass * ANG_DAMP)
      end
    end
  end)

  -- the rider rides: override their position to the seat; remember their cmd for the drive
  hook.Add('PlayerTeleported', 'vehicles', function(p) dismount(p) end) -- or the seat would take them back
  hook.Add('PlayerPostMove', 'vehicles', function(p, cmd, dt)
    p.lastVcmd = cmd
    local v = p.vehicle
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
  hook.Add('ChatSend', 'vehicles', function(text)
    if not text:match('^[!/%.]car%s*$') then return end
    if cl.state ~= 'connected' then return end
    net.Start('veh_spawn')
    net.SendToServer()
    return true
  end)
end