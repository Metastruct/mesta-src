-- Made by tools/make_lua.sh from include/cefoff.h and bindings/cefoff.in.lua: change those, not this file.
-- LuaJIT bindings for cef-offscreen (web pages as pixels; include/cefoff.h explains the rest).
--
--   local web = require 'cefoff'
--   local browser, err = web.start { lib = '/path/libcefoff.so', cef_dir = '/path/cef' }   -- or nil, why
--   local page = browser:open { url = 'https://example.org', width = 1280, height = 720, rgba = true, audio = true }
--   every frame:
--     browser:poll(function(e, page) ... end)      -- e.type: 'title', 'url', ...; e.a, e.b, e.text
--     local f = page:frame()                       -- nil, or f.pixels, f.width, f.height, f.stride, f.resized,
--     if f then ... page:frame_done() end          --   f.rect_count, f.rects[0 ...]
--   page:mouse_move(x, y), page:mouse_button(x, y, 0, true), page:wheel(x, y, 0, -100), page:key(web.keys.enter, true),
--   page:text('hi'), page:js(code), page:load(url), page:close() ...;  browser:stop()
local ffi = require 'ffi'

ffi.cdef [[
typedef struct cefoff cefoff;
typedef struct cefoff_config {
  uint32_t size;
  uint32_t flags;
  const char *host_path;
  const char *cef_dir;
  const char *profile_dir;
  const char *locale;
  const char *switches;
} cefoff_config;
typedef struct cefoff_page_config {
  uint32_t size;
  uint32_t flags;
  int32_t width, height;
  int32_t fps;
  uint32_t background;
  const char *url;
  const char *gpu;
} cefoff_page_config;
typedef enum cefoff_event_type {
  CEFOFF_READY = 1,
  CEFOFF_HOST_GONE,
  CEFOFF_CLOSED,
  CEFOFF_TITLE,
  CEFOFF_URL,
  CEFOFF_LOADING,
  CEFOFF_LOADED,
  CEFOFF_LOAD_ERROR,
  CEFOFF_CURSOR,
  CEFOFF_TEXT_INPUT,
  CEFOFF_MESSAGE,
  CEFOFF_CONSOLE,
  CEFOFF_FULLSCREEN,
  CEFOFF_GPU_FAILED,
  CEFOFF_PAGE_CRASHED
} cefoff_event_type;
typedef struct cefoff_event {
  int32_t type;
  uint32_t page;
  int32_t a, b;
  const char *text;
} cefoff_event;
typedef struct cefoff_rect { int32_t x, y, w, h; } cefoff_rect;
typedef struct cefoff_frame_info {
  const uint8_t *pixels;
  int32_t width, height, stride;
  int32_t resized;
  int32_t rect_count;
  cefoff_rect rects[16];
} cefoff_frame_info;
 int cefoff_start(const cefoff_config *config, cefoff **out);
 void cefoff_stop(cefoff *c);
 void cefoff_quit(cefoff *c);
 const char *cefoff_error(void);
 int cefoff_version(void);
 int cefoff_host_pid(cefoff *c);
 int cefoff_poll(cefoff *c, cefoff_event *e);
 uint32_t cefoff_open(cefoff *c, const cefoff_page_config *config);
 void cefoff_close(cefoff *c, uint32_t page);
 void cefoff_load(cefoff *c, uint32_t page, const char *url);
 void cefoff_resize(cefoff *c, uint32_t page, int width, int height);
 void cefoff_set_fps(cefoff *c, uint32_t page, int fps);
 void cefoff_hide(cefoff *c, uint32_t page, int hidden);
 void cefoff_back(cefoff *c, uint32_t page);
 void cefoff_forward(cefoff *c, uint32_t page);
 void cefoff_reload(cefoff *c, uint32_t page);
 void cefoff_stop_load(cefoff *c, uint32_t page);
 void cefoff_zoom(cefoff *c, uint32_t page, double factor);
 void cefoff_js(cefoff *c, uint32_t page, const char *code);
 int cefoff_frame(cefoff *c, uint32_t page, cefoff_frame_info *f);
 void cefoff_frame_done(cefoff *c, uint32_t page);
typedef struct cefoff_gpu_frame_info {
  int32_t set, image;
  int32_t width, height, mipmaps;
  int32_t new_set;
  int32_t fds[4];
  uint64_t bytes;
} cefoff_gpu_frame_info;
 int cefoff_gpu_frame(cefoff *c, uint32_t page, cefoff_gpu_frame_info *f);
 void cefoff_gpu_free(cefoff *c, uint32_t page, int set, int image);
 int cefoff_audio(cefoff *c, uint32_t page, float *samples, int max_frames);
 void cefoff_focus(cefoff *c, uint32_t page, int focused);
 void cefoff_mouse_move(cefoff *c, uint32_t page, int x, int y, int mods);
 void cefoff_mouse_leave(cefoff *c, uint32_t page);
 void cefoff_mouse_button(cefoff *c, uint32_t page, int x, int y, int button, int down, int clicks, int mods);
 void cefoff_wheel(cefoff *c, uint32_t page, int x, int y, int dx, int dy, int mods);
 void cefoff_key(cefoff *c, uint32_t page, int key, int down, int mods);
 void cefoff_text(cefoff *c, uint32_t page, const char *utf8);
int close(int fd);
]]

