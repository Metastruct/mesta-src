#!/usr/bin/env python3
# Carves the lake bowl into the dunes tile and writes game/assets/models/dunes_path_fixed.glb
# (smooth normals + RGBA colors, same fixes as fix_glb.py). Pure stdlib. Run from anywhere:
#   python tools/carve_lake.py
#
# The terrain sheet is very coarse (its triangles near the lake have 13-28 m edges), so lowering
# its vertices alone makes a faceted funnel whose slopes reach far past the rim: the water disc then
# hangs in the air over sand that keeps sinking under it. So:
#   1. refine the sheet around the lake until every edge within RADIUS + MARGIN of the centre is at
#      most MAX_EDGE long. Whether an edge splits depends only on its two end positions, so the two
#      triangles sharing an edge always agree and the mesh stays crack-free (a triangle splits into
#      2, 3 or 4 depending on how many of its edges split; repeat until nothing splits),
#   2. lower the ground in a smooth cosine bowl: full DEPTH at the centre, zero (and flat) at RADIUS,
#      so the bowl meets the untouched terrain without a seam and the shoreline (where the bowl
#      crosses LEVEL, r ~ 9 m) is well inside the water disc: its rim (r = RADIUS) stays buried,
#   3. darken the sand a little below the waterline (wet sand), fading out just above it.
# The walkable node D_tile_walk is also the collision mesh (shared/level.lua), so physics follows.
# The water surface itself is drawn by the game (client/view.lua): the `water` def in
# game/shared/level.lua must agree with CX/CZ/RADIUS/LEVEL here. The script checks that the ground
# at the disc's rim is above LEVEL all the way round and fails otherwise.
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
RADIUS = 12.0          # carve radius = the water disc's radius
DEPTH = 6.5            # metres the ground is lowered at the centre (deep enough to swim: the bed
                       # ends up at ~-6.5, so the water is ~5.7 m deep there; a player floats with
                       # head out and can dive)
MARGIN = 1.5           # refine this far past the rim too, so the edge triangles are small
MAX_EDGE = 1.0         # longest edge (metres) left in the refined area
LEVEL = -0.8           # water surface y (the level def's water.level)
WET = 0.78             # colour factor of the sand under water (1 = unchanged)
WET_FADE = (0.25, -1.0)  # wet tint fades in from LEVEL + 0.25 m down to LEVEL - 1 m
SCALE = 0.01
NODE = 'D_tile_walk'   # the walkable terrain node of the tile


def world(v):
    """World (x, y, z) of a glb vertex: the -90 deg X parent rotation maps (gx, gy, gz) to (gx, gz, -gy)."""
    return v[0] * SCALE, v[2] * SCALE, -v[1] * SCALE


def seg_dist(a, b):
    """Horizontal distance from the lake centre to the segment a-b (glb positions)."""
    ax, _, az = world(a)
    bx, _, bz = world(b)
    dx, dz = bx - ax, bz - az
    l2 = dx * dx + dz * dz
    t = 0.0 if l2 == 0 else max(0.0, min(1.0, ((CX - ax) * dx + (CZ - az) * dz) / l2))
    return math.hypot(ax + dx * t - CX, az + dz * t - CZ)


def needs_split(a, b):
    """Pure function of the two end positions (symmetric), so neighbours agree on every edge."""
    wa, wb = world(a), world(b)
    if math.dist(wa, wb) <= MAX_EDGE:
        return False
    return seg_dist(a, b) < RADIUS + MARGIN


def midpoint(pa, ca, pb, cb):
    # order the ends so both triangles of an edge compute bit-identical midpoints
    if pb < pa:
        pa, ca, pb, cb = pb, cb, pa, ca
    p = tuple((pa[i] + pb[i]) * 0.5 for i in range(3))
    c = tuple((ca[i] + cb[i]) * 0.5 for i in range(len(ca))) if ca is not None else None
    return p, c


