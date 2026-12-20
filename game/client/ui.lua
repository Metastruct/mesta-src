-- Minimal 2D drawing helpers in window pixels, origin top-left, y down.
local ui = { w = 1, h = 1 }

local font, mono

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

function ui.init()
  font = lovr.graphics.getDefaultFont()
  font:setPixelDensity(1)
  mono = loadMono() or font
  mono:setPixelDensity(1)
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
  return f:getWidth(s) * size / f:getHeight()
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
  pass:setFont(f)
  local scale = size / f:getHeight()
  if (a or 1) > 0.2 then
    pass:setColor(0, 0, 0, (a or 1) * 0.7)
    pass:text(s, x + 1.5, y + 1.5, 0, scale, 0, 0, 1, 0, 0, halign or 'left', valign or 'top')
  end
  pass:setColor(r, g, b, a or 1)
  pass:text(s, x, y, 0, scale, 0, 0, 1, 0, 0, halign or 'left', valign or 'top')
end

return ui
