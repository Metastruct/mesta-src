-- Crowbar: melee. Hits whatever is within reach of the crosshair (server authoritative, lag compensated, the
-- same hit test as the pistol with a short range). Hold the button to keep swinging. No ammo.
-- Model: "Crowbar" by Clint Bellanger, CC0 (assets/models/crowbar.glb.json).
local MODEL = 'addons/base_weapons/assets/models/crowbar.glb'
local LENGTH = 0.62 -- meters, handle to hook

local model, center, scale

weapons.Register({
  name = 'crowbar', print = 'Crowbar', slot = 1, pos = 1, holdtype = 'pistol',
  damage = 25, delay = 0.45, range = 1.8, spread = 0, automatic = true, melee = true, force = 40,
  -- played where a swing lands (OwlStorm / Ashe Kirk, CC0; the same files as the pistol's impacts)
  impactsounds = { 'addons/base_weapons/assets/sounds/impact1.ogg', 'addons/base_weapons/assets/sounds/impact2.ogg',
    'addons/base_weapons/assets/sounds/impact3.ogg' },
  -- every swing (Nightflame on Freesound, CC0), a little higher or lower each time
  swingsound = 'addons/base_weapons/assets/sounds/crowbar_swing.ogg', shootpitch = { 0.85, 1.25 },

  -- m: the hand, looking down -Z. The model's long side is its X axis: turn it to point forward and up.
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
      pass:setColor(0.55, 0.1, 0.1)
      pass:box(mat4(m):translate(0, 0.1, -0.05):rotate(0.5, 1, 0, 0):scale(0.025, 0.025, LENGTH))
      return
    end
    pass:setColor(0.75, 0.16, 0.12) -- the classic red crowbar
    pass:draw(model, mat4(m):translate(0, 0.12, -0.08):rotate(0.85, 1, 0, 0):rotate(math.pi / 2, 0, 1, 0)
      :scale(scale):translate(-center[1], -center[2], -center[3]))
  end,

  -- a swing: recoil goes from 1 to 0 after each hit, the crowbar chops down and comes back
  ViewOffset = function(m, bx, by, recoil)
    local s = math.sin(recoil * math.pi)
    m:translate(0.28 + bx - 0.1 * s, -0.26 + by, -0.38)
    m:rotate(-1.2 * s, 1, 0, 0)
    m:rotate(0.5 * s, 0, 0, 1)
  end,
})
