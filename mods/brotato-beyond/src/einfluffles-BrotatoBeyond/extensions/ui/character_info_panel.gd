extends "res://ui/menus/run/character_info_panel.gd"
# "Max difficulty beaten" names the highest tier the character beat in the zone. After Nightmare,
# whose scaling differs, the tier follows it.

const BeyondTiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")
const BeyondProgress := preload(
	"res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/progress.gd"
)
const BEYOND_SEPARATOR := " / "


func set_element(character_id: int) -> void:
	.set_element(character_id)
	if character_id == -1 or not Keys.hash_to_string.has(character_id):
		return
	var progress = BeyondProgress.shared()
	if progress == null:
		return
	var tier: int = progress.max_beaten(Keys.hash_to_string[character_id], RunData.current_zone)
	if tier == 0:
		return
	var info = ProgressData.get_character_difficulty_info(character_id, RunData.current_zone)
	if info.max_difficulty_beaten.difficulty_value > BeyondTiers.BASE_DIFFICULTY:
		_max_diff_value.text += BEYOND_SEPARATOR + BeyondTiers.name_text(tier)
	else:
		_max_diff_value.text = BeyondTiers.name_text(tier)
