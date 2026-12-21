-- Media player entity (GMod's movie entity, our way): a spawnable video screen everyone sees.
--   !movie <url> [width]   in chat: hang a movie right in front of you (http/https only)
-- The server treats it like the photos addon: a ghost prop (server sv.setGhost) - it touches nothing
-- and floats, but the physics gun moves it, E carries it, the Remover tool removes it and Z undoes
-- it. The server broadcasts the url; every client plays the stream itself (the video addon's ffmpeg
-- subprocess pipes) and draws it on the prop. A worldui control bar hangs under the video: elapsed
-- time, and a seekable progress bar when the duration is known (ffprobe, on a background thread).
-- Seeking restarts the ffmpeg pipe with -ss <t> (input seeking: fast, keyframe-accurate on urls too).
-- Links: the server turns share links into direct downloads (lib/gurl.lua) and warns the spawner about hosts
-- that are not on gurl's safe list; a client plays only safe hosts, the game server and hosts it allowed
-- (client/urls.lua: url_allow <host>, cl_allow_any_url 1). A blocked movie's bar says so; allowing starts it.
-- Movies from any host but the game server's play as single files only (video.RESTRICT_ARGS: no HLS/DASH
-- playlists or concat lists, whose segments could sit on any host).
--
-- Net: movie_set (server -> everyone) u16 prop id, str url ('' = gone), float width;
--      movie_full (server -> joiner) u16 count, then movie_set's fields x n.

local mediaplayer = {}
_G.mediaplayer = mediaplayer

local net = require 'shared.net'
local util = require 'shared.util'
local gurl = require 'lib.gurl'

