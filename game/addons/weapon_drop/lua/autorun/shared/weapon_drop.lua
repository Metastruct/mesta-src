-- weapon_drop: G (the console command "drop", or !drop) throws down what you hold. Until you have it again you are without
-- it: it is in no slot, and the server takes your hands instead. Step away and walk over it to take it back. Anybody else who is without
-- that weapon can take it too. You have yours again after weapon_drop.LIFE seconds at the latest, at once when it is gone in
-- any other way, and everything when you respawn.
--
-- Server: weapon_drop.drop(p) -> prop | nil, why. Hooks: CanDropWeapon(p, weapon) -> false refuses;
-- WeaponDropped(p, weapon, prop); WeaponPickedUp(p, weapon, prop).
-- Net: weapon_drop (client -> server) nothing; weapon_drop_prop (server -> all) u16 prop, str weapon ('' = no longer one);
-- weapon_drop_gone (server -> that player) u8 count, str weapon x n: what they are without.
local pm = require 'shared.pmove'

weapon_drop = {
  LIFE = 120,  -- seconds on the ground
  NEAR = 0.9,  -- meters: walking over it
  AT_ONCE = 1, -- seconds until it can be taken, so that it does not come straight back
  props = {},  -- prop id -> weapon name (client: what the server said)
}
local BOX = { 0.1, 0.16, 0.42 }

local function shape(pr)
  local s = pr.collider and not pr.collider:isDestroyed() and pr.collider:getShape()
  if s and s.setDimensions then s:setDimensions(BOX[1], BOX[2], BOX[3]) end
end

