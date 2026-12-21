-- Server-side bots: fake players that wander around until someone shoots them, then turn, walk toward the
-- attacker and shoot back with the pistol. They lose interest when the target dies, leaves, gets out of range
-- or stays out of sight for a while.
-- +use on a bot cycles it: stand still facing you -> follow you -> back to normal (the server runs the
-- PlayerUsed hook when E is pressed on a player; see also the player_use addon). One bot spawns on startup
-- (bot_default).
--   bot_add [count] [name]    bot_kick [name|all]
--   bot_range 60   bot_accuracy 0.035 (aim wobble, radians)   bot_reaction 0.35 (seconds)   bot_turnspeed 7 (rad/s)
--   bot_default 1: bots to spawn when the server starts (0 disables)
-- A bot answers each +use with a line in local chat, also spoken (tts); after 5 answers in a row it stops talking
-- to that player until they leave it alone for 30 seconds.
local proto = require 'shared.proto'
local util = require 'shared.util'
local pm = require 'shared.pmove'

local sv = SV
local range = con.var({ name = 'bot_range', default = 60, help = 'Bots forget targets farther than this (meters)' })
local accuracy = con.var({ name = 'bot_accuracy', default = 0.035, help = 'Bot aim wobble in radians (bigger misses more)' })
local reaction = con.var({ name = 'bot_reaction', default = 0.35, help = 'Seconds before a bot fires back' })
local turnspeed = con.var({ name = 'bot_turnspeed', default = 7, help = 'How fast bots turn, radians per second' })
local botDefault = con.var({ name = 'bot_default', default = 1, min = 0, max = 16,
  help = 'Bots to spawn when the server starts (0 disables)' })

local brains = setmetatable({}, { __mode = 'k' })
local function brain(p)
  local b = brains[p]
  if not b then
    b = { yaw = lovr.math.random() * math.pi * 2, pitch = 0, nextWander = 0, walk = false, strafe = 1,
      nextStrafe = 0, aimYaw = 0, aimPitch = 0, nextAim = 0, stuck = 0, tick = 0 }
    brains[p] = b
  end
  return b
end

local function angleDiff(a, b) return (a - b + math.pi) % (2 * math.pi) - math.pi end
local function approach(cur, want, max)
  local d = angleDiff(want, cur)
  return cur + util.clamp(d, -max, max)
end

-- What a bot says when +used into each mode: spoken (addons/tts) and written to local chat (addons/localchat).
local LINES = {
  stand = { 'Okay, I will wait here.', 'Standing by.', 'Sure, I will stay put.' },
  follow = { 'Right behind you.', 'Lead the way.', 'Following you.' },
  wander = { 'I will go look around.', 'See you later.', 'Off I go.' },
}
local SPAM_LINES = 5 -- a bot answers someone at most this many times in a row...
local SPAM_QUIET = 30 -- ...then ignores them until they leave it alone for this many seconds

