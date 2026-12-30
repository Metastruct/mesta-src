-- Client entry: lovr callbacks -> input, network, rendering, HUD, console.
local con = require 'shared.convar'
local vars = require 'shared.vars'
local proto = require 'shared.proto'
local weapons = require 'shared.weapons'
local ui = require 'client.ui'
local console = require 'client.console'
local input = require 'client.input'
local cl = require 'client.game'
local voice = require 'client.voice'
local sounds = require 'client.sounds'
local footsteps = require 'client.footsteps'
local sky = require 'client.sky'
local selenite = require 'lib.selenite'
local view = require 'client.view'
local hud = require 'client.hud'
local vr = require 'client.vr'
view.vr = vr
local worldui = require 'client.worldui'
worldui.init(view)
require('client.screens').init(view)
view.worldui = worldui
local worldtext = require 'client.worldtext'
local menus = require 'client.menus'

local autoconnect = con.var({ name = 'cl_autoconnect', default = 1, flags = { archive = true }, help = 'Connect to cl_defaultserver on startup' })
local defaultServer = con.var({ name = 'cl_defaultserver', default = 'localhost:' .. proto.DEFAULT_PORT, flags = { archive = true }, help = 'Server to auto-connect to' })
local autoshot = con.var({ name = 'cl_autoscreenshot', default = 0, help = 'Take a screenshot after N seconds (testing)' })
local botVar = con.var({ name = 'cl_bot', default = 0, help = 'Walk around, jump and shoot on its own (testing)' })
local autoquit = con.var({ name = 'cl_autoquit', default = 0, help = 'Quit after N seconds (testing)' })
local masterVolume = con.var({ name = 'volume', default = 1, min = 0, max = 1, flags = { archive = true }, help = 'Master volume' })
local fpsMax = con.var({ name = 'fps_max', default = 300, flags = { archive = true }, help = 'Frame rate cap (0 = none)' })

con.luaenv = setmetatable({ cl = cl, con = con, view = view, hud = hud }, { __index = _G })
require 'client.admin'
require 'client.notify'
require 'client.lifts'

local CONFIG = 'config.cfg'

local function saveConfig()
  if MESTA_NOCONFIG then return end
  con.save(CONFIG)
  local existing = lovr.filesystem.read(CONFIG) or ''
  lovr.filesystem.write(CONFIG, existing .. table.concat(input.saveLines(), '\n') .. '\n')
end

con.cmd('quit', function() lovr.event.quit() end, 'Quit')
con.cmds.exit = con.cmds.quit
con.cmd('host_writeconfig', function() saveConfig() con.print('saved ' .. CONFIG) end, 'Save config.cfg')
con.cmd('screenshot', function() view.wantScreenshot = true end, 'Save a screenshot')
con.cmd('clear', function() console.lines = {} console.segments = {} end, 'Clear console')
con.cmd('toggleconsole', function() console.toggle() end, 'Toggle console')

-- events that touch both view and hud
local viewShot = cl.events.shot
cl.events.shot = function(shooter, ...)
  viewShot(shooter, ...)
  local hit = select(7, ...)
  if shooter == cl.myId and hit == 2 then hud.hitmarker = lovr.timer.getTime() end
end
local viewDamage = cl.events.damage
cl.events.damage = function(victim, attacker, ...)
  viewDamage(victim, attacker, ...)
  if victim == cl.myId then hud.flash = 1; hud.hurt(attacker) end
end

