-- Small JSON decoder/encoder (asset metadata, config). Strict enough for hand-written files:
-- objects, arrays, strings with escapes (incl. \uXXXX and surrogate pairs), numbers, true/false/null.
-- null decodes to json.null so keys are kept.
local json = { null = setmetatable({}, { __tostring = function() return 'null' end }) }

local function fail(str, i, msg)
  local line = 1
  for _ in str:sub(1, i):gmatch('\n') do line = line + 1 end
  error(string.format('json: %s at line %d (char %d)', msg, line, i), 0)
end

local function skip(str, i)
  return str:find('[^ \t\r\n]', i) or #str + 1
end

local function utf8char(c)
  if c < 0x80 then return string.char(c) end
  if c < 0x800 then return string.char(0xC0 + math.floor(c / 0x40), 0x80 + c % 0x40) end
  if c < 0x10000 then
    return string.char(0xE0 + math.floor(c / 0x1000), 0x80 + math.floor(c / 0x40) % 0x40, 0x80 + c % 0x40)
  end
  return string.char(0xF0 + math.floor(c / 0x40000), 0x80 + math.floor(c / 0x1000) % 0x40,
    0x80 + math.floor(c / 0x40) % 0x40, 0x80 + c % 0x40)
end

local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

local parse

local function parseString(str, i)
  local out, j = {}, i + 1
  while true do
    local c = str:sub(j, j)
    if c == '' then fail(str, i, 'unterminated string') end
    if c == '"' then return table.concat(out), j + 1 end
    if c == '\\' then
      local e = str:sub(j + 1, j + 1)
      if e == 'u' then
        local hex = str:sub(j + 2, j + 5)
        if not hex:match('^%x%x%x%x$') then fail(str, j, 'bad \\u escape') end
        local code = tonumber(hex, 16)
        j = j + 6
        if code >= 0xD800 and code <= 0xDBFF and str:sub(j, j + 1) == '\\u' then
          local lo = tonumber(str:sub(j + 2, j + 5), 16)
          if lo and lo >= 0xDC00 and lo <= 0xDFFF then
            code = 0x10000 + (code - 0xD800) * 0x400 + (lo - 0xDC00)
            j = j + 6
          end
        end
        out[#out + 1] = utf8char(code)
      elseif escapes[e] then
        out[#out + 1] = escapes[e]
        j = j + 2
      else
        fail(str, j, 'bad escape')
      end
    elseif c:byte() < 0x20 then
      fail(str, j, 'control character in string')
    else
      local k = str:find('["\\%z\1-\31]', j) or #str + 1
      out[#out + 1] = str:sub(j, k - 1)
      j = k
    end
  end
end

function parse(str, i)
  i = skip(str, i)
  local c = str:sub(i, i)
  if c == '{' then
    local obj = {}
    i = skip(str, i + 1)
    if str:sub(i, i) == '}' then return obj, i + 1 end
    while true do
      if str:sub(i, i) ~= '"' then fail(str, i, 'expected key') end
      local key
      key, i = parseString(str, i)
      i = skip(str, i)
      if str:sub(i, i) ~= ':' then fail(str, i, "expected ':'") end
      obj[key], i = parse(str, i + 1)
      i = skip(str, i)
      local d = str:sub(i, i)
      if d == '}' then return obj, i + 1 end
      if d ~= ',' then fail(str, i, "expected ',' or '}'") end
      i = skip(str, i + 1)
    end
  elseif c == '[' then
    local arr, n = {}, 0
    i = skip(str, i + 1)
    if str:sub(i, i) == ']' then return arr, i + 1 end
    while true do
      n = n + 1
      arr[n], i = parse(str, i)
      i = skip(str, i)
      local d = str:sub(i, i)
      if d == ']' then return arr, i + 1 end
      if d ~= ',' then fail(str, i, "expected ',' or ']'") end
      i = i + 1
    end
  elseif c == '"' then
    return parseString(str, i)
  elseif str:sub(i, i + 3) == 'true' then return true, i + 4
  elseif str:sub(i, i + 4) == 'false' then return false, i + 5
  elseif str:sub(i, i + 3) == 'null' then return json.null, i + 4
  else
    local num = str:match('^-?%d+%.?%d*[eE]?[-+]?%d*', i)
    if not num or num == '' or num == '-' then fail(str, i, 'unexpected ' .. (c == '' and 'end of input' or ("'" .. c .. "'"))) end
    local v = tonumber(num)
    if not v then fail(str, i, 'bad number') end
    return v, i + #num
  end
end

function json.decode(str)
  local v, i = parse(str, 1)
  i = skip(str, i)
  if i <= #str then fail(str, i, 'trailing data') end
  return v
end

local function encodeString(s)
  return '"' .. s:gsub('[%c"\\]', function(c)
    for k, v in pairs(escapes) do if v == c and k ~= '/' then return '\\' .. k end end
    return string.format('\\u%04x', c:byte())
  end) .. '"'
end

-- encode(value, indent?) ; tables with only 1..n keys become arrays, keys are sorted for stable output
function json.encode(v, indent, depth)
  depth = depth or 0
  local t = type(v)
  if v == json.null or v == nil then return 'null' end
  if t == 'boolean' then return tostring(v) end
  if t == 'number' then
    if v ~= v or v == math.huge or v == -math.huge then error('json: cannot encode ' .. tostring(v)) end
    return (math.floor(v) == v and math.abs(v) < 2 ^ 53) and string.format('%d', v) or string.format('%.17g', v)
  end
  if t == 'string' then return encodeString(v) end
  if t ~= 'table' then error('json: cannot encode ' .. t) end
  local nl = indent and ('\n' .. string.rep(indent, depth + 1)) or ''
  local close = indent and ('\n' .. string.rep(indent, depth)) or ''
  local sep = indent and ': ' or ':'
  local n = #v
  local count = 0
  for _ in pairs(v) do count = count + 1 end
  local parts = {}
  if count == n and n > 0 then
    for i = 1, n do parts[i] = nl .. json.encode(v[i], indent, depth + 1) end
    return '[' .. table.concat(parts, ',') .. close .. ']'
  end
  if count == 0 then return '{}' end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = tostring(k) end
  table.sort(keys)
  for i, k in ipairs(keys) do
    local val = v[k]
    if val == nil then val = v[tonumber(k)] end
    parts[i] = nl .. encodeString(k) .. sep .. json.encode(val, indent, depth + 1)
  end
  return '{' .. table.concat(parts, ',') .. close .. '}'
end

-- Copy of v that json.encode always accepts: functions, userdata, cdata, NaN/inf become strings,
-- cycles become "<cycle>", deeper than maxDepth becomes "<table>".
function json.safe(v, maxDepth, depth, seen)
  maxDepth, depth, seen = maxDepth or 8, depth or 0, seen or {}
  local t = type(v)
  if v == nil or v == json.null then return json.null end
  if t == 'boolean' or t == 'string' then return v end
  if t == 'number' then
    if v ~= v or v == math.huge or v == -math.huge then return tostring(v) end
    return v
  end
  if t ~= 'table' then return tostring(v) end
  if seen[v] then return '<cycle>' end
  if depth >= maxDepth then return '<table>' end
  seen[v] = true
  local out = {}
  local n = #v
  local count = 0
  for _ in pairs(v) do count = count + 1 end
  if count == n then
    for i = 1, n do out[i] = json.safe(v[i], maxDepth, depth + 1, seen) end
  else
    for k, val in pairs(v) do out[tostring(k)] = json.safe(val, maxDepth, depth + 1, seen) end
  end
  seen[v] = nil
  return out
end

return json
