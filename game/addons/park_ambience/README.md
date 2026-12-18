# park_ambience

Looping background sound for maps (client only).

- `volume_ambience` (default 0.1, archived): its volume, 0 turns it off. The master `volume` applies on top.
- Maps and their sounds are listed in `MAPS` in `lua/autorun/client/park_ambience.lua`; `dunes` plays the park birds loop.
- `assets/sounds/park_birds_loop.ogg`: 60 s from "Park ambiences" (`park_ambience_birds.wav`) by Thimras on
  [OpenGameArt](https://opengameart.org/content/park-ambiences), CC0, crossfaded into a seamless loop and normalized.
  Credits in `assets/sounds/credits.json`.
