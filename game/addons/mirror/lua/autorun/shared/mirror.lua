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
-- Network: mirror_add (u16 prop id) server -> everyone, mirror_full (u16 count, u16 id x n) -> a joiner.
-- Convars (client): r_mirror_scale (0.25..1, default 0.75: the reflection's resolution relative to the screen),
-- r_mirror_dist (default 30 m: farther mirrors stop reflecting).

local props = require 'shared.props'

local mirror = _G.mirror or {}
_G.mirror = mirror
mirror.W, mirror.H, mirror.D = 4.5, 3.6, 0.08 -- frame size (m); the glass is on the +Z face
mirror.FRAME = 0.08
mirror.ids = mirror.ids or {} -- prop id -> true
mirror.entry = mirror.entry or props.add({ name = 'Mirror', kind = 'crate', size = 0.3, mirror = true })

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

  function mirror.setup(pr)
    mirror.ids[pr.id] = true
    shape(pr)
    pr.collider:setMass(40)
    SV.setGhost(pr)
    net.Start('mirror_add')
    net.WriteUInt(pr.id, 16)
    net.Broadcast()
  end

  -- spawn list: a mirror facing whoever spawned it
  hook.Add('PropSpawned', 'mirror', function(pr, entry, p)
    if not entry or not entry.mirror then return end
    if p then pr.collider:setOrientation(p.yaw or 0, 0, 1, 0) end
    local x, y, z = pr.collider:getPosition()
    pr.collider:setPosition(x, y + mirror.H / 2, z)
    mirror.setup(pr)
  end)

  -- the campfire's mirror, between the fire and the radio tower, facing the camp
  hook.Add('PropsSpawned', 'mirror', function()
    local x, z = 10.5, 2.5
    local gy = level.groundAt(SV.world, x, z) or 0
    local pr = SV.spawnProp('crate', mirror.entry.size, x, gy + mirror.H / 2 + 0.05, z, {})
    if not pr then return end
    pr.collider:setOrientation(math.atan2(2 - x, 0 - z), 0, 1, 0) -- glass (+Z) toward the camp
    mirror.setup(pr)
  end)

  hook.Add('PropRemoved', 'mirror', function(pr) mirror.ids[pr.id] = nil end)

  -- E is per player (client-side): never pick it up with hands
  hook.Add('PlayerUse', 'mirror', function(p, pr) if isMirror(pr) then return true end end)

  hook.Add('PlayerInitialSpawn', 'mirror', function(p)
    local ids = {}
    for id in pairs(mirror.ids) do ids[#ids + 1] = id end
    net.Start('mirror_full')
    net.WriteUInt(#ids, 16)
    for _, id in ipairs(ids) do net.WriteUInt(id, 16) end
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

  net.Receive('mirror_add', function() mirror.ids[net.ReadUInt(16)] = true end)
  net.Receive('mirror_full', function()
    mirror.ids = {}
    for _ = 1, net.ReadUInt(16) do mirror.ids[net.ReadUInt(16)] = true end
  end)

  -- aimed-at prop within E reach (same as the HUD's use hint)
  local function aimed()
    if not cl.world or not cl.pred then return end
    local x, y, z = cl.localPosition()
    y = y + 1.62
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

  local GLASS = [[
Constants { vec4 mirrorParams; }; // x = reflecting
uniform texture2D mirrorTex;
vec4 lovrmain() {
  vec3 col;
  if (mirrorParams.x > 0.5) {
    col = getPixel(mirrorTex, FragCoord.xy / Resolution).rgb * vec3(0.93, 0.96, 0.95);
  } else {
    col = mix(vec3(0.01, 0.012, 0.015), vec3(0.03, 0.035, 0.04), UV.y); // dull dark glass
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

  local tex, depth, mpass, blank
  local tw, th = 0, 0
  local V, P, R = mat4(), mat4(), mat4()
  local clip = { 0, 0, 0, 0 }
  local reflecting -- prop id rendered this frame

  local function ensure(w, h)
    if tex and tw == w and th == h then return end
    tw, th = w, h
    tex = lovr.graphics.newTexture(w, h, { format = 'rgba8', mipmaps = false, usage = { 'render', 'sample' }, label = 'mirror' })
    depth = lovr.graphics.newTexture(w, h, { format = 'd32f', mipmaps = false, usage = { 'render' }, label = 'mirror depth' })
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
    reflecting = nil
    view.wantSelf = next(mirror.active) ~= nil -- keep posing your own body (view.lua) so it shows in the mirror
    if not next(mirror.active) then return end
    pass:getViewPose(1, V, true)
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
    ensure(math.max(16, math.floor(w * s)), math.max(16, math.floor(h * s)))
    pass:getProjection(1, P)
    mpass:reset()
    V:mul(R)
    mpass:setViewPose(1, V, true)
    mpass:setProjection(1, P)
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
    blank = blank or lovr.graphics.newTexture(1, 1, { mipmaps = false, label = 'mirror off' })
    pass:send('mirrorTex', on and tex or blank)
    pass:setColor(1, 1, 1)
    pass:plane(mat4(m):translate(0, 0, D / 2 - 0.002 + 0.004):scale(W - 2 * F, H - 2 * F, 1))
  end)
end
