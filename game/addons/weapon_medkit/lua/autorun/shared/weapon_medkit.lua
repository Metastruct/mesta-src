-- weapon_medkit: left click heals whoever you aim at (or yourself if nothing). 25 HP per use,
-- 0.75 s between uses; healing can overheat up to 20 above the normal 100, and the excess drains
-- back at one HP per second. Viewmodel: a white box wearing the green cross texture.

local proto = require 'shared.proto'

local HEAL = 25
local OVERHEAL = 20
local COOLDOWN = 0.75
local TEX = 'addons/weapon_medkit/assets/textures/green-cross.png'

local crossTex
local lastHeal = {} -- server: player id -> time of the last use

local function heal(victim, amount)
  victim.health = math.min(victim.health + amount, 100 + OVERHEAL)
end

weapons.Register({
  name = 'weapon_medkit', print = 'Medkit', slot = 6, pos = 3, -- as in Garry's Mod: between the camera and the tool gun
  holdtype = 'pistol',

  OnCmd = function(p, cmd, dt, pressed, sv)
    if bit.band(pressed, proto.IN_ATTACK) == 0 then return end
    local now = lovr.timer.getTime()
    if lastHeal[p.id] and now - lastHeal[p.id] < COOLDOWN then return end
    lastHeal[p.id] = now
    local hit = sv.trace(p, cmd, 64)
    local target = hit and hit.player
    if not target or target.state.dead then target = p end
    if target.state.dead then return end
    heal(target, HEAL)
    -- tell every client so they can chime at the healed player
    net.Start('medkit_heal')
    net.WriteUInt(target.id, 16)
    net.Broadcast()
  end,

  Draw = function(pass, m)
    if crossTex == nil then
      local ok, t = pcall(lovr.graphics.newTexture, TEX)
      crossTex = ok and t or false
    end
    pass:push('state')
    pass:setShader()
    if crossTex then
      pass:setMaterial(crossTex)
      pass:setColor(1, 1, 1)
    else
      pass:setColor(0.9, 0.9, 0.9)
    end
    pass:box(mat4(m):translate(0, 0, -0.14):scale(0.1, 0.1, 0.18))
    pass:setMaterial()
    pass:setColor(1, 1, 1)
    pass:pop('state')
  end,

  ViewOffset = function(m, bx, by, recoil)
    m:translate(0.19 + bx, -0.18 + by, -0.3 + recoil * 0.05):rotate(recoil * 0.3, 1, 0, 0)
  end,
})

if SERVER then
  net.AddNetworkString('medkit_heal')

  -- the overheal drains back to 100 at one HP per second
  hook.Add('Tick', 'medkit', function(dt)
    for _, p in pairs(SV.players) do
      if p.health and p.health > 100 then p.health = math.max(100, p.health - dt) end
    end
  end)
end

if CLIENT then
  local cl = require 'client.game'
  local sounds = require 'client.sounds'

  -- a soft two-tone chime, synthesized here so the addon needs no audio asset
  do
    local RATE = 44100
    local n = math.floor(0.3 * RATE)
    local s = lovr.data.newSound(n, 'f32', 'mono', RATE)
    local t = {}
    for i = 1, n do
      local tt = (i - 1) / RATE
      local env = math.exp(-tt * 9) * (1 - math.exp(-tt * 300))
      t[i] = (math.sin(tt * 2 * math.pi * 523) * 0.5 + math.sin(tt * 2 * math.pi * 784) * 0.3) * env * 0.5
    end
    s:setFrames(t)
    sounds.defs.medkit = s
  end

  net.Receive('medkit_heal', function()
    local id = net.ReadUInt(16)
    if id == cl.myId then
      sounds.play('medkit')
    else
      local p = cl.players[id]
      if p then
        local x, y, z = cl.playerState(p)
        if x then sounds.play('medkit', x, y + 1.2, z) end
      end
    end
  end)
end