def refine(tris):
    """tris: list of 3-tuples of corners (pos, col). Returns the refined list and the split count."""
    out = []
    splits = 0
    for tri in tris:
        s = [needs_split(tri[i][0], tri[(i + 1) % 3][0]) for i in range(3)]
        n = sum(s)
        if n == 0:
            out.append(tri)
            continue
        splits += 1
        m = [midpoint(tri[i][0], tri[i][1], tri[(i + 1) % 3][0], tri[(i + 1) % 3][1]) if s[i] else None
             for i in range(3)]
        if n == 3:
            a, b, c = tri
            ab, bc, ca = m
            out += [(a, ab, ca), (ab, b, bc), (ca, bc, c), (ab, bc, ca)]
            continue
        # rotate so the split edges come first: edge 0 is (v0, v1), edge 1 is (v1, v2)
        r = next(i for i in range(3) if s[i] and (n == 1 or s[(i + 1) % 3]))
        v = [tri[(r + k) % 3] for k in range(3)]
        mm = [m[(r + k) % 3] for k in range(3)]
        if n == 1:
            # bisect edge v0-v1
            out += [(v[0], mm[0], v[2]), (mm[0], v[1], v[2])]
        else:
            # edges v0-v1 and v1-v2 split: corner triangle at v1, the quad v0 m01 m12 v2 by its shorter diagonal
            m01, m12 = mm[0], mm[1]
            out.append((m01, v[1], m12))
            if math.dist(world(m01[0]), world(v[2][0])) < math.dist(world(v[0][0]), world(m12[0])):
                out += [(v[0], m01, v[2]), (m01, m12, v[2])]
            else:
                out += [(v[0], m01, m12), (v[0], m12, v[2])]
    return out, splits


def bowl(p):
    """Bowl depth (metres, >= 0) at a glb position."""
    wx, _, wz = world(p)
    d = math.hypot(wx - CX, wz - CZ)
    if d >= RADIUS:
        return 0.0
    # cosine bowl: 1 at the centre, 0 at the rim, zero slope at both ends
    return DEPTH * (1.0 + math.cos(math.pi * d / RADIUS)) * 0.5


def wet(col, y):
    """Darken the sand colour under (and just above) the waterline."""
    hi, lo = LEVEL + WET_FADE[0], LEVEL + WET_FADE[1]
    t = max(0.0, min(1.0, (hi - y) / (hi - lo)))
    f = 1.0 - (1.0 - WET) * t * t * (3 - 2 * t)
    return tuple(col[i] * f if i < 3 else col[i] for i in range(len(col)))


def append_indices(js, binc, indices):
    ctype = 5125 if max(indices) > 65535 else 5123
    fmt = '<I' if ctype == 5125 else '<H'
    raw = b''.join(struct.pack(fmt, i) for i in indices)
    while len(binc) % 4:
        binc.append(0)
    js['bufferViews'].append({'buffer': 0, 'byteOffset': len(binc), 'byteLength': len(raw)})
    binc.extend(raw)
    js['accessors'].append({'bufferView': len(js['bufferViews']) - 1, 'componentType': ctype,
                            'count': len(indices), 'type': 'SCALAR'})
    return len(js['accessors']) - 1


