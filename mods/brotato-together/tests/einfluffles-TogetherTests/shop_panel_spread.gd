extends Reference
# Suite shop_change, a client's shop state spread over frames (sync/shop_panels.gd,
# sync/panel_queue.gd): RunData and the own panel follow a state in its frame, another player's
# changed panel waits for a later one, one panel per frame. Three players, this client is player 0.
# ShopSync's _process is off in the suite: a frame here is an idle frame, then
# ShopPanels.process as ShopSync._process calls it. Every state is also processed in its own
# frame, where no panel may take its turn.

const StateStream := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/state_stream.gd"
)
const FocusSync := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/focus_sync.gd")
const FocusTargets := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/ui/focus_targets.gd"
)
const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const PanelQueue := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/panel_queue.gd"
)
const ShopStreamTests := preload(
	"res://mods-unpacked/einfluffles-TogetherTests/shop_stream_tests.gd"
)
# Its helpers, loaded at run time: shop_gear_change_tests.gd preloads shop_change_tests.gd.
const GEAR_CHANGE_TESTS := "res://mods-unpacked/einfluffles-TogetherTests/shop_gear_change_tests.gd"
const PLAYERS := 3
const OWN := 0
const OTHER := 1  # the player whose popups and cursor are checked
const PISTOL := "weapon_pistol_1"
const NEXT_SHOP := 1000  # added to the shop id: the next shop

var _t: Node = null
var _sync: Node = null
var _panels = null
var _change = null  # ShopChangeTests: its run and the host's shop
var _gear = null  # shop_gear_change_tests.gd: what gear rows show
var _states := {}  # name -> RUN_SHOP body as this client receives it
var _on_new := []  # the host's cursor on the item only the "new_item" state brings
var _new_key := ""  # that item, as FocusTargets.item_key names it
var _armed := ""  # the weapon only "armed_new" brings, its popup open on the host


func run(change, _together: Node):
	_change = change
	_t = change._t
	_sync = change._sync
	_panels = _sync.panels
	_gear = load(GEAR_CHANGE_TESTS)
	_queue_order()
	yield(_host(), "completed")
	yield(_client(), "completed")
	Puppet.set_active(false)
	_sync._host_shop = null
	_sync._reported.erase(OTHER)
	_sync._reported_popups.erase(OTHER)


# PanelQueue alone, with a state every frame that changes players 3, 1 and 2 again: one turn per
# frame, none in the frame of the push, players of one frame in ascending order, and the one that
# waited longest first, so no panel starves and none is more than players minus one frames late.
func _queue_order() -> void:
	var queue = PanelQueue.new()
	var turns := []
	for frame in 10:
		for p in [3, 1, 2]:
			queue.push(p, frame)  # a waiting player keeps its place
		turns.append(queue.next(frame))
	_t._check(
		turns == [-1, 1, 2, 3, 1, 2, 3, 1, 2, 3] and queue.size() == 2,
		"spread: panels take turns, oldest first, whatever comes every frame (%s)" % [turns]
	)
	queue.push(5, 20)
	queue.erase(1)
	_t._check(
		queue.pop() == 2 and queue.pop() == 5 and queue.pop() == -1,
		"spread: pop takes the oldest whatever the frame, erase drops one"
	)


# Every state first, from the host's shop (the client's shop replaces that scene).
func _host():
	_change._build_run(PLAYERS, 0)
	var pistol = _t._find_by_id(ItemService.weapons, PISTOL)
	for _i in 2:
		RunData.add_weapon(pistol, OTHER)
	yield(_change._enter_shop(), "completed")
	var shop: Node = _change._shop
	_capture("start")
	_buy([0, 1, 2], "all")
	_buy([1, 2], "two_a")
	_buy([1, 2], "two_b")
	_buy([OTHER], "other")
	_buy([OWN], "own")
	_buy([OTHER], "locked")
	var slot: int = _states.locked.slots[OTHER].find(true)
	_states.locked.locks[OTHER][slot] = true
	_host_new_item(shop)
	yield(_host_popups(shop), "completed")
	_gold(1, "gold_up")
	_gold(-1, "gold_back")
	_buy([2], "leave")
	_buy([OTHER], "unspread")