---------------------------------------------------------------------------
function lovr.load(args)
  ui.init()
  sounds.init()
  footsteps.init()
  view.init()

  local build = lovr.filesystem.read('BUILD') -- written by CI builds
  con.print('mesta client - lovr ' .. table.concat({ lovr.getVersion() }, '.', 1, 3) .. (build and (', build ' .. build:gsub('%s', '')) or ''))
  con.loadDefaults('cfg/client_defaults.cfg')
  if not MESTA_NOCONFIG then
    con.load(CONFIG)
    if lovr.filesystem.isFile(CONFIG) and input.loadedBindsVersion ~= input.BINDS_VERSION then
      input.resetBinds()
      con.print('key binds reset to the new defaults (config.cfg was from an older version)')
    end
  end
  -- the Godot server took this address over on 2026-12-22; config.cfg files from before still name it
  if defaultServer.value == 'meta3.duckdns.org:27016' then defaultServer:set('meta3.duckdns.org:27020') end
  if lovr.filesystem.isFile('cfg/autoexec.cfg') then con.exec('exec autoexec') end

  -- +convar value / +connect host style command line
  local i, connectTo = 1, nil
  while i <= #args do
    local a = args[i]
    if a:sub(1, 1) == '+' then
      local parts = { a:sub(2) }
      i = i + 1
      while i <= #args and args[i]:sub(1, 1) ~= '+' and args[i]:sub(1, 1) ~= '-' do parts[#parts + 1] = args[i] i = i + 1 end
      if parts[1] == 'connect' then connectTo = parts[2] or defaultServer.value
      else con.exec(table.concat(parts, ' ')) end
    else
      i = i + 1
    end
  end

  -- after the command line and autoexec have had their say on the convars (voice_opus, voice_openmic...)
  voice.init()

  if connectTo then cl.connect(connectTo)
  elseif autoconnect:bool() then cl.connect(defaultServer.value) end

  hook.Run('Initialize')
end

function lovr.quit()
  saveConfig()
  cl.disconnect('quit')
end

-- an error ends the game (as without this handler), but the settings are kept and the server is told
function lovr.errhand(message)
  print(debug.traceback('Error:\n' .. tostring(message), 2))
  pcall(saveConfig)
  pcall(cl.disconnect, 'error')
  return function() return 1 end
end

function lovr.focus(focused)
  if not focused then
    input.capture(false)
    input.clicked = false
  end
end

local function uiOpen() return console.open or hud.chatOpen or menus.settings.open end

function lovr.keypressed(key, scancode, isrepeat)
  if key == '`' or key == 'f1' or scancode == 41 then -- 41 = the key left of 1 on most layouts
    console.toggle()
    input.releaseAll()
    input.capture(not console.open)
    return
  end
  if console.open then console.keypressed(key) return end
  if hud.chatOpen then hud.keypressed(key) if not hud.chatOpen then input.capture(true) end return end
  if menus.settings.open then menus.settingsKey(key) return end
  if isrepeat then return end
  if key == 'escape' then
    if hud.selector and hud.selector.open then hud.closeSelector() return end
    if worldui.closeAll() then return end -- menus in the world
    input.capture(not input.captured)
    return
  end
  input.press(key)
end

function lovr.keyreleased(key)
  if uiOpen() then return end
  input.release(key)
end

function lovr.textinput(text)
  if console.open then console.textinput(text)
  elseif hud.chatOpen then hud.textinput(text)
  elseif menus.settings.open then menus.textinput(text) end
end

function lovr.mousepressed(x, y, button)
  input.clicked = true
  if uiOpen() then return end
  if not input.captured then input.capture(true) return end
  input.press(input.mouseKey(button))
end

function lovr.mousereleased(x, y, button)
  input.release(input.mouseKey(button))
end

function lovr.mousemoved(x, y, dx, dy)
  if uiOpen() then return end
  input.mousemoved(dx, dy)
end

function lovr.wheelmoved(dx, dy)
  if console.open then console.wheelmoved(dx, dy) return end
  if uiOpen() then return end
  if input.captured then input.wheel = input.wheel + dy end -- fractional on touchpads; takeMouse keeps the rest
  local w = weapons.byId[cl.weapon]
  if w and w.name == 'camera' and input.down('+attack2') then
    view.cameraTargetZoom = math.max(0.1, math.min(1, (view.cameraTargetZoom or 1) * (dy > 0 and 0.85 or 1.18)))
    return
  end
  if dy > 0 then input.press('mwheelup') input.release('mwheelup')
  elseif dy < 0 then input.press('mwheeldown') input.release('mwheeldown') end
end

function lovr.filechanged(path)
  if path:match('^shaders/sky/') then
    local name = path:match('^shaders/sky/(.-)%.glsl$')
    sky.reload(name ~= 'common' and name or nil)
    con.print('reloaded ' .. path)
  end
