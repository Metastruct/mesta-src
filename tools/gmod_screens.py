#!/usr/bin/env python3
"""Where the lua_screens of a Garry's Mod map hang, for a map from a file (DEVELOPERS.md, "Screens on a map").

    python3 -I tools/gmod_screens.py <map>.bsp <lua_screens>/placement/<map>.lua <lua_screens>/screens > maps/<name>.screens.json

Reads the info_landmarks from the BSP, the entries { place = , pos = get_landmark("x") + V(x, y, z), ang = A(p, y, r) } from the
placement file, and each screen's Width, Height and Scale. Nothing is run. The output belongs beside the map file, not into git:
it describes other people's map."""
import json, lzma, math, pathlib, re, struct, sys

UNIT = 0.0254  # metres; Source's x, y, z (up) are our x, -z, y


def landmarks(bsp):
    with open(bsp, 'rb') as f:
        if f.read(4) != b'VBSP': sys.exit(f'{bsp}: not a BSP')
        f.seek(8)
        at, size = struct.unpack('<ii', f.read(8))
        f.seek(at)
        data = f.read(size)
    if data[:4] == b'LZMA':
        full, packed = struct.unpack('<II', data[4:12])
        data = lzma.LZMADecompressor(format=lzma.FORMAT_ALONE).decompress(data[12:17] + struct.pack('<Q', full) + data[17:17 + packed])
    out = {}
    for block in re.findall(r'\{([^{}]*)\}', data.decode('latin1')):
        e = dict(re.findall(r'"([^"]*)" "([^"]*)"', block))
        if e.get('classname') == 'info_landmark': out[e['targetname'].lower()] = [float(v) for v in e['origin'].split()]
    return out


def numbers(text): return [float(v) for v in text.split(',')]


def main():
    bsp, placement, screens = sys.argv[1:4]
    marks = landmarks(bsp)
    text = re.sub(r'--[^\n]*', '', pathlib.Path(placement).read_text(encoding='utf-8', errors='replace'))
    out = []
    for block in re.findall(r'\{([^{}]*)\}', text):
        kind = re.search(r'\bplace\s*=\s*"([a-z0-9_]+)"', block)
        pos = re.search(r'\bpos\s*=\s*(?:get_landmark\("([^"]+)"\)\s*\+\s*)?(?:V|Vector)\(([^)]*)\)', block)
        ang = re.search(r'\bang\s*=\s*(?:A|Angle)\(([^)]*)\)', block)
        if not (kind and pos and ang): continue
        origin = marks.get(pos[1].lower()) if pos[1] else [0, 0, 0]
        source = pathlib.Path(screens, kind[1] + '.lua')
        if origin is None or not source.exists():
            print(f'{kind[1]}: skipped, no {"landmark " + pos[1] if origin is None else source}', file=sys.stderr)
            continue
        lua = source.read_text(encoding='utf-8', errors='replace')
        size = {k: re.search(rf'^\s*ENT\.{k}\s*=\s*([0-9.]+)', lua, re.M) for k in ('Width', 'Height', 'Scale')}
        w, h, scale = (float(m[1]) if m else d for m, d in zip(size.values(), (128, 128, 0.1)))
        x, y, z = (a + b for a, b in zip(origin, numbers(pos[2])))
        pitch, yaw, _ = numbers(ang[1])
        out.append({'kind': kind[1], 'at': [round(x * UNIT, 4), round(z * UNIT, 4), round(-y * UNIT, 4)],
                    # turned about y from looking along +z, then tipped down
                    'yaw': round((yaw + 90) % 360, 3), 'pitch': pitch, 'w': round(w * UNIT, 4), 'h': round(h * UNIT, 4),
                    'pw': round(w / scale), 'ph': round(h / scale)})
    json.dump({'screens': out}, sys.stdout, indent=1)
    print()


main()
