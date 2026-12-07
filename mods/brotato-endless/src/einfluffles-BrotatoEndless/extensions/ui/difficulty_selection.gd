extends "res://ui/menus/run/difficulty_selection/difficulty_selection.gd"
# Picking the difficulty starts a new run: this machine's rules go into it.

const EndlessSettings := preload(
	"res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd"
)


func _on_element_pressed(element, inventory_player_index: int) -> void:
	._on_element_pressed(element, inventory_player_index)
	if difficulty_selected:
		EndlessSettings.on_run_start()
