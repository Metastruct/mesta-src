-- A little of Garry's Mod's 2D drawing (surface, draw, Color, Material, ...) for the files in lua_screens/, so that simple
-- screens written for its lua_screen run here nearly as they are. gsurface.globals is what such a file sees; it draws into
-- the pass gsurface.begin was given. Same units: pixels from the top left, colours 0..255, a text's size is its line's height.
-- Differences: one typeface for all fonts; the few materials here are made by this file, Valve's are not; no EyePos, cam or
-- render: a file that needs those has to be changed.
local ui = require 'client.ui'
local cl = require 'client.game'

local gsurface = {}
local pass

function gsurface.begin(p, w, h)
  pass = p
  ui.begin(p, w, h)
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
local function put(text, x, y, halign, valign, r, g, b, a)
  local f = ui.font()
  pass:setFont(f)
  pass:setColor(r, g, b, a)
  pass:text(tostring(text), x, y, 0, size / f:getHeight(), 0, 0, 1, 0, 0, halign or 'left', valign or 'top')
end
function surface.DrawText(text)
  put(text, tx, ty, 'left', 'top', tr, tg, tb, ta)
  tx = tx + surface.GetTextSize(text)
end
function surface.SetMaterial(m) material = m or false end
surface.SetTexture = surface.SetMaterial
surface.GetTextureID = Material

function surface.DrawRect(x, y, w, h)
  pass:setColor(R, G, B, A)
  pass:plane(x + w / 2, y + h / 2, 0, w, h)
end
function surface.DrawOutlinedRect(x, y, w, h, t)
  t = t or 1
  surface.DrawRect(x, y, w, t)
  surface.DrawRect(x, y + h - t, w, t)
  surface.DrawRect(x, y + t, t, h - 2 * t)
  surface.DrawRect(x + w - t, y + t, t, h - 2 * t)
end
function surface.DrawLine(x1, y1, x2, y2)
  pass:setColor(R, G, B, A)
  pass:line(x1, y1, 0, x2, y2, 0)
end
-- a convex shape: { { x = , y = }, ... }
function surface.DrawPoly(points)
  local p = {}
  for _, v in ipairs(points) do p[#p + 1], p[#p + 2], p[#p + 3] = v.x, v.y, 0 end
  pass:setColor(R, G, B, A)
  pass:polygon(p)
end
-- x, y: the middle; degrees against the clock
function surface.DrawTexturedRectRotated(x, y, w, h, degrees)
  pass:setColor(R, G, B, A)
  if material == 'circle' then
    pass:circle(mat4(x, y, 0):scale(w / 2, h / 2, 1))
    return
  end
  if material then pass:setMaterial(material()) end
  pass:plane(x, y, 0, w, -h, -math.rad(degrees or 0), 0, 0, 1)
  if material then pass:setMaterial() end
end
function surface.DrawTexturedRect(x, y, w, h) surface.DrawTexturedRectRotated(x + w / 2, y + h / 2, w, h, 0) end

---------------------------------------------------------------------------
-- draw
---------------------------------------------------------------------------
local draw = {}
local LEFT, CENTER, RIGHT, TOP, BOTTOM = 0, 1, 2, 3, 4 -- TEXT_ALIGN_*
local ACROSS, DOWN = { [LEFT] = 'left', [CENTER] = 'center', [RIGHT] = 'right' }, { [TOP] = 'top', [CENTER] = 'middle', [BOTTOM] = 'bottom' }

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
