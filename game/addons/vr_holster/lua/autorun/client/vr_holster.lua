-- VR holster behind the head: one weapon rides behind your head (cl_vr_holster, saved; the blink weapon at first).
-- Reach behind your head with the right hand (behind the plane of your face, within holster.depth m (0.35) of it and
-- holster.reach m (0.45) of the head) and a small tag shows in front of you, with a buzz in the hand:
--   grip, empty hand (Hands)            take the holstered weapon
--   grip, holding the holstered weapon  put it back (empty hand)
--   grip, holding another weapon        holster that one instead (empty hand); the one that was there goes back to
--                                       the weapon list (main menu: Weapons)
-- Letting go of a grip you squeezed elsewhere while the hand is behind your head holsters the same way (reach back
-- holding grip, let go), unless you carry a prop. The grip there doesn't reach +use. The holstered weapon is left out
-- of the main menu's weapon list (hook WeaponHidden). Weapons go in the right hand only, as everywhere in mesta.
-- Selecting goes through cl.setWeapon, the same path as the weapon menu, so the server needs nothing new.
-- API: holster.weapon() -> the weapon def behind your head or nil; holster.inZone() -> the hand is in the slot;
-- holster.set(name or nil). Desktop players have no holster: blink is in the weapon list like every weapon.
local vr = require 'client.vr'
local cl = require 'client.game'
local worldtext = require 'client.worldtext'

local slotVar = con.var({ name = 'cl_vr_holster', default = 'blink', flags = { archive = true },
  help = 'VR: the weapon behind your head ("" for none). Reach behind your head with the right hand and squeeze grip' })

holster = {
  depth = 0.35, -- meters behind the plane of the face
  reach = 0.45, -- meters from the head
  below = 0.25, -- how far below the head (meters) the hand may be
}

local HAND = 'hand/right'

function holster.weapon()
  local w = weapons.byName[slotVar.value]
  if w and w.name ~= 'hands' then return w end
end

function holster.set(name) slotVar:set(name or '') end

-- is the right hand behind the head? (both in the room's coordinates, so turning doesn't matter)
function holster.inZone()
  if not vr.enabled then return false end
  local h = lovr.headset
  if not h.isTracked('head') or not h.isTracked(HAND) then return false end
  local hx, hy, hz, a, ax, ay, az = h.getPose('head')
  local x, y, z = h.getPose(HAND)
  local rx, ry, rz = x - hx, y - hy, z - hz
  local f = quat(a, ax, ay, az) * vec3(0, 0, -1)
  local fl = math.sqrt(f.x * f.x + f.z * f.z)
  if fl < 1e-3 then return false end
  local behind = -(rx * f.x + rz * f.z) / fl
  return behind > 0.02 and behind < holster.depth and rx * rx + ry * ry + rz * rz < holster.reach ^ 2
    and ry > -holster.below
end

local function vibrate(strength, duration)
  if lovr.headset.vibrate then pcall(lovr.headset.vibrate, HAND, strength, duration) end
end

local function holding()
  local w = weapons.byId[cl.weapon]
  return w and w.name ~= 'hands' and w or nil
end

-- what the grip does here now: 'take', 'back' or 'swap', and the weapon it's about
local function plan()
  local cur, hw = holding(), holster.weapon()
  if not cur then return hw and 'take' or nil, hw end
  if cur == hw then return 'back', cur end
  return 'swap', cur
end

local function act()
  local what, w = plan()
  local hands = weapons.byName.hands
  if what == 'take' then
    cl.setWeapon(w.id)
  elseif what == 'back' then
    cl.setWeapon(hands.id)
  elseif what == 'swap' then
    holster.set(w.name)
    cl.setWeapon(hands.id)
  else
    return false
  end
  vibrate(0.6, 0.06)
  hook.Run('VRHolster', what, w)
  return true
end
holster.act = act -- for tests

local taken = false -- this grip press was ours: its release is too
local gripOutside = false -- the grip was squeezed outside the slot (it went to +use)

hook.Add('VRButton', 'vr_holster', function(device, button, down)
  if device ~= HAND or button ~= 'grip' then return end
  if down then
    if not cl.dead and holster.inZone() then
      act()
      taken = true
      return true
    end
    gripOutside = true
    return
  end
  if taken then taken = false return true end
  -- let go behind the head after squeezing elsewhere: holster what you hold (not while carrying a prop)
  if gripOutside and not cl.dead and not cl.held and holding() and holster.inZone() then act() end
  gripOutside = false
end)

local inZone = false
hook.Add('Think', 'vr_holster', function()
  local now = vr.enabled and not cl.dead and holster.inZone()
  if now and not inZone then vibrate(0.25, 0.03) end
  inZone = now
end)

-- the holstered weapon stays out of the weapon list (client/menus.lua)
hook.Add('WeaponHidden', 'vr_holster', function(w)
  if vr.enabled and w == holster.weapon() then return true end
end)

-- the cue: a small tag low in front of you while the hand is in the slot
local LABEL = { take = 'grip: take %s', back = 'grip: put back %s', swap = 'grip: holster %s' }
hook.Add('PostDrawOpaque', 'vr_holster', function(pass)
  if not inZone or not vr.enabled then return end
  local what, w = plan()
  local x, y, z = vr.worldPose('head')
  if not x then return end
  local yaw = vr.turn + vr.headYaw
  local fx, fz = -math.sin(yaw), -math.cos(yaw)
  local px, py, pz = x + fx * 0.55, y - 0.2, z + fz * 0.55
  pass:push('state')
  pass:setShader()
  pass:setBlendMode('alpha', 'alphamultiply')
  pass:setDepthTest('none')
  -- the icon over the tag: a ring with a dot, facing you
  pass:setColor(0.4, 0.85, 1, 0.9)
  pass:torus(mat4(px, py + 0.04, pz):rotate(yaw, 0, 1, 0):scale(0.03, 0.03, 0.004), 32, 6)
  pass:sphere(px, py + 0.04, pz, 0.005)
  local text = what and LABEL[what]:format(w.print or w.name) or 'holster: empty'
  worldtext.draw(pass, text, px, py, pz, 0.022, yaw, 0.85, 0.95, 1, 0.95)
  pass:pop('state')
end)
