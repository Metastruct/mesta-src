-- Level description + physics world construction, shared by server and client so that
-- prediction collides against exactly the same geometry.
local pm = require 'shared.pmove'
local mapfile = require 'shared.mapfile'

local level = {}

level.defs = {
  dunes = {
    model = 'assets/models/dunes_path_fixed.glb', -- tools/fix_glb.py: normals + RGBA colors
    scale = 0.01,                 -- the tile is authored in centimeters
    collide = { D_tile_walk = true },
    hide = {},                    -- nodes not to draw
    trees = { count = 70, seed = 1337, radius = 120, clear = 9, model = 'assets/models/tree.glb', scale = 0.55 },
    spawns = { { 0, 0, 0 }, { 3, 0, 2 }, { -3, 0, 2 }, { 2, 0, -3 }, { -2, 0, -3 } },
    props = { count = 12 },
    sky = 'night',
    -- point lights (client only). y is height above the ground at x, z. lamp = draw a lamp post there
    lights = {
      { x = 5, z = -6, height = 3.2, color = { 1.0, 0.72, 0.42 }, intensity = 9, range = 16, lamp = true },
      { x = 20, z = -14, height = 2.4, color = { 1.0, 0.75, 0.45 }, intensity = 5, range = 8 }, -- inside the hut
    },
    surface = 'sand',             -- footstep sound set (assets/sounds/footsteps)
    -- the lake: a disc of water at height `level` (tools/carve_lake.py digs the bowl under it;
    -- cx/cz/radius/level must match that tool, which checks that the sand buries the disc's rim and
    -- the shoreline falls inside it, r ~ 9 m). Submerged bodies get buoyancy (pmove swims, the server
    -- floats props); the client draws the surface (client/view.lua). nil = no water on this map
    water = { cx = -24, cz = 0, radius = 12, level = -0.8 },
    -- static models standing on the ground (exact mesh collision). height: meters tall; yaw: radians;
    -- sink: meters below the lowest ground under the footprint (default 0.3)
    models = {
      { model = 'assets/models/radio_tower.glb', x = 34, z = -46, yaw = 0.6, height = 24, sink = 0.5 },
      -- the indoor building (3.3): walk in through the door, windows on the side walls
      { model = 'assets/models/hut.glb', x = 20, z = -14, yaw = 0.5, sink = 0.05 },
    },
    -- spawn-list props the server places when the map starts (by spawn-list name; yaw: radians)
    startProps = {
      { name = 'Radio', x = 3.6, z = -5.2, yaw = -0.6 }, -- front toward the spawn
      { name = 'Bonfire', x = 6.5, z = -1.5 }, -- the campsite's fire, unlit until someone lights it
    },
  },
  map2 = {
    model = 'assets/models/map2.glb', -- tools/make_map2.py: a terraced quarry, lake in the middle
    scale = 1,                        -- generated in metres, Y-up like glTF (one node, 'Walk')
    collide = { Walk = true },
    hide = {},
    trees = { count = 40, seed = 2024, radius = 88, clear = 9, model = 'assets/models/tree.glb', scale = 0.55 },
    -- the benches ring the lake; spawns sit on the dry beach around the waterline (r ~ 53)
    spawns = { { 51, 0, 15 }, { 1, 0, 53 }, { -50, 0, 17 }, { -32, 0, -42 }, { 30, 0, -43 } },
    props = { count = 12 },
    sky = 'day',
    surface = 'stone',
    -- the lake IS the quarry basin. The water disc reaches past the lobed shoreline everywhere
    -- (tools/make_map2.py keeps the terrain above -0.8 out to r=50), so the disc rim stays buried
    water = { cx = 0, cz = 0, radius = 50, level = -0.8 },
  },
}

level.default = 'dunes'

-- what a map from a file (maps/<name>.mmap, shared/mapfile.lua) has where the others have a def
level.fileDef = { sky = 'day', surface = 'stone' }

-- is there such a map: in this file, or as a file?
function level.exists(name) return level.defs[name] ~= nil or mapfile.find(name) ~= nil end

-- world transform of every node of a ModelData (lovr ModelData poses are parent-relative)
local function nodeWorldTransforms(data)
  local out = {}
  local function visit(node, parent)
    local x, y, z, sx, sy, sz, angle, ax, ay, az = data:getNodeTransform(node)
    local m = lovr.math.newMat4(x, y, z, sx, sy, sz, angle, ax, ay, az)
    -- note: ModelData:getNodeTransform already returns the transform composed with the parents
    out[node] = m
    local child = data:getNodeChild(node)
    while child do
      visit(child, m)
      child = data:getNodeSibling(child)
    end
  end
  -- visit every root (nodes without a parent)
  for i = 1, data:getNodeCount() do
    if not data:getNodeParent(i) then visit(i, nil) end
  end
  return out
