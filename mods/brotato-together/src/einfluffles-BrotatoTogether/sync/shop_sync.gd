extends Node
# Co-op shop. Host: owns every decision and the RNG, and provides section RUN_SHOP while
# coop_shop.tscn runs. Client: loads the real shop through the game's resume path, so it shows the
# host's items without rolling; its own panel runs locally and sends intents (sync/shop_local.gd).

signal shop_entered

const Protocol := preload("res://mods-unpacked/einfluffles-BrotatoTogether/net/protocol.gd")
const StateStream := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/state_stream.gd"
)
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const VirtualDevices := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/virtual_devices.gd"
)
const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const SoundRelay := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/session/sound_relay.gd"
)
const PauseControl := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/pause_control.gd"
)
const ShopIntents := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/shop_intents.gd"
)
const ShopLocal := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/shop_local.gd")
const FocusTargets := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/ui/focus_targets.gd"
)
const MecaChoice := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/meca_choice.gd")
const ShopPanels := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/shop_panels.gd")
const ClientReport := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/client_report.gd"
)
const PopupView := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/popup_view.gd")
const RunCache := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_cache.gd")
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const LOG_NAME := "einfluffles-BrotatoTogether:ShopSync"
const SHOP_SCENE := "res://ui/menus/shop/coop_shop.tscn"
const CHECK_INTERVAL := 0.1
# A shop that never got ready must not block the next (also how long a state waits for it).
const LOADING_TIMEOUT_MSEC := 10000
const BLOCK_KEY := "shop"  # InputSync.blocked_by

var session: Node = null
var state_stream: Node = null
var input_sync: Node = null setget set_input_sync
var focus_sync: Node = null setget set_focus_sync
var local = ShopLocal.new()  # client: this client's own panel
var panels = ShopPanels.new(self)  # client: every panel, from the host's state
var run_cache = RunCache.new("shop")  # host: the shop's run state, serialized on change
var run_sender = null  # host: RunSender (sync/run_sender.gd), shared with UpgradesSync
var run_store = null  # client: RunStore (sync/run_store.gd), shared with UpgradesSync
var last_text := {}  # host: the last SHOP_TEXT sent

var _host_shop: Node = null
var _shop_id := 0
var _seq_shop_id := 0  # instance id of the shop the revisions belong to
var _seqs := []  # per player: bumped whenever the panel offers something new
var _seq_keys := []
var _mod_kinds := {}  # other mods' intent kinds: kind -> [target, method, revision]
var _view_bytes := 0  # the last body without its run (RunSender's counters)
# player -> [shop instance id, the last SHOP_FOCUS target of its client, where it was found last:
# [] or, for a gear element, [its row, its index among the live elements]]
var _reported := {}
# player -> [shop instance id, its client's open menu (PopupView), its client's steam id], kept
# on the host's copy until an intent of that player changes the panel or the client leaves
var _reported_popups := {}
var _popup_memo := {}  # PopupView.apply's, for the copy of each player's panel here

var _client_shop: Node = null
# When the puppet shop began to load. It starts far enough back to count as not loading.
var _loading_msec := -LOADING_TIMEOUT_MSEC
var _client_shop_id := 0
var _state := {}  # the run state RunData has, with the part ids it came from
var _run_ids := {}
var _state_keys := []
var _host_kinds := []  # other mods' intent kinds the host handles (its last state)


func setup(netplay_session: Node) -> void:
	session = netplay_session
	local.session = session
	session.connect("message", self, "_on_message")
	session.connect("peer_ready", self, "_on_peer_ready")
	session.connect("peer_removed", self, "_on_peer_removed")
	session.transport.connect("lobby_left", self, "_on_lobby_left")
	RunData.connect("stat_added", self, "_on_stat_added")
	var timeout_sec := LOADING_TIMEOUT_MSEC / 1000.0
	state_stream.register_provider(StateStream.RUN_SHOP, self, CHECK_INTERVAL, true)
	state_stream.register_handler(StateStream.RUN_SHOP, self, timeout_sec)
	state_stream.register_handler(StateStream.PAUSE_SHOP, self, timeout_sec)


