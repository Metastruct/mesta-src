"""Fix glTF binaries for lovr: add NORMAL (smooth, from triangles) when missing and expand
COLOR_0 VEC3 float -> VEC4 float (alpha 1). Pure stdlib.

usage: python tools/fix_glb.py in.glb out.glb
"""
import json
import math
import struct
import sys


def read_glb(path):
    data = open(path, 'rb').read()
    magic, version, length = struct.unpack_from('<III', data, 0)
    assert magic == 0x46546C67, 'not a glb'
    off = 12
    js, binc = None, b''
    while off < length:
        clen, ctype = struct.unpack_from('<II', data, off)
        chunk = data[off + 8: off + 8 + clen]
        if ctype == 0x4E4F534A:
            js = json.loads(chunk)
        elif ctype == 0x004E4942:
            binc = chunk
        off += 8 + clen
    return js, bytearray(binc)


def write_glb(path, js, binc):
    jb = json.dumps(js, separators=(',', ':')).encode()
    jb += b' ' * ((4 - len(jb) % 4) % 4)
    binc += b'\0' * ((4 - len(binc) % 4) % 4)
    total = 12 + 8 + len(jb) + 8 + len(binc)
    with open(path, 'wb') as f:
        f.write(struct.pack('<III', 0x46546C67, 2, total))
        f.write(struct.pack('<II', len(jb), 0x4E4F534A) + jb)
        f.write(struct.pack('<II', len(binc), 0x004E4942) + bytes(binc))


COMP = {5120: ('b', 1), 5121: ('B', 1), 5122: ('h', 2), 5123: ('H', 2), 5125: ('I', 4), 5126: ('f', 4)}
NCOMP = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4}


def read_accessor(js, binc, idx):
    acc = js['accessors'][idx]
    bv = js['bufferViews'][acc['bufferView']]
    fmt, size = COMP[acc['componentType']]
    n = NCOMP[acc['type']]
    stride = bv.get('byteStride', size * n)
    base = bv.get('byteOffset', 0) + acc.get('byteOffset', 0)
    out = []
    for i in range(acc['count']):
        out.append(struct.unpack_from('<' + fmt * n, binc, base + i * stride))
    return out


def append_accessor(js, binc, values, ctype, bounds=False):
    """Append float values as a new accessor. bounds=True writes min/max, which glTF requires on
    POSITION (lovr takes each mesh part's bounding box from them)."""
    n = len(values[0])
    raw = b''.join(struct.pack('<' + 'f' * n, *v) for v in values)
    while len(binc) % 4:
        binc.append(0)
    js['bufferViews'].append({'buffer': 0, 'byteOffset': len(binc), 'byteLength': len(raw)})
    binc.extend(raw)
    acc = {'bufferView': len(js['bufferViews']) - 1, 'componentType': 5126, 'count': len(values), 'type': ctype}
    if bounds:
        # rounded through float32 like the stored values, so min/max match the data exactly
        f32 = [struct.unpack('<' + 'f' * n, struct.pack('<' + 'f' * n, *v)) for v in values]
        acc['min'] = [min(v[k] for v in f32) for k in range(n)]
        acc['max'] = [max(v[k] for v in f32) for k in range(n)]
    js['accessors'].append(acc)
    return len(js['accessors']) - 1


def fix_meshes(js, binc):
    """Add smooth normals and expand COLOR_0 to RGBA in place (used by main and tools/carve_lake.py)."""
    for mesh in js['meshes']:
        for prim in mesh['primitives']:
            attrs = prim['attributes']
            pos = read_accessor(js, binc, attrs['POSITION'])
            if 'COLOR_0' in attrs and js['accessors'][attrs['COLOR_0']]['type'] == 'VEC3':
                cols = read_accessor(js, binc, attrs['COLOR_0'])
                attrs['COLOR_0'] = append_accessor(js, binc, [(c[0], c[1], c[2], 1.0) for c in cols], 'VEC4')
            if 'NORMAL' not in attrs:
                if 'indices' in prim:
                    idx = [i[0] for i in read_accessor(js, binc, prim['indices'])]
                else:
                    idx = list(range(len(pos)))
                normals = [[0.0, 0.0, 0.0] for _ in pos]
                for t in range(0, len(idx) - 2, 3):
                    a, b, c = idx[t], idx[t + 1], idx[t + 2]
                    pa, pb, pc = pos[a], pos[b], pos[c]
                    ux, uy, uz = pb[0] - pa[0], pb[1] - pa[1], pb[2] - pa[2]
                    vx, vy, vz = pc[0] - pa[0], pc[1] - pa[1], pc[2] - pa[2]
                    nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
                    for k in (a, b, c):
                        normals[k][0] += nx
                        normals[k][1] += ny
                        normals[k][2] += nz
                out = []
                for n in normals:
                    length = math.sqrt(n[0] ** 2 + n[1] ** 2 + n[2] ** 2) or 1.0
                    out.append((n[0] / length, n[1] / length, n[2] / length))
                attrs['NORMAL'] = append_accessor(js, binc, out, 'VEC3')


def main(src, dst):
    js, binc = read_glb(src)
    fix_meshes(js, binc)
    js['buffers'][0]['byteLength'] = len(binc)
    write_glb(dst, js, binc)
    print('wrote', dst)


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
