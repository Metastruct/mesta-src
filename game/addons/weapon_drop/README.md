# weapon_drop

G throws down what you hold (also the console command `drop`, and `!drop` in the chat). It applies as long as G is bound to
nothing; `bind g <command>` gives the key to something else, `bind g ""` makes it do nothing.

- You are without that weapon until you have stepped away and walk over it. After 120 seconds you have it again anyway, at
  once when somebody removes it, and with a new life you have everything.
- Anybody else who is without that weapon can take yours.
- What you carry with your hands is let go of first. Hands cannot be dropped.
- Hooks (server): `CanDropWeapon(p, weapon)` returns false to refuse, `WeaponDropped(p, weapon, prop)`,
  `WeaponPickedUp(p, weapon, prop)`.
