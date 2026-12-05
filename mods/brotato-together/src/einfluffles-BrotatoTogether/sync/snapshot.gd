extends Reference
# Battle snapshot (host -> clients, unreliable, ~30 Hz): a hand-packed PoolByteArray, little endian.
# A view (Dictionary) is what encode() takes and parse() returns:
#   battle_id, t (host msec), wave_time_left,
#   players: Array of entries indexed by PlayerField. The STAT_FIELDS are null when not sent, as
#     is speed; weapon_slots (the wave-start slot of each weapon) is null while all are still held.
#     input_ack: the last INPUT seq the host applied for that player (0 for host-local players).
#     weapons: PoolRealArray, per weapon [rotation, sprite_x, sprite_y, sprite_rotation]
#   ids (host-assigned net ids), types (indices into the battle's table of scene paths, sent with
#     BATTLE_START / TYPE_DEF): PoolIntArray; positions: PoolVector2Array (Vector2.ZERO for
#     FLAG_REST entities)
#   flags: PoolByteArray, FLAG_BITS per entity (entity i at bit i * FLAG_BITS)
#   poses: {entity index: PoolRealArray} (sync/pose.gd)
#   events: Array of
#     [EVENT_DAMAGE, target, value, knockback: Vector2, DAMAGE_* flags, hit_type, seq,
#      effect scale, from: Vector2 or null] (damage_event(); sync/hit_numbers.gd)
#       target: entity net id, or -(player_index + 1) for players; seq: u16 number id (see
#       below); from: the hitbox' position, sent for targets with an aim shape
#     [EVENT_HEAL, player index, value, seq] (Player.healed)
#     [EVENT_SOUND, type idx of the stream, position: Vector2 or null, volume, pitch_rand,
#      always_play: bool, single cooldown (s, 0: SoundManager.play)]
#     [EVENT_ANIM, net id, animation name, position (s), speed]
#     [EVENT_EXPLOSION, type idx of the scene, position: Vector2, scale, smoke amount]
#     [EVENT_BONUS_GOLD, value, label visible: bool]
#     [EVENT_WAVE_END, WAVE_* flags]
#     [EVENT_GOLD_BOOST, position: Vector2, boost]
#     [EVENT_STAT, player index, stat (Keys hash), value] (the icon and number over a player)
#     [EVENT_WEAPON_ANIM, player index, weapon index, position (s)] (a whip's or flail's lash)
#     [EVENT_POACHER_MARK, player index, position: Vector2] (a kill in a Poacher's hunting area)
#   looks: {entity index: look bits} (sync/looks.gd; indices of the parsed entity order:
#     Looks.resolve reads them before resolve() may drop entities)
#   angles: the rotation of projectiles (sync/facing.gd); encode() takes {entity index: radians},
#     parse() returns {net id: radians}
#   fx: code-made visual nodes (sync/fx_host.gd), entries as sync/fx_codec.gd describes them
#
# Wire layout:
#   u32 battle_id, u32 t, u16 wave time left (1/100 s)
#   u8 player count; per player: u8 PLAYER_* bits, i16 x, i16 y (1/POS_SCALE px),
#     varint input_ack, [stats: zigzag health, zigzag max_health, zigzag gold, varint level,
#     f32 xp, varint hit protection], u8 weapon count, bitmask (1 bit per weapon: sprite moved),
#     per weapon i16 angle [+ i16 sprite x, i16 sprite y (1/8 px), i16 sprite angle],
#     [PLAYER_WEAPON_SLOTS: u8 bit count, slot bitmask], [PLAYER_SPEED: varint px/s]
#   u16 entity count; varint run count, runs of [varint type idx, varint length] (types in
#     entity order); net ids as zigzag varint deltas to the previous one (the host sorts each run
#     by id: mostly 1 byte); flags; i16 x, i16 y per entity without FLAG_REST
#   varint pose count; per pose: varint entity index (ascending), u8 value count, f32 values
#   u8 event count; per event: u8 kind + payload (see sync/snapshot_events.gd). A damage or heal
#     event's seq travels as a varint of its difference (mod 2^16) to the one before in the
#     snapshot (0 for the first): the host sends them in seq order, so mostly 1 byte.
#   varint look count; per look: varint gap to the previous entity index + 1 (ascending), u8 bits
#   varint angle count; per angle: varint gap like the looks', i16 angle
#   the FX section (sync/fx_codec.gd)
# Nothing may follow. Angles are i16 over [-PI, PI].
#
# Rarely changing data is sparse, and the client fills the gaps from earlier snapshots
# (resolve()): a FLAG_REST entity leaves its position out, player stats travel only for a while
# after they change, and both come again in periodic refreshes.

