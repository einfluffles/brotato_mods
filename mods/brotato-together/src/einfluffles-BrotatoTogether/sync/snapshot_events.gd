extends Reference
# The event section of a snapshot: its layout is in sync/snapshot.gd's header and at
# _put_feedback_event. snapshot.gd preloads this script and names the constants it and other
# scripts read (Snapshot.EVENT_* and the rest). Like sync/fx_codec.gd it preloads nothing itself
# (a preload cycle fails in Godot 3, and a derived script's static code cannot read its base's
# constants), so the wire primitives at the end are copies of snapshot.gd's.

const EVENT_DAMAGE := 0
const EVENT_SOUND := 1
const EVENT_ANIM := 2
const EVENT_EXPLOSION := 3
const EVENT_BONUS_GOLD := 4
const EVENT_WAVE_END := 5
const EVENT_GOLD_BOOST := 6
const EVENT_STAT := 7
const EVENT_WEAPON_ANIM := 8
const EVENT_HEAL := 9
const EVENT_POACHER_MARK := 10
const DAMAGE_CRIT := 1
const DAMAGE_DODGE := 2
const DAMAGE_PROTECTED := 4
const DAMAGE_ARMOR := 8
const DAMAGE_ONE_SHOT := 16
const DAMAGE_FLAGS := 31
const DAMAGE_SCALE := 32  # wire only: an effect scale other than 1 follows
const DAMAGE_FROM := 64  # wire only: the hitbox' position follows
const DAMAGE_TO_PLAYER := 128  # wire only: target is a player index
# Fields on the wire. The host's events carry their rank after them (sync/hit_numbers.gd).
const DAMAGE_FIELDS := 9
const HEAL_FIELDS := 4
const SEQ_MASK := 65535
const SOUND_POSITION := 1  # wire only
const SOUND_ALWAYS := 2
const SOUND_SINGLE := 4
const BONUS_VISIBLE := 1  # wire only
const WAVE_FAILED := 1
const WAVE_LOST := 2
const WAVE_WON := 4
const WAVE_LABEL := 8  # the "wave completed" label is showing
const WAVE_FLAGS := 15
const EXPLOSION_SCALE := 100.0
const EFFECT_SCALE := 100.0  # TakeDamageArgs.get_effect_scale(): 0.1 for burning
const MAX_PLAYERS := 8
const MAX_WEAPONS := 32
const MAX_NAME_BYTES := 64
const POS_SCALE := 2.0  # 0.5 px steps (error <= 0.25 px), +-16 k px
const KNOCKBACK_SCALE := 127.0
const VOLUME_SCALE := 2.0  # 0.5 dB
const PITCH_SCALE := 100.0
const COOLDOWN_SCALE := 50.0
const ANIM_TIME_SCALE := 1000.0


