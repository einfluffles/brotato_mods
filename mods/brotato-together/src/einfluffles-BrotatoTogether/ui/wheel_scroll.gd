extends Reference
# The mouse wheel on co-op screens. The game turns it off there (FocusEmulators mark the event
# handled, BaseSelection._scroll_with_mouse_wheel returns in a co-op run). Here it scrolls what
# is under the pointer in the mouse player's own panel, never another player's, and in the pause
# menu what it scrolls in a solo run.
# Names no game classes: the FocusEmulator extension preloads it at mod init.

const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const SharedScroll := preload("res://mods-unpacked/einfluffles-BrotatoTogether/ui/shared_scroll.gd")
const STEP := 70  # ItemDescription.MOUSE_SCROLL_STEP
const KEYBOARD := 7  # CoopService.KEYBOARD_REMAPPED_DEVICE_ID


static func direction(event: InputEvent) -> int:
	if not (event is InputEventMouseButton):
		return 0
	if event.button_index == BUTTON_WHEEL_UP:
		return -1
	if event.button_index == BUTTON_WHEEL_DOWN:
		return 1
	return 0


# True: a wheel event of a co-op screen, done with (scrolled, or nothing to scroll).
static func handle(menu: Node, event: InputEvent) -> bool:
	var step := direction(event)
	if step == 0 or not RunData.is_coop_run or menu == null:
		return false
	if is_pause_menu(menu):
		if not menu.visible:
			return false
		if event.pressed:
			scroll_pause_menu(menu, event.position, step)
		return true
	var roots = own_roots(menu, mouse_player())
	if roots == null:
		return false  # not a screen with player panels: the game's handling
	if not _screen_shown(menu, roots):
		return false  # hidden (the shop behind the pause menu)
	if event.pressed:
		for root in roots:
			if scroll_at(root, event.position, step):
				break
	return true


static func mouse_player() -> int:
	if Puppet.is_active():
		return SharedScroll.own_player()
	var players: Array = CoopService.connected_players
	for i in players.size():
		if players[i][0] == KEYBOARD:
			return i
	return -1


# null: menu is not a screen with player panels.
static func own_roots(menu: Node, player: int):
	var roots := []
	if menu.has_method("_get_coop_player_container"):  # CoopShop
		if _has_player(player):
			roots.append(menu._get_coop_player_container(player))
	elif menu.has_method("_get_player_container"):  # UpgradesUI
		if _has_player(player):
			roots.append(menu._get_player_container(player))
	elif menu.has_method("_get_panels") and menu.has_method("_get_inventory_containers"):
		if _has_player(player):
			var panels: Array = menu._get_panels()
			if player < panels.size():
				roots.append(panels[player])
			var grids: Array = menu._get_inventory_containers()
			if grids.size() == 1 and menu.has_method("_get_wheel_grid"):
				roots.append(menu._get_wheel_grid())  # every cursor's grid
			elif player < grids.size():
				roots.append(grids[player])
	elif menu.get("player_containers") is Array:  # CoopEndRun
		if _has_player(player) and player < menu.player_containers.size():
			roots.append(menu.player_containers[player])
	else:
		return null
	return roots


static func is_pause_menu(menu: Node) -> bool:
	return menu.has_signal("unpaused") and menu.has_method("manage_back")


# As in a solo run: an item description shown with a scroll box takes the wheel from anywhere
# outside it (ItemDescription._input), else the GUI's pick: the control under the pointer, then its
# parents up to the first that can scroll. An open popup (the codex, a dropdown) covers the rest.
static func scroll_pause_menu(menu: Control, pos: Vector2, step: int) -> void:
	var root: Control = _open_popup(menu)
	if root == null:
		root = menu
	var descriptions := []
	_collect_descriptions(root, descriptions)
	for description in descriptions:
		var scroll: ScrollContainer = description.get_scroll_container()
		if not rect_of(scroll).has_point(pos):
			scroll.scroll_vertical += step * STEP
			return
	var control = control_at(root, pos)
	while control != null:
		if control is ScrollContainer and can_scroll(control):
			control.scroll_vertical += step * STEP
			return
		if control == root:
			return
		control = control.get_parent()