enum PlayerField {
	POSITION, HEALTH, MAX_HEALTH, INPUT_ACK, GOLD, LEVEL, XP, WEAPONS, WEAPON_SLOTS, SPEED,
	HIT_PROTECTION, DEAD
}

const FxCodec := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_codec.gd")
const SnapshotEvents := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot_events.gd"
)

const EVENT_DAMAGE := SnapshotEvents.EVENT_DAMAGE
const EVENT_SOUND := SnapshotEvents.EVENT_SOUND
const EVENT_ANIM := SnapshotEvents.EVENT_ANIM
const EVENT_EXPLOSION := SnapshotEvents.EVENT_EXPLOSION
const EVENT_BONUS_GOLD := SnapshotEvents.EVENT_BONUS_GOLD
const EVENT_WAVE_END := SnapshotEvents.EVENT_WAVE_END
const EVENT_GOLD_BOOST := SnapshotEvents.EVENT_GOLD_BOOST
const EVENT_STAT := SnapshotEvents.EVENT_STAT
const EVENT_WEAPON_ANIM := SnapshotEvents.EVENT_WEAPON_ANIM
const EVENT_HEAL := SnapshotEvents.EVENT_HEAL
const EVENT_POACHER_MARK := SnapshotEvents.EVENT_POACHER_MARK
const DAMAGE_CRIT := SnapshotEvents.DAMAGE_CRIT
const DAMAGE_DODGE := SnapshotEvents.DAMAGE_DODGE
const DAMAGE_PROTECTED := SnapshotEvents.DAMAGE_PROTECTED
const DAMAGE_ARMOR := SnapshotEvents.DAMAGE_ARMOR
const DAMAGE_ONE_SHOT := SnapshotEvents.DAMAGE_ONE_SHOT
const DAMAGE_FIELDS := SnapshotEvents.DAMAGE_FIELDS
const HEAL_FIELDS := SnapshotEvents.HEAL_FIELDS
const SEQ_MASK := SnapshotEvents.SEQ_MASK
const PLAYER_STATS := 1  # wire only
const WAVE_FAILED := SnapshotEvents.WAVE_FAILED
const WAVE_LOST := SnapshotEvents.WAVE_LOST
const WAVE_WON := SnapshotEvents.WAVE_WON
const WAVE_LABEL := SnapshotEvents.WAVE_LABEL
const PLAYER_WEAPON_SLOTS := 2  # wire only (sync/battle_scene.gd)
const PLAYER_SPEED := 4  # wire only
# wire only: Player.dead. Not health 0: a Veteran who died starts the next wave alive at 0 health
# (no_cure_between_wave, Player._get_health_kept_between_waves).
const PLAYER_DEAD := 8
const MAX_SPEED := 1 << 20  # px/s; parse rejects more
const STAT_FIELDS := [
	PlayerField.HEALTH,
	PlayerField.MAX_HEALTH,
	PlayerField.GOLD,
	PlayerField.LEVEL,
	PlayerField.XP,
	PlayerField.HIT_PROTECTION,
]
const WEAPON_STRIDE := 4
const FLAG_FACING_LEFT := 1
const FLAG_HIDDEN := 2
const FLAG_FLIP_H := 4  # unused by the game's units since 1.2.0.4 (jumps turn scale.x)
const FLAG_REST := 8  # position not sent: unchanged (see resolve)
const FLAG_BITS := 4
const MAX_POSE_VALUES := 48  # see sync/pose.gd
const LOOK_BITS := 255  # every bit sync/looks.gd defines; parse rejects others
const MAX_PLAYERS := SnapshotEvents.MAX_PLAYERS
const MAX_WEAPONS := SnapshotEvents.MAX_WEAPONS
const MAX_ENTITIES := 8192
const MAX_EVENTS := 64  # what parse accepts; the host sends at most BattleHost.MAX_EVENTS
const MAX_NET_ID := 65535
const POS_SCALE := SnapshotEvents.POS_SCALE
const OFFSET_SCALE := 8.0  # weapon sprite offsets: 1/8 px
const ANGLE_SCALE := 32767.0 / PI
const TRACK_SAMPLES := 4  # positions kept per entity (resolve)
const TRACK_PRUNE := 30  # snapshots between prunings of gone entities' tracks


