# mirror

A 4.5 × 3.6 m standing mirror by the campfire (also "Mirror" in the Tool Gun's spawn list).

- E on it: it reflects for you (E again: it stops). This is only on your client; others choose for themselves.
- It's a ghost prop: nothing collides with it, it floats and stops by itself when pushed. The physics gun moves it, the
  Remover removes it.
- Rendering: the world is drawn a second time into a texture (`view.drawWorld`) with the view matrix reflected across the
  glass, the winding flipped, and the lit shader's `clipPlane` dropping what is behind the mirror. The glass samples that
  texture at its own screen position, under faint smudges made from sine patterns in the shader (no texture asset).
  Only the nearest active mirror you see from the front reflects; particles, decals and effects aren't in the reflection.
- Idle (before E), the glass shows a reflection probe: a 256 px cubemap of the world rendered from the middle of the camp
  (`mirror.PROBE`) in one 6-view multiview pass, every `r_mirror_probe` seconds (default 5; 0 = once). The lookup is
  box-projected onto a box around the camp (`mirror.BOX_MIN` / `BOX_MAX`), so it roughly lines up with the world. Faces
  use the usual cubemap ups with the projection's y flipped (a face seen from inside is a mirror image), so the probe is
  drawn with the mirrored winding. Players are in it as they stood when it was rendered.
- "Shiny cube" in the spawn list: an ordinary physics crate drawn in chrome (the probe plus a little Fresnel).
- Convars: `r_mirror_scale` (0.25..1, default 0.75; reflection resolution relative to the screen), `r_mirror_dist`
  (default 30 m), `r_mirror_probe`.
- Net: `mirror_add` (prop id, kind: 1 mirror, 2 shiny), `mirror_full` (all of them, to a joiner). Hooks used: `PropSpawned`, `PropsSpawned`,
  `PropRemoved`, `PlayerUse`, `PlayerInitialSpawn` (server); `Think`, `UseHint`, `PostDrawOpaque`, `DrawProp` (client).
