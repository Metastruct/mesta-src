-- Drawing maps from a file (shared/bigmap.lua, shared/mapfile.lua). Everything of one kind is in one vertex buffer; the
-- file knows for every 16 m of the map which pieces can be seen from there, and of those only what is in the view (of
-- either eye) is drawn, neighbours in the buffer together in one go. The lamps' light is in the file; for people and
-- props, which are lit like on every other map, the light of the air around the camera takes the place of the sky's, and
-- a few lamps near the camera become real ones.
local ffi = require 'ffi'
local mapfile = require 'shared.mapfile'
local shared = require 'shared.bigmap'
local sky = require 'client.sky'

local r_novis = con.var({ name = 'r_novis', default = 0, min = 0, max = 1, help = 'Maps from a file: draw what the map says cannot be seen from here, too (testing)' })
local r_lamps = con.var({ name = 'r_maplamps', default = 5, min = 0, max = 7, flags = { archive = true },
  help = 'Maps from a file: how many lamps near you light people and props' })
local debugDraw = con.var({ name = 'r_mapstats', default = 0, min = 0, max = 1, help = 'Maps from a file: print what is drawn, once a second' })

local bigmap = { stats = {} }

local FAR_SMALL = 45 -- metres to which small things are drawn (and doors a little farther)
local LAMP_BRIGHT = 1.6 -- the file's light is meant to be multiplied with it
local SKY, SUN = 0.6, 0.9 -- how much of the sky's light (client/sky.lua) and of its sun

local shaders
local cur -- what is loaded
local floor, max, min, abs, sqrt = math.floor, math.max, math.min, math.abs, math.sqrt

local function makeShaders()
  if shaders then return end
  local lit = lovr.filesystem.read('shaders/lit.glsl')
  lit = lit:sub(1, lit:find('vec4 lovrmain', 1, true) - 1):gsub('vec4 clipPlane;', 'vec4 mapParams; vec4 liftAt; vec4 liftHalf; vec4 clipPlane;', 1)
  local vert, frag = lovr.filesystem.read('shaders/map_vert.glsl'), lit .. lovr.filesystem.read('shaders/map.glsl')
  local function make(define) return lovr.graphics.newShader(define .. vert, define .. frag, { label = 'map' }) end
  shaders = { face = make('#define SHEET\n'), corner = make(''), glass = make('#define GLASS\n') }
  shaders.water = shaders.glass
end

---------------------------------------------------------------------------
-- loading
---------------------------------------------------------------------------
ffi.cdef [[
  typedef struct { float x, y, z; uint16_t nx, ny; uint32_t colour; uint32_t light; } mesta_map_corner;
  typedef struct { float x, y, z; uint16_t nx, ny; uint32_t colour; float u, v; } mesta_map_face;
]]
local FORMATS = {
  face = { { 'VertexPosition', 'f32x3' }, { 'oct', 'un16x2' }, { 'colour', 'un8x4' }, { 'sheet', 'f32x2' } },
  corner = { { 'VertexPosition', 'f32x3' }, { 'oct', 'un16x2' }, { 'colour', 'un8x4' }, { 'light', 'un8x4' } },
}

-- pieces: { [kind] = surface } tables of the file, in drawing order. Fills in each one's range and gives the buffers
local function buffers(file, kind, list)
  local vertices, indices = 0, 0
  for _, e in ipairs(list) do vertices, indices = vertices + e.d.vertices, indices + e.d.indices end
  if indices == 0 then return nil end
  local isFace = kind == 'face'
  local stride = isFace and 28 or 24
  local vb = lovr.data.newBlob(vertices * stride, 'map ' .. kind)
  local ib = lovr.data.newBlob(indices * 4, 'map ' .. kind)
  local vp = ffi.cast(isFace and 'mesta_map_face*' or 'mesta_map_corner*', vb:getPointer())
  local ip = ffi.cast('uint32_t*', ib:getPointer())
  local v0, i0 = 0, 0
  for _, e in ipairs(list) do
    local v, a, idx = file:surface(e.d, kind)
    local n = e.d.vertices
    local pos, nor = ffi.cast('const float*', v), ffi.cast('const uint16_t*', v + n * 12)
    local at32, atf = ffi.cast('const uint32_t*', a), ffi.cast('const float*', a)
    if isFace then
      for k = 0, n - 1 do
        local o = vp[v0 + k]
        o.x, o.y, o.z, o.nx, o.ny = pos[k * 3], pos[k * 3 + 1], pos[k * 3 + 2], nor[k * 2], nor[k * 2 + 1]
        o.colour, o.u, o.v = at32[k * 3], atf[k * 3 + 1], atf[k * 3 + 2]
      end
    else
      for k = 0, n - 1 do
        local o = vp[v0 + k]
        o.x, o.y, o.z, o.nx, o.ny = pos[k * 3], pos[k * 3 + 1], pos[k * 3 + 2], nor[k * 2], nor[k * 2 + 1]
        o.colour, o.light = at32[k * 2], at32[k * 2 + 1]
      end
    end
    for k = 0, e.d.indices - 1 do ip[i0 + k] = idx[k] + v0 end
    e.first, e.count = i0, e.d.indices
    v0, i0 = v0 + n, i0 + e.d.indices
  end
  local format = { stride = stride }
  for i, f in ipairs(FORMATS[isFace and 'face' or 'corner']) do format[i] = { name = f[1], type = f[2], offset = ({ 0, 12, 16, 20 })[i] } end
  return { vertex = lovr.graphics.newBuffer(format, vb), index = lovr.graphics.newBuffer('index32', ib), indices = indices }
