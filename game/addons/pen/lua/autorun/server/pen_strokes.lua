-- 3D pen, server: the strokes (the pens themselves are pen_objects.lua; the wire format is also in README.md).
-- The server owns all strokes and relays them; clients never talk to each other. Live data goes over pen_live, an
-- unreliable channel (lib/rtcchannel.lua: a WebRTC data channel when both ends have selenite, else unreliable net
-- messages). Loss is repaired by acknowledgements: the drawer resends points until the server acks them, the server
-- resends stroke data until each client acks what it has. A drawer that hears nothing about a stroke for 15 s keeps
-- what was acknowledged and stops; one holding a stroke still resends its last acknowledged point every 10 s.
--   pen_live, client -> server
--     1 points: u16 cid, u16 rgb565, u8 width_mm, f32 ox oy oz, u16 start, u8 n, u8 flags (1 = last), n x i16 xyz mm
--     2 ack:    u8 n, n x (u32 stroke id, u16 version)          version = points + (1 if the stroke is finished)
--   pen_live, server -> client
--     1 data:   records until the end: u32 id, u16 owner, u16 rgb565, u8 width_mm, f32 ox oy oz, u16 points,
--               u8 flags (1 = finished), u16 start, u8 n, n x i16 xyz mm
--     2 drawn:  u16 cid, u32 stroke id (0 = refused), u16 points accepted, u8 flags (1 = closed: stop sending)
--   pen_rm (reliable, server -> clients): u16 n, n x u32 stroke ids that are gone
--   pen_cmd (reliable, client -> server): u8 op: 1 erase (f32 x y z), 2 clear my drawings; 3-5 are the pens'
--     (pen_objects.lua)
-- A stroke belongs to whoever drew it, whichever pen they drew it with. Server hooks: PlayerCleanup(target, by)
-- removes the target's drawings (aowl's !cleanup runs it). Admins (p.admin, set by a correct rcon_password:
-- server/admin.lua) erase anyone's strokes. A player who leaves keeps their drawings until their props expire (the
-- OwnerExpired(info) hook, info.id = their old player id), or sv_pen_leave_keep seconds if that hook never comes.
-- New strokes and erasing need a pen in hand (pen.holding); resends of a stroke already started don't.
-- Convars: sv_pen_radius (20 m: strokes farther away from a player aren't sent to them), sv_pen_rate (bytes a second
-- of stroke data per client), sv_pen_maxbytes (all drawings on the server), sv_pen_maxpoints and sv_pen_maxstrokes
-- (per player), sv_pen_leave_keep (seconds a leaver's drawings stay at most).
local buf = require 'lib.buf'
local rtcchannel = require 'lib.rtcchannel'
local pm = require 'shared.pmove'

local pen = _G.pen
local live = rtcchannel.channel('pen_live')
util.AddNetworkString('pen_rm') -- (pen_cmd: pen_objects.lua)

local radiusVar = con.var({ name = 'sv_pen_radius', default = 20, min = 1, max = 1000,
  help = '3D pen: strokes within this many metres of a player are streamed to them' })
local rateVar = con.var({ name = 'sv_pen_rate', default = 40000, min = 2000, max = 1000000,
  help = '3D pen: bytes a second of stroke data per client' })
local maxBytesVar = con.var({ name = 'sv_pen_maxbytes', default = 1000000, min = 10000, max = 100000000,
  help = '3D pen: all drawings on the server; past this the oldest strokes are removed' })
local maxPointsVar = con.var({ name = 'sv_pen_maxpoints', default = 30000, min = 100, max = 1000000,
  help = '3D pen: points per player; past this their new strokes are refused' })
local maxStrokesVar = con.var({ name = 'sv_pen_maxstrokes', default = 2000, min = 10, max = 100000,
  help = '3D pen: strokes per player; past this their new strokes are refused' })
local leaveKeepVar = con.var({ name = 'sv_pen_leave_keep', default = 200, min = 0, max = 86400,
  help = '3D pen: seconds a player\'s drawings stay after they leave, unless the OwnerExpired hook removes them sooner' })

local strokes = {}     -- id -> stroke
local list = {}        -- strokes, oldest first
local nextId = 1
pen.strokes, pen.list = strokes, list
pen.totalBytes = 0
local SYNC_DT = 0.05   -- how often each client's stream is topped up
local RESEND = 0.35    -- seconds before unacknowledged data is sent again
local POINT_RATE = 300 -- points a second a drawer may add (a burst of as many)
local STROKE_COST = 8  -- starting a stroke takes this many points from that budget (its header costs space too)
-- how long the server remembers a drawer's cids (a table, so a test can shorten them)
local T = {
  CID_KEEP = 10,       -- seconds a finished or removed stroke's cid is kept after the drawer last sent it
  STALE = 60,          -- seconds without a message before an unfinished stroke counts as finished (the drawer sends
                       -- a keepalive every 10 s while it holds a stroke still)
  OLD_KEEP = 300,      -- seconds a forgotten cid is still answered "closed" (cids wrap after 65535 strokes, which
                       -- the point budget makes take half an hour at least)
}
pen.timing = T

local W = buf.writer(2048)
local GONE = { removed = true, done = true } -- a drawer's cid whose stroke was removed

local function now() return SV.time or lovr.timer.getTime() end

local function penOf(p)
  local st = p.pen
  if not st then
    -- cids: the drawer's stroke numbers -> stroke (or GONE), cidAt: when each was last heard of; old: forgotten
    -- cids -> { cid, id (0 = removed), at }, oldQ: the same records oldest first (old.head: the first one left);
    -- points, strokes, bytes: what this player's drawings hold
    st = { cids = {}, cidAt = {}, old = {}, oldQ = { head = 1, tail = 0 }, points = 0, strokes = 0, bytes = 0,
      bucket = POINT_RATE, bucketAt = now(), have = {}, sentTo = {}, sentAt = {}, noticeAt = -1e9 }
    p.pen = st
  end
  return st
end

local function isAdmin(p) return p.admin == true end
pen.isAdmin = isAdmin

-- new strokes and erasing need a pen in hand (pen_objects.lua)
local function holdingPen(p) return pen.holding(p) ~= nil end
pen.holdingPen = holdingPen

local function eyeOf(p)
  local s = p.state
  if not s then return nil end
  return s.x, s.y + pm.eye(s), s.z
end

local function notice(p, text)
  local st = penOf(p)
  if now() - st.noticeAt < 3 then return end
  st.noticeAt = now()
  SV.notify(p, text, 'error')
end

-- remove strokes: everyone forgets them (pen_rm, reliable). Returns how many went.
local function removeStrokes(gone)
  local ids = {}
  for _, s in ipairs(gone) do
    if not s.removed and strokes[s.id] then
      s.removed = true
      strokes[s.id] = nil
      pen.totalBytes = pen.totalBytes - s.bytes
      local st = s.owner.pen
      if st then
        st.points, st.strokes, st.bytes = st.points - s.count, st.strokes - 1, st.bytes - s.bytes
        if st.cids[s.cid] == s then -- drop the points; a late resend is still refused for a while
          st.cids[s.cid], st.cidAt[s.cid] = GONE, now()
        end
      end
      ids[#ids + 1] = s.id
    end
  end
  if #ids == 0 then return 0 end
  local keep = {}
  for _, s in ipairs(list) do if not s.removed then keep[#keep + 1] = s end end
  for i = 1, math.max(#list, #keep) do list[i] = keep[i] end
  for _, p in pairs(SV.players) do
    local st = p.pen
    if st then
      for _, id in ipairs(ids) do st.have[id], st.sentTo[id], st.sentAt[id] = nil, nil, nil end
    end
  end
  -- strokes without points were never sent to anyone (their drawer hears of it in the drawn reply)
  local tell = {}
  for _, s in ipairs(gone) do if s.removed and s.count > 0 then tell[#tell + 1] = s.id end end
  for i = 1, #tell, 8000 do
    net.Start('pen_rm')
    local n = math.min(8000, #tell - i + 1)
    net.WriteUInt(n, 16)
    for k = i, i + n - 1 do net.WriteUInt(tell[k], 32) end
    net.Broadcast()
  end
  return #ids
end
pen.remove = removeStrokes

function pen.removeOwnedBy(p)
  local gone = {}
  for _, s in ipairs(list) do if s.owner == p then gone[#gone + 1] = s end end
  return removeStrokes(gone)
end

-- the whole server holds at most sv_pen_maxbytes. Past it the player whose drawings take the most space loses their
-- oldest strokes first (never the one being added to), so one busy drawer can't push everyone else's drawings out.
local function enforceTotal(keepStroke)
  local max = maxBytesVar:int()
  if pen.totalBytes <= max then return end
  local queues, weight = {}, {} -- owner -> their strokes oldest first (q.i: the next to go), owner -> bytes
  for _, s in ipairs(list) do
    if s ~= keepStroke then
      local q = queues[s.owner]
      if not q then
        q = { i = 1 }
        queues[s.owner] = q
        weight[s.owner] = s.owner.pen and s.owner.pen.bytes or 0
      end
      q[#q + 1] = s
    end
  end
  local gone, total = {}, pen.totalBytes
  while total > max do
    local heaviest
    for o, q in pairs(queues) do
      if q[q.i] and (not heaviest or weight[o] > weight[heaviest]) then heaviest = o end
    end
    if not heaviest then break end
    local q = queues[heaviest]
    local s = q[q.i]
    q.i = q.i + 1
    gone[#gone + 1] = s
    total = total - s.bytes
    weight[heaviest] = weight[heaviest] - s.bytes
  end
  local n = removeStrokes(gone)
  if n > 0 then con.printf('pen: drawing space full, removed %d stroke(s) of the biggest drawers', n) end
end
pen.enforceTotal = enforceTotal

local function sendDrawn(p, cid, s, flags)
  W:reset():u8(2):u16(cid):u32(s and s.id or 0):u16(s and s.count or 0):u8(flags)
  live:send(W:tostring(), p)
end

local function grow(s, x, y, z)
  local b = s.bbox
  if x < b[1] then b[1] = x end if y < b[2] then b[2] = y end if z < b[3] then b[3] = z end
  if x > b[4] then b[4] = x end if y > b[5] then b[5] = y end if z > b[6] then b[6] = z end
end

-- a drawer's points (pen_live type 1)
local function onPoints(p, r)
  local cid, color, width = r:u16(), r:u16(), r:u8()
  local ox, oy, oz = r:f32(), r:f32(), r:f32()
  local start, n, flags = r:u16(), r:u8(), r:u8()
  if r:remaining() < n * 6 then return end
  local st = penOf(p)
  -- the rate bucket refills POINT_RATE a second
  local t = now()
  st.bucket = math.min(POINT_RATE, st.bucket + (t - st.bucketAt) * POINT_RATE)
  st.bucketAt = t
  local s = st.cids[cid]
  if s then st.cidAt[cid] = t end -- even from the dead: their stroke stays known while they wait to respawn
  if s and s.removed then sendDrawn(p, cid, s, 1) return end
  local dead = p.state.dead
  if not s then
    -- A cid forgotten a while ago: the drawer missed the closing reply (an outage, a long death), tell it again.
    local o = st.old[cid]
    if o then
      local was = strokes[o.id]
      sendDrawn(p, cid, was and was.owner == p and was or nil, 1)
      return
    end
    -- The live channel may lose or reorder a stroke's first message: wait without a word, the drawer sends it again
    -- from the first point.
    if start ~= 0 or dead then return end
    local ex, ey, ez = eyeOf(p)
    if n == 0 or not holdingPen(p) or ox ~= ox or oy ~= oy or oz ~= oz or not ex
      or (ox - ex) ^ 2 + (oy - ey) ^ 2 + (oz - ez) ^ 2 > pen.REACH * pen.REACH then
      sendDrawn(p, cid, nil, 1)
      return
    end
    if st.points >= maxPointsVar:int() or st.strokes >= maxStrokesVar:int() then
      notice(p, st.points >= maxPointsVar:int()
        and ('Pen: out of ink (%d points). Undo or erase some strokes.'):format(maxPointsVar:int())
        or ('Pen: too many strokes (%d). Undo or erase some.'):format(maxStrokesVar:int()))
      sendDrawn(p, cid, nil, 1)
      return
    end
    if st.bucket < STROKE_COST then return end -- too fast: the drawer sends it again
    st.bucket = st.bucket - STROKE_COST
    s = { id = nextId, owner = p, ownerId = p.id, color = color, width = math.max(1, width), ox = ox, oy = oy, oz = oz,
      pts = {}, count = 0, done = false, version = 0, bbox = { ox, oy, oz, ox, oy, oz }, bytes = pen.bytes(0),
      isPenStroke = true, printName = 'Pen stroke', cid = cid }
    s.undoRemove = function(x) removeStrokes({ x }) end
    nextId = nextId + 1
    strokes[s.id], list[#list + 1] = s, s
    pen.totalBytes = pen.totalBytes + s.bytes
    st.strokes, st.bytes = st.strokes + 1, st.bytes + s.bytes
    st.cids[cid], st.cidAt[cid] = s, t
    -- strokes share the Tool Gun's undo list (Z) with props
    local tg = weapons.byName.toolgun
    if tg and tg.toolOf then
      local tool = tg.toolOf(p)
      tool.undo[#tool.undo + 1] = s
      if #tool.undo > 50 then table.remove(tool.undo, 1) end
    end
  end
  if s.done then sendDrawn(p, cid, s, 1) return end
  local ex, ey, ez = eyeOf(p)
  local reach2 = pen.REACH * pen.REACH
  local maxPts = maxPointsVar:int()
  local closed = false
  for i = 0, n - 1 do
    if dead then break end -- the dead add nothing (the points wait until they respawn), but may finish the stroke
    local qx, qy, qz = r:i16(), r:i16(), r:i16()
    if start + i == s.count then -- only the next point in order (older ones are resends)
      local x, y, z = s.ox + qx * pen.Q, s.oy + qy * pen.Q, s.oz + qz * pen.Q
      if s.count >= pen.MAX_STROKE_POINTS or (x - ex) ^ 2 + (y - ey) ^ 2 + (z - ez) ^ 2 > reach2 then
        closed = true
        break
      end
      if st.points >= maxPts then
        notice(p, ('Pen: out of ink (%d points). Undo or erase some strokes.'):format(maxPts))
        closed = true
        break
      end
      if st.bucket < 1 then break end -- too fast: the client sends these again
      st.bucket = st.bucket - 1
      local k = s.count * 3
      s.pts[k + 1], s.pts[k + 2], s.pts[k + 3] = qx, qy, qz
      s.count = s.count + 1
      st.points = st.points + 1
      grow(s, x, y, z)
    end
  end
  local added = s.count * 6 + pen.HEADER_BYTES - s.bytes
  s.bytes = s.bytes + added
  pen.totalBytes = pen.totalBytes + added
  st.bytes = st.bytes + added
  if closed or (flags % 2 == 1 and start + n == s.count) then s.done = true end
  s.version = s.count + (s.done and 1 or 0)
  st.have[s.id] = s.version -- the drawer has its own points
  if s.done and s.count == 0 then
    removeStrokes({ s })
    sendDrawn(p, cid, nil, 1)
    return
  end
  sendDrawn(p, cid, s, s.done and 1 or 0)
  enforceTotal(s)
end

local function onAck(p, r)
  local st = penOf(p)
  local n = r:u8()
  for _ = 1, n do
    if r:remaining() < 6 then return end
    local id, v = r:u32(), r:u16()
    local s = strokes[id]
    if s then st.have[id] = math.max(st.have[id] or 0, math.min(v, s.version)) end
  end
end

live:receive(function(data, p)
  if not p or not p.state or #data < 1 then return end
  local r = buf.reader(data)
  local kind = r:u8()
  local ok, err = pcall(kind == 1 and onPoints or kind == 2 and onAck or function() end, p, r)
  if not ok and not tostring(err):find('underrun') then print('pen: ' .. tostring(err)) end
end)

---------------------------------------------------------------------------
-- streaming strokes to clients: whatever a client hasn't acknowledged, nearest first, within sv_pen_radius
---------------------------------------------------------------------------
local function bboxDist2(b, x, y, z)
  local dx = x < b[1] and b[1] - x or (x > b[4] and x - b[4] or 0)
  local dy = y < b[2] and b[2] - y or (y > b[5] and y - b[5] or 0)
  local dz = z < b[3] and b[3] - z or (z > b[6] and z - b[6] or 0)
  return dx * dx + dy * dy + dz * dz
end
pen.bboxDist2 = bboxDist2

local function syncPlayer(p, t)
  local st = penOf(p)
  local x, y, z = eyeOf(p)
  if not x then return end
  local r2 = radiusVar:num() ^ 2
  local budget = rateVar:num() * SYNC_DT
  local want = {}
  for _, s in ipairs(list) do
    local have = st.have[s.id] or 0
    if have < s.version and bboxDist2(s.bbox, x, y, z) <= r2 then
      -- what went out less than RESEND ago is in flight: continue after it; older, unacknowledged data goes again
      local base, sent = have, st.sentTo[s.id]
      if sent and sent > have and t - st.sentAt[s.id] < RESEND then base = sent end
      if base < s.version then want[#want + 1] = { s, math.min(base, s.count), bboxDist2(s.bbox, x, y, z) } end
    end
  end
  if #want == 0 then return end
  -- strokes being drawn first (live), then the nearest
  table.sort(want, function(a, b)
    if (a[1].done and 1 or 0) ~= (b[1].done and 1 or 0) then return not a[1].done end
    return a[3] < b[3]
  end)
  W:reset():u8(1)
  local function flush()
    if W.len > 1 then
      live:send(W:tostring(), p)
      budget = budget - W.len
    end
    W:reset():u8(1)
  end
  for _, w in ipairs(want) do
    if budget <= 0 then break end
    local s, from = w[1], w[2]
    repeat
      local n = math.min(pen.MAX_REC_POINTS, s.count - from)
      if W.len + 27 + n * 6 > rtcchannel.MAX_SIZE then flush() end
      if budget <= 0 then break end
      W:u32(s.id):u16(s.ownerId):u16(s.color):u8(s.width):f32(s.ox):f32(s.oy):f32(s.oz)
      W:u16(s.count):u8(s.done and 1 or 0):u16(from):u8(n)
      local pts = s.pts
      for i = from * 3 + 1, (from + n) * 3 do W:i16(pts[i]) end
      from = from + n
      st.sentTo[s.id] = from + ((s.done and from == s.count) and 1 or 0) -- a version, like the acks
      st.sentAt[s.id] = t
    until from >= s.count
  end
  flush()
end

-- once a stroke is finished (or removed) and its drawer has stopped sending it (so it got the closing reply), its
-- cid is forgotten: cids wrap at 65535 and a player's table shouldn't grow forever. For OLD_KEEP seconds more a
-- message about it still gets the closing reply (st.old), in case the drawer missed it. A stroke whose drawer went
-- quiet in the middle counts as finished.
local function sweepCids(t)
  local stale = {}
  for _, p in pairs(SV.players) do
    local st = p.pen
    if st then
      for cid, s in pairs(st.cids) do
        local age = t - (st.cidAt[cid] or 0)
        if s.done or s.removed then
          if age > T.CID_KEEP then
            st.cids[cid], st.cidAt[cid] = nil, nil
            local o = { cid = cid, id = s.id or 0, at = t }
            st.old[cid] = o
            local q = st.oldQ
            q.tail = q.tail + 1
            q[q.tail] = o
          end
        elseif age > T.STALE then
          s.done = true
          s.version = s.count + 1
          st.have[s.id] = s.version -- the drawer has it (else it would be streamed back to it forever)
          if s.count == 0 then stale[#stale + 1] = s end
        end
      end
      local q = st.oldQ
      while q.head <= q.tail and t - q[q.head].at > T.OLD_KEEP do
        local o = q[q.head]
        if st.old[o.cid] == o then st.old[o.cid] = nil end
        q[q.head], q.head = nil, q.head + 1
      end
      if q.head > q.tail then st.oldQ = { head = 1, tail = 0 } end
    end
  end
  if #stale > 0 then removeStrokes(stale) end
end
pen.sweepCids = sweepCids

local acc, sweepAt = 0, 0
hook.Add('Tick', 'pen_strokes', function(dt)
  acc = acc + dt
  if acc < SYNC_DT then return end
  acc = 0
  local t = now()
  if t - sweepAt > 1 then sweepAt = t sweepCids(t) end
  if #list == 0 then return end
  for _, p in pairs(SV.players) do
    if p.ready and not p.bot then syncPlayer(p, t) end
  end
end)

---------------------------------------------------------------------------
-- erase, clear, cleanup, players leaving
---------------------------------------------------------------------------
-- distance from point (x, y, z) to the segment a-b, squared
local function segDist2(x, y, z, ax, ay, az, bx, by, bz)
  local dx, dy, dz = bx - ax, by - ay, bz - az
  local l2 = dx * dx + dy * dy + dz * dz
  local t = l2 > 0 and math.max(0, math.min(1, ((x - ax) * dx + (y - ay) * dy + (z - az) * dz) / l2)) or 0
  local px, py, pz = ax + dx * t - x, ay + dy * t - y, az + dz * t - z
  return px * px + py * py + pz * pz
end

-- the strokes p may erase that pass within radius of (x, y, z)
function pen.touching(p, x, y, z, radius)
  local out = {}
  local admin = isAdmin(p)
  for _, s in ipairs(list) do
    if (s.owner == p or admin) and s.count > 0 then
      local r = radius + s.width * 0.0005
      if bboxDist2(s.bbox, x, y, z) <= r * r then
        local pts, Q, ox, oy, oz = s.pts, pen.Q, s.ox, s.oy, s.oz
        local ax, ay, az = ox + pts[1] * Q, oy + pts[2] * Q, oz + pts[3] * Q
        local hit = (ax - x) ^ 2 + (ay - y) ^ 2 + (az - z) ^ 2 <= r * r
        for i = 2, s.count do
          if hit then break end
          local k = (i - 1) * 3
          local bx, by, bz = ox + pts[k + 1] * Q, oy + pts[k + 2] * Q, oz + pts[k + 3] * Q
          hit = segDist2(x, y, z, ax, ay, az, bx, by, bz) <= r * r
          ax, ay, az = bx, by, bz
        end
        if hit then out[#out + 1] = s end
      end
    end
  end
  return out
end

net.Receive('pen_cmd', function(len, p)
  local op = net.ReadUInt(8)
  if op >= 3 then return pen.objectCmd(p, op) end -- grab, drop, colour: pen_objects.lua
  local st = penOf(p)
  if op == 1 then
    local x, y, z = net.ReadFloat(), net.ReadFloat(), net.ReadFloat()
    local t = now()
    if not holdingPen(p) or not p.state or p.state.dead then return end
    if t - (st.eraseAt or 0) < 0.04 then return end -- at most 25 a second
    st.eraseAt = t
    local ex, ey, ez = eyeOf(p)
    if not ex or x ~= x or y ~= y or z ~= z or (x - ex) ^ 2 + (y - ey) ^ 2 + (z - ez) ^ 2 > pen.REACH * pen.REACH then return end
    local n = removeStrokes(pen.touching(p, x, y, z, pen.ERASE_RADIUS))
    if n > 0 then SV.notify(p, n == 1 and 'Erased a stroke' or ('Erased %d strokes'):format(n), 'cleanup') end
  elseif op == 2 then
    local n = pen.removeOwnedBy(p)
    SV.notify(p, n > 0 and ('Cleared your %d stroke(s)'):format(n) or 'You have no drawings', n > 0 and 'cleanup' or 'error')
  end
end)

-- drawings go with their drawer's props: !cleanup (aowl), and some time after the drawer leaves
hook.Add('PlayerCleanup', 'pen_strokes', function(target) pen.removeOwnedBy(target) end)

-- A player who leaves keeps their drawings for now: they go when the server lets the leaver's props expire (the
-- OwnerExpired hook, info = { id = their old player id, name = their name, player = the old player table }), or
-- after sv_pen_leave_keep seconds if that never comes. Strokes of a player who comes back stay the old player's (not
-- reclaimed). Player ids are reused, so a leaver is matched by info.player (the very player object), or by id and name
-- together when the hook doesn't pass the player.
local leavers = {}     -- { p = the player object, at = when they left }, oldest first (a new player may reuse an id)
pen.leavers = leavers
hook.Add('PlayerDisconnected', 'pen_strokes', function(p)
  local st = p.pen
  if not st or st.strokes == 0 then return end
  -- what they were drawing is finished: nobody sends more of it
  local empty = {}
  for _, s in ipairs(list) do
    if s.owner == p then
      -- the id goes to the next player who joins: they mustn't see these as theirs (the pen menu's count)
      s.ownerId = 0
      if not s.done then
        s.done = true
        s.version = s.count + 1
        if s.count == 0 then empty[#empty + 1] = s end
      end
    end
  end
  if #empty > 0 then removeStrokes(empty) end
  leavers[#leavers + 1] = { p = p, name = p.name, at = now() }
end)

-- remove the drawings of the leaver `info` names (OwnerExpired's: the player object, or else the old id and name;
-- the one who left first, if two match)
local function expire(info)
  if type(info) ~= 'table' then return 0 end
  for i, l in ipairs(leavers) do
    local match
    if info.player then match = l.p == info.player
    else match = l.p.id == info.id and (info.name == nil or l.name == info.name) end
    if match then
      table.remove(leavers, i)
      return pen.removeOwnedBy(l.p)
    end
  end
  return 0
end
pen.expireLeaver = expire

-- the leaver came back in time (addons/propowner matched them): their drawings are theirs again
hook.Add('OwnerRestored', 'pen_strokes', function(info, newP)
  if type(info) ~= 'table' or not info.player or not newP then return end
  for i, l in ipairs(leavers) do
    if l.p == info.player then table.remove(leavers, i) break end
  end
  local old, n = info.player, 0
  local ost, nst = old.pen, penOf(newP)
  for _, s in ipairs(list) do
    if s.owner == old and not s.removed then
      if ost then ost.points, ost.strokes, ost.bytes = ost.points - s.count, ost.strokes - 1, ost.bytes - s.bytes end
      nst.points, nst.strokes, nst.bytes = nst.points + s.count, nst.strokes + 1, nst.bytes + s.bytes
      s.owner, s.ownerId = newP, newP.id
      n = n + 1
    end
  end
  if n > 0 then con.printf('pen: %d stroke(s) are %s\'s again', n, tostring(newP.name)) end
end)

-- addons/propowner keeps a leaver's record (and so waits for them) while they still have drawings
hook.Add('LeaverOwnsMore', 'pen_strokes', function(p)
  for _, s in ipairs(list) do
    if s.owner == p and not s.removed then return true end
  end
end)

hook.Add('OwnerExpired', 'pen_strokes', function(info)
  local n = expire(info)
  if n > 0 then con.printf('pen: removed %d stroke(s) of %s, who left', n, tostring(info.name)) end
end)

local leaveCheckAt = 0
hook.Add('Tick', 'pen_leavers', function()
  local t = now()
  if t - leaveCheckAt < 1 or #leavers == 0 then return end
  leaveCheckAt = t
  -- with addons/propowner the leaver's drawings wait as long as their props (OwnerExpired / OwnerRestored decide)
  if propowner then return end
  while leavers[1] and t - leavers[1].at > leaveKeepVar:num() do
    local l = table.remove(leavers, 1)
    local n = pen.removeOwnedBy(l.p)
    if n > 0 then con.printf('pen: removed %d stroke(s) of %s, who left %d s ago', n, tostring(l.p.name), t - l.at) end
  end
end)

con.cmd('pen_status', function()
  local owners = {}
  for _, s in ipairs(list) do owners[s.owner] = (owners[s.owner] or 0) + 1 end
  con.printf('pen: %d stroke(s), %d of %d bytes', #list, pen.totalBytes, maxBytesVar:int())
  for o, n in pairs(owners) do
    con.printf('  %-20s %d stroke(s), %d point(s), %d bytes', tostring(o.name), n, o.pen and o.pen.points or 0,
      o.pen and o.pen.bytes or 0)
  end
end, 'List the 3D pen drawings on the server')

con.cmd('pen_clearall', function()
  local all = {}
  for i, s in ipairs(list) do all[i] = s end
  local n = removeStrokes(all)
  con.printf('pen: removed %d stroke(s)', n)
end, 'Remove every 3D pen drawing')
