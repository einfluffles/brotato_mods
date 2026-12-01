extends Reference
# Suite snapshot_budget: the host's position budget (sync/snapshot_budget.gd) and how a client
# moves an entity on between its positions (sync/entity_mirror.gd).
# - a host battle under a full budget: every moving entity is sent within MAX_AGE snapshots, a
#   boss and the projectiles near a player are in every snapshot, the snapshot keeps to the budget
#   without its events; replayed on a client, a shot at 300 px/s stays within 16 px of the host's
#   path, and a damage number finds an entity whose position the last snapshot left out
# - with room for every position (as at 200 entities), every moving entity is sent every time and
#   the bytes are those of the host without a budget
# - the client's motion on its own: a walker at 300 px/s sent every MAX_AGE snapshots

const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const SnapshotBudget := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot_budget.gd"
)
const EntityMirror := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/entity_mirror.gd"
)
const SnapshotEvents := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot_events.gd"
)
const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const PuppetEntity := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/puppet_entity.gd"
)
const SnapshotTests := preload("res://mods-unpacked/einfluffles-TogetherTests/snapshot_tests.gd")
const SHOT := "res://projectiles/bullet_enemy/enemy_projectile.tscn"
const BOSS := "res://entities/units/enemies/jungle/bosses/brachiosaurus/brachiosaurus.tscn"
const FAR_SHOTS := 300
const NEAR_SHOTS := 4
const SPEED := 10.0  # px a snapshot: 300 px/s
const SNAPSHOTS := 40
const FULL_BUDGET := 1200  # B: room for a few dozen positions besides the listing
const ROOMY := 150  # moving entities that all fit into the default budget
const PATH_TOLERANCE := 16.0  # px
const RENDER_DELAY_MSEC := 100.0

var _t: Node
var _shots := []  # [node, velocity a snapshot]


func _init(test_mod: Node) -> void:
	_t = test_mod


func run(together: Node):
	_test_motion()
	yield(_test_full_budget(together), "completed")
	yield(_test_roomy(together), "completed")


# A walker at 300 px/s, its position sent in its first two snapshots (the host's rule for a new
# entity) and then every MAX_AGE snapshots, rendered RENDER_DELAY_MSEC
# behind the newest snapshot: within PATH_TOLERANCE of the host's path at every render time.
# Holding the last position until the next one (the client before the budget) is not.
func _test_motion() -> void:
	var cache := {}
	var step := 1000.0 / 30.0
	var velocity := Vector2(SPEED / step, 0).rotated(0.6)  # px per msec
	var worst := 0.0
	var held_worst := 0.0
	var held := Vector2.ZERO
	var samples := 0
	for n in 4 * SnapshotBudget.MAX_AGE + 1:
		var t := int(round(n * step))
		var sent: bool = n == 1 or n % SnapshotBudget.MAX_AGE == 0  # as the host sends a new one
		var view := {
			"t": t, "players": [], "ids": PoolIntArray([7]), "types": PoolIntArray([0]),
			"positions": PoolVector2Array([velocity * t if sent else Vector2.ZERO]),
			"flags": Snapshot.pack_flags([0 if sent else Snapshot.FLAG_REST]), "poses": {},
		}
		Snapshot.resolve(view, cache)
		if sent:
			held = velocity * t
		var rt := t - RENDER_DELAY_MSEC
		while rt < t - RENDER_DELAY_MSEC + step and rt > 0:
			var motion: Array = EntityMirror._motion(cache.tracks[7], rt)
			var at: Vector2 = motion[0] + motion[1] * clamp(rt - motion[2], 0.0, motion[4])
			worst = max(worst, at.distance_to(velocity * rt))
			held_worst = max(held_worst, held.distance_to(velocity * rt))
			samples += 1
			rt += 4.0
	_t._check(
		samples > 100 and worst <= PATH_TOLERANCE,
		"a walker at 300 px/s sent every %d snapshots stays within %d px of its path (%.1f px)"
		% [SnapshotBudget.MAX_AGE, PATH_TOLERANCE, worst]
	)
	_t._check(
		held_worst > PATH_TOLERANCE,
		"holding its last position would not (%.1f px behind)" % held_worst
	)


