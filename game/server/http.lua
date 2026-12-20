-- Small HTTP server inside the game server: a status page for browsers, a JSON API and a web console.
--   GET  /             status page (server/web/index.html)
--   GET  /api/status   JSON: name, map, uptime, tick rate, players
--   POST /api/rcon     JSON { "password": "...", "command": "..." } -> { "ok": true, "output": "..." }
--                      same rcon_password and per-IP lockout as in-game rcon / lua_run
--   POST /api/photo    JWT-signed photo upload (server/photo_store.lua): "Authorization: Bearer <jwt>",
--                      raw image body -> { ok = true, url = "..." }; the photo is spawned for the uploader
--   GET  /photos/<name>  serves an uploaded photo (content-addressed name, immutable cache)
--   GET  /addons/..., /assets/...   game files, like nginx does on meta3 (FastDL fallback: client/fastdl.lua)
-- Listens on sv_http_ip:sv_http_port (default 127.0.0.1:27018, 0 = off). On meta3 nginx owns TCP 27016, serves
-- addons/ and assets/ itself and proxies everything else here (tools/deploy/nginx-mesta.conf). With
-- sv_http_trustproxy 1 (install_server.sh sets it) the client IP comes from nginx's X-Real-IP header on connections from
-- 127.0.0.1; otherwise every local process would be able to pick its own IP for the rcon lockout.
-- Non-blocking (the `socket` module, settimeout 0), polled from the server loop; one request per connection.
local socket = require 'socket'
local json = require 'lib.json'
local con = require 'shared.convar'
local proto = require 'shared.proto'
local vars = require 'shared.vars'
local photo_store = require 'server.photo_store' -- JWT-signed photo uploads (4.1); loading it registers the net strings

local http = { clients = {}, count = 0 }
local sv

local ipVar = con.var({ name = 'sv_http_ip', default = '127.0.0.1', help = 'Address for the status page / web console HTTP server' })
local portVar = con.var({ name = 'sv_http_port', default = 27018, help = 'TCP port for the status page / web console (0 = off)' })
local trustProxy = con.var({ name = 'sv_http_trustproxy', default = 0, help = 'Believe X-Real-IP from 127.0.0.1 (set 1 behind nginx)' })

local MAX_CLIENTS = 32
local MAX_PER_IP = 4
local MAX_REQUEST = 32 * 1024
local HEADER_TIMEOUT = 3 -- seconds to send the request headers
local TIMEOUT = 10
local READ_CHUNK = 8192  -- per connection per poll, so one fast sender can't stall the server loop

local page
local function loadPage()
  if not page or con.vars.developer and con.vars.developer:bool() then
    page = lovr.filesystem.read('server/web/index.html') or '<h1>mesta server</h1><p>server/web/index.html is missing</p>'
  end
  return page
end

local STATUS_TEXT = { [200] = 'OK', [204] = 'No Content', [400] = 'Bad Request', [403] = 'Forbidden', [404] = 'Not Found',
  [405] = 'Method Not Allowed', [413] = 'Payload Too Large', [415] = 'Unsupported Media Type', [429] = 'Too Many Requests',
  [500] = 'Internal Server Error' }

local function response(code, ctype, body, cache)
  return table.concat({
    'HTTP/1.1 ', code, ' ', STATUS_TEXT[code] or 'OK', '\r\n',
    'Content-Type: ', ctype, '\r\n',
    'Content-Length: ', #body, '\r\n',
    'Connection: close\r\n',
    'Cache-Control: ', cache or 'no-store', '\r\n',
    'X-Content-Type-Options: nosniff\r\n',
    'X-Frame-Options: DENY\r\n',
    'Referrer-Policy: no-referrer\r\n',
    "Content-Security-Policy: default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'\r\n",
    '\r\n', body,
  })
end

local function jsonResponse(code, t) return response(code, 'application/json; charset=utf-8', json.encode(t)) end

local FILE_TYPES = { ogg = 'audio/ogg', wav = 'audio/wav', mp3 = 'audio/mpeg', glb = 'model/gltf-binary',
  png = 'image/png', jpg = 'image/jpeg', json = 'application/json', txt = 'text/plain; charset=utf-8',
  lua = 'text/plain; charset=utf-8' }

