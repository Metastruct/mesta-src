-- blink: a short-range teleport weapon. Hold attack (left click, the right VR trigger) to aim: an arc flies from the
-- gun (VR: the hand; desktop: the view) to where you would land, with a ring and a ghost of you standing there.
-- Green: you can go there; red: you can't (too far, no floor, a wall, the ceiling too low, no room to stand), with the
-- reason written above the marker. Release to teleport, attack2 (right click, left trigger) while aiming cancels, and
-- so does a menu panel coming under the pointer while attack is held (the client sends attack2 in that usercmd).
-- Range: BLINK.range m (15) measured flat from your feet, then BLINK.cooldown s (0.6) before the next one.
--
-- Server authoritative: releasing attack is a button edge in the usercmd; the weapon's OnCmd on the server runs the
-- same arc (blink.solve, shared) from its own state and that usercmd's aim, checks it (the arc's line of sight,
-- standing room for the player capsule, the range, the cooldown) and moves the player with SV.teleport. The client
-- never predicts the jump: its next snapshot has the new position and prediction replays from there, so it can't
-- rubber-band. SV.teleport runs the PlayerTeleported hook; teleport_fx.lua (this addon) plays the whoosh at both ends
-- for everyone, for aowl's !goto / !bring as well.
-- VR players also carry it behind their head (addons/vr_holster).
local proto = require 'shared.proto'
local mutil = require 'shared.util' -- the game's (the global util is the net library's)
local pm = require 'shared.pmove'

blink = {
  range = 15,      -- meters, flat from the feet to the landing point
  speed = 12,      -- the arc's launch speed (m/s) and gravity: aimed 45 degrees up it lands about 15 m away
  gravity = 9.8,
  step = 0.035,    -- seconds per arc segment
  maxSteps = 90,
  cooldown = 0.6,
  radius = 0.15,   -- the arc is a ball this wide, not a line: it can't thread a slit between props or under a door
}

local HALF = pm.HEIGHT / 2

-- the ball swept along the arc, one per world (like pm.capsule)
local balls = setmetatable({}, { __mode = 'k' })
local function ball(world)
  local b = balls[world]
  if not b then b = lovr.physics.newSphereShape(blink.radius) balls[world] = b end
  return b
end

-- sweep the ball from a to b: nil, or the contact point, the surface normal (facing back along the sweep) and how
-- far along (0..1) the ball got
local function sweep(world, x, y, z, nx, ny, nz)
  local c, _, hx, hy, hz, hnx, hny, hnz, _, frac = world:shapecast(ball(world), x, y, z, nx, ny, nz, 0, 0, 1, 0,
    pm.FILTER)
  if not c then return nil end
  -- mesh triangle normals can face either way: make it face back along the sweep
  if hnx * (nx - x) + hny * (ny - y) + hnz * (nz - z) > 0 then hnx, hny, hnz = -hnx, -hny, -hnz end
  local l = math.sqrt(hnx * hnx + hny * hny + hnz * hnz)
  if l > 1e-6 then hnx, hny, hnz = hnx / l, hny / l, hnz / l end
  return hx, hy, hz, hnx, hny, hnz, frac or 0
end
blink.sweep = sweep

-- would a standing player with feet at x, y, z overlap the world or a prop?
local function blocked(world, x, y, z)
  local c, _, _, _, _, _, _, _, _, depth = world:overlapShape(pm.capsule(world, false), x, y + HALF, z,
    math.pi / 2, 1, 0, 0, 0, pm.FILTER)
  return c ~= nil and (depth or 1) > 1e-3
end

-- can a player stand with their feet at x, y, z (on a floor found there)? Returns the feet position, nudged out of a
-- wall that is close, or nil and why not.
local function standAt(world, x, y, z)
  if world:raycast(x, y + 0.1, z, x, y + pm.HEIGHT + 0.02, z, pm.FILTER) then return nil, 'ceiling too low' end
  local t = { x = x, y = y + 0.02, z = z }
  pm.unstick(world, t)
  local dx, dy, dz = t.x - x, t.y - y, t.z - z
  if dx * dx + dz * dz > 0.45 * 0.45 or math.abs(dy) > 0.4 then return nil, 'no room' end
  if blocked(world, t.x, t.y, t.z) then return nil, 'no room' end
  return t.x, t.y, t.z
