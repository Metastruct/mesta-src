-- The time here, and beside it the time where the other players are, one after another. Like Meta Construct's "clock_digital".
ENT.Width = 240
ENT.Height = 56
ENT.Scale = 0.3
if SERVER then return end

local face, label = Color(90, 230, 255), Color(170, 180, 190)
surface.CreateFont('clock_time', { size = 96 })
surface.CreateFont('clock_label', { size = 28 })

local function greeting()
  local h = tonumber(os.date('%H'))
  return h < 5 and 'Good night' or h < 12 and 'Good morning' or h < 18 and 'Good afternoon' or 'Good evening'
end

-- the players' time zones, minutes east of UTC, without doubles
local function zones()
  local has, out = {}, {}
  for _, p in pairs(player.GetAll()) do
    if p.tzOff and not has[p.tzOff] then
      has[p.tzOff] = true
      out[#out + 1] = p.tzOff
    end
  end
  table.sort(out)
  return out
end

local function other()
  local list = zones()
  return #list > 0 and list[math.floor(os.time() / 5) % #list + 1] or 0
end

function ENT:Key() return os.time() .. '|' .. other() end

function ENT:Draw3D2D(w, h)
  surface.SetDrawColor(12, 14, 18)
  surface.DrawRect(0, 0, w, h)
  surface.SetDrawColor(50, 60, 70)
  surface.DrawRect(w / 2 - 1, 20, 2, h - 40)
  draw.SimpleText(greeting() .. ', it is', 'clock_label', w / 4, 32, label, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
  draw.SimpleText(os.date('%H:%M:%S'), 'clock_time', w / 4, 112, face, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
  local zone = other()
  local sign, m = zone < 0 and '-' or '+', math.abs(zone)
  draw.SimpleText(('UTC %s%d:%02d'):format(sign, math.floor(m / 60), m % 60), 'clock_label', w * 3 / 4, 32, label, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
  draw.SimpleText(os.date('!%H:%M:%S', os.time() + zone * 60), 'clock_time', w * 3 / 4, 112, face, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
end
