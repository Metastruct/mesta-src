-- Console variables + commands, shared by client and server (Source-style).
--   con.var{ name=, default=, help=, flags={archive=true, replicated=true, ...}, min=, max=, onchange=fn }
--   con.cmd(name, fn(args, argstring), help)
--   con.exec("name value; othercmd arg")
local con = {}

con.vars = {}
con.cmds = {}
con.history = {}
con.printer = function(s) print(s) end

-- Source-style console.log: every printed line, timestamped
function con.openLog(path)
  if con.logfile then con.logfile:close() end
  local f = io.open(path, 'a')
  if f then
    f:setvbuf('line')
    con.logfile = f
    con.logpath = path
    f:write(string.format('\n---- log started %s ----\n', os.date('%Y-%m-%d %H:%M:%S')))
  end
  return f ~= nil
end

local clock = require 'lib.clock'
local function stamp() return '[' .. clock.stamp() .. '] ' end

function con.print(...)
  local t = {}
  for i = 1, select('#', ...) do t[i] = tostring((select(i, ...))) end
  local s = table.concat(t, '\t')
  for line in (s .. '\n'):gmatch('(.-)\r?\n') do
    con.printer(line)
    if con.logfile then
      con.logfile:write(stamp(), line, '\n')
      con.logfile:flush() -- the Windows CRT treats line buffering as full buffering; keep the log complete on a crash or kill
    end
  end
end

-- one line made of colored segments { { text, {r, g, b} or nil }, ... } (see lib/log.lua MsgC)
-- printers get (line, segments); the log file gets the plain text
function con.printSegments(segs)
  local parts = {}
  for i, s in ipairs(segs) do parts[i] = s[1] end
  local line = table.concat(parts)
  con.printer(line, segs)
  if con.logfile then
    con.logfile:write(stamp(), line, '\n')
    con.logfile:flush()
  end
end

function con.printf(fmt, ...) con.print(string.format(fmt, ...)) end

local Var = {}
Var.__index = Var

function Var:get() return self.value end
function Var:num() return tonumber(self.value) or 0 end
function Var:bool() local v = self.value return v ~= '0' and v ~= '' and v ~= 'false' end
function Var:int() return math.floor(self:num()) end

function Var:set(v, silent)
  v = tostring(v)
  local n = tonumber(v)
  if n and (self.min or self.max) then
    if self.min and n < self.min then n = self.min end
    if self.max and n > self.max then n = self.max end
    v = tostring(n)
  end
  local old = self.value
  if old == v then return end
  self.value = v
  if self.onchange then self.onchange(self, v, old) end
  for _, hook in ipairs(con.changeHooks) do hook(self, v, old, silent) end
end

con.changeHooks = {}

function con.var(def)
  assert(def.name, 'convar needs a name')
  local existing = con.vars[def.name]
  if existing then return existing end
  local v = setmetatable({
    name = def.name,
    default = tostring(def.default or ''),
    value = tostring(def.default or ''),
    help = def.help or '',
    flags = def.flags or {},
    min = def.min,
    max = def.max,
    onchange = def.onchange,
  }, Var)
  con.vars[def.name] = v
  return v
end

function con.cmd(name, fn, help)
  con.cmds[name] = { name = name, fn = fn, help = help or '' }
end

function con.get(name) return con.vars[name] end

