extends Reference
# The FX section of a snapshot (sync/fx_host.gd, sync/fx_client.gd): the code-made visual nodes
# the host mirrors, their spawn data and the values of PROPS that changed. Kept apart from
# snapshot.gd, which preloads it, and preloading nothing itself, so that fx_rules.gd, fx_host.gd
# and fx_client.gd can preload it without a preload cycle through snapshot.gd or the battle files.
#
# An entry: [fx id, spawn or null, values]
#   spawn: [template idx, PARENT_* kind, parent value (container index, player index, net id or
#     fx id; 0 for main)]
#   values: Array of PROPS.size(), null where not sent. Host: wire values (quantize()); parse:
#     engine values.
#
# Wire, after the angles:
#   varint fx count; per fx: zigzag varint id delta to the previous one, u8 head (HEAD_SPAWN),
#   [varint template idx, u8 parent kind, varint parent value], varint mask (bit i: PROPS[i]
#   follows), the values in PROPS order:
#     POS: i16 x, i16 y (1/POS_SCALE px)   ANGLE, DEGREES: i16 over [-PI, PI]
#     SCALE: i16 x, i16 y (1/SCALE_STEPS)
#     COLOR: u32 r << 24 | g << 16 | b << 8 | a, r, g, b over [0, 255 / COLOR_STEPS], a over [0, 1]
#     BOOL: u8   INT: zigzag varint   UINT, TYPE: varint (TYPE: type idx + 1, 0: none)
#     TEXT: u8 length, UTF-8   FLOAT: f32   POINTS: u8 count, i16 x, i16 y each

enum Kind { POS, ANGLE, SCALE, COLOR, BOOL, INT, UINT, TYPE, TEXT, DEGREES, FLOAT, POINTS }
enum Parent { MAIN, CONTAINER, PLAYER, ENTITY, FX }

# What tweens and code animate on Kozmik's nodes and the game's own code-made ones. Everything
# else of a node is its template, taken once.
const PROPS := [
	["position", Kind.POS],
	["rotation", Kind.ANGLE],
	["scale", Kind.SCALE],
	["z_index", Kind.INT],
	["modulate", Kind.COLOR],
	["self_modulate", Kind.COLOR],
	["visible", Kind.BOOL],
	["texture", Kind.TYPE],
	["animation", Kind.TEXT],  # before frame: set_animation sets frame 0
	["frame", Kind.UINT],
	["flip_h", Kind.BOOL],
	["flip_v", Kind.BOOL],
	["rect_position", Kind.POS],
	["rect_size", Kind.POS],
	["rect_rotation", Kind.DEGREES],
	["rect_scale", Kind.SCALE],
	["color", Kind.COLOR],
	["default_color", Kind.COLOR],
	["text", Kind.TEXT],
	["emitting", Kind.BOOL],
	["amount", Kind.UINT],
	["width", Kind.FLOAT],
	["points", Kind.POINTS],
	["direction", Kind.SCALE],  # particles: Kozmik turns a charge's sparks per charge
]
# Values a client blends between two snapshots; the others are set as they come.
const BLENDED := [Kind.POS, Kind.ANGLE, Kind.SCALE, Kind.COLOR, Kind.DEGREES, Kind.FLOAT]
# main's members a code-made node can hang under (Parent.CONTAINER's value is the index).
const CONTAINERS := [
	"_entities_container",
	"_gpe_container",
	"_fire_puddles_container",
	"_materials_container",
	"_consumables_container",
	"_births_container",
	"_explosions",
	"_effects",
	"_floating_texts",
	"_player_projectiles",
	"_enemy_projectiles",
]
const HEAD_SPAWN := 1
const POS_SCALE := 2.0
const SCALE_STEPS := 1024.0  # +-32
const ANGLE_SCALE := 32767.0 / PI
const COLOR_STEPS := 127.0  # 1.0 stays exact
const MAX_FX := 256  # mirrored nodes at once (FxRules.MAX_LIVE); Kozmik caps its own at 85
const MAX_TEXT_BYTES := 255
const MAX_POINTS := 64
const MAX_UINT := 1 << 20
const MAX_Z := 4096  # VisualServer's CANVAS_ITEM_Z_MAX
const MAX_TEMPLATE := 1 << 16
const MAX_PARENT := 1 << 16


