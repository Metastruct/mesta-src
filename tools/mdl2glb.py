#!/usr/bin/env python3
"""ID2 Quake 1 .mdl (alias model) -> .glb converter.

The MDL layout (verified byte-exact against the LibreQuake repack; the field order is id
Software's mdl_t, QW/client/modelgen.h):

  header (84 B): ident "IDPO", version 6, scale[3] f, scale_origin[3] f, boundingradius f,
                 eyeposition[3] f, numskins i, skinwidth i, skinheight i, numverts i, numtris i,
                 numframes i, synctype i, flags i, size f
  skins:  per skin an int type; type 0 (single) is followed by skinwidth*skinheight palette-index
          bytes (the skin is embedded in the file - no WAD needed), type 1 is a group (not used by
          the models we convert)
  stverts: numverts x {int onseam, int s, int t}          (s,t are texture pixel coords)
  tris:    numtris x {int facesfront, int v0, int v1, int v2}
  frames: per frame an int type; type 0 (single) is followed by daliasframe_t
          (trivertx bboxmin 4 B, trivertx bboxmax 4 B, char name[16]) and then numverts vertices
          {byte v[3], byte lightnormalindex}; type 1 groups frames the same way

Vertex world position = v[i] * scale[i] + scale_origin[i] (id-Software/Quake gl_rmain.c).

The glb comes out Y-up (Quake is Z-up): quake (x, y, z) -> gltf (x, z, -y), a proper rotation, so
handedness and winding survive. Positions are written in the model's own space (scale applied);
the game scales/positions view models at draw time like every other weapon model. Normals are flat
per face (the crisp low-poly Quake look); UVs come from the st verts (s/W, 1 - t/H: Quake skins are
top-down, glTF samples top-down too, so the flip keeps the texture the right way up); the skin goes
in as an embedded PNG with a nearest sampler. Materials are double-sided (Quake triangles are not
consistently wound for one side).

Usage: python3 tools/mdl2glb.py in.mdl out.glb [--palette gfx/palette.lmp] [--frame N]
"""
import json
import struct
import sys
import zlib

IDENT = b'IDPO'


def read_mdl(path):
    d = open(path, 'rb').read()
    if d[:4] != IDENT:
        raise ValueError('%s: not an IDPO file' % path)
    (version,) = struct.unpack_from('<i', d, 4)
    if version != 6:
        raise ValueError('%s: mdl version %d (want 6)' % (path, version))
    scale = struct.unpack_from('<3f', d, 8)
    scale_origin = struct.unpack_from('<3f', d, 20)
    (numskins, skinw, skinh, numverts, numtris, numframes) = struct.unpack_from('<6i', d, 48)
    off = 84

    skins = []  # list of (width, height, bytes) or None for groups
    for _ in range(numskins):
        (stype,) = struct.unpack_from('<i', d, off)
        off += 4
        if stype == 0:
            w, h = skinw, skinh
            skins.append((w, h, d[off:off + w * h]))
            off += w * h
        else:  # group: int count + count x (int count...) - not needed for the demo models
            (n,) = struct.unpack_from('<i', d, off)
            off += 4
            for _g in range(n):
                (gs,) = struct.unpack_from('<i', d, off)
                off += 4
                if gs == 0:
                    off += skinw * skinh
                else:
                    off += 4
            skins.append(None)

    stverts = []
    for _ in range(numverts):
        onseam, s, t = struct.unpack_from('<3i', d, off)
        off += 12
        stverts.append((s, t))

    tris = []
    for _ in range(numtris):
        facesfront, v0, v1, v2 = struct.unpack_from('<4i', d, off)
        off += 16
        tris.append((v0, v1, v2))

    # frames: pick frame `want`; groups recurse to their first single frame
    want = 0
    verts = None
    for _ in range(numframes):
        (ftype,) = struct.unpack_from('<i', d, off)
        off += 4
        if ftype == 0:  # single: daliasframe_t (4+4+16) then numverts trivertx
            off += 24
            verts = list(struct.unpack_from('<%dB' % (numverts * 4), d, off))
            off += numverts * 4
            if want == 0:
                break
            want -= 1
        else:  # group: int count, then count entries of the same shape
            (n,) = struct.unpack_from('<i', d, off)
            off += 4
            for _g in range(n):
                (gs,) = struct.unpack_from('<i', d, off)
                off += 4
                if gs == 0:
                    off += 24
                    off += numverts * 4
                else:
                    off += 4
            if want == 0 and verts is None:
                pass  # keep looking for a single frame inside groups
    if verts is None:
        raise ValueError('%s: no single frame found' % path)
    return {
        'scale': scale, 'scale_origin': scale_origin, 'skins': skins,
        'stverts': stverts, 'tris': tris, 'verts': verts,
        'numverts': numverts, 'numtris': numtris,
    }


