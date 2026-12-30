-- Diegetic screens: a 2D UI (drawn with client/ui.lua in pixels, like the HUD) rendered into a texture and shown as a
-- panel in the world. The same code serves the desktop and VR:
--   desktop: the panel is placed in front of the camera when it opens, facing it and filling most of the view, and
--            stays there in the world; you look around to point at it with the crosshair (the mouse stays captured).
--   VR:      the panel is placed in front of your head when it opens and stays there; the right hand's laser points.
-- +attack (Mouse1 / right trigger) or +use (E / right grip) clicks; shooting and use are held back while the pointer is
-- on a panel. Inside a screen's draw, ui.mouse() gives the pointer in the screen's pixels.
--   local s = worldui.new('name', { w = 1400, h = 860, draw = function(pass, w, h) ... end,
--                                   click = function(x, y) ... end })
--   worldui.open(s) / worldui.close(s) / worldui.toggle(s) / worldui.closeAll()
-- A pinned screen (pinned = true, follow = function(pose) ... return width end) is moved by follow every frame (it sets
-- the pose matrix and returns the width in meters, or nil to hide it this frame), takes no clicks and stays open
-- through closeAll: the VR wrist chat. An attached screen (attached = true) is also moved by follow, but keeps its
-- clicks and survives closeAll and walk-away: the mediaplayer addon's control bar, hung under its prop.
-- Pinned screens are moved again right before they are drawn (head-locked ones would lag a frame behind otherwise).
-- reach = meters makes it a thing in the world: walls and props cover it, and it is pointed at only from within reach and not
-- through them. texture = function() return tex end shows that texture instead of calling draw (addons/web).
-- own = true: whoever made it draws it (client/screens.lua); only the pointing is done here.
-- headsetOnly = true draws a screen only in the VR headset's pass (not in photos, mirrors or the desktop window).
-- title = 'Settings' names the menu for others (addons/presence shows a blue panel with it in front of you and
-- where you point on it); presence = false keeps a screen private (the scoreboard, the VR keyboard). Pinned and
-- attached screens are never shown.
-- An unpinned screen closes itself when you walk farther than cl_menu_close_dist away from it (it is placed once
-- in the world where you opened it and stays there); pinned screens follow you instead.
local ui = require 'client.ui'
local input = require 'client.input'
local cl = require 'client.game'
local util = require 'shared.util'

