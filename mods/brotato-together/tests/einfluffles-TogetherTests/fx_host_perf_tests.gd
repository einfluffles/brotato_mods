extends Reference
# Suite fx_host_perf: what capturing the FX section costs the host (sync/fx_host.gd): cached
# templates against full describes, the describe cap per snapshot, quiet values read on refresh.
# Checks are relative, so CI does not depend on machine speed. Also what the cheap paths must not
# change: a signature stands for one description only (every stored property of each class,
# inline resources, a script's own properties), deferred and freed pending nodes, a quiet value's
# change within one refresh, the counters, and no capture without a ready peer.

const FxHost := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_host.gd")
const FxCodec := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_codec.gd")
const FxRules := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_rules.gd")
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const SceneDescription := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/scene_description.gd"
)
const HAZARD := preload("res://mods-unpacked/einfluffles-TogetherTests/fixtures/fx_hazard.gd")
const MOD_ID := "einfluffles-TogetherTests"
const MOD_TEXTURE := "res://mods-unpacked/einfluffles-TogetherTests/fx_host_perf.png"
const TEX := "res://particles/sprites/particle_10.png"
const TEX2 := "res://particles/sprites/particle_11.png"
const PEER := -7  # a stand-in ready peer (sends to it go nowhere without Steam)
const ROUNDS := 5
const BURST := 16  # FxHost.MAX_DESCRIBES
const CAP_NODES := 40
const STEADY_NODES := 85
const MIN_SPEEDUP := 3.0
const NOT_TRIED := ["unique_name_in_owner"]  # wants an owner
# A Node2D whose script lists a stored property of its own, named by `listed`: describe_node
# takes it.
const OWN_PROPERTY_SCRIPT := """extends Node2D
var listed := "extra"
var _extra := 1
func _get_property_list():
	return [{"name": listed, "type": TYPE_INT, "usage": PROPERTY_USAGE_STORAGE}]
func _get(property):
	return _extra if property == listed else null
func _set(property, value):
	if property == listed:
		_extra = value
		return true
	return false
"""
const SHADER := "shader_type canvas_item;\nuniform float k = 1.0;\n"

var t: Node
var _main: Node2D


func _init(test_mod: Node) -> void:
	t = test_mod


func run(together: Node):
	_main = Node2D.new()
	t.get_tree().root.add_child(_main)
	_test_names()
	_test_one_property()
	_test_deep_values()
	_test_cap()
	_test_freed_pending()
	_test_quiet_values()
	_test_counters()
	_test_cost()
	_main.free()
	yield(_test_no_ready_peer(together), "completed")


func _type_idx(_path: String) -> int:
	return 0


func _new_template(_idx: int, _description) -> void:
	pass


func _capture(fx: FxHost, snapshot_count: int) -> Array:
	return fx.capture(
		_main, {}, snapshot_count, funcref(self, "_type_idx"), funcref(self, "_new_template")
	)


# Snapshots until nothing is pending; the next snapshot count.
func _drain(fx: FxHost, snapshot_count: int) -> int:
	for _i in 100:
		_capture(fx, snapshot_count)
		snapshot_count += 1
		if fx._pending.empty():
			break
	return snapshot_count


func _template(fx: FxHost, node: Node) -> int:
	var record = fx._records.get(node.get_instance_id())
	return record[FxHost.Rec.SPAWN][0] if record != null else -1


static func _bytes(description) -> PoolByteArray:
	return var2bytes(description) if not description is String else PoolByteArray()


# What _template_of stores for a node (FxRules.host_check of its description), as bytes, or why
# it stores none.
static func _stored(fx: FxHost, node: Node):
	var checked = FxRules.host_check(fx._describe(node), fx._skipped, fx._warned)
	return checked if checked is String else var2bytes(checked)


# Two nodes' templates agree with what _template_of stores: one template exactly when the stored
# descriptions are equal, none where none is stored.
func _consistent(fx: FxHost, a: Node, b: Node) -> bool:
	var stored_a = _stored(fx, a)
	var stored_b = _stored(fx, b)
	var template_a := _template(fx, a)
	var template_b := _template(fx, b)
	if stored_a is String or stored_b is String:
		return (template_a < 0) == (stored_a is String) and (template_b < 0) == (stored_b is String)
	return template_a >= 0 and template_b >= 0 and (template_a == template_b) == (stored_a == stored_b)


