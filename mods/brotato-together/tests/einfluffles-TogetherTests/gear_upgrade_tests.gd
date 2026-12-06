extends Reference
# A weapon upgraded or combined under the own cursor, on a client's gear rows: run() on the
# level-up panels' gear page (from gear_rebuild_tests.gd, g: its helpers), host_shop() and shop()
# in the local shop suite (from shop_gear_tests.gd, s: local_shop_tests.gd).

const UpgradesGear := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/upgrades_gear.gd"
)
const KNIFE := "weapon_knife_1"
const KNIFE_UP := "weapon_knife_2"
const SMG := "weapon_smg_1"
# The own player's weapons in host_shop's states: two knives that combine, then the weapon gone;
# three knives, two of which combine.
const SHOP_STATES := {
	"own_knife": [KNIFE, KNIFE, SMG],
	"own_knife_up": [KNIFE_UP, SMG],
	"own_knife_gone": [SMG],
	"own_three": [KNIFE, KNIFE, KNIFE, SMG],
	"own_three_up": [KNIFE, SMG, KNIFE_UP],
}

# Watched elements (weakrefs) that left the tree with the cursor still on them. The game's sort
# takes every element out and adds it again, so only one not back (freed) counts: _left().
var _exits_on_cursor := []


# A weapon upgraded under the cursor: the cursor stays on it and its element shows the new tier's
# background, also once the cursor leaves it. Then the weapon goes under the cursor.
func run(g, panels: Node, main: Node, msg: Dictionary, own: Node):
	var t: Node = g._t
	var emulator = own.focus_emulator
	var gear = own.player_gear_container
	var cursor_id: String = g._under(emulator)  # an item's
	var weapons: Array = RunData.get_player_weapons_ref(0)
	var saved := weapons.duplicate()
	_set_weapons(t, [KNIFE, SMG])
	panels.apply(main, g._with_run(msg))
	yield(g._frames(2), "completed")
	var row = gear.weapons_container._elements
	if _focus(t, emulator, row, KNIFE, "gear"):
		_set_weapons(t, [KNIFE_UP, SMG])
		panels.apply(main, g._with_run(msg))
		yield(g._frames(2), "completed")
		_check_followed(t, emulator, row, "gear")
		_check_shown(t, emulator, row, "gear")
		g._check_neighbours(own, "own panel after an upgrade under the cursor")
	if _focus(t, emulator, row, KNIFE_UP, "gear"):
		var at: int = emulator.focused_control.get_index()
		_set_weapons(t, [SMG])
		panels.apply(main, g._with_run(msg))
		yield(g._frames(2), "completed")
		_check_gone(t, emulator, row, at, "gear")
	weapons = RunData.get_player_weapons_ref(0)
	weapons.clear()
	weapons.append_array(saved)
	panels.apply(main, g._with_run(msg))
	yield(g._frames(2), "completed")
	emulator.focused_control = g._element_of(gear.items_container._elements, cursor_id)
	g._check_cursor(emulator, gear.items_container._elements, cursor_id, -1, "own cursor put back")


# Host: the own player's (0) SHOP_STATES, for shop(). Its weapons are put back after.
static func host_shop(s) -> void:
	var weapons: Array = RunData.players_data[0].weapons
	var kept: Array = weapons.duplicate()
	for name in SHOP_STATES:
		weapons.clear()
		for id in SHOP_STATES[name]:
			RunData.add_weapon(s._t._find_by_id(ItemService.weapons, id), 0)
		s._capture(name)
	weapons.clear()
	weapons.append_array(kept)


# Client: the same in the own shop panel (ShopPanels._refresh_gear), the host's states bringing a
# combine of the knife under the cursor (as after the own Combine: the popup closed, the cursor
# back on the knife), then the weapon gone. Then three knives, two of which combine, with the
# cursor on the first copy. The caller puts back its weapons with the next state.
func shop(s, shop: Node):
	yield(s._frames(1), "completed")
	if not s._states.has("own_three_up"):
		return
	var t: Node = s._t
	var emulator = Utils.get_focus_emulator(0, shop)
	var row: Node = shop._get_gear_container(0).weapons_container._elements
	s._receive(s._states.own_knife)
	yield(s._frames(2), "completed")
	if _focus(t, emulator, row, KNIFE, "shop"):
		s._receive(s._states.own_knife_up)
		_check_followed(t, emulator, row, "shop")
		yield(s._frames(2), "completed")
		_check_shown(t, emulator, row, "shop")
	if _focus(t, emulator, row, KNIFE_UP, "shop"):
		var at: int = emulator.focused_control.get_index()
		s._receive(s._states.own_knife_gone)
		_check_gone(t, emulator, row, at, "shop")
		yield(s._frames(2), "completed")
	yield(_three_copies(s, emulator, row), "completed")


