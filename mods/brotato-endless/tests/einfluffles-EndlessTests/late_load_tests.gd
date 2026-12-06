extends Reference
# Suite late_load, opt-in (mod_main.gd's OPT_IN; about 2.5 min): what the rules drops and
# crates_and_percent_damage leave on the ground in a late endless wave, and what that costs
# brotato:together's snapshots. Waves 40 and 60, 2 and 4 players, every rule off and on, at two
# LEVELS. With brotato:together: tools/check.sh -s together,late_load mods/brotato-endless
#
# 1. The wave, played by the game's own code in main.tscn: WaveManager's groups, EntitySpawner's
#    queues and births, main's spawn_loot and spawn_gold. The wave timer runs on physics frames
#    and SPEED times faster, so every physics frame is one of the game's (1/60 s) and the spawner's
#    pace (one spawn per 3 frames, two when its queue is long) is the game's. Every enemy, boss and
#    tree dies in the first physics frame it is alive (killed by player 1): the most kills the
#    spawner allows, the enemy cap never reached. Nothing is picked up (the players' pickup areas
#    are off) until STOP_AT seconds are left: what the end of the wave finds on the ground.
#    Danger 5; the same random seed for rules off and on.
# 2. In that same scene, wave time frozen: enemies topped up to the game's cap for the wave and
#    players (EntitySpawner), the loot kept, and brotato:together's host builds a snapshot
#    SNAPSHOT_HZ times a second for RECORD_MSEC, as its late_load suite records them (no
#    projectiles: the rules add none).

const Settings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const MAIN := "res://main.tscn"
const TITLE := "res://ui/menus/title_screen/title_screen.tscn"
const ENEMY := "res://entities/units/enemies/crash_zone/basic/baby_alien/baby_alien.tscn"
const WAVES := [40, 60]
const PLAYERS := [2, 4]
const ALL_OFF := [false, false, false, false]
const ALL_ON := [true, true, true, true]
# The game's spawn schedule alone, and a heavy late build: +200% enemies (summed over the
# players; Gentle Alien, Mouse, Loud and the like) and 100 luck each.
const LEVELS := [
	{"name": "schedule", "enemies": 0, "luck": 0},
	{"name": "heavy", "enemies": 200, "luck": 100},
]
const DIFFICULTY := 5
const SPEED := 40
const STOP_AT := 0.5  # s of the wave left
const BIRTHS_MSEC := 3000  # at most, for the births under way when the wave stops
const SETTLE_MSEC := 1000
const RECORD_MSEC := 3000
const SNAPSHOT_HZ := 30
const PACKET_BYTES := 1200

var _t: Node = null
var _main = null
var _frames := 0
var _kills := {}
var _die_args := Entity.DieArgs.new()


func run(t: Node):
	_t = t
	var tree: SceneTree = t.get_tree()
	yield(tree, "idle_frame")
	var together: Node = t.get_node_or_null(t.TOGETHER)
	t.check(together != null, "brotato:together is loaded (-s together,late_load)")
	if together == null:
		return
	var host: Node = together.battle_host
	host.set_process(false)  # driven by hand: no Steam session, it would end the battle
	_die_args.killed_by_player_index = 0
	var rows := []
	for level in LEVELS:
		for wave in WAVES:
			for players in PLAYERS:
				for on in [false, true]:
					var row: Dictionary = yield(_wave(host, level, wave, players, on), "completed")
					rows.append(row)
	host.set_process(true)
	RunData.invulnerable = false
	RunData.reset()
	tree.change_scene(TITLE)
	yield(t.frames(3), "completed")
	_print(rows)
	_checks(rows)


