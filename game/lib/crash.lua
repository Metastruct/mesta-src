-- Crash reports (Linux x86_64): when the game gets a fatal signal, a text file with the native stack and the Lua stack is
-- written to crashes/ in the save folder; then the crash goes on as without this (exit status, core dump). The work is
-- done by an optional native library, build/bin/mesta_crash.so (tools/build_crash.sh, source in tools/crash). Without it
-- the functions here do nothing.
--
--   crash_report                console command: write a report now, the game goes on (from outside: kill -USR2 <pid>)
--   crash.active                true while the library is in use
--   crash.note(kind, text)      a breadcrumb: the last 64 are in the report. For what happens now and then, not each frame
--   crash.label(text)           a number for a text, to be kept: crash.now[crash.EVENT] = number says what is going on.
--                               One store, so it is cheap enough for every hook; whoever sets it puts the old value back
--   crash.luaError(where, msg)  a breadcrumb with the place of a Lua error, without its text
--
-- Reports must not hold passwords, tokens or chat. Of strings in Lua variables they show only the length, except those that
-- are written like that in a source file. So don't put such text into notes, labels or names of threads either.
-- MESTA_CRASH_LIB names another library file; empty: none.
local ffi = require 'ffi'

local crash = { active = false, OWNER = 0, EVENT = 1, CHUNK = 2, CALL = 3 } -- the enum in tools/crash/crash.h

crash.KEEP = 20 -- crashes, and as many reports without a crash
crash.now = ffi.new('int[4]') -- goes nowhere without the library, so callers need not ask
function crash.label() return 0 end
function crash.note() end
function crash.luaError() end
function crash.install() end
function crash.ready() end

local fs = lovr.filesystem

local function findLibrary()
  local env = os.getenv('MESTA_CRASH_LIB')
  local dirs = { (fs.getExecutablePath() or ''):match('^(.*)/'), (fs.getSource() or ''):match('^(.*)/game/?$') }
  local list = env and { env } or { (dirs[1] or '.') .. '/mesta_crash.so', (dirs[2] or '..') .. '/build/bin/mesta_crash.so' }
  for _, path in ipairs(list) do
    local f = path ~= '' and io.open(path, 'rb')
    if f then f:close() return path end
  end
end

local path = ffi.os == 'Linux' and ffi.arch == 'x64' and findLibrary()
if not path then return crash end

local role = MESTA_SERVER and 'server' or MESTA_TEST and 'test' or 'client'
local folder = fs.getSaveDirectory() .. '/crashes'

-- package.loadlib, because the library has to be given the lua_State; it finds the main one of this coroutine itself
local open, problem = package.loadlib(path, 'luaopen_mesta_crash')
local ok = open
if open then ok, problem = pcall(open, role) end
if not ok then
  print('no crash reports: ' .. tostring(problem))
  return crash
end

ffi.cdef [[
  int crash_install(void);
  int crash_set_folder(const char *folder, int keep);
  void crash_set_versions(const char *text);
  void crash_hide_strings(int on);
  int crash_label(const char *text);
  volatile int *crash_now_labels(void);
  void crash_note(const char *kind, const char *text);
  const char *crash_report(const char *reason);
]]
local C = ffi.load(path)

C.crash_hide_strings(1)
C.crash_set_versions(string.format('mesta %s, build %s, LOVR %s', role, (fs.read('BUILD') or 'unknown'):match('%S*'),
  table.concat({ lovr.getVersion() }, '.', 1, 3)))
if C.crash_set_folder(folder, crash.KEEP) == 0 then print('crash reports go to stderr, no access to ' .. folder) end
if C.crash_install() == 0 then
  print('no crash reports: the signal handlers could not be set')
  return crash
end
crash.active, crash.path = true, path
crash.now = C.crash_now_labels()

local labels = {}
function crash.label(text)
  local n = labels[text]
  if not n then
    n = C.crash_label(text)
    labels[text] = n
  end
  return n
end

function crash.note(kind, text) C.crash_note(kind, text) end

function crash.luaError(where, message)
  C.crash_note('Lua error', where .. ', ' .. (tostring(message):match('^([%w_%-%./ ]+:%d+):') or 'place unknown'))
end

-- Again on top, if a library that came later has put its own handlers there (it still gets the signal after us)
function crash.install() C.crash_install() end

function crash.report(reason)
  local file = C.crash_report(reason)
  return file ~= nil and ffi.string(file) or nil
end

-- Says once that an earlier run crashed. crashes/seen.txt holds the name of the newest report that was announced.
local function announce()
  local newest
  for _, name in ipairs(fs.getDirectoryItems('crashes')) do
    if name:match('^crash%-%d+%-%d+%-%d+%.txt$') and (not newest or name > newest) then newest = name end
  end
  if not newest or newest <= (fs.read('crashes/seen.txt') or '') then return end
  fs.write('crashes/seen.txt', newest)
  local signal = (fs.read('crashes/' .. newest) or ''):match('\nsignal +%d+ (%w+)') or '?'
  local y, mo, d, h, mi = newest:match('(%d%d%d%d)(%d%d)(%d%d)%-(%d%d)(%d%d)')
  print(string.format('the last run crashed (%s, %s-%s-%s %s:%s), report: %s/%s', signal, y, mo, d, h, mi, folder, newest))
end

-- Called when the console and the log are there
function crash.ready()
  announce()
  con.cmd('crash_report', function()
    local file = crash.report('the command crash_report')
    con.print(file and 'report: ' .. file or 'no report: at most one a second and 20 in one run')
  end, 'Write a report of what the game does right now (stacks, breadcrumbs) to crashes/ in the save folder')
end

-- Threads have Lua states of their own: each tells the library about its state first, and its code is named after the
-- place that started it (on one line with the code's first, so the line numbers stay).
local thread = lovr.thread
if thread and lovr.data then
  local newThread = thread.newThread
  function thread.newThread(code)
    local name, text
    if type(code) == 'string' and code:sub(1, 1024):find('\n', 1, true) then
      local at = debug.getinfo(2, 'Sl')
      name, text = string.format('%s:%d thread', at and at.short_src or '?', at and at.currentline or 0), code
    elseif type(code) == 'string' then
      name, text = code, fs.read(code)
    end
    if not text or text:byte() == 27 then return newThread(code) end -- a Blob, bytecode, or a file that is not there
    local start = string.format('do local f = package.loadlib(%q, "luaopen_mesta_crash") if f then f(%q) end end ', path,
      'thread ' .. name:match('[^/]*$'):gsub(' thread$', ''))
    return newThread(lovr.data.newBlob(start .. text, '@' .. name))
  end
end

return crash
