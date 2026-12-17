-- Little-endian binary writer/reader on top of LuaJIT FFI.
-- Used for every network message (client and server run the same LuaJIT).
local ffi = require 'ffi'

local buf = {}

local scratch = ffi.new('union { uint8_t b[8]; float f; double d; int16_t i16; uint16_t u16; int32_t i32; uint32_t u32; int8_t i8; }')

---------------------------------------------------------------------------
-- Writer
---------------------------------------------------------------------------
local Writer = {}
Writer.__index = Writer

function buf.writer(capacity)
  capacity = capacity or 256
  return setmetatable({ data = ffi.new('uint8_t[?]', capacity), cap = capacity, len = 0 }, Writer)
end

function Writer:reset() self.len = 0 return self end

function Writer:reserve(n)
  local need = self.len + n
  if need <= self.cap then return end
  local cap = self.cap
  while cap < need do cap = cap * 2 end
  local data = ffi.new('uint8_t[?]', cap)
  ffi.copy(data, self.data, self.len)
  self.data, self.cap = data, cap
end

local function put(self, n)
  self:reserve(n)
  ffi.copy(self.data + self.len, scratch.b, n)
  self.len = self.len + n
  return self
end

function Writer:u8(v) self:reserve(1) self.data[self.len] = v self.len = self.len + 1 return self end
function Writer:i8(v) scratch.i8 = v return put(self, 1) end
function Writer:bool(v) return self:u8(v and 1 or 0) end
function Writer:u16(v) scratch.u16 = v return put(self, 2) end
function Writer:i16(v) scratch.i16 = v return put(self, 2) end
function Writer:u32(v) scratch.u32 = v return put(self, 4) end
function Writer:i32(v) scratch.i32 = v return put(self, 4) end
function Writer:f32(v) scratch.f = v return put(self, 4) end
function Writer:f64(v) scratch.d = v return put(self, 8) end

-- signed 16 bit fixed point, value * scale clamped
function Writer:fx16(v, scale)
  local n = math.floor(v * scale + .5)
  if n > 32767 then n = 32767 elseif n < -32768 then n = -32768 end
  return self:i16(n)
end

-- angle in radians -> u16
function Writer:angle(a)
  local n = math.floor((a % (2 * math.pi)) / (2 * math.pi) * 65536 + .5) % 65536
  return self:u16(n)
end

function Writer:str(s)
  s = s or ''
  local n = #s
  if n > 65535 then s = s:sub(1, 65535) n = 65535 end
  self:u16(n)
  self:reserve(n)
  ffi.copy(self.data + self.len, s, n)
  self.len = self.len + n
  return self
end

-- raw bytes with no length prefix (use at the end of a message)
function Writer:raw(s, n)
  n = n or #s
  self:reserve(n)
  ffi.copy(self.data + self.len, s, n)
  self.len = self.len + n
  return self
end

function Writer:tostring() return ffi.string(self.data, self.len) end

---------------------------------------------------------------------------
-- Reader
---------------------------------------------------------------------------
local Reader = {}
Reader.__index = Reader

function buf.reader(s)
  return setmetatable({ s = s, p = ffi.cast('const uint8_t*', s), pos = 0, len = #s }, Reader)
end

local function get(self, n)
  if self.pos + n > self.len then error('buffer underrun', 2) end
  ffi.copy(scratch.b, self.p + self.pos, n)
  self.pos = self.pos + n
end

function Reader:remaining() return self.len - self.pos end
function Reader:u8() if self.pos >= self.len then error('buffer underrun', 2) end local v = self.p[self.pos] self.pos = self.pos + 1 return v end
function Reader:i8() get(self, 1) return scratch.i8 end
function Reader:bool() return self:u8() ~= 0 end
function Reader:u16() get(self, 2) return scratch.u16 end
function Reader:i16() get(self, 2) return scratch.i16 end
function Reader:u32() get(self, 4) return scratch.u32 end
function Reader:i32() get(self, 4) return scratch.i32 end
function Reader:f32() get(self, 4) return scratch.f end
function Reader:f64() get(self, 8) return scratch.d end
function Reader:fx16(scale) return self:i16() / scale end
function Reader:angle() return self:u16() / 65536 * 2 * math.pi end

function Reader:str()
  local n = self:u16()
  if self.pos + n > self.len then error('buffer underrun', 2) end
  local s = ffi.string(self.p + self.pos, n)
  self.pos = self.pos + n
  return s
end

-- n raw bytes as a string
function Reader:rawstr(n)
  if n < 0 or self.pos + n > self.len then error('buffer underrun', 2) end
  local s = ffi.string(self.p + self.pos, n)
  self.pos = self.pos + n
  return s
end

function Reader:rest()
  local s = ffi.string(self.p + self.pos, self.len - self.pos)
  self.pos = self.len
  return s
end

return buf
