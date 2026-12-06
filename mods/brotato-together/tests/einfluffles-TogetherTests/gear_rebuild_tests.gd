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
const UpgradesGear := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/upgrades_gear.gd"
)
const ClientReport := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/client_report.gd"
)
const GearUpgradeTests := preload(
	"res://mods-unpacked/einfluffles-TogetherTests/gear_upgrade_tests.gd"
)
const MARGINS := [MARGIN_LEFT, MARGIN_TOP, MARGIN_RIGHT, MARGIN_BOTTOM]
const PREBUILD_ITEMS := 120  # distinct items more per player for the prebuild's checks
const PREBUILD_SAMPLES := 3  # of each way to the first level-up state; the fastest counts
const PREBUILD_FRAMES := 600  # at most, for a prebuild to finish
const CURSED_COPIES := 40  # per player, of one item
const SORT_BY_TIER := SortInventoryButton.SortingType.BYTIERS

var _t: Node = null
var _upgrade = GearUpgradeTests.new()  # kept alive across its yields
var _parts := {}  # key -> RunPipeline.entry of the last _with_run
var _sorts := 0  # items sorts seen by _on_items_sort
var _sort_dead := []  # margins of the items row naming a freed node when its sort ran


func run(t: Node, panels: Node, main: Node, msg: Dictionary):
	_t = t
	_parts = {}
	yield(_prebuild_checks(panels, main, msg), "completed")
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
	yield(_upgrade.run(self, panels, main, msg, own), "completed")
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


# msg with the run as it is now. A part whose bytes did not change keeps its id.
func _with_run(msg: Dictionary, other_page := 1) -> Dictionary:
	var parts := RunParts.split(RunStateCodec.serialize())
	var run := {"ids": {}, "parts": {}}
	for key in parts:
		var bytes := RunPipeline.encode(key, RunPipeline.shape(parts[key]))
		var part = _parts.get(key)
		if part == null or part.bytes != bytes:
			part = RunPipeline.entry(parts[key], hash(parts[key]), bytes)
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
	yield(_game_rebuild(own), "completed")
	weapons = RunData.get_player_weapons_ref(0)
	weapons.clear()
	weapons.append_array(saved)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")


# The same on the game's own way, as the host takes a combine or recycle from the gear page
# (UpgradesUI._after_weapons_changed: update_inventory). The weapons row is new before the items'
# sort sets their neighbours from the row's (a host log, end of wave 25).
func _game_rebuild(own: Node):
	var weapons: Array = RunData.get_player_weapons_ref(0)
	weapons.clear()
	for id in ["weapon_knife_1", "weapon_smg_1"]:
		weapons.append(_t._find_by_id(ItemService.weapons, id).duplicate())
	own.update_inventory()
	yield(_frames(2), "completed")
	var gear = own.player_gear_container
	var first = gear.weapons_container.get_element(0)
	var row = gear.items_container._elements
	# A path to a plain "InventoryElement" names the rebuilt row's first-added element too; one
	# named @InventoryElement@<n> (the sort can put any element first) names nothing after it.
	if first != null:
		first.name = "WeaponElementGone"
	own._set_focus_neighbours()  # as on a page change
	_t._check(
		first != null and row.get_node_or_null(row.focus_neighbour_bottom) == first,
		"gear: (control) after the game's rebuild the items row leads down to the first weapon"
	)
	weapons.erase(first.item if first != null else null)
	_sort_dead = []
	_sorts = 0
	row.connect("need_to_sort_inventory", self, "_on_items_sort", [row])
	own.update_inventory()
	row.disconnect("need_to_sort_inventory", self, "_on_items_sort")
	_t._check(
		first != null and first.is_queued_for_deletion() and weapons.size() == 1 and _sorts > 0,
		"gear: (control) the game's rebuild freed the first weapon element and sorted the items"
	)
	_t._check(
		_sort_dead.empty(),
		"gear: the items' sort in the game's rebuild inherits no freed neighbour %s" % [_sort_dead]
	)
	yield(_frames(2), "completed")
	_check_neighbours(own, "own panel after the game's rebuild")
	_t._check(
		row.get_node_or_null(row.focus_neighbour_bottom) == gear.weapons_container.get_element(0),
		"gear: after the game's rebuild the items row leads down to the new first weapon"
	)


