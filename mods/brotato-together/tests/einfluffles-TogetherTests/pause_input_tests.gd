extends Reference
# Remote input edges (press counters, timeouts, pause), menu echo, the client's own aim
# preference, pause-menu ownership and absent players.

const VirtualDevices := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/virtual_devices.gd"
)
const LocalAim := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/local_aim.gd")
const PauseControl := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/pause_control.gd"
)
const PressCounter := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/press_counter.gd"
)
const AbsentPlayers := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/absent_players.gd"
)
const FAKE_PEER := 4242
const DEVICE := VirtualDevices.FIRST
const ACCEPT := 1  # bit of ui_accept; its counter is bits 0..3
const PAUSE := 1 << VirtualDevices.PAUSE_INDEX
const PAUSE_ONE := 1 << (4 * VirtualDevices.PAUSE_INDEX)  # one press on the pause counter
const LEFT_INDEX := 6

var t: Node
var together: Node
var input_sync: Node
var _probe: Node = null
var _seq := 1000


# Records the virtual device's action events.
class Probe:
	extends Node
	var suffix := ""
	var events := []

	func _input(event: InputEvent) -> void:
		if event is InputEventAction and event.action.ends_with(suffix):
			events.append([event.action.trim_suffix(suffix), event.pressed])


func _init(test_mod: Node, mod: Node) -> void:
	t = test_mod
	together = mod
	input_sync = mod.input_sync


func run():
	yield(t.get_tree(), "idle_frame")
	_probe = Probe.new()
	_probe.suffix = "_%s" % DEVICE
	t.get_tree().root.add_child(_probe)  # last child: sees input events first
	_test_edges()
	_test_pause_edges()
	_test_echo()
	_test_dropped_while_host_paused()
	_test_echo_directions_released()
	yield(_test_resting_sticks(), "completed")
	_probe.queue_free()
	yield(_test_aim(), "completed")
	yield(_test_pause_menu(), "completed")
	yield(_test_absent_panels(), "completed")
	yield(_test_absent_shop(), "completed")


func _send(held: int, counts: int, flags := 0) -> void:
	_seq += 1
	input_sync._apply_input(
		FAKE_PEER, [_seq, Vector2.ZERO, Vector2.ZERO, held, counts, flags, PoolVector2Array(), 0]
	)
	Input.flush_buffered_events()


func _restart_peer() -> void:
	input_sync._remote.erase(FAKE_PEER)
	input_sync.devices[FAKE_PEER] = DEVICE
	VirtualDevices.release_all(DEVICE)
	Input.flush_buffered_events()


func _take_events() -> Array:
	var events: Array = _probe.events
	_probe.events = []
	return events


func _accept_down() -> bool:
	return Input.is_action_pressed("ui_accept_%s" % DEVICE)


func _time_out() -> void:
	input_sync._remote[FAKE_PEER].last_msec = 0
	input_sync._release_timed_out()
	Input.flush_buffered_events()


func _test_edges() -> void:
	_restart_peer()
	_send(ACCEPT, 4)
	t._check(not _accept_down(), "held at (re)join: no press without a counted edge")
	_send(0, 4)
	_send(ACCEPT, 5)
	t._check(_accept_down(), "counted press")
	_take_events()
	_time_out()
	t._check(not _accept_down(), "timeout releases a held button")
	_send(ACCEPT, 5)
	t._check(
		not _accept_down() and _take_events() == [["ui_accept", false]],
		"still held after timeout: no second press"
	)
	_send(0, 5)
	_send(ACCEPT, 6)
	t._check(_accept_down(), "press after release counts again")
	_send(0, 6)
	_take_events()
	_send(0, 7)  # press and release both fell into a loss burst
	var events := _take_events()
	t._check(
		events == [["ui_accept", true], ["ui_accept", false]] and not _accept_down(),
		"lost tap replayed once %s" % [events]
	)


func _test_pause_edges() -> void:
	_restart_peer()
	_send(0, 0)
	_take_events()
	_send(PAUSE, PAUSE_ONE)
	t._check(not Input.is_action_pressed("ui_pause_%s" % DEVICE), "pause never held on host")
	_time_out()
	t._check(_take_events().empty(), "timeout doesn't synthesize a pause")
	_send(0, PAUSE_ONE)
	var events := _take_events()
	t._check(
		events == [["ui_pause", true], ["ui_pause", false]],
		"pause delivered on the client's release %s" % [events]
	)
	_send(0, 2 * PAUSE_ONE)
	t._check(_take_events().size() == 2, "lost pause tap delivered")
	_send(0, 2 * PAUSE_ONE)
	t._check(_take_events().empty(), "no repeat without a new press")


