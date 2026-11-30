extends Reference
# The host's telemetry in its own log, one instance per BattleHost: a line per 10 s of battle
# (what building a snapshot cost, of which the FX capture, its bytes, entities and FX nodes),
# and a line at the battle's end with the code-made visual nodes clients did not get, by reason
# and mod. Nothing personal goes in: numbers, engine class names, fixed reasons and mod ids (the
# <id> of res://mods-unpacked/<id>/, plain characters only).
#
# FxHost.counters never sees classes outside FxRules.CLASSES, so the report counts those itself
# ("class <name>"): code-made CanvasItems that enter main, WATCHED or a player (where Kozmik puts
# its hazards and auras), from the battle's first snapshot on. Each node entering one costs about
# 1 us, so not a tree-wide node_added, and not the game's pooled containers (entities, births,
# gold, consumables, puddles, effects, explosions), which a busy wave fills many times a snapshot.

enum Stat { BUILD, FX, BYTES, PACKETS, ENTITIES, FX_LIVE }

const FxRules := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_rules.gd")
const LOG_NAME := "einfluffles-BrotatoTogether:HostReport"
const SNAPSHOT_HZ := 30  # BattleHost.SNAPSHOT_HZ
const LINE_SEC := 10
const SNAPSHOTS_PER_LINE := LINE_SEC * SNAPSHOT_HZ
const WATCHED := ["_gpe_container"]  # main's containers
const PACKET_BYTES := 1200
const TOP := 5
const MODS_DIR := "res://mods-unpacked/"
const PLAIN_CHARS := "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-"
const MAX_NAME_LENGTH := 64

var last_lines := []  # of the last log call (tests)

var _main_id := 0  # the battle's main, 0: no battle
var _watched := []  # nodes whose child_entered_tree is connected
var _unsupported := {}  # "class <name>" -> {mod id -> nodes}
var _snapshots := 0  # of this battle
var _n := 0  # snapshots in the window
var _sum := []  # Stat -> sum over the window
var _max := []  # Stat -> largest
var _spawned_at := 0  # FxHost.counters at the window's start
var _describes_at := 0
var _templates := 0
var _types := 0
var _started := 0  # usec
var _fx_usec := 0  # of the snapshot being built


func _init() -> void:
	_new_window()


# Before a snapshot is built. A main not seen yet starts the report over.
func begin(main: Node) -> void:
	if main.get_instance_id() != _main_id:
		_stop()
		_watch(main)
	_fx_usec = 0
	_started = _now()


# FxHost.capture, timed: the FX share of the snapshot's build.
func capture_fx(
	fx, main: Node, live: Dictionary, snapshot_count: int, type_idx: FuncRef, new_template: FuncRef
) -> Array:
	var started := _now()
	var entries: Array = fx.capture(main, live, snapshot_count, type_idx, new_template)
	_fx_usec = _now() - started
	return entries


# After the snapshot is encoded: its bytes and entities, the battle's FxHost, its type count.
func snapshot(bytes: int, entities: int, fx, types: int) -> void:
	if _main_id == 0:
		return
	_add(Stat.BUILD, _now() - _started)
	_add(Stat.FX, _fx_usec)
	_add(Stat.BYTES, bytes)
	_add(Stat.PACKETS, (bytes + PACKET_BYTES - 1) / PACKET_BYTES)
	_add(Stat.ENTITIES, entities)
	var counters: Dictionary = fx.counters
	_add(Stat.FX_LIVE, counters.live)
	_n += 1
	_snapshots += 1
	_templates = fx.templates.size()
	_types = types
	if _n >= SNAPSHOTS_PER_LINE:
		_log([_window_line(counters)])
		_new_window()


# The battle is over: the rest of the window and what was not mirrored.
func battle_end(fx) -> void:
	if _main_id == 0:
		return
	var lines := []
	if _n > 0:
		lines.append(_window_line(fx.counters))
	lines.append(_end_line(fx.counters.dropped))
	_log(lines)
	_stop()


func _add(stat: int, value: int) -> void:
	_sum[stat] += value
	if value > _max[stat]:
		_max[stat] = value


func _new_window() -> void:
	_n = 0
	_sum = []
	_max = []
	for _i in Stat.size():
		_sum.append(0)
		_max.append(0)


# Overridden by tests.
func _now() -> int:
	return OS.get_ticks_usec()


func _watch(main: Node) -> void:
	_main_id = main.get_instance_id()
	var parents := [main]
	for name in WATCHED:
		parents.append(main.get(name))
	var players = main.get("_players")
	if players is Array:
		parents += players
	for parent in parents:
		if parent is Node and is_instance_valid(parent):
			parent.connect("child_entered_tree", self, "_on_child_entered")
			_watched.append(parent)


