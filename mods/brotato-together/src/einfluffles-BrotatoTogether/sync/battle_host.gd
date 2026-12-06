extends Node
# Host: while the battle scene (main.tscn) runs, mirror it to clients.
# - BATTLE_START (reliable): the run as the scene entered the tree, before main._ready set the
#   wave's start health, in parts (sync/run_parts.gd), plus the entity type table
# - SNAPSHOT (unreliable) at SNAPSHOT_HZ with players, entities and wave time
# - BATTLE_END (reliable) when the battle scene goes away
# - SCENE (reliable) before the first message that names a scene only this machine's memory holds
# - FX_TEMPLATE (reliable) before the first snapshot that names a code-made node's template
# - section PAUSE_BATTLE of the state stream while the battle is paused

# What is known about a mirrored node once it has its net id (see _record): looked up per
# snapshot instead of asking the node again. X / Y: its position in the last snapshot, SENT_*:
# the last one sent (SENT_AT: snapshot count, -1: never), SENT_SPEED: what the clients move it on
# with (wire units per snapshot, -1 after the first), SYNCED: the last snapshot the clients had it
# where it was, WEIGHT and FIRST: sync/snapshot_budget.gd's.
enum Rec {
	ID, TYPE, KIND, NODE, X, Y, STILL, SENT_X, SENT_Y, SENT_AT, SENT_SPEED, SYNCED, WEIGHT, FIRST
}

const Protocol := preload("res://mods-unpacked/einfluffles-BrotatoTogether/net/protocol.gd")
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const Pose := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/pose.gd")
const AnimMirror := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/anim_mirror.gd")
const SoundRelay := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/session/sound_relay.gd"
)
const RunCache := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_cache.gd")
const PuppetEntity := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/puppet_entity.gd"
)
const FeedbackMirror := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/feedback_mirror.gd"
)
const HitNumbers := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/hit_numbers.gd")
const Looks := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/looks.gd")
const Facing := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/facing.gd")
const Puddles := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/puddles.gd")
const PetWeapons := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/pet_weapons.gd")
const BattleScene := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/battle_scene.gd")
const ZoneLayout := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/zone_layout.gd")
const FxHost := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_host.gd")
const HostReport := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/host_report.gd")
const SnapshotBudget := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot_budget.gd"
)
const StateStream := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/state_stream.gd")
const LOG_NAME := "einfluffles-BrotatoTogether:BattleHost"
const BATTLE_SCENE := "res://main.tscn"
const SNAPSHOT_HZ := 30
const NET_ID_META := "brotato_together_net_id"
const CURSED_TAG := "cursed"
const SPAWNER_RESPAWN_SIGNALS := [
	"enemy_respawned", "neutral_respawned", "structure_respawned", "pet_respawned"
]
# Bosses first: clients spawn in snapshot order, and boss parts look up their boss in _ready
# (BrachiosaurusFoot finds "Brachiosaurus").
const SPAWNER_LISTS := ["bosses", "enemies", "neutrals", "structures", "pets"]
const REST_AFTER := 4  # snapshots without movement before an entity's position is left out
const REST_REFRESH := 15  # snapshots between resends of a resting position (staggered by id)
const STATS_REPEAT := 4  # snapshots player stats are sent for after they change
const STATS_REFRESH := 10  # snapshots between resends of the stats
const MAX_EVENTS := 48  # per snapshot; HitNumbers.select_events drops the least valuable
const KIND_ENTITY := 1  # has `dead` and an AnimationPlayer worth watching
const KIND_UNIT := 2  # has a sprite whose facing is host state
const KIND_POSE := 4  # its scene has parts that sync/pose.gd captures
const KIND_LOOK := 8  # can show a lasting look (sync/looks.gd)
const KIND_FACING := 16  # a projectile whose rotation is sent (sync/facing.gd)
const KIND_REVIVES := 32  # dead is a state it comes back from (Scapegoat): stays in snapshots
const KIND_BOSS := 64  # bosses and elites: first for a position (sync/snapshot_budget.gd)
const KIND_PROJECTILE := 128
const KIND_SHOT := 256  # a player's projectile
const SENDS := 1  # per entity of a snapshot being built: its position goes out
const WEIGH_EVERY := 4  # snapshots
const NO_POSITION := 1 << 20  # a record's X before its first snapshot (out of the wire's range)
const SENT_LAYOUT := [Rec.X, Rec.Y, Rec.SENT_X, Rec.SENT_Y, Rec.SENT_AT, Rec.SENT_SPEED, Rec.SYNCED]
const POSITION_BYTES := SnapshotBudget.POSITION_BYTES
const NEAR_2 := SnapshotBudget.NEAR * SnapshotBudget.NEAR
# Snapshot time runs with the simulation; it is set back onto the wall clock when they part
# (a pause, a long hitch, a host that cannot keep 8 physics steps per frame).
const MAX_CLOCK_DRIFT_MSEC := 250.0

