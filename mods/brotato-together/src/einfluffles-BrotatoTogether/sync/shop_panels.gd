extends Reference
# Client: the panels of the puppet shop, set from the host's RUN_SHOP body (ShopSync.apply_state
# checks it and brings RunData's run state). Every player's panel shows what the host's copy of it
# shows; the own panel's presses and cursor are ShopLocal's.
# Spread: RunData and the own panel follow a body in its frame. Another player's panel whose
# content changed (its run parts, offered items or slots) waits for a later frame, one panel per
# frame (PanelQueue), and then shows the newest body with what belongs to it: its locks, its popup,
# the Go button's text, the cursors put back. A shop just entered sets every panel at once.

const PanelQueue := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/panel_queue.gd")
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const ShopLocal := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/shop_local.gd")
const UpgradesGear := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/upgrades_gear.gd"
)
const ClientReport := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/client_report.gd"
)

var spread := true  # false: every panel in the frame of the body, as before the queue
var _sync: Node  # ShopSync: its run state (_state, _state_keys), local panel and popups
var _applied := {}  # player index -> what its panel shows (player_keys entry + "slots")
var _queue = PanelQueue.new()  # players whose panel waits for its turn
var _shop: Node = null  # the shop of _body
var _body := {}  # the newest body: what a waiting panel shows at its turn
# player -> true: its run objects were replaced while its panel waited (its gear points at the
# old ones), so its turn refreshes its data whatever the keys say
var _data_due := {}


func _init(shop_sync: Node) -> void:
	_sync = shop_sync


# A shop that shows nothing yet, or none: the next body sets every panel, nothing waits.
func clear() -> void:
	_applied = {}
	_queue.clear()
	_data_due = {}
	_shop = null
	_body = {}


# Every frame (ShopSync._process): the turn of the panel that waited longest, unless it came in
# this frame.
func process() -> void:
	var p: int = _queue.next(Engine.get_idle_frames())
	if p >= 0:
		_turn(p)


# Every waiting panel now.
func flush() -> void:
	var p: int = _queue.pop()
	while p >= 0:
		_turn(p)
		p = _queue.pop()


func waiting() -> int:
	return _queue.size()


# body: a validated RUN_SHOP body for this shop, whose run state is _state. run_changed: RunData
# does not have it yet.
func _apply_body(shop: Node, body: Dictionary, run_changed: bool) -> void:
	var state: Dictionary = _sync._state
	var keys: Array = _sync._state_keys
	var shown: Array = RunData.players_data
	var waits: bool = spread and not _applied.empty()
	# A shop that shows nothing yet (just ready) gets the whole run again: its _ready ran on it.
	run_changed = run_changed or _applied.empty()
	if run_changed:
		RunStateCodec.apply(state)
	var started := OS.get_ticks_usec()  # "shop panels" (apply has its own mark)
	_sync.local.guard(shop, _sync._client_shop_id)
	_shop = shop
	_body = body
	var you: int = body.you if typeof(body.get("you")) == TYPE_INT else -1
	var gear_refreshed := false  # another player's
	for p in RunData.get_player_count():
		var turn := _changes(p, body, keys)
		var changed: Dictionary = turn.changed
		if run_changed and not changed.data and p < shown.size():
			# Same content: the objects this panel already shows stay (gear, popup, cursor).
			RunData.players_data[p] = shown[p]
		var costly: bool = changed.data or changed.items or _queue.has(p)
		if waits and p != you and turn.keyed and costly:
			if run_changed and changed.data:
				_data_due[p] = true
			_queue.push(p, Engine.get_idle_frames())
			continue
		_queue.erase(p)
		_data_due.erase(p)
		_refresh_player(shop, state, p, changed, body)
		gear_refreshed = gear_refreshed or (changed.data and p != you)
		_applied[p] = turn.fresh
	_apply_locks(shop, body.get("locks"))
	_sync._host_kinds = []
	var kinds = body.get("kinds")
	for kind in kinds if typeof(kinds) == TYPE_ARRAY else []:
		if typeof(kind) == TYPE_STRING:
			_sync._host_kinds.append(kind)
	shop.update_go_next_button_text()
	_mirror_view(shop, you, body.get("pages"))
	var popups_changed := _mirror_popups(shop, you, body)
	# The other players' cursors back where the host has them: opening a copy of a popup takes
	# one to its Cancel button, and a gear refresh leaves one on the element at its place when its
	# own was freed or shows another item now (the cursor body can come before the run state).
	if (popups_changed or gear_refreshed) and _sync.focus_sync != null:
		_sync.focus_sync.reapply()
	if you >= 0 and you < RunData.get_player_count():
		_sync.local.take_over(you)
		_sync.local.on_state(_int_at(body.get("seqs"), you), shop._player_pressed_go_button[you])
		_sync.local.on_mecas(_list_at(body.get("mecas"), you))
	else:
		_sync.local.stop("no own panel in the host's state")
	ClientReport.mark(ClientReport.Mark.SHOP_PANELS, OS.get_ticks_usec() - started)


