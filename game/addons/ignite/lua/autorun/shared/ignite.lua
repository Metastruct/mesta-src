-- Ignite: set players on fire, GMod style. ply:Ignite(seconds), the !ignite [name] chat command and
-- a burn-over-time damage tick; burning players get flame/spark/smoke particles, a flickering light
-- and a crackle loop on every client (the particle pool is the same pattern as the bonfire addon).
--
-- Net: ignite_state (server -> everyone) u16 player id, bool burning; ignite_full (server -> joiner)
-- u16 count, then ignite_state's fields x n.
--
-- Convars: cl_ignite_particles (client, default 1).

local con = require 'shared.convar'
local net = require 'shared.net'

local ignite = {}
_G.ignite = ignite

if SERVER then
  net.AddNetworkString('ignite_state')
  net.AddNetworkString('ignite_full')

  local PLAYER = FindMetaTable('Player')
  local BURN_TIME = 6   -- seconds when Ignite() is called without an argument
  local BURN_DPS = 7    -- burn damage per second while burning (~42 over a full burn: survivable)

  local function now() return lovr.timer.getTime() end

  local function burningNow(p)
    return p and p.state and not p.state.dead and (p.igniteUntil or 0) > now()
  end

  local function broadcast(id)
    net.Start('ignite_state')
    net.WriteUInt(id, 16)
    net.WriteBool(burningNow(SV.players[id]))
    net.Broadcast()
  end

  -- GMod-style methods
  function PLAYER:Ignite(sec)
    local p = self
    p.igniteUntil = now() + (tonumber(sec) or BURN_TIME)
    p.igniteNext = 0
    broadcast(p.id)
  end
  function PLAYER:Extinguish()
    if burningNow(self) then self.igniteUntil = nil broadcast(self.id) end
  end
  function PLAYER:IsBurning() return burningNow(self) end

  hook.Add('Tick', 'ignite', function() -- the server ticks with 'Tick', the client with 'Think'
    local t = now()
    for id, p in pairs(SV.players) do
      if p.igniteUntil and p.igniteUntil > t then
        if p.state and not p.state.dead then
          -- damage in half-second ticks so the death message and the particles stay in step
          if t >= (p.igniteNext or 0) then
            p.igniteNext = t + 0.5
            SV.damage(p, nil, math.ceil(BURN_DPS * 0.5))
          end
        else
          p.igniteUntil = nil
          broadcast(id)
        end
      elseif p.igniteUntil then
        p.igniteUntil = nil
        broadcast(id)
      end
    end
  end)

  -- the joiner also needs the fires that are already burning
  hook.Add('PlayerInitialSpawn', 'ignite', function(p)
    local list = {}
    for id, pp in pairs(SV.players) do
      if burningNow(pp) then list[#list + 1] = id end
    end
    net.Start('ignite_full')
    net.WriteUInt(#list, 16)
    for _, id in ipairs(list) do
      net.WriteUInt(id, 16)
      net.WriteBool(true)
    end
    net.Send(p)
  end)

  -- !ignite [name] in chat: set the named player (or yourself) on fire; kept out of the global chat
  hook.Add('PlayerSay', 'ignite', function(p, text)
    local cmd, rest = text:match('^[!/%.](%a+)%s*(.*)$')
    if cmd ~= 'ignite' then return end
    local target = rest ~= '' and SV.findPlayer(rest) or p
    if not target then
      con.printf('ignite: no player "%s"', rest)
      return true
    end
    target:Ignite()
    con.printf('%s ignites %s', p.name, target.name)
    return true
  end)

  con.cmd('ignite', function(args, rest)
    local name = rest:match('^%s*(.-)%s*$')
    if name == '' then con.print('usage: ignite <name|id>') return end
    local target = SV.findPlayer(name)
    if not target then con.print('ignite: no player "' .. name .. '"') return end
    target:Ignite()
    con.printf('console ignites %s', target.name)
  end, 'ignite <name|id>: set a player on fire (burn damage for a few seconds)')

  ignite.isBurning = burningNow
else
  ---------------------------------------------------------------------------
  -- client
  ---------------------------------------------------------------------------
  local cl = require 'client.game'
  local view = require 'client.view'
  local particlesVar = con.var({ name = 'cl_ignite_particles', default = 1, flags = { archive = true },
    help = '1: show fire particles on burning players, 0: hide them' })

  local burning = {}
  ignite.burning = burning

  net.Receive('ignite_state', function()
    local id, on = net.ReadUInt(16), net.ReadBool()
    burning[id] = on or nil
  end)
  net.Receive('ignite_full', function()
    burning = {}
    for _ = 1, net.ReadUInt(16) do
      local id, on = net.ReadUInt(16), net.ReadBool()
      burning[id] = on or nil
    end
    ignite.burning = burning
  end)

  local FLAME, SPARK, SMOKE = 1, 2, 3
  local MAX = 900
  local parts = {}
  local acc = {} -- player id -> { flame, spark, smoke } emission accumulators
  local rnd = lovr.math.newRandomGenerator(777)
  local function r(a, b) return a + (b - a) * rnd:random() end

  local RATE = { [FLAME] = 45, [SPARK] = 5, [SMOKE] = 6 } -- per second, per burning player

  local function emit(kind, x, y, z)
    if #parts >= MAX then return end
    local a = r(0, math.pi * 2)
    local rad = 0.22 * math.sqrt(r(0, 1))
    local p = { kind = kind, age = 0, spinAxis = { r(-1, 1), r(-1, 1), r(-1, 1) }, spin = r(-6, 6), angle = r(0, 6.28) }
    -- y is the feet: flames must cover the whole body, feet to head
    if kind == FLAME then
      p.x, p.y, p.z = x + math.cos(a) * rad, y + r(0, 1.5), z + math.sin(a) * rad
      p.vx, p.vy, p.vz = -math.cos(a) * rad * 0.9, r(0.9, 1.6), -math.sin(a) * rad * 0.9
      p.life, p.size = r(0.45, 0.85), r(0.10, 0.18) * 1.1
    elseif kind == SPARK then
      p.x, p.y, p.z = x + r(-0.2, 0.2), y + r(0.2, 1.6), z + r(-0.2, 0.2)
      p.vx, p.vy, p.vz = r(-0.4, 0.4), r(1.5, 3), r(-0.4, 0.4)
      p.life, p.size = r(1.0, 1.8), r(0.015, 0.03)
    else
      p.x, p.y, p.z = x + r(-0.15, 0.15), y + r(1.4, 1.9), z + r(-0.15, 0.15)
      p.vx, p.vy, p.vz = r(-0.1, 0.1), r(0.5, 0.8), r(-0.1, 0.1)
      p.life, p.size = r(2.5, 3.8), r(0.12, 0.18)
    end
    parts[#parts + 1] = p
  end

  local wind = { x = 0.15, z = 0.05 }

  hook.Add('Think', 'ignite', function(dt)
    dt = math.min(dt, 0.1)
    local show = particlesVar:bool()
    for id in pairs(burning) do
      acc[id] = acc[id] or { [FLAME] = 0, [SPARK] = 0, [SMOKE] = 0 }
      local p = cl.players[id]
      if show and p and p.rx then
        local f = acc[id]
        for kind, rate in pairs(RATE) do
          f[kind] = f[kind] + rate * dt
          while f[kind] >= 1 do f[kind] = f[kind] - 1 emit(kind, p.rx, p.ry, p.rz) end
        end
      end
    end
    for id in pairs(acc) do if not burning[id] then acc[id] = nil end end
    -- move
    local i = 1
    while i <= #parts do
      local p = parts[i]
      p.age = p.age + dt
      if p.age >= p.life then
        parts[i] = parts[#parts]
        parts[#parts] = nil
      else
        if p.kind == SPARK then
          p.vx, p.vz = p.vx + r(-3, 3) * dt, p.vz + r(-3, 3) * dt
          p.vy = p.vy - 0.6 * dt
        elseif p.kind == SMOKE then
          p.vx, p.vz = p.vx + wind.x * dt, p.vz + wind.z * dt
        else
          p.vy = p.vy + 0.8 * dt
        end
        p.x, p.y, p.z = p.x + p.vx * dt, p.y + p.vy * dt, p.z + p.vz * dt
        p.angle = p.angle + p.spin * dt
        i = i + 1
      end
    end
  end)

  local function flameColor(k)
    if k < 0.25 then
      local t = k / 0.25
      return 1, 0.7 - 0.25 * t, 0.25 - 0.18 * t
    end
    local t = (k - 0.25) / 0.75
    return 1 - 0.4 * t, 0.45 - 0.38 * t, 0.07 - 0.06 * t
  end

  local m = lovr.math.newMat4()
  local function drawParticles(pass)
    if #parts == 0 then return end
    pass:push('state')
    pass:setDepthWrite(false)
    pass:setFaceCull(false)
    pass:setShader()
    pass:setBlendMode('add', 'alphamultiply')
    for _, p in ipairs(parts) do
      local k = p.age / p.life
      if p.kind == FLAME then
        local cr, cg, cb = flameColor(k)
        local s = p.size * (1 - k * 0.85)
        pass:setColor(cr, cg, cb, 0.45 * (1 - k * k))
        m:identity():translate(p.x, p.y, p.z):rotate(p.angle, p.spinAxis[1], p.spinAxis[2], p.spinAxis[3]):scale(s, s * 1.6, s)
        pass:sphere(m, 4, 2)
      elseif p.kind == SPARK then
        pass:setColor(1, 0.6 + 0.3 * (1 - k), 0.2, 1 - k)
        m:identity():translate(p.x, p.y, p.z):rotate(p.angle, 0, 1, 0):scale(p.size)
        pass:cube(m)
      end
    end
    pass:setBlendMode('alpha', 'alphamultiply')
    for _, p in ipairs(parts) do
      if p.kind == SMOKE then
        local k = p.age / p.life
        local s = p.size * (1 + k * 3)
        local a = 0.22 * math.min(1, k * 5) * (1 - k)
        pass:setColor(0.25, 0.24, 0.23, a)
        m:identity():translate(p.x, p.y, p.z):rotate(p.angle, p.spinAxis[1], p.spinAxis[2], p.spinAxis[3]):scale(s)
        pass:sphere(m, 5, 3)
      end
    end
    pass:pop('state')
  end
  hook.Add('PostDrawOpaque', 'ignite', drawParticles)
  hook.Add('DrawReflectedEffects', 'ignite', drawParticles)

  -- a flickering warm light per burning player (the two closest, like the bonfire)
  hook.Add('SetupLights', 'ignite', function(lights)
    local cx, cy, cz = view.camera()
    local list = {}
    for id in pairs(burning) do
      local p = cl.players[id]
      if p and p.rx then
        list[#list + 1] = { p = p, id = id, d = (p.rx - cx) ^ 2 + (p.rz - cz) ^ 2 }
      end
    end
    table.sort(list, function(a, b) return a.d < b.d end)
    local t = lovr.timer.getTime()
    for i = 1, math.min(2, #list) do
      local p = list[i].p
      local flicker = 0.8 + 0.12 * math.sin(t * 13 + i) + 0.08 * math.sin(t * 31 + i * 2.3)
      lights[#lights + 1] = { x = p.rx, y = p.ry + 0.4, z = p.rz, color = { 1, 0.55, 0.22 },
        intensity = 5 * flicker, range = 9 }
    end
  end)

  -- the crackle: one looping spatial source per burning player (bonfire's loop, same pattern)
  local crackle
  local sources = {}
  hook.Add('Think', 'ignite_sounds', function()
    for id in pairs(burning) do
      local p = cl.players[id]
      if p and p.rx then
        local src = sources[id]
        if not src then
          if crackle == nil then
            local ok, snd = pcall(lovr.data.newSound, 'addons/bonfire/assets/sounds/fire_loop.ogg', true)
            crackle = ok and snd or false
          end
          if not crackle then break end
          src = lovr.audio.newSource(crackle, { spatial = true })
          local sounds = require 'client.sounds'
          sounds.spatialize(src, 1.5, 0)
          src:setLooping(true)
          src:seek(lovr.math.random() * crackle:getDuration())
          src:play()
          sources[id] = src
        end
        src:setPosition(p.rx, p.ry, p.rz)
      end
    end
    for id in pairs(sources) do if not burning[id] or not cl.players[id] then sources[id]:stop() sources[id] = nil end end
  end)

  ignite.parts = parts -- for debugging
end

return ignite