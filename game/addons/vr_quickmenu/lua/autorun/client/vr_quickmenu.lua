-- VR quick menu: double-tap the mic button (left X on Touch, left A on Index) and hold the second tap. Six labels
-- appear around your hand where the hold started, one at each end of the controller's three axes (+X right, -X left,
-- +Y up, -Y down, -Z forward, +Z back toward you). Turning the controller turns the display, so you can read the
-- labels that were behind it, but only moving the hand chooses: move it about 9 cm (quickmenu.threshold) from where
-- the hold started toward a label and that label lights up; let go of the button to run it. Back in the middle,
-- letting go does nothing.
--
-- The mic: the first tap mutes or unmutes as always, at once (no delay on the mic button). The second press, within
-- quickmenu.doubleTap s (0.35) of a short first tap, opens the menu instead of reaching the mic and puts the mic back
-- the way it was before the first tap. So a double tap never leaves the mic changed (in push to talk the first tap
-- talks for as long as it is held, like any tap).
--
-- Default entries: up Menu (gamemenu), down Mute / Unmute, right Flashlight, left Undo, forward Blink (selects the
-- blink weapon), back Last weapon (lastinv).
-- API (client; addons and minigames):
--   quickmenu.set(dir, { label = 'Text' or function() return 'Text' end, action = function() ... end })
--   quickmenu.set(dir, nil)      remove an entry        quickmenu.get(dir) -> entry
--     dir: '+x', '-x', '+y', '-y', '+z', '-z', or 'right', 'left', 'up', 'down', 'back', 'forward'
--   hook VRQuickMenu(entries): runs each time the menu opens with a copy of the six entries (dir -> entry); change,
--     add or remove entries in it for this opening only (a minigame offering its own actions while it runs)
--   hook VRQuickMenuChose(dir, entry): after an entry ran
--   quickmenu.open(device), quickmenu.close(run): open at a hand / close it (run: run the lit entry); tests use them
--   quickmenu.state: nil, or { dir = the lit direction or nil, ... } while open
local vr = require 'client.vr'
local cl = require 'client.game'
local voice = require 'client.voice'
local worldtext = require 'client.worldtext'
local sounds = require 'client.sounds'
local notify = require 'client.notify'

quickmenu = {
  threshold = 0.09, -- meters of hand movement to light a label
  axisLength = 0.14, -- where the labels sit
  doubleTap = 0.35, -- seconds from the first tap's release to the second press
  tapLength = 0.4, -- a first press longer than this is a hold, not a tap
  entries = {},
  state = nil,
}

local DIRS = { '+x', '-x', '+y', '-y', '+z', '-z' }
local ALIAS = { right = '+x', left = '-x', up = '+y', down = '-y', back = '+z', forward = '-z' }
local AXIS = { ['+x'] = { 1, 0, 0 }, ['-x'] = { -1, 0, 0 }, ['+y'] = { 0, 1, 0 }, ['-y'] = { 0, -1, 0 },
  ['+z'] = { 0, 0, 1 }, ['-z'] = { 0, 0, -1 } }
local COLOR = { x = { 1, 0.45, 0.4 }, y = { 0.5, 1, 0.5 }, z = { 0.5, 0.7, 1 } }

local function dirName(dir)
  dir = ALIAS[dir] or dir
  assert(AXIS[dir], 'quickmenu: direction must be +x, -x, +y, -y, +z, -z (or right, left, up, down, back, forward)')
  return dir
end

function quickmenu.set(dir, entry)
  dir = dirName(dir)
  if entry ~= nil then
    assert(type(entry) == 'table' and type(entry.action) == 'function', 'quickmenu.set: entry needs an action function')
  end
  quickmenu.entries[dir] = entry
end
function quickmenu.get(dir) return quickmenu.entries[dirName(dir)] end

local function labelOf(e)
  if type(e.label) == 'function' then
    local ok, s = pcall(e.label)
    return ok and tostring(s) or '?'
  end
  return tostring(e.label or '?')
end

quickmenu.set('up', { label = 'Menu', action = function() con.exec('gamemenu') end })
quickmenu.set('down', { label = function() return voice.isMuted() and 'Unmute' or 'Mute' end,
  action = function() voice.setMuted(not voice.isMuted()) end })
quickmenu.set('right', { label = 'Flashlight', action = function() con.exec('flashlight') end })
quickmenu.set('left', { label = 'Undo', action = function() con.exec('undo') end })
quickmenu.set('forward', { label = 'Blink', action = function()
  local w = weapons.byName.blink
  if w then cl.setWeapon(w.id) end
end })
quickmenu.set('back', { label = 'Last weapon', action = function() con.exec('lastinv') end })

local function vibrate(device, strength, duration)
  if lovr.headset and lovr.headset.vibrate then pcall(lovr.headset.vibrate, device, strength, duration) end
end

