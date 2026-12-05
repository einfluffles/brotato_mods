extends Reference
# Suite late_load: crowded late waves played by the real game on the host (three players with six
# pistols each, enemies chasing them, a bullet hell) and replayed on a client in real time.
# Prints what the snapshots cost on the wire and on both sides, past the first frames (they
# instance the whole crowd at once, as when joining mid-wave). Headless there is no rendering,
# and the times are always this machine's, so compare them with each other. Each wave is recorded
# twice in a row: with every position (position_budget 0, the host before sync/snapshot_budget.gd;
# the crowd's RECORDED_BYTES check uses this one) and with the budget, which is replayed.
#
# Cases:
# - "crowd 400": 400 enemies alive, nothing else added: the case recorded on 2026-11-21 (420
#   entities, 2.7 KB a snapshot, docs/implementation.md section 12). It checks that the harness
#   still measures what it did then.
# - "mix <n>": n entities in the mix of the late endless waves of the real sessions of 2026-11-29
#   (a two-player run to wave 41 with peaks of 1199 and 1275 entities on clients, a three-player
#   run in waves 42 to 48 with peaks of 1009 to 1171): enemies at the game's cap, gold at the
#   game's cap, a few turrets and landmines, and projectiles for the rest. In those runs most of
#   a late wave was projectiles: the cap holds enemies and gold, the projectiles grow. Not every
#   late run is like that: a third, two-player run in waves 38 to 45 peaked at 136 to 220. The
#   peaks are 10 s window peaks, not a sustained load.
#
# The mix, from those logs and the game's code:
# - enemies: EntitySpawner's cap, max_enemies * (1 + (players - 1) / 8), with endless waves'
#   max_enemies 100 * (1.25 + wave_index * 0.01) (ZoneService): 151 for two players in wave 41,
#   170 to 177 for three in waves 42 to 48. ENEMY_CAP lies between; this harness (three players,
#   wave 30) holds 165 to 167. Bytes per moving entity do not depend on its kind. Pistols kill
#   them and they are topped up, as kills of 20 to 40 a second (the session's damage meter) keep
#   spawns going.
# - gold: main.gd's MAX_GOLDS (more gold boosts a lying one), reached at that kill rate. It rests.
# - turrets and landmines: the damage meter's biggest hits came from turret items and landmines
#   among others. Their count is not logged: TURRETS and LANDMINES are a guess. They rest.
# - projectiles: the rest. The biggest hits were mostly the players' projectile items (ammosaurus,
#   alien eyes, rocket turrets, potato thrower, ghost scepter), so SHOT_SHARE of them are the
#   players', the others enemy bullets. Each flies straight and is pooled after its lifetime, like
#   the game's (new net ids all the time); their speed and lifetime are a guess too. The game's
#   own bullets are faster and shorter-lived (projectile_speed 3000, lifetime max_range / speed:
#   about 0.13 to 0.35 s for a pistol), so the id churn here is a lower bound.

const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const PuppetEntity := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/puppet_entity.gd"
)
const ClientReport := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/client_report.gd"
)
const SnapshotTests := preload("res://mods-unpacked/einfluffles-TogetherTests/snapshot_tests.gd")
const SnapshotEvents := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot_events.gd"
)
const SnapshotBudget := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot_budget.gd"
)
const PLAYERS := 3
const WEAPONS := 6
const WAVE := 30
const CROWD := 400  # enemies alive in the recorded case
const RECORDED_BYTES := 2700  # its snapshot size on 2026-11-21 (e6f9bc2)
const MIXES := [420, 800, 1300]  # entities
const ENEMY_CAP := 155
const GOLD_CAP := 50
const TURRETS := 6
const LANDMINES := 14
const SHOT_SHARE := 0.75  # of the projectiles, the players'
const ENEMY := "res://entities/units/enemies/crash_zone/basic/baby_alien/baby_alien.tscn"
const TURRET := "res://entities/structures/turret/turret.tscn"
const TURRET_EFFECT := "res://items/all/00_base_game/turret/turret_effect_1.tres"
const LANDMINE := "res://entities/structures/landmine/landmine.tscn"
const LANDMINE_EFFECT := "res://items/all/00_base_game/landmines/landmines_effect_1.tres"
const SHOTS := [  # [scene, player's, speed px/s, lifetime s]
	["res://projectiles/bullet/bullet_projectile.tscn", true, Vector2(1000, 2000), Vector2(.3, .8)],
	[
		"res://items/all/00_base_game/alien_eyes/alien_eye_projectile.tscn",
		true, Vector2(400, 600), Vector2(1.0, 2.0)
	],
	["res://projectiles/bullet_enemy/enemy_projectile.tscn", false, Vector2(300, 600), Vector2(1, 3)],
]
const BULLET_HELL := "res://projectiles/bullet_hells/BulletHell_Top_2.tscn"
const RECORD_MSEC := 5000
const SETTLE_MSEC := 1500  # the crowd closes in and the bullets come before recording
const PACKET_BYTES := 1200  # about what one UDP packet of Steam's carries
const SNAPSHOT_HZ := 30
const NEAR_SNAPSHOTS := 5  # BattleHost.WEIGH_EVERY + 1

