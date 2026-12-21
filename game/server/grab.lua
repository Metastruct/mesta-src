-- Carrying props: hands (+use) and the physics gun addon share this. Server authoritative.
-- A held prop stays a normal dynamic body (so it still hits walls and other props); every tick its velocity is
-- set to move it to the hold point in front of the holder's eye, and its angular velocity to keep its rotation
-- relative to the holder's view (yaw and pitch: it turns as they look around). While held its tag is 'held': player movement ignores it (nobody can
-- stand on or shove people with a carried prop) and it passes through player capsules.
--
--   grab.trace(p, range)               -> prop, distance, hit x, y, z   (first thing on the view ray, if a prop)
--   grab.start(p, prop, mode, opts)    -> true | false, reason        mode 'hands' or 'physgun'; opts.point = {x,y,z}
--                                         (hooks PhysgunPickup / AllowPlayerPickup(p, prop) may refuse: 'protected')
--   grab.stop(p, vx, vy, vz)           drop (optionally with a throw velocity)
--   grab.freeze(prop, frozen)          physics gun freeze / unfreeze
--   grab.rotate(p, dyaw, dpitch)       turn the held prop (radians, around the view's up / right axis)
--   grab.update(p, dt)                 called every tick by the server
--   p.held = { prop, mode, dist, offset (grab point in prop space), relQ (rotation relative to the view), weapon }
local pm = require 'shared.pmove'
local con = require 'shared.convar'
local util = require 'shared.util'

local grab = {}
local sv

-- LÖVR's math values are immutable (q * r, q * vector); these are the few helpers it doesn't have
local function qnorm(q)
  local l = math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
  if l < 1e-9 then return quaternion.pack(0, 0, 0, 1) end
  return quaternion.pack(q.x / l, q.y / l, q.z / l, q.w / l)
end
local function qconj(q) return quaternion.pack(-q.x, -q.y, -q.z, q.w) end
grab.qnorm, grab.qconj = qnorm, qconj
-- the holder's view rotation (yaw around world up, then pitch around the view's right axis)
local function viewQ(yaw, pitch) return quat(yaw or 0, 0, 1, 0) * quat(pitch or 0, 1, 0, 0) end
grab.viewQ = viewQ

grab.HANDS_RANGE = 2.2      -- how far +use reaches
grab.HANDS_MAX_MASS = 35    -- kg, like GMod's hands
grab.HANDS_BREAK = 1.5      -- hands let go when the prop is pushed this far from the hold point
grab.PHYSGUN_RANGE = 4096
grab.ROTATE_SPEED = 0.006 -- radians per mouse count, reload + mouse (hands and physics gun)

local debug = con.var({ name = 'sv_grab_debug', default = 0, help = 'Print why carried props get dropped' })
local function dbg(p, fmt, ...) if debug:bool() then con.printf('[grab] %s: ' .. fmt, p.name, ...) end end

function grab.init(server) sv = server end
grab.dbg = dbg

local function eye(p)
  return pm.aimOrigin(p.state, p) -- p.aimx/y/z: the VR hand, from the last usercmd
end

function grab.propOf(collider)
  if not collider or collider:isDestroyed() then return nil end
  local pr = collider:getUserData()
  if type(pr) == 'table' and pr.collider == collider then return pr end
end

function grab.trace(p, range)
  local ox, oy, oz = eye(p)
  local dx, dy, dz = util.viewDir(p.yaw or 0, p.pitch or 0)
  local c, _, hx, hy, hz = sv.world:raycast(ox, oy, oz, ox + dx * range, oy + dy * range, oz + dz * range, 'world prop ghost')
  local pr = grab.propOf(c)
  if not pr then return nil end
  return pr, math.sqrt((hx - ox) ^ 2 + (hy - oy) ^ 2 + (hz - oz) ^ 2), hx, hy, hz
end

-- where the prop's center should be for the holder's current view
function grab.target(p)
  local h = p.held
  local ox, oy, oz = eye(p)
  local dx, dy, dz = util.viewDir(p.yaw or 0, p.pitch or 0)
  local tx, ty, tz = ox + dx * h.dist, oy + dy * h.dist, oz + dz * h.dist
  local r = viewQ(p.yaw, p.pitch) * h.relQ
  local o = r * vec3(h.offset[1], h.offset[2], h.offset[3])
  return tx - o.x, ty - o.y, tz - o.z, r
end