static func encode(view: Dictionary) -> PoolByteArray:
	var buf := StreamPeerBuffer.new()
	buf.put_u32(view.battle_id)
	buf.put_u32(view.t)
	buf.put_u16(int(clamp(round(view.wave_time_left * 100.0), 0, 65535)))
	buf.put_u8(view.players.size())
	for entry in view.players:
		_put_player(buf, entry)
	var ids: PoolIntArray = view.ids
	var types: PoolIntArray = view.types
	var positions: PoolVector2Array = view.positions
	var flags: PoolByteArray = view.flags
	var count := ids.size()
	buf.put_u16(count)
	var runs := []  # [type, length]
	for i in count:
		if runs.empty() or runs[-1][0] != types[i]:
			runs.append([types[i], 0])
		runs[-1][1] += 1
	_put_varint(buf, runs.size())
	for run in runs:
		_put_varint(buf, run[0])
		_put_varint(buf, run[1])
	# Per entity, so without calls (several hundred entities, 30 times a second).
	var previous := 0
	for i in count:  # zigzag deltas: 1 byte for ids close to the previous one (host sorts runs)
		var id := ids[i]
		var delta := id - previous
		previous = id
		delta = delta * 2 if delta >= 0 else -delta * 2 - 1
		while delta >= 128:
			buf.put_u8((delta & 127) | 128)
			delta >>= 7
		buf.put_u8(delta)
	if not flags.empty():
		buf.put_data(flags)
	for i in count:
		var bit: int = i * FLAG_BITS
		if not (flags[bit >> 3] >> (bit & 7)) & FLAG_REST:
			var position := positions[i]
			buf.put_16(int(clamp(round(position.x * POS_SCALE), -32768, 32767)))
			buf.put_16(int(clamp(round(position.y * POS_SCALE), -32768, 32767)))
	var pose_indices: Array = view.poses.keys()
	pose_indices.sort()
	_put_varint(buf, pose_indices.size())
	for index in pose_indices:
		var values: PoolRealArray = view.poses[index]
		_put_varint(buf, index)
		buf.put_u8(values.size())
		for value in values:
			buf.put_float(value)
	buf.put_u8(view.events.size())
	var seq := 0
	for event in view.events:
		SnapshotEvents._put_event(buf, event, seq)
		seq = number_seq(event, seq)
	_put_looks(buf, view.get("looks", {}))
	_put_angles(buf, view.get("angles", {}))
	FxCodec.write(buf, view.get("fx", []))
	return buf.data_array


# Sparse like the looks: only the projectiles whose rotation the host sends this time.
static func _put_angles(buf: StreamPeerBuffer, angles: Dictionary) -> void:
	var indices: Array = angles.keys()
	indices.sort()
	_put_varint(buf, indices.size())
	var next := 0
	for index in indices:
		_put_varint(buf, index - next)
		buf.put_16(_angle(angles[index]))
		next = index + 1


# Sparse: only entities whose look the host sends this time (sync/looks.gd).
static func _put_looks(buf: StreamPeerBuffer, looks: Dictionary) -> void:
	var indices: Array = looks.keys()
	indices.sort()
	_put_varint(buf, indices.size())
	var next := 0
	for index in indices:
		_put_varint(buf, index - next)
		buf.put_u8(looks[index] & LOOK_BITS)
		next = index + 1


