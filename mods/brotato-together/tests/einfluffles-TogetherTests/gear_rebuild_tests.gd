extends Reference
# The gear page of the level-up panels while the host's run state changes under the client's own
# local panel. Past crash: the own FocusEmulator kept a freed InventoryElement. A release build
# dereferences it, a debug build reads it as null, so the checks look at the references themselves.

const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const VirtualDevices := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/virtual_devices.gd"
)
const FocusSync := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/focus_sync.gd")
const StateStream := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/state_stream.gd"
)
const MARGINS := [MARGIN_LEFT, MARGIN_TOP, MARGIN_RIGHT, MARGIN_BOTTOM]

var _t: Node = null
var _parts := {}  # key -> RunPipeline.entry of the last _with_run


func run(t: Node, panels: Node, main: Node, msg: Dictionary):
	_t = t
	_parts = {}
	var ui = main.get("_coop_upgrades_ui")
	var own = ui._get_player_container(0)
	var other = ui._get_player_container(1)
	var emulator = own.focus_emulator
	var mirrored = other.focus_emulator
	var helmet = t._find_by_id(ItemService.items, "item_helmet")
	var hedgehog = t._find_by_id(ItemService.items, "item_hedgehog")
	var coupon = t._find_by_id(ItemService.items, "item_coupon")
	t._check(own.carousel.index == 1, "gear: the own panel is on its gear page")

	# More items for both players, so the cursors have places to keep.
	RunData.add_item(helmet, 0)
	RunData.add_item(hedgehog, 0)
	RunData.add_item(helmet, 1)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")
	var items = own.player_gear_container.items_container._elements
	t._check(items.get_child_count() >= 3, "gear: own items shown (%d)" % items.get_child_count())
	var start = items.get_child(1)
	emulator.focused_control = start
	other.carousel.index = 1  # the other player looks at its gear too (mirrored)
	yield(_frames(1), "completed")
	var other_items = other.player_gear_container.items_container._elements
	var other_start = other_items.get_child(other_items.get_child_count() - 1)
	mirrored.focused_control = other_start
	t._check(
		emulator.focused_control == start and mirrored.focused_control == other_start,
		"gear: both cursors on an item element"
	)

	var start_id: String = start.item.my_id
	var start_index: int = start.get_index()
	var other_id: String = other_start.item.my_id
	RunData.add_item(coupon, 1)
	panels.apply(main, _with_run(msg))
	t._check(
		_element_of(other_items, "item_coupon") != null
		and not other_start.is_queued_for_deletion()
		and mirrored.focused_control == other_start,
		"gear: the other's pick adds its element, the others and the mirrored cursor stay"
	)
	t._check(
		not start.is_queued_for_deletion() and emulator.focused_control == start,
		"gear: the other's pick leaves the own gear and its cursor alone"
	)
	yield(_frames(2), "completed")  # the old elements are freed, the inventories relinked
	_check_cursor(emulator, items, start_id, start_index, "own cursor after the other's pick")
	_check_cursor(
		mirrored, other_items, other_id, -1, "mirrored cursor after the other's pick"
	)
	_check_neighbours(own, "own panel after the other's pick")
	_check_neighbours(other, "other panel after the other's pick")
	# The emulator's own input path (where a released build dereferenced the freed control).
	yield(_tap("ui_left"), "completed")
	t._check(
		is_instance_valid(emulator.focused_control)
		and not emulator.focused_control.is_queued_for_deletion(),
		"gear: the own cursor moves on from there"
	)
	emulator.focused_control = items.get_child(start_index)

	# The new item is shown first (newest first), so the cursor's item moved one place on.
	var own_before = emulator.focused_control
	var other_cursor = mirrored.focused_control
	RunData.add_item(coupon, 0)
	panels.apply(main, _with_run(msg))
	t._check(
		_element_of(items, "item_coupon") != null and emulator.focused_control == own_before,
		"gear: the own pick adds its element, the cursor's element stays"
	)
	t._check(
		(
			is_instance_valid(other_cursor)
			and not other_cursor.is_queued_for_deletion()
			and mirrored.focused_control == other_cursor
		),
		"gear: the own pick leaves the other's gear and its mirrored cursor alone"
	)
	yield(_frames(2), "completed")
	_check_cursor(emulator, items, start_id, start_index + 1, "own cursor after its own pick")
	_check_neighbours(own, "own panel after its own pick")
	_check_neighbours(other, "other panel after the own pick")

	# The element under the cursor goes with its item: the cursor takes the one at its place.
	var gone = _element_of(items, "item_coupon")
	emulator.focused_control = gone
	var gone_index: int = gone.get_index()
	RunData.remove_item(coupon, 0, true)
	panels.apply(main, _with_run(msg))
	t._check(gone.is_queued_for_deletion(), "gear: (control) the cursor's element is freed")
	yield(_frames(2), "completed")
	var landed = emulator.focused_control
	t._check(
		is_instance_valid(landed)
		and landed.get_parent() == items
		and landed.get_index() == min(gone_index, items.get_child_count() - 1),
		"gear: the cursor whose element went is on the element at its place"
	)
	_check_neighbours(own, "own panel after an element under the cursor went")
	RunData.add_item(coupon, 0)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")
	emulator.focused_control = _element_of(items, start_id)

	# Off the gear page: the game remembers the gear cursor for the way back
	# (_resume_inventory_control_focus); it must survive a rebuild too.
	yield(_tap("ltrigger"), "completed")
	t._check(own.carousel.index == 0, "gear: (control) the own panel paged back")
	RunData.remove_item(coupon, 0, true)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")
	var resume = own._resume_inventory_control_focus
	t._check(
		is_instance_valid(resume)
		and not resume.is_queued_for_deletion()
		and resume.item.my_id == start_id,
		"gear: the way back to the gear page names a live element of the same item"
	)
	_check_neighbours(own, "own panel rebuilt on another page")
	yield(_tap("rtrigger"), "completed")
	_check_cursor(emulator, items, start_id, start_index, "own cursor back on the gear page")
	yield(_first_weapon_goes(panels, main, msg, own), "completed")

	# Safety net (extensions/ui/focus_emulator.gd): an element freed under a cursor that was not moved
	# first. The elements freed here are ones no focus neighbour names.
	var other_weapons = other.player_gear_container.weapons_container._elements
	t._check(
		other_items.get_child_count() >= 3 and other_weapons.get_child_count() >= 2,
		"gear: (control) the other player has items and weapons to lose"
	)
	var drops: int = mirrored.freed_drops
	var victim = other_items.get_child(1)
	var successor = other_items.get_child(2)
	mirrored.focused_control = victim
	victim.free()
	mirrored.set_process(true)
	yield(_frames(1), "completed")
	t._check(
		mirrored.freed_drops == drops + 1 and mirrored.focused_control == successor,
		"gear: a freed cursor control is replaced by the element at its place"
	)
	t._check(not mirrored.is_processing(), "gear: the game's own _process still ran")
	victim = other_weapons.get_child(other_weapons.get_child_count() - 1)
	mirrored.focused_control = victim
	victim.free()
	mirrored.focused_control = other.carousel.arrow_left  # the setter: nothing touches the freed one
	t._check(
		mirrored.freed_drops == drops + 2 and mirrored.focused_control == other.carousel.arrow_left,
		"gear: setting a cursor over a freed control works"
	)
	mirrored.focused_control = null
	yield(_cursor_race(panels, main, msg, other), "completed")

	# Back to the run the tests that follow expect (one rebuild puts back the freed elements).
	RunData.remove_item(coupon, 1, true)
	RunData.remove_item(hedgehog, 0, true)
	RunData.remove_item(helmet, 0, true)
	RunData.remove_item(helmet, 1, true)
	panels.apply(main, _with_run(msg, 0))
	yield(_frames(2), "completed")
	_check_neighbours(own, "own panel after the cleanup")
	t._check(
		is_instance_valid(emulator.focused_control)
		and emulator.focused_control.get_parent() == items,
		"gear: the own cursor is still in the gear"
	)


