-- Photos: floating images in the world, like GMod's PhoSpawna/DT image spawns.
--   !photo <url>   in chat: hang the image at <url> right in front of you (http/https only)
--   !photodownload <url> / !uploadphoto <path> / !photo: see the upload section below (4.1)
-- Every photo is a ghost prop (server sv.setGhost): it touches nothing and floats, but the physics gun
-- moves it, E carries it, the Remover tool removes it and Z undoes it - the same life cycle as the
-- textscreen addon. Each client fetches the image itself (the http plugin, on a background thread so a
-- slow url never freezes the frame) and caches it in the save folder as download/photos/<hash>.<ext>.
-- Readable from both sides: the picture is drawn twice, back to back, so it shows from either side.
-- Links: the server turns share links into direct downloads (lib/gurl.lua: Dropbox, Google Drive, GitHub, ...)
-- and warns the spawner when the host is not on gurl's safe list. Each client loads a picture only from a safe
-- host, the game server, or a host it allowed (client/urls.lua: url_allow <host>, cl_allow_any_url 1); a blocked
-- one stays a dark panel that names its host, with a one-time notice.
--
-- Net: photo_set (server -> everyone) u16 prop id, str url ('' = gone), float width;
--      photo_full (server -> joiner) u16 count, then photo_set's fields x n.

local photos = {}
_G.photos = photos

local net = require 'shared.net'   -- networking (AddNetworkString, Start, ...)
local util = require 'shared.util' -- viewDir and friends
local selenite = require 'lib.selenite' -- async HTTP when the native module is present; else the thread below
local gurl = require 'lib.gurl' -- safe hosts and share-link transforms

photos.byProp = {} -- prop id -> { url =, width = }   (both realms)
photos.MAX = 256    -- server cap on live photos

-- only plain http(s) urls, no control characters: keeps file://, data: and newlines out
local function cleanURL(u)
  u = tostring(u or ''):gsub('%s+', '')
  if #u == 0 or #u > 1000 then return nil end
  if u:find('[\r\n\1-\31\127]') then return nil end
  if not u:match('^https?://') then return nil end
  return u
end
photos.cleanURL = cleanURL

-- djb2, for a stable cache file name out of a url
local function hash(s)
  local h = 5381
  for i = 1, #s do h = (h * 33 + s:byte(i)) % 2147483648 end
  return string.format('%08x', h)
end
photos.hash = hash

