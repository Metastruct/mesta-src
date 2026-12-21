-- 3D pen: markers in the world that you grab and draw lines with, in the air and on surfaces, like the pens in
-- VRChat or the SteamVR Home marker. README.md in this addon has the controls, the wire format, the sync and the limits.
--
-- A pen is a prop (spawn list "Pen"; one floats by the weather station on dunes: pen.MAP). It is a ghost prop: no
-- gravity, it touches nothing, and when you let go it stays floating where it is. One player holds it at a time.
-- The strokes it draws belong to whoever drew them (not to the pen's owner).
--
-- This file is shared (server, client and the headless tests): constants, the colour codec, the palette, where a held
-- pen sits and where its tip is. The server halves are autorun/server/pen_objects.lua (the pens: grab, drop, colour)
-- and autorun/server/pen_strokes.lua (the strokes); the client halves are in autorun/client/.
local props = require 'shared.props'

local pen = _G.pen or {}
_G.pen = pen

-- strokes
pen.Q = 0.001              -- position quantum: 1 mm, i16 offsets from the stroke origin (+-32.7 m)
pen.MAX_STROKE_POINTS = 4000
pen.MAX_OFFSET = 30        -- metres from the origin before the client starts a continuation stroke
pen.MAX_REC_POINTS = 150   -- points in one record (a record fits one datagram)
pen.HEADER_BYTES = 24      -- what a stroke costs besides its points (the limits count 6 bytes a point on top)
pen.ERASE_RADIUS = 0.05
pen.WIDTHS = { 3, 6, 10, 16, 25, 40 } -- millimetres (u8 on the wire, 1..255)
pen.REACH = 12             -- metres from the drawer's eye a point may be (desktop surfaces up to 6 m, slack for lag)

-- the 16 colours of draw3d (the GMod prototype this pen grew from), offered as swatches around the colour wheel
pen.PALETTE = { '000000', '005500', '00aa00', '00ff00', '0000ff', '0055ff', '00aaff', '00ffff',
  'ff0000', 'ff5500', 'ffaa00', 'ffff00', 'ff00ff', 'ff55ff', 'ffaaff', 'ffffff' }

function pen.rgb565(r, g, b)
  local function c(v, m) return math.max(0, math.min(m, math.floor(v * m + 0.5))) end
  return c(r, 31) * 2048 + c(g, 63) * 32 + c(b, 31)
end

function pen.from565(v)
  return math.floor(v / 2048) % 32 / 31, math.floor(v / 32) % 64 / 63, v % 32 / 31
end

function pen.parseHex(s)
  local r, g, b = tostring(s):match('^#?(%x%x)(%x%x)(%x%x)$')
  if not r then return 0.9, 0.25, 0.16 end
  return tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255
end

function pen.hex565(s) return pen.rgb565(pen.parseHex(s)) end

function pen.bytes(count) return pen.HEADER_BYTES + 6 * count end

-- the pen itself. Its long axis is the local Z axis, the tip toward -Z; the prop's centre is the pen's middle.
pen.TIP = 0.082                 -- metres from the centre to the tip
pen.BOX = { 0.07, 0.07, 0.2 }   -- the collider (what E, the physics gun and the tools aim at): a bit fatter than the pen
pen.SIZE = 0.2                  -- the prop's size (a crate's, until the collider gets the pen's box)
pen.GRAB_RADIUS = 0.13          -- VR: a grip this close to the pen picks it up
pen.WIDTH = 10                  -- a new pen's stroke width, mm
pen.COLOR = pen.hex565('ff0000')
-- held on the desktop: from the eye, in view space (right, down, ahead), tip turned toward the crosshair
pen.HOLD_DESKTOP = { 0.17, -0.19, -0.42 }
pen.HOLD_YAW, pen.HOLD_PITCH = 0.3, 0.14
-- held in VR: from the controller's grip pose (OpenXR: -Z goes through the closed fist), in grip space
pen.HOLD_VR = { 0, -0.005, -0.045 }
pen.HAND_DESKTOP, pen.HAND_LEFT, pen.HAND_RIGHT = 0, 1, 2
-- how far a usercmd's VR pose may put the head from the feet and a hand from the head (metres): past that the
-- server doesn't believe it (no grab, the pen held as on the desktop), and pen.poseHand pulls the hand in
pen.HEAD_REACH, pen.HAND_REACH = 2.5, 1.5

pen.entry = pen.entry or props.add({ name = 'Pen', kind = 'crate', size = pen.SIZE, pen = true })

local function viewQ(yaw, pitch) return quat(yaw or 0, 0, 1, 0) * quat(pitch or 0, 1, 0, 0) end

-- a desktop holder's pen: from their eye and view angles. Returns the centre x, y, z and the rotation (a quat)
function pen.desktopPose(ex, ey, ez, yaw, pitch)
  local q = viewQ(yaw, pitch)
  local h = pen.HOLD_DESKTOP
  local o = q * vec3(h[1], h[2], h[3])
  return ex + o.x, ey + o.y, ez + o.z, q * quat(pen.HOLD_YAW, 0, 1, 0) * quat(pen.HOLD_PITCH, 1, 0, 0)
end

-- a VR holder's pen: from the grip pose of the hand that holds it (world position and rotation)
function pen.handPose(hx, hy, hz, q)
  local h = pen.HOLD_VR
  local o = q * vec3(h[1], h[2], h[3])
  return hx + o.x, hy + o.y, hz + o.z, q
end

-- v scaled down to length m at most
local function clampLen(x, y, z, m)
  local l = math.sqrt(x * x + y * y + z * z)
  if l > m then local k = m / l return x * k, y * k, z * k end
  return x, y, z
end

-- is this hand of a usercmd/snapshot pose within reach (head near the feet, hand near the head)?
function pen.handInReach(pose, hand)
  local b = hand == pen.HAND_LEFT and 7 or 14
  local hx, hy, hz = pose[1], pose[2], pose[3]
  if hx * hx + hy * hy + hz * hz > pen.HEAD_REACH * pen.HEAD_REACH then return false end
  local dx, dy, dz = pose[b + 1] - hx, pose[b + 2] - hy, pose[b + 3] - hz
  return dx * dx + dy * dy + dz * dz <= pen.HAND_REACH * pen.HAND_REACH
end

-- a hand's grip pose from a usercmd/snapshot pose (proto.writePose: head, left, right; positions from the feet),
-- pulled in to pen.HAND_REACH from the head (and the head to pen.HEAD_REACH from the feet)
function pen.poseHand(pose, hand, fx, fy, fz)
  local b = hand == pen.HAND_LEFT and 7 or 14
  local qx, qy, qz, qw = pose[b + 4], pose[b + 5], pose[b + 6], pose[b + 7]
  local l = math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw)
  if l < 1e-6 then qx, qy, qz, qw, l = 0, 0, 0, 1, 1 end
  local hx, hy, hz = clampLen(pose[1], pose[2], pose[3], pen.HEAD_REACH)
  local dx, dy, dz = clampLen(pose[b + 1] - pose[1], pose[b + 2] - pose[2], pose[b + 3] - pose[3], pen.HAND_REACH)
  return fx + hx + dx, fy + hy + dy, fz + hz + dz, quat.pack(qx / l, qy / l, qz / l, qw / l)
end

-- where the tip of a pen at (x, y, z, q) is
function pen.tipOf(x, y, z, q)
  local o = q * vec3(0, 0, -pen.TIP)
  return x + o.x, y + o.y, z + o.z
end

return pen