# Their signatures are one cache key (null: no signature, never cached).
static func _same_signature(fx: FxHost, a: Node, b: Node) -> bool:
	var signature_a = fx._signature(a)
	return signature_a != null and {signature_a: true}.has(fx._signature(b))


# The nodes a test makes for a class: as new, and in each state that stores other names.
static func _variants(klass: String) -> Array:
	var count := 1
	if klass == "CPUParticles2D":
		count = 5  # each emission shape
	elif klass == "Label":
		count = 2  # with theme overrides
	return range(count)


static func _make(klass: String, variant: int) -> Node:
	var node: Node = ClassDB.instance(klass)
	if node is CPUParticles2D:
		node.emitting = false
		node.emission_shape = variant
	elif node is Label and variant == 1:
		node.add_color_override("font_color", Color(1, 0.5, 0, 1))
		node.add_constant_override("line_spacing", 3)
	return node


# Every name a description of a node can hold is one its signature reads.
func _test_names() -> void:
	var fx := FxHost.new()
	var missing := []
	for klass in FxRules.CLASSES:
		for variant in _variants(klass):
			var node := _make(klass, variant)
			var names: Array = fx._sig_names(node, true)
			var read: Array = names[0] + names[1]
			for property in node.get_property_list():
				var name: String = property.name
				var usage: int = property.usage
				if not usage & PROPERTY_USAGE_STORAGE or usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
					continue
				if name == "script" or name == SceneDescription.NOT_SENT:
					continue
				if not fx._skipped.has(name) and not name in read:
					missing.append("%s.%s" % [klass, name])
			node.free()
	fx.stop()
	t._check(missing.empty(), "a signature reads every stored name of each class %s" % [missing])


# Another value of the same type, valid for the property's hint; null for one not tried here.
static func _other(property: Dictionary, value):
	var hint: int = property.hint
	var range_values: PoolStringArray = property.hint_string.split(",")
	match typeof(value):
		TYPE_BOOL:
			return not value
		TYPE_INT:
			if hint == PROPERTY_HINT_ENUM:
				return (value + 1) % range_values.size()
			if hint == PROPERTY_HINT_RANGE and range_values.size() >= 2:
				return value + 1 if value + 1 <= float(range_values[1]) else value - 1
			return value + 1
		TYPE_REAL:
			if hint == PROPERTY_HINT_RANGE and range_values.size() >= 2:
				return value + 0.25 if value + 0.25 <= float(range_values[1]) else value - 0.25
			return value + 0.25
		TYPE_VECTOR2:
			return value + Vector2(1, 2)
		TYPE_RECT2:
			return value.grow(1)
		TYPE_COLOR:
			return Color(0.1, 0.2, 0.3, 0.4) if value != Color(0.1, 0.2, 0.3, 0.4) else Color.red
		TYPE_STRING:
			return value + "x"
		TYPE_VECTOR2_ARRAY:
			var points: PoolVector2Array = value
			points.append(Vector2(3, 4))
			return points
		TYPE_REAL_ARRAY:
			var reals: PoolRealArray = value
			reals.append(0.5)
			return reals
		TYPE_INT_ARRAY:
			var ints: PoolIntArray = value
			ints.append(1)
			return ints
		TYPE_COLOR_ARRAY:
			var colors: PoolColorArray = value
			colors.append(Color.red)
			return colors
	return null


