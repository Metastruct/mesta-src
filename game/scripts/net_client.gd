## mesta protocol client (shared/proto.lua v11) over Godot's ENetConnection: plain ENet like lua-enet, 3 channels,
## little-endian messages (lib/buf.lua). Does the handshake (C_HELLO -> S_WELCOME ...), reads snapshots, sends
## usercmds from the local player and shows other players as capsules with name tags.
class_name NetClient
extends Node

const VERSION := 11
const DEFAULT_PORT := 27016
const CH_RELIABLE := 0
const CH_STATE := 1
const CH_VOICE := 2
const CHANNELS := 3
# client -> server
const C_HELLO := 1
const C_CMD := 2
const C_CHAT := 3
# server -> client
const S_WELCOME := 101
const S_SNAPSHOT := 102
const S_PLAYERINFO := 103
const S_PLAYERLEAVE := 104
const S_CHAT := 105
const S_CONVAR := 108
const S_PRINT := 109
const S_NETSTRINGS := 111
const S_WEAPONLIST := 112
const S_ADDONMANIFEST := 113
const PF_DEAD := 2
const PF_VR := 16

const MOVEVARS := {"sv_gravity": "gravity", "sv_speed": "speed", "sv_runspeed": "runspeed", "sv_accelerate": "accel",
	"sv_airaccelerate": "airaccel", "sv_friction": "friction", "sv_jumpspeed": "jumpspeed"}

signal status_changed(text: String)
signal chat(name: String, text: String)

var host: ENetConnection
var peer: ENetPacketPeer
var state := "disconnected"
var my_id := -1
var tickrate := 66
var hostname := ""
var server_level := ""
var latest_tick := 0
var players := {} # id -> {name, model, pos, target, yaw, node}
var convars := {}
var cmd_seq := 0
var cmds := {} # seq % 256 -> packed cmd bytes
var main: Node
var stats := {"snapshots": 0, "bytes_in": 0}

func connect_to(address: String, player_name := "godot", model := "eggboy") -> void:
	var port := DEFAULT_PORT
	if ":" in address:
		port = int(address.get_slice(":", 1))
		address = address.get_slice(":", 0)
	host = ENetConnection.new()
	var err := host.create_host(1, CHANNELS)
	if err != OK:
		_status("create_host failed: %s" % error_string(err))
		return
	peer = host.connect_to_host(address, port, CHANNELS, 0)
	if peer == null:
		_status("connect failed")
		return
	set_meta("hello", [player_name, model])
	state = "connecting"
	_status("connecting to %s:%d" % [address, port])

func _status(s: String) -> void:
	print("[net] ", s)
	status_changed.emit(s)

func _process(_dt: float) -> void:
	if host == null: return
	while true:
		var ev := host.service(0)
		var type: int = ev[0]
		if type == ENetConnection.EVENT_NONE: break
		match type:
			ENetConnection.EVENT_CONNECT:
				var h: Array = get_meta("hello")
				var w := _writer()
				w.put_u8(C_HELLO)
				w.put_u16(VERSION)
				_put_str(w, h[0])
				_put_str(w, h[1])
				_send(w, CH_RELIABLE, ENetPacketPeer.FLAG_RELIABLE)
				_status("connected, sent hello")
			ENetConnection.EVENT_DISCONNECT:
				_status("disconnected")
				state = "disconnected"
				host = null
				return
			ENetConnection.EVENT_RECEIVE:
				var data: PackedByteArray = (ev[1] as ENetPacketPeer).get_packet()
				stats.bytes_in += data.size()
				_on_packet(data)
			ENetConnection.EVENT_ERROR:
				_status("enet error")
				return
	_update_capsules()

func disconnect_now() -> void:
	if peer: peer.peer_disconnect_now(0)
	if host: host.flush()
	host = null

