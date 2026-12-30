-- Source-style binds: "bind key command", +action/-action buttons, mouse look.
local con = require 'shared.convar'

local input = {
  binds = {},
  actions = {},     -- '+forward' etc -> true while held
  yaw = 0,
  pitch = 0,
  captured = false,
}

local sensitivity = con.var({ name = 'sensitivity', default = 2.5, flags = { archive = true }, help = 'Mouse sensitivity' })
local m_pitch = con.var({ name = 'm_pitch', default = 0.022, flags = { archive = true }, help = 'Mouse pitch factor (negative inverts)' })
local m_yaw = con.var({ name = 'm_yaw', default = 0.022, flags = { archive = true }, help = 'Mouse yaw factor' })
input.zoom = 1 -- set by camera weapon (fov scale)

-- Speed of a tracked VR hand in the world (m/s): an exponential moving average of the raw pose
-- deltas (headset space, so walking does not count). VR melee weapons stab while the hand is
-- swung hard and not while it is held still (knife stab semantics); 0 on desktop.
local hsLast = {}
function input.handSpeed(device)
  device = device or 'hand/right'
  local h = lovr.headset
  local px, py, pz
  if h and h.isTracked and h.isTracked(device) then px, py, pz = h.getPose(device) end
  local now = lovr.timer.getTime()
  local e = hsLast[device]
  if not px then hsLast[device] = nil return 0 end
  if not e then hsLast[device] = { px, py, pz, now, 0 } return 0 end
  local dt = now - e[4]
  local speed = e[5]
  if dt > 0.004 then
    local inst = math.sqrt((px - e[1]) ^ 2 + (py - e[2]) ^ 2 + (pz - e[3]) ^ 2) / dt
    speed = inst > speed and speed + (inst - speed) * 0.6 or speed + (inst - speed) * 0.15
    hsLast[device] = { px, py, pz, now, speed }
  end
  return speed
end
input.SWING_SPEED = 2.5 -- m/s: above this the hand is "moved hard" and a VR melee swing stabs

input.defaults = {
  w = '+forward', s = '+back', a = '+moveleft', d = '+moveright',
  space = '+jump', lshift = '+speed', lctrl = '+duck', e = '+use', r = '+reload',
  mouse1 = '+attack', mouse2 = '+attack2',
  ['1'] = 'slot1', ['2'] = 'slot2', ['3'] = 'slot3', ['4'] = 'slot4', ['5'] = 'slot5', ['6'] = 'slot6',
  mwheelup = 'invprev', mwheeldown = 'invnext', q = '+menu',
  mouse4 = 'lastinv', mouse5 = 'lastinv',
  t = 'messagemode', y = 'messagemode', k = '+voicerecord', tab = '+showscores', f = 'flashlight',
  f3 = 'toggle thirdperson', f6 = 'toggle net_graph 0 1 2 3', f12 = 'screenshot',
  delete = 'kill', v = 'noclip', z = 'undo', c = 'gamemenu',
}

-- what a key does that is bound to nothing ('unbind' leaves it that way; bind g "" makes it do nothing)
input.unbound = { g = 'drop' }

-- bump when the defaults change: a config.cfg saved with an older version gets the new defaults
input.BINDS_VERSION = 4
input.loadedBindsVersion = nil
con.cmd('binds_version', function(args) input.loadedBindsVersion = tonumber(args[1]) end, 'Set by config.cfg')

function input.resetBinds()
  input.binds = {}
  for k, v in pairs(input.defaults) do input.binds[k] = v end
end
input.resetBinds()

function input.down(action) return input.actions[action] == true end

-- returns true if handled
function input.press(key)
  local cmd = input.binds[key] or input.unbound[key]
  if not cmd or cmd == '' then return false end
  -- GMod-style: an addon can swallow a bind (the physics gun uses the wheel while holding something)
  if hook.Run('PlayerBindPress', cmd, key) == true then return true end
  if cmd:sub(1, 1) == '+' then
    input.actions[cmd] = true
    local c = con.cmds[cmd]
    if c then c.fn({}, '', 'bind') end
  else
    con.exec(cmd, 'bind')
  end
  return true
end

function input.release(key)
  local cmd = input.binds[key]
  if not cmd or cmd:sub(1, 1) ~= '+' then return end
  input.actions[cmd] = nil
  local minus = '-' .. cmd:sub(2)
  local c = con.cmds[minus]
  if c then c.fn({}, '', 'bind') end
end

function input.releaseAll() -- nobody let go of a key: input.releasing tells the -commands
  input.releasing = true
  for action in pairs(input.actions) do
    local minus = '-' .. action:sub(2)
    if con.cmds[minus] then con.cmds[minus].fn({}, '', 'bind') end
  end
  input.actions = {}
  input.releasing = false