# The last open Popup in tree order (a nested one comes after its parent).
static func _open_popup(node: Node) -> Control:
	if node is CanvasItem and not node.visible:
		return null
	var found: Control = node if node is Popup else null
	for child in node.get_children():
		var inner := _open_popup(child)
		if inner != null:
			found = inner
	return found


# Viewport._gui_find_control_at_pos: children last to first, a ScrollContainer cuts off what is
# outside it (clips_input), the deepest control under pos that takes the mouse. Top-level children
# are skipped (open popups are found first). null: none.
static func control_at(node: Node, pos: Vector2):
	if node is CanvasItem and not node.visible:
		return null
	var inside := false
	if node is Control:
		inside = rect_of(node).has_point(pos)
		if not inside and node is ScrollContainer:
			return null
	for i in range(node.get_child_count() - 1, -1, -1):
		var child = node.get_child(i)
		if not (child is CanvasItem) or child.is_set_as_toplevel():
			continue
		var found = control_at(child, pos)
		if found != null:
			return found
	if inside and node.mouse_filter != Control.MOUSE_FILTER_IGNORE:
		return node
	return null


static func _collect_descriptions(node: Node, found: Array) -> void:
	if node is CanvasItem and not node.visible:
		return
	if node.get("allow_scroll_when_crowded") and node.has_method("get_scroll_container"):
		var scroll = node.get_scroll_container()
		if scroll is ScrollContainer and scroll.visible:
			found.append(node)
			return
	for child in node.get_children():
		_collect_descriptions(child, found)


# roots: the mouse player's (own_roots). Without a mouse player (all on controllers) the first
# player's panels tell: the host's shop hides them all behind the pause menu just the same.
static func _screen_shown(menu: Node, roots: Array) -> bool:
	if roots.empty():
		roots = own_roots(menu, 0)
	return roots.empty() or _any_shown(roots)


static func _any_shown(roots: Array) -> bool:
	for root in roots:
		if root is Control and is_instance_valid(root) and root.is_visible_in_tree():
			return true
	return false


static func _has_player(player: int) -> bool:
	return player >= 0 and player < CoopService.connected_players.size()


# Scrolls the innermost ScrollContainer under pos (viewport coordinates, like the events _input
# gets) inside root that has more content than room, by one wheel step. False: nothing to scroll.
static func scroll_at(root, pos: Vector2, step: int) -> bool:
	if not (root is Control) or not is_instance_valid(root) or not root.is_visible_in_tree():
		return false
	var found := []
	_collect(root, pos, found)
	for i in range(found.size() - 1, -1, -1):
		var scroll: ScrollContainer = found[i]
		if can_scroll(scroll):
			scroll.scroll_vertical += step * STEP
			return true
	return false


# BaseSelection._can_scroll_vertically (some hint labels are ScrollContainers that never scroll).
static func can_scroll(scroll: ScrollContainer) -> bool:
	return (
		scroll.is_visible_in_tree()
		and scroll.scroll_vertical_enabled
		and scroll.get_v_scrollbar().max_value > scroll.rect_size.y
	)


# The ScrollContainers under pos, outermost first; what a clipping parent cuts off is not under it.
static func _collect(node: Node, pos: Vector2, found: Array) -> void:
	if node is CanvasItem and not node.visible:
		return
	if node is Control:
		var inside: bool = rect_of(node).has_point(pos)
		if not inside and (node.rect_clip_content or node is ScrollContainer):
			return
		if inside and node is ScrollContainer:
			found.append(node)
	for child in node.get_children():
		_collect(child, pos, found)


static func rect_of(control: Control) -> Rect2:
	return control.get_global_transform_with_canvas().xform(Rect2(Vector2.ZERO, control.rect_size))
