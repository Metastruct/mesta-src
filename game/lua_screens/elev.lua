-- The panel in a lift of a map from a file. client/lifts.lua hangs it into the one we are in and gives it:
--   self.lifts   what is known about the lifts (client/lifts.lua), self.lift the one it is in, self.all every one
ENT.Width = 43.3
ENT.Height = 67.05
ENT.Scale = 0.06984 -- 620 x 960
if SERVER then return end

local notify = require 'client.notify'
local title, soft, plain, dim = Color(255, 230, 180), Color(180, 185, 200), Color(242, 242, 242), Color(102, 102, 102)
surface.CreateFont('lift_title', { size = 40 })
surface.CreateFont('lift_text', { size = 26 })

function ENT:Buttons()
  local out = {}
  for i, l in ipairs(self.all) do if l ~= self.lift and not l.hidden then out[#out + 1] = { l.name, i } end end
  out[#out + 1] = { 'Back again', 0 }
  for n, b in ipairs(out) do b.x, b.y = 20 + (n - 1) % 2 * 295, 130 + math.floor((n - 1) / 2) * 84 end
  return out
end

function ENT:Going() return self.lifts.going[self.lift.index] end

function ENT:Over()
  if self:Going() then return end
  for n, b in ipairs(self:Buttons()) do if self:MouseInBox(b.x, b.y, 285, 72) then return n, b end end
end

function ENT:Key() return self.lift.index .. '|' .. (self:Going() or 0) .. '|' .. (self:Over() or 0) end

function ENT:OnMouseClick()
  local _, b = self:Over()
  if b then notify.click() self.lifts.ask(b[2]) end
end

function ENT:Draw3D2D(w, h)
  surface.SetDrawColor(10, 11, 15, 240)
  surface.DrawRect(0, 0, w, h)
  local to, over = self:Going(), self:Over()
  draw.SimpleText(self.lift.name, 'lift_title', w / 2, 46, title, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
  draw.SimpleText(to and 'Going to ' .. self.all[to].name or 'Where to?', 'lift_text', w / 2, 94, soft, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
  for n, b in ipairs(self:Buttons()) do
    if n == over then surface.SetDrawColor(77, 61, 36) else surface.SetDrawColor(31, 33, 41) end
    surface.DrawRect(b.x, b.y, 285, 72)
    surface.SetFont('lift_text')
    local size = math.floor(math.min(26, 26 * 265 / math.max(surface.GetTextSize(b[1]), 1)))
    surface.CreateFont('lift_button' .. size, { size = size })
    draw.SimpleText(b[1], 'lift_button' .. size, b.x + 142, b.y + 36, to and dim or plain, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
  end
end
