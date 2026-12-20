#!/usr/bin/env python3
"""Generate a low-poly plane mesh as a GLB for the mesta plane addon.

One node, two primitives (hull in red, wing in cream), flat-shaded per-face normals.
The model's front is +Z (same convention as car.glb, which vehicles.lua faces with yaw + pi).
Output: game/addons/plane/assets/models/plane.glb (the credits json is written by hand next to it).
"""
import struct, json, math, os

def box(cx, cy, cz, sx, sy, sz):
    """axis-aligned box centred at (cx,cy,cz) with full sizes; returns (verts, normals, indices)"""
    hx, hy, hz = sx / 2, sy / 2, sz / 2
    faces = [
        ((0, 0, 1), [(-hx, -hy, hz), (hx, -hy, hz), (hx, hy, hz), (-hx, hy, hz)]),
        ((0, 0, -1), [(hx, -hy, -hz), (-hx, -hy, -hz), (-hx, hy, -hz), (hx, hy, -hz)]),
        ((1, 0, 0), [(hx, -hy, hz), (hx, -hy, -hz), (hx, hy, -hz), (hx, hy, hz)]),
        ((-1, 0, 0), [(-hx, -hy, -hz), (-hx, -hy, hz), (-hx, hy, hz), (-hx, hy, -hz)]),
        ((0, 1, 0), [(-hx, hy, hz), (hx, hy, hz), (hx, hy, -hz), (-hx, hy, -hz)]),
        ((0, -1, 0), [(-hx, -hy, -hz), (hx, -hy, -hz), (hx, -hy, hz), (-hx, -hy, hz)]),
    ]
    v, n, idx = [], [], []
    for normal, quad in faces:
        base = len(v) // 3
        for p in quad:
            v.append((p[0] + cx, p[1] + cy, p[2] + cz))
            n.append(normal)
        idx += [base, base + 1, base + 2, base, base + 2, base + 3]
    return v, n, idx

def merge(parts):
    v, n, idx = [], [], []
    for pv, pn, pi in parts:
        base = len(v)
        v += pv
        n += pn
        idx += [i + base for i in pi]
    return v, n, idx

# the airframe: fuselage, nose cowl, tail fin, tailplane in one primitive; the wing in the other
hull = merge([
    box(0, 0, 0, 0.55, 0.45, 2.6),      # fuselage
    box(0, 0, 1.45, 0.42, 0.34, 0.35), # nose cowl
    box(0, 0.45, -1.15, 0.09, 0.55, 0.5),  # tail fin
    box(0, 0.18, -1.15, 1.7, 0.07, 0.45), # tailplane
])
wing = merge([
    box(0, 0.26, 0.15, 4.2, 0.09, 0.85),  # main wing (the plane's longest side)
])

def pack(v, n, idx):
    pos = b''.join(struct.pack('<3f', *p) for p in v)
    nrm = b''.join(struct.pack('<3f', *q) for q in n)
    ind = b''.join(struct.pack('<I', i) for i in idx)
    return pos, nrm, ind

buffers, views, accessors = [], [], []
offset = 0
def add_view(data, target):
    global offset
    buffers.append(data)
    views.append({'buffer': 0, 'byteOffset': offset, 'byteLength': len(data), 'target': target})
    offset += len(data)
    return len(views) - 1

for v, n, idx in ((hull[0], hull[1], hull[2]), (wing[0], wing[1], wing[2])):
    pos, nrm, ind = pack(v, n, idx)
    a_pos = add_view(pos, 34962)
    a_nrm = add_view(nrm, 34962)
    a_idx = add_view(ind, 34963)
    accessors.append({'bufferView': a_pos, 'componentType': 5126, 'count': len(v), 'type': 'VEC3',
                      'min': [min(p[i] for p in v) for i in range(3)], 'max': [max(p[i] for p in v) for i in range(3)]})
    accessors.append({'bufferView': a_nrm, 'componentType': 5126, 'count': len(n), 'type': 'VEC3'})
    accessors.append({'bufferView': a_idx, 'componentType': 5125, 'count': len(idx), 'type': 'SCALAR'})

bin = b''.join(buffers)
pad = (4 - len(bin) % 4) % 4
bin += b'\x00' * pad

gltf = {
    'asset': {'version': '2.0', 'generator': 'mesta tools/make_plane.py'},
    'scene': 0,
    'scenes': [{'nodes': [0]}],
    'nodes': [{'mesh': 0, 'name': 'plane'}],
    'meshes': [{'primitives': [
        {'attributes': {'POSITION': 0, 'NORMAL': 1}, 'indices': 2, 'material': 0},
        {'attributes': {'POSITION': 3, 'NORMAL': 4}, 'indices': 5, 'material': 1},
    ]}],
    'materials': [
        {'name': 'hull', 'pbrMetallicRoughness': {'baseColorFactor': [0.62, 0.16, 0.14, 1], 'metallicFactor': 0.0, 'roughnessFactor': 0.8}},
        {'name': 'wing', 'pbrMetallicRoughness': {'baseColorFactor': [0.85, 0.8, 0.68, 1], 'metallicFactor': 0.0, 'roughnessFactor': 0.9}},
    ],
    'buffers': [{'byteLength': len(bin)}],
    'bufferViews': views,
    'accessors': accessors,
}

js = json.dumps(gltf, separators=(',', ':')).encode('utf-8')
js += b' ' * ((4 - len(js) % 4) % 4)

out = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'game', 'addons', 'plane', 'assets', 'models', 'plane.glb')
out = os.path.abspath(out)
os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, 'wb') as f:
    f.write(struct.pack('<III', 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(bin)))
    f.write(struct.pack('<II', len(js), 0x4E4F534A))
    f.write(js)
    f.write(struct.pack('<II', len(bin), 0x004E4942))
    f.write(bin)
print('wrote', out, os.path.getsize(out), 'bytes; hull tris', len(hull[2]) // 3, 'wing tris', len(wing[2]) // 3)