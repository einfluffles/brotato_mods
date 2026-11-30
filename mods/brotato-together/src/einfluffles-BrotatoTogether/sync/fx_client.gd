extends Reference
# The client's half of the FX mirror (the host's is sync/fx_host.gd, the rules both follow are
# sync/fx_rules.gd): one instance, cleared per battle.
#
# Rebuilds each template once under SceneDescription's rules (no script, no class outside
# FxRules.CLASSES), instances it under the parent, blends the values between the two rendered
# snapshots and frees a node that is no longer listed. A node a puppet made itself (an entity's
# _ready runs on both machines) stands in for the host's (_twin).

const FxCodec := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_codec.gd")
const FxRules := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_rules.gd")
const SceneDescription := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/scene_description.gd"
)
const FX_META := "einfluffles_together_fx"  # a client's node made from a template
const TEXTURE_PROP := 7  # FxCodec.PROPS' texture

var _skipped := FxRules.skipped()  # names a template never holds
var _prototypes := {}  # template idx -> Node (out of the tree), null: rejected
var _nodes := {}  # fx id -> [node, spawn, applied values]
var _twins := {}  # fx id -> [spawn, instance id of the puppet's own node]
var _applied_to := {}
var _missing := false  # a listed node is waiting for its template or parent
var _warned := {}


# FX_TEMPLATE, for the battle this client is in, or for the start queued while a scene loads,
# which takes them along (define_all).
func take(body, battle_id: int, queued: Dictionary) -> void:
	if typeof(body) != TYPE_DICTIONARY or typeof(body.get("idx")) != TYPE_INT:
		return
	if typeof(body.get("battle_id")) != TYPE_INT:
		return
	if body.get("battle_id") == battle_id:
		define(body.idx, body.get("data"))
	elif not queued.empty() and body.get("battle_id") == queued.get("battle_id"):
		if typeof(queued.get("fx")) != TYPE_DICTIONARY:
			queued["fx"] = {}
		if queued.fx.size() < FxRules.MAX_TEMPLATES:
			queued.fx[body.idx] = body.get("data")


func define_all(descriptions) -> void:
	if typeof(descriptions) == TYPE_DICTIONARY:
		for idx in descriptions:
			define(idx, descriptions[idx])


# A template. Once per index and battle.
func define(idx, description) -> void:
	if typeof(idx) != TYPE_INT or idx < 0 or idx >= FxRules.MAX_TEMPLATES:
		return
	if _prototypes.has(idx):
		return
	var built = _rebuild(description)
	if built is String:
		_warn(str(idx), "Rejected the host's FX template %d: %s" % [idx, built.left(200)])
		_prototypes[idx] = null
		return
	_prototypes[idx] = built
	_missing = true


# The prototype of a template, or why not. What snapshots carry is never in a template.
func _rebuild(description):
	var size := var2bytes(description).size()
	if size > FxRules.MAX_TEMPLATE_BYTES:
		return "%d B" % size
	if typeof(description) == TYPE_ARRAY and description.size() == 3:
		var properties = description[1]
		if typeof(properties) == TYPE_ARRAY:
			for j in range(0, properties.size(), 2):
				if typeof(properties[j]) == TYPE_STRING and _skipped.has(properties[j]):
					return "the value %s" % properties[j]
	var built = SceneDescription.new().rebuild_node(
		description, FxRules.CLASSES, FxRules.RESOURCE_CLASSES
	)
	if built is CPUParticles2D:
		built.fixed_fps = int(clamp(built.fixed_fps, 0, FxRules.MAX_FIXED_FPS))
		built.amount = int(clamp(built.amount, 1, FxRules.MAX_AMOUNT))
	if built is Line2D:
		built.round_precision = int(clamp(built.round_precision, 1, FxRules.MAX_ROUND_PRECISION))
	if built is Node:
		built.set_meta(FX_META, true)
	return built


