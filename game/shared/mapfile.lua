-- Maps from a file (<name>.mmap): one large map as plain data, the same file the Godot version of mesta plays
-- (DEVELOPERS.md, "Maps from a file"). This module finds, opens and checks them; shared/bigmap.lua makes the
-- world out of one. No code can hide in such a file, but clients get them from servers: check() looks at everything
-- before anyone relies on it.
--
--   "MMAP", u32 version, u32 packed size of the head, u32 its size, the head (JSON, zstd), then the blocks (zstd).
--   The head names a block as { where, packed size, size }, `where` counted from the end of the head.
local ffi = require 'ffi'
local json = require 'lib.json'

local mapfile = {}

mapfile.VERSION = 1
mapfile.MAX_BLOCK = 512 * 1024 * 1024 -- bytes a block may unpack to
mapfile.MAX_FILE = 1024 * 1024 * 1024

---------------------------------------------------------------------------
-- zstd: LOVR has none, the system's library does it
---------------------------------------------------------------------------
pcall(ffi.cdef, [[
  size_t ZSTD_decompress(void* to, size_t room, const void* from, size_t size);
  size_t ZSTD_compress(void* to, size_t room, const void* from, size_t size, int level);
  size_t ZSTD_compressBound(size_t size);
  unsigned ZSTD_isError(size_t code);
]])
local zstdLib
local function zstd()
  if zstdLib == nil then
    zstdLib = false
    for _, name in ipairs({ 'libzstd.so.1', 'zstd', 'libzstd', 'libzstd.1.dylib' }) do
      local ok, lib = pcall(ffi.load, name)
      if ok and pcall(function() return lib.ZSTD_decompress end) then zstdLib = lib break end
    end
  end
  return zstdLib
end
mapfile.zstd = zstd
mapfile.NO_ZSTD = 'maps from a file need the zstd library (Debian: apt install libzstd1)'

-- what `size` bytes are packed into (tests write small maps with it)
function mapfile.pack(data, size)
  local lib = assert(zstd(), mapfile.NO_ZSTD)
  size = size or #data
  local room = tonumber(lib.ZSTD_compressBound(size))
  local out = ffi.new('uint8_t[?]', room)
  local n = lib.ZSTD_compress(out, room, data, size, 3)
  assert(lib.ZSTD_isError(n) == 0, 'zstd')
  return ffi.string(out, tonumber(n))
end

---------------------------------------------------------------------------
-- where they are
---------------------------------------------------------------------------
function mapfile.nameOk(name) return type(name) == 'string' and #name <= 40 and name:match('^[a-z0-9_]+$') ~= nil end

mapfile.DOWNLOADS = 'download/maps' -- in the save folder