end

-- The arc from (ox, oy, oz) along the unit vector (dx, dy, dz), for a player whose feet are at (fx, fy, fz) and eye
-- at (ex, ey, ez) (the arc must start on this side of a wall: the hand can poke through one). Each segment, and the
-- eye to the hand, sweeps a ball of blink.radius, so a gap narrower than that stops it. pts (optional) gets
-- the arc as x, y, z triples for drawing. Returns ok, x, y, z (feet where you land, or where the arc ends when not
-- ok), why (nil when ok), the number of points.
function blink.solve(world, fx, fy, fz, ex, ey, ez, ox, oy, oz, dx, dy, dz, pts)
  local n = 0
  local function add(x, y, z)
    if pts then pts[n * 3 + 1], pts[n * 3 + 2], pts[n * 3 + 3] = x, y, z end
    n = n + 1
  end
  add(ox, oy, oz)
  if (ox - ex) ^ 2 + (oy - ey) ^ 2 + (oz - ez) ^ 2 > 1e-4 and sweep(world, ex, ey, ez, ox, oy, oz) then
    return false, ox, oy, oz, 'blocked', n
  end
  local vx, vy, vz = dx * blink.speed, dy * blink.speed, dz * blink.speed
  local x, y, z = ox, oy, oz
  local h = blink.step
  local maxR = blink.range
  for _ = 1, blink.maxSteps do
    local nvy = vy - blink.gravity * h
    local nx, ny, nz = x + vx * h, y + (vy + nvy) * 0.5 * h, z + vz * h
    vy = nvy
    local hx, hy, hz, hnx, hny, hnz = sweep(world, x, y, z, nx, ny, nz)
    if hx then
      add(hx, hy, hz)
      if (hx - fx) ^ 2 + (hz - fz) ^ 2 > maxR * maxR then return false, hx, hy, hz, 'too far', n end
      if hny < 0.7 then return false, hx, hy, hz, hny < -0.3 and 'ceiling' or 'wall', n end
      local sx, sy, sz = standAt(world, hx, hy, hz)
      if not sx then return false, hx, hy, hz, sy, n end
      return true, sx, sy, sz, nil, n
    end
    x, y, z = nx, ny, nz
    add(x, y, z)
    -- far past the range, or falling far below the feet: nothing to land on
    if (x - fx) ^ 2 + (z - fz) ^ 2 > (maxR + 3) ^ 2 then return false, x, y, z, 'too far', n end
    if y < fy - 30 then return false, x, y, z, 'no floor', n end
  end
  return false, x, y, z, 'no floor', n
end

-- Straight to where one points, however far (!tp, !blink and +tp): onto the floor there; before a wall or under a ceiling,
-- on the ground below when that is near, else in the air. When there is no room, the next place back along the aim.
-- Takes and returns what blink.solve does; pts gets the two ends of the line.
blink.far = 1000
local BACK = { 0, 0.3, 0.6, 1, 1.5, 2 }
function blink.point(world, fx, fy, fz, ex, ey, ez, ox, oy, oz, dx, dy, dz, pts)
  local function line(x, y, z) if pts then pts[1], pts[2], pts[3], pts[4], pts[5], pts[6] = ox, oy, oz, x, y, z end end
  if (ox - ex) ^ 2 + (oy - ey) ^ 2 + (oz - ez) ^ 2 > 1e-4 and sweep(world, ex, ey, ez, ox, oy, oz) then
    line(ox, oy, oz)
    return false, ox, oy, oz, 'blocked', 2
  end
  local far = blink.far
  local c, _, hx, hy, hz, nx, ny, nz = world:raycast(ox, oy, oz, ox + dx * far, oy + dy * far, oz + dz * far, pm.FILTER)
  if not c then
    line(ox + dx * 20, oy + dy * 20, oz + dz * 20)
    return false, ox + dx * 20, oy + dy * 20, oz + dz * 20, 'nothing there', 2
  end
  line(hx, hy, hz)
  if nx * dx + ny * dy + nz * dz > 0 then nx, ny, nz = -nx, -ny, -nz end
  local l = math.sqrt(nx * nx + ny * ny + nz * nz)
  if l > 1e-6 then nx, ny, nz = nx / l, ny / l, nz / l end
  if ny >= 0.7 then
    local x, y, z = standAt(world, hx, hy, hz)
    if x then return true, x, y, z, nil, 2 end
  end
  local dist = math.sqrt((hx - ox) ^ 2 + (hy - oy) ^ 2 + (hz - oz) ^ 2)
  local off = pm.RADIUS + 0.1
  for _, back in ipairs(BACK) do
    if back > dist then break end
    -- a little off the surface, in sight of where the aim hits it: never on the other side of a wall
    local bx, by, bz = hx - dx * back + nx * 0.01, hy - dy * back + ny * 0.01, hz - dz * back + nz * 0.01
    local px, py, pz = bx + nx * off, by + ny * off, bz + nz * off
    if not world:raycast(bx, by, bz, px, py, pz, pm.FILTER) then
      local g, _, gx, gy, gz, _, gny = world:raycast(px, py, pz, px, py - 2.5, pz, pm.FILTER)
      if g then
        if math.abs(gny) >= 0.7 then
          local x, y, z = standAt(world, gx, gy, gz)
          if x then return true, x, y, z, nil, 2 end
        end
      else
        local feet = py - (ny < -0.7 and pm.HEIGHT or HALF)
        if not blocked(world, px, feet, pz) then return true, px, feet, pz, nil, 2 end
      end
    end
  end
  return false, hx, hy, hz, 'no room', 2