static func _put_player(buf: StreamPeerBuffer, entry: Array) -> void:
	var has_stats: bool = entry[PlayerField.HEALTH] != null
	var dead: int = PLAYER_DEAD if is_dead(entry) else 0
	buf.put_u8((PLAYER_STATS if has_stats else 0) | _scene_flags(entry) | dead)
	_put_position(buf, entry[PlayerField.POSITION])
	_put_varint(buf, entry[PlayerField.INPUT_ACK])
	if has_stats:
		_put_varint(buf, _zigzag(entry[PlayerField.HEALTH]))
		_put_varint(buf, _zigzag(entry[PlayerField.MAX_HEALTH]))
		_put_varint(buf, _zigzag(entry[PlayerField.GOLD]))
		_put_varint(buf, max(0, entry[PlayerField.LEVEL]))
		buf.put_float(entry[PlayerField.XP])
		_put_varint(buf, max(0, entry[PlayerField.HIT_PROTECTION]))
	var weapons: PoolRealArray = entry[PlayerField.WEAPONS]
	var count := int(min(weapons.size() / WEAPON_STRIDE, MAX_WEAPONS))
	buf.put_u8(count)
	var moved := PoolByteArray()
	moved.resize((count + 7) / 8)
	for i in moved.size():
		moved[i] = 0
	for i in count:
		if _sprite_moved(weapons, i * WEAPON_STRIDE):
			moved[i / 8] |= 1 << (i % 8)
	if not moved.empty():
		buf.put_data(moved)
	for i in count:
		var k: int = i * WEAPON_STRIDE
		buf.put_16(_angle(weapons[k]))
		if moved[i / 8] & (1 << (i % 8)):
			buf.put_16(_quantize(weapons[k + 1], OFFSET_SCALE))
			buf.put_16(_quantize(weapons[k + 2], OFFSET_SCALE))
			buf.put_16(_angle(weapons[k + 3]))
	_put_scene_fields(buf, entry)


static func _scene_flags(entry: Array) -> int:
	var flags := 0
	if entry.size() > PlayerField.WEAPON_SLOTS and entry[PlayerField.WEAPON_SLOTS] != null:
		flags |= PLAYER_WEAPON_SLOTS
	if entry.size() > PlayerField.SPEED and entry[PlayerField.SPEED] != null:
		flags |= PLAYER_SPEED
	return flags


static func _put_scene_fields(buf: StreamPeerBuffer, entry: Array) -> void:
	var flags := _scene_flags(entry)
	if flags & PLAYER_WEAPON_SLOTS:
		var slots: PoolIntArray = entry[PlayerField.WEAPON_SLOTS]
		var bits := 0
		for slot in slots:
			bits = int(max(bits, slot + 1))
		var mask := PoolByteArray()
		mask.resize((bits + 7) / 8)
		for i in mask.size():
			mask[i] = 0
		for slot in slots:
			mask[slot / 8] |= 1 << (slot % 8)
		buf.put_u8(bits)
		if not mask.empty():
			buf.put_data(mask)
	if flags & PLAYER_SPEED:
		_put_varint(buf, int(clamp(entry[PlayerField.SPEED], 0, MAX_SPEED)))


# false if malformed: more bits than weapons can have, bits set past the count, or a mask that
# does not hold exactly as many weapons as the snapshot lists.
static func _get_scene_fields(buf: StreamPeerBuffer, entry: Array, flags: int) -> bool:
	if flags & PLAYER_WEAPON_SLOTS:
		if buf.get_available_bytes() < 1:
			return false
		var bits := buf.get_u8()
		var size := (bits + 7) / 8
		if bits > MAX_WEAPONS or buf.get_available_bytes() < size:
			return false
		var mask: PoolByteArray = buf.get_data(size)[1] if size > 0 else PoolByteArray()
		var slots := PoolIntArray()
		for i in size * 8:
			if mask[i / 8] & (1 << (i % 8)):
				if i >= bits:
					return false
				slots.append(i)
		if slots.size() != entry[PlayerField.WEAPONS].size() / WEAPON_STRIDE:
			return false
		entry[PlayerField.WEAPON_SLOTS] = slots
	if flags & PLAYER_SPEED:
		var value := _get_varint(buf)
		if value < 0 or value > MAX_SPEED:
			return false
		entry[PlayerField.SPEED] = value
	return true


