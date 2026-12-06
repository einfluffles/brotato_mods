extends Reference
# The gear page and the crate weapons list of a puppet's level-up / crate panels, rebuilt when
# the host's run state changes (static helpers of sync/upgrades_sync.gd). The shop's gear rows
# use sync_gear too (sync/shop_panels.gd). During the wave a client builds the gear rows ahead
# (sync/gear_prebuild.gd), so the first level-up state of the wave finds them in place.

const BY_ADDITION := SortInventoryButton.SortingType.BYTIMEADDITIONTOINVENTORY
# SortInventoryButton's sorts by what an element shows (the level-up rows sort by tier).
const SORTS := {
	SortInventoryButton.SortingType.BYTIERS: "sort_by_tier",
	SortInventoryButton.SortingType.BYNAME: "sort_by_name",
}
const GAME_SORTER := "res://ui/menus/pages/sort_inventory_button.gd"
const PREBUILD :="res://mods-unpacked/einfluffles-BrotatoTogether/sync/gear_prebuild.gd"
const PREBUILD_NAME := "BrotatoTogetherGearPrebuild"
const FOCUS_SAVED := "original_stylebox_overrides"  # FocusEmulator._set_focus_style's meta


# p -> whether its gear ("g<p>" part) changed, for each player whose parts changed. store: the
# RunStore right after its state_for(ids); old: the ids the panels showed before ({}: none
# yet, so every player, gear too), compared as well: another section may have built a state since.
static func changed_players(store, old: Dictionary, ids: Dictionary) -> Dictionary:
	var changed := {}
	var rebuilt: Array = store.changed_players()
	for p in RunData.get_player_count():
		var gear_key: String = "g%d" % p
		var gear: bool = (
			old.empty()
			or store.gear_changed(p)
			or not _same_id(ids.get(gear_key), old.get(gear_key))
		)
		if gear or p in rebuilt or not _same_id(ids.get("p%d" % p), old.get("p%d" % p)):
			changed[p] = gear
	return changed


# Whether apply's refresh can have taken the popup p's cursor was in: the crate list's refresh
# closes it, a gear rebuild frees the gear element it was opened from.
static func popup_refreshed(ui: Node, p: int, in_popup: bool, gear: bool) -> bool:
	return in_popup and (gear or ui._weapons_inventory_enabled[p])


static func _same_id(a, b) -> bool:
	return typeof(a) == TYPE_ARRAY and typeof(b) == TYPE_ARRAY and a == b


# UpgradesUI._show_next_player_options refreshes the crate weapons list on the host; a puppet
# never runs it, and the run state brings new weapon objects. slot: where the cursor was in the
# list; returns whether it kept its place.
static func refresh_weapons(ui: Node, container: Node, p: int, slot: int, own: bool) -> bool:
	if not ui._weapons_inventory_enabled[p]:
		return false
	var elements = container.crate_weapons_container._elements
	var emulator = container.focus_emulator
	if is_child_of(emulator.focused_control, elements):
		emulator.focused_control = null  # its element is freed now; slot puts it back
	ui._refresh_weapons_inventory(p)
	var list = container.crate_weapons_container
	var count: int = list.get_element_count()
	if slot < 0 or count == 0:
		return false
	var element = list.get_element(int(min(slot, count - 1)))
	if element == null or not element.is_visible_in_tree():
		return false
	if own:
		Utils.focus_player_control(element, p, container.focus_emulator)
	else:
		container.focus_emulator.focused_control = element  # mirrored, like FocusSync
	return true


# The slot in p's crate weapons list its cursor is on, or its popup was opened from; -1 when
# the cursor is elsewhere.
static func weapon_slot(ui: Node, container: Node, p: int) -> int:
	if not ui._weapons_inventory_enabled[p]:
		return -1
	var elements = container.crate_weapons_container._elements
	var pressed = ui._popup_manager._elements_pressed[p]
	for control in [pressed, container.focus_emulator.focused_control]:
		if is_child_of(control, elements):
			return control.get_index()
	return -1