# Player p's waiting panel shows the newest body, in this order: the panel, its locks and popup
# (both resolve against its nodes), the Go button's text, the cursors back where the host has them.
func _turn(p: int) -> void:
	var shop := _shop
	if not is_instance_valid(shop) or shop != _sync._client_shop:
		clear()  # the shop is gone (ShopSync clears on the way out too)
		return
	if p >= RunData.get_player_count():
		return
	var started := OS.get_ticks_usec()
	var body := _body
	var turn := _changes(p, body, _sync._state_keys)
	_data_due.erase(p)
	_refresh_player(shop, _sync._state, p, turn.changed, body)
	_apply_player_locks(shop, p, _list_at(body.get("locks"), p))
	var popup_changed := false
	if p != (body.you if typeof(body.get("you")) == TYPE_INT else -1):
		var view = _at(body.get("popups"), p)
		popup_changed = _sync._apply_popup(shop, p, view, _list_at(body.get("mecas"), p))
	shop.update_go_next_button_text()
	if (popup_changed or turn.changed.data) and _sync.focus_sync != null:
		_sync.focus_sync.reapply()
	_applied[p] = turn.fresh
	ClientReport.mark(ClientReport.Mark.SHOP_PANELS, OS.get_ticks_usec() - started)


# What of player p's panel differs from what it shows: {keyed, fresh (what it shows once set),
# changed: {data, gear, items}}.
func _changes(p: int, body: Dictionary, keys: Array) -> Dictionary:
	# No keys for this player (not in the sent run state): everything counts as new.
	var keyed: bool = p < keys.size()
	var fresh: Dictionary = keys[p].duplicate() if keyed else {}
	var old: Dictionary = _applied.get(p, {})
	fresh["slots"] = var2str(_list_at(body.slots, p))
	var data_changed: bool = not keyed or fresh.data != old.get("data") or _data_due.has(p)
	var items_changed: bool = data_changed or fresh.items != old.get("items")
	var changed := {
		"data": data_changed,
		"gear": data_changed and (not keyed or fresh.gear != old.get("gear")),
		"items": items_changed or fresh.slots != old.get("slots"),
	}
	return {"keyed": keyed, "fresh": fresh if keyed else {}, "changed": changed}


# The per-player part of BaseShop._ready, re-run with the host's values (no RNG anywhere).
# changed: which parts of this player's panel differ from what it shows ("data", "gear",
# "items"). The rest is left alone: a rebuild of the own panel would fight its local cursor.
func _refresh_player(
	shop: Node, state: Dictionary, p: int, changed: Dictionary, body: Dictionary
) -> void:
	if changed.gear:
		_refresh_gear(shop, p)
	elif changed.data:
		_refresh_gear(shop, p, false)
	if changed.data:
		shop._update_stats(p)
		shop._get_gold_label(p).update_value(RunData.get_player_gold(p))
		shop._refresh_meca_parts_ui(RunData.get_player_meca_parts(p), p)

	for key in ["reroll_count", "paid_reroll_count", "initial_free_rerolls", "free_rerolls"]:
		if state.get(key) is Array and p < state[key].size():
			shop.get("_" + key)[p] = int(state[key][p])
	shop._item_steals[p] = int(state.item_steals[p]) if p < state.item_steals.size() else 0
	var price: Array = ItemService.get_reroll_price(
		RunData.current_wave, shop._paid_reroll_count[p], p
	)
	shop._reroll_price[p] = price[0]
	shop._reroll_discount[p] = price[1]

	var items: Array = state.shop_items[p] if p < state.shop_items.size() else []
	shop._shop_items[p] = items
	var container = shop._get_shop_items_container(p)
	container.item_steals = shop._item_steals[p]
	shop._get_item_popup(p).item_steals = shop._item_steals[p]
	if changed.items:
		container.unlock_all_shop_items_visually()
		var active: Array = _list_at(body.slots, p)
		var next := 0
		for i in container._shop_items.size():
			var node = container.get_shop_item_node(i)
			var is_active: bool = active[i] if i < active.size() else next < items.size()
			if is_active and next < items.size():
				node.item_steals = shop._item_steals[p]
				node.set_shop_item(items[next][0], items[next][1])
				if not node.active:
					node.activate()
				next += 1
			elif node.active:
				_deactivate(shop, p, node)
	shop._refresh_currency_dependent_buttons(p)
	shop._refresh_bonus_free_reroll(p)

	var go: bool = body.go[p] if p < body.go.size() else false
	shop._player_pressed_go_button[p] = go
	shop._get_checkmark(p).visible = go


