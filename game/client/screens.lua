-- Draws the screens on a map from a file (shared/screens.lua) and lets one click them. A kind is a file in lua_screens/,
-- written like those of Garry's Mod's lua_screen with client/gsurface.lua to draw with:
--   ENT.Width, Height, Scale        size in inches, and inches per pixel
--   ENT:Draw3D2D(w, h)              draws it, w x h pixels
--   ENT:MousePos()                  where one points, or -1, -1; ENT:MouseInBox(x, y, w, h); self.targeted
--   ENT:OnMouseClick(), OnMouseRelease()   with either, one can point at it
-- and these, which are ours:
--   ENT:Key()          what the picture depends on: it is drawn again only when this changes. Without it, 30 times a second.
--   ENT:GetPlace()     x, y, z, yaw, pitch, for one that moves or belongs to something
--   ENT.Reach          metres from which one can point at it (default 6)
--   self.data          the texts from the map's list
-- Each picture is a texture. It exists only while one is near and in front of the screen and the map says that it can be
-- seen from here, and it is drawn anew only while it is in view: a wall full of screens that stand still costs nothing.
local cl = require 'client.game'
local net = require 'shared.net'
local input = require 'client.input'
local worldui = require 'client.worldui'
local bigmap = require 'client.bigmap'
local gsurface = require 'client.gsurface'
local shared = require 'shared.screens'

local screens = { list = {}, stats = { drawn = 0, shown = 0 } }
local view -- set by init (client/view.lua needs this module)

local on = con.var({ name = 'r_screens', default = 1, min = 0, max = 1, flags = { archive = true }, help = 'Draw the screens that hang on a map' })
local most = con.var({ name = 'r_screens_max', default = 6, min = 1, max = 32, flags = { archive = true },
  help = 'So many of the nearest screens have a picture at a time' })
local MAX_PIXELS = 2048
local floor, max, min, sqrt = math.floor, math.max, math.min, math.sqrt

function screens.init(v) view = v end

---------------------------------------------------------------------------
-- kinds and places
---------------------------------------------------------------------------
local kinds = {} -- name -> its ENT, false: does not work
local Base = {}

function Base:MousePos() return self.mx or -1, self.my or -1 end
function Base:MouseInBox(x, y, w, h)
  local mx, my = self:MousePos()
  return mx >= x and mx < x + w and my >= y and my < y + h
end
function Base:GetWide() return self.pw end
function Base:GetTall() return self.ph end
function Base:EnableClipping() end -- the picture ends at its edge anyhow

function screens.kind(name)
  if kinds[name] == nil then
    local ENT, why = shared.load(name, gsurface.globals)
    if ENT then ENT.__index = ENT setmetatable(ENT, { __index = Base })
    elseif lovr.filesystem.isFile('lua_screens/' .. tostring(name) .. '.lua') then con.print('screen ' .. name .. ': ' .. tostring(why)) end
    kinds[name] = ENT or false
  end
  return kinds[name] or nil
end

local function place(s)
  local pose = s.pose
  if s.GetPlace then s.x, s.y, s.z, s.yaw, s.pitch = s:GetPlace() end
  pose:identity():translate(s.x, s.y, s.z):rotate(math.rad(s.yaw), 0, 1, 0):rotate(math.rad(s.pitch or 0), 1, 0, 0)
  local r, u, n = shared.axes(s)
  s.nx, s.ny, s.nz = n.x, n.y, n.z
  s.pieces = bigmap.piecesAt(s.x, s.y, s.z,
    math.abs(r.x) * s.w / 2 + math.abs(u.x) * s.h / 2 + 0.1, math.abs(r.y) * s.w / 2 + math.abs(u.y) * s.h / 2 + 0.1,
    math.abs(r.z) * s.w / 2 + math.abs(u.z) * s.h / 2 + 0.1)
end

