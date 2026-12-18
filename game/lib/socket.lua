-- LuaSocket-style sockets on top of luajitsocket (pure LuaJIT FFI, no native module to build).
-- A subset of LuaSocket's core API, so most LuaSocket-style code works. Also available as `require 'socket'`.
--
--   local socket = require 'socket'
--   local server = assert(socket.bind('127.0.0.1', 27020))  -- listening TCP socket
--   server:settimeout(0)                                     -- non-blocking: poll it every frame/tick
--   local client = server:accept()                           -- nil, 'timeout' when nobody is waiting
--   local line, err, partial = client:receive('*l')          -- '*l' line, '*a' until closed, n bytes
--   client:send('hello\n')
--   local c = socket.tcp() c:settimeout(5) assert(c:connect('example.com', 80))
--   local u = socket.udp() u:setsockname('*', 0) u:sendto('ping', '127.0.0.1', 27021)
--   socket.select(recvt, sendt, timeout), socket.gettime(), socket.sleep(s), socket.dns.toip(host)
--
-- Timeouts: settimeout(nil or negative) blocks, settimeout(0) never blocks, settimeout(t) waits up to t seconds.
-- Errors are LuaSocket's strings: 'timeout', 'closed', or the OS error text.
-- Differences from LuaSocket: IPv4 only, no socket.http/smtp/ftp (use a non-blocking HTTP client instead),
-- receive patterns are '*l'/'l', '*a'/'a' and a byte count.
local ffi = require 'ffi'
local lj = require 'lib.thirdparty.ljsocket.ljsocket'

local socket = { _VERSION = 'LuaSocket-compatible (luajitsocket)', ljsocket = lj }

local function now()
  if lovr and lovr.timer then return lovr.timer.getTime() end
  return os.clock()
end

function socket.gettime() return now() end

if ffi.os == 'Windows' then
  ffi.cdef [[ void Sleep(unsigned long ms); ]]
  function socket.sleep(s) if s and s > 0 then ffi.C.Sleep(math.floor(s * 1000)) end end
else
  ffi.cdef [[ int usleep(unsigned int usec); ]]
  function socket.sleep(s) if s and s > 0 then ffi.C.usleep(math.floor(s * 1e6)) end end
end

-- ljsocket reports would-block as 'tryagain'
local function norm(err)
  if err == 'tryagain' then return 'timeout' end
  return err
end

-- wait until fd is readable/writable. Returns true, or nil, 'timeout'
local function wait(sock, what, timeout)
  if timeout and timeout < 0 then timeout = nil end
  local ms = timeout and math.floor(timeout * 1000) or -1
  local res, count = lj.poll({ sock }, { what }, ms)
  if not res then return nil, count end
  if count == 0 then return nil, 'timeout' end
  return true
end

---------------------------------------------------------------------------
-- TCP
---------------------------------------------------------------------------
local tcp = {}
tcp.__index = tcp
tcp.__tostring = function(self) return string.format('tcp{%s}: %s', self.kind, tostring(self.sock and self.sock.fd)) end

local function wrapTcp(sock, kind)
  sock:set_blocking(false) -- everything is non-blocking underneath; timeouts are done with poll
  return setmetatable({ sock = sock, kind = kind, timeout = nil, buffer = '', closed = false }, tcp)
end

function socket.tcp()
  local s, err = lj.create('inet', 'stream', 'tcp')
  if not s then return nil, err end
  return wrapTcp(s, 'master')
end
socket.tcp4 = socket.tcp

function tcp:settimeout(t, mode)
  if t ~= nil and t < 0 then t = nil end
  self.timeout = t
  return 1
end

function tcp:getfd() return self.sock.fd end
function tcp:dirty() return #self.buffer > 0 end

function tcp:setoption(name, value)
  local map = { keepalive = { 'keepalive', 'socket' }, reuseaddr = { 'reuseaddr', 'socket' },
    ['tcp-nodelay'] = { 'nodelay', 'tcp' } }
  local m = map[name]
  if not m then return nil, 'unsupported option ' .. tostring(name) end
  local ok, err = self.sock:set_option(m[1], value and true or false, m[2])
  if not ok then return nil, err end
  return 1
end

function tcp:bind(host, port)
  if host == '*' then host = '0.0.0.0' end
  self.sock:set_option('reuseaddr', true)
  local ok, err = self.sock:bind(host, port)
  if not ok then return nil, err end
  return 1
end

function tcp:listen(backlog)
  local ok, err = self.sock:listen(backlog or 32)
  if not ok then return nil, err end
  self.kind = 'server'
  return 1