# BaseShop.on_shop_item_deactivated sends a cursor that rests on no shop item to the default
# control. From the host's state (a buy that arrives late) that would pull it out of an open popup:
# only a cursor on that item, or on nothing, moves.
static func _deactivate(shop: Node, p: int, node: Node) -> void:
	var emulator = Utils.get_focus_emulator(p, shop)
	var control = emulator.focused_control if emulator != null else null
	var moves: bool = not is_instance_valid(control) or node.is_a_parent_of(control)
	node.deactivate()
	if moves:
		shop.on_shop_item_deactivated(node, p)


# By slot: BaseShop._update_visual_locks matches by index in the offered list, which is wrong
# once an item is bought. The own panel shows a press the host has not answered yet. A waiting
# panel's flags name its slots after its turn.
func _apply_locks(shop: Node, locks) -> void:
	for p in RunData.get_player_count():
		if not _queue.has(p):
			_apply_player_locks(shop, p, _list_at(locks, p))


func _apply_player_locks(shop: Node, p: int, flags: Array) -> void:
	var nodes: Array = shop._get_shop_items_container(p)._shop_items
	var popup = shop._get_item_popup(p)
	for i in nodes.size():
		var node = nodes[i]
		if not node.active or node.item_data == null:
			continue
		var host_locked: bool = i < flags.size() and typeof(flags[i]) == TYPE_BOOL and flags[i]
		var locked: bool = _sync.local.lock_shown(node, host_locked)
		if locked == node.locked:
			continue
		ShopLocal.show_lock(node, locked)
		if popup.shop_item == node:
			popup.show_shop_hints(node)  # "lock" <-> "unlock"


# The rows keep every element that shows the same (UpgradesGear.sync_inventory), so a cursor on
# one stays, and so does the popup opened from one (its buttons, another mod's menu in it). Only
# when that element is gone does the popup close; the cursor then goes to the element at its place.
# A cursor (not a popup) on the element an upgrade or combine takes goes on with the new weapon
# (UpgradesGear.follows).
# items false: only p's other parts changed, its weapons new objects of the same weapons or kept
# (the elements and an open popup are pointed at them, as a shop intent names them).
func _refresh_gear(shop: Node, p: int, items := true) -> void:
	var gear = shop._get_gear_container(p)
	var inventories := [gear.weapons_container._elements, gear.items_container._elements]
	var emulator = Utils.get_focus_emulator(p, shop)
	var popup = shop._get_item_popup(p)
	var manager = shop._popup_manager
	var pressed = manager._elements_pressed[p]
	var in_popup: bool = popup._focused and not _gear_place(pressed, inventories).empty()
	var element = pressed if in_popup else (emulator.focused_control if emulator != null else null)
	var place := _gear_place(element, inventories)
	var old_item = element.item if not place.empty() else null
	var panel = shop._get_coop_player_container(p)
	var resume := _gear_place(panel._resume_shop_control_focus, inventories)
	var weapons: Array = RunData.get_player_weapons(p)
	UpgradesGear.sync_gear(gear, emulator, weapons, RunData.get_player_items(p), items)
	if not resume.empty() and _gear_place(panel._resume_shop_control_focus, inventories).empty():
		# The game's way back from the stats page names no freed element.
		panel._resume_shop_control_focus = _sync._live_at(inventories[resume[0]], resume[1])
	if place.empty():
		return
	var now := _gear_place(element, inventories)
	var kept: bool = not now.empty() and now[0] == place[0] and now[2] == place[2]
	# The cursor went on with the weapon upgraded or combined under it (sync_inventory).
	var followed: bool = not in_popup and not now.empty() and emulator.focused_control == element
	if kept or followed:
		if in_popup:
			# Cancel puts the cursor back on the element holding this object.
			popup._item_data = element.item
			_sync.local.meca.retarget(old_item, element.item)
			_refresh_popup_buttons(popup, emulator)
		elif manager._elements_focused[p] == element:
			popup.display_element(element)  # what focusing it shows
		return
	if in_popup:
		# The view half of the game's "close the popup" handler: its item is gone.
		manager.reset_focus(p)
		shop._get_coop_player_container(p).on_hide_focused_inventory_popup()
	var target: Control = _sync._live_at(inventories[place[0]], place[1])
	if target == null and _sync.local.active and p == _sync.local.you:
		target = shop._get_default_focus_control(p)
	# Out of the popup the cursor is off already: sync_gear took it off the freed element.
	if emulator != null and target != null and target.is_visible_in_tree():
		emulator.focused_control = target
	elif emulator != null and in_popup:
		emulator.focused_control = null  # never left in a hidden popup


