-- 3D rendering: sky, level, trees, props, players, tracers, first-person viewmodels.
local con = require 'shared.convar'
local pm = require 'shared.pmove'
local util = require 'shared.util'
local weapons = require 'shared.weapons'
local level = require 'shared.level'
local vars = require 'shared.vars'
local sky = require 'client.sky'
local avatar = require 'client.avatar'
local vrhand = require 'client.vrhand'
local input = require 'client.input'
local cl = require 'client.game'
local sounds = require 'client.sounds'
local voice = require 'client.voice'
local footsteps = require 'client.footsteps'
local gait = require 'client.gait'
local shadows = require 'client.shadows'
local bigmap = require 'client.bigmap'
local screens = require 'client.screens'
local worldtext = require 'client.worldtext'
local corpses = require 'client.corpses'
local playercolor = require 'shared.playercolor'

local view = { models = {}, bob = 0, recoil = 0, punch = 0, flash = 0 }

local fov = con.var({ name = 'fov_desired', default = 90, min = 50, max = 120, flags = { archive = true }, help = 'Horizontal field of view, degrees' })
local bob = con.var({ name = 'cl_bob', default = 0, flags = { archive = true }, help = 'The view goes up and down with your steps (not in VR)' })
local thirdperson = con.var({ name = 'thirdperson', default = 0, help = 'Third person camera' })
local shadowSelf = con.var({ name = 'r_shadow_self', default = 1, help = 'In first person your own body still casts a shadow' })
local drawViewmodel = con.var({ name = 'r_drawviewmodel', default = 1, flags = { archive = true }, help = 'Draw first person weapon' })
local drawNames = con.var({ name = 'cl_drawnames', default = 1, flags = { archive = true }, help = 'Draw name tags' })
local r_fog = con.var({ name = 'r_fog', default = 1, help = 'Fog density multiplier' })
local showpos = con.var({ name = 'cl_showpos', default = 0, help = 'Show position/velocity' })
view.showpos = showpos

function view.init()
  view.lit = lovr.graphics.newShader('unlit', lovr.filesystem.read('shaders/lit.glsl'), { label = 'lit' })
  -- the lake surface (shaders/water.glsl); if it fails to compile the game runs without water
  local ok, water = pcall(lovr.graphics.newShader, 'unlit', lovr.filesystem.read('shaders/water.glsl'), { label = 'water' })
  view.water = ok and water or nil
  view.models.tree = lovr.graphics.newModel('assets/models/tree.glb')
  cl.events.levelLoaded = function(info)
    corpses.clear() -- death bodies belong to the old map
    bigmap.load(info) -- a map from a file has no models
    view.levelModel = info.def.model and lovr.graphics.newModel(info.def.model) or nil
    view.levelTransform = info.def.model and level.rootTransform(info.def)
    view.treeModel = lovr.graphics.newModel(info.def.trees and info.def.trees.model or 'assets/models/tree.glb')
    view.staticModels = {}
    for _, m in ipairs(info.models or {}) do
      view.staticModels[#view.staticModels + 1] = { model = lovr.graphics.newModel(m.path),
        transform = lovr.math.newMat4(m.x, m.y, m.z):rotate(m.yaw, 0, 1, 0):scale(m.scale):translate(m.offset[1], m.offset[2], m.offset[3]) }
    end
  end
  view.crateTexture = view.makeCrateTexture()
end

function view.makeCrateTexture()
  local img = lovr.data.newImage(64, 64)
  for y = 0, 63 do
    for x = 0, 63 do
      local edge = (x < 5 or y < 5 or x > 58 or y > 58 or math.abs(x - y) < 3) and 1 or 0
      local n = lovr.math.noise(x * 0.3, y * 0.05) * 0.15
      local r, g, b = 0.62 + n, 0.44 + n, 0.25 + n
      if edge == 1 then r, g, b = r * 0.6, g * 0.6, b * 0.6 end
      img:setPixel(x, y, r, g, b, 1)
    end
  end
  return lovr.graphics.newTexture(img)
end

---------------------------------------------------------------------------
-- camera
---------------------------------------------------------------------------
function view.eye()
  local x, y, z = cl.localPosition()
  -- crouching lowers the eye smoothly (prediction switches it in one tick)
  local targetEye = pm.eye(cl.pred)
  view.eyeHeight = view.eyeHeight or targetEye
  -- crouching in the air moves the feet up as much as the eye comes down (and standing up the reverse):
  -- shift the eased height by the same amount so the camera stays put
  local ducked = cl.pred and cl.pred.ducked or false
  if view.lastDucked ~= nil and ducked ~= view.lastDucked and cl.pred and not cl.pred.onground then
    local diff = pm.HEIGHT - pm.DUCK_HEIGHT
    view.eyeHeight = view.eyeHeight + (ducked and -diff or diff)
  end
  view.lastDucked = ducked
  local now = lovr.timer.getTime()
  local edt = math.min(now - (view.eyeTime or now), 0.1)
  view.eyeTime = now
  view.eyeHeight = view.eyeHeight + (targetEye - view.eyeHeight) * math.min(edt * 14, 1)
  if math.abs(targetEye - view.eyeHeight) > 1 then view.eyeHeight = targetEye end
  local eyeY = y + view.eyeHeight
  -- up and down with every step
  local p = cl.pred
  if bob:bool() and p and p.onground then
    local speed = math.sqrt(p.vx * p.vx + p.vz * p.vz)
    eyeY = eyeY + math.sin(view.bob * 2) * 0.025 * math.min(speed / 4.5, 1.5)
  end
  if cl.dead then eyeY = y + 0.3 end
  return x, eyeY, z
end

-- where aiming starts: the eye, or in VR the right hand
function view.aimOrigin()
  if view.vr then
    local x, y, z = view.vr.aimPosition()
    if x then return x, y, z end
  end
  return view.eye()
end

-- the camera, and the aim ray for addons (position, orientation looking down -Z). In VR it is the right hand: the
-- headset's own views are set in view.draw.
function view.camera()
  if view.vr and view.vr.enabled then
    local x, y, z = view.vr.aimPosition()
    if x then return x, y, z, quat(input.yaw, 0, 1, 0) * quat(input.pitch, 1, 0, 0) end
  end
  local x, y, z = view.eye()
  local yaw, pitch = input.yaw, input.pitch + view.punch
  local q = quat(yaw, 0, 1, 0) * quat(pitch, 1, 0, 0)
  if thirdperson:bool() or cl.dead then
    local dx, dy, dz = util.viewDir(yaw, pitch)
    local dist = 3
    if cl.world then
      local c, _, hx, hy, hz = cl.world:raycast(x, y, z, x - dx * dist, y - dy * dist, z - dz * dist, 'world prop')
      if c then dist = math.max(0.3, math.sqrt((hx - x) ^ 2 + (hy - y) ^ 2 + (hz - z) ^ 2) - 0.2) end
    end
    x, y, z = x - dx * dist, y - dy * dist, z - dz * dist
  end
  return x, y, z, q
end

---------------------------------------------------------------------------
-- effects
---------------------------------------------------------------------------
function view.addTracer(ox, oy, oz, tx, ty, tz, hit, mine)
  table.insert(cl.effects, { kind = 'tracer', t = 0, life = 0.12, ox = ox, oy = oy, oz = oz, tx = tx, ty = ty, tz = tz })
  if hit == 1 then view.addDecal(ox, oy, oz, tx, ty, tz)
  elseif hit == 3 then view.addDecal(ox, oy, oz, tx, ty, tz, 'tool') end -- the Tool Gun: a short-lived glowing mark
