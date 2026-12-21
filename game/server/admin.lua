-- Remote Lua for admins, over the net library.
--   client: lua_run <code>   runs <code> on the server; the server replies with the returned values
--                            encoded as JSON plus anything the code printed.
-- Only works when the server's rcon_password is set and the client's rcon_password matches it.
-- After 5 wrong passwords a player is locked out for a minute.
-- A player who gives the right password in game (rcon or lua_run) is an admin until they leave: p.admin = true.
-- Addons check that (aowl's !cleanup of someone else, the 3D pen erasing anyone's strokes).
local con = require 'shared.convar'
local json = require 'lib.json'
local net = require 'shared.net'
local log = require('lib.log').new('lua_run')

local admin = {}

util.AddNetworkString('mesta_lua_run')
util.AddNetworkString('mesta_lua_result')
util.AddNetworkString('mesta_lua_run_l') -- the same, but the reply is pretty printed text (chat !l)

-- Brute force protection, shared by lua_run and rcon: 5 wrong passwords lock that IP out for a minute
-- (kept across reconnects), and more than 20 wrong passwords a minute from anywhere lock everyone out.
local MAX_FAILS, LOCKOUT = 5, 60
local GLOBAL_FAILS = 20
local fails = {}   -- ip -> { count, untilTime }
-- the global limit is per source, so anonymous web traffic can't lock admins out of in-game rcon / lua_run
local globals = {}
local function globalFor(source)
  local g = globals[source or 'game']
  if not g then g = { count = 0, windowStart = 0, untilTime = 0 } globals[source or 'game'] = g end
  return g
end

local function ipOf(p)
  local addr = p.peer and tostring(p.peer) or tostring(p)
  return (addr:match('^(.*):%d+$')) or addr
end

-- constant time string compare
local function same(a, b)
  if #a ~= #b then return false end
  local diff = 0
  for i = 1, #a do diff = bit.bor(diff, bit.bxor(a:byte(i), b:byte(i))) end
  return diff == 0
end

local function now() return lovr.timer.getTime() end

-- Run code (tries "return <code>" first, like the console). Returns ok, results (array), printed output.
function admin.runLua(code, env)
  local fn, err = loadstring('return ' .. code, '=lua_run')
  if not fn then fn, err = loadstring(code, '=lua_run') end
  if not fn then return false, { err }, '' end
  if env then setfenv(fn, env) end
  local out = {}
  local oldPrint = _G.print
  _G.print = function(...)
    local parts = {}
    for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))) end
    out[#out + 1] = table.concat(parts, '\t')
    oldPrint(...)
  end
  local function pack(...) return select('#', ...), { ... } end
  local count, res = pack(xpcall(fn, function(e)
    -- traceback of the user's code only, not the net/server frames below it
    local tb = debug.traceback(tostring(e), 2)
    local cut = tb:find('\n[^\n]*in function .xpcall.')
    return cut and tb:sub(1, cut - 1) or tb
  end))
  _G.print = oldPrint
  local results = {}
  for i = 2, count do results[i - 1] = res[i] end -- keeps nil holes in place
  return res[1], results, table.concat(out, '\n'), count - 1
end

-- returns true, or false and the reason. Used by lua_run and rcon.
-- p is a player, or an IP address string (web console, source 'web')
function admin.checkPassword(p, pass, source)
  local t = now()
  local ip = type(p) == 'string' and p or ipOf(p)
  local global = globalFor(source)
  local f = fails[ip]
  if f and f.untilTime and t < f.untilTime then return false, 'locked out, try again later' end
  if t < global.untilTime then return false, 'too many wrong passwords, try again later' end
  local expected = con.vars.rcon_password and con.vars.rcon_password.value or ''
  if expected == '' then return false, 'disabled (the server has no rcon_password)' end
  if not same(tostring(pass or ''), expected) then
    f = f or { count = 0 }
    f.count = f.count + 1
    if f.count >= MAX_FAILS then f.untilTime, f.count = t + LOCKOUT, 0 end
    fails[ip] = f
    if t - global.windowStart > 60 then global.windowStart, global.count = t, 0 end
    global.count = global.count + 1
    if global.count > GLOBAL_FAILS then global.untilTime, global.count = t + LOCKOUT, 0 end
    return false, 'bad rcon_password'
  end
  fails[ip] = nil
  if type(p) == 'table' and not p.admin then
    p.admin = true
    log.info('%s is an admin now (rcon_password)', tostring(p.name))
  end
  return true
end
local checkPassword = admin.checkPassword

local function onLuaRun(p, prettyReply)
  local requestId = net.ReadUInt(32)
  local pass = net.ReadString()
  local code = net.ReadString()
  local allowed, why = checkPassword(p, pass)
  local ok, results, output, n
  if not allowed then
    log.warn('refused lua_run from %s: %s', p.name, why)
    ok, results, output, n = false, { why }, '', 1
  else
    log.info('%s: %s', p.name, code)
    local env = setmetatable({ me = p, net = net, con = con }, { __index = con.luaenv or _G })
    ok, results, output, n = admin.runLua(code, env)
  end
  local encoded
  if prettyReply then
    local t = {}
    for i = 1, n or #results do t[i] = ok and con.pretty(results[i]) or tostring(results[i]) end
    encoded = table.concat(t, '\n')
    if #encoded > 60000 then encoded = encoded:sub(1, 60000) .. '\n<result truncated>' end
  else
    local arr = {}
    for i = 1, n or #results do arr[i] = json.safe(results[i]) end
    encoded = json.encode(arr)
    if #encoded > 60000 then encoded = json.encode({ '<result too large: ' .. #encoded .. ' bytes>' }) end
  end
  if #output > 4000 then output = output:sub(1, 4000) .. '\n<output truncated>' end
  net.Start('mesta_lua_result')
  net.WriteUInt(requestId, 32)
  net.WriteBool(ok)
  net.WriteString(encoded)
  net.WriteString(output)
  net.Send(p)
end

net.ReceiveSafe('mesta_lua_run', function(len, p) onLuaRun(p, false) end, true)
net.ReceiveSafe('mesta_lua_run_l', function(len, p) onLuaRun(p, true) end, true)

-- server console: GMod's name for running Lua
con.cmd('lua_run', function(args, rest) con.runLua(rest, con.luaenv) end, 'lua_run <code>: run Lua on the server')


return admin
