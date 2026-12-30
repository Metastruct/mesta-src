-- Garry's Mod style net library (global `net`), shared by server and client.
--
--   util.AddNetworkString('my_msg')          server: register a message name (clients get the id)
--   net.Receive('my_msg', function(len, ply) local s = net.ReadString() end)   len in bits; ply = sender (server)
--   net.Start('my_msg') net.WriteString('hi') net.Send(ply) / net.Broadcast() / net.SendOmit(ply) / net.SendToServer()
--
-- Compared to GMod: messages are byte aligned (WriteUInt(v, 3) uses one byte, WriteBool one byte),
-- strings are length prefixed (may contain \0), max message size is 64 KB, net.Start(name, true) sends unreliable.
-- Hooks and safety from Metastruct's net.lua extension:
--   hook "net.Start"(name), "net.Send"(targets), "net.Broadcast", "net.SendOmit"(omit), "net.SendToServer"
--     (only when net.need_hooks is true, like the original)
--   hook "netincoming"(name, len, ply, func): return false to drop the message
--   net.ReceiveSafe(name, func, keepOnError): the receiver is removed when it errors or leaves data unread
--   unknown and unhandled messages are logged at most every 30 s per name (net.hide_errors silences them)
-- Debugging: net_debug 1 logs every message sent and received (shared/netdebug.lua: quiet period, filter)
local buf = require 'lib.buf'
local netdebug = require 'shared.netdebug' -- net_debug convar: log messages
local crash = require 'lib.crash'

local net = {}
_G.net = net
util = util or {}

net.MAX_SIZE = 65533
net.need_hooks = false
net.hide_errors = false
net.Receivers = {}
net.SafeReceivers = {}

-- name <-> id table. The server assigns ids; clients learn them from the server.
net.names = {}      -- id -> name
net.ids = {}        -- lowercase name -> id

-- set by the realm: net.transport = { send = fn(targets|nil, data, unreliable), toServer = fn(data, unreliable),
--   player = fn(id) -> player, playerId = fn(player) -> id, onNewString = fn(id, name) (server), header = number }
net.transport = nil

local writer = buf.writer(1024)
local started, startedName, startedUnreliable
local reader, readStart
local lastError = {}
local lastNoted -- the message in the newest breadcrumb: cursors and strokes come many times in a row

local function now() return lovr and lovr.timer and lovr.timer.getTime() or os.clock() end

local function errorNoHalt(msg)
  if ErrorNoHalt then ErrorNoHalt(msg) else print(msg) end
end

local function throttled(name, msg)
  if net.hide_errors then return end
  local t = now()
  if t - (lastError[name] or -1e9) > 30 then
    lastError[name] = t
    print('[Net] ' .. msg)
  end
end

---------------------------------------------------------------------------
-- string table
---------------------------------------------------------------------------
function net.AddNetworkString(name)
  assert(type(name) == 'string' and name ~= '', 'network string must be a non-empty string')
  local key = name:lower()
  local id = net.ids[key]
  if id then return id end
  assert(SERVER, 'util.AddNetworkString is server only')
  id = #net.names + 1
  assert(id <= 65535, 'too many network strings')
  net.names[id] = name
  net.ids[key] = id
  if net.transport and net.transport.onNewString then net.transport.onNewString(id, name) end
  return id
end
util.AddNetworkString = net.AddNetworkString

-- client: the server told us a name
function net.SetNetworkString(id, name)
  net.names[id] = name
  net.ids[name:lower()] = id
end

function net.Reset()
  net.names, net.ids = {}, {}
end

function util.NetworkStringToID(name) return net.ids[tostring(name):lower()] or 0 end
function util.NetworkIDToString(id) return net.names[id] end

---------------------------------------------------------------------------
-- receiving
---------------------------------------------------------------------------
function net.Receive(name, func)
  net.Receivers[name:lower()] = func
end

function net.ReceiveSafe(name, func, keepOnError)
  net.SafeReceivers[name:lower()] = keepOnError == true
  if func then net.Receive(name, func) end
end

function net.GetTable() return net.Receivers end

function net.BytesLeft()
  if not reader then return nil end
  local n = reader:remaining()
  return n, n * 8