# A value as the wire carries it, so the host sees a change only where a client would.
static func quantize(kind: int, value):
	match kind:
		Kind.POS:
			return Vector2(_q(value.x, POS_SCALE), _q(value.y, POS_SCALE))
		Kind.ANGLE:
			return _angle(value)
		Kind.DEGREES:
			return _angle(deg2rad(value))
		Kind.SCALE:
			return Vector2(_q(value.x, SCALE_STEPS), _q(value.y, SCALE_STEPS))
		Kind.COLOR:
			var c: Color = value
			return (
				(_u8(c.r * COLOR_STEPS) << 24) | (_u8(c.g * COLOR_STEPS) << 16)
				| (_u8(c.b * COLOR_STEPS) << 8) | _u8(c.a * 255.0)
			)
		Kind.BOOL:
			return 1 if value else 0
		Kind.INT:
			return int(clamp(value, -MAX_Z, MAX_Z))
		Kind.UINT, Kind.TYPE:
			return int(clamp(value, 0, MAX_UINT))
		Kind.TEXT:
			var bytes: PoolByteArray = str(value).to_utf8()
			if bytes.size() <= MAX_TEXT_BYTES:
				return bytes
			var end := MAX_TEXT_BYTES
			while end > 0 and bytes[end] & 0xC0 == 0x80:  # not inside a character
				end -= 1
			return bytes.subarray(0, end - 1) if end > 0 else PoolByteArray()
		Kind.FLOAT:
			var f := float(value)
			return f if not (is_nan(f) or is_inf(f)) else 0.0
		Kind.POINTS:
			var points := PoolIntArray()
			var source: PoolVector2Array = value
			for i in min(source.size(), MAX_POINTS):
				points.append(_q(source[i].x, POS_SCALE))
				points.append(_q(source[i].y, POS_SCALE))
			return points
	return null


static func write(buf: StreamPeerBuffer, entries: Array) -> void:
	_put_varint(buf, entries.size())
	var previous := 0
	for entry in entries:
		var id: int = entry[0]
		_put_varint(buf, _zigzag(id - previous))
		previous = id
		var spawn = entry[1]
		buf.put_u8(HEAD_SPAWN if spawn != null else 0)
		if spawn != null:
			_put_varint(buf, spawn[0])
			buf.put_u8(spawn[1])
			_put_varint(buf, spawn[2])
		var values: Array = entry[2]
		var mask := 0
		for i in PROPS.size():
			if values[i] != null:
				mask |= 1 << i
		_put_varint(buf, mask)
		for i in PROPS.size():
			if values[i] != null:
				_put_value(buf, PROPS[i][1], values[i])


static func _put_value(buf: StreamPeerBuffer, kind: int, wire) -> void:
	match kind:
		Kind.POS, Kind.SCALE:
			buf.put_16(int(wire.x))
			buf.put_16(int(wire.y))
		Kind.ANGLE, Kind.DEGREES:
			buf.put_16(wire)
		Kind.COLOR:
			buf.put_u32(wire)
		Kind.BOOL:
			buf.put_u8(wire)
		Kind.INT:
			_put_varint(buf, _zigzag(wire))
		Kind.UINT, Kind.TYPE:
			_put_varint(buf, wire)
		Kind.TEXT:
			buf.put_u8(wire.size())
			if not wire.empty():
				buf.put_data(wire)
		Kind.FLOAT:
			buf.put_float(wire)
		Kind.POINTS:
			buf.put_u8(wire.size() / 2)
			for value in wire:
				buf.put_16(value)