# need_to_sort_inventory of the items row, after the game's sorter ran: the neighbours its
# elements inherited.
func _on_items_sort(row: Node) -> void:
	_sorts += 1
	for margin in MARGINS:
		var path: NodePath = row.get_focus_neighbour(margin)
		if not path.is_empty() and row.get_node_or_null(path) == null:
			_sort_dead.append(margin)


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


# The gear rows a client builds during the wave (sync/gear_prebuild.gd): the first level-up state
# shows on each player's panel exactly what the game's build from empty rows shows (elements,
# their items, counts, marks, order, neighbours), whether the gear stayed, changed after the
# prebuild or while it ran, or the panels came before it was done. Then what it saves.
func _prebuild_checks(panels: Node, main: Node, msg: Dictionary):
	var ui = main.get("_coop_upgrades_ui")
	var saved := _add_gear()
	# On the page _with_run sends: a page set by a state relinks nothing (Carousel's setter).
	ui._get_player_container(1).carousel.index = 1

	var prebuild = yield(_prebuilt(panels, ui), "completed")
	var built := _element_ids(ui)
	var present := _input_nodes(ui)  # what main._ready turned off, before the first state
	_t._check(
		_rows_in_place(ui) == [true, true, true, true],
		"gear prebuilt: sync_inventory keeps every row as it is (%s)" % [_rows_in_place(ui)]
	)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")
	_t._check(
		prebuild.done and prebuild.spawned == built.size() and _element_ids(ui) == built,
		(
			"gear prebuilt: the first state keeps all %d elements, makes and frees none (%d built)"
			% [built.size(), prebuild.spawned]
		)
	)
	_check_input_nodes(ui, prebuild, present)
	yield(_same_as_built(panels, main, msg, "gear unchanged"), "completed")

	# What the fast path must see: another tier of a weapon or a cursed item (same name, count
	# and place), and an element out of its sorted place.
	yield(_prebuilt(panels, ui), "completed")
	var before := _saved_gear()
	var swapped := _same_place_changes()
	_t._check(
		swapped and _rows_in_place(ui) == [true, false, false, true],
		(
			"gear prebuilt: (control) a weapon of the next tier and a cursed copy of an item"
			+ " leave their rows not in place (%s)"
		)
		% [_rows_in_place(ui)]
	)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")
	yield(_same_as_built(panels, main, msg, "same place, another tier or cursed"), "completed")
	_restore_gear(before)
	yield(_prebuilt(panels, ui), "completed")
	var row = ui._get_player_container(1).player_gear_container.items_container._elements
	row.move_child(row.get_child(1), 3)
	_t._check(
		_rows_in_place(ui) == [true, true, true, false],
		"gear prebuilt: (control) a row out of its sorted order is not in place (%s)"
		% [_rows_in_place(ui)]
	)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")
	yield(_same_as_built(panels, main, msg, "two elements swapped"), "completed")

	# Equal elements (the cursed copies) under other sorts: each must end where the game's own
	# (unstable) sort puts it.
	for sort in [[SortInventoryButton.SortingType.BYNAME, false], [SORT_BY_TIER, true]]:
		_set_sort(ui, sort[0], sort[1])
		yield(_prebuilt(panels, ui), "completed")
		_t._check(
			_rows_in_place(ui) == [true, true, true, true],
			"gear prebuilt, sort %s: every row in place (%s)" % [sort, _rows_in_place(ui)]
		)
		panels.apply(main, _with_run(msg))
		yield(_frames(2), "completed")
		yield(_same_as_built(panels, main, msg, "sort %s" % [sort]), "completed")
	_set_sort(ui, SORT_BY_TIER, false)

	yield(_prebuilt(panels, ui), "completed")
	before = _change_gear()
	_t._check(
		_rows_in_place(ui) == [true, false, false, false],
		"gear prebuilt: (control) not the rows of changed gear (%s)" % [_rows_in_place(ui)]
	)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")
	yield(_same_as_built(panels, main, msg, "gear changed after the prebuild"), "completed")
	_restore_gear(before)

	_fresh(panels, ui)
	prebuild = UpgradesGear.prebuild(ui, 0)
	yield(_until_collected(prebuild), "completed")
	prebuild.budget_usec = 0  # one element per frame
	var weapons: int = RunData.get_player_weapons(0).size()
	for _i in PREBUILD_FRAMES:
		if prebuild.spawned > weapons + 2:  # in player 0's items, before player 1's rows
			break
		yield(_frames(1), "completed")
	before = _change_gear()
	prebuild.budget_usec = prebuild.BUDGET_USEC
	yield(_until_done(prebuild), "completed")
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")
	yield(_same_as_built(panels, main, msg, "gear changed while the prebuild ran"), "completed")
	_restore_gear(before)

	_fresh(panels, ui)
	prebuild = UpgradesGear.prebuild(ui, 0)
	yield(_until_collected(prebuild), "completed")
	prebuild.budget_usec = 0
	yield(_frames(3), "completed")
	panels.apply(main, _with_run(msg))
	var spawned: int = prebuild.spawned
	yield(_frames(3), "completed")
	_t._check(
		prebuild.done and prebuild.spawned == spawned,
		"gear prebuilt: the panels shown stop the prebuild (%d elements built)" % spawned
	)
	var label := "panels shown before the prebuild was done"
	yield(_same_as_built(panels, main, msg, label), "completed")

	yield(_first_state_cost(panels, main, msg), "completed")
	_restore_gear(saved)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")


