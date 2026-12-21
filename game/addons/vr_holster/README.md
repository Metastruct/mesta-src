# VR holster behind the head

One weapon rides behind your head: the blink weapon at first (`cl_vr_holster`, saved in your config; `""` empties
the slot). Reach behind your head with the right hand: behind the plane of your face (up to 0.35 m), within 0.45 m of
your head and not more than 0.25 m below it. The controller buzzes and a small tag shows low in front of you with
what the grip will do:

| Holding | Grip behind the head |
| --- | --- |
| nothing (Hands) | take the weapon from behind your head |
| the holstered weapon | put it back (empty hand) |
| another weapon | holster that one instead (empty hand); the one that was there goes back to the weapon list |

Letting go of a grip you squeezed elsewhere while your hand is behind your head holsters the same way (reach back
with grip held, let go), unless you are carrying a prop. A grip behind the head never reaches `+use`.

The holstered weapon is left out of the main menu's weapon list (the `WeaponHidden` hook, `client/menus.lua`).
Weapons are selected with `cl.setWeapon`, the same path as the weapon menu, so the server needs nothing new.
Only the right hand holds weapons in mesta, so only the right hand reaches the holster. Desktop players have no
holster: the blink weapon is in the weapon list like any other.

API (client): `holster.weapon()`, `holster.set(name)`, `holster.inZone()`, `holster.act()`,
`holster.zone(head x, y, z, head quat, hand x, y, z)` (the slot test as a pure function, in
`lua/autorun/shared/vr_holster_zone.lua`; `--test quickmenu` checks it); hook
`VRHolster(what, w)` after a take (`'take'`), put back (`'back'`) or swap (`'swap'`).
