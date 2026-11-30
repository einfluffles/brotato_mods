extends Reference
# Puppets and effects put into main's pool in the first frames of a battle, decided in the frame
# that loads its scene. Instancing a scene with particles (every unit, explosions, hit effects)
# makes the graphics driver wait for the GPU once in the frame it happens in: up to a few frames'
# time on a slow machine, for every frame with one. So the nodes come in a few big batches, not
# one per frame. How many of a scene comes from what the last battle with it used. Pose layouts
# (an instance each) are derived here too. One instance per session.

const PuppetEntity := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/puppet_entity.gd"
)
const AnimMirror := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/anim_mirror.gd")
const ClientReport := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/client_report.gd"
)
const LOG_NAME := "einfluffles-BrotatoTogether:BattleClient"
const PREPARED_META := "brotato_together_prepared"  # scene path, until a battle takes the node
const ENEMIES := 6  # per enemy type no earlier battle used any of
const EXPLOSIONS := 4  # likewise per explosion scene
# EffectsManager's exports: how many of each (hits come in bursts).
const EFFECTS := {
	"hit_particles": 12,
	"hit_effect": 12,
	"gold_pickup_particles": 4,
	"crit_particles": 4,
	"heal_particles": 2,
	"stats_boost_particles": 2,
	"speed_removed_particles": 2,
	"one_shot_particles": 2,
}
const MAX_PER_TYPE := 40
const MAX_TOTAL := 200
# A fill takes at most MAX_FRAMES frames and makes for at least FRAME_USEC in each, so a small one
# is done in one frame. After a frame that took SLOW_FRAME_USEC outside its nodes (a GPU wait on a
# slow PC: 57 to 100 ms; a 30 fps frame: 33), the next one makes the rest (docs: Prepared
# puppets).
const MAX_FRAMES := 8
const FRAME_USEC := 4000
const SLOW_FRAME_USEC := 50000

# Scene path -> how many to make (0: none). Kept across battles.
var needed := {}
var last_fresh := {}  # the last battle's instanced ones per scene path
var max_frames := MAX_FRAMES
var frame_usec := FRAME_USEC
var slow_usec := SLOW_FRAME_USEC
# Of the last fill:
var frames := 0
var worst_frame_usec := 0
var spent_usec := 0
var hurried := false  # a slow frame: the rest in the next one
var _prepared := {}  # this battle: scene path -> to make here
var _taken := {}  # this battle: scene path -> made here and used
var _fresh := {}  # this battle: scene path -> instanced in it (none left in the pool)
var _scenes := {}  # scene path -> PackedScene: the same resource (pool id) in every battle
var _queue := []  # [PackedScene, effect name or ""]: one node each
var _next := 0
var _firsts := {}  # scene path -> the instance that told an unseen scene's kind
var _made := {}  # this fill: scene path -> made
var _last_idle_usec := 0  # 0: the fill's first idle frame is still to come
var _last_rest_usec := 0  # the last batch without its first node
var _tree: SceneTree = null  # filling
var _client: Node = null
var _main: Node = null
var _main_id := 0


# A pooled node about to be used: the scene path if it was made here (and no longer counts as
# such), else "".
static func take(node: Node) -> String:
	if not node.has_meta(PREPARED_META):
		return ""
	var path: String = node.get_meta(PREPARED_META)
	node.remove_meta(PREPARED_META)
	return path


func note_taken(path: String, count := 1) -> void:
	_taken[path] = _taken.get(path, 0) + count


func note_fresh(path: String, count := 1) -> void:
	_fresh[path] = _fresh.get(path, 0) + count


# What this battle used becomes what the next one makes; made and unused halves each battle.
func remember() -> void:
	stop()
	for path in _prepared:
		var used: int = _taken.get(path, 0) + _fresh.get(path, 0)
		needed[path] = int(max(used, _prepared[path] / 2))
	for path in _fresh:
		if not _prepared.has(path):
			needed[path] = _fresh[path]
	last_fresh = _fresh
	_prepared = {}
	_taken = {}
	_fresh = {}


# types: idx -> PackedScene of the battle. Also makes scenes earlier battles used that have no type
# yet (their TYPE_DEF comes later). Decides here what to make (the pose layouts and the first
# instance of an unseen scene too); the nodes come over the next frames (_on_idle_frame). Returns
# how many nodes it will make.
func fill(client: Node, main: Node, types: Dictionary) -> int:
	stop()
	frames = 0
	worst_frame_usec = 0
	spent_usec = 0
	hurried = false
	var scenes := {}  # path -> PackedScene, each once (a scene can have several type indices)
	for idx in types:
		var scene = types[idx]
		if scene is PackedScene:
			scenes[scene.resource_path] = scene
	for path in needed:
		if needed[path] > 0 and not scenes.has(path) and _scenes.has(path):
			scenes[path] = _scenes[path]
	var counts := {}
	for path in scenes:
		var scene: PackedScene = scenes[path]
		if not client._mirror._boss_present(scene):
			continue
		_scenes[path] = scene
		client._pose.layout_of(path)
		var count: int = needed.get(path, -1)
		if count < 0:  # not seen yet: its kind decides
			var first: Node = scene.instance()
			count = _default_count(first)
			needed[path] = count
			if count > 0:
				_firsts[path] = first
			else:
				first.free()
		if count > 0:
			counts[path] = int(min(count, MAX_PER_TYPE))
	_queue_effects(main)
	var order: Array = counts.keys()
	order.sort_custom(ByCount.new(counts), "first")  # a big horde cannot take the whole budget
	for path in order:
		var count: int = int(min(counts[path], max(0, MAX_TOTAL - _queue.size())))
		if count < 1:
			continue
		_prepared[path] = count
		_made[path] = 0
		for _k in count:
			_queue.append([scenes[path], ""])
	if _queue.empty():
		stop()
		return 0
	_client = client
	_main = main
	_main_id = main.get_instance_id()
	_tree = client.get_tree()
	_tree.connect("idle_frame", self, "_on_idle_frame")
	return _queue.size()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:  # dropped mid-fill
		for path in _firsts:
			if is_instance_valid(_firsts[path]):
				_firsts[path].free()


