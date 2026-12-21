-- Prop owners: who spawned each prop, for the clients, and the small owner tag the Physics Gun and the Tool Gun show
-- beside themselves (a diegetic HUD: in the world next to the gun model, facing the camera, on the desktop viewmodel
-- and on the gun in the VR hand) while they aim at a prop: "owner", then "<name> #<player id>", "<name> (left)" for a
-- player who left, or "world" for the map's props. The tag turns red when addons/propprotect keeps you off the prop.
--
-- A player who leaves keeps their props for a while (the idea of GMod's prop_owner_autoremove): they stay (frozen,
-- owner "<name> (left)") for sv_prop_autoremove seconds (180; an admin's sv_prop_autoremove_admin, 480). The same
-- player joining again in that time gets them back, unfrozen: propowner.sameOwner decides who is the same player
-- (name and IP address for now; a real login replaces that one function later). When the time is up the props are
-- removed and the server runs hook OwnerExpired({ id = old player id, name =, player = old player table }) (addons
-- that own things for a player, like the 3D pen's drawings, remove theirs then). A player who comes back in time
-- fires OwnerRestored({ id =, name =, player = old table }, newPlayer) instead. Only a player who was ready (in the
-- game) and still owns a prop waits; anyone else's things go at once (OwnerExpired). At most MAX_LEFT (256) records
-- wait, MAX_LEFT_PER_IP (16) from one address: past that the oldest one expires early. Back before the old connection
-- timed out: the new one gets the props its sbox_maxprops has room for, the rest wait under the old one's record.
--   sv_prop_autoremove 180         seconds a player's props wait for them (0: removed when they leave, as before)
--   sv_prop_autoremove_admin 480   the same for admins (p.admin: a correct rcon_password)
--   sv_prop_autoremove_freeze 1    freeze a left player's props while they wait (unfrozen when the owner is back)
--   cleanup_disconnected [name]    (server console / rcon) remove the left players' props now (all, or that one)
--   list_disconnected              (server console / rcon) who left, how many props wait, seconds left
--   !cleanup <name>                (aowl, admins) also finds a player who left; !gc / !cleandisconnected [name]
--                                  removes every left player's things (or that one's) now
--
-- Weapons use the tag from their Draw (view.lua passes viewmodel = true for your own first-person / VR-hand gun):
--   Draw = function(pass, m, pid, viewmodel)
--     ... draw the model ...
--     if viewmodel and propowner then propowner.drawHud(pass, m, RANGE, r, g, b, how, mode) end
--   end
--   how, mode: what the gun would do ('physgun'; 'tool' and the tool's mode), for propprotect's red tint.
-- Client: propowner.ownerOf(prop or prop id) -> owner key: a player id, a key >= propowner.LEFT for a player who
--         left (propowner.leftName(key)), or nil for the world's props;
--         propowner.aimed(range) -> the prop your aim ray (or your physics-gun grab) is on within range, and how far
--         it is from the aim's origin (one raycast a frame, cached). The tag hides while a menu panel (worldui) is
--         hovered closer than the prop.
-- Server: prop.owner is the player table (after they leave: their old table, p:IsValid() false, p.leftKey set);
--         propowner.keyOf(owner) -> the key clients know it by; propowner.left: the records of players who left
--         ({ player, name, ip, id, key, admin, leftAt }); propowner.expire(record) removes one's things now.
--         Hooks used: PropCreated, PropRemoved, PlayerInitialSpawn, PlayerDisconnected (sets p.keepProps, which
--         server/main.lua honours), PlayerCleanup, FindLeftPlayer (aowl's !cleanup <name of someone who left>).
--
-- Net: propowner (server -> clients) u8 full (1: the whole list, replacing what the client knows: sent to a joiner),
--      u16 count, then u16 prop id + u16 owner key (0 = none / removed) x count. Spawns, removals and owner changes
--      (a player left or came back) are batched per server tick.
--      propowner_left (server -> clients) u8 count, then u16 key + string name ('' = forget the key) x count: the
--      names of players who left and whose props wait. Sent to a joiner before the full list.
--      propowner_req (client -> server, empty): sent when the client code loads while connected (the addon arrived
--      by download after the joiner's full list went unheard); answered with the full list, at most every 5 s.
local propowner = {}
_G.propowner = propowner

propowner.LEFT = 0x8000 -- owner keys from here up stand for players who left

-- Is player a the same person as b (a player, or the old table / record of one who left)? By name and IP address
-- until there is a login (QR / Steam): replace this one function then. Bots are never anyone else.
function propowner.sameOwner(a, b)
  if type(a) ~= 'table' or type(b) ~= 'table' or a.bot or b.bot then return false end
  return a.name ~= nil and a.name == b.name and a.ip ~= nil and a.ip == b.ip
end

-- the record (of players who left) that player p takes back: the newest one that is the same player, and its index
function propowner.matchLeft(p, records)
  local best, bestI
  for i, rec in ipairs(records) do
    if propowner.sameOwner(p, rec) and (not best or rec.leftAt > best.leftAt) then best, bestI = rec, i end
  end
  return best, bestI
end

-- the network key of a prop owner: their player id, or the key given to them when they left (ids are reused)
function propowner.keyOf(owner)
  if type(owner) ~= 'table' then return 0 end
  return owner.leftKey or owner.id or 0
end

if SERVER then
  util.AddNetworkString('propowner')
  util.AddNetworkString('propowner_left')

  local autoremove = con.var({ name = 'sv_prop_autoremove', default = 180,
    help = "Seconds a player's props wait for them after they leave (0: removed at once)" })
  local autoremoveAdmin = con.var({ name = 'sv_prop_autoremove_admin', default = 480,
    help = "Seconds an admin's props wait for them after they leave" })
  local freezeLeft = con.var({ name = 'sv_prop_autoremove_freeze', default = 1,
    help = "Freeze a left player's props while they wait (unfrozen when the owner comes back)" })

  local left = {} -- records of players who left and whose things wait, oldest first
  propowner.left = left
  local nextKey = 0

  local queue = {} -- { prop id, owner key } in spawn / removal / change order, flushed each tick

  local function send(list, full, to)
    -- 4 bytes a prop: chunks stay far below a message's 64 KB
    local CHUNK = 4000
    local i = 1
    repeat
      local n = math.min(CHUNK, #list - i + 1)
      net.Start('propowner')
      net.WriteUInt(full and i == 1 and 1 or 0, 8)
      net.WriteUInt(n, 16)
      for k = i, i + n - 1 do
        net.WriteUInt(list[k][1], 16)
        net.WriteUInt(list[k][2], 16)
      end
      if to then net.Send(to) else net.Broadcast() end
      i = i + n
    until i > #list
  end

  -- names of left players: list of { key, name } ('' forgets the key)
  local function sendLeft(list, to)
    for i = 1, #list, 200 do
      local n = math.min(200, #list - i + 1)
      net.Start('propowner_left')
      net.WriteUInt(n, 8)
      for k = i, i + n - 1 do
        net.WriteUInt(list[k][1], 16)
        net.WriteString(list[k][2])
      end
      if to then net.Send(to) else net.Broadcast() end
    end
  end

  hook.Add('PropCreated', 'propowner', function(pr)
    if pr.owner then queue[#queue + 1] = { pr.id, propowner.keyOf(pr.owner) } end
  end)

  -- a removed prop's id may come back (ids wrap at 65535) as a map prop: forget its owner
  hook.Add('PropRemoved', 'propowner', function(pr)
    if pr.owner then queue[#queue + 1] = { pr.id, 0 } end
  end)

  local function sendAll(p)
    local names, list = {}, {}
    for _, rec in ipairs(left) do names[#names + 1] = { rec.key, rec.name } end
    if #names > 0 then sendLeft(names, p) end
    for _, pr in ipairs(SV.props) do
      if pr.owner then list[#list + 1] = { pr.id, propowner.keyOf(pr.owner) } end
    end
    send(list, true, p)
  end

  local function now() return lovr.timer.getTime() end
  local function log(fmt, ...) con.printf('[propowner] ' .. fmt, ...) end

  function propowner.graceOf(rec)
    return math.max(0, (rec.admin and autoremoveAdmin or autoremove):num())
  end

  local function info(old) return { id = old.id, name = old.name, player = old } end

  -- old (a player who left) -> p (the same player, back): props (at most `room` of them: the rest stay old's),
  -- their protection settings, the tool gun's undo list
  local function giveBack(old, p, room)
    local n = 0
    for _, pr in ipairs(SV.props) do
      if pr.owner == old and (not room or n < room) then
        pr.owner = p
        n = n + 1
        queue[#queue + 1] = { pr.id, p.id }
        if pr.leftFrozen then
          pr.leftFrozen = nil
          if pr.frozen and not pr.heldBy then SV.grab.freeze(pr, false) end
        end
      end
    end
    if old.pp and not p.pp then p.pp = old.pp end
    if old.tool and not p.tool then
      p.tool = old.tool
    elseif old.tool and old.tool.undo and p.tool.undo then
      -- p has used the tool gun already (back before the old connection timed out): old's undo entries go first
      -- (they are older), without the props that stayed old's (pen strokes come along), at most 50 in all
      local undo = {}
      for _, pr in ipairs(old.tool.undo) do
        if not pr.removed and (pr.isPenStroke or pr.owner ~= old) then undo[#undo + 1] = pr end
      end
      for _, pr in ipairs(p.tool.undo) do undo[#undo + 1] = pr end
      while #undo > 50 do table.remove(undo, 1) end
      p.tool.undo = undo
    end
    hook.Run('OwnerRestored', info(old), p)
    return n
  end

  local function drop(rec)
    for i, r in ipairs(left) do if r == rec then table.remove(left, i) break end end
    sendLeft({ { rec.key, '' } })
  end

  -- remove a left player's things now (their grace is over, or an admin cleaned them up)
  function propowner.expire(rec, by)
    drop(rec)
    local n = 0
    for i = #SV.props, 1, -1 do
      local pr = SV.props[i]
      if pr and pr.owner == rec.player then SV.removeProp(pr) n = n + 1 end
    end
    log('%s (left %d s ago): removed %d prop(s)%s', rec.name, math.floor(now() - rec.leftAt), n,
      by and (' (cleaned up by ' .. tostring(by.name or by) .. ')') or '')
    -- (a record of props past the limit of a player who is back already: OwnerRestored ran for them)
    if not rec.handedOver then hook.Run('OwnerExpired', info(rec.player)) end
    return n
  end

  -- at most this many left players' things wait (the oldest go first past it), and this many from one address, so
  -- connecting and leaving over and over can't pile up records (each is sent to every client and checked by
  -- addons/propprotect twice a second); MAX_LEFT is far below the 0x7fff keys, so newKey always finds a free one
  local MAX_LEFT, MAX_LEFT_PER_IP = 256, 16
  propowner.MAX_LEFT, propowner.MAX_LEFT_PER_IP = MAX_LEFT, MAX_LEFT_PER_IP

  local function newKey()
    local used = {}
    for _, rec in ipairs(left) do used[rec.key] = true end
    repeat nextKey = nextKey % 0x7fff + 1 until not used[propowner.LEFT + nextKey]
    return propowner.LEFT + nextKey
  end

  -- room for one more record: past a limit, the oldest one (from the same address, or of all) goes now
  local function makeRoom(ip)
    local fromIp, oldest = 0, nil
    for _, rec in ipairs(left) do
      if ip ~= nil and rec.ip == ip then
        fromIp = fromIp + 1
        oldest = oldest or rec
      end
    end
    if fromIp >= MAX_LEFT_PER_IP then
      log('%d players who left from one address wait already: %s goes now', fromIp, oldest.name)
      propowner.expire(oldest)
    end
    while #left >= MAX_LEFT do
      log('%d players who left wait already: %s goes now', #left, left[1].name)
      propowner.expire(left[1])
    end
  end

  hook.Add('PlayerDisconnected', 'propowner', function(p)
    if p.bot then hook.Run('OwnerExpired', info(p)) return end -- a bot never comes back: its props go now
    -- never got in (no hello): nothing of theirs waits
    if not p.ready then hook.Run('OwnerExpired', info(p)) return end
    -- reconnected before the old connection timed out: the same player is here already. They get the props their
    -- sbox_maxprops has room for; any more wait as a left player's would (and go when that time is up)
    local handedOver = false
    for _, o in pairs(SV.players) do
      if o ~= p and o.ready and propowner.sameOwner(o, p) then
        local max = con.get('sbox_maxprops')
        local room = max and math.max(0, max:int() - SV.propCount(o)) or nil
        local n = giveBack(p, o, room)
        local rest = SV.propCount(p)
        log('%s left, but is back already (%s): %d prop(s) handed over%s', p.name, tostring(o.id), n,
          rest > 0 and (', %d past their sbox_maxprops wait'):format(rest) or '')
        if rest == 0 then p.keepProps = true return end
        handedOver = true
        break
      end
    end
    -- nothing left to wait for them: no record (props are what a record keeps)
    -- (other addons can keep the record for what else the player owns: the pen's drawings, hook LeaverOwnsMore)
    if SV.propCount(p) == 0 and not hook.Run('LeaverOwnsMore', p) then hook.Run('OwnerExpired', info(p)) return end
    local rec = { player = p, name = p.name, ip = p.ip, id = p.id, admin = p.admin == true, leftAt = now(),
      handedOver = handedOver or nil }
    if propowner.graceOf(rec) <= 0 then -- server/main.lua removes them
      if not handedOver then hook.Run('OwnerExpired', info(p)) end
      return
    end
    makeRoom(rec.ip)
    rec.key = newKey()
    p.leftKey = rec.key
    p.keepProps = true
    left[#left + 1] = rec
    sendLeft({ { rec.key, rec.name } })
    local n, frozen = 0, 0
    local freeze = freezeLeft:bool()
    for _, pr in ipairs(SV.props) do
      if pr.owner == p then
        n = n + 1
        queue[#queue + 1] = { pr.id, rec.key }
        -- nothing they built keeps moving while nobody looks after it (text screens that follow a prop stay so)
        if freeze and not pr.frozen and not pr.ghost and not pr.parent then
          SV.grab.freeze(pr, true)
          pr.leftFrozen = true
          frozen = frozen + 1
        end
      end
    end
    log('%s left: %d prop(s) (%d frozen) wait %d s for them', p.name, n, frozen, propowner.graceOf(rec))
  end)

  hook.Add('PlayerInitialSpawn', 'propowner', function(p)
    if p.bot then return end
    local rec = propowner.matchLeft(p, left)
    if rec then
      drop(rec)
      local n = giveBack(rec.player, p)
      log('%s is back after %d s: %d prop(s) are theirs again', p.name, math.floor(now() - rec.leftAt), n)
      if n > 0 then SV.notify(p, ('Welcome back: your %d prop(s) are yours again'):format(n), 'hint') end
    end
    sendAll(p)
  end)

  -- grace over: remove the props (checked once a second)
  local nextCheck = 0
  hook.Add('Tick', 'propowner', function()
    if #queue > 0 then
      local list = queue
      queue = {}
      send(list, false)
    end
    local t = now()
    if t < nextCheck then return end
    nextCheck = t + 1
    for i = #left, 1, -1 do
      local rec = left[i]
      if rec and t - rec.leftAt >= propowner.graceOf(rec) then propowner.expire(rec) end
    end
  end)

  -- a left player by name: exact, then case-insensitive, then the start of a name, then anywhere in it (newest first)
  function propowner.findLeft(q)
    q = tostring(q or ''):match('^%s*(.-)%s*$')
    if q == '' then return nil end
    local l = q:lower()
    local tests = {
      function(n) return n == q end,
      function(n) return n:lower() == l end,
      function(n) return n:lower():sub(1, #l) == l end,
      function(n) return n:lower():find(l, 1, true) ~= nil end,
    }
    for _, test in ipairs(tests) do
      for i = #left, 1, -1 do if test(left[i].name) then return left[i] end end
    end
  end

  hook.Add('FindLeftPlayer', 'propowner', function(q)
    local rec = propowner.findLeft(q)
    return rec and rec.player
  end)

  -- aowl's !cleanup of a left player: what it didn't remove goes too, and OwnerExpired runs now
  hook.Add('PlayerCleanup', 'propowner', function(target, by)
    for _, rec in ipairs(left) do
      if rec.player == target then propowner.expire(rec, by) return end
    end
  end)

  -- remove every left player's things (or the one q names) now; returns a line saying what happened
  local function cleanupLeft(q, by)
    if q and q ~= '' then
      local rec = propowner.findLeft(q)
      if not rec then return 'Nobody who left matches "' .. q .. '"' end
      return ('Cleaned up %s (left): %d prop(s)'):format(rec.name, propowner.expire(rec, by))
    end
    local people, props = 0, 0
    for i = #left, 1, -1 do
      if left[i] then people, props = people + 1, props + propowner.expire(left[i], by) end
    end
    return ('Cleaned up %d player(s) who left: %d prop(s)'):format(people, props)
  end

  con.cmd('cleanup_disconnected', function(args, str)
    con.print(cleanupLeft(str or table.concat(args or {}, ' '), 'console'))
  end, "Remove the props of players who left right away (all of them, or the one named)")

  con.cmd('list_disconnected', function()
    if #left == 0 then return con.print('Nobody who left has props waiting') end
    local t = now()
    for _, rec in ipairs(left) do
      local n = 0
      for _, pr in ipairs(SV.props) do if pr.owner == rec.player then n = n + 1 end end
      con.printf('%-24s %3d prop(s)  %4d s left%s', rec.name, n,
        math.max(0, math.floor(propowner.graceOf(rec) - (t - rec.leftAt))), rec.admin and '  (admin)' or '')
    end
  end, 'Players who left and whose props wait for them')

  timer.Simple(0, function()
    if not aowl then return end
    aowl.AddCommand({ 'cleandisconnected', 'gc', 'cleanupdisconnected' }, function(p, q)
      if not p.admin then return false, 'Only admins can clean up what players who left built' end
      SV.chatAll(0, p.name .. ': ' .. cleanupLeft(q, p))
    end, 'cleandisconnected [name]: remove the props of players who left now (admins)')
  end)

  -- a client whose propowner code arrived by download (client/addondl.lua) missed the list sent at its spawn
  util.AddNetworkString('propowner_req')
  local lastReq = setmetatable({}, { __mode = 'k' }) -- player -> time of its last answered request
  net.Receive('propowner_req', function(_, p)
    if type(p) ~= 'table' or not p.ready or p.bot then return end
    local t = now()
    if lastReq[p] and t - lastReq[p] < 5 then return end
    lastReq[p] = t
    sendAll(p)
  end)
  return
end

if not CLIENT then return end

local cl = require 'client.game'
local input = require 'client.input'
local view = require 'client.view'
local worldtext = require 'client.worldtext'
local util = require 'shared.util'

local owners = {} -- prop id -> owner key
propowner.owners = owners
local leftNames = {} -- owner key (>= propowner.LEFT) -> the name of the player who left

net.Receive('propowner', function()
  if net.ReadUInt(8) == 1 then
    for k in pairs(owners) do owners[k] = nil end
  end
  for _ = 1, net.ReadUInt(16) do
    local id, owner = net.ReadUInt(16), net.ReadUInt(16)
    owners[id] = owner ~= 0 and owner or nil
  end
end)

net.Receive('propowner_left', function()
  for _ = 1, net.ReadUInt(8) do
    local key, name = net.ReadUInt(16), net.ReadString()
    leftNames[key] = name ~= '' and name or nil
  end
end)

function propowner.leftName(key) return leftNames[key] end

-- loaded while already in a game (downloaded at runtime, client/addondl.lua): the full list sent when we joined
-- came before this receiver existed, so ask for it again. Servers without propowner_req don't know the name.
if cl.state == 'connected' and net.ids['propowner_req'] then
  pcall(function() net.Start('propowner_req') net.SendToServer() end)
end

function propowner.ownerOf(pr)
  local id = type(pr) == 'table' and pr.id or pr
  return id and owners[id]
end

-- the prop under your aim (from the eye, or the right hand in VR), or the one your physics gun holds, and its
-- distance from the aim's origin. Cached for the frame (a counter bumped once per lovr.update): the gun's tag, the
-- VR laser and every view the frame draws (headset eyes, mirrors) share one raycast.
local frame, cacheFrame, cacheRange, cacheProp, cacheDist = 0, nil, nil, nil, nil
hook.Add('Think', 'propowner', function() frame = frame + 1 end)
function propowner.aimed(range)
  if cacheFrame == frame and cacheRange == range then return cacheProp, cacheDist end
  cacheFrame, cacheRange, cacheProp, cacheDist = frame, range, nil, nil
  local x, y, z = view.aimOrigin()
  local h = cl.held
  if h and h.mode == 'physgun' and cl.props[h.id] then
    local pr = cl.props[h.id]
    cacheProp = pr
    if pr.rx then cacheDist = math.sqrt((pr.rx - x) ^ 2 + (pr.ry - y) ^ 2 + (pr.rz - z) ^ 2) end
    return cacheProp, cacheDist
  end
  if not cl.world then return nil end
  local dx, dy, dz = util.viewDir(input.yaw, input.pitch)
  local ok, c, _, hx, hy, hz = pcall(cl.world.raycast, cl.world, x, y, z, x + dx * range, y + dy * range,
    z + dz * range, 'world prop ghost held')
  if ok and c then
    local pr = c:getUserData()
    if type(pr) == 'table' and pr.id and cl.props[pr.id] == pr then
      cacheProp, cacheDist = pr, math.sqrt((hx - x) ^ 2 + (hy - y) ^ 2 + (hz - z) ^ 2)
    end
  end
  return cacheProp, cacheDist
end

-- what the tag says
local function label(pr)
  local owner = owners[pr.id]
  if not owner then return 'world' end
  if owner >= propowner.LEFT then return (leftNames[owner] or '?') .. ' (left)' end
  local p = cl.players[owner]
  local name = p and p.name or '?'
  if owner == cl.myId then name = name .. ' (you)' end
  return name .. '  #' .. owner
end

local LINE = 0.016    -- meters: the name line's height (about 2 degrees at arm's length)
local CAPTION = 0.009 -- the small "owner" above it
local PAD = 0.006

local function quad(pass, e, m, x, y, h)
  local w = h * e.w / e.h
  pass:setMaterial(e.tex)
  pass:plane(mat4(m):translate(x + w / 2, y, 0.0004):scale(w, h, 1))
  pass:setMaterial()
  return w
end

-- the owner tag above the gun drawn at m (the gun's matrix, -Z forward), facing this pass's camera.
-- r, g, b: the gun's accent color. Hidden unless you aim at a prop within range, and while the pointer is on a menu
-- panel in front of it. how, mode: what the gun would do to it ('physgun'; 'tool' and the tool): when
-- addons/propprotect says you may not, the tag is red and says so.
local shown, fade, lastDrawn = nil, 0, 0
function propowner.drawHud(pass, m, range, r, g, b, how, mode)
  if cl.dead then return end
  local pr, dist = propowner.aimed(range)
  if not pr then return end
  local panel = view.worldui and view.worldui.hoverDistance
  if panel and (not dist or panel < dist) then return end
  local text = label(pr)
  local blocked = how and propprotect and propprotect.canTouch and propprotect.canTouch(pr, how, mode) == false
  if blocked then r, g, b = 1, 0.32, 0.28 end
  local name = worldtext.textTexture(text, 64)
  local cap = worldtext.textTexture(blocked and 'owner - protected' or 'owner', 48)
  if not name or not cap then return end
  -- a short fade in each time the tag appears or changes
  local now = lovr.timer.getTime()
  if shown ~= text or now - lastDrawn > 0.2 then shown, fade = text, now end
  lastDrawn = now
  local a = math.min(1, (now - fade) / 0.12 + 0.3)

  -- above the gun and to its left (toward the middle of the screen on the desktop), turned to the camera; its
  -- right edge ends over the gun
  local _, _, _, angle, rx, ry, rz = pass:getViewPose(1)
  -- a third bigger in VR: the hand is a little farther from the eye than the viewmodel, and headsets blur small text
  local k = view.vr and view.vr.enabled and 1.3 or 1
  local line, caption, pad = LINE * k, CAPTION * k, PAD * k
  local nameW = math.max(line * name.w / name.h, caption * cap.w / cap.h) -- "owner - protected" can be the longer
  local w, h = nameW + pad * 2, line + caption + pad * 2.5
  local ax, ay, az = mat4(m):translate(-0.02, 0.075, -0.06):getPosition()
  local tag = mat4(ax, ay, az):rotate(angle, rx, ry, rz):translate(-w, 0, 0)
  local cx, cy, cz = mat4(tag):translate(w * 0.8, 0, 0):getPosition()
  local gx, gy, gz = mat4(m):translate(0, 0.035, -0.06):getPosition()

  pass:push('state')
  pass:setShader()
  pass:setBlendMode('alpha', 'alphamultiply')
  pass:setFaceCull('none')
  pass:setColor(r, g, b, 0.6 * a)
  pass:line(gx, gy, gz, cx, cy, cz) -- a thin lead from the gun up to the tag (the gun hides its end)
  pass:setDepthTest('none') -- the tag itself is always readable, even with the gun poking into a wall
  pass:setDepthWrite(false)
  -- the plate: dark glass with an accent bar on its left edge
  pass:setColor(0.02, 0.03, 0.05, 0.62 * a)
  pass:plane(mat4(tag):translate(w / 2, h / 2, 0):scale(w, h, 1))
  pass:setColor(r, g, b, 0.95 * a)
  pass:plane(mat4(tag):translate(-0.0012 * k, h / 2, 0.0002):scale(0.0024 * k, h, 1))
  pass:setColor(r, g, b, 0.9 * a)
  quad(pass, cap, tag, pad, h - pad - caption / 2, caption)
  if blocked then
    pass:setColor(1, 0.62, 0.58, a)
  elseif owners[pr.id] then
    pass:setColor(1, 1, 1, a)
  else
    pass:setColor(0.75, 0.8, 0.85, a)
  end
  quad(pass, name, tag, pad, pad + line / 2, line)
  pass:pop('state')
end
