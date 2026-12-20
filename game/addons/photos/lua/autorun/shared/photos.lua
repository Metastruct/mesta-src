-- Photos: floating images in the world, like GMod's PhoSpawna/DT image spawns.
--   !photo <url>   in chat: hang the image at <url> right in front of you (http/https only)
-- Every photo is a ghost prop (server sv.setGhost): it touches nothing and floats, but the physics gun
-- moves it, E carries it, the Remover tool removes it and Z undoes it - the same life cycle as the
-- textscreen addon. Each client fetches the image itself (the http plugin, on a background thread so a
-- slow url never freezes the frame) and caches it in the save folder as download/photos/<hash>.<ext>.
-- Readable from both sides: the picture is drawn twice, back to back, so it shows from either side.
--
-- Net: photo_set (server -> everyone) u16 prop id, str url ('' = gone), float width;
--      photo_full (server -> joiner) u16 count, then photo_set's fields x n.

local photos = {}
_G.photos = photos

local net = require 'shared.net'   -- networking (AddNetworkString, Start, ...)
local util = require 'shared.util' -- viewDir and friends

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

  photos.tex = {}    -- url -> texture
  photos.failed = {} -- url -> true
  photos.queued = {} -- url -> true (handed to the fetch thread)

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
  local url = inbox:pop(true)
  if url == 'quit' then break end
  local ok, status, data
  if okHttp then ok, status, data = pcall(http.request, url) end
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

  local function request(url)
    if photos.tex[url] or photos.queued[url] or photos.failed[url] then return end
    photos.queued[url] = true
    ensureThread()
    lovr.thread.getChannel('photo_in'):push(url)
  end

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
    pass:setColor(1, 1, 1)
    pass:pop('state')
    return true
  end)
end

return photos