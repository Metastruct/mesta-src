-- selenite (https://github.com/blueshank-gh/selenite, Apache-2.0): a lua-agnostic async network runtime
-- (HTTP/WS/TCP/MQTT). The native module is optional: build/bin/selenite.so, built by tools/build_selenite.sh.
-- When it is missing (or its runtime errors) everything still works on the old blocking paths - the call
-- sites (client/fastdl.lua, addons/photos) fall back to their http-plugin threads.
--
--   selenite.available          true while the native module is usable
--   selenite.pump()             advance the runtime; call once per frame from the game loop
--   selenite.get(url, opts, cb) async GET; cb(ok, status, body, err) fires from pump(); opts.timeout_ms.
--                               Returns the request handle (request:close() cancels) or nil when unavailable.
local selenite = { available = false }

local sel = (function()
  local ok, mod = pcall(require, 'selenite')
  if ok and type(mod) == 'table' and mod.http and mod.runtime then return mod end
  return nil
end)()

if sel then
  selenite.available = true
  selenite.native = sel
  selenite.version = sel.version
end

-- pump the runtime; a runtime error disables selenite for the session (call sites fall back)
function selenite.pump()
  if not selenite.available then return end
  local ok, err = pcall(selenite.native.runtime)
  if not ok then
    selenite.available = false
    print('selenite: runtime error, falling back to the blocking paths: ' .. tostring(err))
  end
end

function selenite.get(url, opts, cb)
  if not selenite.available then return nil end
  local o = opts or {}
  local request = selenite.native.http.get(url, function(response)
    local status, body = response and response.status, response and response.body
    cb(status == 200, status, body, status ~= 200 and ('HTTP ' .. tostring(status)) or nil)
  end, {
    timeout_ms = o.timeout_ms,
    on_error = function(err)
      cb(false, nil, nil, tostring(err and err.message or err))
    end,
  })
  if request == nil then
    selenite.available = false
    print('selenite: http.get returned nil, falling back to the blocking paths')
  end
  return request
end

return selenite