-- Windows: a console window for the dedicated server. mesta.exe / lovr.exe is a GUI program, so started from
-- Explorer, a shortcut or a terminal it has no console: nothing it prints shows and the stdin REPL reads nothing.
-- wincon.open(title) gives it its own console window and points stdin/stdout/stderr there. It does nothing when the
-- output already goes somewhere (redirected to a file or pipe: scripts, tests, the MCP tools) or off Windows.
local ffi = require 'ffi'

local wincon = {}

function wincon.open(title)
  if ffi.os ~= 'Windows' then return false end
  local ok, err = pcall(function()
    ffi.cdef [[
      void* GetConsoleWindow(void);
      int AllocConsole(void);
      void* GetStdHandle(unsigned long nStdHandle);
      int SetConsoleTitleA(const char* title);
      int SetConsoleOutputCP(unsigned int codepage);
      int SetConsoleCP(unsigned int codepage);
      void* __acrt_iob_func(unsigned int index);
      void* freopen(const char* path, const char* mode, void* stream);
      int setvbuf(void* stream, char* buffer, int mode, size_t size);
    ]]
  end)
  if not ok then return false, err end
  local C = ffi.C
  local STD_OUTPUT_HANDLE = ffi.cast('unsigned long', -11)
  local h = C.GetStdHandle(STD_OUTPUT_HANDLE)
  local INVALID = ffi.cast('void*', -1)
  if C.GetConsoleWindow() ~= nil then return false end           -- already has a console
  if h ~= nil and h ~= INVALID then return false end            -- output is redirected: leave it
  if C.AllocConsole() == 0 then return false end
  C.SetConsoleOutputCP(65001) -- UTF-8
  C.SetConsoleCP(65001)
  if title then C.SetConsoleTitleA(title) end
  local crt = C
  local found = pcall(function() return C.__acrt_iob_func end)
  if not found then crt = ffi.load('ucrtbase') end
  crt.freopen('CONIN$', 'r', crt.__acrt_iob_func(0))
  crt.freopen('CONOUT$', 'w', crt.__acrt_iob_func(1))
  crt.freopen('CONOUT$', 'w', crt.__acrt_iob_func(2))
  crt.setvbuf(crt.__acrt_iob_func(1), nil, 4, 0) -- _IONBF: show each line right away
  return true
end

return wincon
