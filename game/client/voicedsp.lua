-- voicedsp: microphone effects for voice chat (todos:audiodsp).
-- Hand-rolled DSP over the 16 kHz capture buffer: a LuaJIT loop over ~320 samples per
-- frame is cheap, and the todo's effects (muffled, underwater, echo) are one filter each.
-- Buffers may be mono or interleaved stereo (voice_stereo); each channel is filtered
-- independently so the channels never bleed into each other's filter state.
-- steam-audio (Valve's C++ spatial audio lib) was evaluated as the alternative and rejected:
-- its headline feature is HRTF spatialization, which lovr's audio backend already does for
-- sources, and bundling it would mean engine glue (CMake, a C API to call per buffer) for three
-- simple filters. Revisit if true HRTF or room reverb ever lands on the list.
local ffi = require 'ffi'

local dsp = { mode = 0 }

local RATE = 16000
local lp = { 0, 0 }      -- one-pole lowpass state, per channel
local echo = { nil, nil } -- per-channel delay line, allocated on first use
local echoIdx = { 0, 0 }
local echoFB = 0.45 -- echo feedback
local echoTime = 0.28

local function clamp16(v)
  if v > 32767 then return 32767 elseif v < -32768 then return -32768 end
  return v
end

-- mode: 0 off, 1 muffled, 2 underwater, 3 echo. ptr is an int16 cdata of n interleaved samples
-- (n = frames * channels); each channel is filtered independently.
function dsp.process(ptr, n, mode, rate, channels)
  rate = rate or RATE
  channels = channels or 1
  if mode ~= dsp.mode then
    dsp.mode = mode
    lp[1], lp[2] = 0, 0
    echoIdx[1], echoIdx[2] = 0, 0
    if mode == 3 then
      for c = 1, channels do
        if not echo[c] then echo[c] = ffi.new('float[?]', rate) end
      end
    end
  end
  if mode == 0 or n <= 0 then return end
  local frames = math.floor(n / channels)

  if mode == 1 or mode == 2 then
    -- one-pole lowpass: muffled ~900 Hz, underwater ~320 Hz plus a gain lift
    local fc = mode == 1 and 900 or 320
    local a = 1 - math.exp(-2 * math.pi * fc / rate)
    local gain = mode == 2 and 1.8 or 1
    for c = 1, channels do
      local off = c - 1
      local state = lp[c]
      for i = 0, frames - 1 do
        local x = ptr[i * channels + off] * gain
        state = state + a * (x - state)
        ptr[i * channels + off] = clamp16(state)
      end
      lp[c] = state
    end
  elseif mode == 3 then
    -- feedback delay: dry + a decaying tail of the delayed signal
    local d = math.floor(echoTime * rate)
    for c = 1, channels do
      local off = c - 1
      local line = echo[c]
      local idx = echoIdx[c]
      for i = 0, frames - 1 do
        local x = ptr[i * channels + off]
        local out = x + echoFB * line[idx]
        line[idx] = out
        idx = idx + 1
        if idx >= d then idx = 0 end
        ptr[i * channels + off] = clamp16(out)
      end
      echoIdx[c] = idx
    end
  end
end

-- reset filter state (mode changes already reset the lowpass; this also drops the echo tail)
function dsp.reset()
  lp[1], lp[2] = 0, 0
  echoIdx[1], echoIdx[2] = 0, 0
end

return dsp