extends Reference
# Suite wave_start: the start of a late endless wave with a build of structures and rocket
# launchers, played by the real game on the host and replayed on a client in real time, twice: the
# second battle starts with the puppets the first one needed (sync/warm_pools.gd). Prints
# what the client's mirror spends its frames on, the whole frames around it, and what each freshly
# instanced puppet costs. Before that, the battle scene's entry with and without the session's
# hold of main.tscn (sync/scene_keep.gd), which the battles then run with. Headless there is no
# rendering or audio, and the times are always this machine's, so compare them with each other.

const ClientReport := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/client_report.gd"
)
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const SnapshotTests := preload("res://mods-unpacked/einfluffles-TogetherTests/snapshot_tests.gd")
const FeedbackMirror := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/feedback_mirror.gd"
)
const WAVE := 25
const RECORD_MSEC := 8000
const SETTLE_MSEC := 500
const ROUNDS := 2
const STRUCTURE_ITEMS := [
	"item_turret",
	"item_turret_flame",
	"item_turret_laser",
	"item_turret_rocket",
	"item_landmines",
	"item_garden",
	"item_wandering_bot",
	"item_pocket_factory",
	"item_tyler",
]
const COPIES := 2
const WEAPON := "weapon_rocket_launcher_2"
const SLOW_MIRROR_MSEC := [5.0, 10.0]
const TOP_FRAMES := 5
const TOP_FRESH_PER_FRAME := 3
const TOP_SCENES := 10

var _t: Node
var _marks := []
var _loaded: PackedScene = null
var _fill_fresh := []  # per battle: scene path -> instanced fresh before its fill was done


func _init(test_mod: Node) -> void:
	_t = test_mod


func run(together: Node):
	var keep: Node = together.get_node("SceneKeep")
	yield(_test_scene_keep(keep, together.transport), "completed")
	var items := _build()
	var tree: SceneTree = _t.get_tree()
	var host: Node = together.battle_host
	var client: Node = together.battle_client
	var report: Node = together.client_report
	host.set_process(false)  # driven by hand: no Steam session, so it would end the battle
	yield(_test_waves_held(keep), "completed")  # the battles below as in a session
	host._start_battle(tree.current_scene)
	# As a client gets it: the preregistered types, the others with TYPE_DEFs once it is in.
	var start: Dictionary = bytes2var(var2bytes(host._battle_start_body()), false)
	var recorded := []
	var t0 := OS.get_ticks_msec()
	while OS.get_ticks_msec() - t0 < RECORD_MSEC:
		yield(tree.create_timer(1.0 / 30.0), "timeout")
		recorded.append(bytes2var(var2bytes(host._build_snapshot()), false))
	var host_types: Dictionary = host._types.duplicate()
	host._end_battle()
	var all_types := {}
	for path in host_types:
		all_types[host_types[path]] = path
	var most := 0
	for msg in recorded:
		most = max(most, Snapshot.parse(msg[1]).ids.size())
	print(
		(
			"  info: wave %d endless, 2 players with %d structure items and %s: %d snapshots"
			+ " over %d s, up to %d entities"
		)
		% [WAVE, items, WEAPON, recorded.size(), RECORD_MSEC / 1000, most]
	)
	client._warm = client.WarmPools.new()  # what earlier suites' battles needed does not count
	var fresh_counts := []
	var structures := false
	var enemies := []  # per battle: enemies and explosions instanced after its fill was done
	var in_fill := []  # per battle: those instanced while it still filled
	_fill_fresh = []
	for round_index in ROUNDS:
		var fresh: Array = yield(
			_replay(client, report, start, all_types, recorded, round_index), "completed"
		)
		fresh_counts.append(fresh.size())
		for entry in fresh:
			structures = structures or (round_index == 0 and "turret" in entry[0])
		# A spawn before the fill made its node instances it fresh (WarmPools._step): on a slow
		# machine (a loaded one, a packaged check's allocator) the fill takes longer.
		var count := 0
		var filling := 0
		for path in client._warm.last_fresh:
			if "/enemies/" in path or path == FeedbackMirror.EXPLOSION_SCENE:
				var early: int = min(_fill_fresh[round_index].get(path, 0), client._warm.last_fresh[path])
				count += client._warm.last_fresh[path] - early
				filling += early
		enemies.append(count)
		in_fill.append(filling)
	Puppet.set_active(false)
	host.set_process(true)
	RunData.invulnerable = false
	keep._on_lobby_left()
	_t._check(most > 0, "the late wave is recorded")
	_t._check(structures, "the first battle instances the build's structures")
	_t._check(
		fresh_counts[-1] < fresh_counts[0] and enemies[-1] == 0,
		(
			(
				"the second battle instances no enemies or explosions once its fill is done (%s;"
				+ " while filling %s), fewer puppets in all (%s)"
			)
			% [enemies, in_fill, fresh_counts]
		)
	)


