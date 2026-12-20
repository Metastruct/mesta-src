#!/usr/bin/env python3
"""Generate a low-poly car mesh as a GLB for the mesta vehicles addon.

One mesh, flat-shaded (per-face normals), two primitives: body (blue) and wheels (dark).
Output: game/assets/models/car.glb (the credits json is written by hand next to it).
"""
import struct, json, math, os

def box(cx, cy, cz, sx, sy, sz):
    """axis-aligned box centred at (cx,cy,cz) with half sizes; returns (verts, normals, indices)"""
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

def cylinder_x(cx, cy, cz, r, w, seg=12):
    """cylinder with its axis along X, centred at (cx,cy,cz); flat-shaded"""
    v, n, idx = [], [], []
    hw = w / 2
    for i in range(seg):
        a0, a1 = 2 * math.pi * i / seg, 2 * math.pi * (i + 1) / seg
        y0, z0 = math.cos(a0) * r, math.sin(a0) * r
        y1, z1 = math.cos(a1) * r, math.sin(a1) * r
        am = (a0 + a1) / 2
        base = len(v) // 3
        quad = [(cx - hw, y0, z0), (cx - hw, y1, z1), (cx + hw, y1, z1), (cx + hw, y0, z0)]
        for p in quad:
            v.append(p)
            n.append((0, math.cos(am), math.sin(am)))
        idx += [base, base + 1, base + 2, base, base + 2, base + 3]
    # caps (flat fans, normal along the axis)
    for side in (-1, 1):
        base = len(v) // 3
        v.append((cx + side * hw, 0, 0))
        n.append((side, 0, 0))
        for i in range(seg):
            a0, a1 = 2 * math.pi * i / seg, 2 * math.pi * (i + 1) / seg
            v.append((cx + side * hw, math.cos(a0) * r, math.sin(a0) * r))
            n.append((side, 0, 0))
            v.append((cx + side * hw, math.cos(a1) * r, math.sin(a1) * r))
            n.append((side, 0, 0))
        for i in range(seg):
            idx += [base, base + 1 + i * 2, base + 2 + i * 2] if side > 0 else [base, base + 2 + i * 2, base + 1 + i * 2]
    # move the whole cylinder to (cx, cy, cz): the axis helpers already put x at cx and y/z at 0
    out = [(p[0], p[1] + cy, p[2] + cz) for p in v]
    return out, n, idx

def merge(parts):
    v, n, idx = [], [], []
    for pv, pn, pi in parts:
        base = len(v)
        v += pv
        n += pn
        idx += [i + base for i in pi]
    return v, n, idx

body = merge([
    box(0, 0.45, 0, 1.0, 0.5, 2.0),          # chassis
    box(0, 0.95, -0.35, 0.86, 0.5, 0.9),    # cabin
    box(0, 0.62, 0.75, 0.9, 0.16, 0.5),     # hood block
])
wheels = merge([
    cylinder_x(0.56, 0.32, 0.62, 0.32, 0.2),
    cylinder_x(-0.56, 0.32, 0.62, 0.32, 0.2),
    cylinder_x(0.56, 0.32, -0.62, 0.32, 0.2),
    cylinder_x(-0.56, 0.32, -0.62, 0.32, 0.2),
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

for v, n, idx in ((body[0], body[1], body[2]), (wheels[0], wheels[1], wheels[2])):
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
    'asset': {'version': '2.0', 'generator': 'mesta tools/make_vehicle.py'},
    'scene': 0,
    'scenes': [{'nodes': [0]}],
    'nodes': [{'mesh': 0, 'name': 'car'}],
    'meshes': [{'primitives': [
        {'attributes': {'POSITION': 0, 'NORMAL': 1}, 'indices': 2, 'material': 0},
        {'attributes': {'POSITION': 3, 'NORMAL': 4}, 'indices': 5, 'material': 1},
    ]}],
    'materials': [
        {'name': 'body', 'pbrMetallicRoughness': {'baseColorFactor': [0.16, 0.42, 0.72, 1], 'metallicFactor': 0.0, 'roughnessFactor': 0.8}},
        {'name': 'wheels', 'pbrMetallicRoughness': {'baseColorFactor': [0.12, 0.12, 0.13, 1], 'metallicFactor': 0.0, 'roughnessFactor': 0.9}},
    ],
    'buffers': [{'byteLength': len(bin)}],
    'bufferViews': views,
    'accessors': accessors,
}

js = json.dumps(gltf, separators=(',', ':')).encode('utf-8')
js += b' ' * ((4 - len(js) % 4) % 4)

out = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'game', 'assets', 'models', 'car.glb')
out = os.path.abspath(out)
with open(out, 'wb') as f:
    f.write(struct.pack('<III', 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(bin)))
    f.write(struct.pack('<II', len(js), 0x4E4F534A))
    f.write(js)
    f.write(struct.pack('<II', len(bin), 0x004E4942))
    f.write(bin)
print('wrote', out, os.path.getsize(out), 'bytes; body tris', len(body[2]) // 3, 'wheel tris', len(wheels[2]) // 3)