local web = {}
local EVENTS = { 'ready', 'host_gone', 'closed', 'title', 'url', 'loading', 'loaded', 'load_error', 'cursor', 'text_input',
  'message', 'console', 'fullscreen', 'gpu_failed', 'page_crashed' }

-- names of keys -> Windows virtual key codes (LÖVR's and LÖVE's names)
web.keys = {
  backspace = 8, tab = 9, enter = 13, ['return'] = 13, lshift = 16, rshift = 16, lctrl = 17, rctrl = 17, lalt = 18, ralt = 18,
  capslock = 20, escape = 27, space = 32, pageup = 33, pagedown = 34, ['end'] = 35, home = 36, left = 37, up = 38,
  right = 39, down = 40, insert = 45, delete = 46, [';'] = 186, ['='] = 187, [','] = 188, ['-'] = 189, ['.'] = 190,
  ['/'] = 191, ['`'] = 192, ['['] = 219, ['\\'] = 220, [']'] = 221, ["'"] = 222, kpenter = 13,
}
for c in ('abcdefghijklmnopqrstuvwxyz0123456789'):gmatch('.') do web.keys[c] = c:upper():byte() end
for i = 1, 12 do web.keys['f' .. i] = 111 + i end
web.GPU_IMAGES = 4 -- in a set, numbered from 0
function web.close_fd(fd) ffi.C.close(fd) end
web.SHIFT, web.CTRL, web.ALT, web.REPEAT = 1, 2, 4, 8

local Browser, Page = {}, {}
Browser.__index, Page.__index = Browser, Page

function web.start(o)
  local ok, lib = pcall(ffi.load, o.lib or 'cefoff')
  if not ok then return nil, tostring(lib) end
  if lib.cefoff_version() ~= 2 then return nil, 'libcefoff is of another version than its Lua bindings' end
  local g, out = ffi.new('cefoff_config'), ffi.new('cefoff *[1]')
  g.size = ffi.sizeof(g)
  g.flags = o.no_sandbox and 1 or 0
  g.host_path, g.cef_dir, g.profile_dir, g.locale, g.switches = o.host_path, o.cef_dir, o.profile_dir, o.locale, o.switches
  if lib.cefoff_start(g, out) ~= 0 then return nil, ffi.string(lib.cefoff_error()) end
  return setmetatable({ lib = lib, c = out[0], pages = {}, event = ffi.new('cefoff_event') }, Browser)
end

