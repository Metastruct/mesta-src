-- Prop protection (after the GMod addon prop_owner_protect): your props are yours. Other players can't grab, move,
-- freeze or unfreeze them with the physics gun, use the tool gun on them (remove, weld, rope, no-collide, text...)
-- or push them by shooting them, unless you allow it. The map's own props ("world") can't be tooled or removed by
-- anyone, but anyone may still pick them up and move them. E (+use: doors, the radio, seats, cars) works on
-- everything, and so does carrying by hand unless propprotect_hands is 1. Admins (p.admin: a correct rcon_password
-- in game) may touch everything. A player who left keeps their protection while their props wait for them
-- (addons/propowner).
--
-- Allowing others (chat, or the console command pp with the same words):
--   !pp                    what you allow
--   !pp friend <name>      that player may touch your things (friends are kept by name and address: they stay
--                          friends when they reconnect; not bots, at most 64)        !pp unfriend <name>
--   !pp physgun            everyone may move your things (physics gun, hands, shots), but not use tools on them
--   !pp all                everyone may touch your things      !pp none: only you and your friends again
--   !pp friends            who your friends are
-- Convars (server): propprotect_enabled 1, propprotect_map_protect 1 (the map's props are safe from tools),
--   propprotect_hands 0 (1: carrying by hand counts as touching).
--
-- Rules (shared, also used by the headless tests): propprotect.decide(p, owner, how, cfg) -> allowed, why
--   how: 'physgun' (grab, move, freeze), 'unfreeze', 'pickup' (carry by hand), 'damage' (a shot pushes it),
--        'tool' (any tool but the spawner, measure and pen), 'use' (always allowed)
--   owner: the prop's owner (prop.owner: a player table, also the old table of one who left) or nil for the map's;
--   cfg: { enabled =, map =, hands = } (the convars). why: 'world' or 'owner' when refused.
-- Server: propprotect.CanTouch(p, prop, how) -> allowed, why (with the convars); the server refuses through the hooks
--   PhysgunPickup, AllowPlayerPickup (server/grab.lua), CanPlayerUnfreeze (addons/physgun), CanTool
--   (addons/toolgun), CanDamageProp (shots, server/main.lua), and tells the player "That belongs to <name>".
--   Settings live in p.pp = { all =, physgun =, friends = { { name =, ip = }, ... } } and follow a player who
--   comes back in time (addons/propowner).
-- Client: propprotect.canTouch(prop, how, mode) -> false when the server would refuse (the owner tag turns red).
-- Net: propprotect (server -> client, sent when it changes): u8 flags (1 enabled, 2 you may touch everything,
--      4 map props protected), u16 n + n x u16 owner keys whose things you may touch, u16 m + m x u16 owner keys
--      whose things you may only move. propprotect_cmd (client -> server): string, the words after "pp".
--      propprotect_req (client -> server, empty): resend the state (the addon arrived by download).
local propprotect = {}
_G.propprotect = propprotect

local MOVES = { physgun = true, unfreeze = true, pickup = true, damage = true }
propprotect.MOVES = MOVES
-- tools that don't change the prop they are aimed at
local FREE_TOOLS = { spawn = true, measure = true, pen = true }
propprotect.FREE_TOOLS = FREE_TOOLS

local function same(a, b)
  if propowner and propowner.sameOwner then return propowner.sameOwner(a, b) end
  return a.name == b.name and a.ip == b.ip
end

function propprotect.isFriend(owner, p)
  local s = owner.pp
  if not s or not s.friends then return false end
  for _, f in ipairs(s.friends) do if same(p, f) then return true end end
  return false
end

-- may player p do `how` to a prop owned by owner (nil: the map's)?
function propprotect.decide(p, owner, how, cfg)
  if not cfg.enabled or how == 'use' then return true end
  if how == 'pickup' and not cfg.hands then return true end
  if p.admin then return true end
  if not owner then
    if not cfg.map or MOVES[how] then return true end
    return false, 'world'
  end
  if owner == p then return true end
  local s = owner.pp
  if s and (s.all or (s.physgun and MOVES[how])) then return true end
  if propprotect.isFriend(owner, p) then return true end
  return false, 'owner'
end

if SERVER then
  util.AddNetworkString('propprotect')
  util.AddNetworkString('propprotect_cmd')
  util.AddNetworkString('propprotect_req')

  local enabled = con.var({ name = 'propprotect_enabled', default = 1,
    help = "Players can't touch each other's props unless the owner allows it (!pp)" })
  local mapProtect = con.var({ name = 'propprotect_map_protect', default = 1,
    help = "The map's props can't be removed or tooled (they can still be moved)" })
  local hands = con.var({ name = 'propprotect_hands', default = 0,
    help = "1: carrying someone else's prop by hand (E) needs their permission too" })

  local function cfg() return { enabled = enabled:bool(), map = mapProtect:bool(), hands = hands:bool() } end
  propprotect.cfg = cfg

  function propprotect.CanTouch(p, pr, how)
    return propprotect.decide(p, pr.owner, how, cfg())
  end

  local function ownerName(owner)
    if not owner then return 'the map' end
    return tostring(owner.name) .. (owner.IsValid and not owner:IsValid() and ' (left)' or '')
  end

  -- "That belongs to <name>", at most once a second and a half per player
  local lastNotice = setmetatable({}, { __mode = 'k' })
  local function refuse(p, pr, why)
    local t = lovr.timer.getTime()
    if lastNotice[p] and t - lastNotice[p] < 1.5 then return end
    lastNotice[p] = t
    SV.notify(p, why == 'world' and 'That is part of the map' or ('That belongs to ' .. ownerName(pr.owner)), 'error')
  end

  local function check(p, pr, how, quiet)
    if type(p) ~= 'table' or type(pr) ~= 'table' then return end
    local ok, why = propprotect.CanTouch(p, pr, how)
    if ok then return end
    if not quiet then refuse(p, pr, why) end
    return false
  end

  hook.Add('PhysgunPickup', 'propprotect', function(p, pr) return check(p, pr, 'physgun') end)
  hook.Add('AllowPlayerPickup', 'propprotect', function(p, pr) return check(p, pr, 'pickup') end)
  hook.Add('CanPlayerUnfreeze', 'propprotect', function(p, pr) return check(p, pr, 'unfreeze') end)
  hook.Add('CanDamageProp', 'propprotect', function(p, pr) return check(p, pr, 'damage', true) end)
  hook.Add('CanTool', 'propprotect', function(p, hit, mode)
    if not hit or not hit.prop or FREE_TOOLS[mode] then return end
    return check(p, hit.prop, 'tool')
  end)

  ---------------------------------------------------------------------------
  -- settings: !pp
  ---------------------------------------------------------------------------
  local MAX_FRIENDS = 64
  propprotect.MAX_FRIENDS = MAX_FRIENDS

  local function settingsOf(p)
    p.pp = p.pp or {}
    p.pp.friends = p.pp.friends or {}
    return p.pp
  end

  local function describe(s)
    local mode = s.all and 'everyone may touch your things'
      or s.physgun and 'everyone may move your things (no tools)'
      or 'only you and your friends may touch your things'
    local names = {}
    for _, f in ipairs(s.friends or {}) do names[#names + 1] = f.name end
    return mode .. (#names > 0 and ('; friends: ' .. table.concat(names, ', ')) or '; no friends set')
  end

  -- run "pp <words>" for p; returns the reply
  function propprotect.command(p, line)
    line = tostring(line or ''):match('^%s*(.-)%s*$')
    local sub, rest = line:match('^(%S*)%s*(.-)$')
    sub = (sub or ''):lower()
    local s = settingsOf(p)
    if sub == '' or sub == 'status' then
      return 'Prop protection' .. (enabled:bool() and '' or ' (off on this server)') .. ': ' .. describe(s)
    elseif sub == 'friends' then
      return describe(s)
    elseif sub == 'friend' or sub == 'add' then
      local t = rest ~= '' and player.Find(rest)
      if not t then return 'No player matches "' .. rest .. '"' end
      if t == p then return 'You can always touch your own things' end
      -- a bot is nobody's "same player" (propowner.sameOwner), so a friend entry would never match one
      if t.bot then return "Bots can't be friends" end
      if not propprotect.isFriend(p, t) then
        if #s.friends >= MAX_FRIENDS then
          return ('You have %d friends already (the most): !pp unfriend <name> first'):format(#s.friends)
        end
        s.friends[#s.friends + 1] = { name = t.name, ip = t.ip }
        if t.ready and not t.bot then SV.notify(t, p.name .. ' lets you touch their things', 'hint') end
      end
      return t.name .. ' may touch your things now'
    elseif sub == 'unfriend' or sub == 'remove' then
      if rest == '' then return 'usage: !pp unfriend <name>' end
      local t = player.Find(rest)
      local l = rest:lower()
      local n = 0
      for i = #s.friends, 1, -1 do
        local f = s.friends[i]
        if (t and same(t, f)) or (not t and f.name:lower():find(l, 1, true)) then table.remove(s.friends, i) n = n + 1 end
      end
      if n == 0 then return 'No friend of yours matches "' .. rest .. '"' end
      return 'Removed ' .. n .. ' friend(s): ' .. describe(s)
    elseif sub == 'all' then
      s.all, s.physgun = true, nil
      return 'Everyone may touch your things now (!pp none undoes it)'
    elseif sub == 'physgun' or sub == 'move' then
      s.all, s.physgun = nil, true
      return 'Everyone may move your things now, but not use tools on them (!pp none undoes it)'
    elseif sub == 'none' then
      s.all, s.physgun, s.friends = nil, nil, {}
      return 'Only you may touch your things now'
    end
    return 'usage: !pp [friend <name> | unfriend <name> | physgun | all | none | friends]'
  end

  local function register()
    if not aowl then return end
    aowl.AddCommand('pp', function(p, q) p:ChatPrint(propprotect.command(p, q)) end,
      'pp [friend <name> | unfriend <name> | physgun | all | none]: who may touch your props')
  end
  if aowl then register() else timer.Simple(0, register) end

  local lastCmd = setmetatable({}, { __mode = 'k' })
  net.Receive('propprotect_cmd', function(_, p)
    if type(p) ~= 'table' or not p.ready then return end
    local line = net.ReadString():sub(1, 200)
    local t = lovr.timer.getTime()
    if lastCmd[p] and t - lastCmd[p] < 0.3 then return end
    lastCmd[p] = t
    p:ChatPrint(propprotect.command(p, line))
  end)

  ---------------------------------------------------------------------------
  -- what each client may touch, for its owner tag (resent when it changes; checked twice a second)
  ---------------------------------------------------------------------------
  local sentSig = setmetatable({}, { __mode = 'k' })
  net.Receive('propprotect_req', function(_, p) if type(p) == 'table' then sentSig[p] = nil end end)

  local function keyOf(o) return propowner and propowner.keyOf(o) or o.id end
  local nextCheck = 0
  hook.Add('Tick', 'propprotect', function()
    local t = lovr.timer.getTime()
    if t < nextCheck then return end
    nextCheck = t + 0.5
    local c = cfg()
    local owners = {}
    for _, o in pairs(SV.players) do owners[#owners + 1] = o end
    for _, rec in ipairs(propowner and propowner.left or {}) do owners[#owners + 1] = rec.player end
    for _, p in pairs(SV.players) do
      if p.ready and not p.bot then
        local full, move = {}, {}
        local flags = (c.enabled and 1 or 0) + (p.admin and 2 or 0) + (c.map and 4 or 0)
        if c.enabled and not p.admin then
          for _, o in ipairs(owners) do
            if o ~= p then
              if propprotect.decide(p, o, 'tool', c) then full[#full + 1] = keyOf(o)
              elseif propprotect.decide(p, o, 'physgun', c) then move[#move + 1] = keyOf(o) end
            end
          end
        end
        table.sort(full)
        table.sort(move)
        local sig = flags .. ':' .. table.concat(full, ',') .. ':' .. table.concat(move, ',')
        if sentSig[p] ~= sig then
          sentSig[p] = sig
          net.Start('propprotect')
          net.WriteUInt(flags, 8)
          net.WriteUInt(#full, 16)
          for _, k in ipairs(full) do net.WriteUInt(k, 16) end
          net.WriteUInt(#move, 16)
          for _, k in ipairs(move) do net.WriteUInt(k, 16) end
          net.Send(p)
        end
      end
    end
  end)
  return
end

if not CLIENT then return end

local cl = require 'client.game'

local state -- nil until the server says (then nothing is shown as protected)
net.Receive('propprotect', function()
  local flags = net.ReadUInt(8)
  local full, move = {}, {}
  for _ = 1, net.ReadUInt(16) do full[net.ReadUInt(16)] = true end
  for _ = 1, net.ReadUInt(16) do move[net.ReadUInt(16)] = true end
  state = { enabled = bit.band(flags, 1) ~= 0, bypass = bit.band(flags, 2) ~= 0, map = bit.band(flags, 4) ~= 0,
    full = full, move = move }
  propprotect.state = state
end)

-- false when the server would refuse `how` (and the tool `mode`) on this prop
function propprotect.canTouch(pr, how, mode)
  if not state or not state.enabled or state.bypass or how == 'use' then return true end
  if how == 'tool' and FREE_TOOLS[mode] then return true end
  local key = propowner and propowner.ownerOf(pr)
  if not key then return not state.map or MOVES[how] == true end
  if key == cl.myId or state.full[key] then return true end
  return MOVES[how] == true and state.move[key] == true
end

con.cmd('pp', function(args, str)
  net.Start('propprotect_cmd')
  net.WriteString(str or table.concat(args or {}, ' '))
  net.SendToServer()
end, 'Prop protection: pp [friend <name> | unfriend <name> | physgun | all | none | friends]')

-- downloaded while connected: the state sent at our spawn went unheard
if cl.state == 'connected' and net.ids['propprotect_req'] then
  pcall(function() net.Start('propprotect_req') net.SendToServer() end)
end
