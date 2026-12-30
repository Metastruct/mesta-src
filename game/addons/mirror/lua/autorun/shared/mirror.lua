-- Mirror: a standing mirror by the campfire (and "Mirror" in the Tool Gun's spawn list). It reflects only for
-- you, after you press E on it (E again stops): everyone chooses for themselves, because a mirror draws the whole
-- world a second time and costs a lot of frames. It is a ghost prop (server sv.setGhost): it touches nothing,
-- floats, and stops by itself when pushed; the physics gun moves it, the Remover removes it.
--
-- How it draws (client): each frame, while you look at an active mirror from its front, view.drawWorld renders
-- the world into a texture with the view matrix reflected across the mirror's plane (and the lit shader's
-- clipPlane dropping what is behind the mirror). The glass then samples that texture at its own screen position.
-- Faint smudges (sine patterns in the shader, no texture) sit on top. Only the nearest active mirror reflects.
--
-- Reflection probe: every few seconds the client renders a 256 px cubemap of the world from the middle of the camp
-- (mirror.PROBE; one 6-view multiview pass through view.drawWorld). An idle mirror and the spawn list's "Shiny cube"
-- reflect that cubemap, box-projected onto a box around the camp (mirror.BOX_MIN / BOX_MAX) so nearby things line up
-- roughly instead of sitting at infinity. It shows no moving players (they are drawn when it is rendered, then stay).
--
-- Network: mirror_add (u16 prop id, u8 kind: 1 mirror, 2 shiny) server -> everyone, mirror_full (u16 count, then id
-- and kind x n) -> a joiner.
-- Convars (client): r_mirror_scale (0.25..1, default 0.75: the reflection's resolution relative to the screen),
-- r_mirror_dist (default 30 m: farther mirrors stop reflecting), r_mirror_probe (seconds between cubemap renders,
-- default 5; 0 = only once).

local props = require 'shared.props'

local mirror = _G.mirror or {}
_G.mirror = mirror
mirror.W, mirror.H, mirror.D = 4.5, 3.6, 0.08 -- frame size (m); the glass is on the +Z face
mirror.FRAME = 0.08
mirror.ids = mirror.ids or {} -- prop id -> true
mirror.shiny = mirror.shiny or {} -- prop id -> true: a chrome crate (spawn list "Shiny cube")
mirror.entry = mirror.entry or props.add({ name = 'Mirror', kind = 'crate', size = 0.3, mirror = true })
mirror.shinyEntry = mirror.shinyEntry or props.add({ name = 'Shiny cube', kind = 'crate', size = 0.8, shiny = true })
mirror.PROBE = { 4, 1.7, 0 } -- where the cubemap is rendered from: the middle of the camp
mirror.BOX_MIN, mirror.BOX_MAX = { -26, -0.5, -30 }, { 34, 30, 30 } -- the box the reflections are projected onto

local function shape(pr)
  local c = pr.collider
  if not c or c:isDestroyed() then return end
  local s = c:getShape()
  if s and s.setDimensions then s:setDimensions(mirror.W, mirror.H, mirror.D) end
end

local function isMirror(pr) return pr and mirror.ids[pr.id] end
mirror.isMirror = isMirror

if SERVER then
  local level = require 'shared.level'
  util.AddNetworkString('mirror_add')
  util.AddNetworkString('mirror_full')

  local function announce(id, kind)
    net.Start('mirror_add')
    net.WriteUInt(id, 16)
    net.WriteUInt(kind, 8)
    net.Broadcast()
  end

  function mirror.setup(pr)
    mirror.ids[pr.id] = true
    shape(pr)
    pr.collider:setMass(40)
    SV.setGhost(pr)
    announce(pr.id, 1)
  end

  -- spawn list: a mirror facing whoever spawned it; a shiny cube is an ordinary crate drawn in chrome
  hook.Add('PropSpawned', 'mirror', function(pr, entry, p)
    if entry and entry.shiny then
      mirror.shiny[pr.id] = true
      announce(pr.id, 2)
      return
    end
    if not entry or not entry.mirror then return end
    if p then pr.collider:setOrientation(p.yaw or 0, 0, 1, 0) end
    local x, y, z = pr.collider:getPosition()
    pr.collider:setPosition(x, y + mirror.H / 2, z)
    mirror.setup(pr)
  end)

  -- the campfire's mirror, between the fire and the radio tower, facing the camp
  hook.Add('PropsSpawned', 'mirror', function()
    if level.current and level.current.big then return end -- a map from a file has no camp
    local x, z = 10.5, 2.5
    local gy = level.groundAt(SV.world, x, z) or 0
    local pr = SV.spawnProp('crate', mirror.entry.size, x, gy + mirror.H / 2 + 0.05, z, {})
    if not pr then return end
    pr.collider:setOrientation(math.atan2(2 - x, 0 - z), 0, 1, 0) -- glass (+Z) toward the camp
    mirror.setup(pr)
  end)

  hook.Add('PropRemoved', 'mirror', function(pr) mirror.ids[pr.id], mirror.shiny[pr.id] = nil, nil end)

  -- E is per player (client-side): never pick it up with hands
  hook.Add('PlayerUse', 'mirror', function(p, pr) if isMirror(pr) then return true end end)

  hook.Add('PlayerInitialSpawn', 'mirror', function(p)
    local list = {}
    for id in pairs(mirror.ids) do list[#list + 1] = { id, 1 } end
    for id in pairs(mirror.shiny) do list[#list + 1] = { id, 2 } end
    net.Start('mirror_full')
    net.WriteUInt(#list, 16)
    for _, e in ipairs(list) do net.WriteUInt(e[1], 16) net.WriteUInt(e[2], 8) end
    net.Send(p)
  end)

elseif CLIENT then
  local cl = require 'client.game'
  local view = require 'client.view'
  local input = require 'client.input'
  local mutil = require 'shared.util'

  local r_scale = con.var({ name = 'r_mirror_scale', default = 0.75, min = 0.25, max = 1, flags = { archive = true },
    help = 'Mirror reflection resolution, relative to the screen' })
  local r_dist = con.var({ name = 'r_mirror_dist', default = 30, min = 2, max = 200, flags = { archive = true },
    help = 'Mirrors farther than this (m) stop reflecting' })

  mirror.active = mirror.active or {} -- prop id -> true: reflects for you

  local r_probe = con.var({ name = 'r_mirror_probe', default = 5, min = 0, max = 600, flags = { archive = true },
    help = 'Seconds between renders of the reflection cubemap (0 = once)' })

  local function add(id, kind)
    if kind == 2 then mirror.shiny[id] = true else mirror.ids[id] = true end
  end
  net.Receive('mirror_add', function() add(net.ReadUInt(16), net.ReadUInt(8)) end)
  net.Receive('mirror_full', function()
    mirror.ids, mirror.shiny = {}, {}
    for _ = 1, net.ReadUInt(16) do add(net.ReadUInt(16), net.ReadUInt(8)) end
  end)

  -- aimed-at prop within E reach (same as the HUD's use hint)
  local function aimed()
    if not cl.world or not cl.pred then return end
    local x, y, z = view.aimOrigin() -- the eye (in VR the hand)
    local dx, dy, dz = mutil.viewDir(input.yaw, input.pitch)
    local c = cl.world:raycast(x, y, z, x + dx * 2.2, y + dy * 2.2, z + dz * 2.2, 'world prop ghost')
    local tag = c and c:getTag()
    return (tag == 'prop' or tag == 'ghost') and c:getUserData() or nil
  end

  local useWas = false
  hook.Add('Think', 'mirror', function()
    for id in pairs(mirror.ids) do
      local pr = cl.props[id]
      if pr and not pr.mirrorShaped then
        pr.mirrorShaped = true
        pr.customDraw = true
        pr.noReflect = true -- a mirror in a mirror would need another render
        shape(pr)
      end
    end
    for id in pairs(mirror.shiny) do
      local pr = cl.props[id]
      if pr and not pr.customDraw then pr.customDraw, pr.noReflect = true, true end -- noReflect: not in the cubemap it shows
    end
    for id in pairs(mirror.active) do if not mirror.ids[id] or not cl.props[id] then mirror.active[id] = nil end end
    -- E on a mirror: toggle it for yourself
    local down = input.down('+use') and not cl.dead and not cl.held
    if down and not useWas then
      local pr = aimed()
      if isMirror(pr) then
        mirror.active[pr.id] = not mirror.active[pr.id] or nil
      end
    end
    useWas = down
  end)

  hook.Add('UseHint', 'mirror', function(pr)
    if isMirror(pr) then return mirror.active[pr.id] and 'E stop reflecting' or 'E reflect' end
  end)

  -- box-projected cubemap lookup (the probe and box are sent with each draw)
  local ENV = [[
uniform textureCube envMap;
vec3 envLookup(vec3 p, vec3 r) {
  vec3 inv = 1.0 / r;
  vec3 tf = max((boxMax.xyz - p) * inv, (boxMin.xyz - p) * inv);
  float t = min(min(tf.x, tf.y), tf.z);
  vec3 d = p + r * max(t, 0.0) - probePos.xyz;
  return getPixel(envMap, d).rgb;
}
vec3 envReflect() {
  vec3 v = normalize(PositionWorld - CameraPositionWorld);
  vec3 n = normalize(Normal);
  return envLookup(PositionWorld, reflect(v, n));
}
]]
  local GLASS = [[
Constants { vec4 mirrorParams; vec4 probePos; vec4 boxMin; vec4 boxMax; }; // mirrorParams.x = reflecting
uniform texture2DArray mirrorTex; // one layer per view (VR: per eye)
]] .. ENV .. [[
vec4 lovrmain() {
  vec3 col;
  if (mirrorParams.x > 0.5) {
    col = texture(sampler2DArray(mirrorTex, Sampler), vec3(FragCoord.xy / Resolution, float(ViewIndex))).rgb * vec3(0.93, 0.96, 0.95);
  } else {
    col = envReflect() * vec3(0.9, 0.93, 0.93); // the camp's cubemap until you press E
  }
  // dirt: soft wiping smudges (smooth sine patterns, no texture) and a dusty lower edge
  vec2 q = UV * vec2(mirrorParams.y, mirrorParams.z); // in meters
  float a = sin(q.x * 2.3 + sin(q.y * 1.7) * 1.5) * sin(q.y * 2.9 + sin(q.x * 1.3) * 1.2);
  float b = sin(q.x * 5.1 - q.y * 3.7 + sin(q.y * 2.2)) * 0.5;
  float smudge = smoothstep(0.35, 1.0, a + b * 0.5) * 0.7;
  float dust = smoothstep(0.35, 0.0, q.y) * 0.6;
  float dirt = clamp(smudge + dust, 0.0, 1.0);
  col = mix(col, vec3(0.42, 0.4, 0.36), dirt * 0.12);
  return vec4(col, 1.0);
}
]]
  local glass

  local CHROME = [[
Constants { vec4 probePos; vec4 boxMin; vec4 boxMax; };
]] .. ENV .. [[
vec4 lovrmain() {
  vec3 v = normalize(PositionWorld - CameraPositionWorld);
  vec3 n = normalize(Normal);
  float fresnel = pow(1.0 - max(dot(-v, n), 0.0), 4.0);
  vec3 col = envReflect() * mix(vec3(0.78, 0.8, 0.84), vec3(1.0), fresnel);
  return vec4(col, 1.0);
}
]]
  local chrome

  -- the reflection probe
  local ENV_SIZE = 256
  local envTex, envDepth, envPass, envBlack
  local envAt -- time of the last render
  local faceViews = {}
  -- A cubemap face seen from inside is the mirror image of an ordinary camera picture: render with the usual
  -- cubemap ups (+X -X +Y -Y +Z -Z) and a projection whose y is flipped
  local envProj = mat4():scale(1, -1, 1):mul(mat4():perspective(math.pi / 2, 1, 0.05, 0))
  local FACES = { -- direction, up
    { 1, 0, 0, 0, -1, 0 }, { -1, 0, 0, 0, -1, 0 }, { 0, 1, 0, 0, 0, 1 },
    { 0, -1, 0, 0, 0, -1 }, { 0, 0, 1, 0, -1, 0 }, { 0, 0, -1, 0, -1, 0 },
  }
  local function renderProbe()
    if not envTex then
      envTex = lovr.graphics.newTexture(ENV_SIZE, ENV_SIZE, 6, { type = 'cube', format = 'rgba8', mipmaps = false,
        usage = { 'render', 'sample' }, label = 'reflection probe' })
      envDepth = lovr.graphics.newTexture(ENV_SIZE, ENV_SIZE, 6, { type = 'array', format = 'd32f', mipmaps = false,
        usage = { 'render' }, label = 'reflection probe depth' })
      envPass = lovr.graphics.newPass({ envTex, depth = envDepth, samples = 1, label = 'reflection probe' })
      for i = 1, 6 do faceViews[i] = mat4() end
    end
    local px, py, pz = mirror.PROBE[1], mirror.PROBE[2], mirror.PROBE[3]
    envPass:reset()
    for i, f in ipairs(FACES) do
      faceViews[i]:lookAt(vec3(px, py, pz), vec3(px + f[1], py + f[2], pz + f[3]), vec3(f[4], f[5], f[6]))
      envPass:setViewPose(i, faceViews[i], true)
      envPass:setProjection(i, envProj)
    end
    view.drawWorld(envPass, nil, true) -- the flipped projection turns triangles around, like a mirror

    lovr.graphics.submit(envPass)
  end
  mirror.renderProbe = renderProbe

  local function sendEnv(pass)
    if not envTex then
      envBlack = envBlack or lovr.graphics.newTexture(1, 1, 6, { type = 'cube', mipmaps = false, label = 'no probe' })
    end
    pass:send('envMap', envTex or envBlack)
    pass:send('probePos', { mirror.PROBE[1], mirror.PROBE[2], mirror.PROBE[3], 0 })
    pass:send('boxMin', { mirror.BOX_MIN[1], mirror.BOX_MIN[2], mirror.BOX_MIN[3], 0 })
    pass:send('boxMax', { mirror.BOX_MAX[1], mirror.BOX_MAX[2], mirror.BOX_MAX[3], 0 })
  end

  hook.Add('DrawProp', 'mirror_shiny', function(pass, pr, x, y, z, q)
    if not mirror.shiny[pr.id] then return end
    chrome = chrome or lovr.graphics.newShader('unlit', CHROME, { label = 'chrome' })
    pass:setShader(chrome)
    sendEnv(pass)
    pass:setColor(1, 1, 1)
    pass:box(x, y, z, pr.size, pr.size, pr.size, q)
  end)

  local tex, depth, mpass, blank
  local tw, th, tn = 0, 0, 0
  local V, P, R = mat4(), mat4(), mat4()
  local clip = { 0, 0, 0, 0 }
  local reflecting -- prop id rendered this frame

  -- n layers: one per view of the pass that shows the mirror (2 in VR: a reflection for each eye)
  local function ensure(w, h, n)
    if tex and tw == w and th == h and tn == n then return end
    tw, th, tn = w, h, n
    tex = lovr.graphics.newTexture(w, h, n, { type = 'array', format = 'rgba8', mipmaps = false,
      usage = { 'render', 'sample' }, label = 'mirror' })
    depth = lovr.graphics.newTexture(w, h, n, { type = 'array', format = 'd32f', mipmaps = false, usage = { 'render' },
      label = 'mirror depth' })
    mpass = lovr.graphics.newPass({ tex, depth = depth, samples = 4, label = 'mirror' })
  end

  -- the glass plane of a mirror: point on it and its normal (+Z of the prop)
  local function plane(pr)
    local q = pr.rq
    local n = q * vec3(0, 0, 1)
    local px, py, pz = pr.rx + n.x * (mirror.D / 2 + 0.002), pr.ry + n.y * (mirror.D / 2 + 0.002), pr.rz + n.z * (mirror.D / 2 + 0.002)
    return px, py, pz, n.x, n.y, n.z
  end

  -- render the reflection before the main pass draws the glass (PostDrawOpaque: props and players have poses)
  hook.Add('PostDrawOpaque', 'mirror', function(pass)
    -- the probe: once the level is drawn, then every r_mirror_probe seconds (only while something can show it)
    if view.levelModel and (next(mirror.ids) or next(mirror.shiny)) then
      local now, every = lovr.timer.getTime(), r_probe:num()
      if not envAt or (every > 0 and now - envAt >= every) then
        envAt = now
        renderProbe()
      end
    end
    reflecting = nil
    view.wantSelf = next(mirror.active) ~= nil -- keep posing your own body (view.lua) so it shows in the mirror
    if not next(mirror.active) then return end
    local cx, cy, cz = pass:getViewPose(1)
    local best, bestD
    for id in pairs(mirror.active) do
      local pr = cl.props[id]
      if pr and pr.rx then
        local px, py, pz, nx, ny, nz = plane(pr)
        local front = (cx - px) * nx + (cy - py) * ny + (cz - pz) * nz
        local d = math.sqrt((cx - pr.rx) ^ 2 + (cy - pr.ry) ^ 2 + (cz - pr.rz) ^ 2)
        if front > 0.01 and d < r_dist:num() and (not bestD or d < bestD) then best, bestD = pr, d end
      end
    end
    if not best then return end
    local px, py, pz, nx, ny, nz = plane(best)
    local d = nx * px + ny * py + nz * pz
    -- reflection across n.x = d (column-major)
    R:set(1 - 2 * nx * nx, -2 * ny * nx, -2 * nz * nx, 0,
      -2 * nx * ny, 1 - 2 * ny * ny, -2 * nz * ny, 0,
      -2 * nx * nz, -2 * ny * nz, 1 - 2 * nz * nz, 0,
      2 * d * nx, 2 * d * ny, 2 * d * nz, 1)
    local w, h = pass:getDimensions()
    local s = r_scale:num()
    local views = pass:getViewCount()
    ensure(math.max(16, math.floor(w * s)), math.max(16, math.floor(h * s)), views)
    mpass:reset()
    for i = 1, views do -- each eye's view, reflected
      pass:getViewPose(i, V, true)
      pass:getProjection(i, P)
      V:mul(R)
      mpass:setViewPose(i, V, true)
      mpass:setProjection(i, P)
    end
    clip[1], clip[2], clip[3], clip[4] = nx, ny, nz, -d + 0.005
    view.drawWorld(mpass, clip, true)
    lovr.graphics.submit(mpass)
    reflecting = best.id
  end)

  hook.Add('DrawProp', 'mirror', function(pass, pr, x, y, z, q)
    if not isMirror(pr) then return end
    local W, H, D, F = mirror.W, mirror.H, mirror.D, mirror.FRAME
    -- frame (the lit shader is active here): back panel and four bars
    pass:setColor(0.32, 0.22, 0.14)
    local m = mat4(x, y, z, q)
    pass:box(mat4(m):translate(0, 0, -D * 0.25):scale(W, H, D * 0.5))
    pass:box(mat4(m):translate(0, H / 2 - F / 2, 0):scale(W, F, D))
    pass:box(mat4(m):translate(0, -H / 2 + F / 2, 0):scale(W, F, D))
    pass:box(mat4(m):translate(W / 2 - F / 2, 0, 0):scale(F, H, D))
    pass:box(mat4(m):translate(-W / 2 + F / 2, 0, 0):scale(F, H, D))
    -- glass
    glass = glass or lovr.graphics.newShader('unlit', GLASS, { label = 'mirror glass' })
    pass:setShader(glass)
    pass:setFaceCull('back')
    local on = reflecting == pr.id
    pass:send('mirrorParams', { on and 1 or 0, W - 2 * F, H - 2 * F, 0 })
    blank = blank or lovr.graphics.newTexture(1, 1, 2, { type = 'array', mipmaps = false, label = 'mirror off' })
    pass:send('mirrorTex', on and tex or blank)
    sendEnv(pass)
    pass:setColor(1, 1, 1)
    pass:plane(mat4(m):translate(0, 0, D / 2 - 0.002 + 0.004):scale(W - 2 * F, H - 2 * F, 1))
  end)
end
