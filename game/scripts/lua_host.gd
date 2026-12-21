## Runs mesta-style Lua addons (res://lua_addons/<addon>/lua/autorun/{shared,client}/*.lua) in one LuaJIT state
## through lua-gdextension, with a small GMod/mesta API (lua/prelude.lua). Prototype for the mesta port.
class_name LuaHost
extends Node

var lua: LuaState
var tick: LuaFunction
var chat_lines: PackedStringArray = []
var main: Node

func start(main_node: Node) -> void:
	main = main_node
	lua = LuaState.new()
	# mesta trusts addons fully (FFI included); a sandboxed state would pass only e.g.
	# LUA_BASE | LUA_STRING | LUA_MATH | LUA_TABLE | GODOT_VARIANT
	lua.open_libraries()
	var host: LuaTable = lua.create_table({
		"print": func(s): print("[lua] ", s),
		"chat": func(s): _chat(s),
		"create_box": _create_box,
		"player_pos": func(): return main.player.state.pos if main.player else Vector3.ZERO,
		"pm_get": func(k): return PMove.params.get(k),
		"pm_set": func(k, v): PMove.params[k] = float(v),
	})
	var prelude = lua.load_string(FileAccess.get_file_as_string("res://lua/prelude.lua"), "@lua/prelude.lua")
	var r = prelude.invoke(host) if prelude is LuaFunction else prelude
	if r is LuaError:
		push_error("prelude: %s" % r)
		return
	tick = r
	for realm in ["shared", "client"]:
		for addon in DirAccess.get_directories_at("res://lua_addons"):
			var dir := "res://lua_addons/%s/lua/autorun/%s" % [addon, realm]
			if not DirAccess.dir_exists_absolute(dir): continue
			for f in DirAccess.get_files_at(dir):
				if f.ends_with(".lua"): _run_file(dir + "/" + f)

func _run_file(path: String) -> void:
	var res = lua.do_string(FileAccess.get_file_as_string(path), "@" + path.trim_prefix("res://"))
	if res is LuaError: push_error("lua: %s" % res)
	else: print("[lua] ran ", path)

func _chat(s: String) -> void:
	chat_lines.append(s)
	print("[chat] ", s)

func _create_box(pos: Vector3, size: float, color: Color) -> Node3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3.ONE * size
	mi.mesh = bm
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.emission_enabled = true
	m.emission = color
	m.emission_energy_multiplier = 1.5
	mi.material_override = m
	mi.position = pos
	main.add_child(mi)
	return mi

func _process(dt: float) -> void:
	if tick:
		var r = tick.invoke(dt)
		if r is LuaError: push_error("lua tick: %s" % r)

## call overhead numbers for the notes
func bench() -> String:
	var n := 100000
	var f: LuaFunction = lua.do_string("return function(a) return a + 1 end")
	var t0 := Time.get_ticks_usec()
	for i in n: f.invoke(i)
	var gd_to_lua := float(Time.get_ticks_usec() - t0) / n
	lua.globals["gdcb"] = func(a): return a + 1
	var g: LuaFunction = lua.do_string("return function(n) local s = 0 for i = 1, n do s = s + gdcb(i) end return s end")
	t0 = Time.get_ticks_usec()
	g.invoke(n)
	var lua_to_gd := float(Time.get_ticks_usec() - t0) / n
	var h: LuaFunction = lua.do_string("return function(n) local v = Vector3(0,0,0) for i = 1, n do v = v + Vector3(1,2,3) end return v end")
	t0 = Time.get_ticks_usec()
	h.invoke(n)
	var vec := float(Time.get_ticks_usec() - t0) / n
	return "GDScript->Lua call %.2f us, Lua->GDScript callable %.2f us, Lua Vector3 add %.2f us (n=%d)" % [gd_to_lua, lua_to_gd, vec, n]
