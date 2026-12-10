extends "res://ui/menus/run/character_selection_inventory.gd"
# The badge of the highest tier each character beat in the zone, next to the game's colour of the
# highest danger level. For a random zone (-1) the lowest over the zones, as the game's colour.
# Also after the game builds the grid again without colouring it (CharacterSelection._ready's
# init_coop_service, a player joining, brotato:together's copy on a client).

const BeyondProgress := preload(
	"res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/progress.gd"
)
const BeyondBadge := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/badge.gd")

var _beyond_badges_queued := false


func _ready() -> void:
	connect("elements_changed", self, "_beyond_queue_badges")


func update_elements_color(current_zone_id: int) -> void:
	.update_elements_color(current_zone_id)
	beyond_show_badges(current_zone_id)


func beyond_show_badges(zone_id: int) -> void:
	var progress = BeyondProgress.shared()
	for element in get_children():
		var tier := 0
		if progress != null and element.item != null and not element.is_special:
			if zone_id == -1:
				tier = progress.max_beaten_every_zone(element.item.my_id)
			else:
				tier = progress.max_beaten(element.item.my_id, zone_id)
		BeyondBadge.show_tier(element, tier)


func _beyond_queue_badges() -> void:
	if not _beyond_badges_queued:
		_beyond_badges_queued = true
		call_deferred("_beyond_show_queued_badges")


func _beyond_show_queued_badges() -> void:
	_beyond_badges_queued = false
	beyond_show_badges(-1 if ProgressData.settings.zone_is_random else RunData.current_zone)
