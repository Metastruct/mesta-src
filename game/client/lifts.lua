-- Lifts of maps from a file, for the client (server/bigmap.lua runs them): a panel on the back wall of the one we are in
-- to say where to, and their sounds. The sounds are those of the Godot version (mesta/features/map/cl_lifts.gd).
local ui = require 'client.ui'
local cl = require 'client.game'
local net = require 'shared.net'
local sounds = require 'client.sounds'
local notify = require 'client.notify'
local worldui = require 'client.worldui'

local lifts = { going = {} } -- number of a lift -> number of where it goes
local W, H, WIDE = 620, 960, 1.1
local GO, HUM, BELL, FREE = 1, 2, 3, 4 -- server/bigmap.lua
local here -- the lift we are in
local buttons = {}
local sin, exp, min, TAU = math.sin, math.exp, math.min, math.pi * 2

local function big() return cl.state == 'connected' and cl.level and cl.level.big or nil end

local function makeSounds()
  sounds.add('lift_blip', 0.09, function(t) return sin(t * TAU * 1250) * 0.4 * (1 - t / 0.09) end)
  sounds.add('lift_bell', 1.6, function(t)
    return (sin(t * TAU * 1046.5) + 0.5 * sin(t * TAU * 2093) + 0.25 * sin(t * TAU * 3150)) * 0.35 * exp(-t * 4)
  end)
  sounds.add('lift_slide', 1.6, function(t)
    return (sin(t * TAU * 62 + 3 * sin(t * 90)) * 0.35 + (math.random() - 0.5) * 0.2) * min(1, min(t, 1.6 - t) * 8)
  end)
  sounds.add('lift_hum', 3.6, function(t)
    return (sin(t * TAU * (38 + 9 * sin(t * math.pi / 3.6))) + 0.5 * sin(t * TAU * 76.5)) * 0.5 * min(1, min(t, 3.6 - t) * 2)
  end)
end

local function play(l, name)
  local x, y, z = cl.localPosition()
  if x and (x - l.x) ^ 2 + (y - l.y) ^ 2 + (z - l.z) ^ 2 < 900 then
    makeSounds()
    sounds.play(name, l.x, l.y, l.z, 0.7)
  end
end

net.Receive('lift', function()
  local a, b, step = net.ReadUInt(8), net.ReadUInt(8), net.ReadUInt(8)
  local map = big()
  local from, to = map and map.lifts[a], map and map.lifts[b]
  if not from or not to then return end
  if step == GO then lifts.going[a], lifts.going[b] = b, a
  elseif step == FREE then lifts.going[a], lifts.going[b] = nil, nil end
  local name = step == GO and 'lift_blip' or step == HUM and 'lift_hum' or step == BELL and 'lift_bell'
  if name then play(from, name) play(to, name) end
end)

hook.Add('MoverStarted', 'lifts', function(which)
  local map = big()
  for _, l in ipairs(map and map.lifts or {}) do if l.doors[1] == which then play(l, 'lift_slide') end end
end)

hook.Add('ClientDisconnected', 'lifts', function() lifts.going = {} end)

-- to: a lift's number, 0 for back to where this one went last
function lifts.ask(to)
  net.Start('lift')
  net.WriteUInt(to, 8)
  net.SendToServer()
end

local function draw(pass, w, h)
  buttons = {}
  local map = big()
  if not here or not map then return end
  ui.rect(pass, 0, 0, w, h, 0.04, 0.045, 0.06, 0.94)
  ui.text(pass, here.name, w / 2, 46, 40, 1, 0.9, 0.7, 1, 'center', 'middle')
  local to = lifts.going[here.index]
  ui.text(pass, to and 'Going to ' .. map.lifts[to].name or 'Where to?', w / 2, 94, 26, 0.7, 0.72, 0.78, 1, 'center', 'middle')
  local mx, my = ui.mouse()
  local n = 0
  local function add(label, which)
    local x, y = 20 + (n % 2) * 295, 130 + math.floor(n / 2) * 84
    n = n + 1
    local over = not to and mx >= x and mx <= x + 285 and my >= y and my <= y + 72
    ui.rect(pass, x, y, 285, 72, over and 0.3 or 0.12, over and 0.24 or 0.13, over and 0.14 or 0.16, 0.95)
    local dim = to and 0.4 or 0.95
    local size = min(26, 26 * 265 / math.max(ui.textWidth(label, 26), 1))
    ui.text(pass, label, x + 142, y + 36, size, dim, dim, dim, 1, 'center', 'middle')
    if not to then buttons[n] = { x = x, y = y, to = which } end
  end
  for i, l in ipairs(map.lifts) do if l ~= here and not l.hidden then add(l.name, i) end end
  add('Back again', 0)
end

local screen = worldui.new('lift', { w = W, h = H, attached = true, presence = false, draw = draw,
  click = function(x, y)
    for _, b in pairs(buttons) do
      if x >= b.x and x <= b.x + 285 and y >= b.y and y <= b.y + 72 then notify.click() lifts.ask(b.to) return end
    end
  end,
  follow = function(pose)
    if not here then return nil end
    pose:identity():translate(here.x - 0.762, here.y + 0.17, here.wall + 0.02)
    return WIDE
  end })

hook.Add('Think', 'lifts', function()
  local map = big()
  local s = cl.pred
  here = map and s and not cl.dead and map:liftAt(s.x, s.y + 0.1, s.z) or nil
  if here and not screen.open then worldui.open(screen)
  elseif not here and screen.open then worldui.close(screen) end
end)

return lifts
