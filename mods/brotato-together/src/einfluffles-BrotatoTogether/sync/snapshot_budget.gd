extends Reference
# Host: which moving entities a snapshot carries a position for. Until a snapshot with every
# position would be over BUDGET_BYTES without its events, every position goes out as before the
# budget; then the budget engages, and it lets go again once every position would fit under
# RELEASE of it. Every entity stays listed: one without a position is FLAG_REST, which clients read
# as "where it was last sent" and move on from at the speed of its last two positions
# (sync/entity_mirror.gd). Engaged, positions go out:
# - whatever the budget: an entity's first two (the second gives clients its speed), a posed one's,
#   a resting one's refresh, bosses and enemy projectiles near a player (the first tier);
# - the others by priority (weight * snapshots since the clients had them right) while bytes are
#   left, and at least MIN_CHOSEN of them past the budget if need be (the players' own shots near
#   a player weigh the most: they take turns in these);
# - moving ones MAX_AGE snapshots after the clients last had them right, and the oldest until an
#   eighth of the moving ones (first tier aside) is sent, before the priority picks, so that the
#   MAX_AGE ones do not come due together, past the budget if need be;
# - old-style rest confirmations while bytes are left.
# BattleHost._list_entities sorts the entities into the lists (per entity, without calls),
# choose() and fit() pick from them, decide() engages and releases.

const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const SnapshotEvents := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot_events.gd"
)
const FxCodec := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_codec.gd")
# Three packets of about 1200 B with the events. 2400 B cannot hold once the listing alone (about
# 1.5 B an entity) and the positions that keep every entity within MAX_AGE need more.
const BUDGET_BYTES := 3400
const RELEASE := 0.9
# After a release, every position for this many snapshots: clients get equal ones of an entity
# that stopped while it was not sent, and stop moving it on.
const REST_RESEND := 4
const MAX_AGE := 8  # snapshots between two positions of a moving entity, at most
const MIN_CHOSEN := 64  # positions by priority in every snapshot, past the budget if need be
const POSITION_BYTES := 4
# var2bytes of [message type, PoolByteArray] around the encoded snapshot, without the padding of
# its bytes to a multiple of 4.
const WIRE_OVERHEAD := 24
const NEAR := 400.0  # px to a player: first for a position (projectiles), and weighs more
const FAR := 1100.0  # px to every player: weighs less
const KIND_FIRST := 4.0  # the players' shots and bosses
const KIND_HOSTILE := 2.0  # enemies and their shots
const KIND_OTHER := 1.0
const NEAR_FACTOR := 4.0
const FAR_FACTOR := 0.25
const SPEED_UNIT := 20.0  # wire units (1/POS_SCALE px) a snapshot that weigh 1: 300 px/s
const MIN_SPEED := 0.25
const MAX_SPEED := 2.0
# Sort keys: priority (fixed point) << 26 | a tie-break that turns with the snapshot count << 13 |
# the entity's index (Snapshot.MAX_ENTITIES: 13 bits).
const PRIORITY_SCALE := 64.0
const MAX_PRIORITY := (1 << 30) - 1
const PRIORITY_SHIFT := 26
const TURN_SHIFT := 13
const INDEX_MASK := (1 << TURN_SHIFT) - 1
const MIN_KEYS := 16
const MIN_THRESHOLD := 0.25

var engaged := false
var engaged_at := -1  # snapshot count: records not sent since get what clients have from X / Y
var resend_until := -1  # snapshot count: after a release every position goes out until then
var players_at := []  # Vector2 of every player
var others := []  # sort keys of the moving entities that are not forced
var ages := []  # snapshots since the clients had it right -> indices of the others
var waiting := 0  # moving entities below the threshold: no sort key
# Priority the others need for a sort key, so that the sort holds about what can be sent: 0 after
# a snapshot that had bytes left.
var threshold := 0.0
var spares := []  # indices of positions sent only if bytes are left (old-style rest confirmations)
var due := []  # indices of moving entities sent past the budget to keep them within MAX_AGE
var wanted := 0  # positions a snapshot without the budget would carry
# Of the last snapshot (host report, tests): positions sent, of which forced (sent whatever the
# budget), chosen by priority and due for their age (forced), the oldest a moving entity's
# position was (snapshots), its bytes without the events as counted here (-1: not counted), and
# whether the budget was engaged.
var stats := {
	"sent": 0, "forced": 0, "chosen": 0, "due": 0, "oldest": 0, "bytes": 0, "engaged": false
}
var _extras := 0  # bytes of the looks, angles and FX of the last snapshot: this one's guess


func _init() -> void:
	for _i in MAX_AGE:
		ages.append([])


func begin(players: Array) -> void:
	others.clear()
	for list in ages:
		list.clear()
	spares.clear()
	due.clear()
	waiting = 0
	wanted = 0
	players_at.clear()
	for entry in players:
		players_at.append(entry[Snapshot.PlayerField.POSITION])


# kind: KIND_*; near: squared px to the nearest player; moved: wire units a snapshot.
static func weight(kind: float, near: float, moved: float) -> float:
	if near <= NEAR * NEAR:
		kind *= NEAR_FACTOR
	elif near > FAR * FAR:
		kind *= FAR_FACTOR
	return kind * clamp(moved / SPEED_UNIT, MIN_SPEED, MAX_SPEED)


