-- Player colours (cl_playercolor "r g b"): parsing, the colour of a player who set none, swatches and a readable
-- variant for text on dark panels. Shared: the server validates with parse, clients draw with the rest.
--   playercolor.parse(s)        "r g b" (0-1 or 0-255, spaces or commas) or "#rrggbb" -> r, g, b as 0-255 ints, or nil
--   playercolor.format(r, g, b) 0-255 ints -> "r g b" (what cl_playercolor holds and the client sends)
--   playercolor.default(seed)   a colour from a name (players who set none): r, g, b as 0-255 ints
--   playercolor.readable(r, g, b) 0-1 floats, lightened until text in that colour reads on a dark panel
--   playercolor.SWATCHES        { { r, g, b }, ... } 0-255, the settings panel's and avatar menu's choices
local playercolor = {}

playercolor.SWATCHES = {
  { 235, 64, 52 }, { 245, 150, 40 }, { 245, 215, 60 }, { 90, 200, 80 },
  { 50, 190, 200 }, { 60, 110, 235 }, { 150, 80, 220 }, { 235, 100, 180 },
  { 240, 240, 240 }, { 90, 90, 100 },
}

local function finite(n) return n == n and n > -math.huge and n < math.huge end

function playercolor.parse(s)
  if type(s) ~= 'string' or #s > 64 then return nil end
  s = s:match('^%s*(.-)%s*$')
  local hex = s:match('^#(%x%x%x%x%x%x)$')
  if hex then
    return tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
  end
  local t = {}
  for part in s:gmatch('[^%s,]+') do
    local n = tonumber(part)
    if not n or not finite(n) or n < 0 then return nil end
    t[#t + 1] = n
    if #t > 3 then return nil end
  end
  if #t ~= 3 then return nil end
  -- all three at most 1: the 0-1 form ("1 0.5 0"); "1 1 1" is white either way it is read
  local scale = math.max(t[1], t[2], t[3]) <= 1 and 255 or 1
  for i = 1, 3 do t[i] = math.min(255, math.floor(t[i] * scale + 0.5)) end
  return t[1], t[2], t[3]
end

function playercolor.format(r, g, b) return string.format('%d %d %d', r, g, b) end

-- hue, saturation, value (0-1) -> 0-1 floats
local function hsv(h, s, v)
  local i = math.floor(h * 6) % 6
  local f = h * 6 - math.floor(h * 6)
  local p, q, t = v * (1 - s), v * (1 - f * s), v * (1 - (1 - f) * s)
  if i == 0 then return v, t, p elseif i == 1 then return q, v, p elseif i == 2 then return p, v, t
  elseif i == 3 then return p, q, v elseif i == 4 then return t, p, v end
  return v, p, q
end

function playercolor.default(seed)
  seed = tostring(seed or '')
  local h = 5381
  for i = 1, #seed do h = (h * 33 + seed:byte(i)) % 2147483647 end
  local r, g, b = hsv((h % 360) / 360, 0.55, 0.95)
  return math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5)
end

function playercolor.readable(r, g, b)
  local function lum(x, y, z) return 0.299 * x + 0.587 * y + 0.114 * z end
  local l = lum(r, g, b)
  if l >= 0.55 then return r, g, b end
  -- mix toward white just enough to reach the target brightness
  local t = (0.55 - l) / math.max(1e-6, 1 - l)
  return r + (1 - r) * t, g + (1 - g) * t, b + (1 - b) * t
end

return playercolor
