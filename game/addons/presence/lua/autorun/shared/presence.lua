-- Menu presence: while you have a menu open (main menu, settings, tool menu, avatar, ...), everyone else sees a blue
-- see-through panel with its name where your menu hangs, and a dot where you point on it (the crosshair on the
-- desktop, the right hand's laser in VR). The scoreboard and the VR keyboard stay private (chat typing has its bubble).
--   World menus (client/worldui.lua) report themselves: their `title` (or a name from TITLES below) and their pose.
--   Other menus: presence.setMenu('Name') / presence.setMenu(nil) and presence.setCursor(u, v) (0-1 from the top left,
--   nil = not pointing) from Lua on the client; they win over the world menus while set. Without a pose the panel
--   hangs 0.5 m in front of the player's eyes, facing where they look.
-- Convars (client): cl_presence (1) shows others' menus, cl_presence_share (1) tells others about yours.
-- Net messages (validated and rate limited on the server):
--   presence_menu    client -> server, reliable: string name ('' = closed), bool pose, then when pose:
--                    float x, y, z (world), qx, qy, qz, qw, width (m), aspect (height / width); the server takes
--                    a pose within 4 m of the eyes, width 0.05-3 m, aspect 0.2-2, height up to 2 m
--   presence_state   server -> everyone: u16 id, then the same fields
--   presence_full    server -> a joiner: u16 count, then presence_state's fields count times
--   presence_cursor  client -> server, unreliable, at most ~12 Hz: u16 u, u16 v (0-65534; 65535 = not pointing)
--   presence_cursor_state  server -> others within 60 m, unreliable: u16 id, u16 u, u16 v

presence = presence or {}

local MAX_NAME = 32       -- bytes of a menu name
local CURSOR_NONE = 65535

if SERVER then
  util.AddNetworkString('presence_menu')
  util.AddNetworkString('presence_state')
  util.AddNetworkString('presence_full')
  util.AddNetworkString('presence_cursor')
  util.AddNetworkString('presence_cursor_state')

  local RELAY_RANGE = 60   -- meters: cursor dots go only to players this close
  local MAX_PANEL_DIST = 4 -- a menu panel's center can be at most this far from its player's eyes

  presence.state = {}   -- player id -> { name, pose = { x, y, z, qx, qy, qz, qw, width, aspect } or nil }
  local pending = {}    -- player id -> the newest state not yet sent (menu changes are paced, the last one wins)
  local buckets = {}    -- player id -> { kind -> { tokens, t } }

  local function allow(id, kind, burst, rate)
    local now = lovr.timer.getTime()
    local b = buckets[id] or {}
    buckets[id] = b
    local k = b[kind]
    if not k then k = { tokens = burst, t = now } b[kind] = k end
    k.tokens = math.min(burst, k.tokens + (now - k.t) * rate)
    k.t = now
    if k.tokens < 1 then return false end
    k.tokens = k.tokens - 1
    return true
  end

  -- printable, at most MAX_NAME bytes, not cut inside a UTF-8 character
  local function trim(s) return (s:match('^%s*(.-)%s*$')) end
  local function cleanName(s)
    s = trim(s:gsub('%c', ' '))
    if #s > MAX_NAME then
      s = s:sub(1, MAX_NAME)
      local i = #s
      while i > 1 and s:byte(i) >= 0x80 and s:byte(i) < 0xC0 do i = i - 1 end -- back over continuation bytes
      local b = s:byte(i)
      -- the character starting at i: its length from the lead byte's high bits; drop it only if it runs past the cut
      local len = b >= 0xF0 and 4 or b >= 0xE0 and 3 or b >= 0xC0 and 2 or 1
      if i + len - 1 > #s then s = s:sub(1, i - 1) end
      s = trim(s)
    end
    return s
  end
  presence.cleanName = cleanName -- the server's console can check names with it

  local function finite(n) return n == n and n > -1e7 and n < 1e7 end

  local function writeState(id, st)
    net.WriteUInt(id, 16)
    net.WriteString(st.name)
    net.WriteBool(st.pose ~= nil)
    if st.pose then for i = 1, 9 do net.WriteFloat(st.pose[i]) end end
  end

  local function same(a, b)
    if a.name ~= b.name or (a.pose == nil) ~= (b.pose == nil) then return false end
    if a.pose then for i = 1, 9 do if a.pose[i] ~= b.pose[i] then return false end end end
    return true
  end

  net.Receive('presence_menu', function(len, ply)
    if not ply or not ply.ready then return end
    local st = { name = cleanName(net.ReadString()) }
    if net.ReadBool() then
      local pose = {}
      for i = 1, 9 do pose[i] = net.ReadFloat() end
      local ok = true
      for i = 1, 9 do if not finite(pose[i]) then ok = false end end
      if ok then
        -- near the player's eyes, a real size and a unit rotation; a bad pose falls back to "in front of them"
        local s = ply.state
        local dx, dy, dz = pose[1] - s.x, pose[2] - (s.y + 1.6), pose[3] - s.z
        local ql = math.sqrt(pose[4] ^ 2 + pose[5] ^ 2 + pose[6] ^ 2 + pose[7] ^ 2)
        -- real menus are under 2 m wide with aspect 0.3-0.7; this bounds the panel's height too
        ok = dx * dx + dy * dy + dz * dz <= MAX_PANEL_DIST ^ 2 and ql > 0.5 and ql < 1.5
          and pose[8] >= 0.05 and pose[8] <= 3 and pose[9] >= 0.2 and pose[9] <= 2 and pose[8] * pose[9] <= 2
        if ok then for i = 4, 7 do pose[i] = pose[i] / ql end end
      end
      if ok and st.name ~= '' then st.pose = pose end
    end
    pending[ply.id] = st
  end)

  net.Receive('presence_cursor', function(len, ply)
    if not ply or not ply.ready then return end
    local u, v = net.ReadUInt(16), net.ReadUInt(16)
    -- both "not pointing" or both on the panel (a lone 65535 would draw the dot just off its edge)
    if u == CURSOR_NONE or v == CURSOR_NONE then u, v = CURSOR_NONE, CURSOR_NONE
    else u, v = math.max(0, math.min(CURSOR_NONE - 1, u)), math.max(0, math.min(CURSOR_NONE - 1, v)) end
    local st = presence.state[ply.id]
    if not st or st.name == '' then return end -- no menu, no dot
    if not allow(ply.id, 'cursor', 20, 16) then return end
    local targets = {}
    for _, o in pairs(SV.players) do
      if o ~= ply and o.ready and o.state then
        local dx, dy, dz = o.state.x - ply.state.x, o.state.y - ply.state.y, o.state.z - ply.state.z
        if dx * dx + dy * dy + dz * dz < RELAY_RANGE * RELAY_RANGE then targets[#targets + 1] = o end
      end
    end
    if #targets == 0 then return end
    net.Start('presence_cursor_state', true)
    net.WriteUInt(ply.id, 16)
    net.WriteUInt(u, 16)
    net.WriteUInt(v, 16)
    net.Send(targets)
  end)

  -- menu changes go out at most 4 a second per player (burst 8); a held-back one is sent when the budget allows
  hook.Add('Tick', 'presence', function()
    for id, st in pairs(pending) do
      local ply = SV.players[id]
      if not ply then
        pending[id] = nil
      elseif allow(id, 'menu', 8, 4) then
        pending[id] = nil
        local old = presence.state[id] or { name = '' }
        if not same(old, st) then
          presence.state[id] = st.name ~= '' and st or nil
          net.Start('presence_state')
          writeState(id, st)
          net.Broadcast()
        end
      end
    end
  end)

  hook.Add('PlayerDisconnected', 'presence', function(gone)
    pending[gone.id], buckets[gone.id] = nil, nil
    if presence.state[gone.id] then
      presence.state[gone.id] = nil
      net.Start('presence_state')
      writeState(gone.id, { name = '' })
      net.Broadcast()
    end
  end)

  hook.Add('PlayerInitialSpawn', 'presence', function(p)
    local ids = {}
    for id in pairs(presence.state) do if id ~= p.id then ids[#ids + 1] = id end end
    net.Start('presence_full')
    net.WriteUInt(#ids, 16)
    for _, id in ipairs(ids) do writeState(id, presence.state[id]) end
    net.Send(p)
  end)

elseif CLIENT then
  local cl = require 'client.game'
  local worldui = require 'client.worldui'
  local view = require 'client.view'
  local worldtext = require 'client.worldtext'
  local pm = require 'shared.pmove'

  local showVar = con.var({ name = 'cl_presence', default = 1, flags = { archive = true },
    help = "Show a blue panel where other players have a menu open, with the spot they point at" })
  local shareVar = con.var({ name = 'cl_presence_share', default = 1, flags = { archive = true },
    help = 'Let others see which menu you have open and where you point on it' })

  -- world menus without a title of their own (addons' screens); anything else shows its name, capitalized
  local TITLES = { tools = 'Tools & props' }

  presence.others = {} -- player id -> { name, pose, u, v, cursorAt }

  -- the explicit API, for menus that are not world panels
  local manual = {}
  function presence.setMenu(name)
    manual.name = (name ~= nil and name ~= '') and tostring(name) or nil
    if not manual.name then manual.u, manual.v = nil, nil end
  end
  function presence.setCursor(u, v)
    if u and v then manual.u, manual.v = math.max(0, math.min(1, u)), math.max(0, math.min(1, v))
    else manual.u, manual.v = nil, nil end
  end

  -- the name a world screen shows to others, or nil when it is private (or pinned / attached: the wrist chat, the
  -- mic icon, the mediaplayer's bar)
  function presence.title(s)
    if s.presence == false or s.pinned or s.attached then return nil end
    if type(s.presence) == 'string' then return s.presence end
    return s.title or TITLES[s.name] or (s.name:gsub('^%l', string.upper))
  end

  -- what to tell others now: name, the screen (for its pose) or nil, u, v (nil when not pointing at it)
  local function current()
    if manual.name then return manual.name, nil, manual.u, manual.v end
    local best
    for _, s in pairs(worldui.screens) do
      if s.open and s.placed and presence.title(s) then
        if s == worldui.hovered then best = s break end
        if not best or s.name < best.name then best = s end
      end
    end
    if not best then return nil end
    local u, v
    if best.mx then u, v = best.mx / best.w, best.my / best.h end
    return presence.title(best), best, u, v
  end
  presence.current = current

  local sent = { key = '', at = 0 }
  local sentCursor = { u = -1, v = -1, at = 0 }
  local function q16(x) return math.max(0, math.min(CURSOR_NONE - 1, math.floor(x * (CURSOR_NONE - 1) + 0.5))) end
  -- a server without this addon never registers its message names, so we send nothing there (no net.Start error
  -- every few seconds in the log); anything else that fails is printed once per connection
  local function serverHasIt() return net.ids['presence_menu'] ~= nil and net.ids['presence_cursor'] ~= nil end
  local warned = false
  local function send(fn)
    local ok, err = pcall(fn)
    if not ok and not warned then
      warned = true
      print('presence: ' .. tostring(err))
    end
    return ok
  end

  hook.Add('Think', 'presence', function()
    if cl.state ~= 'connected' or not serverHasIt() then
      sent.key, sentCursor.u = '', -1
      if cl.state ~= 'connected' then warned = false end
      return
    end
    local name, s, u, v = current()
    if not shareVar:bool() then name = nil end
    name = name and name:sub(1, MAX_NAME) or ''
    local pose
    if name ~= '' and s then
      local x, y, z = s.pose:getPosition()
      local qx, qy, qz, qw = quat(s.pose:getOrientation()):unpack()
      pose = { x, y, z, qx, qy, qz, qw, s.width, s.h / s.w }
    end
    local key = name
    if pose then for i = 1, 9 do key = key .. string.format(' %.3f', pose[i]) end end
    local now = lovr.timer.getTime()
    if key ~= sent.key and now - sent.at >= 0.1 then
      sent.key, sent.at = key, now
      sentCursor.u = -1 -- a new menu: send the dot again
      if not send(function()
        net.Start('presence_menu')
        net.WriteString(name)
        net.WriteBool(pose ~= nil)
        if pose then for i = 1, 9 do net.WriteFloat(pose[i]) end end
        net.SendToServer()
      end) then sent.key = '' return end
    end
    if name == '' then return end
    -- the dot: ~12 times a second while it moves, twice a second while it stays (unreliable, so a lost
    -- "not pointing" doesn't leave it stuck), off when you point elsewhere
    local qu, qv = CURSOR_NONE, CURSOR_NONE
    if u then qu, qv = q16(u), q16(v) end
    local moved = qu ~= sentCursor.u or qv ~= sentCursor.v
    if (moved and now - sentCursor.at >= 1 / 12) or now - sentCursor.at >= 0.5 then
      sentCursor.u, sentCursor.v, sentCursor.at = qu, qv, now
      send(function()
        net.Start('presence_cursor', true)
        net.WriteUInt(qu, 16)
        net.WriteUInt(qv, 16)
        net.SendToServer()
      end)
    end
  end)

  local function readState()
    local id, name = net.ReadUInt(16), net.ReadString()
    local pose
    if net.ReadBool() then
      pose = {}
      for i = 1, 9 do pose[i] = net.ReadFloat() end
    end
    return id, name, pose
  end

  local function setState(id, name, pose)
    if name == '' then presence.others[id] = nil return end
    local o = presence.others[id]
    if o and o.name == name then o.pose = pose return end
    presence.others[id] = { name = name, pose = pose }
  end

  net.Receive('presence_state', function() setState(readState()) end)

  net.Receive('presence_full', function()
    for k in pairs(presence.others) do presence.others[k] = nil end
    for _ = 1, net.ReadUInt(16) do setState(readState()) end
  end)

  net.Receive('presence_cursor_state', function()
    local id, u, v = net.ReadUInt(16), net.ReadUInt(16), net.ReadUInt(16)
    local o = presence.others[id]
    if not o then return end
    if u == CURSOR_NONE then o.u, o.v = nil, nil
    else o.u, o.v = u / (CURSOR_NONE - 1), v / (CURSOR_NONE - 1) end
    o.cursorAt = lovr.timer.getTime()
  end)

  -- where a player's panel hangs: the pose they sent, or 0.5 m in front of their eyes facing where they look
  local function panelPose(p, o)
    if o.pose then
      local P = o.pose
      return P[1], P[2], P[3], quat.pack(P[4], P[5], P[6], P[7]), P[8], P[9]
    end
    local _, _, _, yaw, pitch, snap = cl.playerState(p)
    if not yaw then return nil end
    local ex, ey, ez = p.rx, p.ry + (p.ducked and pm.DUCK_EYE or pm.EYE), p.rz
    local pose = snap and snap.pose
    if pose then -- a VR player: in front of the head, the way it looks (the aim is the hand's)
      ex, ey, ez = p.rx + pose[1], p.ry + pose[2], p.rz + pose[3]
      local f = quat.pack(pose[4], pose[5], pose[6], pose[7]) * vec3(0, 0, -1)
      yaw, pitch = math.atan2(-f.x, -f.z), math.asin(math.max(-1, math.min(1, f.y)))
    end
    local q = quat(yaw, 0, 1, 0) * quat(pitch or 0, 1, 0, 0)
    local f = q * vec3(0, 0, -0.5)
    return ex + f.x, ey + f.y, ez + f.z, q, 0.7, 0.6
  end

  hook.Add('PostDrawOpaque', 'presence', function(pass)
    if not showVar:bool() or not next(presence.others) then return end
    local cx, cy, cz = view.camera()
    local now = lovr.timer.getTime()
    pass:push('state')
    pass:setShader()
    pass:setBlendMode('alpha', 'alphamultiply')
    pass:setDepthWrite(false)
    pass:setDepthTest('gequal')
    pass:setFaceCull('none')
    for id, o in pairs(presence.others) do
      local p = cl.players[id]
      if not p then
        presence.others[id] = nil
      elseif id ~= cl.myId and p.rx and not p.dead then
        local x, y, z, q, w, aspect = panelPose(p, o)
        if x and (x - cx) ^ 2 + (y - cy) ^ 2 + (z - cz) ^ 2 < 60 * 60 then
          local h = w * aspect
          local n = q * vec3(0, 0, 1)
          -- the side you are on: their side reads normally, from behind the words are turned to face you
          local side = ((cx - x) * n.x + (cy - y) * n.y + (cz - z) * n.z) >= 0 and 1 or -1
          local m = mat4():translate(x, y, z):rotate(q)
          pass:setColor(0.15, 0.45, 1, 0.32)
          pass:plane(mat4(m):scale(w, h, 1))
          pass:setColor(0.45, 0.75, 1, 0.85)
          pass:plane(mat4(m):scale(w, h, 1), 'line')
          -- the menu's name across the top
          -- at most 0.09 m tall and 95% of the panel's width (long names on small panels get smaller)
          local th = math.min(0.09, w * 0.075)
          local te = worldtext.textTexture(o.name)
          if te and te.w > 0 and th * te.w / te.h > 0.95 * w then th = 0.95 * w * te.h / te.w end
          local tq = side > 0 and q or q * quat(math.pi, 0, 1, 0)
          local t = q * vec3(0, h / 2 - th * 1.1, 0.004 * side)
          worldtext.drawQuat(pass, o.name, x + t.x, y + t.y, z + t.z, th, tq, 1, 1, 1, 0.95)
          -- where they point
          if o.u and o.cursorAt and now - o.cursorAt < 1.5 then
            local d = q * vec3((o.u - 0.5) * w, (0.5 - o.v) * h, 0.006 * side)
            local r = math.max(0.012, w * 0.017)
            pass:setColor(1, 1, 1, 0.95)
            pass:circle(mat4():translate(x + d.x, y + d.y, z + d.z):rotate(q):scale(r * 1.5))
            pass:setColor(0.1, 0.35, 0.95, 1)
            pass:circle(mat4():translate(x + d.x, y + d.y, z + d.z):rotate(q):translate(0, 0, 0.001 * side):scale(r))
          end
        end
      end
    end
    pass:pop('state')
  end)
end
