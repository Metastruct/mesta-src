-- Network message log for debugging, both realms (each has its own settings):
--
--   net_debug 1          log net library messages (net.Start/Receive: addon traffic like flashlight_toggle)
--   net_debug 2          also engine messages (usercmds, snapshots, events, chat, voice, ...)
--   net_debug_quiet 5    a message (name + direction + player) is only logged when it was not seen in the
--                        last 5 s; repeats are counted, and once it has been quiet for 5 s one summary line
--                        says how many were hidden. So snapshots or someone spamming F show once, not
--                        every time. 0 logs every message.
--   net_debug_filter s   only names containing one of these comma separated words ("flashlight,chat");
--                        a word starting with - hides names containing it ("-snapshot,-cmd")
--
-- Lines look like:  [net] <- flashlight_toggle 0 B from Python1320
--                   [net] -> flashlight_state 3 B to all (2)
--                   [net] <- flashlight_toggle from Python1320: 37 more in 6.1 s, hidden
local con = require 'shared.convar'

local netdebug = {}

local level, quiet = 0, 5
local include, exclude = nil, nil

local function parseFilter(s)
  include, exclude = nil, nil
  for word in tostring(s):lower():gmatch('[^,%s]+') do
    if word:sub(1, 1) == '-' then
      if #word > 1 then exclude = exclude or {} exclude[#exclude + 1] = word:sub(2) end
    else
      include = include or {} include[#include + 1] = word
    end
  end
end

con.var({ name = 'net_debug', default = 0, min = 0, max = 2,
  help = 'Log network messages: 1 net library (addon) messages, 2 also engine messages (cmds, snapshots, events)',
  onchange = function(v) level = math.floor(v:num()) end })
con.var({ name = 'net_debug_quiet', default = 5, min = 0,
  help = 'net_debug: log a message only if it was not seen in this many seconds; repeats get one summary line (0: log all)',
  onchange = function(v) quiet = v:num() end })
con.var({ name = 'net_debug_filter', default = '',
  help = 'net_debug: comma separated words; only names containing one are logged, -word hides names containing it',
  onchange = function(v) parseFilter(v:get()) end })

-- engine message type -> readable name (C_CMD, S_SNAPSHOT, ...), filled lazily from shared/proto.lua
local protoNames, eventNames

local seen = {} -- key -> { last = t, first = t, hidden = n, line = text without size }
local nextFlush = 0
local hooked = false

local function now() return lovr.timer.getTime() end

local function wanted(name)
  local n = name:lower()
  if exclude then for _, w in ipairs(exclude) do if n:find(w, 1, true) then return false end end end
  if include then
    for _, w in ipairs(include) do if n:find(w, 1, true) then return true end end
    return false
  end
  return true
end

-- print the summary for everything that has gone quiet, forget old entries
function netdebug.flush(force)
  local t = now()
  if not force and t < nextFlush then return end
  nextFlush = t + 0.25
  for key, e in pairs(seen) do
    if force or t - e.last >= quiet then
      if e.hidden > 0 then
        print(string.format('[net] %s: %d more in %.1f s, hidden', e.label, e.hidden, e.last - e.first))
      end
      seen[key] = nil
    end
  end
end

local function hookFlush()
  hooked = true
  if hook and hook.Add then
    -- the server runs Tick, the client Think; either keeps the summaries coming when traffic stops
    hook.Add('Tick', 'netdebug', function() if level > 0 then netdebug.flush() end end)
    hook.Add('Think', 'netdebug', function() if level > 0 then netdebug.flush() end end)
  end
end

-- dir '<-' (received) or '->' (sent); peer: who it came from / went to ("from Bob", "to all (3)")
local function log(dir, name, bytes, peer)
  if not wanted(name) then return end
  if not hooked then hookFlush() end
  local label = dir .. ' ' .. name .. (peer and peer ~= '' and (' ' .. peer) or '')
  if quiet <= 0 then
    print(string.format('[net] %s %s %d B%s', dir, name, bytes, peer and peer ~= '' and (' ' .. peer) or ''))
    return
  end
  local t = now()
  local e = seen[label]
  if e and t - e.last < quiet then
    e.hidden = e.hidden + 1
    e.last = t
  else
    if e and e.hidden > 0 then
      print(string.format('[net] %s: %d more in %.1f s, hidden', label, e.hidden, e.last - e.first))
    end
    seen[label] = { last = t, first = t, hidden = 0, label = label }
    print(string.format('[net] %s %s %d B%s', dir, name, bytes, peer and peer ~= '' and (' ' .. peer) or ''))
  end
  netdebug.flush()
end

local function who(p)
  if p == nil then return nil end
  return tostring(p.name or p.id or p)
end

-- net library (level 1+)
function netdebug.netIn(name, bytes, ply)
  if level < 1 then return end
  log('<-', name, bytes, ply and ('from ' .. who(ply)) or (not SERVER and 'from server' or nil))
end

-- targets: nil (broadcast), a list of players, or the string 'server'
function netdebug.netOut(name, bytes, targets, count)
  if level < 1 then return end
  local peer
  if targets == 'server' then peer = 'to server'
  elseif targets == nil then peer = string.format('to all (%d)', count or 0)
  elseif #targets == 1 then peer = 'to ' .. who(targets[1])
  else peer = string.format('to %d players', #targets) end
  log('->', name, bytes, peer)
end

local function engineName(data)
  if not protoNames then
    local proto = require 'shared.proto'
    protoNames, eventNames = {}, {}
    for k, v in pairs(proto) do
      if type(v) == 'number' then
        if k:match('^[CS]_') then protoNames[v] = k
        elseif k:match('^EV_') then eventNames[v] = k end
      end
    end
    netdebug.proto = proto
  end
  local t = data:byte(1) or 0
  local name = protoNames[t] or ('#' .. t)
  if name == 'S_EVENT' then name = name .. ':' .. (eventNames[data:byte(2) or 0] or '?') end
  return name, t
end

-- engine messages (level 2); net library messages are logged by netIn/netOut instead
function netdebug.engine(dir, data, p)
  if level < 2 then return end
  local name = engineName(data)
  if name == 'C_NET' or name == 'S_NET' then return end
  local peer
  if p == 'server' then peer = dir == '<-' and 'from server' or 'to server'
  elseif p then peer = (dir == '<-' and 'from ' or 'to ') .. who(p) end
  log(dir, name, #data, peer)
end

function netdebug.level() return level end

return netdebug
