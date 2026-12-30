-- Draws the screens on a map from a file (shared/screens.lua) and lets one click them. A kind is a file in lua_screens/,
-- written like those of Garry's Mod's lua_screen with client/gsurface.lua to draw with:
--   ENT.Width, Height, Scale        size in inches, and inches per pixel
--   ENT:Draw3D2D(w, h)              draws it, w x h pixels
--   ENT:MousePos()                  where one points, or -1, -1; ENT:MouseInBox(x, y, w, h); self.targeted
--   ENT:OnMouseClick(), OnMouseRelease()   with either, one can point at it
-- and these, which are ours:
--   ENT:Key()          what the picture depends on: it is made again only when this changes. Without it, 30 times a second.
--   ENT:GetPlace()     x, y, z, yaw, pitch, for one that moves or belongs to something
--   ENT.Reach          metres from which one can point at it (default 6)
--   self.data          the texts from the map's list
-- A screen is drawn into the world as triangles, its text from the font's distance fields. That list of triangles exists only
-- while one is near and in front of the screen and the map says that it can be seen from here, and it is made anew only while it
-- is in view and Key has changed.
local cl = require 'client.game'
local net = require 'shared.net'
local input = require 'client.input'
local worldui = require 'client.worldui'
local bigmap = require 'client.bigmap'
local gsurface = require 'client.gsurface'
local shared = require 'shared.screens'

local screens = { list = {}, stats = { made = 0, shown = 0 } }
local view -- set by init (client/view.lua needs this module)

local on = con.var({ name = 'r_screens', default = 1, min = 0, max = 1, flags = { archive = true }, help = 'Draw the screens that hang on a map' })
local most = con.var({ name = 'r_screens_max', default = 12, min = 1, max = 64, flags = { archive = true },
  help = 'So many of the nearest screens are drawn at a time' })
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
  s.picture, s.madeKey = nil, nil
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
-- which of them are drawn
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
    if s.picture and not s.shown and s.distance > s.range * 1.3 then forget(s) end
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
local function make(s)
  gsurface.begin(s.pw, s.ph)
  screens.call(s, 'Draw3D2D', s.pw, s.ph)
  if s.broken then
    gsurface.begin(s.pw, s.ph)
    local G = gsurface.globals
    G.surface.SetDrawColor(25, 25, 30)
    G.surface.DrawRect(0, 0, s.pw, s.ph)
    G.draw.SimpleText(s.kind .. ' does not work', 'Trebuchet24', s.pw / 2, s.ph / 2, G.Color(255, 90, 80), 1, 1)
  end
  s.picture = gsurface.finish(s.picture)
  screens.stats.made = screens.stats.made + 1
end

-- is any of it in front of the camera?
local function ahead(s, c)
  local d = quat.pack(c.qx, c.qy, c.qz, c.qw) * vec3(0, 0, -1)
  return (s.x - c[1]) * d.x + (s.y - c[2]) * d.y + (s.z - c[3]) * d.z > -(s.w + s.h) / 2
end

-- does it have to be made (again)?
function screens.due(s)
  local key
  if s.broken then key = 'broken'
  elseif s.Key then key = screens.call(s, 'Key')
  else key = floor(lovr.timer.getTime() * 30) end
  if key == s.madeKey then return false end
  s.madeKey = key
  return true
end

local sampler
-- Into the world, after its walls. restore: sets the lit shader again. clip: a mirror's plane, whose pass shows what there
-- is and makes nothing
function screens.draw(pass, restore, clip)
  if #near == 0 then return end
  if not clip then
    if gsurface.moved() then for _, s in ipairs(screens.list) do s.madeKey = nil end end
    for _, s in ipairs(near) do
      s.ahead = ahead(s, view.cam)
      if s.ahead and screens.due(s) then make(s) end
    end
    -- a letter that was new to the font may have moved the others
    if gsurface.moved() then for _, s in ipairs(near) do if s.picture then make(s) end end end
    screens.stats.shown = #near
  end
  sampler = sampler or lovr.graphics.newSampler({ filter = 'linear', wrap = 'clamp', anisotropy = 8 })
  local x, y, z = pass:getViewPose(1)
  pass:push('state')
  pass:setBlendMode('alpha', 'alphamultiply')
  pass:setFaceCull('none')
  pass:setSampler(sampler)
  for _, s in ipairs(near) do
    if s.picture and (clip or s.ahead) and (x - s.x) * s.nx + (y - s.y) * s.ny + (z - s.z) * s.nz > 0
      and not (clip and s.x * clip[1] + s.y * clip[2] + s.z * clip[3] + clip[4] < 0) then
      -- it fades in rather than popping up
      gsurface.draw(pass, s.picture, s.pose, s.w, min(1, (s.range - s.distance) / (s.range * 0.15)))
      if s.mx and view.vr and view.vr.enabled and not clip then -- the laser's spot; the crosshair needs none
        local k = s.w / s.pw
        for i, r in ipairs({ 0.009, 0.006 }) do
          pass:setColor(i - 1, i - 1, i - 1, 0.9)
          pass:circle(mat4(s.pose):translate((s.mx - s.pw / 2) * k, (s.ph / 2 - s.my) * k, 0.001 * i):scale(r * s.w))
        end
      end
    end
  end
  pass:setSampler('linear')
  pass:setColor(1, 1, 1)
  restore() -- before the pop: docs/agents-lua.md
  pass:pop('state')
end

return screens
