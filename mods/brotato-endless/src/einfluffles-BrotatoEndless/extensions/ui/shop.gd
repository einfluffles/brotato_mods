extends "res://ui/menus/shop/shop.gd"
# The solo shop: the stats column has no room left, so Endless++ sits in the title row (wave-20
# shop) and the line under the title (from the wave-20 shop on), in the gap above the items.

const ShopRulesButton := preload(
	"res://mods-unpacked/einfluffles-BrotatoEndless/ui/rules_button.gd"
)
const ShopRulesLine := preload("res://mods-unpacked/einfluffles-BrotatoEndless/ui/rules_line.gd")
const ShopUiSettings := preload(
	"res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd"
)
const SHOP_RULES_BUTTON_WIDTH := 260

var endless_rules_line: Label = null
var endless_rules_button: Button = null


func _ready() -> void:
	endless_rules_button = ShopRulesButton.new()
	endless_rules_button.rect_min_size.x = SHOP_RULES_BUTTON_WIDTH
	endless_rules_button.size_flags_vertical = SIZE_SHRINK_CENTER
	_title.get_parent().add_child_below_node(_title, endless_rules_button)
	endless_rules_line = ShopRulesLine.new()
	endless_rules_line.autowrap = false
	endless_rules_line.align = Label.ALIGN_LEFT
	endless_rules_line.anchor_top = 1.0
	endless_rules_line.anchor_bottom = 1.0
	_title.add_child(endless_rules_line)
	_update_endless_button()


func _update_endless_button() -> void:
	._update_endless_button()
	if endless_rules_button == null:
		return
	endless_rules_line.visible = RunData.get_next_wave() >= RunData.nb_of_waves
	endless_rules_button.visible = ShopUiSettings.is_wave_20_shop()
	endless_rules_button.focus_neighbour_left = NodePath(".")
	endless_rules_button.focus_neighbour_top = NodePath(".")