local worldui = { screens = {}, hovered = nil }
local view -- set by worldui.init (client.view requires this module's users)

local DIST_DESKTOP, DIST_VR = 0.6, 0.9 -- meters in front of the eyes
local WIDTH_VR = 1.0                   -- a VR panel's width in meters
local FILL = 0.82                      -- a desktop panel covers this much of the view's width
local closeDist = con.var({ name = 'cl_menu_close_dist', default = 2, min = 0.5, max = 100,
  help = 'An open world menu (main menu, scoreboard, ...) closes itself when you are farther than this, meters' })

local function tooFar(s)
  local c = view.cam
  if not c then return false end
  local x, y, z = s.pose:getPosition()
  local dx, dy, dz = x - c[1], y - c[2], z - c[3]
  local d = closeDist:num()
  return dx * dx + dy * dy + dz * dz > d * d
end

function worldui.init(v) view = v end

function worldui.new(name, opts)
  local s = {
    name = name, w = opts.w or 1400, h = opts.h or 860, draw = opts.draw, click = opts.click,
    scroll = opts.scroll, -- function(pixels): the VR right stick's up/down while pointing at the panel
    onOpen = opts.onOpen, onClose = opts.onClose, open = false, pose = lovr.math.newMat4(), placed = false, width = WIDTH_VR,
    pinned = opts.pinned, attached = opts.attached, follow = opts.follow, headsetOnly = opts.headsetOnly,
    reach = opts.reach, texture = opts.texture, own = opts.own,
    title = opts.title, presence = opts.presence,
  }
  worldui.screens[name] = s
  return s
end

local function vrActive() return view and view.vr and view.vr.enabled end

function worldui.open(s, at)
  if s.open then return end
  s.open, s.placed = true, false
  -- open where another one was, at the same size per pixel
  if at and at.placed then s.pose:set(at.pose) s.width = at.width * s.w / at.w s.placed = true end
  if s.onOpen then s.onOpen() end
end

function worldui.close(s)
  if not s.open then return end
  s.open = false
  if s.onClose then s.onClose() end
end

function worldui.toggle(s) if s.open then worldui.close(s) else worldui.open(s) end end

function worldui.closeAll()
  local any = false
  for _, s in pairs(worldui.screens) do if s.open and not s.pinned and not s.attached then worldui.close(s) any = true end end
  return any
end

function worldui.anyOpen()
  for _, s in pairs(worldui.screens) do if s.open and not s.pinned and not s.attached then return true end end
  return false
end

-- where the panel goes, once when it opens: VR, in front of the head, upright, facing you; desktop, in front of the
-- camera, facing it square on, wide enough to fill most of the view
local function place(s)
  if s.follow then
    local w = s.follow(s.pose)
    s.placed = w ~= nil
    if w then s.width = w end
    return
  end
  local c = view.cam
  if not c then return end
  if s.placed then return end
  local cx, cy, cz, q = c[1], c[2], c[3], quat.pack(c.qx, c.qy, c.qz, c.qw)
  if vrActive() then
    local fx, fy, fz = util.viewDir(c.yaw, 0)
    s.pose:identity():translate(cx + fx * DIST_VR, cy - 0.15, cz + fz * DIST_VR):rotate(c.yaw, 0, 1, 0)
    s.width = WIDTH_VR
  else
    s.pose:identity():translate(cx, cy, cz):rotate(q):translate(0, 0, -DIST_DESKTOP)
    local hfov = 2 * math.atan(math.tan(c.vfov / 2) * c.aspect)
    local width = FILL * 2 * DIST_DESKTOP * math.tan(hfov / 2)
    -- keep it within the view's height too
    local maxW = 0.92 * 2 * DIST_DESKTOP * math.tan(c.vfov / 2) * s.w / s.h
    s.width = math.min(width, maxW)
  end
  s.placed = true
end

-- the pointer ray: VR, the right hand's laser; desktop, the crosshair
local function pointerRay()
  if vrActive() then
    local x, y, z = view.vr.aimPosition()
    if not x then return nil end
    local dx, dy, dz = util.viewDir(input.yaw, input.pitch)
    return x, y, z, dx, dy, dz
  end
  local c = view.cam
  if not c then return nil end
  local d = quat.pack(c.qx, c.qy, c.qz, c.qw) * vec3(0, 0, -1)
  return c[1], c[2], c[3], d.x, d.y, d.z
end

worldui.pointerRay = pointerRay

-- ray against a screen: pixel coordinates and distance, or nil
local function hit(s, ox, oy, oz, dx, dy, dz)
  local px, py, pz = s.pose:getPosition()
  local q = quat(s.pose:getOrientation())
  local n = q * vec3(0, 0, 1)
  local denom = dx * n.x + dy * n.y + dz * n.z
  if math.abs(denom) < 1e-6 then return nil end
  local t = ((px - ox) * n.x + (py - oy) * n.y + (pz - oz) * n.z) / denom
  if t < 0 then return nil end
  local l = q:conjugate() * vec3(ox + dx * t - px, oy + dy * t - py, oz + dz * t - pz)
  local height = s.width * s.h / s.w
  local u, v = l.x / s.width + 0.5, 0.5 - l.y / height
  if u < 0 or u > 1 or v < 0 or v > 1 then return nil end
  return u * s.w, v * s.h, t
end

-- every frame (lovr.update): place the panels, find what the pointer is on, click
local wasClick = false
function worldui.update(dt)
  if not view then return end
  worldui.hovered, worldui.hoverDistance = nil, nil
  for _, s in pairs(worldui.screens) do s.mx, s.my = nil, nil end
  local ox, oy, oz, dx, dy, dz = pointerRay()
  local best, bestT
  for _, s in pairs(worldui.screens) do
    if s.open then
      place(s)
      -- walk away from an open menu and it closes itself (pinned and attached screens follow you / stay)
      if not s.pinned and not s.attached and s.placed and tooFar(s) then worldui.close(s) end
    end
    if s.open and ox and s.placed and (s.attached or not s.pinned) then
      local x, y, t = hit(s, ox, oy, oz, dx, dy, dz)
      if x and s.reach and (t > s.reach or cl.world and
          cl.world:raycast(ox, oy, oz, ox + dx * t, oy + dy * t, oz + dz * t, 'world prop')) then x = nil end
      if x and (not bestT or t < bestT) then best, bestT = s, t s.mx, s.my = x, y end
      worldui.hoverDistance = bestT
    end
  end
  for _, s in pairs(worldui.screens) do if s ~= best then s.mx, s.my = nil, nil end end
  worldui.hovered = best
  cl.attackBlockers.worldui = best ~= nil or nil
  cl.useBlockers.worldui = best ~= nil or nil
  if best and best.scroll and vrActive() and math.abs(view.vr.stickY or 0) > 0.3 then
    best.scroll(-view.vr.stickY * (dt or 0) * 900)
  end
  local click = input.down('+attack') or input.down('+use')
  if click and not wasClick and best and best.click then best.click(best.mx, best.my) end
  wasClick = click
end

-- render the open screens' textures and draw the panels into the world pass (view.draw, after the opaque world)
function worldui.draw(pass)
  local passes = {}
  local headset = view.vr and view.vr.isHeadsetPass(pass)
  for _, s in pairs(worldui.screens) do
    s.shown = s.open and not s.own and not (s.headsetOnly and not headset)
    if s.shown and s.pinned then place(s) end
    s.shown = s.shown and s.placed
    if s.shown and not s.texture then
      if not s.tex then
        s.tex = lovr.graphics.newTexture(s.w, s.h, { format = 'rgba8', mipmaps = false, usage = { 'render', 'sample' },
          label = 'worldui ' .. s.name })
        s.pass = lovr.graphics.newPass({ s.tex, samples = 1, label = 'worldui ' .. s.name })
      end
      s.pass:reset()
      s.pass:setClear(0, 0, 0, 0)
      ui.begin(s.pass, s.w, s.h)
      ui.pointer = { s.mx or -1e6, s.my or -1e6 }
      local ok, err = pcall(s.draw, s.pass, s.w, s.h)
      if not ok then print('worldui ' .. s.name .. ': ' .. tostring(err)) end
      if s.mx then -- the pointer's spot
        ui.rect(s.pass, s.mx - 7, s.my - 1.5, 14, 3, 1, 1, 1, 0.95)
        ui.rect(s.pass, s.mx - 1.5, s.my - 7, 3, 14, 1, 1, 1, 0.95)
      end
      ui.pointer = nil
      passes[#passes + 1] = s.pass
    end
  end
  local any = #passes > 0
  if any then lovr.graphics.submit(passes) end
  for _, s in pairs(worldui.screens) do
    if s.shown and s.texture then s.tex = s.texture() any = true end
  end
  if not any then return end
  pass:push('state')
  pass:setShader()
  pass:setBlendMode('alpha', 'alphamultiply')
  pass:setDepthWrite(false)
  -- the panels hang right in front of you: nothing in the world covers them (the VR hands draw after, over them)
  pass:setDepthTest('none')
  pass:setFaceCull('none')
  pass:setColor(1, 1, 1)
  for _, s in pairs(worldui.screens) do
    if s.shown and s.tex then
      pass:setDepthTest(s.reach and 'gequal' or 'none')
      pass:setMaterial(s.tex)
      pass:plane(mat4(s.pose):scale(s.width, s.width * s.h / s.w, 1))
      if s.texture and s.mx then -- the pointer's spot (the others have it in their picture)
        local k = s.width / s.w
        pass:setMaterial()
        for i, r in ipairs({ 0.0045, 0.003 }) do
          pass:setColor(i - 1, i - 1, i - 1, 0.9)
          pass:circle(mat4(s.pose):translate((s.mx - s.w / 2) * k, (s.h / 2 - s.my) * k, 0.001 * i):scale(r * s.width))
        end
        pass:setColor(1, 1, 1)
      end
    end
  end
  pass:setMaterial()
  pass:setShader(view.lit) -- LÖVR's pop('state') keeps the current shader's uniforms (see view.draw)
  pass:pop('state')
end

return worldui
