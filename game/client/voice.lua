-- Voice chat: microphone -> 16kHz mono -> Opus (libopus via FFI) -> server relay -> spatial playback.
-- Opus gives ~8x less bandwidth than mu-law (voice_bitrate 16000 -> 40-byte packets per 20 ms,
-- vs 320 bytes of mu-law per frame). Clients without libopus fall back to mu-law; the codec is
-- tagged per packet in the seq field's high bit (see below), so mixed clients still work:
-- an Opus sender is simply silent for a mu-law-only receiver.
-- Push to talk with +voicerecord (K). voice_loopback 1 plays your own mic back.
--
-- Stereo voice was investigated 2026-12-20 and is NOT enabled: the capture path passes the stream's
-- channel count straight to the audio backend (engine audio.c sets config.capture.channels from the
-- stream), so a 2-channel capture stream would capture stereo with no engine change; libopus encodes
-- stereo natively (the encoderCreate channels argument below is 1). The server relays voice packets up
-- to 640 bytes, so stereo Opus at the same bitrate fits. Making it a feature needs a protocol decision
-- (channel tagging in the voice message) and most mics are mono anyway.
local ffi = require 'ffi'
local con = require 'shared.convar'
local proto = require 'shared.proto'

local voice = {}

local RATE = 16000
local FRAME = 320 -- 20ms

local enable = con.var({ name = 'voice_enable', default = 1, flags = { archive = true }, help = 'Enable voice chat' })
local scale = con.var({ name = 'voice_scale', default = 1, flags = { archive = true }, help = 'Voice volume' })
local loopback = con.var({ name = 'voice_loopback', default = 0, help = 'Hear your own voice' })
local gate = con.var({ name = 'voice_threshold', default = 0, flags = { archive = true }, help = 'Noise gate level 0..1 (0 = off)' })
local voiceSpatial = con.var({ name = 'voice_spatial', default = 1, flags = { archive = true }, help = 'Positional voice' })
local openmic = con.var({ name = 'voice_openmic', default = 0, flags = { archive = true }, help = 'Transmit without holding the key (use with voice_threshold)' })
local useOpus = con.var({ name = 'voice_opus', default = 1, flags = { archive = true }, help = 'Encode voice with Opus (needs libopus; falls back to mu-law)' })
local effectVar = con.var({ name = 'voice_effect', default = 0, flags = { archive = true }, help = 'Mic effect: 0 off, 1 muffled, 2 underwater, 3 echo (see client/voicedsp.lua)' })
local voicedsp = require 'client.voicedsp'
local opusBitrate = con.var({ name = 'voice_bitrate', default = 16000, help = 'Opus voice bitrate in bits/s (CBR; 16000-48000 is plenty for voice, the server relays packets up to 640 bytes)' })

voice.transmitting = false
voice.level = 0
voice.speakers = {}  -- id -> { stream, source, buffered, lastTime }
voice.seq = 0
voice.opus = nil     -- lib.opus module, when the codec is available
voice.opusEncoder = nil

-- mu-law tables
local decodeTable = ffi.new('int16_t[256]')
for i = 0, 255 do
  local u = bit.bnot(i) % 256
  local sign = bit.band(u, 0x80)
  local exponent = bit.band(bit.rshift(u, 4), 0x07)
  local mantissa = bit.band(u, 0x0F)
  local sample = bit.lshift(bit.bor(bit.lshift(mantissa, 3), 0x84), exponent) - 0x84
  decodeTable[i] = sign ~= 0 and -sample or sample
end

local function encodeSample(s)
  local sign = 0
  if s < 0 then s = -s sign = 0x80 end
  if s > 32635 then s = 32635 end
  s = s + 0x84
  local exponent = 7
  local mask = 0x4000
  while exponent > 0 and bit.band(s, mask) == 0 do exponent = exponent - 1 mask = bit.rshift(mask, 1) end
  local mantissa = bit.band(bit.rshift(s, exponent + 3), 0x0F)
  return bit.band(bit.bnot(bit.bor(sign, bit.lshift(exponent, 4), mantissa)), 0xFF)
end

