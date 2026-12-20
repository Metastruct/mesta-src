-- Openable doors: a door prop you swing open and shut with E (press E on it to toggle).
-- The server owns the door: it is a kinematic prop whose pose is animated each tick as a swing
-- rotation about the hinge edge (the panel's -X side). Props are snapshotted to every client and
-- mirrored as kinematic colliders there, so a closed door blocks players in both realms and an open
-- one lets them through. Spawn one with "!door" in chat or "spawnDoor" from the console/rcon.
-- The door model is registered by this shared file in both realms, so the prop snapshot matches.
local con = require 'shared.convar'
local proto = require 'shared.proto'
local props = require 'shared.props'
local level = require 'shared.level'

local doorModel = props.model('assets/models/door.glb', 2.1)

-- tuning
local HALF_W = 0.5        -- door panel half width (model space, scale 1)
local HALF_H = 1.05       -- door panel half height
local OPEN_ANGLE = math.pi / 2 -- swing fully open (90 degrees)
local OPEN_TIME = 0.45    -- seconds to swing all the way
local SPAWN_RANGE = 1.8   -- how far in front of the player a !door spawn lands
local USE_RANGE = 2.5     -- how close to press E to work a door

if SERVER then
  util.AddNetworkString('door_spawn')

  local doors = {} -- list of door state
  local lastButtons = {} -- player id -> buttons of the previous tick, for the E press edge

  local function removeDoor(d)
    for i, dd in ipairs(doors) do if dd == d then table.remove(doors, i) break end end
  end

  -- stand a door on the ground under (x, z), centred at (x, ground+HALF_H, z), swung by yaw
  local function spawnDoor(x, z, yaw)
    local gy = level.groundAt(SV.world, x, z)
    local cy = (gy or 0) + HALF_H
    local pr, err = SV.spawnProp('model', nil, x, cy, z, { model = doorModel })
    if not pr then return nil, err end
    local c = pr.collider
    c:setKinematic(true)
    c:setOrientation(yaw or 0, 0, 1, 0)
    c:setPosition(x, cy, z)
    pr.printName = 'Door'
    -- the hinge is the panel's -X edge: world (x - HALF_W*cos yaw, cy, z + HALF_W*sin yaw). With the
    -- engine's yaw convention a local +X of (cos a, 0, -sin a), so the panel centre is always
    -- hinge + HALF_W*(cos a, 0, -sin a); at a = yaw that reproduces the spawn centre exactly.
    local d = { pr = pr, yaw0 = yaw or 0, hx = x - HALF_W * math.cos(yaw or 0), hz = z + HALF_W * math.sin(yaw or 0), hy = cy,
      open = 0, target = 0 }
    pr.door = d
    doors[#doors + 1] = d
    return d
  end

  net.Receive('door_spawn', function(len, p)
    local s = p.state
    if s.dead then return end
    local yaw = p.yaw or 0
    -- in front of the player, facing them (panel normal along their view) so E reaches it and an open
    -- door leaves a gap they can walk through
    local fx, _, fz = -math.sin(yaw), 0, -math.cos(yaw)
    local d, err = spawnDoor(s.x + fx * SPAWN_RANGE, s.z + fz * SPAWN_RANGE, yaw)
    if not d then SV.notify(p, err, 'error') end
  end)

  con.cmd('spawnDoor', function(args, str)
    -- console/rcon: in front of the named player (args[1]), else the first ready player, else the origin
    local p
    if args[1] then
      for _, o in pairs(SV.players) do if o.name:lower():find(args[1]:lower(), 1, true) then p = o break end end
    else
      for _, o in pairs(SV.players) do if o.ready and not o.state.dead then p = o break end end
    end
    local x, z, yaw = 0, 0, 0
    if p then
      yaw = p.yaw or 0
      x, z = p.state.x - math.sin(yaw) * SPAWN_RANGE, p.state.z - math.cos(yaw) * SPAWN_RANGE
    end
    local d, err = spawnDoor(x, z, yaw)
    if not d then con.print('Error: ' .. tostring(err)) end
  end, 'Spawn an openable door in front of the first player')

  hook.Add('PropRemoved', 'doors', function(pr)
    local d = pr.door
    if d then removeDoor(d) end
  end)

  -- E on a door must not pick it up as a carried prop; the Tick hook below does the toggling
  -- (a forward use-ray misses an open door standing edge-on to the player, so we use proximity instead)
  hook.Add('PlayerUse', 'doors', function(p, pr)
    if pr.door then return true end
  end)

  hook.Add('PlayerDisconnected', 'doors', function(p) lastButtons[p.id] = nil end)

  -- swing every door towards its target angle; an E press edge toggles the nearest door in reach
  hook.Add('Tick', 'doors', function(dt)
    local step = dt / OPEN_TIME
    for _, p in pairs(SV.players) do
      local b = p.buttons or 0
      local prev = lastButtons[p.id] or 0
      lastButtons[p.id] = b
      if bit.band(b, proto.IN_USE) ~= 0 and bit.band(prev, proto.IN_USE) == 0 and not p.state.dead then
        local s = p.state
        local best, bestD
        for _, d in ipairs(doors) do
          if d.pr and d.pr.collider and not d.pr.collider:isDestroyed() then
            -- reach is measured to the hinge (a fixed point): an open door's centre swings out of range,
            -- but its hinge never moves, so a door stays workable however far it is swung
            local dd = math.sqrt((d.hx - s.x) ^ 2 + (d.hy - s.y) ^ 2 + (d.hz - s.z) ^ 2)
            if dd < USE_RANGE and (not bestD or dd < bestD) then best, bestD = d, dd end
          end
        end
        if best then best.target = (best.target == 0) and 1 or 0 end
      end
    end
    for i = #doors, 1, -1 do
      local d = doors[i]
      local c = d.pr and d.pr.collider
      if not c or c:isDestroyed() then
        table.remove(doors, i)
      else
        if d.open < d.target then d.open = math.min(d.target, d.open + step)
        elseif d.open > d.target then d.open = math.max(d.target, d.open - step) end
        local a = d.yaw0 + d.open * OPEN_ANGLE
        c:setOrientation(a, 0, 1, 0)
        c:setPosition(d.hx + HALF_W * math.cos(a), d.hy, d.hz - HALF_W * math.sin(a))
      end
    end
  end)
end

if CLIENT then
  local cl = require 'client.game'
  hook.Add('ChatSend', 'doors', function(text)
    if not text:match('^[!/%.]door%s*$') then return end
    if cl.state ~= 'connected' then return end
    net.Start('door_spawn')
    net.SendToServer()
    return true
  end)
end