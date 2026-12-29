-- VR (experimental, opt-in). Start with `lovr game --vr` (OpenXR: SteamVR, Oculus, WMR, ...), or `lovr game --vr-sim`
-- for LÖVR's headset simulator (no headset: the mouse turns the simulated head, the keyboard plays as usual).
--
-- The headset sees the world in stereo from the tracked head, with the room's floor at the player's feet.
-- Room-scale: each usercmd carries how far the head walked in the room (cmd.roomx/z); the shared movement code moves
-- the player that far, sliding along walls, so walls stop you and the view is pulled back. The tracking space is
-- anchored at the head position the last usercmd used, interpolated like the predicted position, so they cancel out.
-- Aiming: the right hand points (cmd yaw/pitch = the hand's direction, cmd.aimx/y/z = the hand relative to the eye),
-- so shots, use and pickup start at the hand; a laser shows where it points. The left stick walks where you look.
-- The HUD, console and chat show only on the desktop window (the mirror), not in the headset.
-- The avatar: every usercmd carries the head and both hands (cmd.pose, relative to the feet), the server passes them on
-- in the snapshots, and client/avatar.lua poses the body from them (the body turns with the head, the arms reach the
-- hands). Your own body is drawn in the headset without its head. 'hand/left' / 'hand/right' are OpenXR grip poses
-- (-Z up the handle); the drawn hands turn them so the fingers point forward (client/vrhand.lua, cl_vr_hand_pitch).
-- Controller buttons (the tables HELD and PRESSED below; README.md "VR" lists them for players):
--   right trigger   attack                     left trigger   attack2
--   right grip      use                        left stick     walk; click: run
--   right A         jump                       right stick    turn; up/down scrolls a menu; click (centered, not
--                                              on a panel): flashlight
--   right B         reload
--   left upper face button (Y on Touch, B on Index), or the left menu button (WMR, Touch): main menu
--   left lower face button (X on Touch, A on Index): mic (+voicerecord: mute / unmute, or push to talk in
--                   voice_mode ptt; client/voice.lua); double tap and hold: the quick menu (addons/vr_quickmenu)
--   right grip behind the head: take or holster the weapon kept there (addons/vr_holster)
-- Addons take a button for themselves with the VRButton hook (see the HELD loop in vr.update).
-- Valve Index (knuckles) follows VRChat's default Index layout where it fits: right A jumps, left B opens the menu
-- (VRChat's quick menu), left A toggles the mic. This is from memory of VRChat's SteamVR default bindings, not
-- checked against a current copy, so treat the mic button in particular as a best guess. Touch gets the same spots
-- (the left lower button X is the mic). The flashlight moved from left A / X to the right stick click for this.
local input = require 'client.input'
local cl = require 'client.game'
local pm = require 'shared.pmove'
local vrhand = require 'client.vrhand'

-- --vr without a working OpenXR runtime: our own simulator (mouse and keyboard), not LÖVR's, whose hands never move
local noHeadset = MESTA_VR == true and not MESTA_VR_SIM and lovr.headset ~= nil and not lovr.headset.isActive()
if noHeadset then
  local _, why = lovr.headset.connect()
  con.print('VR: no headset (' .. tostring(why) .. '). Start Monado or SteamVR first, then the game again. ' ..
    'Until then the mouse moves a simulated head.')
end

local vr = {
  enabled = MESTA_VR == true and lovr.headset ~= nil,
  simulated = MESTA_VR_SIM == true or noHeadset,
  turn = 0,           -- snap turn total (radians): the tracking space's yaw in the world
  headYaw = 0, headPitch = 0,
  move = { forward = 0, side = 0 },
  stickBlockers = {}, -- name -> true: something else uses the right stick this frame (no turning)
}

local origin = lovr.math.newMat4()  -- tracking space -> world
local tmp = lovr.math.newMat4()
local hands = {} -- device -> its own world matrix (the left and right hands are used in the same frame)
local SNAP = math.rad(30)
local snapTurn = con.var({ name = 'cl_vr_snapturn', default = 1, flags = { archive = true },
  help = 'VR: the right stick turns in 30 degree steps (1) or smoothly (0, cl_vr_turnspeed degrees a second)' })
local turnSpeed = con.var({ name = 'cl_vr_turnspeed', default = 120, min = 10, max = 720, flags = { archive = true },
  help = 'VR: smooth turning speed in degrees a second (cl_vr_snapturn 0)' })
-- Testing without a person in the headset: SteamVR's null driver (tools/vr_null_hmd.ps1) reports a dummy headset that
-- lies on the floor rolled upside down and never moves. With this on, such a headset is lifted to eye height and turned
-- upright (vr.fix below), so its window shows what a player would see. Real headsets are never changed.
local nullFix = con.var({ name = 'cl_vr_nullhmd', default = 1,
  help = 'VR testing: lift and turn upright the dummy headset of SteamVR\'s null driver (tools/vr_null_hmd.ps1)' })
local NULL_EYE = 1.7
local DEADZONE = 0.2
local snapArmed = true
-- room-scale anchor (tracking space x, z of the head as of the last two usercmds)
local anchorX, anchorZ, prevX, prevZ

-- yaw (around +Y, 0 = looking down -Z) and pitch of a tracking-space rotation (with vr.fix), from where it points
local function yawPitch(angle, ax, ay, az)
  local q = quat(angle, ax, ay, az)
  if vr.fix then q = quat(vr.fix.roll, 0, 0, 1) * q end
  local f = q * vec3(0, 0, -1)
  return math.atan2(-f.x, -f.z), math.asin(math.max(-1, math.min(1, f.y)))
end

-- the head's x, z in the tracking space as the world sees it: with vr.fix that space is rolled around Z (origin
-- below), which turns tracking x into -x for the half turn, so the room-scale anchor uses the rolled position
local function headXZ()
  local hx, hy, hz = lovr.headset.getPosition('head')
  hx, hy, hz = hx or 0, hy or 0, hz or 0
  if vr.fix then
    local c, s = math.cos(vr.fix.roll), math.sin(vr.fix.roll)
    hx = c * hx - s * hy
  end
  return hx, hz
end

-- tracking space (x, z) turned by the snap turns into world axes
local function toWorld(x, z)
  local c, s = math.cos(vr.turn), math.sin(vr.turn)
  return c * x + s * z, -s * x + c * z
end

-- button -> action: held buttons set input.actions while down (the keyboard keeps working alongside). A fourth field
-- true also runs the action's +/- console commands on press and release, like a key bind does (client/input.lua).
local HELD = {
  { 'hand/right', 'trigger', '+attack' },
  { 'hand/left', 'trigger', '+attack2' },
  { 'hand/right', 'grip', '+use' },
  { 'hand/right', 'a', '+jump' },
  { 'hand/right', 'b', '+reload' },
  { 'hand/left', 'thumbstick', '+speed' },
  -- the mic: press toggles mute, held is push to talk in voice_mode ptt
  { 'hand/left', 'x', '+voicerecord', true },
  { 'hand/left', 'a', '+voicerecord', true }, -- Valve Index: A and B on both hands (no X, Y or menu button)
}
local PRESSED = { -- one command per press; a fourth field is a check, fn(right stick x, y), that can veto it
  { 'hand/left', 'y', 'gamemenu' },
  { 'hand/left', 'menu', 'gamemenu' },
  { 'hand/left', 'b', 'gamemenu' }, -- Valve Index
  -- the right stick also snap turns and scrolls menus: a click while it is pushed over, or while the laser is on a
  -- panel, is part of that, not the flashlight
  { 'hand/right', 'thumbstick', 'flashlight', function(rx, ry)
    return rx * rx + ry * ry <= 0.25 and not require('client.worldui').hovered
  end },
}
vr.HELD, vr.PRESSED = HELD, PRESSED -- for tests and addons
local was = {}

-- vr.fix: nil, or { roll } when the headset is SteamVR's null driver lying upside down on the floor (cl_vr_nullhmd):
-- the tracking space is then turned by `roll` around the view axis and lifted NULL_EYE meters. Checked each frame.
local function updateFix()
  vr.fix = nil
  if not nullFix:bool() then return end
  local name = lovr.headset.getName and lovr.headset.getName() or ''
  if not tostring(name):find(': null', 1, true) then return end
  local _, _, _, angle, ax, ay, az = lovr.headset.getPose('head')
  local up = quat(angle, ax, ay, az) * vec3(0, 1, 0)
  if up.y >= 0 then return end
  vr.fix = { roll = math.pi }
end

-- a tracking-space orientation (angle-axis) in the world: turned by the snap turns (and vr.fix)
local function worldQuat(angle, ax, ay, az)
  if vr.fix then return quat(vr.turn, 0, 1, 0) * quat(vr.fix.roll, 0, 0, 1) * quat(angle, ax, ay, az) end
  return quat(vr.turn, 0, 1, 0) * quat(angle, ax, ay, az)
end

-- the tracking space in the world: its floor at the player's feet, the anchor (the head as the movement code last
-- saw it) over the player's position, turned by the snap turns
local function updateOrigin()
  local x, y, z = cl.localPosition()
  local ax, az = anchorX, anchorZ
  if not ax then
    ax, az = headXZ()
  elseif prevX and cl.pred then
    local t = math.min(1, cl.tickAccum * cl.tickrate) -- the same blend as cl.localPosition
    ax, az = prevX + (anchorX - prevX) * t, prevZ + (anchorZ - prevZ) * t
  end
  origin:identity():translate(x, y, z):rotate(vr.turn, 0, 1, 0):translate(-ax, 0, -az)
  if vr.fix then origin:translate(0, NULL_EYE, 0):rotate(vr.fix.roll, 0, 0, 1) end