end

function tcp:accept()
  local deadline = self.timeout and (now() + self.timeout)
  while true do
    local client, err = self.sock:accept()
    if client then return wrapTcp(client, 'client') end
    if err ~= 'tryagain' and err ~= 'timeout' then return nil, err end
    local left = deadline and (deadline - now()) or nil
    if left and left <= 0 then return nil, 'timeout' end
    local ok, werr = wait(self.sock, 'in', left)
    if not ok and werr ~= 'timeout' then return nil, werr end
  end
end

function tcp:connect(host, port)
  local ok, err = self.sock:connect(host, port)
  if not ok then return nil, norm(err) end
  self.kind = 'client'
  -- a non-blocking connect is in progress until the socket becomes writable
  if self.timeout == 0 then return 1 end
  local ready, werr = wait(self.sock, 'out', self.timeout)
  if not ready then return nil, werr end
  local connected = self.sock:is_connected()
  if not connected then return nil, 'connection refused' end
  return 1
end

function tcp:getpeername() return self.sock:get_peer_name() end
function tcp:getsockname() return self.sock:get_name() end

function tcp:close()
  if not self.closed then
    self.closed = true
    self.sock:close()
  end
  return 1
end

function tcp:shutdown() return self:close() end

-- send(data[, i[, j]]) -> last byte index sent | nil, err, last byte sent
function tcp:send(data, i, j)
  if self.closed then return nil, 'closed', 0 end
  i, j = i or 1, j or #data
  local sent = i - 1
  local deadline = self.timeout and (now() + self.timeout)
  while sent < j do
    local n, err = self.sock:send(data:sub(sent + 1, j))
    if n then
      sent = sent + n
    else
      err = norm(err)
      if err ~= 'timeout' then
        if err == 'closed' or err == nil then self:close() return nil, 'closed', sent end
        return nil, err, sent
      end
      local left = deadline and (deadline - now()) or nil
      if left and left <= 0 then return nil, 'timeout', sent end
      local ok, werr = wait(self.sock, 'out', left)
      if not ok and werr ~= 'timeout' then return nil, werr, sent end
    end
  end
  return sent
end

-- read whatever is available into the buffer. Returns true, or nil, err ('timeout' / 'closed')
local function fill(self, deadline)
  while true do
    local chunk, err = self.sock:receive(65536)
    if chunk then
      self.buffer = self.buffer .. chunk
      return true
    end
    err = norm(err)
    if err == 'closed' then self.closed = true return nil, 'closed' end
    if err ~= 'timeout' then return nil, err end
    local left = deadline and (deadline - now()) or nil
    if left and left <= 0 then return nil, 'timeout' end
    local ok, werr = wait(self.sock, 'in', left)
    if not ok and werr ~= 'timeout' then return nil, werr end
    if not ok and left then return nil, 'timeout' end
  end
end

-- receive(pattern[, prefix]) -> data | nil, err, partial
function tcp:receive(pattern, prefix)
  pattern = pattern or '*l'
  prefix = prefix or ''
  local deadline = self.timeout and (now() + self.timeout)
  if type(pattern) == 'number' then
    while #self.buffer < pattern do
      local ok, err = fill(self, deadline)
      if not ok then
        local partial = self.buffer
        if err == 'closed' or err ~= 'timeout' then self.buffer = '' else self.buffer = '' end
        return nil, err, prefix .. partial
      end
    end
    local out = self.buffer:sub(1, pattern)
    self.buffer = self.buffer:sub(pattern + 1)
    return prefix .. out
  end
  if pattern == '*l' or pattern == 'l' then
    while true do
      local nl = self.buffer:find('\n', 1, true)
      if nl then
        local line = self.buffer:sub(1, nl - 1):gsub('\r', '')
        self.buffer = self.buffer:sub(nl + 1)
        return prefix .. line
      end
      local ok, err = fill(self, deadline)
      if not ok then
        local partial = self.buffer
        self.buffer = ''
        return nil, err, prefix .. partial
      end
    end
  end
  if pattern == '*a' or pattern == 'a' then
    while true do
      local ok, err = fill(self, deadline)
      if not ok then
        local data = self.buffer
        self.buffer = ''
        if err == 'closed' then return prefix .. data end
        return nil, err, prefix .. data
      end
    end
  end
  error("bad receive pattern '" .. tostring(pattern) .. "'", 2)
end

---------------------------------------------------------------------------
-- UDP
---------------------------------------------------------------------------
local udp = {}
udp.__index = udp
udp.__tostring = function(self) return 'udp{' .. (self.peer and 'connected' or 'unconnected') .. '}: ' .. tostring(self.sock.fd) end

