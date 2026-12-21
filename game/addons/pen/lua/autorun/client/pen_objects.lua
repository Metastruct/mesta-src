-- 3D pen, client: the pens in the world (the strokes are pen_strokes.lua; the server is server/pen_objects.lua).
--   Desktop: E on a pen picks it up; it sits in front of you, to the right, like a viewmodel. E again lets go: the pen
--   stays floating where it was. Switching weapons or dying lets go too. `pen_drop` (bind it to a key) lets go.
--   VR: close a hand's grip on a pen (or point the right hand's laser at it and grip) to hold it in that hand, tip
--   forward; open the grip to let go (cl_pen_grip_toggle 1: grip once to hold, grip again to let go).
-- While you hold a pen your weapon is put away: it isn't drawn and doesn't fire (the CreateMove hook drops attack,
-- attack2, reload and use from your usercmds; the server does the same), and in VR the hand holding it has no laser.
-- Everyone draws a held pen in its holder's hand (from their snapshot: the VR hand pose, or in front of a desktop
-- player's eye), its tip in the pen's colour.
-- Convars: cl_pen_grip_toggle (VR).
local cl = require 'client.game'
local input = require 'client.input'
local view = require 'client.view'
local vr = require 'client.vr'
local pm = require 'shared.pmove'
local proto = require 'shared.proto'

local pen = _G.pen
local gripToggle = con.var({ name = 'cl_pen_grip_toggle', default = 0, min = 0, max = 1, flags = { archive = true },
  help = 'VR pens: 1 = grip once to hold a pen and again to let go, 0 = hold the grip to hold it' })

local states = {}   -- prop id -> { holder = player id or 0, hand, color, width, erase }
local c = { states = states }
pen.cl = c
local mine          -- prop id of the pen we hold (as far as we know: we let go before the server says so)
local mineSince     -- { weapon, use = whether E was down } when we got it
local useWas, eatUse = false, false
local gripWas = {}
local setDirty, setAt = false, 0
local session

local HANDS = { [pen.HAND_LEFT] = 'hand/left', [pen.HAND_RIGHT] = 'hand/right' }

---------------------------------------------------------------------------
-- state from the server
---------------------------------------------------------------------------
-- a new connection: forget the old server's pens (it sends its own)
local function checkSession()
  if session == cl.connectedAt then return end
  for k in pairs(states) do states[k] = nil end
  mine, session = nil, cl.connectedAt
end

net.Receive('pen_state', function()
  checkSession()
  local full = net.ReadUInt(8) == 1
  if full then for k in pairs(states) do states[k] = nil end end
  for _ = 1, net.ReadUInt(16) do
    local id, holder, hand = net.ReadUInt(16), net.ReadUInt(16), net.ReadUInt(8)
    local color, width, flags = net.ReadUInt(16), net.ReadUInt(8), net.ReadUInt(8)
    if flags >= 2 then
      states[id] = nil
      local pr = cl.props[id]
      if pr then pr.customDraw, pr.penShaped = nil, nil end
      if mine == id then mine = nil end
    else
      local st = states[id] or {}
      states[id] = st
      local keep = st.holder == cl.myId and holder == cl.myId and mine == id -- our own settings win while we hold it
      st.holder, st.hand = holder, hand
      if not keep then st.color, st.width, st.erase = color, width, flags % 2 == 1 end
      if holder == cl.myId and not st.dropping then
        if mine ~= id then
          mine = id
          mineSince = { weapon = cl.weapon, use = input.down('+use') }
          useWas = input.down('+use')
          for h in pairs(HANDS) do gripWas[h] = c.gripDown(h) end
        end
      elseif mine == id then
        mine = nil
      end
      if holder ~= cl.myId then st.dropping = nil end
    end
  end
end)

---------------------------------------------------------------------------
-- where pens are
---------------------------------------------------------------------------
-- a VR hand's grip pose in the world: x, y, z, q (nil when it isn't tracked)
local function gripPose(hand)
  local x, y, z, qx, qy, qz, qw = vr.worldPose(HANDS[hand] or 'hand/right')
  if not x then return nil end
  return x, y, z, quat.pack(qx, qy, qz, qw)
end

-- my held pen, as I see it
local function myPose(st)
  if vr.enabled and st.hand ~= pen.HAND_DESKTOP then
    local x, y, z, q = gripPose(st.hand)
    if x then return pen.handPose(x, y, z, q) end
  end
  local ex, ey, ez = view.eye()
  return pen.desktopPose(ex, ey, ez, input.yaw, input.pitch)
end

-- another player's held pen, from their interpolated snapshot
local function theirPose(p, st)
  local x, y, z, yaw, pitch, snap = cl.playerState(p)
  if not x then return nil end
  if snap and snap.pose and st.hand ~= pen.HAND_DESKTOP then
    return pen.handPose(pen.poseHand(snap.pose, st.hand, x, y, z))
  end
  return pen.desktopPose(x, y + pm.eye({ ducked = p.ducked }), z, yaw, pitch)
