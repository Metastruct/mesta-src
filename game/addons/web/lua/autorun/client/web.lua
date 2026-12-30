-- web: web pages on panels in the world (Linux). Chromium (CEF) runs in a process of its own; the cef-offscreen library
-- brings its pictures and sound here (lua/web/cefoff.lua are its bindings, README.md says how to install it). Without the
-- library the game runs as always and `web` says what is missing.
--
-- Pages are yours alone: nothing goes over the network, others don't see them.
--   web [url]      a panel in front of you (no url: cl_web_home); chat: !web [url]
--                  (in the console, quote an address with ; in it)
--   web off        closes all; web_status prints what runs
-- Pointing: the crosshair, in VR the right hand's laser. +attack or +use clicks and drags, the wheel (VR: right stick)
-- scrolls. Clicking a text field sends the keys to the page until Escape or a click elsewhere; in VR the keyboard panel
-- opens. The bar under the page: back, forward, reload, the address (click it to type one), Keys (sends the keys to the
-- page without a text field), Move (the panel follows your aim until you click), close.
-- convars: cl_web_width (meters), cl_web_w / cl_web_h (pixels), cl_web_fps, cl_web_volume, cl_web_dist, cl_web_gpu, cl_web_home.
--
-- Lua: web.open(url) -> panel or nil, why; web.close(panel); web.panels; web.onMessage(panel, text) gets what a page passes
-- to window.cefoff.post(string). Whatever a page sends is a stranger's text: never run it.
local con = require 'shared.convar'
local util = require 'shared.util'
local ffi = require 'ffi'
local ui = require 'client.ui'
local cl = require 'client.game'
local hud = require 'client.hud'
local view = require 'client.view'
local input = require 'client.input'
local menus = require 'client.menus'
local console = require 'client.console'
local worldui = require 'client.worldui'
local notify = require 'client.notify'

local web = { panels = {}, stats = { frames = 0, seconds = 0, worst = 0 } }
_G.web = web

local MAX_PANELS = 4
local IDLE_QUIT = 60 -- seconds without a panel until the browser ends (it holds some 300 MB)

local function var(name, default, help, min, max)
  return con.var({ name = name, default = default, min = min, max = max, flags = { archive = true }, help = help })
end
local widthVar = var('cl_web_width', 2, 'Width of a web panel in meters', 0.3, 10)
local pxVar = var('cl_web_w', 1280, 'Width of a web page in pixels', 200, 3840)
local pyVar = var('cl_web_h', 720, 'Height of a web page in pixels', 200, 2160)
local fpsVar = var('cl_web_fps', 30, 'Web pages draw at most this often a second', 1, 60)
local volumeVar = var('cl_web_volume', 0.7, 'Volume of web pages', 0, 1)
local distVar = var('cl_web_dist', 30, 'Web panels farther away than this (meters) stop drawing', 2, 500)
local gpuVar = var('cl_web_gpu', 1, 'Web pages come straight from the graphics card (new pages; 0: through memory)', 0, 1)
local homeVar = var('cl_web_home', 'https://duckduckgo.com/', 'The page `web` opens without an address')

---------------------------------------------------------------------------
-- the browser process
---------------------------------------------------------------------------
local cefoff, browser, missing
local quitting = false -- asked to end, and not gone yet
local idleSince

local function exists(path)
  local f = io.open(path, 'rb')
  if f then f:close() end
  return f ~= nil
end

