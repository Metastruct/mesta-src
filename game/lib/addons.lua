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
local addons = { loaded = {}, files = {} }

local fs = lovr.filesystem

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
  local ok, chunk = pcall(fs.load, path)
  if not ok or not chunk then
    print(string.format('[addon %s] failed to load %s: %s', name, path, tostring(chunk)))
    return false
  end
  local ok2, err = xpcall(chunk, debug.traceback)
  if not ok2 then
    print(string.format('[addon %s] error in %s: %s', name, path, tostring(err)))
    return false
  end
  addons.files[#addons.files + 1] = path
  return true
end

-- realm: 'server' or 'client'
function addons.load(realm, root)
  root = root or 'addons'
  if not fs.isDirectory(root) then return end
  local names = fs.getDirectoryItems(root)
  table.sort(names)
  for _, name in ipairs(names) do
    local base = root .. '/' .. name .. '/lua/autorun'
    if fs.isDirectory(base) then
      local count = 0
      for _, dir in ipairs({ base, base .. '/shared', base .. '/' .. realm }) do
        for _, path in ipairs(luaFiles(dir)) do
          if run(path, name) then count = count + 1 end
        end
      end
      addons.loaded[#addons.loaded + 1] = { name = name, files = count }
    end
  end
  local list = {}
  for _, a in ipairs(addons.loaded) do list[#list + 1] = a.name end
  print(string.format('loaded %d addon(s): %s', #addons.loaded, table.concat(list, ', ')))
end

return addons
