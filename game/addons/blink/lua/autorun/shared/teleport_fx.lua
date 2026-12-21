-- Teleport effects for every teleport the server makes with SV.teleport (the blink weapon, aowl's !goto and !bring,
-- ply:SetPos): a whoosh where the player left and another where they arrive, both 3D so others hear them, and a
-- short shimmer of light at both ends. The player who teleported hears both in their head.
-- Server: the PlayerTeleported(p, x, y, z, fromx, fromy, fromz) hook sends net message teleport_fx
--   (u16 player id, then float from x, y, z, to x, y, z) to everyone.
-- Client: other players' old snapshots (from before the jump) are dropped, so they don't slide across the gap.
-- Sounds: assets/sounds/teleport_out.ogg and teleport_in.ogg, made by tools/gen_teleport_sounds.py (CC0).
local net = require 'shared.net'

local OUT = 'addons/blink/assets/sounds/teleport_out.ogg'
local IN = 'addons/blink/assets/sounds/teleport_in.ogg'

if SERVER then
  net.AddNetworkString('teleport_fx')
  hook.Add('PlayerTeleported', 'teleport_fx', function(p, x, y, z, fx, fy, fz)
    if not fx then return end
    net.Start('teleport_fx')
    net.WriteUInt(p.id, 16)
    net.WriteFloat(fx) net.WriteFloat(fy) net.WriteFloat(fz)
    net.WriteFloat(x) net.WriteFloat(y) net.WriteFloat(z)
    net.Broadcast()
  end)
end

if CLIENT then
  local cl = require 'client.game'
  local sounds = require 'client.sounds'

  local fx = {} -- { x, y, z, t0, arrive }
  local LIFE = 0.6

  net.Receive('teleport_fx', function()
    local id = net.ReadUInt(16)
    local x0, y0, z0 = net.ReadFloat(), net.ReadFloat(), net.ReadFloat()
    local x1, y1, z1 = net.ReadFloat(), net.ReadFloat(), net.ReadFloat()
    local now = lovr.timer.getTime()
    local pitch = 0.95 + lovr.math.random() * 0.1
    if id == cl.myId then
      sounds.playFile(OUT, nil, nil, nil, 0.45, pitch)
      sounds.playFile(IN, nil, nil, nil, 0.7, pitch)
    else
      sounds.playFile(OUT, x0, y0 + 1, z0, 0.9, pitch)
      sounds.playFile(IN, x1, y1 + 1, z1, 0.9, pitch)
      -- snapshots from before the jump would interpolate them across the gap: keep only those at the new place
      local p = cl.players[id]
      if p and p.snaps then
        for i = #p.snaps, 1, -1 do
          local s = p.snaps[i]
          if (s.x - x1) ^ 2 + (s.z - z1) ^ 2 > 1 then table.remove(p.snaps, i) end
        end
      end
    end
    fx[#fx + 1] = { x0, y0, z0, now, false }
    fx[#fx + 1] = { x1, y1, z1, now, true }
  end)

  hook.Add('PostDrawOpaque', 'teleport_fx', function(pass)
    if #fx == 0 then return end
    local now = lovr.timer.getTime()
    pass:push('state')
    pass:setShader()
    pass:setBlendMode('add', 'alphamultiply')
    pass:setDepthWrite(false)
    for i = #fx, 1, -1 do
      local e = fx[i]
      local k = (now - e[4]) / LIFE
      if k >= 1 then
        table.remove(fx, i)
      else
        -- leaving: a column that thins out and rises; arriving: one that gathers in from wide to the body
        local a = (1 - k) ^ 2
        local r = e[5] and (0.6 - 0.3 * k) or (0.35 * (1 - k) + 0.05)
        local h = 1.9 + (e[5] and 0 or k * 0.8)
        pass:setColor(0.3, 0.8, 1, 0.35 * a)
        pass:cylinder(e[1], e[2] + h / 2, e[3], r, h, math.pi / 2, 1, 0, 0, false)
        pass:setColor(0.6, 0.95, 1, 0.6 * a)
        local ring = (0.25 + k * 0.6) * 2
        pass:torus(mat4(e[1], e[2] + 0.04, e[3]):rotate(-math.pi / 2, 1, 0, 0):scale(ring, ring, 0.04), 40, 6)
      end
    end
    pass:pop('state')
  end)
end
