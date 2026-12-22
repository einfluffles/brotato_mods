extends Reference
# The tier badge: a small numbered square in the bottom right corner of one of the game's
# inventory elements (a character in the character selection, a tier in the difficulty
# selection). It leaves the element's background (Danger 0-5) and frame (Nightmare) alone.

const Tiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")
const NODE_NAME := "BeyondBadge"
const FONT_PATH := "res://resources/fonts/actual/base/font_very_smallest_text.tres"
const START := 0.7  # of the element's size
const END := 0.96
const BORDER := 2
const RADIUS := 4


# Shows the tier on the element, or no badge for 0.
static func show_tier(element: Control, tier: int) -> void:
	var badge: Panel = element.get_node_or_null(NODE_NAME)
	if tier < 1 or tier > Tiers.COUNT:
		if badge != null:
			badge.hide()
		return
	if badge == null:
		badge = _make()
		element.add_child(badge)
	var style: StyleBoxFlat = badge.get_stylebox("panel")
	style.bg_color = Tiers.BADGE_COLORS[tier - 1]
	badge.get_child(0).text = str(tier)
	badge.show()


static func tier_shown(element: Control) -> int:
	var badge = element.get_node_or_null(NODE_NAME)
	return int(badge.get_child(0).text) if badge != null and badge.visible else 0


static func _make() -> Panel:
	var badge := Panel.new()
	badge.name = NODE_NAME
	badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge.anchor_left = START
	badge.anchor_top = START
	badge.anchor_right = END
	badge.anchor_bottom = END
	var style := StyleBoxFlat.new()
	style.border_color = Color.black
	style.set_border_width_all(BORDER)
	style.set_corner_radius_all(RADIUS)
	badge.add_stylebox_override("panel", style)
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.anchor_right = 1.0
	label.anchor_bottom = 1.0
	label.align = Label.ALIGN_CENTER
	label.valign = Label.VALIGN_CENTER
	label.add_font_override("font", load(FONT_PATH))
	badge.add_child(label)
	return badge
