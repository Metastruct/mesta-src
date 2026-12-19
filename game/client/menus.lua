-- In-world menus (client/worldui.lua panels): the main menu and the scoreboard.
--   gamemenu (C on the desktop, Y or the menu button on the left VR controller): weapons, the tool menu, players,
--   the avatar picker (every model in assets/avatars and addons' assets/avatars; sets cl_playermodel).
--   +showscores (hold Tab): the scoreboard.
--   VR: the chat on the back of the left wrist (cl_vr_wristchat, a button in the main menu).
local ui = require 'client.ui'
local cl = require 'client.game'
local vr = require 'client.vr'
local worldui = require 'client.worldui'
local weapons = require 'shared.weapons'
local avatar = require 'client.avatar'

local menus = {}

-- a button: drawn, and remembered in list for clicks
local function button(pass, list, x, y, w, h, label, selected, fn)
  local mx, my = ui.mouse()
  local hover = mx >= x and mx <= x + w and my >= y and my <= y + h
  ui.rect(pass, x, y, w, h, selected and 0.55 or (hover and 0.3 or 0.1), selected and 0.38 or (hover and 0.24 or 0.1),
    selected and 0.08 or (hover and 0.14 or 0.12), 0.95)
  ui.text(pass, label, x + w / 2, y + h / 2, 26, 1, selected and 0.95 or 0.9, selected and 0.6 or 0.85, 1, 'center', 'middle')
  list[#list + 1] = { x = x, y = y, w = w, h = h, fn = fn }
end

local function clickList(list, mx, my)
  for _, b in ipairs(list) do
    if mx >= b.x and mx <= b.x + b.w and my >= b.y and my <= b.y + b.h then b.fn() return true end
  end
end

---------------------------------------------------------------------------
-- scoreboard
---------------------------------------------------------------------------
local function drawScores(pass, w, h)
  local list = {}
  for _, p in pairs(cl.players) do list[#list + 1] = p end
  table.sort(list, function(a, b) return (a.kills or 0) > (b.kills or 0) end)
  ui.rect(pass, 0, 0, w, h, 0.05, 0.05, 0.08, 0.88)
  ui.text(pass, cl.hostname ~= '' and cl.hostname or 'Mesta', 24, 18, 36, 1, 0.8, 0.3, 1)
  ui.text(pass, string.format('%d players  |  tick %d', #list, cl.tickrate or 0), w - 24, 26, 22, 0.8, 0.8, 0.8, 1, 'right')
  local y = 80
  ui.text(pass, 'kills', w - 300, y, 20, 0.6, 0.6, 0.6, 1, 'right')
  ui.text(pass, 'deaths', w - 190, y, 20, 0.6, 0.6, 0.6, 1, 'right')
  ui.text(pass, 'ping', w - 30, y, 20, 0.6, 0.6, 0.6, 1, 'right')
  y = y + 34
  for _, p in ipairs(list) do
    if y > h - 40 then break end
    if p.id == cl.myId then ui.rect(pass, 10, y - 4, w - 20, 40, 0.3, 0.2, 0.05, 0.6) end
    ui.text(pass, (p.talking and '🔊 ' or '') .. p.name, 24, y, 30, 1, 1, 1, 1)
    ui.text(pass, string.format('%d', p.kills or 0), w - 300, y, 30, 1, 1, 1, 1, 'right')
    ui.text(pass, string.format('%d', p.deaths or 0), w - 190, y, 30, 1, 1, 1, 1, 'right')
    ui.text(pass, string.format('%d', p.ping or 0), w - 30, y, 30, 0.7, 0.9, 0.7, 1, 'right')
    y = y + 44
  end
end
menus.scores = worldui.new('scores', { w = 1000, h = 640, draw = drawScores })
con.cmd('+showscores', function() worldui.open(menus.scores) end, 'Scoreboard (hold Tab)')
con.cmd('-showscores', function() worldui.close(menus.scores) end)

---------------------------------------------------------------------------
-- main menu
---------------------------------------------------------------------------
local mainButtons = {}
local wristChat = con.var({ name = 'cl_vr_wristchat', default = 1, flags = { archive = true },
  help = 'VR: show the chat on the back of your left wrist' })
local function drawMain(pass, w, h)
  local list = {}
  ui.rect(pass, 0, 0, w, h, 0.04, 0.04, 0.06, 0.88)
  ui.text(pass, 'Menu', 30, 22, 40, 1, 0.8, 0.3, 1)
  ui.text(pass, 'C (desktop) or Y (VR) closes', w - 30, 34, 20, 0.6, 0.6, 0.6, 1, 'right')
  -- weapons, by slot
  ui.text(pass, 'Weapons', 30, 92, 26, 0.9, 0.9, 0.9, 1)
  local x, y, bw, bh = 30, 132, 210, 58
  local n = 0
  for slot = 1, weapons.SLOT_COUNT do
    for _, wd in ipairs(weapons.slots[slot] or {}) do
      local col = n % 4
      button(pass, list, x + col * (bw + 14), y + math.floor(n / 4) * (bh + 12), bw, bh, wd.print or wd.name,
        cl.weapon == wd.id, function()
          if cl.weapon ~= wd.id then cl.lastWeapon = cl.weapon cl.weapon = wd.id end
        end)
      n = n + 1
    end
  end
  y = y + math.ceil(n / 4) * (bh + 12) + 30
  -- other menus
  button(pass, list, 30, y, 290, 70, 'Tools & props', false, function()
    local tg = weapons.byName.toolgun -- its addon adds openMenu
    if tg and tg.openMenu then
      worldui.close(menus.main)
      tg.openMenu(menus.main)
    end
  end)
  button(pass, list, 340, y, 290, 70, 'Players', menus.scores.open, function()
    if menus.scores.open then worldui.close(menus.scores) else
      worldui.close(menus.main)
      worldui.open(menus.scores, menus.main)
    end
  end)
  button(pass, list, 650, y, 250, 70, 'Close', false, function() worldui.closeAll() end)
  button(pass, list, 340, y + 86, 290, 70, 'Avatar', false, function()
    worldui.close(menus.main)
    worldui.open(menus.avatars, menus.main)
  end)
  if vr.enabled then
    button(pass, list, 30, y + 86, 290, 70, 'Chat on wrist', wristChat:bool(), function()
      wristChat:set(wristChat:bool() and '0' or '1')
    end)
  end
  mainButtons = list
end
menus.main = worldui.new('main', { w = 940, h = 560, cursor = true, draw = drawMain,
  click = function(mx, my) clickList(mainButtons, mx, my) end })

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
    if by + bh > h - 90 then break end
    button(pass, list, 30 + col * (bw + 15), by, bw, bh, prettyName(n), n == current, function()
      con.exec('cl_playermodel ' .. n)
    end)
  end
  button(pass, list, 30, h - 80, 250, 60, 'Back', false, function()
    worldui.close(menus.avatars)
    worldui.open(menus.main, menus.avatars)
  end)
  button(pass, list, w - 280, h - 80, 250, 60, 'Close', false, function() worldui.closeAll() end)
  avatarButtons = list
end
menus.avatars = worldui.new('avatars', { w = 940, h = 560, cursor = true, draw = drawAvatars,
  click = function(mx, my) clickList(avatarButtons, mx, my) end,
  onClose = function() avatarNames = nil end }) -- listed again next time (addons may have added models)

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
-- on the back of the left wrist (OpenXR grip: +X leaves the left palm, -Z points out of the fist), the text running
-- along the forearm toward the hand, its top away from you when you look at it like a watch
menus.wristChat = worldui.new('wristchat', { w = 640, h = 380, pinned = true, draw = drawWristChat,
  follow = function(pose)
    if not wristChat:bool() then return nil end
    local x, y, z, qx, qy, qz, qw = vr.worldPose('hand/left')
    if not x then return nil end
    local angle, ax, ay, az = quat.pack(qx, qy, qz, qw):toangleaxis()
    pose:identity():translate(x, y, z):rotate(angle, ax, ay, az):translate(-0.05, 0, 0.13)
      :rotate(math.pi, 0.70710678, 0, -0.70710678)
    return WRIST_W
  end })
if vr.enabled then worldui.open(menus.wristChat) end

return menus
