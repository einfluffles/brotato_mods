extends Button
# "Endless++" next to the game's Endless switch (run options, wave-20 shop). It opens a list of
# the four rules drawn with the game's switch images, as the zone button opens its list. Only
# player 1 changes them (Settings.can_change); a co-op FocusEmulator drives the list as the
# game's own OptionButton lists, and the cursor stays on this button meanwhile.

signal rules_changed

const ButtonSettings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const ON_ICON := preload("res://ui/menus/global/check_button_on.png")
const OFF_ICON := preload("res://ui/menus/global/check_button_off.png")
const ARROW := preload("res://ui/menus/global/triangle_down_icon.png")
const FONT := preload("res://resources/fonts/actual/base/font_26.tres")
const HOVER := preload("res://resources/themes/button_styles/button_hover.tres")
const CLOSE_ACTIONS := ["ui_cancel", "ui_pause"]
const SWALLOW_MSEC := 1000

var popup := PopupMenu.new()
var _swallow_until := 0  # the release of the press that closed the list is not the screen's


func _init() -> void:
	name = "EndlessRulesButton"
	text = ButtonSettings.TITLE_KEY
	icon = ARROW
	icon_align = ALIGN_RIGHT
	align = ALIGN_LEFT
	clip_text = true
	add_font_override("font", FONT)
	add_stylebox_override("hover_pressed", HOVER)
	popup.name = "EndlessRulesList"
	popup.add_font_override("font", FONT)
	for i in ButtonSettings.IDS.size():
		popup.add_icon_item(OFF_ICON, ButtonSettings.NAME_KEYS[i], i)
	add_child(popup)
	connect("pressed", self, "_on_pressed")
	popup.connect("id_pressed", self, "_on_id_pressed")
	popup.connect("popup_hide", self, "_on_popup_hide")


func _ready() -> void:
	refresh()


func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and is_inside_tree():
		refresh()


func refresh() -> void:
	disabled = not ButtonSettings.can_change(0)
	if disabled and popup.visible:
		popup.hide()


func open() -> void:
	refresh()
	if disabled:
		return
	_update_items()
	var rect := get_global_rect()
	popup.rect_min_size = Vector2(rect.size.x, 0)
	popup.rect_size = popup.get_combined_minimum_size()
	var at := rect.position + Vector2(0, rect.size.y)
	if at.y + popup.rect_size.y > get_viewport_rect().size.y:
		at.y = rect.position.y - popup.rect_size.y
	popup.rect_global_position = at
	popup.set_current_index(0)
	popup.popup()
	if not RunData.is_coop_run:
		popup.grab_focus()
		return
	# The list took the focus: player 1's cursor stays here, as FocusEmulator does for the game's
	# OptionButton lists (it drives the list while it is the modal on top).
	var emulator = Utils.get_focus_emulator(0)
	if emulator != null and emulator.focused_control != self:
		emulator.focused_control = self


# The player behind a press of control: a FocusEmulator's, else 0 for the mouse when player 1
# holds it (in co-op a gamepad player 1 never clicks), else -1.
static func presser(control: Control) -> int:
	var player: int = FocusEmulatorSignal.get_player_index(control)
	if player == -1 and not (RunData.is_coop_run and CoopService.is_player_using_gamepad(0)):
		return 0
	return player


func _on_pressed() -> void:
	if ButtonSettings.can_change(presser(self)):
		open()


func _on_id_pressed(id: int) -> void:
	if id < 0 or id >= ButtonSettings.IDS.size() or not ButtonSettings.can_change(presser(popup)):
		return
	var rules := ButtonSettings.shown()
	rules[ButtonSettings.IDS[id]] = not rules[ButtonSettings.IDS[id]]
	if ButtonSettings.set_rules(rules, 0):
		_update_items()
		emit_signal("rules_changed")


func _update_items() -> void:
	var rules := ButtonSettings.shown()
	for i in ButtonSettings.IDS.size():
		popup.set_item_icon(i, ON_ICON if rules[ButtonSettings.IDS[i]] else OFF_ICON)


func _on_popup_hide() -> void:
	if not RunData.is_coop_run and is_visible_in_tree():
		grab_focus()


# Cancel or pause closes the list and goes no further (the screen would go back or pause).
func _input(event: InputEvent) -> void:
	if popup.visible:
		for action in CLOSE_ACTIONS:
			if Utils.is_player_action_pressed(event, 0, action):
				popup.hide()
				_swallow_until = OS.get_ticks_msec() + SWALLOW_MSEC
				get_tree().set_input_as_handled()
				return
	elif OS.get_ticks_msec() < _swallow_until:
		for action in CLOSE_ACTIONS:
			if Utils.is_player_action_released(event, 0, action):
				_swallow_until = 0
				get_tree().set_input_as_handled()
				return