var session: Node = null
var state_stream: Node = null
var input_sync: Node = null
var snapshot_bytes := 0  # size of the last snapshot, for the lobby page
var pause_control: Node = null  # who paused (section PAUSE_BATTLE)
var run_sender = null  # RunSender (sync/run_sender.gd), shared with ShopSync and UpgradesSync
var runtime_scenes = null  # RuntimeScenes (sync/runtime_scenes.gd)
var position_budget := SnapshotBudget.BUDGET_BYTES  # 0: every position, as before (tests' A/B)

var _main: Node = null
var _battle_live := false  # between _start_battle and _end_battle
var _battle_id := 0
var _next_net_id := 1
var _types := {}  # scene path -> type idx
var _records := {}  # instance id -> Rec array of every node in the last snapshot
var _live_ids := {}  # net ids in the last snapshot (not reused while alive)
var _stats := {}  # player index -> [stats Array, snapshot count of the last change]
var _snapshot_count := 0
var _accumulator := 0.0
var _sim_msec := 0.0  # host time of the simulation step being captured
var _fresh_ids := {}  # instance id -> true: got its net id from a spawn signal since the snapshot
var _paused := false
var _events := []  # one-shot feedback since the last snapshot
var _pose = Pose.new()
var _anim_mirror = AnimMirror.new()
var _feedback = FeedbackMirror.new()
var _numbers = HitNumbers.new()  # damage and heal numbers waiting to go out
var _looks = Looks.new()
var _facing = Facing.new()
var _battle_scene = BattleScene.new()  # weapons at wave start, sent speeds
var _fx = FxHost.new()  # code-made visual nodes (watching from main's ready)
var _report = HostReport.new()  # telemetry lines in the host's log
var _budget = SnapshotBudget.new()  # which positions a snapshot carries
var _run_cache = RunCache.new("battle")  # the run of the BATTLE_START being sent, in parts
var _entry_id := 0  # the battle scene whose entry _run_cache holds the run of (0: none)
var _zone_seed := -1  # the decor seed (sync/zone_layout.gd) of the battle scene _zone_scene
var _zone_scene := 0  # its instance id


func setup(netplay_session: Node, remote_input: Node) -> void:
	session = netplay_session
	input_sync = remote_input
	session.connect("peer_ready", self, "_on_peer_ready")
	session.connect("peer_removed", self, "_watch_entry")
	session.transport.connect("lobby_left", self, "_watch_entry", [-1])
	state_stream.register_provider(StateStream.PAUSE_BATTLE, self)
	RunData.connect("stat_added", self, "_on_stat_changed", [1])
	RunData.connect("stat_removed", self, "_on_stat_changed", [-1])
	RunData.connect("poacher_enemy_killed_in_zone", self, "_on_poacher_kill")
	_watch_entry()


func _ready() -> void:
	pause_mode = PAUSE_MODE_PROCESS


func is_in_battle() -> bool:
	return _battle_live and is_instance_valid(_main)


func _process(_delta: float) -> void:
	if not session.is_host():
		if _battle_live:
			_end_battle()
		return
	var scene := get_tree().current_scene
	var in_battle_scene := scene != null and scene.filename == BATTLE_SCENE
	if _battle_live and scene != _main:
		_end_battle()
	if in_battle_scene and not _battle_live:
		_start_battle(scene)


func _physics_process(delta: float) -> void:
	if not is_in_battle():
		return
	if not get_tree().paused:
		_sim_msec = advance_clock(_sim_msec, OS.get_ticks_msec())
	if get_tree().paused != _paused:
		_paused = get_tree().paused
		state_stream.flush(StateStream.PAUSE_BATTLE)  # not up to an interval late (host only)
	if not session.is_host():
		return
	if _paused:
		return
	_accumulator += delta
	if _accumulator < 1.0 / SNAPSHOT_HZ:
		return
	_accumulator = fmod(_accumulator, 1.0 / SNAPSHOT_HZ)
	_report.begin(_main)
	var bytes := var2bytes(_build_snapshot())
	snapshot_bytes = bytes.size()
	_report.snapshot(snapshot_bytes, _records.size(), _fx, _types.size())
	for steam_id in session.peers:
		if session.peers[steam_id].ready:
			session.transport.send(steam_id, session.transport.CHANNEL_UNRELIABLE, bytes)


# Below 60 fps the engine runs several physics steps in one frame: stamped with the wall clock,
# two snapshots of one frame would be a few ms apart and the next one a whole frame later, and
# clients would play the wave fast, slow, fast. Each step is 1/60 s of the wave whenever it runs.
static func advance_clock(sim_msec: float, now_msec: int) -> float:
	sim_msec += 1000.0 / Engine.iterations_per_second
	if abs(now_msec - sim_msec) > MAX_CLOCK_DRIFT_MSEC:
		sim_msec = float(now_msec)
	return sim_msec