# seq: the seq of the damage or heal event before this one in the snapshot (0: none).
static func _put_event(buf: StreamPeerBuffer, event: Array, seq: int) -> void:
	buf.put_u8(event[0])
	match event[0]:
		EVENT_DAMAGE:
			var target: int = event[1]
			var scale := int(round(clamp(event[7] * EFFECT_SCALE, 0, 255)))
			var flags: int = event[4] & DAMAGE_FLAGS
			flags |= DAMAGE_TO_PLAYER if target < 0 else 0
			flags |= DAMAGE_SCALE if scale != EFFECT_SCALE else 0
			flags |= DAMAGE_FROM if event[8] != null else 0
			buf.put_u8(flags)
			if target < 0:
				buf.put_u8(int(clamp(-target - 1, 0, 255)))
			else:
				buf.put_u16(target)
			_put_varint(buf, _zigzag(event[2]))
			var knockback: Vector2 = event[3]
			buf.put_8(int(round(clamp(knockback.x, -1.0, 1.0) * KNOCKBACK_SCALE)))
			buf.put_8(int(round(clamp(knockback.y, -1.0, 1.0) * KNOCKBACK_SCALE)))
			buf.put_u8(int(clamp(event[5], 0, 255)))
			_put_varint(buf, (event[6] - seq) & SEQ_MASK)
			if flags & DAMAGE_SCALE:
				buf.put_u8(scale)
			if event[8] != null:
				_put_position(buf, event[8])
		EVENT_HEAL:
			buf.put_u8(int(clamp(event[1], 0, 255)))
			_put_varint(buf, event[2])
			_put_varint(buf, (event[3] - seq) & SEQ_MASK)
		EVENT_SOUND:
			var flags := 0
			flags |= SOUND_POSITION if event[2] != null else 0
			flags |= SOUND_ALWAYS if event[5] else 0
			flags |= SOUND_SINGLE if event[6] > 0.0 else 0
			buf.put_u8(flags)
			_put_varint(buf, event[1])
			if event[2] != null:
				_put_position(buf, event[2])
			buf.put_8(int(round(clamp(event[3] * VOLUME_SCALE, -128, 127))))
			buf.put_u8(int(round(clamp(event[4] * PITCH_SCALE, 0, 255))))
			if event[6] > 0.0:
				buf.put_u8(int(round(clamp(event[6] * COOLDOWN_SCALE, 1, 255))))
		EVENT_ANIM:
			buf.put_u16(event[1])
			var name := _ascii_name(event[2])
			buf.put_u8(name.size())
			if not name.empty():
				buf.put_data(name)
			buf.put_u16(int(clamp(round(event[3] * ANIM_TIME_SCALE), 0, 65535)))
			buf.put_u16(int(clamp(round(event[4] * ANIM_TIME_SCALE), 0, 65535)))
		EVENT_EXPLOSION, EVENT_BONUS_GOLD, EVENT_WAVE_END, EVENT_GOLD_BOOST:
			_put_feedback_event(buf, event)
		EVENT_STAT, EVENT_WEAPON_ANIM, EVENT_POACHER_MARK:
			_put_feedback_event(buf, event)


# After the kind byte:
#   EXPLOSION: varint type idx, i16 x, i16 y, u16 scale (1/100, >= 1), u8 smoke amount
#   BONUS_GOLD: u8 BONUS_VISIBLE bit, varint value
#   WAVE_END: u8 WAVE_* flags
#   GOLD_BOOST: i16 x, i16 y, u8 boost
#   STAT: u8 player index, u32 stat hash, zigzag varint value
#   WEAPON_ANIM: u8 player index, u8 weapon index, u16 position (ms)
#   POACHER_MARK: u8 player index (the hunting area's owner), i16 x, i16 y
static func _put_feedback_event(buf: StreamPeerBuffer, event: Array) -> void:
	match event[0]:
		EVENT_POACHER_MARK:
			buf.put_u8(int(clamp(event[1], 0, 255)))
			_put_position(buf, event[2])
		EVENT_WEAPON_ANIM:
			buf.put_u8(int(clamp(event[1], 0, 255)))
			buf.put_u8(int(clamp(event[2], 0, 255)))
			buf.put_u16(int(clamp(round(event[3] * ANIM_TIME_SCALE), 0, 65535)))
		EVENT_STAT:
			buf.put_u8(int(clamp(event[1], 0, 255)))
			buf.put_u32(event[2])
			_put_varint(buf, _zigzag(event[3]))
		EVENT_EXPLOSION:
			_put_varint(buf, event[1])
			_put_position(buf, event[2])
			buf.put_u16(int(clamp(round(event[3] * EXPLOSION_SCALE), 1, 65535)))
			buf.put_u8(int(clamp(event[4], 0, 255)))
		EVENT_BONUS_GOLD:
			buf.put_u8(BONUS_VISIBLE if event[2] else 0)
			_put_varint(buf, event[1])
		EVENT_WAVE_END:
			buf.put_u8(event[1] & WAVE_FLAGS)
		EVENT_GOLD_BOOST:
			_put_position(buf, event[1])
			buf.put_u8(int(clamp(event[2], 0, 255)))


