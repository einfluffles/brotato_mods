extends Reference
# What the FX mirror takes and accepts, shared by the host (sync/fx_host.gd) and clients
# (sync/fx_client.gd): the classes, the resource classes a template may hold, the limits, which
# textures a client loads as a type, the game's own nodes that clients get another way, and the
# values no template carries. Static only; preloads fx_codec.gd and scene_description.gd, nothing
# that preloads it back.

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
const MAX_LIVE := FxCodec.MAX_FX
const MAX_TEMPLATES := 256  # per battle
const MAX_TEMPLATE_BYTES := 4096
# Values from the network must not cost much memory or time: particles, their steps per second,
# a line's round joints.
const MAX_AMOUNT := 1024
const MAX_FIXED_FPS := 60
const MAX_ROUND_PRECISION := 32
const MAX_WARNINGS := 16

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


# Once per key and holder (warned), at most MAX_WARNINGS keys.
static func warn(warned: Dictionary, key: String, text: String) -> void:
	if warned.has(key) or warned.size() >= MAX_WARNINGS:
		return
	warned[key] = true
	ModLoaderLog.warning(text, LOG_NAME)
