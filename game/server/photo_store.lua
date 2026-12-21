-- Server side of photo sharing (4.1): JWT-signed uploads, content-addressed storage, serving.
-- Flow: a player takes a photo in game (the camera weapon) or uploads a file; the client asks this
-- module for a short-lived JWT over the game connection (net message photo_token_req -> photo_token),
-- then POSTs the image to the HTTP server (POST /api/photo) with "Authorization: Bearer <jwt>".
-- The image is stored content-addressed (sha256 of the bytes) under the save folder photos/, so the
-- same bytes are only ever stored once, and it is served back at a stable URL (GET /photos/<hash>.<ext>).
-- After a successful upload the photo is spawned in the world for the uploader (the photos addon's
-- ghost-prop path), so it is movable (physgun/E) and deletable (Remover/Z) like any other photo.
-- JWTs are HS256 (HMAC-SHA256, lib/sha256.lua), 3h expiry, per the roadmap item.
local con = require 'shared.convar'
local json = require 'lib.json'
local sha256 = require 'lib.sha256'
local net = require 'shared.net'

local photo_store = {}

local uploadsVar = con.var({ name = 'sv_photos_uploads', default = 1, help = 'Allow players to upload photos to the server (JWT-signed, stored content-addressed)' })
local secretVar = con.var({ name = 'sv_photo_secret', default = '', help = 'JWT signing secret for photo uploads (empty = a random one per boot)' })
local publicVar = con.var({ name = 'sv_photo_public', default = '', help = 'Public base URL clients use for photo uploads/fetches (set this behind nginx); empty = derive from sv_http_ip/port' })
-- what publicBase() gives, kept in sync below and replicated: clients trust its host for pictures (client/urls.lua)
local baseVar = con.var({ name = 'sv_photo_base', default = '', flags = { replicated = true }, help = 'The photo URL base clients use (read-only: follows sv_photo_public, sv_http_ip, sv_http_port)' })

local MAX_UPLOAD = 4 * 1024 * 1024 -- 4 MiB per image
photo_store.MAX_UPLOAD = MAX_UPLOAD
local TOKEN_TTL = 3 * 60 * 60      -- 3 hours, per the spec
local SERVE_TYPES = { png = 'image/png', jpg = 'image/jpeg', jpeg = 'image/jpeg', gif = 'image/gif', webp = 'image/webp', bmp = 'image/bmp', img = 'application/octet-stream' }
local EXT_BY_TYPE = { ['image/png'] = 'png', ['image/jpeg'] = 'jpg', ['image/jpg'] = 'jpg', ['image/gif'] = 'gif', ['image/webp'] = 'webp', ['image/bmp'] = 'bmp' }

-- rate limiting: per IP, a count and a byte budget per window
local RATE_WINDOW = 10 * 60
local RATE_MAX = 60
local RATE_BYTES = 64 * 1024 * 1024
local rate = {}

local function rateOk(ip, size)
  local now = lovr.timer.getTime()
  local r = rate[ip]
  if not r or now - r.t > RATE_WINDOW then r = { n = 0, bytes = 0, t = now }; rate[ip] = r end
  if r.n >= RATE_MAX or r.bytes + size > RATE_BYTES then return false end
  r.n = r.n + 1 r.bytes = r.bytes + size
  return true
end
photo_store._rateReset = function() rate = {} end

---------------------------------------------------------------------------
-- JWT (HS256)
---------------------------------------------------------------------------
local secret

local function getSecret()
  if secret then return secret end
  local s = secretVar.value
  if s == nil or s == '' then
    -- random per boot: seed the RNG from the clock and hash a handful of random bytes into the secret
    pcall(math.randomseed, os.time() % 2147483647)
    local parts = {}
    for i = 1, 8 do parts[i] = string.char(math.random(0, 255)) end
    s = sha256.hex(table.concat(parts) .. tostring(os.clock()) .. tostring(lovr.timer.getTime()))
    con.printf('photo uploads: generated a random JWT secret (set sv_photo_secret for a stable one)')
  end
  secret = s
  return secret
