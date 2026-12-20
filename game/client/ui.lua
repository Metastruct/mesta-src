-- Minimal 2D drawing helpers in window pixels, origin top-left, y down.
local ui = { w = 1, h = 1 }
local emoji = require 'shared.emoji'

local font, mono
local emojiFont

local function loadMono()
  for _, p in ipairs({ 'C:/Windows/Fonts/consola.ttf', '/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf', '/usr/share/fonts/TTF/DejaVuSansMono.ttf', '/System/Library/Fonts/Menlo.ttc' }) do
    local f = io.open(p, 'rb')
    if f then
      local data = f:read('*a')
      f:close()
      local ok, fnt = pcall(lovr.graphics.newFont, lovr.data.newBlob(data, p), 32)
      if ok then return fnt end
    end
  end
end

-- monochrome emoji outlines (Noto Sans Symbols2, OFL): the engine's default font has no emoji
-- glyphs, so emoji code points would vanish; this bundled font draws them
local function loadEmojiFont()
  local path = 'assets/fonts/NotoSansSymbols2-Regular.ttf'
  local ok, data = pcall(lovr.filesystem.read, path)
  if not ok or not data then return nil end
  local ok2, fnt = pcall(lovr.graphics.newFont, lovr.data.newBlob(data, path), 32)
  if ok2 and fnt then
    fnt:setPixelDensity(1)
    return fnt
  end
  return nil
end

function ui.init()
  font = lovr.graphics.getDefaultFont()
  font:setPixelDensity(1)
  mono = loadMono() or font
  mono:setPixelDensity(1)
  emojiFont = loadEmojiFont()
end

-- the pointer in pixels: the mouse, or while a world UI screen draws (client/worldui.lua) the spot pointed at on it
ui.pointer = nil
function ui.mouse()
  if ui.pointer then return ui.pointer[1], ui.pointer[2] end
  return lovr.system.getMousePosition()
end

function ui.font(isMono) return isMono and mono or font end

function ui.begin(pass, w, h)
  ui.w, ui.h = w, h
  pass:setViewPose(1, mat4())
  pass:setProjection(1, 'orthographic', 0, w, 0, h, -10, 10)
  pass:setDepthTest('none')
  pass:setDepthWrite(false)
  pass:setFaceCull('none')
  pass:setShader()
  pass:setBlendMode('alpha', 'alphamultiply')
end

function ui.rect(pass, x, y, w, h, r, g, b, a)
  pass:setColor(r, g, b, a or 1)
  pass:plane(x + w / 2, y + h / 2, 0, w, h)
end

function ui.line(pass, x1, y1, x2, y2, r, g, b, a)
  pass:setColor(r, g, b, a or 1)
  pass:line(x1, y1, 0, x2, y2, 0)
end

function ui.textWidth(s, size, isMono)
  local f = isMono and mono or font
  local runs = emoji.runs(s)
  if #runs == 1 and not runs[1].emoji then return f:getWidth(s) * size / f:getHeight() end
  local total = 0
  for _, run in ipairs(runs) do
    local rf = run.emoji and emojiFont or f
    total = total + rf:getWidth(run.text) * size / rf:getHeight()
  end
  return total
end

-- an image file drawn as a rectangle (top-left origin, like ui.rect). Cached; a missing file
-- draws nothing, so icons are optional: drop assets/icons/<slot>.png in and they appear.
local textures = {}
function ui.image(pass, path, x, y, w, h)
  local tex = textures[path]
  if tex == nil then
    local ok, t = pcall(lovr.graphics.newTexture, path)
    tex = ok and t or false
    textures[path] = tex
  end
  if not tex then return end
  pass:setColor(1, 1, 1, 1)
  pass:setMaterial(tex)
  pass:plane(x + w / 2, y + h / 2, 0, w, -h)
  pass:setMaterial()
end

-- path of the icon for a menu slot (assets/icons/<slot>.png, exported by tools/iconpicker), or nil
local iconPaths = {}
function ui.iconPath(slot)
  local p = iconPaths[slot]
  if p == nil then
    local path = 'assets/icons/' .. slot .. '.png'
    p = lovr.filesystem.isFile(path) and path or false
    iconPaths[slot] = p
  end
  return p
end

-- valign: 'top' | 'middle' | 'bottom' relative to y
function ui.text(pass, s, x, y, size, r, g, b, a, halign, valign, isMono)
  local f = isMono and mono or font
  local runs = emoji.runs(s)
  if #runs == 1 and not runs[1].emoji then
    pass:setFont(f)
    local scale = size / f:getHeight()
    if (a or 1) > 0.2 then
      pass:setColor(0, 0, 0, (a or 1) * 0.7)
      pass:text(s, x + 1.5, y + 1.5, 0, scale, 0, 0, 1, 0, 0, halign or 'left', valign or 'top')
    end
    pass:setColor(r, g, b, a or 1)
    pass:text(s, x, y, 0, scale, 0, 0, 1, 0, 0, halign or 'left', valign or 'top')
    return
  end
  -- a mix of emoji and text: draw each run with its font, left to right, halign over the whole string
  local total = 0
  for _, run in ipairs(runs) do
    run.font = run.emoji and emojiFont or f
    run.scale = size / run.font:getHeight()
    run.w = run.font:getWidth(run.text) * run.scale
    total = total + run.w
  end
  local x0 = x
  if halign == 'center' then x0 = x - total / 2 elseif halign == 'right' then x0 = x - total end
  for _, run in ipairs(runs) do
    pass:setFont(run.font)
    if (a or 1) > 0.2 then
      pass:setColor(0, 0, 0, (a or 1) * 0.7)
      pass:text(run.text, x0 + 1.5, y + 1.5, 0, run.scale, 0, 0, 1, 0, 0, 'left', valign or 'top')
    end
    pass:setColor(r, g, b, a or 1)
    pass:text(run.text, x0, y, 0, run.scale, 0, 0, 1, 0, 0, 'left', valign or 'top')
    x0 = x0 + run.w
  end
end

function ui.emojiFont() return emojiFont end

return ui