-- only plain http(s) urls, no control characters (the photos addon's rule): keeps file://, data: out
local function cleanURL(u)
  u = tostring(u or ''):gsub('%s+', '')
  if #u == 0 or #u > 1000 then return nil end
  if u:find('[\r\n\1-\31\127]') then return nil end
  if not u:match('^https?://') then return nil end
  return u
end
mediaplayer.cleanURL = cleanURL

mediaplayer.MAX = 64      -- server cap on live movies
mediaplayer.MIN_W, mediaplayer.MAX_W = 0.5, 8 -- world width bounds in meters

if SERVER then
  net.AddNetworkString('movie_set')
  net.AddNetworkString('movie_full')

  local movies = {} -- prop id -> { url, width }
  mediaplayer.byProp = movies
  local last = {}   -- player id -> time of the last accepted spawn (rate limit)

  local function count()
    local n = 0
    for _ in pairs(movies) do n = n + 1 end
    return n
  end

  local function write(id)
    local d = movies[id]
    net.WriteUInt(id, 16)
    net.WriteString(d and d.url or '')
    net.WriteFloat(d and d.width or 0)
  end

  local function send(id)
    net.Start('movie_set')
    write(id)
    net.Broadcast()
  end

  -- hang a movie a couple of metres in front of the player, facing them
  function mediaplayer.spawn(p, url, width)
    url = cleanURL(url)
    if not url then return nil, 'that is not an http(s) url' end
    url = gurl.transform(url) -- a Dropbox/Drive/GitHub share page -> the file itself
    if count() >= mediaplayer.MAX then return nil, 'too many movies on the server' end
    width = math.max(mediaplayer.MIN_W, math.min(mediaplayer.MAX_W, tonumber(width) or 2))
    local s = p.state
    local dx, dy, dz = util.viewDir(p.yaw or 0, p.pitch or 0)
    local dist = 2 + width * 0.5
    -- eye height, like the photos' !photo: the state y is the feet, eyes ~1.6 above
    local x, y, z = (s.x or 0) + dx * dist, (s.y or 0) + 1.6 + dy * dist, (s.z or 0) + dz * dist
    local pr, err = SV.spawnProp('crate', width, x, y, z, { owner = p })
    if not pr then return nil, err end
    -- face the player: the prop's +Z reads toward them (the textscreen convention)
    if pr.collider and not pr.collider:isDestroyed() then pr.collider:setOrientation(-(p.yaw or 0), 0, 1, 0) end
    SV.setGhost(pr)
    movies[pr.id] = { url = url, width = width }
    if p and p.tool and p.tool.undo then table.insert(p.tool.undo, pr) end
    send(pr.id)
    return pr
  end

  hook.Add('PlayerSay', 'mediaplayer', function(p, text)
    local url, width = text:match('^[!/%.]movie%s+(%S+)%s*(.*)$')
    if not url then return end
    local now = lovr.timer.getTime()
    if last[p.id] and now - last[p.id] < 1 then return '' end -- flooding: swallow silently
    last[p.id] = now
    local pr, err = mediaplayer.spawn(p, url, width)
    if pr then
      SV.msgPrint(p, 'Movie spawned as prop #' .. pr.id .. ' (physics gun moves it, Remover/Z removes it)')
      local d = movies[pr.id]
      -- the server's own photo and download hosts play for everyone (client/urls.lua), like the safe list
      if d and not gurl.check(d.url, require('server.photo_store').trustedHosts()) then
        local host = gurl.host(d.url) or '?'
        SV.msgPrint(p, host .. ' is not a safe host: others see the movie only after url_allow ' .. host
          .. ' or cl_allow_any_url 1')
      end
    else
      SV.msgPrint(p, 'Movie failed: ' .. tostring(err))
    end
    return '' -- keep the command out of the chat
  end)
  hook.Add('PlayerDisconnected', 'mediaplayer', function(p) last[p.id] = nil end)

  hook.Add('PropRemoved', 'mediaplayer', function(pr)
    if movies[pr.id] then
      movies[pr.id] = nil
      send(pr.id)
    end
  end)

  hook.Add('PlayerInitialSpawn', 'mediaplayer', function(p)
    local ids = {}
    for id in pairs(movies) do ids[#ids + 1] = id end
    table.sort(ids)
    net.Start('movie_full')
    net.WriteUInt(#ids, 16)
    for _, id in ipairs(ids) do write(id) end
    net.Send(p)
  end)

elseif CLIENT then
  ---------------------------------------------------------------------------
  -- client: play each movie the server knows about, draw it on its prop, hang a control bar under it
  ---------------------------------------------------------------------------
  local cl = require 'client.game'
  local worldui = require 'client.worldui'
  local ui = require 'client.ui'
  local urls = require 'client.urls'

  mediaplayer.byProp = {} -- prop id -> { url, width, rec, duration, ended }
  local warnedVideo = false

  local function videoLib()
    local v = _G.video -- the video addon (alphabetically later, so it may not have loaded yet at load time)
    if not v and not warnedVideo then
      warnedVideo = true
      print('mediaplayer: the video addon is not loaded; movie props will not play')
    end
    return v
  end

  local function readSet()
    local id = net.ReadUInt(16)
    local url = net.ReadString()
    local width = net.ReadFloat()
    if url == '' then mediaplayer.stop(id) else mediaplayer.play(id, url, width) end
  end
  net.Receive('movie_set', readSet)
  net.Receive('movie_full', function()
    for _ = 1, net.ReadUInt(16) do readSet() end
  end)

  -- the control bar's layout, in the screen's pixels (shared by drawing and clicking)
  local BARW, BARH = 720, 120
  local TRACK = { x = 20, y = BARH - 44, w = BARW - 40, h = 16 }

  local function fmtTime(t)
    if not t then return '--:--' end
    t = math.max(0, math.floor(t))
    return ('%02d:%02d'):format(math.floor(t / 60), t % 60)
  end

  local function drawBar(id, pass, w, h)
    local d = mediaplayer.byProp[id]
    if not d then return end
    local rec = d.rec
    local dead = d.ended or (rec and rec.destroyed)
    local elapsed = rec and not rec.destroyed and (rec.offset + rec.frames / rec.fps) or 0
    local dur = d.duration

    ui.rect(pass, 0, 0, w, h, 0.07, 0.07, 0.09, 0.92)
    ui.rect(pass, 0, 0, w, 3, 0.35, 0.75, 0.35, 1) -- accent line

    if d.blocked then
      ui.text(pass, 'not playing: ' .. d.blocked .. ' is not a safe host (it would see your IP)', TRACK.x, 30, 24,
        1, 0.85, 0.5, 1, 'left', 'middle')
      ui.text(pass, 'url_allow ' .. d.blocked .. ' or cl_allow_any_url 1 plays it', TRACK.x, TRACK.y + TRACK.h / 2, 22,
        0.75, 0.75, 0.8, 1, 'left', 'middle')
      return
    end
    local label = dead and 'stream ended' or (dur and dur > 0
      and (fmtTime(elapsed % dur) .. ' / ' .. fmtTime(dur)) or fmtTime(elapsed))
    ui.text(pass, label, w - TRACK.x, 30, 26, 1, 1, 1, 1, 'right', 'middle')
    -- the url runs up to the time label: cut it to whatever fits
    local src = d.url
    local maxW = w - 2 * TRACK.x - ui.textWidth(label, 26) - 16
    while #src > 1 and ui.textWidth(src .. '...', 24) > maxW do src = src:sub(1, #src - 1) end
    if src ~= d.url then src = src .. '...' end
    ui.text(pass, src, TRACK.x, 30, 24, 0.75, 0.75, 0.8, 1, 'left', 'middle')

    ui.rect(pass, TRACK.x, TRACK.y, TRACK.w, TRACK.h, 0.18, 0.18, 0.22, 1)
    if dur and dur > 0 and not dead then
      ui.rect(pass, TRACK.x, TRACK.y, TRACK.w * math.min(1, (elapsed % dur) / dur), TRACK.h, 0.35, 0.75, 0.35, 1)
    elseif not dead then
      ui.text(pass, 'duration unknown - no seeking', TRACK.x + TRACK.w / 2, TRACK.y + TRACK.h / 2, 18,
        0.6, 0.6, 0.65, 1, 'center', 'middle')
    end
  end

  local function barClick(id, x, y)
    local d = mediaplayer.byProp[id]
    if not d or d.duration == nil or d.duration <= 0 then return end -- nothing to seek to without a duration
    if x >= TRACK.x - 8 and x <= TRACK.x + TRACK.w + 8 and y >= TRACK.y - 10 and y <= TRACK.y + TRACK.h + 10 then
      local frac = math.max(0, math.min(1, (x - TRACK.x) / TRACK.w))
      local v = _G.video
      if v and d.rec and not d.rec.destroyed then v.seek(d.rec, frac * d.duration) end
    end
  end

  -- where the bar hangs: under the video, on the prop's pose. Returns the width in meters (worldui contract).
  local function attachPose(id, pose)
    local d = mediaplayer.byProp[id]
    local pr = cl.props[id]
    if not d or not pr or not pr.collider or pr.collider:isDestroyed() then return nil end
    local x, y, z, a, ax, ay, az = pr.collider:getPose()
    local rec = d.rec
    local vh = rec and rec.h or (d.width * 9 / 16)
    local barM = d.width * BARH / BARW
    pose:identity():translate(x, y - vh / 2 - barM / 2 - 0.02, z):rotate(a, ax, ay, az)
    return d.width
  end

  local function ensureScreen(id)
    local name = 'movie_' .. id
    local s = worldui.new(name, {
      w = BARW, h = BARH, attached = true,
      draw = function(pass, w, h) drawBar(id, pass, w, h) end,
      click = function(x, y) barClick(id, x, y) end,
      follow = function(pose) return attachPose(id, pose) end,
    })
    worldui.open(s)
    return s
  end

  function mediaplayer.play(id, url, width)
    local d = mediaplayer.byProp[id]
    if d and d.url == url then return end -- already playing exactly this
    mediaplayer.stop(id)
    width = width or 2
    local ok, _, host = urls.allowed(url)
    if not ok then
      -- not fetched at all: ffmpeg would show the host our IP. The bar says why; allowing it replays (below)
      mediaplayer.byProp[id] = { url = url, width = width, blocked = host or '?' }
      urls.notifyBlocked(url, 'Movie')
      ensureScreen(id)
      return
    end
    local v = videoLib()
    if not v then return end
    -- someone else's link: no playlists (HLS/DASH/concat fetch more URLs, on any host), unless the server serves it
    local restricted = not urls.isServerHost(url)
    local rec = v.create({
      src = url, w = width, audio = true, drawn = true, -- the prop's DrawProp hook draws the video
      restricted = restricted,
      posFn = function() -- keep the audio source on the prop, wherever the physics gun takes it
        local pr = cl.props[id]
        if not pr or not pr.collider or pr.collider:isDestroyed() then return nil end
        local x, y, z = pr.collider:getPose()
        return x, y, z
      end,
    })
    if not rec then return end
    mediaplayer.byProp[id] = { url = url, width = width, rec = rec, duration = nil, ended = false }
    v.probe(url, function(sec) -- ffprobe on a thread; nil when the duration is unknown (live streams)
      local d = mediaplayer.byProp[id]
      if d then d.duration = sec end
    end, restricted)
    ensureScreen(id)
  end

  function mediaplayer.stop(id)
    local d = mediaplayer.byProp[id]
    if not d then return end
    mediaplayer.byProp[id] = nil
    if d.rec then
      local v = _G.video
      if v then v.destroy(d.rec) end
    end
    local s = worldui.screens['movie_' .. id]
    if s then
      worldui.close(s)
      worldui.screens['movie_' .. id] = nil
    end
  end

  -- url_allow / cl_allow_any_url changed: try the blocked movies again
  hook.Add('URLPolicyChanged', 'mediaplayer', function()
    local again = {}
    for id, d in pairs(mediaplayer.byProp) do
      if d.blocked then again[#again + 1] = { id, d.url, d.width } end
    end
    for _, a in ipairs(again) do
      mediaplayer.stop(a[1])
      mediaplayer.play(a[1], a[2], a[3])
    end
  end)

  -- mark the movie props like the photos mark theirs: view.lua skips customDraw props and runs
  -- the DrawProp hook instead, which is where the video texture goes
  hook.Add('Think', 'mediaplayer', function()
    for id in pairs(mediaplayer.byProp) do
      local pr = cl.props[id]
      if pr and not pr.movieApplied then
        pr.movieApplied = true
        pr.customDraw = true
      end
    end
    for id, pr in pairs(cl.props) do
      if pr.movieApplied and not mediaplayer.byProp[id] then pr.movieApplied, pr.customDraw = nil, nil end
    end
  end)

  -- the video, drawn back to back on the prop so it reads from either side (the photos pattern)
  hook.Add('DrawProp', 'mediaplayer', function(pass, pr, x, y, z, q)
    local d = mediaplayer.byProp[pr.id]
    if not d then return end
    local rec = d.rec
    local tex = rec and rec.tex
    local width = d.width or 2
    local height = rec and rec.h or (width * 9 / 16)
    pass:push('state')
    pass:setShader() -- unlit: the video shows itself
    pass:setBlendMode('alpha', 'alphamultiply')
    pass:setFaceCull('none')
    local m = mat4(x, y, z, q)
    if tex and not rec.destroyed then
      pass:setColor(1, 1, 1)
      pass:setMaterial(tex)
    else
      pass:setColor(0.1, 0.1, 0.12, 0.9) -- not playing / failed: a dark panel
    end
    -- back to back, the two copies 1 cm apart along the normal, else they z-fight (the photos trick)
    for side = 0, 1 do
      pass:plane(mat4(m):rotate(side * math.pi, 0, 1, 0):translate(0, 0, 0.01):scale(width, height, 1))
    end
    pass:setMaterial()
    pass:setColor(1, 1, 1)
    pass:pop('state')
    return true
  end)
end

return mediaplayer