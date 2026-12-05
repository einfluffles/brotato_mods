extends Reference
# The host's mouse acts for the host's own players only (ui/mouse_owner.gd). Real mouse events
# (Input.parse_input_event, in window coordinates) over a remote player's panel move no cursor,
# take no focus and press nothing, whether its client reports a keyboard (the game would let the
# click through since 1.2.0.6) or a pad. Over the host's own panel the GUI still gets them where
# the game lets it, and drops its hover there when the pointer goes on to a remote panel. Called
# by the suites that build the host's screens: local_shop (shop), battle_loopback (level-up),
# selection (character and weapon selection, end of run).

const VirtualDevices := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/virtual_devices.gd"
)
const KEYBOARD := 7  # CoopService.KEYBOARD_REMAPPED_DEVICE_ID
const AWAY := Vector2(-50, -50)  # the pointer off the window

var _t: Node = null
var _saved_players := []
var _saved_types := {}


# Counts what a control gets from the GUI.
class Probe:
	extends Reference
	const SIGNALS := [
		"mouse_entered", "mouse_exited", "gui_input", "pressed", "button_down", "focus_entered"
	]
	var hits := []  # signal names

	func watch(control: Control) -> void:
		for name in SIGNALS:
			if control.has_signal(name):
				control.connect(name, self, "_hit", [name])

	func unwatch(control: Control) -> void:
		for name in SIGNALS:
			if control.is_connected(name, self, "_hit"):
				control.disconnect(name, self, "_hit")

	func _hit(a = null, b = null) -> void:
		hits.append(b if b != null else a)


func _init(test_mod: Node) -> void:
	_t = test_mod


# Player own is the host's keyboard and mouse player, player remote_player a client's that
# reports reported. Returns the remote player's device. _restore puts players and types back.
func _as_remote(own: int, remote_player: int, reported: int) -> int:
	_saved_players = CoopService.connected_players.duplicate(true)
	_saved_types = CoopService.bt_device_types.duplicate()
	var device: int = CoopService.get_remapped_player_device(remote_player)
	if not VirtualDevices.is_virtual(device):
		device = VirtualDevices.FIRST + remote_player
	CoopService.connected_players[own] = [KEYBOARD, CoopService.PlayerType.KEYBOARD_AND_MOUSE]
	CoopService.connected_players[remote_player] = [device, CoopService.PlayerType.GAMEPAD_XBOX]
	CoopService.bt_device_types[device] = reported
	return device


func _restore() -> void:
	CoopService.connected_players = _saved_players
	CoopService.bt_device_types = _saved_types


# menu: the screen (the FocusEmulators' parent). targets: controls over the remote player's panel
# to point at and click (default: the first button of its own panel); on a grid both players
# share only the remote cursor must stay. control: the host's own panel gets the mouse (false:
# the game keeps it from every panel there, the shop's and level-up's full-panel Control, so the
# checks on the remote panel guard the game's behaviour and cannot fail on the mod's).
func check(
	label: String, menu: Node, own: int, remote_player: int, targets := [], control := true
):
	var device := _as_remote(own, remote_player, CoopService.PlayerType.KEYBOARD_AND_MOUSE)
	var own_emulator: Node = Utils.get_focus_emulator(own, menu)
	var emulator: Node = Utils.get_focus_emulator(remote_player, menu)
	var own_cursor = own_emulator.focused_control
	if targets.empty():
		var button := first_button(emulator, own_emulator)
		if button != null:
			targets = [button]
	_t._check(not targets.empty(), "%s: a control of the remote player's panel to point at" % label)
	var away_target: Control = null  # a remote control off the host's bases
	for reported in [
		CoopService.PlayerType.KEYBOARD_AND_MOUSE, CoopService.PlayerType.GAMEPAD_XBOX
	]:
		CoopService.bt_device_types[device] = reported
		var kind := "keyboard" if reported == CoopService.PlayerType.KEYBOARD_AND_MOUSE else "pad"
		for target in targets:
			var shared := _in_bases(own_emulator, target.get_global_rect().get_center())
			if not shared and away_target == null:
				away_target = target
			var case := "%s, %s client" % [label, kind]
			if not control:
				case += " (the game's guard)"
			yield(_check_target(case, target, emulator, shared), "completed")
	var own_target := first_button(own_emulator, emulator)
	if control and own_target != null and emulator.has_method("_is_mouse_over_focus_base"):
		# Since 1.2.0.6 the game lets the mouse reach a co-op panel: the host's own still gets it.
		var probe := Probe.new()
		probe.watch(own_target)
		yield(move(own_target), "completed")
		_t._check(
			"mouse_entered" in probe.hits,
			"%s: (control) the host's own panel gets the mouse (%s)" % [label, probe.hits]
		)
		if away_target != null:
			# The GUI gets no motion over the remote panel: it must drop the hover all the same.
			probe.hits.clear()
			yield(move(away_target), "completed")
			_t._check(
				"mouse_exited" in probe.hits and own_emulator.focused_control != away_target,
				"%s: the pointer from the host's %s onto %s leaves it (%s)" % [
					label, own_target.name, away_target.name, probe.hits
				]
			)
		yield(move_to(AWAY), "completed")
		probe.unwatch(own_target)
		_unfocus(own_target)
	if own_emulator.focused_control != own_cursor:
		own_emulator.focused_control = own_cursor
	_restore()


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


