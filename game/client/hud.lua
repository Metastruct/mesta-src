-- HUD: crosshair, health, chat, kill feed, scoreboard, net_graph.
local con = require 'shared.convar'
local proto = require 'shared.proto'
local weapons = require 'shared.weapons'
local vars = require 'shared.vars'
local util = require 'shared.util'
local ui = require 'client.ui'
local cl = require 'client.game'
local input = require 'client.input'
local voice = require 'client.voice'
local sounds = require 'client.sounds'

local hud = {
  chatOpen = false, chatText = '',
  scores = false,
  fps = 0, frameTimes = {},
}

local net_graph = con.var({ name = 'net_graph', default = 0, min = 0, max = 3, flags = { archive = true }, help = 'Network stats: 1 text, 2 + graph, 3 + more' })
local drawhud = con.var({ name = 'cl_drawhud', default = 1, help = 'Draw the HUD' })
local crosshair = con.var({ name = 'crosshair', default = 1, flags = { archive = true }, help = 'Draw crosshair' })

con.cmd('+showscores', function() hud.scores = true end)
con.cmd('-showscores', function() hud.scores = false end)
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
    if text ~= '' then cl.say(text) end
    hud.chatOpen = false
  elseif key == 'escape' then
    hud.chatOpen = false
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
      -- a message of several lines: the first one at the top, the rest under it, all above older messages
      local top = y - (#lines - 1) * lineH
      local x = 20
      if m.server then
        for j, line in ipairs(lines) do ui.text(pass, line, x, top + (j - 1) * lineH, size, 0.6, 0.85, 1, a) end
      else
        ui.text(pass, m.name .. ':', x, top, size, 1, 0.75, 0.3, a)
        local tx = 26 + ui.textWidth(m.name .. ':', size)
        for j, line in ipairs(lines) do ui.text(pass, line, tx, top + (j - 1) * lineH, size, 1, 1, 1, a) end
      end
      y = top - lineH
    end
  end
  if hud.chatOpen then
    ui.rect(pass, 14, boxTop, 520, boxH, 0, 0, 0, 0.6)
    local caret = math.floor(now * 2) % 2 == 0 and '_' or ''
    local tx = 22 + ui.textWidth('Say: ', size)
    ui.text(pass, 'Say:', 22, boxTop + 5, size, 1, 0.8, 0.3, 1)
    for j, line in ipairs(inputLines) do
      ui.text(pass, line .. (j == #inputLines and caret or ''), tx, boxTop + 5 + (j - 1) * lineH, size, 1, 1, 1, 1)
    end
    if #inputLines > 1 or hud.chatText == '' then
      ui.text(pass, 'Enter: send   Shift+Enter: new line', 534, boxTop + boxH - 16, 13, 0.7, 0.7, 0.7, 0.8, 'right')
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

local function drawScores(pass, w, h)
  if not hud.scores then return end
  local list = {}
  for _, p in pairs(cl.players) do list[#list + 1] = p end
  table.sort(list, function(a, b) return (a.kills or 0) > (b.kills or 0) end)
  local bw = 640
  local x, y = w / 2 - bw / 2, 120
  ui.rect(pass, x, y, bw, 60 + #list * 30, 0.05, 0.05, 0.08, 0.85)
  ui.text(pass, cl.hostname ~= '' and cl.hostname or 'Mesta', x + 16, y + 12, 24, 1, 0.8, 0.3, 1)
  ui.text(pass, string.format('%d players  |  tick %d', #list, cl.tickrate), x + bw - 16, y + 16, 16, 0.8, 0.8, 0.8, 1, 'right')
  y = y + 50
  for _, p in ipairs(list) do
    local me = p.id == cl.myId
    if me then ui.rect(pass, x + 6, y - 2, bw - 12, 28, 0.3, 0.2, 0.05, 0.6) end
    ui.text(pass, (p.talking and '🔊 ' or '') .. p.name, x + 16, y, 20, 1, 1, 1, 1)
    ui.text(pass, string.format('%d', p.kills or 0), x + bw - 200, y, 20, 1, 1, 1, 1, 'right')
    ui.text(pass, string.format('%d', p.deaths or 0), x + bw - 130, y, 20, 1, 1, 1, 1, 'right')
    ui.text(pass, string.format('%d', p.ping or 0), x + bw - 20, y, 20, 0.7, 0.9, 0.7, 1, 'right')
    y = y + 30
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
    local msg = cl.state == 'connecting' and ('Connecting to ' .. tostring(cl.address) .. '...') or 'Not connected. Open the console (`) and type: connect <host>'
    ui.text(pass, msg, w / 2, h / 2, 26, 1, 1, 1, 1, 'center', 'middle')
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
    if cl.dead then ui.text(pass, 'You are dead. Press JUMP to respawn', w / 2, h / 2 + 60, 28, 1, 0.3, 0.3, 1, 'center') end

    -- voice: who is talking
    local y = 200
    local showVoice = shouldDraw('CHudVoiceStatus')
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
  if shouldDraw('CHudScoreboard') then drawScores(pass, w, h) end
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
