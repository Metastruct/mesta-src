-- Opus codec through LuaJIT FFI (voice chat: client/voice.lua). Loads the system libopus:
-- Linux: libopus.so.0 (the runtime package, no -dev needed); Windows: opus.dll next to the
-- executable. When the library is missing this module returns nil and voice chat stays mu-law.
--
-- Only what voice chat needs: mono encoder/decoder at a fixed rate, 20 ms frames, and the
-- bitrate/VBR/signal controls. The CTL request numbers are part of Opus' stable ABI
-- (opus_defines.h: SET_BITRATE 4002, SET_VBR 4006, SET_SIGNAL 4024), so binding them as
-- plain integers is safe across versions. The *_ctl functions are variadic in C; declaring
-- them with fixed int32_t parameters works because the first arguments travel the same way
-- (registers on x64, stack on x86) for both the declaration and the real call.
local ffi = require 'ffi'

local opus = {}

local lib
for _, name in ipairs({ 'opus', 'libopus.so.0', 'libopus-0.dll' }) do
  local ok, l = pcall(ffi.load, name)
  if ok then lib = l break end
end
if not lib then return nil end

ffi.cdef[[
typedef struct OpusEncoder OpusEncoder;
typedef struct OpusDecoder OpusDecoder;

OpusEncoder *opus_encoder_create(int32_t fs, int channels, int application, int *error);
int32_t opus_encode(OpusEncoder *st, const int16_t *pcm, int frame_size, uint8_t *data, int32_t max_data_bytes);
void opus_encoder_destroy(OpusEncoder *st);
int32_t opus_encoder_ctl(OpusEncoder *st, int32_t request, int32_t value);

OpusDecoder *opus_decoder_create(int32_t fs, int channels, int *error);
int opus_decode(OpusDecoder *st, const uint8_t *data, int32_t len, int16_t *pcm, int frame_size, int decode_fec);
void opus_decoder_destroy(OpusDecoder *st);
int32_t opus_decoder_ctl(OpusDecoder *st, int32_t request, int32_t value);

const char *opus_strerror(int error);
]]

-- application modes and CTL requests (opus_defines.h)
opus.APPLICATION_VOIP = 2048
opus.APPLICATION_AUDIO = 2049
opus.APPLICATION_RESTRICTED_LOWDELAY = 2051
opus.SIGNAL_VOICE = 3001
opus.SIGNAL_MUSIC = 3002
opus.SET_BITRATE = 4002
opus.SET_VBR = 4006
opus.SET_SIGNAL = 4024

-- Opus error codes: negative = failure, positive = informational
function opus.isError(code) return code < 0 end

function opus.strError(code)
  local s = lib.opus_strerror(code)
  if s == nil then return tostring(code) end
  return ffi.string(s)
end

-- fs: input PCM sample rate, channels, application mode, bitrateBps (nil/0 = leave the default).
-- Returns the encoder, or nil + error code. CBR when a bitrate is given: fixed-size packets
-- (bitrate/50 bytes per 20 ms), which keeps the wire predictable.
function opus.encoderCreate(fs, channels, application, bitrateBps)
  local err = ffi.new('int[1]')
  local enc = lib.opus_encoder_create(fs, channels, application, err)
  if enc == nil then return nil, err[0] end
  if bitrateBps and bitrateBps > 0 then
    local st = lib.opus_encoder_ctl(enc, opus.SET_BITRATE, bitrateBps)
    if opus.isError(st) then opus.encoderDestroy(enc) return nil, st end
    st = lib.opus_encoder_ctl(enc, opus.SET_VBR, 0) -- CBR: constant packet size
    if opus.isError(st) then opus.encoderDestroy(enc) return nil, st end
  end
  return enc
end

function opus.encoderDestroy(enc)
  if enc ~= nil then lib.opus_encoder_destroy(enc) end
end

function opus.encoderCtl(enc, request, value)
  return lib.opus_encoder_ctl(enc, request, value)
end

-- encode one frame: pcm is an int16_t* of frame_size samples per channel, out a uint8_t* of
-- maxBytes; returns the packet size in bytes, or a negative error code
function opus.encode(enc, pcm, frameSize, out, maxBytes)
  return lib.opus_encode(enc, pcm, frameSize, out, maxBytes)
end

-- Returns the decoder, or nil + error code
function opus.decoderCreate(fs, channels)
  local err = ffi.new('int[1]')
  local dec = lib.opus_decoder_create(fs, channels, err)
  if dec == nil then return nil, err[0] end
  return dec
end

function opus.decoderDestroy(dec)
  if dec ~= nil then lib.opus_decoder_destroy(dec) end
end

-- decode one packet into pcm (int16_t*, frame_size samples); data nil = packet loss
-- concealment. Returns the number of samples decoded, or a negative error code
function opus.decode(dec, data, len, pcm, frameSize, fec)
  if data == nil then return lib.opus_decode(dec, nil, 0, pcm, frameSize, fec and 1 or 0) end
  return lib.opus_decode(dec, data, len, pcm, frameSize, fec and 1 or 0)
end

opus.lib = lib
return opus