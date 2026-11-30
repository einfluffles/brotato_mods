extends Reference
# Suite fx_rules: what a client accepts in an FX template and what the host does not send
# (sync/fx_rules.gd): the per-class allowlist (a property outside it is dropped, the node still
# builds), ranges, NaN and inf refused, the templates that froze a client, every allowlisted
# property of every class, the templates real nodes make, and the host's pre-check.

const SceneDescription := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/scene_description.gd"
)
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const FxHost := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_host.gd")
const FxClient := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_client.gd")
const FxRules := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_rules.gd")
const HAZARD := preload("res://mods-unpacked/einfluffles-TogetherTests/fixtures/fx_hazard.gd")
const TEX := "res://particles/sprites/particle_10.png"
const TEX2 := "res://particles/sprites/particle_11.png"
const FONT := "res://resources/fonts/actual/base/font_26.tres"
const THEME := "res://resources/themes/announcement_theme.tres"
const STYLE := "res://resources/themes/button_styles/button_hover.tres"
const SHADER := "res://resources/shaders/hue_shift.gdshader"
const SOUND := "res://resources/sounds/ui/coins.wav"
const PROBE_FRAMES := 5
const PROBE_MSEC := 100
const COST_NODES := 100
# Names a prefix rule is tried with, per class (a Control lists only its own theme items).
const PREFIXED := {
	"Label": [
		"custom_colors/font_color",
		"custom_constants/line_spacing",
		"custom_fonts/font",
		"custom_styles/normal",
	],
	"ShaderMaterial": ["shader_param/hue"],
}
# Values that must come before others: these make the others stored (or keep a range valid).
const FIRST := ["emission_shape", "particles_animation", "shader"]
# Particle properties stored only with a certain emission shape: [shape, names].
const SHAPES := [
	[CPUParticles2D.EMISSION_SHAPE_SPHERE, ["emission_sphere_radius"]],
	[CPUParticles2D.EMISSION_SHAPE_RECTANGLE, ["emission_rect_extents"]],
	[
		CPUParticles2D.EMISSION_SHAPE_DIRECTED_POINTS,
		["emission_colors", "emission_normals", "emission_points"],
	],
]

var t: Node
var _inline: int = SceneDescription.Tag.INLINE
var _path: int = SceneDescription.Tag.PATH


func _init(test_mod: Node) -> void:
	t = test_mod


func run(together: Node):
	_test_dropped()
	_test_ranges()
	_test_finite()
	_test_every_class()
	_test_real_templates()
	_test_cost()
	yield(_test_probes(), "completed")
	yield(_test_host(together.battle_host), "completed")


