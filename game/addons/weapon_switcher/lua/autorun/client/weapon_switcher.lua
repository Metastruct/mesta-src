-- Half-Life 2 style weapon selector: number keys open a slot bucket, mouse wheel cycles,
-- +attack confirms. hud_fastswitch 1 switches immediately.
local ui = require 'client.ui'
local cl = require 'client.game'
local input = require 'client.input'
local sounds = require 'client.sounds'
local hud = require 'client.hud'

hud.selector = { open = false, slot = 1, index = 1, time = 0 }
local fastswitch = con.var({ name = 'hud_fastswitch', default = 0, flags = { archive = true }, help = 'Switch weapons immediately with number keys' })

local function selectWeapon(id)
  if id == cl.weapon then return end
  cl.lastWeapon = cl.weapon
  cl.weapon = id
end

local function openSelector(slot, index)
  local s = hud.selector
  s.open, s.slot, s.index, s.time = true, slot, index, lovr.timer.getTime()
  sounds.play('select')
end

local function slotCmd(n)
  return function()
    local list = weapons.slots[n]
    if not list or #list == 0 then return end
    local s = hud.selector
    if fastswitch:bool() then
      -- cycle within the slot and switch immediately
      local cur = weapons.byId[cl.weapon]
      local idx = 1
      if cur and cur.slot == n then idx = cur.pos % #list + 1 end
      selectWeapon(list[idx].id)
      return
    end
    if s.open and s.slot == n then
      openSelector(n, s.index % #list + 1)
    else
      local cur = weapons.byId[cl.weapon]
      local idx = (cur and cur.slot == n) and (cur.pos % #list + 1) or 1
      openSelector(n, idx)
    end
  end
end
for i = 1, weapons.SLOT_COUNT do con.cmd('slot' .. i, slotCmd(i), 'Select weapon slot ' .. i) end

local function ordered()
  local out = {}
  for slot = 1, weapons.SLOT_COUNT do
    for _, w in ipairs(weapons.slots[slot] or {}) do out[#out + 1] = w end
  end
  return out
end

local function cycle(dir)
  if hud.camera and input.down('+attack2') then return end
  local list = ordered()
  local s = hud.selector
  local current = s.open and weapons.slots[s.slot][s.index] or weapons.byId[cl.weapon]
  local idx = 1
  for i, w in ipairs(list) do if w == current then idx = i end end
  idx = (idx - 1 + dir) % #list + 1
  local w = list[idx]
  if fastswitch:bool() then selectWeapon(w.id) return end
  openSelector(w.slot, w.pos)
end
con.cmd('invnext', function() cycle(1) end, 'Next weapon')
con.cmd('invprev', function() cycle(-1) end, 'Previous weapon')
con.cmd('lastinv', function() selectWeapon(cl.lastWeapon or 1) end, 'Last used weapon')
con.cmd('use', function(args)
  local w = weapons.byName[args[1] or '']
  if w then selectWeapon(w.id) end
end, 'use <weapon_name>')

-- +attack confirms the selector instead of firing
con.cmd('+attack', function()
  local s = hud.selector
  if s.open then
    local w = weapons.slots[s.slot] and weapons.slots[s.slot][s.index]
    if w then selectWeapon(w.id) end
    s.open = false
    cl.attackEnabled = false
  end
end)
con.cmd('-attack', function() cl.attackEnabled = true end)
function hud.closeSelector() hud.selector.open = false end

local function drawSelector(pass, w, h)
  local s = hud.selector
  if not s.open then return end
  if lovr.timer.getTime() - s.time > 3 then s.open = false return end
  local bw, bh, gap = 150, 70, 8
  local x0 = w / 2 - (weapons.SLOT_COUNT * (bw * 0.5 + gap)) / 2 - bw * 0.25
  local x = x0
  for slot = 1, weapons.SLOT_COUNT do
    local list = weapons.slots[slot] or {}
    local active = slot == s.slot
    local colW = active and bw or bw * 0.5
    ui.rect(pass, x, 30, colW, 26, 0, 0, 0, 0.55)
    ui.text(pass, tostring(slot), x + 6, 33, 18, 1, 0.8, 0.3, 1)
    if active then
      for i, wpn in ipairs(list) do
        local y = 30 + 30 + (i - 1) * (bh + 4)
        local sel = i == s.index
        ui.rect(pass, x, y, colW, bh, sel and 0.45 or 0.1, sel and 0.3 or 0.1, sel and 0.05 or 0.1, 0.75)
        ui.text(pass, wpn.print, x + colW / 2, y + bh / 2, 22, 1, sel and 0.9 or 0.7, sel and 0.5 or 0.4, 1, 'center', 'middle')
      end
    else
      for i = 1, #list do
        ui.rect(pass, x, 30 + 30 + (i - 1) * 14, colW, 10, 0.1, 0.1, 0.1, 0.6)
      end
    end
    x = x + colW + gap
  end
end


hook.Add('HUDPaint', 'weapon_switcher', function(pass, w, h)
  if hud.shouldDraw('CHudWeaponSelection') then drawSelector(pass, w, h) end
end)
