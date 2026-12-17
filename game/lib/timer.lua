-- Garry's Mod style timers. Call timer.update(now) once per frame/tick (main loops do this).
--   timer.Simple(delay, fn)
--   timer.Create(name, delay, reps, fn)   reps 0 = forever
--   timer.Remove / Exists / Adjust(name, delay, reps, fn) / Start / Stop / Pause / UnPause / Toggle
--   timer.TimeLeft(name) / RepsLeft(name)
local timer = {}

local named = {}
local simple = {}
local now = 0
timer.onError = function(name, err) print(string.format('[timer] %s errored: %s', tostring(name), err)) end

local function run(name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  if not ok then timer.onError(name, err) end
end

function timer.CurTime() return now end

function timer.Simple(delay, fn)
  simple[#simple + 1] = { at = now + math.max(delay, 0), fn = fn }
end

function timer.Create(name, delay, reps, fn)
  named[name] = { delay = delay, reps = reps or 1, left = reps or 1, fn = fn, next = now + delay, running = true }
end

function timer.Remove(name) named[name] = nil end
function timer.Exists(name) return named[name] ~= nil end

function timer.Adjust(name, delay, reps, fn)
  local t = named[name]
  if not t then return false end
  t.delay = delay or t.delay
  if reps then t.reps, t.left = reps, reps end
  if fn then t.fn = fn end
  t.next = now + t.delay
  return true
end

function timer.Start(name)
  local t = named[name]
  if not t then return false end
  t.running, t.paused, t.left, t.next = true, nil, t.reps, now + t.delay
  return true
end

function timer.Stop(name)
  local t = named[name]
  if not t then return false end
  t.running = false
  return true
end

function timer.Pause(name)
  local t = named[name]
  if not t or t.paused then return false end
  t.paused = t.next - now
  return true
end

function timer.UnPause(name)
  local t = named[name]
  if not t or not t.paused then return false end
  t.next, t.paused = now + t.paused, nil
  return true
end

function timer.Toggle(name)
  local t = named[name]
  if not t then return false end
  if t.paused then return timer.UnPause(name) else return timer.Pause(name) end
end

function timer.TimeLeft(name)
  local t = named[name]
  if not t then return nil end
  return t.paused or (t.next - now)
end

function timer.RepsLeft(name)
  local t = named[name]
  return t and t.left or nil
end

function timer.update(time)
  now = time
  if #simple > 0 then
    local due = {}
    for i = #simple, 1, -1 do
      if simple[i].at <= now then due[#due + 1] = table.remove(simple, i) end
    end
    for i = #due, 1, -1 do run('Simple', due[i].fn) end
  end
  for name, t in pairs(named) do
    if t.running and not t.paused and t.next <= now then
      t.next = t.next + t.delay
      if t.next < now then t.next = now + t.delay end
      if t.reps > 0 then
        t.left = t.left - 1
        if t.left <= 0 then named[name] = nil end
      end
      run(name, t.fn)
    end
  end
end

return timer
