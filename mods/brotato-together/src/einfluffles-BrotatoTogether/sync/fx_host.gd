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
#
# Cost: a describe reads the property list twice (about 200 us a node), so a new node first gets
# a signature (_signature: its class, script and the raw values a description could hold, inline
# resources by content), and only a signature not seen yet is described, at most MAX_DESCRIBES
# a snapshot. Values are compared raw before they are quantized, and a value unchanged for
# REFRESH snapshots is read only in its node's refresh. Without a ready peer nothing is captured
# (BattleHost._build_snapshot): new nodes wait in _pending.

# PROPS: the PROPS indices its class has, NAMES and KINDS theirs; WIRE, CHANGED (snapshot of
# the last change on the wire) and RAW per PROPS entry; ACTIVE: the entries read in every
# snapshot (the others in the refresh only).
enum Rec { ID, SPAWN, NODE, PROPS, WIRE, CHANGED, BORN, RAW, NAMES, KINDS, ACTIVE }
enum Sig { PATH, INLINE, SEEN, ARRAY, DICTIONARY, OTHER }  # tags of a signature's values

const FxCodec := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_codec.gd")
const FxRules := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_rules.gd")
const SceneDescription := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/scene_description.gd"
)
const NET_ID_META := "brotato_together_net_id"  # BattleHost.NET_ID_META
const REPEAT := 3  # snapshots a value or the spawn data is sent for after it changes
const REFRESH := 15  # snapshots between full resends, staggered by fx id
const MAX_DESCRIBES := 16  # full describes a snapshot; other new nodes wait for the next one
const MAX_SIGNATURES := 1024  # then the signature cache starts again
# Never stored, or what only says where the node is: a signature does not read them.
const NOT_READ := ["custom_multiplayer", "filename", "multiplayer", "name", "owner", "script"]
# Resource classes whose property list is the same for each instance (ShaderMaterial lists its
# shader's parameters): a signature reads them by the names of their class. Others, and any
# resource with a script, by their own property list.
const FIXED_RESOURCES := ["CanvasItemMaterial", "Curve", "Gradient", "SpriteFrames", "StyleBoxFlat"]
const MODS_DIR := "res://mods-unpacked/"
const TYPE := FxCodec.Kind.TYPE
const PARENT_ENTITY := FxCodec.Parent.ENTITY
const PARENT_FX := FxCodec.Parent.FX

var templates := []  # idx -> description
# For a host report (T1): live (records, set in each capture and when one leaves), spawned
# (records made), describes (full ones), dropped (reason -> {mod id -> nodes}: "cap", "parent",
# "describe", "size", "templates"; the mod id from res://mods-unpacked/<id>/ of the node's script
# or texture, else of its nearest ancestor's script, else "unknown"). "parent" also counts the
# game's own code-made nodes anywhere in the tree; classes outside FxRules.CLASSES never count.
var counters := {"live": 0, "spawned": 0, "describes": 0, "dropped": {}}

var _skipped := FxRules.skipped()  # names a template never holds
var _template_ids := {}  # description bytes (hex) -> idx
var _signatures := {}  # _signature -> template idx, or the reason it has none
var _read_names := {}  # class or script -> _sig_names, where they are the same for each one
var _sig_seen := {}  # inline resources of the signature being made -> their index (-1: open)
var _sig_inline := 0  # inline resources done in the signature being made
var _sig_ok := true  # false: the signature being made cannot stand for a description
var _why := ""  # why the last _template_of returned -1
var _born := {}  # template idx -> [RAW, WIRE] of the last record born with it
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
	_signatures.clear()
	_born.clear()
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
		counters.live = _records.size()


