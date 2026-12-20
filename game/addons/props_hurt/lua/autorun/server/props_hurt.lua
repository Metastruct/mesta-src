-- Physics props hurt whoever gets in the way of one moving fast: damage scales with the speed over
-- the threshold, with a short per-prop cooldown so one fast crate does not kill in a single tick.
-- "eventually kill you": sustained contact with a fast prop keeps hitting on the cooldown.

local SPEED = 5     -- m/s; below this a prop is harmless
local COOLDOWN = 0.5
local hurtAt = {}   -- collider -> server time of the last hit

hook.Add('Tick', 'props_hurt', function()
  local now = SV.time
  for _, pr in pairs(SV.props) do
    local c = pr.collider
    if c and not c:isDestroyed() then
      local vx, vy, vz = c:getLinearVelocity()
      local speed = math.sqrt(vx * vx + vy * vy + vz * vz)
      -- hurtless props (the snowball) deal their own damage on impact and never trip this
      if not pr.hurtless and speed > SPEED and (not hurtAt[c] or now - hurtAt[c] > COOLDOWN) then
        local x, y, z = c:getPose()
        local reach = (pr.size or 1) * 0.5 + 0.6
        local hit = false
        for _, p in pairs(SV.players) do
          local s = p.state
          -- the driver of this prop is not hurt by it (their own car); everyone else is
          if not s.dead and not (p.vehicle and p.vehicle.pr == pr) and not (p.plane and p.plane.pr == pr) then
            local dx, dy, dz = s.x - x, s.y + 0.9 - y, s.z - z
            if dx * dx + dy * dy + dz * dz < reach * reach then
              hit = true
              SV.damage(p, nil, math.min(100, (speed - SPEED) * 6))
            end
          end
        end
        if hit then hurtAt[c] = now end
      end
    end
  end
  -- forget colliders of removed props (the map reload drops them all)
  if #hurtAt > 512 then
    for c in pairs(hurtAt) do
      if c:isDestroyed() then hurtAt[c] = nil end
    end
  end
end)