# [inventory, element index, what it shows] of a gear element, else [].
static func _gear_place(control, inventories: Array) -> Array:
	if not is_instance_valid(control) or control.is_queued_for_deletion():
		return []
	for i in inventories.size():
		if control.get_parent() == inventories[i] and control.item != null:
			return [i, control.get_index(), UpgradesGear.shows(control.item)]
	return []


# A popup kept open on its weapon shows the buttons for the run now (Combine once a second copy
# came, the recycle value). Not while it lists meca effects or another mod's menu (brotato:trade's
# player list, PopupView's together_menu): the game's refresh would close those. A cursor on a
# button that is hidden now goes to Cancel.
static func _refresh_popup_buttons(popup: Node, emulator) -> void:
	if popup.is_choosing_meca_upgrade():
		return
	if popup.has_method("together_menu") and popup.together_menu() != null:
		return
	popup._update_button_visibilities()
	var control = emulator.focused_control if emulator != null else null
	if is_instance_valid(control) and popup.is_a_parent_of(control) and not control.visible:
		emulator.focused_control = popup._cancel_button


# View state that is not this client's own: the other players' pages, and the "endless" toggle.
func _mirror_view(shop: Node, you: int, pages) -> void:
	for p in RunData.get_player_count():
		var panel = shop._get_coop_player_container(p)
		var page := _int_at(pages, p)
		# Clamped: the damage page may be off here (ui/damage_views.gd).
		var shown := int(min(page, panel.carousel._get_max_index()))
		if p != you and page >= 0 and panel.carousel.index != shown:
			panel.carousel.index = page
		var endless = panel.get("_endless_button")
		if endless != null and endless.visible and endless.pressed != RunData.is_endless_run:
			endless.set_pressed_no_signal(RunData.is_endless_run)


# The other players' open menus. Returns whether one changed (opening a popup moves the game's
# cursor to Cancel: the caller puts it back where the host has it). A waiting panel's popup opens
# after its turn's refresh, which would close one on an element it frees.
func _mirror_popups(shop: Node, you: int, body: Dictionary) -> bool:
	var changed := false
	for p in RunData.get_player_count():
		if p != you and not _queue.has(p):
			var view = _at(body.get("popups"), p)
			changed = _sync._apply_popup(shop, p, view, _list_at(body.get("mecas"), p)) or changed
	return changed


# values[index] when values is a list that long, else null (network data).
static func _at(values, index: int):
	if typeof(values) != TYPE_ARRAY or index < 0 or index >= values.size():
		return null
	return values[index]


static func _list_at(values, index: int) -> Array:
	var value = _at(values, index)
	return value if typeof(value) == TYPE_ARRAY else []


# values[index] when it is an int, else -1 (network data: seqs / pages may be missing).
static func _int_at(values, index: int) -> int:
	if typeof(values) != TYPE_ARRAY or index >= values.size():
		return -1
	return values[index] if typeof(values[index]) == TYPE_INT else -1