end

function net.BytesWritten()
  if not started then return nil end
  return writer.len - 3, (writer.len - 3) * 8
end

-- called by the realm with the payload after the message header (id u16 + data); ply = sender on the server
function net.Incoming(data, ply)
  local r = buf.reader(data)
  if r:remaining() < 2 then return end
  local id = r:u16()
  local name = net.names[id]
  if not name then
    throttled('#' .. id, string.format('Received unknown message id %d%s', id, ply and (' from ' .. tostring(ply.name or ply)) or ''))
    return
  end
  local key = name:lower()
  local func = net.Receivers[key]
  local len = r:remaining() * 8
  netdebug.netIn(name, len / 8, ply)
  if hook and hook.Call('netincoming', nil, name, len, ply, func) == false then return end
  if not func then
    throttled(name, string.format("Received message '%s' with no handler. Len %dB%s", name, len / 8,
      ply and (' From: ' .. tostring(ply.name or ply)) or ''))
    return
  end
  local prevReader = reader
  reader = r
  if name ~= lastNoted then
    lastNoted = name
    crash.note('net', name)
  end
  local call0 = crash.now[crash.CALL]
  crash.now[crash.CALL] = crash.label(name)
  local ok, err = xpcall(func, debug.traceback, len, ply)
  crash.now[crash.CALL] = call0
  local left = r:remaining()
  reader = prevReader
  local safe = net.SafeReceivers[key]
  local who = ply and (' for ' .. tostring(ply.name or ply)) or ''
  if not ok then
    if safe == false then net.Receivers[key] = nil end
    if not net.hide_errors then errorNoHalt(string.format("Net message '%s'%s ERROR: %s", name, who, tostring(err))) end
  elseif safe ~= nil and left > 0 then
    if safe == false then net.Receivers[key] = nil end
    errorNoHalt(string.format("Net message '%s' not fully consumed%s: %d bytes left", name, who, left))
  end
end

---------------------------------------------------------------------------
-- sending
---------------------------------------------------------------------------
function net.Start(name, unreliable)
  if started then
    errorNoHalt(string.format('[NET] Net message %q was never sent!', tostring(startedName)))
  end
  local id = net.ids[tostring(name):lower()]
  if not id then
    error(string.format('Call util.AddNetworkString(%q) before net.Start', tostring(name)), 2)
  end
  if net.need_hooks and hook then hook.Run('net.Start', name, unreliable) end
  writer:reset()
  writer:u8(net.transport and net.transport.header or 0)
  writer:u16(id)
  started, startedName, startedUnreliable = true, name, unreliable and true or false
  return true
end

function net.Abort() started = false end

local function finish()
  assert(started, 'net.Start was not called')
  started = false
  if writer.len > net.MAX_SIZE then
    error(string.format('net message %q too big (%d bytes, max %d)', tostring(startedName), writer.len, net.MAX_SIZE), 3)
  end
  return writer:tostring(), startedUnreliable
end

local function players(targets)
  if targets == nil then return {} end
  if type(targets) == 'table' and targets[1] == nil and (targets.id or targets.peer) then return { targets } end
  return targets
end

