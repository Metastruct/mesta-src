-- HUD: crosshair, health, chat, kill feed, net_graph, the mic icon. (The scoreboard is a world panel: client/menus.lua.)
-- The mic icon (bottom left; voice_icon 0 hides it, here and in VR): a microphone drawn from shapes, red and crossed
-- out while muted, grey while on but silent (push to talk not held), green with a halo that swells with your voice
-- while it is being sent. hud.drawMicIcon(pass, cx, cy, size) draws it anywhere ui.* draws (the VR panel too).
local con = require 'shared.convar'
local proto = require 'shared.proto'
local weapons = require 'shared.weapons'
local vars = require 'shared.vars'
local util = require 'shared.util'
local ui = require 'client.ui'
local chatimg = require 'client.chatimg'
local cl = require 'client.game'
local input = require 'client.input'
local voice = require 'client.voice'
local sounds = require 'client.sounds'

local hud = {
  chatOpen = false, chatText = '',
  scores = false,
  fps = 0, frameTimes = {},
  dmgDirs = {}, -- Source-style damage direction indicator: { attacker, t } per hit taken
}

-- a hit on us: remember who dealt it so the HUD can point an arc at them for a moment
function hud.hurt(attacker)
  table.insert(hud.dmgDirs, { attacker = attacker, t = lovr.timer.getTime() })
  while #hud.dmgDirs > 8 do table.remove(hud.dmgDirs, 1) end
end

local net_graph = con.var({ name = 'net_graph', default = 0, min = 0, max = 3, flags = { archive = true }, help = 'Network stats: 1 text, 2 + graph, 3 + more' })
local drawhud = con.var({ name = 'cl_drawhud', default = 1, help = 'Draw the HUD' })
local crosshair = con.var({ name = 'crosshair', default = 1, flags = { archive = true }, help = 'Draw crosshair' })
local micIcon = con.var({ name = 'voice_icon', default = 1, flags = { archive = true },
  help = 'Show the mic icon (muted / on / speaking): bottom left of the HUD, low in the view in VR' })
hud.micIconVar = micIcon

con.cmd('messagemode', function()
  hud.chatOpen = true
  hud.chatText = ''
  hud.chatJustOpened = true
  input.releaseAll()
end, 'Open chat input')


---------------------------------------------------------------------------
-- chat input
---------------------------------------------------------------------------
function hud.textinput(text)
  if hud.chatJustOpened then hud.chatJustOpened = false return end -- swallow the key that opened chat
  hud.chatText = hud.chatText .. text
end

local MAX_CHAT_LINES = 8

-- Tab cycles where a message goes; the mode stays for the next time chat opens (this session)
local CHAT_MODES = {
  { name = 'global', label = 'Say:', prefix = '', r = 1, g = 0.8, b = 0.3 },
  { name = 'local', label = 'Local:', prefix = '/lo ', r = 0.45, g = 0.9, b = 0.85 },
  { name = 'tts', label = 'TTS:', prefix = '/tts ', r = 0.85, g = 0.6, b = 1 },
}
hud.chatMode = 1

local function lineCount(s)
  local n = 1
  for _ in s:gmatch('\n') do n = n + 1 end
  return n
end

function hud.keypressed(key)
  if key == 'return' or key == 'kpenter' then
    if lovr.system.isKeyDown('lshift', 'rshift') then
      -- Shift+Enter: a new line in the same message
      if lineCount(hud.chatText) < MAX_CHAT_LINES then hud.chatText = hud.chatText .. '\n' end
      return
    end
    local text = hud.chatText:gsub('^%s+', ''):gsub('%s+$', '')
    -- a message that is itself a command (/lo, /tts, !goto...) goes as typed, whatever the mode
    if text ~= '' and not text:match('^[!/%.]%a') then text = CHAT_MODES[hud.chatMode].prefix .. text end
    if text ~= '' then cl.say(text) end
    hud.chatOpen = false
  elseif key == 'escape' then
    hud.chatOpen = false
  elseif key == 'tab' then
    hud.chatMode = hud.chatMode % #CHAT_MODES + 1
  elseif key == 'backspace' then
    hud.chatText = hud.chatText:sub(1, -2)
    -- strip a dangling utf8 continuation
    while #hud.chatText > 0 and bit.band(hud.chatText:byte(-1), 0xC0) == 0x80 do hud.chatText = hud.chatText:sub(1, -2) end
  elseif key == 'v' and lovr.system.isKeyDown('lctrl', 'rctrl') then
    hud.chatText = hud.chatText .. (lovr.system.getClipboardText() or ''):gsub('\r\n?', '\n')
  end