end

local w = weapons.Register({
  name = 'blink', print = 'Blink', slot = 5, pos = 1, holdtype = 'pistol',
  muzzle = nil,

  -- server: arm on the press, teleport on the release (attack2 cancels)
  OnCmd = function(p, cmd, dt, pressed, sv)
    local st = p.blink
    if not st then st = {} p.blink = st end
    -- a gap in our usercmds: they held another weapon meanwhile, so an old press doesn't count
    if st.lastSim and p.simTime - st.lastSim > 0.25 then st.armed = false end
    st.lastSim = p.simTime
    local down = bit.band(cmd.buttons, proto.IN_ATTACK) ~= 0
    if bit.band(pressed, proto.IN_ATTACK) ~= 0 then st.armed = true end
    if bit.band(pressed, proto.IN_ATTACK2) ~= 0 then st.armed = false end
    if not st.armed or down then return end
    st.armed = false
    local s = p.state
    if s.dead or p.held or p.attackSuppress then return end
    if st.next and p.simTime < st.next then return end
    local ex, ey, ez = s.x, s.y + pm.eye(s), s.z
    local ox, oy, oz = pm.aimOrigin(s, cmd)
    local dx, dy, dz = mutil.viewDir(cmd.yaw, mutil.clamp(cmd.pitch, -1.55, 1.55))
    local ok, x, y, z, why = blink.solve(sv.world, s.x, s.y, s.z, ex, ey, ez, ox, oy, oz, dx, dy, dz)
    -- a red preview released is a cancel: the client showed why, no message needed
    if not ok then hook.Run('BlinkFailed', p, why) return end
    if hook.Run('CanBlink', p, x, y, z) == false then return end
    st.next = p.simTime + blink.cooldown
    sv.teleport(p, x, y, z)
  end,

  -- a small emitter: a grey grip, a barrel and a glowing cyan orb at the front (unlit, so it glows at night)
  Draw = function(pass, m)
    pass:setColor(0.42, 0.45, 0.52)
    pass:box(mat4(m):translate(0, 0.0, -0.04):scale(0.03, 0.04, 0.1))
    pass:setColor(0.3, 0.33, 0.4)
    pass:cylinder(mat4(m):translate(0, 0.008, -0.11):scale(0.02, 0.02, 0.05))
    local pulse = 0.8 + 0.2 * math.sin(lovr.timer.getTime() * 5)
    pass:push('state')
    pass:setShader()
    pass:setColor(0.35 * pulse, 0.9 * pulse, 1, 1)
    pass:sphere(mat4(m):translate(0, 0.008, -0.145):scale(0.016))
    pass:pop('state')
  end,

  ViewOffset = function(m, bx, by)
    m:translate(0.2 + bx, -0.19 + by, -0.4)
  end,
})
blink.weapon = w