func _test_echo() -> void:
	_restart_peer()
	_send(0, 0)
	var left := 1 << LEFT_INDEX
	_send(left, 1 << (4 * LEFT_INDEX))
	_take_events()
	var buttons = input_sync._remote[FAKE_PEER].buttons
	var echoes := []
	for step in [[0.0, true], [0.2, true], [0.15, true], [0.1, true], [0.1, false], [0.35, true]]:
		buttons.process_echo(step[0], step[1])
		Input.flush_buffered_events()
		echoes.append(_take_events().size())
	t._check(echoes == [0, 0, 1, 1, 0, 0], "held direction repeats like pad echo %s" % [echoes])
	_send(0, 1 << (4 * LEFT_INDEX))
	buttons.process_echo(1.0, true)
	Input.flush_buffered_events()
	t._check(_take_events() == [["ui_left", false]], "released direction stops repeating")


# InputService's echo presses ui_* with action events and never releases them; outside client mode
# (own menus, before joining) every direction the stick moved stays pressed in Input. Past bug: a
# client's cursor on the host's character selection ran left and down by itself.
func _test_echo_directions_released() -> void:
	var transport: Node = together.transport
	var saved := [transport.lobby_id, transport.host_id, VirtualDevices.is_client_mode()]
	VirtualDevices.set_client_mode(false)
	for action in ["ui_left", "ui_down"]:  # as InputService._emulate_action, no device assigned
		var echo := InputEventAction.new()
		echo.action = action
		echo.pressed = true
		Input.parse_input_event(echo)
	Input.flush_buffered_events()
	var stuck := Input.is_action_pressed("ui_left") and Input.is_action_pressed("ui_down")
	transport.lobby_id = 99  # this machine joins as a client (no frame passes meanwhile)
	transport.host_id = FAKE_PEER + 1  # not a ready peer: nothing is sent
	input_sync._physics_process(0.0)
	var held: int = input_sync.local_buttons()
	transport.lobby_id = saved[0]
	transport.host_id = saved[1]
	VirtualDevices.set_client_mode(saved[2])
	t._check(
		stuck and held & _nav_mask() == 0,
		"menu echo directions left pressed before joining hold nothing for the host (%d)" % held
	)
	_release_nav()


# The left stick as menu directions: an axis counts once it has rested in the deadzone since its
# pad connected, and only on pads the game reads (0..7).
func _test_resting_sticks():
	var tree: SceneTree = t.get_tree()
	var echo_on: bool = InputService.is_processing()
	var using_gamepad: bool = InputService.using_gamepad  # the test pads' motion sets it
	var mouse_mode := Input.get_mouse_mode()
	var wheel := 4  # x at -1 by itself
	var pedals := 5  # y at +1 by itself
	var pad := 6  # a normal pad
	var far := 12  # beyond InputService.MAX_DEVICE_COUNT
	for device in [wheel, pedals, pad, far]:
		Input.joy_connection_changed(device, true, "Test pad %d" % device, "testguid%d" % device)
	yield(tree, "idle_frame")  # the engine emits joy_connection_changed deferred
	yield(tree, "idle_frame")
	InputService.set_process(false)  # its own menu echo would press ui_* for the test pads
	_motion(wheel, JOY_AXIS_0, -1.0)  # the first readings, right after connecting
	_motion(pedals, JOY_AXIS_1, 1.0)
	yield(tree.create_timer(0.15), "timeout")  # PadSticks.SETTLE_MSEC
	_release_nav()
	t._check(
		input_sync.local_buttons() & _nav_mask() == 0,
		"sticks at an end since their pad connected hold no direction"
	)
	_motion(pad, JOY_AXIS_1, 0.0)
	var centred: int = input_sync.local_buttons() & _nav_mask()
	_motion(pad, JOY_AXIS_1, 0.9)
	var down: int = input_sync.local_buttons() & _nav_mask()
	var still: int = input_sync.local_buttons() & _nav_mask()
	t._check(
		centred == 0 and down == _nav_bit("ui_down") and still == down,
		"a centred pad navigates at once and holds while pushed (%d, %d, %d)" % [centred, down, still]
	)
	_motion(pad, JOY_AXIS_1, 0.0)
	_motion(far, JOY_AXIS_0, 0.0)
	input_sync.local_buttons()
	_motion(far, JOY_AXIS_0, -1.0)
	t._check(
		input_sync.local_buttons() & _nav_mask() == 0,
		"a pad the game does not read (device %d) navigates nothing" % far
	)
	_motion(far, JOY_AXIS_0, 0.0)
	_motion(wheel, JOY_AXIS_0, 0.0)
	input_sync.local_buttons()
	_motion(wheel, JOY_AXIS_0, -1.0)
	var left: int = input_sync.local_buttons() & _nav_mask()
	t._check(left == _nav_bit("ui_left"), "a stick that rested once navigates (%d)" % left)
	_motion(wheel, JOY_AXIS_0, 0.0)
	_motion(pedals, JOY_AXIS_1, 0.0)  # the game's echo runs for a frame or two now
	Input.joy_connection_changed(wheel, false, "", "")
	Input.joy_connection_changed(wheel, true, "Test pad %d" % wheel, "testguid%d" % wheel)
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	InputService.set_process(false)
	input_sync.local_buttons()  # read 0 before the pad's first reading: not a rest
	_motion(wheel, JOY_AXIS_0, -1.0)
	yield(tree.create_timer(0.15), "timeout")
	var again: int = input_sync.local_buttons() & _nav_mask()
	t._check(again == 0, "a reconnected pad's axis has to rest again (%d)" % again)
	for device in [wheel, pedals, pad, far]:
		_motion(device, JOY_AXIS_0, 0.0)
		_motion(device, JOY_AXIS_1, 0.0)
		Input.joy_connection_changed(device, false, "", "")
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	InputService.set_process(echo_on)
	InputService.using_gamepad = using_gamepad
	Input.set_mouse_mode(mouse_mode)
	_release_nav()