# Frees what this battle made and starts over. Nodes still listed are in the tree (a node that
# leaves it is dropped at once, _on_node_exiting), so none of them is freed already.
func clear() -> void:
	for id in _nodes.keys():
		var node: Node = _nodes[id][0]
		_nodes.erase(id)
		node.disconnect("tree_exiting", self, "_on_node_exiting")
		node.queue_free()
	for prototype in _prototypes.values():
		if prototype != null:
			prototype.free()
	_prototypes.clear()
	_twins.clear()
	_applied_to = {}
	_missing = false
	_warned.clear()


# Fills view.fx_by_id {fx id: [spawn, values]} for the listed nodes whose spawn is known, values
# filled from earlier snapshots. The caller owns cache, which is empty at battle start.
static func resolve(view: Dictionary, cache: Dictionary) -> void:
	if not cache.has("fx"):
		cache["fx"] = {}  # fx id -> [spawn, its t, values, their t]
		cache["fx_t"] = -1
	var known: Dictionary = cache.fx
	var t: int = view.t
	var listed := {}
	var current := {}
	for entry in view.get("fx", []):
		var id: int = entry[0]
		listed[id] = true
		var state = known.get(id)
		if state == null:
			state = [null, -1, _blank(null), _blank(-1)]
			known[id] = state
		var spawn = entry[1]
		if spawn != null and t >= state[1]:
			if state[0] != null and state[0] != spawn:  # another node under a reused id
				state[2] = _blank(null)
				state[3] = _blank(-1)
			state[0] = spawn
			state[1] = t
		var values: Array = entry[2]
		for i in values.size():
			if values[i] != null and t >= state[3][i]:
				state[2][i] = values[i]
				state[3][i] = t
		if state[0] != null:
			current[id] = [state[0], state[2].duplicate()]
	if t >= cache.fx_t:
		cache.fx_t = t
		for id in known.keys():
			if not listed.has(id):
				known.erase(id)  # gone on the host
	view["fx_by_id"] = current


static func _blank(value) -> Array:
	var values := []
	values.resize(FxCodec.PROPS.size())
	if value != null:
		for i in values.size():
			values[i] = value
	return values


# Every rendered frame: from and to are the snapshots around render time; entities and types are
# BattleClient's (net id -> puppet, type idx -> resource).
func apply(
	main: Node,
	entities: Dictionary,
	types: Dictionary,
	from: Dictionary,
	to: Dictionary,
	alpha: float
) -> void:
	var now: Dictionary = to.get("fx_by_id", {})
	if not to == _applied_to:
		_applied_to = to
		for id in _nodes.keys():
			var entry = now.get(id)
			if entry == null or entry[0] != _nodes[id][1]:
				_drop(id)
		for id in _twins.keys():
			var entry = now.get(id)
			if entry == null or entry[0] != _twins[id][0]:
				_twins.erase(id)
		_missing = true
	if _missing:
		_missing = false
		for id in now:
			if _nodes.has(id) or _twins.has(id):
				continue
			if not _spawn(main, entities, types, id, now[id]):
				_missing = true
	var before: Dictionary = from.get("fx_by_id", {})
	for id in _nodes:
		var entry = now.get(id)
		if entry == null:
			continue
		var old = before.get(id)
		var from_values = old[1] if old != null and old[0] == entry[0] else null
		_apply_values(_nodes[id], from_values, entry[1], alpha, types)


func _spawn(main: Node, entities: Dictionary, types: Dictionary, id: int, entry: Array) -> bool:
	var spawn: Array = entry[0]
	var prototype = _prototypes.get(spawn[0])
	if prototype == null:
		return false
	var parent := _parent_node(main, entities, spawn[1], spawn[2])
	if parent == null:
		return false
	if spawn[1] == FxCodec.Parent.ENTITY:
		var twin := _twin(parent, prototype, entry[1], types)
		if twin != null:
			_twins[id] = [spawn, twin.get_instance_id()]
			return true
	var node: Node = prototype.duplicate()
	var record := [node, spawn, _blank(null)]
	_apply_values(record, null, entry[1], 1.0, types)  # before it is drawn once
	parent.add_child(node)
	node.connect("tree_exiting", self, "_on_node_exiting", [id, node])
	_nodes[id] = record
	return true


