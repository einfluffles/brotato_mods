extends Reference
# Visual nodes made in code during a wave by logic only the host runs: Kozmik's item effects,
# hazards and zone events, the game's stampede arrow. Host: one instance per battle; client: one,
# cleared per battle.
#
# Host: every node made in code (no scene file, no owner) of a class in CLASSES that enters the
# tree under main, one of its CONTAINERS, a player, a mirrored entity or another such node. At
# the next snapshot it is described once as a template (its stored values that differ from a
# new node of its class, without script and without the values snapshots carry) and listed in
# every snapshot (sync/fx_codec.gd) with an fx id, its template and parent, and the PROPS that
# changed. Scripted nodes (Kozmik's hazard) go as their class, without the script.
# Client: rebuilds each template once under SceneDescription's rules (no script, no class
# outside CLASSES), instances it under the parent, blends the values between the two rendered
# snapshots and frees a node that is no longer listed. A node a puppet made itself (an entity's
# _ready runs on both machines) stands in for the host's (_twin).

enum Rec { ID, SPAWN, NODE, PROPS, WIRE, CHANGED, BORN }

const FxCodec := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_codec.gd")
const SceneDescription := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/scene_description.gd"
)
const LOG_NAME := "einfluffles-BrotatoTogether:FxMirror"
const CLASSES := [
	"AnimatedSprite",
	"CPUParticles2D",
	"ColorRect",
	"Label",
	"Line2D",
	"Node2D",
	"Polygon2D",
	"Sprite",
]
const RESOURCE_CLASSES := [
	"CanvasItemMaterial", "Curve", "Gradient", "ShaderMaterial", "SpriteFrames"
]
const TEXTURE_EXTENSIONS := ["jpeg", "jpg", "png", "res", "svg", "tres", "webp"]
const NET_ID_META := "brotato_together_net_id"  # BattleHost.NET_ID_META
const REPEAT := 3  # snapshots a value or the spawn data is sent for after it changes
const REFRESH := 15  # snapshots between full resends, staggered by fx id
const MAX_LIVE := FxCodec.MAX_FX
const MAX_TEMPLATES := 256  # per battle
const MAX_TEMPLATE_BYTES := 4096
# Values from the network must not cost much memory or time: particles, their steps per second,
# a line's round joints.
const MAX_AMOUNT := 1024
const MAX_FIXED_FPS := 60
const MAX_ROUND_PRECISION := 32
const MAX_WARNINGS := 16
const FX_META := "einfluffles_together_fx"  # a client's node made from a template
const TEXTURE_PROP := 7  # FxCodec.PROPS' texture

var templates := []  # host: idx -> description

# Not in a template: what snapshots carry, and what only says where the node is.
var _skipped := {
	"global_position": true,
	"global_rotation": true,
	"global_scale": true,
	"global_transform": true,
	"margin_bottom": true,  # rect_position and rect_size
	"margin_left": true,
	"margin_right": true,
	"margin_top": true,
	"rect_global_position": true,
	"transform": true,
}

# host
var _template_ids := {}  # description bytes (hex) -> idx
var _main_id := 0
var _tree: SceneTree = null
var _pending := {}  # instance id -> node, in the order they entered the tree
var _records := {}  # instance id -> Rec array
var _ids := {}  # fx ids of the records
var _last_ids := {}  # fx ids in the last snapshot: not reused yet
var _next_id := 0
var _props_of := {}  # class -> PoolIntArray of the PROPS it has
var _texture_types := {}  # texture -> its value (_texture_type), for this battle
var _defaults := {}  # class -> a new node of it (out of the tree), freed by stop()
var _warned := {}

# client
var _prototypes := {}  # template idx -> Node (out of the tree), null: rejected
var _nodes := {}  # fx id -> [node, spawn, applied values]
var _twins := {}  # fx id -> [spawn, instance id of the puppet's own node]
var _applied_to := {}
var _missing := false  # a listed node is waiting for its template or parent


func _init() -> void:
	for prop in FxCodec.PROPS:
		_skipped[prop[0]] = true


# Host: from main's ready on (a client runs main._ready itself, so nothing made before counts).
func watch(main: Node) -> void:
	_main_id = main.get_instance_id()
	_tree = main.get_tree()
	if not _tree.is_connected("node_added", self, "_on_node_added"):
		_tree.connect("node_added", self, "_on_node_added")


func watching(main: Node) -> bool:
	return _tree != null and _main_id == main.get_instance_id()


# Host: the battle is over. Also frees the class defaults.
func stop() -> void:
	if _tree != null and _tree.is_connected("node_added", self, "_on_node_added"):
		_tree.disconnect("node_added", self, "_on_node_added")
	_tree = null
	_pending.clear()
	_records.clear()
	_ids.clear()
	_texture_types.clear()
	for node in _defaults.values():
		node.free()
	_defaults.clear()