func set_input_sync(node: Node) -> void:
	input_sync = node
	local.input_sync = node


func set_focus_sync(node: Node) -> void:
	focus_sync = node
	local.focus_sync = node


func _ready() -> void:
	pause_mode = PAUSE_MODE_PROCESS


func is_in_shop() -> bool:
	return _client_shop != null and is_instance_valid(_client_shop)


func _process(_delta: float) -> void:
	local.process()
	panels.process()  # client: one waiting panel per frame
	var scene := get_tree().current_scene
	if not session.is_host() or scene == null or scene.filename != SHOP_SCENE:
		_host_shop = null
		_block_remote_buttons(false)
		return
	if scene != _host_shop:
		_host_shop = scene
		_shop_id += 1  # part of the state key: the new shop goes out at the next check
		_reported_popups = {}
		_popup_memo = {}
	# Paused, the host's menu is in charge and the shop takes no input.
	_block_remote_buttons(not get_tree().paused)
	_keep_reported_popups()


# For other mods: a decision of their own on a player's shop panel (a button they add).
# Host: register_intent(kind, target, method). method(shop, player, slot, id, arg) -> bool runs
#   for a remote player's press with the checks every intent gets (the sender's own player, its
#   panel's revision, not paused) and returns whether it changed the run; the state then goes
#   out like after the game's own decisions. Local players' presses never come here.
# Client: the run is the host's, so the mod changes nothing in a puppet shop (is_puppet_shop).
#   It sends the press of this client's own player (send_intent) when the host has the kind
#   (host_handles), and the result arrives with the host's next state.


# kind: namespaced by the mod ("trade.item"); slot, id and arg are the mod's to define.
# revision false: the press skips the panel revision (its slot and id name its target and its
# handler checks everything again), so a second press sent before the host's answer counts too.
func register_intent(kind: String, target: Object, method: String, revision := true) -> bool:
	if kind == "" or kind in ShopIntents.OWN_KINDS or target == null:
		return false
	_mod_kinds[kind] = [target, method, revision]
	return true


func is_puppet_shop(shop: Node) -> bool:
	return Puppet.is_active() and is_instance_valid(shop) and shop.filename == SHOP_SCENE


func host_handles(kind: String) -> bool:
	return kind in _host_kinds


func own_player() -> int:
	return local.you if local.active else -1


# False: not sent (not this client's own panel, or the host does not know the kind).
func send_intent(shop: Node, player: int, kind: String, slot: int, id: String, arg: int) -> bool:
	if shop != _client_shop or player != own_player() or not host_handles(kind):
		return false
	return local.send_mod_intent(kind, slot, id, arg)


func _on_message(steam_id: int, msg_type: int, body) -> void:
	match msg_type:
		Protocol.Msg.SHOP_INTENT:
			var shop = _host_shop_for(body)
			if shop != null:
				host_apply_intent(shop, _player_index_of(steam_id), body)
		Protocol.Msg.SHOP_TEXT:
			if session.is_client() and steam_id == session.transport.host_id:
				client_show_text(body)
		Protocol.Msg.SHOP_FOCUS:
			var shop = _host_shop_for(body)
			var p := _player_index_of(steam_id)
			if shop != null and p >= 0 and p < RunData.get_player_count():
				var popup = body.get("popup")
				host_apply_focus(shop, p, body.get("page"), body.get("target"), popup, steam_id)


# popup: the client's open menu (PopupView), shown on the host's copy before the cursor goes
# into it. The page first, as on the level-up panels: the popup's element shows only on it.
func host_apply_focus(shop: Node, p: int, page, target, popup = [], steam_id := 0) -> void:
	if not FocusTargets.is_valid(target):
		target = []  # network data: checked before it is compared (var2str) or kept
	var old = _reported.get(p)
	var same: bool = old != null and old[0] == shop.get_instance_id() and _same(old[1], target)
	_reported[p] = [shop.get_instance_id(), target, old[2] if same else []]
	_reported_control(shop, p)  # notes where it is
	_reported_popups[p] = [shop.get_instance_id(), popup, steam_id]
	ShopIntents.apply_page(shop, p, page)
	_apply_popup(shop, p, popup, null)
	ShopIntents.apply_focus(shop, p, page, target)


