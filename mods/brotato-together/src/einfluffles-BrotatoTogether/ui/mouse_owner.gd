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
# remote player's cursor ignores the Godot focus changes the host's mouse makes (keeps_cursor).
# Releases pass, so a press that began elsewhere ends. The wheel is WheelScroll's. Clients and
# local co-op are left to the game and the mod's own mouse handling there (LocalPanel, MenuPuppet,
# EndRunMouse).
# Names no game classes: the FocusEmulator extension preloads it at mod init.

const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const VirtualDevices := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/virtual_devices.gd"
)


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
	for other in emulators:
		if not is_remote(other.player_index) and _over_bases(other, pos):
			return false
	return _over_bases(emulator, pos)


# True: a Godot focus change now comes from the host's mouse and must not move the cursor of
# player_index, a remote player. Over the shared character grid (every cursor's focus base, so
# nothing above holds the click back) a click gives the clicked character Godot's focus, and each
# FocusEmulator whose base holds it moved its cursor there (FocusEmulator._on_focus_changed). The
# frame after counts too: a click or hover may grab the focus deferred.
static func keeps_cursor(player_index: int) -> bool:
	if not RunData.is_coop_run or Puppet.is_active() or not is_remote(player_index):
		return false
	var frame = InputService.get("bt_mouse_frame")
	return frame is int and Engine.get_idle_frames() - frame <= 1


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


static func _over_bases(emulator: Node, pos: Vector2) -> bool:
	for base in emulator._focus_base_nodes:
		if _shown_at(base, pos):
			return true
	return false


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