if SERVER then
  util.AddNetworkString('weapon_drop')
  util.AddNetworkString('weapon_drop_prop')
  util.AddNetworkString('weapon_drop_gone')

  local lying = {} -- prop -> { weapon =, by =, since = }

  local function tell(p)
    local names = {}
    for id in pairs(p.weaponsGone or {}) do names[#names + 1] = weapons.byId[id].name end
    net.Start('weapon_drop_gone')
    net.WriteUInt(#names, 8)
    for _, n in ipairs(names) do net.WriteString(n) end
    net.Send(p)
  end
  local function give(p, w)
    if not p.weaponsGone or not p.weaponsGone[w.id] then return end
    p.weaponsGone[w.id] = nil
    if not p.bot then tell(p) end
  end

  function weapon_drop.drop(p)
    local w = weapons.byId[p.weapon]
    if not p.state or p.state.dead then return nil, 'You are dead' end
    if p.held then require('server.grab').stop(p) end
    if not w or w.name == 'hands' or (p.weaponsGone and p.weaponsGone[w.id]) then return nil end
    if hook.Run('CanDropWeapon', p, w) == false then return nil end
    local s = p.state
    local ex, ey, ez = s.x, s.y + pm.eye(s) - 0.25, s.z
    local dx, dy, dz = require('shared.util').viewDir(p.yaw or 0, math.max(-0.6, math.min(0.6, p.pitch or 0)))
    -- half a meter ahead, or as far as a wall lets it
    local ahead = 0.55
    local c, _, hx, hy, hz = SV.world:raycast(ex, ey, ez, ex + dx * 0.9, ey + dy * 0.9, ez + dz * 0.9, 'world prop')
    if c then ahead = math.max(0, math.min(ahead, math.sqrt((hx - ex) ^ 2 + (hy - ey) ^ 2 + (hz - ez) ^ 2) - 0.3)) end
    local pr, err = SV.spawnProp('crate', 0.3, ex + dx * ahead, ey + dy * ahead, ez + dz * ahead, {})
    if not pr then return nil, err end
    shape(pr)
    pr.collider:setMass(3)
    pr.collider:setOrientation(p.yaw or 0, 0, 1, 0)
    pr.collider:setLinearVelocity(s.vx + dx * 3.5, s.vy + dy * 3.5 + 1, s.vz + dz * 3.5)
    pr.collider:setAngularVelocity(dz * -4, 1, dx * 4)
    pr.printName = w.print
    pr.droppedWeapon = w.name
    pr.hurtless = true -- who runs would run into their own
    lying[pr] = { weapon = w, by = p, since = SV.time }
    weapon_drop.props[pr.id] = w.name
    p.weaponsGone = p.weaponsGone or {}
    p.weaponsGone[w.id] = true
    lying[pr].gone = p.weaponsGone -- another table once they respawned
    p.weapon = weapons.byName.hands.id
    if not p.bot then tell(p) end
    net.Start('weapon_drop_prop') net.WriteUInt(pr.id, 16) net.WriteString(w.name) net.Broadcast()
    hook.Run('WeaponDropped', p, w, pr)
    return pr
  end

  local function ask(p)
    if not p or not p.ready or (p.dropAt and SV.time < p.dropAt) then return end
    p.dropAt = SV.time + 0.25
    local pr, why = weapon_drop.drop(p)
    if not pr and why then SV.notify(p, why, 'error') end
  end
  net.Receive('weapon_drop', function(_, p) ask(p) end)
  timer.Simple(0, function()
    if aowl then aowl.AddCommand('drop', function(p) ask(p) end, 'drop: throw down what you hold (G)') end
  end)

  -- what one is without is not in the hand, whatever the client says
  hook.Add('StartCommand', 'weapon_drop', function(p, cmd)
    if p.weaponsGone and p.weaponsGone[cmd.weapon] then cmd.weapon = weapons.byName.hands.id end
  end)

  hook.Add('PropRemoved', 'weapon_drop', function(pr)
    local l = lying[pr]
    if not l then return end
    lying[pr] = nil
    weapon_drop.props[pr.id] = nil
    net.Start('weapon_drop_prop') net.WriteUInt(pr.id, 16) net.WriteString('') net.Broadcast()
    if l.taken == l.by then return end
    if not l.taken then return give(l.by, l.weapon) end
    timer.Simple(weapon_drop.LIFE, function() if l.by:IsValid() and l.by.weaponsGone == l.gone then give(l.by, l.weapon) end end) -- somebody else has it: a new one, later
  end)

  hook.Add('PlayerSpawn', 'weapon_drop', function(p)
    if not p.weaponsGone or not next(p.weaponsGone) then return end
    p.weaponsGone = {}
    if not p.bot then tell(p) end
    -- nothing of theirs lies around then
    local old = {}
    for pr, l in pairs(lying) do if l.by == p then old[#old + 1] = pr end end
    for _, pr in ipairs(old) do SV.removeProp(pr) end
  end)

  hook.Add('PlayerInitialSpawn', 'weapon_drop', function(p)
    for pr, l in pairs(lying) do
      net.Start('weapon_drop_prop') net.WriteUInt(pr.id, 16) net.WriteString(l.weapon.name) net.Send(p)
    end
  end)

  hook.Add('Tick', 'weapon_drop', function()
    if not next(lying) then return end
    local done
    for pr, l in pairs(lying) do
      if SV.time > l.since + weapon_drop.LIFE then
        done = done or {} done[#done + 1] = pr
      elseif not pr.heldBy and SV.time > l.since + weapon_drop.AT_ONCE and not pr.collider:isDestroyed() then
        local x, y, z = pr.collider:getPosition()
        for _, p in pairs(SV.players) do
          local s = p.state
          local near = s and (s.x - x) ^ 2 + (s.z - z) ^ 2 < weapon_drop.NEAR ^ 2
          if p == l.by and not near then l.away = true end -- it may have landed at their feet: first they step away
          if p.ready and near and not s.dead and p.weaponsGone and p.weaponsGone[l.weapon.id] and (p ~= l.by or l.away) and y > s.y - 0.4 and y < s.y + pm.HEIGHT then
            l.taken = p
            give(p, l.weapon)
            SV.notify(p, 'You have the ' .. l.weapon.print .. ' again', 'hint')
            hook.Run('WeaponPickedUp', p, l.weapon, pr)
            done = done or {} done[#done + 1] = pr
            break
          end
        end
      end
    end
    for _, pr in ipairs(done or {}) do SV.removeProp(pr) end
  end)
end

if CLIENT then
  local cl = require 'client.game'
  local view = require 'client.view'

  con.cmd('drop', function()
    if cl.state ~= 'connected' or cl.dead then return end
    net.Start('weapon_drop') net.SendToServer()
  end, 'Throw down what you hold (G, as long as that key is bound to nothing else)')

  net.Receive('weapon_drop_prop', function()
    local id, name = net.ReadUInt(16), net.ReadString()
    weapon_drop.props[id] = name ~= '' and name or nil
  end)
  net.Receive('weapon_drop_gone', function()
    local gone = {}
    for _ = 1, net.ReadUInt(8) do
      local w = weapons.byName[net.ReadString()]
      if w then gone[w.id] = true end
    end
    weapons.setGone(gone)
    -- the open list counts places, and they are others now
    local hud = require 'client.hud'
    if hud.closeSelector then hud.closeSelector() end
  end)

  hook.Add('Think', 'weapon_drop', function()
    if cl.state ~= 'connected' then
      if next(weapons.gone) then weapons.setGone({}) end
      if next(weapon_drop.props) then weapon_drop.props = {} end
      return
    end
    if weapons.gone[cl.weapon] then
      cl.weapon = weapons.byName.hands.id
      if require('client.hud').closeSelector then require('client.hud').closeSelector() end
    end
    for id in pairs(weapon_drop.props) do
      local pr = cl.props[id]
      if pr and not pr.weaponDrawn then
        pr.weaponDrawn, pr.customDraw = true, true
        shape(pr)
      end
    end
    for id, pr in pairs(cl.props) do
      if pr.weaponDrawn and not weapon_drop.props[id] then pr.weaponDrawn, pr.customDraw = nil, nil end
    end
  end)

  hook.Add('DrawProp', 'weapon_drop', function(pass, pr, x, y, z, q)
    local w = weapons.byName[weapon_drop.props[pr.id] or '']
    if not w or not w.Draw then return end
    pass:setColor(1, 1, 1)
    w.Draw(pass, mat4(x, y, z, q), 0, false)
    pass:setColor(1, 1, 1)
  end)
end