if SERVER then
  ---------------------------------------------------------------------------
  -- server
  ---------------------------------------------------------------------------
  net.AddNetworkString('photo_set')
  net.AddNetworkString('photo_full')

  local last = {} -- player id -> time of the last accepted spawn (rate limit)

  local function count()
    local n = 0
    for _ in pairs(photos.byProp) do n = n + 1 end
    return n
  end

  local function write(id)
    local d = photos.byProp[id]
    net.WriteUInt(id, 16)
    net.WriteString(d and d.url or '')
    net.WriteFloat(d and d.width or 0)
  end

  local function send(id)
    net.Start('photo_set')
    write(id)
    net.Broadcast()
  end

  -- hang a photo a couple of metres in front of the player, facing them
  function photos.spawn(p, url, width)
    url = cleanURL(url)
    if not url then return nil, 'that is not an http(s) url' end
    url = gurl.transform(url) -- a Dropbox/Drive/GitHub share page -> the file itself, for everyone
    if count() >= photos.MAX then return nil, 'too many photos on the server' end
    width = math.max(0.1, math.min(4, tonumber(width) or 1))
    local s = p.state
    local dx, dy, dz = util.viewDir(p.yaw or 0, p.pitch or 0)
    local dist = 2
    -- eye height, like the textscreen's !sign: the state y is the feet, eyes ~1.6 above
    local x, y, z = (s.x or 0) + dx * dist, (s.y or 0) + 1.6 + dy * dist, (s.z or 0) + dz * dist
    local pr, err = SV.spawnProp('crate', width, x, y, z, { owner = p })
    if not pr then return nil, err end
    -- face the player: the prop's +Z reads toward them (the textscreen convention)
    if pr.collider and not pr.collider:isDestroyed() then pr.collider:setOrientation(-(p.yaw or 0), 0, 1, 0) end
    SV.setGhost(pr)
    photos.byProp[pr.id] = { url = url, width = width }
    if p and p.tool and p.tool.undo then table.insert(p.tool.undo, pr) end
    send(pr.id)
    return pr
  end

  hook.Add('PlayerSay', 'photos', function(p, text)
    local url = text:match('^[!/%.]photo%s+(%S+)%s*$')
    if not url then return end
    local now = lovr.timer.getTime()
    if last[p.id] and now - last[p.id] < 1 then return '' end -- flooding: swallow silently
    last[p.id] = now
    local pr, err = photos.spawn(p, url)
    if pr then
      SV.msgPrint(p, 'Photo spawned as prop #' .. pr.id .. ' (physics gun moves it, Remover/Z removes it)')
      local d = photos.byProp[pr.id]
      -- the server's own photo and download hosts load for everyone (client/urls.lua), like the safe list
      if d and not gurl.check(d.url, require('server.photo_store').trustedHosts()) then
        local host = gurl.host(d.url) or '?'
        SV.msgPrint(p, host .. ' is not a safe image host: others see the photo only after url_allow ' .. host
          .. ' or cl_allow_any_url 1 (imgur, Discord, Dropbox, GitHub and other big hosts just work)')
      end
    else
      SV.msgPrint(p, 'Photo failed: ' .. tostring(err))
    end
    return '' -- keep the command out of the chat
  end)
  hook.Add('PlayerDisconnected', 'photos', function(p) last[p.id] = nil end)

  hook.Add('PropRemoved', 'photos', function(pr)
    if photos.byProp[pr.id] then
      photos.byProp[pr.id] = nil
      send(pr.id)
    end
  end)

  hook.Add('PlayerInitialSpawn', 'photos', function(p)
    local ids = {}
    for id in pairs(photos.byProp) do ids[#ids + 1] = id end
    table.sort(ids)
    net.Start('photo_full')
    net.WriteUInt(#ids, 16)
    for _, id in ipairs(ids) do write(id) end
    net.Send(p)
  end)

elseif CLIENT then
  ---------------------------------------------------------------------------
  -- client: fetch the images, cache them, draw them
  ---------------------------------------------------------------------------
  local cl = require 'client.game'
  local urls = require 'client.urls'
  local worldtext = require 'client.worldtext'

  photos.tex = {}    -- url -> texture
  photos.failed = {} -- url -> true
  photos.queued = {} -- url -> true (handed to the fetch thread)
  photos.blocked = {} -- url -> host: not fetched, the host is not trusted (client/urls.lua)

  -- the server's photo registry, mirrored here: photo_set updates one prop, photo_full the whole list
  local function readSet()
    local id = net.ReadUInt(16)
    local url = net.ReadString()
    local width = net.ReadFloat()
    if url == '' then
      photos.byProp[id] = nil
    else
      photos.byProp[id] = { url = url, width = width }
    end
  end
  net.Receive('photo_set', readSet)
  net.Receive('photo_full', function()
    for _ = 1, net.ReadUInt(16) do readSet() end
  end)

  -- the fetch runs on its own thread: the http plugin blocks, and a slow url must not freeze the frame
  local THREAD = [[
local okThread, threadModule = pcall(require, 'lovr.thread')
local outbox = okThread and threadModule.getChannel('photo_out')
-- a thread starts with only the default package paths: loading the filesystem registers the searchers
-- that find the http plugin next to the executable
pcall(require, 'lovr.filesystem')
local okHttp, http = pcall(require, 'http')
if not okThread then return end
local inbox = threadModule.getChannel('photo_in')
while true do
  local job = inbox:pop(true)
  if job == 'quit' then break end
  -- job = the url as the props and chat know it .. '\n' .. the url to fetch (gurl.transform's direct link)
  local url, fetch = job:match('^(.-)\n(.*)$')
  if not url then url, fetch = job, job end
  local ok, status, data
  if okHttp then ok, status, data = pcall(http.request, fetch) end
  if ok and status == 200 and data and #data > 0 then
    outbox:push(url .. '\n' .. data)
  else
    outbox:push('\1' .. url .. '\n' .. tostring(ok and status or data))
  end
end
]]

  local thread
  local function ensureThread()
    if not thread then
      thread = lovr.thread.newThread(THREAD)
      thread:start()
    end
  end

  -- write the downloaded bytes to the save folder and make a texture out of them
  local function cache(url, data)
    local ext = url:match('%.([%a%w]+)$') or 'img'
    if #ext > 5 then ext = 'img' end
    local path = 'download/photos/' .. photos.hash(url) .. '.' .. ext:lower()
    lovr.filesystem.createDirectory('download/photos')
    if not lovr.filesystem.write(path, data) then return nil end
    local ok, tex = pcall(lovr.graphics.newTexture, path)
    if ok and tex then
      photos.tex[url] = tex
      photos.failed[url] = nil
      return tex
    end
    -- not a decodable image (or the texture failed): drop the file so a retry can try again
    pcall(lovr.filesystem.remove, path)
    return nil
  end

  -- fetch a picture once; force skips the host check (the local player's own photodownload)
  local function request(url, force)
    if force and photos.blocked[url] then photos.failed[url], photos.blocked[url] = nil, nil end
    if photos.tex[url] or photos.queued[url] or photos.failed[url] then return end
    local fetch = gurl.transform(url) -- chat links arrive as typed; the server already transformed !photo's
    if not force then
      local ok, _, host = urls.allowed(fetch)
      if not ok then
        photos.failed[url] = true
        photos.blocked[url] = host or '?'
        urls.notifyBlocked(fetch, 'Picture')
        return
      end
    end
    photos.queued[url] = true
    if selenite.available then
      -- async: the callback fires from selenite.pump() in the client loop; no thread, no blocking
      local handle = selenite.get(fetch, { timeout_ms = 20000 }, function(ok, status, body, err)
        photos.queued[url] = nil
        if ok and body and #body > 0 then
          if not cache(url, body) then photos.failed[url] = true end
        else
          photos.failed[url] = true
          print('photos: could not fetch ' .. url .. ': ' .. tostring(err or status))
        end
      end)
      if handle then return end
    end
    ensureThread()
    lovr.thread.getChannel('photo_in'):push(url .. '\n' .. fetch)
  end
  photos.requestURL = request -- the chat's inline photos (client/chatimg.lua) fetch through here

  -- url_allow / cl_allow_any_url changed: pictures that were blocked may load now
  hook.Add('URLPolicyChanged', 'photos', function()
    for url in pairs(photos.blocked) do photos.failed[url] = nil end
    photos.blocked = {}
  end)

  -- collect finished fetches (once a frame); on success make the texture, on failure remember it
  local function pump()
    if not thread then return end
    local err = thread:getError()
    if err then
      print('photos: fetch thread failed: ' .. tostring(err))
      thread = nil
      for url in pairs(photos.queued) do photos.failed[url] = true photos.queued[url] = nil end
      return
    end
    local msg = lovr.thread.getChannel('photo_out'):pop(false)
    while msg do
      local url, rest = msg:match('^(.-)\n(.*)$')
      if url and url:byte(1) == 1 then
        url = url:sub(2)
        photos.failed[url] = true
        photos.queued[url] = nil
        print('photos: could not fetch ' .. url .. ': ' .. tostring(rest))
      elseif url then
        local tex = cache(url, rest)
        photos.queued[url] = nil
        if not tex then photos.failed[url] = true end
      end
      msg = lovr.thread.getChannel('photo_out'):pop(false)
    end
  end

  hook.Add('Think', 'photos', function()
    pump()
    -- every photo prop the server told us about: make sure the client draws it itself (view.lua skips
    -- customDraw props and runs the DrawProp hook instead), and start fetching its image
    for id, d in pairs(photos.byProp) do
      local pr = cl.props[id]
      if pr and not pr.photoApplied then
        pr.photoApplied = true
        pr.customDraw = true
      end
      request(d.url)
    end
    -- props that are no longer photos: hand their drawing back to view.lua
    for id, pr in pairs(cl.props) do
      if pr.photoApplied and not photos.byProp[id] then pr.photoApplied, pr.customDraw = nil, nil end
    end
  end)

  -- the picture, drawn back to back so it reads from both sides
  hook.Add('DrawProp', 'photos', function(pass, pr, x, y, z, q)
    local d = photos.byProp[pr.id]
    if not d then return end
    local tex = photos.tex[d.url]
    local width = d.width or 1
    local height = width
    if tex then
      local tw, th = tex:getDimensions()
      if tw and th and th > 0 then height = width * th / tw end
    end
    pass:push('state')
    pass:setShader() -- unlit: the picture shows itself
    pass:setBlendMode('alpha', 'alphamultiply')
    pass:setFaceCull('none')
    local m = mat4(x, y, z, q)
    if tex then
      pass:setColor(1, 1, 1)
      pass:setMaterial(tex)
    else
      pass:setColor(0.1, 0.1, 0.12, 0.9) -- still loading / failed: a dark panel
    end
    -- back to back so the picture reads from either side; the plane is scaled to width x height.
    -- the two copies sit 1 cm apart along the normal, else they z-fight and the mirrored one shows
    for side = 0, 1 do
      pass:plane(mat4(m):rotate(side * math.pi, 0, 1, 0):translate(0, 0, 0.01):scale(width, height, 1))
    end
    pass:setMaterial()
    local host = not tex and photos.blocked[d.url]
    if host then
      -- a blocked picture says why, on both sides, just in front of the panel
      for side = 0, 1 do
        local sm = mat4(m):rotate(side * math.pi, 0, 1, 0):translate(0, 0, 0.02)
        local px, py, pz = sm:getPosition()
        local text = 'not loaded: ' .. host .. ' (url_allow ' .. host .. ')'
        local h = math.min(width * 0.06, width * 1.8 / math.max(1, #text))
        worldtext.drawQuat(pass, text, px, py, pz, h, quat(sm:getOrientation()), 1, 0.85, 0.5, 1)
      end
    end
    pass:setColor(1, 1, 1)
    pass:pop('state')
    return true
  end)

  ---------------------------------------------------------------------------
  -- client: uploading photos to the server (4.1). Take a photo with the camera weapon, or
  -- !uploadphoto <file> / uploadphoto <file>, and it is hung in the world for everyone: the
  -- client asks the server for a JWT over the game connection (photo_token_req -> photo_token),
  -- then POSTs the image to the server's HTTP endpoint on a background thread (a slow upload
  -- never freezes the frame). The server stores it content-addressed, spawns it as a photo prop
  -- for the uploader and returns the url; the picture then shows up like any !photo.
  ---------------------------------------------------------------------------
  local con = require 'shared.convar'
  local json = require 'lib.json'
  local uploadVar = con.var({ name = 'cl_photoupload', default = 1, help = 'Photos taken with the camera weapon are uploaded to the server and hung in the world' })

  local UPLOAD_THREAD = [[
local okThread, threadModule = pcall(require, 'lovr.thread')
local outbox = okThread and threadModule.getChannel('photo_up_out')
-- a thread starts with only the default package paths: loading the filesystem registers the searchers
-- that find the http plugin next to the executable
pcall(require, 'lovr.filesystem')
local okHttp, http = pcall(require, 'http')
if not okThread then return end
local inbox = threadModule.getChannel('photo_up_in')
while true do
  local job = inbox:pop(true)
  if job == 'quit' then break end
  -- job = endpoint .. '\n' .. jwt .. '\n' .. raw image bytes (the endpoint and jwt never contain a newline)
  local nl1 = job:find('\n', 1, true)
  local endpoint = job:sub(1, nl1 - 1)
  local rest = job:sub(nl1 + 1)
  local nl2 = rest:find('\n', 1, true)
  local jwt = rest:sub(1, nl2 - 1)
  local data = rest:sub(nl2 + 1)
  local ok, status, body
  if okHttp then
    ok, status, body = pcall(http.request, endpoint, {
      method = 'POST', data = data,
      headers = { Authorization = 'Bearer ' .. jwt },
    })
  else
    ok, status, body = false, nil, 'the http plugin is not available'
  end
  outbox:push(tostring(ok) .. '\n' .. tostring(status) .. '\n' .. tostring(body))
end
]]

  local uploadThread
  local upQueue = {}   -- { data =, path = } images waiting for a token
  local upAsked = false -- a photo_token_req is in flight

  local function ensureUploadThread()
    if not uploadThread then
      uploadThread = lovr.thread.newThread(UPLOAD_THREAD)
      uploadThread:start()
    end
  end

  -- read a local image file and queue it for upload; true if it was queued
  function photos.uploadFile(path)
    path = tostring(path or ''):gsub('^%s+', ''):gsub('%s+$', ''):gsub('^["\'](.-)["\']$', '%1')
    if path == '' then con.print('uploadphoto: give a file path') return false end
    local data = lovr.filesystem.read(path)
    if not data then
      con.print('uploadphoto: cannot read "' .. path .. '" (it must be under the game or save folder)')
      return false
    end
    -- the server must know the photo_token_req string, i.e. support uploads; net.Start errors otherwise
    local ok = pcall(function() net.Start('photo_token_req') net.SendToServer() end)
    if not ok then
      con.print('uploadphoto: the server does not support photo uploads')
      return false
    end
    upAsked = true
    upQueue[#upQueue + 1] = { data = data, path = path }
    return true
  end

  -- the download button behind a photo: !photodownload <url> saves the picture under
  -- download/photos/ in the save folder (the fetch thread caches it anyway once it is shown)
  function photos.downloadFile(arg)
    local url = cleanURL(arg)
    if not url then con.print('photodownload: give an http(s) url') return false end
    request(url, true) -- you asked for this one yourself: no host check
    local ext = url:match('%.([%a%w]+)$') or 'img'
    if #ext > 5 then ext = 'img' end
    con.print(('photodownload: %s -> %s/download/photos/%s.%s'):format(url,
      lovr.filesystem.getSaveDirectory(), hash(url), ext:lower()))
    return true
  end

  net.Receive('photo_token', function()
    local endpoint = net.ReadString()
    local jwt = net.ReadString()
    upAsked = false
    ensureUploadThread()
    local q = upQueue
    upQueue = {}
    for _, item in ipairs(q) do
      lovr.thread.getChannel('photo_up_in'):push(endpoint .. '\n' .. jwt .. '\n' .. item.data)
    end
  end)

  -- collect finished uploads once a frame
  local function pumpUploads()
    if not uploadThread then return end
    local err = uploadThread:getError()
    if err then
      con.print('uploadphoto: upload thread failed: ' .. tostring(err))
      uploadThread = nil
      return
    end
    local msg = lovr.thread.getChannel('photo_up_out'):pop(false)
    while msg do
      local nl1 = msg:find('\n', 1, true)
      local okS = msg:sub(1, nl1 - 1)
      local rest = msg:sub(nl1 + 1)
      local nl2 = rest:find('\n', 1, true)
      local statusS = rest:sub(1, nl2 - 1)
      local bodyS = rest:sub(nl2 + 1)
      if okS == 'true' and tonumber(statusS) == 200 then
        local okj, j = pcall(json.decode, bodyS)
        if okj and type(j) == 'table' and j.ok then
          con.print(('uploadphoto: %s (%s bytes) - it is a photo prop now, physics gun moves it, Remover/Z removes it')
            :format(tostring(j.url), tostring(j.size)))
        else
          con.print('uploadphoto: unexpected server reply: ' .. bodyS)
        end
      else
        con.print('uploadphoto: failed: ' .. bodyS)
      end
      msg = lovr.thread.getChannel('photo_up_out'):pop(false)
    end
  end
  hook.Add('Think', 'photos_upload', function() pumpUploads() end)

  con.cmd('uploadphoto', function(args, rest)
    if rest == '' then con.print('usage: uploadphoto <path>') return end
    photos.uploadFile(rest)
  end, 'uploadphoto <path>: upload a local image file to the server and hang it in the world')

  -- !uploadphoto <path> / .uploadphoto / /uploadphoto in chat (kept out of the global chat)
  hook.Add('ChatSend', 'photos_upload', function(text)
    local cmd, rest = text:match('^[!/%.](%a+)%s+(.*)$')
    if cmd ~= 'uploadphoto' then return end
    photos.uploadFile(rest)
    return true
  end)

  -- !photodownload <url>: the download button behind a photo, saved under download/photos/
  hook.Add('ChatSend', 'photos_download', function(text)
    local cmd, rest = text:match('^[!/%.](%a+)%s+(.*)$')
    if cmd ~= 'photodownload' then return end
    photos.downloadFile(rest)
    return true
  end)
  con.cmd('photodownload', function(args, rest)
    if rest == '' then con.print('usage: photodownload <url>') return end
    photos.downloadFile(rest)
  end, 'photodownload <url>: save the photo at <url> locally (download/photos/)')

  -- the camera weapon saves its photo to screenshots/ (main.lua fires PhotoCaptured); upload it
  hook.Add('PhotoCaptured', 'photos_upload', function(path, prefix)
    if prefix ~= 'photo' or not uploadVar:bool() then return end
    photos.uploadFile(path)
  end)
end

return photos