# ---------------------------------------------------------------- encoding (lib/buf.lua: little endian)
static func _writer() -> StreamPeerBuffer:
	var w := StreamPeerBuffer.new()
	w.big_endian = false
	return w

static func _put_str(w: StreamPeerBuffer, s: String) -> void:
	var b := s.to_utf8_buffer()
	w.put_u16(b.size())
	w.put_data(b)

static func _get_str(r: StreamPeerBuffer) -> String:
	var n := r.get_u16()
	var res := r.get_data(n)
	return (res[1] as PackedByteArray).get_string_from_utf8()

static func _fx16(r: StreamPeerBuffer, scale: float) -> float: return r.get_16() / scale
static func _angle(r: StreamPeerBuffer) -> float: return r.get_u16() / 65536.0 * TAU

func _send(w: StreamPeerBuffer, channel: int, flags: int) -> void:
	peer.send(channel, w.data_array, flags)

# ---------------------------------------------------------------- receiving
func _on_packet(data: PackedByteArray) -> void:
	var r := _writer()
	r.data_array = data
	var t := r.get_u8()
	match t:
		S_WELCOME:
			my_id = r.get_u16()
			tickrate = r.get_u16()
			latest_tick = r.get_u32()
			server_level = _get_str(r)
			hostname = _get_str(r)
			state = "connected"
			_status('connected to "%s" (map %s, tickrate %d, you are #%d)' % [hostname, server_level, tickrate, my_id])
		S_CONVAR:
			var n := _get_str(r)
			convars[n] = _get_str(r)
			# shared/vars.lua movevars: the server's movement tunables win (prediction must match)
			if MOVEVARS.has(n) and convars[n].is_valid_float():
				PMove.params[MOVEVARS[n]] = float(convars[n])
		S_PLAYERINFO:
			var id := r.get_u16()
			var p := _player(id)
			p.name = _get_str(r)
			p.model = _get_str(r)
			_status("player #%d %s (%s)" % [id, p.name, p.model])
		S_PLAYERLEAVE:
			var id := r.get_u16()
			if players.has(id):
				if players[id].node: players[id].node.queue_free()
				players.erase(id)
		S_CHAT:
			var id := r.get_u16()
			var text := _get_str(r)
			var who: String = "Server" if id == 0 else (players[id].name if players.has(id) else "#%d" % id)
			chat.emit(who, text)
		S_PRINT:
			chat.emit("Server", _get_str(r))
		S_SNAPSHOT:
			_on_snapshot(r)
		_:
			pass # S_NETSTRINGS, S_WEAPONLIST, S_ADDONMANIFEST, S_NET, S_EVENT, S_VOICE: not handled yet

func _player(id: int) -> Dictionary:
	if not players.has(id):
		players[id] = {"name": "?", "model": "", "pos": Vector3.ZERO, "target": Vector3.ZERO, "yaw": 0.0, "node": null, "dead": false}
	return players[id]

var own_state := {}
var last_server_pos := Vector3.ZERO

func _on_snapshot(r: StreamPeerBuffer) -> void:
	var tick := r.get_u32()
	var _ack := r.get_u32()
	if tick <= latest_tick and latest_tick - tick < 1000: return
	latest_tick = tick
	stats.snapshots += 1
	r.get_float() # server tickrate
	r.get_float() # server frame ms
	var own := {"pos": Vector3(r.get_float(), r.get_float(), r.get_float()),
		"vel": Vector3(r.get_float(), r.get_float(), r.get_float())}
	var flags := r.get_u8()
	own.onground = flags & 1 != 0
	own.dead = flags & 4 != 0
	own.noclip = flags & 8 != 0
	own.ducked = flags & 16 != 0
	own_state = own
	last_server_pos = own.pos
	r.get_u8() # health
	r.get_u8(); r.get_u16(); r.get_u8() # clip, reserve, reloading
	var held := r.get_u16()
	if held != 0:
		r.get_u8(); r.get_float()
		for i in 10: r.get_16()
	var count := r.get_u8()
	for _i in count:
		var id := r.get_u16()
		var pos := Vector3(r.get_float(), r.get_float(), r.get_float())
		for i in 3: r.get_16() # velocity
		var yaw := _angle(r)
		_fx16(r, 10000) # pitch
		var pflags := r.get_u8()
		r.get_u8(); r.get_u8() # weapon, health
		r.get_u16(); r.get_u16(); r.get_u16() # kills, deaths, ping
		r.get_u16(); r.get_u8() # held prop, mode
		if pflags & PF_VR:
			for i in 21: r.get_16()
			for i in 10: r.get_u8()
		var p := _player(id)
		if p.node == null: p.pos = pos
		p.target = pos
		p.yaw = yaw
		p.dead = pflags & PF_DEAD != 0
	# props follow (u16 count, ...): not drawn yet

