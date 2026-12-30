-- The list of screens on this map (shared/screens.lua), read from beside the map file and sent to everyone who joins.
-- Net: screens   str: the list, as JSON
local net = require 'shared.net'
local screens = require 'shared.screens'

local server = { list = {} }
local text

util.AddNetworkString('screens')

-- path: of the map file. After the level is loaded
function server.init(path)
  text, server.list = nil, {}
  local f = path and io.open((path:gsub('%.mmap$', '')) .. '.screens.json', 'rb')
  if not f then return end
  local data = f:read(screens.MAX_BYTES + 1) or ''
  f:close()
  local list, why = screens.read(data)
  if not list then print('the map\'s screens cannot be used: ' .. why) return end
  text, server.list = data, list
end

hook.Add('PlayerInitialSpawn', 'screens', function(p)
  if not text or p.bot then return end
  net.Start('screens')
  net.WriteString(text)
  net.Send(p)
end)

return server