func _client():
	var stream: Node = _sync.state_stream
	_sync._client_shop_id = 0
	ShopStreamTests.deliver(stream, StateStream.RUN_SHOP, _states.start)
	yield(_sync, "shop_entered")
	var shop: Node = _sync._client_shop
	_t._check(
		_panels.waiting() == 0 and _shown(shop) == [true, true, true],
		"spread, client: entering the shop sets every panel in one frame"
	)
	yield(_frames(1), "completed")
	yield(_in_order(shop), "completed")
	yield(_newer_state(shop), "completed")
	yield(_other_buy(shop), "completed")
	_own_buy(shop)
	yield(_locks(shop), "completed")
	yield(_pending_cursor(shop, stream), "completed")
	_view_only(shop)
	yield(_popups(shop), "completed")
	yield(_back_again(shop), "completed")
	yield(_next_shop(shop), "completed")
	_unspread(_sync._client_shop)
	_sync.local.leave(_sync._client_shop)


# Own player and two others change in one state: the own panel in the state's frame, the others
# one per frame, in player order.
func _in_order(shop: Node):
	_deliver(_states.all)
	_t._check(
		_shown(shop) == [true, false, false] and _panels.waiting() == 2,
		"spread, client: the own panel in the state's frame, two others wait (%s)" % [_shown(shop)]
	)
	yield(_step(), "completed")
	var first := _shown(shop)
	var waiting_then: int = _panels.waiting()
	yield(_step(), "completed")
	_t._check(
		first == [true, true, false] and waiting_then == 1 and _shown(shop) == [true, true, true],
		"spread, client: then one panel per frame, player 1 first (%s, then %s)" % [first, _shown(shop)]
	)
	_t._check(_panels.waiting() == 0, "spread, client: nothing waits after both turns")


# A newer state before the queue is empty: each waiting panel is set once, to the newest.
func _newer_state(shop: Node):
	var before: int = RunData.get_player_items(OTHER).size()
	_deliver(_states.two_a)
	yield(_frames(1), "completed")
	_deliver(_states.two_b)  # a frame later, in that frame before the panels' process
	var first := _shown(shop)
	var waiting_then: int = _panels.waiting()
	yield(_step(), "completed")
	var second := _shown(shop)
	yield(_step(), "completed")
	_t._check(
		(
			first == [true, true, false]
			and waiting_then == 1
			and second == [true, true, true]
			and _panels.waiting() == 0
			and RunData.get_player_items(OTHER).size() == before + 2
		),
		(
			"spread, client: a newer state before the queue is empty: two turns for two panels,"
			+ " each showing the newest (%s, %s)"
		)
		% [first, second]
	)


# Another player's buy: RunData has the item in the state's frame, the panel a frame later.
func _other_buy(shop: Node):
	var key := var2str(_panels._applied[OTHER])
	var items: int = RunData.get_player_items(OTHER).size()
	var nodes: Array = _gear._gear_nodes(shop, OTHER)
	_deliver(_states.other)
	_t._check(
		RunData.get_player_items(OTHER).size() == items + 1,
		"spread, client: RunData has another player's new item in the state's frame"
	)
	_t._check(
		(
			_gear._gear_nodes(shop, OTHER) == nodes
			and var2str(_panels._applied[OTHER]) == key
			and _panels.waiting() == 1
		),
		"spread, client: its panel shows the old rows then and what it shows stays the old key"
	)
	yield(_step(), "completed")
	_t._check(
		_shown(shop)[OTHER] and var2str(_panels._applied[OTHER]) != key,
		"spread, client: one frame later the rows show it"
	)


func _own_buy(shop: Node) -> void:
	_deliver(_states.own)
	_t._check(
		_shown(shop)[OWN] and _panels.waiting() == 0,
		"spread, client: the own player's buy shows in the state's frame"
	)