# Adds to `due` the oldest others until an eighth of the moving ones (first tier aside) goes out,
# whatever the priority picks: these are mostly young (the players' shots near a player). Returns
# the indices chosen by priority (most urgent first, then rest confirmations): while room (budget
# bytes left after the forced positions) lasts, and at least MIN_CHOSEN. When the threshold left
# too few with a sort key for that, the oldest of the others make up the rest.
func choose(room: int) -> Array:
	var moving: int = others.size() + waiting + due.size()
	var short: int = int(ceil(moving / float(MAX_AGE))) - due.size()
	var taken := {}
	for age in range(MAX_AGE - 1, 0, -1):
		if short <= 0:
			break
		for index in ages[age]:
			if short <= 0:
				break
			due.append(index)
			taken[index] = true
			short -= 1
	var oldest := taken.size()
	room -= due.size() * POSITION_BYTES
	var chosen := []
	if not others.empty():
		others.sort()
		for k in range(others.size() - 1, -1, -1):
			if room < POSITION_BYTES and chosen.size() >= MIN_CHOSEN:
				break
			var index: int = others[k] & INDEX_MASK
			if not taken.has(index):
				chosen.append(index)
				taken[index] = true
				room -= POSITION_BYTES
	var keyed := chosen.size()
	if waiting > 0 and (room >= POSITION_BYTES or keyed < MIN_CHOSEN):
		threshold = 0.0
		for age in range(MAX_AGE - 1, 0, -1):
			for index in ages[age]:
				if room < POSITION_BYTES and chosen.size() >= MIN_CHOSEN:
					break
				if not taken.has(index):
					chosen.append(index)
					taken[index] = true
					room -= POSITION_BYTES
	elif others.size() > 2 * keyed + oldest + MIN_KEYS:
		threshold = max(threshold * 1.25, MIN_THRESHOLD)
	for index in spares:
		if room < POSITION_BYTES:
			break
		chosen.append(index)
		room -= POSITION_BYTES
	return chosen


# The looks, angles and FX are known now: if the guess of their bytes was short, the last chosen
# positions (the least urgent) wait for the next snapshot, down to MIN_CHOSEN. Returns them, taken
# out of chosen.
func fit(base: int, view: Dictionary, forced: int, chosen: Array, budget: int) -> Array:
	var extras := extra_bytes(view.looks, view.angles, view.fx)
	_extras = extras
	var events := events_bytes(view.events)
	var positions: int = forced + chosen.size()
	var bytes := wire_bytes(base + extras + positions * POSITION_BYTES, events)
	var dropped := []
	while bytes > budget and chosen.size() > MIN_CHOSEN:
		dropped.append(chosen.pop_back())
		positions -= 1
		bytes = wire_bytes(base + extras + positions * POSITION_BYTES, events)
	stats.bytes = bytes
	stats.forced = forced
	stats.chosen = chosen.size()
	stats.sent = positions
	stats.due = due.size()
	return dropped


# After a snapshot: engaged for the next one or not. body: the encoded snapshot; base: its bytes
# without positions, looks, angles and FX (engaged only).
func decide(count: int, budget: int, body: PoolByteArray, events: Array, base: int) -> void:
	stats.engaged = engaged
	if not engaged:
		stats.forced = 0
		stats.chosen = 0
		stats.oldest = 0
		stats.bytes = -1  # not counted
		# Not while it resends after letting go; the events only counted when they could matter.
		if budget <= 0 or count + 1 < resend_until or body.size() + WIRE_OVERHEAD + 3 <= budget:
			return
		var events_size := events_bytes(events)
		stats.bytes = wire_bytes(body.size() + WIRE_OVERHEAD - events_size, events_size)
		if stats.bytes > budget:
			engaged = true
			engaged_at = count + 1
		return
	var unbudgeted: int = base + _extras + wanted * POSITION_BYTES
	if budget <= 0 or unbudgeted < budget * RELEASE:
		engaged = false
		resend_until = count + 1 + REST_RESEND
		threshold = 0.0


# What the clients have of the entities whose position goes out (records: BattleHost.Rec, layout:
# BattleHost.SENT_LAYOUT): the speed they move one on at (wire units a snapshot, -1 after its first
# position), and how old the oldest such position was.
func note_sent(entries: Array, lists: Array, count: int, layout: Array) -> void:
	var x_at: int = layout[0]
	var y_at: int = layout[1]
	var sent_x: int = layout[2]
	var sent_y: int = layout[3]
	var sent_at: int = layout[4]
	var sent_speed: int = layout[5]
	var synced: int = layout[6]
	var oldest := 0
	for list in lists:
		for index in list:
			var record: Array = entries[index]
			var x: int = record[x_at]
			var y: int = record[y_at]
			var at: int = record[sent_at]
			var speed := -1.0
			if at >= 0:
				var moved: int = abs(x - record[sent_x]) + abs(y - record[sent_y])
				speed = moved / float(max(1, count - at))
				oldest = int(max(oldest, count - record[synced]))
			record[sent_x] = x
			record[sent_y] = y
			record[sent_at] = count
			record[synced] = count
			record[sent_speed] = speed
	stats.oldest = oldest


# On the wire without the events: bytes (with WIRE_OVERHEAD) plus the padding of the encoded
# snapshot, events included, to a multiple of 4.
static func wire_bytes(bytes: int, events: int) -> int:
	return bytes + (4 - (bytes - WIRE_OVERHEAD + events) % 4) % 4


# At most a quarter of the budget: after a snapshot of many new entities (all with their angles)
# the next would leave no room. fit() takes back what this guess makes too much.
func guess_extras(budget: int) -> int:
	return int(min(_extras, budget / 4))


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


# The events section as Snapshot.encode writes it.
static func events_bytes(events: Array) -> int:
	var buf := StreamPeerBuffer.new()
	buf.put_u8(events.size())
	var seq := 0
	for event in events:
		SnapshotEvents._put_event(buf, event, seq)
		seq = Snapshot.number_seq(event, seq)
	return buf.get_size()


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