-- the folder with libcefoff.so, cefoff-host and cef/: CEFOFF_DIR, else next to the engine (cef-offscreen's install.sh)
local function libraryDir()
  local env = os.getenv('CEFOFF_DIR')
  if env and env ~= '' then return env end
  local exe = lovr.filesystem.getExecutablePath and lovr.filesystem.getExecutablePath()
  return (exe and exe:match('^(.*)/[^/]*$') or '.') .. '/cefoff'
end

function web.available()
  if missing then return false, missing end
  if cefoff then return true end
  local dir = libraryDir()
  if ffi.os ~= 'Linux' then missing = 'web pages work on Linux only so far'
  elseif not exists(dir .. '/libcefoff.so') then
    missing = 'web pages need the cef-offscreen library in ' .. dir .. ' (addons/web/README.md)'
  else
    local ok, lib = pcall(function() return assert(lovr.filesystem.load('addons/web/lua/web/cefoff.lua'))() end)
    if ok then cefoff = lib else missing = 'web: ' .. tostring(lib) end
  end
  return missing == nil, missing
end

local function start()
  if browser and quitting then browser:stop() browser = nil end
  if browser then return browser end
  local ok, why = web.available()
  if not ok then return nil, why end
  local dir = libraryDir()
  browser, why = cefoff.start { lib = dir .. '/libcefoff.so', cef_dir = dir .. '/cef' }
  quitting = false
  return browser, why
end

---------------------------------------------------------------------------
-- typing: the keys go to a page or to the address field instead of the game
---------------------------------------------------------------------------
local typing -- { panel, bar = true for the address }

local function stopTyping()
  if not typing then return end
  typing.panel.address = nil
  typing = nil
  menus.typeTarget = nil
  worldui.close(menus.keyboard)
end

local function trimLast(s) -- one utf8 character less
  local i = #s
  while i > 1 and bit.band(s:byte(i), 0xC0) == 0x80 do i = i - 1 end
  return s:sub(1, i - 1)
end

local function tap(p, name)
  local k = cefoff.keys[name]
  p.page:key(k, true) p.page:key(k, false)
end

local function goAddress(p)
  local url = (p.address or ''):match('^%s*(.-)%s*$')
  p.address = nil
  stopTyping()
  if url ~= '' then web.navigate(p, url) end
end

local function startTyping(p, bar)
  if typing and typing.panel == p and typing.bar == bar then return end
  stopTyping()
  worldui.close(menus.keyboard) -- open for the chat, maybe: its goodbye must not end what starts here
  typing = { panel = p, bar = bar }
  if bar then p.address = '' end
  input.releaseAll()
  if not (view.vr and view.vr.enabled) then return end
  menus.typeTarget = {
    text = function() return bar and (p.address or '') or p.title or p.url end,
    type = function(s) if bar then p.address = (p.address or '') .. s else p.page:text(s) end end,
    erase = function() if bar then p.address = trimLast(p.address or '') else tap(p, 'backspace') end end,
    send = function() if bar then goAddress(p) else tap(p, 'enter') end end,
    sendLabel = bar and 'Go' or 'Enter',
    closed = function() if typing and typing.panel == p then typing = nil p.address = nil end menus.typeTarget = nil end,
  }
  worldui.open(menus.keyboard)
  -- below the page's middle, tilted, within reach of the laser and not in front of what you type into
  local c = view.cam
  if c then
    local dx, _, dz = util.viewDir(c.yaw, 0)
    menus.keyboard.pose:identity():translate(c[1] + dx * 0.7, c[2] - 0.5, c[3] + dz * 0.7):rotate(c.yaw, 0, 1, 0)
      :rotate(-0.6, 1, 0, 0)
    menus.keyboard.width, menus.keyboard.placed = 0.8, true
  end
end

local function modifiers()
  local down = lovr.system.isKeyDown
  local m = 0
  if down('lshift') or down('rshift') then m = m + 1 end
  if down('lctrl') or down('rctrl') then m = m + 2 end
  if down('lalt') then m = m + 4 end -- not the right one: that is AltGr, which only makes other characters
  return m
end

local function keysAreOurs() return typing and not console.open and not hud.chatOpen and not menus.settings.open end

local held = {} -- key -> the page that got its press
local function onKey(key, _, isrepeat)
  if not keysAreOurs() or key == 'f1' or key == 'f12' then return false end
  local p = typing.panel
  if key == 'escape' then stopTyping() return true end
  if typing.bar then
    if key == 'backspace' then p.address = trimLast(p.address or '')
    elseif key == 'enter' or key == 'kpenter' then goAddress(p)
    elseif key == 'v' and bit.band(modifiers(), 2) ~= 0 then
      p.address = (p.address or '') .. (lovr.system.getClipboardText() or ''):gsub('%s+', '')
    end
    return true
  end
  local code = cefoff.keys[key]
  if code then
    p.page:key(code, true, modifiers() + (isrepeat and 8 or 0))
    held[key] = p
  end
  return true
end
local function onKeyUp(key)
  local p = held[key]
  if not p then return false end
  held[key] = nil
  if not p.closed then p.page:key(cefoff.keys[key], false, modifiers()) end
  return true
end
local function onText(text)
  if not keysAreOurs() then return false end
  local p = typing.panel
  if typing.bar then p.address = (p.address or '') .. text
  elseif bit.band(modifiers(), 2) == 0 then p.page:text(text) end
  return true
end
local function onWheel(dx, dy)
  local p = worldui.hovered and worldui.hovered.webPanel
  if not p or console.open or hud.chatOpen then return false end
  local s = p.screen
  if worldui.hovered == s then p.page:wheel(s.mx, s.my, dx * 100, dy * 100) end
  return true
end

-- ours first, then whatever the game does with the event
hook.Add('Initialize', 'web', function()
  for name, mine in pairs({ keypressed = onKey, keyreleased = onKeyUp, textinput = onText, wheelmoved = onWheel }) do
    local game = lovr[name]
    lovr[name] = function(...)
      if not mine(...) and game then return game(...) end
    end
  end
  local quit = lovr.quit
  lovr.quit = function(...)
    if browser then browser:stop() browser = nil end
    if quit then return quit(...) end
  end
end)

---------------------------------------------------------------------------
-- the bar under a page
---------------------------------------------------------------------------
local BAR_W, BAR_H = 1280, 84
local BUTTONS = {
  { id = 'back', x = 8, w = 68, label = '<' }, { id = 'forward', x = 84, w = 68, label = '>' },
  { id = 'reload', x = 160, w = 110, label = 'Reload' }, { id = 'address', x = 278, w = 646 },
  { id = 'keys', x = 932, w = 100, label = 'Keys' }, { id = 'move', x = 1040, w = 110, label = 'Move' },
  { id = 'close', x = 1158, w = 114, label = 'Close' },
}

local function fit(s, size, width, fromEnd)
  if #s > 300 then s = fromEnd and s:sub(-300) or s:sub(1, 300) end
  while #s > 0 and ui.textWidth(s, size) > width do
    if fromEnd then s = s:sub(2) else s = s:sub(1, -2) end
  end
  while #s > 0 and fromEnd and bit.band(s:byte(1), 0xC0) == 0x80 do s = s:sub(2) end
  if not fromEnd then -- a character cut in two
    local tail = s:match('[\192-\255][\128-\191]*$')
    if tail then
      local lead = tail:byte(1)
      if #tail < (lead >= 0xF0 and 4 or lead >= 0xE0 and 3 or 2) then s = s:sub(1, #s - #tail) end
    end
  end
  return s
end

local function drawBar(p, pass, w, h)
  ui.rect(pass, 0, 0, w, h, 0.07, 0.07, 0.09, 0.95)
  local mx, my = ui.mouse()
  for _, b in ipairs(BUTTONS) do
    local over = mx >= b.x and mx < b.x + b.w and my >= 0 and my < h
    local on = b.id == 'keys' and typing and typing.panel == p and not typing.bar or b.id == 'move' and p.moving
    local dim = b.id == 'back' and not p.canBack or b.id == 'forward' and not p.canForward
    local c = on and 0.38 or over and 0.26 or 0.16
    ui.rect(pass, b.x, 8, b.w, h - 16, c, on and 0.3 or c, on and 0.1 or c + 0.03, 1)
    if b.label then
      local label = b.id == 'reload' and p.loading and 'Stop' or b.label
      ui.text(pass, label, b.x + b.w / 2, h / 2, 26, 1, 1, 1, dim and 0.3 or 1, 'center', 'middle')
    elseif p.address then
      local caret = math.floor(lovr.timer.getTime() * 2) % 2 == 0 and '|' or ''
      ui.text(pass, p.address == '' and 'Type an address' or fit(p.address, 26, b.w - 40, true) .. caret, b.x + 14, h / 2, 26,
        1, 1, 1, p.address == '' and 0.5 or 1, 'left', 'middle')
    else
      local text = p.problem or p.loading and 'Loading ' .. p.url or p.url
      ui.text(pass, fit(text, 24, b.w - 28), b.x + 14, h / 2, 24, 1, p.problem and 0.6 or 0.95, p.problem and 0.5 or 0.95, 1,
        'left', 'middle')
    end
  end
end

local function clickBar(p, x)
  for _, b in ipairs(BUTTONS) do
    if x >= b.x and x < b.x + b.w then
      notify.click()
      if b.id == 'close' then web.close(p)
      elseif b.id == 'move' then p.moving = 'armed'
      elseif b.id == 'address' then startTyping(p, true)
      elseif b.id == 'keys' then
        if typing and typing.panel == p and not typing.bar then stopTyping() else p.page:focus(true) startTyping(p, false) end
      elseif b.id == 'reload' then
        if p.page.closed then web.revive(p) elseif p.loading then p.page:stop_load() else p.problem = nil p.page:reload() end
      else p.page[b.id](p.page) end
      return
    end
  end
end

---------------------------------------------------------------------------
-- panels
---------------------------------------------------------------------------
local function face(p, x, y, z, yaw, pitch) p.x, p.y, p.z, p.yaw, p.pitch = x, y, z, yaw, pitch or 0 end

-- in front of the eyes, upright
local function placeInFront(p)
  local c = view.cam
  if not c then return face(p, 0, 1.6, -2, 0) end
  local dx, _, dz = util.viewDir(c.yaw, 0)
  p.distance = math.max(1, p.width * 0.9)
  face(p, c[1] + dx * p.distance, c[2], c[3] + dz * p.distance, c.yaw)
end

local function setPose(p, pose)
  pose:identity():translate(p.x, p.y, p.z):rotate(p.yaw, 0, 1, 0):rotate(p.pitch, 1, 0, 0)
end

-- the graphics card's identity, for pages whose pictures stay on it (needs our engine's shared textures); nil: through memory
local noGpu
local function gpuId()
  if noGpu or gpuVar:num() < 0.5 or not lovr.graphics.importTexture then return nil end
  return lovr.graphics.getDevice().uuid
