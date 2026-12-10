extends "res://ui/menus/run/character_selection_inventory.gd"
# The badge of the highest tier each character beat in the zone, next to the game's colour of the
# highest danger level. For a random zone (-1) the lowest over the zones, as the game's colour.

const BeyondProgress := preload(
	"res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/progress.gd"
)
const BeyondBadge := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/badge.gd")


func update_elements_color(current_zone_id: int) -> void:
	.update_elements_color(current_zone_id)
	var progress = BeyondProgress.shared()
	for element in get_children():
		var tier := 0
		if progress != null and element.item != null and not element.is_special:
			if current_zone_id == -1:
				tier = progress.max_beaten_every_zone(element.item.my_id)
			else:
				tier = progress.max_beaten(element.item.my_id, current_zone_id)
		BeyondBadge.show_tier(element, tier)