end
level.nodeWorldTransforms = nodeWorldTransforms

function level.rootTransform(def)
  local m = lovr.math.newMat4()
  if def.rotate then m:rotate(unpack(def.rotate)) end
  m:scale(def.scale or 1)
  return m
end

-- Build collision triangles for the chosen nodes, scaled into meters.
local function collisionMesh(data, def)
  local transforms = nodeWorldTransforms(data)
  local verts, indices = {}, {}
  local root = level.rootTransform(def)
  for node = 1, data:getNodeCount() do
    local name = data:getNodeName(node)
    local mesh = data:getNodeMesh(node)
    if mesh and (not def.collide or def.collide[name]) then
      local m = lovr.math.newMat4(root):mul(transforms[node])
      local v, idx = data:getTriangles(mesh, m)
      local base = #verts / 3
      for i = 1, #v do verts[#verts + 1] = v[i] end
      for i = 1, #idx do indices[#indices + 1] = idx[i] + base end
    end
  end
  return verts, indices
end

-- Ray down onto the level mesh to find ground height (nil off the map). A vertical ray exactly along a
-- mesh edge can slip between its two triangles, so a miss is retried once a centimetre to the side.
local function groundAt(world, x, z)
  local c, shape, px, py, pz = world:raycast(x, 500, z, x, -500, z, 'world')
  if not c then
    x, z = x + 0.011, z + 0.013
    c, shape, px, py, pz = world:raycast(x, 500, z, x, -500, z, 'world')
  end
  return c and py or nil
end
level.groundAt = groundAt

local TAGS = { 'world', 'prop', 'player', 'debris', 'held', 'ghost', 'rider', 'clip' }

local function newWorld()
  local world = lovr.physics.newWorld({
    tags = TAGS,
    staticTags = { 'world', 'clip' },
    maxColliders = 4096,
    allowSleep = true,
  })
  world:setGravity(0, -16, 0)
  -- a carried prop passes through player capsules (no fighting the holder, no shoving people with it);
  -- movement casts use pm.FILTER ('world prop'), so nobody can stand on one either
  world:disableCollisionBetween('player', 'held')
  -- a rider's capsule is tagged 'rider' while they ride a plane/vehicle; it must not collide with
  -- props or the kinematic capsule inside the hull shoves it around (mounted planes sank)
  world:disableCollisionBetween('rider', 'prop')
  -- ghost props (text screens, mirrors) touch nothing; tools still aim at them (raycasts that include 'ghost').
  -- 'clip' walls stop only people, and those move by pmove's casts
  for _, tag in ipairs(TAGS) do
    world:disableCollisionBetween('ghost', tag)
    world:disableCollisionBetween('clip', tag)
  end
  return world
end

-- A map from a file: like level.load, but the info has `big` (shared/bigmap.lua) and no data, ground, trees or models
function level.loadFile(name, path)
  path = path or mapfile.find(name)
  if not path then
    error(string.format('there is no map "%s": it is not in shared/level.lua, and no %s.mmap in %s', tostring(name), tostring(name),
      table.concat(mapfile.folders(), ' or ')), 0)
  end
  local file, why = mapfile.open(path)
  if file then why = file:check(lovr.graphics == nil or not lovr.graphics.isInitialized()) end
  if why then error(string.format('the map %s cannot be used: %s', path, why), 0) end
  local def = level.fileDef
  local world = newWorld()
  local big = require('shared.bigmap').build(file, world)
  pm.water, pm.pools, pm.ladders, pm.gates = nil, big.pools, big.ladders, big.gates
  pm.FILTER = 'world prop clip'
  local info = { name = name, def = def, world = world, big = big, path = path, bottom = big.bottom, trees = {}, spawns = big.spawns,
    propSpawns = {}, lights = {}, models = {} }
  level.current = info
  return info
end