# A property outside the allowlist, or with a value outside its rule, is dropped with one warning
# naming class and property; the node still builds.
func _test_dropped() -> void:
	var cases := {
		"no rule (a node's process_priority)": [
			["Sprite", ["centered", false, "process_priority", 5], []], "Sprite.process_priority"
		],
		"no rule (a tooltip)": [
			["Label", ["hint_tooltip", "x", "uppercase", true], []], "Label.hint_tooltip"
		],
		"no rule (a polygon's bones)": [
			["Polygon2D", ["bones", [SceneDescription.Tag.ARRAY, []]], []], "Polygon2D.bones"
		],
		"an enum out of range": [["CPUParticles2D", ["draw_order", 7], []], "CPUParticles2D.draw_order"],
		"a value of another type": [["Line2D", ["sharp_limit", "far"], []], "Line2D.sharp_limit"],
		"a texture by a path that is no texture": [
			["Sprite", ["normal_map", [_path, SOUND]], []], "Sprite.normal_map"
		],
		"a resource inside a plain value": [
			["Polygon2D", ["polygon", [SceneDescription.Tag.ARRAY, [[_path, TEX]]]], []],
			"Polygon2D.polygon",
		],
		"an inline resource of another class": [
			["Sprite", ["material", [_inline, 0]], [["Gradient", "", []]]], "Sprite.material"
		],
		"a material's next pass": [
			[
				"Sprite",
				["material", [_inline, 1]],
				[["CanvasItemMaterial", "", []], ["CanvasItemMaterial", "", ["next_pass", [_inline, 0]]]],
			],
			"CanvasItemMaterial.next_pass",
		],
		"an inline resource as a shader parameter": [
			[
				"Sprite",
				["material", [_inline, 1]],
				[
					["Curve", "", []],
					["ShaderMaterial", "", ["shader", [_path, SHADER], "shader_param/hue", [_inline, 0]]],
				],
			],
			"ShaderMaterial.shader_param/hue",
		],
		"a frame that is no texture": [
			[
				"AnimatedSprite",
				["frames", [_inline, 0]],
				[["SpriteFrames", "", ["animations", _frames([SOUND], 5.0)]]],
			],
			"SpriteFrames.animations",
		],
	}
	for label in cases:
		var warned := {}
		var built = _build(cases[label][0], warned)
		var key: String = "drop " + cases[label][1]
		t._check(
			built is Node and warned.has(key),
			"dropped, the node builds: %s (%s, warned %s)" % [label, built, warned.keys()]
		)
		if built is Node:
			built.free()
	var warned := {}
	var checked = FxRules.check(
		["Sprite", ["process_priority", 1, "unique_name_in_owner", true, "centered", false], []],
		FxRules.skipped(),
		warned
	)
	t._check(
		checked is Array and checked[1] == ["centered", false] and warned.size() == 2,
		"the template keeps only allowlisted properties, one warning each (%s, %s)" % [checked, warned]
	)
	var built = _build(["Sprite", ["process_priority", 1], []], warned)
	t._check(warned.size() == 2, "a property dropped again warns no more")
	if built is Node:
		built.free()
	# Shader parameters (a headless game lists none, so by the rules alone): plain values and
	# textures by path stay.
	var params := [
		"shader", [_path, SHADER], "shader_param/hue", 0.5, "shader_param/noise", [_path, TEX]
	]
	warned = {}
	checked = FxRules.check(
		["Sprite", ["material", [_inline, 0]], [["ShaderMaterial", "", params]]], {}, warned
	)
	t._check(
		checked is Array and checked[2][0][2] == params and warned.empty(),
		"a shader parameter keeps a plain value and a texture by path (%s)" % [warned.keys()]
	)


# Values held to their ranges.
func _test_ranges() -> void:
	var particles = _build(
		[
			"CPUParticles2D",
			["preprocess", 1e9, "speed_scale", 1e9, "lifetime", 1e-9, "fixed_fps", 1000000],
			[],
		]
	)
	t._check(
		particles is CPUParticles2D and particles.preprocess == FxRules.MAX_PREPROCESS
		and particles.speed_scale == FxRules.MAX_PARTICLE_SPEED
		and is_equal_approx(particles.lifetime, FxRules.MIN_LIFETIME)
		and particles.fixed_fps == FxRules.MAX_FIXED_FPS,
		"particles: preprocess, speed_scale, lifetime and fixed_fps held to their ranges"
	)
	_free(particles)
	var long = _build(["CPUParticles2D", ["lifetime", 1e9, "speed_scale", -5.0], []])
	t._check(
		long is CPUParticles2D and long.lifetime == FxRules.MAX_LIFETIME and long.speed_scale == 0.0,
		"particles: lifetime at most %s, speed_scale not below 0" % FxRules.MAX_LIFETIME
	)
	_free(long)
	for scale in [1e30, -1e30]:
		var sprite = _animated(scale, 1e30)
		var want: float = FxRules.MAX_SPEED_SCALE if scale > 0 else 0.0
		t._check(
			sprite is AnimatedSprite
			and sprite.speed_scale == want
			and sprite.frames.get_animation_speed("default") == FxRules.MAX_FRAMES_PER_SECOND,
			"AnimatedSprite speed_scale %s held to %s, its animation's speed to %s" % [
				scale, want, FxRules.MAX_FRAMES_PER_SECOND
			]
		)
		_free(sprite)
	for precision in [0, 1000000]:
		var line = _build(["Line2D", ["round_precision", precision], []])
		t._check(
			line is Line2D and line.round_precision == int(clamp(precision, 1, 32)),
			"Line2D round_precision %d held to 1..32" % precision
		)
		_free(line)
	var extents := Vector2(1e9, -5)
	var vector = _build(
		["CPUParticles2D", ["emission_shape", 2, "emission_rect_extents", extents], []]
	)
	t._check(
		vector is CPUParticles2D
		and vector.emission_rect_extents == Vector2(FxRules.MAX_EXTENT, 0),
		"a Vector2 is held per axis (%s)" % [vector.emission_rect_extents if vector else null]
	)
	_free(vector)