# Only the element that goes is followed: the surviving knife takes the first knife element
# (UpgradesGear.follows), so a cursor on it stays on that copy. The client cannot tell its own
# combine from another copy upgraded (the Anvil, a trade), so the cursor is left there.
func _three_copies(s, emulator, row: Node):
	var t: Node = s._t
	s._receive(s._states.own_three)
	yield(s._frames(2), "completed")
	if not _focus(t, emulator, row, KNIFE, "shop, three knives"):
		return
	var first = emulator.focused_control
	s._receive(s._states.own_three_up)
	var label := "shop, three knives: a cursor on the first copy stays on it"
	_check_on(t, emulator, row, KNIFE, label)
	t._check(emulator.focused_control == first, "%s (the same element)" % label)
	yield(s._frames(2), "completed")
	_check_shown(t, emulator, row, "shop, three knives")
	t._check(_shows_own_tier(first), "%s, and it shows its own tier once the cursor left" % label)


static func _set_weapons(t: Node, ids: Array) -> void:
	var weapons: Array = RunData.get_player_weapons_ref(0)
	weapons.clear()
	for id in ids:
		weapons.append(t._find_by_id(ItemService.weapons, id).duplicate())


# The cursor on the element of id, which is watched for leaving the tree. false without one.
func _focus(t: Node, emulator, row: Node, id: String, what: String) -> bool:
	var element = _element_of(row, id)
	if element != null:
		emulator.focused_control = element
	t._check(
		element != null and element.has_meta(UpgradesGear.FOCUS_SAVED),
		"%s: (control) the cursor's focus style is on the element of %s" % [what, id]
	)
	if element == null:
		return false
	_exits_on_cursor.clear()
	# A followed element is watched already.
	if not element.is_connected("tree_exiting", self, "_on_tree_exiting"):
		element.connect("tree_exiting", self, "_on_tree_exiting", [element, emulator])
	return true


func _on_tree_exiting(element: Node, emulator) -> void:
	if emulator.focused_control == element:
		_exits_on_cursor.append(weakref(element))


# Watched elements that left the tree with the cursor on them and are not back in it.
func _left() -> int:
	var count := 0
	for ref in _exits_on_cursor:
		var element = ref.get_ref()
		if element == null or element.is_queued_for_deletion() or not element.is_inside_tree():
			count += 1
	return count


# After the upgrade or combine: the cursor is on the upgraded weapon, as the game's combine
# focuses the new weapon (BaseShop._focus_new_weapon_element).
func _check_followed(t: Node, emulator, row: Node, what: String) -> void:
	var label := "%s: the cursor stays on the weapon upgraded or combined under it" % what
	_check_on(t, emulator, row, KNIFE_UP, label)


# The cursor on a live element of id in row, and no watched element left the tree with it.
func _check_on(t: Node, emulator, row: Node, id: String, label: String) -> void:
	var control = emulator.focused_control
	var live: bool = is_instance_valid(control) and not control.is_queued_for_deletion()
	t._check(
		live and control.is_inside_tree() and control.get_parent() == row and _left() == 0
		and control.item.my_id == id,
		"%s (%s)" % [label, control.item.my_id if live and control.get("item") != null else "none"]
	)


# The cursor on the upgraded weapon, then off it: its element shows its own tier's background,
# not the one the emulator saved when the cursor came.
func _check_shown(t: Node, emulator, row: Node, what: String) -> void:
	var upgraded = _element_of(row, KNIFE_UP)
	emulator.focused_control = upgraded
	emulator.focused_control = _element_of(row, SMG)
	t._check(
		_shows_own_tier(upgraded),
		"%s: a weapon upgraded under the cursor shows its new tier once the cursor leaves" % what
	)


# Whether element's background is the one its item gives it.
static func _shows_own_tier(element) -> bool:
	if not is_instance_valid(element):
		return false
	var shown: Color = element.get_stylebox("normal").bg_color
	element.update_background_color()  # what the element shows of its item
	return shown == element.get_stylebox("normal").bg_color


# After the weapon went: its element left the tree without the cursor (else the emulator clears
# its focus style on an element in no focus base: "Focus base not found for control"), and the
# cursor is on the live element at its place.
func _check_gone(t: Node, emulator, row: Node, at: int, what: String) -> void:
	t._check(
		_left() == 0,
		"%s: the cursor leaves a gone weapon's element before the tree does" % what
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


static func _element_of(row: Node, id: String):
	for element in row.get_children():
		if element.item != null and element.item.my_id == id:
			return element
	return null