func _start_battle(main: Node) -> void:
	if _battle_live:
		_end_battle()
	_main = main
	_battle_live = true
	_battle_id += 1
	_watch_entry()
	# The scene change frees the battle before the next _process could compare scenes.
	main.connect("tree_exited", self, "_on_battle_scene_exited", [_battle_id], CONNECT_ONESHOT)
	_paused = false
	_events.clear()
	_budget = SnapshotBudget.new()
	_anim_mirror = AnimMirror.new()
	_feedback = FeedbackMirror.new()
	_numbers = HitNumbers.new()
	_looks = Looks.new()
	_facing = Facing.new()
	SoundRelay.set_sink(self)
	var main_players: Array = main.get("_players")
	for i in main_players.size():
		main_players[i].connect("took_damage", self, "_on_took_damage", [-(i + 1)])
		main_players[i].connect("healed", self, "_on_healed")
	_types.clear()
	_records.clear()
	_fresh_ids.clear()
	_stats.clear()
	_sim_msec = float(OS.get_ticks_msec())
	_battle_scene = BattleScene.new()
	_battle_scene.host_start(main)
	if not _fx.watching(main):  # no peer was ready when the scene entered
		_watch_fx(main)
	_preregister_types(main)
	var spawner = main.get("_entity_spawner")
	for signal_name in SPAWNER_RESPAWN_SIGNALS:
		if spawner != null and spawner.has_signal(signal_name):
			spawner.connect(signal_name, self, "_on_entity_respawned")
	ModLoaderLog.info("Battle %s started (wave %s)" % [_battle_id, RunData.current_wave], LOG_NAME)
	var start := _battle_start_body()
	for steam_id in session.peers:
		if session.peers[steam_id].ready:
			_send_battle_start(steam_id, start)
	run_sender.close(_run_cache)


# The game floats an icon and a number over the player for these (FloatingTextManager).
func _on_stat_changed(stat, value, _db_mod, player_index, factor: int) -> void:
	if is_in_battle() and typeof(stat) == TYPE_INT and typeof(player_index) == TYPE_INT:
		_feedback.stat_changed(stat, factor * int(value), player_index)


# A kill in a Poacher's hunting area: the game shows the poacher mark and flashes the area.
func _on_poacher_kill(player_index, position) -> void:
	if is_in_battle() and typeof(player_index) == TYPE_INT and typeof(position) == TYPE_VECTOR2:
		_feedback.poacher_kill(player_index, position)


func _on_battle_scene_exited(battle_id: int) -> void:
	if _battle_live and battle_id == _battle_id:
		_end_battle()


# Watched only between battles while the host has a ready peer: inside a battle every pooled
# projectile that comes back would call _on_node_added. gone: a leaving peer, -1: the lobby.
func _watch_entry(gone := 0) -> void:
	var on := false
	if gone != -1 and not _battle_live and session.is_host():
		for steam_id in session.peers:
			on = on or (steam_id != gone and session.peers[steam_id].ready)
	var tree := get_tree()
	if tree == null or on == tree.is_connected("node_added", self, "_on_node_added"):
		return
	if on:
		tree.connect("node_added", self, "_on_node_added")
	else:
		tree.disconnect("node_added", self, "_on_node_added")


# The scene's _ready has not run yet: this is the run its BATTLE_START carries.
func _on_node_added(node: Node) -> void:
	if node.filename == BATTLE_SCENE:
		_run_cache.clear()
		_run_cache.refresh(self)
		_entry_id = node.get_instance_id()
		_zone_scene = _entry_id
		_zone_seed = ZoneLayout.new_seed()
		ZoneLayout.set_seed(_zone_seed)  # for this scene's _ready
		node.connect("ready", self, "_watch_fx", [node], CONNECT_ONESHOT)


# From main's ready: what a client's main._ready makes itself is made by then, and the first
# physics frame (before _start_battle) can make effects already.
func _watch_fx(main: Node) -> void:
	_fx.stop()
	_fx = FxHost.new()
	_fx.watch(main)
	_report.watch(main)


# Nothing of a wave outlives it: endless runs play a hundred of them.
func _end_battle() -> void:
	ModLoaderLog.info("Battle %s ended" % _battle_id, LOG_NAME)
	_report.battle_end(_fx)
	_main = null
	_battle_live = false
	_watch_entry()
	_types.clear()
	_records.clear()
	_fresh_ids.clear()
	_live_ids.clear()
	_stats.clear()
	_events.clear()
	_anim_mirror = AnimMirror.new()
	_feedback = FeedbackMirror.new()
	_numbers = HitNumbers.new()
	_looks = Looks.new()
	_facing = Facing.new()
	_battle_scene = BattleScene.new()
	_fx.stop()
	_fx = FxHost.new()
	SoundRelay.set_sink(null)
	if session.is_host():
		session.broadcast_reliable(Protocol.Msg.BATTLE_END, {"battle_id": _battle_id})


