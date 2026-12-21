-- VR device debugging: which LÖVR headset devices are tracked (the headset, hands, Vive/SlimeVR trackers through
-- XR_HTCX_vive_tracker_interaction, eye gaze, ...) and where. A first step toward full-body tracking
-- (docs/vr-full-body.md); nothing here goes over the network.
--
--   vr_devices              console: every device LÖVR knows, with the tracked ones' poses (tracking space and world),
--                           the runtime's name and features, and which skeletons (hands, body) are available
--   cl_vr_showtrackers 1    draws each tracked device in the world (an axis cross: x red, y green, z blue, 10 cm, and
--                           its name), in the headset and on the desktop mirror, plus a list on the desktop HUD;
--                           2 also draws the hand (and body) skeleton joints
-- In VR, a device that starts or stops being tracked is logged ("vr: foot/left tracked").
-- vrtrackers.tracked() returns the list of tracked device names (for tests and addons).
local vr = require 'client.vr'
local ui = require 'client.ui'
local worldtext = require 'client.worldtext'

local vrtrackers = {}
_G.vrtrackers = vrtrackers

-- every pose device in LÖVR's headset module (src/api/l_headset.c), in its order
local DEVICES = {
  'head', 'floor',
  'hand/left', 'hand/right', 'hand/left/grip', 'hand/right/grip', 'hand/left/point', 'hand/right/point',
  'hand/left/pinch', 'hand/right/pinch', 'hand/left/poke', 'hand/right/poke', 'hand/left/palm', 'hand/right/palm',
  'elbow/left', 'elbow/right', 'shoulder/left', 'shoulder/right', 'chest', 'waist',
  'knee/left', 'knee/right', 'foot/left', 'foot/right', 'camera', 'keyboard', 'stylus',
  'eye/left', 'eye/right', 'eye/gaze',
}
vrtrackers.DEVICES = DEVICES
-- the devices a full-body setup adds (Vive tracker roles; SlimeVR's SteamVR driver shows up as Vive trackers)
local BODY = {
  ['elbow/left'] = true, ['elbow/right'] = true, ['shoulder/left'] = true, ['shoulder/right'] = true,
  chest = true, waist = true, ['knee/left'] = true, ['knee/right'] = true, ['foot/left'] = true, ['foot/right'] = true,
  camera = true, keyboard = true,
}
local SKELETONS = { 'hand/left', 'hand/right', 'body' }

local show = con.var({ name = 'cl_vr_showtrackers', default = 0, min = 0, max = 2,
  help = 'VR: draw the tracked devices (1), and the hand and body skeleton joints too (2)' })

-- the simulator (--vr-sim) calls every device tracked, at the origin until something sets its pose
-- (lovr.headset.setPose: client/vr.lua moves the head and hands; a test can place trackers the same way)
local function isTracked(d)
  local ok, t = pcall(lovr.headset.isTracked, d)
  if not (ok and t == true) then return false end
  if vr.simulated and d ~= 'head' then
    local x, y, z = lovr.headset.getPosition(d)
    return x ~= 0 or y ~= 0 or z ~= 0
  end
  return true
end

function vrtrackers.tracked()
  local list = {}
  if not vr.enabled then return list end
  for _, d in ipairs(DEVICES) do
    if isTracked(d) then list[#list + 1] = d end
  end
  return list
end

local function fmt(x) return ('%6.3f'):format(x or 0) end

con.cmd('vr_devices', function()
  if not vr.enabled then
    return con.print('vr_devices: VR is off (start the game with --vr, or --vr-sim for the simulator)')
  end
  local h = lovr.headset
  con.print(('headset: %s, driver %s%s'):format(tostring(h.getName()), table.concat({ h.getDriver() }, ' / '),
    vr.fix and ' (null HMD: lifted and turned upright, cl_vr_nullhmd)' or ''))
  local f = h.getFeatures and h.getFeatures() or {}
  con.print(('features: viveTrackers %s, bodyTracking %s, handTracking %s, eyeTracking %s'):format(
    tostring(f.viveTrackers), tostring(f.bodyTracking), tostring(f.handTracking), tostring(f.eyeTracking)))
  local off = {}
  for _, d in ipairs(DEVICES) do
    if isTracked(d) then
      local x, y, z, angle, ax, ay, az = h.getPose(d)
      local wx, wy, wz = vr.worldPose(d)
      con.print(('  %-17s room %s %s %s  rot %5.1f deg (%s %s %s)  world %s %s %s'):format(d,
        fmt(x), fmt(y), fmt(z), math.deg(angle or 0), fmt(ax), fmt(ay), fmt(az), fmt(wx), fmt(wy), fmt(wz)))
    else
      off[#off + 1] = d
    end
  end
  con.print('  not tracked: ' .. table.concat(off, ', '))
  local sk = {}
  for _, d in ipairs(SKELETONS) do
    local ok, joints = pcall(h.getSkeleton, d)
    sk[#sk + 1] = d .. ' ' .. ((ok and type(joints) == 'table') and (#joints .. ' joints') or 'none')
  end
  con.print('  skeletons: ' .. table.concat(sk, ', '))
end, 'VR: list the headset devices LÖVR knows and the poses of the tracked ones (trackers, hands, ...)')

-- log devices that start or stop being tracked (once a second)
local was, nextCheck = {}, 0
hook.Add('Think', 'vrtrackers', function()
  if not vr.enabled then return end
  local now = lovr.timer.getTime()
  if now < nextCheck then return end
  nextCheck = now + 1
  for _, d in ipairs(DEVICES) do
    local t = isTracked(d)
    if t ~= (was[d] or false) and (BODY[d] or d == 'hand/left' or d == 'hand/right' or d == 'eye/gaze') then
      con.print('vr: ' .. d .. (t and ' tracked' or ' lost'))
    end
    was[d] = t
  end
end)

local AXES = { { 1, 0, 0, 1, 0.25, 0.25 }, { 0, 1, 0, 0.3, 1, 0.3 }, { 0, 0, 1, 0.35, 0.5, 1 } }

local function drawDevice(pass, d, faceYaw)
  local x, y, z, qx, qy, qz, qw = vr.worldPose(d)
  if not x then return end
  local q = quat.pack(qx, qy, qz, qw)
  for _, a in ipairs(AXES) do
    local dx, dy, dz = (q * vec3(a[1], a[2], a[3])):unpack()
    pass:setColor(a[4], a[5], a[6], 1)
    pass:line(x, y, z, x + dx * 0.1, y + dy * 0.1, z + dz * 0.1)
  end
  pass:setColor(BODY[d] and 1 or 0.8, BODY[d] and 0.8 or 0.8, BODY[d] and 0.2 or 0.8, 1)
  pass:sphere(x, y, z, 0.012)
  worldtext.draw(pass, d, x, y + 0.06, z, 0.03, faceYaw, 1, 1, 1, 0.9)
end

hook.Add('PostDrawOpaque', 'vrtrackers', function(pass)
  local level = show:int()
  if level < 1 or not vr.enabled then return end
  local h = lovr.headset
  local headPass = vr.isHeadsetPass(pass)
  local faceYaw = vr.turn + vr.headYaw
  -- the default shader for text and lines, as chat_bubbles and vrgestures do (the VR pass needs it)
  pass:push('state')
  pass:setShader()
  for _, d in ipairs(DEVICES) do
    -- the head would sit on the camera in the headset; the hand sub-poses crowd the hand
    if not (headPass and d == 'head') and not d:find('^hand/%a+/') and isTracked(d) then
      drawDevice(pass, d, faceYaw)
    end
  end
  if level >= 2 then
    pass:setColor(1, 0.6, 0.2, 1)
    for _, d in ipairs(SKELETONS) do
      local ok, joints = pcall(h.getSkeleton, d)
      if ok and type(joints) == 'table' then
        for _, j in ipairs(joints) do
          local x, y, z = vr.trackingToWorld(j[1], j[2], j[3])
          pass:sphere(x, y, z, 0.006)
        end
      end
    end
  end
  pass:setColor(1, 1, 1, 1)
  pass:pop('state')
end)

-- the desktop HUD (the mirror window): the tracked devices relative to the head
hook.Add('HUDPaint', 'vrtrackers', function(pass, w, h)
  if show:int() < 1 or not vr.enabled then return end
  local hx, hy, hz = vr.worldPose('head')
  local lines = { 'tracked VR devices (cl_vr_showtrackers)' }
  for _, d in ipairs(vrtrackers.tracked()) do
    if not d:find('^hand/%a+/') then
      local x, y, z = vr.worldPose(d)
      if x and hx then
        lines[#lines + 1] = ('%-12s %+.2f %+.2f %+.2f'):format(d, x - hx, y - hy, z - hz)
      else
        lines[#lines + 1] = d
      end
    end
  end
  local y0 = 120
  ui.rect(pass, 14, y0 - 6, 300, #lines * 18 + 12, 0, 0, 0, 0.5)
  for i, s in ipairs(lines) do
    ui.text(pass, s, 22, y0 + (i - 1) * 18, 14, i == 1 and 1 or 0.85, i == 1 and 0.85 or 0.9, i == 1 and 0.4 or 0.9, 1,
      'left', 'top', true)
  end
end)

return vrtrackers
