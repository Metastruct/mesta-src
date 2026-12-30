-- Sit-Anywhere style sitting: hold walk (+speed) and press use (E) to sit on whatever is under your
-- feet -- a crate, a ledge, the ground. While sitting your position is overridden every tick, so a
-- crate you sit on can be carried, physgunned or knocked over and you ride along with it. Use again
-- (walk+E) or jump to stand up.

local proto = require 'shared.proto'

local lastButtons = {} -- player id -> buttons of the previous tick, for press edges

local function stand(p)
  if not p.sitting then return end
  p.sitting = nil
end
hook.Add('PlayerTeleported', 'sit', stand) -- or the seat would take them back

local function sit(p)
  local s = p.state
  if s.dead then return end
  -- what is under the feet? a prop you stand on, or the map itself
  local c, _, hx, hy, hz = SV.world:raycast(s.x, s.y + 0.3, s.z, s.x, s.y - 1.5, s.z, 'world prop')
  if not c then return end
  local prop = SV.grab.propOf(c)
  if prop and not prop.collider:isDestroyed() then
    -- the hit point in the prop's local axes, so the seat rides along when the prop moves
    local lx, ly, lz = c:getLocalPoint(vec3(hx, hy + 0.02, hz))
    p.sitting = { prop = prop, offset = { lx, ly, lz } }
  else
    p.sitting = { world = { x = hx, y = hy + 0.02, z = hz } }
  end
end

hook.Add('Tick', 'sit', function(dt)
  for _, p in pairs(SV.players) do
    local b = p.buttons or 0
    local prev = lastButtons[p.id] or 0
    lastButtons[p.id] = b
    local useEdge = bit.band(b, proto.IN_USE) ~= 0 and bit.band(prev, proto.IN_USE) == 0
    local jumpEdge = bit.band(b, proto.IN_JUMP) ~= 0 and bit.band(prev, proto.IN_JUMP) == 0
    if useEdge and bit.band(b, proto.IN_SPEED) ~= 0 then
      if p.sitting then stand(p) else sit(p) end
    elseif jumpEdge and p.sitting then
      stand(p)
    end
  end
end)

hook.Add('PlayerPostMove', 'sit', function(p, cmd, dt)
  local s = p.state
  local sitting = p.sitting
  if not sitting then return end
  if s.dead then p.sitting = nil return end
  if sitting.prop then
    local c = sitting.prop.collider
    if not c or c:isDestroyed() then p.sitting = nil return end
    local wx, wy, wz = c:getWorldPoint(vec3(sitting.offset[1], sitting.offset[2], sitting.offset[3]))
    s.x, s.y, s.z = wx, wy, wz
  else
    s.x, s.y, s.z = sitting.world.x, sitting.world.y, sitting.world.z
  end
  s.vx, s.vy, s.vz = 0, 0, 0
end)

hook.Add('PlayerDisconnected', 'sit', function(p) lastButtons[p.id] = nil end)