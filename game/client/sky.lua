-- Changeable procedural shader skyboxes (shaders/sky/<name>.glsl) + matching world lighting.
-- r_sky <name> overrides the server's sv_skyname. Editing a sky file hot-reloads it.
local con = require 'shared.convar'

local sky = {}

sky.presets = {
  dusk = { sun = { -0.6, 0.12, -0.8 }, sunColor = { 1.0, 0.62, 0.42 }, skyAmb = { 0.48, 0.42, 0.58 }, groundAmb = { 0.30, 0.22, 0.22 }, fog = { 0.82, 0.52, 0.42, 0.0035 } },
  day = { sun = { 0.4, 0.8, 0.3 }, sunColor = { 1.0, 0.95, 0.85 }, skyAmb = { 0.45, 0.55, 0.72 }, groundAmb = { 0.35, 0.30, 0.25 }, fog = { 0.75, 0.84, 0.95, 0.0025 } },
  night = { sun = { 0.3, 0.5, -0.6 }, sunColor = { 0.25, 0.30, 0.45 }, skyAmb = { 0.065, 0.08, 0.15 }, groundAmb = { 0.025, 0.025, 0.045 }, fog = { 0.03, 0.05, 0.10, 0.008 } },
  space = { sun = { 0.5, 0.3, 0.5 }, sunColor = { 1.0, 0.9, 0.85 }, skyAmb = { 0.30, 0.18, 0.40 }, groundAmb = { 0.10, 0.10, 0.22 }, fog = { 0.10, 0.03, 0.15, 0.002 } },
  synthwave = { sun = { 0.0, 0.1, -1.0 }, sunColor = { 1.0, 0.45, 0.75 }, skyAmb = { 0.45, 0.22, 0.55 }, groundAmb = { 0.10, 0.30, 0.40 }, fog = { 0.80, 0.30, 0.50, 0.004 } },
}

sky.shaders = {}
sky.current = nil
sky.errors = {}

local override = con.var({ name = 'r_sky', default = '', flags = { archive = true }, help = 'Sky shader override (empty = server sv_skyname). See sky_list' })

local vertexSource

local function compile(name)
  vertexSource = vertexSource or lovr.filesystem.read('shaders/sky_vert.glsl')
  local common = lovr.filesystem.read('shaders/sky/common.glsl') or ''
  local body = lovr.filesystem.read('shaders/sky/' .. name .. '.glsl')
  if not body then return nil, 'no such sky: ' .. name end
  local ok, shader = pcall(lovr.graphics.newShader, vertexSource, common .. '\n' .. body, { label = 'sky_' .. name })
  if not ok then return nil, shader end
  return shader
end

function sky.get(name)
  local s = sky.shaders[name]
  if s == nil then
    local shader, err = compile(name)
    if not shader then
      if not sky.errors[name] then con.print('sky ' .. name .. ': ' .. tostring(err)) end
      sky.errors[name] = true
      sky.shaders[name] = false
      return nil
    end
    sky.shaders[name] = shader
    s = shader
  end
  return s or nil
end

function sky.name(serverSky)
  local o = override.value
  if o ~= '' then return o end
  return serverSky ~= '' and serverSky or 'dusk'
end

-- the lighting for a sky: a copy of its preset that addons may change every frame (the weather station's
-- sliders): hook.Add('SkyLighting', id, function(L, name) L.sunColor[1] = ... end)
local frames = {}
function sky.lighting(name)
  local P = sky.presets[name] or sky.presets.dusk
  local L = frames[name]
  if not L then
    L = { sun = {}, sunColor = {}, skyAmb = {}, groundAmb = {}, fog = {} }
    frames[name] = L
  end
  for k, t in pairs(L) do
    local src = P[k]
    for i = 1, #src do t[i] = src[i] end
  end
  -- a map from a file (client/bigmap.lua) may have a sun direction of its own, and less fog. It goes with its own sky
  local own = sky.map
  if own and own.sky == name then
    for i = 1, 3 do L.sun[i] = own.sun[i] end
    L.fog[4] = L.fog[4] * own.fog
  end
  hook.Run('SkyLighting', L, name)
  return L
end

function sky.reload(name)
  if name then sky.shaders[name] = nil sky.errors[name] = nil
  else sky.shaders = {} sky.errors = {} end
end

function sky.list()
  local out = {}
  for _, f in ipairs(lovr.filesystem.getDirectoryItems('shaders/sky')) do
    local n = f:match('^(.-)%.glsl$')
    if n and n ~= 'common' then out[#out + 1] = n end
  end
  table.sort(out)
  return out
end

function sky.draw(pass, name)
  local shader = sky.get(name) or sky.get('dusk')
  if not shader then return end
  local L = sky.lighting(name)
  pass:push('state')
  pass:setShader(shader)
  pass:send('sunDir', { L.sun[1], L.sun[2], L.sun[3], 0 })
  pass:send('params', { 0, 0, 0, 0 })
  pass:setDepthWrite(false)
  pass:setDepthTest('none')
  pass:setFaceCull('none')
  pass:fill()
  pass:pop('state')
end

con.cmd('sky_list', function() con.print(table.concat(sky.list(), ', ')) end, 'List sky shaders')
con.cmd('sky_reload', function(args) sky.reload(args[1]) con.print('skies reloaded') end, 'Recompile sky shaders')
con.cmd('sky', function(args)
  if not args[1] then return con.print('current sky: ' .. tostring(sky.current) .. '  (sky <name>, sky_list)') end
  override:set(args[1] == 'server' and '' or args[1])
end, 'sky <name|server>: set the local sky override')

return sky