# A host's lobby opened during a wave, then two waves with a shop between them. Each wave must be a
# new main.tscn with new inline sub-resources: a solo wave writes its health into the damage
# vignette's material, and a co-op wave never sets it back.
func _test_waves_held(keep: Node):
	var tree: SceneTree = _t.get_tree()
	tree.change_scene(keep.BATTLE_SCENE)
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	var scenes := [tree.current_scene.get_instance_id()]
	var materials := [_vignette_id()]
	keep._on_lobby_ready(1, true)
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	_t._check(_held_count(keep) > 0, "scene keep: a host's lobby takes the hold too")
	for _wave in 2:
		yield(_leave_battle_scene(), "completed")
		tree.change_scene(keep.BATTLE_SCENE)
		yield(tree, "idle_frame")
		yield(tree, "idle_frame")
		scenes.append(tree.current_scene.get_instance_id())
		materials.append(_vignette_id())
	_t._check(
		(
			tree.current_scene.filename == keep.BATTLE_SCENE
			and scenes[0] != scenes[1] and scenes[1] != scenes[2]
		),
		"scene keep: with the hold, each change_scene still enters a new main.tscn"
	)
	_t._check(
		(
			not 0 in materials and materials[0] != materials[1] and materials[1] != materials[2]
			and materials[0] != materials[2]
		),
		"scene keep: each wave has its own damage vignette material (%s)" % [materials]
	)


func _vignette_id() -> int:
	var vignette := _t.get_tree().current_scene.get_node_or_null("UI/DamageVignette")
	if vignette == null or vignette.material == null:
		return 0
	return vignette.material.get_instance_id()


# The hold of main.tscn's dependencies: taken in a lobby, released with it; main.tscn's entry timed
# without and with it. Every step starts on an empty scene, so no instance of main keeps its
# resources loaded. A coroutine's temporaries can outlive it, so only functions that do not yield
# touch the held resources.
func _test_scene_keep(keep: Node, transport: Node):
	_t._check(
		(
			transport.is_connected("lobby_ready", keep, "_on_lobby_ready")
			and transport.is_connected("lobby_left", keep, "_on_lobby_left")
		),
		"scene keep: follows the lobby"
	)
	keep._on_lobby_left()
	yield(_leave_battle_scene(), "completed")
	keep._on_lobby_ready(1, false)
	var at_once := _held_count(keep)
	keep._on_lobby_left()
	yield(_t.get_tree(), "idle_frame")
	_t._check(
		at_once == 0 and _held_count(keep) == 0,
		"scene keep: the hold waits for the frame's deferred calls, and not for a lobby left by then"
	)
	var was_cached := ResourceLoader.has_cached(keep.BATTLE_SCENE)
	var cold: Dictionary = yield(_timed_entry(keep), "completed")
	_print_entry("not held", cold)
	yield(_test_hold(keep, cold), "completed")
	keep._on_lobby_left()
	_t._check(
		_held_count(keep) == 0 and (was_cached or not ResourceLoader.has_cached(keep.BATTLE_SCENE)),
		"scene keep: leaving the lobby lets go of the hold"
	)
	var after: Dictionary = yield(_timed_entry(keep), "completed")
	_t._check(
		after.uncached == cold.uncached,
		"scene keep: after the lobby, main.tscn loads as without one (%d)" % after.uncached
	)


