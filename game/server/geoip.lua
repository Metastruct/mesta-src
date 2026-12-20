-- Player geolocation for the join log and the scoreboard: the server asks a GeoIP service over HTTP for the
-- country and ASN of the IPs it sees, one cached lookup per IP. On meta3 the service is nginx's geoip2
-- module reading the local GeoLite2 databases (tools/deploy/install_server.sh writes both sides of it);
-- sv_geoip_url points at it, empty (the default) = off.
--
--   geoip.lookup(ip, callback)   callback(info) once the answer is in: info = { country, country_name,
--                                asn, asn_org } (strings, '' when the database has nothing for the IP),
--                                or callback(nil) when the lookup failed (service off, unreachable, timeout)
--   geoip.get(ip)               the cached info for an IP, or nil; makes no request
--   geoip.suffix(info)          ' (US, AS15169)' for log lines, '' when nothing is known
--   geoip.poll()                advance the in-flight lookups; call once per frame from the server loop
--
-- Non-blocking like server/http.lua: at most MAX_INFLIGHT connections at a time, polled from the loop, so a
-- lookup never blocks a tick. The socket module is IPv4-only, so the service host must be a numeric IPv4
-- address (127.0.0.1 on meta3). Answers ride in X-Geo-* response headers (tools/deploy/nginx-mesta-geoip.conf).
local socket = require 'socket'
local con = require 'shared.convar'

local geoip = {}

local urlVar = con.var({ name = 'sv_geoip_url', default = '',
  help = 'GeoIP service for player countries/ASNs, like http://127.0.0.1:27017/geo; empty = off' })

local MAX_INFLIGHT = 4     -- lookups in flight at once; the rest wait in the queue
local TIMEOUT = 3           -- seconds a lookup may take before it is given up on
local MAX_RESPONSE = 16384  -- bytes of response per lookup
local CACHE_MAX = 8192      -- remembered IPs; the cache is cleared when it grows past this

local cache = {}   -- ip -> info
local cacheCount = 0
local jobs = {}    -- active lookups, in queue order
local running = {} -- ip -> job, so repeated lookups of one IP share one request

local function cleanIP(ip)
  if type(ip) ~= 'string' then return nil end
  ip = ip:gsub('^%[(.*)%]$', '%1') -- ENet prints IPv6 peers as [::1]:port
  if ip == '' or ip:find('%s') then return nil end
  return ip
end

-- the service URL: host, port, path (nil when it is empty or malformed)
local function endpoint()
  local url = urlVar:get()
  if url == '' then return nil end
  local host, port, path = url:match('^https?://([^/:]+):(%d+)/?(.*)$')
  if not host then host, port, path = url:match('^https?://([^/:]+)/?(.*)$'), '80', '' end
  if not host then return nil end
  return host, port, path ~= '' and ('/' .. path) or '/'
end

-- X-Geo-* response headers -> info; nil when the response carries none of them (404, wrong service, ...)
local function parseResponse(data)
  local head = data:match('^(.-)\r\n\r\n')
  if not head then return nil end
  local info = { country = '', country_name = '', asn = '', asn_org = '' }
  local found = false
  for line in head:gmatch('[^\r\n]+') do
    local name, value = line:match('^([^:]+):%s*(.*)$')
    if name then
      local key = name:lower():match('^x%-geo%-(.+)$')
      if key then info[key:gsub('%-', '_')] = value found = true end
    end
  end
  return found and info or nil
end

local function request(job)
  local sep = job.path:find('?', 1, true) and '&' or '?'
  local host = job.port ~= 80 and (job.host .. ':' .. job.port) or job.host
  return table.concat({ 'GET ', job.path, sep, 'ip=', job.ip, ' HTTP/1.0\r\n', 'Host: ', host,
    '\r\n', 'Connection: close\r\n\r\n' })
end

local function finish(job, info)
  if job.finished then return end
  job.finished = true
  if job.sock then job.sock:close() job.sock = nil end
  if info then
    if cacheCount >= CACHE_MAX then cache, cacheCount = {}, 0 end
    if not cache[job.ip] then cacheCount = cacheCount + 1 end
    cache[job.ip] = info
  end
  local cbs = job.cbs
  job.cbs = {}
  for _, cb in ipairs(cbs) do
    local ok, err = pcall(cb, info)
    if not ok then con.print('geoip: callback error: ' .. tostring(err)) end
  end
end

-- one step of a job's state machine ('connect' -> 'send' -> 'read'); true when the job is finished
local function advance(job)
  if job.finished then return true end
  if socket.gettime() > job.deadline then finish(job, nil) return true end
  local c = job.sock
  if job.state == 'connect' then
    local ok, err = c:connect(job.host, job.port)
    if ok then job.state = 'send' return false end
    if err == 'timeout' then return false end -- still connecting
    finish(job, nil)
  elseif job.state == 'send' then
    local sent, err, last = c:send(job.req, job.sent + 1)
    if sent then job.state = 'read' return false end
    if err == 'timeout' then job.sent = last or 0 return false end
    finish(job, nil)
  elseif job.state == 'read' then
    local data, err, partial = c:receive('*a')
    if data then
      finish(job, parseResponse(job.buf .. data))
    elseif err and err ~= 'timeout' then
      finish(job, nil)
    else
      job.buf = job.buf .. (partial or '')
      if #job.buf > MAX_RESPONSE then finish(job, nil) return true end
      return false -- response not complete yet; keep polling
    end
  else
    finish(job, nil)
  end
  return true
end

local function startJob(job)
  local c = socket.tcp()
  if not c then job.state = 'dead' finish(job, nil) return end
  c:settimeout(0)
  job.sock = c
  job.state = 'connect'
  job.buf = ''
  job.sent = 0
  job.deadline = socket.gettime() + TIMEOUT
end

function geoip.lookup(ip, cb)
  ip = cleanIP(ip)
  if not ip then
    if cb then cb(nil) end
    return
  end
  local info = cache[ip]
  if info then
    if cb then cb(info) end
    return
  end
  local job = running[ip]
  if job and not job.finished then
    if cb then job.cbs[#job.cbs + 1] = cb end
    return
  end
  local host, port, path = endpoint()
  if not host then
    if cb then cb(nil) end
    return
  end
  local job = { ip = ip, host = host, port = tonumber(port), path = path, cbs = cb and { cb } or {},
    state = 'queued', finished = false, sock = nil, buf = '', sent = 0, deadline = 0 }
  job.req = request(job)
  running[ip] = job
  jobs[#jobs + 1] = job
end

function geoip.get(ip)
  ip = cleanIP(ip)
  return ip and cache[ip] or nil
end

-- ' (US, AS15169)' for log lines; '' when nothing is known
function geoip.suffix(info)
  if not info then return '' end
  local parts = {}
  if info.country ~= '' then parts[#parts + 1] = info.country end
  if info.asn ~= '' then parts[#parts + 1] = 'AS' .. info.asn end
  if #parts == 0 then return '' end
  return ' (' .. table.concat(parts, ', ') .. ')'
end

function geoip.poll()
  local room = MAX_INFLIGHT
  local i = 1
  while i <= #jobs do
    local job = jobs[i]
    local remove = false
    if job.state == 'queued' then
      if room > 0 then startJob(job) room = room - 1 end
      remove = job.state == 'dead'
    else
      remove = advance(job)
    end
    if remove then
      table.remove(jobs, i)
      running[job.ip] = nil
    else
      i = i + 1
    end
  end
end

return geoip