"""
Blender (4.x/5.x, headless) converter: Tonguey Toastacuga unitypackage -> glTF binary playermodel for mesta.

Run (or use tools/build.ps1 / tools/build.sh next to this file):
  blender -b --factory-startup -P build_glb.py -- <TongueyToastacuga-v5.5.1.unitypackage> <work_dir> <out.glb>

What it does:
  1. extracts the unitypackage (a tar.gz of GUID folders) into <work_dir>/src (once)
  2. imports Assets/Model/TongueyToastacuga.fbx
  3. drops the outfit meshes (arm/leg warmers, harness, paw beans, tail bags) and the invisible EyeOut shell
  4. bakes the prefab's default shape keys (Retract 100%, Widen 25%) and keeps the face/expression keys
     under stable names: Blink, BlinkL/R, JawDrop, Viseme*, expressions, wing keys
  5. builds simple PBR materials from the package textures (albedo, normal, alpha-clipped fur), 2k max
  6. exports a GLB with the skin and morph targets, Y up
Prints BUILD_GLB_OK at the end.
"""
import bpy, bmesh, sys, os, tarfile

argv = sys.argv[sys.argv.index('--') + 1:]
PKG, WORK, OUT = argv[:3]
SRC = os.path.join(WORK, 'src')

REMOVE_MESHES = {'Arms', 'Legs', 'Harness', 'PawBeans', 'TailBag-Bags', 'TailBag-Belts'}
REMOVE_MATERIALS = {'EyeOut'}                      # alpha 0 eye shell
BAKE_SHAPES = {'Retract': 1.0, 'Widen': 0.25}      # "All-in-one" prefab defaults
SHAPE_RENAME = {
    'vrc.blink_left': 'BlinkL', 'vrc.blink_right': 'BlinkR',
    'vrc.lowerlid_left': 'LowerLidL', 'vrc.lowerlid_right': 'LowerLidR',
    'jaw_open': 'JawDrop',
    **{f'vrc.v_{v}': f'Viseme{v}' for v in ['AA', 'CH', 'DD', 'EE', 'FF', 'IH', 'KK', 'NN', 'OH', 'OU', 'PP', 'RR', 'SIL', 'SS', 'TH']},
    **{n: n for n in ['HappyEyes', 'Smile', 'Unimpressed', 'Rage', 'Flourish', 'Surprised',
                      'Anger', 'Sadness', 'Widen', 'Shrink', 'WingExtend', 'WingClose']},
}
# material name (as imported) -> (albedo, normal or None, alpha clip)
TEXTURES = {
    'Body': ('AlbedoV2Body.png', 'AnthraTexture_Body_Normal.png', False),
    'Fur': ('FurTextureV2.png', None, True),
    'Eye': ('AlbedoEye.png', None, False),
}
MAX_TEX = 2048


def extract():
    done = os.path.join(SRC, '.done')
    if os.path.exists(done):
        return
    os.makedirs(SRC, exist_ok=True)
    print('extracting', PKG)
    with tarfile.open(PKG, 'r:gz') as tar:
        members = {}
        for m in tar.getmembers():
            guid, _, leaf = m.name.partition('/')
            if leaf in ('asset', 'pathname') and m.isfile():
                members.setdefault(guid, {})[leaf] = m
        for guid, parts in members.items():
            if 'asset' not in parts or 'pathname' not in parts:
                continue
            path = tar.extractfile(parts['pathname']).read().decode('utf-8').splitlines()[0].strip()
            dest = os.path.normpath(os.path.join(SRC, path))
            if not dest.startswith(os.path.normpath(SRC) + os.sep):
                print('skipping unsafe path', path)
                continue
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            with open(dest, 'wb') as f:
                f.write(tar.extractfile(parts['asset']).read())
    open(done, 'w').close()


def find_texture(name):
    for root, _, files in os.walk(os.path.join(SRC, 'Assets', 'Textures')):
        if name in files:
            return os.path.join(root, name)
    raise FileNotFoundError(name)


def load_image(name, non_color=False):
    img = bpy.data.images.load(find_texture(name))
    w, h = img.size
    if max(w, h) > MAX_TEX:
        s = MAX_TEX / max(w, h)
        img.scale(int(w * s), int(h * s))
    if non_color:
        img.colorspace_settings.name = 'Non-Color'
    img.pack()
    return img


