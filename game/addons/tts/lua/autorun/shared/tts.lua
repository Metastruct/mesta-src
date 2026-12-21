-- Text to speech through espeak-ng: prefix a chat line with /tts (or !tts / .tts) and everyone hears
-- it spoken. The speaker picks their voice with the tts_voice convar (espeak voice names, e.g. 'en',
-- 'de', 'm1'); it travels with the message, so each player's voice stays their own. espeak-ng runs as
-- a subprocess per utterance and the WAV is cached in the save folder, so a line said twice is free.
--
-- espeak.Say(text [, x, y, z [, ent]]) is the shared interfacing library the addon uses; other addons
-- can call it too. espeak-ng must exist on the machine; without it the addon disables itself.

local con = require 'shared.convar'
local net = require 'shared.net'

local tts = { available = nil }
_G.espeak = tts

local voiceVar = con.var({ name = 'tts_voice', default = '', flags = { archive = true },
  help = 'espeak-ng voice for /tts chat lines (empty = espeak default)' })

-- djb2, for stable cache file names
local function hash(s)
  local h = 5381
  for i = 1, #s do h = (h * 33 + s:byte(i)) % 2147483648 end
  return string.format('%08x', h)
end
tts.hash = hash

local function shq(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local isWin = package.config:sub(1, 1) == '\\'

-- cmd.exe quoting: double quotes; " can't be escaped inside them and %VAR% still expands, so drop both
local function cmdq(s) return '"' .. tostring(s):gsub('["%%\r\n]', ' ') .. '"' end

-- espeak-ng --stdout can't seek back into a pipe, so its WAV header carries placeholder sizes
-- (0x7ffff000) and LOVR's loader rejects the file as "Invalid WAV": write the real RIFF and data sizes
local function le32(n)
  return string.char(n % 256, math.floor(n / 256) % 256, math.floor(n / 65536) % 256, math.floor(n / 16777216) % 256)
end
local function fixWavSizes(data)
  local p = 13 -- the first chunk after 'RIFF' <size> 'WAVE'
  while p + 7 <= #data do
    if data:sub(p, p + 3) == 'data' then
      return 'RIFF' .. le32(#data - 8) .. data:sub(9, p + 3) .. le32(#data - p - 7) .. data:sub(p + 8)
    end
    local a, b, c, d = data:byte(p + 4, p + 7)
    local size = a + b * 256 + c * 65536 + d * 16777216
    p = p + 8 + size + size % 2
  end
  return data
end
tts.fixWavSizes = fixWavSizes

-- run espeak-ng once, return the WAV bytes or nil
local function synthesize(text, voice)
  if isWin then
    -- io.popen reads in text mode on Windows, which mangles binary WAV data: let espeak-ng write a file
    -- a name of its own: two clients on one machine share the save folder (and its cache)
    local name = string.format('tts_cache/_synth_%x.wav', math.floor(lovr.timer.getTime() * 1e6))
    local tmp = lovr.filesystem.getSaveDirectory() .. '/' .. name
    lovr.filesystem.createDirectory('tts_cache')
    local vflag = (voice and voice ~= '') and ('-v ' .. cmdq(voice) .. ' ') or ''
    local ok, h = pcall(io.popen, string.format('espeak-ng %s-w %s %s 2>nul', vflag, cmdq(tmp), cmdq(text)))
    if not ok or not h then return nil end
    h:read('*a')
    h:close()
    local data = lovr.filesystem.read(name)
    lovr.filesystem.remove(name)
    if not data or data:sub(1, 4) ~= 'RIFF' then return nil end
    return data
  end
  local ok, h = pcall(io.popen, string.format('espeak-ng -v %s --stdout %s 2>/dev/null', shq(voice or ''), shq(text)))
  if not ok or not h then return nil end
  local data = h:read('*a')
  h:close()
  if not data or data:sub(1, 4) ~= 'RIFF' then return nil end
  return fixWavSizes(data)
end

local missing = false
local function ensureCache(text, voice)
  -- the cache key includes the voice: the same line in two voices is two files
  local path = 'tts_cache/' .. hash((voice or '') .. '\1' .. text) .. '.wav'
  if lovr.filesystem.isFile(path) then return path end
  if missing then return nil end
  local data = synthesize(text, voice)
  if not data then
    missing = true
    print('tts: espeak-ng not usable (is it installed?); /tts disabled')
    return nil
  end
  lovr.filesystem.createDirectory('tts_cache')
  if not lovr.filesystem.write(path, data) then return nil end
  return path
end

if CLIENT then
  local cl = require 'client.game'
  local sounds = require 'client.sounds'

  -- espeak.Say(text, x, y, z, ent): speak, spatial at the position (or at ent's position)
  function tts.Say(text, x, y, z, ent)
    text = tostring(text or '')
    if text == '' then return end
    local path = ensureCache(text, voiceVar.value)
    if not path then return end
    local px, py, pz = x, y, z
    if ent then
      local p = type(ent) == 'number' and cl.players[ent] or ent
      if p then
        local ex, ey, ez = cl.playerState(p)
        if ex then px, py, pz = ex, ey + 1.2, ez end
      end
    end
    if px then sounds.playFile(path, px, py, pz) else sounds.playFile(path) end
  end

  -- the speaker's voice travels with the line (spatial, at the speaker); TTS is local: its text goes to
  -- local chat (addons/localchat) instead of the public chat, when that addon is there
  hook.Add('ChatSend', 'tts', function(text)
    local body = text:match('^[%!/%.]tts%s+(.+)$')
    if not body then return end
    net.Start('C_TTS')
    net.WriteString(voiceVar.value or '')
    net.WriteString(body:sub(1, 500))
    net.SendToServer()
    if _G.localchat then
      cl.say('/lo ' .. body)
      return true
    end
  end)

  net.Receive('S_TTS', function()
    local id = net.ReadUInt(16)
    local voice = net.ReadString()
    local text = net.ReadString()
    if id == cl.myId then
      -- your own line: hear it at your ear level in front of you
      tts.Say(text)
    else
      tts.Say(text, nil, nil, id)
    end
  end)
end

if SERVER then
  net.AddNetworkString('C_TTS')
  net.AddNetworkString('S_TTS')
  local last = {}

  net.Receive('C_TTS', function(len, p)
    local voice = net.ReadString()
    local text = net.ReadString()
    text = text:sub(1, 500):gsub('%c', '')
    if text == '' then return end
    local now = lovr.timer.getTime()
    if last[p.id] and now - last[p.id] < 1 then return end
    last[p.id] = now
    tts.Speak(p, text, voice)
  end)

  -- tts.Speak(p, text [, voice]): everyone hears p say text, from where p stands (bots use this too)
  function tts.Speak(p, text, voice)
    net.Start('S_TTS')
    net.WriteUInt(p.id, 16)
    net.WriteString((voice or ''):sub(1, 40))
    net.WriteString(text)
    net.Broadcast()
  end

  hook.Add('PlayerDisconnected', 'tts', function(p) last[p.id] = nil end)
end

return tts