function Browser:open(o)
  if not self.c then return nil, 'the browser was stopped' end
  local g = ffi.new('cefoff_page_config')
  g.size = ffi.sizeof(g)
  g.width, g.height, g.fps, g.url = o.width, o.height, o.fps or 0, o.url
  g.background = o.background or 0
  g.flags = (o.rgba and 1 or 0) + (o.transparent and 2 or 0) + (o.audio and 4 or 0) + (o.file_urls and 8 or 0) + (o.console and 16 or 0) + (o.gpu and 32 or 0)
  g.gpu = o.gpu
  local id = self.lib.cefoff_open(self.c, g)
  if id == 0 then return nil, ffi.string(self.lib.cefoff_error()) end
  local p = setmetatable({ id = id, browser = self, info = ffi.new('cefoff_frame_info'), gpu_info = ffi.new('cefoff_gpu_frame_info') }, Page)
  self.pages[id] = p
  return p
end

-- calls fn(event, page) for everything that happened; page is nil for 'ready' and 'host_gone'
-- At most 200 events or 1 MB a call: a page can send as many as it likes, and must not hold a frame up. The rest comes next time.
function Browser:poll(fn)
  local e, count, bytes = self.event, 0, 0
  while count < 200 and bytes < 1048576 and self.c and self.lib.cefoff_poll(self.c, e) == 1 do
    local p, kind = self.pages[e.page], EVENTS[e.type]
    if kind == 'closed' then self.pages[e.page] = nil if p then p.closed = true end end
    if kind == 'host_gone' then for _, q in pairs(self.pages) do q.closed = true end self.pages = {} end
    local text = ffi.string(e.text)
    count, bytes = count + 1, bytes + #text
    if fn then fn({ type = kind, a = e.a, b = e.b, text = text }, p) end
  end
end
function Browser:pid() return self.c and self.lib.cefoff_host_pid(self.c) or 0 end
function Browser:quit() if self.c then self.lib.cefoff_quit(self.c) end end
function Browser:stop()
  if not self.c then return end
  self.lib.cefoff_stop(self.c)
  self.c = nil
  for _, p in pairs(self.pages) do p.closed = true end
  self.pages = {}
end

function Page:frame()
  local b = self.browser
  if b.c and b.lib.cefoff_frame(b.c, self.id, self.info) == 1 then return self.info end
end
-- pages opened with gpu = '<64 hex digits>': nil, or f.set, f.image, f.width, f.height, f.mipmaps, f.new_set, f.fds[0 ... 3], f.bytes
function Page:gpu_frame()
  local b = self.browser
  if b.c and b.lib.cefoff_gpu_frame(b.c, self.id, self.gpu_info) == 1 then return self.gpu_info end
end
-- up to max stereo frames into a float[max * 2]; returns how many
function Page:audio(samples, max)
  local b = self.browser
  return b.c and b.lib.cefoff_audio(b.c, self.id, samples, max) or 0
end
local function flag(v) return v and 1 or 0 end
local function method(name, convert)
  local c = 'cefoff_' .. name
  Page[name] = function(self, ...)
    local b = self.browser
    if b.c then b.lib[c](b.c, self.id, convert(...)) end
  end
end
local function same(...) return ... end
local function bool(v) return flag(v) end
for _, name in ipairs { 'frame_done', 'gpu_free', 'close', 'load', 'resize', 'set_fps', 'back', 'forward', 'reload', 'stop_load', 'zoom', 'js',
  'mouse_leave', 'text' } do method(name, same) end
method('hide', bool)
method('focus', bool)
method('mouse_move', function(x, y, mods) return x, y, mods or 0 end)
method('mouse_button', function(x, y, button, down, clicks, mods) return x, y, button, flag(down), clicks or 1, mods or 0 end)
method('wheel', function(x, y, dx, dy, mods) return x, y, dx, dy, mods or 0 end)
method('key', function(key, down, mods) return key, flag(down), mods or 0 end)

return web
