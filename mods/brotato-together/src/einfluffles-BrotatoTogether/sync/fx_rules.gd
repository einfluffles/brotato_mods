extends Reference
# What the FX mirror takes and accepts, shared by the host (sync/fx_host.gd) and clients
# (sync/fx_client.gd): the classes, the resource classes a template may hold, the limits, which
# textures a client loads as a type, the game's own nodes that clients get another way, the
# values no template carries, and the template rules (RULES, build). Static only; preloads
# fx_codec.gd and scene_description.gd, nothing that preloads it back.

enum Rule { ANY, RANGE, ENUM, RESOURCE, PARAM, ANIMATIONS, POINTS }  # RULES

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
	"Panel",
	"Polygon2D",
	"Sprite",
]
const RESOURCE_CLASSES := [
	"CanvasItemMaterial", "Curve", "Gradient", "ShaderMaterial", "SpriteFrames", "StyleBoxFlat"
]
const TEXTURE_EXTENSIONS := ["jpeg", "jpg", "png", "res", "svg", "tres", "webp"]
const MAX_LIVE := FxCodec.MAX_FX
const MAX_TEMPLATES := 256  # per battle
const MAX_TEMPLATE_BYTES := 4096
# Values from the network must not cost much memory or time: particles, their steps per second,
# a line's round joints.
const MAX_AMOUNT := 1024
const MAX_FIXED_FPS := 60
const MAX_ROUND_PRECISION := 32
const MAX_WARNINGS := 16
const RULE_WARNINGS := "rules"  # warned[RULE_WARNINGS]: the rules' own MAX_WARNINGS
# A particle node simulates up to MAX_PREPROCESS seconds when it starts (30 steps a second, or
# fixed_fps); an AnimatedSprite steps its frames up to MAX_FRAMES_PER_SECOND * MAX_SPEED_SCALE
# times a second, one loop pass each.
const MAX_PREPROCESS := 10.0
# A particle node simulates its preprocess again whenever its time is exactly 0 at the start of a
# frame (CPUParticles2D::_update_internal): while speed_scale keeps it from moving, and after a
# step as long as its lifetime wraps it to 0 (fmod). Steps are speed_scale / fixed_fps, or with
# fixed_fps 0 the frame's delta times speed_scale (taken as at most MAX_FRAME_DELTA). A template
# keeps a preprocess only with speed_scale at least MIN_PREPROCESS_SPEED and lifetime at least two
# steps, and no longer than lifetime / speed_scale (all particles have cycled by then). When it
# starts (also again after emitting stops and starts), a node simulates at most
# PREPROCESS_BUDGET particle steps: preprocess times steps a second times amount
# (preprocess_for). Kozmik's ember layer needs about 7600.
const MIN_PREPROCESS_SPEED := 0.05
const MAX_FRAME_DELTA := 0.25
const PREPROCESS_BUDGET := 8192
const DEFAULT_STEPS := 30.0  # steps a second with fixed_fps 0
const MAX_POLYGON_POINTS := 64  # a Polygon2D is triangulated in every redraw
const MAX_PARTICLE_SPEED := 8.0
const MIN_LIFETIME := 0.01
const MAX_LIFETIME := 60.0
const MAX_SPEED_SCALE := 8.0
const MAX_FRAMES_PER_SECOND := 120.0
const MAX_SPRITE_FRAMES := 1024  # hframes, vframes, a particle material's frames
const MAX_EXTENT := 4096.0  # sizes and offsets that only place what is drawn
# A StyleBoxFlat (a Panel's) draws a few rings of at most 4 * (corner_detail + 1) points each, its
# radii and borders fitted to the rect (StyleBoxFlat::draw), so its CPU cost is bounded by
# corner_detail (the engine holds it to 1..20, as anti_aliasing_size to 0.01..10). Borders,
# radii, the shadow and the expand margins only change how much is filled, skew how it is sheared.
const MAX_BORDER := 64
const MAX_CORNER_RADIUS := 256
const MAX_CORNER_DETAIL := 20
const MAX_SHADOW := 64
const MAX_EXPAND := 256.0
# Encoded values nest two levels per value level ([tag, payload]).
const MAX_ENCODED_DEPTH := 2 * SceneDescription.MAX_DEPTH + 2

