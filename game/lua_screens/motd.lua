-- The board in the lobby: a welcome with the number of players, and a page of news. They take turns; pointing at a tab, or
-- clicking it, picks one for a while. Laid out like Meta Construct's "motd".
-- data: { title, news = { title, text } }
ENT.Width = 256
ENT.Height = 128
ENT.Scale = 0.2
if SERVER then return end

local TURN, STAY = 5, 6 -- seconds
local BAR = 70
local white, soft, dark = Color(255, 255, 255), Color(200, 205, 215), Color(20, 20, 24)
local metal, box, gradient = Material('metal'), Material('icon16/box.png'), Material('vgui/gradient_down')

surface.CreateFont('motd_title', { size = 72 })
surface.CreateFont('motd_big', { size = 44 })
surface.CreateFont('motd_text', { size = 34 })

function ENT:Page()
  local now = RealTime()
  if self.chosen and now < self.untilWhen then return self.chosen end
  return math.floor(now / TURN) % 2 + 1
end

function ENT:Choose()
  local w, h = self:GetWide(), self:GetTall()
  for i = 1, 2 do
    if self:MouseInBox((i - 1) * w / 2, h - BAR, w / 2, BAR) then self.chosen, self.untilWhen = i, RealTime() + STAY end
  end
end
ENT.OnMouseClick = ENT.Choose

function ENT:Key()
  self:Choose()
  local page = self:Page()
  -- the boxes of the first page drift: less often drawn from afar
  local step = page == 1 and math.floor(RealTime() * (self.distance < 8 and 20 or 8)) or 0
  return page .. '|' .. step .. '|' .. #player.GetAll() .. '|' .. os.date('%d')
end

local function count(n) return n == 1 and '1 player' or n .. ' players' end

local function welcome(self, w, h)
  surface.SetMaterial(metal)
  surface.SetDrawColor(190, 195, 205)
  surface.DrawTexturedRect(0, 0, w, h)
  surface.SetMaterial(gradient)
  surface.SetDrawColor(0, 0, 0, 150)
  surface.DrawTexturedRect(0, 0, w, h * 0.6)
  -- boxes drifting across, each at its own pace
  surface.SetMaterial(box)
  local t = RealTime()
  for i = 1, 14 do
    local pace = 14 + (i * 7) % 23
    local x = (i * 211 + t * pace) % (w + 160) - 80
    local y = 60 + (i * 137) % (h - 190) + math.sin(t * 0.5 + i) * 14
    local size = 46 + (i * 13) % 40
    surface.SetDrawColor(255, 255, 255, 110)
    surface.DrawTexturedRectRotated(x, y, size, size, math.sin(t * 0.3 + i * 2) * 12)
  end
  surface.SetDrawColor(16, 17, 22, 225)
  surface.DrawRect(0, 190, w, 200)
  surface.SetDrawColor(255, 175, 60)
  surface.DrawRect(0, 186, w, 4)
  surface.DrawRect(0, 390, w, 4)
  local title = self.data.title or GetHostName()
  local font = 'motd_title'
  surface.SetFont(font)
  if surface.GetTextSize(title) > w - 60 then font = 'motd_big' end
  draw.SimpleText(title, font, w / 2, 262, white, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
  draw.SimpleText('Now here: ' .. count(#player.GetAll()), 'motd_text', w / 2, 338, soft, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
  draw.SimpleText(os.date('%A, %d %B'), 'motd_text', w - 30, h - BAR - 34, white, TEXT_ALIGN_RIGHT, TEXT_ALIGN_CENTER)
end

local function news(self, w, h)
  surface.SetDrawColor(24, 26, 33)
  surface.DrawRect(0, 0, w, h)
  surface.SetDrawColor(255, 175, 60)
  surface.DrawRect(40, 104, w - 80, 4)
  local n = type(self.data.news) == 'table' and self.data.news or {}
  draw.SimpleText(tostring(n.title or 'News'), 'motd_title', 40, 60, white, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
  draw.WrappedText(tostring(n.text or 'Nothing new so far.'), 'motd_text', 40, 132, soft, w - 80, 11)
end

function ENT:Draw3D2D(w, h)
  local page = self:Page()
  if page == 1 then welcome(self, w, h) else news(self, w, h) end
  for i, name in ipairs({ 'Welcome', 'News' }) do
    if i == page then surface.SetDrawColor(255, 175, 60) else surface.SetDrawColor(44, 47, 58) end
    surface.DrawRect((i - 1) * w / 2, h - BAR, w / 2, BAR)
    draw.SimpleText(name, 'motd_text', (i - 0.5) * w / 2, h - BAR / 2, i == page and dark or soft, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
  end
end