# Two nodes that differ in one property the signature reads as a plain value share a template
# exactly when their descriptions are equal; a third equal to the second takes the second's
# template without a describe.
func _test_one_property() -> void:
	var wrong := []
	var differ := 0
	var pairs := 0
	var describes := 0
	for klass in FxRules.CLASSES:
		for variant in _variants(klass):
			var fx := FxHost.new()
			fx.watch(_main)
			var model := _make(klass, variant)
			var plain: Array = fx._sig_names(model, true)[0]
			var found := []  # [name, a, b, value]
			for property in model.get_property_list():
				if not property.name in plain or property.name in NOT_TRIED:
					continue
				var value = _other(property, model.get(property.name))
				if value == null:
					continue
				var a := _make(klass, variant)
				var b := _make(klass, variant)
				b.set(property.name, value)
				_main.add_child(a)
				_main.add_child(b)
				found.append([property.name, a, b, value])
			model.free()
			var count := _drain(fx, 0)
			for pair in found:
				pairs += 1
				var same_description := (
					_bytes(fx._describe(pair[1])) == _bytes(fx._describe(pair[2]))
				)
				var same_signature := _same_signature(fx, pair[1], pair[2])
				if not same_description:
					differ += 1
				if same_signature and not same_description or not _consistent(fx, pair[1], pair[2]):
					wrong.append("%s(%d).%s" % [klass, variant, pair[0]])
			var before: int = fx.counters.describes
			var thirds := []
			for pair in found:
				var c := _make(klass, variant)
				c.set(pair[0], pair[3])
				_main.add_child(c)
				thirds.append(c)
			_drain(fx, count)
			describes += fx.counters.describes - before
			for i in found.size():
				if _template(fx, thirds[i]) != _template(fx, found[i][2]):
					wrong.append("%s(%d).%s (cached)" % [klass, variant, found[i][0]])
			for pair in found:
				pair[1].free()
				pair[2].free()
			for node in thirds:
				node.free()
			fx.stop()
	t._check(
		wrong.empty(),
		(
			"nodes that differ in one stored value: other descriptions, other signatures; one "
			+ "template exactly when the stored descriptions are equal %s"
		)
		% [wrong]
	)
	t._check(differ > 100, "%d of %d one-value pairs have descriptions of their own" % [differ, pairs])
	t._check(describes == 0, "a node equal to one before takes its template without a describe")


# Values a signature reads deep: inline resources by content, one resource used twice, a shader's
# parameters, a script's own stored property, arrays. [label, a, b, descriptions differ]
func _deep_pairs() -> Array:
	var pairs := []
	var a: Node
	var b: Node
	a = _material_sprite(CanvasItemMaterial.BLEND_MODE_ADD)
	b = _material_sprite(CanvasItemMaterial.BLEND_MODE_SUB)
	pairs.append(["material blend mode", a, b, true])
	a = _material_sprite(CanvasItemMaterial.BLEND_MODE_ADD)
	b = _material_sprite(CanvasItemMaterial.BLEND_MODE_ADD)
	pairs.append(["equal materials", a, b, false])
	var curve := _curve(0.5)
	a = CPUParticles2D.new()
	a.scale_amount_curve = curve
	a.angle_curve = curve
	b = CPUParticles2D.new()
	b.scale_amount_curve = _curve(0.5)
	b.angle_curve = _curve(0.5)
	pairs.append(["one curve twice, two equal curves", a, b, true])
	a = CPUParticles2D.new()
	a.color_ramp = _gradient(Color.red)
	b = CPUParticles2D.new()
	b.color_ramp = _gradient(Color.blue)
	pairs.append(["gradient colour", a, b, true])
	a = _animated(5.0)
	b = _animated(6.0)
	pairs.append(["animation speed", a, b, true])
	a = Label.new()
	a.add_color_override("font_color", Color.red)
	b = Label.new()
	b.add_color_override("font_color", Color.blue)
	pairs.append(["theme override colour", a, b, true])
	a = Line2D.new()
	a.width_curve = _curve(0.25)
	b = Line2D.new()
	b.width_curve = _curve(0.75)
	pairs.append(["width curve", a, b, true])
	var shader := Shader.new()
	shader.code = SHADER
	a = _shaded(shader, 2.0)
	b = _shaded(shader, 3.0)
	pairs.append(["shader parameter", a, b, null])  # a headless renderer lists none
	a = _material_sprite(CanvasItemMaterial.BLEND_MODE_ADD)
	a.material.next_pass = CanvasItemMaterial.new()
	b = _material_sprite(CanvasItemMaterial.BLEND_MODE_ADD)
	b.material.next_pass = CanvasItemMaterial.new()
	b.material.next_pass.blend_mode = CanvasItemMaterial.BLEND_MODE_SUB
	pairs.append(["a material inside a material", a, b, true])
	var script := GDScript.new()
	script.source_code = OWN_PROPERTY_SCRIPT
	script.reload()
	a = Node2D.new()
	a.set_script(script)
	b = Node2D.new()
	b.set_script(script)
	b.set("extra", 2)
	pairs.append(["a script's own stored property", a, b, true])
	# Own property lists name their values: equal values under other names are other templates,
	# whichever node comes first.
	for order in ["", " (other order)"]:
		a = Node2D.new()
		a.set_script(script)
		b = Node2D.new()
		b.set_script(script)
		b.set("listed", "other")
		pairs.append(["a script's own property by another name" + order, a, b, true])
		if order != "":
			pairs[-1] = [pairs[-1][0], b, a, true]
		a = _themed("font_color")
		b = _themed("font_color_shadow")
		pairs.append(["an inline theme's colour by another name" + order, a, b, true])
		if order != "":
			pairs[-1] = [pairs[-1][0], b, a, true]
	a = Polygon2D.new()
	a.polygons = [PoolIntArray([0, 1, 2])]
	b = Polygon2D.new()
	b.polygons = [PoolIntArray([0, 2, 1])]
	pairs.append(["an array of polygons", a, b, true])
	a = Sprite.new()
	a.normal_map = load(TEX)
	b = Sprite.new()
	b.normal_map = load(TEX2)
	pairs.append(["a texture by path", a, b, true])
	a = HAZARD.new()
	b = HAZARD.new()
	b.light_mask = 2
	pairs.append(["a scripted node", a, b, true])
	return pairs