# ---------------------------------------------------------------- sending usercmds (proto.writeCmd)
func send_cmd(c: Dictionary) -> void:
	if state != "connected": return
	cmd_seq += 1
	var w := _writer()
	w.put_u32(cmd_seq)
	w.put_u16(c.buttons)
	w.put_float(fposmod(c.yaw, TAU))
	w.put_float(c.pitch)
	w.put_8(int(floor(c.forward * 127 + 0.5)))
	w.put_8(int(floor(c.side * 127 + 0.5)))
	w.put_u8(1) # weapon
	w.put_float(latest_tick) # viewTick
	w.put_16(0); w.put_16(0); w.put_8(0) # mouse x/y, wheel
	w.put_u8(0) # no VR fields, no pose
	cmds[cmd_seq % 256] = w.data_array
	# like the mesta client: the last 3 cmds in every packet, to cover packet loss
	var out := _writer()
	out.put_u8(C_CMD)
	var n: int = min(3, cmd_seq)
	out.put_u8(n)
	for s in range(cmd_seq - n + 1, cmd_seq + 1):
		out.put_data(cmds[s % 256])
	_send(out, CH_STATE, 0)

func send_chat(text: String) -> void:
	if state != "connected": return
	var w := _writer()
	w.put_u8(C_CHAT)
	_put_str(w, text)
	_send(w, CH_RELIABLE, ENetPacketPeer.FLAG_RELIABLE)

# ---------------------------------------------------------------- drawing other players
func _update_capsules() -> void:
	var dt := get_process_delta_time()
	for id in players:
		if id == my_id: continue
		var p: Dictionary = players[id]
		if p.node == null:
			p.node = _make_capsule(p.name)
			main.add_child(p.node)
		p.pos = p.pos.lerp(p.target, 1.0 - exp(-dt * 15.0))
		p.node.position = p.pos
		p.node.rotation.y = p.yaw
		(p.node.get_node("Tag") as Label3D).text = p.name + (" (dead)" if p.dead else "")

static func _make_capsule(player_name: String) -> Node3D:
	var root := Node3D.new()
	var mi := MeshInstance3D.new()
	var cap := CapsuleMesh.new()
	cap.radius = PMove.RADIUS
	cap.height = PMove.HEIGHT
	mi.mesh = cap
	mi.position.y = PMove.HEIGHT / 2
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.9, 0.55, 0.2)
	mi.material_override = m
	root.add_child(mi)
	var nose := MeshInstance3D.new() # shows which way they face (-Z)
	var bm := BoxMesh.new()
	bm.size = Vector3(0.12, 0.12, 0.3)
	nose.mesh = bm
	nose.position = Vector3(0, PMove.EYE, -0.3)
	root.add_child(nose)
	var tag := Label3D.new()
	tag.name = "Tag"
	tag.text = player_name
	tag.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	tag.position.y = PMove.HEIGHT + 0.3
	tag.pixel_size = 0.004
	tag.no_depth_test = true
	root.add_child(tag)
	return root