# Printable ASCII, else empty (the client ignores nameless animations; parse rejects the rest).
static func _ascii_name(name) -> PoolByteArray:
	var bytes: PoolByteArray = String(name).left(MAX_NAME_BYTES).to_utf8()
	for byte in bytes:
		if byte < 32 or byte > 126:
			return PoolByteArray()
	return bytes


# seq: as for _put_event.
static func _get_event(buf: StreamPeerBuffer, seq: int):
	if buf.get_available_bytes() < 1:
		return null
	var kind := buf.get_u8()
	match kind:
		EVENT_DAMAGE:
			if buf.get_available_bytes() < 2:
				return null
			var flags := buf.get_u8()
			var to_player := bool(flags & DAMAGE_TO_PLAYER)
			if buf.get_available_bytes() < (1 if to_player else 2):
				return null
			var target: int = -(buf.get_u8() + 1) if to_player else buf.get_u16()
			var value = _unzigzag(_get_varint(buf))
			if value == null or buf.get_available_bytes() < 3:
				return null
			var knockback := Vector2(buf.get_8(), buf.get_8()) / KNOCKBACK_SCALE
			var hit_type := buf.get_u8()
			var delta := _get_varint(buf)
			var size := (1 if flags & DAMAGE_SCALE else 0) + (4 if flags & DAMAGE_FROM else 0)
			if delta < 0 or delta > SEQ_MASK or buf.get_available_bytes() < size:
				return null
			var scale: float = buf.get_u8() / EFFECT_SCALE if flags & DAMAGE_SCALE else 1.0
			var from = _get_position(buf) if flags & DAMAGE_FROM else null
			var event := [EVENT_DAMAGE, target, value, knockback, flags & DAMAGE_FLAGS, hit_type]
			return event + [(seq + delta) & SEQ_MASK, scale, from]
		EVENT_HEAL:
			if buf.get_available_bytes() < 3:
				return null
			var player := buf.get_u8()
			var value := _get_varint(buf)
			var delta := _get_varint(buf)
			if player >= MAX_PLAYERS or value < 0 or delta < 0 or delta > SEQ_MASK:
				return null
			return [EVENT_HEAL, player, value, (seq + delta) & SEQ_MASK]
		EVENT_SOUND:
			if buf.get_available_bytes() < 1:
				return null
			var flags := buf.get_u8()
			if flags & ~(SOUND_POSITION | SOUND_ALWAYS | SOUND_SINGLE):
				return null
			var type_idx := _get_varint(buf)
			var size := 2 + (4 if flags & SOUND_POSITION else 0) + (1 if flags & SOUND_SINGLE else 0)
			if type_idx < 0 or buf.get_available_bytes() < size:
				return null
			var position = _get_position(buf) if flags & SOUND_POSITION else null
			var volume := buf.get_8() / VOLUME_SCALE
			var pitch := buf.get_u8() / PITCH_SCALE
			var cooldown: float = buf.get_u8() / COOLDOWN_SCALE if flags & SOUND_SINGLE else 0.0
			var always := bool(flags & SOUND_ALWAYS)
			return [EVENT_SOUND, type_idx, position, volume, pitch, always, cooldown]
		EVENT_ANIM:
			if buf.get_available_bytes() < 3:
				return null
			var id := buf.get_u16()
			var size := buf.get_u8()
			if size > MAX_NAME_BYTES or buf.get_available_bytes() < size + 4:
				return null
			var name := ""
			if size > 0:
				var bytes: PoolByteArray = buf.get_data(size)[1]
				for byte in bytes:
					if byte < 32 or byte > 126:  # printable ASCII only
						return null
				name = bytes.get_string_from_ascii()
			var position := buf.get_u16() / ANIM_TIME_SCALE
			return [EVENT_ANIM, id, name, position, buf.get_u16() / ANIM_TIME_SCALE]
		EVENT_EXPLOSION, EVENT_BONUS_GOLD, EVENT_WAVE_END, EVENT_GOLD_BOOST:
			return _get_feedback_event(buf, kind)
		EVENT_STAT, EVENT_WEAPON_ANIM, EVENT_POACHER_MARK:
			return _get_feedback_event(buf, kind)
	return null