function grab.start(p, pr, mode, opts)
  opts = opts or {}
  if pr.heldBy then return false, 'held by someone else' end
  -- PhysgunPickup(p, prop) for the physics gun, AllowPlayerPickup(p, prop) for hands: false refuses (GMod's names;
  -- addons/propprotect: someone else's prop)
  if hook.Run(mode == 'physgun' and 'PhysgunPickup' or 'AllowPlayerPickup', p, pr) == false then
    return false, 'protected'
  end
  local c = pr.collider
  if mode == 'hands' then
    if pr.frozen then return false, 'frozen' end
    if c:getMass() > grab.HANDS_MAX_MASS then return false, 'too heavy' end
  end
  if p.held then grab.stop(p) end
  if pr.frozen then grab.freeze(pr, false) end
  local x, y, z, a, ax, ay, az = c:getPose()
  local q = quat(a, ax, ay, az)
  local relQ = qnorm(qconj(viewQ(p.yaw, p.pitch)) * q)
  local ox, oy, oz = eye(p)
  local h = { prop = pr, mode = mode, relQ = relQ, weapon = p.weapon }
  if mode == 'hands' then
    h.offset = { 0, 0, 0 }
    h.dist = 0.9 + pr.size * 0.75
  else
    local pt = opts.point or { x, y, z }
    local lo = qconj(q) * vec3(pt[1] - x, pt[2] - y, pt[3] - z)
    h.offset = { lo.x, lo.y, lo.z }
    h.dist = math.max(1, math.sqrt((pt[1] - ox) ^ 2 + (pt[2] - oy) ^ 2 + (pt[3] - oz) ^ 2))
  end
  c:setGravityScale(0)
  if not pr.ghost then c:setTag('held') end -- a carried ghost still touches nothing
  c:setAwake(true)
  pr.heldBy = p
  p.held = h
  hook.Run('PlayerPickup', p, pr, mode)
  return true
end

function grab.stop(p, vx, vy, vz)
  local h = p.held
  if not h then return end
  dbg(p, 'stop (%s)', vx and 'throw' or 'drop')
  p.held = nil
  local pr = h.prop
  pr.heldBy = nil
  local c = pr.collider
  if c:isDestroyed() then return end
  c:setGravityScale(pr.ghost and 0 or 1)
  c:setTag(pr.ghost and 'ghost' or 'prop')
  c:setAwake(true)
  if vx then
    c:setLinearVelocity(vx, vy, vz)
  else
    -- a plain drop shouldn't fling the prop with the speed it had while being steered
    local lx, ly, lz = c:getLinearVelocity()
    local speed = math.sqrt(lx * lx + ly * ly + lz * lz)
    local max = h.mode == 'hands' and 4 or 30
    if speed > max then c:setLinearVelocity(lx / speed * max, ly / speed * max, lz / speed * max) end
    local wx, wy, wz = c:getAngularVelocity()
    local spin = math.sqrt(wx * wx + wy * wy + wz * wz)
    if spin > 6 then c:setAngularVelocity(wx / spin * 6, wy / spin * 6, wz / spin * 6) end
  end
  hook.Run('PlayerDrop', p, pr, vx ~= nil)
end

function grab.freeze(pr, frozen)
  if pr.heldBy then grab.stop(pr.heldBy) end
  local c = pr.collider
  pr.frozen = frozen or nil
  c:setLinearVelocity(0, 0, 0)
  c:setAngularVelocity(0, 0, 0)
  c:setKinematic(frozen and true or false)
  c:setAwake(true)
end

function grab.rotate(p, dyaw, dpitch)
  local h = p.held
  if not h then return end
  -- relQ is relative to the view, so turns around the view's up and right axes (what the mouse moves on
  -- screen) are both plain left-multiplications here
  h.relQ = qnorm(quat(dyaw, 0, 1, 0) * quat(dpitch, 1, 0, 0) * h.relQ)
end

function grab.update(p, dt)
  local h = p.held
  if not h then return end
  local pr = h.prop
  local c = pr.collider
  if c:isDestroyed() or p.state.dead or not p.ready then dbg(p, 'dead or gone') return grab.stop(p) end
  if h.mode ~= 'hands' and p.weapon ~= h.weapon then dbg(p, 'switched weapon') return grab.stop(p) end
  local tx, ty, tz, r = grab.target(p)
  local x, y, z = c:getPosition()
  local ex, ey, ez = tx - x, ty - y, tz - z
  local err = math.sqrt(ex * ex + ey * ey + ez * ez)
  -- hands let go only when the prop stays stuck (a quick flick of the view is fine)
  h.blocked = err > grab.HANDS_BREAK and (h.blocked or 0) + dt or 0
  if h.mode == 'hands' and h.blocked > 0.3 then
    dbg(p, 'blocked: %.2f m from hold point (prop %.2f %.2f %.2f, target %.2f %.2f %.2f)', err, x, y, z, tx, ty, tz)
    return grab.stop(p)
  end
  -- move most of the way there this tick, capped
  local max = h.mode == 'hands' and 20 or 60
  local k = 0.6 / dt
  local vx, vy, vz = ex * k, ey * k, ez * k
  local speed = math.sqrt(vx * vx + vy * vy + vz * vz)
  if speed > max then vx, vy, vz = vx / speed * max, vy / speed * max, vz / speed * max end
  c:setLinearVelocity(vx, vy, vz)
  -- and turn toward the held rotation
  local _, _, _, a, ax, ay, az = c:getPose()
  local d = qnorm(r * qconj(quat(a, ax, ay, az)))
  if d.w < 0 then d = quaternion.pack(-d.x, -d.y, -d.z, -d.w) end -- shortest way round
  local angle, rx, ry, rz = quaternion.toangleaxis(quaternion.pack(d.x, d.y, d.z, math.min(1, d.w)))
  local w = util.clamp(angle * 0.5 / dt, -30, 30)
  c:setAngularVelocity(rx * w, ry * w, rz * w)
  c:setAwake(true)
end

-- held prop offset from where it should be (sent to the holder, so their smooth local drawing still shows it
-- stuck behind a wall)
function grab.error(p)
  local h = p.held
  if not h then return 0, 0, 0 end
  local tx, ty, tz = grab.target(p)
  local x, y, z = h.prop.collider:getPosition()
  return x - tx, y - ty, z - tz
end

return grab