# The lock flags of a waiting panel name its slots after its turn.
func _locks(shop: Node):
	var slot: int = _states.locked.slots[OTHER].find(true)
	var node = shop._get_shop_items_container(OTHER).get_shop_item_node(slot)
	_deliver(_states.locked)
	var early: bool = node.locked
	yield(_step(), "completed")
	_t._check(
		not early and node.locked and _panels.waiting() == 0,
		"spread, client: a waiting panel's lock shows with its turn (before %s, after %s)"
		% [early, node.locked]
	)


# A cursor body on a gear element the waiting panel does not show yet stays pending, and lands
# once the panel had its turn.
func _pending_cursor(shop: Node, stream: Node):
	var emulator = Utils.get_focus_emulator(OTHER, shop)
	_deliver(_states.new_item)
	_gear._cursors(stream, shop.filename, _on_new)
	var pending: bool = stream.is_pending(StateStream.CURSORS)
	var meanwhile: String = _gear._under(emulator)
	yield(_step(), "completed")
	stream.retry()  # as the stream does every frame
	_t._check(
		(
			pending
			and meanwhile != _new_key
			and not stream.is_pending(StateStream.CURSORS)
			and _gear._under(emulator) == _new_key
		),
		(
			"spread, client: a cursor on an element of a waiting panel stays pending, then lands"
			+ " after its turn (%s, meanwhile %s, then %s)"
		)
		% [pending, meanwhile, _gear._under(emulator)]
	)
	# No cursor of the host's from here on: the popups' own cursor moves are checked below.
	ShopStreamTests.deliver(stream, StateStream.CURSORS, {"scene": shop.filename, "cursors": []})
	emulator.focused_control = null


# Only Go flags or pages: no panel waits.
func _view_only(shop: Node) -> void:
	var body: Dictionary = _states.new_item.duplicate(true)
	body.go[OTHER] = true
	body.pages[2] = 1
	_deliver(body)
	_t._check(
		(
			_panels.waiting() == 0
			and shop._get_checkmark(OTHER).visible
			and shop._get_coop_player_container(2).carousel.index == 1
		),
		"spread, client: a Go flag and a page alone show in the state's frame, nothing waits"
	)


# Another player's popup is open on a weapon the state combines: it stays on the old row's live
# element until the panel's turn, which closes it and leaves the cursor on a live element. No
# FocusEmulator holds a freed or deleted control in any frame. A popup the next state opens on a
# weapon that comes with it opens after the refresh of its turn.
func _popups(shop: Node):
	var popup = shop._get_item_popup(OTHER)
	var emulator = Utils.get_focus_emulator(OTHER, shop)
	_deliver(_states.pistol_open)
	var element = shop._popup_manager._elements_pressed[OTHER]
	_t._check(
		(
			popup._focused
			and _panels.waiting() == 0
			and is_instance_valid(element)
			and element.item.my_id == PISTOL
		),
		"spread, client: (another player's popup is open on a pistol)"
	)
	_deliver(_states.combined)
	var clean := _clean(shop)
	_t._check(
		(
			popup._focused
			and _panels.waiting() == 1
			and is_instance_valid(element)
			and not element.is_queued_for_deletion()
		),
		"spread, client: in the combine's frame the popup stays on the old row's live element"
	)
	yield(_step(), "completed")
	clean = clean and _clean(shop)
	var cursor = emulator.focused_control
	_t._check(
		(
			not popup._focused
			and _panels.waiting() == 0
			and is_instance_valid(cursor)
			and cursor is InventoryElement
			and not cursor.is_queued_for_deletion()
		),
		"spread, client: its turn closes the popup, the cursor on a live element (%s)" % [cursor]
	)
	for _i in 2:
		yield(_frames(1), "completed")
		clean = clean and _clean(shop)
	_t._check(clean, "spread, client: no cursor on a freed or deleted control in any frame")

	_deliver(_states.armed_new)
	var early: bool = popup._focused
	yield(_step(), "completed")
	_t._check(
		(
			not early
			and popup._focused
			and popup._item_data != null
			and popup._item_data.my_id == _armed
			and _panels.waiting() == 0
		),
		(
			"spread, client: a popup on a weapon that comes with the state opens after the"
			+ " panel's turn (before %s, after %s)"
		)
		% [early, popup._focused]
	)
	clean = _clean(shop)
	_sync._apply_popup(shop, OTHER, [], [])
	emulator.focused_control = null
	_t._check(clean, "spread, client: and no cursor on a freed control then")


