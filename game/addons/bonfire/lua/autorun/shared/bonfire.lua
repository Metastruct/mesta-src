-- Bonfire: a prop (spawn list "Bonfire", one stands on the map) that E lights and E puts out again.
-- A lit bonfire burns whoever stands in it, lights up its surroundings (a flickering point light) and shows fire
-- made of particles: low-poly flame pieces (3D, not camera-facing quads), sparks and smoke, all client-side.
-- The physics gun still moves it; E only lights it (it can't be picked up with hands).
--
-- Network (one shared file, `if SERVER` / `elseif CLIENT`):
--   bonfire_state  server -> everyone: u16 prop id, bool lit
--   bonfire_full   server -> joiner: u16 count, then bonfire_state's fields x n
-- Hooks: PlayerUseBonfire(p, prop, light) (server; return false to refuse), uses PlayerUse and UseHint.
-- Convars (client): cl_bonfire_particles (default 1: 0 hides the particles, the light stays),
-- cl_bonfire_volume (default 0.8: the crackle, a seamless loop played from every lit bonfire).

local props = require 'shared.props'

bonfire = bonfire or {}
bonfire.MODEL = 'addons/bonfire/assets/models/bonfire.glb'
bonfire.entry = bonfire.entry or props.add({ name = 'Bonfire', model = bonfire.MODEL, size = 1.2, com = 0.3 })
bonfire.lit = bonfire.lit or {} -- prop id -> true while it burns

bonfire.BURN_RADIUS = 0.7 -- meters, horizontally from the bonfire's center
bonfire.BURN_DPS = 20 -- damage per second while you stand in it

local function isBonfire(pr) return pr and pr.model and pr.model.path == bonfire.MODEL end
bonfire.isBonfire = isBonfire

if SERVER then
  util.AddNetworkString('bonfire_state')
  util.AddNetworkString('bonfire_full')

  local function send(id)
    net.Start('bonfire_state')
    net.WriteUInt(id, 16)
    net.WriteBool(bonfire.lit[id] == true)
    net.Broadcast()
  end

  function bonfire.setLit(pr, on)
    bonfire.lit[pr.id] = on or nil
    send(pr.id)
  end

  -- E on a bonfire lights it or puts it out instead of picking it up
  hook.Add('PlayerUse', 'bonfire', function(p, pr)
    if not isBonfire(pr) then return end
    local light = not bonfire.lit[pr.id]
    if hook.Run('PlayerUseBonfire', p, pr, light) == false then return true end
    bonfire.setLit(pr, light)
    return true
  end)

  hook.Add('PlayerInitialSpawn', 'bonfire', function(p)
    local ids = {}
    for id in pairs(bonfire.lit) do ids[#ids + 1] = id end
    net.Start('bonfire_full')
    net.WriteUInt(#ids, 16)
    for _, id in ipairs(ids) do
      net.WriteUInt(id, 16)
      net.WriteBool(true)
    end
    net.Send(p)
  end)

  -- burn players standing in a lit bonfire (or on it); forget bonfires that were removed
  local STEP = 0.25
  local nextCheck = 0
  hook.Add('Tick', 'bonfire', function()
    local t = lovr.timer.getTime()
    if t < nextCheck then return end
    nextCheck = t + STEP
    for id in pairs(bonfire.lit) do
      local pr = SV.propById(id)
      if not isBonfire(pr) or not pr.collider or pr.collider:isDestroyed() then
        bonfire.lit[id] = nil
        send(id) -- clients forget it too (a new prop may get this id)
      else
        local x, y, z = pr.collider:getPosition()
        for _, p in pairs(SV.players) do
          local s = p.state
          if p.ready and s and not s.dead
            and (s.x - x) ^ 2 + (s.z - z) ^ 2 < bonfire.BURN_RADIUS ^ 2
            and s.y < y + 0.8 and s.y + 1.8 > y - 0.3 then
            SV.damage(p, nil, math.floor(bonfire.BURN_DPS * STEP + 0.5))
          end
        end
      end
    end
  end)

elseif CLIENT then
  local cl = require 'client.game'
  local view = require 'client.view'

  local particlesVar = con.var({ name = 'cl_bonfire_particles', default = 1, flags = { archive = true },
    help = '1: show bonfire fire particles, 0: hide them (the light stays)' })
  local volumeVar = con.var({ name = 'cl_bonfire_volume', default = 0.8, min = 0, max = 2, flags = { archive = true },
    help = 'Volume of the bonfire crackle' })
  local sounds = require 'client.sounds'

  -- the crackle: one looping spatial source per lit bonfire, each starting at a random point of the loop
  local SOUND = 'addons/bonfire/assets/sounds/fire_loop.ogg'
  local crackle -- the decoded Sound, shared by every source (false if it can't load)
  local sources = {} -- prop id -> Source
  local function updateSound(id, pr)
    local src = sources[id]
    if not (bonfire.lit[id] and pr and pr.rx and lovr.audio) then
      if src then src:stop() sources[id] = nil end
      return
    end
    if not src then
      if crackle == nil then
        local ok, snd = pcall(lovr.data.newSound, SOUND, true)
        crackle = ok and snd or false
        if not ok then print('bonfire: could not load ' .. SOUND .. ': ' .. tostring(snd)) end
      end
      if not crackle then return end
      src = lovr.audio.newSource(crackle, { spatial = true })
      sounds.spatialize(src, 1.5, 0)
      src:setLooping(true)
      src:seek(lovr.math.random() * crackle:getDuration())
      src:play()
      sources[id] = src
    end
    src:setPosition(pr.rx, pr.ry + 0.3, pr.rz)
    src:setVolume(volumeVar:num())
  end

  net.Receive('bonfire_state', function()
    local id, on = net.ReadUInt(16), net.ReadBool()
    bonfire.lit[id] = on or nil
  end)

  net.Receive('bonfire_full', function()
    bonfire.lit = {}
    for _ = 1, net.ReadUInt(16) do
      local id, on = net.ReadUInt(16), net.ReadBool()
      bonfire.lit[id] = on or nil
    end
  end)

  hook.Add('UseHint', 'bonfire', function(pr)
    if isBonfire(pr) then return bonfire.lit[pr.id] and 'E put out' or 'E light' end
  end)

  ---------------------------------------------------------------------------
  -- particles: one pool for every fire. Each particle: kind, x, y, z, vx, vy, vz, age, life, size, spin
  local FLAME, SPARK, SMOKE = 1, 2, 3
  local MAX = 1500
  local parts = {}
  local fires = {} -- prop id -> { flame, spark, smoke (emission accumulators), seed }
  local rnd = lovr.math.newRandomGenerator(1234)
  local function r(a, b) return a + (b - a) * rnd:random() end

  local RATE = { [FLAME] = 55, [SPARK] = 6, [SMOKE] = 7 } -- per second, per fire

  local function emit(kind, x, y, z)
    if #parts >= MAX then return end
    local a, d = r(0, math.pi * 2), math.sqrt(r(0, 1))
    local p = { kind = kind, age = 0, spinAxis = { r(-1, 1), r(-1, 1), r(-1, 1) }, spin = r(-6, 6), angle = r(0, 6.28) }
    if kind == FLAME then
      local rad = 0.26 * d
      p.x, p.y, p.z = x + math.cos(a) * rad, y + r(0, 0.05), z + math.sin(a) * rad
      p.vx, p.vy, p.vz = -math.cos(a) * rad * 0.9, r(0.9, 1.6), -math.sin(a) * rad * 0.9 -- up and in: a cone
      p.life, p.size = r(0.45, 0.85), r(0.11, 0.2) * (1.2 - d * 0.5)
    elseif kind == SPARK then
      p.x, p.y, p.z = x + r(-0.15, 0.15), y + 0.15, z + r(-0.15, 0.15)
      p.vx, p.vy, p.vz = r(-0.4, 0.4), r(1.5, 3), r(-0.4, 0.4)
      p.life, p.size = r(1.2, 2.2), r(0.015, 0.03)
    else
      p.x, p.y, p.z = x + r(-0.12, 0.12), y + r(0.7, 0.9), z + r(-0.12, 0.12)
      p.vx, p.vy, p.vz = r(-0.1, 0.1), r(0.5, 0.8), r(-0.1, 0.1)
      p.life, p.size = r(2.5, 3.8), r(0.12, 0.18)
    end
    parts[#parts + 1] = p
  end

  -- where a bonfire's fire sits: the prop's center, a bit up (the fire always rises straight up)
  local function firePos(pr) return pr.rx, pr.ry - 0.05, pr.rz end

  local wind = { x = 0.15, z = 0.05 }

  hook.Add('Think', 'bonfire', function(dt)
    dt = math.min(dt, 0.1)
    local show = particlesVar:bool()
    -- emit
    for id in pairs(bonfire.lit) do
      local pr = cl.props[id]
      if pr and pr.rx and show then
        local f = fires[id]
        if not f then f = { [FLAME] = 0, [SPARK] = 0, [SMOKE] = 0 } fires[id] = f end
        local x, y, z = firePos(pr)
        for kind, rate in pairs(RATE) do
          f[kind] = f[kind] + rate * dt
          while f[kind] >= 1 do f[kind] = f[kind] - 1 emit(kind, x, y, z) end
        end
      end
    end
    for id in pairs(fires) do if not bonfire.lit[id] then fires[id] = nil end end
    -- sound: start / move the lit ones, stop the rest
    for id in pairs(bonfire.lit) do updateSound(id, cl.props[id]) end
    for id in pairs(sources) do if not bonfire.lit[id] or not cl.props[id] then updateSound(id, nil) end end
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
          p.vx, p.vz = p.vx + r(-3, 3) * dt, p.vz + r(-3, 3) * dt -- they flutter
          p.vy = p.vy - 0.6 * dt
        elseif p.kind == SMOKE then
          p.vx, p.vz = p.vx + wind.x * dt, p.vz + wind.z * dt
        else
          p.vy = p.vy + 0.8 * dt -- hot: speeds up as it rises
        end
        p.x, p.y, p.z = p.x + p.vx * dt, p.y + p.vy * dt, p.z + p.vz * dt
        p.angle = p.angle + p.spin * dt
        i = i + 1
      end
    end
  end)

  -- flame color over its life: white-yellow -> orange -> deep red
  local function flameColor(k)
    if k < 0.25 then
      local t = k / 0.25
      return 1, 0.7 - 0.25 * t, 0.25 - 0.18 * t
    end
    local t = (k - 0.25) / 0.75
    return 1 - 0.4 * t, 0.45 - 0.38 * t, 0.07 - 0.06 * t
  end

  local m = lovr.math.newMat4()
  -- clip = { nx, ny, nz, w } (a mirror's plane): particles on its far side are left out
  local function drawParticles(pass, clip)
    if #parts == 0 then return end
    local function hidden(p)
      return clip and p.x * clip[1] + p.y * clip[2] + p.z * clip[3] + clip[4] < 0
    end
    pass:push('state')
    pass:setDepthWrite(false)
    pass:setFaceCull(false)
    pass:setShader()
    -- flames and sparks glow: additive
    pass:setBlendMode('add', 'alphamultiply')
    for _, p in ipairs(parts) do
      local k = p.age / p.life
      if hidden(p) then -- behind the mirror
      elseif p.kind == FLAME then
        local cr, cg, cb = flameColor(k)
        local s = p.size * (1 - k * 0.85)
        pass:setColor(cr, cg, cb, 0.45 * (1 - k * k))
        m:identity():translate(p.x, p.y, p.z):rotate(p.angle, p.spinAxis[1], p.spinAxis[2], p.spinAxis[3]):scale(s, s * 1.6, s)
        pass:sphere(m, 4, 2) -- a low-poly diamond
      elseif p.kind == SPARK then
        pass:setColor(1, 0.6 + 0.3 * (1 - k), 0.2, 1 - k)
        m:identity():translate(p.x, p.y, p.z):rotate(p.angle, 0, 1, 0):scale(p.size)
        pass:cube(m)
      end
    end
    -- smoke: alpha blended, grows and fades
    pass:setBlendMode('alpha', 'alphamultiply')
    for _, p in ipairs(parts) do
      if p.kind == SMOKE and not hidden(p) then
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
  hook.Add('PostDrawOpaque', 'bonfire', drawParticles)
  hook.Add('DrawReflectedEffects', 'bonfire', drawParticles) -- in mirrors and the shiny probe too

  -- a flickering warm light per lit bonfire (the closest 2: the shader has 8 point lights in total)
  hook.Add('SetupLights', 'bonfire', function(lights)
    local cx, cy, cz = view.camera()
    local list = {}
    for id in pairs(bonfire.lit) do
      local pr = cl.props[id]
      if pr and pr.rx then
        list[#list + 1] = { pr = pr, id = id, d = (pr.rx - cx) ^ 2 + (pr.rz - cz) ^ 2 }
      end
    end
    table.sort(list, function(a, b) return a.d < b.d end)
    local t = lovr.timer.getTime()
    for i = 1, math.min(2, #list) do
      local pr, id = list[i].pr, list[i].id
      local flicker = 0.8 + 0.12 * math.sin(t * 13 + id) + 0.08 * math.sin(t * 31 + id * 2.3)
      lights[#lights + 1] = { x = pr.rx, y = pr.ry + 0.6, z = pr.rz, color = { 1, 0.55, 0.22 },
        intensity = 6 * flicker, range = 10 }
    end
  end)

  bonfire.particles, bonfire.sources = parts, sources -- for debugging
end
