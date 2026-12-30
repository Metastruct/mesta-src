-- Garry's Mod style addon loader.
--
--   addons/<name>/lua/autorun/*.lua          shared (server and client)
--   addons/<name>/lua/autorun/shared/*.lua   shared
--   addons/<name>/lua/autorun/server/*.lua   server only
--   addons/<name>/lua/autorun/client/*.lua   client only
--
-- Addons are loaded in alphabetical order (addon name, then file name), shared files first,
-- so both realms register things (weapons, convars, hooks) in the same order.
-- Files run in the global environment, where SERVER / CLIENT tell the realm apart and
-- hook, timer, con and weapons are globals. Other modules can be reached with require().
--
-- addons.loadOne() loads a single addon at runtime: client/addondl.lua uses it when the server's
-- S_ADDONMANIFEST reveals files the client did not have (downloaded into the save folder, where
-- they fill the gaps the bundled game archive does not cover).
local addons = { loaded = {}, files = {}, loadedPaths = {} }

local fs = lovr.filesystem
local crash = require 'lib.crash'

local function luaFiles(dir)
  local out = {}
  if not fs.isDirectory(dir) then return out end
  for _, item in ipairs(fs.getDirectoryItems(dir)) do
    if item:match('%.lua$') and fs.isFile(dir .. '/' .. item) then out[#out + 1] = dir .. '/' .. item end
  end
  table.sort(out)
  return out
end

local function run(path, name)
  -- the save folder can hold a copy of a path the game archive also has (downloaded addon files);
  -- directory listings merge across archives, so the same path can show up twice
  if addons.loadedPaths[path] then return true end
  crash.note('addon', path)
  local ok, chunk = pcall(fs.load, path)
  if not ok or not chunk then
    print(string.format('[addon %s] failed to load %s: %s', name, path, tostring(chunk)))
    return false
  end
  local chunk0 = crash.now[crash.CHUNK]
  crash.now[crash.CHUNK] = crash.label(path)
  local ok2, err = xpcall(chunk, debug.traceback)
  crash.now[crash.CHUNK] = chunk0
  if not ok2 then
    crash.luaError('addon ' .. name, err)
    print(string.format('[addon %s] error in %s: %s', name, path, tostring(err)))
    return false
  end
  addons.files[#addons.files + 1] = path
  addons.loadedPaths[path] = true
  return true
end

-- realm: 'server' or 'client'
function addons.load(realm, root)
  root = root or 'addons'
  if not fs.isDirectory(root) then return end
  local names = fs.getDirectoryItems(root)
  table.sort(names)
  local seen = {}
  for _, name in ipairs(names) do
    if not seen[name] then
      seen[name] = true
      local count = addons.loadOne(realm, name, root)
      if count then addons.loaded[#addons.loaded + 1] = { name = name, files = count } end
    end
  end
  local list = {}
  for _, a in ipairs(addons.loaded) do list[#list + 1] = a.name end
  print(string.format('loaded %d addon(s): %s', #addons.loaded, table.concat(list, ', ')))
end

-- load one addon's autorun files (root defaults to 'addons'); returns the number of files run,
-- or nil when the addon has no autorun directory. Files already run are skipped, so calling this
-- again for a partially new addon only runs what arrived since.
function addons.loadOne(realm, name, root)
  root = root or 'addons'
  local base = root .. '/' .. name .. '/lua/autorun'
  if not fs.isDirectory(base) then return nil end
  local count = 0
  for _, dir in ipairs({ base, base .. '/shared', base .. '/' .. realm }) do
    for _, path in ipairs(luaFiles(dir)) do
      if run(path, name) then count = count + 1 end
    end
  end
  return count
end

-- every file under addons/, for the server's S_ADDONMANIFEST: { { path, size }, ... } sorted by path
function addons.manifest()
  local out = {}
  local function walk(dir)
    if not fs.isDirectory(dir) then return end
    for _, item in ipairs(fs.getDirectoryItems(dir)) do
      local path = dir .. '/' .. item
      if fs.isDirectory(path) then
        walk(path)
      elseif fs.isFile(path) then
        out[#out + 1] = { path = path, size = fs.getSize(path) }
      end
    end
  end
  walk('addons')
  table.sort(out, function(a, b) return a.path < b.path end)
  return out
end

return addons
