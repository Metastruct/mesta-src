-- world_text: in-game 3D text signs drawn in world space with the LÖVR font system.
--
-- Convar:   cl_worldtext (default 1) toggles every sign this addon draws.
-- Commands: worldtext_add <text...>  place a sign 1.5 m in front of the local player's eye, facing them
--           worldtext_clear            remove the signs placed with worldtext_add
--
-- A fixed welcome sign ("Mesta" over one help line) sits at (0, 2.5, -6) facing +Z. Every sign gets a
-- dark semi-transparent backing plane sized from font:getWidth, pushed slightly behind the text so the
-- two do not z-fight. Signs fade out beyond 40 m from the local player's eye.

local cl = require 'client.game'
local input = require 'client.input'

local enabled = con.var({ name = 'cl_worldtext', default = 1, flags = { archive = true }, help = 'Show in-game 3D text signs' })

local added = {} -- signs placed with worldtext_add: { x, y, z, yaw, lines }

local EYE_HEIGHT = 1.62           -- eye height above the feet (metres)
local PLACE_DIST = 1.5            -- worldtext_add puts the sign this far in front of the eye
local ADD_SCALE = 0.2             -- line height (metres) of signs placed with worldtext_add
local FADE_NEAR, FADE_FAR = 40, 55 -- fully visible within FADE_NEAR m of the eye, gone beyond FADE_FAR
local BACKOFF = 0.02              -- backing plane sits this far behind the text (avoids z-fighting)

-- The fixed welcome sign, facing +Z (yaw 0): a big title over one smaller help line.
local welcome = {
  x = 0, y = 2.5, z = -6, yaw = 0,
  lines = {
    { text = 'Mesta', scale = 0.4 },
    { text = 'E pick up props - physgun in slot 1 - T to chat', scale = 0.15 },
  },
}

-- 1 while close, fading linearly to 0 between FADE_NEAR and FADE_FAR metres from the eye
local function fadeAt(dist)
  if dist <= FADE_NEAR then return 1 end
  if dist >= FADE_FAR then return 0 end
  return (FADE_FAR - dist) / (FADE_FAR - FADE_NEAR)
end

-- Draw one sign: a dark backing plane plus its text lines stacked vertically, centred on the sign's
-- origin. yaw rotates the sign about Y so it faces (sin yaw, 0, cos yaw); fade scales every alpha.
local function drawSign(pass, font, sign, fade)
  if fade <= 0 then return end
  local totalH, maxW, maxScale = 0, 0, 0
  for _, line in ipairs(sign.lines) do
    totalH = totalH + line.scale
    if line.scale > maxScale then maxScale = line.scale end
    local w = font:getWidth(line.text) * line.scale / font:getHeight()
    if w > maxW then maxW = w end
  end
  local pad = 0.3 * maxScale
  local rot = quat(sign.yaw, 0, 1, 0)
  local nx, nz = math.sin(sign.yaw), math.cos(sign.yaw) -- sign normal, i.e. the direction it faces
  -- backing plane, pushed BACKOFF behind the text along the normal so it cannot z-fight
  pass:setColor(0.05, 0.05, 0.08, 0.7 * fade)
  pass:plane(sign.x - nx * BACKOFF, sign.y, sign.z - nz * BACKOFF, maxW + 2 * pad, totalH + 2 * pad, rot)
  -- text lines, stacked and centred vertically about sign.y
  pass:setColor(1, 1, 1, fade)
  pass:setFont(font)
  local yTop = sign.y + totalH / 2
  for _, line in ipairs(sign.lines) do
    -- line.scale is the line height in meters; client/ui.lua sets the shared default font to 1 unit per pixel
    pass:text(line.text, sign.x, yTop - line.scale / 2, sign.z, line.scale / font:getHeight(), rot, 0, 'center', 'middle')
    yTop = yTop - line.scale
  end
end

hook.Add('PostDrawOpaque', 'world_text', function(pass)
  if not enabled:bool() then return end
  local font = lovr.graphics.getDefaultFont()
  if not font then return end
  local fx, fy, fz = cl.localPosition()
  local ex, ey, ez = fx, fy + EYE_HEIGHT, fz
  pass:push('state')
  pass:setShader()
  pass:setDepthTest('gequal')
  drawSign(pass, font, welcome, fadeAt(math.sqrt((welcome.x - ex) ^ 2 + (welcome.y - ey) ^ 2 + (welcome.z - ez) ^ 2)))
  for _, sign in ipairs(added) do
    drawSign(pass, font, sign, fadeAt(math.sqrt((sign.x - ex) ^ 2 + (sign.y - ey) ^ 2 + (sign.z - ez) ^ 2)))
  end
  pass:pop('state')
end)

con.cmd('worldtext_add', function(args)
  local text = table.concat(args, ' ')
  if text == '' then
    con.print('Usage: worldtext_add <text...>')
    return
  end
  local fx, fy, fz = cl.localPosition()
  local yaw = input.yaw
  local sign = {
    x = fx - math.sin(yaw) * PLACE_DIST, -- 1.5 m along the horizontal view forward (-sin yaw, 0, -cos yaw)
    y = fy + EYE_HEIGHT,
    z = fz - math.cos(yaw) * PLACE_DIST,
    yaw = yaw,
    lines = { { text = text, scale = ADD_SCALE } },
  }
  added[#added + 1] = sign
  con.printf('Placed world text sign (%d total)', #added)
end, 'Place a 3D text sign 1.5 m in front of you, facing you')

con.cmd('worldtext_clear', function()
  local n = #added
  added = {}
  con.printf('Cleared %d world text sign(s)', n)
end, 'Remove the signs placed with worldtext_add')