-- Split "a b 'c d' \"e f\"" into args
function con.split(s)
  local args = {}
  local i, n = 1, #s
  while i <= n do
    local c = s:sub(i, i)
    if c:match('%s') then
      i = i + 1
    elseif c == '"' or c == "'" then
      local j = s:find(c, i + 1, true) or (n + 1)
      args[#args + 1] = s:sub(i + 1, j - 1)
      i = j + 1
    else
      local j = s:find('%s', i) or (n + 1)
      args[#args + 1] = s:sub(i, j - 1)
      i = j
    end
  end
  return args
end

-- Split on ';' outside quotes
local function statements(line)
  local out, cur, q = {}, {}, nil
  for i = 1, #line do
    local c = line:sub(i, i)
    if q then
      if c == q then q = nil end
      cur[#cur + 1] = c
    elseif c == '"' or c == "'" then
      q = c
      cur[#cur + 1] = c
    elseif c == ';' then
      out[#out + 1] = table.concat(cur)
      cur = {}
    else
      cur[#cur + 1] = c
    end
  end
  out[#out + 1] = table.concat(cur)
  return out
end

-- 'say "hi there"' -> 'hi there': drop one pair of quotes around the whole argument string, as Source does
function con.unquote(s)
  return s:match('^"(.*)"$') or s
end

-- Hook for commands not handled locally (client forwards to server etc). Return true if handled.
con.fallback = nil

function con.exec(line, source)
  line = line or ''
  -- Lua REPL lines are never split on ';'
  local trimmed = line:match('^%s*(.-)%s*$')
  if trimmed == '' then return end
  local head = trimmed:match('^(%S+)')
  if head == 'lua' or head == '=' or trimmed:sub(1, 1) == '=' or head == 'lua_sv' or head == 'rcon'
    or head == 'lua_run' or head == 'lua_run_cl' then
    return con.execOne(trimmed, source)
  end
  for _, stmt in ipairs(statements(line)) do
    con.execOne(stmt, source)
  end
end

function con.execOne(stmt, source)
  stmt = stmt:match('^%s*(.-)%s*$')
  if stmt == '' or stmt:sub(1, 2) == '//' then return end
  if stmt:sub(1, 1) == '=' then
    return con.cmds['lua'].fn({}, 'return ' .. stmt:sub(2), source)
  end
  local name, rest = stmt:match('^(%S+)%s*(.*)$')
  local cmd = con.cmds[name]
  if cmd then
    local ok, err = pcall(cmd.fn, con.split(rest), rest, source)
    if not ok then con.print('Error: ' .. tostring(err)) end
    return
  end
  local var = con.vars[name]
  if var then
    if rest == '' then
      con.printf('"%s" = "%s" (default "%s")%s', var.name, var.value, var.default, var.help ~= '' and (' - ' .. var.help) or '')
    else
      if var.flags.readonly and source ~= 'server' then
        con.printf('%s is read-only', name)
        return
      end
      local args = con.split(rest)
      var:set(args[1] or rest)
    end
    return
  end
  if con.fallback and con.fallback(name, rest, stmt, source) then return end
  con.printf('Unknown command "%s"', name)
end

function con.complete(prefix)
  local out = {}
  for name in pairs(con.vars) do if name:sub(1, #prefix) == prefix then out[#out + 1] = name end end
  for name in pairs(con.cmds) do if name:sub(1, #prefix) == prefix then out[#out + 1] = name end end
  table.sort(out)
  return out
end

-- Lua REPL environment: globals plus helpers
local function pretty(v, depth)
  depth = depth or 0
  if type(v) == 'string' then return string.format('%q', v) end
  if type(v) ~= 'table' or depth > 1 then return tostring(v) end
  local parts, n = {}, 0
  for k, val in pairs(v) do
    n = n + 1
    if n > 24 then parts[#parts + 1] = '...' break end
    parts[#parts + 1] = tostring(k) .. ' = ' .. pretty(val, depth + 1)
  end
  return '{ ' .. table.concat(parts, ', ') .. ' }'
end
con.pretty = pretty

function con.runLua(code, env)
  local fn, err = loadstring('return ' .. code, '=console')
  if not fn then fn, err = loadstring(code, '=console') end
  if not fn then con.print(err) return end
  if env then setfenv(fn, env) end
  local res = { pcall(fn) }
  if not res[1] then con.print('Error: ' .. tostring(res[2])) return end
  if #res > 1 then
    local t = {}
    for i = 2, #res do t[#t + 1] = pretty(res[i]) end
    con.print(table.concat(t, '\t'))
  end
end

con.cmd('lua', function(args, rest) con.runLua(rest, con.luaenv) end, 'Run Lua code (also "= expr")')

con.cmd('help', function(args)
  if args[1] then
    local v = con.vars[args[1]] or con.cmds[args[1]]
    if v then con.printf('%s: %s', args[1], v.help) else con.print('No such command') end
    return
  end
  con.print('Commands: find <text>, cvarlist, cmdlist, lua <code>, = <expr>, echo, exec')
end, 'Show help')

con.cmd('find', function(args)
  local q = (args[1] or ''):lower()
  local rows = {}
  for name, v in pairs(con.vars) do
    if name:lower():find(q, 1, true) or v.help:lower():find(q, 1, true) then rows[#rows + 1] = string.format('%-22s = %-10s %s', name, v.value, v.help) end
  end
  for name, c in pairs(con.cmds) do
    if name:lower():find(q, 1, true) or c.help:lower():find(q, 1, true) then rows[#rows + 1] = string.format('%-22s   (cmd)      %s', name, c.help) end
  end
  table.sort(rows)
  for _, r in ipairs(rows) do con.print(r) end
end, 'Search convars and commands')

con.cmd('cvarlist', function()
  local names = {}
  for name in pairs(con.vars) do names[#names + 1] = name end
  table.sort(names)
  for _, name in ipairs(names) do local v = con.vars[name] con.printf('%-22s = %-10s %s', name, v.value, v.help) end
end, 'List convars')

con.cmd('cmdlist', function()
  local names = {}
  for name in pairs(con.cmds) do names[#names + 1] = name end
  table.sort(names)
  for _, name in ipairs(names) do con.printf('%-22s %s', name, con.cmds[name].help) end
end, 'List commands')

con.cmd('echo', function(args, rest) con.print(rest) end, 'Print text')

con.cmd('exec', function(args)
  local path = args[1]
  if not path then return con.print('exec <file>') end
  if not path:match('%.cfg$') then path = path .. '.cfg' end
  local data = lovr.filesystem.read('cfg/' .. path) or lovr.filesystem.read(path)
  if not data then return con.print('Could not read ' .. path) end
  for line in data:gmatch('[^\r\n]+') do con.exec(line) end
end, 'Execute a .cfg file')

-- Archived convars (client side config.cfg)
function con.save(path)
  local names = {}
  for name, v in pairs(con.vars) do
    if v.flags.archive and v.value ~= v.default then names[#names + 1] = name end
  end
  table.sort(names)
  local lines = { '// generated by mesta, archived convars' }
  for _, name in ipairs(names) do lines[#lines + 1] = string.format('%s "%s"', name, con.vars[name].value) end
  lovr.filesystem.write(path, table.concat(lines, '\n') .. '\n')
end

-- Like exec, but "name value" lines for convars also change the convar's default, so the value is
-- not written to config.cfg unless the player changes it (shipped defaults, e.g. cfg/client_defaults.cfg).
function con.loadDefaults(path)
  local data = lovr.filesystem.read(path)
  if not data then return false end
  for line in data:gmatch('[^\r\n]+') do
    local args = con.split(line)
    local v = args[1] and con.vars[args[1]]
    if v and args[2] ~= nil then
      v:set(args[2])
      v.default = v.value
    elseif args[1] and not line:match('^%s*//') then
      con.exec(line, 'config')
    end
  end
  return true
end

function con.load(path)
  local data = lovr.filesystem.read(path)
  if not data then return false end
  for line in data:gmatch('[^\r\n]+') do con.exec(line, 'config') end
  return true
end

return con
