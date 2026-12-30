-- Physics gun: hold attack on a prop to grab it where you hit it, move it around, let go to drop it (it keeps
-- its momentum). While holding: hold reload and move the mouse to rotate it (the view stays still), mouse wheel
-- pushes it away / pulls it closer, attack2 freezes it in place. Reload on a frozen prop unfreezes it.
-- Aimed at a prop (or holding one), a small tag beside the gun shows who owns it (addons/propowner; red when
-- addons/propprotect keeps you from moving it: the server refuses the grab and unfreeze then). In VR the gun
-- has a blue laser with a dot where it hits, while it holds nothing.
-- Server side uses the shared carrying code in server/grab.lua (SV.grab). Model: "Ray Gun" by Quaternius (CC0).
local proto = require 'shared.proto'
local util = require 'shared.util'
local pm = require 'shared.pmove'

local MODEL = 'addons/physgun/assets/models/physgun.glb'
local LENGTH = 0.28 -- meters, muzzle to back
local RANGE = 4096 -- the server's grab.PHYSGUN_RANGE

local model, center, scale

local physgun = weapons.Register({
  name = 'physgun', print = 'Physics Gun', slot = 1, pos = 2, holdtype = 'pistol',
  muzzle = { 0, 0.03, -LENGTH / 2 - 0.02 },

  Draw = function(pass, m, pid, viewmodel)
    if model == nil then
      local ok, mdl = pcall(lovr.graphics.newModel, MODEL)
      model = ok and mdl or false
      if model then
        local minx, maxx, miny, maxy, minz, maxz = model:getBoundingBox()
        center = { (minx + maxx) / 2, (miny + maxy) / 2, (minz + maxz) / 2 }
        scale = LENGTH / math.max(maxx - minx, maxy - miny, maxz - minz)
      end
    end
    if model then
      pass:setColor(1.5, 1.5, 1.6) -- the model's materials are dark
      pass:draw(model, mat4(m):scale(scale):translate(-center[1], -center[2], -center[3]))
    else
      pass:setColor(0.3, 0.6, 0.9)
      pass:box(mat4(m):translate(0, 0.02, -0.1):scale(0.05, 0.06, 0.24))
    end
    if viewmodel and propowner then propowner.drawHud(pass, m, RANGE, 0.35, 0.75, 1, 'physgun') end
  end,

  ViewOffset = function(m, bx, by, recoil)
    m:translate(0.2 + bx, -0.2 + by, -0.46)
  end,
})

---------------------------------------------------------------------------
-- server
---------------------------------------------------------------------------
local function has(buttons, b) return bit.band(buttons, b) ~= 0 end

local function eyeOf(p) return pm.aimOrigin(p.state, p) end

-- the player whose chest sits under the holder's aim line, if any (physgun drags players)
local function playerUnderAim(p, range)
  local ox, oy, oz = eyeOf(p)
  local dx, dy, dz = util.viewDir(p.yaw or 0, p.pitch or 0)
  local best, bestT
  for _, o in pairs(SV.players) do
    if o ~= p and o.state and not o.state.dead and not o.physGrab then
      local tx, ty, tz = o.state.x, o.state.y + 0.9, o.state.z
      local t = (tx - ox) * dx + (ty - oy) * dy + (tz - oz) * dz
      if t > 0.5 and t < range then
        local ex, ey, ez = tx - ox, ty - oy, tz - oz
        local lat2 = ex * ex + ey * ey + ez * ez - t * t
        -- generous at distance: a walking body is ~0.6 m wide, and the crosshair wobbles more far away
        if lat2 < (0.6 + t * 0.04) ^ 2 and (not bestT or t < bestT) then best, bestT = o, t end
      end
    end
  end
  return best, bestT
end

-- let go of every player we drag (when the holder stops holding attack, dies or leaves)
local function dropPlayerGrab(holder)
  for _, o in pairs(SV.players) do
    if o.physGrab and o.physGrab.by == holder then o.physGrab = nil end
  end
end

