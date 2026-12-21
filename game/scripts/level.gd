## Port of mesta's shared/level.lua: loads a level def (map model, collision, trees, static models,
## lights, water, sky) into the scene. Placement math matches mesta, so the world lines up with a mesta server.
class_name Level
extends Node3D

const DEFS := {
	"dunes": {
		"model": "res://assets/models/dunes_path_fixed.glb",
		"scale": 0.01, # the tile is authored in centimeters
		"collide": ["D_tile_walk"],
		"trees": {"count": 70, "seed": 1337, "radius": 120.0, "clear": 9.0, "model": "res://assets/models/tree.glb", "scale": 0.55},
		"spawns": [[0, 0, 0], [3, 0, 2], [-3, 0, 2], [2, 0, -3], [-2, 0, -3]],
		"sky": "night",
		"lights": [
			{"x": 5, "z": -6, "height": 3.2, "color": [1.0, 0.72, 0.42], "intensity": 9, "range": 16, "lamp": true},
			{"x": 20, "z": -14, "height": 2.4, "color": [1.0, 0.75, 0.45], "intensity": 5, "range": 8},
		],
		"water": {"cx": -24.0, "cz": 0.0, "radius": 12.0, "level": -0.8},
		"models": [
			{"model": "res://assets/models/radio_tower.glb", "x": 34, "z": -46, "yaw": 0.6, "height": 24, "sink": 0.5},
			{"model": "res://assets/models/hut.glb", "x": 20, "z": -14, "yaw": 0.5, "sink": 0.05},
		],
	},
}

# mesta client/sky.lua presets (sun = direction TO the light)
const SKIES := {
	"night": {"sun": Vector3(0.3, 0.5, -0.6), "sun_color": Color(0.25, 0.30, 0.45), "sky_amb": Color(0.065, 0.08, 0.15),
		"ground_amb": Color(0.025, 0.025, 0.045), "fog": Color(0.03, 0.05, 0.10), "fog_density": 0.008},
}

var def: Dictionary
var level_name: String
var spawns: Array[Vector3] = []
var water: Dictionary = {}
var _body: StaticBody3D

signal loaded

func load_level(name: String) -> void:
	level_name = name
	def = DEFS[name]
	_body = StaticBody3D.new()
	_body.name = "WorldCollision"
	add_child(_body)

	# map model
	var map: Node3D = (load(def.model) as PackedScene).instantiate()
	map.scale = Vector3.ONE * def.scale
	add_child(map)
	for mi in _meshes(map):
		_vertex_colors(mi)
		if mi.name in def.collide or mi.get_parent().name in def.collide:
			_add_trimesh(mi, map.transform)

	_setup_sky(SKIES[def.sky])
	if def.has("water"):
		water = def.water
		_add_water(water)

	# everything else stands on the ground: wait until the physics space knows the collision mesh
	await get_tree().physics_frame
	await get_tree().physics_frame

	for sp in def.spawns:
		var y = ground_at(sp[0], sp[2])
		spawns.append(Vector3(sp[0], (y if y != null else 0.0) + 0.05, sp[2]))
	for l in def.get("lights", []):
		_add_light(l)
	if def.has("trees"):
		_add_trees(def.trees)
	for m in def.get("models", []):
		_add_model(m)
	loaded.emit()

## ray down onto the level collision (level.groundAt)
func ground_at(x: float, z: float) -> Variant:
	var q := PhysicsRayQueryParameters3D.create(Vector3(x, 500, z), Vector3(x, -500, z))
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	return hit.position.y if hit else null

static func _meshes(root: Node) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	for n in root.find_children("*", "MeshInstance3D", true, false):
		out.append(n)
	return out

## the dunes tile is coloured by vertex colours (COLOR_0) with white base colours
static func _vertex_colors(mi: MeshInstance3D) -> void:
	var mesh := mi.mesh
	if mesh == null: return
	for s in mesh.get_surface_count():
		var fmt: int = mesh.surface_get_format(s)
		if fmt & Mesh.ARRAY_FORMAT_COLOR:
			var mat := mesh.surface_get_material(s)
			if mat is StandardMaterial3D and not mat.vertex_color_use_as_albedo:
				mat = mat.duplicate()
				mat.vertex_color_use_as_albedo = true
				mi.set_surface_override_material(s, mat)

## exact triangle collision for a mesh, baked into world space (scale included)
func _add_trimesh(mi: MeshInstance3D, root_xf: Transform3D) -> void:
	var xf := root_xf * _local_xf(mi, mi.owner if mi.owner else mi)
	var faces := mi.mesh.get_faces()
	for i in faces.size():
		faces[i] = xf * faces[i]
	_add_faces(faces)

func _add_faces(faces: PackedVector3Array) -> void:
	var shape := ConcavePolygonShape3D.new()
	shape.backface_collision = true # mesh triangle normals face either way (pmove handles both)
	shape.set_faces(faces)
	var cs := CollisionShape3D.new()
	cs.shape = shape
	_body.add_child(cs)

## transform of a node relative to an ancestor, without needing the tree
static func _local_xf(n: Node3D, ancestor: Node) -> Transform3D:
	var xf := Transform3D.IDENTITY
	var cur: Node = n
	while cur and cur != ancestor:
		if cur is Node3D: xf = (cur as Node3D).transform * xf
		cur = cur.get_parent()
	return xf