func _wave(host: Node, level: Dictionary, wave: int, players: int, on: bool):
	var tree: SceneTree = _t.get_tree()
	var started := OS.get_ticks_msec()
	var same := hash([level.name, wave, players])
	seed(same)
	Utils.set_rng_seed(same)
	_t.run_of(players)
	for i in players:
		RunData.add_stat(Keys.stat_luck_hash, level.luck, i)
	RunData.players_data[0].effects[Keys.number_of_enemies_hash] = level.enemies
	RunData.current_difficulty = DIFFICULTY
	RunData.is_endless_run = true
	RunData.current_wave = wave
	RunData.invulnerable = true
	Settings._write_run(Settings.rules_of(ALL_ON if on else ALL_OFF))
	tree.change_scene(MAIN)
	yield(tree, "idle_frame")
	_main = tree.current_scene
	var timer: Timer = _main._wave_timer
	timer.process_mode = Timer.TIMER_PROCESS_PHYSICS
	for player in _main._players:
		player._item_attract_area.monitoring = false
		player._item_pickup_area.monitoring = false
	var luck := 0.0
	for i in players:
		luck += Utils.get_stat(Keys.stat_luck_hash, i)
	_frames = 0
	_kills = {"enemies": 0, "bosses": 0, "trees": 0}
	var wave_time: float = timer.wait_time
	tree.connect("physics_frame", self, "_on_physics_frame")
	Engine.iterations_per_second = 60 * SPEED
	Engine.time_scale = SPEED
	while timer.time_left > STOP_AT:
		yield(tree, "idle_frame")
	timer.paused = true
	Engine.time_scale = 1.0
	Engine.iterations_per_second = 60
	var frames := _frames
	var seconds: float = wave_time - timer.time_left
	var spawner = _main._entity_spawner
	var queued: int = spawner.queue_to_spawn.size()
	spawner.set_physics_process(false)
	for queue in [
		spawner.queue_to_spawn, spawner.queue_to_spawn_bosses, spawner.queue_to_spawn_trees
	]:
		queue.clear()
	var until := OS.get_ticks_msec() + BIRTHS_MSEC
	while spawner.active_births > 0 and OS.get_ticks_msec() < until:
		yield(tree, "idle_frame")
	yield(tree, "physics_frame")
	tree.disconnect("physics_frame", self, "_on_physics_frame")
	var row := {
		"level": level.name, "wave": wave, "players": players, "on": on, "luck": luck,
		"frames": frames, "seconds": seconds, "queued": queued, "kills": _kills.duplicate(),
		"cap": int(
			spawner._current_wave_data.max_enemies
			+ (players - 1) * (spawner._current_wave_data.max_enemies / 8.0)
		),
	}
	_loot(row)
	row.wave_msec = OS.get_ticks_msec() - started
	yield(_record(host, row), "completed")
	return row


# Every unit alive dies, killed by player 1, in the first physics frame it is alive.
func _on_physics_frame() -> void:
	_frames += 1
	var spawner = _main._entity_spawner
	for list_name in ["enemies", "bosses", "neutrals"]:
		for unit in spawner.get(list_name).duplicate():
			if not is_instance_valid(unit) or unit.dead:
				continue
			unit.die(_die_args)
			var kind: String = "bosses" if unit is Boss else "trees" if unit is Neutral else "enemies"
			_kills[kind] += 1


func _loot(row: Dictionary) -> void:
	var value := 0.0
	for gold in _main._active_golds:
		value += gold.value
	var consumables := {}
	for consumable in _main._consumables:
		var id: String = consumable.consumable_data.my_id if consumable.consumable_data else "?"
		consumables[id] = consumables.get(id, 0) + 1
	row.materials = _main._active_golds.size()
	row.max_golds = _main.MAX_GOLDS
	row.material_value = value
	row.consumables = consumables
	row.consumable_count = _main._consumables.size()