# The entries, or null when malformed.
static func read(buf: StreamPeerBuffer):
	var count := _get_varint(buf)
	if count < 0 or count > MAX_FX:
		return null
	var entries := []
	var seen := {}
	var previous := 0
	for _i in count:
		var delta = _unzigzag(_get_varint(buf))
		if delta == null or previous + delta < 1 or previous + delta > 65535:
			return null
		previous += delta
		if seen.has(previous) or buf.get_available_bytes() < 1:
			return null
		seen[previous] = true
		var head := buf.get_u8()
		if head & ~HEAD_SPAWN:
			return null
		var spawn = null
		if head & HEAD_SPAWN:
			var template := _get_varint(buf)
			if template < 0 or template >= MAX_TEMPLATE or buf.get_available_bytes() < 1:
				return null
			var parent_kind := buf.get_u8()
			var parent := _get_varint(buf)
			if parent_kind >= Parent.size() or parent < 0 or parent >= MAX_PARENT:
				return null
			spawn = [template, parent_kind, parent]
		var mask := _get_varint(buf)
		if mask < 0 or mask >= 1 << PROPS.size():
			return null
		var values := []
		values.resize(PROPS.size())
		for i in PROPS.size():
			if mask & (1 << i):
				var value = _get_value(buf, PROPS[i][1])
				if value == null:
					return null
				values[i] = value
		entries.append([previous, spawn, values])
	return entries


static func _get_value(buf: StreamPeerBuffer, kind: int):
	var available := buf.get_available_bytes()
	match kind:
		Kind.POS:
			if available < 4:
				return null
			var x := buf.get_16() / POS_SCALE
			return Vector2(x, buf.get_16() / POS_SCALE)
		Kind.SCALE:
			if available < 4:
				return null
			var x := buf.get_16() / SCALE_STEPS
			return Vector2(x, buf.get_16() / SCALE_STEPS)
		Kind.ANGLE:
			return buf.get_16() / ANGLE_SCALE if available >= 2 else null
		Kind.DEGREES:
			return rad2deg(buf.get_16() / ANGLE_SCALE) if available >= 2 else null
		Kind.COLOR:
			if available < 4:
				return null
			var packed := buf.get_u32()
			return Color(
				((packed >> 24) & 255) / COLOR_STEPS,
				((packed >> 16) & 255) / COLOR_STEPS,
				((packed >> 8) & 255) / COLOR_STEPS,
				(packed & 255) / 255.0
			)
		Kind.BOOL:
			if available < 1:
				return null
			var byte := buf.get_u8()
			return null if byte > 1 else byte == 1
		Kind.INT:
			var value = _unzigzag(_get_varint(buf))
			return value if value != null and abs(value) <= MAX_Z else null
		Kind.UINT, Kind.TYPE:
			var value := _get_varint(buf)
			return value if value >= 0 and value <= MAX_UINT else null
		Kind.TEXT:
			if available < 1:
				return null
			var size := buf.get_u8()
			if buf.get_available_bytes() < size:
				return null
			return buf.get_data(size)[1].get_string_from_utf8() if size > 0 else ""
		Kind.FLOAT:
			if available < 4:
				return null
			var value := buf.get_float()
			return null if is_nan(value) or is_inf(value) else value
		Kind.POINTS:
			if available < 1:
				return null
			var size := buf.get_u8()
			if size > MAX_POINTS or buf.get_available_bytes() < size * 4:
				return null
			var points := PoolVector2Array()
			for _k in size:
				var x := buf.get_16() / POS_SCALE
				points.append(Vector2(x, buf.get_16() / POS_SCALE))
			return points
	return null


static func _q(value: float, scale: float) -> int:
	return int(clamp(round(value * scale), -32768, 32767))


static func _u8(value: float) -> int:
	return int(clamp(round(value), 0, 255))


static func _angle(value: float) -> int:
	return int(clamp(round(wrapf(value, -PI, PI) * ANGLE_SCALE), -32767, 32767))


static func _zigzag(value: int) -> int:
	return value * 2 if value >= 0 else -value * 2 - 1


static func _unzigzag(value: int):
	if value < 0:
		return null
	return value >> 1 if value & 1 == 0 else -((value + 1) >> 1)


static func _put_varint(buf: StreamPeerBuffer, value: int) -> void:
	value = int(max(value, 0))
	while value >= 128:
		buf.put_u8((value & 127) | 128)
		value >>= 7
	buf.put_u8(value)


# -1 when malformed (more than 5 bytes or past the end).
static func _get_varint(buf: StreamPeerBuffer) -> int:
	var value := 0
	for shift in [0, 7, 14, 21, 28]:
		if buf.get_available_bytes() < 1:
			return -1
		var byte := buf.get_u8()
		value |= (byte & 127) << shift
		if byte < 128:
			return value
	return -1
