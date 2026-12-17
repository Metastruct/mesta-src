-- Voice chat: microphone -> 16kHz mono -> 8-bit mu-law (16 KB/s) -> server relay -> spatial playback.
-- Push to talk with +voicerecord (V). voice_loopback 1 plays your own mic back.
-- TODO: Opus via FFI for ~10x less bandwidth.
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

voice.transmitting = false
voice.level = 0
voice.speakers = {}  -- id -> { stream, source, buffered, lastTime }
voice.seq = 0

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
local encoded = ffi.new('uint8_t[?]', FRAME)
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

local function playFrame(id, data, n)
  local s = speaker(id)
  local peak = 0
  for i = 0, n - 1 do
    local v = decodeTable[data[i]]
    decodePtr[i] = v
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

-- called from net when a voice packet arrives
function voice.receive(id, payload)
  if not enable:bool() or not lovr.audio then return end
  local n = math.min(#payload, FRAME)
  playFrame(id, ffi.cast('const uint8_t*', payload), n)
end

function voice.removeSpeaker(id)
  local s = voice.speakers[id]
  if s then s.source:stop() voice.speakers[id] = nil end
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
    for i = 0, FRAME - 1 do encoded[i] = encodeSample(pcm[offset + i]) end
    offset = offset + FRAME
    voice.seq = (voice.seq + 1) % 65536
    local payload = ffi.string(encoded, FRAME)
    if sendFn then sendFn(voice.seq, payload) end
    if loopback:bool() then voice.receive(0, payload) end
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
