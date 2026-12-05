extends Reference
# Host: the mouse acts for this machine's own players only. Since game 1.2.0.6 a co-op screen's
# FocusEmulators let mouse motion through to the GUI, and hold back a click only over the panel of
# a player whose type is a gamepad (FocusEmulator._input, CoopService.is_player_using_gamepad).
# For a remote player that type is what its client reports (the key hints'), so a hover or click
# over a remote player's panel reached its controls: a hover took Godot's focus there, which moved
# that player's cursor and opened its popup, and a click pressed its buttons as that player.
# The FocusEmulator extension marks such an event handled: mouse motion and button presses over a
# remote player's panel or its shown item popup, unless one of this machine's players' panels or
# popups is there too (the shared grid of character selection, the end of run's buttons); there a
# remote player's cursor ignores the Godot focus changes the host's mouse makes on a control under
# the pointer (keeps_cursor). On a selection screen only the players' grids count: the run options,
# Back and the DLC bar are slot 1's bases whoever holds it. When the pointer goes over a remote
# panel the GUI drops its hover (drop_hover). Releases pass, so a press that began elsewhere ends.
# The wheel is WheelScroll's. Clients and local co-op are left to the game and the mod's own mouse
# handling there (LocalPanel, MenuPuppet, EndRunMouse).
# Names no game classes: the FocusEmulator extension preloads it at mod init.

const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const VirtualDevices := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/virtual_devices.gd"
)
# A point over no control, in window coordinates (drop_hover). Far enough off that it stays off
# in the viewport's coordinates too, where InputService notes it.
const NOWHERE := Vector2(-100000, -100000)


# True: event is the host's mouse over emulator's remote player's panel or popup.
static func is_remote_area(emulator: Node, event: InputEvent) -> bool:
	if not (
		event is InputEventMouseMotion
		or (
			event is InputEventMouseButton
			and event.pressed
			and event.button_index != BUTTON_WHEEL_UP
			and event.button_index != BUTTON_WHEEL_DOWN
		)
	):
		return false
	if not RunData.is_coop_run or Puppet.is_active() or not is_remote(emulator.player_index):
		return false
	var menu: Node = emulator.get_parent()
	if menu == null:
		return false
	var pos: Vector2 = event.position
	var emulators := _emulators(menu)
	# Popups lie over the panels.
	for other in emulators:
		if not is_remote(other.player_index) and _over_popup(menu, other, pos):
			return false
	if _over_popup(menu, emulator, pos):
		return true
	var panels = _player_panels(menu)
	for other in emulators:
		if not is_remote(other.player_index) and _over_bases(other, pos, panels):
			return false
	return _over_bases(emulator, pos, panels)


# After is_remote_area took a motion: the GUI last saw the pointer on what it hovered before (a
# control of the host's) and keeps that hover while it gets no motion, so that control gets no
# mouse_exited (its hover look, the item popup it shows). One motion at a point over no control,
# fed to the tree after this event, drops the hover; the next goes once the GUI has seen the
# pointer elsewhere again (InputService notes where each mouse event that reaches the GUI was). A
# drag (a button held) keeps its control. Through SceneTree.input_event, as the engine feeds an
# event: Viewport.input would skip the GUI, the tree still holds this event as handled. Not
# through Input: the pointer's position there (get_global_mouse_position) stays the real one.
static func drop_hover(tree: SceneTree, event: InputEvent) -> void:
	if not (event is InputEventMouseMotion) or event.button_mask != 0 or tree == null:
		return
	var at = InputService.get("bt_mouse_position")
	if not (at is Vector2) or _is_nowhere(at):
		return
	var motion := InputEventMouseMotion.new()
	motion.position = NOWHERE
	motion.global_position = NOWHERE
	tree.call_deferred("input_event", motion)


static func _is_nowhere(pos: Vector2) -> bool:
	return pos.x < NOWHERE.x / 10.0


# True: a Godot focus change now comes from the host's mouse and must not move the cursor of
# player_index, a remote player. Over the shared character grid (every cursor's focus base, so
# nothing above holds the click back) a click gives the clicked character Godot's focus, and each
# FocusEmulator whose base holds it moved its cursor there (FocusEmulator._on_focus_changed). The
# frame after counts too: a click or hover may grab the focus deferred. Only a control under the
# pointer took the focus from the mouse: the game also moves a player's cursor through Godot's
# focus (Carousel's arrows, ItemPopup.focus, Inventory.focus_element), and that move goes through.
static func keeps_cursor(player_index: int, control: Control) -> bool:
	if not RunData.is_coop_run or Puppet.is_active() or not is_remote(player_index):
		return false
	var frame = InputService.get("bt_mouse_frame")
	if not (frame is int and Engine.get_idle_frames() - frame <= 1):
		return false
	var at = InputService.get("bt_mouse_position")
	return at is Vector2 and _shown_at(control, at)


# A remote player's slot: its device is a virtual one (InputSync's).
static func is_remote(player_index: int) -> bool:
	if player_index < 0:
		return false
	return VirtualDevices.is_virtual(CoopService.get_remapped_player_device(player_index))


static func _emulators(menu: Node) -> Array:
	var found := []
	for child in menu.get_children():
		if child.get("_focus_base_nodes") is Array:
			found.append(child)
	return found


# panels: the bases that count (null: all).
static func _over_bases(emulator: Node, pos: Vector2, panels) -> bool:
	for base in emulator._focus_base_nodes:
		if (panels == null or base in panels) and _shown_at(base, pos):
			return true
	return false


# A selection screen's player grids (BaseSelection._get_inventory_containers). Slot 1's emulator
# also has the run options, Back and the DLC bar as bases: screen controls, the host's whoever
# holds slot 1 (a remote player when the host's own pad dropped). null: every base counts.
static func _player_panels(menu: Node):
	if menu.has_method("_get_inventory_containers"):
		return menu._get_inventory_containers()
	return null


# The player's item popup: its panel's own (shop, level-up) and the one PopupManager shows for it.
static func _over_popup(menu: Node, emulator: Node, pos: Vector2) -> bool:
	var player: int = emulator.player_index
	if player < 0:
		return false
	for base in emulator._focus_base_nodes:
		if is_instance_valid(base) and _shown_at(base.get("item_popup"), pos):
			return true
	var manager = menu.get_node_or_null("PopupManager")
	var popups = manager.get("_item_popups") if manager != null else null
	return popups is Array and player < popups.size() and _shown_at(popups[player], pos)


# In viewport coordinates, like the positions of the events _input gets.
static func _shown_at(control, pos: Vector2) -> bool:
	if not is_instance_valid(control) or not (control is Control):
		return false
	if not control.is_visible_in_tree():
		return false
	var rect := Rect2(Vector2.ZERO, control.rect_size)
	return control.get_global_transform_with_canvas().xform(rect).has_point(pos)