# Takes the hold as lobby_ready's deferred call does, timed with what it costs and keeps, and
# leaves it taken.
func _test_hold(keep: Node, cold: Dictionary):
	var resources := Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT)
	var memory := Performance.get_monitor(Performance.MEMORY_STATIC)
	keep._in_lobby = true
	_marks.clear()
	call_deferred("_mark")
	var started := OS.get_ticks_usec()
	keep._take()
	var hold_usec := OS.get_ticks_usec() - started
	call_deferred("_mark")
	yield(_t.get_tree(), "idle_frame")
	yield(_t.get_tree(), "idle_frame")
	print(
		(
			"  info: scene keep: taking the hold (lobby join) %.1f ms, its deferred work %.1f ms;"
			+ " it keeps %d resources, %.1f MB static memory (headless: no textures)"
		)
		% [
			hold_usec / 1000.0, (_marks[1] - _marks[0]) / 1000.0,
			Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT) - resources,
			(Performance.get_monitor(Performance.MEMORY_STATIC) - memory) / 1048576.0
		]
	)
	_t._check(
		_held_count(keep) == ResourceLoader.get_dependencies(keep.BATTLE_SCENE).size(),
		"scene keep: a lobby holds every dependency of main.tscn (%d)" % _held_count(keep)
	)
	_t._check(
		not ResourceLoader.has_cached(keep.BATTLE_SCENE), "scene keep: but not main.tscn itself"
	)
	var held: Dictionary = yield(_timed_entry(keep), "completed")
	_print_entry("held", held)
	_t._check(
		held.uncached == 0,
		"scene keep: held, no dependency of main.tscn is loaded again (%d of %d were without it)"
		% [cold.uncached, cold.deps]
	)
	var first := _held_id(keep)
	keep._on_lobby_ready(2, false)
	yield(_t.get_tree(), "idle_frame")
	_t._check(_held_id(keep) == first, "scene keep: a second lobby_ready keeps the one hold")


# main.tscn's dependencies not in the cache, then load() and instance() timed, and the deferred
# work load() queued (NoiseTextures generate their first image there).
func _timed_entry(keep: Node):
	var tree: SceneTree = _t.get_tree()
	var seen := {}
	var uncached := _uncached(keep.BATTLE_SCENE, seen)
	_marks.clear()
	call_deferred("_mark")
	var load_usec := _load(keep.BATTLE_SCENE)
	call_deferred("_mark")
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	var instance_usec := _instance()
	_loaded = null
	return {
		"deps": seen.size(),
		"uncached": uncached,
		"load": load_usec,
		"deferred": _marks[1] - _marks[0],
		"instance": instance_usec,
	}


func _load(path: String) -> int:
	var started := OS.get_ticks_usec()
	_loaded = load(path)
	return OS.get_ticks_usec() - started


func _instance() -> int:
	var started := OS.get_ticks_usec()
	var node := _loaded.instance()
	var usec := OS.get_ticks_usec() - started
	node.free()
	return usec


func _held_count(keep: Node) -> int:
	return keep.held.size()


func _held_id(keep: Node) -> int:
	return keep.held[0].get_instance_id() if not keep.held.empty() else 0


func _uncached(path: String, seen: Dictionary) -> int:
	var count := 0
	for dep in ResourceLoader.get_dependencies(path):
		if seen.has(dep):
			continue
		seen[dep] = true
		if not ResourceLoader.has_cached(dep):
			count += 1
		count += _uncached(dep, seen)
	return count


# instance() from zips (tools/check.sh -p) is slow after the first in a process: compare folders.
func _print_entry(label: String, entry: Dictionary) -> void:
	print(
		(
			"  info: scene keep, %s: %d of %d dependencies not cached; load() %.1f ms, its"
			+ " deferred work %.1f ms, instance() %.1f ms (not comparable under -p)"
		)
		% [
			label, entry.uncached, entry.deps, entry.load / 1000.0, entry.deferred / 1000.0,
			entry.instance / 1000.0
		]
	)


