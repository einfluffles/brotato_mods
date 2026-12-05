extends Reference
# Meca upgrades on for a test and off again (MecaChoice.is_active): the DLC's update data and,
# since game 1.2.0.5, the evolution DLC stat the game asks for (ProgressData.is_evolution_active).
# Headless the game owns no DLC. turn_off undoes one turn_on, also when one of them was on before.

const MecaChoice := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/meca_choice.gd")
const STAT := "evolution"  # ProgressData.DLC_STAT_ITEM_SETS's for primal_dread


static func has_stats() -> bool:
	return ProgressData.get("active_dlc_stats") != null


static func turn_on() -> void:
	ProgressData.active_update_data.push_back(MecaChoice.MECA_DLC)
	if has_stats():
		ProgressData.get("active_dlc_stats").push_back(STAT)


static func turn_off() -> void:
	ProgressData.active_update_data.erase(MecaChoice.MECA_DLC)
	if has_stats():
		ProgressData.get("active_dlc_stats").erase(STAT)
