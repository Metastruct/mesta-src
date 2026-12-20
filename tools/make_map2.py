#!/usr/bin/env python3
# Generates game/assets/models/map2.glb: "the basin", a terraced quarry map with a lake in the
# middle. A heightfield grid: six soft benches descend to a bowl 5 m below the water line, the
# rim rises to a ridge that encloses the map; vertex colours are height bands (quarry strata),
# normals smooth from the triangles. One node, named Walk (the level def collides with it).
# Run: python tools/make_map2.py
import math
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fix_glb

GRID = 128      # cells per side (GRID+1 vertices per side)
EXTENT = 90.0   # meters: x, z in [-EXTENT, EXTENT]
NBENCH = 6      # quarry benches down the slope
RIM = 78.0      # radius of the enclosing ridge
WATER = -0.8    # lake surface; the level def's water.level must match (see shared/level.lua)


def height(x, z):
    r = math.hypot(x, z)
    t = min(1.0, r / RIM)
    s = t * NBENCH
    k = math.floor(s)
    f = s - k
    f = f * f * (3 - 2 * f)  # smoothstep: soft bench edges, not cliffs
    plateau = (k + f) / NBENCH
    h = -5.0 + 11.0 * plateau ** 1.5
    # organic wobble so the benches are not perfect circles
    h += 0.5 * math.sin(3.0 * math.atan2(z, x) + r * 0.12) * (0.25 + 0.75 * t)
    h += 0.18 * math.sin(x * 0.33) * math.sin(z * 0.29)
    h += 0.08 * math.sin((x + z) * 0.61)
    return h


def color(h, x, z):
    # deterministic per-vertex jitter so bands are not perfectly flat
    j = 0.03 * math.sin(x * 12.9898 + z * 78.233)
    if h < WATER - 0.6:
        c = (0.30, 0.26, 0.20)          # lake bed: wet mud
    elif h < 0.8:
        c = (0.44, 0.38, 0.29)          # wet band at the waterline
    elif h < 2.2:
        c = (0.72, 0.66, 0.55)          # pale limestone bench
    elif h < 3.4:
        c = (0.50, 0.42, 0.34)          # darker stratum
    elif h < 4.8:
        c = (0.68, 0.62, 0.52)          # pale again
    else:
        c = (0.48, 0.52, 0.30)          # the rim: dry grass
    return (c[0] + j, c[1] + j, c[2] + j, 1.0)


def append_indices(js, binc, indices):
    """An unsigned-short index accessor (fix_glb.append_accessor only packs floats)."""
    raw = struct.pack('<%dH' % len(indices), *indices)
    while len(binc) % 4:
        binc.append(0)
    js['bufferViews'].append({'buffer': 0, 'byteOffset': len(binc), 'byteLength': len(raw)})
    binc.extend(raw)
    js['accessors'].append({'bufferView': len(js['bufferViews']) - 1, 'componentType': 5123,
                            'count': len(indices), 'type': 'SCALAR'})
    return len(js['accessors']) - 1


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    dst = os.path.join(here, '..', 'game', 'assets', 'models', 'map2.glb')

    n = GRID + 1
    pos, col, nrm = [], [], [[0.0, 0.0, 0.0] for _ in range(n * n)]
    idx = []
    for j in range(n):
        z = -EXTENT + 2 * EXTENT * j / GRID
        for i in range(n):
            x = -EXTENT + 2 * EXTENT * i / GRID
            h = height(x, z)
            pos.append((x, h, z))
            col.append(color(h, x, z))
    # indices: two triangles per cell, wound so the front face looks up (+Y)
    for j in range(GRID):
        for i in range(GRID):
            a = j * n + i
            b = a + 1
            c = a + n
            d = c + 1
            idx += [a, c, b, b, c, d]
    # smooth normals from the triangles (same accumulation as fix_glb)
    for t in range(0, len(idx), 3):
        ia, ib, ic = idx[t], idx[t + 1], idx[t + 2]
        pa, pb, pc = pos[ia], pos[ib], pos[ic]
        ux, uy, uz = pb[0] - pa[0], pb[1] - pa[1], pb[2] - pa[2]
        vx, vy, vz = pc[0] - pa[0], pc[1] - pa[1], pc[2] - pa[2]
        nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
        for k in (ia, ib, ic):
            nrm[k][0] += nx
            nrm[k][1] += ny
            nrm[k][2] += nz
    for k in range(len(nrm)):
        v = nrm[k]
        l = math.sqrt(v[0] ** 2 + v[1] ** 2 + v[2] ** 2) or 1.0
        nrm[k] = (v[0] / l, v[1] / l, v[2] / l)

    js = {'asset': {'version': '2.0', 'generator': 'tools/make_map2.py'}, 'scene': 0,
          'scenes': [{'nodes': [0]}], 'nodes': [{'name': 'Walk', 'mesh': 0}],
          'meshes': [{'primitives': [{'attributes': {}, 'indices': None}]}],
          'accessors': [], 'bufferViews': [], 'buffers': [{'byteLength': 0}]}
    binc = bytearray()
    ys = [p[1] for p in pos]
    js['meshes'][0]['primitives'][0]['attributes']['POSITION'] = fix_glb.append_accessor(js, binc, pos, 'VEC3')
    js['meshes'][0]['primitives'][0]['attributes']['COLOR_0'] = fix_glb.append_accessor(js, binc, col, 'VEC4')
    js['meshes'][0]['primitives'][0]['attributes']['NORMAL'] = fix_glb.append_accessor(js, binc, nrm, 'VEC3')
    js['meshes'][0]['primitives'][0]['indices'] = append_indices(js, binc, idx)
    js['buffers'][0]['byteLength'] = len(binc)
    fix_glb.write_glb(dst, js, binc)
    print('wrote %s: %d verts, %d tris, h %.1f..%.1f' % (os.path.normpath(dst), len(pos), len(idx) // 3, min(ys), max(ys)))


if __name__ == '__main__':
    main()