# The gear page after a run change (update_inventory), its elements kept where they show the same
# thing (sync_inventory). Nothing may keep a freed one (a FocusEmulator with a freed control
# crashes, a focus neighbour naming one logs "Node not found"), so sync_gear takes a cursor off
# one and the rows are relinked (relink_gear: this does not go through the panel's
# update_inventory).
# Returns where the cursor was ([] when not in the gear) for put_gear_cursor. items false: only
# the player's other parts changed (its weapons new objects of the same weapons, or kept).
static func rebuild_gear(ui: Node, container: Node, p: int, items := true) -> Array:
	var emulator = container.focus_emulator
	var cursor := _gear_place(container, emulator.focused_control)
	if cursor.empty():
		# In the popup opened from a gear element: the crate list's refresh closes it.
		cursor = _gear_place(container, ui._popup_manager._elements_pressed[p])
	var resume := _gear_place(container, container._resume_inventory_control_focus)
	var gear = container.player_gear_container
	sync_gear(gear, emulator, RunData.get_player_weapons(p), RunData.get_player_items(p), items)
	var resume_control = container._resume_inventory_control_focus
	if not resume.empty() and _gear_place(container, resume_control).empty():
		container._resume_inventory_control_focus = _gear_element(container, resume)
	relink_gear(container)
	return cursor


# A PlayerGearContainer's rows after a run change, in place where sync_inventory applies, else
# the game's set_data (set_weapons_data / set_items_data) with the cursor taken off the row first.
# The level-up panels (rebuild_gear) and the shop (ShopPanels._refresh_gear) share it. with_items
# false: the weapons only. A cursor on an element freed here is taken off it first (or follows
# its weapon's upgrade: sync_inventory); the caller puts it back from the place it noted and
# handles a popup opened from that element.
static func sync_gear(gear: Node, emulator, weapons: Array, items: Array, with_items: bool) -> void:
	if not sync_inventory(gear.weapons_container._elements, weapons, false, false, emulator):
		_release(emulator, gear.weapons_container._elements)
		gear.weapons_container.set_data("", Category.WEAPON, weapons)
	gear._on_weapons_changed()  # what set_weapons_data does after it
	# The items' sort inherits their row's neighbours: one may name a weapon element freed above.
	_drop_dead_rows(gear)
	var items_row = gear.items_container._elements
	if with_items and not sync_inventory(items_row, items, true, true, emulator):
		_release(emulator, items_row)
		gear.set_items_data(items)


# Takes the cursor off inventory before the game frees all of its elements.
static func _release(emulator, inventory: Node) -> void:
	if emulator != null and is_child_of(emulator.focused_control, inventory):
		emulator.focused_control = null


