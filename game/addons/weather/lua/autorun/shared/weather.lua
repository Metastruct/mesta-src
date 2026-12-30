-- Weather station: a mast with spinning anemometer cups next to the camp. Walk up to it and its panel
-- (chui, like the radio's) appears: aim at a slider, hold E and move the view to drag it, or press a button.
-- Everyone shares the weather: the panel asks the server, which sets replicated convars:
--   sv_weather_ambient    ambient light scale (1 = the sky's own)
--   sv_weather_light      sun/moon brightness scale
--   sv_weather_fog        fog density scale
--   sv_weather_elevation  sun/moon height in degrees (-1 = the sky's own); moves the moon and its shadows
--   sv_weather_heading    sun/moon compass direction in degrees (-1 = the sky's own)
-- and sv_skyname for the sky buttons. The client applies them in the SkyLighting hook (client/sky.lua).
local weather = {}
_G.weather = weather

local function var(name, default, min, max, help)
  return con.var({ name = name, default = default, min = min, max = max, flags = { replicated = true }, help = help })
end
weather.vars = {
  var('sv_weather_ambient', 1, 0, 2, 'Weather: ambient light scale'),
  var('sv_weather_light', 1, 0, 3, 'Weather: sun/moon brightness scale'),
  var('sv_weather_fog', 1, 0, 5, 'Weather: fog density scale'),
  var('sv_weather_elevation', -1, -1, 90, 'Weather: sun/moon height in degrees (-1 = the sky\'s own)'),
  var('sv_weather_heading', -1, -1, 360, 'Weather: sun/moon compass direction in degrees (-1 = the sky\'s own)'),
}
local AMBIENT, LIGHT, FOG, ELEVATION, HEADING = 1, 2, 3, 4, 5
local RESET = 255

-- where the station stands: near the radio, its panel facing the spawn point
weather.x, weather.z = -1.6, -6.2
weather.yaw = math.atan2(-weather.x, -weather.z) -- the panel's +Z toward (0, 0)

if SERVER then
  util.AddNetworkString('weather_set')
  util.AddNetworkString('weather_sky')
  local vars = require 'shared.vars'

  -- a slider sends a few values a second while dragged; plenty of room for that
  local buckets = {}
  local function rateOK(p)
    local t = lovr.timer.getTime()
    local b = buckets[p.id] or { tokens = 30, t = t }
    buckets[p.id] = b
    b.tokens = math.min(30, b.tokens + (t - b.t) * 15)
    b.t = t
    if b.tokens < 1 then return false end
    b.tokens = b.tokens - 1
    return true
  end
  hook.Add('PlayerDisconnected', 'weather', function(p) buckets[p.id] = nil end)

  net.Receive('weather_set', function(len, p)
    if not p or not p.ready or not rateOK(p) then return end
    local which, value = net.ReadUInt(8), net.ReadFloat()
    if which == RESET then
      for _, v in ipairs(weather.vars) do v:set(v.default) end
      return
    end
    local v = weather.vars[which]
    if not v or value ~= value then return end
    value = math.max(v.min, math.min(v.max, value))
    v:set(string.format('%.3f', value))
  end)

  net.Receive('weather_sky', function(len, p)
    if not p or not p.ready or not rateOK(p) then return end
    local name = net.ReadString()
    if name:match('^[%w_]+$') and lovr.filesystem.isFile('shaders/sky/' .. name .. '.glsl') and name ~= 'common' then
      vars.sky:set(name)
    end
  end)

elseif CLIENT then
  local cl = require 'client.game'
  local input = require 'client.input'
  local sky = require 'client.sky'
  local level = require 'shared.level'
  local vars = require 'shared.vars'
  local chui = require 'lib.thirdparty.chui.chui'

  local PANEL_DIST = 3.2
  local MAST = 2.1 -- meters

  local function num(i) return tonumber(weather.vars[i].value) or weather.vars[i].default end

  -- the sky's lighting with the weather applied
  hook.Add('SkyLighting', 'weather', function(L)
    local a, l, f = num(AMBIENT), num(LIGHT), num(FOG)
    for i = 1, 3 do
      L.skyAmb[i], L.groundAmb[i] = L.skyAmb[i] * a, L.groundAmb[i] * a
      L.sunColor[i] = L.sunColor[i] * l
    end
    L.fog[4] = L.fog[4] * f
    local e, h = num(ELEVATION), num(HEADING)
    if e >= 0 or h >= 0 then
      local s = L.sun
      local len = math.sqrt(s[1] ^ 2 + s[2] ^ 2 + s[3] ^ 2)
      -- heading 0 = -Z (forward from the spawn), 90 = +X
      local elev = e >= 0 and math.rad(e) or math.asin(s[2] / len)
      local head = h >= 0 and math.rad(h) or math.atan2(s[1], -s[3])
      s[1], s[2], s[3] = math.sin(head) * math.cos(elev), math.sin(elev), -math.cos(head) * math.cos(elev)
    end
  end)

  -- the sky's own sun direction, for the sliders while elevation / heading are -1
  local function skyAngles()
    local s = (sky.presets[sky.current or 'night'] or sky.presets.dusk).sun
    local len = math.sqrt(s[1] ^ 2 + s[2] ^ 2 + s[3] ^ 2)
    local h = math.deg(math.atan2(s[1], -s[3])) % 360
    return math.deg(math.asin(s[2] / len)), h
  end

  local lastSent = {}
  local function send(which, value, force)
    local t = lovr.timer.getTime()
    if not force and lastSent[which] and t - lastSent[which] < 0.1 then return end
    lastSent[which] = t
    net.Start('weather_set')
    net.WriteUInt(which, 8)
    net.WriteFloat(value)
    net.SendToServer()
  end

  local panel, sliders = nil, {}
  weather.sliders = sliders
  local function buildPanel()
    panel = chui.panel({ palette = chui.palettes[10] })
    weather.panel = panel -- (for debugging)
    panel:label({ text = 'Weather', span = { 7, 0.8 }, text_scale = 2.2 })
    local defs = {
      { AMBIENT, 'Ambient', 0, 2, 0.05, '%s %.2f' },
      { LIGHT, 'Moon / sun', 0, 3, 0.05, '%s %.2f' },
      { FOG, 'Fog', 0, 5, 0.1, '%s %.1f' },
      { ELEVATION, 'Height', 2, 90, 1, '%s %.0f deg' },
      { HEADING, 'Direction', 0, 355, 5, '%s %.0f deg' },
    }
    for _, d in ipairs(defs) do
      panel:row()
      local which = d[1]
      sliders[which] = panel:slider({ text = d[2], min = d[3], max = d[4], step = d[5], format = d[6], value = d[3], span = { 7, 0.8 },
        text_scale = 0.55, callback = function(s, value)
          -- live while dragged (throttled), and the final value when let go
          send(which, value, not s.altered)
        end })
    end
    panel:row()
    for _, name in ipairs(sky.list()) do
      panel:button({ text = name, span = { 1.4, 0.7 }, text_scale = 0.45, callback = function()
        net.Start('weather_sky')
        net.WriteString(name)
        net.SendToServer()
      end })
    end
    panel:row()
    panel:button({ text = 'Reset', span = { 2, 0.7 }, text_scale = 0.6, callback = function() send(RESET, 0, true) end })
    panel:layout()
  end

  local groundY, groundWorld
  local function ground()
    if level.current and level.current.big then return nil end -- a map from a file has no place for the station
    if cl.world ~= groundWorld then groundWorld, groundY = cl.world, cl.world and level.groundAt(cl.world, weather.x, weather.z) end
    return groundY or 0
  end

  local function near()
    if cl.state ~= 'connected' or cl.dead or not ground() then return false end
    local mx, _, mz = cl.localPosition()
    if not mx then return false end
    return (mx - weather.x) ^ 2 + (mz - weather.z) ^ 2 < PANEL_DIST * PANEL_DIST
  end

  hook.Add('Think', 'weather', function(dt)
    cl.useBlockers.weather = nil
    if not panel then buildPanel() end
    if not near() then
      if panel.visible then panel:setVisible(false) end
      return
    end
    if not panel.visible then panel:setVisible(true) end
    -- show the shared values (set the field: slider:set would send them back)
    local e0, h0 = skyAngles()
    for which, s in pairs(sliders) do
      if not s.altered then
        local v = num(which)
        if which == ELEVATION and v < 0 then v = e0 end
        if which == HEADING and v < 0 then v = h0 end
        s.value = math.max(s.min, math.min(s.max, v))
      end
    end
    panel.pose:set(mat4(weather.x, ground() + MAST - 0.35, weather.z):rotate(weather.yaw, 0, 1, 0)
      :translate(0, 0, 0.25):rotate(-0.2, 1, 0, 0):scale(0.09))
    panel:update(dt)
    for _, w in ipairs(panel.widgets) do
      if w.hovered then cl.useBlockers.weather = true break end
    end
  end)

  -- the station: a mast with a box and three spinning cups on top
  local spin = 0
  local function drawStation(pass)
    local x, z = weather.x, weather.z
    local y = ground()
    if not y then return end
    pass:setColor(0.55, 0.57, 0.6)
    pass:cylinder(x, y + MAST / 2, z, 0.035, MAST, math.pi / 2, 1, 0, 0)
    pass:setColor(0.62, 0.64, 0.66)
    pass:box(mat4(x, y + 1.2, z):rotate(weather.yaw, 0, 1, 0):translate(0, 0, 0.06):scale(0.22, 0.28, 0.1))
    local top = y + MAST
    pass:setColor(0.3, 0.32, 0.35)
    pass:cylinder(x, top + 0.06, z, 0.02, 0.12, math.pi / 2, 1, 0, 0)
    for i = 0, 2 do
      local a = spin + i * math.pi * 2 / 3
      local cx, cz = x + math.cos(a) * 0.16, z + math.sin(a) * 0.16
      pass:box(mat4(x, top + 0.12, z):rotate(-a, 0, 1, 0):translate(0.08, 0, 0):scale(0.16, 0.012, 0.012))
      pass:setColor(0.85, 0.2, 0.15)
      pass:sphere(cx, top + 0.12, cz, 0.04)
      pass:setColor(0.3, 0.32, 0.35)
    end
  end

  -- drawn with the world's lit shader (PreDrawOpaque runs after view.draw set it up)
  hook.Add('PreDrawOpaque', 'weather', function(pass)
    if not cl.world then return end
    -- wind speed from the fog slider, just for show
    spin = spin + lovr.timer.getDelta() * (1.5 + num(FOG) * 1.5)
    drawStation(pass)
    pass:setColor(1, 1, 1)
  end)
  hook.Add('PostDrawOpaque', 'weather', function(pass)
    if panel and panel.visible then
      pass:push('state')
      pass:setShader()
      pass:setColor(1, 1, 1)
      panel:draw(pass)
      pass:pop('state')
    end
  end)
  hook.Add('DrawShadowCasters', 'weather', function(pass)
    if cl.world then drawStation(pass) end
  end)
end

return weather
