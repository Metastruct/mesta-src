-- Drop-down developer console with history, tab completion and a Lua REPL ("lua <code>" or "= expr").
local con = require 'shared.convar'
local ui = require 'client.ui'

local console = {
  open = false,
  lines = {},
  maxLines = 600,
  input = '',
  cursor = 0,
  history = {},
  historyIndex = 0,
  scroll = 0,
  completions = nil,
}

function console.add(line, segments)
  local t = console.lines
  t[#t + 1] = line
  console.segments = console.segments or {}
  console.segments[#t] = segments or false
  if #t > console.maxLines then
    table.remove(t, 1)
    table.remove(console.segments, 1)
  end
end

local origPrint = con.rawprint or print
con.printer = function(line, segments)
  console.add(line, segments)
  origPrint(line)
end

function console.toggle(state)
  if state == nil then state = not console.open end
  console.open = state
  console.scroll = 0
  console.completions = nil
end

local function insert(text)
  local s = console.input
  console.input = s:sub(1, console.cursor) .. text .. s:sub(console.cursor + 1)
  console.cursor = console.cursor + #text
  console.completions = nil
end

function console.textinput(text)
  if text == '`' or text == '~' or text == '§' or text == '½' then return end
  insert(text)
end

local function submit()
  local line = console.input
  console.input, console.cursor = '', 0
  console.completions = nil
  if line:match('^%s*$') then return end
  console.add('] ' .. line)
  if console.history[#console.history] ~= line then console.history[#console.history + 1] = line end
  console.historyIndex = #console.history + 1
  console.scroll = 0
  con.exec(line)
end

local function complete()
  local word = console.input:match('^(%S*)$')
  if not word then return end
  local list = con.complete(word)
  if #list == 1 then
    console.input = list[1] .. ' '
    console.cursor = #console.input
  elseif #list > 1 then
    -- common prefix
    local prefix = list[1]
    for _, s in ipairs(list) do
      while s:sub(1, #prefix) ~= prefix do prefix = prefix:sub(1, -2) end
    end
    console.input = prefix
    console.cursor = #prefix
    console.completions = list
  end
end

function console.keypressed(key)
  local ctrl = lovr.system.isKeyDown('lctrl', 'rctrl')
  if key == 'return' or key == 'kpenter' then submit()
  elseif key == 'backspace' then
    if console.cursor > 0 then
      local s = console.input
      console.input = s:sub(1, console.cursor - 1) .. s:sub(console.cursor + 1)
      console.cursor = console.cursor - 1
    end
    console.completions = nil
  elseif key == 'delete' then
    local s = console.input
    console.input = s:sub(1, console.cursor) .. s:sub(console.cursor + 2)
  elseif key == 'left' then console.cursor = math.max(0, console.cursor - 1)
  elseif key == 'right' then console.cursor = math.min(#console.input, console.cursor + 1)
  elseif key == 'home' then console.cursor = 0
  elseif key == 'end' then console.cursor = #console.input
  elseif key == 'up' then
    console.historyIndex = math.max(1, console.historyIndex - 1)
    console.input = console.history[console.historyIndex] or console.input
    console.cursor = #console.input
  elseif key == 'down' then
    console.historyIndex = math.min(#console.history + 1, console.historyIndex + 1)
    console.input = console.history[console.historyIndex] or ''
    console.cursor = #console.input
  elseif key == 'tab' then complete()
  elseif key == 'pageup' then console.scroll = console.scroll + 10
  elseif key == 'pagedown' then console.scroll = math.max(0, console.scroll - 10)
  elseif key == 'v' and ctrl then insert((lovr.system.getClipboardText() or ''):gsub('[\r\n]+', ' '))
  elseif key == 'l' and ctrl then console.lines = {}
  elseif key == 'escape' then console.toggle(false)
  end
end

function console.wheelmoved(dx, dy)
  console.scroll = math.max(0, console.scroll + dy * 3)
end

function console.draw(pass, w, h)
  if not console.open then return end
  local ch = math.floor(h * 0.55)
  ui.rect(pass, 0, 0, w, ch, 0.02, 0.03, 0.06, 0.88)
  ui.rect(pass, 0, ch - 2, w, 2, 0.9, 0.5, 0.2, 1)
  local size = 17
  local lh = size + 3
  local y = ch - 34
  -- input line
  ui.text(pass, '] ' .. console.input, 10, y, size, 1, 1, 1, 1, 'left', 'top', true)
  local caretX = 10 + ui.textWidth('] ' .. console.input:sub(1, console.cursor), size, true)
  if math.floor(lovr.timer.getTime() * 2) % 2 == 0 then ui.rect(pass, caretX, y, 2, size, 1, 1, 1, 1) end
  y = y - lh - 6
  if console.completions then
    local s = table.concat(console.completions, '  ')
    ui.text(pass, s, 10, y, size, 0.6, 0.8, 1, 1, 'left', 'top', true)
    y = y - lh
  end
  local first = #console.lines - console.scroll
  for i = first, 1, -1 do
    if y < 4 then break end
    local line = console.lines[i]
    local segs = console.segments and console.segments[i]
    local r, g, b = 0.85, 0.85, 0.85
    if line:sub(1, 2) == '] ' then r, g, b = 0.6, 0.85, 1
    elseif line:find('^Error') or line:find('error') then r, g, b = 1, 0.5, 0.45 end
    if segs then
      -- MsgC colored line
      local x = 10
      for _, s in ipairs(segs) do
        local c = s[2]
        ui.text(pass, s[1], x, y, size, c and c[1] or r, c and c[2] or g, c and c[3] or b, 1, 'left', 'top', true)
        x = x + ui.textWidth(s[1], size, true)
      end
    else
      ui.text(pass, line, 10, y, size, r, g, b, 1, 'left', 'top', true)
    end
    y = y - lh
  end
  if console.scroll > 0 then ui.text(pass, '^ ^ ^ scrolled ^ ^ ^', w - 10, ch - 34, 14, 1, 0.8, 0.3, 1, 'right', 'top') end
end

return console
