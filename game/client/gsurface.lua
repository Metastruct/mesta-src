-- A little of Garry's Mod's 2D drawing (surface, draw, Color, Material, ...) for the files in lua_screens/, so that simple
-- screens written for its lua_screen run here nearly as they are. gsurface.globals is what such a file sees. Same units:
-- pixels from the top left, colours 0..255, a text's size is its line's height.
-- Differences: one typeface for all fonts; the few materials here are made by this file, Valve's are not; no EyePos, cam or
-- render: a file that needs those has to be changed.
-- Nothing is drawn at once. What is asked for between gsurface.begin and gsurface.finish becomes triangles in a buffer, cut
-- off at the screen's edge, which gsurface.draw then draws into the world: letters stay sharp from close up (shaders/screen.glsl).
local ffi = require 'ffi'
local ui = require 'client.ui'
local cl = require 'client.game'

local gsurface = {}

ffi.cdef 'typedef struct { float x, y, u, v; uint8_t r, g, b, a; float kind; } mesta_screen_vertex;'
local SIZE = ffi.sizeof('mesta_screen_vertex')
local PLAIN, LETTER, PICTURE = 0, 1, 2
local LIMIT = 200000 -- triangles' corners in one screen; what is more is left out

---------------------------------------------------------------------------
-- triangles
---------------------------------------------------------------------------
local blob, out, room = nil, nil, 0 -- used again for every screen
local count, wide, tall = 0, 0, 0
local runs -- { material (a texture, the font's material or false), first, count }

local function grow()
  room = math.max(4096, room * 2)
  local bigger = lovr.data.newBlob(room * SIZE, 'screens')
  local to = ffi.cast('mesta_screen_vertex*', bigger:getPointer())
  if count > 0 then ffi.copy(to, out, count * SIZE) end
  blob, out = bigger, to
end

-- plain corners go along with whatever comes before or after them
local function run(material)
  local last = runs[#runs]
  if last and (last.material == material or not material) then return last end
  if last and not last.material then last.material = material return last end
  last = { material = material, first = count, count = 0 }
  runs[#runs + 1] = last
  return last
end

-- keeps the part of a convex shape where sign * p[axis] <= limit. A shape: { { x, y, u, v }, ... }
local function cut(shape, axis, sign, limit)
  local kept, n = {}, #shape
  for i = 1, n do
    local a, b = shape[i], shape[i % n + 1]
    local da, db = limit - sign * a[axis], limit - sign * b[axis]
    if da >= 0 then kept[#kept + 1] = a end
    if da * db < 0 then
      local t = da / (da - db)
      local c = {}
      for k = 1, 4 do c[k] = a[k] + (b[k] - a[k]) * t end
      kept[#kept + 1] = c
    end
  end
  return kept
end

local function add(shape, kind, material, r, g, b, a)
  if a <= 0 then return end
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for _, p in ipairs(shape) do
    x0, y0, x1, y1 = math.min(x0, p[1]), math.min(y0, p[2]), math.max(x1, p[1]), math.max(y1, p[2])
  end
  if not (x1 > 0 and y1 > 0 and x0 < wide and y0 < tall) then return end -- not (...): NaN too
  if x0 < 0 then shape = cut(shape, 1, -1, 0) end
  if y0 < 0 then shape = cut(shape, 2, -1, 0) end
  if x1 > wide then shape = cut(shape, 1, 1, wide) end
  if y1 > tall then shape = cut(shape, 2, 1, tall) end
  local n = (#shape - 2) * 3
  if n <= 0 or count + n > LIMIT then return end
  while count + n > room do grow() end
  local into = run(material)
  r, g, b, a = r * 255, g * 255, b * 255, a * 255
  for i = 2, #shape - 1 do
    for k = 0, 2 do
      local p, o = shape[k == 0 and 1 or i + k - 1], out[count]
      o.x, o.y, o.u, o.v, o.kind = p[1], p[2], p[3], p[4], kind
      o.r, o.g, o.b, o.a = r, g, b, a
      count = count + 1
    end
  end
  into.count = into.count + n
end

-- the letters of a text, for a line whose font is 1 high per pixel. Kept, as most texts stay the same
local words, kept, atlas = {}, 0, nil
local function letters(text, across)
  local id = across .. text
  local v = words[id]
  if not v then
    local material
    v, material = ui.font():getVertices(text, 0, across, 'top')
    if material ~= atlas then words, kept, atlas = {}, 0, material end -- the font moved its letters to a larger picture
    if kept > 500 then words, kept = {}, 0 end
    words[id], kept = v, kept + 1
  end
  return v
end

-- has the font moved its letters since? Then every screen has to be made anew
function gsurface.moved()
  local _, material = ui.font():getVertices('A')
  if material == atlas then return false end
  words, kept, atlas = {}, 0, material
  return true
end

function gsurface.begin(w, h) count, wide, tall, runs = 0, w, h, {} end

-- list: what this gave for the same screen before, or nil
function gsurface.finish(list)
  list = list or {}
  list.w, list.h, list.runs, list.count = wide, tall, runs, count
  if count > 0 and lovr.graphics then
    if not list.buffer or list.room < count then
      list.room = math.ceil(count * 1.3)
      list.buffer = lovr.graphics.newBuffer({ { name = 'VertexPosition', type = 'vec2', offset = 0 }, { name = 'VertexUV', type = 'vec2', offset = 8 },
        { name = 'VertexColor', type = 'un8x4', offset = 16 }, { name = 'Kind', type = 'float', offset = 20 }, stride = SIZE }, list.room)
    end
    list.buffer:setData(blob, 0, 0, count * SIZE)
  end
  return list
end

function gsurface.corners() return out end -- for the tests: x, y, u, v, r, g, b, a, kind of each

local shader
-- pose: the middle of the screen, in a pass whose state is the caller's to put back. width: in metres; a: 0..1
function gsurface.draw(pass, list, pose, width, a)
  if not shader then
    local code = lovr.filesystem.read('shaders/screen.glsl')
    shader = lovr.graphics.newShader('#define VERTEX\n' .. code, code, { label = 'screen' })
  end
  local at = mat4(pose):scale(width / list.w, -width / list.w, 1):translate(-list.w / 2, -list.h / 2, 0)
  -- all in one plane: the parts cover each other in their order, and only then does the screen hide what is behind it
  pass:setDepthWrite(false)
  pass:setShader(shader)
  pass:setColor(1, 1, 1, a)
  for _, r in ipairs(list.runs) do
    if r.material then pass:setMaterial(r.material) else pass:setMaterial() end
    pass:mesh(list.buffer, at, r.first + 1, r.count)
  end
  pass:setMaterial()
  pass:setShader()
  pass:setDepthWrite(true)
  pass:setColorWrite(false)
  pass:plane(mat4(pose):scale(width, width * list.h / list.w, 1))
  pass:setColorWrite(true)
end

---------------------------------------------------------------------------
-- colours, materials
---------------------------------------------------------------------------
local function Color(r, g, b, a) return { r = r, g = g, b = b, a = a or 255 } end

-- made when first used: fn(x, y) -> r, g, b, a, all 0..1, for a picture of w x h
local function picture(w, h, fn)
  local tex
  return function()
    if not tex then
      local image = lovr.data.newImage(w, h, 'rgba8')
      for y = 0, h - 1 do for x = 0, w - 1 do image:setPixel(x, y, fn((x + 0.5) / w, (y + 0.5) / h)) end end
      tex = lovr.graphics.newTexture(image, { mipmaps = true, label = 'gsurface' })
    end
    return tex
  end
end

-- a cardboard box seen from above one corner, 32 x 32: three sides, lighter to darker
local function box(x, y)
  local u, v = (x - 0.5) * 2.2, (y - 0.5) * 2.2
  local a = math.abs(u)
  if a > 0.9 or v < -1 + a * 0.55 or v > 1 - a * 0.55 then return 1, 1, 1, 0 end
  local top = v < -a * 0.55
  local edge = a > 0.8 or v < -0.9 + a * 0.55 or v > 0.9 - a * 0.55 or a < 0.05 and not top or math.abs(v + a * 0.55) < 0.05
  local k = edge and 0.35 or top and 1 or u < 0 and 0.8 or 0.6
  if top and math.abs(u + v + 0.5) < 0.14 then k = 0.75 end -- the tape
  return k, k * 0.86, k * 0.62, 1
end
local rng = lovr.math.newRandomGenerator(4)
local streaks = {}
for i = 1, 64 do streaks[i] = 0.5 + rng:random() * 0.12 end

local materials = {
  ['vgui/gradient_down'] = picture(1, 64, function(_, y) return 1, 1, 1, 1 - y end),
  ['vgui/gradient-d'] = picture(1, 64, function(_, y) return 1, 1, 1, y end),
  ['vgui/gradient_up'] = picture(1, 64, function(_, y) return 1, 1, 1, y end),
  ['vgui/gradient-u'] = picture(1, 64, function(_, y) return 1, 1, 1, 1 - y end),
  ['icon16/box.png'] = picture(32, 32, box),
  ['metal'] = picture(4, 64, function(x, y) local k = streaks[math.floor(y * 64) + 1] return k, k, k * 1.03, 1 end),
  ['vgui/circle'] = 'circle',
}
local function Material(name) return materials[tostring(name):lower()] or false end

---------------------------------------------------------------------------
-- surface
---------------------------------------------------------------------------
local surface = {}
local fonts = {
  Default = 13, DermaDefault = 13, DermaLarge = 32, Trebuchet18 = 18, Trebuchet22 = 22, Trebuchet24 = 24, closecaption_normal = 26,
}
local R, G, B, A = 1, 1, 1, 1
local tr, tg, tb, ta, tx, ty = 1, 1, 1, 1, 0, 0
local size, material = 13, false

local function rgba(r, g, b, a)
  if type(r) == 'table' then r, g, b, a = r.r, r.g, r.b, r.a end
  return r / 255, g / 255, b / 255, (a or 255) / 255
end

function surface.SetDrawColor(...) R, G, B, A = rgba(...) end
function surface.SetTextColor(...) tr, tg, tb, ta = rgba(...) end
function surface.SetTextPos(x, y) tx, ty = x, y end
function surface.CreateFont(name, t) fonts[name] = t.size or 13 end
function surface.SetFont(name) size = fonts[name] or 13 end
function surface.GetTextSize(text)
  local f = ui.font()
  return f:getWidth(tostring(text)) * size / f:getHeight(), size
end
local function put(text, x, y, across, down, r, g, b, a)
  local f = ui.font()
  local k = size / f:getHeight()
  y = y + (f:getAscent() - down * f:getHeight()) * k -- the letters' line
  local v = letters(tostring(text), across)
  for i = 1, #v, 4 do
    local p, q = v[i], v[i + 3] -- two corners across from each other
    local x0, y0, x1, y1 = x + p[1] * k, y - p[2] * k, x + q[1] * k, y - q[2] * k
    add({ { x0, y0, p[3], p[4] }, { x1, y0, q[3], p[4] }, { x1, y1, q[3], q[4] }, { x0, y1, p[3], q[4] } }, LETTER, atlas, r, g, b, a)
  end
end
function surface.DrawText(text)
  put(text, tx, ty, 'left', 0, tr, tg, tb, ta)
  tx = tx + surface.GetTextSize(text)
end
function surface.SetMaterial(m) material = m or false end
surface.SetTexture = surface.SetMaterial
surface.GetTextureID = Material

function surface.DrawRect(x, y, w, h)
  add({ { x, y, 0, 0 }, { x + w, y, 0, 0 }, { x + w, y + h, 0, 0 }, { x, y + h, 0, 0 } }, PLAIN, false, R, G, B, A)
end
function surface.DrawOutlinedRect(x, y, w, h, t)
  t = t or 1
  surface.DrawRect(x, y, w, t)
  surface.DrawRect(x, y + h - t, w, t)
  surface.DrawRect(x, y + t, t, h - 2 * t)
  surface.DrawRect(x + w - t, y + t, t, h - 2 * t)
end
function surface.DrawLine(x1, y1, x2, y2)
  local dx, dy = x2 - x1, y2 - y1
  local k = 0.5 / math.max(math.sqrt(dx * dx + dy * dy), 1e-6) -- one pixel wide
  dx, dy = dx * k, dy * k
  add({ { x1 - dy, y1 + dx, 0, 0 }, { x2 - dy, y2 + dx, 0, 0 }, { x2 + dy, y2 - dx, 0, 0 }, { x1 + dy, y1 - dx, 0, 0 } }, PLAIN, false, R, G, B, A)
end
-- a convex shape: { { x = , y = }, ... }
function surface.DrawPoly(points)
  local p = {}
  for i, v in ipairs(points) do p[i] = { v.x, v.y, 0, 0 } end
  add(p, PLAIN, false, R, G, B, A)
end
-- x, y: the middle; degrees against the clock
function surface.DrawTexturedRectRotated(x, y, w, h, degrees)
  local shape = {}
  if material == 'circle' then
    for i = 1, 40 do shape[i] = { x + math.cos(i * math.pi / 20) * w / 2, y + math.sin(i * math.pi / 20) * h / 2, 0, 0 } end
    add(shape, PLAIN, false, R, G, B, A)
    return
  end
  local c, s = math.cos(math.rad(degrees or 0)), math.sin(math.rad(degrees or 0))
  for i, p in ipairs({ { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 } }) do
    local px, py = (p[1] - 0.5) * w, (p[2] - 0.5) * h
    shape[i] = { x + px * c + py * s, y - px * s + py * c, p[1], p[2] }
  end
  add(shape, material and PICTURE or PLAIN, material and material(), R, G, B, A)
end
function surface.DrawTexturedRect(x, y, w, h) surface.DrawTexturedRectRotated(x + w / 2, y + h / 2, w, h, 0) end

---------------------------------------------------------------------------
-- draw
---------------------------------------------------------------------------
local draw = {}
local LEFT, CENTER, RIGHT, TOP, BOTTOM = 0, 1, 2, 3, 4 -- TEXT_ALIGN_*
local ACROSS, DOWN = { [LEFT] = 'left', [CENTER] = 'center', [RIGHT] = 'right' }, { [TOP] = 0, [CENTER] = 0.5, [BOTTOM] = 1 }

function draw.NoTexture() material = false end
function draw.SimpleText(text, font, x, y, color, across, down)
  surface.SetFont(font or 'DermaDefault')
  local r, g, b, a = rgba(color or Color(255, 255, 255))
  put(text, x, y, ACROSS[across or LEFT], DOWN[down or TOP], r, g, b, a)
  return surface.GetTextSize(text)
end
function draw.DrawText(text, font, x, y, color, across) return draw.SimpleText(text, font, x, y, color, across) end

-- not in Garry's Mod. Breaks the text into lines of at most `width`; gives their height
function draw.WrappedText(text, font, x, y, color, width, most)
  surface.SetFont(font)
  local n = 0
  local function out(line)
    n = n + 1
    if n <= (most or 100) then draw.SimpleText(line, font, x, y + (n - 1) * size * 1.15, color) end
  end
  for paragraph in (tostring(text) .. '\n'):gmatch('(.-)\n') do
    local line = ''
    for word in paragraph:gmatch('%S+') do
      local longer = line == '' and word or line .. ' ' .. word
      if line ~= '' and surface.GetTextSize(longer) > width then
        out(line)
        longer = word
      end
      line = longer
    end
    out(line)
  end
  return n * size * 1.15
end

---------------------------------------------------------------------------
-- the rest
---------------------------------------------------------------------------
local function nick(p) return { Nick = function() return p.name end, tzOff = p.tzOff } end -- tzOff: ours, minutes east of UTC

gsurface.globals = {
  surface = surface, draw = draw, Color = Color, Material = Material,
  TEXT_ALIGN_LEFT = LEFT, TEXT_ALIGN_CENTER = CENTER, TEXT_ALIGN_RIGHT = RIGHT, TEXT_ALIGN_TOP = TOP, TEXT_ALIGN_BOTTOM = BOTTOM,
  RealTime = lovr.timer.getTime, CurTime = lovr.timer.getTime, SysTime = lovr.timer.getTime,
  GetHostName = function() return cl.hostname ~= '' and cl.hostname or 'mesta' end,
  player = { GetAll = function()
    local out = {}
    for _, p in pairs(cl.players) do out[#out + 1] = nick(p) end
    return out
  end },
  math = setmetatable({
    Round = function(v, digits) local k = 10 ^ (digits or 0) return math.floor(v * k + 0.5) / k end,
    Clamp = function(v, low, high) return math.max(low, math.min(high, v)) end,
  }, { __index = math }),
}

return gsurface