end
-- exposed so a convar change can invalidate a cached secret
function photo_store.resetSecret() secret = nil end

local function b64(s) return sha256.b64url(s) end

function photo_store.issueToken(player, ttl)
  local now = os.time()
  local header = b64('{"alg":"HS256","typ":"JWT"}')
  local payload = b64(json.encode({ sub = player and player.name or '?', iat = now, exp = now + (ttl or TOKEN_TTL) }))
  local signing = header .. '.' .. payload
  return signing .. '.' .. b64(sha256.hmacRaw(getSecret(), signing))
end

local function eq(a, b)
  if #a ~= #b then return false end
  local d = 0
  for i = 1, #a do d = bit.bor(d, bit.bxor(a:byte(i), b:byte(i))) end
  return d == 0
end

-- returns the decoded payload table, or nil when the token is missing/bad/expired
function photo_store.verifyToken(token)
  if type(token) ~= 'string' then return nil end
  local h, p, s = token:match('^([^%.]+)%.([^%.]+)%.([^%.]+)$')
  if not h or not p or not s then return nil end
  if not eq(s, b64(sha256.hmacRaw(getSecret(), h .. '.' .. p))) then return nil end
  local ok, payload = pcall(json.decode, sha256.unb64url(p))
  if not ok or type(payload) ~= 'table' then return nil end
  local exp = tonumber(payload.exp)
  if not exp or os.time() > exp then return nil end
  return payload
end

---------------------------------------------------------------------------
-- storage
---------------------------------------------------------------------------
local function sniffExt(data)
  if data:sub(1, 8) == '\137PNG\r\n\26\n' then return 'png' end
  if data:sub(1, 3) == '\255\216\255' then return 'jpg' end
  if data:sub(1, 6) == 'GIF87a' or data:sub(1, 6) == 'GIF89a' then return 'gif' end
  if data:sub(1, 4) == 'RIFF' and data:sub(9, 12) == 'WEBP' then return 'webp' end
  return nil
end

-- the base URL clients should use to reach the upload endpoint and the photos
function photo_store.publicBase()
  local pub = publicVar.value
  if pub and pub ~= '' then return (pub:gsub('/+$', '')) end
  local ip = (con.vars.sv_http_ip and con.vars.sv_http_ip.value) or '127.0.0.1'
  local port = (con.vars.sv_http_port and con.vars.sv_http_port:int()) or 27018
  if ip == '*' or ip == '0.0.0.0' then ip = '127.0.0.1' end
  return string.format('http://%s:%d', ip, port)
end

-- sv_photo_base follows publicBase(); setting it by hand is undone at once
local syncing = false
local SOURCES = { sv_photo_public = true, sv_http_ip = true, sv_http_port = true, sv_photo_base = true }
local function syncBase()
  if syncing then return end
  syncing = true
  baseVar:set(photo_store.publicBase())
  syncing = false
end
table.insert(con.changeHooks, function(v) if SOURCES[v.name] then syncBase() end end)
syncBase()

-- the hosts every client trusts on this server besides gurl's list (client/urls.lua): for the spawner warnings
function photo_store.trustedHosts()
  local gurl = require 'lib.gurl'
  local set = {}
  local function add(s)
    for word in tostring(s or ''):gmatch('%S+') do
      local h = gurl.host(word)
      if h then set[h] = true end
    end
  end
  add(photo_store.publicBase())
  add(publicVar.value)
  add(con.vars.sv_downloadurl and con.vars.sv_downloadurl.value)
  return set
end

---------------------------------------------------------------------------
-- HTTP handlers (called from server/http.lua); each returns code, ctype, body, cache
---------------------------------------------------------------------------
local function jsonBody(t) return 200, 'application/json; charset=utf-8', json.encode(t), 'no-store' end