func _test_deep_values() -> void:
	var fx := FxHost.new()
	fx.watch(_main)
	var pairs := _deep_pairs()
	for pair in pairs:
		_main.add_child(pair[1])
		_main.add_child(pair[2])
	_drain(fx, 0)
	for pair in pairs:
		var a: Node = pair[1]
		var b: Node = pair[2]
		var differ: bool = _bytes(fx._describe(a)) != _bytes(fx._describe(b))
		var expected: bool = differ if pair[3] == null else pair[3]
		var text := "signatures of their own" if expected else "one signature"
		t._check(
			(
				differ == expected
				and not (differ and _same_signature(fx, a, b))
				and _consistent(fx, a, b)
			),
			"%s: %s" % [pair[0], text if pair[3] != null else "one signature if equal"]
		)
		a.free()
		b.free()
	# One material, changed between two nodes that use it: the second has a template of its own.
	var first := _material_sprite(CanvasItemMaterial.BLEND_MODE_ADD)
	_main.add_child(first)
	var count := _drain(fx, 100)
	var second := Sprite.new()
	second.texture = first.texture
	second.material = first.material
	first.material.blend_mode = CanvasItemMaterial.BLEND_MODE_MUL
	_main.add_child(second)
	_drain(fx, count)
	t._check(
		_template(fx, second) >= 0 and _template(fx, second) != _template(fx, first),
		"a material changed after a node used it makes a template of its own"
	)
	first.free()
	second.free()
	fx.stop()


# A Label whose inline Theme sets one Label colour to red.
static func _themed(colour_name: String) -> Label:
	var theme := Theme.new()
	theme.set_color(colour_name, "Label", Color.red)
	var label := Label.new()
	label.theme = theme
	return label


static func _material_sprite(blend: int) -> Sprite:
	var sprite := Sprite.new()
	sprite.texture = load(TEX)
	var material := CanvasItemMaterial.new()
	material.blend_mode = blend
	sprite.material = material
	return sprite


static func _curve(y: float) -> Curve:
	var curve := Curve.new()
	curve.add_point(Vector2(0, y))
	curve.add_point(Vector2(1, 1))
	return curve


static func _gradient(color: Color) -> Gradient:
	var gradient := Gradient.new()
	gradient.set_color(1, color)
	return gradient


static func _animated(speed: float) -> AnimatedSprite:
	var frames := SpriteFrames.new()
	frames.add_frame("default", load(TEX))
	frames.set_animation_speed("default", speed)
	var sprite := AnimatedSprite.new()
	sprite.frames = frames
	return sprite