-- open at a hand: remembers where it is now (in the room, so walking with the stick doesn't move the choice)
function quickmenu.open(device)
  device = device or 'hand/left'
  if not vr.enabled or not lovr.headset.isTracked(device) then return false end
  local x, y, z = lovr.headset.getPose(device)
  local entries = {}
  for _, d in ipairs(DIRS) do entries[d] = quickmenu.entries[d] end
  hook.Run('VRQuickMenu', entries)
  quickmenu.state = { device = device, x = x, y = y, z = z, entries = entries, dir = nil, opened = lovr.timer.getTime() }
  vibrate(device, 0.25, 0.04)
  sounds.play('select')
  return true
end

function quickmenu.close(run)
  local st = quickmenu.state
  quickmenu.state = nil
  if not st then return end
  local e = st.dir and st.entries[st.dir]
  if run and e then
    notify.click()
    local ok, err = pcall(e.action)
    if not ok then con.print('quickmenu: ' .. tostring(err)) end
    hook.Run('VRQuickMenuChose', st.dir, e)
  end
end

-- the controller's current orientation in the room
local function handQuat(device)
  local _, _, _, a, ax, ay, az = lovr.headset.getPose(device)
  return quat(a, ax, ay, az)
end

-- which label the hand moved toward: the displacement from the start, along the axes as they are drawn now
local function update()
  local st = quickmenu.state
  if not st then return end
  if not lovr.headset.isTracked(st.device) then return end
  local x, y, z = lovr.headset.getPose(st.device)
  local dx, dy, dz = x - st.x, y - st.y, z - st.z
  st.offset = { dx, dy, dz }
  local q = handQuat(st.device)
  local best, bestDot = nil, quickmenu.threshold
  for _, dir in ipairs(DIRS) do
    if st.entries[dir] then
      local a = AXIS[dir]
      local wa = q * vec3(a[1], a[2], a[3])
      local dot = dx * wa.x + dy * wa.y + dz * wa.z
      if dot > bestDot then best, bestDot = dir, dot end
    end
  end
  if best ~= st.dir then
    st.dir = best
    if best then vibrate(st.device, 0.4, 0.03) sounds.play('select') end
  end
end

hook.Add('Think', 'vr_quickmenu', update)

---------------------------------------------------------------------------
-- the mic button: first tap as usual, second press opens the menu
---------------------------------------------------------------------------
local tap -- { pressed = time, mutedBefore, released = time or nil }
local taken -- device .. button whose press opened the menu (its release closes it)

hook.Add('VRButton', 'vr_quickmenu', function(device, button, down, action)
  local key = device .. ' ' .. button
  if not down then
    if taken == key then
      taken = nil
      quickmenu.close(true)
      return true
    end
    if action == '+voicerecord' and tap and not tap.released then tap.released = lovr.timer.getTime() end
    return
  end
  if action ~= '+voicerecord' or taken then return end
  local now = lovr.timer.getTime()
  if tap and tap.released and now - tap.released <= quickmenu.doubleTap
    and tap.released - tap.pressed <= quickmenu.tapLength then
    -- the second tap: undo what the first one did to the mic, open the menu at this hand
    if voice.isMuted() ~= tap.mutedBefore then voice.setMuted(tap.mutedBefore) end
    tap = nil
    if quickmenu.open(device) then taken = key end
    return true -- the release is taken too: taken is set, or nothing pressed the mic
  end
  tap = { pressed = now, mutedBefore = voice.isMuted() }
end)

---------------------------------------------------------------------------
-- drawing: the axes at the start point, turned like the controller, labels at their ends facing you
---------------------------------------------------------------------------
hook.Add('PostDrawOpaque', 'vr_quickmenu', function(pass)
  local st = quickmenu.state
  if not st or not vr.enabled then return end
  local cx, cy, cz = vr.roomToWorld(st.x, st.y, st.z)
  local turn = quat(vr.turn, 0, 1, 0)
  local q = turn * handQuat(st.device)
  local hx, hy, hz = vr.worldPose('head')
  pass:push('state')
  pass:setShader()
  pass:setBlendMode('alpha', 'alphamultiply')
  pass:setDepthTest('none') -- in front of everything, even the hand
  local L = quickmenu.axisLength
  pass:setColor(1, 1, 1, 0.8)
  pass:sphere(cx, cy, cz, 0.008)
  -- where the hand is now, relative to the start
  if st.offset then
    local o = turn * vec3(st.offset[1], st.offset[2], st.offset[3])
    pass:setColor(1, 0.9, 0.4, 0.9)
    pass:sphere(cx + o.x, cy + o.y, cz + o.z, 0.01)
    pass:setColor(1, 0.9, 0.4, 0.35)
    pass:capsule(vec3(cx, cy, cz), vec3(cx + o.x, cy + o.y, cz + o.z), 0.002)
  end
  for _, dir in ipairs(DIRS) do
    local e = st.entries[dir]
    local a = AXIS[dir]
    local v = q * vec3(a[1], a[2], a[3])
    local col = COLOR[dir:sub(2)]
    local lit = st.dir == dir
    local alpha = e and (lit and 1 or 0.55) or 0.15
    pass:setColor(col[1], col[2], col[3], alpha)
    local ex, ey, ez = cx + v.x * L, cy + v.y * L, cz + v.z * L
    pass:capsule(vec3(cx + v.x * 0.012, cy + v.y * 0.012, cz + v.z * 0.012), vec3(ex, ey, ez), lit and 0.004 or 0.0022)
    if e then
      local lx, ly, lz = cx + v.x * (L + 0.03), cy + v.y * (L + 0.03), cz + v.z * (L + 0.03)
      local yaw = hx and math.atan2(hx - lx, hz - lz) or 0
      if lit then
        worldtext.draw(pass, labelOf(e), lx, ly, lz, 0.032, yaw, 1, 0.9, 0.35, 1)
      else
        worldtext.draw(pass, labelOf(e), lx, ly, lz, 0.024, yaw, 0.92, 0.92, 0.95, 0.85)
      end
    end
  end
  pass:pop('state')
end)