# The snapshot's FX entries (FxCodec). live: the net ids of this snapshot's entities;
# type_idx(path) -> idx, new_template(idx, description) sends it.
func capture(
	main: Node, live: Dictionary, snapshot_count: int, type_idx: FuncRef, new_template: FuncRef
) -> Array:
	var describes := 0
	for key in _pending.keys():
		var node = _pending[key]
		if not is_instance_valid(node):
			_pending.erase(key)
			continue
		if _records.size() >= FxRules.MAX_LIVE:
			_pending.erase(key)
			_warn("cap", "More than %d FX nodes: the others are not mirrored" % FxRules.MAX_LIVE)
			_drop(node, "cap")
			continue
		if describes >= MAX_DESCRIBES:
			continue  # the next snapshot takes it, after the nodes before it (its parent)
		var parent := _parent_ref(main, node.get_parent(), live)
		if parent.empty() or FxRules._game_owned(node):
			_pending.erase(key)
			if parent.empty():
				_drop(node, "parent")
			continue
		var signature = _signature(node)
		var template = _signatures.get(signature) if signature != null else null
		if template == null:
			describes += 1
			counters.describes += 1
			_why = "rejected"
			var idx := _template_of(node, new_template)
			template = idx if idx >= 0 else _why
			if signature != null:
				if _signatures.size() >= MAX_SIGNATURES:
					_signatures.clear()
				_signatures[signature] = template
		_pending.erase(key)
		if template is String:
			_drop(node, template)
			continue
		var id := _new_id()
		_ids[id] = true
		var spawn := [template, parent[0], parent[1]]
		var read: Array = _props(node)
		var record := [id, spawn, node, read[0], [], [], snapshot_count, [], read[1], read[2]]
		_records[key] = record + [[]]  # ACTIVE: set by _values
		counters.spawned += 1
	counters.live = _records.size()
	var entries := []
	var listed := {}
	for key in _records:
		var record: Array = _records[key]
		var spawn: Array = record[Rec.SPAWN]
		# Its entity left the snapshots (died), or its FX parent is not listed: the client's
		# node goes, and one that is listed again goes out as new.
		var gone: bool = spawn[1] == PARENT_ENTITY and not live.has(spawn[2])
		if gone or spawn[1] == PARENT_FX and not listed.has(spawn[2]):
			record[Rec.WIRE] = []
			record[Rec.CHANGED] = []
			record[Rec.RAW] = []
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


# A value is quantized only when its raw value changed. One that has not changed on the wire
# for REFRESH snapshots leaves ACTIVE and is read only in the node's refresh, so a change of it
# goes out at most REFRESH - 1 snapshots late.
func _values(record: Array, snapshot_count: int, refresh: bool, type_idx: FuncRef) -> Array:
	var values := []
	values.resize(FxCodec.PROPS.size())
	if record[Rec.WIRE].empty():
		_first_values(record, values, snapshot_count, type_idx)
		return values
	var props: PoolIntArray = record[Rec.PROPS]
	var active: Array = range(props.size()) if refresh else record[Rec.ACTIVE]
	if active.empty():
		return values
	var node: Node = record[Rec.NODE]
	var names: Array = record[Rec.NAMES]
	var wire: Array = record[Rec.WIRE]
	var changed: Array = record[Rec.CHANGED]
	var raw: Array = record[Rec.RAW]
	var quiet := false
	for k in active:
		var value = node.get(names[k])
		if value != raw[k]:
			raw[k] = value
			var kind: int = record[Rec.KINDS][k]
			var q = FxCodec.quantize(kind, _texture_type(value, type_idx) if kind == TYPE else value)
			if q != wire[k]:
				wire[k] = q
				changed[k] = snapshot_count
				values[props[k]] = q
				continue
		var age: int = snapshot_count - changed[k]
		if age < REPEAT or refresh:
			values[props[k]] = wire[k]
		elif age >= REFRESH:
			quiet = true
	if quiet or refresh:
		var still := []
		for k in props.size():
			if snapshot_count - changed[k] < REFRESH:
				still.append(k)
		record[Rec.ACTIVE] = still
	return values