-- absolute folders: maps/ beside game/ (or beside the packed game), maps/ in the save folder, downloaded ones
function mapfile.folders()
  local out = {}
  local source = lovr.filesystem.getSource()
  if source then
    source = source:gsub('[/\\]+$', '')
    out[1] = (source:match('^(.*)[/\\][^/\\]*$') or '.') .. '/maps/'
  end
  local save = lovr.filesystem.getSaveDirectory()
  if save and save ~= '' then
    out[#out + 1] = save .. '/maps/'
    out[#out + 1] = save .. '/' .. mapfile.DOWNLOADS .. '/'
  end
  return out
end

local function exists(path)
  local f = io.open(path, 'rb')
  if f then f:close() end
  return f ~= nil
end

-- every file of that name, best first
function mapfile.findAll(name)
  local out = {}
  if mapfile.nameOk(name) then
    for _, dir in ipairs(mapfile.folders()) do
      if exists(dir .. name .. '.mmap') then out[#out + 1] = dir .. name .. '.mmap' end
    end
  end
  return out
end
function mapfile.find(name) return mapfile.findAll(name)[1] end

---------------------------------------------------------------------------
-- SHA-256 of a file: like lib/sha256.lua, but for many megabytes
---------------------------------------------------------------------------
local band, bxor, bnot, ror, rshift, bswap, tobit = bit.band, bit.bxor, bit.bnot, bit.ror, bit.rshift, bit.bswap, bit.tobit
local K = ffi.new('int32_t[64]')
do -- the first 32 bits of the fractional parts of the cube roots of the first 64 primes
  local n, p = 0, 2
  while n < 64 do
    local prime = true
    for d = 2, math.floor(math.sqrt(p)) do if p % d == 0 then prime = false break end end
    if prime then
      local c = p ^ (1 / 3)
      c = c - (c * c * c - p) / (3 * c * c)
      K[n] = tobit(math.floor((c % 1) * 2 ^ 32))
      n = n + 1
    end
    p = p + 1
  end
end

local function shaBlocks(h, words, blocks)
  local w = ffi.new('int32_t[64]')
  for n = 0, blocks - 1 do
    for i = 0, 15 do w[i] = bswap(words[n * 16 + i]) end
    for i = 16, 63 do
      local x, y = w[i - 15], w[i - 2]
      w[i] = tobit(w[i - 16] + bxor(ror(x, 7), ror(x, 18), rshift(x, 3)) + w[i - 7] + bxor(ror(y, 17), ror(y, 19), rshift(y, 10)))
    end
    local a, b, c, d, e, f, g, k = h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7]
    for i = 0, 63 do
      local t1 = tobit(k + bxor(ror(e, 6), ror(e, 11), ror(e, 25)) + bxor(band(e, f), band(bnot(e), g)) + K[i] + w[i])
      local t2 = tobit(bxor(ror(a, 2), ror(a, 13), ror(a, 22)) + bxor(band(a, b), band(a, c), band(b, c)))
      k, g, f, e, d, c, b, a = g, f, e, tobit(d + t1), c, b, a, tobit(t1 + t2)
    end
    h[0], h[1], h[2], h[3] = tobit(h[0] + a), tobit(h[1] + b), tobit(h[2] + c), tobit(h[3] + d)
    h[4], h[5], h[6], h[7] = tobit(h[4] + e), tobit(h[5] + f), tobit(h[6] + g), tobit(h[7] + k)
  end
end

-- hex digits and the file's size, or nil
function mapfile.sha256(path)
  local f = io.open(path, 'rb')
  if not f then return nil end
  local h = ffi.new('int32_t[8]', tobit(0x6a09e667), tobit(0xbb67ae85), tobit(0x3c6ef372), tobit(0xa54ff53a), tobit(0x510e527f),
    tobit(0x9b05688c), tobit(0x1f83d9ab), tobit(0x5be0cd19))
  local size = 0
  while true do
    local s = f:read(1024 * 1024)
    local n = s and #s or 0
    size = size + n
    if n < 1024 * 1024 then
      local bits = size * 8
      s = (s or '') .. '\128' .. ('\0'):rep((55 - size) % 64)
      local tail = ffi.new('uint8_t[8]')
      for i = 7, 0, -1 do tail[i] = bits % 256 bits = math.floor(bits / 256) end
      s = s .. ffi.string(tail, 8)
      shaBlocks(h, ffi.cast('const int32_t*', s), #s / 64)
      break
    end
    shaBlocks(h, ffi.cast('const int32_t*', s), n / 64)
  end
  f:close()
  local out = {}
  for i = 0, 7 do out[i + 1] = bit.tohex(h[i]) end
  return table.concat(out), size
end

---------------------------------------------------------------------------
-- reading
---------------------------------------------------------------------------
local Map = {}
Map.__index = Map

local function num(v) return type(v) == 'number' and v == v and v > -1e15 and v < 1e15 end
local function nums(a, n)
  if type(a) ~= 'table' or (n and #a ~= n) then return false end
  for i = 1, #a do if not num(a[i]) then return false end end
  return true
end
local function whole(v) return num(v) and v >= 0 and v % 1 == 0 end

local function unpackTo(packed, size)
  local lib = zstd()
  if not lib then return nil, mapfile.NO_ZSTD end
  local out = ffi.new('uint8_t[?]', size)
  local n = lib.ZSTD_decompress(out, size, packed, #packed)
  if lib.ZSTD_isError(n) ~= 0 or tonumber(n) ~= size then return nil, 'a damaged block' end
  return out
end

-- a Map, or nil and why not
function mapfile.open(path)
  local f, err = io.open(path, 'rb')
  if not f then return nil, err end
  local function no(why) f:close() return nil, why end
  local length = f:seek('end')
  f:seek('set', 0)
  local start = f:read(16)
  if not start or #start < 16 or start:sub(1, 4) ~= 'MMAP' then return no('not a map file') end
  local n = ffi.new('uint32_t[3]')
  ffi.copy(n, start:sub(5), 12)
  local version, packed, size = tonumber(n[0]), tonumber(n[1]), tonumber(n[2])
  if version ~= mapfile.VERSION then return no(string.format('it has format %d, this game reads %d', version, mapfile.VERSION)) end
  if packed == 0 or size == 0 or 16 + packed > length or size > 64 * 1024 * 1024 then return no('a damaged head') end
  local bytes, why = unpackTo(f:read(packed) or '', size)
  if not bytes then return no(why) end
  local ok, head = pcall(json.decode, ffi.string(bytes, size))
  if not ok or type(head) ~= 'table' then return no('a damaged head') end
  return setmetatable({ path = path, head = head, file = f, base = 16 + packed, length = length }, Map)
end

function Map:close()
  if self.file then self.file:close() self.file = nil end
end

-- the block as an array of `ctype` (counted from 0) and how many there are; nil and why
function Map:block(ref, ctype)
  if not nums(ref, 3) or not whole(ref[1]) or not whole(ref[2]) or not whole(ref[3]) then return nil, 'no block' end
  local at, packed, size = ref[1], ref[2], ref[3]
  if size == 0 or size > mapfile.MAX_BLOCK or self.base + at + packed > self.length then return nil, 'a block outside the file' end
  self.file:seek('set', self.base + at)
  local bytes, why = unpackTo(self.file:read(packed) or '', size)
  if not bytes then return nil, why end
  if not ctype then return bytes, size end
  local unit = ffi.sizeof(ctype)
  if size % unit ~= 0 then return nil, 'a block of a wrong size' end
  -- a copy into an array of that type: the cast alone would not keep the memory
  local out = ffi.new(ctype .. '[?]', size / unit)
  ffi.copy(out, bytes, size)
  return out, size / unit
end

---------------------------------------------------------------------------
-- a box, or the part of it behind some planes (x, y, z, distance)
---------------------------------------------------------------------------
local Volume = {}
Volume.__index = Volume
function mapfile.volume(d)
  local b = d.box
  return setmetatable({ x = b[1], y = b[2], z = b[3], X = b[1] + b[4], Y = b[2] + b[5], Z = b[3] + b[6], planes = d.planes or {} }, Volume)
end
function Volume:has(x, y, z, slack)
  slack = slack or 0
  if x < self.x - slack or y < self.y - slack or z < self.z - slack or x > self.X + slack or y > self.Y + slack or z > self.Z + slack then
    return false
  end
  local p = self.planes
  for i = 1, #p - 3, 4 do
    if x * p[i] + y * p[i + 1] + z * p[i + 2] > p[i + 3] + slack then return false end
  end
  return true
end

---------------------------------------------------------------------------
-- is it whole?
---------------------------------------------------------------------------
mapfile.KINDS = { 'face', 'corner', 'glass', 'water' }

local function volumeOk(d)
  return type(d) == 'table' and nums(d.box, 6) and (d.planes == nil or (nums(d.planes) and #d.planes % 4 == 0))
end
local function volumesOk(list)
  if type(list) ~= 'table' then return false end
  for _, v in ipairs(list) do if not volumeOk(v) then return false end end
  return true
end

local function finite(p, n)
  for i = 0, n - 1 do
    local v = p[i]
    if not (v > -1e5 and v < 1e5) then return false end
  end
  return true
end

-- are these nine numbers (from p[o] on) a rotation?
local function rotationOk(p, o)
  local a, b, c, d, e, f, g, h, i = p[o], p[o + 1], p[o + 2], p[o + 3], p[o + 4], p[o + 5], p[o + 6], p[o + 7], p[o + 8]
  local function near(v, to) return math.abs(v - to) < 0.02 end
  return near(a * a + b * b + c * c, 1) and near(d * d + e * e + f * f, 1) and near(a * d + b * e + c * f, 0)
    and near(b * f - c * e, g) and near(c * d - a * f, h) and near(a * e - b * d, i)
end

-- one surface as drawing uses it: positions (f32x3), normals (u16x2), attributes, indices (u16, or u32)
function Map:surface(d, kind)
  if type(d) ~= 'table' or not whole(d.vertices) or not whole(d.indices) or not nums(d.box, 6) then return nil end
  local n, m = d.vertices, d.indices
  if n < 3 or m < 3 or m % 3 ~= 0 then return nil end
  local v, vs = self:block(d.v)
  local a, as = self:block(d.a)
  local i, is = self:block(d.i, n <= 65535 and 'uint16_t' or 'uint32_t')
  if not v or not a or not i or vs ~= n * 16 or as ~= n * (kind == 'face' and 12 or 8) or is ~= m then return nil end
  return v, a, i
end

function Map:surfaceOk(d, kind)
  local v, _, i = self:surface(d, kind)
  if not v or not finite(ffi.cast('const float*', v), d.vertices * 3) then return false end
  for k = 0, d.indices - 1 do if i[k] >= d.vertices then return false end end
  return true
end

-- nil when all is well, else what is wrong with it. `solidOnly`: what a server needs
function Map:check(solidOnly)
  local h = self.head
  for _, k in ipairs({ 'shapes', 'bodies', 'sheet', 'views' }) do if type(h[k]) ~= 'table' then return 'no ' .. k end end
  for _, k in ipairs({ 'ground', 'movers', 'water', 'ladders', 'zones', 'teleports', 'spawns', 'pieces' }) do
    if type(h[k]) ~= 'table' then return 'no ' .. k end
  end
  if #h.spawns == 0 then return 'no place to start' end
  for _, s in ipairs(h.spawns) do if not nums(s, 12) then return 'no place to start' end end
  if not num(h.light) or not num(h.bottom or 0) then return 'the light or the bottom is no number' end
  -- solid
  local shapes = 0
  if h.shapes.counts then
    local counts, n = self:block(h.shapes.counts, 'int32_t')
    local points, m = self:block(h.shapes.points, 'double')
    if not counts or not points then return 'its solid pieces' end
    local sum = 0
    for i = 0, n - 1 do
      if counts[i] < 4 or counts[i] > 256 then return 'a solid piece with ' .. counts[i] .. ' corners' end
      sum = sum + counts[i]
    end
    if sum * 3 ~= m or not finite(points, m) then return 'the corners of its solid pieces' end
    shapes = n
  end
  local b = h.bodies
  if not nums(b.counts) or type(b.clip) ~= 'table' or #b.clip ~= #b.counts then return 'its bodies' end
  local uses = 0
  for _, c in ipairs(b.counts) do
    if not whole(c) then return 'its bodies' end
    uses = uses + c
  end
  if uses > 0 then
    local use, n = self:block(b.use, 'double')
    if not use or n ~= uses * 13 or not finite(use, n) then return 'its bodies do not add up' end
    for i = 0, uses - 1 do
      local s = use[i * 13]
      if s < 0 or s >= shapes or s % 1 ~= 0 then return 'a body of an unknown shape' end
      if not rotationOk(use, i * 13 + 1) then return 'a body that is bent' end
    end
  end
  for _, g in ipairs(h.ground) do
    local p, n = self:block(g, 'double')
    if not p or n % 9 ~= 0 or not finite(p, n) then return 'the ground' end
  end
  if uses == 0 and #h.ground == 0 then return 'nothing to stand on' end
  -- things
  if #h.movers > 1000 then return 'too many doors' end
  for _, m in ipairs(h.movers) do
    if type(m) ~= 'table' or not nums(m.x, 12) or type(m.class) ~= 'string' or type(m.name) ~= 'string' or not num(m.seconds)
      or type(m.hulls) ~= 'table' or not rotationOk(m.x, 1) then return 'a door' end
    -- what only shared/bigmap.lua gives its lifts' doors
    if m.box ~= nil or m.class == 'lift_door' or (m.swing ~= nil and type(m.swing) ~= 'boolean') then return 'a door' end
    if not nums(m.move, 3) then
      if not nums(m.axis, 3) or not num(m.degrees) or m.axis[1] ^ 2 + m.axis[2] ^ 2 + m.axis[3] ^ 2 < 1e-6 then return 'a door that goes nowhere' end
    end
    for _, r in ipairs(m.hulls) do
      local p, n = self:block(r, 'double')
      if not p or n % 3 ~= 0 or n < 12 or not finite(p, n) then return "a door's shape" end
    end
    if not solidOnly then
      for _, k in ipairs({ 'corner', 'glass' }) do if m[k] and not self:surfaceOk(m[k], k) then return 'how a door looks' end end
    end
  end
  if not volumesOk(h.water) then return 'its water' end
  for _, l in ipairs(h.ladders) do if not nums(l, 6) then return 'its ladders' end end
  for _, z in ipairs(h.zones) do
    if type(z) ~= 'table' or type(z.name) ~= 'string' or not volumesOk(z.parts) then return 'a zone' end
  end
  for _, t in ipairs(h.teleports) do
    if type(t) ~= 'table' or not nums(t.to, 12) or not volumesOk(t.parts) then return 'a teleport' end
  end
  if h.lifts ~= nil and type(h.lifts) ~= 'table' then return 'its lifts' end
  for _, l in ipairs(h.lifts or {}) do
    if type(l) ~= 'table' or type(l.place) ~= 'string' or type(l.name) ~= 'string' or not nums(l.at, 3) or not nums(l.size, 3) then return 'a lift' end
  end
  if solidOnly then return nil end
  -- what is seen
  if #h.pieces > 65536 then return 'too many pieces' end
  for _, p in ipairs(h.pieces) do
    if type(p) ~= 'table' then return 'a piece' end
    for _, k in ipairs(mapfile.KINDS) do if p[k] and not self:surfaceOk(p[k], k) then return 'a piece' end end
  end
  local s = h.sheet
  if not whole(s.w) or not whole(s.h) or s.w < 1 or s.h < 1 or s.w > 16384 or s.h > 16384 then return 'the sheet of light' end
  local _, n = self:block(s.data)
  if n ~= s.w * s.h * 4 then return 'the sheet of light' end
  local v = h.views
  if not nums(v.at, 3) or not nums(v.size, 3) or not num(v.cell) or v.cell <= 0 or not whole(v.bytes) or v.bytes < 1
    or v.bytes * 8 < #h.pieces then return 'its views' end
  for i = 1, 3 do if not whole(v.size[i]) or v.size[i] < 1 then return 'its views' end end
  local cells = v.size[1] * v.size[2] * v.size[3]
  if cells > 2 ^ 26 then return 'its views' end
  local which, nw = self:block(v.which, 'int32_t')
  local sets, ns = self:block(v.sets)
  local air, na = self:block(v.air)
  if not which or not sets or not air or nw ~= cells or na ~= cells * 32 or ns % v.bytes ~= 0 then return 'its views' end
  for i = 0, nw - 1 do if which[i] < 0 or which[i] > ns / v.bytes then return 'its views' end end
  if h.lamps then
    local l, nl = self:block(h.lamps, 'float')
    if not l or nl % 11 ~= 0 or not finite(l, nl) then return 'its lamps' end
  end
  if h.sun and not nums(h.sun, 3) then return 'its sun' end
  if h.shine ~= nil and type(h.shine) ~= 'table' then return 'how it shines' end
  for _, q in ipairs(h.shine or {}) do if not nums(q, 4) then return 'how it shines' end end
  return nil
end

return mapfile
