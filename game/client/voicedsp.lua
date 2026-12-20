-- voicedsp: microphone effects for voice chat (todos:audiodsp).
-- Hand-rolled DSP over the 16 kHz mono capture buffer: a LuaJIT loop over ~320 samples per
-- frame is cheap, and the todo's effects (muffled, underwater, echo) are one filter each.
-- steam-audio (Valve's C++ spatial audio lib) was evaluated as the alternative and rejected:
-- its headline feature is HRTF spatialization, which lovr's audio backend already does for
-- sources, and bundling it would mean engine glue (CMake, a C API to call per buffer) for three
-- simple filters. Revisit if true HRTF or room reverb ever lands on the list.
local ffi = require 'ffi'

local dsp = { mode = 0 }

local RATE = 16000
local lp = 0        -- one-pole lowpass state
local echo = nil    -- delay line, allocated on first use
local echoIdx = 0
local echoFB = 0.45 -- echo feedback
local echoTime = 0.28

local function clamp16(v)
  if v > 32767 then return 32767 elseif v < -32768 then return -32768 end
  return v
end

-- mode: 0 off, 1 muffled, 2 underwater, 3 echo. ptr is an int16 cdata of n samples.
function dsp.process(ptr, n, mode, rate)
  rate = rate or RATE
  if mode ~= dsp.mode then
    dsp.mode = mode
    lp, echoIdx = 0, 0
    if mode == 3 and not echo then echo = ffi.new('float[?]', rate) end
  end
  if mode == 0 or n <= 0 then return end

  if mode == 1 or mode == 2 then
    -- one-pole lowpass: muffled ~900 Hz, underwater ~320 Hz plus a gain lift
    local fc = mode == 1 and 900 or 320
    local a = 1 - math.exp(-2 * math.pi * fc / rate)
    local gain = mode == 2 and 1.8 or 1
    for i = 0, n - 1 do
      local x = ptr[i] * gain
      lp = lp + a * (x - lp)
      ptr[i] = clamp16(lp)
    end
  elseif mode == 3 then
    -- feedback delay: dry + a decaying tail of the delayed signal
    local d = math.floor(echoTime * rate)
    for i = 0, n - 1 do
      local x = ptr[i]
      local out = x + echoFB * echo[echoIdx]
      echo[echoIdx] = out
      echoIdx = echoIdx + 1
      if echoIdx >= d then echoIdx = 0 end
      ptr[i] = clamp16(out)
    end
  end
end

-- reset filter state (mode changes already reset the lowpass; this also drops the echo tail)
function dsp.reset()
  lp, echoIdx = 0, 0
end

return dsp