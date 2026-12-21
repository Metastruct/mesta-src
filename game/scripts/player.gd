## Local first-person player: builds usercmds from input (like mesta's client/input.lua) and runs PMove at the
## physics tick (66 Hz, sv_tickrate). The camera follows the interpolated body every rendered frame.
class_name Player
extends Node3D

@export var mouse_sensitivity := 0.0022

var state: Dictionary
var yaw := 0.0
var pitch := 0.0
var cmd := {"buttons": 0, "yaw": 0.0, "pitch": 0.0, "forward": 0.0, "side": 0.0}
var camera: Camera3D
var _eye := PMove.EYE
var vr: VRRig # set when OpenXR is running

func spawn(at: Vector3, face_yaw := 0.0) -> void:
	state = PMove.new_state(at)
	yaw = face_yaw
	global_position = at
	reset_physics_interpolation()

func _ready() -> void:
	camera = Camera3D.new()
	camera.top_level = true
	camera.fov = 90.0
	camera.near = 0.05
	camera.far = 2000.0
	camera.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	add_child(camera)
	if state.is_empty(): spawn(global_position)

func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		yaw -= e.relative.x * mouse_sensitivity
		pitch = clamp(pitch - e.relative.y * mouse_sensitivity, -1.55, 1.55)
	elif e is InputEventMouseButton and e.pressed:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	elif e.is_action_pressed("ui_cancel"):
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif e.is_action_pressed("noclip"):
		state.noclip = not state.noclip

func build_cmd() -> Dictionary:
	var b := 0
	if Input.is_action_pressed("jump"): b |= PMove.IN_JUMP
	if Input.is_action_pressed("duck"): b |= PMove.IN_DUCK
	if Input.is_action_pressed("run"): b |= PMove.IN_SPEED
	cmd.buttons = b
	cmd.yaw = yaw
	cmd.pitch = pitch
	cmd.forward = Input.get_axis("move_back", "move_forward")
	cmd.side = Input.get_axis("move_left", "move_right")
	if vr: vr.fill_cmd(cmd)
	return cmd

signal ticked(cmd: Dictionary) # once per physics tick, after moving (the net client sends it as a usercmd)

func _physics_process(dt: float) -> void:
	PMove.move(get_world_3d().direct_space_state, state, build_cmd(), dt)
	ticked.emit(cmd)
	global_position = state.pos

func _process(dt: float) -> void:
	# eye height eases when crouching, like mesta's view
	_eye = lerp(_eye, PMove.eye(state), 1.0 - exp(-dt * 15.0))
	var p := get_global_transform_interpolated().origin
	camera.global_transform = Transform3D(Basis.from_euler(Vector3(pitch, yaw, 0), EULER_ORDER_YXZ), p + Vector3(0, _eye, 0))

func speed() -> float: return Vector2(state.vel.x, state.vel.z).length()