func _leave_battle_scene():
	var empty := PackedScene.new()
	var root := Node.new()
	empty.pack(root)
	root.free()
	_t.get_tree().change_scene_to(empty)
	yield(_t.get_tree(), "idle_frame")
	yield(_t.get_tree(), "idle_frame")


func _mark() -> void:
	_marks.append(OS.get_ticks_usec())


# One battle of the recording on the client; returns its fresh puppets ([file, usec] each).
func _replay(
	client: Node,
	report: Node,
	start: Dictionary,
	types: Dictionary,
	recorded: Array,
	round_index: int
):
	var tree: SceneTree = _t.get_tree()
	var snaps := []
	for msg in recorded:
		snaps.append(SnapshotTests.retimed(msg, recorded, 0))
	report.test_client = true
	report.sent.clear()
	report.fresh_log = []
	yield(tree.create_timer(0.2), "timeout")  # active, on the battle scene
	var entering := OS.get_ticks_usec()
	client._on_battle_start(start)
	yield(client, "battle_entered")
	entering = OS.get_ticks_usec() - entering
	client._adopt_start({"types": types})  # the TYPE_DEFs of the rest
	client.set_process(false)  # run below, timed per frame
	var prepared := 0
	for path in client._warm._prepared:
		prepared += client._warm._prepared[path]
	var frames := []
	var replay_start := OS.get_ticks_msec()
	var next := 0
	var last_usec := OS.get_ticks_usec()
	var at_fill_end = null if client._warm.filling() else {}
	while OS.get_ticks_msec() < replay_start + RECORD_MSEC + SETTLE_MSEC:
		yield(tree, "idle_frame")
		while next < snaps.size() and replay_start + snaps[next].t <= OS.get_ticks_msec():
			var snap: Dictionary = snaps[next]
			snap.t += replay_start
			client._on_snapshot(snap)
			next += 1
		frames.append(_mirror_frame(client, report, replay_start, last_usec))
		last_usec = OS.get_ticks_usec()
		if at_fill_end == null and not client._warm.filling():
			at_fill_end = _fresh_now(client)
	_fill_fresh.append(at_fill_end if at_fill_end != null else {})  # never done: none count as early
	var fresh: Array = report.fresh_log
	client.set_process(true)
	report.fresh_log = null
	report.test_client = false
	report.sent.clear()
	client._leave_battle()
	print(
		"  info: battle %d: %d puppets prepared, entering took %.0f ms"
		% [round_index + 1, prepared, entering / 1000.0]
	)
	_print_frames(frames)
	_print_scenes(fresh)
	return fresh


# Scene path -> instanced fresh so far in this battle: units (WarmPools) and explosions
# (FeedbackMirror, which hands them to WarmPools when the battle ends).
static func _fresh_now(client: Node) -> Dictionary:
	var counts: Dictionary = client._warm._fresh.duplicate()
	for path in client._feedback.fresh:
		counts[path] = counts.get(path, 0) + client._feedback.fresh[path]
	return counts


# Both players: the structure items COPIES times, a rocket launcher, no damage taken.
func _build() -> int:
	var count := 0
	for i in 2:
		var weapon = _t._find_by_id(ItemService.weapons, WEAPON)
		if weapon != null:
			RunData.add_weapon(weapon, i)
		for id in STRUCTURE_ITEMS:
			var item = _t._find_by_id(ItemService.items, id)
			if item == null:
				continue
			for _c in COPIES:
				RunData.add_item(item, i)
				count += 1
	RunData.is_endless_run = true
	RunData.invulnerable = true  # the wave would end the run before it is recorded
	return count / 2


