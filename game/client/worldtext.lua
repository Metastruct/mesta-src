-- World-space text that actually shows up. LÖVR's world-space pass:text draws nothing in this
-- build (engine:worldtext in status.json: 2D pass:text works, world-space textured quads work,
-- world-space pass:text does not - a LÖVR engine bug in the world-camera interaction). Workaround:
-- render each string offscreen with the working 2D path (client/ui.lua, the same code the HUD uses,
-- emoji runs and all), into a cached texture, and draw it as a world-space textured quad - the
-- same pattern worldui uses for its panels. Consumers: view.lua name tags, chat_bubbles, vrgestures.
--
--   worldtext.textTexture(str, pixelHeight) -> { tex = Texture, w = px, h = px }   (cached, LRU)
--   worldtext.draw(pass, str, x, y, z, height, faceYaw, r, g, b, a)
--       str as a yaw-billboard at (x,y,z); the text is `height` world units tall.
--   worldtext.drawQuat(pass, str, x, y, z, height, faceQuat, r, g, b, a)
--       same, oriented by a full quaternion instead of a yaw.
--
-- The texture's pixel resolution (pixelHeight) only affects sharpness; the world-space size comes
-- from `height` (the quad's width follows the texture aspect so the text is never stretched).

local worldtext = {}

local cache = {}   -- key -> { tex = Texture, w = px, h = px }
local lru = {}     -- keys, least-recently-used first
local MAX_CACHE = 192

local function evict()
  while #lru > MAX_CACHE do
    cache[table.remove(lru, 1)] = nil -- the texture goes with it (LÖVR frees it on GC)
  end
end

-- render one line of text offscreen with the working 2D path; pixelHeight = the text's height in px
function worldtext.textTexture(str, pixelHeight)
  pixelHeight = pixelHeight or 64
  local key = str .. '\0' .. pixelHeight
  local e = cache[key]
  if e then
    for i, k in ipairs(lru) do if k == key then table.remove(lru, i); break end end
    lru[#lru + 1] = key
    return e
  end
  local ui = require 'client.ui'
  local texW = math.max(1, math.ceil(ui.textWidth(str, pixelHeight)))
  local texH = math.max(1, math.ceil(pixelHeight))
  local tex = lovr.graphics.newTexture(texW, texH,
    { format = 'rgba8', mipmaps = false, usage = { 'render', 'sample' }, label = 'worldtext ' .. str:sub(1, 24) })
  local opass = lovr.graphics.newPass({ tex, samples = 1, label = 'worldtext ' .. str:sub(1, 24) })
  opass:reset()
  opass:setClear(0, 0, 0, 0)
  ui.begin(opass, texW, texH)
  ui.text(opass, str, 0, texH / 2, pixelHeight, 1, 1, 1, 1, 'left', 'middle')
  lovr.graphics.submit({ opass })
  e = { tex = tex, w = texW, h = texH }
  cache[key] = e
  lru[#lru + 1] = key
  evict()
  return e
end

-- draw a cached text texture as a world-space quad. The quad's height is `height` world units;
-- its width follows the texture's aspect so the text is never stretched. orient is a quaternion
-- (or nil for no rotation); face culling is off so the quad shows whatever way it ends up facing.
local function drawTex(pass, e, x, y, z, height, orient)
  if not e then return end
  pass:push('state')
  pass:setBlendMode('alpha', 'alphamultiply')
  pass:setFaceCull('none')
  pass:setMaterial(e.tex)
  local m = mat4()
  m:identity():translate(x, y, z)
  if orient then m:rotate(orient) end
  m:scale(height * e.w / e.h, height, 1)
  pass:plane(m)
  pass:setMaterial()
  pass:pop('state')
end

function worldtext.draw(pass, str, x, y, z, height, faceYaw, r, g, b, a)
  local e = worldtext.textTexture(str)
  if not e then return end
  pass:setColor(r or 1, g or 1, b or 1, a or 1)
  drawTex(pass, e, x, y, z, height, faceYaw and quat(faceYaw, 0, 1, 0))
end

function worldtext.drawQuat(pass, str, x, y, z, height, faceQuat, r, g, b, a)
  local e = worldtext.textTexture(str)
  if not e then return end
  pass:setColor(r or 1, g or 1, b or 1, a or 1)
  drawTex(pass, e, x, y, z, height, faceQuat)
end

return worldtext