extends Reference
# The host's telemetry in its own log, one instance per BattleHost: a line per 10 s of battle
# (what building a snapshot cost, of which the FX capture, its bytes, entities and FX nodes, and
# while the position budget was engaged, the positions sent, of which forced (sent whatever the
# budget), and the oldest),
# and a line at the battle's end with the code-made visual nodes clients did not get, by reason
# and mod. Nothing personal goes in: numbers, engine class names, fixed reasons and mod ids (the
# <id> of res://mods-unpacked/<id>/, plain characters only).
#
# FxHost.counters never sees classes outside FxRules.CLASSES, so the report counts those itself
# ("class <name>"): code-made visual nodes (CanvasItems, not NOT_VISUAL) that enter main, WATCHED
# or a player (where Kozmik puts its hazards and auras) from main's ready on, with the code-made
# nodes they hold as they enter. Each node entering one costs 0.5 to 1 us, so no tree-wide
# node_added, and none of the game's other pooled containers (entities, births, gold,
# consumables, fire puddles, effects, explosions), which a busy wave fills many times a snapshot.
# Not counted: what is added later to a code-made node, nodes under entities or in those
# containers.

enum Stat { BUILD, FX, BYTES, PACKETS, ENTITIES, FX_LIVE }

const FxRules := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_rules.gd")
const LOG_NAME := "einfluffles-BrotatoTogether:HostReport"
const SNAPSHOT_HZ := 30  # BattleHost.SNAPSHOT_HZ
const LINE_SEC := 10
const SNAPSHOTS_PER_LINE := LINE_SEC * SNAPSHOT_HZ
const WATCHED := ["_gpe_container"]  # main's; also acid and petrol puddles, a few a second
# Drawing nothing of their own; a code-made one is still walked for what it holds.
const NOT_VISUAL := [
	"AudioStreamPlayer2D",
	"Bone2D",
	"Camera2D",
	"CollisionObject2D",
	"CollisionPolygon2D",
	"CollisionShape2D",
	"Joint2D",
	"Listener2D",
	"Navigation2D",
	"NavigationPolygonInstance",
	"Path2D",
	"PathFollow2D",
	"Position2D",
	"RayCast2D",
	"RemoteTransform2D",
	"Skeleton2D",
	"VisibilityNotifier2D",
	"YSort",
]
const MAX_WALK := 256  # nodes of one code-made subtree
const PACKET_BYTES := 1200
const TOP := 5
const MODS_DIR := "res://mods-unpacked/"
const PLAIN_CHARS := "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-"
const MAX_NAME_LENGTH := 64

var last_lines := []  # of the last log call (tests)

var _main_id := 0  # the battle's main, 0: no battle
var _watched := []  # nodes whose child_entered_tree is connected
var _unsupported := {}  # "class <name>" -> {mod id -> nodes}
var _visual := {}  # class -> whether it draws (not NOT_VISUAL)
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
var _budget := []  # of the window's snapshots with the budget engaged: count, sent, forced, oldest


func _init() -> void:
	_new_window()


# From main's ready (BattleHost._watch_fx). A main not seen yet starts the report over.
func watch(main: Node) -> void:
	if main.get_instance_id() != _main_id:
		_stop()
		_main_id = main.get_instance_id()
	_watch(main)


# Before a snapshot is built. The first one also watches players made after main's ready.
func begin(main: Node) -> void:
	if _snapshots == 0 or main.get_instance_id() != _main_id:
		watch(main)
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


# SnapshotBudget.stats of the snapshot just built (sync/snapshot_budget.gd).
func budget(stats: Dictionary) -> void:
	if _main_id == 0 or not stats.engaged:
		return
	_budget[0] += 1
	_budget[1] += stats.sent
	_budget[2] += stats.forced
	_budget[3] = int(max(_budget[3], stats.oldest))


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
	if _snapshots > 0:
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
	_budget = [0, 0, 0, 0]
	_sum = []
	_max = []
	for _i in Stat.size():
		_sum.append(0)
		_max.append(0)


# Overridden by tests.
func _now() -> int:
	return OS.get_ticks_usec()


# Connects the parents not connected yet.
func _watch(main: Node) -> void:
	var parents := [main]
	for name in WATCHED:
		parents.append(main.get(name))
	var players = main.get("_players")
	if players is Array:
		parents += players
	for parent in parents:
		if not is_instance_valid(parent) or not parent is Node or parent in _watched:
			continue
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


# The checks FxHost._on_node_added makes, for the classes it leaves out.
func _on_child_entered(node: Node) -> void:
	if node.filename != "" or node.owner != null:
		return
	if node.get_child_count() > 0:
		_walk(node)
	elif node is CanvasItem and not node.get_class() in FxRules.CLASSES:
		_count(node, "unknown")


# A code-made node with the code-made nodes it holds. The mod is a node's own script or texture,
# else that of the nearest one above it in the subtree: the watched parents' scripts may be other
# mods' extensions (main, player).
func _walk(root: Node) -> void:
	var stack := [[root, "unknown"]]
	var walked := 0
	while not stack.empty() and walked < MAX_WALK:
		var entry: Array = stack.pop_back()
		var node: Node = entry[0]
		walked += 1
		_count(node, entry[1])
		if node.get_child_count() == 0:
			continue
		var mod := _own_mod(node)
		mod = entry[1] if mod == "unknown" else mod
		for child in node.get_children():
			if child.filename == "" and child.owner == null:
				stack.append([child, mod])


# above: the mod of the subtree above it
func _count(node: Node, above: String) -> void:
	if not node is CanvasItem:
		return
	var klass := str(node.get_class())  # a script can override it
	klass = klass if ClassDB.class_exists(klass) else "other"
	if klass in FxRules.CLASSES or not _draws(klass):
		return
	var mod := _own_mod(node)
	mod = above if mod == "unknown" else mod
	var by_mod: Dictionary = _unsupported.get("class " + klass, {})
	by_mod[mod] = by_mod.get(mod, 0) + 1
	_unsupported["class " + klass] = by_mod


func _draws(klass: String) -> bool:
	var draws = _visual.get(klass)
	if draws == null:
		draws = true
		for base in NOT_VISUAL:
			draws = draws and not ClassDB.is_parent_class(klass, base)
		_visual[klass] = draws
	return draws


static func _own_mod(node: Node) -> String:
	var mod := mod_id(_script_path(node))
	var texture = node.get("texture")
	if mod == "unknown" and texture is Texture:
		mod = mod_id(texture.resource_path)
	return mod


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
	if _budget[0] > 0:
		var engaged := float(_budget[0])
		line += "; budget engaged in %d: positions avg %d, forced avg %d, oldest %d snapshots" % [
			_budget[0], round(_budget[1] / engaged), round(_budget[2] / engaged), _budget[3]
		]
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