# Inventory.set_elements(elements, reverse, true, first) without instancing an element that
# shows the same as one already there (a run change brings new item objects, mostly of the same
# items): the elements are matched by what they show, pointed at the new objects, only the
# difference is instanced or freed, and the game's sorter orders them as after set_elements.
# false where it does not apply (an empty inventory, a locked item): the caller sets the data.
# emulator: the row's cursor. On an element whose item went it is taken off while the element is
# still in the tree, and goes with it when the element shows what follows that item (follows).
static func sync_inventory(
	inventory: Node, elements: Array, reverse: bool, first: bool, emulator = null
) -> bool:
	if inventory.get_child_count() == 0:
		return false
	for element in elements:
		if not element is Resource or element.is_locked:
			return false
	for node in inventory.get_children():
		if node.is_special or node.item == null:
			return false
	var entries := entries_of(inventory, elements)
	if _in_place(inventory, entries, reverse, first):
		for i in entries.size():  # only the objects are new
			var node = inventory.order_of_addition[i]
			node.item = entries[i][0]
			# As the full path does. No co-op row shows these marks (display_banned 0, no
			# recently mutated icon), so on the level-up and shop rows this changes nothing.
			_set_marks(node)
		inventory.queue_set_focus_neighbours()  # a row they inherit from can have changed
		return true
	var spare := {}  # what a node shows -> the nodes showing it, in child order
	for node in inventory.get_children():
		var key := shows(node.item)
		if not spare.has(key):
			spare[key] = []
		spare[key].append(node)
	var nodes := []
	for entry in entries:
		var same: Array = spare.get(shows(entry[0]), [])
		nodes.append(same.pop_front() if not same.empty() else null)
	var left := []  # free to show another item
	var gone := []
	for same in spare.values():
		for node in same:
			# A FocusEmulator puts back the background it saved when the cursor came: on another
			# item that is the old tier's colour (a weapon upgraded under the cursor).
			(gone if node.has_meta(FOCUS_SAVED) else left).append(node)
	var cursor = _cursor_in(emulator, gone)
	var follow := -1  # the entry the cursor's element shows next
	if cursor != null:
		# Off while in the tree: the emulator clears its focus style through the focus base the
		# element is in (it prints "Focus base not found" for one out of the tree). That also
		# puts back the old item's background before set_element paints the new one.
		emulator.focused_control = null
		# Still styled (another emulator's focus on it too): freed, so no old background comes
		# back through the new item.
		if not cursor.has_meta(FOCUS_SAVED):
			follow = _follow_entry(cursor.item, entries, nodes)
		if follow >= 0:
			gone.erase(cursor)
			nodes[follow] = cursor
	for i in entries.size():
		var item = entries[i][0]
		if i == follow:
			nodes[i].set_element(item)
		elif nodes[i] == null and not left.empty():
			nodes[i] = left.pop_back()
			nodes[i].set_element(item)
		elif nodes[i] == null:
			nodes[i] = inventory._spawn_element(item, inventory.display_banned)
		else:
			nodes[i].item = item
			_set_marks(nodes[i])
		_set_count(nodes[i], entries[i][1])
	for node in left + gone:
		inventory.remove_child(node)
		node.queue_free()
	inventory.order_of_addition = nodes.duplicate()
	var order := nodes.duplicate()
	if reverse:
		order.invert()
	for i in order.size():
		inventory.move_child(order[i], i)
	if first:  # set_elements' prioritize_gameplay_elements
		for node in inventory.get_children():
			if node.item is CharacterData or "item_builder_turret" in node.item.my_id:
				inventory.move_child(node, 0)
	inventory.emit_signal("elements_changed")
	inventory.queue_set_focus_neighbours()
	inventory.emit_signal("need_to_sort_inventory")
	if follow >= 0:
		# Like the game's BaseShop._focus_new_weapon_element after a combine: the cursor stays on
		# the weapon its element now shows, and the emulator saves the new styles.
		emulator.focused_control = cursor
	return true


# The emulator's cursor if it is on one of nodes, else null.
static func _cursor_in(emulator, nodes: Array):
	if emulator == null or not is_instance_valid(emulator.focused_control):
		return null
	return emulator.focused_control if emulator.focused_control in nodes else null


# The first entry without an element that follows old (follows), -1 if none.
static func _follow_entry(old, entries: Array, nodes: Array) -> int:
	for i in entries.size():
		if nodes[i] == null and follows(old, entries[i][0]):
			return i
	return -1


# Whether a cursor on an element of old goes on with new when old goes: the same item shown
# otherwise (cursed now), or the same weapon at another tier (an upgrade, a combine). Only the
# element that goes is followed: with three or more copies the surviving entries keep the first
# elements (child order), so a cursor on one of those stays on its copy. A weapon that leaves in
# the same state as another tier of it arrives (sold, another bought) is followed too: rare, and
# the cursor is then on that weapon's new element.
static func follows(old, new) -> bool:
	if old == null or new == null:
		return false
	if old.my_id == new.my_id:
		return true
	var weapon = old.get("weapon_id")
	var other = new.get("weapon_id")
	return weapon is String and other is String and weapon != "" and weapon == other


# [element, count] in the order set_elements adds them.
static func entries_of(inventory: Node, elements: Array) -> Array:
	if elements.size() >= 2 and elements[1].get_category() == Category.ITEM:
		return inventory.get_elements_with_count(elements)
	var entries := []
	for element in elements:
		entries.append([element, 1])
	return entries


# The fast path of sync_inventory: the rows already show entries as set_elements would, in the
# order its sort leaves them (the gear rows built during the wave, a run unchanged since).
static func _in_place(inventory: Node, entries: Array, reverse: bool, first: bool) -> bool:
	var added: Array = inventory.order_of_addition
	if added.size() != entries.size() or inventory.get_child_count() != entries.size():
		return false
	for i in entries.size():
		var node = added[i]
		var item = entries[i][0]
		if not is_child_of(node, inventory) or node.is_queued_for_deletion():
			return false
		if node.current_number != entries[i][1] or node.item.name != item.name:
			return false
		if not _shows_same(node.item, item):
			return false
	var order = sorted_order(inventory, added, reverse, first)
	return order != null and order == inventory.get_children()


