-- Bunny hopping as on Metastruct: every jump off the ground makes you faster, so hopping without a pause (see
-- autojump.lua) adds up; looking down while you jump turns speed into height, and then you may also bounce off walls.
-- A port of Metastruct's fast_addons/bunnyhop.lua (CapsAdmin, Python1320, SpiralP, Jule, Tenrys and others).
-- license not defined
--
-- The rule is in the Move hook, which the server and the client's prediction both run (shared/pmove.lua).
--
-- Convars (server, replicated): sv_superjump (how many times faster a jump makes you; 1: off), sv_maxvelocity (m/s).
-- Convars (client): bunny_hop_enabled, bunny_hop_bounce_off_walls.
-- Network: bhop (client -> server: bool enabled, bool walls), bhop_effect (server -> the others),
--   bhop_factor (server -> its player: their own factor, 0 for sv_superjump), bhop_seat (server -> its player: they
--   ride or sit, where the jump key does something else).
-- Server: SV.setSuperJump(p, factor or nil) gives one player another factor (GMod's ply:SetSuperJumpMultiplier).
local con = require 'shared.convar'
local pm = require 'shared.pmove'
local proto = require 'shared.proto'

local bhop = _G.bhop or {}
_G.bhop = bhop

local DOWN = 0.3 -- of the cube of how far down one looks (0 to 1): from 60 degrees on
local REACH = 1.62 -- metres to a wall to bounce off (BoundingRadius() * 2: 85 units)
local FACE = math.rad(89)

local function limit()
  pm.params.hopspeed = bhop.factorVar and bhop.factorVar:num() ~= 1 and bhop.fastVar and bhop.fastVar:num() or nil
end
bhop.factorVar = con.var({ name = 'sv_superjump', default = 1.5, min = 0.1, max = 5, flags = { replicated = true }, onchange = limit,
  help = 'Bunny hopping: each jump off the ground makes you this many times faster (1: off)' })
bhop.fastVar = con.var({ name = 'sv_maxvelocity', default = 190, min = 30, max = 300, flags = { replicated = true }, onchange = limit,
  help = 'Bunny hopping: how fast it can make you, m/s' })
limit()

if CLIENT then
  bhop.enabled = con.var({ name = 'bunny_hop_enabled', default = 1, flags = { archive = true },
    help = 'Jumping makes you faster and faster (where the server allows it)' })
  bhop.walls = con.var({ name = 'bunny_hop_bounce_off_walls', default = 0, flags = { archive = true },
    help = 'Jumping while you look down bounces you back from a wall ahead' })
end

-- factor, whether they bounce off walls. who: the server's player; nil: the local player
local function wishes(who)
  if who then
    if who.bot or not who.bhop or not who.bhop.enabled then return 1 end
    return who.superJump or bhop.factorVar:num(), who.bhop.walls
  end
  if not bhop.enabled or not bhop.enabled:bool() or not net.ids.bhop then return 1 end -- a server without this addon does not hop
  return bhop.factor or bhop.factorVar:num(), bhop.walls:bool()
end

-- how far down one looks, 0 to 1. In VR the command's pitch is the hand's; the head counts
local function lookingDown(cmd)
  local down = -(cmd.pitch or 0)
  if cmd.pose then
    down = -math.asin(math.max(-1, math.min(1, 2 * (cmd.pose[7] * cmd.pose[4] - cmd.pose[5] * cmd.pose[6]))))
  end
  return math.max(0, math.min(1, down / FACE))
end

hook.Add('Move', 'bunnyhop', function(who, s, cmd, world)
  s.hop = nil
  if not s.onground or s.jumpheld or bit.band(cmd.buttons, proto.IN_JUMP) == 0 then return end
  local factor, walls = wishes(who)
  if factor == 1 then return end
  s.vy = 0 -- a landing may leave the speed of the fall
  local was = math.sqrt(s.vx * s.vx + s.vy * s.vy + s.vz * s.vz)
  if was < 0.02 then return end
  local fast = pm.params.hopspeed or pm.params.maxspeed
  local now = math.min(was * factor, math.max(was, fast)) -- what one has already stays
  local vx, vy, vz = s.vx * now / was, s.vy * now / was, s.vz * now / was

  local down = lookingDown(cmd) ^ 3
  if down > DOWN then
    s.onground = false -- this is the jump
    s.jumpheld = true
    s.hop = { now / (fast / 4), s.x, s.y, s.z, 0, 1, 0 }
    vx, vz = vx * (1 - 0.5 * down), vz * (1 - 0.5 * down)
    vy = vy + now * 0.3 * down + pm.params.jumpspeed
    if walls and vx ~= 0 and vz ~= 0 then
      local v = math.sqrt(vx * vx + vy * vy + vz * vz)
      local k = REACH / v
      local frac, nx, ny, nz, _, px, py, pz = pm.cast(world, s.x, s.y + 0.05, s.z, vx * k, vy * k, vz * k, s.ducked)
      if frac < 1 and math.abs(ny) < 0.7 then
        local into = 2 * (nx * vx + ny * vy + nz * vz)
        vx, vy, vz = (vx - into * nx) * 1.1, (vy - into * ny) * 1.1, (vz - into * nz) * 1.1
        s.hop = { v / (fast / 4), px, py, pz, nx, ny, nz }
      end
    end
  end
  s.vx, s.vy, s.vz = vx, vy, vz
end)

if SERVER then
  util.AddNetworkString('bhop')
  util.AddNetworkString('bhop_effect')
  util.AddNetworkString('bhop_factor')
  util.AddNetworkString('bhop_seat')

  net.Receive('bhop', function(_, p) p.bhop = { enabled = net.ReadBool(), walls = net.ReadBool() } end)

  function SV.setSuperJump(p, factor)
    p.superJump = factor and math.max(0.1, math.min(5, factor)) or nil
    net.Start('bhop_factor')
    net.WriteFloat(p.superJump or 0)
    net.Send(p)
  end
  hook.Add('PlayerDeath', 'bunnyhop', function(p) if p.superJump then SV.setSuperJump(p, nil) end end)

  hook.Add('PlayerPostMove', 'bunnyhop', function(p)
    local e = p.state.hop
    if e then
      p.state.hop = nil
      for _, o in pairs(SV.players) do
        if o ~= p and o.ready and not o.bot and (o.state.x - e[2]) ^ 2 + (o.state.y - e[3]) ^ 2 + (o.state.z - e[4]) ^ 2 < 60 ^ 2 then
          net.Start('bhop_effect')
          for i = 1, 7 do net.WriteFloat(e[i]) end
          net.Send(o)
        end
      end
    end
    local seat = (p.vehicle or p.plane or p.sitting) and true or false
    if seat ~= (p.bhopSeat or false) and not p.bot then
      p.bhopSeat = seat
      net.Start('bhop_seat')
      net.WriteBool(seat)
      net.Send(p)
    end
  end)
end

if CLIENT then
  local cl = require 'client.game'
  local sounds = require 'client.sounds'
  local SND = 'addons/bunnyhop/assets/sounds/'
  local rnd = lovr.math.newRandomGenerator(4711)
  local function r(a, b) return a + (b - a) * rnd:random() end

  -- sparks: { x, y, z, vx, vy, vz, age, life }
  local sparks = {}
  local function effect(e, mine)
    local strong = math.max(0, math.min(e[1], 1))
    local x, y, z = e[2], e[3], e[4]
    if mine then x, y, z = nil, nil, nil end -- one's own: in the ears, not behind
    sounds.playFile(SND .. 'hop' .. rnd:random(1, 3) .. '.ogg', x, y, z, math.max(0.05, strong * 0.5), math.max(0.7, math.min(3 * strong, 1.5)))
    sounds.playFile(SND .. 'thud.ogg', x, y, z, strong)
    for _ = 1, math.ceil(6 + 24 * strong) do
      if #sparks >= 400 then break end
      local v = 2 + 5 * strong
      sparks[#sparks + 1] = { e[2], e[3] + 0.03, e[4], e[5] * r(0.3, 1) * v + r(-1, 1) * v * 0.6,
        e[6] * r(0.3, 1) * v + r(-0.2, 1) * v * 0.4, e[7] * r(0.3, 1) * v + r(-1, 1) * v * 0.6, 0, r(0.15, 0.45) }
    end
  end

  net.Receive('bhop_effect', function()
    local e = {}
    for i = 1, 7 do e[i] = net.ReadFloat() end
    effect(e, false)
  end)
  net.Receive('bhop_factor', function()
    local f = net.ReadFloat()
    bhop.factor = f > 0 and f or nil
  end)
  net.Receive('bhop_seat', function() bhop.seat = net.ReadBool() end)

  local told
  local function forget() told, bhop.factor, bhop.seat = nil, nil, nil end
  hook.Add('ClientDisconnected', 'bunnyhop', forget)
  -- moves that were done again leave theirs, which was seen and heard already
  hook.Add('CreateMove', 'bunnyhop', function() if cl.pred then cl.pred.hop = nil end end)
  hook.Add('Tick', 'bunnyhop', function() -- once for every move, never for those done again
    local want = (bhop.enabled:bool() and 1 or 0) + (bhop.walls:bool() and 2 or 0)
    if told ~= want and net.ids.bhop then
      told = want
      net.Start('bhop')
      net.WriteBool(bhop.enabled:bool())
      net.WriteBool(bhop.walls:bool())
      net.SendToServer()
    end
    local e = cl.pred and cl.pred.hop
    if e then
      cl.pred.hop = nil
      effect(e, true)
    end
  end)

  hook.Add('Think', 'bunnyhop', function()
    local dt = lovr.timer.getDelta()
    for i = #sparks, 1, -1 do
      local p = sparks[i]
      p[7] = p[7] + dt
      if p[7] > p[8] then
        sparks[i] = sparks[#sparks]
        sparks[#sparks] = nil
      else
        p[5] = p[5] - 9 * dt
        p[1], p[2], p[3] = p[1] + p[4] * dt, p[2] + p[5] * dt, p[3] + p[6] * dt
      end
    end
  end)

  local function draw(pass)
    if #sparks == 0 then return end
    pass:setShader()
    for _, p in ipairs(sparks) do
      local left = 1 - p[7] / p[8]
      pass:setColor(1, 0.55 + 0.4 * left, 0.2 + 0.6 * left, left)
      pass:line(p[1], p[2], p[3], p[1] - p[4] * 0.03, p[2] - p[5] * 0.03, p[3] - p[6] * 0.03)
    end
    pass:setColor(1, 1, 1)
  end
  hook.Add('PostDrawOpaque', 'bunnyhop', draw)
  hook.Add('DrawReflectedEffects', 'bunnyhop', draw)
end