def make_material(mat, albedo, normal, clip):
    mat.use_nodes = True
    nt = mat.node_tree
    nt.nodes.clear()
    out = nt.nodes.new('ShaderNodeOutputMaterial')
    bsdf = nt.nodes.new('ShaderNodeBsdfPrincipled')
    nt.links.new(bsdf.outputs['BSDF'], out.inputs['Surface'])
    bsdf.inputs['Roughness'].default_value = 0.75
    tex = nt.nodes.new('ShaderNodeTexImage')
    tex.image = load_image(albedo)
    nt.links.new(tex.outputs['Color'], bsdf.inputs['Base Color'])
    if clip:
        nt.links.new(tex.outputs['Alpha'], bsdf.inputs['Alpha'])
        # glTF exporter reads alpha clip from these
        if hasattr(mat, 'blend_method'):
            mat.blend_method = 'CLIP'
        if hasattr(mat, 'alpha_threshold'):
            mat.alpha_threshold = 0.5
        if hasattr(mat, 'surface_render_method'):
            mat.surface_render_method = 'DITHERED'
    if normal:
        ntex = nt.nodes.new('ShaderNodeTexImage')
        ntex.image = load_image(normal, non_color=True)
        nmap = nt.nodes.new('ShaderNodeNormalMap')
        nt.links.new(ntex.outputs['Color'], nmap.inputs['Color'])
        nt.links.new(nmap.outputs['Normal'], bsdf.inputs['Normal'])


extract()
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.fbx(filepath=os.path.join(SRC, 'Assets', 'Model', 'TongueyToastacuga.fbx'), use_anim=False)

for o in list(bpy.data.objects):
    if o.name in REMOVE_MESHES:
        bpy.data.objects.remove(o)

body = bpy.data.objects.get('Body')
assert body and body.type == 'MESH', [o.name for o in bpy.data.objects]
me = body.data

# --- delete faces of removed materials
bm = bmesh.new()
bm.from_mesh(me)
rm_idx = {i for i, m in enumerate(me.materials) if m and m.name in REMOVE_MATERIALS}
bmesh.ops.delete(bm, geom=[f for f in bm.faces if f.material_index in rm_idx], context='FACES')
bmesh.ops.delete(bm, geom=[v for v in bm.verts if not v.link_faces], context='VERTS')
bm.to_mesh(me)
bm.free()
for i in sorted(rm_idx, reverse=True):
    me.materials.pop(index=i)

# --- shape keys: bake defaults into every key, keep the useful ones, add a combined blink
kb = me.shape_keys.key_blocks
basis = kb[0]
n = len(me.vertices)
base = [basis.data[i].co.copy() for i in range(n)]
delta = [base[i] * 0 for i in range(n)]
for name, w in BAKE_SHAPES.items():
    if name in kb:
        k = kb[name]
        for i in range(n):
            delta[i] += (k.data[i].co - base[i]) * w
for k in kb:
    for i in range(n):
        k.data[i].co += delta[i]
for i in range(n):
    me.vertices[i].co = basis.data[i].co
for k in list(kb)[1:]:
    if k.name not in SHAPE_RENAME:
        body.shape_key_remove(k)
for k in list(kb)[1:]:
    k.name = SHAPE_RENAME[k.name]
    k.value = 0
if 'BlinkL' in kb and 'BlinkR' in kb:
    blink = body.shape_key_add(name='Blink', from_mix=False)
    blink.value = 0
    bl, br = kb['BlinkL'], kb['BlinkR']
    for i in range(n):
        blink.data[i].co = basis.data[i].co + (bl.data[i].co - basis.data[i].co) + (br.data[i].co - basis.data[i].co)
print('shape keys:', [k.name for k in kb])

# --- materials
for m in me.materials:
    if m and m.name in TEXTURES:
        make_material(m, *TEXTURES[m.name])
    elif m:
        print('WARNING: no textures for material', m.name)

# drop everything that is not the armature or a mesh parented to it
arm = next(o for o in bpy.data.objects if o.type == 'ARMATURE')
for o in list(bpy.data.objects):
    if o.type not in ('ARMATURE', 'MESH'):
        # keep empties that are parents of the armature (Unity root), the exporter folds their transform in
        if not any(c == arm for c in o.children_recursive):
            bpy.data.objects.remove(o)
print('bones:', len(arm.data.bones), 'meshes:', [o.name for o in bpy.data.objects if o.type == 'MESH'])

os.makedirs(os.path.dirname(os.path.abspath(OUT)), exist_ok=True)
kw = dict(filepath=OUT, export_format='GLB', export_skins=True, export_morph=True, export_morph_normal=False,
          export_animations=False, export_yup=True, export_apply=False, export_image_format='AUTO')
props = bpy.ops.export_scene.gltf.get_rna_type().properties.keys()
bpy.ops.export_scene.gltf(**{k: v for k, v in kw.items() if k in props or k == 'filepath'})
print('wrote', OUT, os.path.getsize(OUT), 'bytes')
print('BUILD_GLB_OK')
