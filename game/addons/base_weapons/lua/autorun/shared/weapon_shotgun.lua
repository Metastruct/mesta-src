-- Shotgun: pump-action scattergun. Every trigger pull throws w.pellets hitscan pellets (the server's
-- fire() loops over them, each with its own spread), so it is a wall of damage up close and useless
-- past its short range. Slow cycle, tube magazine, pump sound on reload. The view model is procedural
-- boxes (no sampled model yet); sounds are synthesized by tools/gen_weap_sounds.py (CC0).
weapons.Register({
  name = 'shotgun', print = 'Shotgun', slot = 3, holdtype = 'pistol',
  damage = 9, pellets = 8, delay = 0.95, range = 55, spread = 0.055, automatic = false,
  clip = 6, ammo = 24, reload = 2.6,
  -- "shotgun_shot.ogg" / "shotgun_pump.ogg": synthesized by the project (tools/gen_weap_sounds.py, CC0)
  shootsound = 'addons/base_weapons/assets/sounds/shotgun_shot.ogg', shootpitch = { 0.94, 1.06 },
  reloadsound = 'addons/base_weapons/assets/sounds/shotgun_pump.ogg', reloadsounddelay = 0.15,
  -- played where a pellet lands (OwlStorm / Ashe Kirk, CC0; the same files as the pistol's impacts)
  impactsounds = { 'addons/base_weapons/assets/sounds/impact1.ogg', 'addons/base_weapons/assets/sounds/impact2.ogg',
    'addons/base_weapons/assets/sounds/impact3.ogg' },
  muzzle = { 0, 0.03, -0.62 },

  -- m: the hand, looking down -Z. Procedural pump: receiver, barrel over a tube magazine, wooden
  -- pump grip and stock, a sight bead at the muzzle.
  Draw = function(pass, m)
    pass:setColor(0.16, 0.16, 0.18) -- blued steel
    pass:box(mat4(m):translate(0, 0, -0.10):scale(0.055, 0.085, 0.26))     -- receiver
    pass:box(mat4(m):translate(0, 0.03, -0.40):scale(0.028, 0.028, 0.42)) -- barrel
    pass:box(mat4(m):translate(0, -0.015, -0.36):scale(0.024, 0.024, 0.34)) -- tube magazine
    pass:setColor(0.30, 0.20, 0.12) -- wood
    pass:box(mat4(m):translate(0, -0.02, -0.30):scale(0.046, 0.046, 0.13)) -- pump grip
    pass:box(mat4(m):translate(0, -0.035, 0.07):rotate(-0.12, 1, 0, 0):scale(0.042, 0.075, 0.20)) -- stock
    pass:setColor(0.55, 0.55, 0.6)
    pass:box(mat4(m):translate(0, 0.05, -0.60):scale(0.008, 0.01, 0.008)) -- sight bead
  end,

  ViewOffset = function(m, bx, by, recoil)
    m:translate(0.16 + bx, -0.155 + by + recoil * 0.03, -0.34 + recoil * 0.09):rotate(recoil * 0.3, 1, 0, 0)
  end,
})