var _t: Node
var _shots := []  # flying synthetic projectiles: [node, velocity, usec to pool it at]
var _spare := {}  # scene index -> pooled synthetic projectiles (out of the tree)
var _scenes := []


func _init(test_mod: Node) -> void:
	_t = test_mod


func run(together: Node):
	_build()
	for shot in SHOTS:
		_scenes.append(load(shot[0]))
	var host: Node = together.battle_host
	host.set_process(false)  # driven by hand: no Steam session, so it would end the battle
	var saved_hells: Array = ZoneService.bullets_hell
	ZoneService.bullets_hell = [load(BULLET_HELL)]  # also for the client's scene
	var cases := [{"name": "crowd %d" % CROWD, "enemies": CROWD, "entities": 0}]
	for entities in MIXES:
		cases.append({"name": "mix %d" % entities, "enemies": ENEMY_CAP, "entities": entities})
	var results := []
	var plain := []  # the same waves with every position (position_budget 0): the host before S2
	var budget: int = host.position_budget
	for spec in cases:
		var every: Dictionary = spec.duplicate()
		every.name += " every position"
		host.position_budget = 0
		var before: Dictionary = yield(_record(host, every), "completed")
		if spec.entities >= 800:  # the client's A/B where the budget engages
			var client_before: Dictionary = yield(
				_replay(together.battle_client, together.client_report, before), "completed"
			)
			before.result.merge(client_before)
		plain.append(before.result)
		host.position_budget = budget
		var recording: Dictionary = yield(_record(host, spec), "completed")
		var client: Dictionary = yield(
			_replay(together.battle_client, together.client_report, recording), "completed"
		)
		var result: Dictionary = recording.result
		result.merge(client)
		results.append(result)
	ZoneService.bullets_hell = saved_hells
	Puppet.set_active(false)
	host.set_process(true)
	RunData.invulnerable = false
	RunData.players_data[0].effects[Keys.bullet_hell_event_hash] = 0
	RunData.constant_projectile = 0
	_print_summary(results)
	_print_budget(plain, results)
	var replayed := true
	for result in results:
		replayed = replayed and result.snapshots > 0 and result.frames > 0
	_t._check(replayed, "the crowded waves are recorded and replayed")
	var bytes: float = plain[0].bytes
	_t._check(
		abs(bytes - RECORDED_BYTES) <= RECORDED_BYTES * 0.1,
		"the crowd of %d costs %d B a snapshot as recorded (%d B, within 10%%)"
		% [CROWD, bytes, RECORDED_BYTES]
	)
	for result in results.slice(1, results.size() - 1):
		_t._check(
			result.entities >= result.target * 0.85,
			"%s: the host has %d entities on average" % [result.name, result.entities]
		)
	# Past about 1000 entities the positions sent whatever the budget need more than it (the
	# listing of every entity, the first tier, MAX_AGE): the host's own choice keeps to it.
	for result in results:
		if result.engaged == 0:
			continue
		_t._check(
			result.wrong.empty(),
			(
				"%s: the host counts each snapshot's bytes without events as they go out and"
				+ " chooses none past %d B but its %d (engaged in %d) %s"
			)
			% [
				result.name, budget, SnapshotBudget.MIN_CHOSEN, result.engaged,
				result.wrong.slice(0, 3)
			]
		)
		_t._check(
			(
				result.first_seen > 0 and result.first_missed == 0 and result.shot_seen > 0
				and result.shot_age <= SnapshotBudget.MAX_AGE
			),
			(
				"%s: every enemy shot moving near a player (for %d snapshots) is in the snapshot"
				+ " (%d seen, %d missed); the players' own shots near one are at most %d snapshots"
				+ " old (%d seen, at most %d)"
			)
			% [
				result.name, NEAR_SNAPSHOTS, result.first_seen, result.first_missed,
				SnapshotBudget.MAX_AGE, result.shot_seen, result.shot_age
			]
		)
		var spread: Array = result.due.slice(2, result.due.size() - 1)  # 0, 1: engaging
		_t._check(
			not spread.empty() and spread.max() <= 2 * _mean(spread) + 32,
			"%s: the positions forced for their age spread over the snapshots (%s)"
			% [result.name, _spread(spread)]
		)
	for result in results:
		_t._check(
			result.oldest <= SnapshotBudget.MAX_AGE,
			"%s: a moving entity's position is at most %d snapshots old (%d)"
			% [result.name, SnapshotBudget.MAX_AGE, result.oldest]
		)


