# park_ambience

Looping background sound for maps (client only).

- `volume_ambience` (default 0.1, archived): its volume, 0 turns it off. The master `volume` applies on top.
- Night skies (`sv_skyname night`, or `r_sky` on the client) play crickets, other skies the park birds (`SOUNDS` in
  `lua/autorun/client/park_ambience.lua`; `MUTED[map]` turns it off for a map).
- `assets/sounds/park_birds_loop.ogg`: 60 s from "Park ambiences" (`park_ambience_birds.wav`) by Thimras on
  [OpenGameArt](https://opengameart.org/content/park-ambiences), CC0, crossfaded into a seamless loop and normalized.
- `assets/sounds/night_crickets_loop.ogg`: 60 s from "night-crickets-ambience-on-rural-property.wav" by Ashe Kirk
  ([OwlStorm](https://freesound.org/people/OwlStorm/), Owlish Arts), CC0, looped and normalized the same way.
- Credits are in the `.json` next to each sound.
