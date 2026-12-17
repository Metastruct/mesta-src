-- Garry's Mod style hooks.
--   hook.Add(event, id, fn)       id: string/number, or an object with :IsValid() (auto-removed when invalid)
--   hook.Remove(event, id)
--   hook.Run(event, ...)          first non-nil return wins (then remaining hooks are skipped, like GMod)
--   hook.GetTable()
-- Each hook runs protected: an error is logged with a traceback and the hook keeps the others running.
local hook = {}

local hooks = {}      -- event -> { id -> fn }
local order = {}      -- event -> array of ids (stable call order)
local failed = {}     -- "event/id" -> count

local function rebuild(event)
  local list = {}
  for id in pairs(hooks[event] or {}) do list[#list + 1] = id end
  table.sort(list, function(a, b) return tostring(a) < tostring(b) end)
  order[event] = list
end

function hook.GetTable() return hooks end
function hook.GetFailed() return failed end

function hook.Add(event, id, fn)
  assert(type(event) == 'string', 'hook.Add: event must be a string')
  assert(type(fn) == 'function', 'hook.Add: function expected')
  if type(id) == 'table' and type(id.IsValid) == 'function' then
    local obj, inner = id, fn
    fn = function(...)
      if not obj:IsValid() then hook.Remove(event, obj) return end
      return inner(obj, ...)
    end
  end
  hooks[event] = hooks[event] or {}
  hooks[event][id] = fn
  rebuild(event)
end

function hook.Remove(event, id)
  if hooks[event] then
    hooks[event][id] = nil
    rebuild(event)
  end
end

hook.onError = function(event, id, err) print(string.format('[hook] %s/%s errored: %s', event, tostring(id), err)) end

local traceback = debug.traceback

function hook.Call(event, gm, ...)
  local list = order[event]
  if list then
    local t = hooks[event]
    for i = 1, #list do
      local id = list[i]
      local fn = t[id]
      if fn then
        local ok, a, b, c, d, e, f = xpcall(fn, traceback, ...)
        if not ok then
          local key = event .. '/' .. tostring(id)
          failed[key] = (failed[key] or 0) + 1
          hook.onError(event, id, a)
        elseif a ~= nil then
          return a, b, c, d, e, f
        end
      end
    end
  end
  if gm and gm[event] then return gm[event](gm, ...) end
end

function hook.Run(event, ...) return hook.Call(event, nil, ...) end

return hook