# The first level-up state of a wave from empty rows (as before the prebuild) and from prebuilt
# ones, the fastest of PREBUILD_SAMPLES each; the panels' part as the client report marks it.
func _first_state_cost(panels: Node, main: Node, msg: Dictionary):
	var ui = main.get("_coop_upgrades_ui")
	var empty := []
	var prebuilt := []
	var prebuild = null
	for _i in PREBUILD_SAMPLES:
		_fresh(panels, ui)
		empty.append(_timed_apply(panels, main, msg))
		yield(_frames(2), "completed")
		prebuild = yield(_prebuilt(panels, ui), "completed")
		prebuilt.append(_timed_apply(panels, main, msg))
		yield(_frames(2), "completed")
	var walk := []
	var collected := []
	for _i in PREBUILD_SAMPLES:
		var started: int = _t._cpu_usec()
		Utils.set_process_input_where_defined(ui, true)
		walk.append(_t._cpu_usec() - started)
		started = _t._cpu_usec()
		prebuild.enable_input()
		collected.append(_t._cpu_usec() - started)
	var before := _fastest(empty)
	var now := _fastest(prebuilt)
	print(
		(
			"  info: gear prebuilt, %d elements: the first level-up state's panels %d usec (CPU of"
			+ " the whole state %d), from empty rows %d (%d); the own panel's input walk %d usec,"
			+ " from the nodes collected %d; the prebuild took %d frames, its slowest %d usec"
		)
		% [
			prebuild.spawned,
			now[1],
			now[0],
			before[1],
			before[0],
			walk.min(),
			collected.min(),
			prebuild.frames,
			prebuild.worst_usec,
		]
	)
	var claim := (
		"gear prebuilt: the first state's panels take less than half (%d usec, from empty %d)"
		% [now[1], before[1]]
	)
	# tools/check.sh -p fills every allocation (MALLOC_PERTURB_): timings say little there.
	if OS.get_environment("MALLOC_PERTURB_") != "":
		print("  info: not measured with MALLOC_PERTURB_: %s" % claim)
	else:
		_t._check(now[1] * 2 < before[1], claim)