# The other player's cursor (mirrored) and the run state that adds an item before its element
# (its element moves one place on), as in the shop (shop_gear_change). The host
# names the cursor on its rows, which have the item already: the client ends on the host's item
# whichever comes first, and a cursor on the new item waits for it.
func _cursor_race(panels: Node, main: Node, msg: Dictionary, other: Node):
	var focus_sync: Node = panels.focus_sync
	var mirrored = other.focus_emulator
	var items = other.player_gear_container.items_container._elements
	var owned := {}
	for item in RunData.get_player_items(1):
		owned[item.my_id] = true
	var added := []  # two more items of tier 3 and up, then the one that comes in, of tier 1
	for item in ItemService.items:
		if added.size() < 2 and item.tier >= 2 and not owned.has(item.my_id) and item.max_nb == -1:
			added.append(item)
	for item in ItemService.items:
		if added.size() < 3 and item.tier == 0 and not owned.has(item.my_id) and item.max_nb == -1:
			added.append(item)
	RunData.add_item(added[0], 1)
	RunData.add_item(added[1], 1)
	RunData.add_item(added[2], 1)  # the host's rows
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")
	var new_element = _element_of(items, added[2].my_id)
	var at: int = new_element.get_index()
	if at + 2 >= items.get_child_count():
		_t._check(false, "gear: (control) an item after the new one, and one after that")
		return
	var rest_id: String = items.get_child(at + 1).item.my_id
	var after := FocusSync.cursor_of(mirrored, items.get_child(at + 1), main)
	var on_new := FocusSync.cursor_of(mirrored, new_element, main)
	yield(_with_item(panels, main, msg, added[2], false), "completed")  # the client's rows
	var before := FocusSync.cursor_of(mirrored, _element_of(items, rest_id), main)
	print("  info: gear race: %s at %d, then %d" % [rest_id, at, at + 1])

	focus_sync.apply_state(StateStream.CURSORS, _body(main, before), 0)
	focus_sync.apply_state(StateStream.CURSORS, _body(main, after), 0)
	var early := _under(mirrored)
	yield(_with_item(panels, main, msg, added[2], true), "completed")
	_t._check(
		early == rest_id and _under(mirrored) == rest_id,
		(
			"gear: the other's cursor body before the run state that adds an item before it: on"
			+ " the host's item (%s, after the state %s; host %s)"
		)
		% [early, _under(mirrored), rest_id]
	)

	yield(_with_item(panels, main, msg, added[2], false), "completed")
	focus_sync.apply_state(StateStream.CURSORS, _body(main, before), 0)
	var waits: bool = not focus_sync.apply_state(StateStream.CURSORS, _body(main, on_new), 0)
	var meanwhile := _under(mirrored)
	yield(_with_item(panels, main, msg, added[2], true), "completed")
	_t._check(
		waits and meanwhile == rest_id and _under(mirrored) == added[2].my_id,
		(
			"gear: the other's cursor on an item not here yet waits, then lands with the run state"
			+ " (waits %s, meanwhile %s, then %s)"
		)
		% [waits, meanwhile, _under(mirrored)]
	)
	mirrored.focused_control = null
	for item in added:
		RunData.remove_item(item, 1, true)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")