# Every node entering the tree during a wave: only cheap checks here.
func _on_node_added(node: Node) -> void:
	if node.filename != "" or node.owner != null or not node.get_class() in CLASSES:
		return
	var key := node.get_instance_id()
	_pending[key] = node
	if not node.is_connected("tree_exiting", self, "_on_exiting"):
		node.connect("tree_exiting", self, "_on_exiting", [key])


func _on_exiting(key: int) -> void:
	_pending.erase(key)
	var record = _records.get(key)
	if record != null:
		_ids.erase(record[Rec.ID])
		_records.erase(key)


# Host: the snapshot's FX entries (FxCodec). live: the net ids of this snapshot's entities;
# type_idx(path) -> idx, new_template(idx, description) sends it.
func capture(
	main: Node, live: Dictionary, snapshot_count: int, type_idx: FuncRef, new_template: FuncRef
) -> Array:
	for key in _pending.keys():
		var node: Node = _pending[key]
		_pending.erase(key)
		if _records.size() >= MAX_LIVE:
			_warn("cap", "More than %d FX nodes: the others are not mirrored" % MAX_LIVE)
			continue
		var parent := _parent_ref(main, node.get_parent(), live)
		if parent.empty() or _game_owned(node):
			continue
		var template := _template_of(node, new_template)
		if template < 0:
			continue
		var id := _new_id()
		_ids[id] = true
		var spawn := [template, parent[0], parent[1]]
		_records[key] = [id, spawn, node, _props(node), [], [], snapshot_count]
	var entries := []
	var listed := {}
	for key in _records:
		var record: Array = _records[key]
		var spawn: Array = record[Rec.SPAWN]
		# Its entity left the snapshots (died), or its FX parent is not listed: the client's
		# node goes, and one that is listed again goes out as new.
		var gone: bool = spawn[1] == FxCodec.Parent.ENTITY and not live.has(spawn[2])
		if gone or spawn[1] == FxCodec.Parent.FX and not listed.has(spawn[2]):
			record[Rec.WIRE] = []
			record[Rec.CHANGED] = []
			record[Rec.BORN] = snapshot_count + 1
			continue
		var id: int = record[Rec.ID]
		var refresh: bool = (snapshot_count + id) % REFRESH == 0
		var values := _values(record, snapshot_count, refresh, type_idx)
		var new: bool = snapshot_count - record[Rec.BORN] < REPEAT
		entries.append([id, spawn if new or refresh else null, values])
		listed[id] = true
	_last_ids = listed
	return entries


func _values(record: Array, snapshot_count: int, refresh: bool, type_idx: FuncRef) -> Array:
	var node: Node = record[Rec.NODE]
	var props: PoolIntArray = record[Rec.PROPS]
	var wire: Array = record[Rec.WIRE]
	var changed: Array = record[Rec.CHANGED]
	var values := []
	values.resize(FxCodec.PROPS.size())
	for k in props.size():
		var p: int = props[k]
		var kind: int = FxCodec.PROPS[p][1]
		var value = node.get(FxCodec.PROPS[p][0])
		if kind == FxCodec.Kind.TYPE:
			value = _texture_type(value, type_idx)
		var q = FxCodec.quantize(kind, value)
		if k >= wire.size():
			wire.append(q)
			changed.append(snapshot_count)
		elif wire[k] != q:
			wire[k] = q
			changed[k] = snapshot_count
		if refresh or snapshot_count - changed[k] < REPEAT:
			values[p] = q
	return values


# The texture's type index + 1, 0 for none or one without a file of its own.
func _texture_type(texture, type_idx: FuncRef) -> int:
	if not texture is Texture:
		return 0
	var value = _texture_types.get(texture)
	if value == null:
		var path: String = texture.resource_path
		value = type_idx.call_func(path) + 1 if texture_path(path) else 0
		_texture_types[texture] = value
	return value


# A texture path a client loads as a type (BattleClient._define_type).
static func texture_path(path: String) -> bool:
	return SceneDescription.res_path(path) and path.get_extension() in TEXTURE_EXTENSIONS


# [Parent kind, value], or empty when the parent is nothing a client has.
func _parent_ref(main: Node, parent: Node, live: Dictionary) -> Array:
	if parent == null:
		return []
	if parent == main:
		return [FxCodec.Parent.MAIN, 0]
	for i in FxCodec.CONTAINERS.size():
		var container = main.get(FxCodec.CONTAINERS[i])
		if is_instance_valid(container) and container == parent:  # clean_up_room frees one
			return [FxCodec.Parent.CONTAINER, i]
	var players = main.get("_players")
	if players is Array and players.has(parent):
		return [FxCodec.Parent.PLAYER, players.find(parent)]
	if parent.has_meta(NET_ID_META) and live.has(parent.get_meta(NET_ID_META)):
		return [FxCodec.Parent.ENTITY, parent.get_meta(NET_ID_META)]
	var record = _records.get(parent.get_instance_id())
	if record != null:
		return [FxCodec.Parent.FX, record[Rec.ID]]
	return []