# [CPU usec of the state, usec of its panels part (ClientReport's mark)]
func _timed_apply(panels: Node, main: Node, msg: Dictionary) -> Array:
	var report = null
	if Engine.has_meta(ClientReport.META_NODE):
		report = Engine.get_meta(ClientReport.META_NODE)
	var was_active: bool = report != null and report.active
	if report != null:
		report.active = true
		report._marks = report._no_marks()
	var body := _with_run(msg)
	var started: int = _t._cpu_usec()
	panels.apply(main, body)
	var cpu: int = _t._cpu_usec() - started
	var marked := -1
	if report != null:
		marked = report._marks[ClientReport.Mark.PANELS]
		report._marks = report._no_marks()
		report.active = was_active
	return [cpu, marked]


static func _fastest(samples: Array) -> Array:
	var best: Array = samples[0]
	for sample in samples:
		if sample[1] < best[1]:
			best = sample
	return best


# The own panel's start turns on _input where the game's walk would: every node of the panels
# that defines it. present: those there before the first state, which main._ready turned off
# (all collected, whatever earlier suites left on); a node added later has it on already.
func _check_input_nodes(ui: Node, prebuild: Node, present: Array) -> void:
	var defined := _input_nodes(ui)
	var missed := 0
	for node in present:
		missed += 0 if node in prebuild.input_nodes else 1
	for node in prebuild.input_nodes:
		if is_instance_valid(node):  # the LocalPanel of the panels before
			node.set_process_input(false)  # as main._ready
	UpgradesGear.enable_input(ui)
	var off := 0
	for node in defined:
		off += 0 if node.is_processing_input() else 1
	_t._check(
		missed == 0 and off == 0 and not prebuild.input_nodes.empty(),
		(
			"gear prebuilt: the own panel's start turns on _input on all %d nodes that define it"
			+ " (%d collected, %d missed, %d left off)"
		)
		% [defined.size(), prebuild.input_nodes.size(), missed, off]
	)


static func _input_nodes(node: Node) -> Array:
	var found := [node] if node.has_method("_input") else []
	for child in node.get_children():
		found.append_array(_input_nodes(child))
	return found


# New panels on this scene, the way a wave starts them: empty rows, hidden, guarded again.
func _fresh(panels: Node, ui: Node) -> void:
	ui.hide()
	var old = ui.get_node_or_null(UpgradesGear.PREBUILD_NAME)
	if old != null:
		old.free()
	panels._guarded_ui = null  # the next state rebuilds every player's gear
	for p in RunData.get_player_count():
		var container = ui._get_player_container(p)
		container.focus_emulator.focused_control = null
		container._resume_inventory_control_focus = null
		var gear = container.player_gear_container
		for row in [gear.weapons_container, gear.items_container]:
			row._elements.clear_elements()
			row.set_label("LABEL")
		UpgradesGear.relink_gear(container)  # a new scene's rows name no element


func _prebuilt(panels: Node, ui: Node):
	_fresh(panels, ui)
	var prebuild = UpgradesGear.prebuild(ui, 0)
	yield(_until_done(prebuild), "completed")
	return prebuild


func _until_collected(prebuild: Node):
	for _i in PREBUILD_FRAMES:
		if prebuild.input_nodes != null:
			break
		yield(_t.get_tree(), "idle_frame")
	yield(_t.get_tree(), "idle_frame")


func _until_done(prebuild: Node):
	for _i in PREBUILD_FRAMES:
		if prebuild.done:
			break
		yield(_t.get_tree(), "idle_frame")
	_t._check(prebuild.done, "gear prebuilt: (control) the prebuild is done")
	yield(_t.get_tree(), "idle_frame")


