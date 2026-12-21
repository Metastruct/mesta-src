## OpenXR (SteamVR / Valve Index) start: when Godot's OpenXR interface came up (run with `--xr-mode on`),
## render the main viewport to the headset, put an XROrigin3D at the pmove player's feet and drive movement
## like mesta's client/vr.lua: left stick walks where you look, right stick snap-turns.
class_name VRRig
extends XROrigin3D

var xr: XRInterface
var player: Player
var head: XRCamera3D
var left: XRController3D
var right: XRController3D
var turn_ready := true
const SNAP := deg_to_rad(30.0)

static func try_start(p: Player) -> VRRig:
	var iface := XRServer.find_interface("OpenXR")
	if iface == null or not iface.is_initialized():
		print("[vr] OpenXR not initialized (start with --xr-mode on and a running OpenXR runtime): desktop mode")
		return null
	var rig := VRRig.new()
	rig.xr = iface
	rig.player = p
	return rig

func _ready() -> void:
	get_viewport().use_xr = true
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED) # the headset paces frames
	head = XRCamera3D.new()
	add_child(head)
	head.current = true
	left = _hand("left_hand")
	right = _hand("right_hand")
	print("[vr] OpenXR running: system %s, refresh %s Hz" % [xr.get_system_info(), (xr as OpenXRInterface).get_display_refresh_rate()])

func _hand(tracker: String) -> XRController3D:
	var c := XRController3D.new()
	c.tracker = tracker
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(0.05, 0.05, 0.15)
	mi.mesh = bm
	c.add_child(mi)
	add_child(c)
	return c

## called by the player instead of keyboard input when VR is on
func fill_cmd(cmd: Dictionary) -> void:
	var move: Vector2 = left.get_vector2("primary")
	var turn: Vector2 = right.get_vector2("primary")
	if abs(turn.x) > 0.7 and turn_ready:
		player.yaw -= sign(turn.x) * SNAP
		turn_ready = false
	elif abs(turn.x) < 0.3:
		turn_ready = true
	# walk where the head looks: cmd.yaw = origin yaw + head yaw within the room
	var head_yaw := head.transform.basis.get_euler(EULER_ORDER_YXZ).y
	cmd.yaw = player.yaw + head_yaw
	cmd.pitch = 0.0
	cmd.forward = move.y
	cmd.side = move.x
	var b := 0
	if right.is_button_pressed("ax_button"): b |= PMove.IN_JUMP
	if left.is_button_pressed("primary_click"): b |= PMove.IN_SPEED
	cmd.buttons = b

func _process(_dt: float) -> void:
	# origin at the interpolated feet, turned by the player's yaw (snap turns)
	global_transform = Transform3D(Basis(Vector3.UP, player.yaw), player.get_global_transform_interpolated().origin)