func _motion(device: int, axis: int, value: float) -> void:
	var motion := InputEventJoypadMotion.new()
	motion.device = device
	motion.axis = axis
	motion.axis_value = value
	Input.parse_input_event(motion)
	Input.flush_buffered_events()


static func _nav_bit(action: String) -> int:
	return 1 << VirtualDevices.BUTTON_ACTIONS.find(action)


static func _nav_mask() -> int:
	var mask := 0
	for i in VirtualDevices.NAV_INDICES:
		mask |= 1 << i
	return mask


static func _release_nav() -> void:
	for i in VirtualDevices.NAV_INDICES:
		Input.action_release(VirtualDevices.BUTTON_ACTIONS[i])


func _test_aim():
	var saved: Dictionary = ProgressData.settings.duplicate()
	_restart_peer()
	CoopService.connected_players.clear()
	CoopService.connected_players.push_back([6, CoopService.PlayerType.GAMEPAD_XBOX])
	CoopService.connected_players.push_back([DEVICE, CoopService.PlayerType.GAMEPAD_XBOX])
	ProgressData.settings.manual_aim = true
	ProgressData.settings.manual_aim_on_mouse_press = false
	yield(t.get_tree(), "idle_frame")  # Utils caches is_manual_aim per frame
	_send(0, 0, 0)
	t._check(Utils.is_manual_aim(0), "local pad player follows the host's manual aim")
	t._check(not Utils.is_manual_aim(1), "remote auto-aim player stays auto with host manual")
	ProgressData.settings.manual_aim = false
	_send(0, 0, LocalAim.FLAG_MANUAL)
	t._check(Utils.is_manual_aim(1), "remote manual-aim player is manual with host auto")

	var own := Node2D.new()
	t.get_tree().root.add_child(own)
	own.global_position = Vector2(5000, 5000)
	ProgressData.settings.manual_aim = true
	var mouse: Array = LocalAim.sample(own, false)
	t._check(
		mouse[0] == LocalAim.FLAG_MANUAL and abs(mouse[1].length() - 1.0) < 0.01,
		"mouse manual aim: direction to the mouse %s" % [mouse]
	)
	var pad: Array = LocalAim.sample(own, true)
	t._check(pad[0] == LocalAim.FLAG_MANUAL and pad[1] == Vector2.ZERO, "pad aims with its stick")
	t._check(LocalAim.sample(null, false)[1] == Vector2.ZERO, "no mouse aim outside the fight")
	ProgressData.settings.manual_aim = false
	t._check(LocalAim.sample(own, false) == [0, Vector2.ZERO], "auto aim sends no aim")
	ProgressData.settings.manual_aim_on_mouse_press = true
	t._check(LocalAim.sample(own, true)[0] == 0, "aim on press: idle stick is auto")
	own.queue_free()
	ProgressData.settings = saved
	_send(0, 0, 0)


