-- Minimap: a 2D top-down overlay in the top-right corner, north up.
--   You: a chevron in the middle pointing where you look. Other players: white dots.
--   Props: small grey dots. Trees: green dots. Everything outside cl_minimap_range is dropped.
--   cl_minimap 0/1 toggles it; cl_minimap_range is the radius in meters (the map is square,
--   the range is the half-width).
local con = require 'shared.convar'
local cl = require 'client.game'
local input = require 'client.input'
local view = require 'client.view'
local ui = require 'client.ui'

local enabled = con.var({ name = 'cl_minimap', default = 0, flags = { archive = true }, help = 'Draw the minimap (off by default)' })
local rangeVar = con.var({ name = 'cl_minimap_range', default = 45, min = 10, max = 200, flags = { archive = true }, help = 'Minimap half-range in meters' })

hook.Add('HUDPaint', 'minimap', function(pass, w, h)
  if not enabled:bool() then return end
  local size = math.max(140, math.min(250, math.floor(math.min(w, h) * 0.24)))
  local x0, y0 = w - size - 14, 14
  local cx, cy = x0 + size / 2, y0 + size / 2
  local R = rangeVar:num()
  local scale = (size / 2 - 10) / R

  -- panel: light frame, dark inside
  ui.rect(pass, x0 - 2, y0 - 2, size + 4, size + 4, 0.35, 0.35, 0.4, 0.5)
  ui.rect(pass, x0, y0, size, size, 0.02, 0.02, 0.03, 0.6)

  local ex, ey, ez = view.camera()
  if not ex then return end

  local function put(dx, dz) -- world offset (east, south) -> screen; north (-Z) is up
    local sx, sy = cx + dx * scale, cy + dz * scale
    if sx < x0 + 4 or sx > x0 + size - 4 or sy < y0 + 4 or sy > y0 + size - 4 then return nil end
    return sx, sy
  end

  -- trees first (under everything)
  for _, t in ipairs((cl.level and cl.level.trees) or {}) do
    local sx, sy = put(t[1] - ex, t[3] - ez)
    if sx then pass:setColor(0.3, 0.6, 0.3, 0.8) pass:circle(mat4():translate(sx, sy, 0):scale(2.5)) end
  end
  -- props
  for _, pr in pairs(cl.props or {}) do
    if pr.rx then
      local sx, sy = put(pr.rx - ex, pr.rz - ez)
      if sx then pass:setColor(0.55, 0.55, 0.6, 0.9) pass:circle(mat4():translate(sx, sy, 0):scale(2)) end
    end
  end
  -- other players
  for id, p in pairs(cl.players or {}) do
    if id ~= cl.myId and p.rx and not p.dead then
      local sx, sy = put(p.rx - ex, p.rz - ez)
      if sx then
        pass:setColor(1, 1, 1, 1)
        pass:circle(mat4():translate(sx, sy, 0):scale(3.5))
        pass:setColor(0, 0, 0, 0.6)
        pass:line(sx - 3.5, sy, 0, sx + 3.5, sy, 0) -- keep dots readable over bright ground
      end
    end
  end
  -- you: a chevron pointing where you look (yaw 0 = north = up on the map)
  local yaw = input.yaw
  local dx, dy = -math.sin(yaw), -math.cos(yaw) -- screen-space direction of view (x right, y down)
  local px, py = -dy, dx -- perpendicular
  local tipx, tipy = cx + dx * 7, cy + dy * 7
  local backx, backy = cx - dx * 5, cy - dy * 5
  pass:setColor(1, 0.85, 0.3, 1)
  pass:line(tipx, tipy, 0, backx + px * 5, backy + py * 5, 0)
  pass:line(tipx, tipy, 0, backx - px * 5, backy - py * 5, 0)
  pass:setColor(1, 0.85, 0.3, 0.9)
  pass:circle(mat4():translate(cx, cy, 0):scale(2))

  -- north mark
  pass:setColor(0.8, 0.8, 0.8, 0.8)
  ui.text(pass, 'N', cx, y0 + 4, 14, 0.8, 0.8, 0.8, 0.9, 'center', 'top')
end)