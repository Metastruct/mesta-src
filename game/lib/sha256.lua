-- SHA-256, HMAC-SHA256 and base64url in plain Lua: no FFI, no libcrypto, same everywhere.
-- The photo upload tokens (addons/photos) need them; tests/run.lua checks the vectors.
local bit = bit or require('bit')

local sha256 = {}

local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local function rotr(x, n) return bit.bor(bit.rshift(x, n), bit.lshift(x, 32 - n)) end

-- 32 bytes (string) of SHA-256 over data
function sha256.raw(data)
  data = data or ''
  local h1, h2, h3, h4, h5, h6, h7, h8 =
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19

  -- pad: 0x80, zeros, then the message length in bits as two big-endian 32-bit words
  local msg = {}
  for i = 1, #data do msg[i] = data:byte(i) end
  msg[#msg + 1] = 0x80
  while #msg % 64 ~= 56 do msg[#msg + 1] = 0 end
  local bits = #data * 8
  local hi = math.floor(bits / 2 ^ 32)
  local lo = bits - hi * 2 ^ 32
  for _, v in ipairs({ hi, lo }) do
    for shift = 24, 0, -8 do msg[#msg + 1] = math.floor(v / 2 ^ shift) % 256 end
  end

  local w = {}
  for base = 0, #msg - 1, 64 do
    for i = 0, 15 do
      local o = base + i * 4
      w[i + 1] = msg[o + 1] * 2 ^ 24 + msg[o + 2] * 2 ^ 16 + msg[o + 3] * 2 ^ 8 + msg[o + 4]
    end
    -- w is 1-indexed here: w[j] holds the word at 0-based position j-1.
    -- FIPS: word[i] = word[i-16] + s0 + word[i-7] + s1, s0 = s(word[i-15]), s1 = s(word[i-2])
    for i = 16, 63 do
      local x, y = w[i - 14], w[i - 1]
      local s0 = bit.bxor(rotr(x, 7), rotr(x, 18), bit.rshift(x, 3))
      local s1 = bit.bxor(rotr(y, 17), rotr(y, 19), bit.rshift(y, 10))
      w[i + 1] = bit.tobit(w[i - 15] + s0 + w[i - 6] + s1)
    end
    local a, b, c, d, e, f, g, hh = h1, h2, h3, h4, h5, h6, h7, h8
    for i = 0, 63 do
      local s1 = bit.bxor(rotr(e, 6), rotr(e, 11), rotr(e, 25))
      local ch = bit.bor(bit.band(e, f), bit.band(bit.bnot(e), g))
      local t1 = bit.tobit(hh + s1 + ch + K[i + 1] + w[i + 1])
      local s0 = bit.bxor(rotr(a, 2), rotr(a, 13), rotr(a, 22))
      local maj = bit.bor(bit.bor(bit.band(a, b), bit.band(a, c)), bit.band(b, c))
      local t2 = bit.tobit(s0 + maj)
      -- the classic shift, one statement per var: each reads its source before that source is overwritten
      hh = g
      g = f
      f = e
      e = bit.tobit(d + t1)
      d = c
      c = b
      b = a
      a = bit.tobit(t1 + t2)
    end
    h1 = bit.tobit(h1 + a) h2 = bit.tobit(h2 + b) h3 = bit.tobit(h3 + c) h4 = bit.tobit(h4 + d)
    h5 = bit.tobit(h5 + e) h6 = bit.tobit(h6 + f) h7 = bit.tobit(h7 + g) h8 = bit.tobit(h8 + hh)
  end

  local out = {}
  for _, v in ipairs({ h1, h2, h3, h4, h5, h6, h7, h8 }) do
    local u = bit.tobit(v)
    if u < 0 then u = u + 2 ^ 32 end
    for shift = 24, 0, -8 do out[#out + 1] = string.char(math.floor(u / 2 ^ shift) % 256) end
  end
  return table.concat(out)
end

function sha256.hex(data)
  return (sha256.raw(data):gsub('.', function(c) return string.format('%02x', c:byte()) end))
end

-- HMAC-SHA256 (RFC 2104), 32 raw bytes / hex
function sha256.hmacRaw(key, data)
  key = key or ''
  if #key > 64 then key = sha256.raw(key) end
  key = key .. string.rep('\0', 64 - #key)
  local ipad, opad = {}, {}
  for i = 1, 64 do
    local k = key:byte(i)
    ipad[i] = string.char(bit.bxor(k, 0x36))
    opad[i] = string.char(bit.bxor(k, 0x5c))
  end
  local inner = sha256.raw(table.concat(ipad, '') .. (data or ''))
  return sha256.raw(table.concat(opad, '') .. inner)
end

function sha256.hmacHex(key, data)
  return (sha256.hmacRaw(key, data):gsub('.', function(c) return string.format('%02x', c:byte()) end))
end

-- base64url (RFC 4648 §5), no padding
local B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_'
local REV = {}
for i = 1, #B64 do REV[B64:sub(i, i)] = i - 1 end

function sha256.b64url(data)
  data = data or ''
  local out = {}
  for i = 1, #data, 3 do
    local a, b, c = data:byte(i, i + 2)
    local n = a * 2 ^ 16 + (b or 0) * 2 ^ 8 + (c or 0)
    local nbits = #data - i + 1
    local e1 = math.floor(n / 2 ^ 18) % 64
    local e2 = math.floor(n / 2 ^ 12) % 64
    local e3 = math.floor(n / 2 ^ 6) % 64
    local e4 = n % 64
    out[#out + 1] = B64:sub(e1 + 1, e1 + 1) .. B64:sub(e2 + 1, e2 + 1)
    if nbits > 1 then out[#out + 1] = B64:sub(e3 + 1, e3 + 1) end
    if nbits > 2 then out[#out + 1] = B64:sub(e4 + 1, e4 + 1) end
  end
  return table.concat(out)
end

function sha256.unb64url(s)
  s = s or ''
  local out = {}
  local acc, nbits = 0, 0
  for i = 1, #s do
    local v = REV[s:sub(i, i)]
    if not v then return nil end
    acc = acc * 64 + v
    nbits = nbits + 6
    if nbits >= 8 then
      nbits = nbits - 8
      out[#out + 1] = string.char(math.floor(acc / 2 ^ nbits) % 256)
      acc = acc % 2 ^ nbits
    end
  end
  return table.concat(out)
end

return sha256