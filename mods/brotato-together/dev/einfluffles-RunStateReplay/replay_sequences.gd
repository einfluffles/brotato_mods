extends Reference
# The run state sequences the replay measures (from PoC 1, docs/proposals/run-state-delta-poc.md
# on the branch poc/run-state-delta), each captured as the host serializes it
# (RunStateCodec.serialize with the screen's arguments):
#   saves:   each run state loaded into the game (RunStateCodec.apply) and serialized with its own
#            shop: wave to wave
#   shop:    the run in the game's real co-op shop, driven through the game's functions: rerolls
#            (free and paid), lock, unlock, buys (through the item's button), two tier I weapons
#            added and combined
#   levelup: then xp up to a level, upgrades (alternating players) and a crate item, serialized
#            without shop arguments as under the level-up panels
# A sequence: {name, steps: [{label, data, serialize_usec}]}. Problems go to notes (strings).

const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const COMBINE_WEAPON := "weapon_pistol_1"
const BUY_FALLBACK := "item_helmet"
const SHOP_PLAN := [
	["reroll", 0],
	["reroll", 0],
	["reroll", 1],
	["lock", 0],
	["buy", 0],
	["reroll", 0],
	["buy", 1],
	["unlock", 0],
	["reroll", 1],
	["buy", 0],
	["weapon", 1],
	["combine", 1],
	["reroll", 0],
	["reroll", 1],
	["buy", 1],
]
const LEVEL_UPS := 4
const SHOP_FRAMES := 3  # after the shop scene's change, before its first state

var notes := []
var _tree: SceneTree = null


func _init(tree: SceneTree) -> void:
	_tree = tree


# saves: [{label, run}], run: a save's current_run_state as parsed.
func capture_saves(saves: Array) -> Dictionary:
	var steps := []
	for save in saves:
		var state := load_run(save.run)
		if state.empty():
			notes.append("%s: not loadable" % save.label)
			continue
		var args := [
			state.shop_items,
			state.reroll_count,
			state.paid_reroll_count,
			state.initial_free_rerolls,
			state.free_rerolls,
			state.item_steals,
		]
		capture(steps, save.label, args)
		notes.append("%s: %s" % [save.label, _gear_note(save.run, RunOracle.dropped(save.run))])
	return {"name": "saves (wave to wave)", "steps": steps}


# A save's run state, deserialized and applied as the game's own (players on pads, as many as it
# has). {} when it is not one.
static func load_run(run) -> Dictionary:
	if typeof(run) != TYPE_DICTIONARY or typeof(run.get("players_data")) != TYPE_ARRAY:
		return {}
	var state: Dictionary = ProgressDataLoaderV3.new().deserialize_run_state(run.duplicate(true))
	if typeof(state.get("players_data")) != TYPE_ARRAY or state.players_data.empty():
		return {}
	coop_players(state.players_data.size())
	RunStateCodec.apply(state)
	return state


static func coop_players(count: int) -> void:
	CoopService.clear_coop_players()
	for i in count:
		CoopService.connected_players.push_back([i, CoopService.PlayerType.GAMEPAD_XBOX])


static func capture(steps: Array, label: String, args: Array) -> void:
	var started := OS.get_ticks_usec()
	var data := RunStateCodec.serialize(args)
	var usec := OS.get_ticks_usec() - started
	# A copy: the serializer's dictionaries can share arrays with RunData, which moves on.
	steps.append({"label": label, "data": data.duplicate(true), "serialize_usec": usec})


# The run as RunData has it, in the game's co-op shop. Leaves the shop scene current.
func capture_shop():
	var steps := []
	_tree.paused = false
	_tree.change_scene(RunData.get_shop_scene_path())
	yield(_frames(SHOP_FRAMES), "completed")
	var shop: Node = _tree.current_scene
	capture(steps, "enter shop", shop_args(shop))
	for entry in SHOP_PLAN:
		var action: String = entry[0]
		var p: int = entry[1]
		if p >= RunData.get_player_count():
			continue
		var done = call("_shop_%s" % action, shop, p)
		if done is GDScriptFunctionState:
			done = yield(done, "completed")
		yield(_frames(2), "completed")
		capture(steps, "%s p%d" % [action, p], shop_args(shop))
		if done is String and done != "":
			notes.append("shop %s p%d: %s" % [action, p, done])
	return {"name": "shop (real coop shop)", "steps": steps}


static func shop_args(shop: Node) -> Array:
	return [
		shop._shop_items,
		shop._reroll_count,
		shop._paid_reroll_count,
		shop._initial_free_rerolls,
		shop._free_rerolls,
		shop._item_steals,
	]


