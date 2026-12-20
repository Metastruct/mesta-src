#!/usr/bin/env python3
# Carves the lake bowl into the dunes tile and writes game/assets/models/dunes_path_fixed.glb
# (smooth normals + RGBA colors, same fixes as fix_glb.py). Run from anywhere:
#   python tools/carve_lake.py
#
# The terrain sheet is coarse (a dozen vertices span the lake), so a carved bowl would be a
# faceted funnel whose rim smears past the waterline. Two steps fix that:
#   1. midpoint-subdivide every triangle touching the lake area (crack-free: any triangle with
#      a vertex in the region is split, so shared edges always split together),
#   2. lower the ground in a smooth cosine bowl: full DEPTH at the centre, zero at RADIUS.
# The bowl is a smooth dip in the walkable terrain mesh (node D_tile_walk); the rim meets the
# untouched terrain without a seam. The water surface itself is drawn by the game at the level
# below (the `water` def in game/shared/level.lua must agree with CX/CZ/RADIUS here; LEVEL is
# its y for reference).
import math
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fix_glb

# world meters; the glb is in centimeters, Y-up, drawn at scale 0.01 (level.rootTransform).
# The walkable node hangs under a parent rotated -90 deg about X, so in the glb the world's
# height is Z and the world's Z is -Y: a vertex (gx, gy, gz) lands at world (gx, gz, -gy) * 0.01.
CX, CZ = -24.0, 0.0   # lake centre (world x, z) - west of the spawn, clear of the hut and the radio tower
RADIUS = 12.0          # carve radius
DEPTH = 6.5            # metres the ground is lowered at the centre (deep enough to swim: the
                       # water ends up ~3.7 m deep, a player floats with head out and can dive)
MARGIN = 6.0           # subdivide this far past the rim so the bowl blends into the sheet
LEVEL = -0.8           # water surface y (kept in sync with the level def by hand)
SCALE = 0.01
NODE = 'D_tile_walk'   # the walkable terrain node of the tile


def world_xz(v):
    """World (x, z) of a glb vertex: the -90 deg X parent rotation maps (gx, gy, gz) to (gx, gz, -gy)."""
    return v[0] * SCALE, -v[1] * SCALE


def append_indices(js, binc, indices, ctype):
    fmt = '<I' if ctype == 5125 else '<H'
    raw = b''.join(struct.pack(fmt, i) for i in indices)
    while len(binc) % 4:
        binc.append(0)
    js['bufferViews'].append({'buffer': 0, 'byteOffset': len(binc), 'byteLength': len(raw)})
    binc.extend(raw)
    js['accessors'].append({'bufferView': len(js['bufferViews']) - 1, 'componentType': ctype,
                            'count': len(indices), 'type': 'SCALAR'})
    return len(js['accessors']) - 1


def subdivide(js, binc, mesh, region_r):
    """Midpoint-subdivide the triangles touching the lake region, once. Positions and colors are
    averaged at the new edge midpoints; normals are regenerated later by fix_glb.fix_meshes."""
    for prim in mesh['primitives']:
        attrs = prim['attributes']
        if 'indices' not in prim:
            continue
        pos = fix_glb.read_accessor(js, binc, attrs['POSITION'])
        col = fix_glb.read_accessor(js, binc, attrs['COLOR_0']) if 'COLOR_0' in attrs else None
        idx_ctype = js['accessors'][prim['indices']]['componentType']
        idx = [i[0] for i in fix_glb.read_accessor(js, binc, prim['indices'])]

        def in_region(i):
            wx, wz = world_xz(pos[i])
            return math.hypot(wx - CX, wz - CZ) < region_r

        new_pos = list(pos)
        new_col = list(col) if col else None
        mids = {}

        def mid(a, b):
            key = (a, b) if a < b else (b, a)
            m = mids.get(key)
            if m is None:
                m = len(new_pos)
                mids[key] = m
                pa, pb = pos[a], pos[b]
                new_pos.append(((pa[0] + pb[0]) * 0.5, (pa[1] + pb[1]) * 0.5, (pa[2] + pb[2]) * 0.5))
                if new_col is not None:
                    ca, cb = col[a], col[b]
                    new_col.append(((ca[0] + cb[0]) * 0.5, (ca[1] + cb[1]) * 0.5, (ca[2] + cb[2]) * 0.5))
            return m

        new_idx = []
        split = 0
        for t in range(0, len(idx), 3):
            a, b, c = idx[t], idx[t + 1], idx[t + 2]
            if in_region(a) or in_region(b) or in_region(c):
                split += 1
                ab, bc, ca = mid(a, b), mid(b, c), mid(c, a)
                # fan the three edge midpoints: four triangles, no T-junctions (shared edges split
                # on both sides because every triangle touching a region vertex is split)
                new_idx += [a, ab, ca, b, bc, ab, c, ca, bc, ab, bc, ca]
            else:
                new_idx += [a, b, c]

        attrs['POSITION'] = fix_glb.append_accessor(js, binc, new_pos, 'VEC3')
        if new_col is not None:
            attrs['COLOR_0'] = fix_glb.append_accessor(js, binc, new_col, 'VEC3')
        attrs['indices'] = append_indices(js, binc, new_idx, idx_ctype)
        print('  subdivided prim: %d triangles split, %d new vertices' % (split, len(new_pos) - len(pos)))


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    src = os.path.join(here, '..', 'game', 'assets', 'models', 'dunes_path.glb')
    dst = os.path.join(here, '..', 'game', 'assets', 'models', 'dunes_path_fixed.glb')

    js, binc = fix_glb.read_glb(src)
    node = next((n for n in js['nodes'] if n.get('name') == NODE), None)
    assert node is not None and 'mesh' in node, 'no %s node in %s' % (NODE, src)
    mesh = js['meshes'][node['mesh']]

    # 1. densify the sheet around the lake so the bowl comes out smooth
    subdivide(js, binc, mesh, RADIUS + MARGIN)

    # 2. the bowl: lower the ground in a cosine dip, full DEPTH at the centre, zero at the rim
    moved = 0
    for prim in mesh['primitives']:
        attrs = prim['attributes']
        pos = fix_glb.read_accessor(js, binc, attrs['POSITION'])
        new = []
        for v in pos:
            wx, wz = world_xz(v)
            dx, dz = wx - CX, wz - CZ
            d = math.sqrt(dx * dx + dz * dz)
            if d < RADIUS:
                # cosine bowl: 1 at the centre, 0 at the rim, zero slope at both ends.
                # world height is the glb's Z, so lower that component
                profile = (1.0 + math.cos(math.pi * d / RADIUS)) * 0.5
                new.append((v[0], v[1], v[2] - DEPTH * profile / SCALE))
                moved += 1
            else:
                new.append(v)
        attrs['POSITION'] = fix_glb.append_accessor(js, binc, new, 'VEC3')

    fix_glb.fix_meshes(js, binc)
    js['buffers'][0]['byteLength'] = len(binc)
    fix_glb.write_glb(dst, js, binc)
    print('carved %d vertices; lake (%.1f, %.1f) r=%.1f depth=%.1f level=%.1f -> %s'
          % (moved, CX, CZ, RADIUS, DEPTH, LEVEL, os.path.normpath(dst)))


if __name__ == '__main__':
    main()
