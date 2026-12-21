-- VR hands: where a drawn hand sits on a tracked controller, and the convars that tune it.
--
-- LÖVR's 'hand/left' and 'hand/right' poses are OpenXR grip poses. A grip pose's -Z runs along the controller's
-- handle, through the closed fist from the little finger to the thumb, and +X leaves the left palm and enters the
-- right one (so +X points right on both hands held naturally). The fingers don't point along the handle: they wrap
-- around it, and a pointing index finger points where the aim pose ('hand/*/point', the laser) points. On a Valve
-- Index the aim pose is the grip turned about 55 degrees down around its X axis (SteamVR's Index render model:
-- `grip` rotate_xyz 15.4 degrees, `tip` and `openxr_handmodel` -40; on Touch `openxr_grip` 20.6 and `openxr_aim`
-- -39.4, so 60). Drawing a hand straight along the grip's -Z leaves its fingers pointing up the handle.
--
-- The hand frame: the grip turned cl_vr_hand_pitch degrees around its X axis (negative: the fingers go down), then
-- cl_vr_hand_yaw around the hand's thumb side (+Y) and cl_vr_hand_roll around the fingers. Yaw and roll are mirrored
-- on the left hand, so one value turns both hands alike: positive yaw turns the fingers inward (toward the other
-- hand), positive roll turns the palms down. In the hand frame -Z points along the fingers, +Y to the thumb side,
-- +X as the grip's. The drawn hands (avatar.poseVR) and the wrist chat use it; aiming, the laser, the held weapon in
-- your hand, the pen and the quick menu keep the raw grip and aim poses. The convars tune only your own body: other
-- players' hands turn by vrhand.PITCH, as their weapons do (vrhand.aimFromGrip), since their controllers may differ
-- from yours and their tuning isn't sent.
--   vrhand.offset(left, pitch, yaw, roll) -> quat: the turn in the grip frame (degrees; pure, `--test vrhand`)
--   vrhand.fromGrip(q, left, own) -> quat: a grip orientation turned into the hand frame (own: by the convars, else
--     by vrhand.PITCH)
--   vrhand.aimFromGrip(q) -> quat: a right grip turned like an Index aim pose (constant: other players' weapons)
--   vrhand.wrist(x, y, z, hq, left) -> x, y, z: the wrist, from the grip's position and the hand frame
--   vrhand.gripFromAim(x, y, z, q, left) -> x, y, z, quat: an Index grip pose from an aim pose (the --vr-sim hands)
--   vrhand.levelGrip(yaw) -> quat: the grip of an Index held level, facing yaw (an untracked hand, vr.bodyPose)
local vrhand = {}

vrhand.PITCH = -55 -- the Index's grip-to-aim turn (degrees around the grip's X)
-- where the Index's aim pose starts, in the right hand's frame from the grip (meters): above the thumb, ahead
vrhand.AIM = { 0, 0.07, -0.085 }
-- the held weapon's grip point (weapons' Draw puts their grip at m's origin) from the aim pose, in the aim's frame:
-- below and behind the aim's start, so the weapon's handle passes through the fist around the controller's grip
-- (the aim starts 7 cm above the grip, toward the thumb). Your own weapon and other players' use it.
vrhand.WEAPON = { 0, -0.06, 0.05 }
-- the wrist from the grip's centre, in the right hand's frame: behind it and toward the back of the hand (+X on the
-- right hand; the left one is mirrored)
vrhand.WRIST = { 0.025, 0, 0.07 }

local pitchVar, yawVar, rollVar
if con and con.var then
  pitchVar = con.var({ name = 'cl_vr_hand_pitch', default = vrhand.PITCH, min = -180, max = 180,
    flags = { archive = true },
    help = 'VR: tilt of your drawn hands from the controller grip, degrees (lower: fingers point lower)' })
  yawVar = con.var({ name = 'cl_vr_hand_yaw', default = 0, min = -180, max = 180, flags = { archive = true },
    help = 'VR: turn of your drawn hands, degrees (positive: fingers turn inward, mirrored on the left hand)' })
  rollVar = con.var({ name = 'cl_vr_hand_roll', default = 0, min = -180, max = 180, flags = { archive = true },
    help = 'VR: twist of your drawn hands around the fingers, degrees (positive: palms turn down)' })
end

local rad = math.pi / 180

function vrhand.offset(left, pitch, yaw, roll)
  local m = left and -1 or 1
  return quat(pitch * rad, 1, 0, 0) * quat(m * yaw * rad, 0, 1, 0) * quat(m * roll * rad, 0, 0, 1)
end

-- the offset (own: the convars', else the default), rebuilt only when it changes
local cache = {}
local function current(left, own)
  local p, y, r = vrhand.PITCH, 0, 0
  if own then
    p = pitchVar and pitchVar:num() or p
    y = yawVar and yawVar:num() or y
    r = rollVar and rollVar:num() or r
  end
  local k = (left and 1 or 2) + (own and 2 or 0)
  local c = cache[k]
  if not c or c[1] ~= p or c[2] ~= y or c[3] ~= r then
    local q = vrhand.offset(left, p, y, r)
    c = { p, y, r, { q:unpack() } }
    cache[k] = c
  end
  return quat.pack(c[4][1], c[4][2], c[4][3], c[4][4])
end

function vrhand.fromGrip(q, left, own)
  return q * current(left, own)
end

function vrhand.aimFromGrip(q)
  return q * quat(vrhand.PITCH * rad, 1, 0, 0)
end

function vrhand.wrist(x, y, z, hq, left)
  local w = vrhand.WRIST
  local o = hq * vec3(left and -w[1] or w[1], w[2], w[3])
  return x + o.x, y + o.y, z + o.z
end

-- the inverse of the Index's grip-to-aim relation: an aim pose at x, y, z turned q gives this grip pose
function vrhand.gripFromAim(x, y, z, q, left)
  local hand = q -- the aim's orientation is the default hand frame's
  local g = hand * quat(-vrhand.PITCH * rad, 1, 0, 0)
  local a = vrhand.AIM
  local o = hand * vec3(left and -a[1] or a[1], a[2], a[3])
  return x - o.x, y - o.y, z - o.z, g
end

function vrhand.levelGrip(yaw)
  return quat(yaw, 0, 1, 0) * quat(-vrhand.PITCH * rad, 1, 0, 0)
end

return vrhand