end

---------------------------------------------------------------------------
-- drawing pieces
---------------------------------------------------------------------------
local function splitLines(s)
  local t = {}
  for line in (s .. '\n'):gmatch('(.-)\n') do t[#t + 1] = line end
  return t
end

local function drawChat(pass, w, h)
  local now = lovr.timer.getTime()
  local size = 19
  local lineH = size + 4
  -- the input box grows upwards with Shift+Enter lines; its bottom stays put
  local inputLines = hud.chatOpen and splitLines(hud.chatText) or {}
  local boxH = #inputLines * lineH + 10
  local boxTop = h - 152 - boxH
  local y = math.min(h - 210, boxTop - 28)
  local shown = 0
  for i = #cl.chat, 1, -1 do
    local m = cl.chat[i]
    local age = now - m.time
    local a = hud.chatOpen and 1 or util.clamp(12 - age, 0, 1)
    if a > 0 and shown < 14 then
      local lines = splitLines(m.text)
      shown = shown + #lines
      -- a message of several lines: the first one at the top, the rest under it, all above older
      -- messages; a line with an image url carries the picture under it, so the block is as tall
      -- as its lines plus their pictures (nothing reserved while a fetch is still pending)
      local totalH = 0
      for j = 1, #lines do totalH = totalH + lineH + chatimg.lineHeight(lines[j]) end
      local top = y - (totalH - lineH)
      local blockTop = top
      local x = 20
      if m.server then
        for _, line in ipairs(lines) do
          chatimg.request(line)
          ui.text(pass, line, x, top, size, 0.6, 0.85, 1, a)
          top = top + lineH
          top = top + chatimg.draw(pass, line, x, top, a)
        end
      elseif m.pm then
        ui.text(pass, m.name .. ':', x, top, size, 1, 0.45, 0.85, a)
        local tx = 26 + ui.textWidth(m.name .. ':', size)
        for _, line in ipairs(lines) do
          chatimg.request(line)
          ui.text(pass, line, tx, top, size, 1, 0.85, 0.95, a)
          top = top + lineH
          top = top + chatimg.draw(pass, line, tx, top, a)
        end
      elseif m.localchat then
        ui.text(pass, m.name .. ':', x, top, size, 0.45, 0.9, 0.85, a)
        local tx = 26 + ui.textWidth(m.name .. ':', size)
        for _, line in ipairs(lines) do
          chatimg.request(line)
          ui.text(pass, line, tx, top, size, 0.8, 1, 0.95, a)
          top = top + lineH
          top = top + chatimg.draw(pass, line, tx, top, a)
        end
      else
        ui.text(pass, m.name .. ':', x, top, size, 1, 0.75, 0.3, a)
        local tx = 26 + ui.textWidth(m.name .. ':', size)
        for _, line in ipairs(lines) do
          chatimg.request(line)
          ui.text(pass, line, tx, top, size, 1, 1, 1, a)
          top = top + lineH
          top = top + chatimg.draw(pass, line, tx, top, a)
        end
      end
      y = blockTop - lineH -- the next (older) message sits above this block; top has moved below it
    end
  end
  if hud.chatOpen then
    ui.rect(pass, 14, boxTop, 520, boxH, 0, 0, 0, 0.6)
    local caret = math.floor(now * 2) % 2 == 0 and '_' or ''
    local mode = CHAT_MODES[hud.chatMode]
    local tx = 22 + ui.textWidth(mode.label .. ' ', size)
    ui.text(pass, mode.label, 22, boxTop + 5, size, mode.r, mode.g, mode.b, 1)
    for j, line in ipairs(inputLines) do
      ui.text(pass, line .. (j == #inputLines and caret or ''), tx, boxTop + 5 + (j - 1) * lineH, size, 1, 1, 1, 1)
    end
    if #inputLines > 1 or hud.chatText == '' then
      ui.text(pass, 'Enter: send   Shift+Enter: new line   Tab: global/local/TTS', 534, boxTop + boxH - 16, 13, 0.7, 0.7, 0.7, 0.8, 'right')
    end
    -- typing a local-chat prefix: show who nearby would hear it (addons/localchat); the words
    -- admin's remote-lua uses ("l", "lm") must not trigger this
    local lc = _G.localchat
    local word = hud.chatText:match('^[!/%.]([%a]+)%s')
    if lc and lc.inRange and (word == 'lo' or word == 'local' or (not word and CHAT_MODES[hud.chatMode].name == 'local')) then
      local names = lc.inRange()
      local text = 'local range hears: ' .. (#names > 0 and table.concat(names, ', ') or 'nobody nearby') .. ' (+you)'
      ui.text(pass, text, w - 20, boxTop + boxH - 16, 14, 0.45, 0.9, 0.85, 0.9, 'right')
    end
  end
end

local function drawKillfeed(pass, w, h)
  local now = lovr.timer.getTime()
  local y = 20
  for i = #cl.killfeed, 1, -1 do
    local k = cl.killfeed[i]
    if now - k.time < 8 then
      local text = (k.attacker and k.attacker ~= k.victim) and (k.attacker .. '  ⌐╦═  ' .. k.victim) or (k.victim .. ' died')
      local tw = ui.textWidth(text, 18)
      ui.rect(pass, w - tw - 30, y - 3, tw + 16, 26, 0, 0, 0, 0.45)
      ui.text(pass, text, w - 22, y, 18, 1, 0.9, 0.8, 1, 'right')
      y = y + 30
    end
  end
end

local graphSamples = {}
local function drawNetGraph(pass, w, h)
  local mode = net_graph:int()
  if mode <= 0 then return end
  local now = lovr.timer.getTime()
  -- once a second: rates
  hud.netAcc = hud.netAcc or { t = now, inB = cl.stats.inBytes, outB = cl.stats.outBytes, snaps = cl.stats.snapshots, inRate = 0, outRate = 0, snapRate = 0 }
  local acc = hud.netAcc
  if now - acc.t >= 1 then
    local dt = now - acc.t
    acc.inRate = (cl.stats.inBytes - acc.inB) / 1024 / dt
    acc.outRate = (cl.stats.outBytes - acc.outB) / 1024 / dt
    acc.snapRate = (cl.stats.snapshots - acc.snaps) / dt
    acc.t, acc.inB, acc.outB, acc.snaps = now, cl.stats.inBytes, cl.stats.outBytes, cl.stats.snapshots
  end
  local ping = cl.peer and cl.peer:round_trip_time() or 0
  local x, y = w - 360, h - 150
  local lines = {
    string.format('fps %4d   ping %3d ms   %s', hud.fps, ping, cl.state),
    string.format('in  %5.1f KB/s   %3.0f snap/s', acc.inRate, acc.snapRate),
    string.format('out %5.1f KB/s   %3d cmd/s', acc.outRate, cl.tickrate),
    string.format('sv  tick %5.1f/%d   %.2f ms/tick', cl.serverStats.tickrate, cl.tickrate, cl.serverStats.frameMs),
    string.format('lerp %3.0f ms   pred err %d', cl.interpTicks() / cl.tickrate * 1000, cl.stats.predErrors),
  }
  if mode >= 3 then
    lines[#lines + 1] = string.format('tick %d  render %.1f  ack %d/%d', cl.latestTick, cl.renderTick, cl.lastAck or 0, cl.cmdSeq)
  end
  local lh = 18
  local top = h - 110 - #lines * lh - (mode >= 2 and 70 or 0) -- above the weapon/ammo boxes
  ui.rect(pass, x - 10, top - 6, 360, #lines * lh + 12 + (mode >= 2 and 70 or 0), 0, 0, 0, 0.45)
  for i, s in ipairs(lines) do
    ui.text(pass, s, x, top + (i - 1) * lh, 15, 1, 1, 0.6, 1, 'left', 'top', true)
  end
  if mode >= 2 then
    -- snapshot interval graph: one bar per received snapshot, height = gap in ticks, red when > 1
    local gx, gy = x, top + #lines * lh + 62
    local st = cl.stats.snapTimes
    local n = math.min(#st, 170)
    for i = 1, n do
      local s = st[#st - n + i]
      local gap = math.max(1, math.min(s.gap, 10))
      local bad = s.gap > math.ceil(cl.tickrate / math.max(acc.snapRate, 1)) + 0
      ui.rect(pass, gx + (i - 1) * 2, gy - gap * 5, 1.5, gap * 5, bad and 1 or 0.3, bad and 0.3 or 1, 0.3, 0.9)
    end
    -- frame time line
    local ft = hud.frameTimes
    for i = 2, #ft do
      ui.line(pass, gx + (i - 2) * 2, gy - ft[i - 1] * 1000, gx + (i - 1) * 2, gy - ft[i] * 1000, 1, 1, 1, 0.6)
    end
  end
end

-- the mic icon, centered on cx, cy, size pixels across (see the header)
local MIC_COLORS = {
  nomic = { 0.55, 0.55, 0.55 }, off = { 0.95, 0.25, 0.22 }, muted = { 0.95, 0.25, 0.22 },
  idle = { 0.75, 0.78, 0.75 }, live = { 0.85, 0.95, 0.85 }, speaking = { 0.35, 1, 0.45 },
}
function hud.drawMicIcon(pass, cx, cy, s)
  local st = voice.status()
  local speaking = st == 'live' and voice.speaking
  local c = MIC_COLORS[speaking and 'speaking' or st]
  local lv = math.min(1, voice.level * 3)
  local crossed = st == 'muted' or st == 'off' or st == 'nomic'
  -- halo: swells with your voice while it is sent; a faint red flicker when you talk into a muted mic
  if speaking then
    pass:setColor(c[1], c[2], c[3], 0.25 + 0.35 * lv)
    pass:circle(cx, cy, 0, s * (0.5 + 0.14 * lv))
  elseif st == 'muted' and lv > 0.15 then
    pass:setColor(c[1], c[2], c[3], 0.25 * lv)
    pass:circle(cx, cy, 0, s * 0.56)
  end
  pass:setColor(0.03, 0.03, 0.05, 0.6)
  pass:circle(cx, cy, 0, s * 0.5)
  -- the microphone: a capsule, its U-shaped holder, the stem and the foot
  local k = (st == 'live' and not speaking) and 0.8 or 1
  pass:setColor(c[1] * k, c[2] * k, c[3] * k, 1)
  local cw, ch, top = s * 0.24, s * 0.34, cy - s * 0.31
  ui.rect(pass, cx - cw / 2, top + cw / 2, cw, ch - cw, c[1] * k, c[2] * k, c[3] * k, 1)
  pass:circle(cx, top + cw / 2, 0, cw / 2)
  pass:circle(cx, top + ch - cw / 2, 0, cw / 2)
  local ay, R, t = cy - s * 0.1, s * 0.22, s * 0.032
  for i = 0, 16 do
    local a = math.pi * i / 16
    pass:circle(cx + R * math.cos(a), ay + R * math.sin(a), 0, t)
  end
  ui.rect(pass, cx - t, ay + R, t * 2, s * 0.11, c[1] * k, c[2] * k, c[3] * k, 1)
  ui.rect(pass, cx - s * 0.14, ay + R + s * 0.11, s * 0.28, t * 2, c[1] * k, c[2] * k, c[3] * k, 1)
  if crossed then
    -- a slash with a dark edge, so it reads over the microphone
    local len, th, ang = s * 0.8, s * 0.075, math.pi / 4
    pass:setColor(0.03, 0.03, 0.05, 0.9)
    pass:plane(cx, cy, 0, len + s * 0.04, th + s * 0.06, ang, 0, 0, 1)
    pass:setColor(c[1], c[2], c[3], 1)
    pass:plane(cx, cy, 0, len, th, ang, 0, 0, 1)
  end
end

-- a word or two beside the mic icon: for a moment after the switch changes, and while push to talk waits for its
-- button ('hold K', the key bound to +voicerecord; inVR: 'hold mic button', the VR panel in client/menus.lua).
-- Returns the text and its alpha, or nil.
function hud.micLabel(inVR)
  local st = voice.status()
  local since = voice.toggledAt and lovr.timer.getTime() - voice.toggledAt or 1e9
  if since < 1.5 then return st == 'muted' and 'muted' or 'mic on', math.min(1, (1.5 - since) / 0.4) end
  if st == 'nomic' then return 'no mic', 0.7 end
  if st == 'idle' and voice.connected and voice.mode() == 'ptt' then
    if inVR then return 'hold mic button', 0.7 end
    local key = input.binds.k == '+voicerecord' and 'k' or nil
    if not key then
      for k, c in pairs(input.binds) do if c == '+voicerecord' then key = k break end end
    end
    return key and ('hold ' .. key:upper()) or 'push to talk: bind +voicerecord', 0.7
  end
end

local function drawMic(pass, w, h)
  if not micIcon:bool() then return end
  local s = 44
  local x = (cl.health < 100 and hud.shouldDraw('CHudHealth')) and 210 or 30
  local cx, cy = x + s / 2, h - 54
  hud.drawMicIcon(pass, cx, cy, s)
  local label, a = hud.micLabel()
  if label then ui.text(pass, label, cx + s / 2 + 8, cy, 16, 1, 1, 1, a, 'left', 'middle') end
end

-- GMod's HUDShouldDraw: hook.Add('HUDShouldDraw', id, function(name) return false end) hides an element.
-- Names: CHudCrosshair, CHudUseHint, CHudHealth, CHudAmmo, CHudDamageIndicator, CHudVoiceStatus,
-- CHudDeathNotice (kill feed), CHudChat, CHudScoreboard, NetGraph, CHudGMod (the HUDPaint hook: addon HUDs),
-- CHudWeaponSelection (checked by the weapon_switcher addon); addon HUDs can check their own names with hud.shouldDraw
local function shouldDraw(name) return hook.Run('HUDShouldDraw', name) ~= false end
hud.shouldDraw = shouldDraw

---------------------------------------------------------------------------
function hud.draw(pass, w, h, dt)
  -- fps
  local ft = hud.frameTimes
  ft[#ft + 1] = dt
  if #ft > 170 then table.remove(ft, 1) end
  local sum = 0
  for _, t in ipairs(ft) do sum = sum + t end
  hud.fps = math.floor(#ft / math.max(sum, 1e-6) + .5)

  ui.begin(pass, w, h)

  if cl.state ~= 'connected' then
    local msg = cl.state == 'connecting' and (cl.progress or 'Connecting to ' .. tostring(cl.address) .. '...')
      or cl.problem or 'Not connected. Open the console (`) and type: connect <host>'
    -- a problem can be long: break it into lines
    local line, y = '', h / 2
    for word in (msg .. ' '):gmatch('(.-) ') do
      if line ~= '' and ui.textWidth(line .. ' ' .. word, 26) > w * 0.8 then
        ui.text(pass, line, w / 2, y, 26, 1, 1, 1, 1, 'center', 'middle')
        line, y = '', y + 32
      end
      line = line == '' and word or line .. ' ' .. word
    end
    ui.text(pass, line, w / 2, y, 26, 1, 1, 1, 1, 'center', 'middle')
  end

  if not drawhud:bool() then if shouldDraw('NetGraph') then drawNetGraph(pass, w, h) end return end

  -- damage flash
  if hud.flash and hud.flash > 0 and shouldDraw('CHudDamageIndicator') then ui.rect(pass, 0, 0, w, h, 0.8, 0, 0, hud.flash * 0.35) end

  if cl.state == 'connected' then
    local wdef = weapons.byId[cl.weapon]
    if crosshair:bool() and not cl.dead and shouldDraw('CHudCrosshair') then
      local c = wdef and wdef.damage and 7 or 3
      ui.rect(pass, w / 2 - c, h / 2 - 1, c * 2, 2, 1, 1, 1, 0.85)
      ui.rect(pass, w / 2 - 1, h / 2 - c, 2, c * 2, 1, 1, 1, 0.85)
      if hud.hitmarker and lovr.timer.getTime() - hud.hitmarker < 0.2 then
        for _, d in ipairs({ { 1, 1 }, { -1, 1 }, { 1, -1 }, { -1, -1 } }) do
          ui.line(pass, w / 2 + d[1] * 6, h / 2 + d[2] * 6, w / 2 + d[1] * 13, h / 2 + d[2] * 13, 1, 1, 1, 1)
        end
      end
    end

    -- Source-style damage direction indicator: an arc around the crosshair pointing at
    -- whoever last hurt us (the angle tracks the attacker live, fades out in ~1.5s)
    if shouldDraw('CHudDamageIndicator') and #hud.dmgDirs > 0 then
      local now = lovr.timer.getTime()
      local ox, _, oz = cl.localPosition()
      local fx, fz = -math.sin(input.yaw or 0), -math.cos(input.yaw or 0)
      local R = math.min(w, h) * 0.22
      local SPAN, N = math.rad(70), 14
      for i = #hud.dmgDirs, 1, -1 do
        local e = hud.dmgDirs[i]
        local age = now - e.t
        if age > 1.5 then
          table.remove(hud.dmgDirs, i)
        else
          local p = e.attacker and cl.players[e.attacker]
          local ax, az
          if p then ax, _, az = cl.playerState(p) end
          if ax then
            local dx, dz = ax - ox, az - oz
            if dx * dx + dz * dz > 0.25 then
              local th = math.atan2(fx * dz - fz * dx, fx * dx + fz * dz)
              local a = (1 - age / 1.5) * 0.9
              -- three thin concentric arcs fake a band of a few pixels
              for _, rad in ipairs({ R - 3, R, R + 3 }) do
                for k = 1, N do
                  local f0 = th - SPAN / 2 + SPAN * (k - 1) / N
                  local f1 = th - SPAN / 2 + SPAN * k / N
                  ui.line(pass, w / 2 + rad * math.sin(f0), h / 2 - rad * math.cos(f0),
                    w / 2 + rad * math.sin(f1), h / 2 - rad * math.cos(f1), 0.9, 0.16, 0.12, a)
                end
              end
            end
          end
        end
      end
    end

    -- carrying hint: a prop in +use reach (same range as server/grab.lua)
    if cl.world and cl.pred and not cl.dead and shouldDraw('CHudUseHint') then
      local hint
      if cl.held and cl.held.mode == 'hands' then
        hint = 'LMB throw    E drop    R + mouse rotate'
      else
        local x, y, z = require('client.view').aimOrigin() -- the eye (in VR the hand)
        local dx, dy, dz = util.viewDir(input.yaw, input.pitch)
        local c = cl.world:raycast(x, y, z, x + dx * 2.2, y + dy * 2.2, z + dz * 2.2, 'world prop ghost')
        local tag = c and c:getTag()
        local pr = (tag == 'prop' or tag == 'ghost') and c:getUserData()
        -- addons name their own use (hook UseHint(prop) -> text, e.g. the bonfire's "E light")
        if pr then hint = hook.Run('UseHint', pr) end
        if pr and not hint and not pr.frozen then hint = 'E pick up' end
      end
      if hint then ui.text(pass, hint, w / 2, h / 2 + 24, 15, 1, 1, 1, 0.75, 'center') end
    end

    -- health (hidden at full health) and ammo (the weapon name is in the weapon switcher, not here)
    if cl.health < 100 and shouldDraw('CHudHealth') then
      ui.rect(pass, 30, h - 80, 170, 52, 0, 0, 0, 0.4)
      ui.text(pass, 'HEALTH', 42, h - 70, 14, 1, 0.8, 0.3, 0.9)
      ui.text(pass, tostring(cl.health), 190, h - 54, 40, 1, cl.health < 30 and 0.2 or 0.85, cl.health < 30 and 0.2 or 0.4, 1, 'right', 'middle')
    end
    if wdef and cl.clip and wdef.clip and shouldDraw('CHudAmmo') then
      ui.rect(pass, w - 250, h - 80, 220, 52, 0, 0, 0, 0.4)
      ui.text(pass, cl.reloading and 'RELOADING' or 'AMMO', w - 240, h - 70, 14, 1, 0.8, 0.3, 0.9)
      ui.text(pass, tostring(cl.clip), w - 95, h - 54, 40, 1, cl.clip == 0 and 0.3 or 0.85, cl.clip == 0 and 0.3 or 0.4, 1, 'right', 'middle')
      ui.text(pass, '/ ' .. tostring(cl.reserve), w - 88, h - 46, 18, 1, 0.85, 0.4, 0.9, 'left', 'middle')
    end

    -- voice: your mic's switch, and who is talking
    local y = 200
    local showVoice = shouldDraw('CHudVoiceStatus')
    if showVoice then drawMic(pass, w, h) end
    if voice.transmitting and showVoice then
      ui.rect(pass, w - 220, y, 200, 26, 0.1, 0.4, 0.1, 0.6)
      ui.rect(pass, w - 220, y + 22, 200 * math.min(voice.level * 3, 1), 4, 0.4, 1, 0.4, 1)
      ui.text(pass, '🎤 you', w - 210, y + 4, 17, 1, 1, 1, 1)
      y = y + 30
    end
    for id, p in pairs(cl.players) do
      if showVoice and id ~= cl.myId and (p.talking or voice.isTalking(id)) then
        ui.rect(pass, w - 220, y, 200, 26, 0.1, 0.3, 0.1, 0.5)
        ui.text(pass, '🔊 ' .. p.name, w - 210, y + 4, 17, 1, 1, 1, 1)
        y = y + 30
      end
    end
  end

  if shouldDraw('CHudGMod') then hook.Run('HUDPaint', pass, w, h) end
  if shouldDraw('CHudDeathNotice') then drawKillfeed(pass, w, h) end
  if shouldDraw('CHudChat') then drawChat(pass, w, h) end
  if shouldDraw('NetGraph') then drawNetGraph(pass, w, h) end

  if hud.showpos then
    local x, y, z = cl.localPosition()
    local p = cl.pred
    ui.text(pass, string.format('pos %.2f %.2f %.2f  vel %.2f  ang %.1f %.1f  %s', x, y, z,
      p and math.sqrt(p.vx ^ 2 + p.vz ^ 2) or 0, math.deg(input.yaw), math.deg(input.pitch), p and (p.onground and 'ground' or 'air') or ''),
      w / 2, 8, 16, 1, 1, 1, 1, 'center', 'top', true)
  end
end

return hud
