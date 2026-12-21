-- vr_holster's slot behind the head, as a pure function: on the client (client/vr_holster.lua is the holster) and in
-- the headless tests (game/tests/run.lua, --test holster). Not on the server.
--   holster.zone(hx, hy, hz, q, x, y, z) -> is a hand at x, y, z in the slot of a head at hx, hy, hz facing q (a quat)?
--     Both in the room's coordinates, so turning with the stick doesn't matter.
if SERVER then return end

holster = holster or {}
holster.depth = holster.depth or 0.35 -- meters behind the plane of the face
holster.reach = holster.reach or 0.45 -- meters from the head
holster.below = holster.below or 0.25 -- how far below the head (meters) the hand may be

function holster.zone(hx, hy, hz, q, x, y, z)
  local rx, ry, rz = x - hx, y - hy, z - hz
  local f = q * vec3(0, 0, -1)
  local fl = math.sqrt(f.x * f.x + f.z * f.z)
  if fl < 1e-3 then return false end -- looking straight up or down: no "behind"
  local behind = -(rx * f.x + rz * f.z) / fl
  return behind > 0.02 and behind < holster.depth and rx * rx + ry * ry + rz * rz < holster.reach ^ 2
    and ry > -holster.below
end
