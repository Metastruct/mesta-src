-- Entry point: dispatches to the server, the client or a headless self test.
-- Windows: the dedicated server opens its own console window (lib/wincon.lua), unless its output is redirected
if MESTA_SERVER then require('lib.wincon').open('Mesta server') end
local crash = require 'lib.crash' -- first: it reports crashes from here on, and the libraries below use it
-- GMod-style globals available to everything (and to addons / the REPL)
hook = require 'lib.hook'
timer = require 'lib.timer'
con = require 'shared.convar'
weapons = require 'shared.weapons'
require 'lib.log' -- Msg, MsgN, MsgC, ErrorNoHalt, Color globals
-- LuaSocket-style sockets (pure FFI): require 'socket'
package.preload.socket = function() return require 'lib.socket' end
SERVER = MESTA_SERVER and true or false
CLIENT = not SERVER and not MESTA_TEST
ents = require 'shared.ents' -- GMod-style entity system (registry, ids, net sync, NW vars)
-- route Lua print() through the console so it reaches console.log too
local rawprint = print
con.printer = rawprint
con.rawprint = rawprint
print = function(...) con.print(...) end
hook.onError = function(event, id, err) con.printf('[hook] %s/%s errored: %s', event, tostring(id), err) end
timer.onError = function(name, err) con.printf('[timer] %s errored: %s', tostring(name), err) end

-- logs/<role>.console.log next to the game folder (like Source's console.log)
do
  local source = lovr.filesystem.getSource() or '.'
  local root = source:gsub('[/\\]game[/\\]?$', '')
  local role = MESTA_SERVER and 'server' or (MESTA_TEST and 'test' or 'client')
  local id = ''
  for i = 1, #arg do if arg[i] == '+name' and arg[i + 1] then id = '.' .. arg[i + 1]:gsub('[^%w_%-]', '') end end
  local dir = root .. '/logs'
  os.execute(package.config:sub(1, 1) == '\\' and ('mkdir "' .. dir:gsub('/', '\\') .. '" 2>nul') or ('mkdir -p "' .. dir .. '"'))
  con.openLog(dir .. '/' .. role .. id .. '.console.log')
end
crash.ready()
if crash.active then
  for i = 1, #arg do if arg[i] == '--crash-test' then require 'lib.crashtest' end end
end
local addons = require 'lib.addons'
con.cmd('credits', function()
  local credits = require 'lib.credits'
  local entries, problems = credits.scanAll()
  for _, line in ipairs(credits.lines(entries)) do con.print(line) end
  for _, p in ipairs(problems) do con.print('missing: ' .. p) end
end, 'List asset authors and licenses')
if MESTA_TEST then
  addons.load('test')
  require('tests.run')(MESTA_TEST)
elseif MESTA_SERVER then
  require 'server.main'
  addons.load('server')
else
  require 'client.main'
  addons.load('client')
end
if crash.active then
  crash.install()
  timer.Simple(10, crash.install)
  -- a Lua error that ends the game: a crash while it shuts down should name it
  local errhand = lovr.errhand
  function lovr.errhand(message)
    crash.luaError('the game ends', message)
    if errhand then return errhand(message) end
    error(message, 0) -- to LÖVR's own handler
  end
end