static func _sprite_moved(weapons: PoolRealArray, k: int) -> bool:
	return (
		_quantize(weapons[k + 1], OFFSET_SCALE) != 0
		or _quantize(weapons[k + 2], OFFSET_SCALE) != 0
		or _angle(weapons[k + 3]) != 0
	)


# Wire primitives, copied as they are into sync/snapshot_events.gd: change both together.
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


static func _angle(value: float) -> int:
	return int(clamp(round(wrapf(value, -PI, PI) * ANGLE_SCALE), -32767, 32767))


static func _zigzag(value: int) -> int:
	return value * 2 if value >= 0 else -value * 2 - 1


# An angle as the wire carries it (the host compares these to see a projectile turn).
static func quantize_angle(value: float) -> int:
	return _angle(value)


# Snapped like on the wire: the host compares these to detect resting entities.
static func quantize_position(position: Vector2) -> Vector2:
	return Vector2(_quantize(position.x, POS_SCALE), _quantize(position.y, POS_SCALE))


static func parse(body) -> Dictionary:
	if typeof(body) != TYPE_RAW_ARRAY or body.size() < 11:
		return {}
	var buf := StreamPeerBuffer.new()
	buf.data_array = body
	var view := {
		"battle_id": buf.get_u32(),
		"t": buf.get_u32(),
		"wave_time_left": buf.get_u16() / 100.0,
		"players": [],
	}
	var player_count := buf.get_u8()
	if player_count > MAX_PLAYERS:
		return {}
	for _i in player_count:
		var entry = _get_player(buf)
		if entry == null:
			return {}
		view.players.append(entry)
	if not _get_entities(buf, view) or not _get_poses(buf, view):
		return {}
	if buf.get_available_bytes() < 1:
		return {}
	var event_count := buf.get_u8()
	if event_count > MAX_EVENTS:
		return {}
	view["events"] = []
	var seq := 0
	for _i in event_count:
		var event = SnapshotEvents._get_event(buf, seq)
		if event == null:
			return {}
		view.events.append(event)
		seq = number_seq(event, seq)
	if not _get_looks(buf, view) or not _get_angles(buf, view):
		return {}
	var fx = FxCodec.read(buf)
	if fx == null:
		return {}
	view["fx"] = fx
	return view if buf.get_available_bytes() == 0 else {}


static func _get_angles(buf: StreamPeerBuffer, view: Dictionary) -> bool:
	var count := _get_varint(buf)
	var ids: PoolIntArray = view.ids
	if count < 0 or count > ids.size():
		return false
	var angles := {}
	var next := 0
	for _i in count:
		var gap := _get_varint(buf)
		if gap < 0 or next + gap >= ids.size() or buf.get_available_bytes() < 2:
			return false
		angles[ids[next + gap]] = buf.get_16() / ANGLE_SCALE
		next += gap + 1
	view["angles"] = angles
	return true


static func _get_looks(buf: StreamPeerBuffer, view: Dictionary) -> bool:
	var count := _get_varint(buf)
	var entity_count: int = view.ids.size()
	if count < 0 or count > entity_count:
		return false
	var looks := {}
	var next := 0
	for _i in count:
		var gap := _get_varint(buf)
		if gap < 0 or next + gap >= entity_count or buf.get_available_bytes() < 1:
			return false
		var look := buf.get_u8()
		if look & ~LOOK_BITS:
			return false
		looks[next + gap] = look
		next += gap + 1
	view["looks"] = looks
	return true


