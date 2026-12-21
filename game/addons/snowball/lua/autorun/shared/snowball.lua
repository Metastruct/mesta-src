-- weapon_snowball: left click hurls a snowball - a real physics prop (a 'ball' kind sphere, drawn
-- white through the PropBallColor hook) flying where you look. It splats on its first contact with
-- a player, a prop or the ground: a puff of white particles, a fading white decal on the surface
-- (world hits only) and a soft poof. props_hurt would treat any fast prop as lethal, so the snowball
-- is flagged hurtless (props_hurt skips those) and deals its own small damage to whoever it hits.
local proto = require 'shared.proto'
local util = require 'shared.util' -- su.viewDir (the global `util` belongs to the net library)
local pm = require 'shared.pmove'
local props = require 'shared.props'
local net = require 'shared.net'

local THROW_SPEED = 16 -- m/s
local THROW_DELAY = 0.45 -- seconds between throws
local SIZE = 0.22 -- ball diameter, metres; the spawn-list size byte identifies it on clients
local HIT_DAMAGE = 5 -- a snowball stings, it does not kill
local LIFE = 60 -- a snowball still in flight leaves the world after this many seconds

props.add({ name = 'Snowball', kind = 'ball', size = SIZE })

local lastThrow = {} -- server: player id -> time of the last throw

weapons.Register({
  name = 'weapon_snowball', print = 'Snowball', slot = 4, holdtype = 'pistol',
  -- no damage: the core never hitscan-fires this weapon; OnCmd throws a physics prop instead

  OnCmd = function(p, cmd, dt, pressed, sv)
    if bit.band(pressed, proto.IN_ATTACK) == 0 then return end
    local now = lovr.timer.getTime()
    if lastThrow[p.id] and now - lastThrow[p.id] < THROW_DELAY then return end
    lastThrow[p.id] = now

    -- spawn the ball in front of the eye, flying where you look
    local ox, oy, oz = pm.aimOrigin(p.state, cmd)
    local dx, dy, dz = util.viewDir(cmd.yaw, cmd.pitch)
    local pr = sv.spawnProp('ball', SIZE, ox + dx * 0.5, oy + dy * 0.5, oz + dz * 0.5, { owner = p })
    if not pr then return end -- prop limit reached
    pr.snowball, pr.hurtless, pr.thrower, pr.spawned = true, true, p, now
    local c = pr.collider
    c:setLinearVelocity(dx * THROW_SPEED, dy * THROW_SPEED + 1.2, dz * THROW_SPEED)
    c:setAwake(true)
    net.Start('snowball_throw')
    net.WriteUInt(p.id, 16)
    net.Broadcast()
    timer.Simple(LIFE, function()
      if pr and not pr.removed and pr.collider and not pr.collider:isDestroyed() then SV.removeProp(pr) end
    end)
  end,

  -- view model: a white ball in the hand (a sphere, so its orientation never matters).
  -- Smaller than the thrown prop on purpose: a 22cm ball held at arm's length would fill the screen.
  Draw = function(pass, m)
    pass:setColor(0.92, 0.95, 1)
    pass:sphere(mat4(m):translate(0, 0.04, -0.14):scale(0.07), 16, 8)
  end,

  ViewOffset = function(m, bx, by, recoil)
    m:translate(0.18 + bx, -0.18 + by + recoil * 0.02, -0.3 + recoil * 0.05):rotate(recoil * 0.2, 1, 0, 0)
  end,
})

if SERVER then
  net.AddNetworkString('snowball_throw')
  net.AddNetworkString('snowball_splat')
  hook.Add('PlayerDisconnected', 'snowball', function(p) lastThrow[p.id] = nil end)

  con.cmd('snowball_test', function()
    -- debug: run the throw through the weapon's own OnCmd for the first ready player
    local w = weapons.byName.weapon_snowball
    local p
    for _, o in pairs(SV.players) do if o.ready and not o.bot then p = o break end end
    if not (w and p) then return con.print('snowball_test: no weapon or player') end
    lastThrow[p.id] = 0
    w.OnCmd(p, { yaw = p.yaw, pitch = p.pitch }, 0, proto.IN_ATTACK, SV)
    con.print('snowball_test: threw from ' .. p.name .. ', aim ' .. tostring(p.yaw) .. '/' .. tostring(p.pitch))
  end, 'Throw a snowball from the first player (debug)')

  -- splat detection: a snowball dies on its first contact with a player, a prop or the ground
  hook.Add('Tick', 'snowball', function()
    for _, pr in pairs(SV.props) do
      if pr.snowball and not pr.removed and pr.collider and not pr.collider:isDestroyed() then
        local c = pr.collider
        local x, y, z = c:getPosition()
        local vx, vy, vz = c:getLinearVelocity()
        local speed = math.sqrt(vx * vx + vy * vy + vz * vz)
        local hitP, grounded, slow = nil, false, speed < 1.5
        -- a player in reach? (never the thrower: their own ball starts at their eye)
        local reach = 0.5 + SIZE / 2
        for _, p in pairs(SV.players) do
          if p ~= pr.thrower and p.ready and not p.state.dead then
            local s = p.state
            local dx, dy, dz = s.x - x, s.y + 0.9 - y, s.z - z
            if dx * dx + dy * dy + dz * dz < reach * reach then hitP = p break end
          end
        end
        if not hitP and lovr.timer.getTime() - pr.spawned > 0.1 and speed > 0.5 then
          -- world or prop in front? a ray along the flight path, a little longer than one tick of travel
          local len = speed * 0.04 + SIZE / 2 + 0.08
          local cc = SV.world:raycast(x, y, z, x + vx / speed * len, y + vy / speed * len, z + vz / speed * len, 'world prop')
          if cc then grounded = true end
          -- resting on the ground? a short ray down from the centre
          local cd = SV.world:raycast(x, y, z, x, y - SIZE / 2 - 0.12, z, 'world')
          if cd then grounded = true end
        end
        if hitP or grounded or slow then
          SV.removeProp(pr)
          if hitP then SV.damage(hitP, pr.thrower, HIT_DAMAGE) end
          net.Start('snowball_splat')
          net.WriteFloat(x)
          net.WriteFloat(y)
          net.WriteFloat(z)
          net.WriteFloat(vx / math.max(speed, 0.01))
          net.WriteFloat(vy / math.max(speed, 0.01))
          net.WriteFloat(vz / math.max(speed, 0.01))
          net.WriteUInt(hitP and 1 or 0, 8)
          net.Broadcast()
        end
      end
    end
  end)
