local util = {}

function util.clamp(x, a, b) if x < a then return a elseif x > b then return b end return x end
function util.lerp(a, b, t) return a + (b - a) * t end

function util.lerpAngle(a, b, t)
  local d = (b - a + math.pi) % (2 * math.pi) - math.pi
  return a + d * t
end

-- view direction from yaw/pitch (yaw 0 = -Z, pitch + = up)
function util.viewDir(yaw, pitch)
  local cp = math.cos(pitch)
  return -math.sin(yaw) * cp, math.sin(pitch), -math.cos(yaw) * cp
end

-- Ray (origin o, unit dir d, max length) vs vertical capsule (segment a..b along Y at x,z, radius r).
-- Returns distance along ray or nil.
function util.rayCapsule(ox, oy, oz, dx, dy, dz, maxlen, cx, y0, y1, cz, r)
  -- closest approach between ray and segment, then refine with sphere test
  local best
  local function sphere(sx, sy, sz)
    local lx, ly, lz = ox - sx, oy - sy, oz - sz
    local b = lx * dx + ly * dy + lz * dz
    local c = lx * lx + ly * ly + lz * lz - r * r
    local disc = b * b - c
    if disc < 0 then return end
    local t = -b - math.sqrt(disc)
    if t < 0 then t = -b + math.sqrt(disc) end
    if t >= 0 and t <= maxlen and (not best or t < best) then best = t end
  end
  -- infinite cylinder part
  local a = dx * dx + dz * dz
  if a > 1e-9 then
    local lx, lz = ox - cx, oz - cz
    local b = lx * dx + lz * dz
    local c = lx * lx + lz * lz - r * r
    local disc = b * b - a * c
    if disc >= 0 then
      local sq = math.sqrt(disc)
      for _, t in ipairs({ (-b - sq) / a, (-b + sq) / a }) do
        if t >= 0 and t <= maxlen then
          local y = oy + dy * t
          if y >= y0 and y <= y1 and (not best or t < best) then best = t end
        end
      end
    end
  end
  sphere(cx, y0, cz)
  sphere(cx, y1, cz)
  return best
end

function util.fmtTime(s)
  return string.format('%d:%02d', math.floor(s / 60), math.floor(s % 60))
end

return util