end

-- holding the camera shows just the world: no crosshair, health, ammo, hints or net_graph (like GMod's
-- camera); chat, the scoreboard and the weapon switcher stay so you can talk and put it away
local cameraKeeps = { CHudChat = true, CHudScoreboard = true, CHudWeaponSelection = true, CHudGMod = true }
hook.Add('HUDShouldDraw', 'camera', function(name)
  if hud.camera and not cameraKeeps[name] then return false end
end)

local lastFrame = lovr.timer.getTime()
local lastVolume
function lovr.update(dt)
  input.checkForeground()
  if lovr.audio and masterVolume:num() ~= lastVolume then lastVolume = masterVolume:num() lovr.audio.setVolume(lastVolume) end
  -- camera weapon zoom
  local w = weapons.byId[cl.weapon]
  hud.camera = w and w.name == 'camera' and not cl.dead and cl.state == 'connected'
  local target = 1
  if hud.camera and input.down('+attack2') then target = view.cameraTargetZoom or 0.4 end
  view.cameraZoom = view.cameraZoom + (target - view.cameraZoom) * math.min(dt * 10, 1)
  hud.cameraZoom = view.cameraZoom
  input.zoom = view.cameraZoom
  hud.showpos = view.showpos:bool()
  if hud.flash then hud.flash = math.max(0, hud.flash - dt * 2) end

  local t = lovr.timer.getTime()
  if autoshot:num() > 0 and t > autoshot:num() then autoshot:set(0) view.wantScreenshot = true end
  if autoquit:num() > 0 and t > autoquit:num() then lovr.event.quit() end
  if botVar:bool() and cl.state == 'connected' then
    -- wander: walk forward, turn slowly, jump now and then, shoot when a player is near the crosshair
    input.actions['+forward'] = true
    input.actions['+jump'] = (t % 3) < 0.1 or cl.dead or nil
    cl.weapon = weapons.byName.pistol.id
    -- cl_bot 2: aim at the nearest player and shoot
    local target, best
    if botVar:int() >= 2 then
      local mx, my, mz = cl.localPosition()
      for id, p in pairs(cl.players) do
        if id ~= cl.myId and p.rx and not p.dead then
          local d = (p.rx - mx) ^ 2 + (p.rz - mz) ^ 2
          if not best or d < best then best, target = d, p end
        end
      end
      if target then
        local dx, dy, dz = target.rx - mx, target.ry + 1.2 - (my + 1.62), target.rz - mz
        input.yaw = math.atan2(-dx, -dz)
        input.pitch = math.atan2(dy, math.sqrt(dx * dx + dz * dz))
        input.actions['+forward'] = best > 64 or nil
      end
    end
    if not target then input.yaw = input.yaw + math.sin(t * 0.5 + (cl.myId or 0)) * dt * 1.2 end
    input.actions['+attack'] = (t % 0.4) < 0.2 or nil
  end

  vr.update(dt)
  worldui.update(dt)
  timer.update(t)
  selenite.pump() -- async HTTP/WS runtime (fastdl, photos); no-op when the native module is absent
  hook.Run('Think', dt)
  cl.update(dt)

  -- spatial voice follows players' heads
  voice.updatePositions(function(id)
    local p = cl.players[id]
    if p and p.rx then return p.rx, p.ry + 1.6, p.rz end
  end)
end

local function savePass(texture, prefix)
  local image = texture:getPixels()
  lovr.filesystem.createDirectory('screenshots')
  local name = string.format('screenshots/%s_%s_%03d.png', prefix, os.date('%Y%m%d_%H%M%S'), math.floor(lovr.timer.getTime() * 1000) % 1000)
  lovr.filesystem.write(name, image:encode())
  view.lastScreenshot = lovr.filesystem.getSaveDirectory() .. '/' .. name
  con.print('saved ' .. view.lastScreenshot)
  hook.Run('PhotoCaptured', name, prefix) -- addons (photos) can react to a freshly captured photo
end

