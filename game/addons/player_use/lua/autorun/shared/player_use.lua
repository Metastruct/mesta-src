-- Using a player: press E (+use) on another player and they briefly look at you.
-- The server notices the use (main.lua runs the PlayerUsed hook when +use is pressed on a player) and tells
-- the used player's client, which pulls their view toward you for half a second -- like GMod's player_use,
-- here view-only: no movement push, no sound, no chat. Bots are handled by the bots addon instead (+use
-- cycles a bot: stand facing you / follow you / back to normal).
--
-- Network:
--   player_use_face  server -> used player: u16 user id. Rate limited server-side: 4 per second per target.
-- Convars: none (the look-at duration and blend are fixed; it is a social tap, not a setting)

if SERVER then
  util.AddNetworkString('player_use_face')

  local lastUse = {} -- target id -> lovr time of the last message (rate limit)
  hook.Add('PlayerUsed', 'player_use', function(user, target)
    if target.bot then return end -- bots react through the bots addon instead
    local t = lovr.timer.getTime()
    if lastUse[target.id] and t - lastUse[target.id] < 0.25 then return end
    lastUse[target.id] = t
    net.Start('player_use_face')
    net.WriteUInt(user.id, 16)
    net.Send(target)
  end)

  hook.Add('PlayerDisconnected', 'player_use', function(p) lastUse[p.id] = nil end)

elseif CLIENT then
  local cl = require 'client.game'
  local input = require 'client.input'
  local util = require 'shared.util'

  local face -- { id, till, last }: who used you, until when their tap holds your view, and when the last blend ran
  net.Receive('player_use_face', function()
    local id = net.ReadUInt(16)
    if id ~= cl.myId then
      local t = lovr.timer.getTime()
      face = { id = id, till = t + 0.5, last = t }
    end
  end)

  -- pull your view toward the player who used you, briefly; the mouse keeps fighting it, and it lets go after
  -- half a second (in VR the headset owns the view, so this only affects desktop)
  hook.Add('Tick', 'player_use', function(cmd)
    if not face then return end
    local t = lovr.timer.getTime()
    if t >= face.till then face = nil return end
    local p = cl.players[face.id]
    if not p then face = nil return end
    local x, y, z = cl.playerState(p)
    if not x then return end
    local mx, my, mz = cl.localPosition()
    if not mx then return end
    local dx, dz = x - mx, z - mz
    local wantYaw = math.atan2(-dx, -dz)
    local wantPitch = math.atan2(y - my, math.max(0.1, math.sqrt(dx * dx + dz * dz)))
    -- time-based blend (Tick runs on the network tick, not the render frame: lovr.timer.getDelta() would
    -- be the frame time, not the time since the last hook call): the same convergence in half a second
    -- whatever the tickrate is
    local k = math.min(1, (t - face.last) * 12)
    face.last = t
    input.yaw = util.lerpAngle(input.yaw, wantYaw, k)
    input.pitch = math.max(-1.55, math.min(1.55, input.pitch + (wantPitch - input.pitch) * k))
  end)
end
