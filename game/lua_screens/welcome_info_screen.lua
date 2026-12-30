-- A greeting and up to six buttons that open web pages. Laid out like Meta Construct's "welcome_info_screen".
-- data: { title, text, links = { { name, url }, ... } }
ENT.Width = 200
ENT.Height = 85
ENT.Scale = 0.2
if SERVER then return end

local web = require 'client.weblink'
local back, plain, over, text, soft = Color(34, 34, 34), Color(70, 69, 69), Color(139, 67, 142), Color(12, 227, 172), Color(200, 200, 200)
surface.CreateFont('info_title', { size = 64 })
surface.CreateFont('info_text', { size = 28 })
surface.CreateFont('info_button', { size = 34 })

function ENT:Links() return type(self.data.links) == 'table' and self.data.links or {} end

function ENT:Box(i)
  local w = (self:GetWide() - 80) / 3
  return 20 + (i - 1) % 3 * (w + 20), 205 + math.floor((i - 1) / 3) * 105, w, 85
end

function ENT:Over()
  for i, l in ipairs(self:Links()) do
    if i <= 6 and type(l) == 'table' and self:MouseInBox(self:Box(i)) then return i, l end
  end
end

function ENT:Key() return self:Over() or 0 end

function ENT:OnMouseClick()
  local _, l = self:Over()
  if l then web.open(l.url) end
end

function ENT:Draw3D2D(w, h)
  surface.SetDrawColor(back)
  surface.DrawRect(0, 0, w, h)
  surface.SetDrawColor(over)
  surface.DrawRect(0, 0, w, 10)
  draw.SimpleText(tostring(self.data.title or 'Welcome to mesta'), 'info_title', w / 2, 74, text, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
  draw.SimpleText(tostring(self.data.text or 'Look around, build something, say hello'), 'info_text', w / 2, 146, soft, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
  local at = self:Over()
  for i, l in ipairs(self:Links()) do
    if i <= 6 and type(l) == 'table' then
      local x, y, bw, bh = self:Box(i)
      surface.SetDrawColor(i == at and over or plain)
      surface.DrawRect(x, y, bw, bh)
      draw.SimpleText(tostring(l.name), 'info_button', x + bw / 2, y + bh / 2, text, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
    end
  end
end