# The host's snapshots of a wave with spec.enemies alive (topped up as the pistols kill them)
# and, for a mix, gold, turrets, landmines and projectiles up to spec.entities.
func _record(host: Node, spec: Dictionary):
	var tree: SceneTree = _t.get_tree()
	tree.change_scene("res://main.tscn")
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	var main: Node = tree.current_scene
	host._start_battle(main)
	if spec.entities > 0:
		var center := _center(ZoneService.get_current_zone_rect())
		for i in TURRETS:
			var at := center + Vector2(320, 0).rotated(i * TAU / TURRETS)
			_t._spawn_on_host(
				main._entity_spawner, TURRET, EntityType.STRUCTURE, at, load(TURRET_EFFECT)
			)
	_top_up(main, spec)
	var snapshots := []
	var build_usec := []
	var oldest := 0  # snapshots since the last position of a moving entity, when sent again
	var near := {}  # net id -> [snapshots a projectile has moved near a player, its position]
	var budget := {
		"engaged": 0, "wrong": [], "first_seen": 0, "first_missed": 0, "shot_seen": 0,
		"shot_age": 0, "due": [], "sent_at": {}
	}
	var frames := []  # the host's whole frames
	var harness := []  # of which the top-ups and flights of this suite, per snapshot
	var mix := {"enemies": [], "projectiles": [], "gold": [], "structures": []}
	var t0 := OS.get_ticks_usec()
	var last := t0
	var due := t0
	while last - t0 < (SETTLE_MSEC + RECORD_MSEC) * 1000:
		yield(tree, "idle_frame")
		var now := OS.get_ticks_usec()
		var recording := now - t0 >= SETTLE_MSEC * 1000
		if recording:
			frames.append(now - last)
		last = now
		if now < due:
			continue
		due = max(due + 1000000 / SNAPSHOT_HZ, now)
		_fly()
		_top_up(main, spec)
		if not recording:
			host._build_snapshot()  # recorded from a running stream on, not from the wave's first
			continue
		harness.append(OS.get_ticks_usec() - now)
		_count(main, mix)
		var started := OS.get_ticks_usec()
		var message: Array = host._build_snapshot()
		build_usec.append(OS.get_ticks_usec() - started)
		snapshots.append(bytes2var(var2bytes(message), false))
		oldest = int(max(oldest, host._budget.stats.oldest))
		_check_budget(main, host, message, near, budget)
	var start: Dictionary = bytes2var(var2bytes(host._battle_start_body()), false)
	start.types = {}
	for path in host._types:
		start.types[host._types[path]] = path
	start.you = 1
	host._end_battle()
	_pool_all()
	var result := _print_wire(spec, snapshots, build_usec)
	for kind in mix:
		result[kind] = _mean(mix[kind])
	print(
		"  info:   host has %.0f enemies, %.0f projectiles, %.0f gold, %.0f structures"
		% [result.enemies, result.projectiles, result.gold, result.structures]
	)
	print(
		"  info:   host frames: %s ms; this suite's top-ups and flights: %s ms a snapshot"
		% [_spread(frames, 1000.0), _spread(harness, 1000.0)]
	)
	result.build = _mean(build_usec) / 1000.0
	result.build_p95 = _percentile(build_usec, 0.95) / 1000.0
	result.oldest = oldest
	result.merge(budget)
	return {"start": start, "snapshots": snapshots, "result": result}