end

-- where pen prop pr is drawn this frame (x, y, z, q), or nil
function c.pose(pr)
  local st = states[pr.id]
  if not st then return nil end
  if mine == pr.id then return myPose(st) end
  if st.holder ~= 0 then
    local p = cl.players[st.holder]
    if p and not p.dead then
      local x, y, z, q = theirPose(p, st)
      if x then return x, y, z, q end
    end
  end
  -- just let go: where we drew it, until the snapshots have it there too
  local d = st.dropPose
  if d and lovr.timer.getTime() < d.till then return d[1], d[2], d[3], d.q end
  st.dropPose = nil
  local x, y, z, q = cl.propPose(pr)
  return x, y, z, q
end

function c.mine() if mine then return mine, states[mine] end end

-- my pen's tip and the pen's pose
function c.tip()
  local st = mine and states[mine]
  if not st then return nil end
  local x, y, z, q = myPose(st)
  local tx, ty, tz = pen.tipOf(x, y, z, q)
  return tx, ty, tz, x, y, z, q
end

-- is this hand's grip closed? (VR; the right grip is the +use button, the left one isn't bound to anything)
function c.gripDown(hand)
  if hand == pen.HAND_RIGHT then return input.down('+use') end
  if not vr.enabled then return false end
  return lovr.headset.isDown('hand/left', 'grip') == true
end

---------------------------------------------------------------------------
-- grabbing, letting go, settings
---------------------------------------------------------------------------
function c.drop()
  local st = mine and states[mine]
  if not st then return end
  local x, y, z, q = myPose(st)
  local qx, qy, qz, qw = q:unpack()
  net.Start('pen_cmd')
  net.WriteUInt(4, 8)
  net.WriteUInt(mine, 16)
  net.WriteFloat(x) net.WriteFloat(y) net.WriteFloat(z)
  net.WriteFloat(qx) net.WriteFloat(qy) net.WriteFloat(qz) net.WriteFloat(qw)
  net.SendToServer()
  st.dropping = true
  st.dropPose = { x, y, z, q = quat.pack(qx, qy, qz, qw), till = lovr.timer.getTime() + 0.6 }
  if setDirty then c.flushSet() end
  mine = nil
  require('client.notify').click()
end
con.cmd('pen_drop', function() c.drop() end, 'Let go of the pen you hold (it stays floating there)')

local function grab(id, hand)
  net.Start('pen_cmd')
  net.WriteUInt(3, 8)
  net.WriteUInt(id, 16)
  net.WriteUInt(hand, 8)
  net.SendToServer()
end

-- the pen's colour (rgb565), width (mm) and erasing: ours at once, everyone's soon (ten times a second at most)
function c.set(color, width, erase)
  local st = mine and states[mine]
  if not st then return end
  if color then st.color = color end
  if width then st.width = width end
  if erase ~= nil then st.erase = erase end
  setDirty = true
end

function c.flushSet()
  local st = mine and states[mine]
  setDirty = false
  if not st then return end
  setAt = lovr.timer.getTime()
  net.Start('pen_cmd')
  net.WriteUInt(5, 8)
  net.WriteUInt(st.color, 16)
  net.WriteUInt(math.max(1, math.min(255, st.width)), 8)
  net.WriteUInt(st.erase and 1 or 0, 8)
  net.SendToServer()
end

-- a free pen within reach of a VR hand (the nearest), or nil
local function penNear(hand)
  local hx, hy, hz = gripPose(hand)
  if not hx then return nil end
  local best, bestD = nil, pen.GRAB_RADIUS * pen.GRAB_RADIUS
  for id, st in pairs(states) do
    local pr = cl.props[id]
    if st.holder == 0 and pr then
      local x, y, z = c.pose(pr)
      if x then
        local d = (x - hx) ^ 2 + (y - hy) ^ 2 + (z - hz) ^ 2
        if d < bestD then best, bestD = id, d end
      end
    end
  end
  return best
end