# A new record's values. The last node born with its template (so of its class) has quantized
# most of them.
func _first_values(record: Array, values: Array, snapshot_count: int, type_idx: FuncRef) -> void:
	var node: Node = record[Rec.NODE]
	var props: PoolIntArray = record[Rec.PROPS]
	var names: Array = record[Rec.NAMES]
	var kinds: PoolIntArray = record[Rec.KINDS]
	var wire: Array = record[Rec.WIRE]
	var raw: Array = record[Rec.RAW]
	var template: int = record[Rec.SPAWN][0]
	var model: Array = _born.get(template, [[], []])
	var model_raw: Array = model[0]
	var model_wire: Array = model[1]
	var known := not model_raw.empty()
	for k in props.size():
		var first = node.get(names[k])
		raw.append(first)
		var q
		if known and first == model_raw[k]:
			q = model_wire[k]
		else:
			var kind: int = kinds[k]
			q = FxCodec.quantize(kind, _texture_type(first, type_idx) if kind == TYPE else first)
		wire.append(q)
		values[props[k]] = q
	_born[template] = [raw, wire]  # wire[k] stays quantize(raw[k])
	var changed: Array = record[Rec.CHANGED]
	changed.resize(props.size())
	for k in props.size():
		changed[k] = snapshot_count
	record[Rec.ACTIVE] = range(props.size())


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
		_why = "describe"
		return -1
	var bytes := var2bytes(description)
	if bytes.size() > FxRules.MAX_TEMPLATE_BYTES:
		var text := "A %s made in code is too big for clients (%d B)"
		_warn("size", text % [node.get_class(), bytes.size()])
		_why = "size"
		return -1
	var key := bytes.hex_encode()
	if _template_ids.has(key):
		return _template_ids[key]
	if templates.size() >= FxRules.MAX_TEMPLATES:
		_warn("templates", "More than %d FX templates in a battle" % FxRules.MAX_TEMPLATES)
		_why = "templates"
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


# What its description depends on, read without a property list: [class, script path, the raw
# value of each name _sig_names gives, and those names where they are not the class's]. Equal
# signatures make equal descriptions: inline resources go by content and an inline resource seen
# twice by its first index, as describe_node encodes them. null when it cannot stand for one (a
# resource inside itself, too deep).
func _signature(node: Node):
	_sig_seen.clear()
	_sig_inline = 0
	_sig_ok = true
	var signature := [node.get_class(), _script_path(node)]
	var names: Array = _sig_names(node, true)
	for name in names[0]:
		signature.append(node.get(name))
	for name in names[1]:
		signature.append(_sig_value(node.get(name), 0))
	if names[2]:
		signature.append_array([names[0], names[1]])
	_sig_seen.clear()
	return signature if _sig_ok else null


# [plain names, deep names (values that may hold resources, arrays or dictionaries), named]: the
# names a description of it can hold, a superset. The stored ones of its class, those its class
# hides in some states (usage 0: CPUParticles2D's emission shape values) and a Control's theme
# overrides (stored once set). A script with _get_property_list, or a resource that is not a
# FIXED_RESOURCES one, gives its own stored names; with _get, all of them are deep. named: the
# names are not the class's alone (an own list, or a script), so the signature holds them too.
func _sig_names(object: Object, node: bool) -> Array:
	var script = object.get_script()
	var klass := object.get_class()
	var cached = _read_names.get(script if script != null else klass)
	if cached != null:
		return cached
	var own: bool = script != null and object.has_method("_get_property_list")
	own = own or not node and (script != null or not klass in FIXED_RESOURCES)
	var names := [[], [], own or script != null]
	var model: Object = _default_of(klass) if node and not own else object
	for property in model.get_property_list():
		var name: String = property.name
		var usage: int = property.usage
		if node and usage & PROPERTY_USAGE_SCRIPT_VARIABLE or not _reads(name, node):
			continue
		var stored: bool = usage & PROPERTY_USAGE_STORAGE
		if not own:
			stored = stored or usage == 0 or node and name.begins_with("custom_")
		if stored:
			var type: int = property.type
			var deep := type == TYPE_OBJECT or type == TYPE_ARRAY or type == TYPE_DICTIONARY
			deep = deep or type == TYPE_NIL or script != null and object.has_method("_get")
			names[1 if deep else 0].append(name)
	if not own:
		_read_names[script if script != null else klass] = names
	return names