func _top_up(main: Node, spec: Dictionary) -> void:
	var zone: Rect2 = ZoneService.get_current_zone_rect()
	var spawner = main._entity_spawner
	for _i in spec.enemies - spawner.enemies.size():
		var at := zone.position + Vector2(randf() * zone.size.x, randf() * zone.size.y)
		_t._spawn_on_host(spawner, ENEMY, EntityType.ENEMY, at)
	if spec.entities <= 0:
		return
	var golds: int = main._active_golds.size()
	if golds < GOLD_CAP:
		main.spawn_gold(GOLD_CAP - golds, _center(zone), int(zone.size.x / 2))
	var structures: int = spawner.structures.size()
	for _i in TURRETS + LANDMINES - structures:
		var at := zone.position + Vector2(randf() * zone.size.x, randf() * zone.size.y)
		_t._spawn_on_host(spawner, LANDMINE, EntityType.STRUCTURE, at, load(LANDMINE_EFFECT))
	var others: int = spawner.enemies.size() + golds + structures + spawner.bosses.size()
	var projectiles := _projectiles(main)
	for _i in spec.entities - others - projectiles:
		_shoot(main, zone)


func _projectiles(main: Node) -> int:
	var count := 0
	for container in [main._player_projectiles, main._enemy_projectiles]:
		if is_instance_valid(container):
			for child in container.get_children():
				count += 1 if child is Projectile else 0
	return count


static func _center(rect: Rect2) -> Vector2:
	return rect.position + rect.size / 2.0


# A synthetic projectile: a pooled or new one of SHOTS, puppetized (no physics, it hits
# nothing), flying straight from a player (the players') or an enemy (the others), part of its
# lifetime already gone, so a top-up does not make them all live and die together.
func _shoot(main: Node, zone: Rect2) -> void:
	var player_shot := randf() < SHOT_SHARE
	var kinds := []
	for i in SHOTS.size():
		if SHOTS[i][1] == player_shot:
			kinds.append(i)
	var kind: int = kinds[randi() % kinds.size()]
	var shot: Array = SHOTS[kind]
	var spare: Array = _spare.get(kind, [])
	var node: Node2D = spare.pop_back() if not spare.empty() else null
	if node == null:
		node = _scenes[kind].instance()
		node.set_meta("late_load_kind", kind)
	var container: Node = main._player_projectiles if player_shot else main._enemy_projectiles
	if not is_instance_valid(container):
		node.free()
		return
	container.add_child(node)
	PuppetEntity.puppetize(node)
	var players: Array = main._players
	var enemies: Array = main._entity_spawner.enemies
	var from := _center(zone)
	if player_shot and not players.empty():
		from = players[randi() % players.size()].global_position
	elif not enemies.empty():
		from = enemies[randi() % enemies.size()].global_position
	var direction := Vector2.RIGHT.rotated(randf() * TAU)
	var velocity := direction * rand_range(shot[2].x, shot[2].y)
	var lifetime := rand_range(shot[3].x, shot[3].y)
	var ticks: int = max(1, round(lifetime * SNAPSHOT_HZ))
	var age := randi() % ticks
	node.global_position = from + velocity * age / SNAPSHOT_HZ
	node.rotation = direction.angle()
	_shots.append([node, velocity / SNAPSHOT_HZ, ticks - age])


# Moves the synthetic projectiles by one snapshot interval, whatever the time between two
# snapshots here (headless, the game itself makes the host's frames far longer than a real
# host's): the projectiles that are new or gone in a snapshot are those of a host at
# SNAPSHOT_HZ. Pools those at the end of their lifetime or out of the zone, as the game pools its
# projectiles (out of the tree).
func _fly() -> void:
	var zone: Rect2 = ZoneService.get_current_zone_rect().grow(200)
	var flying := []
	for shot in _shots:
		var node: Node2D = shot[0]
		if not is_instance_valid(node):
			continue
		node.global_position += shot[1]
		shot[2] -= 1
		if shot[2] > 0 and zone.has_point(node.global_position):
			flying.append(shot)
		else:
			_pool(node)
	_shots = flying