# The child order set_elements(elements, reverse, true, first) ends with, for slots (anything
# with an item: elements, or stand-ins) in the order it adds them. Its sorter's sort_custom is
# run on the same order of the same tiers and names, so equal ones end where its own run puts
# them. null for a sorter this cannot follow (data that changes during a run): only the game's
# sort can tell.
static func sorted_order(inventory: Node, slots: Array, reverse: bool, first: bool):
	var order := slots.duplicate()
	if reverse:
		order.invert()
	if first:  # prioritize_gameplay_elements, before the sort
		for slot in order.duplicate():
			if slot.item is CharacterData or "item_builder_turret" in slot.item.my_id:
				order.erase(slot)
				order.push_front(slot)
	var sorters: Array = inventory.get_signal_connection_list("need_to_sort_inventory")
	if sorters.empty():
		return order
	var sorter = sorters[0].target
	if sorters.size() != 1 or not _game_sorter(sorter) or sorter.selected < 0:
		return null
	var kind: int = sorter.get_item_id(sorter.selected)
	if kind == BY_ADDITION:
		order = slots.duplicate()
	elif SORTS.has(kind):
		order.sort_custom(SortInventoryButton.SortInventory, SORTS[kind])
	else:
		return null
	if sorter.reverse_order:
		order.invert()
	order = sorter._pin_first_elements(order)
	if sorter.locked_elements_last:
		order = sorter._move_locked_elements_last(order)
	return order


# The game's own sorter: a script extension (a mod's, through the Mod Loader it takes over the
# path) can sort otherwise.
static func _game_sorter(sorter) -> bool:
	if not sorter is SortInventoryButton:
		return false
	var script = sorter.get_script()
	return (
		script.resource_path == GAME_SORTER
		and script.get_base_script() == null
		and sorter.has_method("_pin_first_elements")
		and sorter.has_method("_move_locked_elements_last")
	)


# What an InventoryElement shows of item (InventoryElement.set_element).
static func shows(item) -> String:
	var icon = item.get_icon()
	return "%s %s %s %s %s %s" % [
		item.my_id,
		item.get("tier"),
		item.get("is_cursed"),
		item.get("is_meca"),
		item.get("is_mutant"),
		icon.get_instance_id() if icon != null else 0,
	]


# shows(a) == shows(b) without building the strings (the fast path compares every entry).
static func _shows_same(a, b) -> bool:
	for field in ["my_id", "tier", "is_cursed", "is_meca", "is_mutant"]:
		if typeof(a.get(field)) != typeof(b.get(field)) or a.get(field) != b.get(field):
			return false
	return a.get_icon() == b.get_icon()


# What set_element shows from the player's run rather than from the item, on a kept element:
# banned, and recently mutated (the shop's items row shows that).
static func _set_marks(node: Node) -> void:
	node.update_banned_item()
	var mutated = node.get("_recently_mutated")
	if mutated != null:
		mutated.visible = node.display_recently_mutated and node._is_recently_mutated()


# As add_element_with_count leaves it.
static func _set_count(node: Node, count: int) -> void:
	node.current_number = count
	node._number_label.text = "x" + str(count)
	node._number_label.visible = count > 1


# Returns whether the cursor is back on the rebuilt gear.
static func put_gear_cursor(container: Node, place: Array) -> bool:
	if place.empty() or container.item_popup._focused:
		return false
	var current = container.focus_emulator.focused_control
	var at := _gear_place(container, current)
	var element = null
	# Still on its item, or on the weapon upgraded or combined under it (sync_inventory).
	if not at.empty() and (at[2] == place[2] or follows(place[3], current.item)):
		element = current
	if element == null:
		element = _gear_element(container, place)
	if element == null or not element.is_visible_in_tree():
		return false
	if container.focus_emulator.focused_control != element:
		container.focus_emulator.focused_control = element
	return true


static func _gear_inventories(container: Node) -> Array:
	var gear = container.player_gear_container
	return [gear.weapons_container._elements, gear.items_container._elements]


