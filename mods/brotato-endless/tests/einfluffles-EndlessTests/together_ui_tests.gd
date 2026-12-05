extends Reference
# The UI next to brotato:together (this process loads it): the host's player 1 changes the rules
# with Endless++ in the wave-20 shop and the run state goes out again; a client's copy of that
# shop shows the host's rules in the line and in the texts, its Endless++ does nothing, and so
# does the one in a client's character selection.

const Settings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const Together := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/together.gd")
const RulesLine := preload("res://mods-unpacked/einfluffles-BrotatoEndless/ui/rules_line.gd")
const TOGETHER_DIR := "res://mods-unpacked/einfluffles-BrotatoTogether/"
const ShopSync := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/shop_sync.gd")
const FAKE_PEER := 4646
const LOBBY := 99
const REMOTE := 1  # the client's own player
const HOST_RULES := {
	"harvesting": false, "piggy_bank": true, "drops": true, "crates_and_percent_damage": false
}
const CHANGED := {
	"harvesting": true, "piggy_bank": true, "drops": true, "crates_and_percent_damage": false
}
const CLIENT_OWN := {
	"harvesting": false, "piggy_bank": false, "drops": false, "crates_and_percent_damage": true
}

var _t: Node = null
var _sync: Node = null
var _transport: Node = null
var _saved_lobby := []


func run(t: Node):
	_t = t
	yield(t.get_tree(), "idle_frame")
	var together: Node = t.get_node_or_null(t.TOGETHER)
	t.check(together != null, "brotato:together is loaded (shards.txt: +brotato-together)")
	if together == null:
		return
	_sync = together.shop_sync
	_transport = together.session.transport
	_saved_lobby = [_transport.lobby_id, _transport.host_id]
	var input: Node = together.input_sync
	var saved_devices: Dictionary = input.devices.duplicate()
	var remembered := Settings.chosen()
	_sync.set_process(false)  # driven by hand (no Steam session)
	var body = yield(_host(input), "completed")
	if body is Dictionary:
		yield(_client_shop(body), "completed")
	yield(_client_menu(), "completed")
	_lobby(false, false)
	load(TOGETHER_DIR + "session/puppet.gd").set_active(false)
	input.devices = saved_devices
	_sync._host_shop = null
	_sync.set_process(true)
	Settings.remember(remembered)
	CoopService.clear_coop_players()
	RunData.reset()
	yield(t.open_scene(MenuData.title_screen_scene), "completed")


# A faked lobby: this machine as its host or as a client.
func _lobby(on: bool, host: bool) -> void:
	_transport.lobby_id = LOBBY if on else _saved_lobby[0]
	if not on:
		_transport.host_id = _saved_lobby[1]
	else:
		_transport.host_id = _transport.local_id if host else _transport.local_id + 1


func _host(input: Node):
	var device: int = load(TOGETHER_DIR + "sync/virtual_devices.gd").FIRST
	_t.run_of(2)
	CoopService.connected_players[REMOTE] = [device, CoopService.PlayerType.GAMEPAD_XBOX]
	input.devices[FAKE_PEER] = device
	RunData.current_wave = 19
	Settings._write_run(HOST_RULES)
	var shop: Node = yield(_t.open_shop(), "completed")
	_sync._host_shop = shop
	_sync._shop_id = 5
	_lobby(true, true)
	_t.check(Together.is_host() and Settings.can_change(), "the host's player 1 may change the rules")
	var cache = _sync.run_cache
	var args := ShopSync.shop_args(shop)
	cache.clear()
	cache.refresh(shop, args)
	_t.check(not cache.refresh(shop, args), "(the host's run state is sent)")

	var button: Button = shop._get_coop_player_container(0).endless_rules_button
	var emulator = Utils.get_focus_emulator(0, shop)
	emulator.focused_control = button
	yield(_t.tap("ui_accept", 0), "completed")
	_t.check(button.popup.visible, "the host's Endless++ opens")
	yield(_t.tap("ui_accept", 0), "completed")
	_t.check(_t.same(Settings.run_rules(), CHANGED), "player 1 turns Harvesting on")
	_t.check(cache.refresh(shop, args), "the run state goes out again with the change")
	var body: Dictionary = _sync.state_body(load(TOGETHER_DIR + "sync/state_stream.gd").RUN_SHOP)
	body["you"] = REMOTE
	_lobby(false, false)
	return body


func _client_shop(body: Dictionary):
	_lobby(true, false)
	Settings.remember(CLIENT_OWN)
	RunData.reset()
	Settings._write_run(CLIENT_OWN)
	_sync._client_shop_id = 0
	var stream: Node = _sync.state_stream
	var section: int = load(TOGETHER_DIR + "sync/state_stream.gd").RUN_SHOP
	stream.receive(bytes2var(var2bytes([section, stream._revs.get(section, 0), body]), false))
	_sync.panels.flush()
	yield(_sync, "shop_entered")
	yield(_t.frames(3), "completed")
	var shop: Node = _sync._client_shop
	_t.check(Together.is_client() and shop != null, "a client's copy of the wave-20 shop")
	if shop == null:
		return
	_t.check(_t.same(Settings.run_rules(), CHANGED), "the client's run has the host's rules")
	var panel: Node = shop._get_coop_player_container(0)
	var line: Label = panel.endless_rules_line
	var button: Button = panel.endless_rules_button
	_t.check(
		line.is_visible_in_tree() and line.text == RulesLine.text_for(Settings.switches(CHANGED)),
		"the line shows them (%s)" % line.text
	)
	_t.check(
		button.is_visible_in_tree() and button.disabled,
		"Endless++ is there, as on the host, but disabled"
	)
	button.emit_signal("pressed")
	FocusEmulatorSignal.emit(button, "pressed", 0)
	FocusEmulatorSignal.emit(button.popup, "id_pressed", 0, Settings.DROPS)
	_t.check(
		not button.popup.visible and _t.same(Settings.run_rules(), CHANGED)
		and _t.same(Settings.chosen(), CLIENT_OWN),
		"and opens nothing, changes nothing"
	)
	_t.check(not Settings.set_rules(CLIENT_OWN), "(set_rules refuses on a client)")

	RunData.is_endless_run = true
	var growth: String = "%d%%" % RunData.get_player_effect(Keys.harvesting_growth_hash, 0)
	_t.check(
		ItemService.get_stat_description_text(Keys.stat_harvesting_hash, 10, 0)
		== tr("BEN_INFO_POS_STAT_HARVESTING").replace("{0}", "10").replace("{1}", growth),
		"the client's Harvesting text goes by the host's rules"
	)
	var menu: Node = shop._pause_menu._main_menu
	menu.init(0)
	var pause_line: Label = menu.endless_rules_line
	_t.check(
		pause_line.visible and pause_line.text == line.text,
		"so does its pause menu's line in an endless run"
	)
	_lobby(false, false)


func _client_menu():
	_t.get_tree().paused = false
	CoopService.clear_coop_players()
	RunData.reset()
	_lobby(true, false)
	Settings.remember(CLIENT_OWN)
	var scene: Node = yield(_t.open_scene(MenuData.character_selection_scene), "completed")
	var button: Button = scene._run_options_panel.endless_rules_button
	_t.check(button.disabled, "a client's character selection: Endless++ disabled")
	button.emit_signal("pressed")
	FocusEmulatorSignal.emit(button.popup, "id_pressed", 0, Settings.HARVESTING)
	_t.check(
		not button.popup.visible and _t.same(Settings.chosen(), CLIENT_OWN),
		"a press opens nothing and changes nothing"
	)
	_lobby(false, false)
