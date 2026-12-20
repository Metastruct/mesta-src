-- weapon_knife: left click stabs (fast hitscan melee, same machinery as the crowbar: server authoritative,
-- lag compensated, headshots double); right click throws the knife: a real physics prop flies where you look
-- and tumbles end over end (props_hurt hurts whoever it strikes; anyone can physgun it afterwards).
-- Model: "Knife" by yd, CC0 (assets/models/knife.glb.json). Sounds: RPG Sound Pack by artisticdude, CC0
-- (assets/sounds/credits.json).

local proto = require 'shared.proto'
local util = require 'shared.util' -- su.viewDir (the global `util` belongs to the net library)
local pm = require 'shared.pmove'
local props = require 'shared.props'
local net = require 'shared.net'

local MODEL = 'addons/weapon_knife/assets/models/knife.glb'
local LENGTH = 0.30 -- meters, point to pommel
local THROW_SPEED = 26 -- m/s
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
    if bit.band(pressed, proto.IN_ATTACK2) == 0 then return end
    local now = lovr.timer.getTime()
    if lastThrow[p.id] and now - lastThrow[p.id] < THROW_DELAY then return end
    lastThrow[p.id] = now

    -- spawn the knife in front of the eye, flying where you look
    local ox, oy, oz = pm.aimOrigin(p.state, cmd)
    local dx, dy, dz = util.viewDir(cmd.yaw, cmd.pitch)
    local mdl = props.model(MODEL, LENGTH)
    local pr = sv.spawnProp('model', nil, ox + dx * 0.55, oy + dy * 0.55, oz + dz * 0.55,
      { model = mdl, owner = p })
    if not pr then return end -- prop limit reached
    local c = pr.collider
    c:setLinearVelocity(dx * THROW_SPEED, dy * THROW_SPEED, dz * THROW_SPEED)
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
    c:setAngularVelocity(ax * 18, 0, az * 18)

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
  net.AddNetworkString('knife_throw')
  hook.Add('PlayerDisconnected', 'weapon_knife', function(p) lastThrow[p.id] = nil end)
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