# A newer state takes a waiting panel's player back to the part its panel shows (gold up, then
# down again, before its turn): the turn still points the panel at the run's newest objects, and
# RunData keeps the newest values, not the objects of the state in between.
func _back_again(shop: Node):
	var gold: int = RunData.get_player_gold(OTHER)
	var key := "p%d" % OTHER
	var same: bool = (
		var2str(_states.gold_back.run.ids[key]) == var2str(_states.armed_new.run.ids[key])
	)
	_deliver(_states.gold_up)
	_deliver(_states.gold_back)
	yield(_step(), "completed")
	_t._check(
		(
			same
			and RunData.get_player_gold(OTHER) == gold
			and _panels.waiting() == 0
			and _shown(shop)[OTHER]
		),
		(
			"spread, client: a waiting player back at the part its panel shows gets the newest"
			+ " objects (same part %s, gold %d, host %d)"
		)
		% [same, RunData.get_player_gold(OTHER), gold]
	)


# Leaving with a panel waiting: nothing runs for the old shop. The next shop sets every panel
# in the frame of its first state.
func _next_shop(shop: Node):
	_deliver(_states.leave)
	var waiting_then: int = _panels.waiting()
	var next: Dictionary = _states.leave.duplicate(true)
	next.shop_id += NEXT_SHOP
	ShopStreamTests.deliver(_sync.state_stream, StateStream.RUN_SHOP, next)
	var dropped: bool = _panels.waiting() == 0
	yield(_sync, "shop_entered")
	var entered: Node = _sync._client_shop
	_t._check(
		waiting_then == 1 and dropped and entered != shop and not is_instance_valid(shop),
		"spread, client: leaving the shop drops the waiting panel (%d waited)" % waiting_then
	)
	_t._check(
		_panels.waiting() == 0 and _shown(entered) == [true, true, true],
		"spread, client: the next shop shows every panel in the frame of its first state"
	)
	yield(_frames(1), "completed")
	_panels.process()  # nothing left of the old shop


# The switch off: every panel in the state's frame, as before the queue.
func _unspread(shop: Node) -> void:
	var body: Dictionary = _states.unspread.duplicate(true)
	body.shop_id += NEXT_SHOP
	_panels.spread = false
	_deliver(body)
	_panels.spread = true
	_t._check(
		_shown(shop) == [true, true, true] and _panels.waiting() == 0,
		"spread, client: spread off sets another player's panel in the state's frame"
	)


# The cursor of OTHER on an item that only "new_item" brings, where the host's row shows it.
func _host_new_item(shop: Node) -> void:
	var row: Node = shop._get_gear_container(OTHER).items_container._elements
	var emulator = Utils.get_focus_emulator(OTHER, shop)
	var item = _gear._new_item(OTHER)
	RunData.add_item(item, OTHER)
	row.add_element(item, true)  # as BaseShop.buy_item does
	for element in row.get_children():
		if element.item == item and not element.is_queued_for_deletion():
			_on_new = FocusSync.cursor_of(emulator, element, shop)
			_new_key = _gear._key(element)
	_capture("new_item")


