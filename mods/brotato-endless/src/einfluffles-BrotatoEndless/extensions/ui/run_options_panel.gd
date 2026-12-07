extends "res://ui/menus/run/run_options_panel.gd"
# Endless++ right below the game's Endless switch. Player 1 owns the run options: in co-op only
# FocusEmulator1 has this box as a focus base; on a brotato:together client it is disabled.

const OptionsRulesButton := preload(
	"res://mods-unpacked/einfluffles-BrotatoEndless/ui/rules_button.gd"
)

var endless_rules_button: Button = null


func _ready() -> void:
	endless_rules_button = OptionsRulesButton.new()
	var options: Node = _endless_button.get_parent()
	options.add_child(endless_rules_button)
	options.move_child(endless_rules_button, _endless_button.get_index() + 1)