# Every part; _send_battle_start narrows it to what the peer lacks. The run the scene entered
# with for a battle's first body, else serialized now (a peer joining mid-wave).
func _battle_start_body() -> Dictionary:
	var types_by_idx := {}
	for path in _types:
		types_by_idx[_types[path]] = path
	_run_cache.title = "Battle %d start" % _battle_id
	var entered: bool = is_instance_valid(_main) and _entry_id == _main.get_instance_id()
	if not entered or _run_cache.parts.empty():
		_run_cache.clear()
		_run_cache.refresh(self)
	_entry_id = 0
	var body := {
		"battle_id": _battle_id,
		"run": _run_cache.all(),
		"types": types_by_idx,
		"colors": CoopService.bt_slot_colors.duplicate(),
		"holes": BattleScene.hole_layout(_main),
		"weapon_slots": _battle_scene.start_slots(_main),
	}
	# None when the battle started without a ready peer: its decor was placed at random.
	if is_instance_valid(_main) and _zone_scene == _main.get_instance_id():
		body["zone_seed"] = _zone_seed
		# A client that joins (or resyncs) mid-wave lays these down too: read from the scene
		# when the body is built, nothing kept.
		var flat := ZoneLayout.flattened(_main)
		if not flat.empty():
			body["zone_flat"] = flat
	return body


func _on_peer_ready(steam_id: int) -> void:
	runtime_scenes.forget(steam_id)  # a resync: it may have missed a SCENE
	if session.is_host() and is_in_battle():
		run_sender.forget(steam_id)
		_send_battle_start(steam_id, _battle_start_body())
		run_sender.close(_run_cache)
	_watch_entry()


func state_key(_section: int) -> String:
	if not is_in_battle() or not get_tree().paused:
		return ""
	return var2str(state_body(StateStream.PAUSE_BATTLE))


# battle_id, by (name), by_id (steam id, 0: the host, -1: a player without a name): paused_by's
func state_body(_section: int):
	var by: Array = pause_control.paused_by() if pause_control != null else ["", 0]
	return {"battle_id": _battle_id, "by": by[0], "by_id": by[1]}


# Sent directly, not through the state stream, so the run parts are recorded as sent at once.
func _send_battle_start(steam_id: int, start: Dictionary) -> void:
	var body := start.duplicate()
	body["you"] = _player_index_of(steam_id)
	body.erase("run")
	var view_bytes := var2bytes(body).size()
	run_sender.offer(_run_cache)
	body["run"] = run_sender.run_for(steam_id)
	_send_scenes(steam_id, body.types.values())
	session.send_reliable(steam_id, Protocol.Msg.BATTLE_START, body)
	run_sender.commit(steam_id, view_bytes)
	for idx in _fx.templates.size():  # a late join or a resync
		session.send_reliable(steam_id, Protocol.Msg.FX_TEMPLATE, _fx_template_body(idx))


# Before the message that names them: the clients rebuild them from their descriptions.
func _send_scenes(steam_id: int, type_keys: Array) -> void:
	for body in runtime_scenes.bodies_for(steam_id, type_keys):
		session.send_reliable(steam_id, Protocol.Msg.SCENE, body)


func _player_index_of(steam_id: int) -> int:
	var device = input_sync.devices.get(steam_id)
	if device == null:
		return -1
	for i in CoopService.connected_players.size():
		if CoopService.connected_players[i][0] == device:
			return i
	return -1


func _input_ack_of(player_index: int) -> int:
	if player_index >= CoopService.connected_players.size():
		return 0
	var device: int = CoopService.connected_players[player_index][0]
	for steam_id in input_sync.devices:
		if input_sync.devices[steam_id] == device:
			return input_sync.last_applied_seq(steam_id)
	return 0


# Pooled nodes are reused for new entities; every (re)spawn gets a fresh net id.
func _on_entity_respawned(entity: Node) -> void:
	_assign_net_id(entity)
	_records.erase(entity.get_instance_id())
	_fresh_ids[entity.get_instance_id()] = true  # the id its first snapshot uses, hits included
	if entity is Unit:
		_watch_hits(entity)  # a hit before its first snapshot (in its spawn tick) has a number too


func _watch_hits(unit: Node) -> void:
	if not unit.is_connected("took_damage", self, "_on_took_damage"):
		unit.connect("took_damage", self, "_on_took_damage", [0])


func _assign_net_id(node: Node) -> void:
	node.set_meta(NET_ID_META, _new_net_id())
	if not node.is_connected("tree_exiting", self, "_on_tracked_exiting"):
		node.connect("tree_exiting", self, "_on_tracked_exiting", [node])


# Pools take nodes out of the tree: whatever comes back is a new entity, even when it is reused
# before the next snapshot (the game's pools are LIFO).
func _on_tracked_exiting(node: Node) -> void:
	_records.erase(node.get_instance_id())
	if node.has_meta(NET_ID_META):
		node.remove_meta(NET_ID_META)


# Scenes the battle will need, so clients load them with BATTLE_START instead of mid-wave: the
# wave's units, the players' projectiles, gold.
func _preregister_types(main: Node) -> void:
	var paths := []
	var wave_manager = main.get("_wave_manager")
	var wave_data = wave_manager.get("current_wave_data") if wave_manager != null else null
	if wave_data != null:
		for group in wave_data.groups_data:
			for unit in group.wave_units_data:
				if unit.unit_scene != null:
					paths.append(unit.unit_scene.resource_path)
	for player in main.get("_players"):
		for weapon in player.current_weapons:
			var stats = weapon.get("current_stats")
			var scene = stats.get("projectile_scene") if stats != null else null
			if scene is PackedScene:
				paths.append(scene.resource_path)
	var gold_scene = main.get("gold_scene")
	if gold_scene is PackedScene:
		paths.append(gold_scene.resource_path)
	paths.append(FeedbackMirror.EXPLOSION_SCENE)
	for path in paths:
		if path != "" and not _types.has(path):
			_types[path] = _types.size()


