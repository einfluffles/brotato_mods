extends "res://ui/menus/ingame/coop_upgrades_ui_player_container.gd"
# The panel's key hints for this player (sync/input_types.gd).

const UpgradesGear := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/upgrades_gear.gd"
)
const INPUT_TYPES := "/root/ModLoader/einfluffles-BrotatoTogether/InputTypes"


func _ready() -> void:
	var input_types = get_node_or_null(INPUT_TYPES)
	if input_types != null:
		input_types.adopt(self)


# The gear rows' focus neighbours can name each other's elements, which this frees (the game's
# crate weapons list, a client's rebuild, brotato:trade's crate trade). The game rebuilds the
# weapons row first, then the items row's sort sets its elements' neighbours at once from the
# row's own, which can name a weapon element freed by then (unlink_gear).
func update_inventory() -> void:
	UpgradesGear.unlink_gear(self)
	.update_inventory()
	UpgradesGear.relink_gear(self)