local nextId = 0
-- fields: more for the screen's table. always = true: it is there however many there are, and with r_screens 0
function screens.add(kind, x, y, z, yaw, pitch, data, fields)
  local ENT = screens.kind(kind)
  if not ENT then return nil end
  nextId = nextId + 1
  local s = setmetatable({ kind = kind, x = x, y = y, z = z, yaw = yaw, pitch = pitch or 0, data = data or {}, pose = lovr.math.newMat4() }, ENT)
  for k, v in pairs(fields or {}) do s[k] = v end
  s.w, s.h = ENT.Width * shared.UNIT, ENT.Height * shared.UNIT
  s.pw, s.ph = ENT.Width / ENT.Scale, ENT.Height / ENT.Scale
  -- finer than the original, whose letters get sharper when one steps up to them
  local k = min(2, MAX_PIXELS / max(s.pw, s.ph))
  s.tw, s.th = max(1, floor(s.pw * k)), max(1, floor(s.ph * k))
  s.range = 8 + 6 * max(s.w, s.h) -- metres; beyond it nobody could read it
  place(s)
  if s.OnMouseClick or s.OnMouseRelease then
    s.ui = worldui.new('screen_' .. nextId, { w = s.pw, h = s.ph, attached = true, presence = false, own = true, reach = s.Reach or 6,
      follow = function(pose) pose:set(s.pose) return s.w end,
      click = function() screens.call(s, 'OnMouseClick') s.pressed = true end })
  end
  screens.list[#screens.list + 1] = s
  return s
end

local function forget(s)
  if s.tex then s.pass:release() s.tex:release() end
  s.tex, s.pass, s.drawnKey = nil, nil, nil
end

function screens.remove(s)
  for i, o in ipairs(screens.list) do if o == s then table.remove(screens.list, i) break end end
  s.gone = true
  forget(s)
  if s.ui then worldui.close(s.ui) worldui.screens[s.ui.name] = nil end
end

function screens.clear()
  for i = #screens.list, 1, -1 do screens.remove(screens.list[i]) end
end

-- a kind's function; one that fails says so once and is left alone from then on
function screens.call(s, name, ...)
  if s.broken or not s[name] then return end
  local ok, a = xpcall(s[name], debug.traceback, s, ...)
  if ok then return a end
  s.broken = tostring(a)
  con.print('screen ' .. s.kind .. ': ' .. s.broken)
end

net.Receive('screens', function()
  local list, why = shared.read(net.ReadString())
  if not list then con.print('the map\'s screens cannot be used: ' .. why) return end
  screens.clear()
  for _, s in ipairs(list) do screens.add(s.kind, s.at[1], s.at[2], s.at[3], s.yaw, s.pitch, s.data) end
end)
hook.Add('ClientDisconnected', 'screens', screens.clear)

---------------------------------------------------------------------------
-- which of them have a picture
---------------------------------------------------------------------------
local near = {}
hook.Add('Think', 'screens', function()
  local c = view and view.cam
  for i = #near, 1, -1 do near[i] = nil end
  if not c or cl.state ~= 'connected' then return end
  for _, s in ipairs(screens.list) do
    if s.GetPlace then place(s) end
    local dx, dy, dz = c[1] - s.x, c[2] - s.y, c[3] - s.z
    local d = sqrt(dx * dx + dy * dy + dz * dz)
    s.shown = (on:bool() or s.always) and d < s.range and dx * s.nx + dy * s.ny + dz * s.nz > 0 and bigmap.seen(s.pieces)
    s.distance = d
    if s.shown then near[#near + 1] = s end
  end
  if #near > most:int() then
    table.sort(near, function(a, b)
      if a.always ~= b.always then return a.always == true end
      return a.distance / a.w < b.distance / b.w
    end)
    for i = #near, most:int() + 1, -1 do
      if not near[i].always then near[i].shown = false near[i] = nil end
    end
  end
  for _, s in ipairs(screens.list) do
    if s.tex and not s.shown and s.distance > s.range * 1.3 then forget(s) end
    if s.ui then
      local open = s.shown and s.distance < (s.Reach or 6) + s.w
      if open and not s.ui.open then worldui.open(s.ui) elseif s.ui.open and not open then worldui.close(s.ui) end
      s.mx, s.my = s.ui.mx, s.ui.my
      s.targeted = s.mx ~= nil
      if s.pressed and not (input.down('+attack') or input.down('+use')) then
        s.pressed = nil
        screens.call(s, 'OnMouseRelease')
      end
    end
  end
end)

---------------------------------------------------------------------------
-- drawing
---------------------------------------------------------------------------
local function paint(s)
  if not s.tex then
    s.tex = lovr.graphics.newTexture(s.tw, s.th, { format = 'rgba8', mipmaps = true, usage = { 'render', 'sample', 'transfer' }, label = 'screen ' .. s.kind })
    s.pass = lovr.graphics.newPass({ s.tex, samples = 1, label = 'screen ' .. s.kind })
  end
  local p = s.pass
  p:reset()
  p:setClear(0, 0, 0, 0)
  gsurface.begin(p, s.pw, s.ph)
  screens.call(s, 'Draw3D2D', s.pw, s.ph)
  if s.broken then
    gsurface.begin(p, s.pw, s.ph)
    p:setColor(0.1, 0.1, 0.12)
    p:plane(s.pw / 2, s.ph / 2, 0, s.pw, s.ph)
    gsurface.globals.draw.SimpleText(s.kind .. ' does not work', 'Trebuchet24', s.pw / 2, s.ph / 2, { r = 255, g = 90, b = 80, a = 255 }, 1, 1)
  end
  if s.mx and view.vr and view.vr.enabled then -- the laser's spot; the crosshair needs none
    local k = s.pw * 0.006
    p:setMaterial()
    p:setColor(0, 0, 0, 0.8) p:circle(s.mx, s.my, 0, k * 1.5)
    p:setColor(1, 1, 1) p:circle(s.mx, s.my, 0, k)
  end
  return p
end

-- is any of it in front of the camera?
local function ahead(s, c)
  local d = quat.pack(c.qx, c.qy, c.qz, c.qw) * vec3(0, 0, -1)
  return (s.x - c[1]) * d.x + (s.y - c[2]) * d.y + (s.z - c[3]) * d.z > -(s.w + s.h) / 2
end

local function keyOf(s)
  local key
  if s.broken then key = 'broken'
  elseif s.Key then key = screens.call(s, 'Key')
  else key = floor(lovr.timer.getTime() * 30) end
  if s.mx and view.vr and view.vr.enabled then return tostring(key) .. floor(s.mx) .. ',' .. floor(s.my) end
  return key
end

-- does its picture have to be drawn (again)?
function screens.due(s)
  local key = keyOf(s)
  if key == s.drawnKey then return false end
  s.drawnKey = key
  return true
end

local sampler
-- Into the world, after its walls. restore: sets the lit shader again. clip: a mirror's plane, whose pass shows the
-- pictures there are and makes none
function screens.draw(pass, restore, clip)
  if #near == 0 then return end
  if not clip then
    local passes = {}
    for _, s in ipairs(near) do
      if ahead(s, view.cam) and screens.due(s) then passes[#passes + 1] = paint(s) end
    end
    if #passes > 0 then lovr.graphics.submit(passes) end
    screens.stats.drawn, screens.stats.shown = screens.stats.drawn + #passes, #near
  end
  sampler = sampler or lovr.graphics.newSampler({ filter = 'linear', wrap = 'clamp', anisotropy = 8 })
  local x, y, z = pass:getViewPose(1)
  pass:push('state')
  pass:setShader()
  pass:setBlendMode('alpha', 'premultiplied')
  pass:setFaceCull('none')
  pass:setSampler(sampler)
  for _, s in ipairs(near) do
    if s.tex and (x - s.x) * s.nx + (y - s.y) * s.ny + (z - s.z) * s.nz > 0
      and not (clip and s.x * clip[1] + s.y * clip[2] + s.z * clip[3] + clip[4] < 0) then
      -- it fades in rather than popping up
      local a = min(1, (s.range - s.distance) / (s.range * 0.15))
      pass:setColor(a, a, a, a)
      pass:setMaterial(s.tex)
      pass:plane(mat4(s.pose):scale(s.w, s.h, 1))
    end
  end
  pass:setMaterial()
  pass:setSampler('linear')
  pass:setColor(1, 1, 1)
  restore() -- before the pop: docs/agents-lua.md
  pass:pop('state')
end

return screens