end

-- the pointing pose of a hand in the world (-Z forward), or nil when it isn't tracked
function vr.handMatrix(device)
  device = device or 'hand/right'
  local h = lovr.headset
  local d = h.isTracked(device .. '/point') and (device .. '/point') or (h.isTracked(device) and device)
  if not d then return nil end
  local x, y, z, angle, ax, ay, az = h.getPose(d)
  local m = hands[device]
  if not m then m = lovr.math.newMat4() hands[device] = m end
  m:set(origin):translate(x, y, z):rotate(angle, ax, ay, az)
  return m
end

-- a point in the tracking space (the room, as lovr.headset.getPose gives it) in the world
function vr.roomToWorld(x, y, z)
  return lovr.math.mat4(origin):translate(x, y, z):getPosition()
end

-- a device's pose in the world: x, y, z, and the orientation quaternion's x, y, z, w (nil when it isn't tracked)
function vr.worldPose(device)
  local h = lovr.headset
  if not h.isTracked(device) then return nil end
  local x, y, z, angle, ax, ay, az = h.getPose(device)
  local px, py, pz = lovr.math.mat4(origin):translate(x, y, z):getPosition()
  local qx, qy, qz, qw = worldQuat(angle, ax, ay, az):unpack(true)
  return px, py, pz, qx, qy, qz, qw
end

-- a point in the tracking space (e.g. a skeleton joint from lovr.headset.getSkeleton) in the world
function vr.trackingToWorld(x, y, z)
  return lovr.math.mat4(origin):translate(x, y, z):getPosition()
end

-- how far each finger of a hand is curled (0..1, proto.FINGERS order) into p[base + 1 .. base + 5]. With a hand
-- skeleton (OpenXR hand tracking: Valve Index controllers, or tracked hands) it's measured from the finger joints:
-- the bends between a finger's bones, matched to the avatar's per-joint curl (avatar.poseVR: 0.15 + curl * 1.25
-- radians at each joint). Otherwise the trigger curls the index finger and the grip the other three.
-- OpenXR joints: 3..6 the thumb (metacarpal .. tip), then 5 per finger from 7 (index) to 22 (little).
local FINGER_FIRST = { 3, 7, 12, 17, 22 }
local skeletonBuf = {}
local function bend(sk, a, b, c)
  local ax, ay, az = sk[b][1] - sk[a][1], sk[b][2] - sk[a][2], sk[b][3] - sk[a][3]
  local bx, by, bz = sk[c][1] - sk[b][1], sk[c][2] - sk[b][2], sk[c][3] - sk[b][3]
  local la, lb = math.sqrt(ax * ax + ay * ay + az * az), math.sqrt(bx * bx + by * by + bz * bz)
  if la < 1e-6 or lb < 1e-6 then return 0 end
  return math.acos(math.max(-1, math.min(1, (ax * bx + ay * by + az * bz) / (la * lb))))
end
function vr.fingerCurls(dev, p, base)
  local h = lovr.headset
  local sk = h.getSkeleton and h.getSkeleton(dev, skeletonBuf)
  if sk and #sk >= 26 then
    for f = 1, 5 do
      local j = FINGER_FIRST[f]
      local joints = f == 1 and 4 or 5 -- the thumb has no intermediate bone
      local total = 0
      for k = j, j + joints - 3 do total = total + bend(sk, k, k + 1, k + 2) end
      local perJoint = total / (joints - 2)
      -- at least 1/255: a straight finger is measured, and five zeros (what proto.writePose sends for anything under
      -- 1/510) mean no finger data (an untracked hand, controllers at rest: addons/vrgestures)
      p[base + f] = math.max(1 / 255, math.min(1, (perJoint - 0.15) / 1.25))
    end
    return true
  end
  local trigger, grip = h.getAxis(dev, 'trigger') or 0, h.getAxis(dev, 'grip') or 0
  p[base + 1], p[base + 2] = math.max(trigger, grip) * 0.5, trigger
  p[base + 3], p[base + 4], p[base + 5] = grip, grip, grip
  return false
end

-- the head and both hands for the avatar (proto.writePose): positions relative to the feet at fx, fy, fz.
-- An untracked hand hangs at the side, its grip turned like a level Index controller's (vrhand.levelGrip), so the
-- hand frame and other players' view of its weapon (vrhand.aimFromGrip) come out level, not 55 degrees down.
local poseBuf = {}
function vr.bodyPose(fx, fy, fz)
  local p = poseBuf
  for i, dev in ipairs({ 'head', 'hand/left', 'hand/right' }) do
    local b = (i - 1) * 7
    local x, y, z, qx, qy, qz, qw = vr.worldPose(dev)
    if not x then
      local side = dev == 'hand/left' and -0.25 or 0.25
      local c, s = math.cos(vr.turn + vr.headYaw), math.sin(vr.turn + vr.headYaw)
      x, y, z = fx + c * side, fy + (dev == 'head' and 1.6 or 0.85), fz - s * side
      local yaw = vr.turn + vr.headYaw
      local q = dev == 'head' and quat(yaw, 0, 1, 0) or vrhand.levelGrip(yaw)
      qx, qy, qz, qw = q:unpack(true)
    end
    p[b + 1], p[b + 2], p[b + 3] = x - fx, y - fy, z - fz
    p[b + 4], p[b + 5], p[b + 6], p[b + 7] = qx, qy, qz, qw
  end
  vr.fingerCurls('hand/left', p, 21)
  vr.fingerCurls('hand/right', p, 26)
  return p
end

-- where aiming starts: the right hand in the world (nil without VR or a tracked hand)
function vr.aimPosition()
  if not vr.enabled then return nil end
  local m = vr.handMatrix('hand/right')
  if not m then return nil end
  return m:getPosition()
end

function vr.update(dt)
  if not vr.enabled then return end
  local h = lovr.headset
  updateFix()
  updateOrigin()
  local _, _, _, angle, ax, ay, az = h.getPose('head')
  vr.headYaw, vr.headPitch = yawPitch(angle, ax, ay, az)
  -- aim: the right hand's pointing direction, or the head when the hand isn't tracked
  local aimYaw, aimPitch = vr.headYaw, vr.headPitch
  local d = h.isTracked('hand/right/point') and 'hand/right/point' or (h.isTracked('hand/right') and 'hand/right')
  if d then
    local _, _, _, a2, x2, y2, z2 = h.getPose(d)
    aimYaw, aimPitch = yawPitch(a2, x2, y2, z2)
  end
  input.yaw = vr.turn + aimYaw
  input.pitch = math.max(-1.55, math.min(1.55, aimPitch))

  -- left stick: walk where the head looks. The usercmd's forward/side are relative to its yaw (the hand), so turn
  -- the head-relative stick into that frame.
  local lx, ly = h.getAxis('hand/left', 'thumbstick')
  lx, ly = lx or 0, ly or 0
  if math.sqrt(lx * lx + ly * ly) < DEADZONE then lx, ly = 0, 0 end
  local hy = vr.turn + vr.headYaw
  local fx, fz = pm.forward(hy)
  local rx, rz = pm.right(hy)
  local wx, wz = fx * ly + rx * lx, fz * ly + rz * lx
  local afx, afz = pm.forward(input.yaw)
  local arx, arz = pm.right(input.yaw)
  vr.move.forward, vr.move.side = wx * afx + wz * afz, wx * arx + wz * arz
  input.analog = vr.move

  -- right stick: snap turn (left/right); up/down scrolls a menu panel you point at (vr.stickY, client/worldui.lua)
  local rsx, rsy = h.getAxis('hand/right', 'thumbstick')
  rsx = rsx or 0
  vr.stickY = rsy or 0
  if next(vr.stickBlockers) then
    snapArmed = false -- picking with the stick: no turn until it is back in the middle
  elseif not snapTurn:bool() then
    if math.abs(rsx) > DEADZONE then vr.turn = vr.turn - math.rad(turnSpeed:num()) * rsx * dt end
  elseif snapArmed and math.abs(rsx) > 0.6 then
    vr.turn = vr.turn - SNAP * (rsx > 0 and 1 or -1)
    snapArmed = false
  elseif math.abs(rsx) < 0.3 then
    snapArmed = true
  end

  for i, b in ipairs(HELD) do
    local down = h.isDown(b[1], b[2]) == true
    local key = 'h' .. i
    -- hook VRButton(device, button, down, action): an addon returning true takes this press or release for itself
    -- (the quick menu takes the mic button's second tap, the holster the right grip behind the head). Take the
    -- release of a press you took, and only that, or the action stays held.
    if down ~= (was[key] or false) and hook.Run('VRButton', b[1], b[2], down, b[3]) ~= true then
      input.actions[b[3]] = down or nil
      local c = b[4] and con.cmds[(down and '+' or '-') .. b[3]:sub(2)]
      if c then c.fn({}, '', 'bind') end
    end
    was[key] = down
  end
  for i, b in ipairs(PRESSED) do
    local down = h.isDown(b[1], b[2]) == true
    local key = 'p' .. i
    if down and not was[key] and (not b[4] or b[4](rsx, vr.stickY)) then con.exec(b[3], 'bind') end
    was[key] = down
  end
end

-- called for each usercmd (client/game.lua): the head's walk in the room since the last one, and the hand's offset
function vr.fillCmd(cmd)
  if not vr.enabled then return end
  local hx, hz = headXZ()
  local dx, dz = 0, 0
  if anchorX then dx, dz = toWorld(hx - anchorX, hz - anchorZ) end
  -- a jump (tracking lost, recentering): just follow it, don't move the player
  if dx * dx + dz * dz > pm.ROOM_MAX * pm.ROOM_MAX then dx, dz = 0, 0 end
  prevX, prevZ = anchorX or hx, anchorZ or hz
  anchorX, anchorZ = hx, hz
  cmd.roomx, cmd.roomz = dx, dz
  -- the hand relative to the eye the server uses (its predicted position, before this cmd moves it)
  local x, y, z = vr.aimPosition()
  local s = cl.pred
  if x and s then cmd.aimx, cmd.aimy, cmd.aimz = x - s.x, y - (s.y + pm.eye(s)), z - s.z end
  local fx, fy, fz = cl.localPosition()
  if fx then cmd.pose = { unpack(vr.bodyPose(fx, fy, fz)) } end -- a copy: cmds are kept for resending
end

-- is this the headset's pass? (photos and screenshots render through view.draw into other passes)
function vr.isHeadsetPass(pass)
  return vr.enabled and pass == vr.pass
end

-- move the headset's views (tracking space) into the world. Returns the head's world position and orientation.
function vr.setViews(pass)
  updateOrigin()
  local inv = lovr.math.mat4(origin):invert()
  for i = 1, pass:getViewCount() do
    pass:getViewPose(i, tmp, true) -- view matrix in tracking space
    tmp:mul(inv)
    pass:setViewPose(i, tmp, true)
  end
  local x, y, z, angle, ax, ay, az = lovr.headset.getPose('head')
  local px, py, pz = lovr.math.mat4(origin):translate(x, y, z):getPosition()
  return px, py, pz, worldQuat(angle, ax, ay, az)
end

-- simulator: the mouse turns the simulated head (instead of LÖVR's own simulator controls, which use the same keys
-- as the game), and the hands sit in front of it, pointing where the head looks. Their grip poses are tilted from the
-- aim like a Valve Index's (vrhand.gripFromAim), so the simulator shows what a real controller does to drawn hands.
if vr.enabled and vr.simulated then
  local simYaw, simPitch = 0, 0
  vr.simHead = { 0, 1.7, 0 } -- tests move it to walk in the "room"
  hook.Add('InputMouseApply', 'vr_sim', function(dx, dy)
    local deg = math.pi / 180
    simYaw = simYaw - dx * 0.055 * deg
    simPitch = math.max(-1.5, math.min(1.5, simPitch - dy * 0.055 * deg))
    return true -- the view follows the head, not the mouse
  end)
  function lovr.simulate()
    local q = quat(simYaw, 0, 1, 0) * quat(simPitch, 1, 0, 0)
    local head = vec3(vr.simHead[1], vr.simHead[2], vr.simHead[3])
    lovr.headset.setPose('head', head, q)
    for _, h in ipairs({ { 'hand/right', 0.15, -0.12, -0.4 }, { 'hand/left', -0.15, -0.15, -0.35 } }) do
      local p = head + q * vec3(h[2], h[3], h[4])
      lovr.headset.setPose(h[1] .. '/point', p, q)
      local gx, gy, gz, gq = vrhand.gripFromAim(p.x, p.y, p.z, q, h[1] == 'hand/left')
      lovr.headset.setPose(h[1], vec3(gx, gy, gz), gq)
    end
  end
end

if vr.enabled then
  cl.fillCmd = vr.fillCmd
  -- 3D panels (radio, weather station) are pointed at with the right hand's laser
  local util = require 'shared.util'
  require('lib.thirdparty.chui.chui').aimRay = function()
    local x, y, z = vr.aimPosition()
    if not x then return nil end
    return vec3(x, y, z), vec3(util.viewDir(input.yaw, input.pitch))
  end
end

return vr
