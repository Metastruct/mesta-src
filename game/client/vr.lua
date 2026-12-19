-- VR (experimental, opt-in). Start with `lovr game --vr` (OpenXR: SteamVR, Oculus, WMR, ...), or `lovr game --vr-sim`
-- for LÖVR's headset simulator (no headset: the mouse turns the simulated head, the keyboard plays as usual).
--
-- What works: the world in stereo from the tracked head, standing at your player's feet; left stick moves (relative to
-- where you look), right stick snap turns; the gun sits in your right hand. Shots still aim along your head, like the
-- desktop crosshair. The HUD, console and chat show only on the desktop window (the mirror), not in the headset.
-- Controller buttons: right trigger attack, left trigger attack2, right grip use, A jump, B reload, left stick click run,
-- Y next weapon, X flashlight.
local input = require 'client.input'
local cl = require 'client.game'

local vr = {
  enabled = MESTA_VR == true and lovr.headset ~= nil,
  simulated = MESTA_VR_SIM == true,
  turn = 0,           -- snap turn total (radians): the tracking space's yaw in the world
  headYaw = 0, headPitch = 0,
  move = { forward = 0, side = 0 },
}

local origin = lovr.math.newMat4()  -- tracking space -> world
local tmp = lovr.math.newMat4()
local hands = {} -- device -> its own world matrix (the left and right hands are used in the same frame)
local SNAP = math.rad(30)
local DEADZONE = 0.2
local snapArmed = true

-- yaw (around +Y, 0 = looking down -Z) and pitch of a rotation, from where it points
local function yawPitch(angle, ax, ay, az)
  local q = quat(angle, ax, ay, az)
  local f = q * vec3(0, 0, -1)
  return math.atan2(-f.x, -f.z), math.asin(math.max(-1, math.min(1, f.y)))
end

-- button -> action: held buttons set input.actions while down (the keyboard keeps working alongside)
local HELD = {
  { 'hand/right', 'trigger', '+attack' },
  { 'hand/left', 'trigger', '+attack2' },
  { 'hand/right', 'grip', '+use' },
  { 'hand/right', 'a', '+jump' },
  { 'hand/right', 'b', '+reload' },
  { 'hand/left', 'thumbstick', '+speed' },
}
local PRESSED = { -- one command per press
  { 'hand/left', 'y', 'invnext' },
  { 'hand/left', 'x', 'flashlight' },
}
local was = {}

function vr.update(dt)
  if not vr.enabled then return end
  local h = lovr.headset
  -- head: the player looks where the head looks (snap turns added)
  local _, _, _, angle, ax, ay, az = h.getPose('head')
  vr.headYaw, vr.headPitch = yawPitch(angle, ax, ay, az)
  input.yaw = vr.turn + vr.headYaw
  input.pitch = math.max(-1.55, math.min(1.55, vr.headPitch))

  -- left stick: walk (forward/side relative to the head's yaw, like the keyboard relative to the mouse)
  local lx, ly = h.getAxis('hand/left', 'thumbstick')
  lx, ly = lx or 0, ly or 0
  if math.sqrt(lx * lx + ly * ly) < DEADZONE then lx, ly = 0, 0 end
  vr.move.forward, vr.move.side = ly, lx
  input.analog = vr.move

  -- right stick: snap turn
  local rx = h.getAxis('hand/right', 'thumbstick') or 0
  if snapArmed and math.abs(rx) > 0.6 then
    vr.turn = vr.turn - SNAP * (rx > 0 and 1 or -1)
    snapArmed = false
  elseif math.abs(rx) < 0.3 then
    snapArmed = true
  end

  for i, b in ipairs(HELD) do
    local down = h.isDown(b[1], b[2]) == true
    local key = 'h' .. i
    if down ~= (was[key] or false) then input.actions[b[3]] = down or nil end
    was[key] = down
  end
  for i, b in ipairs(PRESSED) do
    local down = h.isDown(b[1], b[2]) == true
    local key = 'p' .. i
    if down and not was[key] then con.exec(b[3], 'bind') end
    was[key] = down
  end
end

-- the tracking space in the world: its floor at the player's feet, the head kept over the player's position
-- (walking around the room doesn't move the player yet), turned by the snap turns
local function updateOrigin()
  local x, y, z = cl.localPosition()
  local hx, _, hz = lovr.headset.getPosition('head')
  origin:identity():translate(x, y, z):rotate(vr.turn, 0, 1, 0):translate(-(hx or 0), 0, -(hz or 0))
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
  return px, py, pz, quat(vr.turn, 0, 1, 0) * quat(angle, ax, ay, az)
end

-- the right hand's pointing pose in the world (-Z forward), or nil when it isn't tracked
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

-- simulator: the mouse turns the simulated head (instead of LÖVR's own simulator controls, which use the same keys
-- as the game), and the right hand sits in front of it
if vr.enabled and vr.simulated then
  local simYaw, simPitch = 0, 0
  hook.Add('InputMouseApply', 'vr_sim', function(dx, dy)
    local deg = math.pi / 180
    simYaw = simYaw - dx * 0.055 * deg
    simPitch = math.max(-1.5, math.min(1.5, simPitch - dy * 0.055 * deg))
    return true -- the view follows the head, not the mouse
  end)
  function lovr.simulate()
    local q = quat(simYaw, 0, 1, 0) * quat(simPitch, 1, 0, 0)
    local head = vec3(0, 1.7, 0)
    lovr.headset.setPose('head', head, q)
    local hp = head + q * vec3(0.15, -0.12, -0.4)
    lovr.headset.setPose('hand/right', hp, q)
    lovr.headset.setPose('hand/right/point', hp, q)
    local lp = head + q * vec3(-0.15, -0.15, -0.35)
    lovr.headset.setPose('hand/left', lp, q)
    lovr.headset.setPose('hand/left/point', lp, q)
  end
end

return vr