end

-- Is the game window really the foreground window? GLFW (Windows) traps the cursor when the window is its thread's
-- active window, which a window started in the background can be without ever being in front: the cursor then stays
-- caught in a window that never got focus, so no focus-lost event releases it. Other platforms: whether it has the focus.
local foreground = function() return lovr.system.isWindowFocused() end
if package.config:sub(1, 1) == '\\' then
  local ffi = require 'ffi'
  pcall(ffi.cdef, 'void* GetForegroundWindow(void); void* GetActiveWindow(void);')
  local ok, user32 = pcall(ffi.load, 'user32')
  if ok then
    foreground = function()
      local active = user32.GetActiveWindow()
      return active ~= nil and active == user32.GetForegroundWindow()
    end
  end
end
input.isForeground = foreground

-- The mouse stays free until the player has clicked into the window since it came to the front (input.clicked, set by
-- lovr.mousepressed): a client that starts, or closes its chat, while somebody works in another program must not take it.
input.clicked = false

function input.capture(state)
  if state and not (input.clicked and foreground()) then state = false end -- capture when the player clicks into the window instead
  input.captured = state
  lovr.system.setMouseMode(state and 'relative' or 'normal')
  if not state then input.releaseAll() end
end

-- called every frame: let go of the mouse when another window came to the front without a focus-lost event
local checkAt = 0
function input.checkForeground()
  if not input.captured then return end
  local now = lovr.timer.getTime()
  if now < checkAt then return end
  checkAt = now + 0.25
  if not foreground() then input.capture(false) end
end

-- raw mouse movement and wheel clicks since the last usercmd (sent as cmd.mousex / mousey / wheel)
input.mouseX, input.mouseY, input.wheel = 0, 0, 0
-- whole counts go into the cmd; the fractions stay for the next one (no drift toward one direction)
local function whole(v) return v >= 0 and math.floor(v) or math.ceil(v) end
function input.takeMouse()
  local x, y, w = whole(input.mouseX), whole(input.mouseY), whole(input.wheel)
  input.mouseX, input.mouseY, input.wheel = input.mouseX - x, input.mouseY - y, input.wheel - w
  return x, y, w
end

function input.mousemoved(dx, dy)
  if not input.captured then return end
  input.mouseX, input.mouseY = input.mouseX + dx, input.mouseY + dy
  -- GMod-style: return true to keep the view still (physics gun rotation)
  if hook.Run('InputMouseApply', dx, dy) == true then return end
  local deg = math.pi / 180
  input.yaw = input.yaw - dx * sensitivity:num() * m_yaw:num() * deg * input.zoom
  input.pitch = input.pitch - dy * sensitivity:num() * m_pitch:num() * deg * input.zoom
  input.pitch = math.max(-1.55, math.min(1.55, input.pitch))
end

function input.mouseKey(button)
  return ({ 'mouse1', 'mouse2', 'mouse3', 'mouse4', 'mouse5' })[button] or ('mouse' .. button)
end

con.cmd('bind', function(args)
  local key = args[1]
  if not key then return con.print('bind <key> [command]') end
  key = key:lower()
  if not args[2] then return con.printf('"%s" = "%s"', key, input.binds[key] or input.unbound[key] or '') end
  input.binds[key] = table.concat(args, ' ', 2)
end, 'Bind a key to a command')

con.cmd('unbind', function(args) if args[1] then input.binds[args[1]:lower()] = nil end end, 'Unbind a key')
con.cmd('unbindall', function() input.binds = {} end, 'Remove all binds')
con.cmd('binds_default', function() input.resetBinds() end, 'Restore default binds')
con.cmd('bindlist', function()
  local keys = {}
  for k in pairs(input.binds) do keys[#keys + 1] = k end
  table.sort(keys)
  for _, k in ipairs(keys) do con.printf('%-10s %s', k, input.binds[k]) end
end, 'List binds')

con.cmd('toggle', function(args)
  local v = con.vars[args[1] or '']
  if not v then return con.print('toggle <convar> [values...]') end
  if #args <= 1 then v:set(v:bool() and '0' or '1') return end
  local values = { unpack(args, 2) }
  for i, val in ipairs(values) do
    if val == v.value then v:set(values[i % #values + 1]) return end
  end
  v:set(values[1])
end, 'Toggle a convar (or cycle through values)')

-- persisted with config.cfg
function input.saveLines()
  local keys = {}
  for k in pairs(input.binds) do keys[#keys + 1] = k end
  table.sort(keys)
  local out = { 'binds_version ' .. input.BINDS_VERSION, 'unbindall' }
  for _, k in ipairs(keys) do out[#out + 1] = string.format('bind "%s" "%s"', k, input.binds[k]) end
  return out
end

return input