func _test_finite() -> void:
	var curve_data := [Vector2(0, NAN), 0.0, 0.0, 0, 0]
	var cases := {
		"NaN in a range": ["Line2D", ["sharp_limit", NAN], []],
		"inf in a range": ["CPUParticles2D", ["lifetime", INF], []],
		"-inf in a range": ["CPUParticles2D", ["preprocess", -INF], []],
		"NaN in a Vector2": ["CPUParticles2D", ["gravity", Vector2(NAN, 0)], []],
		"inf in a Color": ["Label", ["custom_colors/font_color", Color(INF, 0, 0, 1)], []],
		"inf in a Rect2": ["Sprite", ["region_rect", Rect2(0, 0, INF, 1)], []],
		"inf in a pooled array": [
			"Polygon2D", ["polygon", PoolVector2Array([Vector2.ZERO, Vector2(INF, 1)])], []
		],
		"NaN in an inline Curve": [
			"Line2D",
			["width_curve", [_inline, 0]],
			[["Curve", "", ["_data", SceneDescription.new()._encode(curve_data, 0)]]],
		],
		"NaN in an inline Gradient": [
			"Line2D", ["gradient", [_inline, 0]], [["Gradient", "", ["offsets", PoolRealArray([0, NAN])]]]
		],
		"NaN as a shader parameter": [
			"Sprite",
			["material", [_inline, 0]],
			[["ShaderMaterial", "", ["shader", [_path, SHADER], "shader_param/hue", NAN]]],
		],
		"NaN as an animation's speed": [
			"AnimatedSprite",
			["frames", [_inline, 0]],
			[["SpriteFrames", "", ["animations", _frames([TEX], NAN)]]],
		],
	}
	for label in cases:
		var built = FxClient.new()._rebuild(cases[label])
		t._check(built is String, "refused: %s (%s)" % [label, built])
		_free(built)
	var warned := {}
	var built = _build(["Line2D", ["sharp_limit", 2.0, "process_priority", NAN], []], warned)
	t._check(
		built is Line2D and warned.has("drop Line2D.process_priority"),
		"a property without a rule is dropped, also when it is not finite"
	)
	_free(built)


# One case per class (and per resource class) with every allowlisted property set: the node
# builds, nothing is dropped, every value arrives.
func _test_every_class() -> void:
	for klass in FxRules.CLASSES + FxRules.RESOURCE_CLASSES:
		var names := _rule_names(klass)
		var cases := [[]]
		for name in names:
			cases[0].append(name)
		if klass == "CPUParticles2D":
			cases = []
			var shaped := ["emission_shape"]
			for shape in SHAPES:
				shaped += shape[1]
			var plain := []
			for name in names:
				if not name in shaped:
					plain.append(name)
			for shape in SHAPES:
				cases.append([["emission_shape", shape[0]]] + plain + shape[1])
		var ok := true
		var detail := ""
		for names_of_case in cases:
			var result := _every(klass, names_of_case)
			ok = ok and result == ""
			if result != "":
				detail = result
		t._check(ok, "%s with every allowlisted property set (%d names) %s" % [
			klass, names.size(), detail
		])


