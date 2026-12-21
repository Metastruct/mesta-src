-- video: play a video file or URL in the world, GMod-style. ffmpeg runs as a subprocess and pipes
-- raw frames here: video as RGBA, audio as s16 PCM into an AudioStream played by a spatial source.
-- No engine changes needed; embedding libmpv in the lovr process segfaults (dual-Lua symbol
-- interposition, docs/agents-experiments.md), so everything goes out-of-process.
--
-- The pipes are read on the main thread with non-blocking fcntl reads (FFI popen/fileno/fcntl/read,
-- LuaJIT ffi everywhere): the game keeps its frame rate, video arrives at ffmpeg's -re pace and a
-- Think that finds a whole frame uploads it. (Windows has no fcntl, so reads block there - the old
-- io.popen behaviour; the game still runs, video updates at its own pace.)
--
-- Instances: video.create(opts) starts one stream and any number can run at once; the mediaplayer
-- addon binds instances to world props (posFn places the audio, drawn = the prop draws the video).
-- video.play/stop and the `video` console/chat command remain the single local video in front of
-- your eyes. video.seek(rec, t) restarts the pipe from t seconds (-ss input seeking); video.probe
-- asks ffprobe (on a thread) for a stream's duration, for progress bars.
-- opts.restricted (video.create, video.probe's third argument): a link someone else pasted. ffmpeg then gets
-- video.RESTRICT_ARGS: only http(s) and single-file containers, so an HLS/DASH playlist or a concat list on an
-- allowed host cannot make every viewer fetch segments from another host (client/urls.lua).
--
-- Commands: video <src|off>  (console), !video <src> (chat, local only - it does not go to the server).
-- convars: cl_video_width (world width in meters), cl_video_w/h (decode resolution), cl_video_fps,
-- cl_video_audio (0 disables the audio pipe).

local con = require 'shared.convar'
local util = require 'shared.util'
local view = require 'client.view'
local input = require 'client.input'
local ffi = require 'ffi'

local video = { playing = nil, instances = {}, nextId = 0 }
_G.video = video

local widthVar = con.var({ name = 'cl_video_width', default = 4, flags = { archive = true },
  help = 'World width of the video screen in meters' })
local fpsVar = con.var({ name = 'cl_video_fps', default = 24, flags = { archive = true },
  help = 'Frame rate the video is decoded at' })
local audioVar = con.var({ name = 'cl_video_audio', default = 1, flags = { archive = true },
  help = '1: play the video audio, 0: mute' })
local decWVar = con.var({ name = 'cl_video_w', default = 640, flags = { archive = true },
  help = 'Decode width in pixels' })
local decHVar = con.var({ name = 'cl_video_h', default = 360, flags = { archive = true },
  help = 'Decode height in pixels' })

local isWin = package.config:sub(1, 1) == '\\'
local SQ = "'" -- single quote, as a value so the quoting below stays readable
local function q(s) -- quote for sh (posix) or cmd (windows)
  s = tostring(s)
  if isWin then return '"' .. s:gsub('"', '\\"') .. '"' end
  -- sh: wrap in single quotes; an embedded ' becomes '''. The gsub replacement below is:
  -- SQ (close the quote), \\ (an escaped quote), SQ SQ (re-open the quote)
  return SQ .. s:gsub(SQ, SQ .. '\\' .. SQ .. SQ) .. SQ
end
local nul = isWin and '2>nul' or '2>/dev/null'

-- this LuaJIT build does not auto-declare ffi.C symbols; declare the libc calls the posix path needs
if ffi and not isWin then
  ffi.cdef([[
    typedef struct _IO_FILE FILE;
    FILE* popen(const char* cmd, const char* mode);
    int pclose(FILE*);
    int fileno(FILE*);
    int fcntl(int fd, int cmd, ...);
    long read(int fd, void* buf, unsigned long count);
    int* __errno_location(void);
  ]])
end

-- open a command's stdout pipe; on posix make the read end non-blocking
local function openPipe(cmd)
  if ffi and not isWin then
    local f = ffi.C.popen(cmd, 'r')
    if f == nil then return nil end
    local fd = ffi.C.fileno(f)
    if fd < 0 then ffi.C.pclose(f) return nil end
    ffi.C.fcntl(fd, 4, 2048) -- F_SETFL, O_NONBLOCK
    return { file = f, fd = fd, blocking = false }
  end
  local f = io.popen(cmd)
  return f and { file = f, blocking = true } or nil
end

local EAGAIN = 11
-- read into buf at offset; returns n >= 0 (bytes), 0 at end of stream, -1 when it would block
local function pipeRead(pipe, buf, offset, want)
  if pipe.blocking then
    local data = pipe.file:read(want - offset)
    if not data then return 0 end
    if #data > 0 then ffi.copy(buf + offset, data, #data) end
    return #data
  end
  local n = ffi.C.read(pipe.fd, buf + offset, want - offset)
  if n >= 0 then return n end
  local err = ffi.C.__errno_location()
  if err[0] == EAGAIN or err[0] == 4 then return -1 end -- EAGAIN, EINTR
  return 0 -- a real error (or EOF handled above) ends the stream
end

local DEFAULT_SRC = 'https://archive.org/download/BigBuckBunny/big_buck_bunny_480p_h264.mov'

-- input options for restricted sources: no hls, dash, concat (they fetch more URLs), no file/data/pipe protocols
video.RESTRICT_ARGS = '-protocol_whitelist http,https,tcp,tls '
  .. '-format_whitelist mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,ogg,mp3,wav,flac,avi,flv,mpegts '
local function inputArgs(rec) return rec.restricted and video.RESTRICT_ARGS or '' end

-- the two ffmpeg commands a record plays: -ss (when seeking) goes before -i, so it seeks the input
local function videoCmd(rec)
  return ('ffmpeg -nostdin %s%s-re -stream_loop -1 -i %s -an -f rawvideo -pix_fmt rgba -s %dx%d -r %d - %s')
    :format(inputArgs(rec), rec.offset > 0 and ('-ss ' .. rec.offset .. ' ') or '', q(rec.src), rec.W, rec.H,
      rec.fps, nul)
end
local function audioCmd(rec)
  return ('ffmpeg -nostdin %s%s-re -stream_loop -1 -i %s -vn -f s16le -ac 2 -ar 48000 - %s')
    :format(inputArgs(rec), rec.offset > 0 and ('-ss ' .. rec.offset .. ' ') or '', q(rec.src), nul)
end

local function closePipes(rec)
  for _, pipe in ipairs({ rec.vpipe, rec.apipe }) do
    if pipe then
      if pipe.blocking then pcall(function() pipe.file:close() end)
      else pcall(ffi.C.pclose, pipe.file) end
    end
  end
  rec.vpipe, rec.apipe = nil, nil
end

-- (re)open the pipes after a seek or a failed start; marks the record failed when ffmpeg will not run
function video.openPipes(rec)
  closePipes(rec)
  rec.vpipe = openPipe(videoCmd(rec))
  if not rec.vpipe then
    rec.failed = 'could not start ffmpeg - is it installed and on PATH?'
    print('video: ' .. rec.failed)
    video.destroy(rec)
    return false
  end
  rec.failed = nil
  if rec.audioOn then
    rec.apipe = openPipe(audioCmd(rec))
    if not rec.apipe then
      rec.audioOn = false -- the video alone still plays
      print('video: could not start the audio pipe; playing muted')
    end
  end
  return true
end

-- start one stream. opts: src, x/y/z/yaw (screen placement, local videos), w (world width in meters),
-- audio (bool), drawn (true: someone else draws rec.tex - the mediaplayer addon does, on a prop),
-- posFn (function(rec) -> x, y, z: moves rec's audio source every frame), onEof (function(rec)),
-- restricted (true: video.RESTRICT_ARGS, for links other people chose).
function video.create(opts)
  opts = opts or {}
  video.nextId = video.nextId + 1
  local W, H = decWVar:num(), decHVar:num()
  local rec = {
    id = video.nextId, src = (opts.src and opts.src ~= '' and opts.src or DEFAULT_SRC),
    W = W, H = H, fps = math.max(1, fpsVar:num()),
    frameBytes = W * H * 4,
    tex = lovr.graphics.newTexture(W, H, { usage = { 'transfer', 'sample' } }),
    img = lovr.data.newImage(W, H, 'rgba8'),
    vbuf = ffi.new('uint8_t[?]', W * H * 4),
    vhave = 0, vpipe = nil,
    audioOn = opts.audio ~= false,
    abuf = nil, ahave = 0, chunkBytes = 0, stream = nil, src2 = nil,
    x = opts.x, y = opts.y, z = opts.z, yaw = opts.yaw or 0,
    w = opts.w or widthVar:num(),
    offset = 0, frames = 0, t0 = lovr.timer.getTime(),
    posFn = opts.posFn, onEof = opts.onEof, drawn = opts.drawn, restricted = opts.restricted and true or false,
  }
  rec.h = rec.w * H / W
  rec.ptr = rec.img:getPointer()
  if rec.audioOn then
    rec.chunkBytes = 4800 * 4 -- 100 ms of s16 stereo
    rec.abuf = ffi.new('uint8_t[?]', rec.chunkBytes)
    rec.stream = lovr.data.newAudioStream(48000, 'i16', 2, 48000) -- 1 s buffer
    rec.src2 = lovr.audio.newSource(rec.stream, { spatial = true })
    local sounds = require 'client.sounds'
    sounds.spatialize(rec.src2, 8, 0.25)
    if rec.x then rec.src2:setPosition(rec.x, rec.y, rec.z) end
    rec.src2:play()
  end
  video.instances[rec.id] = rec
  print(('video: playing %s at %dx%d %d fps'):format(rec.src, W, H, rec.fps))
  video.openPipes(rec)
  return rec
end

function video.destroy(rec)
  if not rec or rec.destroyed then return end
  rec.destroyed = true
  if video.instances[rec.id] == rec then video.instances[rec.id] = nil end
  if video.playing == rec then video.playing = nil end
  closePipes(rec)
  if rec.src2 then pcall(function() rec.src2:stop() end) end
end

-- restart the stream from t seconds in (input seeking: keyframe-accurate, fast on urls too)
function video.seek(rec, t)
  if not rec or rec.destroyed then return end
  rec.offset = math.max(0, t or 0)
  rec.frames, rec.vhave, rec.ahave = 0, 0, 0
  rec.t0 = lovr.timer.getTime()
  video.openPipes(rec)
end

-- seconds of playback decoded so far (includes the -ss offset a seek started from)
function video.elapsed(rec)
  if not rec then return 0 end
  return rec.offset + rec.frames / rec.fps
end

-- the single local video (console `video`, chat !video): a screen in front of your eyes
function video.play(src)
  video.stop()
  src = (src and src ~= '' and src or DEFAULT_SRC)
  local w = widthVar:num()
  local ex, ey, ez = view.eye()
  local yaw = input.yaw
  local dx, _, dz = util.viewDir(yaw, 0)
  local dist = math.max(2.5, w * 1.2)
  local rec = video.create({ src = src, x = ex + dx * dist, y = ey, z = ez + dz * dist, yaw = yaw })
  video.playing = rec
  return rec
end

function video.stop()
  local rec = video.playing
  if not rec then return end
  video.playing = nil
  video.destroy(rec)
end

---------------------------------------------------------------------------
-- duration probing: ffprobe on a background thread (a slow url must not freeze the frame).
-- video.probe(src, cb): cb(duration in seconds or nil) once, pumped from a Think.
---------------------------------------------------------------------------
local PROBE_THREAD = [[
-- a thread starts with only the default package paths: requiring lovr.thread is what makes the
-- channel API reachable here (the photos addon's fetch thread does the same)
local okThread, threadModule = pcall(require, 'lovr.thread')
if not okThread then return end
local outbox = threadModule.getChannel('video_probe_out')
local inbox = threadModule.getChannel('video_probe_in')
while true do
  local cmd = inbox:pop(true)
  if cmd == 'quit' then break end
  local ok, res = pcall(function()
    local f = io.popen(cmd)
    if not f then return '' end
    local s = f:read('*a') or ''
    f:close()
    return s
  end)
  outbox:push(ok and tostring(res) or '')
end
]]

local probeThread
local probeQueue = {}

function video.probe(src, cb, restricted)
  if not cb then return end
  probeQueue[#probeQueue + 1] = cb
  if not probeThread then
    local ok = pcall(function()
      probeThread = lovr.thread.newThread(PROBE_THREAD)
      probeThread:start()
    end)
    if not ok then probeThread = nil probeQueue = {} cb(nil) return end
  end
  local cmd = ('ffprobe -v error %s-show_entries format=duration -of default=nw=1:nk=1 %s %s')
    :format(restricted and video.RESTRICT_ARGS or '', q(src), nul)
  lovr.thread.getChannel('video_probe_in'):push(cmd)
end

local function pumpProbes()
  if not probeThread then return end
  local err = probeThread:getError()
  if err then
    print('video: probe thread failed: ' .. tostring(err))
    probeThread = nil
    probeQueue = {}
    return
  end
  local res = lovr.thread.getChannel('video_probe_out'):pop(false)
  while res do
    local cb = table.remove(probeQueue, 1)
    if cb then cb(tonumber(res:match('^%s*([%d%.]+)'))) end -- nil when ffprobe finds no duration
    res = lovr.thread.getChannel('video_probe_out'):pop(false)
  end
end

hook.Add('Think', 'video', function()
  pumpProbes()
  local list = {}
  for _, rec in pairs(video.instances) do list[#list + 1] = rec end
  for _, rec in ipairs(list) do
    if rec.destroyed then goto continue end

    -- video: top the staging buffer up to a whole frame, then upload it
    local eof = false
    if rec.vpipe then
      while rec.vhave < rec.frameBytes do
        local n = pipeRead(rec.vpipe, rec.vbuf, rec.vhave, rec.frameBytes)
        if n > 0 then
          rec.vhave = rec.vhave + n
        elseif n == 0 then
          eof = true
          break
        else
          break -- would block: try again next Think
        end
      end
      if rec.vhave >= rec.frameBytes then
        ffi.copy(rec.ptr, rec.vbuf, rec.frameBytes)
        rec.tex:setPixels(rec.img)
        rec.vhave = 0
        rec.frames = rec.frames + 1
      end
    end

    -- audio: same, in 100 ms chunks; the stream clamps to its capacity (a full buffer drops, rare)
    if rec.apipe and rec.stream then
      while rec.ahave < rec.chunkBytes do
        local n = pipeRead(rec.apipe, rec.abuf, rec.ahave, rec.chunkBytes)
        if n > 0 then
          rec.ahave = rec.ahave + n
        else
          break
        end
      end
      if rec.ahave >= rec.chunkBytes then
        rec.stream:write(lovr.data.newBlob(ffi.string(rec.abuf, rec.chunkBytes)))
        rec.ahave = 0
      end
    end

    if rec.posFn then
      local x, y, z = rec.posFn(rec)
      if x then
        rec.x, rec.y, rec.z = x, y, z
        if rec.src2 then rec.src2:setPosition(x, y, z) end
      end
    end

    if eof then
      local src, onEof = rec.src, rec.onEof
      video.destroy(rec)
      print('video: stream ended (' .. tostring(src) .. ')')
      if onEof then onEof(rec) end
    end
    ::continue::
  end
end)

-- the screens: back to back so they read from either side (the photos pattern), unlit, into mirrors too.
-- Records flagged drawn are somebody else's to draw (the mediaplayer addon draws them on props).
local function drawVideos(pass)
  for _, rec in pairs(video.instances) do
    if not rec.drawn and rec.x then
      pass:push('state')
      pass:setShader() -- unlit: the video shows itself
      pass:setMaterial(rec.tex)
      pass:setColor(1, 1, 1)
      pass:setFaceCull('none')
      for side = 0, 1 do
        pass:plane(mat4():translate(rec.x, rec.y, rec.z):rotate(rec.yaw + side * math.pi, 0, 1, 0)
          :scale(rec.w, rec.h, 1))
      end
      pass:setMaterial()
      pass:setColor(1, 1, 1)
      pass:pop('state')
    end
  end
end
hook.Add('PostDrawOpaque', 'video', drawVideos)
hook.Add('DrawReflectedEffects', 'video', drawVideos)

con.cmd('video', function(args, rest)
  rest = rest:match('^%s*(.-)%s*$')
  if rest == '' then
    print('usage: video <src|off>  (src: file path, http(s) url; default: Big Buck Bunny)')
    return
  end
  if rest == 'off' or rest == 'stop' then video.stop() return end
  video.play(rest)
end, 'video <src|off>: play a video in the world (ffmpeg subprocess)')

-- chat: !video / /video / .video <src> stays local (never sent to the server)
hook.Add('ChatSend', 'video', function(text)
  local src = text:match('^[%!/%.]video%s+(.-)%s*$')
  if not src then return end
  video.play(src)
  return true
end)