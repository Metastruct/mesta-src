-- Crashing on purpose, to test the crash reports (lib/crash.lua, tools/test_crash.py). Only with --crash-test on the
-- command line is there a console command
--   crash_test <kind> [seconds]     null | loop | call | abort | overflow | thread | hook | error, at once or later
local ffi = require 'ffi'
local crash = require 'lib.crash'

local kinds = {}

-- a write to a null pointer, by the interpreter
function kinds.null()
  local password, chat = os.getenv('MESTA_CRASH_SECRET'), 'literal' -- the report must not show the first one
  ffi.cast('int *', 16)[0] = 1
  return password, chat
end
jit.off(kinds.null)

-- the same by the machine code of a compiled loop
function kinds.loop()
  local buf, box = ffi.new('int[8]'), ffi.new('int *[1]')
  box[0] = buf
  for i = 1, 1e6 do
    box[0][0] = i
    if i == 5000 then box[0] = ffi.cast('int *', 64) end
  end
  return buf
end

local function native()
  ffi.cdef [[
    int mesta_crash_test_later(int i);
    int mesta_crash_test_overflow(char *up);
    void abort(void);
  ]]
  return ffi.load(crash.path)
end

-- within a C function that a compiled loop calls
function kinds.call()
  local lib, n = native(), 0
  for i = 1, 1e6 do
    n = n + lib.mesta_crash_test_later(i)
  end
  return n
end

function kinds.abort()
  native()
  ffi.C.abort()
end

function kinds.overflow()
  return (native().mesta_crash_test_overflow(nil))
end

function kinds.thread()
  kinds.running = lovr.thread.newThread([[
    local ffi = require 'ffi'
    local function inThread(value)
      ffi.cast('int *', value)[0] = 1
      return value
    end
    print(inThread(32))
  ]])
  kinds.running:start()
end

function kinds.hook()
  hook.Add('CrashTestEvent', 'crash_test_broken', function() error('crash_test: ' .. os.getenv('MESTA_CRASH_SECRET')) end)
  hook.Add('CrashTestEvent', 'crash_test_owner', kinds.null)
  hook.Run('CrashTestEvent')
end

-- no crash: an ordinary Lua error that ends the game
function kinds.error()
  lovr.event.poll = function() error('crash_test: a Lua error on purpose') end -- nothing catches it in the main loop
end

-- no crash either: a web page, opened once the client has joined
function kinds.web() con.execOne('web ' .. os.getenv('MESTA_CRASH_WEB')) end

con.cmd('crash_test', function(args)
  local kind = kinds[args[1]]
  if type(kind) ~= 'function' then return con.print('crash_test null|loop|call|abort|overflow|thread|hook|error [seconds]') end
  con.print('crash_test ' .. args[1])
  if args[2] then
    timer.Simple(tonumber(args[2]) or 1, kind)
  else
    kind()
  end
end, 'Crash on purpose (only with --crash-test)')
