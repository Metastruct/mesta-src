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
-- Commands: video <src|off>  (console), !video <src> (chat, local only - it does not go to the server).
-- convars: cl_video_width (world width in meters), cl_video_w/h (decode resolution), cl_video_fps,
-- cl_video_audio (0 disables the audio pipe).

local con = require 'shared.convar'
local util = require 'shared.util'
local view = require 'client.view'
local input = require 'client.input'
local ffi = require 'ffi'

local video = { playing = nil }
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

function video.stop()
  local p = video.playing
  if not p then return end
  video.playing = nil
  for _, pipe in ipairs({ p.vpipe, p.apipe }) do
    if pipe then
      if pipe.blocking then pcall(function() pipe.file:close() end)
      else pcall(ffi.C.pclose, pipe.file) end
    end
  end
  if p.src then pcall(function() p.src:stop() end) end
  print(('video: stopped (%d frames)'):format(p.frames))
end

function video.play(src)
  video.stop()
  src = (src and src ~= '' and src or DEFAULT_SRC)

  local W, H = decWVar:num(), decHVar:num()
  local fps = math.max(1, fpsVar:num())
  local frameBytes = W * H * 4
  local audioOn = audioVar:bool()
  local chunkBytes = audioOn and (4800 * 4) or 0 -- 100 ms of s16 stereo

  local tex = lovr.graphics.newTexture(W, H, { usage = { 'transfer', 'sample' } })
  local img = lovr.data.newImage(W, H, 'rgba8')
  local ptr = img:getPointer()

  local vpipe = openPipe(('ffmpeg -nostdin -re -stream_loop -1 -i %s -an -f rawvideo -pix_fmt rgba -s %dx%d -r %d - %s')
    :format(q(src), W, H, fps, nul))
  if not vpipe then
    print('video: could not start ffmpeg - is it installed and on PATH?')
    return
  end
  local vbuf = ffi.new('uint8_t[?]', frameBytes)

  local apipe, stream, src2, abuf
  if audioOn then
    apipe = openPipe(('ffmpeg -nostdin -re -stream_loop -1 -i %s -vn -f s16le -ac 2 -ar 48000 - %s'):format(q(src), nul))
    if apipe then
      stream = lovr.data.newAudioStream(48000, 'i16', 2, 48000) -- 1 s buffer
      src2 = lovr.audio.newSource(stream, { spatial = true })
      abuf = ffi.new('uint8_t[?]', chunkBytes)
    end
  end

  -- the screen goes up in front of the eye, facing the player
  local ex, ey, ez = view.eye()
  local yaw = input.yaw
  local dx, _, dz = util.viewDir(yaw, 0)
  local w = widthVar:num()
  local dist = math.max(2.5, w * 1.2)
  local p = {
    src = src, tex = tex, img = img, ptr = ptr, frameBytes = frameBytes,
    vpipe = vpipe, vbuf = vbuf, vhave = 0,
    apipe = apipe, abuf = abuf, ahave = 0, chunkBytes = chunkBytes,
    stream = stream, src2 = src2,
    x = ex + dx * dist, y = ey, z = ez + dz * dist, yaw = yaw,
    w = w, h = w * H / W,
    t0 = lovr.timer.getTime(), frames = 0,
  }
  video.playing = p
  if src2 then
    local sounds = require 'client.sounds'
    sounds.spatialize(src2, 8, 0.25)
    src2:setPosition(p.x, p.y, p.z)
    src2:play()
  end
  print(('video: playing %s at %dx%d %d fps'):format(src, W, H, fps))
end

hook.Add('Think', 'video', function()
  local p = video.playing
  if not p then return end

  -- video: top the staging buffer up to a whole frame, then upload it
  local eof = false
  while p.vhave < p.frameBytes do
    local n = pipeRead(p.vpipe, p.vbuf, p.vhave, p.frameBytes)
    if n > 0 then
      p.vhave = p.vhave + n
    elseif n == 0 then
      eof = true
      break
    else
      break -- would block: try again next Think
    end
  end
  if p.vhave >= p.frameBytes then
    ffi.copy(p.ptr, p.vbuf, p.frameBytes)
    p.tex:setPixels(p.img)
    p.vhave = 0
    p.frames = p.frames + 1
  end

  -- audio: same, in 100 ms chunks; the stream clamps to its capacity (a full buffer drops, rare)
  if p.apipe and p.stream then
    while p.ahave < p.chunkBytes do
      local n = pipeRead(p.apipe, p.abuf, p.ahave, p.chunkBytes)
      if n > 0 then
        p.ahave = p.ahave + n
      else
        break
      end
    end
    if p.ahave >= p.chunkBytes then
      p.stream:write(lovr.data.newBlob(ffi.string(p.abuf, p.chunkBytes)))
      p.ahave = 0
    end
  end

  if eof then
    local name = p.src
    video.stop()
    print('video: stream ended (' .. tostring(name) .. ')')
  end
end)

-- the screen: back to back so it reads from either side (the photos pattern), unlit, into mirrors too
local function drawVideo(pass)
  local p = video.playing
  if not p then return end
  pass:push('state')
  pass:setShader() -- unlit: the video shows itself
  pass:setMaterial(p.tex)
  pass:setColor(1, 1, 1)
  pass:setFaceCull('none')
  for side = 0, 1 do
    pass:plane(mat4():translate(p.x, p.y, p.z):rotate(p.yaw + side * math.pi, 0, 1, 0)
      :scale(p.w, p.h, 1))
  end
  pass:setMaterial()
  pass:setColor(1, 1, 1)
  pass:pop('state')
end
hook.Add('PostDrawOpaque', 'video', drawVideo)
hook.Add('DrawReflectedEffects', 'video', drawVideo)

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
