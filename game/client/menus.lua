-- In-world menus (client/worldui.lua panels): the main menu and the scoreboard.
--   gamemenu (C on the desktop, Y, left B (Index) or the menu button on the left VR controller): weapons, the tool
--   menu, players, the avatar picker (every model in assets/avatars and addons' assets/avatars; sets cl_playermodel),
--   acts (act <name>).
--   +showscores (hold Tab): the scoreboard, each player with a picture in their colour (cl_playercolor, a disc with
--   their initial). Clicking a player opens their menu: goto, bring (aowl) and how far away they are.
--   The avatar picker and the cl_playercolor row in Settings have colour swatches.
--   Panels' titles (title = ...) are what other players see on your blue presence panel (addons/presence).
--   VR: the chat on the back of the left wrist (cl_vr_wristchat, a button in the main menu), and a keyboard panel to
--   type chat with the laser (main menu: Type chat). It types into hud.chatText like the desktop chat box, so the
--   live chat bubbles show it.
--   VR: the mic icon (hud.drawMicIcon: muted / on / speaking) on a small panel low and left in the view, only in the
--   headset (voice_icon 0 hides it). The main menu has Mic (mute / unmute) and Mic mode (voice_mode) buttons.
local ui = require 'client.ui'
local cl = require 'client.game'
local vr = require 'client.vr'
local vrhand = require 'client.vrhand'
local worldui = require 'client.worldui'
local weapons = require 'shared.weapons'
local avatar = require 'client.avatar'
local anims = require 'client.anims'
local hud = require 'client.hud'
local notify = require 'client.notify'
local voice = require 'client.voice'
local playercolor = require 'shared.playercolor'

local menus = {}

-- a button: drawn, and remembered in list for clicks. iconSlot (optional) names an icon in
-- assets/icons/<slot>.png (picked with tools/iconpicker); it is drawn at the left when present.
local function button(pass, list, x, y, w, h, label, selected, fn, iconSlot)
  local mx, my = ui.mouse()
  local hover = mx >= x and mx <= x + w and my >= y and my <= y + h
  ui.rect(pass, x, y, w, h, selected and 0.55 or (hover and 0.3 or 0.1), selected and 0.38 or (hover and 0.24 or 0.1),
    selected and 0.08 or (hover and 0.14 or 0.12), 0.95)
  local icon = iconSlot and ui.iconPath(iconSlot)
  if icon then ui.image(pass, icon, x + 12, y + (h - 26) / 2, 26, 26) end
  ui.text(pass, label, x + w / 2 + (icon and 13 or 0), y + h / 2, 26, 1, selected and 0.95 or 0.9, selected and 0.6 or 0.85, 1, 'center', 'middle')
  list[#list + 1] = { x = x, y = y, w = w, h = h, fn = fn }
end

local function clickList(list, mx, my)
  for _, b in ipairs(list) do
    if mx >= b.x and mx <= b.x + b.w and my >= b.y and my <= b.y + b.h then notify.click() b.fn() return true end
  end
end

---------------------------------------------------------------------------
-- a player's picture: a disc in their colour (cl_playercolor) with the first letter of their name, or a head and
-- shoulders when the name starts with a sign. Drawn from shapes, so it costs nothing to send (see addons/presence's
-- README for how uploaded pictures could replace it).
---------------------------------------------------------------------------
function menus.drawAvatarBadge(pass, p, cx, cy, radius)
  local r, g, b = cl.playerColor(p)
  ui.circle(pass, cx, cy, radius + 2, 0, 0, 0, 0.55)
  ui.circle(pass, cx, cy, radius, r, g, b, 1)
  -- dark marks on a light disc, light ones on a dark disc
  local light = 0.299 * r + 0.587 * g + 0.114 * b > 0.6
  local fr, fg, fb = 1, 1, 1
  if light then fr, fg, fb = 0.1, 0.1, 0.12 end
  local name = p.name or ''
  local first = name:match('^[\192-\247][\128-\191]*') or name:sub(1, 1)
  if first:match('^%w$') or #first > 1 then
    ui.text(pass, first:upper(), cx, cy + radius * 0.05, radius * 1.25, fr, fg, fb, 1, 'center', 'middle')
  else
    ui.circle(pass, cx, cy - radius * 0.25, radius * 0.32, fr, fg, fb, 0.92)
    ui.circle(pass, cx, cy + radius * 0.72, radius * 0.58, fr, fg, fb, 0.92, math.pi, 2 * math.pi)
  end
end

-- cl_playercolor's swatches in a row from x, y (the settings row and the avatar menu): the first one is "auto" (the
-- colour from your name, marked A), the current choice has a white frame. Adds their clicks to list.
function menus.colorSwatches(pass, list, x, y, size, gap)
  local var = con.get('cl_playercolor')
  if not var then return x end
  local cr, cg, cb = playercolor.parse(var:get())
  local mx, my = ui.mouse()
  local function swatch(r, g, b, value, selected, mark)
    local hover = mx >= x and mx <= x + size and my >= y and my <= y + size
    if selected or hover then ui.rect(pass, x - 3, y - 3, size + 6, size + 6, 1, 1, 1, selected and 1 or 0.5) end
    ui.rect(pass, x, y, size, size, r / 255, g / 255, b / 255, 1)
    if mark then ui.text(pass, mark, x + size / 2, y + size / 2, size * 0.6, 0.1, 0.1, 0.12, 1, 'center', 'middle') end
    list[#list + 1] = { x = x, y = y, w = size, h = size, fn = function() var:set(value) end }
    x = x + size + gap
  end
  local me = cl.players[cl.myId]
  local ar, ag, ab = playercolor.default(me and me.name or (con.get('name') and con.get('name'):get()) or '')
  swatch(ar, ag, ab, '', not cr, 'A')
  for _, c in ipairs(playercolor.SWATCHES) do
    swatch(c[1], c[2], c[3], playercolor.format(c[1], c[2], c[3]), cr == c[1] and cg == c[2] and cb == c[3])
  end
  return x
end

---------------------------------------------------------------------------
-- scoreboard
---------------------------------------------------------------------------
local scoreButtons = {}
-- a player's local wall-clock time from the UTC offset (minutes) their client told the server
local function localTimeStr(tzMin)
  if not tzMin then return '' end
  local d = os.date('!*t', os.time() + tzMin * 60)
  return string.format('%02d:%02d', d.hour, d.min)
end

-- s cut (at a UTF-8 character boundary) with '...' to fit maxW at size; nil when not even '...' fits
local function fitText(s, size, maxW)
  if ui.textWidth(s, size) <= maxW then return s end
  if ui.textWidth('...', size) > maxW then return nil end
  while #s > 0 do
    s = s:sub(1, -2)
    while #s > 0 and s:byte(#s) >= 128 and s:byte(#s) < 192 do s = s:sub(1, -2) end -- continuation bytes
    if #s > 0 and s:byte(#s) >= 192 then s = s:sub(1, -2) end -- a lead byte without its continuation
    if ui.textWidth(s .. '...', size) <= maxW then return s .. '...' end
  end
  return '...'
end

local function drawScores(pass, w, h)
  local rows = {}
  local mx, my = ui.mouse()
  local list = {}
  for _, p in pairs(cl.players) do list[#list + 1] = p end
  table.sort(list, function(a, b) return (a.id or 0) < (b.id or 0) end)
  ui.rect(pass, 0, 0, w, h, 0.05, 0.05, 0.08, 0.88)
  ui.text(pass, cl.hostname ~= '' and cl.hostname or 'Mesta', 24, 18, 36, 1, 0.8, 0.3, 1)
  ui.text(pass, string.format('%d players  |  tick %d', #list, cl.tickrate or 0), w - 24, 26, 22, 0.8, 0.8, 0.8, 1, 'right')
  local y = 80
  -- the "local time" header is a clock icon when one is picked (tools/iconpicker slot), else the words
  local clock = ui.iconPath('scoreboard.localtime')
  if clock then ui.image(pass, clock, w - 212, y - 1, 22, 22)
  else ui.text(pass, 'local time', w - 190, y, 20, 0.6, 0.6, 0.6, 1, 'right') end
  ui.text(pass, 'ping', w - 30, y, 20, 0.6, 0.6, 0.6, 1, 'right')
  y = y + 34
  for _, p in ipairs(list) do
    if y > h - 40 then break end
    local hover = my >= y - 4 and my <= y + 36 and mx >= 10 and mx <= w - 10
    if p.id == cl.myId then ui.rect(pass, 10, y - 4, w - 20, 40, 0.3, 0.2, 0.05, 0.6)
    elseif hover then ui.rect(pass, 10, y - 4, w - 20, 40, 0.3, 0.24, 0.14, 0.7) end
    if p.id ~= cl.myId then
      local id = p.id
      rows[#rows + 1] = { x = 10, y = y - 4, w = w - 20, h = 40, fn = function() menus.openPlayer(id, menus.scores) end }
    end
    -- the country flag (assets/flags/<cc>.png, FamFamFam) when the server knows where they are
    local flag = p.country and p.country ~= '' and ('assets/flags/' .. p.country:lower() .. '.png') or nil
    menus.drawAvatarBadge(pass, p, 42, y + 16, 17)
    if flag then ui.image(pass, flag, 70, y + 5, 32, 22) end
    local nr, ng, nb = playercolor.readable(cl.playerColor(p))
    local nameText = (p.talking and '🔊 ' or '') .. p.name
    local nameX = flag and 114 or 70
    ui.text(pass, nameText, nameX, y, 30, nr, ng, nb, 1)
    -- what they are busy with (PlayerActivity hook: the reserve addon's "in <minigame>"), right-aligned before the
    -- time column and cut with '...' so it never runs into a long name
    local act = hook.Run('PlayerActivity', p)
    if act then
      local label = fitText(tostring(act), 24, (w - 310) - (nameX + ui.textWidth(nameText, 30) + 20))
      if label then ui.text(pass, label, w - 310, y + 4, 24, 1, 0.75, 0.3, 1, 'right') end
    end
    ui.text(pass, localTimeStr(p.tzOff), w - 190, y, 30, 1, 1, 1, 1, 'right')
    ui.text(pass, string.format('%d', p.ping or 0), w - 30, y, 30, 0.7, 0.9, 0.7, 1, 'right')
    y = y + 44
  end
  ui.text(pass, 'click a player for goto and bring', w / 2, h - 30, 20, 0.6, 0.6, 0.6, 1, 'center')
  scoreButtons = rows
end
menus.scores = worldui.new('scores', { w = 1000, h = 640, draw = drawScores, presence = false,
  click = function(mx, my) clickList(scoreButtons, mx, my) end })
con.cmd('+showscores', function() worldui.open(menus.scores) end, 'Scoreboard (hold Tab)')
con.cmd('-showscores', function() worldui.close(menus.scores) end)

---------------------------------------------------------------------------
-- one player: goto, bring, distance
---------------------------------------------------------------------------
local playerButtons, playerId = {}, nil
local function drawPlayer(pass, w, h)
  local list = {}
  local p = playerId and cl.players[playerId]
  ui.rect(pass, 0, 0, w, h, 0.04, 0.04, 0.06, 0.9)
  if not p then
    ui.text(pass, 'That player left', 30, 22, 36, 1, 0.8, 0.3, 1)
  else
    ui.text(pass, p.name, 30, 22, 40, 1, 0.8, 0.3, 1)
    local mx, my, mz = cl.localPosition()
    local dist = '?'
    if mx and p.rx then dist = string.format('%d m away', math.floor(math.sqrt((p.rx - mx) ^ 2 + (p.ry - my) ^ 2 + (p.rz - mz) ^ 2) + 0.5)) end
    ui.text(pass, dist, w - 30, 34, 26, 0.8, 0.9, 1, 1, 'right')
    if p.dead then ui.text(pass, 'dead', 30, 76, 22, 1, 0.4, 0.4, 1) end
    local id = p.id
    button(pass, list, 30, 120, 330, 80, 'Go to them', false, function()
      cl.say('!goto ' .. id)
      worldui.closeAll()
    end)
    button(pass, list, 380, 120, 330, 80, 'Bring them here', false, function()
      cl.say('!bring ' .. id)
      worldui.closeAll()
    end)
  end
  button(pass, list, 30, h - 80, 250, 60, 'Back', false, function()
    worldui.close(menus.player)
    worldui.open(menus.scores, menus.player)
  end)
  button(pass, list, w - 280, h - 80, 250, 60, 'Close', false, function() worldui.closeAll() end)
  playerButtons = list
end
menus.player = worldui.new('player', { w = 740, h = 320, draw = drawPlayer, title = 'Players',
  click = function(mx, my) clickList(playerButtons, mx, my) end })
function menus.openPlayer(id, from)
  playerId = id
  worldui.close(from)
  worldui.open(menus.player, from)
end

---------------------------------------------------------------------------
-- main menu
---------------------------------------------------------------------------
local mainButtons = {}
local MIC_MODE_NAMES = { toggle = 'toggle', ptt = 'push to talk', open = 'open' }
-- the value after a convar's current one in its choices (con.var{ choices = ... }), wrapping around
local function nextChoice(v, step)
  local ch = v.choices
  for i, c in ipairs(ch) do
    if c == v.value then return ch[(i - 1 + (step or 1)) % #ch + 1] end
  end
  return ch[1]
end
local wristChat = con.var({ name = 'cl_vr_wristchat', default = 1, flags = { archive = true },
  help = 'VR: show the chat on the back of your left wrist' })
local function drawMain(pass, w, h)
  local list = {}
  ui.rect(pass, 0, 0, w, h, 0.04, 0.04, 0.06, 0.88)
  ui.text(pass, 'Menu', 30, 22, 40, 1, 0.8, 0.3, 1)
  ui.text(pass, 'C (desktop) or Y / left B (VR) closes', w - 30, 34, 20, 0.6, 0.6, 0.6, 1, 'right')
  if web and web.available() then -- addons/web
    button(pass, list, 150, 18, 170, 60, 'Web page', false, function()
      worldui.close(menus.main)
      con.exec('web')
    end, 'menu.web')
  end
  local y = 110
  button(pass, list, 30, y, 290, 70, 'Weapons', false, function()
    worldui.close(menus.main)
    worldui.open(menus.weapons, menus.main)
  end, 'menu.weapons')
  button(pass, list, 340, y, 290, 70, 'Tools & props', false, function()
    local tg = weapons.byName.toolgun -- its addon adds openMenu
    if tg and tg.openMenu then
      worldui.close(menus.main)
      tg.openMenu(menus.main)
    end
  end, 'menu.tools')
  button(pass, list, 650, y + 172, 250, 70, 'Players', menus.scores.open, function()
    if menus.scores.open then worldui.close(menus.scores) else
      worldui.close(menus.main)
      worldui.open(menus.scores, menus.main)
    end
  end, 'menu.players')
  button(pass, list, 650, y, 250, 70, 'Close', false, function() worldui.closeAll() end, 'menu.close')
  button(pass, list, 340, y + 86, 290, 70, 'Avatar', false, function()
    worldui.close(menus.main)
    worldui.open(menus.avatars, menus.main)
  end, 'menu.avatar')
  button(pass, list, 340, y + 172, 290, 70, 'Acts', false, function()
    worldui.close(menus.main)
    worldui.open(menus.acts, menus.main)
  end, 'menu.acts')
  if vr.enabled then
    button(pass, list, 30, y + 86, 290, 70, 'Chat on wrist', wristChat:bool(), function()
      wristChat:set(wristChat:bool() and '0' or '1')
    end, 'menu.vr_wristchat')
    local snap = con.get('cl_vr_snapturn')
    button(pass, list, 30, y + 172, 290, 70, snap and snap:bool() and 'Turning: snap' or 'Turning: smooth', false, function()
      if snap then snap:set(snap:bool() and '0' or '1') end
    end, 'menu.vr_turning')
    button(pass, list, 650, y + 86, 250, 70, 'Type chat', false, function()
      worldui.close(menus.main)
      worldui.open(menus.keyboard, menus.main)
    end, 'menu.vr_typechat')
  end
  button(pass, list, 30, y + 258, 290, 70, 'Settings', false, function()
    worldui.close(menus.main)
    worldui.open(menus.settings, menus.main)
  end, 'menu.settings')
  -- the mic switch and its mode (client/voice.lua), so VR players without a mic button have them too
  local muted = voice.isMuted()
  button(pass, list, 340, y + 258, 290, 70, muted and 'Mic: muted' or 'Mic: on', not muted, function()
    voice.setMuted(not muted)
  end, 'menu.mic')
  local mode = con.get('voice_mode')
  button(pass, list, 650, y + 258, 250, 70, 'Mic mode: ' .. (MIC_MODE_NAMES[voice.mode()] or voice.mode()), false, function()
    if mode then mode:set(nextChoice(mode)) end
  end, 'menu.micmode')
  mainButtons = list
end
menus.main = worldui.new('main', { w = 940, h = 450, draw = drawMain, title = 'Menu',
  click = function(mx, my) clickList(mainButtons, mx, my) end })

---------------------------------------------------------------------------
-- VR keyboard: point and pull the trigger on keys; Send sends the line and keeps the keyboard open. It types chat, unless
-- menus.typeTarget is set: { text = fn -> the line shown, type = fn(s), erase = fn, send = fn, sendLabel, closed = fn } (addons/web)
---------------------------------------------------------------------------
local ROWS = {
  { '1', '2', '3', '4', '5', '6', '7', '8', '9', '0', '-', '?' },
  { 'q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p', 'å', '!' },
  { 'a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l', 'ö', 'ä', "'" },
  { 'z', 'x', 'c', 'v', 'b', 'n', 'm', ',', '.', ':', '/', '@' },
}
local UPPER = { ['å'] = 'Å', ['ö'] = 'Ö', ['ä'] = 'Ä' }
local kbButtons, shift = {}, false
local function typeText(s)
  if menus.typeTarget then return menus.typeTarget.type(s) end
  if #hud.chatText + #s <= 400 then hud.chatText = hud.chatText .. s end
end
local function backspace()
  if menus.typeTarget then return menus.typeTarget.erase() end
  local t = hud.chatText
  if t == '' then return end
  local i = #t
  while i > 1 and bit.band(t:byte(i), 0xC0) == 0x80 do i = i - 1 end -- a whole utf8 character
  hud.chatText = t:sub(1, i - 1)
end
local function drawKeyboard(pass, w, h)
  local list = {}
  ui.rect(pass, 0, 0, w, h, 0.04, 0.04, 0.06, 0.9)
  -- the line being typed (its end, when it doesn't fit)
  ui.rect(pass, 20, 16, w - 40, 56, 0, 0, 0, 0.6)
  local target = menus.typeTarget
  local text = target and target.text():sub(-200) or hud.chatText
  while text ~= '' and ui.textWidth(text, 30) > w - 80 do text = text:sub(2) end
  while text ~= '' and bit.band(text:byte(1), 0xC0) == 0x80 do text = text:sub(2) end
  local caret = math.floor(lovr.timer.getTime() * 2) % 2 == 0 and '_' or ''
  ui.text(pass, (text == '' and caret == '' and 'Say something' or text .. caret), 34, 28, 30, 1, 1, 1, text == '' and 0.5 or 1)
  local kw, kh, gap = 88, 70, 8
  local x0, y0 = (w - (12 * kw + 11 * gap)) / 2, 90
  for r, row in ipairs(ROWS) do
    for c, k in ipairs(row) do
      local label = shift and (UPPER[k] or k:upper()) or k
      button(pass, list, x0 + (c - 1) * (kw + gap), y0 + (r - 1) * (kh + gap), kw, kh, label, false, function()
        typeText(label)
        shift = false
      end)
    end
  end
  local y = y0 + 4 * (kh + gap)
  button(pass, list, x0, y, 2 * kw + gap, kh, 'Shift', shift, function() shift = not shift end)
  button(pass, list, x0 + 2 * (kw + gap), y, 6 * kw + 5 * gap, kh, 'Space', false, function() typeText(' ') end)
  button(pass, list, x0 + 8 * (kw + gap), y, 2 * kw + gap, kh, 'Erase', false, backspace)
  button(pass, list, x0 + 10 * (kw + gap), y, 2 * kw + gap, kh, target and target.sendLabel or 'Send', false, function()
    if menus.typeTarget then return menus.typeTarget.send() end
    local t = hud.chatText:gsub('^%s+', ''):gsub('%s+$', '')
    hud.chatText = ''
    if t ~= '' then cl.say(t) end
  end)
  button(pass, list, x0, y + kh + gap, 3 * kw + 2 * gap, 56, 'Close', false, function() worldui.close(menus.keyboard) end)
  kbButtons = list
end
menus.keyboard = worldui.new('keyboard', { w = 1200, h = 560, draw = drawKeyboard, presence = false, -- typing has its chat bubble
  click = function(mx, my) clickList(kbButtons, mx, my) end,
  onOpen = function() hud.vrTyping = not menus.typeTarget end,
  onClose = function()
    hud.vrTyping = false
    if menus.typeTarget then menus.typeTarget.closed() end
  end })

---------------------------------------------------------------------------
-- avatar picker
---------------------------------------------------------------------------
local avatarButtons, avatarNames = {}, nil
local function prettyName(n) return (n:gsub('[_%-]', ' '):gsub('^%l', string.upper)) end
local function drawAvatars(pass, w, h)
  local list = {}
  avatarNames = avatarNames or avatar.list()
  local current = con.get('cl_playermodel') and con.get('cl_playermodel'):get()
  ui.rect(pass, 0, 0, w, h, 0.04, 0.04, 0.06, 0.88)
  ui.text(pass, 'Avatar', 30, 22, 40, 1, 0.8, 0.3, 1)
  ui.text(pass, 'models in assets/avatars and addons', w - 30, 34, 20, 0.6, 0.6, 0.6, 1, 'right')
  local bw, bh = 280, 58
  for i, n in ipairs(avatarNames) do
    local col, row = (i - 1) % 3, math.floor((i - 1) / 3)
    local by = 92 + row * (bh + 12)
    if by + bh > h - 140 then break end
    button(pass, list, 30 + col * (bw + 15), by, bw, bh, prettyName(n), n == current, function()
      con.exec('cl_playermodel ' .. n)
    end)
  end
  -- cl_playercolor: the name tag, the scoreboard picture and this default avatar's tint
  ui.text(pass, 'Colour', 30, h - 126, 26, 1, 1, 1, 1)
  menus.colorSwatches(pass, list, 140, h - 130, 36, 8)
  button(pass, list, 30, h - 80, 250, 60, 'Back', false, function()
    worldui.close(menus.avatars)
    worldui.open(menus.main, menus.avatars)
  end)
  button(pass, list, w - 280, h - 80, 250, 60, 'Close', false, function() worldui.closeAll() end)
  avatarButtons = list
end
-- 620 tall: five rows of models (15) above the colour row
menus.avatars = worldui.new('avatars', { w = 940, h = 620, draw = drawAvatars, title = 'Avatar',
  click = function(mx, my) clickList(avatarButtons, mx, my) end,
  onClose = function() avatarNames = nil end }) -- listed again next time (addons may have added models)

-- weapons, by slot
---------------------------------------------------------------------------
local weaponButtons = {}
local function drawWeapons(pass, w, h)
  local list = {}
  ui.rect(pass, 0, 0, w, h, 0.04, 0.04, 0.06, 0.88)
  ui.text(pass, 'Weapons', 30, 22, 40, 1, 0.8, 0.3, 1)
  local bw, bh, n = 205, 58, 0
  for slot = 1, weapons.SLOT_COUNT do
    -- hook WeaponHidden(w): true leaves it out (addons/vr_holster: the weapon behind your head)
    for _, wd in ipairs(weapons.slots[slot] or {}) do
      if hook.Run('WeaponHidden', wd) == true then goto continue end
      local col, row = n % 4, math.floor(n / 4)
      local by = 92 + row * (bh + 12)
      if by + bh <= h - 90 then
        button(pass, list, 30 + col * (bw + 15), by, bw, bh, wd.print or wd.name, cl.weapon == wd.id, function()
          cl.setWeapon(wd.id)
          worldui.closeAll()
        end)
      end
      n = n + 1
      ::continue::
    end
  end
  button(pass, list, 30, h - 80, 250, 60, 'Back', false, function()
    worldui.close(menus.weapons)
    worldui.open(menus.main, menus.weapons)
  end)
  button(pass, list, w - 280, h - 80, 250, 60, 'Close', false, function() worldui.closeAll() end)
  weaponButtons = list
end
menus.weapons = worldui.new('weapons', { w = 940, h = 560, draw = drawWeapons, title = 'Weapons',
  click = function(mx, my) clickList(weaponButtons, mx, my) end })

-- acts (addons/acts: act dance, ...)
---------------------------------------------------------------------------
local actButtons = {}
local function drawActs(pass, w, h)
  local list = {}
  ui.rect(pass, 0, 0, w, h, 0.04, 0.04, 0.06, 0.88)
  ui.text(pass, 'Acts', 30, 22, 40, 1, 0.8, 0.3, 1)
  ui.text(pass, 'everyone sees it; moving stops it', w - 30, 34, 20, 0.6, 0.6, 0.6, 1, 'right')
  local bw, bh = 205, 58
  for i, n in ipairs(anims.list()) do
    local col, row = (i - 1) % 4, math.floor((i - 1) / 4)
    local by = 92 + row * (bh + 12)
    if by + bh > h - 90 then break end
    button(pass, list, 30 + col * (bw + 15), by, bw, bh, prettyName(n), false, function()
      con.exec('act ' .. n)
      worldui.closeAll()
    end)
  end
  button(pass, list, 30, h - 80, 250, 60, 'Back', false, function()
    worldui.close(menus.acts)
    worldui.open(menus.main, menus.acts)
  end)
  button(pass, list, w - 280, h - 80, 250, 60, 'Close', false, function() worldui.closeAll() end)
  actButtons = list
end
menus.acts = worldui.new('acts', { w = 940, h = 560, draw = drawActs, title = 'Acts',
  click = function(mx, my) clickList(actButtons, mx, my) end })

---------------------------------------------------------------------------
-- settings: every convar, grouped by prefix, searchable, editable
--   desktop: type to filter, click a value to edit it (numbers and strings by typing,
--   0/1 toggles on click), up/down picks, enter commits, left/right nudges numbers,
--   page up/down scrolls. VR: laser clicks, right stick scrolls, typing needs a keyboard.
---------------------------------------------------------------------------
local setQuery, setEdit, setSel, setScroll, setStatus = '', nil, 1, 0, ''
local setStatusAt = 0

local function vtype(v)
  if v.choices then return 'choice' end
  local s = v.value
  if s == '0' or s == '1' or s == 'false' or s == 'true' then return 'bool' end
  if tonumber(s) then return 'num' end
  return 'str'
end

local function setStep(v)
  local n = tonumber(v.value) or 0
  if n == math.floor(n) then return 1 end
  return 0.01
end

local function setStatus_(s)
  setStatus, setStatusAt = s, lovr.timer.getTime()
end

-- the convars whose name or help contains the query, grouped by the prefix before the first '_'
local function setRows()
  local q = setQuery:lower()
  local byGroup, groups = {}, {}
  for name, v in pairs(con.vars) do
    if q == '' or name:lower():find(q, 1, true) or v.help:lower():find(q, 1, true) then
      local g = name:match('^([^_]+)_') or 'other'
      byGroup[g] = byGroup[g] or {}
      byGroup[g][#byGroup[g] + 1] = v
    end
  end
  for g in pairs(byGroup) do groups[#groups + 1] = g end
  table.sort(groups)
  local rows = {}
  for _, g in ipairs(groups) do
    table.sort(byGroup[g], function(a, b) return a.name < b.name end)
    for _, v in ipairs(byGroup[g]) do rows[#rows + 1] = { group = g, v = v } end
  end
  return rows
end

local setClicks = {}
local function drawSettings(pass, w, h)
  local list = {}
  setClicks = list
  local mx, my = ui.mouse()
  ui.rect(pass, 0, 0, w, h, 0.04, 0.04, 0.06, 0.92)
  ui.text(pass, 'Settings', 30, 20, 40, 1, 0.8, 0.3, 1)
  ui.text(pass, 'type to search - click a value to edit it - enter commits - left/right nudges - page up/down scrolls - esc closes', w - 30, 32, 18, 0.6, 0.6, 0.6, 1, 'right')
  -- search box
  local carets = math.floor(lovr.timer.getTime() * 2) % 2 == 0 and '_' or ''
  ui.rect(pass, 24, 76, w - 48, 48, 0, 0, 0, 0.55)
  ui.text(pass, (setQuery == '' and 'search convars...' or setQuery .. carets), 36, 86, 26, 1, 1, 1, setQuery == '' and 0.45 or 1)
  local rows = setRows()
  setSel = math.max(1, math.min(setSel, #rows))
  local rowH = 46
  local first = math.floor(math.max(0, math.min(setScroll, math.max(0, #rows - math.floor((h - 190) / rowH)))))
  if first ~= setScroll then setScroll = first end
  local cy = 148
  local lastGroup
  for i = first + 1, #rows do
    local r = rows[i]
    if r.group ~= lastGroup then
      lastGroup = r.group
      ui.text(pass, r.group:upper(), 30, cy, 20, 0.5, 0.7, 0.5, 1)
      cy = cy + 26
    end
    local ry = cy
    cy = cy + rowH
    if ry > h - 60 then break end
    local hover = mx >= 24 and mx <= w - 24 and my >= ry - 4 and my <= ry + 34
    local sel = i == setSel
    if sel then ui.rect(pass, 24, ry - 4, w - 48, 40, 0.3, 0.24, 0.14, 0.8)
    elseif hover then ui.rect(pass, 24, ry - 4, w - 24 - 24, 40, 0.2, 0.18, 0.12, 0.7) end
    local v = r.v
    local t = vtype(v)
    ui.text(pass, v.name, 36, ry, 24, 1, 1, 1, sel and 1 or 0.85)
    -- value on the right, per type
    if t == 'choice' then
      -- a click (or left / right) steps through the choices; the next ones are listed dimmed
      ui.text(pass, v.value, w - 250, ry, 24, 0.95, 0.85, 0.5, 1)
      ui.text(pass, table.concat(v.choices, ' / '), w - 290, ry + 4, 18, 0.6, 0.6, 0.6, 1, 'right')
      list[#list + 1] = { x = w - 280, y = ry - 4, w = 260, h = 40, fn = function()
        setSel = i v:set(nextChoice(v)) setStatus_(v.name .. ' = ' .. v.value)
      end }
    elseif t == 'bool' then
      local on = v:bool()
      local lb = v.labels -- e.g. voice_mute: 'muted' (red) / 'mic on' (green), not a backwards-reading 'on'
      local good = on ~= (lb and lb.invert or false)
      ui.text(pass, lb and (on and lb.on or lb.off) or (on and 'on' or 'off'), w - 250, ry, 24,
        good and 0.5 or 0.9, good and 0.9 or 0.5, 0.6, 1)
      list[#list + 1] = { x = w - 280, y = ry - 4, w = 260, h = 40, fn = function()
        setSel = i v:set(on and '0' or '1') setStatus_(v.name .. ' = ' .. (on and '0' or '1'))
      end }
    elseif t == 'num' then
      ui.text(pass, setEdit and setEdit .. carets or v.value, w - 250, ry, 24, setEdit and 1 or 0.8, setEdit and 0.9 or 0.7, setEdit and 0.6 or 0.9, 1)
      ui.text(pass, '-', w - 440, ry, 24, 0.7, 0.7, 0.7, 1, 'center')
      ui.text(pass, '+', w - 140, ry, 24, 0.7, 0.7, 0.7, 1, 'center')
      list[#list + 1] = { x = w - 280, y = ry - 4, w = 260, h = 40, fn = function()
        setSel = i setEdit = v.value
      end }
      list[#list + 1] = { x = w - 470, y = ry - 4, w = 60, h = 40, fn = function()
        setSel = i v:set(tostring(math.floor(v:num() / setStep(v) + 0.5) * setStep(v) - setStep(v)))
      end }
      list[#list + 1] = { x = w - 170, y = ry - 4, w = 60, h = 40, fn = function()
        setSel = i v:set(tostring(math.floor(v:num() / setStep(v) + 0.5) * setStep(v) + setStep(v)))
      end }
    else
      -- your colour gets swatches next to its value (click one, or edit the "r g b" text)
      if v.name == 'cl_playercolor' then menus.colorSwatches(pass, list, w - 760, ry, 30, 6) end
      ui.text(pass, '"' .. v.value .. '"', w - 320, ry, 24, 0.8, 0.7, 0.9, 1)
      list[#list + 1] = { x = w - 350, y = ry - 4, w = 330, h = 40, fn = function()
        setSel = i setEdit = v.value
      end }
    end
    if sel then
      local info = v.name .. ' = ' .. v.value
      if v.value ~= v.default then info = info .. '  (default ' .. v.default .. ')' end
      if v.help ~= '' then info = info .. ' - ' .. v.help end
      if #info > 90 then info = info:sub(1, 90) end
      ui.text(pass, info, w - 30, h - 40, 20, 0.7, 0.7, 0.7, 1, 'right')
    end
  end
  local fresh = lovr.timer.getTime() - setStatusAt < 4
  ui.text(pass, string.format('%d convars%s', #rows, setQuery ~= '' and ' match' or ''), 30, h - 40, 20, 0.6, 0.6, 0.6, 1)
  if fresh and setStatus ~= '' then ui.text(pass, setStatus, w / 2, h - 40, 20, 0.5, 0.9, 0.5, 1, 'center') end
end

local function settingsClick(x, y)
  for _, b in ipairs(setClicks) do
    if x >= b.x and x <= b.x + b.w and y >= b.y and y <= b.y + b.h then notify.click() b.fn() return end
  end
end

local function settingsScroll(pixels)
  setScroll = math.max(0, setScroll + pixels / 46)
end

menus.settings = worldui.new('settings', { w = 1200, h = 760, draw = drawSettings, click = settingsClick, title = 'Settings',
  scroll = settingsScroll,
  onClose = function() setEdit, setSel, setScroll = nil, 1, 0 end })

function menus.settingsKey(key)
  if key == 'escape' then
    if setEdit then setEdit = nil else worldui.close(menus.settings) end
    return
  elseif key == 'backspace' then
    if setEdit then setEdit = setEdit:sub(1, -2) else setQuery = setQuery:sub(1, -2) end
    return
  elseif key == 'return' or key == 'enter' or key == 'kpenter' then
    if setEdit then
      local v = nil
      -- commit what is being edited into the row it belongs to
      local rows = setRows()
      local r = rows[setSel]
      if r then v = r.v end
      if v then
        local n = tonumber(setEdit)
        if vtype(v) == 'num' and not n then setStatus_('not a number: ' .. setEdit)
        else v:set(setEdit) setStatus_(v.name .. ' = ' .. v.value) end
      end
      setEdit = nil
    end
    return
  elseif key == 'up' then
    setSel = math.max(1, setSel - 1)
  elseif key == 'down' then
    setSel = setSel + 1
  elseif key == 'pageup' then
    setScroll = math.max(0, setScroll - 8)
  elseif key == 'pagedown' then
    setScroll = setScroll + 8
  elseif key == 'left' or key == 'right' then
    local rows = setRows()
    local r = rows[setSel]
    if r and vtype(r.v) == 'choice' then
      r.v:set(nextChoice(r.v, key == 'right' and 1 or -1))
      setStatus_(r.v.name .. ' = ' .. r.v.value)
    elseif r and vtype(r.v) == 'num' then
      local step = setStep(r.v)
      local d = key == 'right' and step or -step
      r.v:set(tostring(math.floor(r.v:num() / step + 0.5) * step + d))
      setStatus_(r.v.name .. ' = ' .. r.v.value)
    end
  elseif #key == 1 then
    setQuery = (setQuery .. key:lower()):sub(-40)
    setSel = 1
    setScroll = 0
  end
end

function menus.textinput(text)
  if setEdit then setEdit = setEdit .. text else setQuery = (setQuery .. text):sub(-40) end
end

con.cmd('settings', function() worldui.toggle(menus.settings) end, 'Browse and change convars')

-- the main menu toggles; when another menu it opened is showing, the button closes that instead
con.cmd('gamemenu', function()
  if menus.main.open then worldui.close(menus.main)
  elseif worldui.anyOpen() then worldui.closeAll()
  else worldui.open(menus.main) end
end, 'Open or close the main menu (weapons, tools, players)')

---------------------------------------------------------------------------
-- VR wrist chat: the newest messages on the back of the left wrist, like a watch
---------------------------------------------------------------------------
-- words onto lines no wider than width
local function wrap(text, size, width)
  local out = {}
  for para in (text .. '\n'):gmatch('(.-)\n') do
    local line = ''
    for word in para:gmatch('%S+') do
      local try = line == '' and word or (line .. ' ' .. word)
      if line ~= '' and ui.textWidth(try, size) > width then out[#out + 1] = line line = word else line = try end
    end
    out[#out + 1] = line
  end
  return out
end

local function drawWristChat(pass, w, h)
  ui.rect(pass, 0, 0, w, h, 0.03, 0.03, 0.05, 0.82)
  ui.text(pass, 'Chat', 14, 8, 26, 1, 0.8, 0.3, 1)
  local size, lineH = 30, 36
  local y = h - 10
  for i = #cl.chat, 1, -1 do
    local m = cl.chat[i]
    local prefix = m.server and '' or (m.name .. ': ')
    local lines = wrap(prefix .. m.text, size, w - 28)
    for j = #lines, 1, -1 do
      y = y - lineH
      if y < 42 then return end
      local r, g, b = 1, 1, 1
      if m.server then r, g, b = 0.6, 0.85, 1 end
      ui.text(pass, lines[j], 14, y, size, r, g, b, 1)
      if j == 1 and prefix ~= '' then ui.text(pass, m.name .. ':', 14, y, size, 1, 0.75, 0.3, 1) end
    end
  end
end

local WRIST_W = 0.2 -- meters
-- on the back of the left wrist, the text running along the forearm toward the hand, its top away from you when you
-- look at it like a watch. Placed in the hand frame (client/vrhand.lua: -Z along the fingers, +X leaves the left
-- palm), which is the controller's grip turned so the fingers point forward, not up the handle
menus.wristChat = worldui.new('wristchat', { w = 640, h = 380, pinned = true, draw = drawWristChat,
  follow = function(pose)
    if not wristChat:bool() then return nil end
    local x, y, z, qx, qy, qz, qw = vr.worldPose('hand/left')
    if not x then return nil end
    local q = vrhand.fromGrip(quat.pack(qx, qy, qz, qw), true, true)
    pose:identity():translate(x, y, z):rotate(q):translate(-0.05, 0, 0.13)
      :rotate(math.pi, 0.70710678, 0, -0.70710678)
    return WRIST_W
  end })
if vr.enabled then worldui.open(menus.wristChat) end

---------------------------------------------------------------------------
-- VR mic icon: head-locked low on the left of the view (where VRChat shows its own), drawn only in the headset
---------------------------------------------------------------------------
-- the icon is 128 px, 0.045 m across 0.6 m in front of the eyes (about 4 degrees); hud.micLabel's words go to its
-- right (a short dark strip behind them), so the panel is wider than the icon
local MIC_PX, MIC_PANEL_PX = 128, 448
local MIC_W = 0.045 * MIC_PANEL_PX / MIC_PX
local MIC_SHIFT = 0.045 * (MIC_PANEL_PX / 2 - MIC_PX / 2) / MIC_PX -- panel center to icon center, meters
menus.micIcon = worldui.new('micicon', { w = MIC_PANEL_PX, h = MIC_PX, pinned = true, headsetOnly = true,
  draw = function(pass, w, h)
    hud.drawMicIcon(pass, MIC_PX / 2, h / 2, MIC_PX * 0.96)
    local label, a = hud.micLabel(true)
    if label then
      local size = 40
      ui.rect(pass, MIC_PX + 4, h / 2 - size * 0.7, ui.textWidth(label, size) + 24, size * 1.4, 0.03, 0.03, 0.05, 0.6 * a)
      ui.text(pass, label, MIC_PX + 16, h / 2, size, 1, 1, 1, a, 'left', 'middle')
    end
  end,
  follow = function(pose)
    if not hud.micIconVar:bool() or not hud.shouldDraw('CHudVoiceStatus') then return nil end
    local x, y, z, qx, qy, qz, qw = vr.worldPose('head')
    if not x then return nil end
    local angle, ax, ay, az = quat.pack(qx, qy, qz, qw):toangleaxis()
    pose:identity():translate(x, y, z):rotate(angle, ax, ay, az):translate(-0.16 + MIC_SHIFT, -0.17, -0.6)
    return MIC_W
  end })
if vr.enabled then worldui.open(menus.micIcon) end

return menus
