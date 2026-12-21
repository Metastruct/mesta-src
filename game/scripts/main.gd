## Entry scene: loads the level, spawns the local player, shows a small HUD.
## Command line (after --): map=<name> shot=<png> quit_after=<s> walk=<s> (scripted walk for tests)
extends Node3D

var level: Level
var player: Player
var lua_host: LuaHost
var hud: Label
var opts := {}
var t := 0.0
var _shot_done := false

func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.split("=", true, 1)
		opts[kv[0]] = kv[1] if kv.size() > 1 else "1"
	level = Level.new()
	level.name = "Level"
	add_child(level)
	hud = Label.new()
	hud.position = Vector2(8, 8)
	hud.add_theme_color_override("font_shadow_color", Color.BLACK)
	var layer := CanvasLayer.new()
	layer.add_child(hud)
	add_child(layer)
	await level.load_level(opts.get("map", "dunes"))
	PMove.water = level.water
	player = Player.new()
	player.name = "Player"
	add_child(player)
	var sp: Vector3 = level.spawns[0]
	player.spawn(sp, float(opts.get("yaw", "0")))
	player.pitch = float(opts.get("pitch", "0"))
	if opts.has("pos"): # pos=x,y,z: fly camera there (noclip), for screenshots
		var c: PackedFloat64Array = opts.pos.split_floats(",")
		player.spawn(Vector3(c[0], c[1], c[2]), player.yaw)
		player.state.noclip = true
	lua_host = LuaHost.new()
	lua_host.name = "LuaHost"
	add_child(lua_host)
	lua_host.start(self)
	if opts.has("luabench"): print("[lua bench] ", lua_host.bench())
	print("level %s loaded, spawn %s, %d spawns" % [level.level_name, sp, level.spawns.size()])

func _physics_process(_dt: float) -> void:
	# scripted input for automated tests: walk forward (running) for N seconds, jump at 1 s
	if player and opts.has("walk"):
		var w := float(opts.walk)
		Input.action_press("move_forward") if t < w else Input.action_release("move_forward")
		Input.action_press("run") if t < w else Input.action_release("run")
		Input.action_press("jump") if t > 1.0 and t < 1.1 else Input.action_release("jump")

func _process(dt: float) -> void:
	t += dt
	if player:
		var s := player.state
		hud.text = "mesta/godot  fps %d  pos (%.1f, %.1f, %.1f)  speed %.2f  %s%s%s\nWASD move, Space jump, Shift run, Ctrl crouch, V noclip, click = mouse look, Esc = release%s" % [
			Engine.get_frames_per_second(), s.pos.x, s.pos.y, s.pos.z, player.speed(),
			"ground" if s.onground else "air", " ducked" if s.ducked else "", " noclip" if s.noclip else "", ("\n" + "\n".join(lua_host.chat_lines.slice(-5))) if lua_host else ""]
		if int(t * 2) != int((t - dt) * 2) and opts.has("walk"):
			print("t=%.1f pos=%s speed=%.2f onground=%s" % [t, s.pos, player.speed(), s.onground])
	if opts.has("shot") and not _shot_done and t >= float(opts.get("shot_at", "4")):
		_shot_done = true
		get_viewport().get_texture().get_image().save_png(opts.shot)
		print("screenshot: ", opts.shot)
	if opts.has("quit_after") and t >= float(opts.quit_after):
		get_tree().quit()
