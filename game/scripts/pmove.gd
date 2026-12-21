## Port of mesta's shared/pmove.lua (Quake/Source style movement) onto Godot's physics queries.
## Pure function of (state, cmd, dt, space) like the original, so it can also drive prediction later.
##
## state: Dictionary {pos: Vector3 (feet), vel: Vector3, onground, jumpheld, ducked, noclip, gn: Vector3}
## cmd:   Dictionary {buttons: int, yaw, pitch, forward (-1..1), side (-1..1)}
class_name PMove
extends RefCounted

const RADIUS := 0.3
const HEIGHT := 1.8
const EYE := 1.62
const DUCK_HEIGHT := 1.15
const DUCK_EYE := 0.98
const DUCK_SPEED := 0.4
const STEP := 0.4
const SKIN := 0.005
const MASK := 1 | 2 # world | props

# proto.IN_*
const IN_ATTACK := 1
const IN_ATTACK2 := 2
const IN_JUMP := 4
const IN_DUCK := 8
const IN_SPEED := 16
const IN_USE := 32
const IN_RELOAD := 64

const SWIM := {"buoy": 1.3, "drag": 2.0, "up": 3.0, "down": 2.2, "speed": 0.5}

static var params := {
	"gravity": 16.0, "speed": 4.5, "runspeed": 7.5, "accel": 10.0, "airaccel": 12.0,
	"airspeedcap": 0.8, "friction": 5.0, "stopspeed": 2.5, "jumpspeed": 5.6, "maxspeed": 30.0,
}
static var water: Dictionary = {} # {cx, cz, radius, level}; empty = no water

static var _shape := CapsuleShape3D.new()
static var _duck_shape := CapsuleShape3D.new()
static var _q := PhysicsShapeQueryParameters3D.new()

static func _static_init() -> void:
	_shape.radius = RADIUS
	_shape.height = HEIGHT
	_duck_shape.radius = RADIUS
	_duck_shape.height = DUCK_HEIGHT
	_q.collision_mask = MASK
	_q.margin = 0.0

static func height(s: Dictionary) -> float: return DUCK_HEIGHT if s.ducked else HEIGHT
static func eye(s: Dictionary) -> float: return DUCK_EYE if s.ducked else EYE

static func _query(pos: Vector3, ducked: bool, motion := Vector3.ZERO) -> PhysicsShapeQueryParameters3D:
	_q.shape = _duck_shape if ducked else _shape
	_q.transform = Transform3D(Basis.IDENTITY, pos + Vector3(0, (DUCK_HEIGHT if ducked else HEIGHT) / 2.0, 0))
	_q.motion = motion
	return _q

## cast the capsule from feet pos by d. Returns {frac, n (normal opposing the motion), collider}
static func cast(space: PhysicsDirectSpaceState3D, pos: Vector3, d: Vector3, ducked: bool) -> Dictionary:
	var q := _query(pos, ducked, d)
	var r := space.cast_motion(q)
	if r.is_empty() or r[1] >= 1.0:
		return {"frac": 1.0}
	var safe: float = r[0]
	var unsafe: float = r[1]
	# contact normal at the first touching position
	q.transform.origin += d * unsafe
	q.motion = Vector3.ZERO
	var info := space.get_rest_info(q)
	var n: Vector3 = info.get("normal", -d.normalized())
	if n.dot(d) > 0: n = -n # mesh triangle normals can face either way
	return {"frac": safe, "n": n, "collider": info.get("collider_id", 0)}

## push the capsule out of anything it overlaps
static func unstick(space: PhysicsDirectSpaceState3D, s: Dictionary) -> void:
	for _i in 4:
		var q := _query(s.pos, s.ducked)
		var pairs := space.collide_shape(q, 8)
		if pairs.is_empty(): return
		var push := Vector3.ZERO
		for i in range(0, pairs.size(), 2):
			var depth: Vector3 = pairs[i + 1] - pairs[i] # body contact -> our shape contact
			if depth.length() > push.length(): push = depth
		if push.length() <= 1e-4: return
		s.pos -= push.normalized() * (push.length() + SKIN)

static func blocked(space: PhysicsDirectSpaceState3D, pos: Vector3, ducked: bool) -> bool:
	var q := _query(pos, ducked)
	q.margin = -1e-3
	var hit := not space.intersect_shape(q, 1).is_empty()
	q.margin = 0.0
	return hit

static func duck(space: PhysicsDirectSpaceState3D, s: Dictionary, want: bool) -> void:
	var diff := HEIGHT - DUCK_HEIGHT
	if want and not s.ducked:
		s.ducked = true
		if not s.onground: s.pos.y += diff
	elif not want and s.ducked:
		if not s.onground and not blocked(space, s.pos - Vector3(0, diff, 0), false):
			s.ducked = false
			s.pos.y -= diff
		elif not blocked(space, s.pos, false):
			s.ducked = false