physgun.OnCmd = function(p, cmd, dt, pressed, sv)
  local g = sv.grab
  local h = p.held
  if not has(cmd.buttons, proto.IN_ATTACK) then dropPlayerGrab(p) end
  if h and h.mode == 'physgun' then
    if not has(cmd.buttons, proto.IN_ATTACK) then return g.stop(p) end
    if has(pressed, proto.IN_ATTACK2) then return g.freeze(h.prop, true) end
    if has(cmd.buttons, proto.IN_RELOAD) and (cmd.mousex ~= 0 or cmd.mousey ~= 0) then
      g.rotate(p, cmd.mousex * g.ROTATE_SPEED, cmd.mousey * g.ROTATE_SPEED)
    end
    if cmd.wheel ~= 0 then
      h.dist = util.clamp(h.dist + cmd.wheel * math.max(0.25, h.dist * 0.1), 1, 500)
    end
  elseif has(pressed, proto.IN_ATTACK) then
    local pr, _, hx, hy, hz = g.trace(p, g.PHYSGUN_RANGE)
    if pr and not pr.heldBy then
      g.start(p, pr, 'physgun', { point = { hx, hy, hz } })
    elseif not pr then
      local victim, dist = playerUnderAim(p, g.PHYSGUN_RANGE)
      if victim then victim.physGrab = { by = p, dist = util.clamp(dist, 1.5, 20) } end
    end
  elseif has(pressed, proto.IN_RELOAD) then
    local pr, d = g.trace(p, g.PHYSGUN_RANGE)
    g.dbg(p, 'physgun reload: %s', pr and ('prop ' .. pr.id .. (pr.frozen and ' frozen' or '') .. string.format(' at %.1f m', d)) or 'no prop')
    -- CanPlayerUnfreeze(p, prop): false refuses (addons/propprotect: someone else's prop)
    if pr and pr.frozen and hook.Run('CanPlayerUnfreeze', p, pr) ~= false then g.freeze(pr, false) end
  end
end

-- dragged players follow the holder's aim at the holder's distance; their own movement is overridden
hook.Add('PlayerPostMove', 'physgun', function(p, cmd, dt)
  for _, o in pairs(SV.players) do
    local pg = o.physGrab
    if pg then
      local holder = pg.by
      if not holder:IsValid() or holder.state.dead or o.state.dead or holder.weapon ~= physgun.id then
        o.physGrab = nil
      else
        local ox, oy, oz = eyeOf(holder)
        local dx, dy, dz = util.viewDir(holder.yaw or 0, holder.pitch or 0)
        o.state.x = ox + dx * pg.dist
        o.state.y = oy + dy * pg.dist - 0.9 -- chest on the aim ray, feet hanging below it
        o.state.z = oz + dz * pg.dist
        o.state.vx, o.state.vy, o.state.vz = 0, 0, 0
      end
    end
  end
end)

if not CLIENT then return end

---------------------------------------------------------------------------
-- client
---------------------------------------------------------------------------
local cl = require 'client.game'
local input = require 'client.input'
local view = require 'client.view'
local ui = require 'client.ui'
local pm = require 'shared.pmove'

local function holding()
  return cl.held and cl.held.mode == 'physgun' and cl.weapon == physgun.id and input.down('+attack')
end

-- hold reload to rotate: the mouse turns the prop (cmd.mousex/y), not the view
hook.Add('InputMouseApply', 'physgun', function(dx, dy)
  if holding() and input.down('+reload') then return true end
end)

-- the wheel moves the prop instead of switching weapons
hook.Add('PlayerBindPress', 'physgun', function(bind)
  if holding() and (bind == 'invprev' or bind == 'invnext') then return true end
end)

-- curved beam from the gun to the grab point, bending toward where the holder looks
local function beam(pass, sx, sy, sz, yaw, pitch, ex, ey, ez, t)
  local dx, dy, dz = util.viewDir(yaw, pitch)
  local d = math.sqrt((ex - sx) ^ 2 + (ey - sy) ^ 2 + (ez - sz) ^ 2)
  local cx, cy, cz = sx + dx * d * 0.5, sy + dy * d * 0.5, sz + dz * d * 0.5
  local px, py, pz = sx, sy, sz
  local n = 20
  for i = 1, n do
    local u = i / n
    local a, b, c = (1 - u) ^ 2, 2 * (1 - u) * u, u * u
    local x, y, z = a * sx + b * cx + c * ex, a * sy + b * cy + c * ey, a * sz + b * cz + c * ez
    local pulse = 0.6 + 0.4 * math.sin(t * 12 - u * 10)
    pass:setColor(0.35 * pulse, 0.75 * pulse, 1, 0.9)
    pass:capsule(vec3(px, py, pz), vec3(x, y, z), 0.008 + 0.006 * pulse)
    px, py, pz = x, y, z
  end
  pass:setColor(0.6, 0.9, 1, 0.8)
  pass:sphere(ex, ey, ez, 0.03)
end

hook.Add('PostDrawOpaque', 'physgun', function(pass)
  local t = lovr.timer.getTime()
  pass:push('state')
  pass:setShader()
  for id, p in pairs(cl.players) do
    local isMe = id == cl.myId
    local mode = isMe and cl.held and cl.held.mode or p.heldMode
    local propId = mode == 'physgun' and (isMe and cl.held and cl.held.id or p.heldProp) or nil
    local weapon = isMe and cl.weapon or p.weapon
    local pr = propId and cl.props[propId]
    if pr and pr.rx and weapon == physgun.id and not (isMe and cl.dead) then
      local sx, sy, sz, yaw, pitch
      if isMe and not (con.vars.thirdperson and con.vars.thirdperson:bool()) then
        sx, sy, sz = view.muzzlePosition()
        yaw, pitch = input.yaw, input.pitch
      elseif p.rx then
        local _, _, _, y, pi = cl.playerState(p)
        if isMe then y, pi = input.yaw, input.pitch end
        yaw, pitch = y or 0, pi or 0
        local rx, rz = pm.right(yaw)
        local fx, fy, fz = util.viewDir(yaw, pitch)
        sx, sy, sz = p.rx + rx * 0.2 + fx * 0.4, p.ry + 1.35 + fy * 0.4, p.rz + rz * 0.2 + fz * 0.4
      end
      if sx then
        local ex, ey, ez = pr.rx, pr.ry, pr.rz
        if isMe and cl.held.ox and pr.rq then
          local o = pr.rq * vec3(cl.held.ox, cl.held.oy, cl.held.oz)
          ex, ey, ez = ex + o.x, ey + o.y, ez + o.z
        end
        beam(pass, sx, sy, sz, yaw, pitch, ex, ey, ez, t + id)
      end
    end
  end
  pass:pop('state')
end)

-- VR: a laser along the aim while the gun holds nothing (holding, the curved beam above shows instead), with a
-- pulsing dot where it hits, bigger on a prop it could grab (not when it ends on a menu panel in front of the prop).
-- Into the open it fades out after 40 m.
physgun.laserrange = RANGE
physgun.DrawLaser = function(pass, x, y, z, dx, dy, dz, len, hit, panel)
  if holding() then return true end
  local t = lovr.timer.getTime()
  local s = 0.12 -- start at the muzzle, not inside the hand
  if len <= s then return true end
  local far = hit and len or math.min(len, 40)
  local sx, sy, sz = x + dx * s, y + dy * s, z + dz * s
  local ex, ey, ez = x + dx * far, y + dy * far, z + dz * far
  pass:setColor(0.55, 0.85, 1, 0.9)
  pass:line(sx, sy, sz, ex, ey, ez)
  pass:setColor(0.35, 0.75, 1, 0.22)
  pass:capsule(vec3(sx, sy, sz), vec3(ex, ey, ez), 0.004)
  if hit then
    local onProp = not panel and propowner and propowner.aimed(RANGE)
    local pulse = 0.5 + 0.5 * math.sin(t * 8)
    pass:setColor(0.7, 0.92, 1, 1)
    pass:sphere(ex, ey, ez, onProp and 0.016 or 0.01)
    pass:setColor(0.35, 0.75, 1, 0.25 + 0.2 * pulse)
    pass:sphere(ex, ey, ez, (onProp and 0.035 or 0.02) + 0.01 * pulse)
  end
  return true
end

hook.Add('HUDPaint', 'physgun', function(pass, w, h)
  if cl.weapon ~= physgun.id or cl.dead then return end
  local text = holding() and 'R + mouse: rotate    wheel: distance    right click: freeze'
    or 'Hold left click on a prop or player to grab it    R: unfreeze'
  ui.text(pass, text, w / 2, h - 120, 16, 0.7, 0.9, 1, 0.8, 'center')
end)
