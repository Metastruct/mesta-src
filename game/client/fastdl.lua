-- FastDL (like Source's sv_downloadurl): content the client needs only sometimes (radio music) is downloaded
-- over HTTP when first needed and kept in the save folder as download/<path>.
--
--   fastdl.get(path, size, callback)   path relative to the game folder ('addons/radio/music/x.ogg'), size in
--                                      bytes (0 = unknown). callback(localPath) once the file is there, or
--                                      callback(nil, err) if every source failed. A finished file is reused.
--   fastdl.state(path)                 nil, 'downloading', 'ready' or 'failed'
--
-- Sources, tried in order: the server's sv_downloadurl (replicated; space separated base URLs ending in /,
-- default GitHub's raw file server for branch next of this repo), then the server machine itself: nginx on TCP 27016
-- (tools/deploy/install_server.sh) and the game server's own web port 27018 (server/http.lua).
-- Downloads run in a thread (the http plugin blocks), one file at a time - or through selenite's async
-- HTTP when the native module is present (game/lib/selenite.lua), which needs no thread and no blocking.
local con = require 'shared.convar'
local selenite = require 'lib.selenite'

local fastdl = { CACHE = 'download/' }

local downloadUrl = require('shared.vars').downloadurl -- sv_downloadurl, replicated from the server

local THREAD = [[
-- errors never leave this thread: an uncaught thread error would end the game (lovr.threaderror)
local okThread, threadModule = pcall(require, 'lovr.thread')
local outbox = okThread and threadModule.getChannel('fastdl_out')
-- a thread's state starts with only the default package paths: loading lovr.filesystem registers
-- the searchers that find plugins next to the executable (the http plugin lives there)
pcall(require, 'lovr.filesystem')
local okHttp, http = pcall(require, 'http')
if not okThread then return end
local inbox = threadModule.getChannel('fastdl_in')
while true do
  local job = inbox:pop(true)
  if job == 'quit' then break end
  local path, size, urls = job:match('^(.-)\n(%d+)\n(.*)$')
  size = tonumber(size)
  local errors = {}
  local done = false
  for url in urls:gmatch('[^\n]+') do
    local ok, status, data = false, 'the http plugin is missing'
    if okHttp then ok, status, data = pcall(http.request, url .. path) end
    if ok and status == 200 and data and (size == 0 or #data == size) then
      outbox:push(path .. '\n' .. url .. '\n' .. data)
      done = true
      break
    end
    errors[#errors + 1] = url .. ': ' .. (not ok and tostring(status) or status == nil and tostring(data)
      or status ~= 200 and ('HTTP ' .. tostring(status)) or ('size ' .. #data .. ', expected ' .. size))
  end
  if not done then outbox:push(path .. '\n\n' .. table.concat(errors, '; ')) end
end
]]

local jobs = {} -- path -> { state, size, callbacks = {} }
local queue = {} -- paths waiting for the thread, in order
local busy = false
local thread
local selenitePath -- path currently in flight over selenite (nil = thread path or idle)

local function safePath(path)
  return type(path) == 'string' and path:match('^[%w_%-/%.]+$') and not path:find('..', 1, true)
    and path:sub(1, 1) ~= '/'
end

local function sources()
  local out = {}
  for url in downloadUrl:get():gmatch('%S+') do
    if url:match('^https?://') then out[#out + 1] = url:sub(-1) == '/' and url or (url .. '/') end
  end
  -- the server machine: its address without the port
  local cl = require 'client.game'
  local host = tostring(cl.address or ''):match('^%[?([^%]]-)%]?:%d+$') or tostring(cl.address or '')
  if host ~= '' then
    -- what the server says its web side is, if that is not only its own machine
    local base = con.vars.sv_photo_base and con.vars.sv_photo_base.value or ''
    if base:match('^https?://') and not base:match('^https?://127%.') and not base:match('^https?://localhost') then
      out[#out + 1] = base:gsub('/*$', '/')
    end
    out[#out + 1] = 'http://' .. host .. ':27016/'
    out[#out + 1] = 'http://' .. host .. ':27018/'
  end
  return out
end

local function finish(path, localPath, err)
  local job = jobs[path]
  job.state = localPath and 'ready' or 'failed'
  job.localPath, job.err = localPath, err
  for _, cb in ipairs(job.callbacks) do
    local ok, e = pcall(cb, localPath, err)
    if not ok then print('fastdl: callback error: ' .. tostring(e)) end
  end
  job.callbacks = {}
end

-- selenite source ladder: try each base URL in order until one returns the whole file; no thread, no blocking
local startNext
local function trySource(path, urls, i, errors)
  local size = jobs[path].size
  if i > #urls then
    busy, selenitePath = false, nil
    finish(path, nil, table.concat(errors, '; '))
    startNext()
    return
  end
  local request = selenite.get(urls[i] .. path, { timeout_ms = 20000 }, function(ok, status, body, err)
    if ok and body and (size == 0 or #body == size) then
      local cached = fastdl.CACHE .. path
      lovr.filesystem.createDirectory(cached:match('^(.*)/[^/]*$'))
      if lovr.filesystem.write(cached, body) then
        busy, selenitePath = false, nil
        print(string.format('fastdl: %s (%d KB) from %s [async]', path, math.floor(#body / 1024), urls[i]))
        finish(path, cached)
        startNext()
        return
      end
      errors[#errors + 1] = 'could not write ' .. cached
    else
      errors[#errors + 1] = urls[i] .. ': ' .. tostring(err or status)
    end
    trySource(path, urls, i + 1, errors)
  end)
  if request == nil then
    -- selenite went away mid-ladder: the rest of the ladder would fail the same way; the thread path takes over
    busy, selenitePath = false, nil
    finish(path, nil, 'selenite unavailable')
    startNext()
  end
end

function startNext() -- the local declared above trySource
  if busy or #queue == 0 then return end
  local path = table.remove(queue, 1)
  local urls = sources()
  if #urls == 0 then return finish(path, nil, 'no download source (sv_downloadurl is empty)') end
  if selenite.available then
    selenitePath, busy = path, true
    trySource(path, urls, 1, {})
    return
  end
  if not thread then
    thread = lovr.thread.newThread(THREAD)
    thread:start()
  end
  busy = true
  lovr.thread.getChannel('fastdl_in'):push(path .. '\n' .. jobs[path].size .. '\n' .. table.concat(urls, '\n'))
end

function fastdl.state(path)
  return jobs[path] and jobs[path].state
end

function fastdl.get(path, size, callback)
  if not safePath(path) then
    if callback then callback(nil, 'bad path') end
    return
  end
  size = tonumber(size) or 0
  local job = jobs[path]
  if job and job.state == 'ready' then
    if callback then callback(job.localPath) end
    return
  end
  if not job or job.state == 'failed' then
    local cached = fastdl.CACHE .. path
    local have = lovr.filesystem.isFile(cached) and lovr.filesystem.getSize(cached)
    job = { size = size, callbacks = {} }
    jobs[path] = job
    if have and (size == 0 or have == size) then
      job.state, job.localPath = 'ready', cached
      if callback then callback(cached) end
      return
    end
    job.state = 'downloading'
    queue[#queue + 1] = path
  end
  if callback then job.callbacks[#job.callbacks + 1] = callback end
  startNext()
end

-- call every frame: collects finished downloads
function fastdl.update()
  -- selenite went away mid-download (runtime error): its callbacks will never fire; hand over to the thread
  if selenitePath and not selenite.available then
    local path = selenitePath
    selenitePath = nil
    busy = false
    finish(path, nil, 'selenite disabled mid-download')
    startNext() -- the queue continues on the blocking path now
  end
  if not busy then return end
  local msg = lovr.thread.getChannel('fastdl_out'):pop(false)
  if thread and thread:getError() then
    print('fastdl: thread error: ' .. tostring(thread:getError()))
    thread, busy = nil, false
    for path, job in pairs(jobs) do if job.state == 'downloading' then finish(path, nil, 'download thread failed') end end
    queue = {}
    return
  end
  if not msg then return end
  busy = false
  local path, url, data = msg:match('^(.-)\n(.-)\n(.*)$')
  if path and jobs[path] then
    if url ~= '' then
      local cached = fastdl.CACHE .. path
      lovr.filesystem.createDirectory(cached:match('^(.*)/[^/]*$'))
      if lovr.filesystem.write(cached, data) then
        print(string.format('fastdl: %s (%d KB) from %s', path, math.floor(#data / 1024), url))
        finish(path, cached)
      else
        finish(path, nil, 'could not write ' .. cached)
      end
    else
      print('fastdl: could not download ' .. path .. ': ' .. data)
      finish(path, nil, data)
    end
  end
  startNext()
end

return fastdl
