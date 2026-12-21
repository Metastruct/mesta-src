-- mesta-style Lua runtime on Godot (prototype). Gives addons the globals mesta addons use
-- (CLIENT/SERVER, hook, timer, chat, ents, print, require 'shared.*') on top of lua-gdextension.
-- `host` is a table of GDScript callables set by scripts/lua_host.gd before this runs.
local host = ...
CLIENT, SERVER = true, false

local rawprint = print
function print(...)
  local t = { ... }
  for i = 1, select('#', ...) do t[i] = tostring(t[i]) end
  host.print(table.concat(t, '\t'))
end

-- hook library (GMod / mesta shared/hook semantics: returning a non-nil value stops the chain)
hook = { hooks = {} }
function hook.Add(event, id, fn)
  hook.hooks[event] = hook.hooks[event] or {}
  hook.hooks[event][id] = fn
end
function hook.Remove(event, id) if hook.hooks[event] then hook.hooks[event][id] = nil end end
function hook.GetTable() return hook.hooks end
function hook.Run(event, ...)
  local list = hook.hooks[event]
  if not list then return end
  for id, fn in pairs(list) do
    local ok, a, b, c = pcall(fn, ...)
    if not ok then print(('hook %s/%s error: %s'):format(event, tostring(id), tostring(a)))
    elseif a ~= nil then return a, b, c end
  end
end
hook.Call = function(event, gm, ...) return hook.Run(event, ...) end

-- timer library
timer = { list = {}, now = 0 }
function timer.Simple(delay, fn) table.insert(timer.list, { t = timer.now + delay, fn = fn }) end
function timer.Create(id, delay, reps, fn)
  timer.list[id] = { t = timer.now + delay, fn = fn, delay = delay, reps = reps }
end
function timer.Remove(id) timer.list[id] = nil end
local function runTimers(dt)
  timer.now = timer.now + dt
  for k, tm in pairs(timer.list) do
    if timer.now >= tm.t then
      local ok, err = pcall(tm.fn)
      if not ok then print('timer error: ' .. tostring(err)) end
      if tm.reps and tm.reps ~= 1 then
        tm.reps = tm.reps > 0 and tm.reps - 1 or 0
        tm.t = timer.now + tm.delay
      else
        timer.list[k] = nil
      end
    end
  end
end

-- chat: shows on the HUD
chat = {}
function chat.AddText(...)
  local t = {}
  for i = 1, select('#', ...) do local v = select(i, ...) if type(v) == 'string' then t[#t + 1] = v end end
  host.chat(table.concat(t))
end

-- entities: thin wrappers around Godot nodes created by the host
ents = {}
function ents.CreateBox(pos, size, color) return host.create_box(pos, size, color) end
function LocalPlayer() return { GetPos = function() return host.player_pos() end } end

-- require shims for the mesta modules addons use
local modules = {}
modules['shared.pmove'] = {
  -- pm.params: writes go to the Godot movement code (like replicated convars sv_speed etc.)
  params = setmetatable({}, {
    __index = function(_, k) return host.pm_get(k) end,
    __newindex = function(_, k, v) host.pm_set(k, v) end,
  }),
}
local realRequire = require
function require(name)
  if modules[name] then return modules[name] end
  return realRequire(name)
end

-- called by the host every frame
return function(dt)
  runTimers(dt)
  hook.Run('Think', dt)
end