-- does something else take the E key this frame? (client/game.lua's CreateMove reads the same table)
local function useBlocked()
  for _, b in pairs(cl.useBlockers) do if b then return true end end
  return false
end

hook.Add('Think', 'pen_objects', function()
  checkSession()

  if not cl.myId then return end
  -- the props that are pens: the pen's collider, and we draw them (DrawProp)
  for id in pairs(states) do
    local pr = cl.props[id]
    if pr and not pr.penShaped then
      pr.penShaped, pr.customDraw = true, true
      local s = pr.collider and not pr.collider:isDestroyed() and pr.collider:getShape()
      if s and s.setDimensions then s:setDimensions(pen.BOX[1], pen.BOX[2], pen.BOX[3]) end
    end
  end

  local use = input.down('+use')
  if mine then
    local st = states[mine]
    local drop = false
    if cl.dead or (mineSince and cl.weapon ~= mineSince.weapon) then
      drop = true
    elseif st.hand == pen.HAND_DESKTOP or not vr.enabled then
      -- E again, unless a world-UI panel or an addon's widget under the crosshair takes this E (cl.useBlockers: the
      -- pen menu, the weather station): that press clicks the panel and the pen stays in hand
      if use and not useWas and not useBlocked() then drop, eatUse = true, true end
    else
      local g = c.gripDown(st.hand)
      if gripToggle:bool() then
        -- the right grip is +use: a press that clicks a panel (the other hand's laser on it) doesn't let go
        drop = g and not gripWas[st.hand] and not (st.hand == pen.HAND_RIGHT and useBlocked())
      else
        drop = not g
      end
    end
    if drop then c.drop() end
  elseif vr.enabled and not cl.dead then
    for hand in pairs(HANDS) do
      local g = c.gripDown(hand)
      if g and not gripWas[hand] then
        local id = penNear(hand)
        if id then grab(id, hand) end
      end
    end
  end
  for hand in pairs(HANDS) do gripWas[hand] = c.gripDown(hand) end
  if not use then eatUse = false end
  useWas = use
  if setDirty and lovr.timer.getTime() - setAt >= 0.1 then c.flushSet() end
end)

-- no shooting, reloading or using while a pen is in hand; E that let go of a pen doesn't pick something up; in VR the
-- right grip on a pen grabs the pen, not what the laser points at
hook.Add('CreateMove', 'pen_objects', function(cmd)
  if mine then
    cmd.buttons = bit.band(cmd.buttons, bit.bnot(proto.IN_ATTACK + proto.IN_ATTACK2 + proto.IN_RELOAD + proto.IN_USE))
  elseif eatUse or (vr.enabled and penNear(pen.HAND_RIGHT)) then
    cmd.buttons = bit.band(cmd.buttons, bit.bnot(proto.IN_USE))
  end
end)

-- a player holding a pen has put their weapon away
hook.Add('PreDrawWeapon', 'pen_objects', function(pid)
  for _, st in pairs(states) do if st.holder == pid and pid ~= 0 then return true end end
end)

-- the hand holding a pen points no laser
hook.Add('PreDrawLaser', 'pen_objects', function(device)
  local st = mine and states[mine]
  if st and HANDS[st.hand] == device then return true end
end)

hook.Add('UseHint', 'pen_objects', function(pr)
  local st = states[pr.id]
  if not st then return end
  if st.holder ~= 0 then
    if st.holder == cl.myId then return '' end
    local p = cl.players[st.holder]
    return p and (p.name .. ' holds this pen') or ''
  end
  return 'E pick up the pen'
end)

---------------------------------------------------------------------------
-- drawing a pen: a white marker, its cap, band and nib in its colour (its long axis is Z, the nib toward -Z)
---------------------------------------------------------------------------
local function cyl(pass, m, z, r, len) pass:cylinder(mat4(m):translate(0, 0, z):scale(r, r, len)) end

function pen.drawModel(pass, m, r, g, b, erase)
  pass:setColor(0.93, 0.93, 0.9)
  cyl(pass, m, 0.015, 0.0105, 0.115)                         -- body
  pass:setColor(r, g, b)
  cyl(pass, m, 0.081, 0.0118, 0.022)                         -- cap
  cyl(pass, m, -0.03, 0.0112, 0.014)                         -- band
  pass:setColor(0.22, 0.22, 0.24)
  pass:cone(mat4(m):translate(0, 0, -0.0425):scale(0.0095, 0.0095, 0.03)) -- nose
  if erase then pass:setColor(1, 0.62, 0.66) else pass:setColor(r, g, b) end
  pass:cone(mat4(m):translate(0, 0, -0.066):scale(0.0042, 0.0042, 0.016)) -- nib
end

hook.Add('DrawProp', 'pen_objects', function(pass, pr, x, y, z, q)
  local st = states[pr.id]
  if not st then return end
  local px, py, pz, pq = c.pose(pr)
  if not px then px, py, pz, pq = x, y, z, q end
  local r, g, b = pen.from565(st.color or pen.COLOR)
  pen.drawModel(pass, mat4(px, py, pz, pq), r, g, b, st.erase)
  return true
end)

-- the spawn list's thumbnail (addons/toolgun draws e.thumb when an entry has one)
pen.entry.thumb = function(pass)
  local r, g, b = pen.from565(pen.COLOR)
  -- across the thumbnail camera's view (it looks from +X+Y+Z), nib down to the left, and larger than life
  pen.drawModel(pass, mat4():rotate(-1.07, 0, 1, 0):rotate(-0.7, 1, 0, 0):scale(1.6), r, g, b)
end