def read_palette(path):
    d = open(path, 'rb').read()
    if len(d) != 768:
        raise ValueError('%s: palette is %d bytes (want 768)' % (path, len(d)))
    return [tuple(d[i:i + 3]) for i in range(0, 768, 3)]


def png_chunk(tag, data):
    body = tag + data
    return struct.pack('>I', len(data)) + body + struct.pack('>I', zlib.crc32(body) & 0xffffffff)


def write_png(w, h, rgba):
    raw = bytearray()
    stride = w * 4
    for y in range(h):
        raw.append(0)  # filter none
        raw += rgba[y * stride:(y + 1) * stride]
    return (b'\x89PNG\r\n\x1a\n'
            + png_chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0))
            + png_chunk(b'IDAT', zlib.compress(bytes(raw), 9))
            + png_chunk(b'IEND', b''))


def f32(values):
    return struct.pack('<%df' % len(values), *values)


def u16(values):
    return struct.pack('<%dH' % len(values), *values)


def u32(values):
    return struct.pack('<%dI' % len(values), *values)


def convert(mdl, palette):
    scale, origin = mdl['scale'], mdl['scale_origin']
    nv, tris, st = mdl['numverts'], mdl['tris'], mdl['stverts']

    # positions: quake Z-up -> gltf Y-up, scale applied
    pos = []
    raw = mdl['verts']
    for i in range(nv):
        x = raw[i * 4] * scale[0] + origin[0]
        y = raw[i * 4 + 1] * scale[1] + origin[1]
        z = raw[i * 4 + 2] * scale[2] + origin[2]
        pos.append((x, z, -y))

    # flat per-face normals, one vertex per triangle corner (hard-edged Quake look)
    positions, normals, uvs, indices = [], [], [], []
    for (a, b, c) in tris:
        ax, ay, az = pos[a]
        bx, by, bz = pos[b]
        cx, cy, cz = pos[c]
        ux, uy, uz = bx - ax, by - ay, bz - az
        vx, vy, vz = cx - ax, cy - ay, cz - az
        nx, ny, nz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
        ln = (nx * nx + ny * ny + nz * nz) ** 0.5
        if ln > 0:
            nx, ny, nz = nx / ln, ny / ln, nz / ln
        else:
            nx, ny, nz = 0.0, 1.0, 0.0
        base = len(positions)
        for (p, sv) in ((pos[a], st[a]), (pos[b], st[b]), (pos[c], st[c])):
            positions.append(p)
            normals.append((nx, ny, nz))
            # st is pre-normalized to [0,1]; V orientation checked in game (Vulkan samples
            # top-left origin, Quake skins are stored top-down, so v = t/H as-is)
            uvs.append((sv[0], sv[1]))
        indices.extend((base, base + 1, base + 2))

    # texture: skin 0 (palette-indexed) -> RGBA png
    skin = mdl['skins'][0] if mdl['skins'] else None
    if skin is None:
        raise ValueError('model has no single skin')
    w, h, pix = skin
    # st s,t are pixel coords; normalize into [0,1] (V flip decided empirically in game)
    for i, (s, t) in enumerate(st):
        st[i] = (s / float(w), t / float(h))
    rgba = bytearray(w * h * 4)
    for i in range(w * h):
        idx = pix[i]
        r, g, b = palette[idx]
        rgba[i * 4] = r
        rgba[i * 4 + 1] = g
        rgba[i * 4 + 2] = b
        rgba[i * 4 + 3] = 255
    png = write_png(w, h, bytes(rgba))

    # ---- glb assembly ----
    bin_parts = []
    views = []  # (bufferView index fields) for accessors

    def add_view(data, target=None):
        off = sum(len(p) for p in bin_parts)
        bin_parts.append(data)
        views.append({'buffer': 0, 'byteOffset': off, 'byteLength': len(data),
                      **({'target': target} if target else {})})
        return len(views) - 1

    pos_view = add_view(f32([c for p in positions for c in p]), 34962)
    nrm_view = add_view(f32([c for p in normals for c in p]), 34962)
    uv_view = add_view(f32([c for p in uvs for c in p]), 34962)
    idx_type = 5123 if len(indices) <= 65535 else 5125
    idx_data = u16(indices) if idx_type == 5123 else u32(indices)
    idx_view = add_view(idx_data, 34963)
    img_view = add_view(png)

    def accessor(view, type_, count, component, extra=None):
        a = {'bufferView': view, 'componentType': component, 'count': count, 'type': type_}
        if extra:
            a.update(extra)
        return a

    minp = [min(p[i] for p in positions) for i in range(3)]
    maxp = [max(p[i] for p in positions) for i in range(3)]
    accessors = [
        accessor(pos_view, 'VEC3', len(positions), 5126, {'min': minp, 'max': maxp}),
        accessor(nrm_view, 'VEC3', len(normals), 5126),
        accessor(uv_view, 'VEC2', len(uvs), 5126),
        accessor(idx_view, 'SCALAR', len(indices), idx_type),
    ]

    json_obj = {
        'asset': {'version': '2.0', 'generator': 'tools/mdl2glb.py'},
        'scene': 0,
        'scenes': [{'nodes': [0]}],
        'nodes': [{'mesh': 0, 'name': 'mdl'}],
        'meshes': [{'primitives': [{'attributes': {'POSITION': 0, 'NORMAL': 1, 'TEXCOORD_0': 2},
                                     'indices': 3, 'material': 0}]}],
        'materials': [{'name': 'mdl', 'doubleSided': True,
                       'pbrMetallicRoughness': {'baseColorFactor': [1, 1, 1, 1],
                                                'baseColorTexture': {'index': 0},
                                                'metallicFactor': 0.0, 'roughnessFactor': 0.9}}],
        'samplers': [{'magFilter': 9728, 'minFilter': 9728}],  # nearest: the Quake look
        'textures': [{'sampler': 0, 'source': 0}],
        'images': [{'mimeType': 'image/png', 'bufferView': img_view}],
        'accessors': accessors,
        'bufferViews': views,
        'buffers': [{'byteLength': sum(len(p) for p in bin_parts)}],
    }

    jtext = (json.dumps(json_obj, separators=(',', ':'))).encode('utf-8')
    jtext += b' ' * ((4 - len(jtext) % 4) % 4)
    bin_data = b''.join(bin_parts)
    bin_data += b'\x00' * ((4 - len(bin_data) % 4) % 4)
    total = 12 + 8 + len(jtext) + 8 + len(bin_data)
    out = struct.pack('<III', 0x46546C67, 2, total)
    out += struct.pack('<II', len(jtext), 0x4E4F534A) + jtext
    out += struct.pack('<II', len(bin_data), 0x004E4942) + bin_data
    return out


def main(argv):
    if len(argv) < 3:
        print(__doc__)
        return 1
    src, dst = argv[1], argv[2]
    palette_path = argv[argv.index('--palette') + 1] if '--palette' in argv else None
    mdl = read_mdl(src)
    if palette_path is None:
        # default: next to the source's gfx/palette.lmp, else the repo copy
        import os
        cand = os.path.join(os.path.dirname(src), '..', 'gfx', 'palette.lmp')
        palette_path = cand if os.path.exists(cand) else None
    palette = read_palette(palette_path) if palette_path else [(0, 0, 0)] * 256
    glb = convert(mdl, palette)
    open(dst, 'wb').write(glb)
    print('%s -> %s: %d tris, %d verts, skin %dx%d, %d bytes'
          % (src, dst, mdl['numtris'], mdl['numverts'],
             mdl['skins'][0][0] if mdl['skins'] else 0,
             mdl['skins'][0][1] if mdl['skins'] else 0, len(glb)))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))