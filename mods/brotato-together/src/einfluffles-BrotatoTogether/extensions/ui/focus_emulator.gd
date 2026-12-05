extends "res://ui/menus/global/focus_emulator.gd"
# - A grid several cursors share scrolls after this machine's own players only (SharedScroll).
# - The mouse wheel on a co-op screen scrolls the mouse player's own panel (WheelScroll).
# - Host: the mouse over a remote player's panel goes no further (MouseOwner).
# - A control freed while it holds the cursor is dropped before the game's code touches it: the
#   game reads focused_control in _draw, _input and its setters, and a release build crashes on
#   a freed one. The mod moves its own cursors off a control before it frees one; this is the
#   safety net for any other path.

const SharedScroll := preload("res://mods-unpacked/einfluffles-BrotatoTogether/ui/shared_scroll.gd")
const WheelScroll := preload("res://mods-unpacked/einfluffles-BrotatoTogether/ui/wheel_scroll.gd")
const MouseOwner := preload("res://mods-unpacked/einfluffles-BrotatoTogether/ui/mouse_owner.gd")
const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const LOG_NAME := "einfluffles-BrotatoTogether:FocusEmulator"
const WARN_INTERVAL_MSEC := 10000
const INPUT_SYNC := "/root/ModLoader/einfluffles-BrotatoTogether/InputSync"
# Accept presses closer together count as one on a pick (_handle_input). A double tap is well
# under it; a reaction to the pick showing (about 250 ms to see and press) is not.
const ACCEPT_BURST_MSEC := 300

var freed_drops := 0  # controls dropped because they were freed
# Instance id of focused_control, 0 without one: a freed control cannot be asked anything, and
# a debug build even reads it as null, so whether it still exists is looked up by id.
var _cursor_id := 0
var _warned_msec := -WARN_INTERVAL_MSEC
var _unwarned := 0  # drops since the last warning that did not log one
var _accept_msec := -1000000  # this player's last accept press


func _ensure_control_visible(control: Control) -> void:
	var scroll = _find_parent_scroll_container(control)
	if scroll != null and not SharedScroll.follows(self, scroll):
		return
	._ensure_control_visible(control)


# Godot 3 calls _input and _process of every script level, this extension's first: the game's
# own (input on the cursor, the redraw) then finds a live control or none. A wheel event this
# handles (a co-op screen) goes no further than the game's _input of this emulator, nor does the
# host's mouse over this emulator's remote player's panel (the GUI then drops its hover).
func _input(event: InputEvent) -> void:
	_drop_freed_control()
	if WheelScroll.handle(get_parent(), event):
		get_tree().set_input_as_handled()
	elif MouseOwner.is_remote_area(self, event):
		get_tree().set_input_as_handled()
		MouseOwner.drop_hover(get_tree(), event)


func _process(_delta: float) -> void:
	_drop_freed_control()


# A player who locked in on a selection screen keeps the cursor on the pick until cancel or
# accept again undoes it, or the screen moves on (the game lets it wander, and accept there
# replaced the character). A client's copy leaves that to the host. An accept right after the
# one before (accept_window_msec) is spent: a double tap keeps the pick.
func _handle_input(event: InputEvent) -> bool:
	var accept: bool = Utils.is_maybe_action_pressed(event, "ui_accept_%s" % _device)
	var burst: bool = accept and OS.get_ticks_msec() - _accept_msec < accept_window_msec()
	if accept:
		_accept_msec = OS.get_ticks_msec()
	if not _locked_in():
		return ._handle_input(event)
	if accept:
		if not burst and not Puppet.is_active():
			get_parent()._clear_selected_element(player_index)
		return true
	for action in _ui_move_action_names():
		if event.is_action("%s_%s" % [action, _device]):
			return true
	return false


# Host: Godot's focus moved by the host's mouse (a click on the shared character grid, a hover
# that grabs focus) is not a remote player's move (MouseOwner).
func _on_focus_changed(control: Control) -> void:
	if not _locked_in() and not MouseOwner.keeps_cursor(player_index, control):
		._on_focus_changed(control)


# A remote player sees its pick later still (InputSync.menu_lag_msec): a second press before it
# showed is no reaction to it either.
func accept_window_msec() -> int:
	var input_sync = get_node_or_null(INPUT_SYNC)
	return ACCEPT_BURST_MSEC + (input_sync.menu_lag_msec(_device) if input_sync != null else 0)


func _locked_in() -> bool:
	var selected = get_parent().get("_has_player_selected")
	return (
		RunData.is_coop_run
		and selected is Array
		and player_index >= 0
		and player_index < selected.size()
		and selected[player_index]
	)


func _set_focused_control(control: Control) -> void:
	_drop_freed_control(false)  # the caller names the next control
	._set_focused_control(control)


func _set_player_index(value: int) -> void:
	_drop_freed_control(false)
	._set_player_index(value)


func _set_focused_control_with_style(control: Control, emit_signals: bool) -> void:
	._set_focused_control_with_style(control, emit_signals)
	_cursor_id = focused_control.get_instance_id() if is_instance_valid(focused_control) else 0


func _clear_focused_control() -> void:
	if _cursor_freed():
		_drop_freed_control(false)
	else:
		._clear_focused_control()
	_cursor_id = 0


func _cursor_freed() -> bool:
	return _cursor_id != 0 and instance_from_id(_cursor_id) == null


# Forgets a freed focused_control without touching it. move: the cursor goes to the control now
# at its place (the game's own recovery in _handle_input picks the same one, but through the
# freed control).
func _drop_freed_control(move := true) -> void:
	if not _cursor_freed():
		return
	var parent = _focused_parent
	var index := _focused_control_index
	focused_control = null
	_focused_control_index = -1
	_focused_parent = null
	_cursor_id = 0
	freed_drops += 1
	var replacement: Control = _control_at(parent, index) if move and player_index >= 0 else null
	_warn_freed(parent, index, replacement)
	if replacement != null:
		_set_focused_control_with_style(replacement, true)


# The live, visible control at index in parent (the last one if there are fewer), one this
# emulator can focus; null if none.
func _control_at(parent, index: int) -> Control:
	if not is_instance_valid(parent) or not parent.is_inside_tree() or index < 0:
		return null
	var count: int = parent.get_child_count()
	if count == 0:
		return null
	var control = parent.get_child(int(min(index, count - 1)))
	if (
		not (control is Control)
		or control.is_queued_for_deletion()
		or not control.is_visible_in_tree()
		or _find_control_base_data(control) == null
	):
		return null
	return control


func _warn_freed(parent, index: int, replacement: Control) -> void:
	var now := OS.get_ticks_msec()
	if now - _warned_msec < WARN_INTERVAL_MSEC:
		_unwarned += 1
		return
	var where := "a freed parent"
	if is_instance_valid(parent) and parent.is_inside_tree():
		where = str(parent.get_path())
	var text := "Player %d's cursor was on a control that was freed (child %d of %s); %s" % [
		player_index,
		index,
		where,
		"moved to %s" % replacement.name if replacement != null else "the cursor is cleared",
	]
	if _unwarned > 0:
		text += " (%d more since the last warning)" % _unwarned
	ModLoaderLog.warning(text, LOG_NAME)
	_warned_msec = now
	_unwarned = 0
