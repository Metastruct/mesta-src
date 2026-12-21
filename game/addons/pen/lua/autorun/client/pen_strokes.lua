-- 3D pen, client: drawing with the pen you hold, and everyone's strokes (the pens themselves are pen_objects.lua; the
-- wire format and the server are in autorun/server/pen_strokes.lua and README.md).
--   Desktop: hold Mouse1 to draw. The line goes onto the surface you aim at when it is closer than 4 m when you
--   start (and stays on surfaces), else it hangs in the air cl_pen_distance metres ahead (the wheel changes that
--   while drawing). Hold right click for the colour wheel: move the mouse to pick (the ring around it has draw3d's
--   16 colours), the wheel changes the width.
--   VR: the trigger of the hand holding the pen draws from its tip. Hold the other hand's trigger for the colour
--   wheel above the tip and pick with the right stick (pushed all the way out: the ring of 16 colours).
--   R (VR: B) toggles erasing: the tip removes your strokes it touches (an admin's removes anyone's). Z undoes your
--   last stroke. Q while holding a pen (VR: the main menu's "Tools & props") opens the pen menu: colours, widths,
--   draw/erase, undo, "clear my drawings", let go.
-- The colour, width and erasing belong to the pen (pen_objects.lua sends them to the server; everyone sees the tip).
-- Strokes are smoothed while drawing (a short low-pass on the tip, points only after a minimum distance, nearly
-- straight runs merged into one segment) and drawn as camera-facing ribbons through a centripetal Catmull-Rom spline,
-- built into one Mesh per 64 segments of a stroke; a vertex shader turns each ribbon toward the eye (each eye in VR).
-- Convars: cl_pen_distance (m), cl_pen_drawdist (m: farther strokes aren't drawn). Commands: pen_clear (your
-- drawings), pen_erase (toggle erasing), pen_drop (let go).
local cl = require 'client.game'
local input = require 'client.input'
local view = require 'client.view'
local ui = require 'client.ui'
local su = require 'shared.util'
local buf = require 'lib.buf'
local rtcchannel = require 'lib.rtcchannel'
local vr = require 'client.vr'
local worldui = require 'client.worldui'
local ffi = require 'ffi'

local pen = _G.pen
local live = rtcchannel.channel('pen_live')
local Q = pen.Q

local distVar = con.var({ name = 'cl_pen_distance', default = 2, min = 0.3, max = 8, flags = { archive = true },
  help = '3D pen: how far ahead the pen draws in the air (desktop)' })
local drawDistVar = con.var({ name = 'cl_pen_drawdist', default = 200, min = 10, max = 5000, flags = { archive = true },
  help = '3D pen: strokes farther away than this are not drawn' })

local SURFACE_RANGE = 4    -- desktop: a stroke started on a surface this close stays on surfaces
local RESEND = 0.3         -- seconds before unacknowledged points go again
local SEND_DT = 1 / 30
local ACK_DT = 0.1
local CHUNK = 64           -- segments per mesh
-- (a table, so a test can shorten them)
local T = {
  GIVE_UP = 15,            -- seconds without a drawn reply while points are outstanding: the stroke ends here
  KEEPALIVE = 10,          -- a stroke held still is mentioned this often, so the server doesn't count it finished
  REMOVED_KEEP = 30,       -- seconds a removed stroke id is remembered (a late datagram about it is ignored)
}
pen.clientTiming = T
local MAX_SUB = 6          -- spline samples per segment at most

---------------------------------------------------------------------------
-- color
---------------------------------------------------------------------------
local function hsv(h, s, v)
  local function k(n)
    local x = (n + h * 6) % 6
    return math.max(0, math.min(1, math.abs(x - 3) - 1))
  end
  return v * (1 - s + s * k(0)), v * (1 - s + s * k(4)), v * (1 - s + s * k(2)) -- as WHEEL_FS below
end

-- the wheel: angle = hue; the inner 60% goes from white to the full color, the outer ring darkens it to black
local INNER = 0.6
local function wheelColor(x, y)
  local r = math.min(1, math.sqrt(x * x + y * y))
  local h = math.atan2(y, x) / (2 * math.pi) % 1
  if r <= INNER then return hsv(h, r / INNER, 1) end
  return hsv(h, 1, 1 - (r - INNER) / (1 - INNER))
end

local function wheelPos(r, g, b)
  local mx, mn = math.max(r, g, b), math.min(r, g, b)
  local d = mx - mn
  local h = 0
  if d > 1e-6 then
    if mx == r then h = ((g - b) / d) % 6 elseif mx == g then h = (b - r) / d + 2 else h = (r - g) / d + 4 end
    h = h / 6
  end
  local s = mx > 0 and d / mx or 0
  local rad = mx >= 0.999 and s * INNER or INNER + (1 - mx) * (1 - INNER)
  local a = h * 2 * math.pi
  return math.cos(a) * rad, math.sin(a) * rad
end

local parseHex = pen.parseHex

-- the held pen's colour as it goes over the wire (RGB565), so what you see is what everyone sees
local function penColor()
  local _, st = pen.cl.mine()
  local c = st and st.color or pen.COLOR
  return c, pen.from565(c)
end

local function setColor(r, g, b) pen.cl.set(pen.rgb565(r, g, b)) end

local function penWidth()
  local _, st = pen.cl.mine()
  return math.max(1, math.min(255, math.floor((st and st.width or pen.WIDTH) + 0.5)))
end

local function setWidth(mm) pen.cl.set(nil, mm) end

local function erasing()
  local _, st = pen.cl.mine()
  return st ~= nil and st.erase == true
end

-- around the wheel: draw3d's 16 colours (pen.PALETTE), picked by angle where the cursor is past SWATCH_FROM
local SWATCH_R, SWATCH_FROM, CURSOR_MAX = 1.22, 1.08, 1.36
local function swatchAt(x, y)
  local n = #pen.PALETTE
  local a = math.atan2(y, x) / (2 * math.pi) % 1
  return math.floor(a * n + 0.5) % n + 1
end
local function swatchPos(i)
  local a = (i - 1) / #pen.PALETTE * 2 * math.pi
  return math.cos(a) * SWATCH_R, math.sin(a) * SWATCH_R
end

-- pick from the wheel at cursor x, y (the disk is radius 1, the swatch ring around it)
local function pickAt(x, y)
  if x * x + y * y >= SWATCH_FROM * SWATCH_FROM then
    pen.cl.set(pen.hex565(pen.PALETTE[swatchAt(x, y)]))
  else
    setColor(wheelColor(x, y))
  end
end

-- the cursor for the current colour: on its swatch, or where the wheel has it
local function cursorFor(c565)
  for i, hex in ipairs(pen.PALETTE) do
    if pen.hex565(hex) == c565 then return swatchPos(i) end
  end
  return wheelPos(pen.from565(c565))
end

---------------------------------------------------------------------------
-- strokes (client copies)
---------------------------------------------------------------------------
local all = {}       -- stroke -> true (everything drawn)
local byId = {}      -- server id -> stroke
local removed = {}   -- server id -> when it went: late data for it is ignored (pruned after REMOVED_KEEP)
local own = {}       -- cid -> my stroke while points are still going to the server
local ackDue = {}    -- server id -> true: tell the server what we have
local nextCid = 1
local cur            -- my stroke being drawn
local penBlocked = false -- the server refused or closed the stroke: wait until the button is let go
pen.client = { all = all, byId = byId, own = own }

local function newStroke(color, width, ox, oy, oz)
  local s = { color = color, width = width, ox = ox, oy = oy, oz = oz, P = {}, count = 0, version = 0, total = 0,
    bbox = { ox, oy, oz, ox, oy, oz }, chunks = {} }
  s.r, s.g, s.b = pen.from565(color)
  all[s] = true
  return s
end

local function markDirty(s, seg)
  seg = math.max(1, seg)
  if not s.dirty or seg < s.dirty then s.dirty = seg end
end

local function addPoint(s, qx, qy, qz)
  local x, y, z = s.ox + qx * Q, s.oy + qy * Q, s.oz + qz * Q
  local k = s.count * 3
  s.P[k + 1], s.P[k + 2], s.P[k + 3] = x, y, z
  s.count = s.count + 1
  local b = s.bbox
  if x < b[1] then b[1] = x end if y < b[2] then b[2] = y end if z < b[3] then b[3] = z end
  if x > b[4] then b[4] = x end if y > b[5] then b[5] = y end if z > b[6] then b[6] = z end
  markDirty(s, s.count - 2)
end

local function freeStroke(s)
  for _, c in ipairs(s.chunks) do pcall(c.mesh.release, c.mesh) end
  s.chunks = {}
  all[s] = nil
  if s.id and byId[s.id] == s then byId[s.id] = nil end
  if s.cid and own[s.cid] == s then own[s.cid] = nil end
  if cur == s then cur, penBlocked = nil, true end
end

local function truncate(s, n)
  if n <= 0 then freeStroke(s) return end
  for i = n * 3 + 1, s.count * 3 do s.P[i] = nil end
  if s.q then for i = n * 3 + 1, s.count * 3 do s.q[i] = nil end end
  s.count = math.min(s.count, n)
  s.fixed = math.min(s.fixed or n, n)
  markDirty(s, n - 2)
end

local function resetAll()
  for s in pairs(all) do freeStroke(s) end
  all, byId, removed, own, ackDue, cur = {}, {}, {}, {}, {}, nil
  pen.client = { all = all, byId = byId, own = own }
end

---------------------------------------------------------------------------
-- meshes: centripetal Catmull-Rom through the points, sampled, two vertices per sample; the shader pushes them
-- apart sideways, facing the eye. Vertex: position, tangent (VertexNormal), side and half width (VertexUV).
---------------------------------------------------------------------------
local MAX_SAMPLES = CHUNK * MAX_SUB + 1 + 6
local vblob = lovr.data.newBlob(MAX_SAMPLES * 2 * 32, 'pen vertices')
local iblob = lovr.data.newBlob((MAX_SAMPLES - 1) * 6 * 2, 'pen indices')
local V = ffi.cast('float*', vblob:getPointer())
local I = ffi.cast('uint16_t*', iblob:getPointer())

-- the four control points of segment i (P[i] -> P[i + 1]), mirrored past the ends
local function ctrl(P, n, i)
  local b, c = (i - 1) * 3, i * 3
  local x1, y1, z1, x2, y2, z2 = P[b + 1], P[b + 2], P[b + 3], P[c + 1], P[c + 2], P[c + 3]
  local x0, y0, z0, x3, y3, z3
  if i > 1 then x0, y0, z0 = P[b - 2], P[b - 1], P[b]
  else x0, y0, z0 = 2 * x1 - x2, 2 * y1 - y2, 2 * z1 - z2 end
  if i + 1 < n then x3, y3, z3 = P[c + 4], P[c + 5], P[c + 6]
  else x3, y3, z3 = 2 * x2 - x1, 2 * y2 - y1, 2 * z2 - z1 end
  return x0, y0, z0, x1, y1, z1, x2, y2, z2, x3, y3, z3
end

local function knot(ax, ay, az, bx, by, bz)
  return math.max(1e-4, ((bx - ax) ^ 2 + (by - ay) ^ 2 + (bz - az) ^ 2) ^ 0.25) -- distance ^ 0.5: centripetal
end

-- Barry-Goldman evaluation at u (0..1, may go slightly past) of the centripetal spline through p1 -> p2
local function evalCR(x0, y0, z0, x1, y1, z1, x2, y2, z2, x3, y3, z3, d01, d12, d23, u)
  local t0, t1 = 0, d01
  local t2, t3 = t1 + d12, t1 + d12 + d23
  local t = t1 + d12 * u
  local a1 = (t1 - t) / (t1 - t0) local b1 = (t - t0) / (t1 - t0)
  local a2 = (t2 - t) / (t2 - t1) local b2 = (t - t1) / (t2 - t1)
  local a3 = (t3 - t) / (t3 - t2) local b3 = (t - t2) / (t3 - t2)
  local A1x, A1y, A1z = a1 * x0 + b1 * x1, a1 * y0 + b1 * y1, a1 * z0 + b1 * z1
  local A2x, A2y, A2z = a2 * x1 + b2 * x2, a2 * y1 + b2 * y2, a2 * z1 + b2 * z2
  local A3x, A3y, A3z = a3 * x2 + b3 * x3, a3 * y2 + b3 * y3, a3 * z2 + b3 * z3
  local c1, e1 = (t2 - t) / (t2 - t0), (t - t0) / (t2 - t0)
  local c2, e2 = (t3 - t) / (t3 - t1), (t - t1) / (t3 - t1)
  local B1x, B1y, B1z = c1 * A1x + e1 * A2x, c1 * A1y + e1 * A2y, c1 * A1z + e1 * A2z
  local B2x, B2y, B2z = c2 * A2x + e2 * A3x, c2 * A2y + e2 * A3y, c2 * A2z + e2 * A3z
  return a2 * B1x + b2 * B2x, a2 * B1y + b2 * B2y, a2 * B1z + b2 * B2z
end

local nv -- vertices written into V so far
local function emit(x, y, z, tx, ty, tz, side, hw)
  local o = nv * 8
  V[o], V[o + 1], V[o + 2], V[o + 3], V[o + 4], V[o + 5], V[o + 6], V[o + 7] = x, y, z, tx, ty, tz, -side, hw
  V[o + 8], V[o + 9], V[o + 10], V[o + 11], V[o + 12], V[o + 13], V[o + 14], V[o + 15] = x, y, z, tx, ty, tz, side, hw
  nv = nv + 2
end

local CAPS = { math.rad(78), math.rad(55), math.rad(28) } -- a rounded end: rings at these angles around the tip

local function buildChunk(s, k)
  local P, n = s.P, s.count
  local hw = s.width * 0.0005
  nv = 0
  local first, last = (k - 1) * CHUNK + 1, math.min(k * CHUNK, n - 1)
  local ltx, lty, ltz = 0, 1, 0
  local function tangent(tx, ty, tz)
    local l = math.sqrt(tx * tx + ty * ty + tz * tz)
    if l > 1e-7 then ltx, lty, ltz = tx / l, ty / l, tz / l end
    return ltx, lty, ltz
  end
  if n == 1 then -- a dot
    local x, y, z = P[1], P[2], P[3]
    for c = 1, #CAPS do local a = CAPS[c] emit(x, y - hw * math.sin(a), z, 0, 1, 0, math.cos(a), hw) end
    emit(x, y, z, 0, 1, 0, 1, hw)
    for c = #CAPS, 1, -1 do local a = CAPS[c] emit(x, y + hw * math.sin(a), z, 0, 1, 0, math.cos(a), hw) end
  else
    for i = first, last do
      local x0, y0, z0, x1, y1, z1, x2, y2, z2, x3, y3, z3 = ctrl(P, n, i)
      local d01, d12, d23 = knot(x0, y0, z0, x1, y1, z1), knot(x1, y1, z1, x2, y2, z2), knot(x2, y2, z2, x3, y3, z3)
      local len = d12 * d12
      local sub = math.max(1, math.min(MAX_SUB, math.ceil(len / 0.015)))
      for j = 0, (i == last) and sub or sub - 1 do
        local u = j / sub
        local x, y, z = evalCR(x0, y0, z0, x1, y1, z1, x2, y2, z2, x3, y3, z3, d01, d12, d23, u)
        local ax, ay, az = evalCR(x0, y0, z0, x1, y1, z1, x2, y2, z2, x3, y3, z3, d01, d12, d23, u + 0.02)
        local bx, by, bz = evalCR(x0, y0, z0, x1, y1, z1, x2, y2, z2, x3, y3, z3, d01, d12, d23, u - 0.02)
        local tx, ty, tz = tangent(ax - bx, ay - by, az - bz)
        if i == 1 and j == 0 then -- round start
          for c = 1, #CAPS do
            local a = CAPS[c]
            local e = hw * math.sin(a)
            emit(x - tx * e, y - ty * e, z - tz * e, tx, ty, tz, math.cos(a), hw)
          end
        end
        emit(x, y, z, tx, ty, tz, 1, hw)
        if i == n - 1 and j == sub then -- round end
          for c = #CAPS, 1, -1 do
            local a = CAPS[c]
            local e = hw * math.sin(a)
            emit(x + tx * e, y + ty * e, z + tz * e, tx, ty, tz, math.cos(a), hw)
          end
        end
      end
    end
  end
  local samples = nv / 2
  local ni = 0
  for m = 0, samples - 2 do
    local b = m * 2
    I[ni], I[ni + 1], I[ni + 2], I[ni + 3], I[ni + 4], I[ni + 5] = b, b + 1, b + 2, b + 2, b + 1, b + 3
    ni = ni + 6
  end
  local c = s.chunks[k]
  if not c or c.cap < nv then
    if c then pcall(c.mesh.release, c.mesh) end
    local cap = (s.done or k * CHUNK < n - 1) and nv or math.min(MAX_SAMPLES * 2, math.ceil(nv / 64) * 64 + 64)
    c = { mesh = lovr.graphics.newMesh(cap, 'gpu'), cap = cap }
    s.chunks[k] = c
  end
  c.mesh:setVertices(vblob, 1, nv)
  c.mesh:setIndices(iblob, 'u16', ni)
  c.ni = ni
end

local function rebuild(s)
  local n = s.count
  local chunks = n <= 1 and 1 or math.ceil((n - 1) / CHUNK)
  if n == 0 then chunks = 0 end
  for k = #s.chunks, chunks + 1, -1 do pcall(s.chunks[k].mesh.release, s.chunks[k].mesh) s.chunks[k] = nil end
  local from = math.floor((s.dirty - 1) / CHUNK) + 1
  for k = math.max(1, from), chunks do buildChunk(s, k) end
  s.dirty = nil
end

---------------------------------------------------------------------------
-- shaders
---------------------------------------------------------------------------
local STROKE_VS = [[
vec4 lovrmain() {
  vec3 p = VertexPosition.xyz;
  vec3 t = VertexNormal;
  vec3 toCam = CameraPositionWorld - p;
  float dist = length(toCam);
  vec3 s = cross(t, toCam);
  float sl = length(s);
  if (sl < 1e-6) { s = cross(t, vec3(0.0, 1.0, 0.0)); sl = max(length(s), 1e-6); }
  s /= sl;
  // at least about a pixel wide, so far lines don't break up into dashes
  float pixel = dist * 2.0 / (Resolution.y * abs(Projection[1][1]));
  float hw = max(VertexUV.y, pixel * 0.6);
  vec3 w = p + s * VertexUV.x * hw;
  PositionWorld = w;
  UV = vec2(VertexUV.x, 0.0);
  return ViewProjection * vec4(w, 1.0);
}
]]
local STROKE_FS = [[
vec4 lovrmain() {
  float a = min(abs(UV.x), 1.0);
  float n = sqrt(1.0 - a * a);  // a round tube, lit from the eye
  vec3 c = Color.rgb * (0.62 + 0.38 * n) + vec3(0.22) * pow(n, 10.0);
  return vec4(c, 1.0);
}
]]
local WHEEL_FS = [[
vec3 hsv(float h, float s, float v) {
  vec3 k = clamp(abs(mod(h * 6.0 + vec3(0.0, 4.0, 2.0), 6.0) - 3.0) - 1.0, 0.0, 1.0);
  return v * mix(vec3(1.0), k, s);
}
vec4 lovrmain() {
  vec2 d = UV * 2.0 - 1.0;
  d.y = -d.y;
  float r = length(d);
  if (r > 1.0) discard;
  float h = atan(d.y, d.x) / TAU;
  if (h < 0.0) h += 1.0;
  vec3 c = r < 0.6 ? hsv(h, r / 0.6, 1.0) : hsv(h, 1.0, 1.0 - (r - 0.6) / 0.4);
  float rim = smoothstep(0.96, 1.0, r);
  return vec4(mix(c, vec3(0.15), rim), 1.0);
}
]]
local strokeShader, wheelShader
local function shaders()
  if strokeShader == nil then
    local ok, sh = pcall(lovr.graphics.newShader, STROKE_VS, STROKE_FS, { label = 'pen stroke' })
    strokeShader = ok and sh or false
    if not ok then print('pen: stroke shader failed: ' .. tostring(sh)) end
    ok, sh = pcall(lovr.graphics.newShader, 'unlit', WHEEL_FS, { label = 'pen wheel' })
    wheelShader = ok and sh or false
    if not ok then print('pen: wheel shader failed: ' .. tostring(sh)) end
  end
  return strokeShader, wheelShader
end

---------------------------------------------------------------------------
-- networking
---------------------------------------------------------------------------
local W = buf.writer(2048)

local function onData(r)
  while r:remaining() >= 27 do
    local id, owner, color, width = r:u32(), r:u16(), r:u16(), r:u8()
    local ox, oy, oz = r:f32(), r:f32(), r:f32()
    local total, flags, start, n = r:u16(), r:u8(), r:u16(), r:u8()
    if r:remaining() < n * 6 then return end
    local s = byId[id]
    if removed[id] then
      r:rawstr(n * 6)
    else
      if not s then
        s = newStroke(color, math.max(1, width), ox, oy, oz)
        s.id, s.ownerId = id, owner
        byId[id] = s
      end
      for i = 0, n - 1 do
        local qx, qy, qz = r:i16(), r:i16(), r:i16()
        if start + i == s.count then addPoint(s, qx, qy, qz) end
      end
      s.total = math.max(s.total, total)
      s.done = flags % 2 == 1 and s.count >= s.total
      if not s.mine then s.version = s.count + (s.done and 1 or 0) end
      ackDue[id] = true
    end
  end
end

local function onDrawn(r)
  local cid, sid, count, flags = r:u16(), r:u32(), r:u16(), r:u8()
  local s = own[cid]
  if not s then return end
  if sid == 0 then -- refused
    freeStroke(s)
    return
  end
  -- cids wrap: a late reply about an older stroke with this cid, or an id that is another stroke's, isn't about s
  if s.id and s.id ~= sid then return end
  if not s.id and byId[sid] and byId[sid] ~= s then return end
  if not s.id then
    s.id = sid
    if removed[sid] then freeStroke(s) return end
    byId[sid] = s
  end
  s.acked = math.max(s.acked or 0, count)
  s.heardAt = lovr.timer.getTime()
  if flags % 2 == 1 then
    own[cid] = nil
    s.done = true
    if count < s.count then truncate(s, count) end
    if cur == s then cur, penBlocked = nil, true end
  end
end

live:receive(function(data)
  local r = buf.reader(data)
  local kind = r:u8()
  local ok, err = pcall(kind == 1 and onData or kind == 2 and onDrawn or function() end, r)
  if not ok and not tostring(err):find('underrun') then print('pen: ' .. tostring(err)) end
end)

net.Receive('pen_rm', function()
  local n = net.ReadUInt(16)
  for _ = 1, n do
    local id = net.ReadUInt(32)
    removed[id] = lovr.timer.getTime()
    ackDue[id] = nil
    local s = byId[id]
    if s then freeStroke(s) end
  end
end)

-- a stroke the server stopped answering about (it forgot it, or a long outage): keep what it acknowledged and stop
local function giveUp(s)
  print(('pen: no reply about stroke %d for %d s, keeping its %d acknowledged point(s)'):format(s.cid, T.GIVE_UP,
    s.acked or 0))
  if own[s.cid] == s then own[s.cid] = nil end
  s.done = true
  if cur == s then cur, penBlocked = nil, true end
  if (s.acked or 0) < s.count then truncate(s, s.acked or 0) end
end

-- my strokes: whatever the server hasn't acknowledged goes (again) in order
local function sendOwn(t)
  for cid, s in pairs(own) do
    local fixed = s.fixed or s.count
    local acked = s.acked or 0
    if acked < fixed or s.final then -- waiting for the server
      s.heardAt = s.heardAt or t
      if t - s.heardAt > T.GIVE_UP then giveUp(s) end
    else
      s.heardAt = nil
      -- held still: mention the last acknowledged point now and then (the reply shows the server still has it)
      if acked > 0 and t - (s.sentAt or 0) > T.KEEPALIVE then
        local k = (acked - 1) * 3
        W:reset():u8(1):u16(cid):u16(s.color):u8(s.width):f32(s.ox):f32(s.oy):f32(s.oz):u16(acked - 1):u8(1):u8(0)
        W:i16(s.q[k + 1]):i16(s.q[k + 2]):i16(s.q[k + 3])
        live:send(W:tostring())
        s.sentAt = t
      end
    end
    local base = acked
    if s.sentTo and s.sentTo > acked and t - s.sentAt < RESEND then base = s.sentTo end
    local needFinal = own[cid] == s and s.final and base >= fixed and (not s.finalAt or t - s.finalAt > RESEND)
    for _ = 1, 2 do
      if own[cid] ~= s or (base >= fixed and not needFinal) then break end
      local n = math.min(pen.MAX_REC_POINTS, fixed - base)
      local last = s.final and base + n == fixed
      W:reset():u8(1):u16(cid):u16(s.color):u8(s.width):f32(s.ox):f32(s.oy):f32(s.oz):u16(base):u8(n):u8(last and 1 or 0)
      local q = s.q
      for i = base * 3 + 1, (base + n) * 3 do W:i16(q[i]) end
      live:send(W:tostring())
      base = base + n
      s.sentTo, s.sentAt = base, t
      if last then s.finalAt, needFinal = t, false end
    end
  end
end

local function sendAcks()
  local ids = {}
  for id in pairs(ackDue) do ids[#ids + 1] = id end
  if #ids == 0 then return end
  ackDue = {}
  for i = 1, #ids, 180 do
    local n = math.min(180, #ids - i + 1)
    W:reset():u8(2):u8(n)
    for k = i, i + n - 1 do
      local s = byId[ids[k]]
      W:u32(ids[k]):u16(s and s.version or 0)
    end
    live:send(W:tostring())
  end
end

---------------------------------------------------------------------------
-- drawing input
---------------------------------------------------------------------------
local tool = { picking = false, cursorX = 0, cursorY = 0 }
pen.tool = tool

local function blockedByUI()
  for _, b in pairs(cl.attackBlockers) do if b then return true end end
  return false
end

local function heldHand()
  local _, st = pen.cl.mine()
  return st and st.hand
end

-- holding a pen in a VR hand (not the desktop hold)
local function inHand()
  local h = heldHand()
  return vr.enabled and h ~= nil and h ~= pen.HAND_DESKTOP
end

local function active()
  return cl.myId ~= nil and pen.cl.mine() ~= nil and not cl.dead
end

-- the buttons: the trigger of the hand holding the pen draws (VR), the other hand's trigger holds the wheel
local function drawButton()
  if inHand() then return heldHand() == pen.HAND_LEFT and '+attack2' or '+attack' end
  return '+attack'
end
local function wheelButton()
  if inHand() then return heldHand() == pen.HAND_LEFT and '+attack' or '+attack2' end
  return '+attack2'
end

-- where the pen tip is, and the stroke's surface mode
local surfaceMode, lastDist = false, 2
local function computeTip(starting)
  local hw = penWidth() * 0.0005
  if inHand() then return pen.cl.tip() end
  if vr.enabled then return nil end
  local ex, ey, ez = view.camera()
  local dx, dy, dz = su.viewDir(input.yaw, input.pitch)
  local air = distVar:num()
  local hd, nx, ny, nz
  if cl.world then
    local range = math.max(SURFACE_RANGE, air) + 2
    local ok, c, _, hx, hy, hz, hnx, hny, hnz = pcall(cl.world.raycast, cl.world, ex, ey, ez,
      ex + dx * range, ey + dy * range, ez + dz * range, 'world prop')
    if ok and c then
      hd = math.sqrt((hx - ex) ^ 2 + (hy - ey) ^ 2 + (hz - ez) ^ 2)
      nx, ny, nz = hnx or 0, hny or 0, hnz or 0
    end
  end
  if starting then surfaceMode = hd ~= nil and hd <= SURFACE_RANGE end
  local d
  if hd and (surfaceMode or hd < air) then
    d = hd
    lastDist = hd
    local off = hw + 0.003 -- just off the surface
    return ex + dx * d + nx * off, ey + dy * d + ny * off, ez + dz * d + nz * off
  end
  d = surfaceMode and lastDist or air
  return ex + dx * d, ey + dy * d, ez + dz * d
end

local function startStroke(x, y, z)
  local cid = nextCid
  nextCid = nextCid % 65535 + 1
  local color = penColor()
  -- the origin as the server will read it (f32)
  W:reset():f32(x):f32(y):f32(z)
  local rr = buf.reader(W:tostring())
  local s = newStroke(color, penWidth(), rr:f32(), rr:f32(), rr:f32())
  s.mine, s.cid, s.q, s.fixed, s.merged = true, cid, {}, 0, {}
  s.ownerId = cl.myId
  own[cid] = s
  return s
end

local function addOwn(s, x, y, z)
  local qx, qy, qz = math.floor((x - s.ox) / Q + 0.5), math.floor((y - s.oy) / Q + 0.5), math.floor((z - s.oz) / Q + 0.5)
  local k = s.count * 3
  s.q[k + 1], s.q[k + 2], s.q[k + 3] = qx, qy, qz
  addPoint(s, qx, qy, qz)
end

-- the last point of a stroke being drawn is provisional (not sent yet): a nearly straight run moves it along
-- instead of adding points, so straight lines cost two points
local function setLast(s, x, y, z)
  s.count = s.count - 1
  addOwn(s, x, y, z)
end

local function deviation(px, py, pz, ax, ay, az, bx, by, bz)
  local dx, dy, dz = bx - ax, by - ay, bz - az
  local l2 = dx * dx + dy * dy + dz * dz
  if l2 < 1e-12 then return math.sqrt((px - ax) ^ 2 + (py - ay) ^ 2 + (pz - az) ^ 2) end
  local t = ((px - ax) * dx + (py - ay) * dy + (pz - az) * dz) / l2
  local cx, cy, cz = ax + dx * t - px, ay + dy * t - py, az + dz * t - pz
  return math.sqrt(cx * cx + cy * cy + cz * cz)
end

local sm = {}      -- smoothed tip
local function drawStep(tx, ty, tz, dt)
  local width = penWidth() * 0.001
  local minDist = math.max(0.003, width * 0.5)
  if not cur then
    cur = startStroke(tx, ty, tz)
    addOwn(cur, tx, ty, tz)
    sm[1], sm[2], sm[3] = tx, ty, tz
    return
  end
  local tau = vr.enabled and 0.02 or 0.03
  local f = 1 - math.exp(-dt / tau)
  sm[1], sm[2], sm[3] = sm[1] + (tx - sm[1]) * f, sm[2] + (ty - sm[2]) * f, sm[3] + (tz - sm[3]) * f
  local x, y, z = sm[1], sm[2], sm[3]
  local s, P = cur, cur.P
  local n = s.count
  local k = (n - 1) * 3
  local lx, ly, lz = P[k + 1], P[k + 2], P[k + 3]
  if (x - lx) ^ 2 + (y - ly) ^ 2 + (z - lz) ^ 2 < minDist * minDist then return end
  -- too long, or too far from the origin for i16 millimetres: go on in a new stroke from the last point
  if n >= pen.MAX_STROKE_POINTS - 2 or math.abs(x - s.ox) > pen.MAX_OFFSET or math.abs(y - s.oy) > pen.MAX_OFFSET
    or math.abs(z - s.oz) > pen.MAX_OFFSET then
    s.fixed, s.final = s.count, true
    cur = startStroke(lx, ly, lz)
    addOwn(cur, lx, ly, lz)
    addOwn(cur, x, y, z)
    cur.fixed = 1
    return
  end
  if n >= 2 and s.fixed == n - 1 then
    local a = (n - 2) * 3
    local ax, ay, az = P[a + 1], P[a + 2], P[a + 3]
    local tol = math.max(0.0008, width * 0.15)
    local straight = (x - ax) ^ 2 + (y - ay) ^ 2 + (z - az) ^ 2 < 0.3 * 0.3
      and deviation(lx, ly, lz, ax, ay, az, x, y, z) <= tol
    if straight then
      for _, m in ipairs(s.merged) do
        if deviation(m[1], m[2], m[3], ax, ay, az, x, y, z) > tol then straight = false break end
      end
    end
    if straight then
      s.merged[#s.merged + 1] = { lx, ly, lz }
      setLast(s, x, y, z)
      return
    end
  end
  s.fixed = n -- the old last point is final now
  s.merged = {}
  addOwn(s, x, y, z)
end

local function endStroke()
  if not cur then return end
  cur.fixed, cur.final = cur.count, true
  cur = nil
end

local function sendErase(x, y, z)
  net.Start('pen_cmd')
  net.WriteUInt(1, 8)
  net.WriteFloat(x) net.WriteFloat(y) net.WriteFloat(z)
  net.SendToServer()
end

con.cmd('pen_clear', function()
  net.Start('pen_cmd')
  net.WriteUInt(2, 8)
  net.SendToServer()
end, 'Remove all your 3D pen drawings')

local function toggleErase()
  if not pen.cl.mine() then return end
  pen.cl.set(nil, nil, not erasing())
  require('client.notify').click()
end
con.cmd('pen_erase', toggleErase, '3D pen: toggle erasing (the pen you hold)')

-- the right stick (VR colour wheel); a function, so a test can move it
function tool.stick()
  local x, y = lovr.headset.getAxis('hand/right', 'thumbstick')
  return x or 0, y or 0
end

-- desktop colour wheel: the mouse moves the cursor on the wheel (the view stays still)
hook.Add('InputMouseApply', 'pen_strokes', function(dx, dy)
  if not tool.picking or vr.enabled then return end
  local x, y = tool.cursorX + dx * 0.004, tool.cursorY - dy * 0.004
  local r = math.sqrt(x * x + y * y)
  if r > CURSOR_MAX then x, y = x / r * CURSOR_MAX, y / r * CURSOR_MAX end
  tool.cursorX, tool.cursorY = x, y
  pickAt(x, y)
  return true
end)

-- the mouse wheel: the width while picking a colour, the distance while drawing in the air
hook.Add('PlayerBindPress', 'pen_strokes', function(cmd)
  if not active() or (cmd ~= 'invprev' and cmd ~= 'invnext') then return end
  local d = cmd == 'invprev' and 1 or -1
  if tool.picking then
    local ws, w, best = pen.WIDTHS, penWidth(), 1
    for i, v in ipairs(ws) do if math.abs(v - w) < math.abs(ws[best] - w) then best = i end end
    setWidth(ws[math.max(1, math.min(#ws, best + d))])
    return true
  elseif input.down(drawButton()) and not erasing() and not inHand() then
    distVar:set(math.max(0.3, math.min(8, distVar:num() + d * 0.25)))
    return true
  end
end)

local session
local sendAt, ackAt, eraseAt, pruneAt = 0, 0, 0, 0
local wasReload = false
local tipPos -- where the tip is this frame (for the cursor)
local lastT = lovr.timer.getTime()

hook.Add('Think', 'pen_strokes', function()
  local t = lovr.timer.getTime()
  local dt = math.min(0.1, t - lastT)
  lastT = t
  if session ~= cl.connectedAt then -- a new connection: the strokes come again from the new server
    resetAll()
    session = cl.connectedAt
  end
  -- before the early return, so a disconnect while picking a colour can't leave turning or the mouse look blocked
  tipPos = nil
  vr.stickBlockers.pen = nil
  if not cl.myId then tool.picking = false return end

  if active() then
    local reload = input.down('+reload')
    if reload and not wasReload then toggleErase() end
    wasReload = reload

    local pick = input.down(wheelButton())
    if pick and not tool.picking then
      endStroke()
      local ex, ey, ez, q = view.camera()
      tool.wheelPos = { ex, ey, ez }
      tool.wheelRot = { q:unpack() }
      tool.cursorX, tool.cursorY = cursorFor(penColor())
    end
    tool.picking = pick
    if pick then -- (no drawing meanwhile, but strokes and acks still go out below)
      if vr.enabled then
        vr.stickBlockers.pen = true -- the right stick picks instead of turning
        local tx, ty, tz = computeTip(false) -- the wheel floats above the tip
        if tx then tipPos = { tx, ty, tz } end
        local x, y = tool.stick()
        if x * x + y * y > 0.15 * 0.15 then
          local r = math.sqrt(x * x + y * y)
          if r > 1 then x, y = x / r, y / r end
          -- pushed all the way out it reaches the ring of swatches
          x, y = x * CURSOR_MAX, y * CURSOR_MAX
          tool.cursorX, tool.cursorY = x, y
          pickAt(x, y)
        end
      end
    else
      local attack = input.down(drawButton()) and not blockedByUI()
      if not attack then penBlocked = false end
      local tx, ty, tz = computeTip(not cur) -- not drawing: the next stroke's surface mode follows the aim
      if tx then tipPos = { tx, ty, tz } end
      if attack and tx and not penBlocked then
        if erasing() then
          endStroke()
          if t - eraseAt > 0.05 then eraseAt = t sendErase(tx, ty, tz) end
        else
          drawStep(tx, ty, tz, dt)
        end
      else
        endStroke()
      end
    end
  else
    tool.picking = false
    wasReload = false
    endStroke()
  end

  if t - sendAt >= SEND_DT then sendAt = t sendOwn(t) end
  if t - ackAt >= ACK_DT then ackAt = t sendAcks() end
  if t - pruneAt > 5 then
    pruneAt = t
    for id, at in pairs(removed) do if t - at > T.REMOVED_KEEP then removed[id] = nil end end
  end
end)

---------------------------------------------------------------------------
-- drawing
---------------------------------------------------------------------------
local function drawWheel(pass)
  local _, wheel = shaders()
  if not wheel then return end
  local cx, cy, cz, q, radius
  if vr.enabled then
    if not tipPos then return end
    local hx, hy, hz, qx, qy, qz, qw = vr.worldPose('head')
    if not hx then return end
    q = quat.pack(qx, qy, qz, qw)
    -- the wheel floats just above the tip, facing the head
    cx, cy, cz, radius = tipPos[1], tipPos[2] + 0.1, tipPos[3], 0.06
  else
    local p, r = tool.wheelPos, tool.wheelRot
    q = quat.pack(r[1], r[2], r[3], r[4])
    local f = q * vec3(0, 0, -0.5)
    cx, cy, cz, radius = p[1] + f.x, p[2] + f.y, p[3] + f.z, 0.11
  end
  pass:push('state')
  pass:setDepthTest('none')
  pass:setShader(wheel)
  pass:setColor(1, 1, 1)
  pass:plane(mat4(cx, cy, cz, q):scale(radius * 2))
  pass:setShader()
  -- the ring of draw3d's 16 colours, the current one outlined
  local cur565 = penColor()
  local m = mat4(cx, cy, cz, q)
  for i, hex in ipairs(pen.PALETTE) do
    local sx, sy = swatchPos(i)
    local sm = mat4(m):translate(sx * radius, sy * radius, 0.001)
    if pen.hex565(hex) == cur565 then
      pass:setColor(1, 1, 1)
      pass:circle(mat4(sm):scale(radius * 0.15), 'fill')
    end
    pass:setColor(0.12, 0.12, 0.12)
    pass:circle(mat4(sm):translate(0, 0, 0.0005):scale(radius * 0.12), 'fill')
    pass:setColor(pen.parseHex(hex))
    pass:circle(mat4(sm):translate(0, 0, 0.001):scale(radius * 0.1), 'fill')
  end
  local off = q * vec3(tool.cursorX * radius, tool.cursorY * radius, 0.004)
  local r, g, b = select(2, penColor())
  pass:setColor(0.05, 0.05, 0.05)
  pass:sphere(cx + off.x, cy + off.y, cz + off.z, radius * 0.11)
  pass:setColor(r, g, b)
  pass:sphere(cx + off.x, cy + off.y, cz + off.z, radius * 0.08)
  -- the width, as a bar under the wheel
  local w = penWidth() * 0.001 * (vr.enabled and 1 or 0.5)
  local under = q * vec3(0, -radius * 1.55, 0)
  pass:box(cx + under.x, cy + under.y, cz + under.z, radius * 0.8, math.max(w, 0.002), 0.002, q)
  pass:pop('state')
end

hook.Add('PostDrawOpaque', 'pen_strokes', function(pass)
  local shader = shaders()
  if not shader then return end
  local cx, cy, cz = view.camera()
  local far = drawDistVar:num() ^ 2
  pass:push('state')
  pass:setShader(shader)
  pass:setFaceCull('none')
  for s in pairs(all) do
    if s.count > 0 then
      if s.dirty then rebuild(s) end
      local b = s.bbox
      local dx = cx < b[1] and b[1] - cx or (cx > b[4] and cx - b[4] or 0)
      local dy = cy < b[2] and b[2] - cy or (cy > b[5] and cy - b[5] or 0)
      local dz = cz < b[3] and b[3] - cz or (cz > b[6] and cz - b[6] or 0)
      if dx * dx + dy * dy + dz * dz <= far then
        pass:setColor(s.r, s.g, s.b)
        for _, c in ipairs(s.chunks) do if c.ni and c.ni > 0 then pass:draw(c.mesh) end end
      end
    end
  end
  pass:pop('state')

  if not active() then return end
  if tool.picking then drawWheel(pass) return end
  if tipPos then
    pass:push('state')
    pass:setShader()
    local r, g, b = select(2, penColor())
    if erasing() then
      pass:setColor(1, 0.35, 0.3, 0.35)
      pass:sphere(tipPos[1], tipPos[2], tipPos[3], pen.ERASE_RADIUS)
    else
      pass:setColor(r, g, b)
      pass:sphere(tipPos[1], tipPos[2], tipPos[3], math.max(0.002, penWidth() * 0.0005))
    end
    -- desktop: a faint line from the pen's nib to where the ink goes
    if not inHand() then
      local nx, ny, nz = pen.cl.tip()
      if nx then
        pass:setColor(r, g, b, 0.3)
        pass:line(nx, ny, nz, tipPos[1], tipPos[2], tipPos[3])
      end
    end
    pass:pop('state')
  end
end)

hook.Add('HUDPaint', 'pen_strokes', function(pass, w, h)
  if not active() then return end
  local r, g, b = select(2, penColor())
  ui.rect(pass, w / 2 - 14, h - 156, 28, 28, 0, 0, 0, 0.6)
  if erasing() then
    ui.rect(pass, w / 2 - 11, h - 153, 22, 22, 1, 0.35, 0.3, 1)
  else
    ui.rect(pass, w / 2 - 11, h - 153, 22, 22, r, g, b, 1)
  end
  local label = erasing() and 'Pen: erase' or ('Pen: draw, %d mm'):format(penWidth())
  ui.text(pass, label, w / 2, h - 120, 22, 1, 0.85, 0.5, 1, 'center', 'top')
  local help = inHand()
    and 'Trigger: draw   Other trigger + right stick: colour   B: draw/erase   Open the grip: let go'
    or 'Mouse1: draw   Hold right click: colour   R: draw/erase   Z: undo   Q: pen menu   E: let go'
  ui.text(pass, help, w / 2, h - 94, 16, 0.85, 0.85, 0.85, 0.9, 'center', 'top')
  if tool.picking then
    local how = vr.enabled and 'Right stick: pick a colour (all the way out: the ring).'
      or 'Move the mouse to pick a colour (the ring: draw3d\'s 16).  Mouse wheel: width.'
    ui.text(pass, how .. '  ' .. penWidth() .. ' mm', w / 2, h / 2 - 250, 18, 1, 1, 1, 0.9, 'center', 'bottom')
  end
end)

---------------------------------------------------------------------------
-- the pen menu: Q while holding a pen (the tool menu's key), or the main menu's "Tools & props" in VR
---------------------------------------------------------------------------
local panelButtons = {}

local function hovering(x, y, w, h)
  local mx, my = ui.mouse()
  return mx >= x and mx <= x + w and my >= y and my <= y + h
end

local function button(pass, list, x, y, w, h, label, selected, action)
  local hover = hovering(x, y, w, h)
  ui.rect(pass, x, y, w, h, selected and 0.55 or (hover and 0.25 or 0.08), selected and 0.38 or (hover and 0.2 or 0.08),
    selected and 0.08 or (hover and 0.12 or 0.1), 0.85)
  if label ~= '' then
    ui.text(pass, label, x + w / 2, y + h / 2, 20, 1, selected and 0.95 or 0.85, selected and 0.6 or 0.8, 1, 'center', 'middle')
  end
  list[#list + 1] = { x = x, y = y, w = w, h = h, action = action }
end

local function drawPanel(pass, w, h)
  local list = {}
  ui.rect(pass, 0, 0, w, h, 0.03, 0.03, 0.05, 0.88)
  ui.text(pass, 'Pen', 30, 20, 34, 1, 0.8, 0.3, 1)
  button(pass, list, w - 190, 20, 160, 44, 'Close', false, function() worldui.close(pen.panel) end)
  if not active() then
    ui.text(pass, 'You are not holding a pen. Grab one: E (VR: grip) on a pen. The spawn list has more.', 30, 100, 20,
      0.85, 0.85, 0.85, 1)
    panelButtons = list
    return
  end
  local x, y = 30, 90
  ui.text(pass, 'Colour:', x, y + 34, 20, 1, 1, 1, 1, 'left', 'middle')
  local cur565 = penColor()
  for i, hex in ipairs(pen.PALETTE) do
    local col, row = (i - 1) % 8, math.floor((i - 1) / 8)
    local bx, by = x + 120 + col * 56, y + row * 42
    button(pass, list, bx, by, 50, 36, '', pen.hex565(hex) == cur565, function() pen.cl.set(pen.hex565(hex)) end)
    local r, g, b = parseHex(hex)
    ui.rect(pass, bx + 5, by + 5, 40, 26, r, g, b, 1)
  end
  y = y + 96
  ui.text(pass, 'Hold right click (VR: the other hand\'s trigger and the right stick) for the colour wheel.', x, y, 16,
    0.7, 0.7, 0.7, 1)
  y = y + 40
  ui.text(pass, 'Width:', x, y + 16, 20, 1, 1, 1, 1, 'left', 'middle')
  for i, mm in ipairs(pen.WIDTHS) do
    button(pass, list, x + 120 + (i - 1) * 84, y, 76, 32, mm .. ' mm', penWidth() == mm, function() setWidth(mm) end)
  end
  y = y + 56
  ui.text(pass, 'Tip:', x, y + 16, 20, 1, 1, 1, 1, 'left', 'middle')
  button(pass, list, x + 120, y, 120, 32, 'Draw', not erasing(), function() pen.cl.set(nil, nil, false) end)
  button(pass, list, x + 250, y, 120, 32, 'Erase', erasing(), function() pen.cl.set(nil, nil, true) end)
  ui.text(pass, 'R (VR: B) switches.', x + 390, y + 16, 16, 0.7, 0.7, 0.7, 1, 'left', 'middle')
  y = y + 56
  button(pass, list, x + 120, y, 200, 36, 'Undo last stroke', false, function() con.exec('undo') end)
  button(pass, list, x + 330, y, 210, 36, 'Clear my drawings', false, function() con.exec('pen_clear') end)
  button(pass, list, x + 550, y, 160, 36, 'Let go', false, function()
    pen.cl.drop()
    worldui.close(pen.panel)
  end)
  y = y + 60
  local n, own = 0, 0
  for s in pairs(all) do
    n = n + 1
    if s.ownerId == cl.myId then own = own + 1 end
  end
  ui.text(pass, ('Strokes here: %d (%d yours).  Link: %s.'):format(n, own,
    rtcchannel.transport() == 'rtc' and 'WebRTC data channel' or 'net messages'), x, y, 16, 0.7, 0.7, 0.7, 1)
  ui.text(pass, 'Desktop: aim at a surface closer than 4 m to draw on it; otherwise the line hangs in the air '
    .. distVar:num() .. ' m ahead (mouse wheel while drawing).', x, y + 26, 16, 0.7, 0.7, 0.7, 1)
  panelButtons = list
end

pen.panel = worldui.new('pen', { w = 1000, h = 520, draw = drawPanel,
  click = function(mx, my)
    for _, b in ipairs(panelButtons) do
      if mx >= b.x and mx <= b.x + b.w and my >= b.y and my <= b.y + b.h then
        require('client.notify').click()
        b.action()
        break
      end
    end
  end })

-- the tool menu's key (Q, +menu) and the main menu's "Tools & props" open the pen menu while you hold a pen
-- (addons/toolgun loads after this addon: wrap its functions once it is there)
local wrapped = false
hook.Add('Think', 'pen_menu', function()
  if wrapped then return end
  local tg = weapons.byName.toolgun
  if not tg or not tg.openMenu then return end
  wrapped = true
  local open, close = tg.openMenu, tg.closeMenu
  tg.openMenu = function(at)
    if active() then return worldui.open(pen.panel, at) end
    return open(at)
  end
  tg.closeMenu = function()
    worldui.close(pen.panel)
    return close()
  end
end)