# "" or what went wrong.
func _every(klass: String, names: Array) -> String:
	var resources := []
	var properties := []
	var expected := {}
	var resource_class: bool = klass in FxRules.RESOURCE_CLASSES
	var sample: Object = ClassDB.instance(klass)
	var ordered := []
	for entry in names:
		if entry is Array or entry in FIRST:
			ordered.push_front(entry)
		else:
			ordered.append(entry)
	for entry in ordered:
		var name: String = entry[0] if entry is Array else entry
		if not _listed(sample, name):  # a headless game lists no shader parameters
			print("  info: a %s does not store %s here: not tried" % [klass, name])
			continue
		var rule := FxRules.rule_of(klass, name)
		var value = entry[1] if entry is Array else _sample(sample, name, rule, resources)
		sample.set(name, _decoded(value, resources))  # so later names see it (stored or not)
		properties.append(name)
		properties.append(value)
		expected[name] = value
	if sample is Node:
		sample.free()
	var description: Array
	if resource_class:
		resources.append([klass, "", properties])
		description = ["Node2D", [], resources]
	else:
		description = [klass, properties, resources]
	var warned := {}
	var built = _build(description, warned)
	if not built is Node:
		return "(%s)" % [built]
	var object: Object = built
	if resource_class:
		var rebuilt = SceneDescription.new()
		rebuilt._resource_classes = FxRules.RESOURCE_CLASSES
		rebuilt._scripts = false
		for entry in resources:
			rebuilt._add_resource(entry)
		object = rebuilt._resources[-1]
	var wrong := []
	for name in expected:
		if not _arrived(object.get(name), expected[name], resources):
			wrong.append("%s %s != %s" % [name, object.get(name), expected[name]])
	built.free()
	if not warned.empty() or not wrong.empty():
		return "(dropped %s, wrong %s)" % [warned.keys(), wrong]
	return ""


# A value the rule takes, other than the class's default where the rule allows.
func _sample(object: Object, name: String, rule: Array, resources: Array):
	var overrides := {
		"_data": SceneDescription.new()._encode(
			[Vector2(0, 0), 0.0, 0.0, 0, 0, Vector2(1, 1), 0.0, 0.0, 0, 0], 0
		),
		"min_value": -2.0,
		"max_value": 2.0,
		"next_pass": null,
		"custom_fonts/font": [_path, FONT],
		"custom_styles/normal": [_path, STYLE],
		"theme": [_path, THEME],
		"shader": [_path, SHADER],
		"theme_type_variation": "Label",
	}
	if overrides.has(name):
		return overrides[name]
	var current = object.get(name)
	match rule[0]:
		FxRules.Rule.RANGE:
			if typeof(current) == TYPE_VECTOR2:
				return Vector2(rule[2], rule[1])
			return rule[2]
		FxRules.Rule.ENUM:
			return rule[1] - 1
		FxRules.Rule.RESOURCE:
			if not rule[1].empty():
				resources.append([rule[1][0], "", []])
				return [_inline, resources.size() - 1]
			return [_path, TEX]
		FxRules.Rule.PARAM:
			return 0.5
		FxRules.Rule.ANIMATIONS:
			return _frames([TEX, TEX2], 12.0)
	match typeof(current):
		TYPE_BOOL:
			return not current
		TYPE_INT:
			return current + 1
		TYPE_REAL:
			return current + 0.5
		TYPE_VECTOR2:
			return current + Vector2(1, 2)
		TYPE_COLOR:
			return Color(0.25, 0.5, 0.75, 1)
		TYPE_STRING:
			return "x"
		TYPE_RECT2:
			return Rect2(1, 2, 3, 4)
		TYPE_VECTOR2_ARRAY:
			return PoolVector2Array([Vector2(0, 0), Vector2(10, 0), Vector2(0, 10)])
		TYPE_REAL_ARRAY:
			return PoolRealArray([0.0, 0.5, 1.0])
		TYPE_COLOR_ARRAY:
			return PoolColorArray([Color.red, Color.green, Color.blue])
	return current