# The host's copy closes a remote player's popup on its own (a gear rebuild): open again what
# that player's client still has open.
func _keep_reported_popups() -> void:
	for p in _reported_popups:
		var reported: Array = _reported_popups[p]
		if reported[0] != _host_shop.get_instance_id():
			continue
		if p < RunData.get_player_count() and _apply_popup(_host_shop, p, reported[1], null):
			var control := _reported_control(_host_shop, p)
			var emulator = Utils.get_focus_emulator(p, _host_shop)
			if control != null and emulator != null and emulator.focused_control != control:
				emulator.focused_control = control


# A client that left keeps no popup open on the host's copy.
func _on_peer_removed(steam_id: int) -> void:
	for p in _reported_popups.keys():
		var reported: Array = _reported_popups[p]
		if reported[2] != steam_id:
			continue
		_reported_popups.erase(p)
		var shop := _host_shop
		if is_instance_valid(shop) and shop.get_instance_id() == reported[0]:
			if p < RunData.get_player_count():
				_apply_popup(shop, p, [], null)


func _apply_popup(shop: Node, p: int, view, rolls) -> bool:
	var manager: Node = shop._popup_manager
	var popup: Node = shop._get_item_popup(p)
	var panel: Node = shop._get_coop_player_container(p)
	var started := OS.get_ticks_usec()
	var changed: bool = PopupView.apply(shop, manager, popup, panel, p, view, rolls, _popup_memo)
	ClientReport.stage(ClientReport.Stage.POPUPS, OS.get_ticks_usec() - started)
	return changed


# A reroll that gives a stat (bone dice) floats its icon and number over the player's reroll
# button, on the host only. BaseShop._on_RerollButton_pressed calls RunData.add_stat before it
# counts the reroll, so the gain is sent when that player's reroll count rose within the frame.
func _on_stat_added(stat, value, _db_mod, p) -> void:
	if _host_shop == null or not is_instance_valid(_host_shop):
		return
	if typeof(stat) != TYPE_INT or typeof(p) != TYPE_INT:
		return
	var rerolls: Array = _host_shop._reroll_count
	if p >= 0 and p < rerolls.size():
		var shop_id := _host_shop.get_instance_id()
		call_deferred("_send_reroll_text", shop_id, p, stat, int(value), rerolls[p])


func _send_reroll_text(shop_id: int, p: int, stat: int, value: int, rerolls_before: int) -> void:
	if not is_instance_valid(_host_shop) or _host_shop.get_instance_id() != shop_id:
		return
	if _host_shop._reroll_count[p] <= rerolls_before:
		return
	last_text = {"shop_id": _shop_id, "player": p, "stat": stat, "value": value}
	if session.is_host():
		session.broadcast_reliable(Protocol.Msg.SHOP_TEXT, last_text)


# Section RUN_SHOP. The key is the run state's revision plus everything else the body and the
# per-peer part are built from.
func state_key(_section: int) -> String:
	if _host_shop == null or not is_instance_valid(_host_shop):
		run_sender.close(run_cache)
		return ""
	if _host_shop != get_tree().current_scene:
		run_sender.close(run_cache)
		return ""
	run_cache.title = "Shop %d" % RunData.current_wave
	run_cache.refresh(_host_shop, shop_args(_host_shop))
	var parts := _shop_parts()
	var rest := [
		_shop_id, parts.slots, parts.locks, parts.go, parts.seqs, parts.pages, parts.mecas,
		parts.popups, _yous(), CoopService.bt_slot_colors, _kinds(),
	]
	return str(run_cache.rev) + var2str(rest)