# One client frame: BattleClient._process timed, with its phases and fresh puppets.
func _mirror_frame(client: Node, report: Node, replay_start: int, last_usec: int) -> Dictionary:
	var phases_before: Array = report._phases.duplicate()
	var fresh_before: int = report.fresh_log.size()
	var started := OS.get_ticks_usec()
	client._process((started - last_usec) / 1000000.0)
	var usec := OS.get_ticks_usec() - started
	var phases := []
	for i in phases_before.size():
		phases.append(report._phases[i] - phases_before[i])
	var fresh := []
	for k in range(fresh_before, report.fresh_log.size()):
		fresh.append(report.fresh_log[k])
	return {
		"at": OS.get_ticks_msec() - replay_start,
		"usec": usec,
		"frame": started - last_usec,  # the frame before: this mirror's and the rest of it
		"phases": phases,
		"fresh": fresh,
	}


func _print_frames(frames: Array) -> void:
	var total := 0
	var slow := [0, 0]
	for frame in frames:
		total += frame.usec
		for i in SLOW_MIRROR_MSEC.size():
			if frame.usec >= SLOW_MIRROR_MSEC[i] * 1000:
				slow[i] += 1
	print(
		(
			"  info: client replay: %d frames, mirror avg %.2f ms; %d frames of %d ms or more,"
			+ " %d of %d ms or more"
		)
		% [
			frames.size(), total / 1000.0 / max(1, frames.size()), slow[0], SLOW_MIRROR_MSEC[0],
			slow[1], SLOW_MIRROR_MSEC[1]
		]
	)
	var whole := frames.duplicate()
	whole.sort_custom(self, "_longer")
	var longest := []
	for frame in whole.slice(0, min(TOP_FRAMES, whole.size()) - 1):
		longest.append("%.1f ms at %.2f s" % [frame.frame / 1000.0, frame.at / 1000.0])
	print("  info: longest whole frames (the one before each mirror): %s" % [longest])
	var worst := frames.duplicate()
	worst.sort_custom(self, "_slower")
	for frame in worst.slice(0, min(TOP_FRAMES, worst.size()) - 1):
		var parts := []
		for i in ClientReport.PHASE_NAMES.size():
			parts.append("%s %.1f" % [ClientReport.PHASE_NAMES[i], frame.phases[i] / 1000.0])
		var fresh: Array = frame.fresh.duplicate()
		fresh.sort_custom(self, "_costlier")
		var named := []
		for entry in fresh.slice(0, min(TOP_FRESH_PER_FRAME, fresh.size()) - 1):
			named.append("%s %.1f" % [entry[0], entry[1] / 1000.0])
		print(
			"  info:   at %.2f s: mirror %.1f ms (%s), %d fresh %s"
			% [
				frame.at / 1000.0, frame.usec / 1000.0, PoolStringArray(parts).join(", "),
				frame.fresh.size(), named
			]
		)


# Fresh puppets per scene file, the costliest single one first.
func _print_scenes(fresh: Array) -> void:
	var by_file := {}
	var total := 0
	for entry in fresh:
		var stats: Array = by_file.get(entry[0], [entry[0], 0, 0, 0])
		stats[1] += 1
		stats[2] += entry[1]
		stats[3] = max(stats[3], entry[1])
		by_file[entry[0]] = stats
		total += entry[1]
	var rows: Array = by_file.values()
	rows.sort_custom(self, "_costlier_scene")
	print(
		"  info: %d fresh puppets in %.1f ms; per scene: count, avg, max"
		% [fresh.size(), total / 1000.0]
	)
	for row in rows.slice(0, min(TOP_SCENES, rows.size()) - 1):
		print(
			"  info:   %s: %d, %.2f ms, %.2f ms"
			% [row[0], row[1], row[2] / 1000.0 / row[1], row[3] / 1000.0]
		)


func _slower(a: Dictionary, b: Dictionary) -> bool:
	return a.usec > b.usec


func _longer(a: Dictionary, b: Dictionary) -> bool:
	return a.frame > b.frame


func _costlier(a: Array, b: Array) -> bool:
	return a[1] > b[1]


func _costlier_scene(a: Array, b: Array) -> bool:
	return a[3] > b[3]
