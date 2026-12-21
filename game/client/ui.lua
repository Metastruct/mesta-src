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

-- Colored emoji sprites (Twemoji 72x72 PNGs, CC-BY 4.0): one file per code point,
-- assets/emoji/<hex>.png. ui.text draws these as colored quads instead of the monochrome
-- font glyphs; code points without a sprite file fall back to the emoji font.
local spritePaths = {} -- cp -> path or false
local spriteTex = {}   -- path -> texture or false
local function emojiSprite(cp)
  local p = spritePaths[cp]
  if p == nil then
    local path = 'assets/emoji/' .. string.format('%x', cp) .. '.png'
    p = lovr.filesystem.isFile(path) and path or false
    spritePaths[cp] = p
  end
  return p
end
local function spriteTexture(path)
  local t = spriteTex[path]
  if t == nil then
    local ok, tex = pcall(lovr.graphics.newTexture, path)
    t = ok and tex or false
    spriteTex[path] = t
  end
  return t
end

-- The layout of a string as left-to-right segments: font text runs and colored emoji sprites.
-- Each segment is { text, font, w } or { sprite, w }. textWidth and text both use it, so
-- measuring and drawing cannot disagree.
local function segments(s, size, f)
  local runs = emoji.runs(s)
  local segs = {}
  for _, run in ipairs(runs) do
    if not run.emoji then
      segs[#segs + 1] = { text = run.text, font = f, w = f:getWidth(run.text) * size / f:getHeight() }
    else
      local fbFont = emojiFont or f
      local fbStart, fbEnd -- byte range of pending code points that have no sprite file
      for cp, b0, b1 in emoji.codepoints(run.text) do
        local spr = emojiSprite(cp)
        if spr then
          if fbStart then
            local t = run.text:sub(fbStart, fbEnd)
            segs[#segs + 1] = { text = t, font = fbFont, w = fbFont:getWidth(t) * size / fbFont:getHeight() }
            fbStart = nil
          end
          segs[#segs + 1] = { sprite = spr, w = size }
        elseif not fbStart then
          fbStart = b0
        end
        if fbStart then fbEnd = b1 end
      end
      if fbStart then
        local t = run.text:sub(fbStart)
        segs[#segs + 1] = { text = t, font = fbFont, w = fbFont:getWidth(t) * size / fbFont:getHeight() }
      end
    end
  end
  return segs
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

-- a filled disc centered at x, y; angle1 / angle2 (radians, 0 = right, pi / 2 = down) draw a slice of it
function ui.circle(pass, x, y, radius, r, g, b, a, angle1, angle2)
  pass:setColor(r, g, b, a or 1)
  pass:circle(x, y, 0, radius, 0, 0, 0, 1, 'fill', angle1 or 0, angle2 or 2 * math.pi, 48)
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
  for _, seg in ipairs(segments(s, size, f)) do total = total + seg.w end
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
  -- a mix of emoji and text: draw the segments left to right (font runs via pass:text, colored
  -- emoji sprites as quads), halign over the whole string
  local segs = segments(s, size, f)
  local total = 0
  for _, seg in ipairs(segs) do total = total + seg.w end
  local x0 = x
  if halign == 'center' then x0 = x - total / 2 elseif halign == 'right' then x0 = x - total end
  for _, seg in ipairs(segs) do
    if seg.sprite then
      local tex = spriteTexture(seg.sprite)
      if tex then
        local v = valign or 'top'
        local yTop = v == 'top' and y or (v == 'middle' and y - size / 2 or y - size)
        pass:setColor(1, 1, 1, a or 1)
        pass:setMaterial(tex)
        pass:plane(x0 + size / 2, yTop + size / 2, 0, size, -size)
        pass:setMaterial()
      end
      x0 = x0 + size
    else
      pass:setFont(seg.font)
      local scale = size / seg.font:getHeight()
      if (a or 1) > 0.2 then
        pass:setColor(0, 0, 0, (a or 1) * 0.7)
        pass:text(seg.text, x0 + 1.5, y + 1.5, 0, scale, 0, 0, 1, 0, 0, 'left', valign or 'top')
      end
      pass:setColor(r, g, b, a or 1)
      pass:text(seg.text, x0, y, 0, scale, 0, 0, 1, 0, 0, 'left', valign or 'top')
      x0 = x0 + seg.w
    end
  end
end

function ui.emojiFont() return emojiFont end

return ui