static func _get_player(buf: StreamPeerBuffer):
	if buf.get_available_bytes() < 5:
		return null
	var stats_flag := buf.get_u8()
	if stats_flag & ~(PLAYER_STATS | PLAYER_WEAPON_SLOTS | PLAYER_SPEED | PLAYER_DEAD):
		return null
	var entry := []
	entry.resize(PlayerField.size())
	entry[PlayerField.DEAD] = (stats_flag & PLAYER_DEAD) != 0
	entry[PlayerField.POSITION] = _get_position(buf)
	entry[PlayerField.INPUT_ACK] = _get_varint(buf)
	if entry[PlayerField.INPUT_ACK] < 0:
		return null
	if stats_flag & PLAYER_STATS:
		entry[PlayerField.HEALTH] = _unzigzag(_get_varint(buf))
		entry[PlayerField.MAX_HEALTH] = _unzigzag(_get_varint(buf))
		entry[PlayerField.GOLD] = _unzigzag(_get_varint(buf))
		entry[PlayerField.LEVEL] = _get_varint(buf)
		if entry[PlayerField.LEVEL] < 0 or buf.get_available_bytes() < 4:
			return null
		for field in [PlayerField.HEALTH, PlayerField.MAX_HEALTH, PlayerField.GOLD]:
			if entry[field] == null:
				return null
		entry[PlayerField.XP] = buf.get_float()
		if is_nan(entry[PlayerField.XP]) or is_inf(entry[PlayerField.XP]):
			return null
		entry[PlayerField.HIT_PROTECTION] = _get_varint(buf)
		if entry[PlayerField.HIT_PROTECTION] < 0:
			return null
	if buf.get_available_bytes() < 1:
		return null
	var count := buf.get_u8()
	var mask_size := (count + 7) / 8
	if count > MAX_WEAPONS or buf.get_available_bytes() < mask_size + 2 * count:
		return null
	var moved: PoolByteArray = buf.get_data(mask_size)[1] if mask_size > 0 else PoolByteArray()
	var weapons := PoolRealArray()
	for i in count:
		var sprite_moved: bool = moved[i / 8] & (1 << (i % 8))
		if buf.get_available_bytes() < (8 if sprite_moved else 2):
			return null
		weapons.append(buf.get_16() / ANGLE_SCALE)
		if sprite_moved:
			weapons.append(buf.get_16() / OFFSET_SCALE)
			weapons.append(buf.get_16() / OFFSET_SCALE)
			weapons.append(buf.get_16() / ANGLE_SCALE)
		else:
			weapons.append_array(PoolRealArray([0.0, 0.0, 0.0]))
	entry[PlayerField.WEAPONS] = weapons
	if not _get_scene_fields(buf, entry, stats_flag):
		return null
	return entry


static func _get_entities(buf: StreamPeerBuffer, view: Dictionary) -> bool:
	if buf.get_available_bytes() < 2:
		return false
	var count := buf.get_u16()
	if count > MAX_ENTITIES:
		return false
	var run_count := _get_varint(buf)
	if run_count < 0 or run_count > count:
		return false
	var types := PoolIntArray()
	for _i in run_count:
		var type_idx := _get_varint(buf)
		var length := _get_varint(buf)
		if type_idx < 0 or length < 1 or types.size() + length > count:
			return false
		for _k in length:
			types.append(type_idx)
	if types.size() != count or buf.get_available_bytes() < count:
		return false
	var ids := PoolIntArray()
	ids.resize(count)
	var previous := 0
	for i in count:
		var delta = _unzigzag(_get_varint(buf))
		if delta == null or previous + delta < 1 or previous + delta > MAX_NET_ID:
			return false
		previous += delta
		ids[i] = previous
	var flags_bytes := flags_size(count)
	if buf.get_available_bytes() < flags_bytes:
		return false
	var flags: PoolByteArray = buf.get_data(flags_bytes)[1] if flags_bytes > 0 else PoolByteArray()
	var positions := PoolVector2Array()
	positions.resize(count)
	for i in count:
		if get_flags(flags, i) & FLAG_REST:
			positions[i] = Vector2.ZERO
		elif buf.get_available_bytes() < 4:
			return false
		else:
			positions[i] = _get_position(buf)
	view["ids"] = ids
	view["types"] = types
	view["positions"] = positions
	view["flags"] = flags
	return true


static func _get_poses(buf: StreamPeerBuffer, view: Dictionary) -> bool:
	var count := _get_varint(buf)
	var entity_count: int = view.ids.size()
	if count < 0 or count > entity_count:
		return false
	var poses := {}
	var last := -1
	for _i in count:
		var index := _get_varint(buf)
		if index <= last or index >= entity_count or buf.get_available_bytes() < 1:
			return false
		var size := buf.get_u8()
		if size < 1 or size > MAX_POSE_VALUES or buf.get_available_bytes() < 4 * size:
			return false
		var values := PoolRealArray()
		for _k in size:
			var value := buf.get_float()
			if is_nan(value) or is_inf(value):
				return false
			values.append(value)
		poses[index] = values
		last = index
	view["poses"] = poses
	return true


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


