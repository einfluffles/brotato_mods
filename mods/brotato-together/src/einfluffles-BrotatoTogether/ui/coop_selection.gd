extends Node
# Co-op character selection on the machine that runs it. Every empty slot shows "Player N" and
# the game's hold-to-join hint (the game shows it in the next free slot only, and not before the
# first player joined); players pick their colour with ui_info (F / Y), unused on this screen.
# While the host's player has not joined, remote holds do not count (CoopService.bt_holds_wait):
# a client's copy says so in place of the hint, and the host's screen asks its player to join.

const ScenePaths := preload("res://mods-unpacked/einfluffles-BrotatoTogether/ui/scene_paths.gd")
const SLOT_LABEL := "BrotatoTogetherSlotLabel"
const COLOR_HINT := "BrotatoTogetherColorHint"
const WAIT_LABEL := "BrotatoTogetherWaitForHost"  # in a slot
const CENTER_LABEL := "BrotatoTogetherHostFirst"  # next to the game's big hold-to-join hint
const WAIT_TEXT := "BT_WAIT_HOST_JOIN"  # translation keys: the labels translate them
const HOST_TEXT := "BT_HOST_JOIN_FIRST"
const LABEL_THEME_PATH := "res://resources/themes/small_label_theme.tres"  # the slot hint's
const HIDDEN_META := "bt_hidden_for_host"  # the big hint, hidden here while a client waits
const COLOR_ACTION := "ui_info"
const ICON_SIZE := 40
const HINT_MARGIN := 32  # from the screen's right edge, like the Back button's from the left
const HINT_TOP := 26  # the DLC bar's top in co-op (ItemSetBar.horizontal_position)

var _scene: Node = null
var _color_hint: Control = null


func _ready() -> void:
	CoopService.connect("bt_player_colors_changed", self, "_on_colors_changed")


static func is_character_selection(scene: Node) -> bool:
	return scene != null and scene.filename == MenuData.character_selection_scene


func _current() -> Node:
	var scene := get_tree().current_scene
	if not is_character_selection(scene) or not scene.is_inside_tree():
		_scene = null
		_color_hint = null
		return null
	if scene != _scene:
		_scene = scene
		_color_hint = null
	return scene


func _process(_delta: float) -> void:
	var scene := _current()
	if scene == null or not scene.has_method("_get_coop_join_panels"):
		return
	var count: int = CoopService.connected_players.size()
	var connecting: int = CoopService.connection_progress.size()
	# On a client's copy the host listens: its join progress says so (sync/menu_puppet.gd).
	var listening: bool = CoopService.listening_for_inputs or CoopService.bt_remote_progress != null
	var open: bool = RunData.is_coop_run and listening
	var client_wait: bool = open and CoopService.bt_remote_host_first
	var host_wait: bool = (
		open
		and CoopService.bt_remote_progress == null
		and CoopService.bt_has_remote()
		and CoopService.bt_holds_wait(scene)
	)
	var panels: Array = scene._get_coop_join_panels()
	for i in panels.size():
		var panel = panels[i]
		if panel == null:
			continue
		var free: bool = open and i >= count + connecting
		var hint: bool = free and not client_wait
		if panel.instructions_visible != hint:
			panel.instructions_visible = hint
		_slot_label(panel, i)
		_wait_label(panel, free and client_wait)
	_update_center(scene, client_wait, host_wait)
	_update_color_hint(scene, count)


func _slot_label(panel: Control, i: int) -> void:
	var label: Label = panel.get_node_or_null(SLOT_LABEL)
	if label == null:
		label = Label.new()
		label.name = SLOT_LABEL
		label.align = Label.ALIGN_CENTER
		label.valign = Label.VALIGN_TOP
		# A Label centres itself vertically in a container, right over the game's hold-to-join hint.
		label.size_flags_vertical = 0  # shrink to the top (Godot 3 has no SIZE_SHRINK_BEGIN)
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		panel.add_child(label)
	var text: String = Text.text("COOP_PLAYER", [str(i + 1)])
	if label.text != text:
		label.text = text
	label.add_color_override("font_color", CoopService.get_player_color(i))


# In the middle of the slot, where the game's hint is.
static func _wait_label(panel: Control, shown: bool) -> void:
	var label: Label = panel.get_node_or_null(WAIT_LABEL)
	if label == null:
		if not shown:
			return
		label = Label.new()
		label.name = WAIT_LABEL
		label.theme = load(LABEL_THEME_PATH)
		label.text = WAIT_TEXT
		label.align = Label.ALIGN_CENTER
		label.valign = Label.VALIGN_CENTER
		label.autowrap = true
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		panel.add_child(label)
	if label.visible != shown:
		label.visible = shown