static func _shaded(shader: Shader, k: float) -> Sprite:
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_param("k", k)
	var sprite := Sprite.new()
	sprite.material = material
	return sprite


# A sprite whose template no other has (its offset).
static func _own_sprite(i: int) -> Sprite:
	var sprite := Sprite.new()
	sprite.texture = load(TEX)
	sprite.offset = Vector2(i, -i)
	return sprite


# At most MAX_DESCRIBES describes a snapshot; the others wait, a child of a waiting node with
# them, and every node goes out with its spawn data once its turn comes.
func _test_cap() -> void:
	var fx := FxHost.new()
	fx.watch(_main)
	var nodes := []
	for i in CAP_NODES:
		nodes.append(_own_sprite(i))
		_main.add_child(nodes[-1])
	var parent := Node2D.new()
	parent.light_mask = 5
	_main.add_child(parent)
	var child := _own_sprite(-1)
	parent.add_child(child)
	nodes.append_array([parent, child])
	var worst := 0
	var spawned := {}  # fx ids sent with spawn data
	var count := 0
	while count < 20 and fx._records.size() < nodes.size():
		var before: int = fx.counters.describes
		for entry in _capture(fx, count):
			if entry[1] != null:
				spawned[entry[0]] = true
		worst = int(max(worst, fx.counters.describes - before))
		count += 1
	var all := true
	for node in nodes:
		var record = fx._records.get(node.get_instance_id())
		all = all and record != null and spawned.has(record[FxHost.Rec.ID])
	t._check(worst == FxHost.MAX_DESCRIBES, "at most %d describes a snapshot" % worst)
	t._check(all, "every node goes out with its spawn data after %d snapshots" % count)
	t._check(count == 3, "%d nodes of their own templates in 3 snapshots" % nodes.size())
	var parent_record = fx._records.get(parent.get_instance_id())
	var child_record = fx._records.get(child.get_instance_id())
	t._check(
		parent_record != null and child_record != null
		and child_record[FxHost.Rec.SPAWN][1] == FxCodec.Parent.FX
		and child_record[FxHost.Rec.SPAWN][2] == parent_record[FxHost.Rec.ID],
		"a child of a node that waited for its describe goes under it"
	)
	for node in nodes:
		if node != child:
			node.free()
	fx.stop()


# Pending nodes freed or moved before their turn: no error, no record, nothing left pending.
func _test_freed_pending() -> void:
	var fx := FxHost.new()
	fx.watch(_main)
	var nodes := []
	for i in CAP_NODES:
		nodes.append(_own_sprite(i))
		_main.add_child(nodes[-1])
	_capture(fx, 0)
	var waiting := []
	for node in nodes:
		if not fx._records.has(node.get_instance_id()):
			waiting.append(node)
	for i in 10:
		nodes.erase(waiting[i])
		waiting[i].free()
	var moved: Node = waiting[10]
	_main.remove_child(moved)
	var holder := Node2D.new()
	_main.add_child(holder)
	holder.add_child(moved)
	_drain(fx, 1)
	t._check(
		fx._pending.empty() and fx._records.size() == CAP_NODES - 10 + 1,
		"pending nodes freed before their turn are dropped, the others mirrored (%d)"
		% fx._records.size()
	)
	var moved_record = fx._records.get(moved.get_instance_id())
	t._check(
		moved_record != null and moved_record[FxHost.Rec.SPAWN][1] == FxCodec.Parent.FX,
		"a pending node moved under another goes under it"
	)
	for node in nodes:
		if is_instance_valid(node) and node != moved:
			node.free()
	holder.free()
	fx.stop()


