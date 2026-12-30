-- Notes for whoever works on the game: a chat text with !note or !ai in it is written to a file, with where its writer
-- is, where they look and what they look at. Both sides write their own: what a client draws, only it knows.
--
--   !note <text>, !ai <text>     only written down (you are told so, nobody else reads it)
--   some words !note             said as usual, and written down
--
-- Files, one line of JSON for each note: notes_server.jsonl and notes_client.jsonl in LÖVR's save folder. At 5 MB a
-- file becomes <name>.old. Angles are radians as in usercmds; `look` is the same in degrees. Both games write the same keys.
local json = require 'lib.json'
local pm = require 'shared.pmove'
local proto = require 'shared.proto'

local notes = _G.notes or {}
_G.notes = notes

local MOST = 5 * 1024 * 1024
local FAR = 500 -- metres looked ahead

-- nil: not a note; 'only': nothing but a note; 'also': something said that is to be noted, too
function notes.wanted(text)
  local low = text:lower()
  local cmd = low:match('^%s*[!/%.](%a+)%f[^%w_]')
  if cmd == 'note' or cmd == 'ai' then return 'only' end
  if low:find('%f[^%s]!note%f[^%w_]') or low:find('%f[^%s]!ai%f[^%w_]') then return 'also' end
end

local function round(v) return v and math.floor(v * 10000 + 0.5) / 10000 end
local function vec(x, y, z) return x and { round(x), round(y), round(z) } or nil end

-- the state of whoever moves with pmove
function notes.state(s, yaw, pitch)
  return { pos = vec(s.x, s.y, s.z), eye = vec(s.x, s.y + pm.eye(s), s.z), vel = vec(s.vx, s.vy, s.vz), yaw = round(yaw), pitch = round(pitch),
    look = { round(math.deg(yaw)), round(math.deg(pitch)) }, onground = s.onground and true or false, ducked = s.ducked and true or false,
    noclip = s.noclip and true or false, dead = s.dead and true or false }
end

function notes.trace(world, x, y, z, yaw, pitch)
  local dx, dy, dz = require('shared.util').viewDir(yaw, pitch)
  local c, _, hx, hy, hz, nx, ny, nz = world:raycast(x, y, z, x + dx * FAR, y + dy * FAR, z + dz * FAR, 'world prop held ghost')
  if not c then return { hit = false } end
  return { hit = true, pos = vec(hx, hy, hz), normal = vec(nx, ny, nz), dist = round(math.sqrt((hx - x) ^ 2 + (hy - y) ^ 2 + (hz - z) ^ 2)), what = c:getTag() }, c
end

-- a text cut in the middle of a letter must not spoil the file
function notes.utf8(s)
  if not s:find('[\128-\255]') then return s end
  local out, i = {}, 1
  while i <= #s do
    local b = s:byte(i)
    local n = b < 0x80 and 1 or b >= 0xC2 and b < 0xE0 and 2 or b >= 0xE0 and b < 0xF0 and 3 or b >= 0xF0 and b < 0xF5 and 4 or 0
    local c = s:sub(i, i + n - 1)
    if n > 0 and #c == n and not c:find('[^\128-\191]', 2) then out[#out + 1], i = c, i + n
    else out[#out + 1], i = '?', i + 1 end
  end
  return table.concat(out)
end

function notes.write(file, note)
  local fs = lovr.filesystem
  if fs.isFile(file) and fs.getSize(file) > MOST then
    fs.write(file .. '.old', fs.read(file))
    fs.remove(file)
  end
  note.time, note.game = os.date('!%Y-%m-%dT%H:%M:%SZ'), 'lovr'
  note.protocol = proto.VERSION
  note.build = (fs.read('BUILD') or ''):match('%S+')
  local line = notes.utf8(json.encode(note)) .. '\n'
  local ok = fs.isFile(file) and fs.append(file, line) or not fs.isFile(file) and fs.write(file, line)
  if not ok then print('[notes] ' .. file .. ' cannot be written') end
  return ok and true or false
end

if SERVER then
  function notes.server(p, text)
    local s = p.state
    local note = { side = 'server', text = text, player = p.name, id = p.id, map = SV.level and SV.level.name, tick = SV.tick,
      state = notes.state(s, p.yaw or 0, p.pitch or 0), health = p.health, admin = p.admin and true or false,
      weapon = weapons.byId[p.weapon] and weapons.byId[p.weapon].name, vr = p.pose and true or false,
      riding = p.vehicle and 'vehicle' or p.plane and 'plane' or p.sitting and 'seat' or nil }
    local ox, oy, oz = pm.aimOrigin(s, p) -- the eye, or the hand in VR
    note.trace = notes.trace(SV.world, ox, oy, oz, p.yaw or 0, p.pitch or 0)
    -- also players, and which prop it is
    local hit = SV.trace(p, { yaw = p.yaw or 0, pitch = p.pitch or 0, aimx = p.aimx, aimy = p.aimy, aimz = p.aimz }, FAR)
    if hit and hit.player then
      note.trace = { hit = true, pos = vec(hit.x, hit.y, hit.z), dist = round(hit.dist), what = 'player', player = hit.player.name, id = hit.player.id }
    elseif hit and hit.prop then
      local pr = hit.prop
      note.trace.prop = { id = pr.id, kind = pr.kind, model = pr.model and pr.model.name, owner = pr.owner and pr.owner.name }
    end
    return notes.write('notes_server.jsonl', note)
  end

  -- '!': before the hooks that take a text for themselves (they run by name)
  hook.Add('PlayerSay', '!notes', function(p, text)
    local how = notes.wanted(text)
    if not how then return end
    local ok = notes.server(p, text)
    if how == 'only' then
      SV.msgPrint(p, ok and 'Noted, with where you are and what you look at' or 'The server could not write that down')
      return ''
    end
  end)
end

if CLIENT then
  local cl = require 'client.game'
  function notes.client(text)
    local input, view, bigmap = require 'client.input', require 'client.view', require 'client.bigmap'
    local s = cl.pred
    if not s then return end
    local w = weapons.byId[cl.weapon]
    local note = { side = 'client', text = text, id = cl.myId, server = cl.address and tostring(cl.address), map = cl.level and cl.level.name, tick = cl.latestTick,
      state = notes.state(s, input.yaw, input.pitch), health = cl.health, weapon = w and w.name, vr = lovr.headset and require('client.vr').enabled and true or false,
      fps = lovr.timer.getFPS(), prediction_errors = cl.stats.predErrors }
    local c = view.cam
    if c then note.camera = vec(c[1], c[2], c[3]) end
    if cl.world then
      local x, y, z = s.x, s.y + pm.eye(s), s.z
      if view.vr then
        local hx, hy, hz = view.vr.aimPosition()
        if hx then x, y, z = hx, hy, hz end
      end
      local t = notes.trace(cl.world, x, y, z, input.yaw, input.pitch)
      note.trace = t
      if cl.level and cl.level.big then
        note.view_set, note.draws = bigmap.stats.set, bigmap.stats.draws -- what the map lets one see from here
        if t.hit then t.pieces = bigmap.piecesAt(t.pos[1], t.pos[2], t.pos[3], 0.05, 0.05, 0.05) end
      end
    end
    if notes.write('notes_client.jsonl', note) then print('[notes] written to ' .. lovr.filesystem.getSaveDirectory() .. '/notes_client.jsonl') end
  end
  hook.Add('ChatSend', 'notes', function(text)
    if _G.localchat and text:match('^[!/%.]tts%s+.') then return end -- comes again as /lo
    if notes.wanted(text) then notes.client(text) end
  end)
end