static func _clip(v: Vector3, n: Vector3, overbounce: float) -> Vector3:
	return v - n * (v.dot(n) * overbounce)

## collide-and-slide (Quake PM_SlideMove)
static func slide_move(space: PhysicsDirectSpaceState3D, s: Dictionary, dt: float) -> void:
	var time_left := dt
	var planes: Array[Vector3] = []
	var ov: Vector3 = s.vel
	for _bump in 4:
		var d: Vector3 = s.vel * time_left
		var length := d.length()
		if length < 1e-7: break
		var c := cast(space, s.pos, d, s.ducked)
		var frac: float = c.frac
		# a cast starting in contact with a surface we move along must not block
		if frac < 1 and (c.n as Vector3).dot(d) / length > -0.02: frac = 1.0
		if frac >= 1:
			s.pos += d
			break
		var n: Vector3 = c.n
		var move: float = max(0.0, frac * length - SKIN) / length
		s.pos += d * move
		time_left *= (1 - frac)
		var same := false
		for p in planes:
			if n.dot(p) > 0.99:
				same = true
				break
		if same:
			s.vel += n * 0.05
			ov = s.vel
			continue
		planes.append(n)
		var v := _clip(ov, n, 1.001)
		for i in planes.size() - 1:
			var p := planes[i]
			if v.dot(p) < 0:
				var cr := n.cross(p)
				if cr.length() < 1e-6:
					v = Vector3.ZERO
					break
				cr = cr.normalized()
				v = cr * ov.dot(cr)
				break
		s.vel = v
		ov = v
		if v.length_squared() < 1e-8: break

## Quake step-slide: plain move vs step up + move + step down, keep the farther
static func step_slide_move(space: PhysicsDirectSpaceState3D, s: Dictionary, dt: float) -> void:
	var start_pos: Vector3 = s.pos
	var start_vel: Vector3 = s.vel
	slide_move(space, s, dt)
	var down_dist := Vector2(s.pos.x - start_pos.x, s.pos.z - start_pos.z).length_squared()
	var down_pos: Vector3 = s.pos
	var down_vel: Vector3 = s.vel
	if not s.onground: return
	var up := cast(space, start_pos, Vector3(0, STEP, 0), s.ducked)
	var step_up: float = max(0.0, up.frac * STEP - SKIN)
	if step_up < 0.02: return
	var t := {"pos": start_pos + Vector3(0, step_up, 0), "vel": start_vel, "ducked": s.ducked}
	slide_move(space, t, dt)
	var dn := cast(space, t.pos, Vector3(0, -(step_up + STEP), 0), s.ducked)
	if dn.frac < 1:
		if dn.n.y < 0.7: return
		t.pos.y -= max(0.0, dn.frac * (step_up + STEP) - SKIN)
	else:
		t.pos.y -= step_up + STEP
	var up_dist := Vector2(t.pos.x - start_pos.x, t.pos.z - start_pos.z).length_squared()
	if up_dist > down_dist + 1e-6:
		s.pos = t.pos
		s.vel = Vector3(t.vel.x, s.vel.y, t.vel.z)
	else:
		s.pos = down_pos
		s.vel = down_vel

static func categorize(space: PhysicsDirectSpaceState3D, s: Dictionary) -> void:
	s.edge = Vector3.ZERO
	if s.vel.y > 2.5:
		s.onground = false
		return
	var c := cast(space, s.pos, Vector3(0, -0.06, 0), s.ducked)
	var min_ny := 0.7
	if c.frac < 1 and c.n.y < min_ny and c.n.y > 0.02:
		var h := Vector3(c.n.x, 0, c.n.z)
		if h.length() > 1e-4: s.edge = h.normalized()
	if c.frac < 1 and c.n.y >= min_ny:
		s.onground = true
		s.gn = c.n
		s.pos.y -= max(0.0, c.frac * 0.06 - SKIN)
	else:
		s.onground = false

static func _accelerate(s: Dictionary, wish: Vector3, wishspeed: float, accel: float, dt: float) -> void:
	var add: float = wishspeed - (s.vel.x * wish.x + s.vel.z * wish.z)
	if add <= 0: return
	var amount: float = min(accel * dt * wishspeed, add)
	s.vel.x += amount * wish.x
	s.vel.z += amount * wish.z

static func _air_accelerate(s: Dictionary, wish: Vector3, wishspeed: float, accel: float, dt: float, cap: float) -> void:
	var add: float = min(wishspeed, cap) - (s.vel.x * wish.x + s.vel.z * wish.z)
	if add <= 0: return
	var amount: float = min(accel * wishspeed * dt, add)
	s.vel.x += amount * wish.x
	s.vel.z += amount * wish.z