if SERVER then
  hook.Add('PlayerSpawn', 'blink', function(p) p.blink = nil end)

  -- where that player points now: true, or false and why not
  function blink.go(p, yaw, pitch)
    local s, st = p.state, p.blink or {}
    p.blink = st
    if s.dead then return false, 'You are dead' end
    if st.next and p.simTime < st.next then return false, 'Not that fast' end
    local ox, oy, oz = pm.aimOrigin(s, p)
    local dx, dy, dz = mutil.viewDir(yaw or p.yaw or 0, mutil.clamp(pitch or p.pitch or 0, -1.55, 1.55))
    local ok, x, y, z, why = blink.point(SV.world, s.x, s.y, s.z, s.x, s.y + pm.eye(s), s.z, ox, oy, oz, dx, dy, dz)
    if not ok then hook.Run('BlinkFailed', p, why) return false, "Can't go there: " .. why end
    if hook.Run('CanBlink', p, x, y, z) == false then return false end
    st.next = p.simTime + blink.cooldown
    SV.teleport(p, x, y, z)
    return true
  end

  util.AddNetworkString('blink_tp')
  net.Receive('blink_tp', function(_, p)
    local yaw, pitch = net.ReadFloat(), net.ReadFloat()
    if not p or not p.ready or yaw ~= yaw or pitch ~= pitch or math.abs(yaw) > 1e6 then return end
    local ok, why = blink.go(p, yaw, pitch)
    if not ok and why then SV.notify(p, why, 'error') end
  end)
  timer.Simple(0, function() -- once every addon is there
    if aowl then aowl.AddCommand({ 'tp', 'blink' }, function(p) return blink.go(p) end, 'tp (or blink): go where you point') end
  end)
end