function socket.udp()
  local s, err = lj.create('inet', 'dgram', 'udp')
  if not s then return nil, err end
  s:set_blocking(false)
  return setmetatable({ sock = s, timeout = nil }, udp)
end
socket.udp4 = socket.udp

udp.settimeout = tcp.settimeout
udp.getfd = tcp.getfd
function udp:close() self.sock:close() return 1 end
function udp:getsockname() return self.sock:get_name() end

function udp:setsockname(host, port)
  if host == '*' then host = '0.0.0.0' end
  local ok, err = self.sock:bind(host, port)
  if not ok then return nil, err end
  return 1
end

local addrCache = {}
local function address(host, port)
  local key = tostring(host) .. ':' .. tostring(port)
  local a = addrCache[key]
  if not a then
    local err
    a, err = lj.find_first_address_info(host, port, nil, 'inet', 'dgram', 'udp')
    if not a then return nil, err end
    addrCache[key] = a
  end
  return a
end

function udp:setpeername(host, port)
  if host == '*' then self.peer = nil return 1 end
  local a, err = address(host, port)
  if not a then return nil, err end
  self.peer = a
  return 1
end

function udp:sendto(data, host, port)
  local a, err = address(host, port)
  if not a then return nil, err end
  local n, serr = self.sock:send_to(a, data)
  if not n then return nil, norm(serr) end
  return n
end

function udp:send(data)
  assert(self.peer, 'udp:send needs setpeername first')
  local n, err = self.sock:send_to(self.peer, data)
  if not n then return nil, norm(err) end
  return n
end

function udp:receivefrom(size)
  local deadline = self.timeout and (now() + self.timeout)
  while true do
    local data, info = self.sock:receive_from(size or 8192)
    if data then return data, info and info:get_ip(), info and info:get_port() end
    local err = norm(info)
    if err ~= 'timeout' then return nil, err end
    local left = deadline and (deadline - now()) or nil
    if left and left <= 0 then return nil, 'timeout' end
    local ok, werr = wait(self.sock, 'in', left)
    if not ok and werr ~= 'timeout' then return nil, werr end
  end
end

function udp:receive(size)
  local data, ip = self:receivefrom(size)
  return data, (not data) and ip or nil
end

---------------------------------------------------------------------------
-- helpers
---------------------------------------------------------------------------
function socket.bind(host, port, backlog)
  local s, err = socket.tcp()
  if not s then return nil, err end
  local ok
  ok, err = s:bind(host, port)
  if not ok then s:close() return nil, err end
  ok, err = s:listen(backlog)
  if not ok then s:close() return nil, err end
  return s
end

function socket.connect(host, port)
  local s, err = socket.tcp()
  if not s then return nil, err end
  local ok
  ok, err = s:connect(host, port)
  if not ok then s:close() return nil, err end
  return s
end

-- select(recvt, sendt[, timeout]) -> readable, writable, err
-- Each socket is polled on its own: ljsocket's per-socket poll flags are unreliable (its flags_to_table
-- tests with bit.bor), but the ready count is right. Waits in 1 ms steps until the timeout.
function socket.select(recvt, sendt, timeout)
  if timeout and timeout < 0 then timeout = nil end
  local deadline = timeout and (now() + timeout)
  while true do
    local readable, writable = {}, {}
    for _, s in ipairs(recvt or {}) do
      local ready = s.buffer and #s.buffer > 0
      if not ready then
        local _, count = lj.poll({ s.sock }, { 'in' }, 0)
        ready = (tonumber(count) or 0) > 0
      end
      if ready then readable[#readable + 1] = s readable[s] = true end
    end
    for _, s in ipairs(sendt or {}) do
      local _, count = lj.poll({ s.sock }, { 'out' }, 0)
      if (tonumber(count) or 0) > 0 then writable[#writable + 1] = s writable[s] = true end
    end
    if #readable > 0 or #writable > 0 then return readable, writable end
    if deadline and now() >= deadline then return readable, writable, 'timeout' end
    socket.sleep(0.001)
  end
end

socket.dns = {}
function socket.dns.toip(host)
  local info, err = lj.find_first_address_info(host, nil, nil, 'inet', 'stream', 'tcp')
  if not info then return nil, err end
  return info:get_ip()
end
function socket.dns.gethostname()
  return os.getenv('COMPUTERNAME') or os.getenv('HOSTNAME') or 'localhost'
end

return socket