static func _listed(object: Object, name: String) -> bool:
	for property in object.get_property_list():
		if property.name == name and property.usage & PROPERTY_USAGE_STORAGE:
			return true
	return name.begins_with("custom_") and object is Control  # stored once set


static func _decoded(value, resources: Array):
	if value is Array and value.size() == 2 and value[0] is int:
		if value[0] == SceneDescription.Tag.PATH:
			return load(value[1])
		if value[0] == SceneDescription.Tag.INLINE:
			return ClassDB.instance(resources[value[1]][0])
		return SceneDescription.new()._decode(value, 0)
	return value


static func _arrived(got, want, resources: Array) -> bool:
	if want == null:
		return got == null
	if want is Array and want.size() == 2 and want[0] is int:
		match want[0]:
			SceneDescription.Tag.PATH:
				return got is Resource and got.resource_path == want[1]
			SceneDescription.Tag.INLINE:
				return got is Resource and got.get_class() == resources[want[1]][0]
		return got != null
	if typeof(want) == TYPE_REAL and typeof(got) == TYPE_REAL:
		return is_equal_approx(got, want)
	if typeof(want) == TYPE_COLOR and typeof(got) == TYPE_COLOR:
		return got.is_equal_approx(want)
	return typeof(got) == typeof(want) and got == want


# Every name with a rule for the class and the classes it extends, prefixes as PREFIXED names.
static func _rule_names(klass: String) -> Array:
	var names := []
	var holder := klass
	while holder != "":
		for name in FxRules.RULES.get(holder, {}):
			if name.ends_with("/"):
				for full in PREFIXED.get(klass, []):
					if full.begins_with(name):
						names.append(full)
			elif not name in names:
				names.append(name)
		holder = ClassDB.get_parent_class(holder)
	return names


# Nodes as the fx_mirror suites and Kozmik make them: the host's template is the description as it
# was, nothing dropped, and a client builds it.
func _test_real_templates() -> void:
	var nodes := []
	var sprite := Sprite.new()
	sprite.texture = load(TEX)
	sprite.centered = false
	sprite.offset = Vector2(0, -3)
	var material := CanvasItemMaterial.new()
	material.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	sprite.material = material
	nodes.append(sprite)
	var hazard: Node2D = HAZARD.new()
	hazard.kind = "mine"
	nodes.append(hazard)
	var aura := CPUParticles2D.new()
	aura.amount = 12
	aura.emitting = true
	aura.direction = Vector2(0, 1)
	aura.emission_shape = CPUParticles2D.EMISSION_SHAPE_SPHERE
	aura.emission_sphere_radius = 24.0
	aura.gravity = Vector2.ZERO
	aura.spread = 180.0
	aura.scale_amount = 2.0
	aura.scale_amount_random = 0.5
	aura.lifetime = 0.6
	aura.initial_velocity = 40.0
	aura.initial_velocity_random = 0.3
	aura.explosiveness = 0.8
	aura.one_shot = true
	aura.local_coords = false
	aura.radial_accel = -20.0
	aura.self_modulate = Color(1, 0.5, 0.2, 0.8)
	nodes.append(aura)
	var forge := CPUParticles2D.new()
	forge.preprocess = 6.0
	forge.emission_shape = CPUParticles2D.EMISSION_SHAPE_RECTANGLE
	forge.emission_rect_extents = Vector2(400, 30)
	nodes.append(forge)
	var label := Label.new()
	label.text = "4.2s"
	label.align = Label.ALIGN_CENTER
	label.add_font_override("font", load(FONT))
	label.add_color_override("font_color", Color(1, 0.5, 0.25, 1))
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	nodes.append(label)
	var rect := ColorRect.new()
	rect.color = Color.red
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	nodes.append(rect)
	var line := Line2D.new()
	line.width = 7.0
	line.points = PoolVector2Array([Vector2.ZERO, Vector2(40, 0)])
	line.texture_mode = Line2D.LINE_TEXTURE_TILE
	line.end_cap_mode = Line2D.LINE_CAP_ROUND
	line.default_color = Color(0.5, 0.8, 1, 0.9)
	nodes.append(line)
	var polygon := Polygon2D.new()
	polygon.polygon = PoolVector2Array([Vector2(-10, 0), Vector2(0, -10), Vector2(10, 0)])
	polygon.show_behind_parent = true
	nodes.append(polygon)
	var node := Node2D.new()
	node.z_as_relative = false
	nodes.append(node)
	var host := FxHost.new()
	var skipped := FxRules.skipped()
	for n in nodes:
		var description = host._describe(n)
		var warned := {}
		var checked = FxRules.host_check(description, skipped, warned)
		t._check(
			checked is Array and var2bytes(checked) == var2bytes(description) and warned.empty(),
			"a real %s's template passes unchanged (%s)" % [n.get_class(), warned.keys()]
		)
		var built = _build(checked)
		t._check(built is Node, "and a client builds it (%s)" % [built])
		_free(built)
		n.free()
	host.stop()


