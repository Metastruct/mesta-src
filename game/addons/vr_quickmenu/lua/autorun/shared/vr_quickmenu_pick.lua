-- vr_quickmenu's choice, as a pure function: on the client (client/vr_quickmenu.lua is the menu) and in the headless
-- tests (game/tests/run.lua, --test quickmenu). Not on the server.
--   quickmenu.pick(sx, sy, sz, x, y, z, q, entries [, threshold]) -> the direction the hand moved toward, or nil
--     sx, sy, sz: where the hold started; x, y, z: the hand now (both in the room); q: the controller's orientation
--     now (a quat); entries: dir -> entry (only directions with an entry can be chosen); threshold: meters
--     (quickmenu.threshold, 0.09)
if SERVER then return end

quickmenu = quickmenu or {}
quickmenu.threshold = quickmenu.threshold or 0.09 -- meters of hand movement to light a label
quickmenu.DIRS = { '+x', '-x', '+y', '-y', '+z', '-z' }
quickmenu.AXIS = { ['+x'] = { 1, 0, 0 }, ['-x'] = { -1, 0, 0 }, ['+y'] = { 0, 1, 0 }, ['-y'] = { 0, -1, 0 },
  ['+z'] = { 0, 0, 1 }, ['-z'] = { 0, 0, -1 } }

-- the displacement from the start, along the controller's axes as they point now; the longest one past the
-- threshold wins
function quickmenu.pick(sx, sy, sz, x, y, z, q, entries, threshold)
  local dx, dy, dz = x - sx, y - sy, z - sz
  local best, bestDot = nil, threshold or quickmenu.threshold
  for _, dir in ipairs(quickmenu.DIRS) do
    if entries[dir] then
      local a = quickmenu.AXIS[dir]
      local wa = q * vec3(a[1], a[2], a[3])
      local dot = dx * wa.x + dy * wa.y + dz * wa.z
      if dot > bestDot then best, bestDot = dir, dot end
    end
  end
  return best
end