func _build_snapshot() -> Array:
	var view := {
		"battle_id": _battle_id,
		"t": int(_sim_msec),
		"wave_time_left": 0.0,
		"players": _capture_players(),
		"ids": PoolIntArray(),
		"types": PoolIntArray(),
		"positions": PoolVector2Array(),
		"poses": {},
	}
	var wave_timer = _main.get("_wave_timer")
	view.wave_time_left = wave_timer.time_left if wave_timer != null else 0.0
	# Grouped by type (types travel as runs) in the order the types first appear, so bosses stay
	# first; ids sorted inside a group (they travel as deltas). A group holds
	# (net id << 16) | index in recs.
	var groups := {}  # type idx -> packed net ids
	var order := []
	var recs := []
	var records := {}
	for node in _tracked_nodes():
		if not is_instance_valid(node):
			continue
		var key: int = node.get_instance_id()
		var record = _records.get(key)
		if record == null:
			# Not in the last snapshot: a new logical entity (also a pooled node that came back).
			if not node.is_inside_tree() or node.get("dead"):
				continue
			record = _record(node, key)
		elif record[Rec.KIND] & KIND_ENTITY and node.dead:
			if not (record[Rec.KIND] & KIND_REVIVES):
				continue
		records[key] = record
		var type_idx: int = record[Rec.TYPE]
		var group = groups.get(type_idx)
		if group == null:
			group = []
			groups[type_idx] = group
			order.append(type_idx)
		group.append((record[Rec.ID] << 16) | recs.size())
		recs.append(record)
	var listed := _list_entities(view, order, groups, recs)
	var entries: Array = listed[0]
	var states: PoolByteArray = listed[1]  # SENDS or 0 per entity
	var flags: Array = listed[2]
	var sends: Array = listed[3]  # indices of the positions sent whatever the budget
	var budget := position_budget
	var engaged: bool = _budget.engaged
	var chosen := []
	var base := 0
	if engaged:
		base = SnapshotBudget.base_bytes(view.players, listed[4], listed[5], entries.size(), view.poses)
		var room: int = budget - base - _budget.guess_extras(budget) - sends.size() * POSITION_BYTES
		chosen = _budget.choose(room)
		for list in [_budget.due, chosen]:
			for index in list:
				states[index] = SENDS
	_capture_entities(entries, states, engaged)
	_records = records
	_fresh_ids.clear()
	_live_ids = listed[6]
	_anim_mirror.end_snapshot()
	# Nobody to send it to: new FX nodes wait in FxHost's pending list.
	var fx_wanted := false
	for steam_id in session.peers:
		fx_wanted = fx_wanted or session.peers[steam_id].ready
	view["fx"] = (
		_report.capture_fx(
			_fx, _main, _live_ids, _snapshot_count, funcref(self, "_type_idx"),
			funcref(self, "_on_fx_template")
		)
		if fx_wanted
		else []
	)
	_feedback.capture(_main, _events, _snapshot_count, funcref(self, "_type_idx"))
	_numbers.offer(_events, _snapshot_count)
	view["events"] = HitNumbers.select_events(_events, MAX_EVENTS)
	_numbers.sent(view.events)
	view["looks"] = _looks.end_snapshot()
	view["angles"] = _facing.end_snapshot()
	if engaged:
		var forced: int = sends.size() + _budget.due.size()
		for index in _budget.fit(base, view, forced, chosen, budget):
			states[index] = 0
		_budget.note_sent(entries, [sends, _budget.due, chosen], _snapshot_count, SENT_LAYOUT)
	for index in entries.size():
		if states[index] == 0:
			flags[index] |= Snapshot.FLAG_REST
	view.flags = Snapshot.pack_flags(flags)
	var body := Snapshot.encode(view)
	if not engaged:
		_budget.stats.sent = sends.size()
	_budget.decide(_snapshot_count, budget, body, view.events, base)
	_report.budget(_budget.stats)
	_events = []
	_snapshot_count += 1
	return [Protocol.Msg.SNAPSHOT, body]