function net.Send(targets)
  assert(SERVER, 'net.Send is server only')
  local name = startedName
  local data, unreliable = finish()
  local list = players(targets)
  netdebug.netOut(name, #data - 3, list)
  if net.need_hooks then hook.Run('net.Send', list) end
  net.transport.send(list, data, unreliable)
end

function net.Broadcast()
  assert(SERVER, 'net.Broadcast is server only')
  local name = startedName
  local data, unreliable = finish()
  if netdebug.level() > 0 then netdebug.netOut(name, #data - 3, nil, #net.transport.all()) end
  if net.need_hooks then hook.Run('net.Broadcast') end
  net.transport.send(nil, data, unreliable)
end

function net.SendOmit(omit)
  assert(SERVER, 'net.SendOmit is server only')
  local data, unreliable = finish()
  if net.need_hooks then hook.Run('net.SendOmit', omit) end
  local skip = {}
  for _, p in ipairs(players(omit)) do skip[p] = true end
  local list = {}
  for _, p in ipairs(net.transport.all()) do if not skip[p] then list[#list + 1] = p end end
  netdebug.netOut(startedName, #data - 3, list)
  net.transport.send(list, data, unreliable)
end

function net.SendToServer()
  assert(not SERVER, 'net.SendToServer is client only')
  local name = startedName
  local data, unreliable = finish()
  netdebug.netOut(name, #data - 3, 'server')
  if net.need_hooks then hook.Run('net.SendToServer') end
  net.transport.toServer(data, unreliable)
end

---------------------------------------------------------------------------
-- writing / reading
---------------------------------------------------------------------------
local function checkStarted() if not started then error('net.Start was not called', 3) end end
local function checkReading() if not reader then error('not reading a net message', 3) end end

local function bytesFor(bits)
  bits = math.floor(bits or 32)
  assert(bits >= 1 and bits <= 32, 'bits must be 1..32')
  return math.ceil(bits / 8), bits
end

function net.WriteUInt(v, bits)
  checkStarted()
  local n, b = bytesFor(bits)
  v = math.floor(tonumber(v) or 0) % (2 ^ b)
  for _ = 1, n do
    writer:u8(v % 256)
    v = math.floor(v / 256)
  end
end

function net.ReadUInt(bits)
  checkReading()
  local n, b = bytesFor(bits)
  local v, mul = 0, 1
  for _ = 1, n do
    v = v + reader:u8() * mul
    mul = mul * 256
  end
  return v % (2 ^ b) -- a peer can't send values outside the bit range
end

function net.WriteInt(v, bits)
  local _, b = bytesFor(bits)
  v = math.floor(tonumber(v) or 0)
  if v < 0 then v = v + 2 ^ b end
  net.WriteUInt(v, b)
end

function net.ReadInt(bits)
  local _, b = bytesFor(bits)
  local v = net.ReadUInt(b)
  if v >= 2 ^ (b - 1) then v = v - 2 ^ b end
  return v
end

function net.WriteBit(v) checkStarted() writer:u8((v == true or v == 1) and 1 or 0) end
function net.ReadBit() checkReading() return reader:u8() ~= 0 and 1 or 0 end
net.WriteBool = net.WriteBit
function net.ReadBool() return net.ReadBit() == 1 end

function net.WriteFloat(v) checkStarted() writer:f32(v) end
function net.ReadFloat() checkReading() return reader:f32() end
function net.WriteDouble(v) checkStarted() writer:f64(v) end
function net.ReadDouble() checkReading() return reader:f64() end

function net.WriteString(s)
  checkStarted()
  s = tostring(s)
  if #s > 65535 then error('net.WriteString: string longer than 65535 bytes', 2) end
  writer:str(s)
end
function net.ReadString() checkReading() return reader:str() end

function net.WriteData(s, len)
  checkStarted()
  s = tostring(s)
  len = math.min(math.floor(tonumber(len) or #s), #s)
  if len < 0 or len > 65535 then error('net.WriteData: length must be 0..65535', 2) end
  writer:u16(len)
  writer:raw(s, len)
end
function net.ReadData(len)
  checkReading()
  local n = reader:u16()
  local s = reader:rawstr(n)
  return len and s:sub(1, len) or s
end

function net.WriteVector(v) checkStarted() writer:f32(v[1] or v.x) writer:f32(v[2] or v.y) writer:f32(v[3] or v.z) end
function net.ReadVector() checkReading() local x, y, z = reader:f32(), reader:f32(), reader:f32() return { x, y, z } end
net.WriteNormal, net.ReadNormal = net.WriteVector, net.ReadVector
function net.WriteAngle(a) checkStarted() writer:f32(a[1] or a.p) writer:f32(a[2] or a.y) writer:f32(a[3] or a.r) end
function net.ReadAngle() checkReading() local p, y, r = reader:f32(), reader:f32(), reader:f32() return { p, y, r } end

function net.WriteColor(c, alpha)
  local r, g, b, a = c.r or c[1], c.g or c[2], c.b or c[3], c.a or c[4] or 255
  net.WriteUInt(r, 8) net.WriteUInt(g, 8) net.WriteUInt(b, 8)
  if alpha ~= false then net.WriteUInt(a, 8) end
end
function net.ReadColor(alpha)
  local r, g, b = net.ReadUInt(8), net.ReadUInt(8), net.ReadUInt(8)
  local a = alpha ~= false and net.ReadUInt(8) or 255
  return Color and Color(r, g, b, a) or { r, g, b, a }
end

function net.WritePlayer(p)
  local id = p and net.transport and net.transport.playerId(p) or 0
  net.WriteUInt(id, 16)
end
function net.ReadPlayer()
  local id = net.ReadUInt(16)
  if id == 0 then return nil end
  return net.transport and net.transport.player(id)
end
net.WriteEntity, net.ReadEntity = net.WritePlayer, net.ReadPlayer

-- typed values (WriteType / WriteTable), like GMod: nil, string, number, table, bool, vector, color
local readTable -- defined below WriteTable
local T_NIL, T_STRING, T_NUMBER, T_TABLE, T_BOOL, T_VECTOR, T_COLOR = 0, 4, 3, 5, 1, 10, 255

-- only real Color() objects (lib/log.lua gives them a metatable) are sent as colors; other tables as tables
local COLOR_META = require('lib.log').ColorMeta
local function isColor(v) return type(v) == 'table' and getmetatable(v) == COLOR_META end

function net.WriteType(v)
  local t = type(v)
  if v == nil then net.WriteUInt(T_NIL, 8)
  elseif t == 'string' then net.WriteUInt(T_STRING, 8) net.WriteString(v)
  elseif t == 'number' then net.WriteUInt(T_NUMBER, 8) net.WriteDouble(v)
  elseif t == 'boolean' then net.WriteUInt(T_BOOL, 8) net.WriteBool(v)
  elseif isColor(v) then net.WriteUInt(T_COLOR, 8) net.WriteColor(v)
  elseif t == 'table' then net.WriteUInt(T_TABLE, 8) net.WriteTable(v)
  else error("net.WriteType: Couldn't write " .. t, 2) end
end

function net.ReadType(typeid)
  typeid = typeid or net.ReadUInt(8)
  if typeid == T_NIL then return nil
  elseif typeid == T_STRING then return net.ReadString()
  elseif typeid == T_NUMBER then return net.ReadDouble()
  elseif typeid == T_BOOL then return net.ReadBool()
  elseif typeid == T_TABLE then return readTable()
  elseif typeid == T_VECTOR then return net.ReadVector()
  elseif typeid == T_COLOR then return net.ReadColor()
  end
  error('net.ReadType: unknown type id ' .. tostring(typeid), 2)
end

local MAX_DEPTH = 32

local function writeTable(tab, depth)
  if depth > MAX_DEPTH then error('net.WriteTable: table nested too deep (cycle?)', depth + 2) end
  for k, v in pairs(tab) do
    net.WriteType(k)
    if type(v) == 'table' and not isColor(v) then
      net.WriteUInt(T_TABLE, 8)
      writeTable(v, depth + 1)
    else
      net.WriteType(v)
    end
  end
  net.WriteType(nil)
end

-- GMod signature: WriteTable(tab, sequential). sequential = only the array part, without keys.
function net.WriteTable(tab, sequential)
  checkStarted()
  if sequential then
    net.WriteUInt(#tab, 32)
    for i = 1, #tab do net.WriteType(tab[i]) end
  else
    writeTable(tab, 1)
  end
end

local readDepth = 0
function readTable()
  readDepth = readDepth + 1
  if readDepth > MAX_DEPTH then readDepth = 0 error('net.ReadTable: table nested too deep', 3) end
  local tab = {}
  while true do
    local k = net.ReadType()
    if k == nil then break end
    tab[k] = net.ReadType()
  end
  readDepth = readDepth - 1
  return tab
end

function net.ReadTable(sequential)
  checkReading()
  if sequential then
    local n = net.ReadUInt(32)
    if n > reader:remaining() then error('net.ReadTable: bad length', 2) end
    local tab = {}
    for i = 1, n do tab[i] = net.ReadType() end
    return tab
  end
  readDepth = 0
  return readTable()
end

return net