def carve_prim(js, binc, prim):
    attrs = prim['attributes']
    assert set(attrs) <= {'POSITION', 'COLOR_0'}, 'unexpected attributes %s' % list(attrs)
    pos = fix_glb.read_accessor(js, binc, attrs['POSITION'])
    col = fix_glb.read_accessor(js, binc, attrs['COLOR_0']) if 'COLOR_0' in attrs else None
    idx = [i[0] for i in fix_glb.read_accessor(js, binc, prim['indices'])] if 'indices' in prim \
        else list(range(len(pos)))

    # 1. refine: triangles that never split keep their original vertices (and look), the rest are
    #    rebuilt from (position, colour) corners
    kept, work = [], []
    for t in range(0, len(idx), 3):
        tri = tuple((pos[i], col[i] if col else None) for i in idx[t:t + 3])
        if any(needs_split(tri[k][0], tri[(k + 1) % 3][0]) for k in range(3)):
            work.append(tri)
        else:
            kept.append(idx[t:t + 3])
    if not work:
        return 0, 0
    before = len(work)
    for _ in range(64):
        work, n = refine(work)
        if n == 0:
            break
    else:
        raise SystemExit('refinement did not converge')

    # 2 + 3. new vertices, welded by (position, colour), then carved. The sand keeps its per-face
    #        colours, so a position can have several vertices; normals() below shades them as one.
    new_pos, new_col = list(pos), list(col) if col else None
    weld = {}
    new_idx = [i for tri in kept for i in tri]
    for tri in work:
        for p, c in tri:
            key = (p, c)
            i = weld.get(key)
            if i is None:
                i = len(new_pos)
                weld[key] = i
                depth = bowl(p)
                q = (p[0], p[1], p[2] - depth / SCALE)  # world height is the glb's Z
                new_pos.append(q)
                if new_col is not None:
                    new_col.append(wet(c, world(q)[1]))
            new_idx.append(i)
    # vertices of kept triangles inside the bowl would float above it: there must be none
    for tri in kept:
        for i in tri:
            assert bowl(pos[i]) == 0.0, 'unrefined vertex inside the bowl'
    attrs['POSITION'] = fix_glb.append_accessor(js, binc, new_pos, 'VEC3', bounds=True)
    if new_col is not None:
        attrs['COLOR_0'] = fix_glb.append_accessor(js, binc, new_col, 'VEC3')
    attrs['NORMAL'] = fix_glb.append_accessor(js, binc, normals(new_pos, new_idx, len(pos)), 'VEC3')
    prim['indices'] = append_indices(js, binc, new_idx)
    return before, len(work)


def normals(pos, idx, first_new):
    """Smooth normals like fix_glb.fix_meshes (area-weighted face normals summed per vertex), except
    that the new (refined) vertices sum per position: vertices that share a position but not a
    colour then get the same normal, so the colour changes in the bowl leave no shading seams. The
    original vertices (index < first_new) keep the normals fix_meshes would give them."""
    acc = {}

    def key(i):
        return i if i < first_new else pos[i]
    for t in range(0, len(idx) - 2, 3):
        a, b, c = idx[t], idx[t + 1], idx[t + 2]
        pa, pb, pc = pos[a], pos[b], pos[c]
        ux, uy, uz = pb[0] - pa[0], pb[1] - pa[1], pb[2] - pa[2]
        vx, vy, vz = pc[0] - pa[0], pc[1] - pa[1], pc[2] - pa[2]
        n = (uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx)
        for k in (a, b, c):
            s = acc.setdefault(key(k), [0.0, 0.0, 0.0])
            s[0] += n[0]
            s[1] += n[1]
            s[2] += n[2]
    out = []
    for i in range(len(pos)):
        n = acc.get(key(i), (0.0, 0.0, 0.0))
        length = math.sqrt(n[0] ** 2 + n[1] ** 2 + n[2] ** 2) or 1.0
        out.append((n[0] / length, n[1] / length, n[2] / length))
    return out


def ground_at(tris, x, z):
    """Highest ground (world y) at x, z over world-space triangles, or None."""
    best = None
    for a, b, c in tris:
        d = (b[2] - c[2]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[2] - c[2])
        if abs(d) < 1e-12:
            continue
        l1 = ((b[2] - c[2]) * (x - c[0]) + (c[0] - b[0]) * (z - c[2])) / d
        l2 = ((c[2] - a[2]) * (x - c[0]) + (a[0] - c[0]) * (z - c[2])) / d
        l3 = 1 - l1 - l2
        if min(l1, l2, l3) >= -1e-7:
            y = l1 * a[1] + l2 * b[1] + l3 * c[1]
            best = y if best is None else max(best, y)
    return best