func _pool(node: Node2D) -> void:
	var parent := node.get_parent()
	if parent != null:
		parent.remove_child(node)
	var kind: int = node.get_meta("late_load_kind")
	if not _spare.has(kind):
		_spare[kind] = []
	_spare[kind].append(node)


func _pool_all() -> void:
	for shot in _shots:
		if is_instance_valid(shot[0]):
			_pool(shot[0])
	_shots = []
	for kind in _spare:
		for node in _spare[kind]:
			node.free()
	_spare = {}


func _count(main: Node, mix: Dictionary) -> void:
	var spawner = main._entity_spawner
	mix.enemies.append(spawner.enemies.size() + spawner.bosses.size())
	mix.projectiles.append(_projectiles(main))
	mix.gold.append(main._active_golds.size())
	mix.structures.append(spawner.structures.size())


func _build() -> void:
	CoopService.clear_coop_players()
	for i in PLAYERS:
		CoopService.connected_players.push_back([i, CoopService.PlayerType.GAMEPAD_XBOX])
	RunData.reset()
	RunData.set_coop_run(true)
	RunData.set_player_count(PLAYERS)
	var pistol = _t._find_by_id(ItemService.weapons, "weapon_pistol_1")
	for p in PLAYERS:
		RunData.add_character(ItemService.characters[p], p)
		for _w in WEAPONS:
			RunData.add_weapon(pistol, p)
	RunData.current_wave = WAVE
	RunData.is_endless_run = true
	RunData.invulnerable = true  # the wave would end the run before it is recorded
	RunData.constant_projectile = 2
	RunData.players_data[0].effects[Keys.bullet_hell_event_hash] = 1


func _print_wire(spec: Dictionary, snapshots: Array, build_usec: Array) -> Dictionary:
	var sizes := []
	var without := []  # without the events: what the host's budget covers
	var entities := []
	var moving := []
	var events := []
	var poses := []
	var angles := []
	for msg in snapshots:
		sizes.append(var2bytes(msg).size())
		var snap := Snapshot.parse(msg[1])
		without.append(sizes[-1] - SnapshotBudget.events_bytes(snap.events))
		entities.append(snap.ids.size())
		var flags: PoolByteArray = snap.flags
		var resting := 0
		for i in snap.ids.size():
			var bit: int = i * Snapshot.FLAG_BITS
			resting += 1 if (flags[bit >> 3] >> (bit & 7)) & Snapshot.FLAG_REST else 0
		moving.append(snap.ids.size() - resting)
		events.append(snap.events.size())
		poses.append(snap.poses.size())
		angles.append(snap.get("angles", {}).size())
	var over := 0
	var packets := 0
	for size in sizes:
		over += 1 if size > PACKET_BYTES else 0
		packets += int(ceil(size / float(PACKET_BYTES)))
	var count: int = max(1, sizes.size())
	print(
		(
			"  info: %s: %d snapshots of %s entities (%s moving, %s posed, %s angles,"
			+ " %s events): %s B, %.1f KB/s per client; %d over %d B, %.1f packets each"
		)
		% [
			spec.name, sizes.size(), _spread(entities), _spread(moving), _spread(poses),
			_spread(angles), _spread(events), _spread(sizes), _mean(sizes) * 30.0 / 1024.0, over,
			PACKET_BYTES, packets / float(count)
		]
	)
	print("  info:   host builds a snapshot in %s ms" % _spread(build_usec, 1000.0))
	print("  info:   without the events: %s B" % _spread(without))
	return {
		"name": spec.name,
		"target": spec.entities if spec.entities > 0 else spec.enemies,
		"snapshots": sizes.size(),
		"entities": _mean(entities),
		"resting": 1.0 - _mean(moving) / max(1.0, _mean(entities)),
		"bytes": _mean(sizes),
		"bytes_p95": _percentile(sizes, 0.95),
		"without": _mean(without),
		"without_max": without.max() if not without.empty() else 0,
		"packets": packets / float(count),
	}


