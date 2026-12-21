# Asset credits

Assets copied from mesta (`mesta-next/game/assets`), with the credit `.json` files kept next to each asset.

- `assets/models/dunes_path_fixed.glb`: **Dunes Path Tile** by Google (Data Arts Team), [CC-BY-3.0](https://creativecommons.org/licenses/by/3.0/), source https://poly.pizza/m/mfN1MSSF4E. Modified: Generated smooth normals and converted vertex colors to RGBA with tools/fix_glb.py; carved the lake bowl (cosine dip, r=12m depth=6.5m at (-24,0)) with tools/carve_lake.py
- `assets/models/hut.glb`: **Adobe hut (interior building)** by mesta agent, [CC0-1.0](https://creativecommons.org/publicdomain/zero/1.0/), source https://www.blender.org/
- `assets/models/radio_tower.glb`: **Radio tower** by Poly by Google, [CC-BY-3.0](https://creativecommons.org/licenses/by/3.0/), source https://poly.pizza/m/eWEYV9ppUjv
- `assets/models/tree.glb`: **Tree** by ParfaitUwU, [CC-BY-3.0](https://creativecommons.org/licenses/by/3.0/), source https://poly.pizza/m/MSuchZNT2G

Code: the sky shader (`shaders/sky_night.gdshader`) and the movement (`scripts/pmove.gd`) are ports of mesta's own code (`shaders/sky/night.glsl`, `shared/pmove.lua`).
