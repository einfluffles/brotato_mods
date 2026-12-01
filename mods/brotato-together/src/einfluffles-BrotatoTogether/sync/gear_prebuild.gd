extends Node
# Client, during the wave: the gear rows of every level-up panel, built a few elements per frame
# from the run this client has, as set_elements would build them. The first level-up state of the
# wave then keeps them (UpgradesGear.sync_inventory, at no cost when the gear did not change)
# instead of instancing every player's gear in one frame. Also collects the panels' nodes that
# define _input, for the own panel's start (enable_input). Added by UpgradesGear.prebuild.

const UpgradesGear := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/upgrades_gear.gd"
)
const DELAY_MSEC := 1000  # past the wave entry
const BUDGET_USEC := 1500  # per frame; at least one element or a row's start
const LOG_NAME := "einfluffles-BrotatoTogether:GearPrebuild"

var ui: Node = null  # the CoopUpgradesUI
var delay_msec := DELAY_MSEC
var budget_usec := BUDGET_USEC
var input_nodes = null  # Array once collected: the nodes of ui that define _input
var done := false  # every row built, or the panels show (the level-up state builds the rest)
var spawned := 0
var frames := 0  # with work
var worst_usec := 0  # the slowest frame of this node's work

var _start_msec := 0
var _walk := []
var _found := []
var _rows := []  # [player, items row] still to build
var _row := {}  # the row being built


func _ready() -> void:
	_start_msec = OS.get_ticks_msec() + delay_msec
	_walk = [ui]
	for p in RunData.get_player_count():
		_rows.append([p, false])
		_rows.append([p, true])


func _process(_delta: float) -> void:
	if OS.get_ticks_msec() < _start_msec:
		return
	if done or ui.visible:  # the level-up state builds what is left
		set_process(false)
		if done:  # all built; a frame after the last one (a Mod Loader line costs 2 to 3 ms)
			ModLoaderLog.info(
				(
					"Level-up gear built during the wave: %d elements in %d frames, slowest %.1f ms"
					% [spawned, frames, worst_usec / 1000.0]
				),
				LOG_NAME
			)
		done = true
		return
	var started := OS.get_ticks_usec()
	if input_nodes == null:
		_collect(started + budget_usec)
	else:
		_build(started + budget_usec)
	frames += 1
	worst_usec = int(max(worst_usec, OS.get_ticks_usec() - started))


# Utils.set_process_input_where_defined(ui, true) from what the walk found. A node that came
# later has its _input on already (Node does that when it is ready). false: not collected yet.
func enable_input() -> bool:
	if input_nodes == null:
		return false
	for node in input_nodes:
		if is_instance_valid(node) and (node == ui or ui.is_a_parent_of(node)):
			node.set_process_input(true)
	return true


func _collect(until: int) -> void:
	while not _walk.empty():
		if OS.get_ticks_usec() >= until:
			return
		var node = _walk.pop_back()
		if not is_instance_valid(node):
			continue
		if node.has_method("_input"):
			_found.append(node)
		_walk.append_array(node.get_children())
	input_nodes = _found


func _build(until: int) -> void:
	while true:
		if _row.empty():
			if _rows.empty():
				done = true
				return
			# Its sort: a few ms for about 250 entries, a frame of its own then.
			_row = _start_row(_rows.pop_front())
			if OS.get_ticks_usec() >= until:
				return
		elif _row.next < _row.entries.size():
			_spawn(_row)
			if OS.get_ticks_usec() >= until:
				return
		else:
			_end_row(_row)
			_row = {}


# Only an empty row (none of the level-up state yet), and one sync_inventory can keep.
func _start_row(row: Array) -> Dictionary:
	var p: int = row[0]
	var items: bool = row[1]
	if p >= RunData.get_player_count():
		return {}
	var gear = ui._get_player_container(p).player_gear_container
	var container = gear.items_container if items else gear.weapons_container
	if container._elements.get_child_count() > 0:
		return {}
	var elements: Array = RunData.get_player_items(p) if items else RunData.get_player_weapons(p)
	for element in elements:
		if not element is Resource or element.is_locked:
			return {}
	# Label, category and the row's order flag, as set_items_data / set_weapons_data.
	if items:
		container.set_data("ITEMS", Category.ITEM, [], true, true)
	else:
		container.set_data("", Category.WEAPON, [])
	var inventory = container._elements
	var entries := UpgradesGear.entries_of(inventory, elements)
	var slots := []
	for i in entries.size():
		slots.append(Slot.new(entries[i][0], i))
	# Added where set_elements' sort puts them, so nothing moves. A sorter this cannot follow
	# (UpgradesGear.sorted_order): in their order, sync_inventory sorts when the panels show.
	var order = UpgradesGear.sorted_order(inventory, slots, items, items)
	var nodes := []
	nodes.resize(entries.size())
	return {
		"inventory": inventory,
		"entries": entries,
		"order": order if order != null else slots,
		"nodes": nodes,
		"next": 0,
	}


# As set_elements adds an entry.
func _spawn(row: Dictionary) -> void:
	var at: int = row.order[row.next].entry
	var entry: Array = row.entries[at]
	row.next += 1
	var inventory = row.inventory
	var reversed: bool = inventory._reversed_order
	inventory._reversed_order = false  # else each one goes first
	var node = inventory._spawn_element(entry[0], inventory.display_banned)
	inventory._reversed_order = reversed
	if entry[1] > 1:
		node.add_to_number(entry[1] - 1)
	row.nodes[at] = node
	spawned += 1


func _end_row(row: Dictionary) -> void:
	row.inventory.order_of_addition = row.nodes


# An entry where the sort can see it (SortInventoryButton reads slot.item).
class Slot:
	extends Reference
	var item = null
	var entry := 0

	func _init(element, index: int) -> void:
		item = element
		entry = index
