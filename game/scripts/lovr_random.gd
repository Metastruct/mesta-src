## Bit-exact port of LÖVR's RandomGenerator (xorshift64* seeded through Thomas Wang's 64-bit hash),
## so deterministic placement (trees, prop spawns) matches what mesta's server and clients compute.
class_name LovrRandom
extends RefCounted

var state: int

static func _lsr(x: int, n: int) -> int:
	# logical shift right on a 64-bit two's complement int (GDScript >> is arithmetic)
	return (x >> n) & ((1 << (64 - n)) - 1)

static func _wang(key: int) -> int:
	key = (~key) + (key << 21)
	key = key ^ _lsr(key, 24)
	key = (key + (key << 3)) + (key << 8)
	key = key ^ _lsr(key, 14)
	key = (key + (key << 2)) + (key << 4)
	key = key ^ _lsr(key, 28)
	key = key + (key << 31)
	return key

func _init(seed: int = 0) -> void:
	var s := seed
	while true:
		s = _wang(s)
		if s != 0: break
	state = s

## uniform [0, 1), same sequence as lovr RandomGenerator:random()
func random() -> float:
	state ^= _lsr(state, 12)
	state ^= state << 25
	state ^= _lsr(state, 27)
	var r: int = state * 2685821657736338717
	return float(_lsr(r, 12)) / 4503599627370496.0 # 2^52
