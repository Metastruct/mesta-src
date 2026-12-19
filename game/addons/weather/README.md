# weather

A weather station next to the camp: a mast with spinning anemometer cups and a chui panel (like the radio's).
Aim at a slider, hold E and turn to drag it; buttons pick the sky.

Shared by everyone through replicated server convars (the panel asks the server, `weather_set` / `weather_sky` net
messages, rate limited):

| Convar | Default | Meaning |
|---|---|---|
| `sv_weather_ambient` | 1 | ambient light scale |
| `sv_weather_light` | 1 | sun/moon brightness scale |
| `sv_weather_fog` | 1 | fog density scale (also spins the cups faster) |
| `sv_weather_elevation` | -1 | sun/moon height in degrees, -1 = the sky's own |
| `sv_weather_heading` | -1 | sun/moon compass direction in degrees (0 = -Z, 90 = +X), -1 = the sky's own |

The client applies them in the `SkyLighting` hook (`client/sky.lua`), so the sky's moon, the lighting and the
shadows (`client/shadows.lua`) follow. The station casts a shadow through the `DrawShadowCasters` hook.
Everything is drawn in code; no assets.