# Body: shop_id, run (the run state incl. the shop's own save data, in parts: sync/run_parts.gd;
# every part here, state_patch narrows it to what the peer lacks) and per player:
#   slots: which slot nodes are active; locks: the lock per slot; go: the Go flag
#   seqs: the panel revision; pages: the carousel page
#   mecas: the meca upgrade rolls its item popup remembers (MecaChoice.entries)
#   popups: its open menu (PopupView)
# plus colors (palette index per slot), kinds (other mods' intent kinds the host handles) and,
# per peer, you (which player it is, -1: none).
func state_body(_section: int) -> Dictionary:
	run_cache.refresh(_host_shop, shop_args(_host_shop))
	run_sender.offer(run_cache)
	var parts := _shop_parts()
	var body := {
		"shop_id": _shop_id,
		"slots": parts.slots,
		"locks": parts.locks,
		"go": parts.go,
		"seqs": parts.seqs,
		"pages": parts.pages,
		"mecas": parts.mecas,
		"popups": parts.popups,
		"colors": CoopService.bt_slot_colors.duplicate(),
		"kinds": _kinds(),
	}
	_view_bytes = var2bytes(body).size()
	body["run"] = run_cache.all()
	return body


func _kinds() -> Array:
	var kinds := _mod_kinds.keys()
	kinds.sort()
	return kinds


func state_patch(_section: int, steam_id: int) -> Dictionary:
	return {"you": _player_index_of(steam_id), "run": run_sender.run_for(steam_id)}


func state_sent(_section: int, steam_id: int) -> void:
	run_sender.commit(steam_id, _view_bytes)


func _yous() -> Array:
	var yous := []
	for steam_id in session.peers:
		yous.append([steam_id, _player_index_of(steam_id)])
	return yous


# BaseShop.save_run_state's arguments: the shop's own part of the run state and of run_cache's
# fingerprint (RunCache.fingerprint has the shared part and what moves it).
static func shop_args(shop: Node) -> Array:
	return [
		shop._shop_items,
		shop._reroll_count,
		shop._paid_reroll_count,
		shop._initial_free_rerolls,
		shop._free_rerolls,
		shop._item_steals,
	]


func _shop_parts() -> Dictionary:
	var shop := _host_shop
	_update_seqs(shop)
	var slots := []
	var locks := []
	var pages := []
	var mecas := []
	var popups := []
	for p in RunData.get_player_count():
		var popup = shop._get_item_popup(p)
		mecas.append(MecaChoice.entries(popup, p))
		var panel = shop._get_coop_player_container(p)
		popups.append(PopupView.describe(shop, shop._popup_manager, popup, panel, p))
		var active := []
		var locked := []
		for node in shop._get_shop_items_container(p)._shop_items:
			active.append(node.active)
			locked.append(node.active and node.locked)
		slots.append(active)
		locks.append(locked)
		pages.append(shop._get_coop_player_container(p).carousel.index)
	return {
		"slots": slots,
		"locks": locks,
		"go": shop._player_pressed_go_button.duplicate(),
		"seqs": _seqs.duplicate(),
		"pages": pages,
		"mecas": mecas,
		"popups": popups,
	}


# A (re)joining peer gets every part of the true run state (see UpgradesSync._on_peer_ready).
func _on_peer_ready(steam_id: int) -> void:
	run_cache.force()
	run_sender.forget(steam_id)


# Returns whether the game's code ran for the intent.
func host_apply_intent(shop: Node, p: int, msg: Dictionary) -> bool:
	# Paused: the game ignores the shop's buttons too (the pause menu covers them).
	if p < 0 or p >= RunData.get_player_count() or get_tree().paused:
		return false
	_update_seqs(shop)
	var result: int = ShopIntents.apply(shop, p, msg, _seqs[p], _mod_kinds)
	if result == ShopIntents.DROPPED:
		return false
	if result == ShopIntents.CHANGED:
		# A second press made on the same panel is stale, whatever this one turns out to do.
		_seqs[p] += 1
	# The game's handler closes the popup itself; the client's next report says what is open.
	_reported_popups.erase(p)
	# The game connects Buy and Steal deferred: they run at the end of this frame, so the stream
	# holds its check until the next one, which serializes the run whatever the fingerprint says.
	run_cache.force(1)
	state_stream.flush(StateStream.RUN_SHOP, true)
	call_deferred("_settle_host_cursor", shop, p)
	return true


