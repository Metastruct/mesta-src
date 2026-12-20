#!/usr/bin/env python3
"""Generate a simple door panel mesh as a GLB for the mesta doors addon.

One flat-shaded box panel (the door leaf). The hinge is the panel's -X edge; the doors addon
rotates the prop about that edge when opening. Output: game/assets/models/door.glb
(the credits json is written by hand next to it).
"""
import struct, json, math, os

def box(cx, cy, cz, sx, sy, sz):
    """axis-aligned box centred at (cx,cy,cz) with full sizes; returns (verts, normals, indices)"""
    hx, hy, hz = sx / 2, sy / 2, sz / 2
    faces = [
        ((0, 0, 1), [(-hx, -hy, hz), (hx, -hy, hz), (hx, hy, hz), (-hx, hy, hz)]),
        ((0, 0, -1), [(hx, -hy, -hz), (-hx, -hy, -hz), (-hx, hy, -hz), (hx, hy, -hz)]),
        ((1, 0, 0), [(hx, -hy, hz), (hx, -hy, -hz), (hx, hy, -hz), (hx, hy, hz)]),
        ((-1, 0, 0), [(-hx, -hy, -hz), (-hx, -hy, hz), (-hx, hy, -hz), (-hx, hy, -hz)]),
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

# door leaf: 1.0 wide, 2.1 tall, 0.1 thick, centred on the origin (hinge at the -X edge)
body = box(0, 0, 0, 1.0, 2.1, 0.1)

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

v, n, idx = body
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
    'asset': {'version': '2.0', 'generator': 'mesta tools/make_door.py'},
    'scene': 0,
    'scenes': [{'nodes': [0]}],
    'nodes': [{'mesh': 0, 'name': 'door'}],
    'meshes': [{'primitives': [
        {'attributes': {'POSITION': 0, 'NORMAL': 1}, 'indices': 2, 'material': 0},
    ]}],
    'materials': [
        {'name': 'door', 'pbrMetallicRoughness': {'baseColorFactor': [0.45, 0.30, 0.18, 1], 'metallicFactor': 0.0, 'roughnessFactor': 0.85}},
    ],
    'buffers': [{'byteLength': len(bin)}],
    'bufferViews': views,
    'accessors': accessors,
}

js = json.dumps(gltf, separators=(',', ':')).encode('utf-8')
js += b' ' * ((4 - len(js) % 4) % 4)

out = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'game', 'assets', 'models', 'door.glb')
out = os.path.abspath(out)
with open(out, 'wb') as f:
    f.write(struct.pack('<III', 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(bin)))
    f.write(struct.pack('<II', len(js), 0x4E4F534A))
    f.write(js)
    f.write(struct.pack('<II', len(bin), 0x004E4942))
    f.write(bin)
print('wrote', out, os.path.getsize(out), 'bytes; tris', len(idx) // 3)