-- Lifts of maps from a file, for the client (server/bigmap.lua runs them): a panel (lua_screens/elev.lua) on the back wall of
-- the one we are in to say where to, and their sounds. The sounds are those of the Godot version (mesta/features/map/cl_lifts.gd).
local cl = require 'client.game'
local net = require 'shared.net'
local sounds = require 'client.sounds'
local screens = require 'client.screens'

local lifts = { going = {} } -- number of a lift -> number of where it goes
local GO, HUM, BELL, FREE = 1, 2, 3, 4 -- server/bigmap.lua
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

local panel
hook.Add('Think', 'lifts', function()
  local map = big()
  local s = cl.pred
  local here = map and s and not cl.dead and map:liftAt(s.x, s.y + 0.1, s.z) or nil -- the lift we are in
  if panel and (panel.gone or panel.lift ~= here) then
    if not panel.gone then screens.remove(panel) end
    panel = nil
  end
  if here and not panel then
    panel = screens.add('elev', here.x - 0.762, here.y + 0.17, here.wall + 0.02, 0, 0, nil,
      { always = true, lifts = lifts, lift = here, all = map.lifts })
  end
end)

return lifts
