-- Client side of remote Lua (see server/admin.lua).
--   lua_run_cl <code>   run Lua here, on the client (GMod name; same as "lua" and "l")
--   lua_run <code>      run Lua on the server; prints the returned values as JSON (needs rcon_password)
-- Chat commands (prefix !, / or .; the message is still sent, so others see it):
--   !l <code>    run Lua on the server like lua_run (needs rcon_password); the result, pretty printed, shows in
--                your chat and console
--   !lm <code>   run Lua on yourself (this client), "return" trick included; the result shows in your chat
-- Both run with "me" set to you (the server's player for !l, LocalPlayer() for !lm).
local con = require 'shared.convar'
local net = require 'shared.net'

local admin = { pending = {} }
local nextId = 1

local CHAT_LINES = 8 -- longer results show in full in the console only

con.cmd('lua_run_cl', function(args, rest) con.runLua(rest, con.luaenv) end, 'lua_run_cl <code>: run Lua on the client')

-- send code to the server; mode 'json' (lua_run) or 'chat' (!l: the reply is pretty printed text)
local function runOnServer(code, mode)
  local name = mode == 'chat' and 'mesta_lua_run_l' or 'mesta_lua_run'
  if util.NetworkStringToID(name) == 0 then return false, 'not connected (or the server does not support it)' end
  local pass = con.vars.rcon_password and con.vars.rcon_password.value or ''
  if pass == '' then return false, 'set rcon_password first' end
  local id = nextId
  nextId = nextId + 1
  admin.pending[id] = { code = code, time = lovr.timer.getTime(), mode = mode }
  net.Start(name)
  net.WriteUInt(id, 32)
  net.WriteString(pass)
  net.WriteString(code)
  net.SendToServer()
  return true
end

con.cmd('lua_run', function(args, rest)
  if rest == '' then con.print('usage: lua_run <code>') return end
  local ok, why = runOnServer(rest, 'json')
  if not ok then con.print('lua_run: ' .. why) end
end, 'lua_run <code>: run Lua on the server and print the result as JSON (needs rcon_password)')

-- show text in your own chat (at most CHAT_LINES lines) and all of it in the console
local function showResult(prefix, text)
  local lines = {}
  for line in (text .. '\n'):gmatch('(.-)\n') do lines[#lines + 1] = line end
  for _, line in ipairs(lines) do con.print(prefix .. line) end
  if #lines > CHAT_LINES then
    lines = { unpack(lines, 1, CHAT_LINES) }
    lines[#lines + 1] = '... (the rest is in the console)'
  end
  local cl = require 'client.game'
  if cl.chatLocal then cl.chatLocal('lua', table.concat(lines, '\n')) end
end

net.Receive('mesta_lua_result', function()
  local id = net.ReadUInt(32)
  local ok = net.ReadBool()
  local encoded = net.ReadString()
  local output = net.ReadString()
  local req = admin.pending[id]
  admin.pending[id] = nil
  if req and req.mode == 'chat' then
    local text = output
    if encoded ~= '' then text = (text ~= '' and text .. '\n' or '') .. (ok and encoded or 'Error: ' .. encoded) end
    if text == '' then text = 'ok' end
    -- the reply can beat your own chat message back; wait so the result shows under it
    timer.Simple(0.15, function() showResult('[server] ', text) end)
  else
    if output ~= '' then
      for line in (output .. '\n'):gmatch('(.-)\n') do con.print('[server] ' .. line) end
    end
    if ok then
      con.print('[server] => ' .. encoded)
    else
      con.print('[server] Error: ' .. encoded)
    end
  end
  admin.last = { id = id, ok = ok, json = encoded, output = output }
  hook.Run('LuaRunResult', id, ok, encoded, output)
end)

-- !l / !lm (also /l, .l, /lm, .lm)
hook.Add('ChatSend', 'admin_lua', function(text)
  local cmd, rest = text:match('^[!/%.](%a+)(.*)$')
  if cmd ~= 'l' and cmd ~= 'lm' then return end
  if rest ~= '' and not rest:match('^%s') then return end
  local code = rest:match('^%s*(.-)%s*$')
  if code == '' then return end
  if cmd == 'l' then
    local ok, why = runOnServer(code, 'chat')
    if not ok then timer.Simple(0.2, function() showResult('', '!l: ' .. why) end) end
  else
    local cl = require 'client.game'
    local env = setmetatable({ me = cl.players[cl.myId] }, { __index = con.luaenv or _G })
    local _, result = con.evalLua(code, env, 'lm')
    if result == '' then result = 'ok' end
    -- after your message comes back from the server, so the result shows under it
    timer.Simple(0.2, function() showResult('', result) end)
  end
end)

return admin