-- Creates the physics World with level geometry. Returns info table:
--   { world, def, bottom (who falls below it starts again), trees = { {x,y,z,yaw,scale}, ... }, spawns = {...}, propSpawns = {...},
--     models = { {path, x, y, z, yaw, scale, offset = {x, y, z}, collider}, ... } }
-- A name that is not in level.defs is a map from a file (path: which one, default: mapfile.find)
function level.load(name, path)
  name = name or level.default
  if not level.defs[name] then return level.loadFile(name, path) end
  local def = level.defs[name]
  local world = newWorld()

  local data = lovr.data.newModelData(def.model)
  local verts, indices = collisionMesh(data, def)
  local ground = world:newMeshCollider(verts, indices)
  ground:setTag('world')
  ground:setFriction(0.9)

  local info = { name = name, def = def, world = world, data = data, ground = ground, trees = {}, spawns = {}, propSpawns = {},
    bottom = -100 }

  -- the lake (if any): swimming reads pm.water, the client draws the surface from it
  info.water = def.water
  pm.water, pm.pools, pm.ladders, pm.gates = def.water, {}, {}, {}
  pm.FILTER = 'world prop'

  -- spawns snapped onto the ground
  for i, sp in ipairs(def.spawns) do
    local y = groundAt(world, sp[1], sp[3]) or 0
    info.spawns[i] = { sp[1], y + 0.05, sp[3] }
  end

  -- point lights snapped onto the ground
  info.lights = {}
  for i, l in ipairs(def.lights or {}) do
    local y = (groundAt(world, l.x, l.z) or 0) + (l.height or 3)
    info.lights[i] = { x = l.x, y = y, z = l.z, color = l.color or { 1, 1, 1 }, intensity = l.intensity or 10,
      range = l.range or 20, lamp = l.lamp, ground = y - (l.height or 3) }
  end

  -- trees, deterministic so server and every client agree without sending them
  if def.trees then
    local t = def.trees
    local rng = lovr.math.newRandomGenerator(t.seed)
    local tries = 0
    while #info.trees < t.count and tries < t.count * 20 do
      tries = tries + 1
      local x = (rng:random() * 2 - 1) * t.radius
      local z = (rng:random() * 2 - 1) * t.radius
      local yaw = rng:random() * math.pi * 2
      local s = t.scale * (0.7 + rng:random() * 0.6)
      if x * x + z * z > t.clear * t.clear and not (def.water
          and (x - def.water.cx) ^ 2 + (z - def.water.cz) ^ 2 < (def.water.radius + 3) ^ 2) then
        local y = groundAt(world, x, z)
        if y then
          info.trees[#info.trees + 1] = { x, y, z, yaw, s }
          -- trunk collider
          local trunk = world:newCylinderCollider(x, y + 2 * s, z, 0.35 * s, 4 * s)
          trunk:setOrientation(math.pi / 2, 1, 0, 0)
          trunk:setKinematic(true)
          trunk:setTag('world')
        end
      end
    end
  end

  -- static models: scaled to their height, standing on the ground, exact triangle-mesh collision
  info.models = {}
  for _, m in ipairs(def.models or {}) do
    local data = lovr.data.newModelData(m.model)
    local v, idx = data:getTriangles()
    local minx, miny, minz, maxx, maxy, maxz = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
    for i = 1, #v, 3 do
      minx, maxx = math.min(minx, v[i]), math.max(maxx, v[i])
      miny, maxy = math.min(miny, v[i + 1]), math.max(maxy, v[i + 1])
      minz, maxz = math.min(minz, v[i + 2]), math.max(maxz, v[i + 2])
    end
    local s = (m.height or (maxy - miny)) / (maxy - miny)
    local cx, cz = (minx + maxx) / 2, (minz + maxz) / 2
    local yaw = m.yaw or 0
    local cs, sn = math.cos(yaw), math.sin(yaw)
    -- stand on the lowest ground under the footprint (center and corners), then sink `sink` m more, so on a
    -- slope no leg floats
    local y = groundAt(world, m.x, m.z) or 0
    local hx, hz = (maxx - minx) / 2 * s, (maxz - minz) / 2 * s
    for _, c in ipairs({ { -hx, -hz }, { hx, -hz }, { -hx, hz }, { hx, hz } }) do
      local gy = groundAt(world, m.x + c[1] * cs + c[2] * sn, m.z - c[1] * sn + c[2] * cs)
      if gy and gy < y then y = gy end
    end
    y = y - (m.sink or 0.3) + (m.y or 0)
    local out = {}
    for i = 1, #v, 3 do
      local lx, ly, lz = (v[i] - cx) * s, (v[i + 1] - miny) * s, (v[i + 2] - cz) * s
      -- rotate about +Y by yaw (same as mat4:rotate(yaw, 0, 1, 0))
      out[i], out[i + 1], out[i + 2] = m.x + lx * cs + lz * sn, y + ly, m.z - lx * sn + lz * cs
    end
    local c = world:newMeshCollider(out, idx)
    c:setTag('world')
    info.models[#info.models + 1] = { path = m.model, x = m.x, y = y, z = m.z, yaw = yaw, scale = s,
      offset = { -cx, -miny, -cz }, collider = c }
  end

  -- prop spawn points in a ring around the origin
  if def.props then
    local rng = lovr.math.newRandomGenerator(4242)
    for i = 1, def.props.count do
      local a = i / def.props.count * math.pi * 2
      local r = 6 + rng:random() * 6
      local x, z = math.cos(a) * r, math.sin(a) * r
      local y = groundAt(world, x, z) or 0
      local size = 0.5 + rng:random() * 0.6
      info.propSpawns[i] = { x = x, y = y + size / 2 + 0.5 * i % 3, z = z, size = size, kind = (i % 4 == 0) and 'ball' or 'crate' }
    end
  end

  level.current = info
  return info
end

return level