# The game's big hint (no player in yet, RunData.get_player_count): on a client that waits for the
# host, the wait text in its place; on the host, its own text under it.
static func _update_center(scene: Node, client_wait: bool, host_wait: bool) -> void:
	var hint = scene.get("_coop_join_instructions")
	if not hint is Control:
		return
	var label: Label = hint.get_parent().get_node_or_null(CENTER_LABEL)
	if label == null:
		if not client_wait and not host_wait:
			return
		label = Label.new()
		label.name = CENTER_LABEL
		label.align = Label.ALIGN_CENTER
		label.valign = Label.VALIGN_CENTER
		label.autowrap = true
		label.size_flags_vertical = Control.SIZE_EXPAND_FILL  # as the hint: no other row moves
		label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		hint.get_parent().add_child_below_node(hint, label)
	var center: bool = RunData.is_coop_run and RunData.get_player_count() == 0
	if client_wait:
		if hint.visible:
			hint.visible = false
			hint.set_meta(HIDDEN_META, true)
	elif hint.has_meta(HIDDEN_META):
		hint.remove_meta(HIDDEN_META)
		hint.visible = center
	var text: String = WAIT_TEXT if client_wait else HOST_TEXT
	if label.text != text:
		label.text = text
	var shown: bool = center and (client_wait or host_wait)
	if label.visible != shown:
		label.visible = shown


func _update_color_hint(scene: Node, count: int) -> void:
	if _color_hint == null or not is_instance_valid(_color_hint):
		_color_hint = _add_color_hint(scene)
	if _color_hint != null:
		_color_hint.visible = RunData.is_coop_run and count > 0


# In the free strip at the top right, level with the Back button. A child of the scene root, so
# it takes no space in the game's containers (under the title it pushed the grid down).
func _add_color_hint(scene: Node) -> Control:
	if scene.get_node_or_null("MarginContainer/VBoxContainer/Title") == null:
		return null
	var row := color_hint_row()
	row.name = COLOR_HINT
	row.anchor_left = 1.0
	row.anchor_right = 1.0
	row.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	row.margin_left = -HINT_MARGIN
	row.margin_right = -HINT_MARGIN
	row.margin_top = HINT_TOP
	row.margin_bottom = HINT_TOP + ICON_SIZE  # grows to the label's height (~46): ends by y 75
	# Drawn right after the Back button: under the cursors (focus emulators) and popups.
	var back: Node = scene.get_node_or_null("BackButton")
	if back != null:
		scene.add_child_below_node(back, row)
	else:
		scene.add_child(row)
	return row


static func color_hint_row() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGN_CENTER
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_constant_override("separation", 10)
	add_icon(row, CoopService.get_input_type_key_texture(
		COLOR_ACTION, CoopService.PlayerType.KEYBOARD_AND_MOUSE, 0
	))
	var slash := Label.new()
	slash.text = "/"
	row.add_child(slash)
	add_icon(row, CoopService.get_input_type_key_texture(
		COLOR_ACTION, CoopService.PlayerType.GAMEPAD_XBOX, 0
	))
	var label := Label.new()
	label.text = "BT_CHANGE_COLOR"  # a translation key: the label translates it
	row.add_child(label)
	return row


static func add_icon(row: Control, texture: Texture) -> void:
	var icon := TextureRect.new()
	icon.texture = texture
	icon.expand = true
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.rect_min_size = Vector2(ICON_SIZE, ICON_SIZE)
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(icon)


func _input(event: InputEvent) -> void:
	if not RunData.is_coop_run or _current() == null:
		return
	if not (event is InputEventKey or event is InputEventJoypadButton or event is InputEventAction):
		return
	for p in CoopService.connected_players.size():
		if Utils.is_player_action_pressed(event, p, COLOR_ACTION):
			CoopService.bt_cycle_color(p, 1)
			return


# The game reads player colours when it builds/styles things: restyle what is on screen now.
func _on_colors_changed() -> void:
	var scene := _current()
	if scene == null:
		return
	for emulator in ScenePaths.find_focus_emulators(scene):
		var control = emulator.focused_control
		if control != null and is_instance_valid(control) and emulator.has_method(
			"_update_focus_style_for_players"
		):
			emulator._update_focus_style_for_players(control)
		emulator.update()
	var panels: Array = scene._get_panels() if scene.has_method("_get_panels") else []
	for i in panels.size():
		_restyle_panel(panels[i], i)
	var locked: Array = scene._get_locked_panels() if scene.has_method("_get_locked_panels") else []
	for panel in locked:
		if panel != null and panel.player_color_index >= 0:
			panel.player_color_index = panel.player_color_index
	if scene.has_method("_get_coop_join_panels"):
		for panel in scene._get_coop_join_panels():
			if panel != null:
				panel._reset_join_progress()
				panel.update_indicators(
					CoopService.connected_players, CoopService.connection_progress
				)


# CharacterPanelUI colours the name and its left panel in set_data (co-op only).
func _restyle_panel(panel, i: int) -> void:
	if panel == null or panel.player_color_index < 0:
		return
	panel._update_stylebox()
	var name_label = panel.get("_characterName")
	var left = panel.get("_left_panel_color")
	if RunData.is_coop_run and name_label is Control and left is Control and panel.item_data != null:
		name_label.modulate = CoopService.player_colors[i]
		var tint: Color = CoopService.player_colors[i]
		tint.v = 0.5
		tint.a = 0.35
		left.self_modulate = tint
