-- Logging: GMod-style console output plus leveled, named loggers. Everything ends up in the
-- console (colored there) and in logs/<role>.console.log (plain, timestamped).
--
--   Msg('text')                       no newline (output is buffered until a newline, like GMod)
--   MsgN('a', 'b')                    adds a newline
--   MsgC(Color(255, 80, 80), 'red ', {0.5, 1, 0.5}, 'green\n')   colors: 0-255 or 0-1 tables
--   ErrorNoHalt('something broke')    red, never throws
--   local log = require('lib.log').new('net')
--   log.debug('got %d bytes', n)      shown when developer >= 1 or log_level debug
--   log.info(...) log.warn(...) log.error(...)
local con = require 'shared.convar'

local log = {}

log.LEVELS = { debug = 1, info = 2, warn = 3, error = 4 }
log.COLORS = {
  debug = { 0.6, 0.6, 0.65 },
  info = { 0.85, 0.85, 0.85 },
  warn = { 1, 0.8, 0.3 },
  error = { 1, 0.45, 0.4 },
}

local levelVar = con.var({ name = 'log_level', default = 'info', flags = { archive = true },
  help = 'Lowest log level shown: debug, info, warn, error' })
local developer = con.var({ name = 'developer', default = 0, min = 0, max = 2,
  help = '1 = show debug log messages (like Source developer 1)' })
local channelsVar = con.var({ name = 'log_channels', default = '*', flags = { archive = true },
  help = 'Comma separated logger names to show, * = all (warnings and errors always show)' })

local function normColor(c)
  local r, g, b = c[1] or c.r or 1, c[2] or c.g or 1, c[3] or c.b or 1
  if r > 1 or g > 1 or b > 1 then r, g, b = r / 255, g / 255, b / 255 end
  return { r, g, b }
end

-- pending (not yet newline-terminated) segments
local pending = {}

local function flushLine()
  local segs = pending
  pending = {}
  con.printSegments(segs)
end

-- write text in color (nil = default); splits on newlines
local function write(text, color)
  local start = 1
  while true do
    local nl = text:find('\n', start, true)
    local piece = text:sub(start, (nl or 0) - 1)
    if not nl then piece = text:sub(start) end
    if piece ~= '' then pending[#pending + 1] = { piece, color } end
    if not nl then break end
    flushLine()
    start = nl + 1
  end
end

function log.Msg(...)
  for i = 1, select('#', ...) do write(tostring((select(i, ...))), nil) end
end

function log.MsgN(...)
  log.Msg(...)
  write('\n')
end

function log.MsgC(...)
  local color
  for i = 1, select('#', ...) do
    local v = select(i, ...)
    if type(v) == 'table' then color = normColor(v)
    else write(tostring(v), color) end
  end
end

function log.ErrorNoHalt(...)
  local parts = {}
  for i = 1, select('#', ...) do parts[i] = tostring((select(i, ...))) end
  local text = table.concat(parts)
  log.MsgC(log.COLORS.error, text:sub(-1) == '\n' and text or (text .. '\n'))
end

-- flush a partial line (e.g. before quitting)
function log.flush()
  if #pending > 0 then flushLine() end
end

function log.enabled(channel, level)
  local min = log.LEVELS[levelVar.value] or 2
  if developer:int() >= 1 then min = 1 end
  if log.LEVELS[level] < min then return false end
  if log.LEVELS[level] >= log.LEVELS.warn then return true end
  local ch = channelsVar.value
  if ch == '*' or ch == '' then return true end
  for name in ch:gmatch('[^,%s]+') do if name == channel then return true end end
  return false
end

-- a partial Msg() line is flushed before any other console line, and once per frame/tick
do
  local conPrint = con.print
  con.print = function(...)
    if #pending > 0 then flushLine() end
    return conPrint(...)
  end
  if hook then
    hook.Add('Think', 'log_flush', log.flush)
    hook.Add('Tick', 'log_flush', log.flush)
  end
end

-- named logger
function log.new(channel)
  local l = { channel = channel }
  for level in pairs(log.LEVELS) do
    l[level] = function(fmt, ...)
      if not log.enabled(channel, level) then return end
      local ok, text = pcall(string.format, tostring(fmt), ...)
      if not ok then text = tostring(fmt) end
      log.flush()
      local tag = level == 'info' and '' or (level:upper() .. ' ')
      log.MsgC(log.COLORS[level], string.format('[%s] %s%s\n', channel, tag, text))
    end
  end
  return l
end

-- GMod globals
Msg, MsgN, MsgC, ErrorNoHalt = log.Msg, log.MsgN, log.MsgC, log.ErrorNoHalt
log.ColorMeta = { __tostring = function(c) return string.format('%d %d %d %d', c.r, c.g, c.b, c.a) end }
function Color(r, g, b, a)
  return setmetatable({ r = r, g = g, b = b, a = a or 255, r, g, b, a or 255 }, log.ColorMeta)
end
IsColor = function(v) return getmetatable(v) == log.ColorMeta end

return log