# OTHER's popup open on a pistol; then the game's combine (two pistols out, the next tier in,
# the popup closed); then a new weapon with its popup open.
func _host_popups(shop: Node):
	var gear = shop._get_gear_container(OTHER)
	yield(_host_rows(shop), "completed")
	_open_host_popup(shop, _host_element(gear, PISTOL))
	_capture("pistol_open")
	_close_host_popup(shop)
	var removed := 0
	for weapon in RunData.get_player_weapons(OTHER).duplicate():
		if weapon.my_id == PISTOL and removed < 2:
			RunData.remove_weapon(weapon, OTHER)
			removed += 1
	RunData.add_weapon(_t._find_by_id(ItemService.weapons, "weapon_pistol_2"), OTHER)
	_capture("combined")
	_states.combined.popups[OTHER] = []
	var added = _unowned_weapon(OTHER)
	_armed = added.my_id
	RunData.add_weapon(added, OTHER)
	yield(_host_rows(shop), "completed")
	_open_host_popup(shop, _host_element(gear, _armed))
	_capture("armed_new")
	_close_host_popup(shop)


# OTHER's rows on the host as RunData has them (the states above changed RunData only).
func _host_rows(shop: Node):
	Utils.get_focus_emulator(OTHER, shop).focused_control = null
	var gear = shop._get_gear_container(OTHER)
	gear.set_weapons_data(RunData.get_player_weapons(OTHER))
	gear.set_items_data(RunData.get_player_items(OTHER))
	yield(_frames(1), "completed")


func _open_host_popup(shop: Node, element: Node) -> void:
	var popup = shop._get_item_popup(OTHER)
	var view := [FocusTargets.describe(element, shop, OTHER), element.item.my_id, 0, [null, null]]
	var cancel := FocusTargets.describe(popup._cancel_button, shop, OTHER)
	_sync.host_apply_focus(shop, OTHER, 0, cancel, _wire(view))


func _close_host_popup(shop: Node) -> void:
	_sync.host_apply_focus(shop, OTHER, 0, [], [])
	Utils.get_focus_emulator(OTHER, shop).focused_control = null


static func _host_element(gear: Node, id: String) -> Node:
	for element in gear.weapons_container._elements.get_children():
		if element.item.my_id == id and not element.is_queued_for_deletion():
			return element
	return null


static func _unowned_weapon(p: int):
	var owned := {}
	for weapon in RunData.get_player_weapons(p):
		owned[weapon.my_id] = true
	for weapon in ItemService.weapons:
		if weapon.tier == 0 and not owned.has(weapon.my_id) and not weapon.is_cursed:
			return weapon
	return null


# Each of players buys an item it does not have yet; the state then goes in as name.
func _buy(players: Array, name: String) -> void:
	for p in players:
		RunData.add_item(_gear._new_item(p), p)
		RunData.remove_gold(1, p)
	_capture(name)


# The host's state now, as this client gets it (every part, a copy).
func _capture(name: String) -> void:
	_sync.run_cache.force()
	var body: Dictionary = _sync.state_body(StateStream.RUN_SHOP)
	body["you"] = OWN
	_states[name] = _wire(body)


# Through the client's stream, then the panels' process in that same frame (no turn there).
func _deliver(body: Dictionary) -> void:
	ShopStreamTests.deliver(_sync.state_stream, StateStream.RUN_SHOP, body)
	_panels.process()


# The next frame, with the panels' process in it.
func _step():
	yield(_t.get_tree(), "idle_frame")
	_panels.process()


func _frames(count: int):
	for _i in count:
		yield(_t.get_tree(), "idle_frame")


# Per player, whether its gear rows show its run objects (shop_gear_change_tests.gd).
func _shown(shop: Node) -> Array:
	var shown := []
	for p in PLAYERS:
		shown.append(_gear._shows_run(shop, p))
	return shown


# No FocusEmulator of the shop holds a freed control or one queued for deletion.
static func _clean(shop: Node) -> bool:
	for p in PLAYERS:
		var emulator = Utils.get_focus_emulator(p, shop)
		var control = emulator.focused_control if emulator != null else null
		if typeof(control) == TYPE_NIL:
			continue
		if not is_instance_valid(control) or control.is_queued_for_deletion():
			return false
	return true


static func _wire(value):
	return bytes2var(var2bytes(value), false)


# OTHER's gold moves by change; the state then goes in as name.
func _gold(change: int, name: String) -> void:
	RunData.players_data[OTHER].gold += change
	_capture(name)
