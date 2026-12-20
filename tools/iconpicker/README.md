# Icon picker

A static page for picking the CC0/public-domain icons the game draws next to its menu buttons
(main menu, toolgun menu) and on the scoreboard header. Candidate sets live in `icons/`
(Tango: public domain; FamFamFam Silk: CC-BY 2.5; FamFamFam flags: public domain).

## Use it

    python -I tools/iconpicker/build_index.py   # after adding/removing/renaming icons: rewrites icons-data.js
    # open tools/iconpicker/index.html in a browser (file:// works)

Click a menu entry on the left, click icons on the right to pick them, then **Download
selection.json**. The selection also survives in the browser's localStorage per origin.

## Turn a selection into game assets

    # put the downloaded selection.json at tools/iconpicker/selection.json, then:
    python -I tools/iconpicker/apply_selection.py

That copies each pick to `game/assets/icons/<slot>.png` with a credits sidecar next to it.
The game draws `assets/icons/<slot>.png` whenever the file exists (`client/ui.lua`:
`ui.iconPath`), so slots nobody picked simply stay iconless. Slot ids are in `slots.js`;
the scoreboard header icon is the `scoreboard.localtime` slot, the country flags are
`game/assets/flags/<cc>.png` (copied from the FamFamFam set, see its credits.json).