func _test_full_budget(together: Node):
	var host: Node = together.battle_host
	var client: Node = together.battle_client
	var main: Node = yield(_battle(host), "completed")
	var budget: int = host.position_budget
	host.position_budget = FULL_BUDGET
	var player: Vector2 = main._players[0].global_position
	var zone: Rect2 = ZoneService.get_current_zone_rect()
	var far := []
	for i in FAR_SHOTS:
		var at := zone.position + Vector2(60 + (i % 10) * 25, 80 + (i / 10) * 12)
		far.append(_shoot(main, at, Vector2(0, SPEED)))
	var near := []
	for i in NEAR_SHOTS:
		var offset := Vector2(150, 0).rotated(i * TAU / NEAR_SHOTS)
		var across := offset.rotated(PI / 2).normalized() * SPEED / 2.0
		near.append(_shoot(main, player + offset, across))
	var boss: Node = _t._spawn_on_host(
		main._entity_spawner, BOSS, EntityType.BOSS, player + Vector2(250, 0)
	)
	boss.propagate_call("set_physics_process", [false])
	_shots.append([boss, Vector2(0, SPEED / 2.0)])
	var start: Dictionary = bytes2var(var2bytes(host._battle_start_body()), false)
	var recorded := []
	var paths := {}  # net id -> [[t, position]]: the host's
	var counted := []
	for _n in SNAPSHOTS:
		yield(_t.get_tree().create_timer(1.0 / 30.0), "timeout")
		for shot in _shots:
			shot[0].global_position += shot[1]
		var message: Array = host._build_snapshot()
		recorded.append(bytes2var(var2bytes(message), false))
		counted.append(host._budget.stats.bytes)
		var t: int = Snapshot.parse(message[1]).t
		for node in far.slice(0, 9):
			var id: int = node.get_meta(host.NET_ID_META)
			if not paths.has(id):
				paths[id] = []
			paths[id].append([t, node.global_position])
	var ids := {"far": [], "near": [], "boss": boss.get_meta(host.NET_ID_META)}
	for node in far:
		ids.far.append(node.get_meta(host.NET_ID_META))
	for node in near:
		ids.near.append(node.get_meta(host.NET_ID_META))
	start.types = {}
	for path in host._types:
		start.types[host._types[path]] = path
	host._end_battle()
	host.position_budget = budget
	_check_host(recorded, ids, counted)
	yield(_replay(client, start, recorded, paths, ids), "completed")
	_clear(host)


func _check_host(recorded: Array, ids: Dictionary, counted: Array) -> void:
	var last_sent := {}
	var worst_gap := 0
	var sent_far := 0
	var every := {"near": true, "boss": true}
	var over := 0
	for n in recorded.size():
		var snap := Snapshot.parse(recorded[n][1])
		var bytes: int = var2bytes(recorded[n]).size() - _events_bytes(snap.events)
		over += 1 if bytes > FULL_BUDGET and n > 1 else 0  # 0, 1: every shot's first two
		for id in ids.far:
			var i := Snapshot.index_of(snap, id)
			if i >= 0 and not Snapshot.get_flags(snap.flags, i) & Snapshot.FLAG_REST:
				worst_gap = int(max(worst_gap, n - last_sent.get(id, n)))
				last_sent[id] = n
				sent_far += 1 if n > 0 else 0
		for name in ["near", "boss"]:
			var list: Array = ids[name] if name == "near" else [ids.boss]
			for id in list:
				var i := Snapshot.index_of(snap, id)
				every[name] = (
					every[name] and i >= 0 and not Snapshot.get_flags(snap.flags, i) & Snapshot.FLAG_REST
				)
	for id in ids.far:
		worst_gap = int(max(worst_gap, recorded.size() - 1 - last_sent.get(id, -99)))
	var share := sent_far / float(FAR_SHOTS * (recorded.size() - 1))
	_t._check(
		share < 0.5,
		"the budget is full: %.0f%% of the far shots' positions go out a snapshot" % (share * 100)
	)
	_t._check(
		worst_gap <= SnapshotBudget.MAX_AGE,
		"every moving shot is sent within %d snapshots (at most %d apart)"
		% [SnapshotBudget.MAX_AGE, worst_gap]
	)
	_t._check(every.boss, "the boss near a player is in every snapshot")
	_t._check(every.near, "the shots near a player are in every snapshot")
	_t._check(
		over == 0,
		"without its events no snapshot is over the budget of %d B (%d over; host counted %s B)"
		% [FULL_BUDGET, over, counted.slice(1, 4)]
	)


