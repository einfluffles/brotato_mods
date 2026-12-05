extends Reference
# The poacher mark, run by poacher_zone_tests.gd with its host and client: a kill in a hunting area
# (RunData.poacher_enemy_killed_in_zone) goes out as one EVENT_POACHER_MARK and nothing else does;
# the client shows the game's mark at the kill, its sound plays once, the owner's area flashes,
# and none of the gameplay runs there (no count, no bonus, no move).

const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const SnapshotTests := preload("res://mods-unpacked/einfluffles-TogetherTests/snapshot_tests.gd")
const FeedbackTests := preload("res://mods-unpacked/einfluffles-TogetherTests/feedback_tests.gd")

const MARK_SCENE := "res://entities/gpe/poacher_zone/poacher_mark.tscn"
const MARK_SOUND := "res://entities/gpe/poacher_zone/poacher_mark.wav"
const KILL_OFFSET := Vector2(40, -20)  # inside the area
const SHOW_SEC := 2.0  # at most, until the client fires the event
const MARK_SEC := 1.2  # the mark's "start" animation frees it after 1 s
const SIGNALS := ["poacher_enemy_killed_in_zone", "poacher_bonus_gained"]

var t: Node
var kill_at := Vector2.ZERO
var zone_owner := -1
var _signals := 0


func _init(test_mod: Node) -> void:
	t = test_mod


# Host, its battle running: msgs are the snapshots so far (one after a bonus move without a kill
# signal of its own). Returns the snapshot that carries the kill.
func host_kill(host: Node, main: Node, zone: Node, msgs: Array) -> Array:
	_wire()
	t._check(_marks_in(msgs).empty(), "no poacher mark event without a kill in an area")
	zone_owner = zone.player_index
	kill_at = zone.global_position + KILL_OFFSET
	RunData.emit_signal("poacher_enemy_killed_in_zone", zone_owner, kill_at)
	var gpe: Node = main.get("_gpe_container")
	t._check(
		marks(gpe).size() == 1 and zone.sprite.modulate.r > 1.5,
		"host: the game shows its mark and flashes the area (%d)" % marks(gpe).size()
	)
	var msg: Array = bytes2var(var2bytes(host._build_snapshot()), false)
	var sent := _marks_in([msg])
	t._check(
		(
			sent.size() == 1
			and sent[0][1] == zone_owner
			and sent[0][2].distance_to(kill_at) < 0.5
		),
		"host sends one poacher mark event, the owner and the kill's place (%s)" % [sent]
	)
	var sounds := 0
	for event in Snapshot.parse(msg[1]).events:
		sounds += int(event[0] == Snapshot.EVENT_SOUND and event[1] == host._types.get(MARK_SOUND))
	t._check(sounds == 0, "and no sound event for it (the mark plays its own)")
	var next: Array = bytes2var(var2bytes(host._build_snapshot()), false)
	t._check(_marks_in([next]).empty(), "once: the next snapshot has none")
	return msg


# Client, showing the host's areas: zone is the puppet of the area the kill was in, other one of
# another owner's.
func client_kill(client: Node, msg: Array, zone: Node, other: Node):
	var tree := t.get_tree()
	var cgpe: Node = client._main.get("_gpe_container")
	var stat: float = RunData.get_stat(Keys.stat_percent_damage_hash, zone_owner)
	var places := [zone.global_position, other.global_position]
	for name in SIGNALS:
		RunData.connect(name, self, "_on_signal")
	var snap := Snapshot.parse(msg[1])
	snap.t = OS.get_ticks_msec()
	client._on_snapshot(snap)
	yield(tree, "idle_frame")
	var waited := 0.0
	while marks(cgpe).empty() and waited < SHOW_SEC:
		yield(tree, "idle_frame")
		waited += tree.root.get_process_delta_time()
	var shown := marks(cgpe)
	var flash: float = zone.sprite.modulate.r
	t._check(
		shown.size() == 1 and shown[0].global_position.distance_to(kill_at) < 1.0,
		"client shows the game's poacher mark at the kill (%s)" % [shown]
	)
	if shown.size() != 1:
		_disconnect()
		return
	t._check(
		flash > 1.5 and is_equal_approx(other.sprite.modulate.r, 1.0),
		"and flashes the owner's area, not the other one (%.2f / %.2f)" % [
			flash, other.sprite.modulate.r
		]
	)
	yield(tree, "idle_frame")
	var audio: AudioStreamPlayer2D = shown[0].get_node("AudioStreamPlayer2D")
	t._check(
		audio.playing and audio.stream.resource_path == MARK_SOUND,
		"its sound plays, from the mark (%s)" % audio.playing
	)
	yield(tree.create_timer(MARK_SEC), "timeout")
	_disconnect()
	t._check(marks(cgpe).empty(), "the mark is gone when its animation ends")
	t._check(
		(
			_signals == 0
			and RunData.get_stat(Keys.stat_percent_damage_hash, zone_owner) == stat
			and zone.global_position == places[0]
			and other.global_position == places[1]
			and not zone.monitoring
		),
		"client runs none of the gameplay: no kill counted, no bonus, no move (%d)" % _signals
	)


# Round trip, size, and a player index no game has.
func _wire() -> void:
	var view: Dictionary = SnapshotTests.new(t).scenario(2, 12, 6, 4, 2, 2, 2, 1, true)
	var at := Vector2(100.5, -20.0)
	view.events = [[Snapshot.EVENT_POACHER_MARK, 3, at]]
	var bytes := Snapshot.encode(view)
	var events: Array = Snapshot.parse(bytes).get("events", [])
	view.events = []
	var empty := Snapshot.encode(view)
	t._check(
		(
			events.size() == 1
			and events[0][0] == Snapshot.EVENT_POACHER_MARK
			and events[0][1] == 3
			and events[0][2].distance_to(at) < 0.5
			and bytes.size() - empty.size() == 6
		),
		"a poacher mark event survives the wire in 6 B (%s, %d B)" % [
			events, bytes.size() - empty.size()
		]
	)
	var kind := Snapshot.EVENT_POACHER_MARK
	t._check(
		(
			Snapshot.parse(FeedbackTests._with_event(empty, [kind, 8, 0, 0, 0, 0])).empty()
			and Snapshot.parse(FeedbackTests._with_event(empty, [kind, 1, 0, 0])).empty()
			and not Snapshot.parse(FeedbackTests._with_event(empty, [kind, 1, 0, 0, 0, 0])).empty()
		),
		"rejected: a poacher mark of a player that cannot be, or cut short"
	)


func _on_signal(_player_index, _position) -> void:
	_signals += 1


func _disconnect() -> void:
	for name in SIGNALS:
		if RunData.is_connected(name, self, "_on_signal"):
			RunData.disconnect(name, self, "_on_signal")


static func marks(container: Node) -> Array:
	var found := []
	for child in container.get_children():
		if child.filename == MARK_SCENE and not child.is_queued_for_deletion():
			found.append(child)
	return found


static func _marks_in(msgs: Array) -> Array:
	var found := []
	for msg in msgs:
		for event in Snapshot.parse(msg[1]).events:
			if event[0] == Snapshot.EVENT_POACHER_MARK:
				found.append(event)
	return found