if CLIENT then
  local cl = require 'client.game'
  local input = require 'client.input'
  local view = require 'client.view'
  local vr = require 'client.vr'
  local ui = require 'client.ui'
  local worldtext = require 'client.worldtext'

  local pts = {}
  local armed, wasDown = false, false
  local lastBlink = -1e9
  -- the current preview, for tests and addons: { ok, x, y, z, why, n } while aiming, else nil
  blink.preview = nil

  -- the buttons as the usercmd will carry them: a world UI panel under the pointer (cl.attackBlockers) or
  -- cl.attackEnabled == false keeps both out of it (client/game.lua makeCmd)
  local function blocked()
    if cl.attackEnabled == false then return true end
    for _, b in pairs(cl.attackBlockers) do if b then return true end end
    return false
  end
  local function attackDown() return not blocked() and input.down('+attack') end
  local function attack2Down() return not blocked() and input.down('+attack2') end
  -- set when the aim is cancelled while attack is still held (a panel took the button): the attack bit drops from
  -- the usercmd, which the server would take for a release, so the next usercmd also carries attack2 (a cancel)
  local sendCancel = false

  -- where the aim starts and points, as the server will see it
  local function aim()
    local s = cl.pred
    if not s then return nil end
    local fx, fy, fz = cl.localPosition()
    local ex, ey, ez = fx, fy + pm.eye(s), fz
    local ox, oy, oz = ex, ey, ez
    if vr.enabled then
      local hx, hy, hz = vr.aimPosition()
      if hx then ox, oy, oz = hx, hy, hz end
    end
    local dx, dy, dz = mutil.viewDir(input.yaw, input.pitch)
    return fx, fy, fz, ex, ey, ez, ox, oy, oz, dx, dy, dz
  end

  -- +tp / -tp: the same marks while the key is held, then there. Attack2 meanwhile: not
  local pointing, noClick = false, false -- noClick: the right click that ended it does nothing else
  local function go()
    if cl.state ~= 'connected' or cl.dead then return end
    net.Start('blink_tp') net.WriteFloat(input.yaw) net.WriteFloat(input.pitch) net.SendToServer()
  end
  con.cmd('tp', go, 'Go where you point')
  con.cmd('+tp', function() pointing = cl.state == 'connected' and not cl.dead end, 'Hold: shows where you would go; let go: there (bind b +tp)')
  con.cmd('-tp', function()
    local was = pointing
    pointing = false
    if was and not input.releasing then go() end -- not when the chat, a menu or another window takes the keys
  end)

  hook.Add('Think', 'blink', function()
    local down = cl.weapon == w.id and not cl.dead and attackDown()
    if cl.weapon ~= w.id or cl.dead then armed = false end
    if down and not wasDown then armed = true end
    if armed and attack2Down() then armed = false end
    if armed and not down and input.down('+attack') and cl.weapon == w.id and not cl.dead then
      -- still held, but the usercmd won't say so: cancel here and on the server
      armed, sendCancel = false, true
    end
    if armed and not down then
      -- released: the server decides; remember it for the cooldown shading
      if blink.preview and blink.preview.ok and lovr.timer.getTime() >= lastBlink + blink.cooldown then
        lastBlink = lovr.timer.getTime()
      end
      armed = false
    end
    wasDown = down
    blink.preview = nil
    if pointing and (cl.dead or attack2Down()) then pointing, noClick = false, true end
    if not input.down('+attack2') then noClick = false end
    if pointing and cl.world then
      local fx, fy, fz, ex, ey, ez, ox, oy, oz, dx, dy, dz = aim()
      if not fx then return end
      local ok, x, y, z, why, n = blink.point(cl.world, fx, fy, fz, ex, ey, ez, ox, oy, oz, dx, dy, dz, pts)
      blink.preview = { ok = ok, x = x, y = y, z = z, why = why, n = n, dist = math.sqrt((x - ex) ^ 2 + (y - ey) ^ 2 + (z - ez) ^ 2), far = true }
      return
    end
    if not armed or not cl.world then return end
    local fx, fy, fz, ex, ey, ez, ox, oy, oz, dx, dy, dz = aim()
    if not fx then return end
    local ok, x, y, z, why, n = blink.solve(cl.world, fx, fy, fz, ex, ey, ez, ox, oy, oz, dx, dy, dz, pts)
    local cooling = lovr.timer.getTime() < lastBlink + blink.cooldown
    local dist = math.sqrt((x - ex) ^ 2 + (y - ey) ^ 2 + (z - ez) ^ 2)
    blink.preview = { ok = ok, x = x, y = y, z = z, why = why, n = n, cooling = cooling, dist = dist }
  end)

  -- Think runs before this frame's usercmds are made, so the cancel goes out in the same usercmd as the dropped bit
  hook.Add('Tick', 'blink', function(cmd)
    if noClick then cmd.buttons = bit.band(cmd.buttons, bit.bnot(proto.IN_ATTACK2)) end
    if not sendCancel then return end
    sendCancel = false
    cmd.buttons = bit.bor(cmd.buttons, proto.IN_ATTACK2)
  end)

  -- VR: the arc replaces the laser while aiming
  w.DrawLaser = function() return blink.preview ~= nil end

  local function drawPreview(pass)
    local pv = blink.preview
    if not pv or cl.dead then return end
    local r, g, b = 0.25, 1, 0.45
    if not pv.ok then r, g, b = 1, 0.25, 0.2 elseif pv.cooling then r, g, b = 0.6, 0.6, 0.6 end
    pass:push('state')
    pass:setShader()
    pass:setBlendMode('alpha', 'alphamultiply')
    -- the arc. On the desktop it is computed from the eye (like the server); drawn, it starts at the gun and
    -- bends onto the true arc over the first 3 m
    local sx, sy, sz = pts[1], pts[2], pts[3]
    local mx, my, mz = sx, sy, sz
    local desktop = not vr.enabled
    if desktop then mx, my, mz = view.muzzlePosition() end
    local t = lovr.timer.getTime()
    local px, py, pz, along = nil, nil, nil, 0
    local big = math.max(1, pv.dist / 12) -- what is far away is drawn thicker, to be seen
    for i = 1, pv.n do
      local x, y, z = pts[i * 3 - 2], pts[i * 3 - 1], pts[i * 3]
      if px then along = along + math.sqrt((x - px) ^ 2 + (y - py) ^ 2 + (z - pz) ^ 2) end
      local k = desktop and math.max(0, 1 - along / 3) or 0
      local vx, vy, vz = x + (mx - sx) * k, y + (my - sy) * k, z + (mz - sz) * k
      if i > 1 then
        local pulse = 0.75 + 0.25 * math.sin(t * 10 - along * 2)
        pass:setColor(r, g, b, 0.85 * pulse)
        if not pv.far then pass:capsule(vec3(px, py, pz), vec3(vx, vy, vz), 0.008)
        elseif not desktop then pass:capsule(vec3(px, py, pz), vec3(vx, vy, vz), 0.004) end -- on a screen the crosshair says it
      end
      px, py, pz = vx, vy, vz
    end
    -- the marker: a ring on the floor and a see-through you standing in it; red: a cross where the arc ended
    local x, y, z = pv.x, pv.y, pv.z
    if pv.ok then
      pass:setColor(r, g, b, 0.9)
      -- a torus transform's x scale is the ring's diameter and its z scale twice the tube's radius
      local ring = (pm.RADIUS + 0.05) * 2
      if pv.far then ring = ring * math.max(1, big * 0.6) end
      pass:torus(mat4(x, y + 0.03, z):rotate(-math.pi / 2, 1, 0, 0):scale(ring, ring, 0.03 * (pv.far and big or 1)), 48, 8)
      if pv.far and big > 1 then pass:capsule(vec3(x, y, z), vec3(x, y + 2 * big, z), 0.012 * big) end
      pass:setColor(r, g, b, 0.18)
      pass:capsule(x, y + HALF, z, pm.RADIUS, pm.HEIGHT - 2 * pm.RADIUS, math.pi / 2, 1, 0, 0)
      pass:setColor(r, g, b, 0.5)
      pass:sphere(x, y + pm.EYE, z, 0.06)
    else
      pass:setColor(r, g, b, 0.9)
      local grow = math.max(1, pv.dist / 8) -- far away, the cross and the reason grow to stay readable
      -- a little back along the arc, so a cross on a wall isn't half inside it; standing up, facing you
      local n = pv.n
      if n >= 2 then
        local bx, by, bz = pts[n * 3 - 5] - x, pts[n * 3 - 4] - y, pts[n * 3 - 3] - z
        local bl = math.sqrt(bx * bx + by * by + bz * bz)
        if bl > 1e-4 then
          local k = math.min(0.25 * grow, bl) / bl
          x, y, z = x + bx * k, y + by * k, z + bz * k
        end
      end
      local s = 0.15 * grow
      local rx, rz = math.cos(input.yaw) * s, -math.sin(input.yaw) * s
      y = y + s
      pass:capsule(vec3(x - rx, y - s, z - rz), vec3(x + rx, y + s, z + rz), 0.012 * grow)
      pass:capsule(vec3(x - rx, y + s, z - rz), vec3(x + rx, y - s, z + rz), 0.012 * grow)
      if pv.why then
        pass:setDepthTest('none') -- the reason reads even where the marker is behind something
        worldtext.draw(pass, pv.why, x, y + s + 0.15 * grow, z, 0.16 * grow, input.yaw, 1, 0.45, 0.4, 0.95)
      end
    end
    pass:pop('state')
  end
  hook.Add('PostDrawOpaque', 'blink', drawPreview)

  hook.Add('HUDPaint', 'blink', function(pass, wd, ht)
    local pv = blink.preview
    if pv and pv.far then
      ui.text(pass, pv.ok and ('Let go: there, %d m    right click: cancel'):format(pv.dist) or "Can't go there: " .. tostring(pv.why), wd / 2, ht - 120, 16,
        0.6, 1, 0.75, 0.9, 'center')
      return
    end
    if cl.weapon ~= w.id or cl.dead then return end
    local attack, cancel = 'left click', 'right click'
    if vr.enabled then attack, cancel = 'the trigger', 'left trigger' end
    local text = 'Hold ' .. attack .. ' to aim the blink, release to teleport'
    if pv and pv.ok then text = 'Release: blink there    ' .. cancel .. ': cancel'
    elseif pv then text = "Can't blink there: " .. tostring(pv.why) .. '    ' .. cancel .. ': cancel' end
    ui.text(pass, text, wd / 2, ht - 120, 16, 0.6, 1, 0.75, 0.8, 'center')
  end)
end