# The client in real time: the far shots it shows against the host's path at the render time.
func _replay(client: Node, start: Dictionary, recorded: Array, paths: Dictionary, ids: Dictionary):
	client._on_battle_start(start)
	yield(client, "battle_entered")
	var t0: int = Snapshot.parse(recorded[0][1]).t
	var replay_start := OS.get_ticks_msec()
	var worst := 0.0
	var frames := 0
	for msg in recorded:
		var snap := SnapshotTests.retimed(msg, recorded, replay_start)
		while OS.get_ticks_msec() < snap.t:
			yield(_t.get_tree(), "idle_frame")
			var errors := _path_errors(client, paths, client._mirror.render_t - replay_start + t0)
			for error in errors:
				worst = max(worst, error)
			frames += 1 if not errors.empty() else 0
		client._on_snapshot(snap)
	_t._check(
		frames > 10 and worst <= PATH_TOLERANCE,
		"on a client the shots at 300 px/s stay within %d px of the host's path (%.1f px, %d frames)"
		% [PATH_TOLERANCE, worst, frames]
	)
	var last := Snapshot.parse(recorded[-1][1])
	var resting := -1
	for id in ids.far:
		var i := Snapshot.index_of(last, id)
		if i >= 0 and Snapshot.get_flags(last.flags, i) & Snapshot.FLAG_REST:
			resting = id
			break
	_t._check(
		resting > 0 and client._damage_target(resting) == client._entities.get(resting),
		"a damage number finds a shot the last snapshot has no position of"
	)
	client._leave_battle()


func _path_errors(client: Node, paths: Dictionary, host_t: float) -> Array:
	var errors := []
	for id in paths:
		var node = client._entities.get(id)
		var path: Array = paths[id]
		if node == null or not is_instance_valid(node) or host_t < path[0][0]:
			continue
		for k in path.size() - 1:
			if path[k + 1][0] >= host_t:
				var share: float = (host_t - path[k][0]) / max(1, path[k + 1][0] - path[k][0])
				var at: Vector2 = path[k][1].linear_interpolate(path[k + 1][1], share)
				errors.append(node.global_position.distance_to(at))
				break
	return errors


# With room for every position: each moving entity is in every snapshot, and the snapshots are
# as large as without a budget.
func _test_roomy(together: Node):
	var host: Node = together.battle_host
	var main: Node = yield(_battle(host), "completed")
	var zone: Rect2 = ZoneService.get_current_zone_rect()
	var moving := []
	for i in ROOMY:
		var at := zone.position + Vector2(60 + (i % 10) * 25, 80 + (i / 10) * 12)
		moving.append(_shoot(main, at, Vector2(0, SPEED)))
	var budget: int = host.position_budget
	var sizes := {}
	var all_sent := true
	for limit in [0, budget]:
		host.position_budget = limit
		sizes[limit] = []
		for n in 12:
			yield(_t.get_tree().create_timer(1.0 / 30.0), "timeout")
			for shot in _shots:
				shot[0].global_position += shot[1]
			var message: Array = host._build_snapshot()
			var snap := Snapshot.parse(message[1])
			if n >= 3:  # a new shot's angle goes out with its first three snapshots
				sizes[limit].append(var2bytes(message).size() - _events_bytes(snap.events))
			for node in moving:
				var i := Snapshot.index_of(snap, node.get_meta(host.NET_ID_META))
				all_sent = all_sent and i >= 0 and not Snapshot.get_flags(snap.flags, i) & Snapshot.FLAG_REST
	host.position_budget = budget
	host._end_battle()
	_clear(host)
	_t._check(all_sent, "with room for every position each moving shot is in every snapshot")
	var plain := _mean(sizes[0])
	var budgeted := _mean(sizes[budget])
	_t._check(
		abs(budgeted - plain) <= plain * 0.02,
		"and a snapshot is as large as without a budget (%.0f B, %.0f B)" % [budgeted, plain]
	)


func _battle(host: Node):
	host.set_process(false)
	_t.get_tree().change_scene("res://main.tscn")
	yield(_t.get_tree(), "idle_frame")
	yield(_t.get_tree(), "idle_frame")
	var main: Node = _t.get_tree().current_scene
	for player in main._players:
		player._weapons_container.propagate_call("set_physics_process", [false])
		player._weapons_container.propagate_call("set_process", [false])
	host._start_battle(main)
	_shots = []
	return main


func _shoot(main: Node, at: Vector2, velocity: Vector2) -> Node2D:
	var node: Node2D = load(SHOT).instance()
	main._enemy_projectiles.add_child(node)
	PuppetEntity.puppetize(node)
	node.global_position = at
	node.rotation = velocity.angle()
	_shots.append([node, velocity])
	return node


func _clear(host: Node) -> void:
	_shots = []
	Puppet.set_active(false)
	host.set_process(true)


static func _events_bytes(events: Array) -> int:
	var buf := StreamPeerBuffer.new()
	buf.put_u8(events.size())
	var seq := 0
	for event in events:
		SnapshotEvents._put_event(buf, event, seq)
		seq = Snapshot.number_seq(event, seq)
	return buf.get_size()


static func _mean(values: Array) -> float:
	var total := 0.0
	for value in values:
		total += value
	return total / max(1, values.size())