# What the host's pre-check costs per new template, next to the describe it follows.
func _test_cost() -> void:
	var host := FxHost.new()
	var skipped := FxRules.skipped()
	var nodes := []
	for i in COST_NODES:
		var sprite := Sprite.new()
		sprite.texture = load(TEX)
		sprite.offset = Vector2(i, 0)
		var particles := CPUParticles2D.new()
		particles.lifetime = 0.5 + i * 0.01
		particles.color_ramp = Gradient.new()
		nodes.append(sprite)
		nodes.append(particles)
	var start := OS.get_ticks_usec()
	var descriptions := []
	for n in nodes:
		descriptions.append(host._describe(n))
	var describe_usec := OS.get_ticks_usec() - start
	start = OS.get_ticks_usec()
	var ok := true
	for description in descriptions:
		ok = ok and FxRules.host_check(description, skipped, {}) is Array
	var check_usec := OS.get_ticks_usec() - start
	t._check(ok, "the pre-check passes %d sprites and particles" % nodes.size())
	print(
		"  info: FX template pre-check: %.0f us per new template (describe: %.0f us)"
		% [float(check_usec) / nodes.size(), float(describe_usec) / nodes.size()]
	)
	for n in nodes:
		n.free()
	host.stop()


# The templates that froze a client (a particle node's preprocess, an AnimatedSprite's speed) are
# built, enter the tree and run PROBE_FRAMES frames in under PROBE_MSEC.
func _test_probes():
	var tree := t.get_tree()
	var start := OS.get_ticks_msec()
	for _i in PROBE_FRAMES:
		yield(tree, "idle_frame")
	var idle_msec := OS.get_ticks_msec() - start
	var inline_frames := [
		"AnimatedSprite",
		["frames", [_inline, 0], "speed_scale", 1e30, "playing", true],
		[["SpriteFrames", "", ["animations", _frames([TEX, TEX2], 5.0)]]],
	]
	var worst := ["CPUParticles2D", ["preprocess", 1e9, "fixed_fps", 1000000, "lifetime", 1e-9], []]
	var probes := {
		"preprocess 1e9": ["CPUParticles2D", ["preprocess", 1e9], []],
		"AnimatedSprite speed_scale 1e30, inline SpriteFrames": inline_frames,
		"particles at every limit, 1024 of them": worst,
	}
	for label in probes:
		start = OS.get_ticks_msec()
		var node = FxClient.new()._rebuild(probes[label])
		if not node is Node:
			t._check(false, "probe built: %s (%s)" % [label, node])
			continue
		if node is CPUParticles2D:
			node.amount = FxRules.MAX_AMOUNT  # as a snapshot can set it
			node.emitting = true
		t.add_child(node)
		for _i in PROBE_FRAMES:
			yield(tree, "idle_frame")
		var msec := OS.get_ticks_msec() - start
		t._check(
			is_instance_valid(node) and msec < PROBE_MSEC,
			"probe %s: built, in the tree, %d frames in %d ms (under %d; %d frames idle: %d ms)" % [
				label, PROBE_FRAMES, msec, PROBE_MSEC, PROBE_FRAMES, idle_msec
			]
		)
		node.queue_free()
	yield(tree, "idle_frame")