# Fills positions of resting entities and missing player stats from earlier snapshots (cache:
# a Dictionary owned by the caller, empty at battle start). A resting entity the client has never
# seen a position for is left out of the view until its next refresh. cache.tracks keeps the
# positions sent of each entity, [t, position, ...] ascending, TRACK_SAMPLES at most: the host
# sends a moving entity's position only every few snapshots under its budget
# (sync/snapshot_budget.gd), and sync/entity_mirror.gd moves it on between them.
static func resolve(view: Dictionary, cache: Dictionary) -> Dictionary:
	if not cache.has("t"):
		cache["t"] = -1
		cache["positions"] = {}
		cache["stats"] = {}
		cache["tracks"] = {}
		cache["resolved"] = 0
	var newest: bool = view.t >= cache.t
	_resolve_stats(view, cache.stats)
	_resolve_speeds(view, cache)
	var known: Dictionary = cache.positions
	var tracks: Dictionary = cache.tracks
	var positions: PoolVector2Array = view.positions
	var ids: PoolIntArray = view.ids
	var unknown := []
	for i in ids.size():
		if get_flags(view.flags, i) & FLAG_REST:
			if known.has(ids[i]):
				positions[i] = known[ids[i]]
			else:
				unknown.append(i)
		else:
			_track(tracks, ids[i], view.t, positions[i], newest and not known.has(ids[i]))
	view.positions = positions
	if not unknown.empty():
		_drop_entities(view, unknown)
	if newest:
		var updated := {}
		for i in view.ids.size():
			updated[view.ids[i]] = view.positions[i]
		if cache.t >= 0:  # the host's snapshot interval, smoothed (sync/entity_mirror.gd)
			var interval: float = view.t - cache.t
			cache["interval"] = lerp(cache.get("interval", interval), interval, 0.1)
		cache.t = view.t
		cache.positions = updated
		cache.resolved += 1
		if cache.resolved % TRACK_PRUNE == 0:
			for id in tracks.keys():
				if not updated.has(id):
					tracks.erase(id)
	view["index"] = _build_index(view.ids)
	return view


# fresh: not in the newest snapshot before: a new entity, maybe under an id that was gone.
static func _track(tracks: Dictionary, id: int, t: int, position: Vector2, fresh: bool) -> void:
	var track = tracks.get(id)
	if track == null or fresh:
		tracks[id] = [t, position]
		return
	var k: int = track.size()
	while k > 0 and track[k - 2] > t:
		k -= 2
	if k > 0 and track[k - 2] == t:
		return
	track.insert(k, position)
	track.insert(k, t)
	if track.size() > 2 * TRACK_SAMPLES:
		track.pop_front()
		track.pop_front()


static func _resolve_stats(view: Dictionary, known: Dictionary) -> void:
	for i in view.players.size():
		var entry: Array = view.players[i]
		var complete := true
		for field in STAT_FIELDS:
			complete = complete and entry[field] != null
		if complete:
			if not known.has(i) or view.t >= known[i][0]:
				var stats := []
				for field in STAT_FIELDS:
					stats.append(entry[field])
				known[i] = [view.t, stats]
		elif known.has(i):
			for k in STAT_FIELDS.size():
				if entry[STAT_FIELDS[k]] == null:
					entry[STAT_FIELDS[k]] = known[i][1][k]


# Player speeds are sparse like the stats (sync/battle_scene.gd): the newest one sent stands.
static func _resolve_speeds(view: Dictionary, cache: Dictionary) -> void:
	if not cache.has("speeds"):
		cache["speeds"] = {}
	var known: Dictionary = cache.speeds
	for i in view.players.size():
		var entry: Array = view.players[i]
		if entry.size() <= PlayerField.SPEED:
			continue
		if entry[PlayerField.SPEED] != null:
			if not known.has(i) or view.t >= known[i][0]:
				known[i] = [view.t, entry[PlayerField.SPEED]]
		elif known.has(i):
			entry[PlayerField.SPEED] = known[i][1]


