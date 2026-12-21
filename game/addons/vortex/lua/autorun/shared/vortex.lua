-- Vortex: a swirling column of air (spawn list "Vortex"; one stands on dunes, vortex.MAP) that gently lifts players
-- and props. Its base is a small
-- ghost prop (it touches nothing; the physics gun moves it, the Remover removes it); the column above it is
-- vortex.R meters wide and vortex.H high.
--   players: shared/pmove.lua's lifts (pm.lifts): float up at about 3 m/s while swirling around the axis; near
--            the top the vortex throws you outward; holding duck drops you out. The server sends the column
--            positions to everyone so client prediction lifts you exactly as the server does.
--   props:   a force each tick that cancels gravity and eases them up, around and (near the top) out.
--
-- Network: vortex_list (server -> everyone, and to a joiner): u8 count, then x, y, z (base center) as floats.
-- Sent when a vortex appears, goes away or moves more than 5 cm.

local props = require 'shared.props'
local pm = require 'shared.pmove'

local vortex = _G.vortex or {}
_G.vortex = vortex
vortex.R, vortex.H = 2.5, 10
vortex.BASE = 0.6 -- the base prop's size
vortex.ids = vortex.ids or {} -- prop id -> true
vortex.entry = vortex.entry or props.add({ name = 'Vortex', kind = 'crate', size = vortex.BASE, vortex = true })

local function setLifts(list)
  local lifts = {}
  for i, b in ipairs(list) do lifts[i] = { x = b[1], y = b[2], z = b[3], r = vortex.R, h = vortex.H } end
  pm.lifts = lifts
end