# Remote player 0 pauses; the host's local player 1 gets the menu; only the pauser resumes.
func _test_pause_menu():
	var pause_control: Node = together.pause_control
	var session: Node = together.session
	CoopService.connected_players.clear()
	CoopService.connected_players.push_back([DEVICE, CoopService.PlayerType.GAMEPAD_XBOX])
	CoopService.connected_players.push_back([6, CoopService.PlayerType.GAMEPAD_XBOX])
	session.peers[FAKE_PEER] = {
		"name": "Remote", "ready": false, "rtt_ms": -1, "last_seen_msec": OS.get_ticks_msec()
	}
	t.get_tree().change_scene("res://main.tscn")
	yield(t.get_tree(), "idle_frame")
	yield(t.get_tree(), "idle_frame")
	var main: Node = t.get_tree().current_scene
	var menu: Node = main._pause_menu
	var buttons = input_sync._remote[FAKE_PEER].buttons
	ProgressData.settings.pause_on_focus_lost = true

	buttons.last_pause_msec = OS.get_ticks_msec()
	menu.pause(0)
	pause_control.handle_pause(menu)
	yield(t.get_tree(), "idle_frame")
	yield(t.get_tree(), "idle_frame")
	t._check(
		t.get_tree().paused and menu._player_index == 1 and menu._focus_emulator.player_index == 1,
		"remote pause: menu goes to the host's local player"
	)
	t._check(pause_control.paused_by() == ["Remote", FAKE_PEER], "pauser known")
	# A pauser without a name on the host: no English on the wire, the client names it.
	var peers: Dictionary = pause_control.session.peers
	var peer = peers[FAKE_PEER]
	peers.erase(FAKE_PEER)
	t._check(pause_control.paused_by() == ["", -1], "pauser without a name: sent as \"\", -1")
	peers[FAKE_PEER] = peer
	yield(_tap_remote_pause(), "completed")
	t._check(not t.get_tree().paused, "the remote player who paused resumes")

	menu.pause(1)
	pause_control.handle_pause(menu)
	yield(t.get_tree(), "idle_frame")
	t._check(pause_control.paused_by() == ["", 0], "host pause: paused by the host")
	yield(_tap_remote_pause(), "completed")
	t._check(t.get_tree().paused, "a remote player can't resume the host's pause")
	menu.unpause()

	buttons.last_pause_msec = -1  # focus loss on the host: the game pauses for player 0
	menu.on_game_lost_focus()
	pause_control.handle_pause(menu)
	yield(t.get_tree(), "idle_frame")
	yield(t.get_tree(), "idle_frame")
	t._check(
		menu._player_index == 1 and pause_control.paused_by() == ["", 0],
		"host focus loss with remote player 0: host owns the menu"
	)
	menu.unpause()
	yield(t.get_tree(), "idle_frame")
	_test_client_pause(main)


func _tap_remote_pause():
	VirtualDevices.press_button("ui_pause_%s" % DEVICE, DEVICE, true)
	VirtualDevices.press_button("ui_pause_%s" % DEVICE, DEVICE, false)
	Input.flush_buffered_events()
	yield(t.get_tree(), "idle_frame")


# Client: while the host is paused a press goes nowhere and is not kept for after the pause; a
# button still held then needs a new press. Pause still counts (the pauser resumes with it).
func _test_dropped_while_host_paused() -> void:
	var counter = PressCounter.new()
	var dropped: int = input_sync.held_while_paused_mask()
	var start: int = counter.sample(0)
	t._check(counter.sample(ACCEPT, dropped) == start, "host paused: a press counts nothing")
	t._check(counter.sample(ACCEPT) == start, "host resumed: the accept held since fires nothing")
	counter.sample(0)
	t._check(
		PressCounter.presses_between(start, counter.sample(ACCEPT), 0) == 1,
		"a new press after the pause counts"
	)
	var before: int = counter.sample(0, dropped)
	t._check(
		PressCounter.presses_between(before, counter.sample(PAUSE, dropped), VirtualDevices.PAUSE_INDEX)
		== 1,
		"host paused: pause still counts"
	)

	input_sync.set_host_paused("battle", true)
	input_sync.set_host_paused("shop", true)
	input_sync.set_host_paused("shop", false)
	t._check(input_sync.is_host_paused(), "one owner's resume leaves the other's pause")
	Input.action_press("ui_accept")
	var body: Array = input_sync.sample_local()
	t._check(body[3] & ACCEPT == 0, "host paused: the accept is not sent as held")
	input_sync.set_host_paused("battle", false)
	var after: Array = input_sync.sample_local()
	Input.action_release("ui_accept")
	t._check(
		not input_sync.is_host_paused() and after[4] == body[4] and after[3] & ACCEPT,
		"host resumed: held again, but no press for the host to replay"
	)
	input_sync.sample_local()