static func is_dead(entry: Array) -> bool:
	return entry.size() > PlayerField.DEAD and entry[PlayerField.DEAD] == true


static func has_stats(entry: Array) -> bool:
	for field in STAT_FIELDS:
		if entry[field] == null:
			return false
	return true


static func _drop_entities(view: Dictionary, dropped: Array) -> void:
	var ids := PoolIntArray()
	var types := PoolIntArray()
	var positions := PoolVector2Array()
	var flags := []
	var poses := {}
	var skip := {}
	for i in dropped:
		skip[i] = true
	for i in view.ids.size():
		if skip.has(i):
			continue
		if view.poses.has(i):
			poses[ids.size()] = view.poses[i]
		ids.append(view.ids[i])
		types.append(view.types[i])
		positions.append(view.positions[i])
		flags.append(get_flags(view.flags, i))
	view.ids = ids
	view.types = types
	view.positions = positions
	view.flags = pack_flags(flags)
	view.poses = poses


static func _build_index(ids: PoolIntArray) -> Dictionary:
	var index := {}
	for i in ids.size():
		index[ids[i]] = i
	return index


# Index of the entity id inside a view, -1 if absent. O(1): the index is built once per view.
static func index_of(snapshot: Dictionary, id: int) -> int:
	if not snapshot.has("index"):
		snapshot["index"] = _build_index(snapshot.ids)
	return snapshot.index.get(id, -1)


static func flags_size(entity_count: int) -> int:
	return (entity_count * FLAG_BITS + 7) / 8


# One FLAG_* combination per entity -> packed bits. (Pool arrays are passed by value in GDScript 3.)
static func pack_flags(values: Array) -> PoolByteArray:
	var flags := PoolByteArray()
	flags.resize(flags_size(values.size()))
	for i in flags.size():
		flags[i] = 0
	for i in values.size():
		var bit: int = i * FLAG_BITS
		flags[bit / 8] |= values[i] << (bit % 8)
	return flags


static func get_flags(flags: PoolByteArray, i: int) -> int:
	var bit := i * FLAG_BITS
	return (flags[bit / 8] >> (bit % 8)) & ((1 << FLAG_BITS) - 1)


static func damage_event(
	target: int, value: int, knockback: Vector2, flags: int, hit_type: int, seq := 0, scale := 1.0,
	from = null
) -> Array:
	return [EVENT_DAMAGE, target, value, knockback, flags, hit_type, seq, scale, from]


# The seq of a damage or heal event, else `other`.
static func number_seq(event: Array, other: int) -> int:
	if event[0] == EVENT_DAMAGE:
		return event[6]
	return event[3] if event[0] == EVENT_HEAL else other


# State rather than a moment: still applied when it arrives late, never dropped first.
static func is_state_event(kind: int) -> bool:
	return kind == EVENT_ANIM or kind == EVENT_BONUS_GOLD or kind == EVENT_WAVE_END


# Weapon attack visuals: aim rotation + the tweened sprite offset/rotation (melee thrusts, recoil).
static func pack_weapons(weapons: Array) -> PoolRealArray:
	var packed := PoolRealArray()
	for weapon in weapons:
		packed.append(weapon.rotation)
		packed.append(weapon.sprite.position.x)
		packed.append(weapon.sprite.position.y)
		packed.append(weapon.sprite.rotation)
	return packed


static func apply_weapons(weapons: Array, a: PoolRealArray, b: PoolRealArray, t: float) -> void:
	var count: int = min(weapons.size(), b.size() / WEAPON_STRIDE)
	if a.size() != b.size():
		a = b  # weapon set changed: no interpolation this frame
	for i in count:
		var k: int = i * WEAPON_STRIDE
		var weapon = weapons[i]
		weapon.rotation = lerp_angle(a[k], b[k], t)
		weapon.sprite.position = Vector2(lerp(a[k + 1], b[k + 1], t), lerp(a[k + 2], b[k + 2], t))
		weapon.sprite.rotation = lerp_angle(a[k + 3], b[k + 3], t)
