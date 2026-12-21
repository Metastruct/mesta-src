-- Prop owners: who spawned each prop, for the clients, and the small owner tag the Physics Gun and the Tool Gun show
-- beside themselves (a diegetic HUD: in the world next to the gun model, facing the camera, on the desktop viewmodel
-- and on the gun in the VR hand) while they aim at a prop: "owner", then "<name> #<player id>", or "world" for the
-- map's props.
--
-- Weapons use it from their Draw (view.lua passes viewmodel = true for your own first-person / VR-hand gun):
--   Draw = function(pass, m, pid, viewmodel)
--     ... draw the model ...
--     if viewmodel and propowner then propowner.drawHud(pass, m, RANGE, r, g, b) end
--   end
-- Client: propowner.ownerOf(prop or prop id) -> owner player id, or nil for the world's props;
--         propowner.aimed(range) -> the prop your aim ray (or your physics-gun grab) is on within range, and how far
--         it is from the aim's origin (one raycast a frame, cached). The tag hides while a menu panel (worldui) is
--         hovered closer than the prop.
--
-- Net: propowner (server -> clients) u8 full (1: the whole list, replacing what the client knows: sent to a joiner),
--      u16 count, then u16 prop id + u16 owner player id (0 = none / removed) x count. Spawns and removals are batched
--      per server tick. Server hooks used: PropCreated (server/main.lua sv.spawnProp), PropRemoved,
--      PlayerInitialSpawn. Owners never change after a prop spawns, and a player's props leave with them.
--      propowner_req (client -> server, empty): sent when the client code loads while connected (the addon arrived
--      by download after the joiner's full list went unheard); answered with the full list, at most every 5 s.
local propowner = {}
_G.propowner = propowner

if SERVER then
  util.AddNetworkString('propowner')

  local queue = {} -- { prop id, owner id } in spawn / removal order, flushed each tick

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

  hook.Add('PropCreated', 'propowner', function(pr)
    if pr.owner and pr.owner.id then queue[#queue + 1] = { pr.id, pr.owner.id } end
  end)

  -- a removed prop's id may come back (ids wrap at 65535) as a map prop: forget its owner
  hook.Add('PropRemoved', 'propowner', function(pr)
    if pr.owner then queue[#queue + 1] = { pr.id, 0 } end
  end)

  hook.Add('Tick', 'propowner', function()
    if #queue == 0 then return end
    local list = queue
    queue = {}
    send(list, false)
  end)

  local function sendAll(p)
    local list = {}
    for _, pr in ipairs(SV.props) do
      if pr.owner and pr.owner.id then list[#list + 1] = { pr.id, pr.owner.id } end
    end
    send(list, true, p)
  end

  hook.Add('PlayerInitialSpawn', 'propowner', function(p)
    if p.bot then return end
    sendAll(p)
  end)

  -- a client whose propowner code arrived by download (client/addondl.lua) missed the list sent at its spawn
  util.AddNetworkString('propowner_req')
  local lastReq = setmetatable({}, { __mode = 'k' }) -- player -> time of its last answered request
  net.Receive('propowner_req', function(_, p)
    if type(p) ~= 'table' or not p.ready or p.bot then return end
    local now = lovr.timer.getTime()
    if lastReq[p] and now - lastReq[p] < 5 then return end
    lastReq[p] = now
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

local owners = {} -- prop id -> owner player id
propowner.owners = owners

net.Receive('propowner', function()
  if net.ReadUInt(8) == 1 then
    for k in pairs(owners) do owners[k] = nil end
  end
  for _ = 1, net.ReadUInt(16) do
    local id, owner = net.ReadUInt(16), net.ReadUInt(16)
    owners[id] = owner ~= 0 and owner or nil
  end
end)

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
-- panel in front of it.
local shown, fade, lastDrawn = nil, 0, 0
function propowner.drawHud(pass, m, range, r, g, b)
  if cl.dead then return end
  local pr, dist = propowner.aimed(range)
  if not pr then return end
  local panel = view.worldui and view.worldui.hoverDistance
  if panel and (not dist or panel < dist) then return end
  local text = label(pr)
  local name = worldtext.textTexture(text, 64)
  local cap = worldtext.textTexture('owner', 48)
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
  local nameW = line * name.w / name.h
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
  if owners[pr.id] then pass:setColor(1, 1, 1, a) else pass:setColor(0.75, 0.8, 0.85, a) end
  quad(pass, name, tag, pad, pad + line / 2, line)
  pass:pop('state')
end
