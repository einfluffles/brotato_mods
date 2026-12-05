extends Reference
# Run from gear_rebuild_tests.gd (g: its helpers), on the level-up panels' gear page.

const UpgradesGear := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/upgrades_gear.gd"
)


# A weapon upgraded under the cursor (a combine on the host, as in the shop): its element shows
# the new tier's background, also once the cursor leaves it.
func run(g, panels: Node, main: Node, msg: Dictionary, own: Node):
	var t: Node = g._t
	var emulator = own.focus_emulator
	var gear = own.player_gear_container
	var cursor_id: String = g._under(emulator)  # an item's
	var weapons: Array = RunData.get_player_weapons_ref(0)
	var saved := weapons.duplicate()
	weapons.clear()
	for id in ["weapon_knife_1", "weapon_smg_1"]:
		weapons.append(t._find_by_id(ItemService.weapons, id).duplicate())
	panels.apply(main, g._with_run(msg))
	yield(g._frames(2), "completed")
	var row = gear.weapons_container._elements
	var knife = g._element_of(row, "weapon_knife_1")
	emulator.focused_control = knife
	t._check(
		knife != null and knife.has_meta(UpgradesGear.FOCUS_SAVED),
		"gear: (control) the cursor's focus style is on the knife's element"
	)
	weapons = RunData.get_player_weapons_ref(0)
	for i in weapons.size():
		if weapons[i].my_id == "weapon_knife_1":
			weapons[i] = t._find_by_id(ItemService.weapons, "weapon_knife_2").duplicate()
	panels.apply(main, g._with_run(msg))
	yield(g._frames(2), "completed")
	emulator.focused_control = g._element_of(row, "weapon_smg_1")
	var upgraded = g._element_of(row, "weapon_knife_2")
	var shown = upgraded.get_stylebox("normal").bg_color if upgraded != null else null
	if upgraded != null:
		upgraded.update_background_color()  # what the element shows of its item
	t._check(
		upgraded != null and shown == upgraded.get_stylebox("normal").bg_color,
		"gear: a weapon upgraded under the cursor shows its new tier once the cursor leaves"
	)
	g._check_neighbours(own, "own panel after an upgrade under the cursor")
	weapons = RunData.get_player_weapons_ref(0)
	weapons.clear()
	weapons.append_array(saved)
	panels.apply(main, g._with_run(msg))
	yield(g._frames(2), "completed")
	emulator.focused_control = g._element_of(gear.items_container._elements, cursor_id)
	g._check_cursor(emulator, gear.items_container._elements, cursor_id, -1, "own cursor put back")
