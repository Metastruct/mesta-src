-- Local chat: "/lo <text>" (also !lo, .lo, /local) is heard only by players near the speaker.
-- The server filters by distance (sv_localchat_range, replicated so clients can show who is in
-- range while typing); the line goes over the net library (no proto bump) and shows in the log in
-- teal, not as a speech bubble. Range 0 means everyone hears it.

local localchat = {}
_G.localchat = localchat

local net = require 'shared.net'

if SERVER then
  net.AddNetworkString('local_chat')

  local rangeVar = con.var({
    name = 'sv_localchat_range', default = 15, min = 0,
    flags = { replicated = true },
    help = 'Local chat range in meters (0 = everyone hears /l)'
  })
  localchat.rangeVar = rangeVar

  -- localchat.Send(p, text): p says text in local chat (players within range hear it); bots use this too
  function localchat.Send(p, rest)
    local range = rangeVar:num()
    local list = { p } -- the speaker hears themselves
    if range > 0 then
      local px, py, pz = p.state.x, p.state.y, p.state.z
      for _, o in pairs(SV.players) do
        if o ~= p and o.ready then
          local dx, dy, dz = o.state.x - px, o.state.y - py, o.state.z - pz
          if dx * dx + dy * dy + dz * dz <= range * range then list[#list + 1] = o end
        end
      end
    else
      for _, o in pairs(SV.players) do
        if o ~= p and o.ready then list[#list + 1] = o end
      end
    end
    net.Start('local_chat')
    net.WriteUInt(p.id, 16)
    net.WriteString(rest)
    net.Send(list)
  end

  hook.Add('PlayerSay', 'localchat', function(p, text)
    -- the word is checked plainly (Lua patterns have no alternation); admin's remote-lua commands
    -- own the words "l" and "lm", so local chat uses "lo" / "local" instead
    local word = text:match('^[!/%.]([%a]+)')
    if not word or not (word == 'lo' or word == 'local') then return end
    local rest = text:match('^[!/%.]' .. word .. '%s+(.+)$')
    if not rest then return end
    localchat.Send(p, rest)
    return '' -- keep the command out of the public chat
  end)

elseif CLIENT then
  local cl = require 'client.game'

  net.Receive('local_chat', function()
    local id = net.ReadUInt(16)
    local text = net.ReadString()
    local p = cl.players[id]
    cl.chatLocalChat(p and p.name or ('#' .. tostring(id)), text, (id == cl.myId and cl.dead) or (p and p.dead))
  end)

  -- who would hear a /l right now (for the hint the HUD shows while you type one)
  function localchat.inRange()
    local range = con.vars.sv_localchat_range
    range = range and range:num() or 15
    local view = require 'client.view'
    local cx, cy, cz = view.camera()
    local names = {}
    for id, p in pairs(cl.players) do
      if id ~= cl.myId and p.rx then
        local dx, dy, dz = p.rx - cx, p.ry - cy, p.rz - cz
        if dx * dx + dy * dy + dz * dz <= range * range then
          names[#names + 1] = tostring(p.name or ('#' .. id))
        end
      end
    end
    table.sort(names)
    return names
  end
end

return localchat