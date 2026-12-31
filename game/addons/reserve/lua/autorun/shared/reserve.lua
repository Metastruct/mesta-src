-- reserve: an activity (a minigame, a duel, a show) reserves the players taking part, so other code can see who is
-- busy and leave them alone, and everyone sees "in <activity>" on their name tag and the scoreboard. A port of
-- Metastruct's GMod reserveplayer.lua (srvaddons/minigames): one reservation per player at a time.
-- license not defined
--
-- Server (players are FindMetaTable('Player') objects):
--   ply:Reserve(name, data) -> true | false, why   name: the activity, 1-32 characters. Fails while the player is
--                                                  reserved for another activity; the same name updates data.
--                                                  data (optional table, kept on the server): label = what others
--                                                  see (default 'in <name>'), clearOnDeath = true to drop it when
--                                                  they die; anything else is the activity's own.
--   ply:Unreserve([name]) -> true | false           clear it (only if it is `name`, when given). Alias UnReserve.
--   ply:GetReserved() -> name, data | nil           ply:IsReserved() -> name | false, ply:IsReservedFor(name)
--   player.GetReserved(name) -> { players },  player.GetReservable() -> { unreserved players }
-- Both realms (p = a player object or table, or an id):
--   reserve.get(p) -> name, entry | nil            entry = { name, label, since, data (server only) }
--   reserve.isReserved(p) -> name | false,  reserve.players(name),  reserve.free()
-- Hooks: CanReserve(p, name, data) (server; return false to refuse), PlayerReserved(p, name, data, prevName)
-- and PlayerUnreserved(p, name, reason, data) (reason: 'unreserve', 'disconnect', 'death'; on the client data is
-- nil and reason 'unreserve'), PlayerActivity(p) -> text (client; what the name tag and scoreboard show).
-- Reservations always end when the player leaves, and on death when the activity asked for clearOnDeath.
-- Example (server chat, through aowl): !busy [what] marks you busy, !unbusy ends it, !activities lists who is in
-- what. A minigame does: if p:Reserve('tag', { clearOnDeath = true }) then ... end, later p:Unreserve('tag').
--
-- Net: reserve_set (server -> everyone) u16 player id, str name ('' = free), str label;
--      reserve_full (server -> joiner) u16 count, then reserve_set's fields x n.
local net = require 'shared.net'

local reserve = { byId = {} } -- player id -> { name =, label =, since =, data =, player = }
_G.reserve = reserve
reserve.MAX_NAME, reserve.MAX_LABEL = 32, 48

local function idOf(p)
  if type(p) == 'number' then return p end
  return type(p) == 'table' and p.id or nil
end

local function now() return lovr and lovr.timer and lovr.timer.getTime() or os.clock() end

-- one line of plain text: no control characters, trimmed, at most n bytes (not cutting a UTF-8 character)
local function clean(s, n)
  s = tostring(s or ''):gsub('[%c]', ' '):gsub('^%s+', ''):gsub('%s+$', '')
  if #s > n then
    s = s:sub(1, n)
    while #s > 0 and s:byte(#s) >= 128 and s:byte(#s) < 192 do s = s:sub(1, -2) end
    if #s > 0 and s:byte(#s) >= 192 then s = s:sub(1, -2) end
  end
  return s
end
reserve.clean = clean

local function playerOf(id, entry)
  if entry and entry.player then return entry.player end
  return player and player.GetByID and player.GetByID(id) or nil
end

function reserve.get(p)
  local e = reserve.byId[idOf(p) or -1]
  if e then return e.name, e end
  return nil
end

function reserve.isReserved(p)
  local e = reserve.byId[idOf(p) or -1]
  return e and e.name or false
end

function reserve.isReservedFor(p, name)
  local e = reserve.byId[idOf(p) or -1]
  return e ~= nil and e.name == name
end