# The template rules. Per engine class (the node's or inline resource's class, then the classes
# it extends: ClassDB.get_parent_class), property -> rule; a name with a "/" goes by its prefix
# ("custom_colors/", "shader_param/"). A property without a rule, or with a value outside it (of
# another type, a resource of another class), is dropped from the template with one warning, and
# the node still builds. A float that is not finite refuses the template. Rules:
# - [ANY]: a plain value, no resource anywhere in it
# - [RANGE, low, high]: an int, float or Vector2 (per axis), held to the range
# - [ENUM, n]: an int from 0 to n - 1
# - [RESOURCE, inline classes, path extensions]: none, an inline resource of those classes, or a
#   resource by a path with one of those extensions ("<file>::<id>" by the file's)
# - [PARAM]: a shader parameter, a plain value or a texture by path
# - [ANIMATIONS]: SpriteFrames' animations, frames by texture path, speed held
# - [POINTS, n]: a pooled array of at most n entries
# A held value warns once too. A path's extension must also be one SceneDescription loads.
const POOLED := [TYPE_REAL_ARRAY, TYPE_VECTOR2_ARRAY, TYPE_COLOR_ARRAY]
const RESOURCE_FILES := ["res", "tres"]
const ANY := [Rule.ANY]
const UNIT := [Rule.RANGE, 0.0, 1.0]
const CURVE := [Rule.RESOURCE, ["Curve"], RESOURCE_FILES]
const GRADIENT := [Rule.RESOURCE, ["Gradient"], RESOURCE_FILES]
const TEXTURE := [Rule.RESOURCE, [], TEXTURE_EXTENSIONS]
const RULES := {
	"Node": {
		"pause_mode": [Rule.ENUM, 3],
		"physics_interpolation_mode": [Rule.ENUM, 3],
	},
	"CanvasItem": {
		"light_mask": [Rule.RANGE, 0, (1 << 20) - 1],
		"material": [Rule.RESOURCE, ["CanvasItemMaterial", "ShaderMaterial"], RESOURCE_FILES],
		"show_behind_parent": ANY,
		"use_parent_material": ANY,
	},
	"Node2D": {"z_as_relative": ANY},
	"Control": {
		"anchor_bottom": [Rule.RANGE, -16.0, 16.0],
		"anchor_left": [Rule.RANGE, -16.0, 16.0],
		"anchor_right": [Rule.RANGE, -16.0, 16.0],
		"anchor_top": [Rule.RANGE, -16.0, 16.0],
		"custom_colors/": ANY,
		"custom_constants/": [Rule.RANGE, -1024, 1024],
		"custom_fonts/": [Rule.RESOURCE, [], RESOURCE_FILES],
		"custom_styles/": [Rule.RESOURCE, ["StyleBoxFlat"], RESOURCE_FILES],
		"grow_horizontal": [Rule.ENUM, 3],
		"grow_vertical": [Rule.ENUM, 3],
		"mouse_filter": [Rule.ENUM, 3],
		"rect_clip_content": ANY,
		"rect_min_size": [Rule.RANGE, 0.0, MAX_EXTENT],
		"rect_pivot_offset": [Rule.RANGE, -MAX_EXTENT, MAX_EXTENT],
		"size_flags_horizontal": [Rule.RANGE, 0, 15],
		"size_flags_stretch_ratio": [Rule.RANGE, 0.0, 64.0],
		"size_flags_vertical": [Rule.RANGE, 0, 15],
		"theme": [Rule.RESOURCE, [], RESOURCE_FILES],
		"theme_type_variation": ANY,
	},
	"AnimatedSprite": {
		"centered": ANY,
		"frames": [Rule.RESOURCE, ["SpriteFrames"], RESOURCE_FILES],
		"offset": ANY,
		"playing": ANY,
		"speed_scale": [Rule.RANGE, 0.0, MAX_SPEED_SCALE],  # the engine takes none below 0
	},
	"CPUParticles2D": {
		"angle": ANY,
		"angle_curve": CURVE,
		"angle_random": UNIT,
		"angular_velocity": ANY,
		"angular_velocity_curve": CURVE,
		"angular_velocity_random": UNIT,
		"anim_offset": UNIT,
		"anim_offset_curve": CURVE,
		"anim_offset_random": UNIT,
		"anim_speed": ANY,
		"anim_speed_curve": CURVE,
		"anim_speed_random": UNIT,
		"color_initial_ramp": GRADIENT,
		"color_ramp": GRADIENT,
		"damping": ANY,
		"damping_curve": CURVE,
		"damping_random": UNIT,
		"draw_order": [Rule.ENUM, 2],
		"emission_colors": ANY,
		"emission_normals": ANY,
		"emission_points": ANY,
		"emission_rect_extents": [Rule.RANGE, 0.0, MAX_EXTENT],
		"emission_shape": [Rule.ENUM, 5],
		"emission_sphere_radius": [Rule.RANGE, 0.0, MAX_EXTENT],
		"explosiveness": UNIT,
		"fixed_fps": [Rule.RANGE, 0, MAX_FIXED_FPS],
		"flag_align_y": ANY,
		"fract_delta": ANY,
		"gravity": ANY,
		"hue_variation": [Rule.RANGE, -1.0, 1.0],
		"hue_variation_curve": CURVE,
		"hue_variation_random": UNIT,
		"initial_velocity": ANY,
		"initial_velocity_random": UNIT,
		"lifetime": [Rule.RANGE, MIN_LIFETIME, MAX_LIFETIME],
		"lifetime_randomness": UNIT,
		"linear_accel": ANY,
		"linear_accel_curve": CURVE,
		"linear_accel_random": UNIT,
		"local_coords": ANY,
		"normalmap": TEXTURE,
		"one_shot": ANY,
		"orbit_velocity": ANY,
		"orbit_velocity_curve": CURVE,
		"orbit_velocity_random": UNIT,
		"preprocess": [Rule.RANGE, 0.0, MAX_PREPROCESS],
		"radial_accel": ANY,
		"radial_accel_curve": CURVE,
		"radial_accel_random": UNIT,
		"randomness": UNIT,
		"scale_amount": ANY,
		"scale_amount_curve": CURVE,
		"scale_amount_random": UNIT,
		"speed_scale": [Rule.RANGE, 0.0, MAX_PARTICLE_SPEED],
		"spread": [Rule.RANGE, 0.0, 180.0],
		"tangential_accel": ANY,
		"tangential_accel_curve": CURVE,
		"tangential_accel_random": UNIT,
	},
	"ColorRect": {},
	"Label": {
		"align": [Rule.ENUM, 4],
		"autowrap": ANY,
		"clip_text": ANY,
		"lines_skipped": [Rule.RANGE, 0, 999],
		"max_lines_visible": [Rule.RANGE, -1, 999],
		"percent_visible": [Rule.RANGE, -1.0, 1.0],
		"uppercase": ANY,
		"valign": [Rule.ENUM, 4],
	},
	"Line2D": {
		"antialiased": ANY,
		"begin_cap_mode": [Rule.ENUM, 3],
		"end_cap_mode": [Rule.ENUM, 3],
		"gradient": GRADIENT,
		"joint_mode": [Rule.ENUM, 3],
		"round_precision": [Rule.RANGE, 1, MAX_ROUND_PRECISION],
		"sharp_limit": [Rule.RANGE, 0.0, 1000.0],
		"texture_mode": [Rule.ENUM, 3],
		"width_curve": CURVE,
	},
	"Panel": {},  # its look: custom_styles/panel (Control)
	"Polygon2D": {
		"antialiased": ANY,
		"invert_border": [Rule.RANGE, 0.1, 16384.0],
		"invert_enable": ANY,
		"offset": ANY,
		"polygon": [Rule.POINTS, MAX_POLYGON_POINTS],
		"texture_offset": ANY,
		"texture_rotation_degrees": ANY,
		"texture_scale": ANY,
		"uv": [Rule.POINTS, MAX_POLYGON_POINTS],
		"vertex_colors": [Rule.POINTS, MAX_POLYGON_POINTS],
	},
	"Sprite": {
		"centered": ANY,
		"hframes": [Rule.RANGE, 1, MAX_SPRITE_FRAMES],
		"normal_map": TEXTURE,
		"offset": ANY,
		"region_enabled": ANY,
		"region_filter_clip": ANY,
		"region_rect": ANY,
		"vframes": [Rule.RANGE, 1, MAX_SPRITE_FRAMES],
	},
	# Inline resources: describe_node sends every stored property of one, so each has a rule.
	"Resource": {"resource_local_to_scene": ANY, "resource_name": ANY},
	"Material": {
		"next_pass": [Rule.RESOURCE, [], []],  # none: a canvas item draws one pass
		"render_priority": [Rule.RANGE, -128, 127],
	},
	"CanvasItemMaterial": {
		"blend_mode": [Rule.ENUM, 5],
		"light_mode": [Rule.ENUM, 3],
		"particles_anim_h_frames": [Rule.RANGE, 1, MAX_SPRITE_FRAMES],
		"particles_anim_loop": ANY,
		"particles_anim_v_frames": [Rule.RANGE, 1, MAX_SPRITE_FRAMES],
		"particles_animation": ANY,
	},
	"Curve": {
		"_data": ANY,
		"bake_resolution": [Rule.RANGE, 1, 1000],
		"max_value": [Rule.RANGE, -1024.0, 1024.0],
		"min_value": [Rule.RANGE, -1024.0, 1024.0],
	},
	"Gradient": {"colors": ANY, "interpolation_mode": [Rule.ENUM, 3], "offsets": ANY},
	"ShaderMaterial": {
		"shader": [Rule.RESOURCE, [], ["gdshader", "res", "shader", "tres"]],
		"shader_param/": [Rule.PARAM],
	},
	"SpriteFrames": {"animations": [Rule.ANIMATIONS]},
	"StyleBox": {  # sizes a container gives its content; a Panel draws without them
		"content_margin_bottom": [Rule.RANGE, -1.0, MAX_EXTENT],
		"content_margin_left": [Rule.RANGE, -1.0, MAX_EXTENT],
		"content_margin_right": [Rule.RANGE, -1.0, MAX_EXTENT],
		"content_margin_top": [Rule.RANGE, -1.0, MAX_EXTENT],
	},
	"StyleBoxFlat": {
		"anti_aliasing": ANY,
		"anti_aliasing_size": [Rule.RANGE, 0.01, 10.0],
		"bg_color": ANY,
		"border_blend": ANY,
		"border_color": ANY,
		"border_width_bottom": [Rule.RANGE, 0, MAX_BORDER],
		"border_width_left": [Rule.RANGE, 0, MAX_BORDER],
		"border_width_right": [Rule.RANGE, 0, MAX_BORDER],
		"border_width_top": [Rule.RANGE, 0, MAX_BORDER],
		"corner_detail": [Rule.RANGE, 1, MAX_CORNER_DETAIL],
		"corner_radius_bottom_left": [Rule.RANGE, 0, MAX_CORNER_RADIUS],
		"corner_radius_bottom_right": [Rule.RANGE, 0, MAX_CORNER_RADIUS],
		"corner_radius_top_left": [Rule.RANGE, 0, MAX_CORNER_RADIUS],
		"corner_radius_top_right": [Rule.RANGE, 0, MAX_CORNER_RADIUS],
		"draw_center": ANY,
		"expand_margin_bottom": [Rule.RANGE, 0.0, MAX_EXPAND],
		"expand_margin_left": [Rule.RANGE, 0.0, MAX_EXPAND],
		"expand_margin_right": [Rule.RANGE, 0.0, MAX_EXPAND],
		"expand_margin_top": [Rule.RANGE, 0.0, MAX_EXPAND],
		"shadow_color": ANY,
		"shadow_offset": [Rule.RANGE, -MAX_EXTENT, MAX_EXTENT],
		"shadow_size": [Rule.RANGE, 0, MAX_SHADOW],
		"skew": [Rule.RANGE, -1.0, 1.0],
	},
}

