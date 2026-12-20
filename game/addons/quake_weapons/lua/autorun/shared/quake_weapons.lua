-- LibreQuake demo weapons: nailgun, rocket launcher and thunderbolt. The user asked for a
-- "gauss gun / nail gun / RPG" quality demo; Quake 1 has no gauss gun (that is an Unreal weapon),
-- so the thunderbolt (the lightning gun) stands in as the energy weapon - see questions.json.
--
-- View models are the Quake 1 MDLs from the LibreQuake repack (BSD-3), converted to glTF by
-- tools/mdl2glb.py; shot sounds are the original Quake 1 wavs converted to OGG (credits json next
-- to each file). The MDLs arrive with the barrel along +X and up along +Z; Draw rotates the barrel
-- to -Z (the game's view-model convention) and puts the back-bottom of the bounding box at the hand.
--
-- Firing is the framework's hitscan path (server authoritative): the rocket launcher is a hitscan
-- with a heavy prop push rather than a projectile rocket, and the thunderbolt a fast hitscan - demo
-- scope, combat tuning is a follow-up (status.json librequake-import). All three sit in slot 5 (the
-- empty slot): the selector bucket (key 5 / wheel) cycles them, the wheel also cycles every slot.
local models, grips, scales = {}, {}, {}

-- loads a model once and measures it: scale from the longest side against a target length in meters,
-- grip at the back-bottom of the bounding box (barrel +X, up +Z in the converted model space)
local function load(path, length)
  if models[path] == nil then
    local ok, mdl = pcall(lovr.graphics.newModel, path)
    models[path] = ok and mdl or false
    if mdl then
      local minx, maxx, miny, maxy, minz, maxz = mdl:getBoundingBox()
      local span = math.max(maxx - minx, maxy - miny, maxz - minz)
      scales[path] = length / span
      grips[path] = { minx + 0.12 * (maxx - minx), (miny + maxy) / 2, minz + 0.3 * (maxz - minz) }
    end
  end
  return models[path]
end

-- Draw for a converted Quake view model: rotate the barrel (+X) to -Z, scale to the target length,
-- put the grip at the hand; fills in the weapon's muzzle (barrel tip) on first load
local function viewDraw(def, path, length)
  return function(pass, m)
    local mdl = load(path, length)
    if not mdl then
      pass:setColor(0.3, 0.3, 0.33)
      pass:box(mat4(m):translate(0, 0, -0.2):scale(0.05, 0.06, 0.3))
      return
    end
    if not def.muzzle then
      local minx, maxx = mdl:getBoundingBox()
      def.muzzle = { 0, 0, -(maxx - grips[path][1]) * scales[path] }
    end
    local s, g = scales[path], grips[path]
    pass:setColor(1, 1, 1)
    pass:draw(mdl, mat4(m):rotate(math.pi / 2, 0, 1, 0):scale(s):translate(-g[1], -g[2], -g[3]))
  end
end

local SND = 'addons/quake_weapons/assets/sounds/'
local MDL = 'addons/quake_weapons/assets/models/'

local nailgun = {
  name = 'nailgun', print = 'Nailgun', slot = 5, holdtype = 'pistol',
  damage = 8, delay = 0.11, automatic = true, range = 250, spread = 0.006,
  clip = 50, ammo = 100, reload = 0.9,
  -- the Quake 1 nailgun shot (weapons/rocket1i.wav in the source repack)
  shootsound = SND .. 'nailgun_shot.ogg',
  impactsounds = { SND .. 'nail_impact.ogg' },
}
nailgun.Draw = viewDraw(nailgun, MDL .. 'nailgun.glb', 0.5)
function nailgun.ViewOffset(m, bx, by, recoil)
  m:translate(0.16 + bx, -0.15 + by + recoil * 0.02, -0.34 + recoil * 0.05):rotate(recoil * 0.2, 1, 0, 0)
end
weapons.Register(nailgun)

local rocket = {
  name = 'rocket_launcher', print = 'Rocket Launcher', slot = 5, holdtype = 'pistol',
  damage = 100, delay = 0.9, automatic = false, range = 300, spread = 0.004,
  clip = 4, ammo = 12, reload = 1.8, force = 80,
  -- the Quake 1 rocket launcher shot (weapons/sgun1.wav in the source repack)
  shootsound = SND .. 'rocket_shot.ogg',
  impactsounds = { SND .. 'rocket_explosion.ogg' },
}
rocket.Draw = viewDraw(rocket, MDL .. 'rocket_launcher.glb', 0.75)
function rocket.ViewOffset(m, bx, by, recoil)
  m:translate(0.16 + bx, -0.16 + by + recoil * 0.03, -0.36 + recoil * 0.08):rotate(recoil * 0.3, 1, 0, 0)
end
weapons.Register(rocket)

local thunder = {
  name = 'thunderbolt', print = 'Thunderbolt', slot = 5, holdtype = 'pistol',
  damage = 15, delay = 0.12, automatic = true, range = 400, spread = 0.002,
  clip = 50, ammo = 100, reload = 0.7,
  -- the Quake 1 lightning gun shot (weapons/lhit.wav in the source repack)
  shootsound = SND .. 'thunderbolt_shot.ogg',
}
thunder.Draw = viewDraw(thunder, MDL .. 'thunderbolt.glb', 0.55)
function thunder.ViewOffset(m, bx, by, recoil)
  m:translate(0.16 + bx, -0.15 + by + recoil * 0.02, -0.34 + recoil * 0.05):rotate(recoil * 0.2, 1, 0, 0)
end
weapons.Register(thunder)