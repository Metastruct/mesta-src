# bonfire addon

A bonfire prop (spawn list "Bonfire"). One stands at the campsite on dunes, unlit.

- E on it lights it; E again puts it out. It can't be carried with hands, but the physics gun moves it.
- A lit bonfire burns whoever stands in it or on it: 20 damage a second within 0.7 m of its center.
- Fire made of client-side particles: low-poly flame pieces (3D diamonds, not camera-facing quads) rising in a cone
  from white-yellow through orange to red, fluttering sparks and smoke drifting with a little wind.
- A flickering warm point light (the 2 closest lit bonfires; the shader has 8 point lights in total).

Network: `bonfire_state` (u16 prop id, bool lit) to everyone, `bonfire_full` to a joining player.
Hooks: `PlayerUseBonfire(p, prop, light)` on the server (return false to refuse).
Convar: `cl_bonfire_particles` (1; 0 hides the particles, the light stays).

Credits: `assets/models/bonfire.glb` is "Bonfire" by [Quaternius](https://poly.pizza/u/Quaternius) (Medieval Village
Pack), CC0, from [poly.pizza](https://poly.pizza/m/Azj9hJwwwG).
