extends "res://ui/menus/ingame/ingame_main_menu.gd"
# The pause menu of an endless run: the run's rules below the buttons.

const PauseRulesLine := preload("res://mods-unpacked/einfluffles-BrotatoEndless/ui/rules_line.gd")

var endless_rules_line: Label = null


func init(p_player_index := 0) -> void:
	.init(p_player_index)
	if endless_rules_line == null:
		endless_rules_line = PauseRulesLine.new()
		var buttons: Node = _resume_button.get_parent()
		var column: Node = buttons.get_parent()
		column.add_child(endless_rules_line)
		column.move_child(endless_rules_line, buttons.get_index() + 1)
	endless_rules_line.visible = RunData.is_endless_run