# The puppet's own node that stands for the host's one: made in code (an entity's _ready, which a
# puppet runs too: Kozmik's neutral glow), of the class and with the texture, not yet taken.
func _twin(parent: Node, prototype: Node, values: Array, types: Dictionary) -> Node:
	var texture = null
	var texture_value = values[TEXTURE_PROP]
	if texture_value != null and texture_value > 0:
		texture = types.get(texture_value - 1)
	var taken := {}
	for id in _twins:
		taken[_twins[id][1]] = true
	for child in parent.get_children():
		if child.filename != "" or child.owner != null or child.has_meta(FX_META):
			continue
		if FxRules._game_owned(child):  # the warning line pose.gd draws
			continue
		if child.get_class() != prototype.get_class() or taken.has(child.get_instance_id()):
			continue
		if child.get("texture") == texture:
			return child
	return null


func _parent_node(main: Node, entities: Dictionary, kind: int, value: int) -> Node:
	var parent = null
	match kind:
		FxCodec.Parent.MAIN:
			parent = main
		FxCodec.Parent.CONTAINER:
			if value < FxCodec.CONTAINERS.size():
				parent = main.get(FxCodec.CONTAINERS[value])
		FxCodec.Parent.PLAYER:
			var players = main.get("_players")
			if players is Array and value < players.size():
				parent = players[value]
		FxCodec.Parent.ENTITY:
			parent = entities.get(value)
		FxCodec.Parent.FX:
			var record = _nodes.get(value)
			parent = record[0] if record != null else null
	if not is_instance_valid(parent) or not parent is Node or not parent.is_inside_tree():
		return null
	return parent


# A puppet that is pooled or freed takes its FX nodes out of the tree: they go, and come back
# under the parent while still listed.
func _on_node_exiting(id: int, node: Node) -> void:
	var record = _nodes.get(id)
	if record != null and record[0] == node:
		_nodes.erase(id)
		_missing = true
	node.disconnect("tree_exiting", self, "_on_node_exiting")
	node.queue_free()


func _drop(id: int) -> void:
	var node: Node = _nodes[id][0]
	_nodes.erase(id)
	node.disconnect("tree_exiting", self, "_on_node_exiting")
	node.queue_free()


func _apply_values(
	record: Array, from_values, values: Array, alpha: float, types: Dictionary
) -> void:
	var node: Node = record[0]
	var applied: Array = record[2]
	for i in values.size():
		var value = values[i]
		if value == null:
			continue
		var kind: int = FxCodec.PROPS[i][1]
		var start = from_values[i] if from_values != null else null
		if alpha < 1.0 and start != null and kind in FxCodec.BLENDED and not _same(start, value):
			value = _blend(kind, start, value, alpha)
		if applied[i] != null and _same(applied[i], value):
			continue
		if _set_value(node, FxCodec.PROPS[i][0], value, types):
			applied[i] = value


static func _same(a, b) -> bool:
	return typeof(a) == typeof(b) and a == b


static func _blend(kind: int, a, b, alpha: float):
	match kind:
		FxCodec.Kind.ANGLE:
			return lerp_angle(a, b, alpha)
		FxCodec.Kind.DEGREES:
			return rad2deg(lerp_angle(deg2rad(a), deg2rad(b), alpha))
		FxCodec.Kind.COLOR:
			return a.linear_interpolate(b, alpha)
		FxCodec.Kind.FLOAT:
			return lerp(a, b, alpha)
	return a.linear_interpolate(b, alpha)  # POS, SCALE


# Values from the network: only what the node has, in its range. false: try again (a texture
# whose TYPE_DEF has not come yet).
static func _set_value(node: Node, name: String, value, types: Dictionary) -> bool:
	match name:
		"texture":
			var texture = types.get(value - 1) if value > 0 else null
			if value > 0 and not types.has(value - 1):
				return false
			node.set(name, texture if texture is Texture else null)
			return true
		"frame":
			if node is Sprite:
				value = int(min(value, node.hframes * node.vframes - 1))
		"amount":
			value = int(clamp(value, 1, FxRules.MAX_AMOUNT))
		"animation":
			var frames = node.get("frames")
			if not frames is SpriteFrames or not frames.has_animation(value):
				return true
	node.set(name, value)
	return true


func _warn(key: String, text: String) -> void:
	FxRules.warn(_warned, key, text)
