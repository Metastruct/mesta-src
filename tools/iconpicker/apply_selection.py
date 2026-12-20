#!/usr/bin/env python3
# Turns the picker's selection into game assets. Reads tools/iconpicker/selection.json
# ({"slot id": "path relative to tools/iconpicker/icons"} -- the file the picker page exports),
# copies each chosen icon to game/assets/icons/<slot>.png and writes a credits sidecar next to it.
# Run it after downloading a selection.json from tools/iconpicker/index.html:
#   python -I tools/iconpicker/apply_selection.py
#
# Slots the picker knows are in slots.js; the game draws assets/icons/<slot>.png whenever the
# file exists (client/ui.lua ui.iconPath), so a slot nobody picked simply stays iconless.
import json
import os
import shutil
import sys

ROOT = os.path.dirname(os.path.abspath(__file__))
ICONS = os.path.join(ROOT, 'icons')
SELECTION = os.path.join(ROOT, 'selection.json')
OUT = os.path.abspath(os.path.join(ROOT, '..', '..', 'game', 'assets', 'icons'))

# set folder -> credits for the files copied out of it
SETS = {
    'tango': {
        'title': 'Tango desktop icon theme',
        'author': 'Tango Desktop Project',
        'source_url': 'http://tango.freedesktop.org/Tango_Icon_Theme_Guidelines',
        'license': 'Public domain',
        'license_url': 'http://tango.freedesktop.org/Tango_Icon_Theme_Guidelines',
    },
    'silk': {
        'title': 'FamFamFam Silk (extended)',
        'author': 'Mark James (FamFamFam) and Damien Guard',
        'source_url': 'http://www.famfamfam.com/lab/icons/silk/',
        'license': 'CC-BY-2.5',
        'license_url': 'https://creativecommons.org/licenses/by/2.5/',
    },
    'flags': {
        'title': 'FamFamFam country flags',
        'author': 'Mark James (FamFamFam)',
        'source_url': 'http://www.famfamfam.com/lab/icons/flags/',
        'license': 'Public domain',
        'license_url': 'http://www.famfamfam.com/lab/icons/flags/',
    },
}


def main():
    if not os.path.exists(SELECTION):
        print('no %s: export it from tools/iconpicker/index.html first' % SELECTION, file=sys.stderr)
        return 1
    with open(SELECTION, encoding='utf-8') as f:
        selection = json.load(f)
    os.makedirs(OUT, exist_ok=True)
    copied = 0
    for slot, rel in sorted(selection.items()):
        src = os.path.join(ICONS, rel.replace('/', os.sep))
        if not os.path.exists(src):
            print('missing icon for %s: %s' % (slot, rel), file=sys.stderr)
            return 1
        dst = os.path.join(OUT, slot + '.png')
        shutil.copyfile(src, dst)
        setname = rel.split('/', 1)[0]
        meta = SETS.get(setname)
        if meta:
            meta = dict(meta)
            meta['files'] = [slot + '.png']
            meta['notes'] = 'Menu icon picked with tools/iconpicker for the slot "%s".' % slot
            with open(dst + '.json', 'w', encoding='utf-8', newline='\n') as f:
                json.dump(meta, f, ensure_ascii=False, indent=2)
        copied += 1
    # slots that were cleared in the picker should not linger as assets
    for name in sorted(os.listdir(OUT)):
        slot = name[:-4] if name.endswith('.png') else None
        if slot and slot not in selection:
            os.remove(os.path.join(OUT, name))
            sidecar = os.path.join(OUT, name + '.json')
            if os.path.exists(sidecar):
                os.remove(sidecar)
    print('copied %d icon(s) to %s' % (copied, OUT))
    return 0


if __name__ == '__main__':
    sys.exit(main())