end

-- bullet holes: a dark spot on the surface a shot hit (style 'tool': a glowing ring that fades in a few seconds). On a prop it is stored in the prop's own frame
-- (from its client collider, which has the newest pose) and drawn on the prop's interpolated pose.
local r_decals = con.var({ name = 'r_decals', default = 128, min = 0, max = 1024, flags = { archive = true }, help = 'Max bullet hole decals (0 = off)' })
local DECAL_LIFE, DECAL_FADE = 40, 5
view.decals = {}

-- axis-angle that turns +Z (the way circles face) to the unit vector n
local function facing(nx, ny, nz)
  local ax, ay = -ny, nx -- (0, 0, 1) x n
  local len = math.sqrt(ax * ax + ay * ay)
  if len < 1e-6 then return nz > 0 and 0 or math.pi, 1, 0, 0 end
  return math.atan2(len, nz), ax / len, ay / len, 0
end

function view.addDecal(ox, oy, oz, tx, ty, tz, style)
  local max = r_decals:int()
  if max <= 0 or not cl.world then return end
  local dx, dy, dz = tx - ox, ty - oy, tz - oz
  local len = math.sqrt(dx * dx + dy * dy + dz * dz)
  if len < 1e-4 then return end
  dx, dy, dz = dx / len, dy / len, dz / len
  -- find the surface (and its normal) just around the server's hit point
  local sx, sy, sz = tx - dx * 0.25, ty - dy * 0.25, tz - dz * 0.25
  local ok, c, _, hx, hy, hz, nx, ny, nz = pcall(cl.world.raycast, cl.world, sx, sy, sz, tx + dx * 0.25, ty + dy * 0.25, tz + dz * 0.25, 'world prop')
  if not ok or not c then return end
  local nl = math.sqrt(nx * nx + ny * ny + nz * nz)
  if nl < 1e-6 then return end
  nx, ny, nz = nx / nl, ny / nl, nz / nl
  if nx * dx + ny * dy + nz * dz > 0 then nx, ny, nz = -nx, -ny, -nz end -- face the shooter
  local d = { t = 0, size = 0.028 + lovr.math.random() * 0.012, spin = lovr.math.random() * math.pi * 2,
    style = style, life = style == 'tool' and 2.5 or style == 'snow' and 6 or DECAL_LIFE,
    fade = style == 'tool' and 1.5 or style == 'snow' and 2 or DECAL_FADE }
  local pr = c:getUserData()
  if type(pr) == 'table' and pr.id and cl.props[pr.id] == pr then
    d.prop = pr
    hx, hy, hz = c:getLocalPoint(hx, hy, hz)
    nx, ny, nz = c:getLocalVector(nx, ny, nz)
  end
  d.x, d.y, d.z, d.nx, d.ny, d.nz = hx, hy, hz, nx, ny, nz
  d.angle, d.ax, d.ay, d.az = facing(nx, ny, nz)
  table.insert(view.decals, d)
  while #view.decals > max do table.remove(view.decals, 1) end
end

local function drawDecal(pass, d, a)
  local off = 0.004
  local x, y, z = d.x + d.nx * off, d.y + d.ny * off, d.z + d.nz * off
  local m = mat4(x, y, z):rotate(d.angle, d.ax, d.ay, d.az):rotate(d.spin, 0, 0, 1)
  if d.style == 'tool' then
    local grow = math.min(1, d.t / 0.2)
    pass:setColor(0.35, 0.8, 1, 0.35 * a)
    pass:circle(mat4(m):scale(0.03 + 0.05 * grow))
    pass:setColor(0.6, 0.95, 1, 0.95 * a)
    pass:circle(mat4(m):translate(0, 0, 0.0005):scale(0.012))
    pass:circle(mat4(m):translate(0, 0, 0.0005):scale(0.04 + 0.08 * grow), 'line')
    return
  end
  if d.style == 'snow' then
    -- a snowball's splat: a pale patch with a brighter centre, gone in a few seconds
    pass:setColor(0.88, 0.92, 1, 0.5 * a)
    pass:circle(mat4(m):scale(d.size * 2.4))
    pass:setColor(1, 1, 1, 0.9 * a)
    pass:circle(mat4(m):translate(0, 0, 0.0005):scale(d.size * 1.3))
    return
  end
  pass:setColor(0.05, 0.045, 0.04, 0.55 * a)
  pass:circle(mat4(m):scale(d.size * 1.8))
  pass:setColor(0.01, 0.01, 0.01, 0.95 * a)
  pass:circle(mat4(m):translate(0, 0, 0.0005):scale(d.size))
end

local function drawDecals(pass, dt)
  if #view.decals == 0 then return end
  pass:setShader()
  pass:setDepthWrite(false)
  for i = #view.decals, 1, -1 do
    local d = view.decals[i]
    d.t = d.t + dt
    local pr = d.prop
    if d.t > d.life or (pr and cl.props[pr.id] ~= pr) then
      table.remove(view.decals, i)
    else
      local a = math.min(1, (d.life - d.t) / d.fade)
      if pr then
        if pr.rx then
          pass:push()
          pass:translate(pr.rx, pr.ry, pr.rz)
          pass:rotate(pr.rq)
          drawDecal(pass, d, a)
          pass:pop()
        end
      else
        drawDecal(pass, d, a)
      end
    end
  end
  pass:setDepthWrite(true)
end

-- where the prop we carry should be drawn: the server's hold point for our predicted view (so it doesn't
-- trail behind when turning), plus the server's smoothed error (so it still shows stuck behind a wall)
function view.heldPose(dt)
  local h = cl.held
  if not h or not h.dist then return nil end
  local k = 1 - math.exp(-(dt or 0.016) * 12)
  h.ex, h.ey, h.ez = h.ex + (h.tex - h.ex) * k, h.ey + (h.tey - h.ey) * k, h.ez + (h.tez - h.ez) * k
  local x, y, z = view.aimOrigin()
  local dx, dy, dz = util.viewDir(input.yaw, input.pitch)
  local r = quat(input.yaw, 0, 1, 0) * quat(input.pitch, 1, 0, 0) * h.relQ -- server/grab.lua viewQ
  local o = r * vec3(h.ox, h.oy, h.oz)
  return x + dx * h.dist - o.x + h.ex, y + dy * h.dist - o.y + h.ey, z + dz * h.dist - o.z + h.ez, r
end

function view.muzzlePosition()
  local x, y, z, q = view.camera()
  local f = { util.viewDir(input.yaw, input.pitch) }
  if view.vr and view.vr.aimPosition() then return x + f[1] * 0.15, y + f[2] * 0.15, z + f[3] * 0.15 end
  local r = { pm.right(input.yaw) }
  return x + f[1] * 0.6 + r[1] * 0.18, y + f[2] * 0.6 - 0.12, z + f[3] * 0.6 + r[2] * 0.18
end