local pcm = ffi.new('int16_t[?]', RATE)   -- capture accumulator
local pcmCount = 0
local encoded = ffi.new('uint8_t[?]', 4096) -- mu-law frame (FRAME bytes) or Opus packet
local captureBlob, capturePtr
local decodeBlob, decodePtr

function voice.init()
  if not lovr.audio then return end
  voice.captureStream = lovr.data.newAudioStream(RATE, 'i16', 1, RATE)
  local ok, err = pcall(lovr.audio.setDevice, 'capture', nil, voice.captureStream)
  if not ok or err == false then
    con.print('voice: no capture device (' .. tostring(err) .. ')')
    voice.captureStream = nil
  else
    local started = lovr.audio.start('capture')
    if not started then con.print('voice: could not start microphone (permission?)') voice.captureStream = nil end
  end
  -- Opus when libopus is available (voice_opus 1): ~8x less bandwidth than mu-law. Without it,
  -- or when the encoder refuses, everything stays mu-law (the old behaviour).
  voice.opus, voice.opusEncoder = nil, nil
  if useOpus:bool() then
    local ok, lib = pcall(require, 'lib.opus')
    if ok and lib then
      local enc, err = lib.encoderCreate(RATE, 1, lib.APPLICATION_VOIP, opusBitrate:num())
      if enc then
        voice.opus, voice.opusEncoder = lib, enc
        con.print(string.format('voice: Opus encoder ready (%d bps, %d-byte packets per 20 ms)', opusBitrate:num(), opusBitrate:num() / 400))
      else
        con.print('voice: Opus encoder failed (' .. lib.strError(err) .. '), using mu-law')
      end
    else
      con.print('voice: libopus not available, using mu-law')
    end
  end
  captureBlob = lovr.data.newBlob(RATE * 2, 'voice capture')
  capturePtr = ffi.cast('int16_t*', captureBlob:getPointer())
  decodeBlob = lovr.data.newBlob(FRAME * 2, 'voice decode')
  decodePtr = ffi.cast('int16_t*', decodeBlob:getPointer())
end

local function speaker(id)
  local s = voice.speakers[id]
  if not s then
    local stream = lovr.data.newAudioStream(RATE, 'i16', 1, RATE)
    local source = lovr.audio.newSource(stream, { spatial = voiceSpatial:bool() })
    if voiceSpatial:bool() then require('client.sounds').spatialize(source, 4, 0.1) end
    s = { stream = stream, source = source, lastTime = 0, playing = false }
    voice.speakers[id] = s
  end
  return s
end

-- decodePtr holds one decoded frame (n samples); push it to the speaker's stream
local function emit(id, n)
  local s = speaker(id)
  local peak = 0
  for i = 0, n - 1 do
    local v = decodePtr[i]
    if v > peak then peak = v elseif -v > peak then peak = -v end
  end
  -- loudness of the latest frame (0..1), drives the avatar's mouth
  s.level = math.min(peak / 12000, 1)
  if s.stream:getWriteCapacity() >= n then s.stream:write(decodeBlob) end
  s.lastTime = lovr.timer.getTime()
  -- small jitter buffer before starting
  if not s.source:isPlaying() and s.stream:getReadCapacity() >= FRAME * 3 then
    s.source:play()
  end
end

