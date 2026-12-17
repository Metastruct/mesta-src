-- Remote Lua for admins, over the net library.
--   client: lua_run <code>   runs <code> on the server; the server replies with the returned values
--                            encoded as JSON plus anything the code printed.
-- Only works when the server's rcon_password is set and the client's rcon_password matches it.
-- After 5 wrong passwords a player is locked out for a minute.
local con = require 'shared.convar'
local json = require 'lib.json'
local net = require 'shared.net'
local log = require('lib.log').new('lua_run')

local admin = {}

util.AddNetworkString('mesta_lua_run')
util.AddNetworkString('mesta_lua_result')

local MAX_FAILS, LOCKOUT = 5, 60
local fails = {}   -- player -> { count, untilTime }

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
  local res = { xpcall(fn, function(e)
    -- traceback of the user's code only, not the net/server frames below it
    local tb = debug.traceback(tostring(e), 2)
    local cut = tb:find('\n[^\n]*in function .xpcall.')
    return cut and tb:sub(1, cut - 1) or tb
  end) }
  _G.print = oldPrint
  local ok = table.remove(res, 1)
  local n = 0
  for k in pairs(res) do if type(k) == 'number' and k > n then n = k end end
  local results = {}
  for i = 1, n do results[i] = res[i] end
  results.n = nil
  return ok, results, table.concat(out, '\n'), n
end

local function checkPassword(p, pass)
  local f = fails[p]
  if f and f.untilTime and now() < f.untilTime then return false, 'locked out, try again later' end
  local expected = con.vars.rcon_password and con.vars.rcon_password.value or ''
  if expected == '' then return false, 'lua_run is disabled (server rcon_password is empty)' end
  if pass ~= expected then
    f = f or { count = 0 }
    f.count = f.count + 1
    if f.count >= MAX_FAILS then f.untilTime, f.count = now() + LOCKOUT, 0 end
    fails[p] = f
    return false, 'bad rcon_password'
  end
  fails[p] = nil
  return true
end

net.ReceiveSafe('mesta_lua_run', function(len, p)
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
  local arr = {}
  for i = 1, n or #results do arr[i] = json.safe(results[i]) end
  local encoded = json.encode(arr)
  if #encoded > 60000 then encoded = json.encode({ '<result too large: ' .. #encoded .. ' bytes>' }) end
  if #output > 4000 then output = output:sub(1, 4000) .. '\n<output truncated>' end
  net.Start('mesta_lua_result')
  net.WriteUInt(requestId, 32)
  net.WriteBool(ok)
  net.WriteString(encoded)
  net.WriteString(output)
  net.Send(p)
end, true)

-- server console: GMod's name for running Lua
con.cmd('lua_run', function(args, rest) con.runLua(rest, con.luaenv) end, 'lua_run <code>: run Lua on the server')

hook.Add('PlayerDisconnected', 'admin_lua_run', function(p) fails[p] = nil end)

return admin