# Not in a template: what snapshots carry, and what only says where the node is. A const
# Dictionary can still be changed in Godot 3: never change it, use skipped().
const SKIPPED := {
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


# The names a template never holds: SKIPPED and FxCodec.PROPS. A new dictionary per call.
static func skipped() -> Dictionary:
	var names := SKIPPED.duplicate()
	for prop in FxCodec.PROPS:
		names[prop[0]] = true
	return names


# A texture path a client loads as a type (BattleClient._define_type).
static func texture_path(path: String) -> bool:
	return SceneDescription.res_path(path) and path.get_extension() in TEXTURE_EXTENSIONS


# The game's own code-made nodes that clients get another way: a charging enemy's warning line is
# a pose group (sync/pose.gd).
static func _game_owned(node: Node) -> bool:
	if not node is Line2D or not node.get_parent() is Entity:
		return false
	for child in node.get_parent().get_children():
		if child.get("_warning_line") == node:
			return true
	return false


# The node a client builds from a template, by the same rules on both sides: [the description as
# check() leaves it, the node out of the tree], or why not. skipped: skipped(); warned: warn()'s.
# A Control is drawn only: it takes no mouse (a Panel or ColorRect stops it by default, over the
# arena) and no focus, whatever the host's node does.
static func build(description, skipped: Dictionary, warned: Dictionary):
	var size := var2bytes(description).size()
	if size > MAX_TEMPLATE_BYTES:
		return "%d B" % size
	var checked = check(description, skipped, warned)
	if checked is String:
		return checked
	var built = SceneDescription.new().rebuild_node(checked, CLASSES, RESOURCE_CLASSES)
	if built is String:
		return built
	if built is Control:
		built.mouse_filter = Control.MOUSE_FILTER_IGNORE
		built.focus_mode = Control.FOCUS_NONE
	return [checked, built]


# Host: the description a client takes (without what RULES drop, values in their ranges), or why
# a client would reject it: build(), the node freed.
static func host_check(description, skipped: Dictionary, warned: Dictionary):
	if description is String:
		return description
	var built = build(description, skipped, warned)
	if built is String:
		return built
	built[1].free()
	return built[0]


# A description [class, properties, resources] by RULES: a new one without the properties that
# have no rule or a value outside it, every value held to its range; or why a client takes none
# of it (its shape, a value snapshots carry, a float that is not finite).
static func check(description, skipped: Dictionary, warned: Dictionary):
	if not _shaped(description, [TYPE_STRING, TYPE_ARRAY, TYPE_ARRAY]):
		return "not a description"
	if not description[0] in CLASSES:
		return "a %s" % description[0]
	var resources: Array = description[2]
	if resources.size() > SceneDescription.MAX_RESOURCES:
		return "%d resources" % resources.size()
	for entry in resources:
		if not _shaped(entry, [TYPE_STRING, TYPE_STRING, TYPE_ARRAY]):
			return "a malformed resource"
		if not entry[0] in RESOURCE_CLASSES:
			return "an inline %s" % entry[0]
	var checked := [description[0], null, []]
	for entry in resources:
		var properties = _checked(entry[0], entry[2], resources, {}, warned)
		if properties is String:
			return properties
		checked[2].append([entry[0], entry[1], properties])
	var properties = _checked(description[0], description[1], resources, skipped, warned)
	if properties is String:
		return properties
	if description[0] == "CPUParticles2D":
		_hold_preprocess(properties, warned)
	checked[1] = properties
	return checked


static func _checked(klass: String, properties: Array, resources: Array, skipped, warned):
	if properties.size() % 2 != 0:
		return "malformed properties"
	var kept := []
	var seen := {}
	for j in range(0, properties.size(), 2):
		var name = properties[j]
		if typeof(name) != TYPE_STRING:
			return "the property %s" % [name]
		if seen.has(name):  # rebuild_node sets the last, the rules would read the first
			return "the property %s twice" % name
		seen[name] = true
		if skipped.has(name):
			return "the value %s" % name
		var rule := rule_of(klass, name)
		var value = properties[j + 1]
		var held := _held(rule, value, resources) if not rule.empty() else []
		if held.empty():
			var why: String = "it has no rule" if rule.empty() else "its value is outside it"
			var text := "Dropped %s.%s from an FX template: %s" % [klass, name, why]
			_note(warned, "drop %s.%s" % [klass, name], text)
		elif not finite(held[0]):
			return "a value of %s.%s that is not finite" % [klass, name]
		else:
			if var2bytes(held[0]) != var2bytes(value):
				_held_note(warned, klass, name)
			kept.append(name)
			kept.append(held[0])
	return kept


# A particle template's preprocess, held so that it cannot run again every frame (see
# MIN_PREPROCESS_SPEED). properties: checked, so its values are plain and finite.
static func _hold_preprocess(properties: Array, warned: Dictionary) -> void:
	var at := -1
	for j in range(0, properties.size(), 2):  # names only: a value may be the string too
		if properties[j] == "preprocess":
			at = j
	if at < 0:
		return
	var speed := float(_value_of(properties, "speed_scale", 1.0))
	var lifetime := float(_value_of(properties, "lifetime", 1.0))
	var fixed_fps := int(_value_of(properties, "fixed_fps", 0))
	var preprocess := float(properties[at + 1])
	var held: float = preprocess_held(preprocess, speed, lifetime, fixed_fps)
	if held != preprocess:
		properties[at + 1] = held
		_held_note(warned, "CPUParticles2D", "preprocess")


# The longest preprocess a particle node may have: none while it would run again (time stays 0 or
# wraps to 0), else at most lifetime / speed_scale.
static func preprocess_held(preprocess: float, speed: float, lifetime: float, fixed_fps: int):
	if preprocess <= 0.0 or speed < MIN_PREPROCESS_SPEED:
		return 0.0
	var step: float = speed / fixed_fps if fixed_fps > 0 else speed * MAX_FRAME_DELTA
	if lifetime < 2.0 * step:
		return 0.0
	return min(preprocess, lifetime / speed)


# A particle node's preprocess for this amount: at most PREPROCESS_BUDGET particle steps
# (FxClient._set_value, when amount comes from a snapshot).
static func preprocess_for(preprocess: float, fixed_fps: int, amount: int) -> float:
	var steps: float = fixed_fps if fixed_fps > 0 else DEFAULT_STEPS
	return min(preprocess, PREPROCESS_BUDGET / (steps * max(amount, 1)))


static func _value_of(properties: Array, name: String, default):
	for j in range(0, properties.size(), 2):
		if properties[j] == name and typeof(properties[j + 1]) in [TYPE_INT, TYPE_REAL]:
			return properties[j + 1]
	return default


static func _held_note(warned: Dictionary, klass: String, name: String) -> void:
	var text := "Held %s.%s in an FX template to what a client takes" % [klass, name]
	_note(warned, "hold %s.%s" % [klass, name], text)


# A rule's warning: once per key, at most MAX_WARNINGS of them, apart from the other warnings.
static func _note(warned: Dictionary, key: String, text: String) -> void:
	if not warned.has(RULE_WARNINGS):
		warned[RULE_WARNINGS] = {}
	warn(warned[RULE_WARNINGS], key, text)


# The rule of a property of the class or of a class it extends; empty: none.
static func rule_of(klass: String, name: String) -> Array:
	var slash := name.find("/")
	var key: String = name if slash < 0 else name.left(slash + 1)
	while klass != "":
		var rules: Dictionary = RULES.get(klass, {})
		if rules.has(key):
			return rules[key]
		klass = ClassDB.get_parent_class(klass)
	return []


# [the encoded value as the rule holds it], or empty: outside the rule.
static func _held(rule: Array, value, resources: Array) -> Array:
	match rule[0]:
		Rule.ANY:
			return [value] if _plain(value, 0) else []
		Rule.RANGE:
			return _in_range(value, rule[1], rule[2])
		Rule.ENUM:
			var fits: bool = typeof(value) == TYPE_INT and value >= 0 and value < rule[1]
			return [value] if fits else []
		Rule.RESOURCE:
			var fits: bool = value == null or _path(value, rule[2])
			return [value] if fits or _inline(value, rule[1], resources) else []
		Rule.PARAM:
			return [value] if _plain(value, 0) or _path(value, TEXTURE_EXTENSIONS) else []
		Rule.ANIMATIONS:
			return _animations(value)
		Rule.POINTS:
			var pooled: bool = typeof(value) in POOLED
			return [value] if pooled and value.size() <= rule[1] else []
	return []


# A NaN stays as it is, for check() to refuse.
static func _in_range(value, low, high) -> Array:
	match typeof(value):
		TYPE_INT:
			return [int(clamp(value, low, high))]
		TYPE_REAL:
			return [clamp(value, low, high) if finite(value) else value]
		TYPE_VECTOR2:
			if not finite(value):
				return [value]
			return [Vector2(clamp(value.x, low, high), clamp(value.y, low, high))]
	return []


# SpriteFrames' animations as describe encodes them, [ARRAY, [[DICTIONARY, [key, value, ...]]]]:
# name, loop, speed (held to MAX_FRAMES_PER_SECOND) and frames (textures by path or none).
static func _animations(value) -> Array:
	if not _tagged(value, SceneDescription.Tag.ARRAY):
		return []
	var animations := []
	for animation in value[1]:
		if not _tagged(animation, SceneDescription.Tag.DICTIONARY) or animation[1].size() % 2:
			return []
		var pairs: Array = animation[1].duplicate()
		for j in range(0, pairs.size(), 2):
			var key = pairs[j]
			var item = pairs[j + 1]
			if typeof(key) != TYPE_STRING:
				return []
			match key:
				"name":
					if typeof(item) != TYPE_STRING:
						return []
				"loop":
					if typeof(item) != TYPE_BOOL:
						return []
				"speed":  # not finite: kept, for check() to refuse
					if not typeof(item) in [TYPE_INT, TYPE_REAL]:
						return []
					if finite(item):
						pairs[j + 1] = clamp(float(item), 0.0, MAX_FRAMES_PER_SECOND)
				"frames":
					if not _tagged(item, SceneDescription.Tag.ARRAY):
						return []
					for frame in item[1]:
						if frame != null and not _path(frame, TEXTURE_EXTENSIONS):
							return []
				_:
					return []
		animations.append([SceneDescription.Tag.DICTIONARY, pairs])
	return [[SceneDescription.Tag.ARRAY, animations]]


# An encoded value without a resource in it: plain values, tagged arrays and dictionaries.
static func _plain(value, depth: int) -> bool:
	match typeof(value):
		TYPE_OBJECT, TYPE_DICTIONARY, TYPE_RID:
			return false
		TYPE_ARRAY:
			var array: bool = _tagged(value, SceneDescription.Tag.ARRAY)
			if depth > MAX_ENCODED_DEPTH:
				return false
			if not array and not _tagged(value, SceneDescription.Tag.DICTIONARY):
				return false
			if not array and value[1].size() % 2:
				return false
			for item in value[1]:
				if not _plain(item, depth + 1):
					return false
	return true


static func _path(value, extensions: Array) -> bool:
	if not _tagged(value, SceneDescription.Tag.PATH) or typeof(value[1]) != TYPE_STRING:
		return false
	var extension: String = value[1].split("::")[0].get_extension()
	return extension in extensions and extension in SceneDescription.PATH_EXTENSIONS


static func _inline(value, classes: Array, resources: Array) -> bool:
	if not _tagged(value, SceneDescription.Tag.INLINE) or typeof(value[1]) != TYPE_INT:
		return false
	var i: int = value[1]
	return i >= 0 and i < resources.size() and resources[i][0] in classes


# [tag, payload] with this tag; ARRAY and DICTIONARY with an array payload.
static func _tagged(value, tag: int) -> bool:
	if typeof(value) != TYPE_ARRAY or value.size() != 2 or typeof(value[0]) != TYPE_INT:
		return false
	if value[0] != tag:
		return false
	var nested: bool = tag == SceneDescription.Tag.ARRAY or tag == SceneDescription.Tag.DICTIONARY
	return typeof(value[1]) == TYPE_ARRAY or not nested


# No NaN and no inf anywhere in the value (also inside arrays and pooled arrays), and not nested
# deeper than an encoded value may be.
static func finite(value, depth := 0) -> bool:
	match typeof(value):
		TYPE_REAL:
			return not is_nan(value) and not is_inf(value)
		TYPE_VECTOR2:
			return finite(value.x) and finite(value.y)
		TYPE_RECT2, TYPE_AABB:
			return finite(value.position) and finite(value.size)
		TYPE_VECTOR3:
			return finite(value.x) and finite(value.y) and finite(value.z)
		TYPE_TRANSFORM2D, TYPE_BASIS:
			var last = value.origin if typeof(value) == TYPE_TRANSFORM2D else value.z
			return finite(value.x) and finite(value.y) and finite(last)
		TYPE_PLANE:
			return finite(value.normal) and finite(value.d)
		TYPE_QUAT:
			return finite(Vector3(value.x, value.y, value.z)) and finite(value.w)
		TYPE_TRANSFORM:
			return finite(value.basis) and finite(value.origin)
		TYPE_COLOR:
			return finite(Vector3(value.r, value.g, value.b)) and finite(value.a)
		TYPE_ARRAY, TYPE_REAL_ARRAY, TYPE_VECTOR2_ARRAY, TYPE_VECTOR3_ARRAY, TYPE_COLOR_ARRAY:
			if depth > MAX_ENCODED_DEPTH:
				return false
			for item in value:
				if not finite(item, depth + 1):
					return false
		TYPE_DICTIONARY:
			if depth > MAX_ENCODED_DEPTH:
				return false
			for key in value:
				if not finite(key, depth + 1) or not finite(value[key], depth + 1):
					return false
	return true


static func _shaped(entry, types: Array) -> bool:
	if typeof(entry) != TYPE_ARRAY or entry.size() != types.size():
		return false
	for i in types.size():
		if typeof(entry[i]) != types[i]:
			return false
	return true


# Once per key and holder (warned), at most MAX_WARNINGS keys.
static func warn(warned: Dictionary, key: String, text: String) -> void:
	if warned.has(key) or warned.size() >= MAX_WARNINGS:
		return
	warned[key] = true
	ModLoaderLog.warning(text, LOG_NAME)
