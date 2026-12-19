# mirror

A 4.5 × 3.6 m standing mirror by the campfire (also "Mirror" in the Tool Gun's spawn list).

- E on it: it reflects for you (E again: it stops). This is only on your client; others choose for themselves.
- It's a ghost prop: nothing collides with it, it floats and stops by itself when pushed. The physics gun moves it, the
  Remover removes it.
- Rendering: the world is drawn a second time into a texture (`view.drawWorld`) with the view matrix reflected across the
  glass, the winding flipped, and the lit shader's `clipPlane` dropping what is behind the mirror. The glass samples that
  texture at its own screen position, under faint smudges made from sine patterns in the shader (no texture asset).
  Only the nearest active mirror you see from the front reflects; particles, decals and effects aren't in the reflection.
- Convars: `r_mirror_scale` (0.25..1, default 0.75; reflection resolution relative to the screen), `r_mirror_dist`
  (default 30 m).
- Net: `mirror_add` (prop id), `mirror_full` (all ids, to a joiner). Hooks used: `PropSpawned`, `PropsSpawned`,
  `PropRemoved`, `PlayerUse`, `PlayerInitialSpawn` (server); `Think`, `UseHint`, `PostDrawOpaque`, `DrawProp` (client).
