-- MCP bridge: a debug port that lets local tools (tools/mcp/mesta_mcp.py, an MCP server for AI coding agents)
-- look inside a running client or server: run Lua and get the results back as JSON, run console commands,
-- take screenshots. Delete this addon folder to remove it.
--
-- Listens on 127.0.0.1 only, on the first free TCP port from 27040 (debugport_port), and writes
--   <save dir>/debugport/<role>-<pid>.json  { role, pid, port, token, name, log, started }
-- which is how tools find it. Every request needs "Authorization: Bearer <token>"; the token is random per
-- run and only readable through that file, so only your own user account can use the port. Requests that
-- carry an Origin header (browsers) are refused. Turn it off with debugport 0 on the command line
-- (+debugport 0) or in autoexec.cfg; it starts on the first Think (client) / Tick (server) after startup.
--
--   POST /lua      { "code": "..." }     -> { ok, results = [json-safe values], output = printed text }
--   POST /command  { "command": "..." }  -> { ok, output = console lines printed while it ran }
--   POST /screenshot (client)            -> { ok, path } once the next frame is saved
--   GET  /info                           -> the same table as the discovery file, without the token
-- Non-blocking, polled every frame (client Think) or server tick (Tick); one request per connection.
local ffi = require 'ffi'
local socket = require 'socket'
local json = require 'lib.json'

local enabled = con.var({ name = 'debugport', default = 1, help = 'Local debug port for tools / MCP (127.0.0.1 only, token protected; read at startup)' })
local basePort = con.var({ name = 'debugport_port', default = 27040, help = 'First TCP port the debug port tries (then the next 29)' })

mcp_bridge = mcp_bridge or { clients = {}, handlers = {}, info = nil }
local dp = mcp_bridge

local MAX_REQUEST = 256 * 1024
local TIMEOUT = 30 -- a screenshot request waits for the next frame
local MAX_CLIENTS = 8

---------------------------------------------------------------------------
-- helpers
---------------------------------------------------------------------------
local function pid()
  if ffi.os == 'Windows' then
    pcall(ffi.cdef, 'unsigned long GetCurrentProcessId(void);')
    return tonumber(ffi.C.GetCurrentProcessId())
  end
  pcall(ffi.cdef, 'int getpid(void);')
  return tonumber(ffi.C.getpid())
end

