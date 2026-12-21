-- aowl: Administration, Oversight, and World Logistics. Chat commands for admins (anyone may use most of them).
-- A command starts with !, / or . ("!goto bob", "/goto bob", ".goto bob"); the message still shows in chat.
--   !goto <name>   teleport behind that player
--   !goto x,y,z    teleport to those coordinates (meters; cl_showpos shows yours)
--   !bring <name>  bring that player to where you aim
--   !cleanup [name] remove that player's props and drawings (yours without a name; someone else's needs an admin:
--                   p.admin, set by a correct rcon_password). Hooks: CanCleanup(p, target) -> false refuses, true
--                   allows (default: your own, or you are an admin); PlayerCleanup(target, by) removes addons' things.
--                   A name that matches nobody online may be someone who left (FindLeftPlayer hook, addons/propowner):
--                   an admin cleans that up at once instead of waiting for sv_prop_autoremove
-- Names: an id, the exact name, or the start or any part of a name (case doesn't matter). A comma in a name is
-- written \, and a backslash \\ (commas separate arguments: aowl.split).
-- Addons add commands with aowl.AddCommand(name or { names }, function(p, argString, args) ... end, help).
-- The function may return false, 'reason' to tell the caller why it didn't work.
local pm = require 'shared.pmove'
local mutil = require 'shared.util' -- the game's (the global util is GMod's)

aowl = { commands = {} }

function aowl.AddCommand(names, fn, help)
  if type(names) == 'string' then names = { names } end
  for _, name in ipairs(names) do aowl.commands[name:lower()] = { fn = fn, help = help or '', name = names[1] } end
end

local function reply(p, text) if p.IsValid and p:IsValid() then p:ChatPrint(text) end end

-- the ground under x, z near height y (nil if there is none within the range)
local function groundBelow(x, y, z, up, down)
  local c, _, _, hy = SV.world:raycast(x, y + up, z, x, y - down, z, 'world prop')
  if c then return hy end
end

local function teleport(p, x, y, z)
  local s = p.state
  s.x, s.y, s.z = x, y, z
  s.vx, s.vy, s.vz = 0, 0, 0
  s.onground = false
  if SV.grab and SV.grab.stop then SV.grab.stop(p) end -- let go of what they carried
  hook.Run('PlayerTeleported', p, x, y, z)
end