# Lists every entity in wire order (ids, types, positions and poses into the view); with the
# budget engaged, sorts the moving ones into its lists (sync/snapshot_budget.gd). Per entity, so
# without calls but the few weights worked out again. Returns [records by index, SENDS or 0 per
# index, flags, indices sent whatever the budget, type runs, bytes of the ids, live net ids].
func _list_entities(view: Dictionary, order: Array, groups: Dictionary, recs: Array) -> Array:
	var engaged: bool = _budget.engaged
	_budget.begin(view.players)
	var players_at: Array = _budget.players_at
	var others: Array = _budget.others
	var ages: Array = _budget.ages
	var due: Array = _budget.due
	var spares: Array = _budget.spares
	var threshold: float = _budget.threshold
	var engaged_at: int = _budget.engaged_at
	var resend_until: int = _budget.resend_until
	var waiting := 0
	var count := _snapshot_count
	var entries := []
	var states := PoolByteArray()
	var flags := []
	var sends := []
	var runs := []
	var ids_bytes := 0
	var ids := PoolIntArray()
	var types := PoolIntArray()
	var positions := PoolVector2Array()
	var live := {}
	var index := -1
	for type_idx in order:
		var group: Array = groups[type_idx]
		group.sort()
		runs.append(type_idx)
		runs.append(group.size())
		for packed in group:
			var record: Array = recs[packed & 0xFFFF]
			var net_id: int = packed >> 16
			var node: Node2D = record[Rec.NODE]
			var kind: int = record[Rec.KIND]
			var position: Vector2 = node.global_position
			index += 1
			live[net_id] = true
			ids.append(net_id)
			types.append(type_idx)
			positions.append(position)
			entries.append(record)
			# Facing is host state: behaviors turn units toward their target, and knockback would
			# flip a puppet that faced its interpolated motion (JumpAttackBehavior turns it toward
			# its landing spot). Hidden: e.g. stampede dinos before their charge.
			var node_flags := 0 if node.visible else Snapshot.FLAG_HIDDEN
			if kind & KIND_UNIT:
				var sprite = node.sprite
				if sprite != null:
					if sprite.scale.x < 0:
						node_flags |= Snapshot.FLAG_FACING_LEFT
					if sprite.flip_h:
						node_flags |= Snapshot.FLAG_FLIP_H
			flags.append(node_flags)
			var state := 0
			if kind & KIND_POSE:  # a pose goes with its position; no pose means its parts are gone
				var pose: PoolRealArray = _pose.capture(node, net_id, count)
				if not pose.empty():
					view.poses[index] = pose
					state = SENDS
			var x := int(round(position.x * Snapshot.POS_SCALE))
			var y := int(round(position.y * Snapshot.POS_SCALE))
			var speed: int = abs(x - record[Rec.X]) + abs(y - record[Rec.Y])
			if engaged and record[Rec.SENT_AT] < engaged_at - 1 and record[Rec.X] != NO_POSITION:
				# The budget engages: clients have the last position. A resting entity they keep
				# there; another may have only one, so its next goes out (as an entity's second).
				record[Rec.SENT_X] = record[Rec.X]
				record[Rec.SENT_Y] = record[Rec.Y]
				record[Rec.SENT_AT] = count - 1
				record[Rec.SYNCED] = count - 1
				record[Rec.SENT_SPEED] = 0.0 if record[Rec.STILL] >= REST_AFTER else -1.0
			if speed != 0:
				record[Rec.X] = x
				record[Rec.Y] = y
				record[Rec.STILL] = 0
			else:
				record[Rec.STILL] += 1
			# Unmoved for REST_AFTER snapshots its position is left out (clients keep the last one),
			# except in a refresh every REST_REFRESH snapshots for clients that missed it, and for a
			# while after the budget let go if clients may still move it on.
			if not engaged:
				if (
					state != 0
					or record[Rec.STILL] < REST_AFTER
					or (count + net_id) % REST_REFRESH == 0
					or (
						count < resend_until
						and (
							record[Rec.SENT_SPEED] != 0
							or x != record[Rec.SENT_X]
							or y != record[Rec.SENT_Y]
						)
					)
				):
					state = SENDS
					sends.append(index)
				states.append(state)
				continue
			states.append(0)  # set for the positions sent once the budget has chosen
			var moving := false
			if state != 0 or record[Rec.SENT_AT] < 0 or record[Rec.SENT_SPEED] < 0:
				state = SENDS  # its first position, and its second: the speed clients move it on at
			elif x == record[Rec.SENT_X] and y == record[Rec.SENT_Y] and record[Rec.SENT_SPEED] == 0:
				# Where the clients have it and not moving on.
				if record[Rec.STILL] >= REST_AFTER:
					if (count + net_id) % REST_REFRESH == 0:
						state = SENDS
				else:
					spares.append(index)
			else:
				moving = true
			if not moving:
				record[Rec.SYNCED] = count
				if state != 0:
					sends.append(index)
					states[index] = SENDS
				continue
			# Weight (kind * distance * speed), worked out every WEIGH_EVERY snapshots (staggered by
			# net id) and when it starts to move or was just sent, unless it is first: a boss or an
			# enemy projectile near a player, sent in every snapshot.
			var fresh: bool = record[Rec.SYNCED] == count - 1 and not record[Rec.FIRST]
			if fresh or (count + net_id) % WEIGH_EVERY == 0:
				var near := INF
				for at in players_at:
					var d: float = position.distance_squared_to(at)
					if d < near:
						near = d
				var weight := SnapshotBudget.KIND_OTHER
				if kind & (KIND_SHOT | KIND_BOSS):
					weight = SnapshotBudget.KIND_FIRST
				elif kind & (KIND_UNIT | KIND_PROJECTILE):
					weight = SnapshotBudget.KIND_HOSTILE
				var moved: float = max(speed, record[Rec.SENT_SPEED])
				record[Rec.WEIGHT] = SnapshotBudget.weight(weight, near, moved)
				var hostile: bool = kind & KIND_PROJECTILE and not kind & KIND_SHOT
				record[Rec.FIRST] = kind & KIND_BOSS or (hostile and near <= NEAR_2)
			if record[Rec.FIRST]:
				sends.append(index)
				states[index] = SENDS
				continue
			var age: int = count - record[Rec.SYNCED]
			if age >= SnapshotBudget.MAX_AGE:
				due.append(index)
				continue
			ages[age].append(index)
			var priority: float = record[Rec.WEIGHT] * age
			if priority >= threshold:
				var fixed := int(min(priority * SnapshotBudget.PRIORITY_SCALE, SnapshotBudget.MAX_PRIORITY))
				others.append(
					(fixed << SnapshotBudget.PRIORITY_SHIFT)
					| (((net_id * 7 + count) & SnapshotBudget.INDEX_MASK) << SnapshotBudget.TURN_SHIFT)
					| index
				)
			else:
				waiting += 1
	if engaged:  # as Snapshot.encode writes them: 1 byte for a delta of 0 to 63
		var last := 0
		for net_id in ids:
			var delta: int = net_id - last
			ids_bytes += 1 if delta >= 0 and delta < 64 else SnapshotBudget.id_bytes(delta)
			last = net_id
	_budget.waiting = waiting
	_budget.wanted = sends.size() + due.size() + others.size() + waiting + spares.size()
	view.ids = ids
	view.types = types
	view.positions = positions
	return [entries, states, flags, sends, runs, ids_bytes, live]