static func _friction(s: Dictionary, dt: float, p: Dictionary) -> void:
	var speed := Vector2(s.vel.x, s.vel.z).length()
	if speed < 0.01:
		s.vel.x = 0.0
		s.vel.z = 0.0
		return
	var control: float = max(speed, p.stopspeed)
	var k: float = max(0.0, speed - control * p.friction * dt) / speed
	s.vel.x *= k
	s.vel.z *= k

## yaw 0 looks down -Z, positive yaw turns left (same as Godot's rotation.y)
static func forward(yaw: float) -> Vector3: return Vector3(-sin(yaw), 0, -cos(yaw))
static func right(yaw: float) -> Vector3: return Vector3(cos(yaw), 0, -sin(yaw))

static func new_state(pos: Vector3) -> Dictionary:
	return {"pos": pos, "vel": Vector3.ZERO, "onground": false, "jumpheld": false, "ducked": false,
		"noclip": false, "gn": Vector3.UP, "edge": Vector3.ZERO}

static func move(space: PhysicsDirectSpaceState3D, s: Dictionary, cmd: Dictionary, dt: float, p: Dictionary = params) -> void:
	var buttons: int = cmd.buttons
	if s.noclip:
		var cp := cos(cmd.pitch)
		var sp := sin(cmd.pitch)
		var speed: float = p.runspeed * 3 if buttons & IN_SPEED else p.runspeed
		var f := forward(cmd.yaw)
		var r := right(cmd.yaw)
		s.vel = (f * cp * cmd.forward + r * cmd.side) * speed
		s.vel.y = sp * cmd.forward * speed
		if buttons & IN_JUMP: s.vel.y += speed
		s.pos += s.vel * dt
		s.onground = false
		s.ducked = false
		return

	duck(space, s, buttons & IN_DUCK != 0)
	unstick(space, s)
	categorize(space, s)
	var sub := 0.0
	if not water.is_empty():
		var dx: float = s.pos.x - water.cx
		var dz: float = s.pos.z - water.cz
		if dx * dx + dz * dz < water.radius * water.radius:
			var h := height(s)
			if s.pos.y + h <= water.level: sub = 1.0
			elif s.pos.y < water.level: sub = (water.level - s.pos.y) / h

	var wish: Vector3 = forward(cmd.yaw) * cmd.forward + right(cmd.yaw) * cmd.side
	var wl := wish.length()
	var running := buttons & IN_SPEED != 0
	var wishspeed: float = (p.runspeed if running else p.speed) * min(wl, 1.0)
	if s.ducked: wishspeed *= DUCK_SPEED
	if sub > 0: wishspeed *= (1 - SWIM.speed * sub)
	if wl > 1e-6: wish /= wl
	var jump := buttons & IN_JUMP != 0
	var duck_held := buttons & IN_DUCK != 0

	if s.onground:
		if jump and not s.jumpheld:
			s.onground = false
			s.vel.y = p.jumpspeed
			s.jumpheld = true
		else:
			_friction(s, dt, p)
	if not jump: s.jumpheld = false

	if s.onground:
		_accelerate(s, wish, wishspeed, p.accel, dt)
		var gn: Vector3 = s.gn
		s.vel.y = -(s.vel.x * gn.x + s.vel.z * gn.z) / gn.y # follow the ground plane
		step_slide_move(space, s, dt)
		if s.vel.y <= 0.5: # stick to the ground walking down
			var c := cast(space, s.pos, Vector3(0, -STEP, 0), s.ducked)
			if c.frac < 1 and c.n.y >= 0.7:
				s.pos.y -= max(0.0, c.frac * STEP - SKIN)
		s.vel.y = 0.0
	else:
		if s.edge != Vector3.ZERO and s.vel.y <= 0:
			var out: float = s.vel.x * s.edge.x + s.vel.z * s.edge.z
			if out < 1.5: s.vel += s.edge * (1.5 - out)
		_air_accelerate(s, wish, wishspeed, p.airaccel, dt, p.airspeedcap)
		var ay: float = -p.gravity
		if sub > 0:
			ay = p.gravity * (SWIM.buoy * sub - 1)
			if jump: s.vel.y = SWIM.up
			elif duck_held: s.vel.y = -SWIM.down
		s.vel.y += ay * dt * 0.5
		if sub > 0:
			s.vel.y /= (1 + SWIM.drag * dt)
			var kh: float = 1.0 / (1 + SWIM.drag * 0.5 * dt)
			s.vel.x *= kh
			s.vel.z *= kh
		slide_move(space, s, dt)
		s.vel.y += ay * dt * 0.5
		if sub > 0: s.vel.y /= (1 + SWIM.drag * dt)

	if s.vel.length() > p.maxspeed:
		s.vel = s.vel.normalized() * p.maxspeed
	categorize(space, s)