# Every player's rows as the state just applied shows them, then as the same state shows them
# on new panels without a prebuild (empty rows: the game's set_elements builds them).
func _same_as_built(panels: Node, main: Node, msg: Dictionary, label: String):
	var ui = main.get("_coop_upgrades_ui")
	var players: int = RunData.get_player_count()
	var shown := []
	for p in players:
		shown.append(_gear_view(ui._get_player_container(p), p))
	_fresh(panels, ui)
	panels.apply(main, _with_run(msg))
	yield(_frames(2), "completed")
	for p in players:
		var built := _gear_view(ui._get_player_container(p), p)
		_t._check(
			shown[p] == built,
			(
				"gear prebuilt, %s: player %d's rows (%d entries) show what the game builds (%s)"
				% [label, p, built.size(), _difference(shown[p], built)]
			)
		)


static func _gear_view(container: Node, p: int) -> Array:
	var gear = container.player_gear_container
	var rows := [gear.weapons_container, gear.items_container]
	var view := []
	for row in rows:
		var inventory = row._elements
		var added := []
		for node in inventory.order_of_addition:
			added.append(node.get_index() if _is_child_of(node, inventory) else -1)
		view.append(
			[
				row.get_label().text,
				inventory.category,
				inventory._reversed_order,
				inventory.columns,
				row.reserve_row_count,
				added,
			]
		)
		# Which of the run's objects an element points at (its popup shows that one).
		var objects: Array = RunData.get_player_items(p)
		if row == gear.weapons_container:
			objects = RunData.get_player_weapons(p)
		for node in inventory.get_children():
			view.append([objects.find(node.item)] + _element_view(node, rows, container))
	return view


static func _element_view(node: Node, rows: Array, container: Node) -> Array:
	var label = node._number_label
	var view := [
		UpgradesGear.shows(node.item),
		node.current_number,
		label.text if label.visible else "",  # a new element's label shows nothing yet
		label.get_font("font"),
		node._baned.visible,
		node._recently_mutated.visible,
		[node._curse.visible, node._meca.visible, node._mutant.visible],
		node._icon.texture,
		node.get_stylebox("normal").bg_color,
		node._frame_panel.visible,
		node._frame_panel.get_stylebox("panel"),
		node.is_special,
		node.mouse_filter,
		node.display_banned,
		node.player_index,
		[node.visible, node.modulate, node.rect_min_size, node.rect_position, node.rect_size],
	]
	for margin in MARGINS:
		view.append(_neighbour(node, node.get_focus_neighbour(margin), rows, container))
	return view


# An element of the rows as [row, index] (their names differ from build to build).
static func _neighbour(node: Node, path: NodePath, rows: Array, container: Node):
	if path.is_empty():
		return ""
	var target = node.get_node_or_null(path)
	if target == null:
		return "freed: %s" % path
	for i in rows.size():
		if target.get_parent() == rows[i]._elements:
			return [i, target.get_index()]
	return str(container.get_path_to(target))


static func _difference(a: Array, b: Array) -> String:
	for i in max(a.size(), b.size()):
		if i >= a.size() or i >= b.size() or a[i] != b[i]:
			var mine = a[i] if i < a.size() else "none"
			var game = b[i] if i < b.size() else "none"
			return "first difference at %d: %s / %s" % [i, mine, game]
	return "same"


static func _is_child_of(node, parent: Node) -> bool:
	return is_instance_valid(node) and node.get_parent() == parent


# Per player, weapons then items: whether the row shows the run as it is now in place
# (UpgradesGear's fast path).
static func _rows_in_place(ui: Node) -> Array:
	var rows := []
	for p in RunData.get_player_count():
		var gear = ui._get_player_container(p).player_gear_container
		var weapons = gear.weapons_container._elements
		var items = gear.items_container._elements
		var weapon_entries := UpgradesGear.entries_of(weapons, RunData.get_player_weapons(p))
		var item_entries := UpgradesGear.entries_of(items, RunData.get_player_items(p))
		rows.append(UpgradesGear._in_place(weapons, weapon_entries, false, false))
		rows.append(UpgradesGear._in_place(items, item_entries, true, true))
	return rows