func _with_item(panels: Node, main: Node, msg: Dictionary, item, has: bool):
	if has:
		RunData.add_item(item, 1)
	else:
		RunData.remove_item(item, 1, true)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")


static func _body(main: Node, cursor: Array) -> Dictionary:
	return {"scene": main.filename, "cursors": [cursor]}


static func _under(emulator) -> String:
	var control = emulator.focused_control
	if not is_instance_valid(control) or control.get("item") == null:
		return "none"
	return control.item.my_id


# msg with the run as it is now. A part whose JSON text did not change keeps its id: the objects
# the client deserialized can hash differently (an int read back as a float) with the same text.
func _with_run(msg: Dictionary, other_page := 1) -> Dictionary:
	var parts := RunParts.split(RunStateCodec.serialize())
	var run := {"ids": {}, "parts": {}}
	for key in parts:
		var text := JSON.print(parts[key])
		var part = _parts.get(key)
		if part == null or part.text != text:
			part = RunPipeline.entry(parts[key], hash(parts[key]), text)
			_parts[key] = part
		run.ids[key] = part.id
		run.parts[key] = {"size": part.size, "data": part.data}
	var changed := msg.duplicate()
	changed.run = bytes2var(var2bytes(run), false)
	changed.pages = [msg.pages[0], other_page]
	return changed


