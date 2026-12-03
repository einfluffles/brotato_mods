extends Reference
# The host's mouse acts for the host's own players only (ui/mouse_owner.gd). Real mouse events
# (Input.parse_input_event, in window coordinates) over a remote player's panel move no cursor,
# take no focus and press nothing, whether its client reports a keyboard (the game would let the
# click through since 1.2.0.6) or a pad. Over the host's own panel the GUI still gets them where
# the game lets it. Called by the suites that build the host's screens: local_shop (shop),
# battle_loopback (level-up), selection (character and weapon selection, end of run).

const VirtualDevices := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/virtual_devices.gd"
)
const KEYBOARD := 7  # CoopService.KEYBOARD_REMAPPED_DEVICE_ID
const AWAY := Vector2(-50, -50)  # the pointer off the window

var _t: Node = null


# Counts what a control gets from the GUI.
class Probe:
	extends Reference
	var hits := []  # signal names

	func watch(control: Control) -> void:
		for name in ["mouse_entered", "gui_input", "pressed", "button_down", "focus_entered"]:
			if control.has_signal(name):
				control.connect(name, self, "_hit", [name])

	func unwatch(control: Control) -> void:
		for name in ["mouse_entered", "gui_input", "pressed", "button_down", "focus_entered"]:
			if control.is_connected(name, self, "_hit"):
				control.disconnect(name, self, "_hit")

	func _hit(a = null, b = null) -> void:
		hits.append(b if b != null else a)


func _init(test_mod: Node) -> void:
	_t = test_mod


# menu: the screen (the FocusEmulators' parent). Player own is the host's keyboard and mouse
# player, player remote_player a client's. targets: controls over the remote player's panel to
# point at and click (default: the first button of its own panel); on a grid both players share
# only the remote cursor must stay. control: the host's own panel gets the mouse (false: the game
# keeps it from every panel there, the shop's and level-up's full-panel Control). Players and
# reported types are put back.
func check(
	label: String, menu: Node, own: int, remote_player: int, targets := [], control := true
):
	var saved_players: Array = CoopService.connected_players.duplicate(true)
	var saved_types: Dictionary = CoopService.bt_device_types.duplicate()
	var device: int = CoopService.get_remapped_player_device(remote_player)
	if not VirtualDevices.is_virtual(device):
		device = VirtualDevices.FIRST + remote_player
	CoopService.connected_players[own] = [KEYBOARD, CoopService.PlayerType.KEYBOARD_AND_MOUSE]
	CoopService.connected_players[remote_player] = [device, CoopService.PlayerType.GAMEPAD_XBOX]
	var own_emulator: Node = Utils.get_focus_emulator(own, menu)
	var emulator: Node = Utils.get_focus_emulator(remote_player, menu)
	var own_cursor = own_emulator.focused_control
	if targets.empty():
		var button := first_button(emulator, own_emulator)
		if button != null:
			targets = [button]
	_t._check(not targets.empty(), "%s: a control of the remote player's panel to point at" % label)
	for reported in [
		CoopService.PlayerType.KEYBOARD_AND_MOUSE, CoopService.PlayerType.GAMEPAD_XBOX
	]:
		CoopService.bt_device_types[device] = reported
		var kind := "keyboard" if reported == CoopService.PlayerType.KEYBOARD_AND_MOUSE else "pad"
		for target in targets:
			var shared := _in_bases(own_emulator, target.get_global_rect().get_center())
			var case := "%s, %s client" % [label, kind]
			yield(_check_target(case, target, emulator, shared), "completed")
	var own_target := first_button(own_emulator, emulator)
	if control and own_target != null and emulator.has_method("_is_mouse_over_focus_base"):
		# Since 1.2.0.6 the game lets the mouse reach a co-op panel: the host's own still gets it.
		var probe := Probe.new()
		probe.watch(own_target)
		yield(move(own_target), "completed")
		yield(move_to(AWAY), "completed")
		probe.unwatch(own_target)
		_t._check(
			"mouse_entered" in probe.hits,
			"%s: (control) the host's own panel gets the mouse (%s)" % [label, probe.hits]
		)
		_unfocus(own_target)
	if own_emulator.focused_control != own_cursor:
		own_emulator.focused_control = own_cursor
	CoopService.connected_players = saved_players
	CoopService.bt_device_types = saved_types


# shared: target is on a grid of the host's player too, whose cursor may follow the host's mouse.
func _check_target(label: String, target: Control, emulator: Node, shared: bool):
	_unfocus(target)
	var cursor = emulator.focused_control
	var probe := Probe.new()
	probe.watch(target)
	yield(move(target), "completed")
	var hit: bool = not shared and (not probe.hits.empty() or target.get_focus_owner() == target)
	_t._check(
		not hit and emulator.focused_control == cursor,
		"%s: pointing at %s over the remote player's panel moves or opens nothing (%s)" % [
			label, target.name, probe.hits
		]
	)
	yield(click(target), "completed")
	yield(move_to(AWAY), "completed")
	hit = not shared and (not probe.hits.empty() or target.get_focus_owner() == target)
	_t._check(
		not hit and emulator.focused_control == cursor,
		"%s: a click on %s there neither (%s)" % [label, target.name, probe.hits]
	)
	probe.unwatch(target)
	_unfocus(target)


static func _unfocus(control: Control) -> void:
	if control.has_focus():
		control.release_focus()


# The first shown, enabled button in emulator's panels that the mouse could reach, with its
# middle outside other's panels (a shared grid). null: none.
static func first_button(emulator: Node, other: Node) -> Control:
	for base in emulator._focus_base_nodes:
		var found := _find_button(base, other)
		if found != null:
			return found
	return null


static func _find_button(node: Node, other: Node) -> Control:
	if node is CanvasItem and not node.visible:
		return null
	if (
		node is BaseButton
		and not node.disabled
		and node.mouse_filter != Control.MOUSE_FILTER_IGNORE
		and node.rect_size.x > 4.0
		and not _in_bases(other, node.get_global_rect().get_center())
	):
		return node as Control
	for child in node.get_children():
		var found := _find_button(child, other)
		if found != null:
			return found
	return null


static func _in_bases(emulator: Node, point: Vector2) -> bool:
	for base in emulator._focus_base_nodes:
		if base is Control and base.is_visible_in_tree() and base.get_global_rect().has_point(point):
			return true
	return false


# Mouse motion onto the middle of control, as a mouse sends it (several events), then frames.
func move(control: Control):
	yield(move_to(window_pos(control)), "completed")


func move_to(pos: Vector2):
	for step in 3:
		var event := InputEventMouseMotion.new()
		event.position = pos + Vector2(step - 1, 0)
		event.global_position = event.position
		event.relative = Vector2(1, 0)
		event.speed = Vector2(2000, 0)
		Input.parse_input_event(event)
		yield(_t.get_tree(), "idle_frame")
	yield(_t.get_tree(), "idle_frame")


func click(control: Control):
	var pos := window_pos(control)
	for pressed in [true, false]:
		var event := InputEventMouseButton.new()
		event.button_index = BUTTON_LEFT
		event.pressed = pressed
		event.position = pos
		event.global_position = pos
		Input.parse_input_event(event)
		yield(_t.get_tree(), "idle_frame")
	yield(_t.get_tree(), "idle_frame")


static func window_pos(control: Control) -> Vector2:
	var canvas_pos: Vector2 = control.get_global_transform_with_canvas().xform(
		control.rect_size / 2.0
	)
	return control.get_viewport().get_final_transform().xform(canvas_pos)