func capture_levelup() -> Dictionary:
	var steps := []
	capture(steps, "panels open", [])
	var upgrades := []
	for upgrade in ItemService.upgrades:
		if upgrade.tier >= 2:
			upgrades.append(upgrade)
	var players: int = RunData.get_player_count()
	for i in LEVEL_UPS:
		var p: int = i % players
		var level: int = RunData.players_data[p].current_level
		var needed: float = RunData.get_next_level_xp_needed(p) - RunData.players_data[p].current_xp
		RunData.add_xp(int(ceil(needed)) + 1, p)
		capture(steps, "xp, level up p%d" % p, [])
		if RunData.players_data[p].current_level == level:
			notes.append("levelup step %d: no level up" % i)
		var upgrade = upgrades[(i * 7) % upgrades.size()]
		RunData.add_upgrade(upgrade, p)
		LinkedStats.reset_player(p)
		capture(steps, "upgrade p%d (%s)" % [p, upgrade.my_id], [])
	RunData.add_item(find(ItemService.items, BUY_FALLBACK), 0)
	LinkedStats.reset_player(0)
	capture(steps, "crate item p0", [])
	return {"name": "level-up panels", "steps": steps}


func _shop_reroll(shop: Node, p: int) -> String:
	shop._on_RerollButton_pressed(p)
	return ""


func _shop_buy(shop: Node, p: int):
	var slot := _item_slot(shop, p)
	if slot < 0:
		RunData.add_item_next_shop(find(ItemService.items, BUY_FALLBACK), p)
		shop._on_RerollButton_pressed(p)
		yield(_frames(2), "completed")
		slot = _item_slot(shop, p)
	if slot < 0:
		return "no item offered"
	yield(_tree.create_timer(0.1), "timeout")  # ShopItemsContainer's buy delay
	var node = shop._get_shop_items_container(p).get_shop_item_node(slot)
	var count: int = RunData.players_data[p].items.size()
	FocusEmulatorSignal.emit(node._button, "pressed", p)
	yield(_frames(1), "completed")
	if RunData.players_data[p].items.size() == count:
		return "bought nothing"
	return ""


func _shop_lock(shop: Node, p: int) -> String:
	var node = _lockable(shop, p, false)
	if node == null:
		return "nothing to lock"
	node.change_lock_status(true)
	return ""


func _shop_unlock(shop: Node, p: int) -> String:
	var node = _lockable(shop, p, true)
	if node == null:
		return "nothing to unlock"
	node.change_lock_status(false)
	return ""


# A weapon pair the combine can merge (a late run's weapons are all tier IV): two tier I weapons
# through RunData.add_weapon, as two buys would add them.
func _shop_weapon(shop: Node, p: int) -> String:
	var weapon = find(ItemService.weapons, COMBINE_WEAPON)
	if weapon == null:
		return "no %s" % COMBINE_WEAPON
	RunData.add_weapon(weapon, p)
	RunData.add_weapon(weapon, p)
	shop._get_gear_container(p).set_weapons_data(RunData.get_player_weapons(p))
	return ""


func _shop_combine(shop: Node, p: int) -> String:
	for weapon in RunData.get_player_weapons(p):
		if weapon.my_id == COMBINE_WEAPON:
			var count: int = RunData.get_player_weapons(p).size()
			shop._on_item_combine_button_pressed(weapon, p)
			return "" if RunData.get_player_weapons(p).size() == count - 1 else "no combine"
	return "no weapon to combine"


func _item_slot(shop: Node, p: int) -> int:
	var container = shop._get_shop_items_container(p)
	for slot in container._shop_items.size():
		var node = container.get_shop_item_node(slot)
		if not node.active or node.item_data == null or node.item_data.is_meca:
			continue
		if node.item_data.get_category() == Category.ITEM:
			return slot
	return -1


func _lockable(shop: Node, p: int, locked: bool):
	var container = shop._get_shop_items_container(p)
	for slot in container._shop_items.size():
		var node = container.get_shop_item_node(slot)
		if node.active and node.item_data != null and node.item_data.is_lockable:
			if node.locked == locked:
				return node
	return null


static func find(list: Array, my_id: String):
	for element in list:
		if element.my_id == my_id:
			return element
	return null


func _frames(count: int):
	for _i in count:
		yield(_tree, "idle_frame")


# "276 items, 7 weapons; 166 items, 6 weapons; not loaded: item_x 2" (per player of a save, then
# what the game here drops of them).
static func _gear_note(run: Dictionary, lost: Dictionary) -> String:
	var counts := []
	for player in run.players_data:
		counts.append("%d items, %d weapons" % [player.items.size(), player.weapons.size()])
	var missing := []
	for my_id in lost:
		missing.append("%s %d" % [my_id, lost[my_id]])
	var not_loaded := ", ".join(PoolStringArray(missing)) if not missing.empty() else "none"
	return "%s; not loaded: %s" % ["; ".join(PoolStringArray(counts)), not_loaded]
