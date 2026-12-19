# Agents: assets and their license files

Back to [AGENTS.md](../AGENTS.md). Every file under `game/assets/` and `game/addons/<addon>/assets/` needs credits
metadata, CC0 files too. The headless tests (`--test all`) check it and fail on any problem; README.md's
"Asset credits" section lists the notable ones for people.

## The metadata

Either `<file>.json` next to the asset (`crate.glb` → `crate.glb.json`), or one `credits.json` in the folder that
lists its files in `"files"`. UTF-8 without a BOM. An example:

```json
{
  "title": "Crowbar",
  "author": "Clint Bellanger",
  "source_url": "https://opengameart.org/content/crowbar",
  "license": "CC0-1.0",
  "license_url": "https://creativecommons.org/publicdomain/zero/1.0/",
  "download_url": "https://opengameart.org/sites/default/files/crowbar.zip",
  "modifications": "Exported from the .blend with Blender; trimmed to one mesh."
}
```

- Required: `title`, `author`, `license` (an SPDX id such as `CC0-1.0`, `CC-BY-4.0`, `MIT`, or a sentence for
  anything else), `source_url` (the page a person can visit, not only the file).
- Optional: `author_url`, `license_url`, `download_url`, `original_url`, `project`, `submitted_by`, `notes`, and
  `derived_from` plus `modifications` when you changed the file (converted, cut, resized, re-encoded).
- Files we made ourselves are credited too: author "mesta project", the tool or script that made it (for example
  `tools/gen_ui_sounds.py`) and the license we give it.
- The test scans only `assets/` folders. Files elsewhere (the radio's `addons/radio/music/`) still get a `.json`.

## Licenses

- Prefer CC0 and CC-BY. CC-BY and similar need the author named exactly as they ask.
- Don't add assets with no license or "personal use" terms. If a license forbids redistribution, the asset stays out of
  git: commit a README that says where to get it plus a `.gitignore`, like `game/addons/toastacuga`.
- The Metastruct logo (`game/assets/application.png`, `engine/mesta.ico`) is Metastruct's, all rights reserved, and
  not under the project's open licenses. Don't reuse it elsewhere, and don't mark it as CC.
- Code libraries (not assets) are listed in [docs/THIRD_PARTY.md](THIRD_PARTY.md) with their license texts.

## Getting assets

- Ask the developer before downloading anything, unless they named or asked for the asset.
- Download and extract into a new, empty folder outside the repo. Run Python with `-I` and Blender with `-Y` on
  downloaded files, and copy only the files you need into the game.
- opengameart.org pages refuse automated fetches; its direct file links (`/sites/default/files/...`) download fine.

## Formats

- Models: glTF binary (`.glb`). `tools/fix_glb.py in.glb out.glb` adds smooth normals and vertex colors to files that
  lack them. Keep only what the game uses (strip unused animations and textures) so the repo stays small.
- Avatars: `.vrm` or `.glb` in an `assets/avatars/` folder (they appear in the avatar menu).
- Sounds and music: OGG Vorbis (`ffmpeg -c:a libvorbis -q:a 5`), silence trimmed and loudness evened out. UI sounds
  are mono and short.
- Big files players need only sometimes (music) are fetched on demand with FastDL (`client/fastdl.lua`).