# A value unchanged for REFRESH snapshots is read only in its node's refresh: a change of it goes
# out there, then REPEAT times, and reads back as the node's value.
func _test_quiet_values() -> void:
	var fx := FxHost.new()
	fx.watch(_main)
	var sprite := _own_sprite(0)
	_main.add_child(sprite)
	var count := 0
	while count <= FxHost.REFRESH + 2:
		_capture(fx, count)
		count += 1
	var record: Array = fx._records[sprite.get_instance_id()]
	var id: int = record[FxHost.Rec.ID]
	t._check(record[FxHost.Rec.ACTIVE].empty(), "unchanged values leave the snapshot's reads")
	var p_scale: int = _prop("scale")
	sprite.scale = Vector2(1.5, 0.75)
	var changed_at := count
	var refresh_at := changed_at
	while (refresh_at + id) % FxHost.REFRESH != 0:
		refresh_at += 1
	var seen_at := -1
	var sent := 0
	var read_back = null
	while count < refresh_at + FxHost.REPEAT:
		var entries := _capture(fx, count)
		for entry in entries:
			if entry[0] == id and entry[2][p_scale] != null:
				seen_at = count if seen_at < 0 else seen_at
				sent += 1
				read_back = _read_back(entries, id, p_scale)
		count += 1
	t._check(
		seen_at == refresh_at and refresh_at - changed_at < FxHost.REFRESH,
		"a quiet value's change goes out in its node's refresh, %d snapshots on" % [
			seen_at - changed_at
		]
	)
	t._check(sent == FxHost.REPEAT, "and is sent %d times (%d)" % [FxHost.REPEAT, sent])
	t._check(
		read_back is Vector2 and read_back.is_equal_approx(sprite.scale),
		"the client reads the new value (%s)" % [read_back]
	)
	var k_scale: int = Array(record[FxHost.Rec.PROPS]).find(p_scale)
	t._check(
		record[FxHost.Rec.ACTIVE].has(k_scale), "a changed value is read in every snapshot again"
	)
	sprite.free()
	fx.stop()


static func _prop(name: String) -> int:
	for i in FxCodec.PROPS.size():
		if FxCodec.PROPS[i][0] == name:
			return i
	return -1


# The value of one entry as a client parses it.
static func _read_back(entries: Array, id: int, p: int):
	var buf := StreamPeerBuffer.new()
	FxCodec.write(buf, entries)
	buf.seek(0)
	var parsed = FxCodec.read(buf)
	if parsed == null:
		return null
	for entry in parsed:
		if entry[0] == id:
			return entry[2][p]
	return null


# Nodes live, spawned, describes, and the ones not mirrored by reason and by mod.
func _test_counters() -> void:
	var fx := FxHost.new()
	fx.watch(_main)
	var layer := CanvasLayer.new()
	_main.add_child(layer)
	var texture := ImageTexture.new()
	var image := Image.new()
	image.create(2, 2, false, Image.FORMAT_RGBA8)
	texture.create_from_image(image)
	texture.resource_path = MOD_TEXTURE
	var hud := Sprite.new()
	hud.texture = texture
	layer.add_child(hud)
	var hazard := HAZARD.new()
	layer.add_child(hazard)
	hazard.add_child(ColorRect.new())  # no script or texture: its ancestor's mod
	var label := Label.new()
	label.hint_tooltip = "user://x"  # no description takes it
	_main.add_child(label)
	var sprites := []
	for i in 3:
		sprites.append(_own_sprite(0))
		_main.add_child(sprites[-1])
	_drain(fx, 0)
	sprites[0].free()
	var live_at_once: int = fx.counters.live
	_capture(fx, 50)
	var parent: Dictionary = fx.counters.dropped.get("parent", {})
	var describe: Dictionary = fx.counters.dropped.get("describe", {})
	t._check(
		parent.get(MOD_ID, 0) == 3,
		(
			"nodes under a parent clients lack count for the mod of their script, texture or "
			+ "nearest scripted ancestor %s"
		)
		% [fx.counters.dropped]
	)
	t._check(live_at_once == 2, "a record that leaves counts at once (%d live)" % live_at_once)
	t._check(describe.get("unknown", 0) == 1, "a node no description takes counts by reason")
	t._check(
		fx.counters.spawned == 3 and fx.counters.live == 2 and fx.counters.describes == 2,
		"nodes spawned, live and described are counted %s" % [fx.counters]
	)
	for sprite in sprites.slice(1, 2):
		sprite.free()
	label.free()
	layer.free()
	fx.stop()


static func _median(values: Array) -> float:
	values.sort()
	return values[values.size() / 2]


