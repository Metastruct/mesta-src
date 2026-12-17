-- Client side of remote Lua (see server/admin.lua).
--   lua_run_cl <code>   run Lua here, on the client (GMod name; same as "lua")
--   lua_run <code>      run Lua on the server; prints the returned values as JSON (needs rcon_password)
local con = require 'shared.convar'
local net = require 'shared.net'

local admin = { pending = {} }
local nextId = 1

con.cmd('lua_run_cl', function(args, rest) con.runLua(rest, con.luaenv) end, 'lua_run_cl <code>: run Lua on the client')

con.cmd('lua_run', function(args, rest)
  if rest == '' then con.print('usage: lua_run <code>') return end
  if util.NetworkStringToID('mesta_lua_run') == 0 then con.print('lua_run: not connected (or the server does not support it)') return end
  local pass = con.vars.rcon_password and con.vars.rcon_password.value or ''
  if pass == '' then con.print('lua_run: set rcon_password first') return end
  local id = nextId
  nextId = nextId + 1
  admin.pending[id] = { code = rest, time = lovr.timer.getTime() }
  net.Start('mesta_lua_run')
  net.WriteUInt(id, 32)
  net.WriteString(pass)
  net.WriteString(rest)
  net.SendToServer()
end, 'lua_run <code>: run Lua on the server and print the result as JSON (needs rcon_password)')

net.Receive('mesta_lua_result', function()
  local id = net.ReadUInt(32)
  local ok = net.ReadBool()
  local encoded = net.ReadString()
  local output = net.ReadString()
  admin.pending[id] = nil
  if output ~= '' then
    for line in (output .. '\n'):gmatch('(.-)\n') do con.print('[server] ' .. line) end
  end
  if ok then
    con.print('[server] => ' .. encoded)
  else
    con.print('[server] Error: ' .. encoded)
  end
  admin.last = { id = id, ok = ok, json = encoded, output = output }
  hook.Run('LuaRunResult', id, ok, encoded, output)
end)

return admin