func _setup_sky(s: Dictionary) -> void:
	var env := Environment.new()
	var sky := Sky.new()
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/sky_night.gdshader")
	mat.set_shader_parameter("sun_dir", s.sun)
	sky.sky_material = mat
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = s.sky_amb.lerp(s.ground_amb, 0.3)
	env.ambient_light_energy = 2.0
	env.fog_enabled = true
	env.fog_light_color = s.fog
	env.fog_density = s.fog_density
	env.fog_sky_affect = 0.0
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)
	var sun := DirectionalLight3D.new()
	sun.name = "Moon"
	sun.light_color = s.sun_color
	sun.light_energy = 1.6
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 80.0
	add_child(sun)
	sun.look_at_from_position(Vector3.ZERO, -(s.sun as Vector3).normalized(), Vector3.UP)

func _add_water(w: Dictionary) -> void:
	var mi := MeshInstance3D.new()
	var disc := CylinderMesh.new()
	disc.top_radius = w.radius
	disc.bottom_radius = w.radius
	disc.height = 0.02
	disc.radial_segments = 64
	mi.mesh = disc
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.10, 0.22, 0.32, 0.75)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.metallic_specular = 0.9
	mat.roughness = 0.08
	mi.material_override = mat
	mi.position = Vector3(w.cx, w.level, w.cz)
	mi.name = "Water"
	add_child(mi)

func _add_light(l: Dictionary) -> void:
	var g = ground_at(l.x, l.z)
	var ground: float = g if g != null else 0.0
	var light := OmniLight3D.new()
	light.light_color = Color(l.color[0], l.color[1], l.color[2])
	light.light_energy = l.intensity * 0.35
	light.omni_range = l.range
	light.omni_attenuation = 1.2
	light.shadow_enabled = true
	light.position = Vector3(l.x, ground + l.height, l.z)
	add_child(light)
	if l.get("lamp", false):
		var post := MeshInstance3D.new()
		var cyl := CylinderMesh.new()
		cyl.top_radius = 0.05
		cyl.bottom_radius = 0.07
		cyl.height = l.height
		post.mesh = cyl
		post.position = Vector3(l.x, ground + l.height / 2.0, l.z)
		var pm := StandardMaterial3D.new()
		pm.albedo_color = Color(0.15, 0.14, 0.13)
		post.material_override = pm
		add_child(post)
		var bulb := MeshInstance3D.new()
		var sph := SphereMesh.new()
		sph.radius = 0.15
		sph.height = 0.3
		bulb.mesh = sph
		var bm := StandardMaterial3D.new()
		bm.emission_enabled = true
		bm.emission = light.light_color
		bm.emission_energy_multiplier = 4.0
		bulb.material_override = bm
		bulb.position = light.position + Vector3(0, 0.1, 0)
		add_child(bulb)

## deterministic trees: same RNG and rejection rules as level.lua, so positions match mesta
func _add_trees(t: Dictionary) -> void:
	var rng := LovrRandom.new(t.seed)
	var scene: PackedScene = load(t.model)
	var placed := 0
	var tries := 0
	var trunk_shape := CylinderShape3D.new()
	while placed < t.count and tries < t.count * 20:
		tries += 1
		var x: float = (rng.random() * 2 - 1) * t.radius
		var z: float = (rng.random() * 2 - 1) * t.radius
		var yaw := rng.random() * PI * 2
		var s: float = t.scale * (0.7 + rng.random() * 0.6)
		var in_water := false
		if water:
			in_water = pow(x - water.cx, 2) + pow(z - water.cz, 2) < pow(water.radius + 3, 2)
		if x * x + z * z > t.clear * t.clear and not in_water:
			var y = ground_at(x, z)
			if y != null:
				placed += 1
				var tree: Node3D = scene.instantiate()
				tree.transform = Transform3D(Basis(Vector3.UP, yaw).scaled(Vector3.ONE * s), Vector3(x, y, z))
				add_child(tree)
				var cs := CollisionShape3D.new()
				var shape := CylinderShape3D.new()
				shape.radius = 0.35 * s
				shape.height = 4 * s
				cs.shape = shape
				cs.position = Vector3(x, y + 2 * s, z)
				_body.add_child(cs)

## static models: scaled to their height, standing on the lowest ground under the footprint, exact collision
func _add_model(m: Dictionary) -> void:
	var inst: Node3D = (load(m.model) as PackedScene).instantiate()
	# all triangles in model space (like ModelData:getTriangles)
	var tris := PackedVector3Array()
	for mi in _meshes(inst):
		var xf := _local_xf(mi, inst)
		for v in mi.mesh.get_faces():
			tris.append(xf * v)
	var aabb := AABB(tris[0], Vector3.ZERO)
	for v in tris: aabb = aabb.expand(v)
	var miny := aabb.position.y
	var h := aabb.size.y
	var s: float = (m.height if m.has("height") else h) / h
	var cx := aabb.get_center().x
	var cz := aabb.get_center().z
	var yaw: float = m.get("yaw", 0.0)
	var cs := cos(yaw)
	var sn := sin(yaw)
	var gy = ground_at(m.x, m.z)
	var y: float = gy if gy != null else 0.0
	var hx := aabb.size.x / 2 * s
	var hz := aabb.size.z / 2 * s
	for c in [[-hx, -hz], [hx, -hz], [-hx, hz], [hx, hz]]:
		var g = ground_at(m.x + c[0] * cs + c[1] * sn, m.z - c[0] * sn + c[1] * cs)
		if g != null and g < y: y = g
	y = y - m.get("sink", 0.3) + m.get("y", 0.0)
	# model -> world: translate(-cx, -miny, -cz), scale s, rotate yaw, translate(x, y, z)
	var xf := Transform3D(Basis(Vector3.UP, yaw).scaled(Vector3.ONE * s), Vector3(m.x, y, m.z)) \
		* Transform3D(Basis.IDENTITY, Vector3(-cx, -miny, -cz))
	inst.transform = xf
	add_child(inst)
	for i in tris.size():
		tris[i] = xf * tris[i]
	_add_faces(tris)
