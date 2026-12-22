extends "res://ui/menus/ingame/ingame_main_menu.gd"
# The pause menu names the tier where the game writes "Danger 5".

const BeyondTiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")


func init(p_player_index := 0) -> void:
	.init(p_player_index)
	_difficulty_label.text = BeyondTiers.renamed(
		_difficulty_label.text, BeyondTiers.current_tier()
	)
