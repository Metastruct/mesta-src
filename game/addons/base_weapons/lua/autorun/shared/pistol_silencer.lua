-- Silencer: right-click (+attack2) with the pistol toggles its suppressor; everyone sees the model swap
-- and hears the muffled, slightly delayed shot. One shared file; the `if SERVER` / `elseif CLIENT`
-- blocks hold the two realms.
--
-- The client never asks: the server sees every usercmd, so the pistol weapon def's OnCmd notices the
-- IN_ATTACK2 edge itself (runCmd hands it the pressed buttons, carrying already masked them out) and
-- calls silencer.Toggle. Rate limited to 4 toggles a second per player.
-- Net: silencer_state (server -> everyone, u16 id + bool), silencer_full (server -> joiner, u16 count
-- then (u16 id, bool) x n -- every state in the table is on, the bool keeps the two messages alike).

silencer = silencer or {}
silencer.states = silencer.states or {} -- player id -> true, in both realms

if SERVER then
  ---------------------------------------------------------------------------
  -- server
  ---------------------------------------------------------------------------
  net.AddNetworkString('silencer_state')
  net.AddNetworkString('silencer_full')

  local last = {} -- player id -> time of the last accepted toggle (rate limit)

  -- authoritative setter: remembers the state and tells everyone about the change
  function silencer.Toggle(p)
    if not p then return false end
    local now = lovr.timer.getTime()
    if last[p.id] and now - last[p.id] < 0.25 then return false end -- flooding: drop silently
    last[p.id] = now
    local on = not silencer.states[p.id]
    if on then silencer.states[p.id] = true else silencer.states[p.id] = nil end
    net.Start('silencer_state')
    net.WriteUInt(p.id, 16)
    net.WriteBool(on)
    net.Broadcast()
    return true
  end

  hook.Add('PlayerDisconnected', 'pistol_silencer', function(gone)
    last[gone.id] = nil
    silencer.states[gone.id] = nil
  end)

  hook.Add('PlayerInitialSpawn', 'pistol_silencer', function(p)
    -- the joiner learns who has a silencer in one message
    local ids = {}
    for id in pairs(silencer.states) do ids[#ids + 1] = id end
    table.sort(ids)
    net.Start('silencer_full')
    net.WriteUInt(#ids, 16)
    for _, id in ipairs(ids) do
      net.WriteUInt(id, 16)
      net.WriteBool(true)
    end
    net.Send(p)
  end)

elseif CLIENT then
  ---------------------------------------------------------------------------
  -- client
  ---------------------------------------------------------------------------
  local cl = require 'client.game'

  function silencer.IsOn(id) return silencer.states[id] == true end

  net.Receive('silencer_state', function()
    local id = net.ReadUInt(16)
    if net.ReadBool() then silencer.states[id] = true else silencer.states[id] = nil end
  end)

  net.Receive('silencer_full', function()
    local t = silencer.states
    for k in pairs(t) do t[k] = nil end
    for _ = 1, net.ReadUInt(16) do
      local id = net.ReadUInt(16)
      if net.ReadBool() then t[id] = true end
    end
  end)

  -- forget a player that left (cl.events.playerLeft fires from the S_PLAYERLEAVE handler)
  local prevLeft = cl.events.playerLeft
  cl.events.playerLeft = function(id, x, y, z)
    silencer.states[id] = nil
    if prevLeft then return prevLeft(id, x, y, z) end
  end
end