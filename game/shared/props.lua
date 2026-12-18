-- Prop catalog, shared by the server and clients.
--
-- Model props: props.model(path) loads a glTF file once and gives its convex collision hull (built from the
-- mesh vertices), its bounding box and the scale that makes its largest side `size` meters. The collider
-- position is the middle of the bounding box, so carrying, spawning and drawing work like for crates.
-- Snapshots send a model prop's index in the model list (props.models), so both realms must register the
-- same models in the same order: register them from shared code only.
--
-- The spawn list (the tool gun's Prop Spawner) is props.spawnlist; addons add entries with props.add:
--   props.add({ name = 'Moai', model = 'assets/models/moai.glb', size = 2.4, com = 0.3 })   -- a model prop
--     com: center of mass height as a fraction of the model's height (0 = bottom), so tall things stand up
--     (default: the middle of the convex hull)
--   props.add({ name = 'Crate', kind = 'crate', size = 0.8 })                    -- 'crate' or 'ball'
local props = { models = {}, byPath = {}, spawnlist = {} } -- byPath: 'path@size' -> model

local MAX_HULL_POINTS = 2000 -- vertices are thinned to this many before building the hull

-- the model's vertices with node transforms applied (flat x, y, z list), or nil
local function vertices(path)
  local ok, data = pcall(lovr.data.newModelData, path)
  if not ok then return nil, data end
  local v = data:getTriangles()
  return v
end

-- Register (or look up) a model. size: largest side in meters; com: see props.add. Returns the model entry:
--   { index, path, size, scale, center = {x, y, z} (model space), half = {hx, hy, hz} (meters), shape, mass }
function props.model(path, size, com)
  local key = path .. '@' .. tostring(size or 1) .. '@' .. tostring(com)
  local m = props.byPath[key]
  if m then return m end
  local v, err = vertices(path)
  if not v or #v < 12 then error('props: could not load ' .. path .. ': ' .. tostring(err)) end
  local minx, miny, minz, maxx, maxy, maxz = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
  for i = 1, #v, 3 do
    local x, y, z = v[i], v[i + 1], v[i + 2]
    if x < minx then minx = x end if x > maxx then maxx = x end
    if y < miny then miny = y end if y > maxy then maxy = y end
    if z < minz then minz = z end if z > maxz then maxz = z end
  end
  local cx, cy, cz = (minx + maxx) / 2, (miny + maxy) / 2, (minz + maxz) / 2
  local scale = (size or 1) / math.max(maxx - minx, maxy - miny, maxz - minz)
  -- hull points in meters around the center, deduplicated on a 1 cm grid and thinned
  local seen, points = {}, {}
  local n = #v / 3
  local step = math.max(1, math.floor(n / MAX_HULL_POINTS))
  for i = 0, n - 1, step do
    local x, y, z = (v[i * 3 + 1] - cx) * scale, (v[i * 3 + 2] - cy) * scale, (v[i * 3 + 3] - cz) * scale
    local key = string.format('%d,%d,%d', x * 100, y * 100, z * 100)
    if not seen[key] then
      seen[key] = true
      points[#points + 1] = x points[#points + 1] = y points[#points + 1] = z
    end
  end
  local hx, hy, hz = (maxx - minx) * scale / 2, (maxy - miny) * scale / 2, (maxz - minz) * scale / 2
  m = {
    index = #props.models + 1, path = path, size = size or 1, scale = scale,
    center = { cx, cy, cz }, half = { hx, hy, hz },
    shape = lovr.physics.newConvexShape(points),
    -- like crates (20 kg per cubic meter + 2), on half the bounding box: models don't fill their box
    mass = 20 * (8 * hx * hy * hz) * 0.5 + 2,
    com = com and { 0, -hy + 2 * hy * com, 0 } or nil, -- collider-local center of mass
  }
  props.models[m.index] = m
  props.byPath[key] = m
  return m
end

-- How far from a surface (with normal nx, ny, nz) a prop's center goes so it rests on it.
function props.offset(entry, nx, ny, nz)
  if entry.model then
    local h = props.model(entry.model, entry.size, entry.com).half
    return math.abs(nx) * h[1] + math.abs(ny) * h[2] + math.abs(nz) * h[3] + 0.02
  end
  return entry.size / 2 + 0.02
end

function props.add(entry)
  if entry.model then
    entry.kind = 'model'
    props.model(entry.model, entry.size, entry.com)
  end
  entry.index = #props.spawnlist + 1
  props.spawnlist[entry.index] = entry
  return entry
end

props.add({ name = 'Small crate', kind = 'crate', size = 0.5 })
props.add({ name = 'Crate', kind = 'crate', size = 0.8 })
props.add({ name = 'Big crate', kind = 'crate', size = 1.4 })
props.add({ name = 'Huge crate', kind = 'crate', size = 2.4 })
props.add({ name = 'Small ball', kind = 'ball', size = 0.4 })
props.add({ name = 'Ball', kind = 'ball', size = 0.8 })
props.add({ name = 'Big ball', kind = 'ball', size = 1.5 })
props.add({ name = 'Tree', model = 'assets/models/tree.glb', size = 4.5, com = 0.08 })
props.add({ name = 'Small tree', model = 'assets/models/tree.glb', size = 2, com = 0.08 })
props.add({ name = 'Moai', model = 'assets/models/moai.glb', size = 2.4, com = 0.25 })
props.add({ name = 'Radio tower', model = 'assets/models/radio_tower.glb', size = 8, com = 0.15 })

return props