# The shop: the remote panel's controls (the game's full-panel Control keeps the mouse from them
# too), then the remote player's open item popup, which lies above that Control.
func shop(label: String, shop: Node, own: int, remote_player: int):
	var panel = shop._get_coop_player_container(remote_player)
	var item = panel.shop_items_container._shop_items[0]
	var controls := [item._button, item._lock_button, panel.reroll_button]
	yield(check(label, shop, own, remote_player, controls, false), "completed")
	var element = shop._get_gear_container(remote_player).weapons_container.get_element(1)
	var popup = shop._get_item_popup(remote_player)
	_t._check(element != null, "%s: the remote player's gear shows a weapon" % label)
	if element == null:
		return
	var emulator: Node = Utils.get_focus_emulator(remote_player, shop)
	var cursor = emulator.focused_control
	emulator.focused_control = element
	shop._popup_manager._on_element_pressed(element)  # what accept on the weapon does
	yield(_t.get_tree(), "idle_frame")
	var button = popup._discard_button
	_t._check(
		popup.visible and popup._focused and button.is_visible_in_tree(),
		"%s: the remote player's popup is open with its buttons" % label
	)
	yield(check_popup(label + " popup", shop, own, remote_player, popup, button), "completed")
	popup.cancel()
	yield(_t.get_tree(), "idle_frame")
	emulator.focused_control = cursor


# popup: the remote player's shown item popup; button one of its buttons. Pointed at and clicked
# where the popup is, then with the popup over the host's own panel: a remote popup lies over the
# panels (MouseOwner._over_popup), and the host's panel below must not take the event from it.
func check_popup(
	label: String, menu: Node, own: int, remote_player: int, popup: Control, button: Control
):
	_as_remote(own, remote_player, CoopService.PlayerType.KEYBOARD_AND_MOUSE)
	var own_emulator: Node = Utils.get_focus_emulator(own, menu)
	var emulator: Node = Utils.get_focus_emulator(remote_player, menu)
	yield(_check_target(label + ", in place", button, emulator, false), "completed")
	var shown_from: Vector2 = popup.rect_global_position
	popup.set_process(false)  # BasePopup._process puts it back at its item
	var manager = menu.get_node_or_null("PopupManager")
	var own_popup = manager._item_popups[own] if manager != null else null
	var to = _own_point(own_emulator, emulator, own_popup)
	if to == null:
		_t._check(false, "%s: the host's own panel has a point off the remote panel" % label)
	else:
		popup.rect_global_position += to - button.get_global_rect().get_center()
		yield(_t.get_tree(), "idle_frame")
		var center := button.get_global_rect().get_center()
		_t._check(
			_in_bases(own_emulator, center) and not _in_bases(emulator, center),
			"%s: (the popup's button over the host's own panel)" % label
		)
		yield(_check_target(label + ", over the host's panel", button, emulator, false), "completed")
	popup.rect_global_position = shown_from
	popup.set_process(true)
	_restore()


# A point of the host's own bases off the remote player's bases and off own_popup (the host's
# own shown popup, which wins over a remote one); null: none.
static func _own_point(own_emulator: Node, emulator: Node, own_popup):
	for base in own_emulator._focus_base_nodes:
		if not (base is Control and base.is_visible_in_tree()):
			continue
		var rect: Rect2 = base.get_global_rect()
		for fraction in [Vector2(0.5, 0.5), Vector2(0.25, 0.8), Vector2(0.75, 0.8), Vector2(0.5, 0.2)]:
			var point: Vector2 = rect.position + rect.size * fraction
			var on_popup: bool = (
				own_popup is Control
				and own_popup.is_visible_in_tree()
				and own_popup.get_global_rect().has_point(point)
			)
			if not on_popup and not _in_bases(emulator, point):
				return point
	return null


