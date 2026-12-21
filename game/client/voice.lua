-- Voice chat: microphone -> Opus (libopus via FFI) -> server relay -> spatial playback.
-- 16 kHz, mono by default; voice_stereo 1 captures and encodes 2 channels (e.g. loopback music).
-- Opus gives ~8x less bandwidth than mu-law (voice_bitrate 16000 -> 40-byte packets per 20 ms,
-- vs 320 bytes of mu-law per frame). Clients without libopus fall back to mu-law; the codec is
-- tagged per packet in the seq field's high bits (see below), so mixed clients still work:
-- an Opus sender is simply silent for a mu-law-only receiver.
-- The mic switch (voice_mode, archived; the settings panel and the main menu's "Mic mode" button cycle it):
--   toggle (default)  K (+voicerecord) or the VR mic button turns the mic on and off; the game starts muted
--   ptt               push to talk: transmits while K / the VR mic button is held (a press unmutes, if muted)
--   open              always on; K / the mic button still mutes and unmutes
-- voice_mute is the switch itself (not saved; `toggle voice_mute`, the main menu's Mic button); changing
-- voice_mode sets it (toggle: muted, ptt/open: on). voice_threshold (noise gate) applies in every mode.
-- voice_openmic is the old name of open mode: 1 sets voice_mode open, 0 (while open) sets toggle, so an old
-- config.cfg carries over. voice.status() and voice.speaking feed the mic icon (client/hud.lua drawMicIcon, and in
-- VR a small panel low in the view: client/menus.lua); while not connected nothing is sent and the icon is never
-- 'live' (voice.idle). A short beep plays on mute / unmute.
-- voice_loopback 1 plays your own mic back.
--
-- Wire tagging (no proto.VERSION change: the message bytes are unchanged, only seq's meaning):
-- seq bit 15 (32768) marks Opus, bit 14 (16384) marks stereo; a mu-law sender keeps seq below
-- 32768 so its packets are never mistaken for Opus. Receivers create a decoder matching the
-- sender's channel count, so a stereo talker is played back stereo spatially; an old client
-- without the stereo tag decodes it with a mono decoder (libopus down-mixes), so it still hears.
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
local MODES = { toggle = true, ptt = true, open = true }
local modeVar, mute
-- a convar value as Var:bool reads it, for onchange (which gets the raw strings)
local function truthy(s) return s ~= '0' and s ~= '' and s ~= 'false' end
modeVar = con.var({ name = 'voice_mode', default = 'toggle', choices = { 'toggle', 'ptt', 'open' }, flags = { archive = true },
  help = 'toggle: K turns mic on/off; ptt: hold K to talk; open: always on',
  onchange = function(_, new)
    -- at runtime the switch follows the mode, so switching to toggle never leaves you live by surprise
    if voice.ready and MODES[new] then mute:set(new == 'toggle' and '1' or '0') end
  end })
mute = con.var({ name = 'voice_mute', default = 1, labels = { on = 'muted', off = 'mic on', invert = true },
  help = 'Mic muted (1) or on (0); K toggles it in voice_mode toggle and open. Not saved: set from voice_mode at start',
  onchange = function(_, new, old)
    if not voice.ready then voice.muteSetEarly = true return end -- command line / autoexec: keep it
    local muted = truthy(new)
    if muted == truthy(old) then return end
    voice.toggledAt = lovr.timer.getTime()
    require('client.sounds').play(muted and 'mic_off' or 'mic_on', nil, nil, nil, 0.5)
  end })
con.var({ name = 'voice_openmic', default = 0,
  help = 'Old name of voice_mode open: 1 sets voice_mode open, 0 sets it back to toggle',
  onchange = function(_, new)
    if truthy(new) then modeVar:set('open') elseif modeVar.value == 'open' then modeVar:set('toggle') end
  end })
-- the speaking light of the mic icon: transmitting and louder than this (or the noise gate, if that is higher)
local VAD_LEVEL = 0.03
local useOpus = con.var({ name = 'voice_opus', default = 1, flags = { archive = true }, help = 'Encode voice with Opus (needs libopus; falls back to mu-law)' })
local stereoVar = con.var({ name = 'voice_stereo', default = 0, flags = { archive = true }, help = 'Capture/encode voice in stereo (2 channels; e.g. loopback music). 0 = mono. Receivers with libopus play it back stereo; takes effect on restart' })
local effectVar = con.var({ name = 'voice_effect', default = 0, flags = { archive = true }, help = 'Mic effect: 0 off, 1 muffled, 2 underwater, 3 echo (see client/voicedsp.lua)' })
local voicedsp = require 'client.voicedsp'
local opusBitrate = con.var({ name = 'voice_bitrate', default = 16000, help = 'Opus voice bitrate in bits/s (CBR; 16000-48000 is plenty for voice, the server relays packets up to 640 bytes)' })

voice.transmitting = false
voice.speaking = false -- transmitting and actually loud (voice activity): the mic icon lights up
voice.level = 0
voice.toggledAt = nil -- lovr.timer time of the last mute / unmute (the HUD shows a word for a moment)

-- the mic switch's mode: 'toggle', 'ptt' or 'open'
function voice.mode() local m = modeVar.value return MODES[m] and m or 'toggle' end
function voice.isMuted() return mute:bool() end
function voice.setMuted(m) mute:set(m and '1' or '0') end

-- what the mic icon shows: 'nomic' (no capture device), 'off' (voice_enable 0), 'muted', 'idle' (on, but
-- nothing is sent: push to talk not held, or under the noise gate) or 'live' (sending)
function voice.status()
  if not voice.captureStream then return 'nomic' end
  if not voice.connected then return voice.isMuted() and 'muted' or 'idle' end
  if not enable:bool() then return 'off' end
  if mute:bool() then return 'muted' end
  return voice.transmitting and 'live' or 'idle'
end

-- K / the VR mic button: toggles mute, or in ptt mode is held (client/game.lua passes input.down to update). In ptt
-- a press also unmutes (the main menu's Mic button can mute in any mode), so holding K always talks.
con.cmd('+voicerecord', function()
  if voice.mode() ~= 'ptt' then mute:set(mute:bool() and '0' or '1')
  elseif mute:bool() then mute:set('0') end
end, 'Mic button (K): toggles mute (voice_mode toggle / open) or talks while held (ptt; unmutes if muted)')
con.cmd('-voicerecord', function() end)
voice.speakers = {}  -- id -> { stream, source, channels, decoder, level, lastTime }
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
  -- the switch's starting state comes from the mode (after config.cfg, autoexec and the command line set it),
  -- unless voice_mute itself was set there
  if not voice.muteSetEarly then mute:set(voice.mode() == 'toggle' and '1' or '0') end
  voice.ready = true
  if not lovr.audio then return end
  -- channel count: stereo when asked for (voice_stereo), else mono. A mono capture device given a
  -- 2-channel stream is up-mixed by the backend, so requesting stereo is safe; if opening it fails
  -- outright we fall back to mono so a mono mic still works.
  local wantCh = stereoVar:bool() and 2 or 1
  voice.channels = 1
  local function openCapture(ch)
    voice.captureStream = lovr.data.newAudioStream(RATE, 'i16', ch, RATE)
    local ok, err = pcall(lovr.audio.setDevice, 'capture', nil, voice.captureStream)
    if not ok or err == false then return false, err end
    if not lovr.audio.start('capture') then return false, 'could not start microphone (permission?)' end
    return true
  end
  local ok, err = openCapture(wantCh)
  if not ok and wantCh == 2 then
    con.print('voice: stereo capture unavailable (' .. tostring(err) .. '), using mono')
    ok, err = openCapture(1)
  end
  if not ok then
    con.print('voice: no capture device (' .. tostring(err) .. ')')
    voice.captureStream = nil
  else
    voice.channels = wantCh
  end
  -- Opus when libopus is available (voice_opus 1): ~8x less bandwidth than mu-law. Without it,
  -- or when the encoder refuses, everything stays mu-law (the old behaviour). The encoder matches
  -- the capture channel count, so stereo voice is stereo Opus end to end.
  voice.opus, voice.opusEncoder = nil, nil
  if useOpus:bool() then
    local ok, lib = pcall(require, 'lib.opus')
    if ok and lib then
      local enc, err = lib.encoderCreate(RATE, voice.channels, lib.APPLICATION_VOIP, opusBitrate:num())
      if enc then
        voice.opus, voice.opusEncoder = lib, enc
        con.print(string.format('voice: Opus encoder ready (%d bps, %d channels, %d-byte packets per 20 ms)', opusBitrate:num(), voice.channels, opusBitrate:num() / 400))
      else
        con.print('voice: Opus encoder failed (' .. lib.strError(err) .. '), using mu-law')
      end
    else
      con.print('voice: libopus not available, using mu-law')
    end
  end
  -- capture accumulator and decode buffer hold rate*channels samples (1 second / one 20 ms frame)
  pcm = ffi.new('int16_t[?]', RATE * voice.channels)
  captureBlob = lovr.data.newBlob(RATE * voice.channels * 2, 'voice capture')
  capturePtr = ffi.cast('int16_t*', captureBlob:getPointer())
  decodeBlob = lovr.data.newBlob(FRAME * voice.channels * 2, 'voice decode')
  decodePtr = ffi.cast('int16_t*', decodeBlob:getPointer())
end

local function speaker(id, channels)
  local s = voice.speakers[id]
  -- a sender is mono or stereo for the whole session, so this normally creates once; a channel
  -- change (or first sight) builds the stream/source at that channel count
  if s and (channels == nil or s.channels == channels) then return s end
  if s then
    if s.decoder then voice.opus.decoderDestroy(s.decoder) s.decoder = nil end
    s.source:stop()
  end
  local ch = channels or (s and s.channels) or 1
  local stream = lovr.data.newAudioStream(RATE, 'i16', ch, RATE)
  local source = lovr.audio.newSource(stream, { spatial = voiceSpatial:bool() })
  if voiceSpatial:bool() then require('client.sounds').spatialize(source, 4, 0.1) end
  s = { stream = stream, source = source, channels = ch, lastTime = 0, playing = false }
  voice.speakers[id] = s
  return s
end

-- decodePtr holds one decoded frame (n samples per channel); push it to the speaker's stream
local function emit(id, n)
  local s = speaker(id)
  local total = n * s.channels
  local peak = 0
  for i = 0, total - 1 do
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

-- called from net when a voice packet arrives; seq's high bits carry the codec/channel tags:
-- bit 15 (32768) marks Opus, bit 14 (16384) marks stereo. A mu-law-only client stays silent for
-- an Opus sender; everyone with libopus decodes at the sender's channel count (libopus down-mixes
-- if a decoder is created with fewer channels, so old clients still hear stereo talkers).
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
    local ch = bit.band(seq, 16384) ~= 0 and 2 or 1
    local s = speaker(id, ch)
    if not s.decoder then
      local dec, err = voice.opus.decoderCreate(RATE, ch)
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
    local s = speaker(id, 1)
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

-- not connected (client/game.lua calls this every frame then): nothing is sent, so the icon must not show 'live'
-- or a voice level from before the disconnect. The mic keeps being drained, so a reconnect doesn't send old audio.
function voice.idle()
  voice.connected = false
  voice.transmitting, voice.speaking, voice.level = false, false, 0
  pcmCount = 0
  if voice.captureStream then
    local avail = voice.captureStream:getReadCapacity()
    if avail > 0 then voice.captureStream:read(math.min(avail, RATE), captureBlob) end
  end
end

-- reads the mic and sends what should go out; held: the mic button (K) is down (push to talk in ptt mode)
function voice.update(dt, held, sendFn)
  voice.connected = true
  if not voice.captureStream then return end
  local ch = voice.channels -- 1 mono, 2 stereo
  local avail = voice.captureStream:getReadCapacity()
  if avail <= 0 then return end
  local frames = voice.captureStream:read(math.min(avail, RATE), captureBlob)
  local n = frames * ch -- samples in the capture blob (interleaved when stereo)
  if n > 0 then voicedsp.process(capturePtr, n, effectVar:num(), RATE, ch) end -- todos:audiodsp
  local wantTx = enable:bool() and not mute:bool() and (held or voice.mode() ~= 'ptt')

  -- level meter
  local peak = 0
  for i = 0, n - 1 do
    local v = capturePtr[i]
    if v < 0 then v = -v end
    if v > peak then peak = v end
  end
  voice.level = math.max(peak / 32768, voice.level * 0.85)

  voice.speaking = false
  if not wantTx then pcmCount = 0 voice.transmitting = false return end
  if gate:num() > 0 and voice.level < gate:num() then pcmCount = 0 voice.transmitting = false return end
  voice.transmitting = true
  voice.speaking = voice.level > math.max(gate:num(), VAD_LEVEL)

  local pcmSize = RATE * ch
  for i = 0, n - 1 do
    if pcmCount < pcmSize then pcm[pcmCount] = capturePtr[i] pcmCount = pcmCount + 1 end
  end
  -- one Opus frame is FRAME samples per channel; interleaved that is FRAME*ch samples
  local frameSamples = FRAME * ch
  local offset = 0
  while pcmCount - offset >= frameSamples do
    local payload
    if voice.opusEncoder then
      local enc = voice.opus.encode(voice.opusEncoder, pcm + offset, FRAME, encoded, 4096)
      if enc > 0 then
        payload = ffi.string(encoded, enc)
        -- seq's bit 15 marks Opus, bit 14 marks stereo (client/voice.receive). The sequence number
        -- itself is unused by receivers, so it only needs to live below the flag bits.
        voice.seq = (voice.seq + 1) % 16384
        local wireSeq = voice.seq + 32768 + (ch == 2 and 16384 or 0)
        if sendFn then sendFn(wireSeq, payload) end
        if loopback:bool() then voice.receive(0, payload, wireSeq) end
      elseif enc < 0 and not voice.opusErrWarned then
        voice.opusErrWarned = true
        con.print('voice: Opus encode failed (' .. voice.opus.strError(enc) .. '), switching to mu-law')
        voice.opusEncoder = nil
      end
    else
      -- mu-law is mono: fold a stereo capture down to one channel so it is not garbled
      if ch == 2 then
        for i = 0, FRAME - 1 do
          local l, r = pcm[offset + i * 2], pcm[offset + i * 2 + 1]
          encoded[i] = encodeSample((l + r) * 0.5)
        end
      else
        for i = 0, FRAME - 1 do encoded[i] = encodeSample(pcm[offset + i]) end
      end
      payload = ffi.string(encoded, FRAME)
      -- mu-law packets carry no flags: keep seq below 32768 so bit 15 (the Opus tag) stays clear
      voice.seq = (voice.seq + 1) % 32768
      if sendFn then sendFn(voice.seq, payload) end
      if loopback:bool() then voice.receive(0, payload) end
    end
    offset = offset + frameSamples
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