# [inventory (0 weapons, 1 items), element index, item id, item] of a gear element, else [].
static func _gear_place(container: Node, control) -> Array:
	var inventories := _gear_inventories(container)
	for i in inventories.size():
		if is_child_of(control, inventories[i]):
			var item = control.item
			return [i, control.get_index(), item.my_id if item != null else "", item]
	return []


# The same item (the one nearest its old index: items are shown newest first), else the element
# at the same index (the last one if there are fewer). null when that inventory is empty.
static func _gear_element(container: Node, place: Array):
	if place.empty():
		return null
	var inventory: Node = _gear_inventories(container)[place[0]]
	var best = null
	var best_distance := 0
	for element in inventory.get_children():
		if element.is_queued_for_deletion() or element.item == null:
			continue
		var distance := int(abs(element.get_index() - place[1]))
		if element.item.my_id == place[2] and (best == null or distance < best_distance):
			best = element
			best_distance = distance
	var count: int = inventory.get_child_count()
	if best == null and count > 0:
		best = inventory.get_child(int(min(place[1], count - 1)))
	return best


# After a gear rebuild. A focus neighbour naming a freed element logs "Node not found" and
# "p_node is null" when the rows set their elements' neighbours. On the gear page the game's own
# links are redone (_set_focus_neighbours, which the game runs on a page change only). On another
# page a path to a freed element is dropped.
static func relink_gear(container: Node) -> void:
	var gear = container.player_gear_container
	_drop_dead_rows(gear)
	if container.carousel.index == 1 and gear.items_container.get_element_count() > 0:
		container._set_focus_neighbours()


# Before the game's update_inventory, which frees every gear element: a row's neighbour naming
# one of them is dropped. On the gear page with trigger glyphs the items row leads down to the
# first weapon element, and the items' sort (set_items_data, after the weapons are new) inherits
# that path at once. relink_gear sets the links again afterwards.
static func unlink_gear(container: Node) -> void:
	var gear = container.player_gear_container
	var rows := [gear.weapons_container._elements, gear.items_container._elements]
	for inventory in [gear.weapons_container, gear.items_container]:
		for control in [inventory, inventory._elements]:
			for margin in [MARGIN_LEFT, MARGIN_TOP, MARGIN_RIGHT, MARGIN_BOTTOM]:
				var path: NodePath = control.get_focus_neighbour(margin)
				var node = null if path.is_empty() else control.get_node_or_null(path)
				if node != null and node.get_parent() in rows:
					control.set_focus_neighbour(margin, NodePath(""))


static func _drop_dead_rows(gear: Node) -> void:
	for inventory in [gear.weapons_container, gear.items_container]:
		_drop_dead_neighbours(inventory)
		_drop_dead_neighbours(inventory._elements)


static func _drop_dead_neighbours(control: Control) -> void:
	for margin in [MARGIN_LEFT, MARGIN_TOP, MARGIN_RIGHT, MARGIN_BOTTOM]:
		var path := control.get_focus_neighbour(margin)
		if not path.is_empty() and control.get_node_or_null(path) == null:
			control.set_focus_neighbour(margin, NodePath(""))


static func is_child_of(control, parent: Node) -> bool:
	return is_instance_valid(control) and control.get_parent() == parent


# A client's new battle scene: its level-up panels' gear rows are built during the wave
# (sync/gear_prebuild.gd, loaded here: it preloads this script). delay_msec: from now.
static func prebuild(ui, delay_msec := -1) -> Node:
	if ui == null or not RunData.is_coop_run or ui.has_node(PREBUILD_NAME):
		return null
	var node: Node = load(PREBUILD).new()
	node.name = PREBUILD_NAME
	node.ui = ui
	if delay_msec >= 0:
		node.delay_msec = delay_msec
	ui.add_child(node)
	return node


# Utils.set_process_input_where_defined(ui, true), from the nodes the prebuild collected during
# the wave when it has (a walk of the whole panels costs about 5 ms).
static func enable_input(ui: Node) -> void:
	var prebuild = ui.get_node_or_null(PREBUILD_NAME)
	if prebuild == null or not prebuild.enable_input():
		Utils.set_process_input_where_defined(ui, true)