# The recording on the client, in real time; returns the client's costs.
func _replay(client: Node, report: Node, recording: Dictionary):
	var tree: SceneTree = _t.get_tree()
	var snapshots: Array = recording.snapshots
	var snaps := []
	for msg in snapshots:
		snaps.append(SnapshotTests.retimed(msg, snapshots, 0))
	report.test_client = true
	report.sent.clear()
	client._on_battle_start(recording.start)
	yield(client, "battle_entered")
	client.set_process(false)  # run below, timed per frame
	yield(tree, "idle_frame")
	var frames := []
	var taking := []
	var whole := []  # the client's whole frames
	var phases := [0, 0, 0, 0]
	var replay_start := OS.get_ticks_msec()
	var next := 0
	var last_usec := OS.get_ticks_usec()
	var last_start := last_usec
	while OS.get_ticks_msec() < replay_start + RECORD_MSEC:
		yield(tree, "idle_frame")
		while next < snaps.size() and replay_start + snaps[next].t <= OS.get_ticks_msec():
			var snap: Dictionary = snaps[next]
			snap.t += replay_start
			var started := OS.get_ticks_usec()
			client._on_snapshot(snap)
			taking.append(OS.get_ticks_usec() - started)
			next += 1
		var before: Array = report._phases.duplicate()
		var started := OS.get_ticks_usec()
		whole.append(started - last_start)
		last_start = started
		client._process((started - last_usec) / 1000000.0)
		frames.append(OS.get_ticks_usec() - started)
		last_usec = OS.get_ticks_usec()
		for i in min(phases.size(), before.size()) if frames.size() > 2 else 0:
			phases[i] += report._phases[i] - before[i]
	client.set_process(true)
	report.test_client = false
	report.sent.clear()
	var entities: int = client._entities.size()
	client._leave_battle()
	var parse := []
	for msg in snapshots.slice(0, min(29, snapshots.size() - 1)):
		var started := OS.get_ticks_usec()
		Snapshot.parse(msg[1])
		parse.append(OS.get_ticks_usec() - started)
	var parts := []
	for i in phases.size():
		var per_frame: float = phases[i] / 1000.0 / max(1, frames.size() - 2)
		parts.append("%s %.2f" % [ClientReport.PHASE_NAMES[i], per_frame])
	var steady: Array = frames.slice(2, frames.size() - 1) if frames.size() > 3 else frames
	print(
		(
			"  info:   client mirrors %d entities in %s ms per frame (%d frames; %s), takes a"
			+ " snapshot in %s ms after parsing it in %s ms"
		)
		% [
			entities, _spread(steady, 1000.0), frames.size(), PoolStringArray(parts).join(", "),
			_spread(taking, 1000.0), _spread(parse, 1000.0)
		]
	)
	print("  info:   client frames: %s ms" % _spread(whole.slice(2, whole.size() - 1), 1000.0))
	return {
		"frames": frames.size(),
		"mirror": _mean(steady) / 1000.0,
		"mirror_p95": _percentile(steady, 0.95) / 1000.0,
		"take": _mean(taking) / 1000.0,
		"parse": _mean(parse) / 1000.0,
	}


# One table row per case, as docs/implementation.md section 12 records them. Snapshots a second:
# how many the host built (at most SNAPSHOT_HZ; fewer when the game's own frames are long), at
# that rate the client replays them.
func _print_summary(results: Array) -> void:
	print(
		"  info: late load | case | entities | resting | projectiles | bytes mean / p95 | packets"
		+ " | host build mean / p95 ms | snapshots a second | client mirror mean / p95 ms per"
		+ " frame | take ms | parse ms"
	)
	for r in results:
		print(
			(
				"  info: late load | %s | %.0f | %.0f%% | %.0f%% | %.0f / %d | %.1f | %.2f / %.2f"
				+ " | %.1f | %.2f / %.2f | %.2f | %.2f"
			)
			% [
				r.name, r.entities, r.resting * 100.0,
				r.projectiles * 100.0 / max(1.0, r.entities), r.bytes, r.bytes_p95, r.packets,
				r.build, r.build_p95, r.snapshots * 1000.0 / RECORD_MSEC, r.mirror, r.mirror_p95,
				r.take, r.parse
			]
		)