func filling() -> bool:
	return _tree != null


# Ends a fill; what it did not make yet stays unmade (a spawn instances it fresh). _prepared keeps
# the plan, so a battle cut short still halves it. Safe while the battle scene is gone.
func stop() -> void:
	for path in _firsts:
		if is_instance_valid(_firsts[path]):
			_firsts[path].free()
	_firsts = {}
	_made = {}
	_queue = []
	_next = 0
	_last_idle_usec = 0
	_last_rest_usec = 0
	if _tree != null and _tree.is_connected("idle_frame", self, "_on_idle_frame"):
		_tree.disconnect("idle_frame", self, "_on_idle_frame")
	_tree = null
	_client = null
	_main = null
	_main_id = 0


# One frame of the fill: an even share of what is left (the last frame all of it), and more while
# the frame has used less than frame_usec. Not in the frame right after the loading one: this
# signal comes before ClientReport's _process, so that frame still counts to the stall.
func _on_idle_frame() -> void:
	if not (
		is_instance_valid(_client) and is_instance_valid(_main) and _main.is_inside_tree()
		and _client._main_id == _main_id
	):
		stop()  # the battle ended or its scene went
		return
	var started := OS.get_ticks_usec()
	var previous := _last_idle_usec
	_last_idle_usec = started
	if previous == 0:
		return
	# The first node of a frame pays the GPU wait if instancing does; else it shows after the batch.
	if frames > 0 and started - previous - _last_rest_usec > slow_usec:
		hurried = true
	var rest := _queue.size() - _next
	var quota := rest if hurried else int(ceil(float(rest) / max(1, max_frames - frames)))
	var first_usec := -1
	while _next < _queue.size():
		_step(_queue[_next])
		_next += 1
		if first_usec < 0:
			first_usec = OS.get_ticks_usec() - started
		quota -= 1
		if quota <= 0 and OS.get_ticks_usec() - started >= frame_usec:
			break
	var usec := OS.get_ticks_usec() - started
	_last_rest_usec = usec - first_usec
	spent_usec += usec
	worst_frame_usec = int(max(worst_frame_usec, usec))
	frames += 1
	ClientReport.mark(ClientReport.Mark.PUPPET_SETUP, usec)
	if _next < _queue.size():
		return
	var count := _queue.size()
	stop()
	ModLoaderLog.info(
		(
			"Prepared %d puppets and effects for the battle in %d frames%s (worst %.1f ms, %.1f in all)"
			% [
				count, frames, " (rushed after a slow one)" if hurried else "",
				worst_frame_usec / 1000.0, spent_usec / 1000.0
			]
		),
		LOG_NAME
	)


func _step(entry: Array) -> void:
	var scene: PackedScene = entry[0]
	if entry[1] != "":
		_make_effect(_main, scene)
		return
	var path := scene.resource_path
	var fresh: int = _fresh.get(path, 0) + _client._feedback.fresh.get(path, 0)  # units, explosions
	if _made[path] + fresh >= _prepared[path]:
		return  # the battle instanced them before the fill got here
	var node: Node = _firsts[path] if _firsts.has(path) else scene.instance()
	_firsts.erase(path)
	_make(_client, _main, scene, node)
	_made[path] += 1


class ByCount:
	var counts: Dictionary

	func _init(by_path: Dictionary) -> void:
		counts = by_path

	func first(a: String, b: String) -> bool:
		return counts[a] < counts[b] or (counts[a] == counts[b] and a < b)


static func _default_count(node: Node) -> int:
	if node is PlayerExplosion:
		return EXPLOSIONS
	if node is Enemy and not node is Boss:
		return ENEMIES
	return 0


# Into the tree once (its _ready runs as for a puppet the battle makes), then into main's pool the
# way the game pools it, so EntityMirror._spawn and FeedbackMirror.explode take it from there.
static func _make(client: Node, main: Node, scene: PackedScene, node: Node) -> void:
	var pool_id: int = scene.get_instance_id()
	if not main._pool.has(pool_id):
		main._pool[pool_id] = []
	if node is PlayerExplosion:
		main.add_explosion(node)
		node.sound_played = true
		node._hitbox.disable()
	else:
		client._mirror._container_for(node).add_child(node)
	node.pool_id = pool_id
	node.set_meta(PREPARED_META, scene.resource_path)
	PuppetEntity.puppetize(node)
	AnimMirror.detach_game_handlers(node)
	node.get_parent().remove_child(node)
	main._pool[pool_id].push_back(node)


# Hit and pickup effects the way EffectsManager.play makes them, into the same pool.
func _queue_effects(main: Node) -> void:
	var manager = main.get("_effects_manager")
	if manager == null:
		return
	for name in EFFECTS:
		var scene = manager.get(name)
		if scene is PackedScene:
			for _k in EFFECTS[name]:
				_queue.append([scene, name])


static func _make_effect(main: Node, scene: PackedScene) -> void:
	var manager: Node = main._effects_manager
	var pool_id: int = scene.get_instance_id()
	if not main._pool.has(pool_id):
		main._pool[pool_id] = []
	var effect: Node = scene.instance()
	main.add_effect(effect)
	effect.connect("finished", manager, "on_graphical_effect_finished")
	effect.set_meta("pool_id", pool_id)
	effect.get_parent().remove_child(effect)
	main._pool[pool_id].push_back(effect)
