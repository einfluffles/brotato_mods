extends Reference
# A weapon upgraded under the own cursor, on a client's gear rows: run() on the level-up panels'
# gear page (from gear_rebuild_tests.gd, g: its helpers), host_shop() and shop() in the local shop
# suite (from shop_gear_tests.gd, s: local_shop_tests.gd).

const UpgradesGear := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/upgrades_gear.gd"
)
const KNIFE := "weapon_knife_1"
const KNIFE_UP := "weapon_knife_2"
const SMG := "weapon_smg_1"

var _exits_on_cursor := 0  # watched elements that left the tree with the cursor still on them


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
	for id in [KNIFE, SMG]:
		weapons.append(t._find_by_id(ItemService.weapons, id).duplicate())
	panels.apply(main, g._with_run(msg))
	yield(g._frames(2), "completed")
	var row = gear.weapons_container._elements
	var knife = _focus_knife(t, emulator, row, "gear")
	if knife != null:
		weapons = RunData.get_player_weapons_ref(0)
		for i in weapons.size():
			if weapons[i].my_id == KNIFE:
				weapons[i] = t._find_by_id(ItemService.weapons, KNIFE_UP).duplicate()
		var at: int = knife.get_index()
		panels.apply(main, g._with_run(msg))
		yield(g._frames(2), "completed")
		_check_cursor_left(t, emulator, row, at, "gear")
		emulator.focused_control = _element_of(row, SMG)
		_check_shown(t, row, "gear")
		g._check_neighbours(own, "own panel after an upgrade under the cursor")
	weapons = RunData.get_player_weapons_ref(0)
	weapons.clear()
	weapons.append_array(saved)
	panels.apply(main, g._with_run(msg))
	yield(g._frames(2), "completed")
	emulator.focused_control = g._element_of(gear.items_container._elements, cursor_id)
	g._check_cursor(emulator, gear.items_container._elements, cursor_id, -1, "own cursor put back")


# Host: the own player (0) with a knife and an SMG ("own_knife"), then with the knife upgraded
# ("own_knife_up"), for shop(). Its weapons are put back after.
static func host_shop(s) -> void:
	var weapons: Array = RunData.players_data[0].weapons
	var kept: Array = weapons.duplicate()
	for ids in [[KNIFE, SMG], [KNIFE_UP, SMG]]:
		weapons.clear()
		for id in ids:
			RunData.add_weapon(s._t._find_by_id(ItemService.weapons, id), 0)
		s._capture("own_knife" if ids[0] == KNIFE else "own_knife_up")
	weapons.clear()
	weapons.append_array(kept)


# Client: the same in the own shop panel (ShopPanels._refresh_gear), the host's state bringing the
# upgrade. The caller puts back its weapons with the next state.
func shop(s, shop: Node):
	yield(s._frames(1), "completed")
	if not s._states.has("own_knife_up"):
		return
	var t: Node = s._t
	var emulator = Utils.get_focus_emulator(0, shop)
	var row: Node = shop._get_gear_container(0).weapons_container._elements
	s._receive(s._states.own_knife)
	yield(s._frames(2), "completed")
	var knife = _focus_knife(t, emulator, row, "shop")
	if knife == null:
		return
	var at: int = knife.get_index()
	s._receive(s._states.own_knife_up)
	_check_cursor_left(t, emulator, row, at, "shop")
	yield(s._frames(2), "completed")
	emulator.focused_control = _element_of(row, SMG)
	_check_shown(t, row, "shop")


# The cursor on the knife's element, which is watched for leaving the tree. null without one.
func _focus_knife(t: Node, emulator, row: Node, what: String):
	var knife = _element_of(row, KNIFE)
	if knife != null:
		emulator.focused_control = knife
	t._check(
		knife != null and knife.has_meta(UpgradesGear.FOCUS_SAVED),
		"%s: (control) the cursor's focus style is on the knife's element" % what
	)
	if knife != null:
		_exits_on_cursor = 0
		knife.connect("tree_exiting", self, "_on_tree_exiting", [knife, emulator])
	return knife


func _on_tree_exiting(element: Node, emulator) -> void:
	if emulator.focused_control == element:
		_exits_on_cursor += 1


# After the upgrade: the knife's element left the tree without the cursor (else the emulator
# clears its focus style on an element in no focus base: "Focus base not found for control"),
# and the cursor is on the live element at its place.
func _check_cursor_left(t: Node, emulator, row: Node, at: int, what: String) -> void:
	t._check(
		_exits_on_cursor == 0,
		"%s: the cursor leaves the upgraded weapon's old element before the tree does" % what
	)
	var control = emulator.focused_control
	var live: bool = is_instance_valid(control) and not control.is_queued_for_deletion()
	var count := row.get_child_count()
	var place = row.get_child(int(min(at, count - 1))) if count > 0 else null
	t._check(
		live and control.is_inside_tree() and control == place,
		"%s: the cursor is on the element at its place (%d: %s)" % [
			what, at, control.item.my_id if live and control.get("item") != null else "none"
		]
	)


func _check_shown(t: Node, row: Node, what: String) -> void:
	var upgraded = _element_of(row, KNIFE_UP)
	var shown = upgraded.get_stylebox("normal").bg_color if upgraded != null else null
	if upgraded != null:
		upgraded.update_background_color()  # what the element shows of its item
	t._check(
		upgraded != null and shown == upgraded.get_stylebox("normal").bg_color,
		"%s: a weapon upgraded under the cursor shows its new tier once the cursor leaves" % what
	)


static func _element_of(row: Node, id: String):
	for element in row.get_children():
		if element.item != null and element.item.my_id == id:
			return element
	return null