# Animations and looks of every entity; angles of those whose position goes out (the others keep
# their last angle on the host and on clients).
func _capture_entities(entries: Array, states: PoolByteArray, engaged: bool) -> void:
	var count := _snapshot_count
	for index in entries.size():
		var record: Array = entries[index]
		var node: Node2D = record[Rec.NODE]
		var kind: int = record[Rec.KIND]
		var net_id: int = record[Rec.ID]
		if kind & KIND_ENTITY:
			_anim_mirror.capture(node, net_id, _events)
		if kind & KIND_LOOK:
			var entity: bool = kind & KIND_ENTITY
			var unit: bool = kind & KIND_UNIT
			_looks.capture(node, net_id, index, count, entity, unit)
		if kind & KIND_FACING:
			if not engaged or states[index] != 0:
				_facing.capture(node, net_id, index, count)
			else:
				_facing.keep(net_id)


func _fx_template_body(idx: int) -> Dictionary:
	return {"battle_id": _battle_id, "idx": idx, "data": _fx.templates[idx]}


func _on_fx_template(idx: int, _description) -> void:
	session.broadcast_reliable(Protocol.Msg.FX_TEMPLATE, _fx_template_body(idx))


# The net id is the one a spawn signal just gave the node, else a new one.
func _record(node: Node, key: int) -> Array:
	if not node.has_meta(NET_ID_META) or not _fresh_ids.has(key):
		_assign_net_id(node)
	var kind := 0
	if node is Entity:
		kind |= KIND_ENTITY
	if node is Unit:
		kind |= KIND_UNIT
		_watch_hits(node)
	if node is Scapegoat:
		# It dies (plays "dead") and rises again on the same node: one net id, one puppet.
		kind |= KIND_REVIVES
	if node is Boss:
		kind |= KIND_BOSS
	if node is Projectile:
		kind |= KIND_PROJECTILE | (KIND_SHOT if node is PlayerProjectile else 0)
	_feedback.track(node)
	var layout: Dictionary = _pose.layout(node)
	if not layout.parts.empty() or layout.group != Pose.Group.NONE:
		kind |= KIND_POSE
	elif node is Projectile:
		kind |= KIND_FACING  # a laser's aim is a pose value
	if Looks.can_have_look(node):
		kind |= KIND_LOOK
	# No position yet, never sent: the first snapshot sends it.
	var record := [node.get_meta(NET_ID_META), _type_idx(_type_key(node)), kind, node, NO_POSITION]
	return record + [0, 0, NO_POSITION, 0, -1, 0.0, -1, 0.0, false]


func _capture_players() -> Array:
	var players := []
	var main_players: Array = _main.get("_players")
	for i in main_players.size():
		var player = main_players[i]
		var stats := [
			int(player.current_stats.health),
			int(player.max_stats.health),
			RunData.get_player_gold(i),
			RunData.get_player_level(i),
			float(RunData.get_player_xp(i)),
			int(player._hit_protection),
		]
		var entry := [player.global_position, null, null, _input_ack_of(i), null, null, null]
		entry.append(Snapshot.pack_weapons(player.current_weapons))
		entry.append(_battle_scene.weapon_slots(i, player))
		entry.append(_battle_scene.speed(i, player, _snapshot_count))
		entry.append(null)
		entry.append(player.dead)
		var last = _stats.get(i)
		if last == null or last[0] != stats:
			last = [stats, _snapshot_count]
			_stats[i] = last
		if (
			_snapshot_count - last[1] < STATS_REPEAT
			or (_snapshot_count + i) % STATS_REFRESH == 0
		):
			for k in stats.size():
				entry[Snapshot.STAT_FIELDS[k]] = stats[k]
		players.append(entry)
	return players


