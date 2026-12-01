extends Reference
# Host: which moving entities a snapshot carries a position for. Every entity stays listed; one
# without a position is FLAG_REST, which clients read as "where it was last sent" and move on from
# there at the speed of its last two positions (sync/entity_mirror.gd). Each moving entity gains
# priority every snapshot it is not sent, by kind, distance to the nearest player and speed;
# positions go out by priority until the snapshot reaches budget bytes without its events.
# Positions it cannot do without are sent past the budget: an entity's first, a posed one's, a
# resting one's periodic refresh, and as many of the oldest moving ones as keep every one within
# MAX_AGE snapshots of its last. One instance per BattleHost; BattleHost._list_entities fills the
# lists (per entity, without calls), choose() picks from them.

const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const FxCodec := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_codec.gd")
const BUDGET_BYTES := 2400  # two packets of about 1200 B
const MAX_AGE := 8  # snapshots between two positions of a moving entity, at most
const OLD_AGE := 5  # from this age on an entity can be sent early to spread the MAX_AGE ones
const POSITION_BYTES := 4
# var2bytes of [message type, PoolByteArray] around the encoded snapshot, padding included.
const WIRE_OVERHEAD := 27
const NEAR := 400.0  # px to a player: "near"
const VIEW_RADIUS := 1100.0  # px to a player: in view whatever the camera shows
const VIEW_MARGIN := 64.0  # px around the host camera's rect
# Weight = kind * distance * speed, added to the priority every snapshot an entity is not sent.
const KIND_FIRST := 4.0  # the players' shots and bosses
const KIND_HOSTILE := 2.0  # enemies and their shots
const KIND_OTHER := 1.0
const NEAR_FACTOR := 4.0
const VIEW_FACTOR := 1.0
const AWAY_FACTOR := 0.25  # out of every player's view
const SPEED_UNIT := 20.0  # wire units (1/POS_SCALE px) a snapshot that weigh 1: 300 px/s
const MIN_SPEED := 0.25
const MAX_SPEED := 2.0
# Sort keys: FIRST_TIER | priority (fixed point) << 26 | a tie-break that turns with the snapshot
# count << 13 | the entity's index (Snapshot.MAX_ENTITIES: 13 bits).
const PRIORITY_SCALE := 64.0
const MIN_KEYS := 16
const MIN_THRESHOLD := 0.25
const MAX_PRIORITY := (1 << 30) - 1
const PRIORITY_SHIFT := 26
const TURN_SHIFT := 13
const INDEX_MASK := (1 << TURN_SHIFT) - 1
const FIRST_TIER := 1 << 58  # bosses and projectiles near a player: before every other entity

var view_rect := Rect2()  # the host camera's, grown by VIEW_MARGIN; empty without a camera
var players_at := []  # Vector2 of every player
var first := []  # sort keys of the first tier
var others := []  # sort keys of the other moving entities
var ages := []  # snapshots since its last position (OLD_AGE on) -> indices of the moving ones
var waiting := 0  # moving entities below the threshold: no sort key
# Priority the others need for a sort key, so that the sort holds about what can be sent; follows
# the bytes left in each snapshot.
var threshold := 0.0
var spares := []  # indices of positions sent only if bytes are left (old-style rest confirmations)
var due := []  # indices of moving entities sent past the budget to keep them within MAX_AGE
# Of the last snapshot, for the tests and the late_load harness: positions sent, of which past the
# budget, the oldest a sent position was, and its bytes without the events as counted here.
var stats := {"sent": 0, "forced": 0, "oldest": 0, "bytes": 0, "budget": BUDGET_BYTES}
var _extras := 0  # bytes of the looks, angles and FX of the last snapshot: this one's guess


func _init() -> void:
	for _i in MAX_AGE:
		ages.append([])