-- called from net when a voice packet arrives; seq's high bit (32768) marks Opus packets,
-- so a mu-law-only client can tell an Opus sender apart and stay silent for them
function voice.receive(id, payload, seq)
  if not enable:bool() or not lovr.audio then return end
  if seq and bit.band(seq, 32768) ~= 0 then
    if not voice.opus then
      if not voice.warnedOpus then
        voice.warnedOpus = true
        con.print('voice: someone is speaking Opus, but this client has no libopus (mu-law only)')
      end
      return
    end
    local s = speaker(id)
    if not s.decoder then
      local dec, err = voice.opus.decoderCreate(RATE, 1)
      if not dec then
        con.print('voice: Opus decoder failed (' .. voice.opus.strError(err) .. ')')
        return
      end
      s.decoder = dec
    end
    local n = voice.opus.decode(s.decoder, ffi.cast('const uint8_t*', payload), #payload, decodePtr, FRAME, false)
    if n > 0 then emit(id, n) end
    -- n <= 0: corrupt or unsupported packet; skip it (the decoder copes with gaps)
  else
    local n = math.min(#payload, FRAME)
    local data = ffi.cast('const uint8_t*', payload)
    for i = 0, n - 1 do decodePtr[i] = decodeTable[data[i]] end
    if n > 0 then emit(id, n) end
  end
end

function voice.removeSpeaker(id)
  local s = voice.speakers[id]
  if s then
    if s.decoder then voice.opus.decoderDestroy(s.decoder) s.decoder = nil end
    s.source:stop() voice.speakers[id] = nil
  end
end

-- 0..1 mouth openness for a remote speaker (decays when the stream stops)
function voice.speakerLevel(id)
  local s = voice.speakers[id]
  if not s or not s.level then return 0 end
  local age = lovr.timer.getTime() - s.lastTime
  return age < 0.1 and s.level or 0
end

function voice.isTalking(id)
  local s = voice.speakers[id]
  return s and lovr.timer.getTime() - s.lastTime < 0.25
end

-- positions: id -> x,y,z of mouth. listener pose set by caller
function voice.updatePositions(getPos)
  for id, s in pairs(voice.speakers) do
    local x, y, z = getPos(id)
    if x then s.source:setPosition(x, y, z) end
    s.source:setVolume(scale:num())
  end
end

-- returns list of encoded frames to send (strings)
function voice.update(dt, pushToTalk, sendFn)
  if not voice.captureStream then return end
  local avail = voice.captureStream:getReadCapacity()
  if avail <= 0 then return end
  local n = voice.captureStream:read(math.min(avail, RATE), captureBlob)
  if n > 0 then voicedsp.process(capturePtr, n, effectVar:num()) end -- todos:audiodsp
  local wantTx = enable:bool() and (pushToTalk or openmic:bool())

  -- level meter
  local peak = 0
  for i = 0, n - 1 do
    local v = capturePtr[i]
    if v < 0 then v = -v end
    if v > peak then peak = v end
  end
  voice.level = math.max(peak / 32768, voice.level * 0.85)

  if not wantTx then pcmCount = 0 voice.transmitting = false return end
  if gate:num() > 0 and voice.level < gate:num() then pcmCount = 0 voice.transmitting = false return end
  voice.transmitting = true

  for i = 0, n - 1 do
    if pcmCount < RATE then pcm[pcmCount] = capturePtr[i] pcmCount = pcmCount + 1 end
  end
  local offset = 0
  while pcmCount - offset >= FRAME do
    local payload
    if voice.opusEncoder then
      local n = voice.opus.encode(voice.opusEncoder, pcm + offset, FRAME, encoded, 4096)
      if n > 0 then
        payload = ffi.string(encoded, n)
        voice.seq = (voice.seq + 1) % 32768
        local wireSeq = voice.seq + 32768 -- high bit: Opus packet (client/voice.lua header)
        if sendFn then sendFn(wireSeq, payload) end
        if loopback:bool() then voice.receive(0, payload, wireSeq) end
      elseif n < 0 and not voice.opusErrWarned then
        voice.opusErrWarned = true
        con.print('voice: Opus encode failed (' .. voice.opus.strError(n) .. '), switching to mu-law')
        voice.opusEncoder = nil
      end
    else
      for i = 0, FRAME - 1 do encoded[i] = encodeSample(pcm[offset + i]) end
      payload = ffi.string(encoded, FRAME)
      voice.seq = (voice.seq + 1) % 65536
      if sendFn then sendFn(voice.seq, payload) end
      if loopback:bool() then voice.receive(0, payload) end
    end
    offset = offset + FRAME
  end
  if offset > 0 then
    ffi.copy(pcm, pcm + offset, (pcmCount - offset) * 2)
    pcmCount = pcmCount - offset
  end
end

con.cmd('voice_devices', function()
  if not lovr.audio then return end
  for _, kind in ipairs({ 'capture', 'playback' }) do
    for i, d in ipairs(lovr.audio.getDevices(kind)) do
      con.printf('%s %d: %s%s', kind, i, d.name, d.default and ' (default)' or '')
    end
  end
end, 'List audio devices')

return voice