def check(js, binc, mesh):
    """The disc's rim must be buried (ground above LEVEL) all the way round, the lake bed below it."""
    tris = []
    for prim in mesh['primitives']:
        pos = [world(v) for v in fix_glb.read_accessor(js, binc, prim['attributes']['POSITION'])]
        idx = [i[0] for i in fix_glb.read_accessor(js, binc, prim['indices'])]
        for t in range(0, len(idx), 3):
            tri = (pos[idx[t]], pos[idx[t + 1]], pos[idx[t + 2]])
            if min(math.hypot(v[0] - CX, v[2] - CZ) for v in tri) < RADIUS + MARGIN + 2:
                tris.append(tri)

    def ground(x, z):
        # nudge once like tests.lake does, then fail clearly instead of comparing None
        y = ground_at(tris, x, z)
        if y is None:
            y = ground_at(tris, x + 0.011, z + 0.013)
        if y is None:
            raise SystemExit('no ground at %.2f %.2f near the lake' % (x, z))
        return y
    rim = [ground(CX + RADIUS * math.cos(a), CZ + RADIUS * math.sin(a))
           for a in (i * math.pi / 180 for i in range(360))]
    bed = ground(CX, CZ)
    shore = []
    for i in range(0, 360, 5):
        a = i * math.pi / 180
        r = RADIUS
        while r > 0 and ground(CX + r * math.cos(a), CZ + r * math.sin(a)) > LEVEL:
            r -= 0.05
        shore.append(r)
    print('rim ground: min %.2f max %.2f (water %.2f); lake bed %.2f; shoreline r %.2f..%.2f'
          % (min(rim), max(rim), LEVEL, bed, min(shore), max(shore)))
    if min(rim) <= LEVEL + 0.1:
        raise SystemExit('the water disc rim is not buried: ground %.2f at the rim' % min(rim))
    if bed >= LEVEL - 1:
        raise SystemExit('the lake bed %.2f is not below the surface %.2f' % (bed, LEVEL))


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    src = os.path.join(here, '..', 'game', 'assets', 'models', 'dunes_path.glb')
    dst = os.path.join(here, '..', 'game', 'assets', 'models', 'dunes_path_fixed.glb')

    js, binc = fix_glb.read_glb(src)
    node = next((n for n in js['nodes'] if n.get('name') == NODE), None)
    assert node is not None and 'mesh' in node, 'no %s node in %s' % (NODE, src)
    mesh = js['meshes'][node['mesh']]
    for prim in mesh['primitives']:
        before, after = carve_prim(js, binc, prim)
        if before:
            print('  refined %d triangles into %d' % (before, after))

    fix_glb.fix_meshes(js, binc)
    # drop the accessors and buffer data nothing points at any more (the replaced attributes)
    binc = compact(js, binc)
    check(js, binc, mesh)
    fix_glb.write_glb(dst, js, binc)
    print('lake (%.1f, %.1f) r=%.1f depth=%.1f level=%.1f -> %s'
          % (CX, CZ, RADIUS, DEPTH, LEVEL, os.path.normpath(dst)))


def compact(js, binc):
    """Drop accessors and buffer data nothing points at; returns the new binary chunk."""
    used = set()
    for mesh in js['meshes']:
        for prim in mesh['primitives']:
            used.update(prim['attributes'].values())
            if 'indices' in prim:
                used.add(prim['indices'])
    for key in ('skins', 'animations'):
        assert not js.get(key), 'compact() does not handle %s' % key
    remap, accessors, views, out = {}, [], [], bytearray()
    for i, acc in enumerate(js['accessors']):
        if i not in used:
            continue
        bv = js['bufferViews'][acc['bufferView']]
        data = binc[bv.get('byteOffset', 0): bv.get('byteOffset', 0) + bv['byteLength']]
        while len(out) % 4:
            out.append(0)
        nbv = dict(bv, byteOffset=len(out))
        out.extend(data)
        views.append(nbv)
        remap[i] = len(accessors)
        accessors.append(dict(acc, bufferView=len(views) - 1))
    # images/textures may reference buffer views too
    assert not any('bufferView' in im for im in js.get('images', [])), 'compact() does not handle embedded images'
    for mesh in js['meshes']:
        for prim in mesh['primitives']:
            prim['attributes'] = {k: remap[v] for k, v in prim['attributes'].items()}
            if 'indices' in prim:
                prim['indices'] = remap[prim['indices']]
    js['accessors'], js['bufferViews'] = accessors, views
    js['buffers'][0]['byteLength'] = len(out)
    return out


if __name__ == '__main__':
    main()
