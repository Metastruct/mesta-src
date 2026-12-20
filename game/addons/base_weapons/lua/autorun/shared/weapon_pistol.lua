-- Pistol: semi-automatic hitscan, server authoritative (lag compensated) damage. Clicking fires as fast as
-- every 0.18 s; holding the button keeps firing every 0.3 s. Right-click (+attack2) toggles the silencer
-- (pistol_silencer.lua): the model swaps between its two variants and shots turn muffled + delayed.
-- Model: "Two Pistols" by mrpoly, CC0 (assets/models/pistol.glb.json).
local proto = require 'shared.proto'

local PLAIN = 'addons/base_weapons/assets/models/pistol.glb'
local SILENCED = 'addons/base_weapons/assets/models/pistol_silenced.glb'
local LENGTH = 0.21 -- meters, muzzle to grip; the plain variant's longest side sets the scale for both

local models, grip, scale, plainSpan = {}, {}, nil, nil

-- loads a model once; the scale comes from the plain variant (the silencer adds real length, so both
-- variants share one scale and keep their proportions). The grip is the back-bottom of each variant's
-- bounding box, but its depth uses the PLAIN variant's length for both: the silenced file is only longer
-- at the front (the tube), so measuring the grip against its own longer box would shift the gun
-- forward/backward every time the silencer is toggled.
local function load(path)
  if models[path] == nil then
    local ok, mdl = pcall(lovr.graphics.newModel, path)
    models[path] = ok and mdl or false
    if mdl then
      local minx, maxx, miny, maxy, minz, maxz = mdl:getBoundingBox()
      if path == PLAIN then
        plainSpan = maxz - minz
        scale = LENGTH / math.max(maxx - minx, maxy - miny, maxz - minz)
      end
      grip[path] = { (minx + maxx) / 2, miny + 0.3 * (maxy - miny), maxz - 0.12 * (plainSpan or (maxz - minz)) }
    end
  end
  return models[path]
end

weapons.Register({
  name = 'pistol', print = 'Pistol', slot = 2, pos = 2, holdtype = 'pistol',
  damage = 20, delay = 0.18, holddelay = 0.3, range = 300, spread = 0.008, automatic = false,
  clip = 12, ammo = 96, reload = 1.4,
  -- "9mm pistol shot" by michorvath (Freesound, CC0)
  shootsound = 'addons/base_weapons/assets/sounds/pistol_shot.ogg', shootpitch = { 0.95, 1.05 },
  -- suppressed shot: the same recording, pitched down and low-passed (pistol_shot_silenced.ogg.json),
  -- played silencedshootdelay s after the trigger pull while the silencer is on
  silencer = true,
  silencedshootsound = 'addons/base_weapons/assets/sounds/pistol_shot_silenced.ogg', silencedshootdelay = 0.07,
  -- the slide racking (The Free Firearm Sound Library, CC0), played as soon as reload is pressed
  reloadsound = 'addons/base_weapons/assets/sounds/pistol_slide.ogg', reloadsounddelay = 0,
  -- played at random where a shot lands (OwlStorm / Ashe Kirk, CC0)
  impactsounds = { 'addons/base_weapons/assets/sounds/impact1.ogg', 'addons/base_weapons/assets/sounds/impact2.ogg',
    'addons/base_weapons/assets/sounds/impact3.ogg' },
  muzzle = { 0, 0.06, -0.185 },

  -- server side only: right-click toggles the silencer (runCmd masks IN_ATTACK2 while carrying, so
  -- dropping a carried prop never reaches here)
  OnCmd = function(p, cmd, dt, pressed, sv)
    if silencer and bit.band(pressed, proto.IN_ATTACK2) ~= 0 then silencer.Toggle(p) end
  end,

  -- m: the hand, looking down -Z. pid: the holder's player id (nil where unknown). The model's barrel
  -- points along -Z with +Y up, so it needs no rotation: scale it and put the grip (back-bottom of its
  -- bounding box) at the hand's origin. The silenced variant swaps in while the silencer is on.
  Draw = function(pass, m, pid)
    load(PLAIN) -- first, so the scale is measured from the plain variant
    local path = PLAIN
    if silencer and pid and silencer.states[pid] then path = SILENCED end
    local model = load(path)
    if not (model and scale) then
      -- plain boxes if the model could not be loaded
      pass:setColor(0.15, 0.15, 0.17)
      pass:box(mat4(m):translate(0, 0.02, -0.1):scale(0.035, 0.05, 0.2))
      pass:setColor(0.22, 0.2, 0.2)
      pass:box(mat4(m):translate(0, -0.05, -0.02):rotate(-0.25, 1, 0, 0):scale(0.03, 0.11, 0.045))
      pass:setColor(0.5, 0.5, 0.55)
      pass:box(mat4(m):translate(0, 0.045, -0.1):scale(0.025, 0.008, 0.19))
      return
    end
    local g = grip[path]
    pass:setColor(0.3, 0.3, 0.33) -- dark gunmetal, like the old procedural slide
    pass:draw(model, mat4(m):scale(scale):translate(-g[1], -g[2], -g[3]))
  end,

  ViewOffset = function(m, bx, by, recoil)
    m:translate(0.17 + bx, -0.16 + by + recoil * 0.02, -0.32 + recoil * 0.06):rotate(recoil * 0.25, 1, 0, 0)
  end,
})