# After the game's deferred grab_focus calls and before the deletion they target: a
# FocusEmulator must never keep a freed control. The cursor goes back where the client last
# reported it (the client reports it only when it moves).
func _settle_host_cursor(shop: Node, p: int) -> void:
	if not is_instance_valid(shop) or not shop.is_inside_tree():
		return
	var emulator = Utils.get_focus_emulator(p, shop)
	if emulator == null:
		return
	var reported := _reported_control(shop, p)
	if reported != null:
		if emulator.focused_control != reported:
			emulator.focused_control = reported
		return
	var control = emulator.focused_control
	if control != null and is_instance_valid(control) and control.is_queued_for_deletion():
		emulator.focused_control = shop._get_default_focus_control(p)


# What player p's client last reported its cursor on, if a cursor can rest there now (not a
# slot just bought). A gear element is found by its item wherever it is now (the client's rows
# can be older than these). Once that item is gone (recycled, combined) it is the element at its
# last place, where the client's own cursor goes when the host's state takes the item there
# (_refresh_gear).
func _reported_control(shop: Node, p: int) -> Control:
	var reported = _reported.get(p)
	if reported == null or reported[0] != shop.get_instance_id():
		return null
	var control = FocusTargets.resolve(reported[1], shop, p)
	if control != null and FocusTargets.item_key(control) != "":
		reported[2] = [control.get_parent(), _live_index(control)]
	elif control == null and not reported[2].empty() and is_instance_valid(reported[2][0]):
		control = _live_at(reported[2][0], reported[2][1])
	if not (control is Control) or not control.is_visible_in_tree():
		return null
	if control.focus_mode != Control.FOCUS_ALL or (control is BaseButton and control.disabled):
		return null
	return control


func _host_shop_for(msg):
	if not session.is_host() or typeof(msg) != TYPE_DICTIONARY:
		return null
	if _host_shop == null or not is_instance_valid(_host_shop):
		return null
	return _host_shop if msg.get("shop_id") == _shop_id else null


func _update_seqs(shop: Node) -> void:
	if shop.get_instance_id() != _seq_shop_id:
		_seq_shop_id = shop.get_instance_id()
		_seqs = []
		_seq_keys = []
	for p in RunData.get_player_count():
		if p >= _seqs.size():
			_seqs.append(0)
			_seq_keys.append("")
		var key: String = ShopIntents.revision_key(shop, p)
		if key != _seq_keys[p]:
			_seq_keys[p] = key
			_seqs[p] += 1


# While the shop runs on the clients themselves, a remote button must not also press the host's
# copy of that player's panel. A client's pause opens its own menu (PauseControl), not the host's.
func _block_remote_buttons(block: bool) -> void:
	if input_sync == null:
		return
	if block:
		input_sync.blocked_by[BLOCK_KEY] = (1 << VirtualDevices.BUTTON_ACTIONS.size()) - 1
	else:
		input_sync.blocked_by.erase(BLOCK_KEY)


func _player_index_of(steam_id: int) -> int:
	var device = input_sync.devices.get(steam_id) if input_sync != null else null
	if device == null:
		return -1
	for i in CoopService.connected_players.size():
		if CoopService.connected_players[i][0] == device:
			return i
	return -1


# SHOP_TEXT: the game's own floating text where BaseShop puts it (the co-op place: the right end
# of the player's reroll button). Its sound is the host's (UI_SOUNDS).
func client_show_text(body) -> bool:
	if typeof(body) != TYPE_DICTIONARY or not is_in_shop():
		return false
	var p = body.get("player")
	var stat = body.get("stat")
	var value = body.get("value")
	if body.get("shop_id") != _client_shop_id or typeof(p) != TYPE_INT:
		return false
	if typeof(stat) != TYPE_INT or typeof(value) != TYPE_INT or value == 0:
		return false
	if p < 0 or p >= RunData.get_player_count() or not Utils.is_stat_key(stat):
		return false
	var button: Control = _client_shop._get_reroll_button(p)
	var position: Vector2 = button.rect_global_position + Vector2(button.rect_size.x - 80, 0)
	_client_shop._floating_text_manager.stat_added(stat, value, 0, position, [], [])
	return true