if SERVER then
  util.AddNetworkString('vortex_list')

  local sent = {} -- the positions last sent, in order
  local function write(list)
    net.WriteUInt(#list, 8)
    for _, b in ipairs(list) do net.WriteFloat(b[1]) net.WriteFloat(b[2]) net.WriteFloat(b[3]) end
  end

  -- base centers of the live vortices (the base prop's bottom)
  local function current()
    local list = {}
    for id in pairs(vortex.ids) do
      local pr = SV.propById(id)
      if not pr or not pr.collider or pr.collider:isDestroyed() then
        vortex.ids[id] = nil
      else
        local x, y, z = pr.collider:getPosition()
        list[#list + 1] = { x, y - vortex.BASE / 2, z, id = id }
      end
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    return list
  end

  local function changed(list)
    if #list ~= #sent then return true end
    for i, b in ipairs(list) do
      local o = sent[i]
      if o.id ~= b.id or (b[1] - o[1]) ^ 2 + (b[2] - o[2]) ^ 2 + (b[3] - o[3]) ^ 2 > 0.05 ^ 2 then return true end
    end
  end

  hook.Add('PropSpawned', 'vortex', function(pr, entry)
    if not entry or not entry.vortex then return end
    vortex.ids[pr.id] = true
    SV.setGhost(pr)
  end)
  hook.Add('PropRemoved', 'vortex', function(pr) vortex.ids[pr.id] = nil end)

  -- the map's own vortex: on dunes, out in the open dunes away from the camp, the lake, the hut and the tower
  vortex.MAP = { dunes = { 30, 30 } }
  hook.Add('PropsSpawned', 'vortex', function()
    local at = vortex.MAP[SV.level and SV.level.name]
    if not at then return end
    local level = require 'shared.level'
    local gy = level.groundAt(SV.world, at[1], at[2]) or 0
    local pr = SV.spawnProp('crate', vortex.BASE, at[1], gy + vortex.BASE / 2, at[2], {})
    if not pr then return end
    vortex.ids[pr.id] = true
    SV.setGhost(pr)
  end)
  -- E would pick the base up with hands; the physics gun still moves it
  hook.Add('PlayerUse', 'vortex', function(p, pr) if pr and vortex.ids[pr.id] then return true end end)

  hook.Add('PlayerInitialSpawn', 'vortex', function(p)
    net.Start('vortex_list')
    write(sent)
    net.Send(p)
  end)

  local nextSend = 0
  hook.Add('Tick', 'vortex', function(dt)
    local list = current()
    local now = lovr.timer.getTime()
    if now >= nextSend and changed(list) then
      nextSend = now + 0.1
      sent = list
      setLifts(list) -- the server's own player movement uses the same list
      net.Start('vortex_list')
      write(list)
      net.Broadcast()
    end
    if #list == 0 then return end
    -- props in a column: cancel gravity (the world's is -16) and ease toward the lift's motion
    local L = pm.LIFT
    for _, pr in ipairs(SV.props) do
      local c = pr.collider
      if not pr.frozen and not pr.heldBy and not pr.ghost and c and not c:isDestroyed() then
        local x, y, z = c:getPosition()
        for _, b in ipairs(list) do
          local dx, dz = x - b[1], z - b[3]
          local d2 = dx * dx + dz * dz
          if y >= b[2] - 0.5 and y < b[2] + vortex.H and d2 < vortex.R * vortex.R then
            local m = c:getMass()
            local vx, vy, vz = c:getLinearVelocity()
            local d = math.sqrt(d2)
            local fx, fz = 0, 0
            if d > 0.05 then
              local tx, tz, nx, nz = -dz / d, dx / d, -dx / d, -dz / d
              local inward = (y - b[2]) / vortex.H > 0.85 and -L.fling or L.pull * d / vortex.R
              local kt = L.swirl - (vx * tx + vz * tz)
              local kn = inward - (vx * nx + vz * nz)
              fx, fz = (tx * kt + nx * kn) * L.accel, (tz * kt + nz * kn) * L.accel
            end
            c:applyForce(m * fx, m * (16 + (L.up - vy) * L.accel), m * fz)
            c:setAwake(true)
            break
          end
        end
      end
    end
  end)

elseif CLIENT then
  local cl = require 'client.game'

  net.Receive('vortex_list', function()
    local list = {}
    for i = 1, net.ReadUInt(8) do list[i] = { net.ReadFloat(), net.ReadFloat(), net.ReadFloat() } end
    vortex.list = list
    setLifts(list)
  end)

  hook.Add('Think', 'vortex', function()
    -- leaving a server: its columns go with it
    if cl.state ~= 'connected' and #pm.lifts > 0 then pm.lifts, vortex.list = {}, nil end
  end)

  -- the column: wisps of air spiraling up (additive, pale blue-white), denser near the ground
  local m = lovr.math.newMat4()
  local WISPS = 90
  local function draw(pass)
    local list = vortex.list
    if not list or #list == 0 then return end
    local t = lovr.timer.getTime()
    pass:push('state')
    pass:setDepthWrite(false)
    pass:setFaceCull(false)
    pass:setShader()
    pass:setBlendMode('add', 'alphamultiply')
    for bi, b in ipairs(list) do
      for i = 1, WISPS do
        local seed = i * 7.31 + bi * 3.7
        local k = ((t * 0.18 + i / WISPS + math.sin(seed) * 0.05) % 1) -- height fraction, rising
        local h = k * k * vortex.H -- spend longer near the bottom
        local r = vortex.R * (0.35 + 0.6 * ((math.sin(seed * 1.9) + 1) / 2)) * (0.6 + 0.4 * k)
        local a = t * (1.6 - k * 0.6) + seed
        local x, y, z = b[1] + math.cos(a) * r, b[2] + h, b[3] + math.sin(a) * r
        local fade = math.min(1, k * 8) * (1 - k)
        pass:setColor(0.75, 0.85, 1, 0.22 * fade)
        m:identity():translate(x, y, z):rotate(-a, 0, 1, 0):scale(0.06, 0.06, 0.6 + 0.5 * k)
        pass:sphere(m, 4, 2)
      end
      -- dust ring at the base
      pass:setColor(0.8, 0.7, 0.55, 0.12)
      for i = 1, 16 do
        local a = -t * 2.2 + i * math.pi / 8
        local r = vortex.R * 0.8
        m:identity():translate(b[1] + math.cos(a) * r, b[2] + 0.15, b[3] + math.sin(a) * r):rotate(-a, 0, 1, 0)
          :scale(0.15, 0.08, 0.5)
        pass:sphere(m, 4, 2)
      end
    end
    pass:pop('state')
  end
  hook.Add('PostDrawOpaque', 'vortex', draw)
end

return vortex