-- a file under addons/ or assets/ of the game folder (never the save folder, no dot files, known types only)
local function staticFile(path)
  local rel = path:sub(2)
  local ext = rel:match('%.(%w+)$')
  if not rel:match('^[%w_%-/%.]+$') or rel:find('..', 1, true) or rel:find('/.', 1, true) or not FILE_TYPES[ext] then
    return response(404, 'text/plain', 'not found\n')
  end
  if not lovr.filesystem.isFile(rel) or lovr.filesystem.getRealDirectory(rel) ~= lovr.filesystem.getSource() then
    return response(404, 'text/plain', 'not found\n')
  end
  local body = lovr.filesystem.read(rel)
  if not body then return response(404, 'text/plain', 'not found\n') end
  return table.concat({
    'HTTP/1.1 200 OK\r\n', 'Content-Type: ', FILE_TYPES[ext], '\r\n', 'Content-Length: ', #body, '\r\n',
    'Connection: close\r\n', 'Cache-Control: public, max-age=3600\r\n', 'X-Content-Type-Options: nosniff\r\n',
    '\r\n', body,
  })
end

local buildHash
local function status()
  if buildHash == nil then buildHash = (lovr.filesystem.read('BUILD') or ''):match('%S+') or false end
  local players = {}
  for _, p in pairs(sv.players) do
    if p.ready then
      local w = weapons.byId[p.weapon or 1]
      players[#players + 1] = {
        id = p.id, name = p.name, bot = p.bot or false,
        ping = p.bot and 0 or math.floor(p.peer:round_trip_time() or 0),
        kills = p.kills, deaths = p.deaths, health = p.health, alive = not p.state.dead,
        weapon = w and w.print or '', seconds = math.floor(sv.time - (p.joinTime or sv.time)),
      }
    end
  end
  table.sort(players, function(a, b) return a.kills > b.kills or (a.kills == b.kills and a.id < b.id) end)
  local addons = {}
  for _, a in ipairs(require('lib.addons').loaded) do addons[#addons + 1] = a.name end
  return {
    hostname = con.vars.hostname and con.vars.hostname.value or 'mesta server',
    map = sv.level and sv.level.name or '',
    players = players,
    maxplayers = con.vars.sv_maxplayers and con.vars.sv_maxplayers:int() or 0,
    uptime = math.floor(sv.time),
    tickrate = vars.tickrate:int(),
    measuredTickrate = math.floor(sv.stats.tickrate * 10 + 0.5) / 10,
    frameMs = math.floor(sv.stats.frameMs * 100 + 0.5) / 100,
    port = con.vars.sv_port and con.vars.sv_port:int() or proto.DEFAULT_PORT,
    protocol = proto.VERSION,
    build = buildHash or nil,
    props = #sv.props,
    addons = addons,
    rcon = (con.vars.rcon_password and con.vars.rcon_password.value or '') ~= '',
  }
end

local function handle(req)
  local path = req.path:gsub('%?.*$', '')
  if path == '/' or path == '/index.html' then
    if req.method ~= 'GET' and req.method ~= 'HEAD' then return response(405, 'text/plain', 'method not allowed\n') end
    return response(200, 'text/html; charset=utf-8', loadPage())
  elseif path == '/api/status' then
    return jsonResponse(200, status())
  elseif path == '/api/rcon' then
    if req.method ~= 'POST' then return jsonResponse(405, { ok = false, error = 'POST only' }) end
    -- a JSON body can't be sent cross-site without CORS preflight, which this server never answers
    local ctype = (req.headers['content-type'] or ''):lower():match('^%s*([^;%s]+)')
    if ctype ~= 'application/json' then return jsonResponse(415, { ok = false, error = 'send application/json' }) end
    local origin, host = req.headers['origin'], req.headers['host']
    if origin and origin ~= 'null' and host and origin:gsub('^https?://', '') ~= host then
      return jsonResponse(403, { ok = false, error = 'cross-origin request' })
    end
    local ok, body = pcall(json.decode, req.body)
    if not ok or type(body) ~= 'table' or type(body.command) ~= 'string' then
      return jsonResponse(400, { ok = false, error = 'expected {"password": "...", "command": "..."}' })
    end
    local allowed, why = require('server.admin').checkPassword(req.ip, body.password, 'web')
    if not allowed then
      con.printf('refused web rcon from %s: %s', req.ip, why)
      return jsonResponse(403, { ok = false, error = why })
    end
    local cmd = body.command:gsub('[%c]', ' '):sub(1, 4000)
    return jsonResponse(200, { ok = true, output = sv.rcon(cmd, 'web ' .. req.ip) })
  elseif path:match('^/addons/') or path:match('^/assets/') then
    if req.method ~= 'GET' and req.method ~= 'HEAD' then return response(405, 'text/plain', 'method not allowed\n') end
    return staticFile(path)
  elseif path == '/api/photo' then
    local code, ctype, body, cache = photo_store.handleUpload(req)
    return response(code, ctype, body, cache)
  elseif path:match('^/photos/') then
    local code, ctype, body, cache = photo_store.handleGet(path:sub(#'/photos/' + 1))
    return response(code, ctype, body, cache)
  elseif path == '/favicon.ico' then
    return response(204, 'text/plain', '')
  end
  return response(404, 'text/plain', 'not found\n')
end

-- parse what we have; returns a request table once headers and body are complete
local function parse(c)
  local headEnd = c.buf:find('\r\n\r\n', 1, true)
  if not headEnd then return nil end
  local head = c.buf:sub(1, headEnd - 1)
  local method, path = head:match('^(%u+) (%S+) HTTP/1%.[01]')
  if not method then return { bad = true } end
  local headers = {}
  for k, v in head:gmatch('\r\n([^:\r\n]+):%s*([^\r\n]*)') do headers[k:lower()] = v end
  local len = tonumber(headers['content-length'] or '0') or -1
  -- photo uploads carry a whole image, so they get their own (larger) body cap; remember it on the connection
  -- so the poll loop's buffer guard allows it too
  local limit = MAX_REQUEST
  if path:match('^/api/photo') then limit = photo_store.MAX_UPLOAD c.max = limit end
  if len < 0 or len > limit then return { bad = true } end
  if #c.buf - (headEnd + 3) < len then return nil end
  local ip = c.ip
  if ip == '127.0.0.1' and trustProxy:bool() and headers['x-real-ip'] then ip = headers['x-real-ip']:match('^[%w%.:]+') or ip end
  return { method = method, path = path, headers = headers, body = c.buf:sub(headEnd + 4, headEnd + 3 + len), ip = ip }
end

local function close(c)
  c.sock:close()
  http.clients[c] = nil
  http.count = http.count - 1
end

function http.start(server)
  sv = server
  local port = portVar:int()
  if port == 0 then return end
  local s, err = socket.bind(ipVar.value == '*' and '0.0.0.0' or ipVar.value, port)
  if not s then
    con.printf('status page: could not listen on TCP %s:%d (%s)', ipVar.value, port, tostring(err))
    return
  end
  s:settimeout(0)
  http.server = s
  con.printf('status page and web console on http://%s:%d/', ipVar.value, port)
end

function http.poll()
  if not http.server then return end
  local now = lovr.timer.getTime()
  for _ = 1, 8 do
    local c = http.server:accept()
    if not c then break end
    local ip = c:getpeername() or '?'
    local same = 0
    for o in pairs(http.clients) do if o.ip == ip then same = same + 1 end end
    if http.count >= MAX_CLIENTS or (same >= MAX_PER_IP and not (ip == '127.0.0.1' and trustProxy:bool())) then
      c:close()
    else
      c:settimeout(0)
      local client = { sock = c, buf = '', start = now, ip = ip, max = MAX_REQUEST }
      http.clients[client] = true
      http.count = http.count + 1
    end
  end
  for c in pairs(http.clients) do
    if c.out then
      local sent, err, partial = c.sock:send(c.out, c.sent + 1)
      c.sent = sent or partial or c.sent
      if c.sent >= #c.out or (err and err ~= 'timeout') then close(c) end
    else
      local data, err, partial = c.sock:receive(READ_CHUNK)
      local chunk = data or partial
      if chunk and #chunk > 0 then c.buf = c.buf .. chunk end
      if #c.buf > (c.max or MAX_REQUEST) + 8192 then
        c.out, c.sent = response(413, 'text/plain', 'too large\n'), 0
      else
        local req = parse(c)
        if req then
          if req.bad then
            c.out = response(400, 'text/plain', 'bad request\n')
          else
            local ok, res = pcall(handle, req)
            if not ok then ErrorNoHalt('http: ' .. tostring(res)) res = response(500, 'text/plain', 'error\n') end
            if req.method == 'HEAD' then res = res:sub(1, (res:find('\r\n\r\n', 1, true) or #res) + 3) end
            c.out = res
          end
          c.sent = 0
        elseif err and err ~= 'timeout' then
          close(c) -- the client closed (or errored) before sending a whole request; a timeout just means "no data yet"
        end
      end
    end
    if http.clients[c] and (now - c.start > TIMEOUT or (not c.out and now - c.start > HEADER_TIMEOUT and not c.buf:find('\r\n\r\n', 1, true))) then
      close(c)
    end
  end
end

return http