func accept_state(section: int, body, _revision: int) -> void:
	if section == StateStream.RUN_SHOP and typeof(body) == TYPE_DICTIONARY:
		run_store.take(body.get("run"), "shop")


# RUN_SHOP (the shop) and PAUSE_SHOP (the host's pause). False: the shop is still loading, and
# _on_shop_ready retries the pending body.
func apply_state(section: int, body, _revision: int) -> bool:
	if section == StateStream.PAUSE_SHOP:
		return _apply_pause(body)
	if typeof(body) != TYPE_DICTIONARY:
		return true
	if typeof(body.get("shop_id")) != TYPE_INT or typeof(body.get("slots")) != TYPE_ARRAY:
		return true
	if typeof(body.get("go")) != TYPE_ARRAY:
		return true
	# A second state for the shop that is still loading (both arrived in one frame after a
	# hitch) must not enter it again: the second scene would have no hook and roll its own items.
	if body.shop_id == _client_shop_id and _is_loading():
		return false
	var entering: bool = body.shop_id != _client_shop_id or not is_in_shop()
	var ids = run_store.ids_for(body.get("run"))
	# The parts RunData already has (only a Go flag, a page or a revision changed, or a resync):
	# nothing to rebuild.
	var run_changed: bool = entering or _state.empty() or not RunParts.same_ids(ids, _run_ids)
	if run_changed:
		var state: Dictionary = run_store.timed_state(ids)
		if not state.empty() and state.get("has_run_state", false):
			_state = state
			_run_ids = ids
			var raws: Dictionary = run_store.raws({"c": ids.get("c"), "s": ids.get("s")})
			_state_keys = player_keys(ids, raws.c, raws.s)
		elif not entering and not _state.empty() and run_store.has_unreadable(ids):
			run_changed = false  # an unreadable part (logged by the store): the shop's run stays
		else:
			ModLoaderLog.warning("Shop state without a complete run state; dropped", LOG_NAME)
			return true
	if entering:
		_client_shop_id = body.shop_id
		_enter_shop(_state)
		return false  # the whole body once the shop is ready
	panels._apply_body(_client_shop, body, run_changed)
	return true


func _is_loading() -> bool:
	return OS.get_ticks_msec() - _loading_msec < LOADING_TIMEOUT_MSEC


# While the host is paused its pause menu is in charge: the own panel is off. That holds from
# the moment the body arrives, also while a shop loads: only the banner waits for that shop.
func _apply_pause(body) -> bool:
	if typeof(body) != TYPE_ARRAY or body.size() != 3:
		return true
	if typeof(body[1]) != TYPE_STRING or typeof(body[2]) != TYPE_INT:
		return true
	var paused := bool(body[0])
	local.set_paused(paused)
	if _is_loading():
		return false
	if is_in_shop():
		var line := PauseControl.banner_line(body[1], body[2], session.transport.local_id)
		PauseControl.show_banner(_client_shop, paused, line)
	return true


# The host left the shop (also from its pause menu): no pause of that shop may carry over to
# the next one.
func clear_state(section: int) -> void:
	if section == StateStream.PAUSE_SHOP:
		local.set_paused(false)
		if is_in_shop():
			PauseControl.show_banner(_client_shop, false, [])


# Per player, what of the sent run state its panel is built from: its run parts' ids (data: the
# "p" and "g" parts, gear: "g") and a hash of its offered items. common, shop: the "c" and "s"
# parts as parsed (the player count, the offered items). A panel is only rebuilt when its part
# differs from what it shows.
static func player_keys(ids: Dictionary, common, shop) -> Array:
	var keys := []
	var raw: Dictionary = common if typeof(common) == TYPE_DICTIONARY else {}
	var offers: Dictionary = shop if typeof(shop) == TYPE_DICTIONARY else {}
	var count = raw.get("players_data")
	if typeof(count) != TYPE_INT and typeof(count) != TYPE_REAL:
		return keys
	for p in int(count):
		var gear = ids.get("g%d" % p)
		var offered := [
			ShopPanels._at(offers.get("shop_items"), p), ShopPanels._at(offers.get("item_steals"), p)
		]
		keys.append({"data": [ids.get("p%d" % p), gear], "gear": gear, "items": hash(offered)})
	return keys