# player_target: -(player_index + 1) for players, 0 for entities (looked up by net id).
func _on_took_damage(
	unit: Node,
	value: int,
	knockback: Vector2,
	is_crit: bool,
	is_dodge: bool,
	is_protected: bool,
	armor_did_something: bool,
	args,
	hit_type: int,
	is_one_shot: bool,
	player_target: int
) -> void:
	if not is_in_battle() or (args != null and args.hide_feedback):
		return
	var target := player_target
	if target == 0:
		if not unit.has_meta(NET_ID_META):
			return
		target = unit.get_meta(NET_ID_META)
	var flags := 0
	flags |= Snapshot.DAMAGE_CRIT if is_crit else 0
	flags |= Snapshot.DAMAGE_DODGE if is_dodge else 0
	flags |= Snapshot.DAMAGE_PROTECTED if is_protected else 0
	flags |= Snapshot.DAMAGE_ARMOR if armor_did_something else 0
	flags |= Snapshot.DAMAGE_ONE_SHOT if is_one_shot else 0
	_numbers.damage(unit, target, value, knockback, flags, hit_type, args)


func _on_healed(value: int, player_index: int) -> void:
	if is_in_battle():
		_numbers.heal(value, player_index)


# cooldown: playSingle's duplicate_cooldown, 0 for play(). Not while paused: the pause menu's
# sounds would arrive as a burst with the first snapshot after unpausing.
func record_sound(
	sound: Resource, position, volume_mod: float, pitch_rand: float, always := false, cooldown := 0.0
) -> void:
	if not is_in_battle() or get_tree().paused or sound == null or sound.resource_path == "":
		return
	var idx := _type_idx(sound.resource_path)
	_events.append([Snapshot.EVENT_SOUND, idx, position, volume_mod, pitch_rand, always, cooldown])


func _tracked_nodes() -> Array:
	var nodes := []
	var spawner = _main.get("_entity_spawner")
	if spawner != null:
		for list_name in SPAWNER_LISTS:
			var list = spawner.get(list_name)
			if list is Array:
				nodes += list
	for list_name in ["_active_golds", "_consumables"]:
		var list = _main.get(list_name)
		if list is Array:
			nodes += list
	var births = _main.get("_births_container")
	if births != null:
		for child in births.get_children():
			if child is EntityBirth and child.visible:
				nodes.append(child)
	nodes += Puddles.tracked(_main)  # acid, petrol, fire: static like gold
	nodes += BattleScene.spawned_holes(_main)
	nodes += BattleScene.dig_sites(_main)
	nodes += BattleScene.poacher_zones(_main)
	# Pooled projectiles are removed from the tree, so container children are the live ones.
	for container_name in ["_player_projectiles", "_enemy_projectiles"]:
		var container = _main.get(container_name)
		# clean_up_room frees the enemy projectiles' container while the scene lives on.
		if is_instance_valid(container):
			for child in container.get_children():
				if child is Projectile:
					nodes.append(child)
	return nodes


# Scene path, plus "#<tag>" where the look comes from data assigned at spawn: consumables (fruit
# vs. crate vs. legendary crate share one scene) and cursed structures (curse particles).
func _type_key(node: Node) -> String:
	if node is Consumable and node.consumable_data != null:
		return "%s#%s" % [node.filename, node.consumable_data.my_id]
	if node is Structure and node.is_cursed:
		return "%s#%s" % [node.filename, CURSED_TAG]
	if node is EntityBirth:
		return "%s#%s" % [node.filename, PuppetEntity.birth_tag(node)]
	if Puddles.is_puddle(node):  # sprite and size (sync/puddles.gd)
		return "%s#%s" % [node.filename, Puddles.tag(node)]
	# The weapon update_data() copied at the spawn, before any snapshot (sync/pet_weapons.gd).
	if node is Ammosaurus and is_instance_valid(node._weapon):
		return "%s#%s" % [node.filename, PetWeapons.tag(node)]
	if node is PoacherZone:  # its owner's colour (sync/battle_scene.gd)
		return "%s#%s" % [node.filename, BattleScene.poacher_tag(node)]
	return node.filename


func _type_idx(path: String) -> int:
	if not _types.has(path):
		var idx := _types.size()
		_types[path] = idx
		for steam_id in session.peers:
			if session.peers[steam_id].ready:
				_send_scenes(steam_id, [path])
		session.broadcast_reliable(
			Protocol.Msg.TYPE_DEF, {"battle_id": _battle_id, "idx": idx, "path": path}
		)
	return _types[path]


# u16 on the wire: wraps around, skipping ids that are still alive.
func _new_net_id() -> int:
	for _i in Snapshot.MAX_NET_ID:
		_next_net_id = _next_net_id % Snapshot.MAX_NET_ID + 1
		if not _live_ids.has(_next_net_id):
			break
	return _next_net_id