# What a new node costs: one with a template already made against one described, and what 85
# tweened sprites cost while their values are read and once the unchanged ones are quiet.
func _test_cost() -> void:
	var described := []
	var cached := []
	var active := []
	var quiet := []
	for _round in ROUNDS:
		var fx := FxHost.new()
		fx.watch(_main)
		var nodes := []
		for i in BURST:
			nodes.append(_material_sprite_at(i))
			_main.add_child(nodes[-1])
		var t0 := OS.get_ticks_usec()
		_capture(fx, 0)
		described.append((OS.get_ticks_usec() - t0) / float(BURST))
		for _i in BURST:
			nodes.append(_material_sprite_at(0))
			_main.add_child(nodes[-1])
		t0 = OS.get_ticks_usec()
		_capture(fx, 1)
		cached.append((OS.get_ticks_usec() - t0) / float(BURST))
		for node in nodes:
			node.free()
		var steady := []
		for _i in STEADY_NODES:
			steady.append(_material_sprite_at(0))
			_main.add_child(steady[-1])
		_capture(fx, 2)
		var costs := _steady(fx, steady, 3)
		active.append(costs[0])
		quiet.append(costs[1])
		for node in steady:
			node.free()
		fx.stop()
	var speedup := _median(described) / max(_median(cached), 0.001)
	print(
		(
			"  info: FX capture: a new node %.0f us described, %.0f us with its template known "
			+ "(%.1fx); %d tweened sprites %.0f us a snapshot while all their values are read, "
			+ "%.0f us once the unchanged ones are quiet"
		)
		% [
			_median(described),
			_median(cached),
			speedup,
			STEADY_NODES,
			_median(active),
			_median(quiet),
		]
	)
	t._check(
		speedup >= MIN_SPEEDUP,
		"a new node with a known template costs at most 1/%d of a describe" % MIN_SPEEDUP
	)


static func _material_sprite_at(i: int) -> Sprite:
	var sprite := _material_sprite(CanvasItemMaterial.BLEND_MODE_ADD)
	sprite.offset = Vector2(i, 0)
	return sprite


# Scale and alpha change in every snapshot from `from` on: [us a snapshot in the first 10, us a
# snapshot in 10 after REFRESH more]
func _steady(fx: FxHost, nodes: Array, from: int) -> Array:
	var costs := [0.0, 0.0]
	for n in range(from, from + FxHost.REFRESH + 20):
		for node in nodes:
			node.scale = Vector2(1.0 + n * 0.01, 1.0 + n * 0.01)
			node.modulate.a = 1.0 - n * 0.005
		var t0 := OS.get_ticks_usec()
		_capture(fx, n)
		var cost := (OS.get_ticks_usec() - t0) / 10.0
		if n < from + 10:
			costs[0] += cost
		elif n >= from + FxHost.REFRESH + 10:
			costs[1] += cost
	return costs


# BattleHost: without a ready peer the FX section is not captured (the node waits); with one it
# is.
func _test_no_ready_peer(together: Node):
	var host: Node = together.battle_host
	var session: Node = host.session
	var tree := t.get_tree()
	var ready := false
	for steam_id in session.peers:
		ready = ready or session.peers[steam_id].ready
	t._check(not ready, "no ready peer before the battle")
	host.set_process(false)
	tree.change_scene("res://main.tscn")
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	var main := tree.current_scene
	host._start_battle(main)
	var sprite := _own_sprite(7)
	main.add_child(sprite)
	var key := sprite.get_instance_id()
	var alone: Array = Snapshot.parse(host._build_snapshot()[1]).fx
	t._check(
		alone.empty() and host._fx._pending.has(key) and not host._fx._records.has(key),
		"without a ready peer the host captures no FX: the node waits"
	)
	session._add_peer(PEER).ready = true
	var shared: Array = Snapshot.parse(host._build_snapshot()[1]).fx
	var record = host._fx._records.get(key)
	var listed := false
	for entry in shared:
		listed = listed or record != null and entry[0] == record[FxHost.Rec.ID]
	t._check(listed, "with a ready peer it is captured")
	session.peers.erase(PEER)
	host._end_battle()
	host.set_process(true)