-- split "a, b\,c, d\\e" on unescaped commas: { 'a', 'b,c', 'd\e' } (trimmed)
function aowl.split(s)
  local out, cur, i = {}, {}, 1
  while i <= #s do
    local c = s:sub(i, i)
    if c == '\\' and i < #s then
      cur[#cur + 1] = s:sub(i + 1, i + 1)
      i = i + 2
    else
      if c == ',' then
        out[#out + 1] = table.concat(cur):match('^%s*(.-)%s*$')
        cur = {}
      else
        cur[#cur + 1] = c
      end
      i = i + 1
    end
  end
  out[#out + 1] = table.concat(cur):match('^%s*(.-)%s*$')
  return out
end

-- a player name argument: escapes resolved, unescaped commas kept as they are
local function nameArg(q)
  return table.concat(aowl.split(q), ',')
end

local function findTarget(p, q)
  q = nameArg(q)
  if q == '' then return nil, 'Whom? Give a name' end
  local t = player.Find(q)
  if not t then return nil, 'No player matches "' .. q .. '"' end
  if not t.state or t.state.dead then return nil, t.name .. ' is dead' end
  return t
end

aowl.AddCommand('goto', function(p, q)
  -- coordinates
  local parts = aowl.split(q)
  if #parts == 3 and tonumber(parts[1]) and tonumber(parts[2]) and tonumber(parts[3]) then
    if p.state.dead then return false, 'You are dead' end
    local x, y, z = tonumber(parts[1]), tonumber(parts[2]), tonumber(parts[3])
    if math.abs(x) > 1e5 or math.abs(y) > 1e5 or math.abs(z) > 1e5 or x ~= x or y ~= y or z ~= z then
      return false, 'Those coordinates are too far away'
    end
    teleport(p, x, y, z)
    SV.chatAll(0, ('%s went to %.1f, %.1f, %.1f'):format(p.name, x, y, z))
    return
  end
  local t, why = findTarget(p, q)
  if not t then return false, why end
  if t == p then return false, 'You are already here' end
  if p.state.dead then return false, 'You are dead' end
  local s = t.state
  -- 1.2 m behind them, or as far as a wall allows, standing on the ground there
  local fx, _, fz = mutil.viewDir(t.yaw or 0, 0)
  local cy = s.y + 1
  local bx, bz = s.x - fx * 1.2, s.z - fz * 1.2
  local c, _, hx, _, hz = SV.world:raycast(s.x, cy, s.z, bx, cy, bz, 'world prop')
  if c then
    local d = math.sqrt((hx - s.x) ^ 2 + (hz - s.z) ^ 2)
    local k = math.max(0, d - pm.RADIUS - 0.05) / 1.2
    bx, bz = s.x - fx * 1.2 * k, s.z - fz * 1.2 * k
  end
  local gy = groundBelow(bx, s.y, bz, 1.5, 3) or s.y
  teleport(p, bx, gy + 0.05, bz)
  SV.chatAll(0, p.name .. ' went to ' .. t.name)
end, 'goto <name> or goto x,y,z: teleport to that player or those coordinates')

aowl.AddCommand('bring', function(p, q)
  local t, why = findTarget(p, q)
  if not t then return false, why end
  if p.state.dead then return false, 'You are dead' end
  local s = p.state
  local ox, oy, oz = s.x, s.y + pm.eye(s), s.z
  local dx, dy, dz = mutil.viewDir(p.yaw or 0, p.pitch or 0)
  local hit = SV.trace(p, { yaw = p.yaw or 0, pitch = p.pitch or 0 }, 200)
  local x, y, z
  if hit and hit.player ~= t then
    -- where you aim, pulled back out of walls; on top of what is there
    local back = pm.RADIUS + 0.1
    local d = math.max(0, hit.dist - back)
    x, y, z = ox + dx * d, oy + dy * d, oz + dz * d
  else
    x, y, z = ox + dx * 3, oy + dy * 3, oz + dz * 3 -- nothing in reach (or aiming at them): 3 m in front of you
  end
  local gy = groundBelow(x, y, z, 0.5, 100)
  teleport(t, x, (gy or y) + 0.05, z)
  SV.chatAll(0, p.name .. ' brought ' .. (t == p and 'themself' or t.name))
end, 'bring <name>: bring that player to where you aim')

aowl.AddCommand('cleanup', function(p, q)
  local t = p
  if q ~= '' then
    -- FindLeftPlayer(query): a player who left but whose things are still here (addons/propowner's grace)
    t = player.Find(nameArg(q)) or hook.Run('FindLeftPlayer', nameArg(q))
    if not t then return false, 'No player matches "' .. nameArg(q) .. '"' end
  end
  local allowed = hook.Run('CanCleanup', p, t)
  if allowed == nil then allowed = t == p or p.admin == true end
  if not allowed then return false, "Only admins can clean up someone else's things" end
  local n = 0
  for i = #SV.props, 1, -1 do
    local pr = SV.props[i]
    if pr and pr.owner == t then SV.removeProp(pr) n = n + 1 end
  end
  hook.Run('PlayerCleanup', t, p) -- the 3D pen's drawings and anything else an addon owns
  local whose = t == p and 'their things' or (t.name .. (t:IsValid() and '' or ' (left)') .. "'s things")
  SV.chatAll(0, ('%s cleaned up %s (%d prop(s))'):format(p.name, whose, n))
end, 'cleanup [name]: remove that player\'s props and drawings (yours without a name)')

-- "!cmd args", "/cmd args" or ".cmd args"; unknown commands are left alone (".. hello" is just chat)
hook.Add('PlayerSay', 'aowl', function(p, text)
  local name, rest = text:match('^[!/%.](%a+)(.*)$')
  if not name then return end
  local cmd = aowl.commands[name:lower()]
  if not cmd then return end
  if rest ~= '' and not rest:match('^%s') then return end
  local argString = rest:match('^%s*(.-)%s*$')
  local args = {}
  for a in argString:gmatch('%S+') do args[#args + 1] = a end
  -- after the message itself goes out, so the result shows under it
  timer.Simple(0, function()
    if not p:IsValid() then return end
    local ok, ret, why = pcall(cmd.fn, p, argString, args)
    if not ok then
      print('[aowl] ' .. cmd.name .. ' errored: ' .. tostring(ret))
      reply(p, cmd.name .. ': error (see the server log)')
    elseif ret == false then
      reply(p, why or ('usage: !' .. cmd.help))
    end
  end)
end)
