-- Acts: Garry's Mod style "act <name>" emotes (act dance, act sit, act thumbsup, ...). The avatar plays a clip
-- retargeted from assets/animations/ual_clips.glb (client/anims.lua); everyone sees it. An act lasts until you move,
-- die or start another, and one-shot acts (punch, cast, pickup, ...) end by themselves.
-- Net: act (client -> server, string name, '' stops), act_state (server -> everyone, u16 id + string name, '' when
-- it stops), act_full (server -> joiner, u16 count then (u16 id, string name) x n).

acts = acts or {}
acts.current = acts.current or {} -- player id -> { name, t0 } (client) / name (server)

if SERVER then
  util.AddNetworkString('act')
  util.AddNetworkString('act_state')
  util.AddNetworkString('act_full')

  local last = {}
  local function set(p, name)
    if (acts.current[p.id] or '') == (name or '') then return end
    acts.current[p.id] = name ~= '' and name or nil
    net.Start('act_state')
    net.WriteUInt(p.id, 16)
    net.WriteString(name or '')
    net.Broadcast()
  end
  acts.Set = set

  net.Receive('act', function(len, ply)
    if not ply or not ply.ready then return end
    local name = net.ReadString()
    if #name > 16 or not name:match('^[a-z]*$') then return end
    -- at most 5 a second (stopping always goes through)
    local now = lovr.timer.getTime()
    if name ~= '' and last[ply.id] and now - last[ply.id] < 0.2 then return end
    last[ply.id] = now
    -- restarting the same act: stop it first so everyone restarts it from the beginning
    if name ~= '' and acts.current[ply.id] == name then set(ply, '') end
    set(ply, name)
  end)

  hook.Add('PlayerDeath', 'acts', function(victim) set(victim, '') end)
  hook.Add('PlayerDisconnected', 'acts', function(gone) last[gone.id] = nil set(gone, '') end)
  hook.Add('PlayerInitialSpawn', 'acts', function(p)
    local ids = {}
    for id in pairs(acts.current) do ids[#ids + 1] = id end
    net.Start('act_full')
    net.WriteUInt(#ids, 16)
    for _, id in ipairs(ids) do
      net.WriteUInt(id, 16)
      net.WriteString(acts.current[id])
    end
    net.Send(p)
  end)

elseif CLIENT then
  local cl = require 'client.game'
  local anims = require 'client.anims'

  local function apply(id, name)
    local act = name ~= '' and { name = name, t0 = lovr.timer.getTime() } or nil
    acts.current[id] = act
    local p = cl.players and cl.players[id]
    if p then p.act = act end
  end

  net.Receive('act_state', function()
    local id = net.ReadUInt(16)
    apply(id, net.ReadString())
  end)
  net.Receive('act_full', function()
    for _ = 1, net.ReadUInt(16) do
      local id = net.ReadUInt(16)
      apply(id, net.ReadString())
    end
  end)

  function acts.Start(name)
    net.Start('act')
    net.WriteString(name or '')
    net.SendToServer()
  end

  con.cmd('act', function(args)
    local name = (args[1] or ''):lower()
    if name == '' or not anims.has(name) then
      return con.print('act <name>: ' .. table.concat(anims.list(), ', ') .. ' (moving stops it)')
    end
    if cl.state ~= 'connected' then return con.print('act: not connected') end
    acts.Start(name)
  end, 'act <name>: play an emote everyone sees (act dance, act sit, act thumbsup, ...)')

  -- players that appear after their act started (the snapshot made the player later) get it then; your own act stops
  -- when you move, die, or it ends by itself
  hook.Add('Think', 'acts', function()
    if not cl.players then return end
    for id, act in pairs(acts.current) do
      local p = cl.players[id]
      if p and p.act ~= act then p.act = act end
    end
    local mine = cl.myId and acts.current[cl.myId]
    if mine and not mine.stopping then
      local pr = cl.pred
      local moving = pr and (pr.vx * pr.vx + pr.vz * pr.vz > 0.25 or not pr.onground)
      if moving or cl.dead or mine.done then
        mine.stopping = true
        acts.Start('')
      end
    end
  end)
end
