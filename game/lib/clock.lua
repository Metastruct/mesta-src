-- Wall clock with sub-second precision via LuaJIT FFI (os.time only has whole seconds).
--   clock.now() -> seconds since the Unix epoch, as a float
-- Falls back to os.time() anchored to a monotonic timer, which never goes backwards.
local ffi = require 'ffi'

local clock = {}

local ok = pcall(function()
  if ffi.os == 'Windows' then
    ffi.cdef [[
      typedef struct { uint32_t lo, hi; } mesta_FILETIME;
      void GetSystemTimePreciseAsFileTime(mesta_FILETIME *ft);
    ]]
    local ft = ffi.new('mesta_FILETIME')
    local k32 = ffi.C
    k32.GetSystemTimePreciseAsFileTime(ft) -- throws here if missing (pre Windows 8)
    clock.now = function()
      k32.GetSystemTimePreciseAsFileTime(ft)
      -- 100 ns ticks since 1601-01-01
      return (ft.hi * 4294967296 + ft.lo) / 1e7 - 11644473600
    end
  else
    ffi.cdef [[
      typedef struct { long tv_sec; long tv_nsec; } mesta_timespec;
      int clock_gettime(int clk, mesta_timespec *ts);
    ]]
    local ts = ffi.new('mesta_timespec')
    assert(ffi.C.clock_gettime(0, ts) == 0) -- CLOCK_REALTIME
    clock.now = function()
      ffi.C.clock_gettime(0, ts)
      return tonumber(ts.tv_sec) + tonumber(ts.tv_nsec) / 1e9
    end
  end
end)

if not ok then
  local base, t0 = os.time(), os.clock()
  local timer = lovr and lovr.timer
  if timer then t0 = timer.getTime() end
  clock.now = function()
    return base + ((timer and timer.getTime() or os.clock()) - t0)
  end
end

-- "YYYY-MM-DD HH:MM:SS.mmm" in local time
function clock.stamp(t)
  t = t or clock.now()
  local s = math.floor(t)
  local ms = math.floor((t - s) * 1000)
  return os.date('%Y-%m-%d %H:%M:%S', s) .. string.format('.%03d', ms)
end

return clock
