-- Pistol: semi-automatic hitscan, server authoritative (lag compensated) damage. Clicking fires as fast as
-- every 0.18 s; holding the button keeps firing every 0.3 s.
weapons.Register({
  name = 'pistol', print = 'Pistol', slot = 2, pos = 2, holdtype = 'pistol',
  damage = 20, delay = 0.18, holddelay = 0.3, range = 300, spread = 0.008, automatic = false,
  clip = 12, ammo = 96, reload = 1.4,
  -- "9mm pistol shot" by michorvath (Freesound, CC0)
  shootsound = 'addons/base_weapons/assets/sounds/pistol_shot.ogg', shootpitch = { 0.95, 1.05 },
  -- the slide racking (The Free Firearm Sound Library, CC0), played as soon as reload is pressed
  reloadsound = 'addons/base_weapons/assets/sounds/pistol_slide.ogg', reloadsounddelay = 0,
  -- played at random where a shot lands (OwlStorm / Ashe Kirk, CC0)
  impactsounds = { 'addons/base_weapons/assets/sounds/impact1.ogg', 'addons/base_weapons/assets/sounds/impact2.ogg',
    'addons/base_weapons/assets/sounds/impact3.ogg' },
  muzzle = { 0, 0.02, -0.23 },

  Draw = function(pass, m)
    pass:setColor(0.15, 0.15, 0.17)
    pass:box(mat4(m):translate(0, 0.02, -0.1):scale(0.035, 0.05, 0.2))
    pass:setColor(0.22, 0.2, 0.2)
    pass:box(mat4(m):translate(0, -0.05, -0.02):rotate(-0.25, 1, 0, 0):scale(0.03, 0.11, 0.045))
    pass:setColor(0.5, 0.5, 0.55)
    pass:box(mat4(m):translate(0, 0.045, -0.1):scale(0.025, 0.008, 0.19))
  end,

  ViewOffset = function(m, bx, by, recoil)
    m:translate(0.17 + bx, -0.16 + by + recoil * 0.02, -0.32 + recoil * 0.06):rotate(recoil * 0.25, 1, 0, 0)
  end,
})