local function randomToken()
  local n = 24
  local buf = ffi.new('uint8_t[?]', n)
  local ok = false
  if ffi.os == 'Windows' then
    ok = pcall(function()
      pcall(ffi.cdef, 'unsigned char SystemFunction036(void *buffer, unsigned long length);') -- RtlGenRandom
      local advapi = ffi.load('advapi32')
      assert(advapi.SystemFunction036(buf, n) ~= 0)
    end)
  else
    local f = io.open('/dev/urandom', 'rb')
    if f then
      local s = f:read(n)
      f:close()
      if s and #s == n then ffi.copy(buf, s, n) ok = true end
    end
  end
  if not ok then return nil end
  local hex = {}
  for i = 0, n - 1 do hex[#hex + 1] = string.format('%02x', buf[i]) end
  return table.concat(hex)
end

local function same(a, b)
  if type(a) ~= 'string' or #a ~= #b then return false end
  local diff = 0
  for i = 1, #a do diff = bit.bor(diff, bit.bxor(a:byte(i), b:byte(i))) end
  return diff == 0
end

local STATUS = { [200] = 'OK', [400] = 'Bad Request', [403] = 'Forbidden', [404] = 'Not Found', [413] = 'Payload Too Large', [500] = 'Internal Server Error' }
local function response(code, t)
  local body = json.encode(t)
  return table.concat({ 'HTTP/1.1 ', code, ' ', STATUS[code] or 'OK', '\r\nContent-Type: application/json; charset=utf-8\r\n',
    'Content-Length: ', #body, '\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n', body })
end

-- Run code like the console does (tries "return <code>" first). Returns ok, results, printed output.
function dp.runLua(code)
  local fn, err = loadstring('return ' .. code, '=debugport')
  if not fn then fn, err = loadstring(code, '=debugport') end
  if not fn then return false, { err }, '' end
  if con.luaenv then setfenv(fn, con.luaenv) end
  local out = {}
  local oldPrint = _G.print
  _G.print = function(...)
    local parts = {}
    for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))) end
    out[#out + 1] = table.concat(parts, '\t')
    oldPrint(...)
  end
  local function pack(...) return select('#', ...), { ... } end
  local count, res = pack(xpcall(fn, function(e)
    -- traceback of the code only, not the bridge frames below it
    local tb = debug.traceback(tostring(e), 2)
    local cut = tb:find('\n[^\n]*in function .xpcall.')
    return cut and tb:sub(1, cut - 1) or tb
  end))
  _G.print = oldPrint
  local results = {}
  for i = 2, count do results[#results + 1] = json.safe(res[i]) end
  return res[1], results, table.concat(out, '\n')
end

-- Run a console command and collect what it printed.
function dp.runCommand(command)
  local lines = {}
  local oldPrinter = con.printer
  con.printer = function(line, segs)
    lines[#lines + 1] = line
    oldPrinter(line, segs)
  end
  local ok, err = pcall(con.exec, command, 'debugport')
  con.printer = oldPrinter
  if not ok then lines[#lines + 1] = 'error: ' .. tostring(err) end
  return ok, table.concat(lines, '\n')
end

local function limit(s, n)
  if #s > n then return s:sub(1, n) .. '\n<truncated, ' .. #s .. ' bytes>' end
  return s
end

dp.handlers['/lua'] = function(body)
  if type(body.code) ~= 'string' then return 400, { ok = false, error = 'expected {"code": "..."}' } end
  local ok, results, output = dp.runLua(body.code)
  local encoded = json.encode(results)
  if #encoded > 200000 then results = { '<result too large: ' .. #encoded .. ' bytes>' } end
  return 200, { ok = ok, results = results, output = limit(output, 50000) }
end

dp.handlers['/command'] = function(body)
  if type(body.command) ~= 'string' then return 400, { ok = false, error = 'expected {"command": "..."}' } end
  local ok, output = dp.runCommand(body.command)
  return 200, { ok = ok, output = limit(output, 50000) }
end

dp.handlers['/info'] = function()
  local t = {}
  for k, v in pairs(dp.info) do if k ~= 'token' then t[k] = v end end
  return 200, t
end

---------------------------------------------------------------------------
-- server
---------------------------------------------------------------------------
local function discoveryPath() return 'debugport/' .. dp.info.role .. '-' .. dp.info.pid .. '.json' end

function dp.start(role, name)
  if not enabled:bool() or dp.server then return end
  local token = randomToken()
  if not token then con.print('debugport: no secure random source, not starting') return end
  for port = basePort:int(), basePort:int() + 29 do
    local s = socket.bind('127.0.0.1', port)
    if s then
      s:settimeout(0)
      dp.server = s
      dp.info = { role = role, pid = pid(), port = port, token = token, name = name, log = con.logpath, started = os.time() }
      lovr.filesystem.createDirectory('debugport')
      lovr.filesystem.write(discoveryPath(), json.encode(dp.info))
      con.printf('debug port on 127.0.0.1:%d (debugport 0 turns it off)', port)
      return
    end
  end
  con.print('debugport: no free TCP port')
end

function dp.stop()
  if not dp.server then return end
  dp.server:close()
  dp.server = nil
  lovr.filesystem.remove(discoveryPath())
end

local function parse(c)
  local headEnd = c.buf:find('\r\n\r\n', 1, true)
  if not headEnd then return nil end
  local head = c.buf:sub(1, headEnd - 1)
  local method, path = head:match('^(%u+) (%S+) HTTP/1%.[01]')
  if not method then return { bad = true } end
  local headers = {}
  for k, v in head:gmatch('\r\n([^:\r\n]+):%s*([^\r\n]*)') do headers[k:lower()] = v end
  local len = tonumber(headers['content-length'] or '0') or -1
  if len < 0 or len > MAX_REQUEST then return { bad = true } end
  if #c.buf - (headEnd + 3) < len then return nil end
  return { method = method, path = path, headers = headers, body = c.buf:sub(headEnd + 4, headEnd + 3 + len) }
end

local function handle(req)
  if req.headers['origin'] then return 403, { ok = false, error = 'browsers are not allowed' } end
  local auth = (req.headers['authorization'] or ''):match('^Bearer%s+(%S+)')
  if not same(auth, dp.info.token) then return 403, { ok = false, error = 'bad token' } end
  local h = dp.handlers[req.path]
  if not h then return 404, { ok = false, error = 'unknown path ' .. req.path } end
  local body = {}
  if req.body ~= '' then
    local ok, t = pcall(json.decode, req.body)
    if not ok or type(t) ~= 'table' then return 400, { ok = false, error = 'body must be a JSON object' } end
    body = t
  end
  return h(body)
end

local function close(c)
  c.sock:close()
  dp.clients[c] = nil
end

function dp.poll()
  if not dp.server then return end
  local now = lovr.timer.getTime()
  for _ = 1, 4 do
    local s = dp.server:accept()
    if not s then break end
    local n = 0
    for _ in pairs(dp.clients) do n = n + 1 end
    if n >= MAX_CLIENTS then s:close() else
      s:settimeout(0)
      dp.clients[{ sock = s, buf = '', start = now }] = true
    end
  end
  for c in pairs(dp.clients) do
    if c.out then
      local sent, err, partial = c.sock:send(c.out, c.sent + 1)
      c.sent = sent or partial or c.sent
      if c.sent >= #c.out or (err and err ~= 'timeout') then close(c) end
    elseif c.wait then
      -- a handler returned a function: call it every poll until it gives a result
      local ok, code, t = pcall(c.wait)
      if not ok then c.out, c.sent = response(500, { ok = false, error = tostring(code) }), 0
      elseif code then c.out, c.sent = response(code, t), 0 end
    else
      local data, err, partial = c.sock:receive(8192)
      local chunk = data or partial
      if chunk and #chunk > 0 then c.buf = c.buf .. chunk end
      if #c.buf > MAX_REQUEST + 8192 then
        c.out, c.sent = response(413, { ok = false, error = 'too large' }), 0
      else
        local req = parse(c)
        if req then
          if req.bad then c.out, c.sent = response(400, { ok = false, error = 'bad request' }), 0
          else
            local ok, code, t = pcall(handle, req)
            if not ok then c.out, c.sent = response(500, { ok = false, error = tostring(code) }), 0
            elseif type(code) == 'function' then c.wait = code
            else c.out, c.sent = response(code, t), 0 end
          end
        elseif err and err ~= 'timeout' then
          close(c)
        end
      end
    end
    if dp.clients[c] and now - c.start > TIMEOUT then close(c) end
  end
end

---------------------------------------------------------------------------
-- realms
---------------------------------------------------------------------------
if CLIENT then
  local view = require 'client.view'
  -- the next frame is saved with the HUD (the screenshot command); answers with its full path
  dp.handlers['/screenshot'] = function()
    local before = view.lastScreenshot
    view.wantScreenshot = true
    return function()
      if view.lastScreenshot ~= before then return 200, { ok = true, path = view.lastScreenshot } end
    end
  end
end

local pollHook = SERVER and 'Tick' or 'Think'
hook.Add(pollHook, 'mcp_bridge', function()
  if not dp.started then
    -- after the command line and autoexec ran, so +debugport 0 works
    dp.started = true
    dp.start(SERVER and 'server' or 'client', con.vars.name and con.vars.name.value or (con.vars.hostname and con.vars.hostname.value))
  end
  dp.poll()
end)