function photo_store.handleUpload(req)
  if not uploadsVar:bool() then return 403, 'text/plain', 'photo uploads are disabled\n', 'no-store' end
  if req.method ~= 'POST' then return 405, 'text/plain', 'POST only\n', 'no-store' end
  -- the "Bearer" scheme is case-insensitive, but the token itself is case-sensitive base64url:
  -- match the scheme without lowercasing the token
  local token = (req.headers['authorization'] or ''):match('^%s*[Bb][Ee][Aa][Rr][Ee][Rr]%s+(.+)$')
  if not token or token == '' then return 401, 'text/plain', 'missing bearer token\n', 'no-store' end
  local payload = photo_store.verifyToken(token)
  if not payload then return 403, 'text/plain', 'invalid or expired token\n', 'no-store' end
  local body = req.body or ''
  if #body == 0 then return 400, 'text/plain', 'empty image\n', 'no-store' end
  if #body > MAX_UPLOAD then return 413, 'text/plain', 'image too large (max 4 MiB)\n', 'no-store' end
  if not rateOk(req.ip, #body) then return 429, 'text/plain', 'too many uploads, slow down\n', 'no-store' end

  local ctype = (req.headers['content-type'] or ''):lower():match('^%s*([^;%s]+)')
  local ext = sniffExt(body) or EXT_BY_TYPE[ctype] or 'img'
  local hex = sha256.hex(body)
  local name = hex:sub(1, 32) .. '.' .. ext

  -- content-addressed: identical bytes land on the same file, so skip the write when it is already there
  local stored = lovr.filesystem.isFile('photos/' .. name)
  if not stored then
    lovr.filesystem.createDirectory('photos')
    if not lovr.filesystem.write('photos/' .. name, body) then
      return 500, 'text/plain', 'could not store the image\n', 'no-store'
    end
  end

  local url = photo_store.publicBase() .. '/photos/' .. name
  con.printf('photo upload from %s (%s): %d bytes -> %s', req.ip, tostring(payload.sub), #body, url)

  -- spawn it in the world for the uploader, best effort (the photos addon owns the ghost-prop path)
  local spawned = false
  if _G.photos and _G.photos.spawn then
    local target
    for _, p in pairs(SV and SV.players or {}) do
      if p.name == payload.sub and p.ready then target = p break end
    end
    if target then
      local pr = _G.photos.spawn(target, url)
      if pr then spawned = true end
    end
  end
  return jsonBody({ ok = true, url = url, hash = hex, size = #body, spawned = spawned })
end

function photo_store.handleGet(name)
  -- name is "<hex>.<ext>"; validate hard before touching the filesystem
  if not name or #name > 80 or not name:match('^[%x]+%.[%a%w]+$') then
    return 404, 'text/plain', 'not found\n', 'no-store'
  end
  local data = lovr.filesystem.read('photos/' .. name)
  if not data then return 404, 'text/plain', 'not found\n', 'no-store' end
  local ext = name:match('%.([%a%w]+)$'):lower()
  local ctype = SERVE_TYPES[ext] or 'application/octet-stream'
  return 200, ctype, data, 'public, max-age=31536000, immutable'
end

---------------------------------------------------------------------------
-- net: the client asks for an upload token over the (authenticated) game connection
---------------------------------------------------------------------------
if SERVER then
  util.AddNetworkString('photo_token_req')
  util.AddNetworkString('photo_token')

  net.ReceiveSafe('photo_token_req', function(len, p)
    if not p then return end
    if not uploadsVar:bool() then
      SV.msgPrint(p, 'Photo uploads are disabled on this server')
      return
    end
    local token = photo_store.issueToken(p)
    net.Start('photo_token')
    net.WriteString(photo_store.publicBase() .. '/api/photo')
    net.WriteString(token)
    net.Send(p)
  end, true)
end

return photo_store