# With the budget engaged: the host's count of the bytes against the wire and its choice against
# the budget, the positions it forced for their age, and the projectiles that moved near a player
# for NEAR_SNAPSHOTS (the host weighs an entity again every 4th snapshot) against the snapshot:
# enemy shots in every one, the players' own never older than MAX_AGE.
func _check_budget(main: Node, host: Node, message: Array, near: Dictionary, budget: Dictionary):
	var stats: Dictionary = host._budget.stats
	var snap := Snapshot.parse(message[1])
	var players := []
	for player in main._players:
		players.append(player.global_position)
	var still_near := {}
	for container in [main._player_projectiles, main._enemy_projectiles]:
		if not is_instance_valid(container):
			continue
		for node in container.get_children():
			if not node is Projectile or not node.has_meta(host.NET_ID_META):
				continue
			var closest := INF
			for at in players:
				closest = min(closest, node.global_position.distance_to(at))
			if closest > SnapshotBudget.NEAR:
				continue
			var id: int = node.get_meta(host.NET_ID_META)
			var before: Array = near.get(id, [0, null])
			if before[1] == node.global_position:  # resting: clients have it where it is
				continue
			still_near[id] = [before[0] + 1, node.global_position]
			if not stats.engaged or still_near[id][0] < NEAR_SNAPSHOTS:
				continue
			var i := Snapshot.index_of(snap, id)
			var sent: bool = i >= 0 and not Snapshot.get_flags(snap.flags, i) & Snapshot.FLAG_REST
			if node is PlayerProjectile:  # ranked: never older than MAX_AGE
				budget.shot_seen += 1
				if sent:
					budget.sent_at[id] = host._snapshot_count
				var age: int = host._snapshot_count - budget.sent_at.get(id, host._snapshot_count)
				budget.shot_age = int(max(budget.shot_age, age))
			else:
				budget.first_seen += 1
				budget.first_missed += 0 if sent else 1
	near.clear()
	near.merge(still_near)
	if not stats.engaged:
		return
	budget.engaged += 1
	budget.due.append(stats.due)
	var wire: int = var2bytes(message).size() - SnapshotBudget.events_bytes(snap.events)
	var past: bool = wire > host.position_budget and stats.chosen > SnapshotBudget.MIN_CHOSEN
	if wire != stats.bytes or past:
		budget.wrong.append([wire, stats.bytes, stats.chosen])


# S2's A/B: each wave recorded with every position (the host before S2) and with the budget, one
# after the other in this run.
func _print_budget(plain: Array, budgeted: Array) -> void:
	print(
		"  info: late load budget | case | host build mean / p95 ms every position | with budget"
		+ " | ratio | bytes without events mean / max every position | with budget | oldest"
		+ " | client mirror mean ms per frame every position | with budget"
	)
	for i in budgeted.size():
		var a: Dictionary = plain[i]
		var b: Dictionary = budgeted[i]
		var ratio: float = b.build * 100.0 / max(0.001, a.build)
		var mirror: String = "%.2f" % a.mirror if a.has("mirror") else "-"
		print(
			(
				"  info: late load budget | %s | %.2f / %.2f | %.2f / %.2f | %.0f%% | %.0f / %d"
				+ " | %.0f / %d | %d | %s | %.2f"
			)
			% [
				b.name, a.build, a.build_p95, b.build, b.build_p95, ratio, a.without, a.without_max,
				b.without, b.without_max, b.oldest, mirror, b.mirror
			]
		)


# "mean / 95th percentile / max"
static func _spread(values: Array, scale := 1.0) -> String:
	if values.empty():
		return "-"
	var sorted := values.duplicate()
	sorted.sort()
	var p95 = _percentile(values, 0.95)
	if scale == 1.0:
		return "%d / %d / %d" % [round(_mean(values)), p95, sorted[-1]]
	return "%.2f / %.2f / %.2f" % [_mean(values) / scale, p95 / scale, sorted[-1] / scale]


static func _percentile(values: Array, share: float):
	if values.empty():
		return 0
	var sorted := values.duplicate()
	sorted.sort()
	return sorted[int(floor((sorted.size() - 1) * share))]


static func _mean(values: Array) -> float:
	var total := 0.0
	for value in values:
		total += value
	return total / max(1, values.size())
