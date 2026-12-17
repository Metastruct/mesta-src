# Toastacuga playermodel addon

Adds the **Tonguey Toastacuga** avatar as a mesta playermodel (`model toastacuga` in the console, or `cl_playermodel toastacuga`).
It keeps the face shape keys, so it blinks on its own, closes its eyes when dead and moves its jaw when the player talks on voice chat.
The other expressions and visemes (`Smile`, `HappyEyes`, `VisemeAA`...) are in the model too, for later.

**The model is not part of the mesta repository** and is not sent to players. Only this addon's code, build script and credits are.
Every player who wants to see it builds it locally (players without it see the default model in its place).

## Getting the model

1. Download the *Tonguey Toastacuga* VRChat package (`TongueyToastacuga-v5.5.1.unitypackage`) from
   "a distraction"'s folder: https://drive.google.com/drive/folders/1ekIiFBnzJNhH2a6wwYLo2s5G-VuUlIY5
2. Build the glTF with [Blender](https://www.blender.org/) 4.x or newer (tested with 5.1), headless, from this folder:

   ```powershell
   powershell -File tools\build.ps1 -Package C:\path\to\TongueyToastacuga-v5.5.1.unitypackage
   ```

   or on Linux/macOS: `BLENDER=/path/to/blender tools/build.sh /path/to/TongueyToastacuga-v5.5.1.unitypackage`

   This writes `assets/avatars/toastacuga.glb` (about 16 MB; git-ignored). Intermediate files go to `build/`.

`tools/build_glb.py` explains each conversion step: outfit meshes and the invisible eye shell are removed, the prefab's default
shape keys are baked in, the face keys get stable names (`Blink`, `JawDrop`, `Viseme*`), and textures are downscaled to 2k.

## License and credits

The original model's terms are in [LICENSE-original-Toastacuga.txt](LICENSE-original-Toastacuga.txt): never sell it, keep the
signature, and use it only in VRChat/NeosVR or **other social games**. mesta is a social game, which is why it can be used here;
the same model is used in other social platforms such as Resonite. It is also used internally for game development.
Don't use it to harass other players.

- **Toastador** (https://ko-fi.com/toastador, @NeoToasteo) made the original public anthro Nargacuga "Toastacuga" model and textures,
  commissioned by **Violet Anthracite**. Support the creator: Toastador's remake, the *Toastador Gouganoid*, is at
  https://neotoasteo.gumroad.com/l/TDR_GGN
- **"a distraction"** (Discord `a__distraction`) made the *Tonguey Toastacuga* edits: rigged tongue, toes, rescaling, fixes,
  wings toggle and fur blend shapes.
- The machine-readable credits are in `assets/avatars/toastacuga.glb.json` (committed, unlike the model).