func begin(main: Node, players: Array) -> void:
	first.clear()
	others.clear()
	for list in ages:
		list.clear()
	spares.clear()
	due.clear()
	waiting = 0
	players_at.clear()
	for entry in players:
		players_at.append(entry[Snapshot.PlayerField.POSITION])
	view_rect = Rect2()
	var camera = main.get("_camera")
	if is_instance_valid(camera) and camera is Camera2D:
		var size: Vector2 = Vector2(Utils.project_width, Utils.project_height) * camera.zoom
		view_rect = Rect2(camera.get_camera_screen_center() - size / 2.0, size).grow(VIEW_MARGIN)


# Indices to send within the budget, most urgent first. room: budget bytes left after the forced
# positions. The first tier goes first. Then the moving entities at MAX_AGE (in `due`) and, so
# that they do not all come due together, the oldest others until a MAX_AGE-th of the moving ones
# is sent: all added to `due`, past the budget if need be. Then the others by priority.
func choose(room: int) -> Array:
	var chosen := []
	room = _take(first, room, chosen, {})
	var moving: int = first.size() + others.size() + due.size() + waiting
	var short: int = int(ceil(moving / float(MAX_AGE))) - chosen.size() - due.size()
	var taken := {}
	for age in range(MAX_AGE - 1, OLD_AGE - 1, -1):
		for index in ages[age]:
			if short <= 0:
				break
			due.append(index)
			taken[index] = true
			short -= 1
	room -= due.size() * POSITION_BYTES
	var before := chosen.size()
	room = _take(others, room, chosen, taken)
	var filled := chosen.size() - before
	if room >= POSITION_BYTES and waiting > 0:
		threshold = 0.0
	elif others.size() > 2 * filled + MIN_KEYS:
		threshold = max(threshold * 1.25, MIN_THRESHOLD)
	for index in spares:
		if room < POSITION_BYTES:
			break
		chosen.append(index)
		room -= POSITION_BYTES
	return chosen


static func _take(keys: Array, room: int, chosen: Array, taken: Dictionary) -> int:
	if room < POSITION_BYTES or keys.empty():
		return room
	keys.sort()
	for k in range(keys.size() - 1, -1, -1):
		if room < POSITION_BYTES:
			break
		var index: int = keys[k] & INDEX_MASK
		if not taken.has(index):
			chosen.append(index)
			room -= POSITION_BYTES
	return room


# The snapshot's bytes on the wire without its events, positions, looks, angles and FX.
static func base_bytes(
	players: Array, runs: Array, ids_bytes: int, count: int, poses: Dictionary
) -> int:
	var buf := StreamPeerBuffer.new()
	for entry in players:
		Snapshot._put_player(buf, entry)
	var bytes := WIRE_OVERHEAD + 11 + buf.get_size() + 2 + varint_bytes(runs.size() / 2)
	for value in runs:
		bytes += varint_bytes(value)
	bytes += ids_bytes + Snapshot.flags_size(count) + varint_bytes(poses.size())
	for index in poses:
		bytes += varint_bytes(index) + 1 + 4 * poses[index].size()
	return bytes


# Looks and angles as Snapshot._put_looks / _put_angles write them, and the FX section.
static func extra_bytes(looks: Dictionary, angles: Dictionary, fx: Array) -> int:
	var buf := StreamPeerBuffer.new()
	FxCodec.write(buf, fx)
	return sparse_bytes(looks, 1) + sparse_bytes(angles, 2) + buf.get_size()


# Keys in ascending order, as the host adds them.
static func sparse_bytes(values: Dictionary, value_bytes: int) -> int:
	var bytes := varint_bytes(values.size())
	var next := 0
	for index in values:
		bytes += varint_bytes(index - next) + value_bytes
		next = index + 1
	return bytes


static func varint_bytes(value: int) -> int:
	var bytes := 1
	while value >= 128:
		value >>= 7
		bytes += 1
	return bytes


# Bytes of a net id delta as Snapshot.encode writes it.
static func id_bytes(delta: int) -> int:
	return varint_bytes(delta * 2 if delta >= 0 else -delta * 2 - 1)


# At most a quarter of the budget: after a snapshot of many new entities (all with their angles)
# the next would leave no room. _fit takes back what this guess makes too much.
func guess_extras(budget: int) -> int:
	return int(min(_extras, budget / 4))


func note_extras(bytes: int) -> void:
	_extras = bytes