end

local function openPage(p, url)
  local b, why = start()
  if not b then return nil, why end
  local page
  local gpu = gpuId()
  page, why = b:open { url = url, width = p.w, height = p.h, fps = fpsVar:num(), rgba = true, audio = true, gpu = gpu }
  if not page then return nil, why end
  page.panel = p
  p.gpu, p.images, p.shown, p.old = gpu ~= nil, nil, nil, {}
  p.page, p.url, p.problem, p.loading, p.hidden, p.wantsText = page, url, nil, true, false, false
  p.canBack, p.canForward = false, false
  return page
end

-- 'example.org' -> 'https://example.org'; the page itself is not limited to anything, it is your own choice
local function address(url)
  url = url:match('^%s*(.-)%s*$')
  if url:match('^%a[%w+.-]*://') or url:match('^data:') or url:match('^about:') then return url end
  return (url:match('^localhost[:/]') or url:match('^localhost$') or url:match('^127%.')) and 'http://' .. url or 'https://' .. url
end

function web.navigate(p, url)
  url = address(url)
  p.problem = nil
  if p.page.closed then
    p.url = url
    web.revive(p)
  else p.page:load(url) end
end

local dragging -- the panel whose page has the button down
local nextId = 0
function web.open(url)
  if #web.panels >= MAX_PANELS then return nil, 'there are ' .. MAX_PANELS .. ' web pages already' end
  nextId = nextId + 1
  local p = { id = nextId, w = math.floor(pxVar:num()), h = math.floor(pyVar:num()), width = widthVar:num(), title = '' }
  local ok, why = openPage(p, address(url and url ~= '' and url or homeVar.value))
  if not ok then return nil, why end
  placeInFront(p)
  p.screen = worldui.new('web_' .. p.id, { w = p.w, h = p.h, attached = true, reach = 8,
    texture = function() return p.tex end,
    scroll = function(pixels)
      p.scrolled = (p.scrolled or 0) - pixels
      local whole = p.scrolled >= 0 and math.floor(p.scrolled) or math.ceil(p.scrolled)
      if whole ~= 0 then p.page:wheel(p.screen.mx, p.screen.my, 0, whole) p.scrolled = p.scrolled - whole end
    end,
    follow = function(pose) setPose(p, pose) return p.width end })
  p.bar = worldui.new('web_bar_' .. p.id, { w = BAR_W, h = BAR_H, attached = true, reach = 8,
    draw = function(pass, w, h) drawBar(p, pass, w, h) end,
    click = function(x) clickBar(p, x) end,
    follow = function(pose)
      setPose(p, pose)
      local barH = p.width * BAR_H / BAR_W
      pose:translate(0, -(p.width * p.h / p.w + barH) / 2 - 0.01 * p.width, 0)
      return p.width
    end })
  p.screen.webPanel, p.bar.webPanel = p, p
  worldui.open(p.screen)
  worldui.open(p.bar)
  web.panels[#web.panels + 1] = p
  return p
end

function web.close(p)
  if p.closed then return end
  p.closed = true
  if typing and typing.panel == p then stopTyping() end
  if dragging == p then
    dragging = nil
    cl.attackBlockers.web, cl.useBlockers.web = nil, nil
  end
  p.page:close()
  if p.source then p.source:stop() end
  for _, s in ipairs({ p.screen, p.bar }) do
    worldui.close(s)
    worldui.screens[s.name] = nil
  end
  for i, q in ipairs(web.panels) do if q == p then table.remove(web.panels, i) break end end
end

function web.closeAll() while web.panels[1] do web.close(web.panels[1]) end end

-- after the browser died: the same page again, in a new one
function web.revive(p)
  local ok, why = openPage(p, p.url)
  if not ok then p.problem = why end
end

-- another page for the panel, at the address it is at
local function reopen(p)
  p.page:close()
  local ok, why = openPage(p, p.url)
  if not ok then p.problem = why end
end
local function gpuFailed(p, why)
  if noGpu then return end
  noGpu = why
  con.print('web: pages go through memory instead of staying on the graphics card (' .. why .. ')')
  for _, q in ipairs(web.panels) do if q.gpu then reopen(q) end end
end

local function onEvent(e, page)
  if e.type == 'host_gone' then
    browser:stop()
    browser = nil
    for _, p in ipairs(web.panels) do p.problem, p.loading = 'The browser ended (' .. e.text .. '). Reload starts it again', false end
    if web.panels[1] then stopTyping() end
    return
  end
  local p = page and page.panel
  if not p or p.closed or p.page ~= page then return end
  if e.type == 'title' then p.title = e.text:sub(1, 200)
  elseif e.type == 'url' then p.url = e.text
  elseif e.type == 'loading' then
    p.loading = e.a == 1
    p.canBack, p.canForward = bit.band(e.b, 1) ~= 0, bit.band(e.b, 2) ~= 0
    if p.loading then p.problem = nil end
  elseif e.type == 'gpu_failed' then gpuFailed(p, e.text)
  elseif e.type == 'load_error' then p.problem = e.text
  elseif e.type == 'page_crashed' then p.problem = 'The page crashed. Reload tries again'
  elseif e.type == 'cursor' then p.cursor = e.text
  elseif e.type == 'text_input' then
    p.wantsText = e.a == 1
    if not p.wantsText and typing and typing.panel == p and typing.auto then stopTyping() end
  elseif e.type == 'message' and web.onMessage then web.onMessage(p, e.text) end
end

-- The page's pictures lie in a few textures that the browser's process draws into; nothing is copied here. A texture goes back to
-- the browser when the GPU has finished the last frame that showed it.
local function freeImages(p)
  for i = #p.old, 1, -1 do
    local o = p.old[i]
    if lovr.graphics.isTickComplete(o.tick) then
      p.page:gpu_free(o.set, o.image)
      table.remove(p.old, i)
    end
  end
end
local function gpuUpload(p)
  freeImages(p)
  local f = p.page:gpu_frame()
  if not f then return end
  local t0 = lovr.timer.getTime()
  if f.new_set == 1 then
    local images, why = {}, nil
    for i = 0, cefoff.GPU_IMAGES - 1 do
      images[i], why = lovr.graphics.importTexture(f.fds[i], tonumber(f.bytes), 'bgra8', f.width, f.height, f.mipmaps, 'web')
      if not images[i] then
        for k = i + 1, cefoff.GPU_IMAGES - 1 do cefoff.close_fd(f.fds[k]) end
        return gpuFailed(p, why)
      end
    end
    p.images, p.shown, p.old = images, nil, {}
  end
  if p.shown then p.old[#p.old + 1] = { set = f.set, image = p.shown, tick = lovr.graphics.getTick() } end
  p.shown = f.image
  p.texW, p.texH = nil, nil -- should this page go through memory later, it needs a texture of its own
  p.tex = p.images[f.image]
  p.tex:acquire()
  local t, s = lovr.timer.getTime() - t0, web.stats
  s.frames, s.seconds, s.worst = s.frames + 1, s.seconds + t, math.max(s.worst, t)
end

-- what changed of the page: shared memory -> image -> texture
local function upload(p)
  if p.gpu then return gpuUpload(p) end
  local f = p.page:frame()
  if not f then return end
  local t0 = lovr.timer.getTime()
  if not p.tex or f.resized == 1 and (f.width ~= p.texW or f.height ~= p.texH) then
    p.texW, p.texH = f.width, f.height
    p.tex = lovr.graphics.newTexture(f.width, f.height, { format = 'rgba8', mipmaps = true, usage = { 'sample', 'transfer' },
      label = 'web' })
    p.img = lovr.data.newImage(f.width, f.height, 'rgba8')
  end
  local to, stride = ffi.cast('uint8_t *', p.img:getPointer()), f.stride
  for i = 0, f.rect_count - 1 do
    local r = f.rects[i]
    if r.w == f.width then ffi.copy(to + r.y * stride, f.pixels + r.y * stride, r.h * stride)
    else
      for y = r.y, r.y + r.h - 1 do
        local at = y * stride + r.x * 4
        ffi.copy(to + at, f.pixels + at, r.w * 4)
      end
    end
    p.tex:setPixels(p.img, r.x, r.y, 1, 1, r.x, r.y, 1, 1, r.w, r.h)
  end
  p.page:frame_done()
  p.tex:generateMipmaps()
  local t = lovr.timer.getTime() - t0
  local s = web.stats
  s.frames, s.seconds, s.worst = s.frames + 1, s.seconds + t, math.max(s.worst, t)
end

local CHUNK = 4800
local samples = ffi.new('float[?]', CHUNK * 2)
local function sound(p)
  if not lovr.audio then return end
  local n = p.page:audio(samples, CHUNK)
  if n > 0 then
    if not p.source then
      p.stream = lovr.data.newAudioStream(24000, 'f32', 2, 48000)
      p.source = lovr.audio.newSource(p.stream, { spatial = true })
      require('client.sounds').spatialize(p.source, 3, 0)
    end
    -- a source stops when its stream runs dry: start it with a little in store, and never let sound fall far behind
    local waiting = p.stream:getReadCapacity()
    if waiting < 9600 then p.stream:write(lovr.data.newBlob(ffi.string(samples, n * 8))) waiting = waiting + n end
    if not p.source:isPlaying() and waiting >= 1920 then p.source:play() end
  end
  if p.source then
    p.source:setPosition(p.x, p.y, p.z)
    p.source:setVolume(volumeVar:num())
  end
end

-- the pointer on a page: moves, clicks, drags
local wasDown, lastClick = false, { t = 0, x = 0, y = 0, count = 0 }
local function pointer(now)
  local down = input.down('+attack') or input.down('+use')
  local pressed, released = down and not wasDown, not down and wasDown
  wasDown = down
  local s = worldui.hovered
  local over = s and s.webPanel and not s.webPanel.moving and s.webPanel.screen == s and s.webPanel or nil
  for _, p in ipairs(web.panels) do
    if p.moving == 'armed' and released then p.moving = true
    elseif p.moving == true and pressed then p.moving = nil end
    local x, y = p.screen.mx, p.screen.my
    if (p == over or dragging == p) and x then
      x, y = math.floor(x), math.floor(y)
      if x ~= p.px or y ~= p.py then p.page:mouse_move(x, y) end
      p.px, p.py = x, y
    elseif p.px and dragging ~= p then
      p.page:mouse_leave()
      p.px, p.py = nil, nil
    end
  end
  if pressed then
    if over and over.px then
      dragging = over
      for _, p in ipairs(web.panels) do p.page:focus(p == over) end
      local c = lastClick
      local again = c.panel == over and now - c.t < 0.4 and math.abs(c.x - over.px) + math.abs(c.y - over.py) < 12
      c.panel, c.t, c.x, c.y, c.count = over, now, over.px, over.py, again and c.count % 3 + 1 or 1
      over.page:mouse_button(over.px, over.py, 0, true, c.count)
      if typing and typing.bar then stopTyping() end
    elseif not (s and s.webPanel) and s ~= menus.keyboard then
      stopTyping()
    end
  elseif released and dragging then
    local p = dragging
    dragging = nil
    if not p.closed then
      p.page:mouse_button(p.px or 0, p.py or 0, 0, false, lastClick.count)
      p.clickedAt = now
    end
  end
  -- a click into a text field starts typing; the page needs a moment to say that it is one
  for _, p in ipairs(web.panels) do
    if p.clickedAt then
      if p.wantsText and not (typing and typing.panel == p) then
        startTyping(p, false)
        typing.auto = true
        p.clickedAt = nil
      elseif now - p.clickedAt > 1 then p.clickedAt = nil end
    end
  end
  cl.attackBlockers.web = dragging ~= nil or nil
  cl.useBlockers.web = dragging ~= nil or nil
end

hook.Add('Think', 'web', function()
  if not browser then
    if web.panels[1] then pointer(lovr.timer.getTime()) end
    return
  end
  browser:poll(onEvent)
  if not browser then return end
  local now = lovr.timer.getTime()
  if not web.panels[1] then
    idleSince = idleSince or now
    if now - idleSince > IDLE_QUIT and not quitting then quitting = true browser:quit() end -- host_gone follows
    return
  end
  idleSince = nil
  pointer(now)
  local c = view.cam
  for _, p in ipairs(web.panels) do
    if p.moving == true then
      local x, y, z, dx, dy, dz = worldui.pointerRay()
      if x then
        local d = p.distance or 2
        face(p, x + dx * d, y + dy * d, z + dz * d, math.atan2(-dx, -dz), math.asin(math.max(-1, math.min(1, dy))))
      end
    end
    if c then
      local far = (p.x - c[1]) ^ 2 + (p.y - c[2]) ^ 2 + (p.z - c[3]) ^ 2 > distVar:num() ^ 2
      if far ~= p.hidden then p.hidden = far p.page:hide(far) end
    end
    upload(p)
    sound(p)
  end
end)

hook.Add('ClientDisconnected', 'web', web.closeAll)

---------------------------------------------------------------------------
-- commands
---------------------------------------------------------------------------
local function command(rest)
  rest = rest:match('^%s*(.-)%s*$')
  if rest == 'off' then return web.closeAll() end
  local p, why = web.open(rest)
  if not p then notify.add(why, 'error', 8) end -- prints it too
end
con.cmd('web', function(_, rest) command(rest or '') end, 'web [url|off]: a web page on a panel in front of you')
con.cmd('web_status', function()
  local ok, why = web.available()
  if not ok then return con.print(why) end
  con.print(browser and 'browser: process ' .. browser:pid() or 'browser: not running')
  for _, p in ipairs(web.panels) do con.printf('%d  %s  %s', p.id, p.url, p.problem or p.title) end
  local s = web.stats
  if s.frames > 0 then con.printf('%d page frames, %.2f ms each, %.2f ms at worst', s.frames, s.seconds / s.frames * 1000, s.worst * 1000) end
end, 'Web pages: what runs and what it costs')
hook.Add('ChatSend', 'web', function(text)
  local rest = text:match('^[!/%.]web$') and '' or text:match('^[!/%.]web%s+(.*)$')
  if not rest then return end
  command(rest)
  return true
end)

return web
