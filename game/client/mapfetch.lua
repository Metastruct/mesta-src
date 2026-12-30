-- Before joining a server that plays a map from a file (shared/mapfile.lua): it says which one (S_MAPINFO: name, size,
-- SHA-256, credits), this looks for that very file here, else gets it from the server piece by piece into the save
-- folder (download/maps/, with its credits beside it), loads it and says ready (C_MAP). When that cannot be done the
-- player is told what is missing: in the console, and in cl.problem for the HUD and the headset.
local proto = require 'shared.proto'
local mapfile = require 'shared.mapfile'
local net = require 'shared.net'

local allow = con.var({ name = 'cl_allowdownload', default = 1, min = 0, max = 1, flags = { archive = true },
  help = 'Get maps that you do not have from the server you join' })

local fetch = {}
local PIECE = 16384 -- server/bigmap.lua
local AHEAD = 32
local LARGEST = 256 * 1024 * 1024 -- bytes: nothing larger is fetched without being asked for
local cl -- client/game.lua
local job -- { name, size, sha256, credits, path, file, pieces, got, asked, have = {} }

function fetch.init(cl_) cl = cl_ end

local function ask(what, piece)
  local w = proto.writer(8):u8(proto.C_MAP):u8(what)
  if piece then w:u32(piece) end
  cl.send(w:tostring())
end

local function giveUp(why)
  cl.disconnect()
  cl.problem = why
  con.print(why)
end

-- the connection is gone
function fetch.reset()
  if job and job.file then
    job.file:close()
    os.remove(job.part)
  end
  job = nil
  cl.progress, cl.progressPart = nil, nil
end

local function use(path)
  local name, credits = job.name, job.credits
  cl.progress = 'Loading the map "' .. name .. '"...'
  local ok, err = pcall(cl.loadLevel, name, path, job.sha256)
  if not ok then return giveUp(tostring(err)) end
  local good, c = pcall(require('lib.json').decode, credits)
  if good and type(c) == 'table' and type(c.title) == 'string' then
    con.printf('Map "%s": %s by %s. License: %s', name, tostring(c.original or c.title), tostring(c.author or '?'), tostring(c.license or '?'))
  end
  job, cl.progress = nil, nil
  cl.connectStart = lovr.timer.getTime()
  ask(2)
end

function fetch.info(r)
  local j = { name = r:str(), size = r:u32(), sha256 = r:str(), credits = r:str() }
  local offered = r:bool()
  if cl.state ~= 'connecting' or job then return end
  if not mapfile.nameOk(j.name) or not j.sha256:match('^%x+$') or #j.sha256 ~= 64 or j.size == 0 or j.size > mapfile.MAX_FILE then
    return giveUp('This server\'s map has a name, a size or a hash that cannot be right.')
  end
  if not mapfile.zstd() then return giveUp('This server plays the map "' .. j.name .. '": ' .. mapfile.NO_ZSTD .. '.') end
  job = j
  if cl.level and cl.level.hash == j.sha256 then return use(cl.level.path) end
  for _, path in ipairs(mapfile.findAll(j.name)) do
    local sha, size = mapfile.sha256(path)
    if size == j.size and sha == j.sha256 then return use(path) end
  end
  local large = j.size > LARGEST
  if not offered or not allow:bool() or large then
    local folders = mapfile.folders()
    return giveUp(string.format('You need the map "%s" (%s.mmap, %.0f MB) for this server. %s put the file into %s', j.name, j.name,
      j.size / 1e6, not offered and 'It does not hand it out:' or large and 'That is too large to get it from there:'
        or 'Set cl_allowdownload to 1 to get it from there, or', folders[#folders - 1] or folders[1]))
  end
  lovr.filesystem.createDirectory(mapfile.DOWNLOADS)
  j.path = lovr.filesystem.getSaveDirectory() .. '/' .. mapfile.DOWNLOADS .. '/' .. j.name .. '.mmap'
  j.part = j.path .. '.' .. j.sha256:sub(1, 8) .. math.floor(lovr.timer.getTime() * 1000) % 100000 .. '.part'
  local file, err = io.open(j.part, 'wb')
  if not file then return giveUp('The map "' .. j.name .. '" cannot be saved: ' .. tostring(err)) end
  j.file, j.pieces, j.got, j.asked, j.have = file, math.ceil(j.size / PIECE), 0, 0, {}
  con.printf('Getting the map "%s" from the server, %.1f MB...', j.name, j.size / 1e6)
  while j.asked < math.min(AHEAD, j.pieces) do ask(1, j.asked) j.asked = j.asked + 1 end
  fetch.data()
end

function fetch.data(r)
  local j = job
  if not j or not j.file then return end
  cl.connectStart = lovr.timer.getTime() -- it goes on
  if r then
    local piece = r:u32()
    local data = r:rest()
    if piece >= j.asked or j.have[piece] or #data ~= math.min(PIECE, j.size - piece * PIECE) then return end
    j.have[piece] = true
    j.got = j.got + 1
    j.file:seek('set', piece * PIECE)
    if not j.file:write(data) then return giveUp('The map "' .. j.name .. '" cannot be saved: is the disk full?') end
    if j.asked < j.pieces then ask(1, j.asked) j.asked = j.asked + 1 end
  end
  cl.progress = string.format('Getting the map "%s": %d%% of %.0f MB', j.name, math.floor(j.got / j.pieces * 100), j.size / 1e6)
  if j.got < j.pieces then return end
  j.file:close()
  j.file = nil
  local sha = mapfile.sha256(j.part)
  if sha ~= j.sha256 then
    os.remove(j.part)
    return giveUp('The map "' .. j.name .. '" did not arrive whole.')
  end
  os.remove(j.path) -- an older one of that name
  local ok, err = os.rename(j.part, j.path)
  if not ok then return giveUp('The map "' .. j.name .. '" cannot be saved: ' .. tostring(err)) end
  local f = io.open(j.path .. '.json', 'wb')
  if f then f:write(j.credits) f:close() end
  use(j.path)
end

---------------------------------------------------------------------------
-- the doors (what it sends once we joined: server/bigmap.lua)
---------------------------------------------------------------------------
net.Receive('mover', function()
  local which, open, other, part = net.ReadUInt(16), net.ReadBool(), net.ReadBool(), net.ReadFloat()
  local big = cl.level and cl.level.big
  if not big or part ~= part then return end
  local side = other and -1 or 1
  -- the server's door may have been shut already, and this one not quite: it swings the server's way all the same
  if big.movers[which] then big.movers[which].side = side end
  big:setOpen(which, open, side, part >= 0 and part or nil)
  if part < 0 then hook.Run('MoverStarted', which, open) end
end)

hook.Add('Tick', 'bigmap', function()
  local big = cl.level and cl.level.big
  if big then big:tick(1 / cl.tickrate) end
end)

-- a new connection starts with every door as the file has it
hook.Add('ClientDisconnected', 'bigmap', function()
  local big = cl.level and cl.level.big
  if big then for i in ipairs(big.movers) do big:setOpen(i, false, 1, 0) end end
end)

return fetch