func _enter_shop(state: Dictionary) -> void:
	Puppet.set_active(true)
	_client_shop = null
	panels.clear()
	RunStateCodec.apply(state)
	# The game's "continue run in shop" path: BaseShop._ready takes items/rerolls from here.
	ProgressData.saved_run_state = state
	RunData.resumed_from_state_in_shop = true
	RunData.shop_effects_checked = true  # anvil/destroy effects already ran on the host
	VirtualDevices.fill_puppet_slots(RunData.get_player_count())
	get_tree().paused = false
	if not get_tree().is_connected("node_added", self, "_on_node_added"):
		get_tree().connect("node_added", self, "_on_node_added")
	_loading_msec = OS.get_ticks_msec()
	if get_tree().change_scene(SHOP_SCENE) != OK:
		_loading_msec = -LOADING_TIMEOUT_MSEC
		ModLoaderLog.error("Could not load the shop scene", LOG_NAME)


# Muted from node_added (not ready), so sounds from the shop's own _ready are covered too.
func _on_node_added(node: Node) -> void:
	if Puppet.is_active() and node.filename == SHOP_SCENE:
		node.connect("ready", self, "_on_shop_ready", [node], CONNECT_ONESHOT)
		SoundRelay.set_muted(true)
		node.connect("tree_exited", self, "_on_puppet_shop_exited", [node], CONNECT_ONESHOT)


# The old scene leaves the tree before the next one is added, so this never undoes the battle's
# mute (BattleClient mutes when main.tscn is ready).
func _on_puppet_shop_exited(shop: Node) -> void:
	SoundRelay.set_muted(false)
	local.leave(shop)
	if shop == _client_shop:
		_client_shop = null
		panels.clear()  # nothing waits for a shop that is gone


# Also on the way out of a closing game, after the tree let go of this node: nothing to stop.
func _stop_watching_scenes() -> void:
	if not is_inside_tree():
		return
	if get_tree().is_connected("node_added", self, "_on_node_added"):
		get_tree().disconnect("node_added", self, "_on_node_added")


func _on_shop_ready(shop: Node) -> void:
	_stop_watching_scenes()
	_loading_msec = -LOADING_TIMEOUT_MSEC
	_client_shop = shop
	panels.clear()
	_popup_memo = {}
	# Leaving the shop would roll curses on locked items locally; the host decides those.
	if shop.is_connected("tree_exited", shop, "_on_tree_exited"):
		shop.disconnect("tree_exited", shop, "_on_tree_exited")
	PauseControl.disable_local_pause(shop)
	state_stream.retry()  # the state that entered it, or a newer one that came meanwhile
	emit_signal("shop_entered")


static func _live_index(control: Node) -> int:
	var index := 0
	for sibling in control.get_parent().get_children():
		if sibling == control:
			break
		if not sibling.is_queued_for_deletion():
			index += 1
	return index


# The live element at index in inventory (the last one if there are fewer), null when it has none.
static func _live_at(inventory: Node, index: int):
	var live := []
	for child in inventory.get_children():
		if not child.is_queued_for_deletion():
			live.append(child)
	return live[int(min(index, live.size() - 1))] if not live.empty() else null


func _on_lobby_left() -> void:
	_stop_watching_scenes()
	_loading_msec = -LOADING_TIMEOUT_MSEC
	_block_remote_buttons(false)
	run_cache.clear()
	local.stop("lobby left")
	local.set_paused(false)
	_client_shop = null
	_client_shop_id = 0
	_state = {}
	_run_ids = {}
	_state_keys = []
	panels.clear()
	_host_kinds = []
	_reported_popups = {}
	_popup_memo = {}


# Network data, compared by value (Dictionaries compare by reference in Godot 3).
static func _same(a, b) -> bool:
	return typeof(a) == typeof(b) and var2str(a) == var2str(b)
