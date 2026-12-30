-- Sun/moon shadows: cascaded shadow maps (CSM), after CS:GO's (kisak-strike csm_parallel_split.cpp and
-- csm_common_*_fxc.h) and RealCSM (github.com/Xenthio/RealCSM). Very experimental.
--
-- Two cascades around the camera, both orthographic views along the light direction, rendered in ONE pass:
-- the depth texture is a 2-layer array, so LÖVR draws each caster once with multiview (view 1 = layer 1 =
-- near cascade, view 2 = far cascade). Each cascade keeps a fixed size and its center is snapped to whole
-- shadow-map texels in light space, so the shadows don't shimmer while you move or turn. Depth is reversed
-- (near the light = 1, clears to 0) like LÖVR's own projections.
--
-- shaders/lit.glsl picks the near cascade when the point is inside it (minus a small margin so the filter
-- doesn't read outside), else the far one, filters with a 3x3 tent of hardware depth compares (1 2 1 weights,
-- like CS:GO's), and fades the shadow out toward r_shadowdist.
--
--   shadows.update(cx, cy, cz, yaw, sunDir)   place the cascades for this frame's camera and light
--   shadows.send(pass)                        set the lit shader's shadow constants and textures
--   shadows.render(drawCasters)               record drawCasters(pass) into the shadow pass and submit it
local con = require 'shared.convar'

local shadows = {}

local r_shadows = con.var({ name = 'r_shadows', default = 1, min = 0, max = 1, flags = { archive = true },
  help = 'Sun and moon shadows (cascaded shadow maps). 0 = off, for slow GPUs and standalone headsets' })
local r_shadowmapsize = con.var({ name = 'r_shadowmapsize', default = 2048, min = 256, max = 4096, flags = { archive = true },
  help = 'Shadow map resolution per cascade (2 cascades)' })
local r_shadowdist = con.var({ name = 'r_shadowdist', default = 70, min = 10, max = 300, flags = { archive = true },
  help = 'How far from you shadows reach (m)' })
local r_shadow_near = con.var({ name = 'r_shadow_near', default = 14, min = 2, max = 100,
  help = 'Radius of the sharp near shadow cascade (m)' })
local r_shadow_bias = con.var({ name = 'r_shadow_bias', default = 3, min = 0, max = 10,
  help = 'Shadow normal offset, in shadow map texels (more = less acne, but shadows detach from their casters)' })
local r_shadow_debug = con.var({ name = 'r_shadow_debug', default = 0, min = 0, max = 1,
  help = 'Tint the near cascade green and the far one blue' })

local CASCADES = 2
local DEPTH = 150 -- meters toward the light (and away) that still go into the map: casters above you, ground below

local tex, pass, sampler
local size = 0
local enabled = false
local views, projs = {}, {}
for i = 1, CASCADES do views[i], projs[i] = mat4(), mat4() end
local matrices = { mat4(), mat4() }
local texelWorld = { 0, 0 }

local function ensure()
  local want = r_shadows:bool() and r_shadowmapsize:int() or 4 -- a tiny map when off: the shader always needs one bound
  if want == size then return end
  size = want
  tex = lovr.graphics.newTexture(size, size, CASCADES, { type = 'array', format = 'd32f', usage = { 'render', 'sample' },
    mipmaps = false, label = 'shadowmap' })
  pass = lovr.graphics.newPass({ depth = tex, samples = 1, label = 'shadows' })
  sampler = sampler or lovr.graphics.newSampler({ filter = 'linear', wrap = 'clamp', compare = 'gequal' })
end

-- cx, cy, cz: camera; yaw: view yaw (the cascades sit a little ahead of you, where you look); sun: direction
-- toward the sun/moon
function shadows.update(cx, cy, cz, yaw, sun)
  ensure()
  enabled = r_shadows:bool() and sun[2] > 0.02 -- no shadows from a light below the horizon
  if not enabled then return end
  local len = math.sqrt(sun[1] ^ 2 + sun[2] ^ 2 + sun[3] ^ 2)
  local dx, dy, dz = sun[1] / len, sun[2] / len, sun[3] / len
  local fx, fz = -math.sin(yaw), -math.cos(yaw)
  local radii = { r_shadow_near:num(), r_shadowdist:num() }
  if radii[1] * 2 > radii[2] then radii[1] = radii[2] / 2 end
  local upx, upy, upz = 0, 1, 0
  if math.abs(dy) > 0.99 then upx, upy, upz = 1, 0, 0 end
  for i = 1, CASCADES do
    local r = radii[i]
    -- a fixed-size square centered a bit ahead of the camera (more of it where you look)
    local ahead = r * 0.5
    local px, py, pz = cx + fx * ahead, cy, cz + fz * ahead
    -- light view: the orientation never changes with the camera, only the snapped translation does
    local v = views[i]
    v:lookAt(0, 0, 0, -dx, -dy, -dz, upx, upy, upz) -- a view matrix (world -> light space)
    local lx, ly, lz = v:mul(px, py, pz)
    local texel = 2 * r / size
    lx, ly = math.floor(lx / texel + 0.5) * texel, math.floor(ly / texel + 0.5) * texel
    -- reversed depth: near (toward the light) = 1, far = 0
    local dist = -lz
    projs[i]:orthographic(lx - r, lx + r, ly - r, ly + r, dist + DEPTH, dist - DEPTH)
    matrices[i]:set(projs[i]):mul(v)
    texelWorld[i] = texel
  end
end

local params = { 0, 0, 0, 0 }
local texels = { 0, 0, 0, 0 }
function shadows.send(p)
  p:send('shadowMap', tex)
  p:send('shadowSampler', sampler)
  p:send('shadowMatrix0', matrices[1])
  p:send('shadowMatrix1', matrices[2])
  params[1] = enabled and 1 or 0
  params[2] = 1 / size
  params[3] = r_shadowdist:num()
  params[4] = r_shadow_debug:num()
  p:send('shadowParams', params)
  -- normal offset per cascade in meters: a texel's world size times the bias
  texels[1], texels[2] = texelWorld[1] * r_shadow_bias:num(), texelWorld[2] * r_shadow_bias:num()
  p:send('shadowOffset', texels)
end

function shadows.render(drawCasters)
  if not enabled then return end
  pass:reset()
  for i = 1, CASCADES do
    pass:setViewPose(i, views[i], true)
    pass:setProjection(i, projs[i])
  end
  pass:setFaceCull('none') -- thin and open meshes (leaves, the radio tower) must cast from both sides
  drawCasters(pass)
  lovr.graphics.submit(pass)
end

-- an empty map: nothing casts, everything is in the sun
function shadows.clear()
  if not enabled then return end
  pass:reset()
  lovr.graphics.submit(pass)
end

function shadows.enabled() return enabled end

return shadows
