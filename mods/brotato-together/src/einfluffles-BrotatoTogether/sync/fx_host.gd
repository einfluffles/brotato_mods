extends Reference
# Visual nodes made in code during a wave by logic only the host runs: Kozmik's item effects,
# hazards and zone events, the game's stampede arrow. The host's half of the FX mirror, one
# instance per battle; clients have sync/fx_client.gd, the rules both follow are sync/fx_rules.gd.
#
# Every node made in code (no scene file, no owner) of a class in FxRules.CLASSES that enters the
# tree under main, one of its CONTAINERS, a player, a mirrored entity or another such node. At
# the next snapshot it is described once as a template (its stored values that differ from a
# new node of its class, without script and without the values snapshots carry) and listed in
# every snapshot (sync/fx_codec.gd) with an fx id, its template and parent, and the PROPS that
# changed. Scripted nodes (Kozmik's hazard) go as their class, without the script.

enum Rec { ID, SPAWN, NODE, PROPS, WIRE, CHANGED, BORN }

const FxCodec := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_codec.gd")
const FxRules := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_rules.gd")
const SceneDescription := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/scene_description.gd"
)
const NET_ID_META := "brotato_together_net_id"  # BattleHost.NET_ID_META
const REPEAT := 3  # snapshots a value or the spawn data is sent for after it changes
const REFRESH := 15  # snapshots between full resends, staggered by fx id

var templates := []  # idx -> description

var _skipped := FxRules.skipped()  # names a template never holds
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


# From main's ready on (a client runs main._ready itself, so nothing made before counts).
func watch(main: Node) -> void:
	_main_id = main.get_instance_id()
	_tree = main.get_tree()
	if not _tree.is_connected("node_added", self, "_on_node_added"):
		_tree.connect("node_added", self, "_on_node_added")


func watching(main: Node) -> bool:
	return _tree != null and _main_id == main.get_instance_id()


# The battle is over. Also frees the class defaults.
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
	if node.filename != "" or node.owner != null or not node.get_class() in FxRules.CLASSES:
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


# The snapshot's FX entries (FxCodec). live: the net ids of this snapshot's entities;
# type_idx(path) -> idx, new_template(idx, description) sends it.
func capture(
	main: Node, live: Dictionary, snapshot_count: int, type_idx: FuncRef, new_template: FuncRef
) -> Array:
	for key in _pending.keys():
		var node: Node = _pending[key]
		_pending.erase(key)
		if _records.size() >= FxRules.MAX_LIVE:
			_warn("cap", "More than %d FX nodes: the others are not mirrored" % FxRules.MAX_LIVE)
			continue
		var parent := _parent_ref(main, node.get_parent(), live)
		if parent.empty() or FxRules._game_owned(node):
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
		value = type_idx.call_func(path) + 1 if FxRules.texture_path(path) else 0
		_texture_types[texture] = value
	return value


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


func _template_of(node: Node, new_template: FuncRef) -> int:
	var description = FxRules.host_check(_describe(node), _skipped, _warned)
	if description is String:
		var why: String = description
		_warn(why, "A %s made in code cannot go to clients: %s" % [node.get_class(), why])
		return -1
	var bytes := var2bytes(description)
	if bytes.size() > FxRules.MAX_TEMPLATE_BYTES:
		var text := "A %s made in code is too big for clients (%d B)"
		_warn("size", text % [node.get_class(), bytes.size()])
		return -1
	var key := bytes.hex_encode()
	if _template_ids.has(key):
		return _template_ids[key]
	if templates.size() >= FxRules.MAX_TEMPLATES:
		_warn("templates", "More than %d FX templates in a battle" % FxRules.MAX_TEMPLATES)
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
	FxRules.warn(_warned, key, text)