func _reads(name: String, node: bool) -> bool:
	if name == "script" or name == SceneDescription.NOT_SENT:
		return false
	return not node or not (name in NOT_READ or _skipped.has(name) or name.begins_with("global_"))


func _sig_value(value, depth: int):
	if depth > SceneDescription.MAX_DEPTH:
		_sig_ok = false
		return null
	match typeof(value):
		TYPE_OBJECT:
			if value == null:
				return null
			if not value is Resource:
				return [Sig.OTHER, value]  # no description takes it
			if value.resource_path != "":
				return [Sig.PATH, value.resource_path]
			if _sig_seen.has(value):
				if _sig_seen[value] < 0:
					_sig_ok = false  # inside itself
				return [Sig.SEEN, _sig_seen[value]]
			_sig_seen[value] = -1
			var content := [Sig.INLINE, value.get_class(), _script_path(value)]
			var names: Array = _sig_names(value, false)
			for name in names[0]:
				content.append(value.get(name))
			for name in names[1]:
				content.append(_sig_value(value.get(name), depth + 1))
			if names[2]:
				content.append_array([names[0], names[1]])
			_sig_seen[value] = _sig_inline
			_sig_inline += 1
			return content
		TYPE_ARRAY:
			var items := [Sig.ARRAY]
			for item in value:
				items.append(_sig_value(item, depth + 1))
			return items
		TYPE_DICTIONARY:
			var pairs := [Sig.DICTIONARY]
			for key in value:
				pairs.append(_sig_value(key, depth + 1))
				pairs.append(_sig_value(value[key], depth + 1))
			return pairs
	return value


static func _script_path(object: Object) -> String:
	var script = object.get_script()
	return script.resource_path if script is Script else ""


# Not mirrored: counted by reason and mod (counters): the mod of its script or texture, else of
# the nearest ancestor's script (Kozmik's helpers make script-less nodes under their own).
func _drop(node: Node, reason: String) -> void:
	var texture = node.get("texture")
	var mod := _mod_of(_script_path(node))
	if mod == "":
		mod = _mod_of(texture.resource_path if texture is Texture else "")
	var up: Node = node.get_parent()
	while mod == "" and up != null:
		mod = _mod_of(_script_path(up))
		up = up.get_parent()
	if mod == "":
		mod = "unknown"
	var by_mod: Dictionary = counters.dropped.get(reason, {})
	by_mod[mod] = by_mod.get(mod, 0) + 1
	counters.dropped[reason] = by_mod


# The <id> of a res://mods-unpacked/<id>/ path, else "".
static func _mod_of(path: String) -> String:
	if path.begins_with(MODS_DIR) and path.find("/", MODS_DIR.length()) > 0:
		return path.substr(MODS_DIR.length()).split("/")[0]
	return ""


# Of its class, not of its script: read from the class's default node.
func _default_of(klass: String) -> Object:
	if not _defaults.has(klass):
		_defaults[klass] = ClassDB.instance(klass)
	return _defaults[klass]


# [the PROPS indices its class has, their names, their kinds]
func _props(node: Node) -> Array:
	var klass := node.get_class()
	if not _props_of.has(klass):
		var has := {}
		for property in _default_of(klass).get_property_list():
			has[property.name] = true
		var props := PoolIntArray()
		var names := []
		var kinds := PoolIntArray()
		for i in FxCodec.PROPS.size():
			if has.has(FxCodec.PROPS[i][0]):
				props.append(i)
				names.append(FxCodec.PROPS[i][0])
				kinds.append(FxCodec.PROPS[i][1])
		_props_of[klass] = [props, names, kinds]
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
