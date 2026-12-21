-- 3D pen, server: the pens in the world (the strokes are pen_strokes.lua). A pen is a ghost prop (sv.setGhost: no
-- gravity, touches nothing) with a colour, a stroke width and a holder. Grabbing it:
--   E (+use, or the right grip in VR, aimed at it with its laser) picks it up: the PlayerUse hook;
--   VR: a grip close to it (either hand) picks it up into that hand: pen_cmd op 3.
-- While held the server keeps the prop at the holder's hand (VR: the grip pose of that hand from the usercmd; desktop:
-- in front and to the right of the eye, like a viewmodel). The holder's weapon doesn't fire meanwhile (the
-- StartCommand hook drops attack, attack2, reload and use from their usercmds). Letting go (pen_cmd op 4, with
-- where the holder's client drew it), switching weapons, dying or leaving drops it where it is: it stays floating
-- there, without drifting, until someone grabs it again.
-- Net:
--   pen_state (reliable, server -> clients): u8 full (1: the whole list, replaces what the client knows), u16 n, then
--     n x (u16 prop id, u16 holder player id (0 = none), u8 hand (0 desktop, 1 left, 2 right), u16 rgb565,
--     u8 width_mm, u8 flags (1 erasing, 2 gone))
--   pen_cmd (reliable, client -> server), u8 op: 3 grab (u16 prop id, u8 hand 1|2), 4 drop (u16 prop id, f32 x y z,
--     f32 qx qy qz qw: where the client drew it), 5 set (u16 rgb565, u8 width_mm, u8 flags: 1 erasing).
--     Ops 1 and 2 (erase, clear) are pen_strokes.lua's.
-- The map's pens: pen.MAP[level name] = { { x, z, height above the ground, yaw, colour hex }, ... }, spawned with the
-- map's props (the PropsSpawned hook), so `resetprops` brings them back. Spawn-list pens belong to whoever spawned them
-- and count toward their prop limit.
local proto = require 'shared.proto'
local pm = require 'shared.pmove'
local level = require 'shared.level'

local pen = _G.pen
util.AddNetworkString('pen_state')
util.AddNetworkString('pen_cmd')

pen.MAP = pen.MAP or {
  -- dunes: beside the weather station (weather addon: the mast at -1.6, -6.2, its panel facing the origin), 1.8 m to
  -- the panel's side, so E on the pen never lands on the panel (and E on the panel never on the pen); chest height
  dunes = { { 0.15, -6.65, 1.25, 0.25 + math.pi / 2, 'ff0000' } },
}

local pens = {}      -- prop id -> prop (pr.isPen)
pen.objects = pens
local GRAB_SLACK = 0.45  -- metres on top of pen.GRAB_RADIUS: the server sees the hand a little later than the client
local DROP_SLACK = 2     -- a client's drop pose may be this far from where the server holds the pen

local function now() return SV.time or lovr.timer.getTime() end

local function write(pr, gone)
  net.WriteUInt(pr.id, 16)
  local h = not gone and pr.penHolder
  net.WriteUInt(h and h.id or 0, 16)
  net.WriteUInt(h and pr.penHand or 0, 8)
  net.WriteUInt(pr.penColor or pen.COLOR, 16)
  net.WriteUInt(pr.penWidth or pen.WIDTH, 8)
  net.WriteUInt((pr.penErase and 1 or 0) + (gone and 2 or 0), 8)
end

local function send(list, to, full)
  net.Start('pen_state')
  net.WriteUInt(full and 1 or 0, 8)
  net.WriteUInt(#list, 16)
  for _, e in ipairs(list) do write(e[1], e[2]) end
  if to then net.Send(to) else net.Broadcast() end
end

local function announce(pr, gone) send({ { pr, gone } }) end

-- the pen a player holds
function pen.holding(p)
  local pr = p and p.penHeld
  if pr and (pr.removed or pr.penHolder ~= p) then p.penHeld, pr = nil, nil end
  return pr
end

-- where a held pen is (the holder's hand), x, y, z, q; nil if the holder has no state. A VR hand the usercmd puts
-- out of reach of the head (pen.handInReach) holds it where a desktop player would.
local function holdPose(p, hand)
  local s = p.state
  if not s then return nil end
  if hand ~= pen.HAND_DESKTOP and p.pose and pen.handInReach(p.pose, hand) then
    return pen.handPose(pen.poseHand(p.pose, hand, s.x, s.y, s.z))
  end
  return pen.desktopPose(s.x, s.y + pm.eye(s), s.z, p.yaw, p.pitch)
end
pen.holdPose = holdPose

local function setPose(pr, x, y, z, q)
  local c = pr.collider
  if not c or c:isDestroyed() then return end
  local a, ax, ay, az = q:toangleaxis()
  c:setPose(x, y, z, a, ax, ay, az)
end

-- make a prop a pen
function pen.setup(pr, color)
  pr.isPen, pr.printName = true, 'Pen'
  pr.penColor, pr.penWidth = color or pr.penColor or pen.COLOR, pr.penWidth or pen.WIDTH
  SV.setGhost(pr)
  local s = pr.collider and pr.collider:getShape()
  if s and s.setDimensions then s:setDimensions(pen.BOX[1], pen.BOX[2], pen.BOX[3]) end
  pr.collider:setMass(0.2)
  pens[pr.id] = pr
  announce(pr)
end

-- a new pen floating at x, y, z, its tip toward yaw (radians, 0 = -Z)
function pen.spawn(x, y, z, yaw, color, owner)
  local pr, err = SV.spawnProp('crate', pen.SIZE, x, y, z, { owner = owner })
  if not pr then return nil, err end
  pr.collider:setOrientation(yaw or 0, 0, 1, 0)
  pen.setup(pr, color)
  return pr
end

function pen.grab(p, pr, hand)
  if not pr or pr.removed or not pr.isPen then return false, 'not a pen' end
  if pr.penHolder then return false, 'held by someone else' end
  if pr.heldBy then return false, 'carried' end -- the physics gun has it
  if not p.ready or not p.state or p.state.dead then return false, 'dead' end
  local old = pen.holding(p)
  if old then pen.drop(p) end
  if p.held then SV.grab.stop(p) end -- hands can't carry a prop and hold a pen
  if pr.frozen then SV.grab.freeze(pr, false) end
  pr.penHolder, pr.penHand, pr.penWeapon = p, hand, p.weapon
  pr.heldBy = p -- nobody else picks it up or grabs it with the physics gun meanwhile
  pr.penDrop = nil
  p.penHeld = pr
  local c = pr.collider
  c:setKinematic(true)
  local x, y, z, q = holdPose(p, hand)
  if x then setPose(pr, x, y, z, q) end
  announce(pr)
  hook.Run('PlayerPickup', p, pr, 'pen')
  return true
end

-- let go: the pen stays where it is (x, y, z, q: where the holder's client drew it, checked against ours)
function pen.drop(p, x, y, z, q)
  local pr = pen.holding(p)
  if not pr then return end
  local sx, sy, sz, sq = holdPose(p, pr.penHand)
  if x and sx and (x - sx) ^ 2 + (y - sy) ^ 2 + (z - sz) ^ 2 <= DROP_SLACK * DROP_SLACK then sx, sy, sz, sq = x, y, z, q end
  pr.penHolder, pr.heldBy, p.penHeld = nil, nil, nil
  local c = pr.collider
  if c and not c:isDestroyed() then
    if sx then setPose(pr, sx, sy, sz, sq) end
    c:setKinematic(pr.frozen and true or false)
    c:setLinearVelocity(0, 0, 0)
    c:setAngularVelocity(0, 0, 0)
    -- a pose the holder's client sends a moment later (it noticed the weapon switch or its death after us) still counts
    local dx, dy, dz = c:getPosition()
    pr.penDrop = { by = p, at = now(), x = dx, y = dy, z = dz }
  end
  p.penEatUse = true -- the E press that let go mustn't pick something up
  announce(pr)
  hook.Run('PlayerDrop', p, pr, false)
end

-- the holder's usercmds: no shooting, reloading or using while a pen is in hand (the pen addon's client takes those
-- buttons too). After letting go, E stays ignored until it is released.
hook.Add('StartCommand', 'pen_objects', function(p, cmd)
  local b = cmd.buttons or 0
  if pen.holding(p) then
    cmd.buttons = bit.band(b, bit.bnot(proto.IN_ATTACK + proto.IN_ATTACK2 + proto.IN_RELOAD + proto.IN_USE))
  elseif p.penEatUse then
    if bit.band(b, proto.IN_USE) == 0 then p.penEatUse = nil
    else cmd.buttons = bit.band(b, bit.bnot(proto.IN_USE)) end
  end
end)

-- E on a pen picks it up (VR: into the right hand, which aims)
hook.Add('PlayerUse', 'pen_objects', function(p, pr)
  if not pr or not pr.isPen then return end
  local ok, why = pen.grab(p, pr, p.pose and pen.HAND_RIGHT or pen.HAND_DESKTOP)
  if not ok and why == 'held by someone else' then SV.notify(p, 'Someone else is holding that pen', 'error') end
  return true
end)

-- the spawn list's pen: a random colour from the palette, tip away from whoever spawned it
hook.Add('PropSpawned', 'pen_objects', function(pr, entry, p)
  if not entry or not entry.pen then return end
  if p then pr.collider:setOrientation(p.yaw or 0, 0, 1, 0) end
  pen.setup(pr, pen.hex565(pen.PALETTE[lovr.math.random(9, 15)]))
end)

hook.Add('PropRemoved', 'pen_objects', function(pr)
  if not pr.isPen then return end
  local h = pr.penHolder
  if h and h.penHeld == pr then h.penHeld = nil end
  pr.penHolder = nil
  pens[pr.id] = nil
  announce(pr, true)
end)

-- the map's own pens
hook.Add('PropsSpawned', 'pen_objects', function()
  for _, m in ipairs(pen.MAP[SV.level and SV.level.name] or {}) do
    local gy = level.groundAt(SV.world, m[1], m[2]) or 0
    local pr = pen.spawn(m[1], gy + (m[3] or 1.2), m[2], m[4], m[5] and pen.hex565(m[5]))
    if pr then pr.mapPen = true end
  end
end)

hook.Add('PlayerDeath', 'pen_objects', function(p) if pen.holding(p) then pen.drop(p) end end)
hook.Add('PlayerDisconnected', 'pen_objects', function(p) if pen.holding(p) then pen.drop(p) end end)

hook.Add('PlayerInitialSpawn', 'pen_objects', function(p)
  local list = {}
  for _, pr in pairs(pens) do list[#list + 1] = { pr } end
  send(list, p, true)
end)

-- held pens follow their holder; a holder who switched weapons, died or went away drops theirs
local dirty = {}
local sendAt = 0
hook.Add('Tick', 'pen_objects', function()
  for _, pr in pairs(pens) do
    local p = pr.penHolder
    if p then
      if pr.removed then
        pens[pr.id] = nil
      elseif not p.ready or not p.state or p.state.dead or SV.players[p.id] ~= p or p.weapon ~= pr.penWeapon then
        pen.drop(p)
      else
        local x, y, z, q = holdPose(p, pr.penHand)
        if x then setPose(pr, x, y, z, q) end
      end
    end
  end
  local t = now()
  if next(dirty) and t - sendAt >= 0.1 then -- colour changes go out ten times a second at most
    sendAt = t
    local list = {}
    for pr in pairs(dirty) do if not pr.removed then list[#list + 1] = { pr } end end
    dirty = {}
    if #list > 0 then send(list) end
  end
end)

-- a player may send 20 grab / set messages a second (a burst of as many). Letting go (op 4) is never refused: a
-- refused one would leave the server holding the pen for a client that already let go (its buttons stay stripped)
local function allow(p)
  local t = now()
  local b = p.penBucket or { n = 20, t = t }
  p.penBucket = b
  b.n = math.min(20, b.n + (t - b.t) * 20)
  b.t = t
  if b.n < 1 then return false end
  b.n = b.n - 1
  return true
end

local function finite(...)
  for i = 1, select('#', ...) do
    local v = select(i, ...)
    if v ~= v or v == math.huge or v == -math.huge then return false end
  end
  return true
end

-- ops 3, 4 and 5 of pen_cmd (pen_strokes.lua reads the op and passes the rest here)
function pen.objectCmd(p, op)
  if op ~= 4 and not allow(p) then return end
  if op == 3 then
    local id, hand = net.ReadUInt(16), net.ReadUInt(8)
    local pr = pens[id]
    if not pr or (hand ~= pen.HAND_LEFT and hand ~= pen.HAND_RIGHT) or not p.pose or not p.state then return end
    if not pen.handInReach(p.pose, hand) then return end -- a hand claimed metres from the head
    if pen.holding(p) == pr then -- picked up by E a moment ago: just the hand
      pr.penHand = hand
      announce(pr)
      return
    end
    local hx, hy, hz = pen.poseHand(p.pose, hand, p.state.x, p.state.y, p.state.z)
    local x, y, z = pr.collider:getPosition()
    local r = pen.GRAB_RADIUS + GRAB_SLACK
    if (x - hx) ^ 2 + (y - hy) ^ 2 + (z - hz) ^ 2 > r * r then return end
    pen.grab(p, pr, hand)
  elseif op == 4 then
    local id = net.ReadUInt(16)
    local x, y, z = net.ReadFloat(), net.ReadFloat(), net.ReadFloat()
    local qx, qy, qz, qw = net.ReadFloat(), net.ReadFloat(), net.ReadFloat(), net.ReadFloat()
    local pr = pens[id]
    if not pr then return end
    local ok = finite(x, y, z, qx, qy, qz, qw)
    local l = ok and math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw) or 0
    local q = l > 1e-3 and quat.pack(qx / l, qy / l, qz / l, qw / l) or nil
    if pen.holding(p) == pr then
      if q then pen.drop(p, x, y, z, q) else pen.drop(p) end
    elseif q and not pr.penHolder and pr.penDrop and pr.penDrop.by == p and now() - pr.penDrop.at < 1.5 then
      -- we dropped it already (weapon switch, death): the holder's own pose for it, if it's near ours
      local d = pr.penDrop
      if (x - d.x) ^ 2 + (y - d.y) ^ 2 + (z - d.z) ^ 2 <= DROP_SLACK * DROP_SLACK then
        setPose(pr, x, y, z, q)
        pr.collider:setLinearVelocity(0, 0, 0)
      end
      pr.penDrop = nil
    end
  elseif op == 5 then
    local color, width, flags = net.ReadUInt(16), net.ReadUInt(8), net.ReadUInt(8)
    local pr = pen.holding(p)
    if not pr then return end
    pr.penColor, pr.penWidth, pr.penErase = color, math.max(1, width), flags % 2 == 1
    dirty[pr] = true
  end
end

con.cmd('pen_spawn', function(args)
  -- server console: a pen in front of the first player, or at x y z
  local x, y, z = tonumber(args[1]), tonumber(args[2]), tonumber(args[3])
  if not x then
    local _, p = next(SV.players)
    if not p or not p.state then return con.print('pen_spawn x y z (or with a player on the server)') end
    local dx, dz = pm.forward(p.yaw or 0)
    x, y, z = p.state.x + dx * 1.2, p.state.y + 1.3, p.state.z + dz * 1.2
  end
  local pr, err = pen.spawn(x, y, z, 0)
  con.print(pr and ('pen ' .. pr.id) or ('pen_spawn: ' .. tostring(err)))
end, 'Spawn a 3D pen (at x y z, or in front of the first player)')