end

function bigmap.load(info)
  cur = nil
  sky.map = nil
  local big = info.big
  if not big then return end
  makeShaders()
  local file, h = big.file, info.big.file.head
  local t0 = lovr.timer.getTime()
  cur = { big = big, kinds = {}, n = #h.pieces, params = {} }
  for _, kind in ipairs(mapfile.KINDS) do
    local list = {}
    for i, p in ipairs(h.pieces) do if p[kind] then list[#list + 1] = { d = p[kind], piece = i } end end
    local walls = #list
    if kind == 'corner' or kind == 'glass' then
      for _, m in ipairs(big.movers) do if m.data[kind] then list[#list + 1] = { d = m.data[kind], mover = m } end end
    end
    local b = buffers(file, kind, list)
    if b then
      -- plain arrays, for a quick look at every piece in every frame
      local k = { buffers = b, n = walls, piece = ffi.new('int32_t[?]', walls), first = ffi.new('int32_t[?]', walls), count = ffi.new('int32_t[?]', walls),
        box = ffi.new('float[?]', walls * 6), reach = ffi.new('float[?]', walls), movers = {} }
      for i, e in ipairs(list) do
        if e.mover then k.movers[#k.movers + 1] = e
        else
          local x = e.d.box
          k.piece[i - 1], k.first[i - 1], k.count[i - 1] = e.piece - 1, e.first, e.count
          for a = 0, 2 do -- the middle and half the size
            k.box[(i - 1) * 6 + a], k.box[(i - 1) * 6 + 3 + a] = x[a + 1] + x[a + 4] / 2, x[a + 4] / 2
          end
          k.reach[i - 1] = h.pieces[e.piece].small and FAR_SMALL + sqrt(x[4] ^ 2 + x[5] ^ 2 + x[6] ^ 2) / 2 or 1e9
        end
      end
      cur.kinds[kind] = k
    end
  end
  local s = h.sheet
  local pixels = file:block(s.data)
  local image = lovr.data.newImage(s.w, s.h, 'rgba8')
  ffi.copy(ffi.cast('uint8_t*', image:getPointer()), pixels, s.w * s.h * 4)
  cur.sheet = lovr.graphics.newTexture(image, { linear = true, mipmaps = false, label = 'map light' })
  local v = h.views
  cur.which, cur.sets, cur.air = file:block(v.which, 'int32_t'), file:block(v.sets), file:block(v.air)
  cur.views = v
  cur.brightest = h.light
  if h.lamps then
    local l, n = file:block(h.lamps, 'float')
    cur.lamps, cur.lampCount = l, n / 11
  else cur.lampCount = 0 end
  cur.near = {}
  local sun = h.sun
  if sun and sun[2] < -0.05 then sky.map = { sky = info.def.sky, sun = { -sun[1], -sun[2], -sun[3] }, fog = 0.35 }
  else sky.map = { sky = info.def.sky, sun = sky.presets[info.def.sky].sun, fog = 0.35 } end
  cur.light = { 0.3, 0.3, 0.3 }
  cur.seen = 1
  bigmap.stats.load = lovr.timer.getTime() - t0
  collectgarbage()
end

---------------------------------------------------------------------------
-- where the camera is
---------------------------------------------------------------------------
local function cellAt(x, y, z)
  local v = cur.views
  local a, b, c = (x - v.at[1]) / v.cell, (y - v.at[2]) / v.cell, (z - v.at[3]) / v.cell
  local i, j, k = floor(a), floor(b), floor(c)
  if i < 0 or j < 0 or k < 0 or i >= v.size[1] or j >= v.size[2] or k >= v.size[3] then return nil end
  return (i * v.size[2] + j) * v.size[3] + k, a - i, b - j, c - k
end

-- the lamps' light in the air there (r, g, b) and how much of the sky is seen; nil: not known
local function airAt(x, y, z)
  local c, a, b, d = cellAt(x, y, z)
  if not c then return nil end
  local i = (c * 8 + (a >= 0.5 and 4 or 0) + (b >= 0.5 and 2 or 0) + (d >= 0.5 and 1 or 0)) * 4
  local s = cur.air[i + 3]
  if s == 0 then return nil end
  local k = cur.brightest / 65025
  return cur.air[i] ^ 2 * k, cur.air[i + 1] ^ 2 * k, cur.air[i + 2] ^ 2 * k, (s - 1) / 254
end
bigmap.airAt = function(x, y, z) if cur then return airAt(x, y, z) end end

-- the lamps that light people most here become real ones
local function findLamps(x, y, z)
  local best = {}
  local l = cur.lamps
  for i = 0, cur.lampCount - 1 do
    local k = i * 11
    local d2 = (l[k] - x) ^ 2 + (l[k + 1] - y) ^ 2 + (l[k + 2] - z) ^ 2
    if d2 < 484 then best[#best + 1] = { max(l[k + 3], l[k + 4], l[k + 5]) / (4 + d2), i } end
  end
  table.sort(best, function(a, b) return a[1] > b[1] end)
  local keep, n = {}, 0
  for i = 1, min(#best, 18) do
    if n >= r_lamps:int() then break end
    local k = best[i][2] * 11
    local lx, ly, lz = l[k], l[k + 1], l[k + 2]
    local d = max(sqrt((lx - x) ^ 2 + (ly - y) ^ 2 + (lz - z) ^ 2), 0.01)
    local t = max(d - 0.5, 0) / d -- up to half a metre before it, it hangs in something
    if not cur.big.world:raycast(x, y, z, x + (lx - x) * t, y + (ly - y) * t, z + (lz - z) * t, 'world') then
      keep[best[i][2]] = true
      n = n + 1
    end
  end
  for i, e in pairs(cur.near) do e.want = keep[i] and e.full or 0 end
  for i in pairs(keep) do
    if not cur.near[i] then
      local k = i * 11
      local r, g, b = l[k + 3], l[k + 4], l[k + 5]
      local top = max(r, g, b, 1e-4)
      local full = max(0.1, min(3, top * 0.6)) * 3
      cur.near[i] = { x = l[k], y = l[k + 1], z = l[k + 2], color = { r / top, g / top, b / top }, intensity = 0, want = full, full = full,
        range = max(2, min(14, l[k + 6])), inMap = true }
    end
  end
end

-- every frame, before anything is lit. L: the sky's lighting
function bigmap.follow(x, y, z, dt, L)
  if not cur then return end
  if not cur.x or (cur.x - x) ^ 2 + (cur.y - y) ^ 2 + (cur.z - z) ^ 2 > 400 then -- through a teleport or a lift: no easing over
    dt = 9
    cur.lookAt = 0
  end
  cur.x, cur.y, cur.z = x, y, z
  local r, g, b, s = airAt(x, y, z)
  if r then
    local k = 1 - math.exp(-dt * 4)
    local a = cur.light
    for i, lamp in ipairs({ r, g, b }) do
      local want = lamp * LAMP_BRIGHT + (L.skyAmb[i] * 0.7 + L.groundAmb[i] * 0.3) * SKY * s + 0.05
      a[i] = a[i] + (want - a[i]) * k
    end
    cur.seen = cur.seen + (s - cur.seen) * k
  end
  cur.lookAt = (cur.lookAt or 0) - dt
  if cur.lookAt <= 0 then
    cur.lookAt = 0.25
    findLamps(x, y, z)
  end
  for i, e in pairs(cur.near) do
    local step = max(e.full, 1) * dt * 4
    e.intensity = e.intensity < e.want and min(e.want, e.intensity + step) or max(e.want, e.intensity - step)
    if e.intensity <= 0.001 and e.want == 0 then cur.near[i] = nil end
  end
end

-- the last hook in the list: those of addons come first, the shader takes eight
hook.Add('SetupLights', 'zz_bigmap', function(lights)
  if not cur then return end
  for _, e in pairs(cur.near) do if #lights < 8 then lights[#lights + 1] = e end end
end)

-- the light for people and props: that of the air around the camera instead of the sky's. (Changes a copy: L is made
-- anew for every use)
function bigmap.air(L)
  if not cur then return end
  local open = max(0, min(1, cur.seen / 0.06))
  for i = 1, 3 do
    L.skyAmb[i], L.groundAmb[i] = cur.light[i] * 1.15, cur.light[i] * 0.7
    L.sunColor[i] = L.sunColor[i] * SUN * open
  end
end

---------------------------------------------------------------------------
-- what is in the view
---------------------------------------------------------------------------
local planes = ffi.new('float[?]', 6 * 4 * 4)
local viewM, projM = mat4(), mat4()

-- the sides of what this pass looks at, for each of its views
local function look(pass)
  local n = pass:getViewCount()
  for v = 1, n do
    pass:getViewPose(v, viewM, true)
    pass:getProjection(v, projM)
    projM:mul(viewM)
    local a1, a2, a3, a4, b1, b2, b3, b4, c1, c2, c3, c4, d1, d2, d3, d4 = projM:unpack(true)
    local p = planes + (v - 1) * 16
    p[0], p[1], p[2], p[3] = a4 + a1, b4 + b1, c4 + c1, d4 + d1
    p[4], p[5], p[6], p[7] = a4 - a1, b4 - b1, c4 - c1, d4 - d1
    p[8], p[9], p[10], p[11] = a4 + a2, b4 + b2, c4 + c2, d4 + d2
    p[12], p[13], p[14], p[15] = a4 - a2, b4 - b2, c4 - c2, d4 - d2
  end
  return n
end

local function inView(n, x, y, z, hx, hy, hz)
  for v = 0, n - 1 do
    local p = planes + v * 16
    local ok = true
    for i = 0, 12, 4 do
      local a, b, c = p[i], p[i + 1], p[i + 2]
      if a * x + b * y + c * z + p[i + 3] + abs(a) * hx + abs(b) * hy + abs(c) * hz < 0 then ok = false break end
    end
    if ok then return true end
  end
  return false
end

-- draws what is in the view of one kind. set: which pieces can be seen at all (0: any)
local function drawKind(pass, k, views, set, x, y, z, noSmall)
  local b = k.buffers
  local sets, from = cur.sets, (set - 1) * cur.views.bytes
  local first, last = -1, -1 -- a run of indices
  local draws, count = 0, 0
  local band, rshift = bit.band, bit.rshift
  for i = 0, k.n - 1 do
    local p = k.piece[i]
    if set == 0 or band(rshift(sets[from + rshift(p, 3)], band(p, 7)), 1) ~= 0 then
      local o = i * 6
      local bx, by, bz = k.box[o], k.box[o + 1], k.box[o + 2]
      local reach = k.reach[i]
      if (reach > 1e8 or not noSmall and (bx - x) ^ 2 + (by - y) ^ 2 + (bz - z) ^ 2 < reach * reach)
        and inView(views, bx, by, bz, k.box[o + 3], k.box[o + 4], k.box[o + 5]) then
        if k.first[i] ~= last then
          if last > first then pass:mesh(b.vertex, b.index, nil, first + 1, last - first) draws = draws + 1 end
          first = k.first[i]
        end
        last = k.first[i] + k.count[i]
        count = count + k.count[i]
      end
    end
  end
  if last > first then pass:mesh(b.vertex, b.index, nil, first + 1, last - first) draws = draws + 1 end
  return draws, count
end

local moverM = mat4()
local function moverPose(m)
  local part = m.part
  if m.was ~= part then part = m.was + (part - m.was) * max(0, min(1, CL.tickAccum * CL.tickrate)) end
  return shared.pose(m, part)
end
local function drawMovers(pass, k, views, x, y, z, reach)
  local draws, count = 0, 0
  for _, e in ipairs(k.movers) do
    local m, b = e.mover, e.d.box
    local r = sqrt(b[4] ^ 2 + b[5] ^ 2 + b[6] ^ 2) + abs(b[1]) + abs(b[2]) + abs(b[3])
    local px, py, pz, qx, qy, qz, qw = moverPose(m)
    if (px - x) ^ 2 + (py - y) ^ 2 + (pz - z) ^ 2 < (reach + r) ^ 2 and inView(views, px, py, pz, r, r, r) then
      moverM:set(px, py, pz, quat.pack(qx, qy, qz, qw))
      pass:mesh(k.buffers.vertex, k.buffers.index, moverM, e.first + 1, e.count)
      draws, count = draws + 1, count + e.count
    end
  end
  return draws, count
end

local function setOf(x, y, z)
  if r_novis:bool() then return 0 end
  local c = cellAt(x, y, z)
  return c and cur.which[c] or 0
end

-- the numbers of the pieces of the map that touch a box (its middle, half its size), for bigmap.seen
function bigmap.piecesAt(x, y, z, hx, hy, hz)
  local out, has = {}, {}
  for _, k in pairs(cur and cur.kinds or {}) do
    for i = 0, k.n - 1 do
      local o, p = i * 6, k.piece[i]
      if not has[p] and abs(k.box[o] - x) < k.box[o + 3] + hx and abs(k.box[o + 1] - y) < k.box[o + 4] + hy
        and abs(k.box[o + 2] - z) < k.box[o + 5] + hz then
        has[p] = true
        out[#out + 1] = p
      end
    end
  end
  return out
end

-- may one of these pieces be seen from where the camera is?
function bigmap.seen(pieces)
  if not cur or not cur.x then return true end
  local set = setOf(cur.x, cur.y, cur.z)
  if set == 0 or #pieces == 0 then return true end
  local from = (set - 1) * cur.views.bytes
  for _, p in ipairs(pieces) do
    if bit.band(bit.rshift(cur.sets[from + bit.rshift(p, 3)], bit.band(p, 7)), 1) ~= 0 then return true end
  end
  return false
end

-- the lift nearest to the camera (also for a mirror: it shows the same walls)
local function nearLift()
  local best, far
  if not cur.x then return end
  for _, l in ipairs(cur.big.lifts) do
    local d = (l.x - cur.x) ^ 2 + (l.y - cur.y) ^ 2 + (l.z - cur.z) ^ 2
    if not best or d < far then best, far = l, d end
  end
  return best
end

local function begin(pass, kind, setLighting, mirrored)
  pass:setShader(shaders[kind])
  setLighting()
  local p = cur.params
  p[1], p[2], p[3], p[4] = cur.brightest * LAMP_BRIGHT, SKY, SUN, kind == 'water' and 1 or 0
  pass:send('mapParams', p)
  local l = nearLift()
  pass:send('liftAt', l and l.x or 0, l and l.y or 0, l and l.z or 0, 0)
  local s = l and l.size
  local more = shared.LIFT_MORE
  pass:send('liftHalf', s and s[1] / 2 + more[1] or -1, s and s[2] / 2 + more[2] or -1, s and s[3] / 2 + more[3] or -1, 0)
  if kind == 'face' then pass:send('lightSheet', cur.sheet) end
  pass:setWinding(mirrored and 'counterclockwise' or 'clockwise') -- the file's triangles go the other way round
end

-- the camera of a pass (a mirror's own, too)
local function eye(pass)
  local x, y, z = pass:getViewPose(1)
  return x, y, z
end

-- walls, ground, things, doors. setLighting: sends lit.glsl's constants; restore: sets
-- the shader of everything else again
function bigmap.draw(pass, setLighting, restore, mirrored)
  if not cur then return end
  local views = look(pass)
  -- what can be seen is known for the real camera; a mirror shows what is seen from the glass, near it
  local x, y, z = cur.x, cur.y, cur.z
  if not mirrored then x, y, z = eye(pass) end
  local set = setOf(x, y, z)
  local draws, count = 0, 0
  pass:push('state')
  pass:setColor(1, 1, 1)
  pass:setFaceCull('back')
  for _, kind in ipairs({ 'face', 'corner' }) do
    local k = cur.kinds[kind]
    if k then
      begin(pass, kind, setLighting, mirrored)
      local d, c = drawKind(pass, k, views, set, x, y, z)
      local d2, c2 = drawMovers(pass, k, views, x, y, z, FAR_SMALL * 1.5)
      draws, count = draws + d + d2, count + c + c2
    end
  end
  -- before the pop: that brings the old shader back but keeps this one's smaller store of constants
  restore()
  pass:pop('state')
  if not mirrored then
    local s = bigmap.stats
    s.draws, s.triangles, s.set = draws, count / 3, set
    local now = lovr.timer.getTime()
    if debugDraw:bool() and now > (s.next or 0) then
      s.next = now + 1
      con.printf('map: set %d, %d draws, %d triangles, shadows %d draws, %d triangles', set, draws, count / 3, s.shadowDraws or 0, s.shadowTriangles or 0)
    end
  end
end

-- the lifts' doors: plain steel, with the shader that is set
function bigmap.drawPlain(pass)
  if not cur then return end
  pass:setColor(0.16, 0.17, 0.19)
  for _, m in ipairs(cur.big.movers) do
    local b = m.data.box
    if b and (m.x - cur.x) ^ 2 + (m.y - cur.y) ^ 2 + (m.z - cur.z) ^ 2 < 3600 then
      local x, y, z = moverPose(m)
      pass:box(x, y, z, b[1] - 0.004, b[2], b[3])
    end
  end
  pass:setColor(1, 1, 1)
end

function bigmap.drawGlass(pass, setLighting, restore, mirrored)
  if not cur then return end
  local views = look(pass)
  local x, y, z = cur.x, cur.y, cur.z
  if not mirrored then x, y, z = eye(pass) end
  local set = setOf(x, y, z)
  pass:push('state')
  pass:setColor(1, 1, 1)
  pass:setFaceCull('none')
  pass:setDepthWrite(false)
  pass:setBlendMode('alpha', 'alphamultiply')
  for _, kind in ipairs({ 'water', 'glass' }) do
    local k = cur.kinds[kind]
    if k then
      begin(pass, kind, setLighting, mirrored)
      drawKind(pass, k, views, set, x, y, z)
      drawMovers(pass, k, views, x, y, z, FAR_SMALL * 1.5)
    end
  end
  -- before the pop: that brings the old shader back but keeps this one's smaller store of constants
  restore()
  pass:pop('state')
end

-- does the sun matter here? Deep inside nothing that is seen has any sky: no shadows are needed then
function bigmap.sunny()
  if not cur then return true end
  local c = cellAt(cur.x, cur.y, cur.z)
  local set = c and cur.which[c] or 0
  if set == 0 then return true end
  cur.sunny = cur.sunny or {}
  local s = cur.sunny[set]
  if s == nil then
    s = bigmap.setSeesSky(set)
    cur.sunny[set] = s
  end
  return s
end

-- does any piece of this set lie in air that sees the sky?
function bigmap.setSeesSky(set)
  if not cur.pieceSky then cur.pieceSky = {} end
  local v, from = cur.views, (set - 1) * cur.views.bytes
  for _, kind in ipairs({ 'face', 'corner' }) do
    local k = cur.kinds[kind]
    for i = 0, k and k.n - 1 or -1 do
      local p = k.piece[i]
      if bit.band(bit.rshift(cur.sets[from + bit.rshift(p, 3)], bit.band(p, 7)), 1) ~= 0 then
        local key = kind .. p
        local sees = cur.pieceSky[key]
        if sees == nil then
          sees = false
          local o = i * 6
          local x0, y0, z0 = k.box[o] - k.box[o + 3], k.box[o + 1] - k.box[o + 4], k.box[o + 2] - k.box[o + 5]
          local half = v.cell / 2
          for a = 0, floor(k.box[o + 3] * 2 / half) + 1 do
            for b = 0, floor(k.box[o + 4] * 2 / half) + 1 do
              for c = 0, floor(k.box[o + 5] * 2 / half) + 1 do
                local _, _, _, s = airAt(x0 + a * half, y0 + b * half, z0 + c * half)
                if s and s > 0.02 then sees = true break end
              end
              if sees then break end
            end
            if sees then break end
          end
          cur.pieceSky[key] = sees
        end
        if sees then return true end
      end
    end
  end
  return false
end

-- into the sun's shadow maps: both sides, or the sun would come in through ceilings that have no top
function bigmap.drawCasters(pass)
  if not cur then return end
  local views = look(pass)
  local draws, count = 0, 0
  for _, kind in ipairs({ 'face', 'corner' }) do
    local k = cur.kinds[kind]
    if k then
      local d, c = drawKind(pass, k, views, 0, cur.x, cur.y, cur.z, true)
      local d2, c2 = drawMovers(pass, k, views, cur.x, cur.y, cur.z, 30)
      draws, count = draws + d + d2, count + c + c2
    end
  end
  bigmap.stats.shadowDraws, bigmap.stats.shadowTriangles = draws, count / 3
end

return bigmap
