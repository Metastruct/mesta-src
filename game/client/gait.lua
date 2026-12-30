-- How far every player is through their stride: one clock for the legs (client/avatar) and the footstep sounds
-- (client/footsteps), so a step is heard when a foot comes down.
--
-- g.cycle runs 0..1 over two steps: the left foot lands at LAND.l, the right one at LAND.r. That is where the feet of the
-- walk and jog clips (client/anims) touch the ground, at 0 and 0.5 walking and about 0.05 later jogging.
local gait = {}

gait.MIN = 0.5            -- m/s; slower is standing
local WALK_STRIDE = 1.4   -- m in one cycle of the walk clip without the feet sliding
local CROUCH_STRIDE = 1.3
gait.LAND = { walk = { l = 0.0, r = 0.5 }, jog = { l = 0.05, r = 0.55 } }

function gait.new() return { cycle = 0.85, jog = false, moving = false } end

-- metres per cycle. The jog clip covers 5.4 m; slower than a full run the strides are a bit shorter, or it looks like leaping.
function gait.stride(jog, speed, ducked)
  if ducked then return CROUCH_STRIDE end
  if not jog then return WALK_STRIDE end
  return math.max(2.8, math.min(2.2 + 0.43 * speed, 5.4))
end

-- returns 'l' or 'r' when that foot has just come down
function gait.update(g, dt, speed, onground, ducked)
  if not onground or speed <= gait.MIN then
    g.moving, g.jog, g.last = false, false, nil
    g.cycle = g.cycle % 1 < 0.5 and 0.35 or 0.85 -- setting off again, the first step comes soon
    return
  end
  g.moving = true
  g.jog = not ducked and speed >= (g.jog and 1.9 or 2.3)
  local from = g.cycle
  local by = math.min(dt * math.min(speed / gait.stride(g.jog, speed, ducked), 3), 0.45) -- one step at most in a slow frame
  g.cycle = (from + by) % 1
  for foot, at in pairs(g.jog and gait.LAND.jog or gait.LAND.walk) do
    if (at - from) % 1 <= by and (at - from) % 1 > 0 and foot ~= g.last then
      g.last = foot
      return foot
    end
  end
end

return gait