# The game's own code-made nodes that clients get another way: a charging enemy's warning line is
# a pose group (sync/pose.gd).
static func _game_owned(node: Node) -> bool:
	if not node is Line2D or not node.get_parent() is Entity:
		return false
	for child in node.get_parent().get_children():
		if child.get("_warning_line") == node:
			return true
	return false


func _template_of(node: Node, new_template: FuncRef) -> int:
	var description = _describe(node)
	if description is String:
		var why: String = description
		_warn(why, "A %s made in code cannot go to clients: %s" % [node.get_class(), why])
		return -1
	var bytes := var2bytes(description)
	if bytes.size() > MAX_TEMPLATE_BYTES:
		var text := "A %s made in code is too big for clients (%d B)"
		_warn("size", text % [node.get_class(), bytes.size()])
		return -1
	var key := bytes.hex_encode()
	if _template_ids.has(key):
		return _template_ids[key]
	if templates.size() >= MAX_TEMPLATES:
		_warn("templates", "More than %d FX templates in a battle" % MAX_TEMPLATES)
		return -1
	var idx := templates.size()
	templates.append(description)
	_template_ids[key] = idx
	new_template.call_func(idx, description)
	return idx


# Its values that a new node of its class does not have, as describe_node encodes them.
func _describe(node: Node):
	var defaults := _default_of(node.get_class())
	var skipped := _skipped.duplicate()
	for property in node.get_property_list():
		var name: String = property.name
		if not skipped.has(name) and property.usage & PROPERTY_USAGE_STORAGE:
			var value = node.get(name)
			var other = defaults.get(name)
			if typeof(value) == typeof(other) and value == other:
				skipped[name] = true
	return SceneDescription.new().describe_node(node, skipped)


# Of its class, not of its script: read from the class's default node.
func _default_of(klass: String) -> Object:
	if not _defaults.has(klass):
		_defaults[klass] = ClassDB.instance(klass)
	return _defaults[klass]


func _props(node: Node) -> PoolIntArray:
	var klass := node.get_class()
	if not _props_of.has(klass):
		var names := {}
		for property in _default_of(klass).get_property_list():
			names[property.name] = true
		var props := PoolIntArray()
		for i in FxCodec.PROPS.size():
			if names.has(FxCodec.PROPS[i][0]):
				props.append(i)
		_props_of[klass] = props
	return _props_of[klass]


# u16, wraps, skips ids alive now or in the last snapshot.
func _new_id() -> int:
	for _i in 65535:
		_next_id = _next_id % 65535 + 1
		if not _ids.has(_next_id) and not _last_ids.has(_next_id):
			break
	return _next_id


func _warn(key: String, text: String) -> void:
	if _warned.has(key) or _warned.size() >= MAX_WARNINGS:
		return
	_warned[key] = true
	ModLoaderLog.warning(text, LOG_NAME)


# Client: FX_TEMPLATE, for the battle this client is in, or for the start queued while a scene
# loads, which takes them along (define_all).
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
		if queued.fx.size() < MAX_TEMPLATES:
			queued.fx[body.idx] = body.get("data")


func define_all(descriptions) -> void:
	if typeof(descriptions) == TYPE_DICTIONARY:
		for idx in descriptions:
			define(idx, descriptions[idx])


# Client: a template. Once per index and battle.
func define(idx, description) -> void:
	if typeof(idx) != TYPE_INT or idx < 0 or idx >= MAX_TEMPLATES or _prototypes.has(idx):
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
	if size > MAX_TEMPLATE_BYTES:
		return "%d B" % size
	if typeof(description) == TYPE_ARRAY and description.size() == 3:
		var properties = description[1]
		if typeof(properties) == TYPE_ARRAY:
			for j in range(0, properties.size(), 2):
				if typeof(properties[j]) == TYPE_STRING and _skipped.has(properties[j]):
					return "the value %s" % properties[j]
	var built = SceneDescription.new().rebuild_node(description, CLASSES, RESOURCE_CLASSES)
	if built is CPUParticles2D:
		built.fixed_fps = int(clamp(built.fixed_fps, 0, MAX_FIXED_FPS))
		built.amount = int(clamp(built.amount, 1, MAX_AMOUNT))
	if built is Line2D:
		built.round_precision = int(clamp(built.round_precision, 1, MAX_ROUND_PRECISION))
	if built is Node:
		built.set_meta(FX_META, true)
	return built


# Client: frees what this battle made and starts over. Nodes still listed are in the tree (a node
# that leaves it is dropped at once, _on_node_exiting), so none of them is freed already.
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


# Client: fills view.fx_by_id {fx id: [spawn, values]} for the listed nodes whose spawn is known,
# values filled from earlier snapshots. The caller owns cache, which is empty at battle start.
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


# Client, every rendered frame: from and to are the snapshots around render time; entities and
# types are BattleClient's (net id -> puppet, type idx -> resource).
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
		if _game_owned(child):  # the warning line pose.gd draws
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
			value = int(clamp(value, 1, MAX_AMOUNT))
		"animation":
			var frames = node.get("frames")
			if not frames is SpriteFrames or not frames.has_animation(value):
				return true
	node.set(name, value)
	return true
