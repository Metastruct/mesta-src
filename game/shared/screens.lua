-- Screens that hang on a map from a file: Garry's Mod's lua_screen, for the same kind of file (DEVELOPERS.md, "Screens on a
-- map"). lua_screens/<kind>.lua is one kind; <map>.screens.json beside the map file says which hang where. The server reads
-- that list and sends it to those who join (server/screens.lua), client/screens.lua draws them.
--   { "screens": [ { "kind": "motd", "at": [x, y, z], "yaw": 0, "pitch": 15, "data": { ... } } ] }
-- at: the middle, in metres. yaw 0 looks along +z, 90 along +x; pitch above 0 looks down. data: texts for the kind.
local json = require 'lib.json'

local screens = {}

screens.UNIT = 0.0254 -- ENT.Width and Height are in Garry's Mod's inches there and here
screens.MAX, screens.MAX_BYTES = 200, 60000 -- it has to fit into one net message

local function num(v, limit) return type(v) == 'number' and v == v and math.abs(v) <= limit end

function screens.nameOk(kind) return type(kind) == 'string' and #kind <= 40 and kind:match('^[a-z0-9_]+$') ~= nil end

-- the list out of its JSON, or nil and what is wrong. The text may come from a stranger's server
function screens.read(text)
  if type(text) ~= 'string' or #text > screens.MAX_BYTES then return nil, 'too long' end
  local ok, t = pcall(json.decode, text)
  if not ok or type(t) ~= 'table' or type(t.screens) ~= 'table' then return nil, 'not a list of screens' end
  if #t.screens > screens.MAX then return nil, 'too many screens' end
  for i, s in ipairs(t.screens) do
    if type(s) ~= 'table' or not screens.nameOk(s.kind) or type(s.at) ~= 'table' or not (num(s.at[1], 1e5) and num(s.at[2], 1e5) and num(s.at[3], 1e5))
      or not num(s.yaw, 720) or not (s.pitch == nil or num(s.pitch, 720)) or not (s.data == nil or type(s.data) == 'table') then
      return nil, 'screen ' .. i .. ' is not one'
    end
  end
  return t.screens
end

-- Runs a kind's file and gives its ENT table, or nil and why. globals: what the file sees beside Lua's own (client/screens.lua:
-- surface, draw, ...). Without them the file must stop at `if SERVER then return end`, after its size: as in Garry's Mod.
function screens.load(kind, globals)
  if not screens.nameOk(kind) then return nil, 'no such name' end
  local path = 'lua_screens/' .. kind .. '.lua'
  if not lovr.filesystem.isFile(path) then return nil, 'there is no ' .. path end
  local ENT = { Width = 128, Height = 128, Scale = 0.1 }
  local ok, chunk = pcall(lovr.filesystem.load, path)
  if not ok or not chunk then return nil, tostring(chunk) end
  local env = { ENT = ENT, SCREEN = {}, SERVER = not globals, CLIENT = globals ~= nil }
  setfenv(chunk, setmetatable(env, { __index = function(_, k)
    local v = globals and globals[k]
    if v == nil then v = _G[k] end
    return v
  end }))
  local ok2, err = xpcall(chunk, debug.traceback)
  if not ok2 then return nil, err end
  return ENT
end

-- a place's axes: right, up, and out of the picture
function screens.axes(s)
  local q = quat(math.rad(s.yaw), 0, 1, 0) * quat(math.rad(s.pitch or 0), 1, 0, 0)
  return q * vec3(1, 0, 0), q * vec3(0, 1, 0), q * vec3(0, 0, 1)
end

return screens