# A combine or recycle frees the first weapon element, which the items row names as its bottom
# neighbour with trigger glyphs: the items' sort inherits that neighbour while it rebuilds, and a
# path to a freed node logs "Node not found" and "p_node is null" (tools/check.sh fails on both).
func _first_weapon_goes(panels: Node, main: Node, msg: Dictionary, own: Node):
	var weapons: Array = RunData.get_player_weapons_ref(0)
	var saved := weapons.duplicate()
	weapons.clear()
	for id in ["weapon_knife_1", "weapon_smg_1"]:
		weapons.append(_t._find_by_id(ItemService.weapons, id).duplicate())
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")
	var gear = own.player_gear_container
	var first = gear.weapons_container.get_element(0)
	var row = gear.items_container._elements
	_t._check(
		own.carousel.are_trigger_buttons_active()
		and first != null
		and row.get_node_or_null(row.focus_neighbour_bottom) == first,
		"gear: (control) the items row leads down to the first weapon element"
	)
	weapons = RunData.get_player_weapons_ref(0)  # apply put new objects in a new array
	for weapon in weapons:
		if first != null and weapon.my_id == first.item.my_id:
			weapons.erase(weapon)
			break
	panels.apply(main, _with_run(msg))
	_t._check(
		first != null and first.is_queued_for_deletion(),
		"gear: (control) the first weapon element is freed"
	)
	yield(_frames(2), "completed")
	_check_neighbours(own, "own panel after its first weapon went")
	weapons = RunData.get_player_weapons_ref(0)
	weapons.clear()
	weapons.append_array(saved)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")


static func _element_of(inventory: Node, id: String):
	for element in inventory.get_children():
		if element.item != null and element.item.my_id == id:
			return element
	return null


# The cursor is on a live element of inventory: the one of item id (at index when >= 0).
func _check_cursor(emulator: Node, inventory: Node, id: String, index: int, label: String) -> void:
	var control = emulator.focused_control
	var live: bool = is_instance_valid(control) and not control.is_queued_for_deletion()
	var where := ""
	if live and control.get_parent() == inventory:
		where = "%s at %d" % [control.item.my_id, control.get_index()]
	_t._check(
		live
		and control.get_parent() == inventory
		and control.item.my_id == id
		and (index < 0 or control.get_index() == index),
		"gear: %s: %s at %d (%s)" % [label, id, index, where if live else "freed or none"]
	)


func _check_neighbours(container: Node, label: String) -> void:
	var gear = container.player_gear_container
	var nodes := []
	for inventory in [gear.weapons_container, gear.items_container]:
		nodes.append(inventory)
		nodes.append(inventory._elements)
		nodes.append_array(inventory._elements.get_children())
	var dead := []
	for node in nodes:
		for margin in MARGINS:
			var path: NodePath = node.get_focus_neighbour(margin)
			if not path.is_empty() and node.get_node_or_null(path) == null:
				dead.append("%s:%d" % [node.name, margin])
	_t._check(dead.empty(), "gear: %s: no neighbour names a freed node %s" % [label, dead])


func _frames(count: int):
	for _i in count:
		yield(_t.get_tree(), "idle_frame")


# Press and release on the own slot's virtual device, as RemoteButtons delivers it.
func _tap(action: String):
	for pressed in [true, false]:
		VirtualDevices.press_button(VirtualDevices.action(action, _t.DEVICE), _t.DEVICE, pressed)
		yield(_t.get_tree(), "idle_frame")
	yield(_t.get_tree(), "idle_frame")
