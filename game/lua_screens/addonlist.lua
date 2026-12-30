-- The addons that run in this game. In the place of Meta Construct's list of required games and addons.
ENT.Width = 150
ENT.Height = 80
ENT.Scale = 0.1
if SERVER then return end

local addons = require 'lib.addons'
local COLUMNS, ROWS = 4, 15
local white, soft, green = Color(254, 254, 254), Color(160, 160, 160), Color(12, 227, 172)
surface.CreateFont('addons_head', { size = 60 })
surface.CreateFont('addons_name', { size = 34 })

function ENT:Key() return #addons.loaded end

function ENT:Draw3D2D(w, h)
  surface.SetDrawColor(33, 33, 33)
  surface.DrawRect(0, 0, w, h)
  surface.SetDrawColor(23, 23, 23)
  surface.DrawRect(0, 0, w, 110)
  draw.SimpleText('Addons in this game', 'addons_head', 40, 55, white, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
  draw.SimpleText(tostring(#addons.loaded), 'addons_head', w - 40, 55, green, TEXT_ALIGN_RIGHT, TEXT_ALIGN_CENTER)
  for i, a in ipairs(addons.loaded) do
    if i > COLUMNS * ROWS then break end
    local x, y = 40 + math.floor((i - 1) / ROWS) * (w - 60) / COLUMNS, 145 + (i - 1) % ROWS * 43
    surface.SetDrawColor(green)
    surface.DrawRect(x, y - 6, 12, 12)
    draw.SimpleText((a.name:gsub('_', ' ')), 'addons_name', x + 28, y, i % 2 == 1 and white or soft, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
  end
end
