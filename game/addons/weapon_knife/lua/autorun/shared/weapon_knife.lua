-- weapon_knife: left click stabs (fast hitscan melee, same machinery as the crowbar: server authoritative,
-- lag compensated, headshots double); right click throws the knife: a real physics prop flies where you look
-- and tumbles end over end (props_hurt hurts whoever it strikes; anyone can physgun it afterwards).
-- Throwing spends one of the carried knives (max 5); a thrown knife that settles becomes a harmless ground
-- weapon again - walking over it, or E on it like any prop, puts it back in the carry.
-- Model: "Knife" by yd, CC0 (assets/models/knife.glb.json). Sounds: RPG Sound Pack by artisticdude, CC0
-- (assets/sounds/credits.json).

local proto = require 'shared.proto'
local util = require 'shared.util' -- su.viewDir (the global `util` belongs to the net library)
local pm = require 'shared.pmove'
local props = require 'shared.props'
local net = require 'shared.net'

local MODEL = 'addons/weapon_knife/assets/models/knife.glb'
local LENGTH = 0.30 -- meters, point to pommel
local throwSpeed = con.var({ name = 'knife_throw_speed', default = 26, min = 1, max = 60,
  help = 'm/s a thrown knife leaves the hand; very fast throws tunnel through thin floors' })
local tumbleSpin = con.var({ name = 'knife_tumble_spin', default = 0, min = 0, max = 30,
  help = 'rad/s a thrown knife tumbles end over end; Jolt LinearCast still tunnels long+thin bodies with high spin, so 0 is the reliable default' })
local THROW_DELAY = 1 -- seconds between throws
local THROW_LIFE = 120 -- thrown knives leave the world after this many seconds

-- the knife is also a world prop (tool gun spawner, thrown knives): registering the model from this
-- shared file keeps the model index list identical on server and clients, as snapshots need
props.add({ name = 'Knife', model = MODEL, size = LENGTH })

local model, center, scale -- view model
local lastThrow = {} -- server: player id -> time of the last throw

weapons.Register({
  name = 'weapon_knife', print = 'Knife', slot = 1, holdtype = 'pistol',
  damage = 30, delay = 0.4, range = 1.9, spread = 0, automatic = true, melee = true, force = 55,
  -- the swing (RPG Sound Pack battle/swing3), pitched a little each time
  swingsound = 'addons/weapon_knife/assets/sounds/knife_swing.wav', shootpitch = { 0.9, 1.3 },
  -- where a stab lands: ringing metal
  impactsounds = { 'addons/weapon_knife/assets/sounds/metal_small1.wav', 'addons/weapon_knife/assets/sounds/metal_small2.wav',
    'addons/weapon_knife/assets/sounds/metal_small3.wav' },

  OnCmd = function(p, cmd, dt, pressed, sv)
    if lovr.timer.getTime() - (p.dbgT or 0) > 1 then p.dbgT = lovr.timer.getTime()
      print(('knife oncmd: %s weapon=%s pressed=%d attack2=%d'):format(tostring(p.name), tostring(cmd.weapon), pressed or -1, bit.band(pressed or 0, proto.IN_ATTACK2))) end
    if bit.band(pressed, proto.IN_ATTACK2) == 0 then return end
    local now = lovr.timer.getTime()
    if lastThrow[p.id] and now - lastThrow[p.id] < THROW_DELAY then return end
    -- a throw spends one of the carried knives; none left means pick one up first
    if (p.knives or 1) <= 0 then return end
    lastThrow[p.id] = now

    -- spawn the knife in front of the eye, flying where you look
    local ox, oy, oz = pm.aimOrigin(p.state, cmd)
    local dx, dy, dz = util.viewDir(cmd.yaw, cmd.pitch)
    local mdl = props.model(MODEL, LENGTH)
    local pr = sv.spawnProp('model', nil, ox + dx * 0.55, oy + dy * 0.55, oz + dz * 0.55,
      { model = mdl, owner = p })
    if not pr then return end -- prop limit reached
    p.knives = (p.knives or 1) - 1
    print('knife dbg: throw, stock now ' .. p.knives)
    pr.knifeThrown = true
    local c = pr.collider
    -- a thin knife at throw speed moves more than its own length per tick: without continuous
    -- collision detection it tunnels straight through thin floors
    c:setContinuous(true)
    local spd = throwSpeed:num()
    c:setLinearVelocity(dx * spd, dy * spd, dz * spd)
    c:setAwake(true)
    -- thrown knives leave the world after THROW_LIFE seconds (the ideas list asks for it)
    timer.Simple(THROW_LIFE, function()
      if pr and not pr.removed and pr.collider and not pr.collider:isDestroyed() then
        SV.removeProp(pr)
      end
    end)
    -- tumble end over end: spin around the horizontal axis perpendicular to the flight
    local ax, az = -dz, dx
    local al = math.sqrt(ax * ax + az * az)
    if al < 0.01 then ax, az = 1, 0 else ax, az = ax / al, az / al end
    c:setAngularVelocity(ax * 0, 0, az * 0)

    net.Start('knife_throw')
    net.WriteUInt(p.id, 16)
    net.Broadcast()
  end,

  -- m: the hand, looking down -Z. The model's long side is its X axis: turn it to point forward.
  Draw = function(pass, m)
    if model == nil then
      local ok, mdl = pcall(lovr.graphics.newModel, MODEL)
      model = ok and mdl or false
      if model then
        local minx, maxx, miny, maxy, minz, maxz = model:getBoundingBox()
        center = { (minx + maxx) / 2, (miny + maxy) / 2, (minz + maxz) / 2 }
        scale = LENGTH / math.max(maxx - minx, maxy - miny, maxz - minz)
      end
    end
    if not model then
      pass:setColor(0.6, 0.62, 0.66)
      pass:box(mat4(m):translate(0, 0.08, -0.06):scale(0.02, 0.02, LENGTH))
      return
    end
    pass:setColor(0.68, 0.7, 0.74) -- steel; the glb material is a flat grey
    pass:draw(model, mat4(m):translate(0, 0.12, -0.08):rotate(0.85, 1, 0, 0):rotate(math.pi / 2, 0, 1, 0)
      :scale(scale):translate(-center[1], -center[2], -center[3]))
  end,

  -- a stab: recoil goes from 1 to 0 after each hit, the knife thrusts and comes back
  ViewOffset = function(m, bx, by, recoil)
    local s = math.sin(recoil * math.pi)
    m:translate(0.22 + bx - 0.05 * s, -0.20 + by, -0.34 - 0.24 * s)
    m:rotate(0.2 * s, 1, 0, 0)
    m:rotate(0.5 * s, 0, 0, 1)
  end,
})

