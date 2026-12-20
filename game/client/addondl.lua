-- Server-driven addon sync (GMod's downloadable content, simplified). The server sends its addon
-- file manifest on connect (S_ADDONMANIFEST, server/main.lua onHello); anything the client does
-- not have locally is downloaded through client/fastdl.lua (sv_downloadurl, then the server's
-- nginx on TCP 27016, then its own HTTP port) and mirrored into the save folder at the canonical
-- 'addons/...' path. The save folder is searched after the game archive (conf.lua saveprecedence =
-- false), so mirrored files only fill the gaps the bundled game does not cover - a client whose
-- bundle is newer than the server's keeps its own files. Addon Lua that arrives at runtime is
-- loaded through lib/addons.loadOne once all of its files are there.
--
-- Only missing files are downloaded: a file the client already has (at any size) is never replaced,
-- because with saveprecedence = false the bundled copy would win anyway.
local con = require 'shared.convar'
local fastdl = require 'client.fastdl'
local addons = require 'lib.addons'

local addondl = { downloaded = 0, failed = 0 }

local waiting = {} -- addon directory name -> files still downloading

local function finishAddon(name)
  waiting[name] = nil
  -- everything for this addon arrived: run its client code now (files already run are skipped)
  local ok, err = pcall(function()
    local n = addons.loadOne('client', name)
    if n and n > 0 then con.print(string.format('addondl: loaded addon %s (%d file(s))', name, n)) end
  end)
  if not ok then con.print('addondl: addon ' .. name .. ' failed to load: ' .. tostring(err)) end
end

local function onFile(path, localPath, err)
  local name = path:match('^addons/([^/]+)/') or '?'
  if localPath then
    -- mirror into the save folder at the canonical path so 'addons/...' references resolve
    local data = lovr.filesystem.read(localPath)
    if data then
      lovr.filesystem.createDirectory(path:match('^(.*)/[^/]*$'))
      if lovr.filesystem.write(path, data) then
        addondl.downloaded = addondl.downloaded + 1
      else
        addondl.failed = addondl.failed + 1
        con.print('addondl: could not save ' .. path)
      end
    else
      addondl.failed = addondl.failed + 1
      con.print('addondl: could not read ' .. localPath)
    end
  else
    addondl.failed = addondl.failed + 1
    con.print('addondl: could not download ' .. path .. ': ' .. tostring(err))
  end
  if waiting[name] then
    waiting[name] = waiting[name] - 1
    if waiting[name] <= 0 then finishAddon(name) end
  end
end

-- r: the S_ADDONMANIFEST payload (u16 count, then count x (str path, u32 size))
function addondl.process(r)
  local count = r:u16()
  local missing = 0
  for _ = 1, count do
    local path = r:str()
    local size = r:u32()
    if type(path) == 'string' and path:match('^addons/') and not lovr.filesystem.isFile(path) then
      local name = path:match('^addons/([^/]+)/') or '?'
      waiting[name] = (waiting[name] or 0) + 1
      missing = missing + 1
      fastdl.get(path, size, function(localPath, err) onFile(path, localPath, err) end)
    end
  end
  if missing > 0 then
    con.print(string.format('addondl: %d file(s) missing compared to the server, downloading...', missing))
  end
end

-- call every frame (client/game.lua cl.update): collects finished downloads
function addondl.update()
  if next(waiting) then fastdl.update() end
end

return addondl