end

if CLIENT then
  local cl = require 'client.game'
  local sounds = require 'client.sounds'
  local view = require 'client.view'

  -- the ball's colour: white, instead of the spawn-list balls' red (view.lua asks through the hook)
  hook.Add('PropBallColor', 'snowball', function(pr)
    if pr.kind == 'ball' and math.abs(pr.size - SIZE) < 0.01 then return 0.92, 0.95, 1 end
  end)

  -- puffs: one pool; each particle { x, y, z, vx, vy, vz, age, life, size }
  local parts = {}
  local rnd = lovr.math.newRandomGenerator(777)
  local function r(a, b) return a + (b - a) * rnd:random() end

  hook.Add('Think', 'snowball', function()
    local dt = lovr.timer.getDelta()
    for i = #parts, 1, -1 do
      local p = parts[i]
      p.age = p.age + dt
      if p.age > p.life then
        table.remove(parts, i)
      else
        p.vy = p.vy - 3 * dt -- snow drifts down slowly
        local drag = 1 - 2 * dt
        p.vx, p.vy, p.vz = p.vx * drag, p.vy * drag, p.vz * drag
        p.x, p.y, p.z = p.x + p.vx * dt, p.y + p.vy * dt, p.z + p.vz * dt
      end
    end
  end)

  local function drawPuffs(pass)
    if #parts == 0 then return end
    pass:setShader()
    for i = 1, #parts do
      local p = parts[i]
      local a = math.min(1, (p.life - p.age) / 0.25)
      pass:setColor(0.93, 0.96, 1, a)
      pass:sphere(mat4(p.x, p.y, p.z):scale(p.size * (0.5 + 0.5 * (p.life - p.age) / p.life)), 8, 6)
    end
  end
  hook.Add('PostDrawOpaque', 'snowball', drawPuffs)
  hook.Add('DrawReflectedEffects', 'snowball', drawPuffs) -- in mirrors and the shiny probe too

  net.Receive('snowball_splat', function()
    local x, y, z = net.ReadFloat(), net.ReadFloat(), net.ReadFloat()
    local dx, dy, dz = net.ReadFloat(), net.ReadFloat(), net.ReadFloat()
    local hitPlayer = net.ReadUInt(8) ~= 0
    for _ = 1, 26 do
      if #parts < 900 then
        local a, d = r(0, math.pi * 2), math.sqrt(r(0, 1))
        local sp = r(0.6, 2.6)
        parts[#parts + 1] = {
          x = x + r(-0.05, 0.05), y = y + r(-0.05, 0.05), z = z + r(-0.05, 0.05),
          vx = -dx * sp * 0.4 + math.cos(a) * d * sp, vy = -dy * sp * 0.4 + r(0.2, 1.4),
          vz = -dz * sp * 0.4 + math.sin(a) * d * sp,
          age = 0, life = r(0.4, 0.9), size = r(0.03, 0.07),
        }
      end
    end
    sounds.playFile('addons/snowball/assets/sounds/snow_splat.ogg', x, y, z, 0.8, 0.9 + lovr.math.random() * 0.2)
    if not hitPlayer then view.addDecal(x - dx * 0.3, y - dy * 0.3, z - dz * 0.3, x, y, z, 'snow') end
  end)

  net.Receive('snowball_throw', function()
    sounds.playFile('addons/snowball/assets/sounds/snow_throw.ogg', nil, nil, nil, 0.5, 0.9 + lovr.math.random() * 0.2)
  end)
end