local function say(bot, b, user, kind)
  local last = b.saidTo and b.saidTo[user]
  if not last or sv.time - last.time > SPAM_QUIET then last = { count = 0 } end
  last.time = sv.time
  last.count = last.count + 1
  b.saidTo = b.saidTo or setmetatable({}, { __mode = 'k' })
  b.saidTo[user] = last
  if last.count > SPAM_LINES then return end
  local text = last.count == SPAM_LINES and 'Okay, that is enough. I am not talking to you any more.'
    or LINES[kind][lovr.math.random(#LINES[kind])]
  if _G.localchat and localchat.Send then localchat.Send(bot, text) end
  if _G.espeak and espeak.Speak then espeak.Speak(bot, text) end
end

-- +use on a bot cycles it: stand still facing you -> follow you -> back to normal
hook.Add('PlayerUsed', 'bots', function(user, target)
  if not target.bot or not target.ready or target.state.dead then return end
  local b = brain(target)
  if not b.mode then b.mode = 'stand' elseif b.mode == 'stand' then b.mode = 'follow' else b.mode = nil end
  b.user = user
  b.target = nil -- the mode replaces combat
  say(target, b, user, b.mode or 'wander')
end)

con.cmd('bot_add', function(args)
  local n = math.min(tonumber(args[1]) or 1, 16)
  if not sv.world then
    -- server.cfg / +bot_add on the command line run before the level loads: try again on the first tick
    timer.Simple(0, function() con.exec('bot_add ' .. table.concat(args, ' ')) end)
    return
  end
  for i = 1, n do
    local p, err = sv.addBot(args[2] and (n > 1 and args[2] .. i or args[2]) or nil)
    if not p then con.print('bot_add: ' .. err) break end
  end
end, 'bot_add [count] [name]: add server-side bots (they fight back when shot)')

con.cmd('bot_kick', function(args)
  local q = (args[1] or 'all'):lower()
  local list = {}
  for _, p in pairs(sv.players) do
    if p.bot and (q == 'all' or p.name:lower():find(q, 1, true)) then list[#list + 1] = p end
  end
  for _, p in ipairs(list) do sv.removePlayer(p) end
  con.printf('kicked %d bot(s)', #list)
end, 'bot_kick [name|all]')

hook.Add('PlayerHurt', 'bots', function(victim, attacker)
  if not victim.bot or not attacker or attacker == victim then return end
  local b = brain(victim)
  if b.target ~= attacker then
    b.target = attacker
    b.fireAt = sv.time + reaction:num()
  end
  b.lastSeen = sv.time
end)

hook.Add('PlayerDeath', 'bots', function(victim)
  for p, b in pairs(brains) do
    if b.target == victim or p == victim then b.target = nil end
  end
end)

hook.Add('PlayerDisconnected', 'bots', function(gone)
  for _, b in pairs(brains) do if b.target == gone then b.target = nil end end
end)

local function visible(ax, ay, az, bx, by, bz)
  return sv.world:raycast(ax, ay, az, bx, by, bz, 'world prop') == nil
end

local function think(p, dt)
  local b = brain(p)
  local s = p.state
  local buttons, forward, side = 0, 0, 0
  local weapon = weapons.byName.hands.id
  b.tick = b.tick + 1

  if s.dead then
    b.target = nil
    b.mode, b.user = nil, nil
    if p.respawnAt and sv.time >= p.respawnAt + 1 and b.tick % 2 == 0 then buttons = proto.IN_JUMP end
  else
    local t = b.target
    if t and (not sv.players[t.id] or not t.ready or t.state.dead) then t, b.target = nil, nil end
    -- a +use mode ends when its user goes away or dies
    if b.mode then
      local u = b.user
      if not u or not sv.players[u.id] or not u.ready or u.state.dead then b.mode, b.user = nil, nil end
    end
    local ex, ey, ez = s.x, s.y + pm.eye(s), s.z
    if b.mode then
      -- stand: face the user and hold still; follow: walk over and keep a few meters, facing them
      local u = b.user
      local us = u.state
      local dx, dy, dz = us.x - ex, (us.y + pm.eye(us)) - ey, us.z - ez
      local flat = math.sqrt(dx * dx + dz * dz)
      local step = turnspeed:num() * dt
      b.yaw = approach(b.yaw, math.atan2(-dx, -dz), step)
      b.pitch = util.clamp(b.pitch + util.clamp(math.atan2(dy, math.max(0.1, flat)) - b.pitch, -step, step), -1.5, 1.5)
      weapon = weapons.byName.hands.id -- empty hands: stand and follow, no fighting
      if b.mode == 'follow' and flat > 3 then forward = 1 end
    elseif t then
      local ts = t.state
      local dx, dy, dz = ts.x - ex, ts.y + 1.2 - ey, ts.z - ez
      local flat = math.sqrt(dx * dx + dz * dz)
      local dist = math.sqrt(flat * flat + dy * dy)
      local seen = visible(ex, ey, ez, ts.x, ts.y + pm.eye(ts), ts.z)
      if seen then b.lastSeen = sv.time end
      if dist > range:num() or sv.time - (b.lastSeen or 0) > 12 then
        b.target = nil
      else
        -- aim (with a wobble that changes now and then), turning at a limited speed
        if sv.time >= b.nextAim then
          local a = accuracy:num()
          b.aimYaw, b.aimPitch = (lovr.math.random() - .5) * 2 * a, (lovr.math.random() - .5) * 2 * a
          b.nextAim = sv.time + 0.3 + lovr.math.random() * 0.4
        end
        local wantYaw = math.atan2(-dx, -dz) + b.aimYaw
        local wantPitch = math.atan2(dy, flat) + b.aimPitch
        local step = turnspeed:num() * dt
        b.yaw = approach(b.yaw, wantYaw, step)
        b.pitch = util.clamp(b.pitch + util.clamp(wantPitch - b.pitch, -step, step), -1.5, 1.5)
        local onTarget = math.abs(angleDiff(wantYaw, b.yaw)) < 0.06 and math.abs(wantPitch - b.pitch) < 0.06
        local pistol = weapons.byName.pistol
        weapon = pistol and pistol.id or weapon
        -- close in, keep a little distance, strafe
        if dist > 8 or not seen then forward = 1 elseif dist < 3 then forward = -1 end
        if sv.time >= b.nextStrafe then
          b.strafe = lovr.math.random() < 0.5 and -1 or 1
          b.nextStrafe = sv.time + 0.6 + lovr.math.random() * 1.2
        end
        if seen and dist < 25 then side = b.strafe * 0.8 end
        -- semi-automatic: press on every other tick while lined up
        if seen and onTarget and sv.time >= (b.fireAt or 0) and b.tick % 2 == 0 then
          buttons = bit.bor(buttons, proto.IN_ATTACK)
        end
      end
    end
    if not b.target and not b.mode then
      -- wander: walk a bit in some direction, stop, look around
      if sv.time >= b.nextWander then
        b.walk = lovr.math.random() < 0.6
        b.wanderYaw = b.yaw + (lovr.math.random() - .5) * math.pi * 1.5
        b.nextWander = sv.time + 2 + lovr.math.random() * 3
      end
      b.yaw = approach(b.yaw, b.wanderYaw or b.yaw, 2 * dt)
      b.pitch = b.pitch * 0.95
      if b.walk then forward = 0.6 end
    end
    -- stuck against something: jump and turn away
    local speed = math.sqrt(s.vx * s.vx + s.vz * s.vz)
    if forward ~= 0 and speed < 0.5 and s.onground then b.stuck = b.stuck + dt else b.stuck = 0 end
    if b.stuck > 0.4 then
      buttons = bit.bor(buttons, proto.IN_JUMP)
      if not b.target then b.wanderYaw = b.yaw + math.pi * (0.5 + lovr.math.random()) end
      b.stuck = 0
    end
  end

  p.lastSeq = p.lastSeq + 1
  p.cmds[#p.cmds + 1] = {
    seq = p.lastSeq, buttons = buttons, yaw = b.yaw % (2 * math.pi), pitch = b.pitch,
    forward = forward, side = side, weapon = weapon, viewTick = 0, mousex = 0, mousey = 0, wheel = 0,
  }
end

local defaultSpawned = false
hook.Add('Tick', 'bots', function(dt)
  if not defaultSpawned and sv.world then
    defaultSpawned = true -- once per server start: the startup bots (bot_default)
    for _ = 1, botDefault:int() do
      local p, err = sv.addBot()
      if not p then con.print('bot_add: ' .. err) break end
    end
  end
  for _, p in pairs(sv.players) do
    if p.bot and p.ready then
      local ok, err = pcall(think, p, dt)
      if not ok then ErrorNoHalt('bot ' .. p.name .. ': ' .. tostring(err)) end
    end
  end
end)
