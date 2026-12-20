# snowball

Left click hurls a snowball: a real physics prop (a white 'ball' sphere) flying where you look.
It splats on its first contact with a player, a prop or the ground - a puff of white particles,
a fading white decal on the surface (world hits only), a soft poof (and a whoosh on the throw).
Whoever a snowball hits takes 5 damage; the ball itself is flagged `hurtless` so props_hurt does
not treat it as a lethal fast prop.

Slot 4 (number key 4 opens the selector, like the other slots). Sounds are synthesized by
`tools/gen_weap_sounds.py` (CC0); the ball has no model - view.lua's ball path is repainted white
through the `PropBallColor` hook.

Convars: none.