func _test_client_pause(main: Node) -> void:
	ProgressData.settings.pause_on_focus_lost = true
	InputService.emit_signal("game_lost_focus")
	t._check(t.get_tree().paused, "unpatched battle pauses on focus loss (the bug)")
	main._pause_menu.unpause()
	PauseControl.disable_local_pause(main)
	InputService.emit_signal("game_lost_focus")
	InputService.on_joy_connection_changed(0, false)
	main._pause_menu.pause(0)
	t._check(not t.get_tree().paused, "puppet battle never pauses locally")
	t._check(
		PauseControl.banner_text("Remote", FAKE_PEER, FAKE_PEER).begins_with("Paused by you"),
		"pauser sees their own pause"
	)
	t._check(PauseControl.banner_text("", 0, FAKE_PEER) == "Paused by the host", "host pause text")
	t._check(
		PauseControl.banner_text("", -1, FAKE_PEER) == tr("BT_PAUSED_BY_PLAYER")
		and PauseControl.banner_text("Remote", 7, FAKE_PEER) == Text.text("BT_PAUSED_BY", ["Remote"]),
		"a pauser without a name: \"a player\" in the client's language; a named one by name"
	)


func _test_absent_panels():
	var main: Node = t.get_tree().current_scene
	var ui = main.get("_coop_upgrades_ui")
	var level_up = UpgradesUI.UpgradeToProcess.new()
	level_up.level = 2
	level_up.player_index = 0
	var crate_open = UpgradesUI.ConsumableToProcess.new()
	crate_open.consumable_data = t._find_by_id(ItemService.consumables, "consumable_item_box")
	crate_open.player_index = 1
	var items_before: int = RunData.get_player_items(1).size() + RunData.get_player_weapons(1).size()
	var gold_before: int = RunData.get_player_gold(1)
	ui.show_options([[], [crate_open], [], []], [[level_up], [], [], []])
	yield(t.get_tree(), "idle_frame")
	for p in 2:
		AbsentPlayers.resolve_panel(ui._get_player_container(p))
	yield(t.get_tree(), "idle_frame")
	var level_done: bool = (
		not ui.visible
		or ui._get_player_container(0)._checkmark_group.visible
	)
	t._check(level_done, "absent player's level-up picked")
	var items_after: int = RunData.get_player_items(1).size() + RunData.get_player_weapons(1).size()
	t._check(
		items_after > items_before or RunData.get_player_gold(1) > gold_before,
		"absent player's crate taken or recycled"
	)


func _test_absent_shop():
	var session: Node = together.session
	var absent: Node = together.absent_players
	CoopService.connected_players.clear()
	CoopService.connected_players.push_back([6, CoopService.PlayerType.GAMEPAD_XBOX])
	CoopService.connected_players.push_back([DEVICE, CoopService.PlayerType.GAMEPAD_XBOX])
	t.get_tree().change_scene(RunData.get_shop_scene_path())
	yield(t.get_tree(), "idle_frame")
	yield(t.get_tree(), "idle_frame")
	var shop: Node = t.get_tree().current_scene
	var now := OS.get_ticks_msec()
	session.peers[FAKE_PEER] = {
		"name": "Remote", "ready": true, "rtt_ms": 1, "last_seen_msec": now - 2000
	}
	absent.check(now)
	t._check(absent.absent.empty(), "a lagging player is not absent")
	session.peers[FAKE_PEER].last_seen_msec = now - 10000
	absent.check(now)
	t._check(
		absent.absent.has(FAKE_PEER) and not shop._player_pressed_go_button[1],
		"absent player shown, not skipped yet %s" % [absent.describe()]
	)
	session.peers[FAKE_PEER].last_seen_msec = now - absent.ABSENT_MSEC - 1000
	absent.check(now)
	t._check(
		shop._player_pressed_go_button[1] and not shop._player_pressed_go_button[0],
		"Go pressed for the absent player only"
	)
	session.peers[FAKE_PEER].last_seen_msec = now
	absent.check(now)
	t._check(absent.absent.empty(), "back: no longer absent")
	session.peers.erase(FAKE_PEER)
