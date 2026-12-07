extends "res://ui/menus/shop/coop_shop_player_container.gd"
# Player 1's panel of the co-op shop: the run's rules above the game's Endless switch from the
# wave-20 shop on, and Endless++ in the wave-20 shop. Each player's FocusEmulator has only its
# own panel as a focus base, so nobody else reaches them. A brotato:together client shows the
# host's panel with the button disabled and the line from the run state.

const CoopRulesButton := preload(
	"res://mods-unpacked/einfluffles-BrotatoEndless/ui/rules_button.gd"
)
const CoopRulesLine := preload("res://mods-unpacked/einfluffles-BrotatoEndless/ui/rules_line.gd")
const CoopUiSettings := preload(
	"res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd"
)

var endless_rules_line: Label = null
var endless_rules_button: Button = null


func _ready() -> void:
	endless_rules_line = CoopRulesLine.new()
	endless_rules_button = CoopRulesButton.new()
	for side in [MARGIN_LEFT, MARGIN_RIGHT]:
		endless_rules_button.set_focus_neighbour(side, NodePath("."))
	for control in [endless_rules_line, endless_rules_button]:
		carousel.add_child(control)
		carousel.move_child(control, _endless_button.get_index())
	_update_endless_rules()


func update_endless_button() -> void:
	.update_endless_button()
	_update_endless_rules()


func _update_endless_rules() -> void:
	if endless_rules_button == null:
		return
	var first := player_index == 0
	endless_rules_line.visible = first and RunData.get_next_wave() >= RunData.nb_of_waves
	endless_rules_button.visible = first and CoopUiSettings.is_wave_20_shop()
