-- Holding the jump key jumps again the moment you land: autojump 1. It lets go of the key while you are in the air, so
-- that every landing counts as a new press. With bunnyhop.lua this is how one gets fast.
-- A port of Metastruct's fast_addons/client/autojump.lua (Jule, Python1320, Ducky_Canard, notcake, PotcFdk and others).
-- license not defined
--
-- Convars: autojump, autojump_speed. Hook: CanAutojump() - return false where the jump key means something else.
local con = require 'shared.convar'
local pm = require 'shared.pmove'
local proto = require 'shared.proto'
local cl = require 'client.game'

local autojump = con.var({ name = 'autojump', default = 0, flags = { archive = true },
  help = 'Holding the jump key jumps again whenever you land' })
local speedVar = con.var({ name = 'autojump_speed', default = 19, min = 0, max = 300, flags = { archive = true },
  help = 'autojump waits on the ground while you are faster than this, m/s (4 times as much while you run)' })

local grounded = 0 -- ticks on the ground with the key held
local wet = -1 -- when we were last in water

hook.Add('CreateMove', 'autojump', function(cmd)
  if bit.band(cmd.buttons, proto.IN_JUMP) == 0 then return end
  local s = cl.pred
  if not autojump:bool() or not s or s.noclip or s.dead or (bhop and bhop.seat) then return end
  if hook.Run('CanAutojump') == false then return end
  if not s.onground and pm.ladderAt(s) then return end -- the key lets go of a ladder
  local without = bit.band(cmd.buttons, bit.bnot(proto.IN_JUMP))
  local most = speedVar:num() * (bit.band(cmd.buttons, proto.IN_SPEED) ~= 0 and 4 or 1)
  if s.onground and s.vx * s.vx + s.vy * s.vy + s.vz * s.vz < most * most then
    grounded = grounded + 1
    if grounded > 100 then -- it does not get us off the ground: press it anew
      grounded = 0
      cmd.buttons = without
    end
    return
  end
  grounded = 0
  -- in water the key swims up, and just above it, too: else one bobs there
  local now = lovr.timer.getTime()
  if pm.surface(s.x, s.y - 0.1, s.z, pm.height(s)) then wet = now end
  if now - wet < 0.4 then return end
  cmd.buttons = without
end)
