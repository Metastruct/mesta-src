# Generates game/assets/models/hut.glb: a small adobe building with a walkable interior
# (door opening, two window openings, flat roof). Run with: blender -b --python tools/make_hut.py
# from the repo root. Blender 4.3.
import bpy
import os

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', 'game', 'assets', 'models', 'hut.glb')

bpy.ops.wm.read_factory_settings(use_empty=True)


def box(name, sx, sy, sz, x, y, z, color):
    """Axis-aligned box in meters; (x, y, z) is its centre, Z up (Blender) -> glTF Y-up on export."""
    bpy.ops.mesh.primitive_cube_add(size=1, location=(x, y, z))
    ob = bpy.context.active_object
    ob.name = name
    ob.scale = (sx, sy, sz)
    bpy.ops.object.transform_apply(scale=True)
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    bsdf = mat.node_tree.nodes['Principled BSDF']
    bsdf.inputs['Base Color'].default_value = color
    bsdf.inputs['Roughness'].default_value = 0.9
    ob.data.materials.append(mat)
    return ob


ADOBE = (0.78, 0.68, 0.52, 1.0)
WOOD = (0.40, 0.28, 0.18, 1.0)
FLOOR = (0.70, 0.60, 0.45, 1.0)

W = 6.0      # footprint along X
D = 5.0      # footprint along Y
H = 3.0      # wall height
T = 0.25     # wall thickness
DOOR_W, DOOR_H = 1.1, 2.1
WIN_W, WIN_Z0, WIN_Z1 = 1.2, 1.1, 2.1

# floor slab (top at z=0, sinks a little into the sand)
box('floor', W, D, 0.5, 0, 0, -0.25, FLOOR)

# front wall (y = -D/2) with the door opening in the middle
fy = -D / 2 + T / 2
side_w = (W - DOOR_W) / 2
box('front_left', side_w, T, H, -(DOOR_W / 2 + side_w / 2), fy, H / 2, ADOBE)
box('front_right', side_w, T, H, (DOOR_W / 2 + side_w / 2), fy, H / 2, ADOBE)
box('front_lintel', DOOR_W, T, H - DOOR_H, 0, fy, (H + DOOR_H) / 2, ADOBE)

# back wall (y = +D/2), solid
box('back', W, T, H, 0, D / 2 - T / 2, H / 2, ADOBE)

# side walls (x = +-W/2) with a window opening in the middle
for sx in (-1, 1):
    x = sx * (W / 2 - T / 2)
    pil = (D - WIN_W) / 2
    box('side_%s_a' % sx, T, pil, H, x, -(WIN_W / 2 + pil / 2), H / 2, ADOBE)
    box('side_%s_b' % sx, T, pil, H, x, (WIN_W / 2 + pil / 2), H / 2, ADOBE)
    box('side_%s_sill' % sx, T, WIN_W, WIN_Z0, x, 0, WIN_Z0 / 2, ADOBE)
    box('side_%s_head' % sx, T, WIN_W, H - WIN_Z1, x, 0, (H + WIN_Z1) / 2, ADOBE)

# flat roof with a small overhang
box('roof', W + 0.6, D + 0.6, 0.2, 0, 0, H + 0.1, WOOD)

# one wooden crate inside, in a corner (sittable, looks lived-in)
box('crate', 0.8, 0.8, 0.8, W / 2 - T - 0.5, D / 2 - T - 0.5, 0.4, WOOD)

bpy.ops.export_scene.gltf(filepath=os.path.abspath(OUT), export_format='GLB')
print('wrote', os.path.abspath(OUT))