static func _get_feedback_event(buf: StreamPeerBuffer, kind: int):
	match kind:
		EVENT_POACHER_MARK:
			if buf.get_available_bytes() < 5:
				return null
			var player := buf.get_u8()
			var position := _get_position(buf)
			return null if player >= MAX_PLAYERS else [EVENT_POACHER_MARK, player, position]
		EVENT_WEAPON_ANIM:
			if buf.get_available_bytes() < 4:
				return null
			var player := buf.get_u8()
			var weapon := buf.get_u8()
			if player >= MAX_PLAYERS or weapon >= MAX_WEAPONS:
				return null
			return [EVENT_WEAPON_ANIM, player, weapon, buf.get_u16() / ANIM_TIME_SCALE]
		EVENT_STAT:
			if buf.get_available_bytes() < 6:
				return null
			var player := buf.get_u8()
			var stat := buf.get_u32()
			var value = _unzigzag(_get_varint(buf))
			return null if value == null or player >= MAX_PLAYERS else [EVENT_STAT, player, stat, value]
		EVENT_EXPLOSION:
			var type_idx := _get_varint(buf)
			if type_idx < 0 or buf.get_available_bytes() < 7:
				return null
			var position := _get_position(buf)
			var scale := buf.get_u16()
			if scale == 0:
				return null
			return [EVENT_EXPLOSION, type_idx, position, scale / EXPLOSION_SCALE, buf.get_u8()]
		EVENT_BONUS_GOLD:
			if buf.get_available_bytes() < 2:
				return null
			var flags := buf.get_u8()
			var value := _get_varint(buf)
			if flags & ~BONUS_VISIBLE or value < 0:
				return null
			return [EVENT_BONUS_GOLD, value, bool(flags & BONUS_VISIBLE)]
		EVENT_WAVE_END:
			if buf.get_available_bytes() < 1:
				return null
			var flags := buf.get_u8()
			return null if flags & ~WAVE_FLAGS else [EVENT_WAVE_END, flags]
		EVENT_GOLD_BOOST:
			if buf.get_available_bytes() < 5:
				return null
			var position := _get_position(buf)
			return [EVENT_GOLD_BOOST, position, buf.get_u8()]
	return null


static func _put_position(buf: StreamPeerBuffer, position: Vector2) -> void:
	buf.put_16(_quantize(position.x, POS_SCALE))
	buf.put_16(_quantize(position.y, POS_SCALE))


static func _put_varint(buf: StreamPeerBuffer, value: int) -> void:
	value = int(max(value, 0))
	while value >= 128:
		buf.put_u8((value & 127) | 128)
		value >>= 7
	buf.put_u8(value)


static func _quantize(value: float, scale: float) -> int:
	return int(clamp(round(value * scale), -32768, 32767))


static func _zigzag(value: int) -> int:
	return value * 2 if value >= 0 else -value * 2 - 1


static func _get_position(buf: StreamPeerBuffer) -> Vector2:
	var x := buf.get_16() / POS_SCALE
	return Vector2(x, buf.get_16() / POS_SCALE)


static func _get_varint(buf: StreamPeerBuffer) -> int:
	var value := 0
	var shift := 0
	while shift <= 28:
		if buf.get_available_bytes() < 1:
			return -1
		var byte := buf.get_u8()
		value |= (byte & 127) << shift
		if byte < 128:
			return value
		shift += 7
	return -1


static func _unzigzag(value: int):
	if value < 0:
		return null
	return value / 2 if value % 2 == 0 else -(value + 1) / 2