if SERVER then
  local dbgT -- temporary probe timestamp
  net.AddNetworkString('knife_throw')
  hook.Add('PlayerDisconnected', 'weapon_knife', function(p) lastThrow[p.id] = nil end)

  -- knife stock: you carry up to MAX_STOCK thrown knives; throwing spends one, picking a settled
  -- one back up (walk over it, or E on it like any prop) returns it. A knife is "settled" once it
  -- has stood still for SETTLE_TIME; before that it is a lethal flying prop, after that harmless.
  local MAX_STOCK = 5
  local SETTLE_TIME = 0.5

  local function pickup(p, pr)
    print('knife dbg: pickup by ' .. tostring(p.name))
    p.knives = math.min(MAX_STOCK, (p.knives or 1) + 1)
    SV.removeProp(pr)
  end
  hook.Add('PropRemoved', 'weapon_knife_dbg', function(pr)
    if pr.knifeThrown then print('knife dbg: prop removed') end
  end)

  hook.Add('PlayerUse', 'weapon_knife', function(p, pr)
    if pr and pr.knifeThrown and pr.settledAt and lovr.timer.getTime() - pr.settledAt > SETTLE_TIME then
      pickup(p, pr)
      return true
    end
  end)

  hook.Add('Tick', 'weapon_knife', function()
    local now = lovr.timer.getTime()
    local dbgN = 0
    for i = #SV.props, 1, -1 do
      local pr = SV.props[i]
      if pr.knifeThrown then dbgN = dbgN + 1 end
    end
    if now - (dbgT or 0) > 1 then dbgT = now
      local px, py, pz, vx, vy, vz, cc = nil, nil, nil, nil, nil, nil, nil
      for i = 1, #SV.props do local pr = SV.props[i]; if pr.knifeThrown then px, py, pz = pr.collider:getPosition(); vx, vy, vz = pr.collider:getLinearVelocity(); cc = pr.collider.isContinuous and pr.collider:isContinuous() break end end
      local ks = {}
      for _, p in pairs(SV.players) do ks[#ks + 1] = tostring(p.name) .. '=' .. tostring(p.knives) end
      print(('knife srv: thrown props = %d, knives {%s}, first at %s %s %s vel %s %s %s ccd=%s'):format(dbgN, table.concat(ks, ','),
        tostring(px), tostring(py), tostring(pz), tostring(vx), tostring(vy), tostring(vz), tostring(cc))) end
    for i = #SV.props, 1, -1 do
      local pr = SV.props[i]
      if pr.knifeThrown and not pr.removed and pr.collider and not pr.collider:isDestroyed() then
        local vx, vy, vz = pr.collider:getLinearVelocity()
        if vx * vx + vy * vy + vz * vz < 0.25 then
          pr.settledAt = pr.settledAt or now
        else
          pr.settledAt = nil
        end
        -- walking over a settled knife returns it to whoever stands next to it
        if pr.settledAt and now - pr.settledAt > SETTLE_TIME then
          for _, p in pairs(SV.players) do
            if p.ready and not p.state.dead then
              local x, y, z = p.state.x, p.state.y, p.state.z
              local px, py, pz = pr.collider:getPosition()
              local dx, dz = x - px, z - pz
              if dx * dx + dz * dz < 1.44 and math.abs(y - py) < 2.5 then
                pickup(p, pr)
                break
              end
            end
          end
        end
      end
    end
  end)
end

if CLIENT then
  local cl = require 'client.game'
  local sounds = require 'client.sounds'

  -- the thrower's own knife leaving their hand: a whoosh (in the head for yourself, at the thrower
  -- for everyone else); the swing sound doubles as the throw sound
  net.Receive('knife_throw', function()
    local id = net.ReadUInt(16)
    local w = weapons.byName.weapon_knife
    if not w then return end
    local pitch = 0.95 + lovr.math.random() * 0.2
    if id == cl.myId then
      sounds.playFile(w.swingsound, nil, nil, nil, 0.7, pitch)
    else
      local p = cl.players[id]
      local x, y, z = p and cl.playerState(p)
      if x then sounds.playFile(w.swingsound, x, y + 1.2, z, 0.7, pitch)
      else sounds.playFile(w.swingsound, nil, nil, nil, 0.7, pitch) end
    end
  end)
end