func _stop() -> void:
	for parent in _watched:
		if is_instance_valid(parent) and parent.is_connected(
			"child_entered_tree", self, "_on_child_entered"
		):
			parent.disconnect("child_entered_tree", self, "_on_child_entered")
	_watched.clear()
	_unsupported.clear()
	_main_id = 0
	_snapshots = 0
	_spawned_at = 0
	_describes_at = 0
	_templates = 0
	_types = 0
	_new_window()


# The checks FxHost._on_node_added makes, for the classes it leaves out. Its parent is main, a
# container or a player, whose scripts may be other mods' extensions: only its own script or
# texture names a mod.
func _on_child_entered(node: Node) -> void:
	if node.filename != "" or node.owner != null or not node is CanvasItem:
		return
	var klass := node.get_class()
	if klass in FxRules.CLASSES:
		return
	var texture = node.get("texture")
	var mod := mod_id(_script_path(node))
	if mod == "unknown" and texture is Texture:
		mod = mod_id(texture.resource_path)
	var by_mod: Dictionary = _unsupported.get("class " + klass, {})
	by_mod[mod] = by_mod.get(mod, 0) + 1
	_unsupported["class " + klass] = by_mod


func _window_line(counters: Dictionary) -> String:
	var n := float(max(_n, 1))
	var spawned: int = counters.spawned
	var describes: int = counters.describes
	if spawned < _spawned_at or describes < _describes_at:  # another FxHost
		_spawned_at = 0
		_describes_at = 0
	var text := (
		"Snapshots at %d s of battle (%d): build avg %.2f ms, worst %.2f, of which FX avg %.2f,"
		+ " worst %.2f; %d B avg, %d largest, packets of %d B avg %.1f, most %d; entities avg"
		+ " %d, largest %d; FX nodes avg %d, most %d, %d spawned, %d described; %d templates,"
		+ " %d types"
	)
	var line := text % [
		round(_snapshots / float(SNAPSHOT_HZ)), _n,
		_sum[Stat.BUILD] / n / 1000.0, _max[Stat.BUILD] / 1000.0,
		_sum[Stat.FX] / n / 1000.0, _max[Stat.FX] / 1000.0,
		round(_sum[Stat.BYTES] / n), _max[Stat.BYTES],
		PACKET_BYTES, _sum[Stat.PACKETS] / n, _max[Stat.PACKETS],
		round(_sum[Stat.ENTITIES] / n), _max[Stat.ENTITIES],
		round(_sum[Stat.FX_LIVE] / n), _max[Stat.FX_LIVE],
		spawned - _spawned_at, describes - _describes_at, _templates, _types,
	]
	_spawned_at = spawned
	_describes_at = describes
	return line


# The TOP largest (reason, mod) counts of FxHost's and the report's own.
func _end_line(dropped: Dictionary) -> String:
	var rows := []
	var total := 0
	for counts in [dropped, _unsupported]:
		for reason in counts:
			var by_mod = counts[reason]
			if not by_mod is Dictionary:
				continue
			for mod in by_mod:
				var nodes: int = by_mod[mod]
				total += nodes
				rows.append([nodes, plain(str(reason), true), plain(str(mod))])
	if rows.empty():
		return "Battle end: every code-made visual node seen went to clients"
	rows.sort_custom(self, "_before")
	var parts := []
	var listed := 0
	for row in rows.slice(0, TOP - 1):
		parts.append("%d %s (%s)" % row)
		listed += row[0]
	var text := "Battle end: %d code-made visual nodes not mirrored: %s" % [total, ", ".join(parts)]
	if rows.size() > TOP:
		text += "; %d more in %d other kinds" % [total - listed, rows.size() - TOP]
	return text


func _before(a: Array, b: Array) -> bool:
	if a[0] != b[0]:
		return a[0] > b[0]
	return a[1] + a[2] < b[1] + b[2]


func _log(lines: Array) -> void:
	last_lines = lines
	for line in lines:
		ModLoaderLog.info(line, LOG_NAME)


# The <id> of a res://mods-unpacked/<id>/ path, "unknown" for none, "other" when it is not plain.
static func mod_id(path: String) -> String:
	if not path.begins_with(MODS_DIR) or path.find("/", MODS_DIR.length()) < 0:
		return "unknown"
	return plain(path.substr(MODS_DIR.length()).split("/")[0])


# The text when it has plain characters only (and spaces, if allowed), else "other".
static func plain(text: String, spaces := false) -> String:
	if text.empty() or text.length() > MAX_NAME_LENGTH:
		return "other"
	for i in text.length():
		if PLAIN_CHARS.find(text[i]) < 0 and not (spaces and text[i] == " "):
			return "other"
	return text


static func _script_path(object: Object) -> String:
	var script = object.get_script()
	return script.resource_path if script is Script else ""