-- each shot a little higher or lower (the weapon's shootpitch range, e.g. { 0.95, 1.05 })
function view.shotPitch(w)
  local r = w.shootpitch
  if not r then return 1 end
  return r[1] + lovr.math.random() * (r[2] - r[1])
end

-- a shot's gunshot: a silenced shooter (silencer.states) plays the weapon's suppressed variant instead,
-- silencedshootdelay seconds after the trigger pull (x, y, z nil = in the listener's head)
local function playShotSound(w, silenced, x, y, z, volume)
  local snd, delay = w and w.shootsound, 0
  if silenced and w and w.silencedshootsound then
    snd, delay = w.silencedshootsound, w.silencedshootdelay or 0
  end
  if not snd then return sounds.play('shot', x, y, z, volume) end
  local pitch = view.shotPitch(w)
  if delay > 0 then
    timer.Simple(delay, function() sounds.playFile(snd, x, y, z, volume, pitch) end)
  else
    sounds.playFile(snd, x, y, z, volume, pitch)
  end
end

cl.events.shot = function(shooter, ox, oy, oz, tx, ty, tz, hit)
  local mine = shooter == cl.myId
  local p = cl.players[shooter]
  -- the shooter's avatar flinches with every shot (procedural kick, client/avatar.lua)
  if p and p.avatar then p.avatar.flinch = lovr.timer.getTime() end
  local w = weapons.byId[mine and cl.weapon or (p and p.weapon) or 0]
  local melee = w and w.melee and hit ~= 3
  if mine and not thirdperson:bool() then ox, oy, oz = view.muzzlePosition() end
  if not melee then view.addTracer(ox, oy, oz, tx, ty, tz, hit, mine) end
  -- hit 3: a tool beam (toolgun): its tool sound for everyone (the shooter hears it in their head)
  if hit == 3 and w and w.toolsound then
    if mine then sounds.playFile(w.toolsound, nil, nil, nil, 0.7, view.shotPitch(w))
    else sounds.playFile(w.toolsound, ox, oy, oz, 0.7, view.shotPitch(w)) end
  end
  -- someone else's melee swing (yours is played when you swing)
  if not mine and melee and w.swingsound then sounds.playFile(w.swingsound, ox, oy, oz, 0.7, view.shotPitch(w)) end
  if not mine and hit ~= 3 and not melee then -- no gunshot for tool beams
    playShotSound(w, silencer and silencer.states[shooter], ox, oy, oz, 0.8)
  end
  if hit == 2 and mine then sounds.play('hit') end
  -- the shooter's weapon may have impact sounds, played where the shot lands
  if hit == 1 or hit == 2 then
    local list = w and w.impactsounds
    if list and #list > 0 then sounds.playFile(list[lovr.math.random(#list)], tx, ty, tz, 0.7) end
  end
end

-- a chime where someone joined, another where someone left (OwlStorm / Ashe Kirk, CC0)
cl.events.playerJoined = function(id, x, y, z) sounds.playFile('assets/sounds/ui/ui_001.ogg', x, y + 1, z, 0.8) end
cl.events.playerLeft = function(id, x, y, z) sounds.playFile('assets/sounds/ui/ui_002.ogg', x, y + 1, z, 0.8) end

-- physics collision sounds: Jolt only reports a contact when at least one body is dynamic, and the
-- client's world is kinematic mirrors of the server's props, so the server listens for hard hits and
-- broadcasts them ('impact': f32 x, y, z + u8 sound index + u8 volume 0..255). Placeholders until
-- proper impact sounds are found (game/assets/sounds/impacts/credits.json).
local IMPACT_SOUNDS = {
  'assets/sounds/impacts/impactWood_light_000.ogg',
  'assets/sounds/impacts/impactWood_medium_001.ogg',
  'assets/sounds/impacts/impactMetal_light_002.ogg',
  'assets/sounds/impacts/impactGeneric_light_003.ogg',
}
net.Receive('impact', function()
  local x, y, z = net.ReadFloat(), net.ReadFloat(), net.ReadFloat()
  local idx, vol = net.ReadUInt(8), net.ReadUInt(8)
  local path = IMPACT_SOUNDS[idx + 1]
  if path then sounds.playFile(path, x, y, z, vol / 255) end
end)

-- the own reload starts locally on the key press (sound and lowering the gun) so it doesn't wait a round
-- trip; view.reloadStart/reloadLen drive the viewmodel animation
local function playReloadSound(w, own, id)
  if not w.reloadsound then return end
  timer.Simple(w.reloadsounddelay or 0, function()
    if own then
      if not cl.dead then sounds.playFile(w.reloadsound, nil, nil, nil, 0.8) end
      return
    end
    local p = cl.players[id]
    if not p or p.dead then return end
    local x, y, z = cl.playerState(p)
    if x then sounds.playFile(w.reloadsound, x, y + 1.2, z, 0.8) end
  end)
end

local function reloading()
  -- switching weapons cancels a reload (the server does the same)
  return view.reloadStart and view.reloadWeapon == cl.weapon and lovr.timer.getTime() < view.reloadStart + view.reloadLen
end

local function startOwnReload(w)
  view.reloadStart, view.reloadLen, view.reloadWeapon = lovr.timer.getTime(), w.reload or 1, w.id
  playReloadSound(w, true)
end

cl.events.reload = function(id, wid)
  local w = weapons.byId[wid]
  if not w then return end
  if id == cl.myId then
    -- already started on the key press; the server started one by itself (empty magazine)
    if not reloading() then startOwnReload(w) end
    return
  end
  playReloadSound(w, false, id)
end

cl.events.damage = function(victim, attacker, amount, health)
  if victim == cl.myId then view.flash = 1 sounds.play('hurt') end
  -- the one hit jerks too (same envelope as the shooter's kick, client/avatar.lua)
  local p = cl.players[victim]
  if p and p.avatar then p.avatar.flinch = lovr.timer.getTime() end
end

-- local fire prediction (effects only; damage is server authoritative)
local lastAttack = false
local lastReload = false
local lastShot = 0
local nextFire = 0
-- holding reload while carrying turns the prop: the mouse goes to it (cmd.mousex/y), the view stays still
hook.Add('InputMouseApply', 'carry', function()
  if cl.held and cl.held.mode == 'hands' and not cl.dead and input.down('+reload') then return true end
end)

local suppress = false -- this click throws a carried prop (same rule as the server)
cl.events.cmd = function(cmd)
  local w = weapons.byId[cl.weapon]
  local attack = bit.band(cmd.buttons, 1) ~= 0
  local now = lovr.timer.getTime()
  if not attack then suppress = false end
  if attack and not lastAttack and cl.held and cl.held.mode == 'hands' then suppress = true end
  local reload = bit.band(cmd.buttons, 64) ~= 0 -- IN_RELOAD
  local carrying = cl.held and cl.held.mode == 'hands' -- reload turns the carried prop instead
  if w and w.clip and reload and not lastReload and not carrying and not cl.dead and not cl.reloading and not reloading() then
    startOwnReload(w)
  end
  lastReload = reload
  -- same rule as the server: a new click, or holding an automatic weapon, or holding one with holddelay
  local canHold = w and (w.automatic or (w.holddelay and now >= lastShot + w.holddelay))
  if w and w.damage and attack and (not lastAttack or canHold) and not suppress and now >= nextFire and not cl.dead and not cl.reloading and not reloading() and (cl.clip or 1) > 0 then
    nextFire = now + w.delay
    lastShot = now
    view.recoil = 1
    if w.melee and w.swingsound then sounds.playFile(w.swingsound, nil, nil, nil, 0.7, view.shotPitch(w)) end
    if not w.melee then
      view.punch = view.punch + 0.025
      playShotSound(w, silencer and silencer.states[cl.myId], nil, nil, nil, 0.8)
    end
  end
  if w and w.name == 'camera' and attack and not lastAttack then view.takePhoto = true end
  lastAttack = attack
end

---------------------------------------------------------------------------
-- drawing
---------------------------------------------------------------------------
-- point lights for this frame: the level's, plus whatever SetupLights hooks add:
--   hook.Add('SetupLights', 'id', function(lights) lights[#lights + 1] = { x =, y =, z =, color = {r, g, b}, intensity =, range = } end)
local MAX_LIGHTS = 8
local lightPos, lightColor = {}, {}
for i = 1, MAX_LIGHTS do lightPos[i] = { 0, 0, 0, 1 } lightColor[i] = { 0, 0, 0, 0 } end
local frameLights = {}

local function gatherLights()
  for i = #frameLights, 1, -1 do frameLights[i] = nil end
  for _, l in ipairs(cl.level and cl.level.lights or {}) do frameLights[#frameLights + 1] = l end
  hook.Run('SetupLights', frameLights)
end

local NOCLIP = { 0, 0, 0, 1 }
local clipPlane = NOCLIP -- view.drawWorld sets a mirror's plane meanwhile

-- forMap: for the shaders of a map from a file, which has its own lamps' light in it
local function setLighting(pass, skyName, forMap)
  local L = sky.lighting(skyName)
  if not forMap then bigmap.air(L) end
  pass:send('clipPlane', clipPlane)
  local n = math.min(#frameLights, MAX_LIGHTS)
  while forMap and n > 0 and frameLights[n].inMap do n = n - 1 end -- they come last
  for i = 1, n do
    local l = frameLights[i]
    local p, c = lightPos[i], lightColor[i]
    p[1], p[2], p[3], p[4] = l.x, l.y, l.z, l.range or 20
    local k = l.intensity or 10
    c[1], c[2], c[3] = l.color[1] * k, l.color[2] * k, l.color[3] * k
  end
  pass:send('lightPos', lightPos)
  pass:send('lightColor', lightColor)
  pass:send('lightCount', n)
  local s = L.sun
  local len = math.sqrt(s[1] ^ 2 + s[2] ^ 2 + s[3] ^ 2)
  pass:send('sunDir', { s[1] / len, s[2] / len, s[3] / len, 0 })
  pass:send('sunColor', { L.sunColor[1], L.sunColor[2], L.sunColor[3], 1 })
  pass:send('skyAmbient', { L.skyAmb[1], L.skyAmb[2], L.skyAmb[3], 1 })
  pass:send('groundAmbient', { L.groundAmb[1], L.groundAmb[2], L.groundAmb[3], 1 })
  pass:send('fogColor', { L.fog[1], L.fog[2], L.fog[3], L.fog[4] * r_fog:num() })
  shadows.send(pass)
end

local function setLit(pass, skyName)
  pass:setShader(view.lit)
  setLighting(pass, skyName)
end

-- The lake surface: a thin cylinder at the water level, waves in the fragment shader
-- (shaders/water.glsl). Drawn after the world's opaque geometry so what is under the surface
-- (props, players, the lake bed) still shows through the alpha.
function view.drawWater(pass, skyName)
  local w = pm.water
  if not w or not view.water then return end
  local L = sky.lighting(skyName)
  pass:push('state')
  pass:setShader(view.water)
  pass:send('waterColor', { 0.10, 0.32, 0.44, 0.62 })
  pass:send('sunDir', { L.sun[1], L.sun[2], L.sun[3], 0 })
  pass:send('sunColor', { L.sunColor[1], L.sunColor[2], L.sunColor[3], 0 })
  pass:send('skyAmbient', { L.skyAmb[1], L.skyAmb[2], L.skyAmb[3], 0 })
  pass:send('groundAmbient', { L.groundAmb[1], L.groundAmb[2], L.groundAmb[3], 0 })
  pass:send('fogColor', { L.fog[1], L.fog[2], L.fog[3], L.fog[4] * r_fog:num() })
  pass:send('waveParams', { 3.0, 0.55, 0.5, 0.8 }) -- x = wavelength scale, y = time, z = steepness, w = glint
  pass:setColor(1, 1, 1, 1)
  pass:setBlendMode('alpha', 'alphamultiply')
  pass:setFaceCull('none') -- seen from above and below the surface
  pass:cylinder(w.cx, w.level, w.cz, w.radius, 0.02, math.pi / 2, 1, 0, 0)
  pass:pop('state')
end

-- Water drip: when a player surfaces from the lake, drops fall off their body for a few seconds.
-- Every observer computes this locally for every player they see (themselves included) - no wire
-- traffic: "in the water" means horizontally inside the water disc with the feet below the level,
-- and the true->false transition (surfacing) is what starts the dripping.
local DRIP_TIME = 3 -- seconds of dripping after surfacing
local DRIP_RATE = 14 -- drops per second per dripping player
local dripUntil = {} -- player id -> time the dripping stops
local dripAcc = {}   -- player id -> fractional drops owed
local wasUnder = {}  -- player id -> was in the water last Think
local dripParts = {} -- { x, y, z, vx, vy, vz, age, life }

hook.Add('Think', 'waterdrip', function()
  if not pm.water and #pm.pools == 0 then return end
  local now = lovr.timer.getTime()
  local dt = lovr.timer.getDelta()
  for id in pairs(cl.players) do
    local s = cl.players[id].snaps
    local st = s and #s > 0 and s[#s] or nil
    local under = false
    if st then
      under = pm.surface(st.x, st.y, st.z, 0) ~= nil
    end
    if wasUnder[id] and not under then dripUntil[id] = now + DRIP_TIME end
    wasUnder[id] = under
    local untilT = dripUntil[id]
    if untilT then
      if now > untilT then
        dripUntil[id], dripAcc[id] = nil, nil
      elseif st then
        dripAcc[id] = (dripAcc[id] or 0) + dt * DRIP_RATE
        while dripAcc[id] >= 1 and #dripParts < 400 do
          dripAcc[id] = dripAcc[id] - 1
          dripParts[#dripParts + 1] = {
            x = st.x + (lovr.math.random() - 0.5) * 0.4, y = st.y + 0.4 + lovr.math.random() * 1.2,
            z = st.z + (lovr.math.random() - 0.5) * 0.4,
            vx = (lovr.math.random() - 0.5) * 0.6, vy = -0.2 - lovr.math.random() * 0.4,
            vz = (lovr.math.random() - 0.5) * 0.6,
            age = 0, life = 0.5 + lovr.math.random() * 0.4,
          }
        end
      end
    end
  end
  for i = #dripParts, 1, -1 do
    local p = dripParts[i]
    p.age = p.age + dt
    if p.age > p.life then
      table.remove(dripParts, i)
    else
      p.vy = p.vy - 6 * dt
      p.x, p.y, p.z = p.x + p.vx * dt, p.y + p.vy * dt, p.z + p.vz * dt
    end
  end
end)

local function drawDrips(pass)
  if #dripParts == 0 then return end
  pass:setShader()
  for i = 1, #dripParts do
    local p = dripParts[i]
    local a = 1 - p.age / p.life
    pass:setColor(0.72, 0.84, 0.94, 0.8 * a)
    pass:sphere(mat4(p.x, p.y, p.z):scale(0.02 + 0.015 * a), 6, 4)
  end
end
hook.Add('PostDrawOpaque', 'waterdrip', drawDrips)
hook.Add('DrawReflectedEffects', 'waterdrip', drawDrips) -- in mirrors and the shiny probe too

-- what casts sun/moon shadows (client/shadows.lua): the level, trees, static models, lamp posts, props and
-- the players drawn this frame, at the poses view.draw just drew them with
local function drawCasters(pass)
  pass:setColor(1, 1, 1)
  if view.levelModel then pass:draw(view.levelModel, view.levelTransform) end
  if cl.level and view.treeModel then
    for _, t in ipairs(cl.level.trees) do pass:draw(view.treeModel, t[1], t[2], t[3], t[5], t[4], 0, 1, 0) end
  end
  for _, m in ipairs(view.staticModels or {}) do pass:draw(m.model, m.transform) end
  bigmap.drawCasters(pass)
  for _, l in ipairs(cl.level and cl.level.lights or {}) do
    if l.lamp then pass:cylinder(l.x, (l.ground + l.y) / 2, l.z, 0.06, l.y - l.ground, math.pi / 2, 1, 0, 0) end
  end
  for _, pr in pairs(cl.props) do
    if pr.rx and not pr.customDraw then
      if pr.model then view.drawPropModel(pass, pr.model, mat4(pr.rx, pr.ry, pr.rz, pr.rq))
      elseif pr.kind == 'ball' then pass:sphere(pr.rx, pr.ry, pr.rz, pr.size / 2, pr.rq)
      else pass:box(pr.rx, pr.ry, pr.rz, pr.size, pr.size, pr.size, pr.rq) end
    end
  end
  for _, p in pairs(cl.players) do
    if p.shadowDrawn and p.avatar then pass:draw(p.avatar.model, p.shadowM) end
  end
  hook.Run('DrawShadowCasters', pass) -- addons' own geometry (the weather station)
end

-- The world once more into another pass, at the poses view.draw drew it with this frame (call it from
-- PostDrawOpaque or later): sky, lamp posts, level, trees, models, props (DrawProp ones too), players (your own
-- body as well, see view.wantSelf) and DrawShadowCasters geometry, then the DrawReflectedEffects hook
-- (pass, clip: addons' particles, e.g. the bonfire's). Decals and other effects are left out.
-- clip = { nx, ny, nz, w }: drops what is on the far side of that plane (dot(p, n) + w < 0).
-- mirrored = true when the view matrix is a reflection (it flips which faces are the front).
function view.drawWorld(pass, clip, mirrored)
  local skyName = sky.current
  sky.draw(pass, skyName)
  clipPlane = clip or NOCLIP
  local back = 'back'
  -- a reflection turns triangles around: swap the winding (not the cull mode) so the shader's FrontFacing,
  -- and with it the lighting normals, stay right
  pass:setWinding(mirrored and 'clockwise' or 'counterclockwise')
  pass:setShader(view.lit)
  setLighting(pass, skyName)
  pass:setFaceCull(back)
  for _, l in ipairs(cl.level and cl.level.lights or {}) do
    if l.lamp then
      pass:setColor(0.12, 0.12, 0.13)
      pass:cylinder(l.x, (l.ground + l.y) / 2, l.z, 0.06, l.y - l.ground, math.pi / 2, 1, 0, 0)
      pass:setShader()
      pass:setColor(l.color[1], l.color[2], l.color[3])
      pass:sphere(l.x, l.y + 0.12, l.z, 0.16)
      pass:setShader(view.lit)
      setLighting(pass, skyName)
    end
  end
  pass:setColor(1, 1, 1)
  if view.levelModel then pass:draw(view.levelModel, view.levelTransform) end
  bigmap.draw(pass, function() setLighting(pass, skyName, true) end, function() setLit(pass, skyName) end, mirrored)
  bigmap.drawPlain(pass)
  screens.draw(pass, function() setLit(pass, skyName) end, clipPlane)
  pass:setFaceCull('none')
  if cl.level and view.treeModel then
    for _, t in ipairs(cl.level.trees) do pass:draw(view.treeModel, t[1], t[2], t[3], t[5], t[4], 0, 1, 0) end
  end
  for _, m in ipairs(view.staticModels or {}) do pass:draw(m.model, m.transform) end
  pass:setFaceCull(back)
  for _, pr in pairs(cl.props) do
    local x, y, z, pq = pr.rx, pr.ry, pr.rz, pr.rq
    if x and pr.customDraw then
      if not pr.noReflect then
        pass:push('state')
        hook.Run('DrawProp', pass, pr, x, y, z, pq)
        pass:setShader(view.lit) -- see view.draw: pop('state') keeps the other shader's uniform buffer
        pass:pop('state')
        setLighting(pass, skyName)
      end
    elseif x then
      if pr.model then
        if pr.frozen then pass:setColor(0.7, 0.85, 1.2) else pass:setColor(1, 1, 1) end
        view.drawPropModel(pass, pr.model, mat4(x, y, z, pq))
      elseif pr.kind == 'ball' then
        -- addons may repaint the spawn-list balls (the snowball's white ones): PropBallColor -> r, g, b
        local cr, cg, cb = hook.Run('PropBallColor', pr)
        pass:setColor(cr or 0.85, cg or 0.25, cb or 0.2)
        pass:sphere(x, y, z, pr.size / 2, pq)
      else
        if pr.frozen then pass:setColor(0.7, 0.85, 1.2) else pass:setColor(1, 1, 1) end
        pass:setMaterial(view.crateTexture)
        pass:box(x, y, z, pr.size, pr.size, pr.size, pq)
        pass:setMaterial()
      end
    end
  end
  pass:setColor(1, 1, 1)
  for _, p in pairs(cl.players) do
    if p.shadowDrawn and p.avatar then pass:draw(p.avatar.model, p.shadowM) end
  end
  if ents then ents.draw(pass) end
  view.drawWater(pass, skyName)
  bigmap.drawGlass(pass, function() setLighting(pass, skyName, true) end, function() setLit(pass, skyName) end, mirrored)
  hook.Run('DrawShadowCasters', pass)
  clipPlane = NOCLIP
  -- transparent effects last; they draw with their own shaders, so they skip what is behind the clip plane themselves
  hook.Run('DrawReflectedEffects', pass, clip)
end

-- viewmodel: true for your own gun as you see it (first-person viewmodel, or in your VR hand), so weapons can add
-- a diegetic HUD beside it (addons/propowner)
-- cl_playercolor tints the default avatar only (other models keep their own colours), part of the way, so its
-- texture still shows; the caller sets the colour back to white after the draw. An unknown cl_playermodel falls back
-- to the default model, so this looks at the loaded model, not the name the player asked for.
local function avatarTint(pass, p)
  if not p.avatar or p.avatar.e ~= avatar.get(avatar.default) then return end
  local r, g, b = cl.playerColor(p)
  pass:setColor(0.4 + 0.6 * r, 0.4 + 0.6 * g, 0.4 + 0.6 * b)
end

local function drawHeldWeapon(pass, weaponId, m, pid, viewmodel)
  local w = weapons.byId[weaponId]
  if not w then return end
  -- hook PreDrawWeapon(pid, viewmodel): return true to hide a player's weapon (they hold a pen instead: addons/pen)
  if hook.Run('PreDrawWeapon', pid, viewmodel) == true then return end
  if w.Draw then w.Draw(pass, m, pid, viewmodel) end
end

-- VR: both hands (small spheres), the gun in the right one and a laser where it points. A weapon can draw its own
-- laser: laserrange (meters, default 6) and DrawLaser(pass, x, y, z, dx, dy, dz, len, hit, panel) returning true (the
-- physics gun's beam); panel is true when the laser ends on a menu panel (worldui) rather than the world
local function drawVRHands(pass)
  local vr = view.vr
  pass:setColor(0.9, 0.75, 0.6)
  -- balls for hands unless your avatar's own hands were drawn
  local balls = not view.vrBodyDrawn
  view.vrBodyDrawn = false
  local left = vr.handMatrix('hand/left')
  if left and balls then pass:sphere(mat4(left):scale(0.035)) end
  local right = vr.handMatrix('hand/right')
  if not right then return end
  if balls then pass:sphere(mat4(right):scale(0.035)) end
  local w = weapons.byId[cl.weapon]
  if not cl.dead and w and w.name ~= 'hands' and not w.noviewmodel then
    pass:setColor(1, 1, 1)
    local t = vrhand.WEAPON -- the handle in the fist; the laser still starts at the aim pose
    drawHeldWeapon(pass, cl.weapon, mat4(right):translate(t[1], t[2], t[3]), cl.myId, true)
  end
  if cl.dead then return end
  -- hook PreDrawLaser(device): return true for no laser from that hand (it holds a pen: addons/pen)
  if hook.Run('PreDrawLaser', 'hand/right') == true then return end
  -- laser: to whatever it hits (or 6 m, or the weapon's laserrange)
  local x, y, z = right:getPosition()
  local dx, dy, dz = util.viewDir(input.yaw, input.pitch)
  local len = w and w.laserrange or 6
  local hit, panel = false, false
  if cl.world then
    local c, _, hx, hy, hz = cl.world:raycast(x, y, z, x + dx * len, y + dy * len, z + dz * len, 'world prop ghost')
    if c then len, hit = math.sqrt((hx - x) ^ 2 + (hy - y) ^ 2 + (hz - z) ^ 2), true end
  end
  -- ends on a menu panel
  if view.worldui.hoverDistance and view.worldui.hoverDistance < len then
    len, hit, panel = view.worldui.hoverDistance, true, true
  end
  pass:setShader()
  if not (w and w.DrawLaser and w.DrawLaser(pass, x, y, z, dx, dy, dz, len, hit, panel)) then
    pass:setColor(1, 0.25, 0.2, 0.8)
    pass:line(x, y, z, x + dx * len, y + dy * len, z + dz * len)
    pass:sphere(x + dx * len, y + dy * len, z + dz * len, 0.012)
  end
  pass:setShader(view.lit)
end

local function drawViewmodelFor(pass, cx, cy, cz, q, dt)
  if view.vr and view.vr.enabled then
    pass:setDepthTest('gequal')
    drawVRHands(pass)
    return
  end
  if not drawViewmodel:bool() or thirdperson:bool() or cl.dead then return end
  local w = weapons.byId[cl.weapon]
  if not w or w.name == 'hands' or w.noviewmodel then return end
  local p = cl.pred
  local speed = p and math.sqrt(p.vx ^ 2 + p.vz ^ 2) or 0
  local bx = math.sin(view.bob) * 0.012 * math.min(speed / 4.5, 1.5)
  local by = math.abs(math.cos(view.bob)) * 0.01 * math.min(speed / 4.5, 1.5)
  local m = mat4(cx, cy, cz):rotate(q)
  -- reloading: swing the gun down out of view, hold it there, bring it back up at the end
  if reloading() and view.reloadLen > 0 then
    local t = (lovr.timer.getTime() - view.reloadStart) / view.reloadLen
    local d = math.min(1, t / 0.2, (1 - t) / 0.2)
    d = d * d * (3 - 2 * d)
    m:translate(0, -0.12 * d, 0):rotate(-1.1 * d, 1, 0, 0)
  end
  if w.ViewOffset then w.ViewOffset(m, bx, by, view.recoil, view)
  else m:translate(0.16 + bx, -0.15 + by, -0.3) end
  -- ordinary depth testing: the gun may poke into walls, and its own parts hide each other properly
  pass:setDepthTest('gequal')
  drawHeldWeapon(pass, cl.weapon, m, cl.myId, true)
  -- muzzle flash (a silenced gun keeps the flash inside the silencer, so hide it)
  if w.muzzle and view.recoil > 0.7 and not (silencer and silencer.IsOn and silencer.IsOn(cl.myId)) then
    pass:setShader()
    pass:setColor(1, 0.8, 0.4, 0.9)
    pass:sphere(mat4(m):translate(w.muzzle[1], w.muzzle[2], w.muzzle[3]):scale(0.04))
    pass:setShader(view.lit)
  end
end

view.cameraZoom = 1

-- a model prop (shared/props.lua) at the pose m: its bounding box middle sits at the collider position
view.propModels = {}
function view.drawPropModel(pass, model, m)
  local mdl = view.propModels[model.path]
  if mdl == nil then
    local ok, loaded = pcall(lovr.graphics.newModel, model.path)
    mdl = ok and loaded or false
    view.propModels[model.path] = mdl
  end
  if not mdl then return end
  local c = model.center
  pass:draw(mdl, m:scale(model.scale):translate(-c[1], -c[2], -c[3]))
end

function view.draw(pass, dt)
  local w, h = pass:getDimensions()
  local skyName = sky.name(vars.sky.value)
  sky.current = skyName

  view.bob = view.bob + dt * (cl.pred and math.sqrt(cl.pred.vx ^ 2 + cl.pred.vz ^ 2) * 1.9 or 0)
  view.recoil = math.max(0, view.recoil - dt * 6)
  view.punch = view.punch * math.exp(-dt * 10)
  view.flash = math.max(0, view.flash - dt * 2)

  local cx, cy, cz, q = view.camera()
  local vfov, camYaw = 1, input.yaw
  if view.headCamera and view.vr and view.vr.enabled then
    -- a VR screenshot (client/main.lua): from the head, like the headset sees it; view.camera() is the right hand,
    -- whose own arm would fill the picture
    local x, y, z, qx, qy, qz, qw = view.vr.worldPose('head')
    if x then cx, cy, cz, q = x, y, z, quat.pack(qx, qy, qz, qw) end
    camYaw = view.vr.turn + view.vr.headYaw
  end
  if view.vr and view.vr.isHeadsetPass(pass) then
    -- VR: the headset's own views and projections, moved to where the player stands
    cx, cy, cz, q = view.vr.setViews(pass)
    camYaw = view.vr.turn + view.vr.headYaw
  else
    local hfov = fov:num() * math.pi / 180 * view.cameraZoom
    vfov = 2 * math.atan(math.tan(hfov / 2) * h / w)
    pass:setViewPose(1, cx, cy, cz, q)
    pass:setProjection(1, 'perspective', vfov, w / h, 0.05, 0)
  end
  -- the camera this frame (world UI panels go in front of it); plain numbers, temp vectors don't last the frame
  local qx, qy, qz, qw = q:unpack()
  view.cam = { cx, cy, cz, qx = qx, qy = qy, qz = qz, qw = qw, yaw = camYaw, vfov = vfov, aspect = w / h }
  if lovr.audio then lovr.audio.setPose(cx, cy, cz, q) end

  -- underwater? (the lake): the screen gets a blue tint while the camera is below the surface,
  -- denser the deeper it is (the tint is drawn after the opaque world, see below)
  view.underwater = false
  view.underwaterAlpha = 0
  local top = pm.surface(cx, cy, cz, 0)
  if top and cy < top then
    view.underwater = true
    view.underwaterAlpha = math.min(0.55, (top - cy) * 0.6)
  end

  sky.draw(pass, skyName)

  shadows.update(cx, cy, cz, input.yaw, sky.lighting(skyName).sun)
  bigmap.follow(cx, cy, cz, dt, sky.lighting(skyName))
  gatherLights()
  pass:setShader(view.lit)
  setLighting(pass, skyName)
  pass:setFaceCull('back')

  hook.Run('PreDrawOpaque', pass)
  -- a PreDrawOpaque hook may leave the pass shaderless (fireflies ends its compute step with a bare
  -- setShader()); put the lit shader and its constants back so everything below draws lit
  pass:setShader(view.lit)
  setLighting(pass, skyName)
  -- lamp posts for level lights
  for _, l in ipairs(cl.level and cl.level.lights or {}) do
    if l.lamp then
      pass:setColor(0.12, 0.12, 0.13)
      pass:cylinder(l.x, (l.ground + l.y) / 2, l.z, 0.06, l.y - l.ground, math.pi / 2, 1, 0, 0)
      pass:setShader()
      pass:setColor(l.color[1], l.color[2], l.color[3])
      pass:sphere(l.x, l.y + 0.12, l.z, 0.16)
      pass:setShader(view.lit)
      setLighting(pass, skyName) -- switching shaders drops the constants
    end
  end
  pass:setColor(1, 1, 1)
  -- level
  if view.levelModel then
    pass:setColor(1, 1, 1)
    pass:draw(view.levelModel, view.levelTransform)
  end
  bigmap.draw(pass, function() setLighting(pass, skyName, true) end, function() setLit(pass, skyName) end)
  bigmap.drawPlain(pass)
  screens.draw(pass, function() setLit(pass, skyName) end)
  if cl.level and view.treeModel then
    pass:setFaceCull('none')
    for _, t in ipairs(cl.level.trees) do
      pass:draw(view.treeModel, t[1], t[2], t[3], t[5], t[4], 0, 1, 0)
    end
    pass:setFaceCull('back')
  end
  if view.staticModels then
    pass:setColor(1, 1, 1)
    pass:setFaceCull('none')
    for _, m in ipairs(view.staticModels) do pass:draw(m.model, m.transform) end
    pass:setFaceCull('back')
  end

  -- props
  for _, pr in pairs(cl.props) do
    local x, y, z, pq
    if cl.held and cl.held.id == pr.id and not cl.dead then x, y, z, pq = view.heldPose(dt) end
    if not x then x, y, z, pq = cl.propPose(pr) end
    pr.rx, pr.ry, pr.rz, pr.rq = x, y, z, pq -- drawn pose, for addons (physics gun beam)
    if x and pr.customDraw then
      -- an addon draws this prop itself (text screens): hook DrawProp(pass, pr, x, y, z, q)
      pass:push('state')
      hook.Run('DrawProp', pass, pr, x, y, z, pq)
      -- LÖVR's pop('state') brings the old shader back but keeps the newer shader's uniform buffer, so sends
      -- for the lit shader would then write past its end: switch back to the lit shader before popping
      pass:setShader(view.lit)
      pass:pop('state')
      setLighting(pass, skyName) -- the hook may switch shaders, which drops the lit shader's constants
    elseif x then
      if pr.model then
        if pr.frozen then pass:setColor(0.7, 0.85, 1.2) else pass:setColor(1, 1, 1) end
        view.drawPropModel(pass, pr.model, mat4(x, y, z, pq))
      elseif pr.kind == 'ball' then
        -- addons may repaint the spawn-list balls (the snowball's white ones): PropBallColor -> r, g, b
        local cr, cg, cb = hook.Run('PropBallColor', pr)
        pass:setColor(cr or 0.85, cg or 0.25, cb or 0.2)
        pass:sphere(x, y, z, pr.size / 2, pq)
      else
        if pr.frozen then pass:setColor(0.7, 0.85, 1.2) else pass:setColor(1, 1, 1) end
        pass:setMaterial(view.crateTexture)
        pass:box(x, y, z, pr.size, pr.size, pr.size, pq)
        pass:setMaterial()
      end
    end
  end

  -- players
  local labels = {}
  for id, p in pairs(cl.players) do
    local isMe = id == cl.myId
    local x, y, z, yaw, pitch, snap
    if isMe then
      x, y, z = cl.localPosition()
      yaw, pitch = input.yaw, input.pitch
      snap = p.snaps[#p.snaps]
    else
      x, y, z, yaw, pitch, snap = cl.playerState(p)
    end
    if x then
      p.rx, p.ry, p.rz = x, y, z
      local wasDrawn = p.shadowDrawn -- in the last frame: p.shadowM and the pose are of then
      p.shadowDrawn = false
      local visible = not isMe or thirdperson:bool() or cl.dead
      if not p.avatar then p.avatar = avatar.new(p.model) end
      local speed, onground = 0, true
      if isMe and cl.pred then
        speed = math.sqrt(cl.pred.vx ^ 2 + cl.pred.vz ^ 2)
        onground = cl.pred.onground
      elseif snap then
        speed = math.sqrt(snap.vx ^ 2 + snap.vz ^ 2)
        onground = bit.band(snap.flags, 1) ~= 0
      end
      local wdef = weapons.byId[isMe and cl.weapon or (p.weapon or 1)]
      local dead = isMe and cl.dead or p.dead
      -- track deaths client-side so the body lingers as a corpse after respawn (client/corpses)
      corpses.note(id, dead, x, y, z, yaw, p.model, p.avatar, wasDrawn and p.shadowM or nil, dt)
      -- VR players: the head and hands pose the avatar, and the body turns toward where the head looks
      local pose
      if isMe then pose = view.vr and view.vr.enabled and view.vr.bodyPose(x, y, z) or nil
      else pose = snap and snap.pose end
      local bodyYaw = yaw
      if pose then
        local f = quat.pack(pose[4], pose[5], pose[6], pose[7]) * vec3(0, 0, -1)
        local hy = math.atan2(-f.x, -f.z)
        p.bodyYaw = p.bodyYaw and util.lerpAngle(p.bodyYaw, hy, math.min(1, dt * 5)) or hy
        bodyYaw = p.bodyYaw
        if p.avatar then avatar.fitHeight(p.avatar, pose, dt) end
      end
      local ducked = (isMe and cl.pred and cl.pred.ducked) or (not isMe and p.ducked)
      p.gait = p.gait or gait.new()
      local foot = gait.update(p.gait, dt, speed, onground, ducked)
      do
        -- standing on a physics prop sounds like stone, otherwise the level's surface
        local surface = cl.level and cl.level.def and cl.level.def.surface or 'sand'
        local gc = isMe and cl.pred and cl.pred.groundCollider
        if gc and not gc:isDestroyed() and gc:getTag() == 'prop' then surface = 'stone' end
        local noclip = isMe and cl.pred and cl.pred.noclip
        footsteps.update(id, dt, x, y, z, speed, onground, isMe, surface, dead or noclip, foot)
      end
      -- first person: your body isn't drawn, but it still casts its shadow
      local shadowOnly = not visible and isMe and (shadowSelf:bool() or view.wantSelf) and p.avatar ~= nil
      if (visible or shadowOnly) and p.avatar then
        -- acts (addons/acts) show while standing still
        p.avatar.act = (p.act and not p.act.done and not dead and speed < 0.5) and p.act or nil
        avatar.animate(p.avatar, dt, speed, onground, pitch, wdef and wdef.holdtype, ducked, pose ~= nil and not dead, p.gait)
        local talk = isMe and (voice.transmitting and voice.level or 0) or voice.speakerLevel(id)
        avatar.face(p.avatar, dt, talk, dead)
        local base
        if shadowOnly and pose and not dead then
          -- VR, first person: the whole body for the shadow and mirrors, and in the headset the same body without
          -- its head (a second copy of the model: one model draws with one pose per frame)
          local m = avatar.poseVR(p.avatar, avatar.matrix(p.avatar, x, y, z, bodyYaw), pose, x, y, z, bodyYaw, isMe)
          p.shadowM = p.shadowM or mat4()
          p.shadowM:set(m)
          p.shadowDrawn = true
          if not p.fpAvatar then p.fpAvatar = avatar.new(p.model) end
          local fp = p.fpAvatar
          fp.size = p.avatar.size
          avatar.animate(fp, dt, speed, onground, pitch, nil, ducked, true, p.gait)
          local fm = avatar.poseVR(fp, avatar.matrix(fp, x, y, z, bodyYaw), pose, x, y, z, bodyYaw, isMe)
          avatar.hideHead(fp)
          avatarTint(pass, p)
          pass:draw(fp.model, fm)
          pass:setColor(1, 1, 1)
          view.vrBodyDrawn = fp.e.rig.rHand ~= nil
        elseif shadowOnly then
          local e = p.avatar.e
          p.shadowM = p.shadowM or mat4()
          p.shadowM:identity():translate(x, y + (e.footOffset or 0), z):rotate(yaw + (e.forward == 1 and math.pi or 0), 0, 1, 0):scale(e.scale)
          p.shadowDrawn = true
        elseif dead then
          -- lying down. With corpses on (the default) client/corpses draws and lingers this body
          -- instead; here we only draw it ourselves when corpses are disabled (cl_corpse_time 0).
          if not corpses.enabled() then
            base = mat4(x, y + 0.15, z):rotate(yaw, 0, 1, 0):rotate(-math.pi / 2, 1, 0, 0):translate(0, -0.9, 0)
            local m = mat4(base):rotate(p.avatar.e.forward == 1 and math.pi or 0, 0, 1, 0):scale(p.avatar.e.scale)
            avatarTint(pass, p)
            pass:draw(p.avatar.model, m)
            pass:setColor(1, 1, 1)
            p.shadowM = p.shadowM or mat4()
            p.shadowM:set(m)
            p.shadowDrawn = true
          end
        else
          if pose then
            base = avatar.poseVR(p.avatar, avatar.matrix(p.avatar, x, y, z, bodyYaw), pose, x, y, z, bodyYaw,
              isMe)
            avatarTint(pass, p)
            pass:draw(p.avatar.model, base)
            pass:setColor(1, 1, 1)
          else
            avatarTint(pass, p)
            base = avatar.draw(pass, p.avatar, x, y, z, yaw)
            pass:setColor(1, 1, 1)
          end
          p.shadowM = p.shadowM or mat4()
          p.shadowM:set(base)
          p.shadowDrawn = true
          local hand = avatar.handPose(p.avatar, base)
          if pose and not dead and wdef and wdef.name ~= 'hands' then
            -- VR: on the right controller's aim pose, as its owner sees it (drawVRHands). The networked pose is the
            -- grip (its -Z runs up the handle): turn it into the aim like an Index's (client/vrhand.lua)
            local qx, qy, qz, qw = pose[18], pose[19], pose[20], pose[21]
            local n = math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw)
            if n < 1e-6 then qx, qy, qz, qw, n = 0, 0, 0, 1, 1 end
            local q = vrhand.aimFromGrip(quat.pack(qx / n, qy / n, qz / n, qw / n))
            local o = q * vec3(vrhand.AIM[1], vrhand.AIM[2], vrhand.AIM[3])
            local t = vrhand.WEAPON
            drawHeldWeapon(pass, wdef.id, mat4(x + pose[15] + o.x, y + pose[16] + o.y, z + pose[17] + o.z)
              :rotate(q):translate(t[1], t[2], t[3]), id)
          elseif hand and wdef and wdef.name ~= 'hands' then
            -- undo the model scale for the held item, aim along view
            local hx, hy, hz = hand:getPosition()
            local hm = mat4(hx, hy, hz):rotate(yaw, 0, 1, 0):rotate(pitch, 1, 0, 0):translate(0, 0.02, 0.05)
            drawHeldWeapon(pass, wdef.id, hm, id)
          end
        end
      elseif visible then
        pass:setColor(0.3, 0.6, 1)
        local hgt = p.ducked and pm.DUCK_HEIGHT or pm.HEIGHT
        pass:capsule(x, y + hgt / 2, z, pm.RADIUS, hgt - 2 * pm.RADIUS, math.pi / 2, 1, 0, 0)
      end
      if not isMe and drawNames:bool() then
        labels[#labels + 1] = { p, x, y + (p.ducked and pm.DUCK_HEIGHT or pm.HEIGHT) + 0.25, z }
      end
    end
  end

  -- lingering corpses (client/corpses): death bodies that stay for cl_corpse_time after respawn
  corpses.update(dt)
  corpses.draw(pass)

  -- networked entities (shared/ents.lua): each entity draws itself here
  if ents then ents.draw(pass) end
  view.drawWater(pass, skyName)
  bigmap.drawGlass(pass, function() setLighting(pass, skyName, true) end, function() setLit(pass, skyName) end)

  if bigmap.sunny() then shadows.render(drawCasters) else shadows.clear() end
  drawDecals(pass, dt)
  hook.Run('PostDrawOpaque', pass)
  -- underwater: a blue tint over everything while the camera is below the lake's surface
  if view.underwater then
    pass:push('state')
    pass:setShader()
    pass:setBlendMode('alpha', 'alphamultiply')
    pass:setDepthTest('none')
    pass:setDepthWrite(false)
    pass:setColor(0.03, 0.10, 0.18, view.underwaterAlpha)
    pass:fill()
    pass:pop('state')
  end
  -- effects
  pass:setShader()
  for i = #cl.effects, 1, -1 do
    local e = cl.effects[i]
    e.t = e.t + dt
    if e.t >= e.life then
      table.remove(cl.effects, i)
    else
      local a = 1 - e.t / e.life
      if e.kind == 'tracer' then
        pass:setColor(1, 0.9, 0.5, a)
        -- moving streak
        local t0, t1 = math.min(1, e.t / e.life * 1.5), math.min(1, e.t / e.life * 1.5 + 0.35)
        pass:line(util.lerp(e.ox, e.tx, t0), util.lerp(e.oy, e.ty, t0), util.lerp(e.oz, e.tz, t0),
          util.lerp(e.ox, e.tx, t1), util.lerp(e.oy, e.ty, t1), util.lerp(e.oz, e.tz, t1))
      end
    end
  end

  -- name tags (billboarded): world-space pass:text draws nothing in this LÖVR build, so the text
  -- is rendered offscreen into a cached texture and drawn as a world-space quad (client/worldtext)
  pass:setDepthTest('gequal')
  for _, l in ipairs(labels) do
    local p, x, y, z = l[1], l[2], l[3], l[4]
    local dist = math.sqrt((x - cx) ^ 2 + (y - cy) ^ 2 + (z - cz) ^ 2)
    local s = 0.18 * math.max(1, dist / 12)
    -- in the player's colour (cl_playercolor, lightened so it reads), green while they talk
    local r, g, b = 0.5, 1, 0.5
    if not p.talking then r, g, b = playercolor.readable(cl.playerColor(p)) end
    worldtext.draw(pass, (p.talking and '🔊 ' or '') .. p.name, x, y, z, s, input.yaw, r, g, b, 0.9)
    -- what they are busy with (PlayerActivity hook: the reserve addon's "in <minigame>"), under the name
    local act = hook.Run('PlayerActivity', p)
    if act then worldtext.draw(pass, tostring(act), x, y - s * 0.9, z, s * 0.7, input.yaw, 1, 0.75, 0.3, 0.9) end
  end

  -- world UI panels (menus, scoreboard)
  view.worldui.draw(pass)
  -- viewmodel
  pass:setShader(view.lit)
  setLighting(pass, skyName)
  drawViewmodelFor(pass, cx, cy, cz, q, dt)
  pass:setShader()

  return cx, cy, cz, q
end

return view