# The host leaves out a node a client would reject, sends a template without a dropped property,
# and holds a value to its range before sending it.
func _test_host(host: Node):
	var tree := t.get_tree()
	host.set_process(false)
	tree.change_scene("res://main.tscn")
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	var main := tree.current_scene
	host._start_battle(main)
	var rejected := Line2D.new()
	rejected.sharp_limit = NAN
	main.add_child(rejected)
	var noisy := Sprite.new()
	noisy.texture = load(TEX)
	noisy.process_priority = 3
	noisy.centered = false
	main.add_child(noisy)
	var probe := CPUParticles2D.new()
	probe.preprocess = 1e9
	probe.emitting = false  # it would freeze this game at its first frame; freed before one
	main.add_child(probe)
	var child := Sprite.new()
	child.texture = load(TEX)
	rejected.add_child(child)
	var msg: Array = bytes2var(var2bytes(host._build_snapshot()), false)
	var records: Dictionary = host._fx._records
	var snap := Snapshot.parse(msg[1])
	t._check(
		not records.has(rejected.get_instance_id()) and not records.has(child.get_instance_id()),
		"the host does not record a node a client would reject (NaN), nor its child"
	)
	t._check(
		not snap.empty() and snap.fx.size() == 2,
		"its snapshot lists the other two (%d)" % [snap.fx.size() if not snap.empty() else -1]
	)
	var noisy_record = records.get(noisy.get_instance_id())
	var probe_record = records.get(probe.get_instance_id())
	var templates: Array = host._fx.templates
	if noisy_record == null or probe_record == null:
		t._check(false, "the host records the node with a dropped property and the probe")
	else:
		var names: Array = templates[noisy_record[FxHost.Rec.SPAWN][0]][1]
		t._check(
			not "process_priority" in names and "centered" in names,
			"its template leaves the dropped property out (%s)" % [names]
		)
		var values: Array = templates[probe_record[FxHost.Rec.SPAWN][0]][1]
		var at := values.find("preprocess")
		t._check(
			at >= 0 and values[at + 1] == FxRules.MAX_PREPROCESS,
			"the template it sends holds preprocess at %s" % FxRules.MAX_PREPROCESS
		)
	var count := templates.size()
	var made := [rejected, noisy, probe]
	for _i in 3:
		var again := Line2D.new()
		again.sharp_limit = NAN
		main.add_child(again)
		made.append(again)
	host._build_snapshot()
	t._check(templates.size() == count, "rejected nodes make no template")
	for node in made:
		node.free()
	host._end_battle()
	host.set_process(true)


func _animated(scale: float, speed: float):
	return _build(
		[
			"AnimatedSprite",
			["frames", [_inline, 0], "speed_scale", scale],
			[["SpriteFrames", "", ["animations", _frames([TEX], speed)]]],
		]
	)


# SpriteFrames' animations as describe encodes them: one animation "default".
func _frames(paths: Array, speed: float) -> Array:
	var frames := []
	for path in paths:
		frames.append([_path, path])
	var pairs := [
		"frames", [SceneDescription.Tag.ARRAY, frames], "loop", true, "name", "default", "speed", speed
	]
	return [SceneDescription.Tag.ARRAY, [[SceneDescription.Tag.DICTIONARY, pairs]]]


# The client's way to a node (FxRules.build, as FxClient._rebuild and the host's pre-check use it).
static func _build(description, warned := {}):
	var built = FxRules.build(description, FxRules.skipped(), warned)
	return built[1] if built is Array else built


static func _free(built) -> void:
	if built is Node:
		built.free()
