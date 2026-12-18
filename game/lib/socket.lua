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
-- With settimeout(0), connect() returns nil, 'timeout' while connecting; call it again (or select for writing) until it returns 1.
-- Errors are LuaSocket's strings: 'timeout', 'closed', or the OS error text.
-- Differences from LuaSocket: IPv4 only, no socket.http/smtp/ftp (LÖVR's `http` plugin does HTTP(S) requests),
-- receive patterns are '*l'/'l', '*a'/'a' and a byte count.
-- ljsocket's own socket methods are only used for create/bind/listen/accept/connect/names; reads, writes and polling
-- go straight to its raw syscall wrappers (its high-level receive allocates 64 KB per call, closes UDP sockets on
-- Windows ICMP errors and reports ETIMEDOUT as "try again").
local ffi = require 'ffi'
local lj = require 'lib.thirdparty.ljsocket.ljsocket'
local S = lj.socket

local socket = { _VERSION = 'LuaSocket-compatible (luajitsocket)', ljsocket = lj }

local OS = ffi.os
local WIN = OS == 'Windows'

---------------------------------------------------------------------------
-- errno: which errors mean "would block" and which mean the connection is gone
---------------------------------------------------------------------------
local E
if WIN then
  E = { again = { [10035] = true }, isconn = 10056,
    closed = { [10054] = true, [10053] = true, [10057] = true, [10058] = true, [10050] = true, [10052] = true, [10060] = true } }
elseif OS == 'OSX' then
  E = { again = { [35] = true }, isconn = 56,
    closed = { [54] = true, [53] = true, [32] = true, [57] = true, [58] = true, [60] = true } }
else -- Linux
  E = { again = { [11] = true }, isconn = 106,
    closed = { [104] = true, [103] = true, [32] = true, [107] = true, [108] = true, [110] = true } }
end
local SEND_FLAGS = (not WIN and lj.e.MSG_NOSIGNAL) or 0
local SOL_SOCKET = (WIN or OS == 'OSX') and 0xffff or 1
local SO_ERROR = (WIN or OS == 'OSX') and 0x1007 or 4

---------------------------------------------------------------------------
-- time
---------------------------------------------------------------------------
local function cdef(s) pcall(ffi.cdef, s) end -- other code may have declared the same functions

local monotonic, epoch
if WIN then
  cdef [[ uint64_t GetTickCount64(void); ]]
  cdef [[ void GetSystemTimeAsFileTime(uint64_t *t); ]]
  cdef [[ void Sleep(unsigned long ms); ]]
  local ft = ffi.new('uint64_t[1]')
  monotonic = function() return tonumber(ffi.C.GetTickCount64()) / 1000 end
  epoch = function()
    ffi.C.GetSystemTimeAsFileTime(ft)
    return tonumber(ft[0]) / 1e7 - 11644473600
  end
  function socket.sleep(s) if s and s > 0 then ffi.C.Sleep(math.floor(s * 1000)) end end
else
  cdef [[ typedef struct { long tv_sec; long tv_nsec; } mesta_timespec; ]]
  cdef [[ int clock_gettime(int clk, mesta_timespec *ts); ]]
  cdef [[ int usleep(unsigned int usec); ]]
  local ts = ffi.new('mesta_timespec')
  local MONO = OS == 'OSX' and 6 or 1
  monotonic = function() ffi.C.clock_gettime(MONO, ts) return tonumber(ts.tv_sec) + tonumber(ts.tv_nsec) * 1e-9 end
  epoch = function() ffi.C.clock_gettime(0, ts) return tonumber(ts.tv_sec) + tonumber(ts.tv_nsec) * 1e-9 end
  function socket.sleep(s) if s and s > 0 then ffi.C.usleep(math.floor(s * 1e6)) end end
end
local now = monotonic

function socket.gettime() return epoch() end -- seconds since 1970, like LuaSocket

---------------------------------------------------------------------------
-- helpers
---------------------------------------------------------------------------
-- wait until readable ('in') or writable ('out'). Returns true, or nil, 'timeout' / error.
-- ljsocket's per-socket poll flags are unreliable (its flags_to_table tests with bit.bor); the ready count is right.
local function wait(sock, what, timeout)
  if timeout and timeout < 0 then timeout = nil end
  local ms = timeout and math.max(0, math.floor(timeout * 1000)) or -1
  local res, count = lj.poll({ sock }, { what }, ms)
  if not res then return nil, count end
  if (tonumber(count) or 0) == 0 then return nil, 'timeout' end
  return true
end

local function remaining(deadline)
  if not deadline then return nil end
  return math.max(0, deadline - now())
end

-- closes the fd when a socket object is garbage collected without close()
local function guard(obj)
  local proxy = newproxy(true)
  local fd = obj.fd
  getmetatable(proxy).__gc = function() if not obj.fdclosed then obj.fdclosed = true S.close(fd) end end
  obj._gc = proxy
end

local RECV_SIZE = 65536
local rbuf = ffi.new('char[?]', RECV_SIZE)

-- sockaddr pointer type (anonymous in ljsocket): take it from a numeric lookup
local SOCKADDR_PTR
do
  local info = assert(lj.find_first_address_info('127.0.0.1', '0', nil, 'inet', 'dgram', 'udp'))
  SOCKADDR_PTR = ffi.typeof(info.addrinfo.ai_addr)
end

-- IPv4 sockaddr bytes: family, port (big endian), address. macOS has a length byte first.
local function sockaddrBytes(ip, port)
  local a, b, c, d = tostring(ip):match('^(%d+)%.(%d+)%.(%d+)%.(%d+)$')
  if not a then return nil end
  local buf = ffi.new('uint8_t[16]')
  if OS == 'OSX' then buf[0], buf[1] = 16, 2 else buf[0], buf[1] = 2, 0 end
  buf[2], buf[3] = bit.rshift(port, 8), bit.band(port, 0xff)
  buf[4], buf[5], buf[6], buf[7] = tonumber(a), tonumber(b), tonumber(c), tonumber(d)
  return buf
end

local function parseSockaddr(buf)
  return string.format('%d.%d.%d.%d', buf[4], buf[5], buf[6], buf[7]), buf[2] * 256 + buf[3]
end

-- address for sendto: numeric IPs are built directly, names are resolved and cached (bounded)
local addrCache, addrCount = {}, 0
local function address(host, port)
  port = tonumber(port)
  if not port then return nil, 'bad port' end
  if host == '*' or host == 'localhost' then host = '127.0.0.1' end
  local direct = sockaddrBytes(host, port)
  if direct then return direct end
  local key = tostring(host) .. ':' .. port
  local a = addrCache[key]
  if not a then
    local info, err = lj.find_first_address_info(host, tostring(port), nil, 'inet', 'dgram', 'udp')
    if not info then return nil, err end
    a = sockaddrBytes(info:get_ip(), port)
    if not a then return nil, 'not an IPv4 address' end
    if addrCount >= 256 then addrCache, addrCount = {}, 0 end
    addrCache[key], addrCount = a, addrCount + 1
  end
  return a
end

---------------------------------------------------------------------------
-- TCP
---------------------------------------------------------------------------
local tcp = {}
tcp.__index = tcp
tcp.__tostring = function(self) return string.format('tcp{%s}: %s', self.kind, tostring(self.fd)) end

local function wrapTcp(sock, kind)
  sock:set_blocking(false) -- everything is non-blocking underneath; timeouts are done with poll
  local obj = setmetatable({ sock = sock, fd = sock.fd, kind = kind, timeout = nil, buffer = '',
    eof = false, fdclosed = false }, tcp)
  guard(obj)
  return obj
end

function socket.tcp()
  local s, err = lj.create('inet', 'stream', 'tcp')
  if not s then return nil, err end
  return wrapTcp(s, 'master')
end
socket.tcp4 = socket.tcp

function tcp:settimeout(t)
  if t ~= nil and t < 0 then t = nil end
  self.timeout = t
  return 1
end

function tcp:getfd() return self.fd end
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
  -- POSIX: rebind right after a restart (TIME_WAIT). Not on Windows, where SO_REUSEADDR lets another process
  -- bind the same port and steal connections.
  if not WIN then self.sock:set_option('reuseaddr', true) end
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
  if self.fdclosed then return nil, 'closed' end
  local deadline = self.timeout and (now() + self.timeout)
  while true do
    local client, err = self.sock:accept()
    if client then return wrapTcp(client, 'client') end
    if err ~= 'tryagain' and err ~= 'timeout' then return nil, err end
    local left = remaining(deadline)
    if left == 0 then return nil, 'timeout' end
    local ok, werr = wait(self.sock, 'in', left)
    if not ok and werr ~= 'timeout' then return nil, werr end
  end
end

local ival, ilen = ffi.new('int[1]'), ffi.new('uint32_t[1]')
local function socketError(fd)
  ilen[0] = 4
  local ok, err = S.getsockopt(fd, SOL_SOCKET, SO_ERROR, ival, ilen)
  if not ok then return err end
  if ival[0] == 0 then return nil end
  return (S.lasterror(ival[0]))
end

-- finish a connect in progress: 1 when connected, nil, 'timeout' while still connecting, or nil, error
local function finishConnect(self, timeout)
  local ok, err = wait(self.sock, 'out', timeout)
  if not ok then return nil, err end
  self.connecting = nil
  local serr = socketError(self.fd)
  if serr then return nil, serr end
  self.kind = 'client'
  return 1
end

function tcp:connect(host, port)
  if self.fdclosed then return nil, 'closed' end
  if self.connecting then return finishConnect(self, self.timeout) end
  local ok, err, num = self.sock:connect(host, port)
  if not ok then
    if num == E.isconn then self.kind = 'client' return 1 end
    return nil, err
  end
  self.connecting = true -- non-blocking: in progress (ljsocket returns true for EINPROGRESS/EWOULDBLOCK)
  return finishConnect(self, self.timeout)
end

function tcp:getpeername() return self.sock:get_peer_name() end
function tcp:getsockname() return self.sock:get_name() end

function tcp:close()
  if not self.fdclosed then
    self.fdclosed = true
    S.close(self.fd)
  end
  return 1
end

-- shutdown('send' | 'receive' | 'both'): half-close; the socket stays open until close()
function tcp:shutdown(how)
  if self.fdclosed then return nil, 'closed' end
  local h = ({ receive = 0, send = 1, both = 2 })[how or 'both'] or 2
  local ok, err = S.shutdown(self.fd, h)
  if not ok then return nil, err end
  return 1
end

-- send(data[, i[, j]]) -> index of the last byte sent | nil, err, index of the last byte sent
function tcp:send(data, i, j)
  data = tostring(data)
  i, j = i or 1, j or #data
  if i < 0 then i = #data + i + 1 end
  if j < 0 then j = #data + j + 1 end
  i, j = math.max(i, 1), math.min(j, #data)
  local sent = i - 1
  if self.fdclosed then return nil, 'closed', sent end
  local ptr = ffi.cast('const char*', data)
  local deadline = self.timeout and (now() + self.timeout)
  while sent < j do
    local n, err, num = S.send(self.fd, ptr + sent, j - sent, SEND_FLAGS)
    if n then
      sent = sent + n
    elseif E.again[num] then
      local left = remaining(deadline)
      if left == 0 then return nil, 'timeout', sent end
      local ok, werr = wait(self.sock, 'out', left)
      if not ok and werr ~= 'timeout' then return nil, werr, sent end
    elseif E.closed[num] then
      self.eof = true
      return nil, 'closed', sent
    else
      return nil, err, sent
    end
  end
  return sent
end

-- read what is available into the buffer. Returns true, or nil, 'timeout' / 'closed' / error
local function fill(self, deadline)
  if self.eof or self.fdclosed then return nil, 'closed' end
  while true do
    local n, err, num = S.recv(self.fd, rbuf, RECV_SIZE, 0)
    if n and n > 0 then
      self.buffer = self.buffer .. ffi.string(rbuf, n)
      return true
    elseif n == 0 then
      self.eof = true -- the peer closed its side; the fd stays open until close()
      return nil, 'closed'
    elseif E.again[num] then
      local left = remaining(deadline)
      if left == 0 then return nil, 'timeout' end
      local ok, werr = wait(self.sock, 'in', left)
      if not ok and werr ~= 'timeout' then return nil, werr end
      if not ok and left then return nil, 'timeout' end
    elseif E.closed[num] then
      self.eof = true
      return nil, 'closed'
    else
      return nil, err
    end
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
        self.buffer = ''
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
udp.__tostring = function(self) return 'udp{' .. (self.peer and 'connected' or 'unconnected') .. '}: ' .. tostring(self.fd) end

local disableConnReset
if WIN then
  -- without this, an ICMP "port unreachable" makes the next recvfrom fail with WSAECONNRESET
  cdef [[ int WSAIoctl(uint64_t s, uint32_t code, void *inbuf, uint32_t inlen, void *outbuf, uint32_t outlen,
    uint32_t *returned, void *overlapped, void *completion); ]]
  local ws2 = ffi.load('ws2_32')
  local SIO_UDP_CONNRESET = 0x9800000C
  disableConnReset = function(fd)
    local off, ret = ffi.new('int[1]', 0), ffi.new('uint32_t[1]')
    pcall(function() ws2.WSAIoctl(ffi.cast('uint64_t', fd), SIO_UDP_CONNRESET, off, 4, nil, 0, ret, nil, nil) end)
  end
end

function socket.udp()
  local s, err = lj.create('inet', 'dgram', 'udp')
  if not s then return nil, err end
  s:set_blocking(false)
  if disableConnReset then disableConnReset(s.fd) end
  local obj = setmetatable({ sock = s, fd = s.fd, timeout = nil, fdclosed = false }, udp)
  guard(obj)
  return obj
end
socket.udp4 = socket.udp

udp.settimeout = tcp.settimeout
udp.getfd = tcp.getfd
udp.close = tcp.close

function udp:getsockname() return self.sock:get_name() end

function udp:setsockname(host, port)
  if host == '*' then host = '0.0.0.0' end
  local ok, err = self.sock:bind(host, port)
  if not ok then return nil, err end
  return 1
end

function udp:setpeername(host, port)
  if host == '*' then self.peer = nil return 1 end
  local a, err = address(host, port)
  if not a then return nil, err end
  self.peer = a
  return 1
end

local function sendto(self, data, a)
  if self.fdclosed then return nil, 'closed' end
  data = tostring(data)
  local n, err, num = S.sendto(self.fd, data, #data, SEND_FLAGS, ffi.cast(SOCKADDR_PTR, a), 16)
  if n then return n end
  if E.again[num] then return nil, 'timeout' end
  return nil, err
end

function udp:sendto(data, host, port)
  local a, err = address(host, port)
  if not a then return nil, err end
  return sendto(self, data, a)
end

function udp:send(data)
  assert(self.peer, 'udp:send needs setpeername first')
  return sendto(self, data, self.peer)
end

local fromBuf = ffi.new('uint8_t[16]')
local fromLen = ffi.new('unsigned int[1]')

-- receivefrom([size]) -> data, ip, port | nil, err. Zero-length datagrams return ''.
function udp:receivefrom(size)
  if self.fdclosed then return nil, 'closed' end
  size = math.min(size or 8192, RECV_SIZE)
  local deadline = self.timeout and (now() + self.timeout)
  while true do
    fromLen[0] = 16
    local n, err, num = S.recvfrom(self.fd, rbuf, size, 0, ffi.cast(SOCKADDR_PTR, fromBuf), fromLen)
    if n then
      local ip, port = parseSockaddr(fromBuf)
      return ffi.string(rbuf, n), ip, port
    end
    if E.again[num] or E.closed[num] then -- closed: a stray ICMP error; there is no connection to lose
      local left = remaining(deadline)
      if left == 0 then return nil, 'timeout' end
      local ok, werr = wait(self.sock, 'in', left)
      if not ok and werr ~= 'timeout' then return nil, werr end
      if not ok and left then return nil, 'timeout' end
    else
      return nil, err
    end
  end
end

function udp:receive(size)
  local data, err = self:receivefrom(size)
  if not data then return nil, err end
  return data
end

---------------------------------------------------------------------------
-- module functions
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
-- Each socket is polled on its own (see wait); waits in 1 ms steps until the timeout.
function socket.select(recvt, sendt, timeout)
  if timeout and timeout < 0 then timeout = nil end
  local deadline = timeout and (now() + timeout)
  while true do
    local readable, writable = {}, {}
    for _, s in ipairs(recvt or {}) do
      local ready = (s.buffer and #s.buffer > 0) or s.eof
      if not ready and not s.fdclosed then ready = wait(s.sock, 'in', 0) end
      if ready then readable[#readable + 1] = s readable[s] = true end
    end
    for _, s in ipairs(sendt or {}) do
      if not s.fdclosed and wait(s.sock, 'out', 0) then writable[#writable + 1] = s writable[s] = true end
    end
    if #readable > 0 or #writable > 0 then return readable, writable end
    if deadline and now() >= deadline then return readable, writable, 'timeout' end
    socket.sleep(0.001)
  end
end

socket.dns = {}
function socket.dns.toip(host)
  if sockaddrBytes(host, 0) then return host end
  local info, err = lj.find_first_address_info(host, '0', nil, 'inet', 'stream', 'tcp')
  if not info then return nil, err end
  return info:get_ip()
end
function socket.dns.gethostname()
  return os.getenv('COMPUTERNAME') or os.getenv('HOSTNAME') or 'localhost'
end

return socket