func _record(host: Node, row: Dictionary):
	var tree: SceneTree = _t.get_tree()
	host._start_battle(_main)
	var sizes := []
	var builds := []
	var parses := []
	var entities := []
	var resting := []
	var enemies := []
	var t0 := OS.get_ticks_usec()
	var due := t0
	while OS.get_ticks_usec() - t0 < (SETTLE_MSEC + RECORD_MSEC) * 1000:
		yield(tree, "idle_frame")
		var now := OS.get_ticks_usec()
		if now < due:
			continue
		due = max(due + 1000000 / SNAPSHOT_HZ, now)
		_top_up(row.cap)
		if now - t0 < SETTLE_MSEC * 1000:
			host._build_snapshot()
			continue
		var started := OS.get_ticks_usec()
		var message: Array = host._build_snapshot()
		builds.append(OS.get_ticks_usec() - started)
		sizes.append(var2bytes(message).size())
		started = OS.get_ticks_usec()
		var snap := Snapshot.parse(message[1])
		parses.append(OS.get_ticks_usec() - started)
		entities.append(snap.ids.size())
		var rest := 0
		for i in snap.ids.size():
			rest += 1 if Snapshot.get_flags(snap.flags, i) & Snapshot.FLAG_REST else 0
		resting.append(rest)
		enemies.append(_main._entity_spawner.enemies.size() + _main._entity_spawner.bosses.size())
	host._end_battle()
	var packets := 0
	for size in sizes:
		packets += int(ceil(size / float(PACKET_BYTES)))
	row.snapshots = sizes.size()
	row.entities = _mean(entities)
	row.entities_max = entities.max() if not entities.empty() else 0
	row.resting = _mean(resting)
	row.enemies = _mean(enemies)
	row.bytes = _mean(sizes)
	row.bytes_p95 = _percentile(sizes, 0.95)
	row.packets = packets / float(max(1, sizes.size()))
	row.build = _mean(builds) / 1000.0
	row.build_p95 = _percentile(builds, 0.95) / 1000.0
	row.parse = _mean(parses) / 1000.0


func _top_up(cap: int) -> void:
	var spawner = _main._entity_spawner
	var zone: Rect2 = ZoneService.get_current_zone_rect()
	for _i in cap - spawner.enemies.size():
		var at := zone.position + Vector2(randf() * zone.size.x, randf() * zone.size.y)
		var args = EntitySpawner.SpawnEntityArgs.new(at, EntityType.ENEMY)
		args.player_index = 0
		spawner.spawn_entity(load(ENEMY), args)


func _print(rows: Array) -> void:
	_t.info(
		"late load | level | wave | players | rules | kills (enemies, bosses, trees)"
		+ " | materials (value) | consumables | entities mean / max | resting | bytes mean / p95"
		+ " | packets | host build mean / p95 ms | parse ms"
	)
	for r in rows:
		_t.info(
			(
				"late load | %s | %d | %d | %s | %d (%d, %d, %d) | %d (%.0f) | %d %s | %.0f / %d"
				+ " | %.0f | %.0f / %d | %.1f | %.2f / %.2f | %.2f"
			)
			% [
				r.level, r.wave, r.players, "on" if r.on else "off",
				r.kills.enemies + r.kills.bosses + r.kills.trees, r.kills.enemies, r.kills.bosses,
				r.kills.trees, r.materials, r.material_value, r.consumable_count, r.consumables,
				r.entities, r.entities_max, r.resting, r.bytes, r.bytes_p95, r.packets, r.build,
				r.build_p95, r.parse
			]
		)
		_t.info(
			(
				"late load   %s, wave %d, %d players, rules %s: luck %.0f, enemy cap %d (%.0f"
				+ " alive), %d physics frames for %.1f s, %d spawns still queued, %d snapshots,"
				+ " %.1f s for the wave"
			)
			% [
				r.level, r.wave, r.players, "on" if r.on else "off", r.luck, r.cap, r.enemies,
				r.frames, r.seconds, r.queued, r.snapshots, r.wave_msec / 1000.0
			]
		)


func _checks(rows: Array) -> void:
	for r in rows:
		var label := (
			"%s, wave %d, %d players, rules %s"
			% [r.level, r.wave, r.players, "on" if r.on else "off"]
		)
		_t.check(
			abs(r.frames - r.seconds * 60) <= 60,
			"%s: the wave ran on the game's physics frames (%d for %.1f s)"
			% [label, r.frames, r.seconds]
		)
		_t.check(
			r.kills.enemies > 0 and r.materials <= r.max_golds,
			"%s: %d kills, %d materials on the ground (main.gd's MAX_GOLDS %d)"
			% [label, r.kills.enemies, r.materials, r.max_golds]
		)
		_t.check(r.snapshots > 0, "%s: snapshots recorded" % label)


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