-- the players reserved for `name` (any activity when name is nil), sorted by id
function reserve.players(name)
  local ids = {}
  for id, e in pairs(reserve.byId) do
    if name == nil or e.name == name then ids[#ids + 1] = id end
  end
  table.sort(ids)
  local out = {}
  for _, id in ipairs(ids) do
    local p = playerOf(id, reserve.byId[id])
    if p then out[#out + 1] = p end
  end
  return out
end

-- every player who is not reserved
function reserve.free()
  local out = {}
  if not (player and player.GetAll) then return out end
  for _, p in ipairs(player.GetAll()) do
    if not reserve.byId[p.id] then out[#out + 1] = p end
  end
  return out
end

if not CLIENT then
  ---------------------------------------------------------------------------
  -- server (and the headless tests): the reservations themselves
  ---------------------------------------------------------------------------
  reserve.onChange = nil -- set by the server part below: network one player's reservation

  function reserve.set(p, name, data)
    local id = idOf(p)
    if not id then return false, 'not a player' end
    if type(name) ~= 'string' then return false, 'the activity needs a name' end
    local cleanName = clean(name, reserve.MAX_NAME)
    if cleanName == '' or cleanName ~= name then return false, 'bad activity name' end
    if data ~= nil and type(data) ~= 'table' then return false, 'data must be a table' end
    data = data or {}
    local cur = reserve.byId[id]
    if cur and cur.name ~= name then return false, 'already in ' .. cur.name end
    if hook.Run('CanReserve', p, name, data) == false then return false, 'refused' end
    local label = clean(data.label or ('in ' .. name), reserve.MAX_LABEL)
    if label == '' then label = 'in ' .. name end
    reserve.byId[id] = { name = name, label = label, data = data, player = type(p) == 'table' and p or nil,
      since = cur and cur.since or now() }
    if reserve.onChange then reserve.onChange(id) end
    hook.Run('PlayerReserved', p, name, data, cur and cur.name or false)
    return true
  end

  function reserve.clear(p, name, reason)
    local id = idOf(p)
    local cur = id and reserve.byId[id]
    if not cur then return false end
    if name ~= nil and cur.name ~= name then return false end
    reserve.byId[id] = nil
    if reserve.onChange then reserve.onChange(id) end
    hook.Run('PlayerUnreserved', p, cur.name, reason or 'unreserve', cur.data)
    return true
  end

  function reserve._onDisconnect(p) reserve.clear(p, nil, 'disconnect') end
  function reserve._onDeath(p)
    local e = reserve.byId[idOf(p) or -1]
    if e and e.data and e.data.clearOnDeath then reserve.clear(p, nil, 'death') end
  end
  hook.Add('PlayerDisconnected', 'reserve', function(p) reserve._onDisconnect(p) end)
  hook.Add('PlayerDeath', 'reserve', function(p) reserve._onDeath(p) end)

  if player then
    function player.GetReserved(name) return reserve.players(name) end
    function player.GetReservable() return reserve.free() end
  end
end

if SERVER then
  net.AddNetworkString('reserve_set')
  net.AddNetworkString('reserve_full')

  local function write(id)
    local e = reserve.byId[id]
    net.WriteUInt(id, 16)
    net.WriteString(e and e.name or '')
    net.WriteString(e and e.label or '')
  end

  reserve.onChange = function(id)
    net.Start('reserve_set')
    write(id)
    net.Broadcast()
  end

  hook.Add('PlayerInitialSpawn', 'reserve', function(p)
    local ids = {}
    for id in pairs(reserve.byId) do ids[#ids + 1] = id end
    table.sort(ids)
    net.Start('reserve_full')
    net.WriteUInt(#ids, 16)
    for _, id in ipairs(ids) do write(id) end
    net.Send(p)
  end)

  local PLAYER = FindMetaTable and FindMetaTable('Player')
  if PLAYER then
    function PLAYER:Reserve(name, data) return reserve.set(self, name, data) end
    function PLAYER:Unreserve(name) return reserve.clear(self, name, 'unreserve') end
    PLAYER.UnReserve = PLAYER.Unreserve
    function PLAYER:GetReserved()
      local e = reserve.byId[self.id]
      if e then return e.name, e.data end
    end
    function PLAYER:IsReserved() return reserve.isReserved(self) end
    function PLAYER:IsReservedFor(name) return reserve.isReservedFor(self, name) end
  end

  -- the example activity: being busy (aowl chat commands; aowl loads first, addons go alphabetically)
  if aowl and aowl.AddCommand then
    aowl.AddCommand('busy', function(p, q)
      local what = clean(q, reserve.MAX_LABEL - 6)
      local ok, why = p:Reserve('busy', { label = what ~= '' and ('busy: ' .. what) or 'busy' })
      if not ok then return false, 'You are ' .. tostring(why) end
      p:ChatPrint('You are marked busy; !unbusy ends it')
    end, 'busy [what]: show others you are busy (a reservation, like a minigame makes)')
    aowl.AddCommand('unbusy', function(p)
      if not p:Unreserve('busy') then return false, 'You are not marked busy' end
      p:ChatPrint('You are not busy any more')
    end, 'unbusy: end !busy')
    aowl.AddCommand('activities', function(p)
      local lines = {}
      for _, t in ipairs(reserve.players()) do
        local _, e = reserve.get(t)
        lines[#lines + 1] = t.name .. ': ' .. e.label
      end
      p:ChatPrint(#lines > 0 and table.concat(lines, ', ') or 'Nobody is in an activity')
    end, 'activities: who is in which activity (reservations)')
  end

elseif CLIENT then
  ---------------------------------------------------------------------------
  -- client: mirror the server's reservations, show them on name tags and the scoreboard
  ---------------------------------------------------------------------------
  -- the mirror belongs to one connection: player ids are reused by the next server (which may not even run this
  -- addon), so it is dropped on disconnect and is only good for the cl.myId it was filled under
  local cl = require 'client.game'
  local mirroredFor = nil -- cl.myId the mirror was filled for
  local function ownMirror()
    if mirroredFor ~= cl.myId then reserve.byId, mirroredFor = {}, cl.myId end
  end
  hook.Add('ClientDisconnected', 'reserve', function() reserve.byId, mirroredFor = {}, nil end)

  local function readSet()
    local id = net.ReadUInt(16)
    local name = net.ReadString()
    local label = net.ReadString()
    local cur = reserve.byId[id]
    local p = player and player.GetByID and player.GetByID(id) or { id = id }
    if name == '' then
      reserve.byId[id] = nil
      if cur then hook.Run('PlayerUnreserved', p, cur.name, 'unreserve') end
    else
      reserve.byId[id] = { name = name, label = label, since = cur and cur.name == name and cur.since or now() }
      if not cur or cur.name ~= name or cur.label ~= label then
        hook.Run('PlayerReserved', p, name, nil, cur and cur.name or false)
      end
    end
  end
  net.Receive('reserve_set', function() ownMirror() readSet() end)
  net.Receive('reserve_full', function()
    reserve.byId, mirroredFor = {}, cl.myId
    for _ = 1, net.ReadUInt(16) do readSet() end
  end)

  hook.Add('PlayerActivity', 'reserve', function(p)
    if cl.state ~= 'connected' or mirroredFor ~= cl.myId then return end
    local e = reserve.byId[idOf(p) or -1]
    if e then return e.label end
  end)
end

return reserve