-- render the world into an offscreen texture (camera weapon photos / screenshots)
local function capture(prefix, withHud)
  local w, h = lovr.system.getWindowDimensions()
  local tex = lovr.graphics.newTexture(w, h, { format = 'rgba8', usage = { 'render', 'transfer', 'sample' }, mipmaps = false })
  local pass = lovr.graphics.newPass(tex)
  pass:setClear(0, 0, 0, 1)
  -- VR: a screenshot shows the world from the head (what the headset sees); a photo keeps the camera in the hand
  view.headCamera = vr.enabled and prefix == 'screenshot'
  local ok, err = pcall(view.draw, pass, 0)
  view.headCamera = false
  if not ok then error(err, 0) end
  if withHud then hud.draw(pass, w, h, 0) end
  lovr.graphics.submit(pass)
  savePass(tex, prefix)
end

function lovr.draw(pass)
  local now = lovr.timer.getTime()
  local dt = now - lastFrame
  lastFrame = now
  local w, h = pass:getDimensions()

  if view.takePhoto then
    view.takePhoto = false
    local ok, err = pcall(capture, 'photo', false)
    if ok then sounds.playFile('assets/sounds/camera/shutter.ogg', nil, nil, nil, 0.7) hud.flash = 0 view.photoFlash = 1 else con.print('photo failed: ' .. tostring(err)) end
  end
  if view.wantScreenshot then
    view.wantScreenshot = false
    local ok, err = pcall(capture, 'screenshot', true)
    if not ok then con.print('screenshot failed: ' .. tostring(err)) end
  end

  if vr.enabled then
    -- the headset sees only the world; the HUD and console go on the desktop window (lovr.mirror below)
    vr.pass = pass
    vr.dt = dt
    view.draw(pass, dt)
    -- no connection: say so in front of the head, there is no HUD in the headset
    if cl.state ~= 'connected' and view.cam then
      local msg = cl.state == 'connecting' and (cl.progress or 'Connecting to ' .. tostring(cl.address) .. '...')
        or cl.problem or cl.retryAt and ('No connection to ' .. tostring(cl.address) .. ', trying again soon') or 'Not connected'
      local c = view.cam
      local q = quat.pack(c.qx, c.qy, c.qz, c.qw)
      local p = vec3(c[1], c[2], c[3]) + q * vec3(0, 0, -2)
      pass:setShader()
      local line, y = '', p.y -- lines of up to 45 letters
      for word in (msg .. ' '):gmatch('(.-) ') do
        if line ~= '' and #line + #word > 44 then
          worldtext.draw(pass, line, p.x, y, p.z, 0.09, c.yaw)
          line, y = '', y - 0.12
        end
        line = line == '' and word or line .. ' ' .. word
      end
      worldtext.draw(pass, line, p.x, y, p.z, 0.09, c.yaw)
    end
    return
  end
  view.draw(pass, dt)
  hud.draw(pass, w, h, dt)
  if view.photoFlash and view.photoFlash > 0 then
    ui.rect(pass, 0, 0, w, h, 1, 1, 1, view.photoFlash)
    view.photoFlash = view.photoFlash - dt * 4
  end
  console.draw(pass, w, h)

  -- frame cap
  local cap = fpsMax:num()
  if cap > 0 then
    local target = 1 / cap
    local spent = lovr.timer.getTime() - now
    if spent < target then lovr.timer.sleep(target - spent) end
  end
end

-- VR: the desktop window shows what the headset sees, with the HUD and console on top
if vr.enabled then
  function lovr.mirror(pass)
    local w, h = pass:getDimensions()
    local texture = lovr.headset.getTexture()
    if texture then
      local tw, th = texture:getDimensions()
      local scale = tw / lovr.headset.getDisplayWidth()
      local cover = math.max(w / tw, h / th)
      pass:push()
      pass:setProjection(1, 'orthographic')
      pass:setMaterial(texture)
      pass:plane(w / 2 * scale, h / 2 * scale, 0, tw * scale * cover, -th * scale * cover)
      pass:setMaterial()
      pass:pop()
    end
    hud.draw(pass, w, h, vr.dt or 0)
    console.draw(pass, w, h)
  end
end