static func _element_ids(ui: Node) -> Array:
	var ids := []
	for p in RunData.get_player_count():
		var gear = ui._get_player_container(p).player_gear_container
		for row in [gear.weapons_container, gear.items_container]:
			for node in row._elements.get_children():
				ids.append(node.get_instance_id())
	return ids


# Gear of a later wave, without the items' effects (the rows only show it): PREBUILD_ITEMS
# distinct items per player, the first three counted twice, a tumor (shown first) where the DLC
# is there. Returns what to restore.
func _add_gear() -> Array:
	var saved := _saved_gear()
	var pool := []
	for item in ItemService.items:
		if item.max_nb == -1 and not item.is_locked and item.my_id != "item_tumor":
			pool.append(item)
	var tumor = _t._find_by_id(ItemService.items, "item_tumor")
	for p in RunData.get_player_count():
		var items: Array = RunData.get_player_items_ref(p)
		for i in PREBUILD_ITEMS:
			items.append(pool[(i * 7 + p * 3) % pool.size()])
			if tumor != null and i == PREBUILD_ITEMS / 2:
				items.append(tumor)
		for i in 3:
			items.append(pool[(i * 7 + p * 3) % pool.size()])
		for _i in CURSED_COPIES:  # elements the sorts find equal: each its own element
			var copy = pool[-1].duplicate()
			copy.is_cursed = true
			items.append(copy)
	return saved


# Player 0: an item shown once becomes a cursed copy; player 1: its first weapon the next tier
# of it (same name). Returns whether both were found.
func _same_place_changes() -> bool:
	var items: Array = RunData.get_player_items_ref(0)
	var shown := {}
	for item in items:
		shown[item.my_id] = shown.get(item.my_id, 0) + 1
	var cursed := false
	for i in items.size():
		var item = items[i]
		if shown[item.my_id] == 1 and not item.is_cursed and not item is CharacterData:
			var copy = item.duplicate()
			copy.is_cursed = true
			items[i] = copy
			cursed = true
			break
	var weapons: Array = RunData.get_player_weapons_ref(1)
	var next = weapons[0].upgrades_into if not weapons.empty() else null
	if next != null and next.name == weapons[0].name:
		weapons[0] = next.duplicate()
	return cursed and next != null and weapons[0].my_id == next.my_id


# The sort of every gear row (the rows' sort button is hidden on these panels).
static func _set_sort(ui: Node, kind: int, reverse: bool) -> void:
	for p in RunData.get_player_count():
		var gear = ui._get_player_container(p).player_gear_container
		for row in [gear.weapons_container, gear.items_container]:
			var connections: Array = row._elements.get_signal_connection_list(
				"need_to_sort_inventory"
			)
			var sorter = connections[0].target
			sorter.select(sorter.get_item_index(kind))
			sorter.reverse_order = reverse


# What the first state brings that the prebuild did not see: player 0 one item more and one
# counted once more, player 1 an item and its first weapon less. Returns what to restore.
func _change_gear() -> Array:
	var saved := _saved_gear()
	var items: Array = RunData.get_player_items_ref(0)
	var owned := {}
	for item in items:
		owned[item.my_id] = true
	items.append(items[-1])
	for item in ItemService.items:
		if item.max_nb == -1 and not item.is_locked and not owned.has(item.my_id):
			items.append(item)
			break
	var other: Array = RunData.get_player_items_ref(1)
	other.remove(other.size() / 2)
	var weapons: Array = RunData.get_player_weapons_ref(1)
	if weapons.size() > 1:
		weapons.remove(0)
	return saved


func _saved_gear() -> Array:
	var saved := []
	for p in RunData.get_player_count():
		saved.append([RunData.get_player_items(p), RunData.get_player_weapons(p)])
	return saved


func _restore_gear(saved: Array) -> void:
	for p in saved.size():
		RunData.players_data[p].items = saved[p][0]
		RunData.players_data[p].weapons = saved[p][1]
