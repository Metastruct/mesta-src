-- The weather in this world: its sky, and what the weather station (addons/weather) is set to. A plainer cousin of Meta
-- Construct's "weather".
ENT.Width = 150
ENT.Height = 80
ENT.Scale = 0.1
if SERVER then return end

local sky = require 'client.sky'
local white, soft, purple, card = Color(255, 255, 255), Color(175, 180, 190), Color(148, 64, 145), Color(42, 42, 42)
surface.CreateFont('weather_head', { size = 64 })
surface.CreateFont('weather_sky', { size = 150 })
surface.CreateFont('weather_text', { size = 46 })

local function numbers()
  local L = sky.lighting(sky.current)
  local s = L.sun
  local up = math.deg(math.atan2(s[2], math.sqrt(s[1] ^ 2 + s[3] ^ 2)))
  local bright = (L.sunColor[1] + L.sunColor[2] + L.sunColor[3]) / 3
  return math.Round(up), math.Round(bright * 100), math.Round(L.fog[4] * 1000, 1)
end

function ENT:Key()
  local up, bright, fog = numbers()
  return table.concat({ tostring(sky.current), up, bright, fog, os.date('%H:%M') }, '|')
end

function ENT:Draw3D2D(w, h)
  local up, bright, fog = numbers()
  surface.SetDrawColor(33, 33, 33)
  surface.DrawRect(0, 0, w, h)
  surface.SetDrawColor(23, 23, 23)
  surface.DrawRect(0, 0, w, 120)
  surface.SetDrawColor(purple)
  for i = 0, 2 do
    local x = 20 + i * 34
    surface.DrawPoly({ { x = x, y = 0 }, { x = x + 22, y = 0 }, { x = x + 82, y = 120 }, { x = x + 60, y = 120 } })
  end
  draw.SimpleText('Weather', 'weather_head', 200, 60, white, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
  draw.SimpleText(os.date('%H:%M'), 'weather_head', w - 40, 60, white, TEXT_ALIGN_RIGHT, TEXT_ALIGN_CENTER)
  -- the sun or moon at its height above a horizon
  local L = sky.lighting(sky.current)
  local cx, ground = 380, 640
  local k = math.max(L.sunColor[1], L.sunColor[2], L.sunColor[3], 0.01)
  local a = math.rad(math.Clamp(up, 0, 90))
  surface.SetMaterial(Material('vgui/circle'))
  surface.SetDrawColor(255 * L.sunColor[1] / k, 255 * L.sunColor[2] / k, 255 * L.sunColor[3] / k)
  surface.DrawTexturedRectRotated(cx + math.cos(a) * 230, ground - math.sin(a) * 340, 150, 150, 0)
  surface.SetDrawColor(card)
  surface.DrawRect(60, ground, 640, 110)
  local name = tostring(sky.current or 'sky')
  draw.SimpleText(name:sub(1, 1):upper() .. name:sub(2), 'weather_sky', 780, 250, white, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
  for i, line in ipairs({ { 'Sun or moon', up .. '° high' }, { 'Brightness', bright .. ' %' }, { 'Fog', fog == 0 and 'none' or tostring(fog) } }) do
    local y = 370 + i * 100
    surface.SetDrawColor(card)
    surface.DrawRect(780, y - 42, w - 840, 84)
    draw.SimpleText(line[1], 'weather_text', 805, y, soft, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
    draw.SimpleText(line[2], 'weather_text', w - 85, y, white, TEXT_ALIGN_RIGHT, TEXT_ALIGN_CENTER)
  end
end