# A remote keyboard player pages its end-of-run panel back with the left arrow while the host's
# mouse moves (off every panel): the game hands that player's cursor on through Godot's focus
# (Carousel._on_ArrowLeft_pressed grabs the right arrow), and that is the player's move, not one of
# the host's mouse. The remote panel must have a second page.
func check_page_back(label: String, scene: Node, own: int, remote_player: int):
	_as_remote(own, remote_player, CoopService.PlayerType.KEYBOARD_AND_MOUSE)
	var carousel = scene.player_containers[remote_player].carousel
	var emulator: Node = Utils.get_focus_emulator(remote_player, scene)
	var page: int = carousel.index
	var cursor = emulator.focused_control
	carousel.index = 1
	yield(_frames(2), "completed")
	emulator.focused_control = carousel.arrow_left
	yield(_frames(2), "completed")
	_motion(AWAY)
	yield(_t.get_tree(), "idle_frame")
	_motion(AWAY + Vector2(-1, 0))  # the next frame is the mouse's too
	carousel._on_ArrowLeft_pressed()
	yield(_frames(3), "completed")
	var now = emulator.focused_control
	_t._check(
		carousel.index == 0 and now == carousel.arrow_right,
		"%s: a remote player's page back while the host's mouse moves moves its cursor (on %s)" % [
			label, now.name if is_instance_valid(now) else "nothing"
		]
	)
	_unfocus(carousel.arrow_right)
	carousel.index = page
	yield(_frames(2), "completed")
	if is_instance_valid(cursor):
		emulator.focused_control = cursor
	_restore()


# A remote player holds slot 1 (the host's own pad dropped; player 0 is remote, the host's
# keyboard player 1): slot 1's emulator has the screen's controls as bases too (character
# selection: the run options, Back, the DLC bar), and the host's mouse still reaches them. Up to
# game 1.2.0.4 every emulator with a cursor kept the mouse from the GUI: nothing to check there.
func check_slot_one(label: String, menu: Node, targets: Array):
	var emulator: Node = Utils.get_focus_emulator(0, menu)
	if not emulator.has_method("_is_mouse_over_focus_base"):
		yield(_t.get_tree(), "idle_frame")
		return
	_as_remote(1, 0, CoopService.PlayerType.KEYBOARD_AND_MOUSE)
	var own_emulator: Node = Utils.get_focus_emulator(1, menu)
	var cursor = emulator.focused_control
	var own_cursor = own_emulator.focused_control
	for target in targets:
		_t._check(target != null, "%s: a screen control to point at" % label)
		if target == null:
			continue
		var in_bases := false
		for base in emulator._focus_base_nodes:
			in_bases = in_bases or base == target or base.is_a_parent_of(target)
		var probe := Probe.new()
		probe.watch(target)
		yield(move(target), "completed")
		yield(move_to(AWAY), "completed")
		probe.unwatch(target)
		_unfocus(target)
		_t._check(
			in_bases and "mouse_entered" in probe.hits and emulator.focused_control == cursor,
			"%s, host: the host's mouse reaches %s, a base of a remote slot 1 (%s)" % [
				label, target.name, probe.hits
			]
		)
	emulator.focused_control = cursor
	own_emulator.focused_control = own_cursor
	_restore()


static func _unfocus(control: Control) -> void:
	if control.has_focus():
		control.release_focus()


# The first shown, enabled button in emulator's panels that the mouse could reach, with its
# middle outside other's panels (a shared grid). null: none.
static func first_button(emulator: Node, other: Node) -> Control:
	for base in emulator._focus_base_nodes:
		var found := find_button(base, other)
		if found != null:
			return found
	return null


static func find_button(node: Node, other: Node) -> Control:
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
		var found := find_button(child, other)
		if found != null:
			return found
	return null


static func _in_bases(emulator: Node, point: Vector2) -> bool:
	for base in emulator._focus_base_nodes:
		if base is Control and base.is_visible_in_tree() and base.get_global_rect().has_point(point):
			return true
	return false


func _frames(count: int):
	for _i in count:
		yield(_t.get_tree(), "idle_frame")


# Mouse motion onto the middle of control, as a mouse sends it (several events), then frames.
func move(control: Control):
	yield(move_to(window_pos(control)), "completed")


func move_to(pos: Vector2):
	for step in 3:
		_motion(pos + Vector2(step - 1, 0))
		yield(_t.get_tree(), "idle_frame")
	yield(_t.get_tree(), "idle_frame")


static func _motion(pos: Vector2) -> void:
	var event := InputEventMouseMotion.new()
	event.position = pos
	event.global_position = pos
	event.relative = Vector2(1, 0)
	event.speed = Vector2(2000, 0)
	Input.parse_input_event(event)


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
