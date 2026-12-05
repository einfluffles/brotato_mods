extends Node
# Client: the host's menus outside battle and shop as the game's own scenes, built from the
# host's state (sync/menu_sync.gd) and deciding nothing. The grids come from the host's element
# lists (session/puppet_menu.gd); all input still goes to the host.

const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const PuppetMenu := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet_menu.gd"
)
const MenuSync := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/menu_sync.gd")
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const VirtualDevices := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/virtual_devices.gd"
)
const SoundRelay := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/session/sound_relay.gd"
)
const SharedScroll := preload("res://mods-unpacked/einfluffles-BrotatoTogether/ui/shared_scroll.gd")
# Loaded with the copy: its game classes compiled at mod init break the shop hints' scripts.
const MOUSE_SCRIPT := "res://mods-unpacked/einfluffles-BrotatoTogether/sync/end_run_mouse.gd"
const LOG_NAME := "einfluffles-BrotatoTogether:MenuPuppet"
const CHARACTERS := "character_selection"
const WEAPONS := "weapon_selection"
const END_RUN := "coop_end_run"
const RESUME := MenuSync.RESUME
# The host names its screen by kind only; the scene is this machine's own.
const SCENES := {
	CHARACTERS: "res://ui/menus/run/character_selection.tscn",
	WEAPONS: "res://ui/menus/run/weapon_selection.tscn",
	"difficulty_selection": "res://ui/menus/run/difficulty_selection/difficulty_selection.tscn",
	END_RUN: "res://ui/menus/run/coop_end_run.tscn",
	RESUME: "res://ui/menus/shop/coop_resume.tscn",
}
const GLASS := "BrotatoTogetherGlass"
const END_RUN_MOUSE := "BrotatoTogetherEndRunMouse"
const LOADING_TIMEOUT_MSEC := 10000
const MAX_PLAYERS := 4
const MAX_ELEMENTS := 400
const MAX_ID_LENGTH := 96

var state_stream: Node = null
var input_sync: Node = null  # its local_input_blocked: the lobby popup has the mouse

var _screen := 0  # the host screen the copy stands for
var _kind := ""
var _scene_id := 0  # the copy, once it is ready
var _loading_msec := -LOADING_TIMEOUT_MSEC
var _state := {}  # the latest state of _screen
var _grids_key := 0  # hash of the inventories the copy was built from
var _items := {}  # my_id -> item of this machine
var _join_received = null  # the host's last join progress (_apply_join)
var _pages := []  # the host's end-of-run pages as last applied (-1: none)


func _ready() -> void:
	pause_mode = PAUSE_MODE_PROCESS


func setup(session: Node) -> void:
	session.transport.connect("lobby_left", self, "_on_lobby_left", [session.transport])


# False: not a screen with a copy (title screen, a page of it); the caller shows the waiting
# screen.
func show(state: Dictionary) -> bool:
	var kind = state.get("kind")
	var grids = state.get("grids")
	# A host choosing for a solo run has no co-op screen to copy.
	if not SCENES.has(kind) or typeof(grids) != TYPE_DICTIONARY or state.get("coop") == false:
		forget()
		return false
	_set_own_player(state)
	var scene := current()
	if state.screen != _screen or (scene == null and not _is_loading()):
		return _enter(kind, state)
	_state = state
	if scene != null:
		_apply(scene, state)
	return true  # else: applied when the copy is ready


# The copy of the host's screen, null while there is none (or it still loads).
func current() -> Node:
	var scene := get_tree().current_scene
	if scene == null or _scene_id == 0 or scene.get_instance_id() != _scene_id:
		return null
	return scene


func forget() -> void:
	_stop_watching_scenes()
	_screen = 0
	_kind = ""
	_scene_id = 0
	_loading_msec = -LOADING_TIMEOUT_MSEC
	_state = {}
	CoopService.bt_remote_progress = null
	CoopService.bt_remote_host_first = false
	_join_received = null
	_pages = []
	SharedScroll.clear_own_player()


# The shared character grid scrolls after this machine's player (`you`, -1: a spectator).
static func _set_own_player(state: Dictionary) -> void:
	var you = state.get("you")
	SharedScroll.set_own_player(you if typeof(you) == TYPE_INT else -1)


func _is_loading() -> bool:
	return _scene_id == 0 and OS.get_ticks_msec() - _loading_msec < LOADING_TIMEOUT_MSEC


func _enter(kind: String, state: Dictionary) -> bool:
	var grids: Dictionary = state.grids
	var run := {}
	var keep := false  # the client's own run state stands in for one it could not read
	if kind in MenuSync.RUN_KINDS:
		run = RunStateCodec.decode(grids.get("run"))
		keep = run.empty() and _keeps_run(kind, grids.get("run"), _count(state))
		if run.empty() and not keep:
			ModLoaderLog.error("No run state for the host's %s" % kind, LOG_NAME)
			forget()
			return false
	forget()
	_screen = state.screen
	_kind = kind
	_state = state
	_set_own_player(state)
	Puppet.set_active(true)
	var count := _count(state)
	VirtualDevices.fill_puppet_slots(count)
	if keep:
		RunData.run_won = grids.get("won") == true
	elif run.empty():
		RunData.reset()
		RunData.set_player_count(count)
	else:
		RunStateCodec.apply(run)
		RunData.run_won = grids.get("won") == true
	RunData.set_coop_run(true)
	RunData.play_mode = RunData.PlayMode.COOP
	# CharacterSelection keeps the slots only on this path (init_coop_service).
	RunData.menu_selection_back = kind == CHARACTERS
	Utils.reset_last_elt_selected()
	_items = {}  # the item lists may have changed (the host's DLC)
	_grids_key = hash(grids.get("inventories"))
	PuppetMenu.set_inventories(_inventories(grids.get("inventories")))
	get_tree().paused = false
	if not get_tree().is_connected("node_added", self, "_on_node_added"):
		get_tree().connect("node_added", self, "_on_node_added")
	_loading_msec = OS.get_ticks_msec()
	if get_tree().change_scene(SCENES[kind]) != OK:
		ModLoaderLog.error("Could not load %s" % SCENES[kind], LOG_NAME)
		forget()
		return false
	return true


func _on_node_added(node: Node) -> void:
	if _kind != "" and node.filename == SCENES[_kind] and node.get_parent() == get_tree().root:
		node.connect("ready", self, "_on_scene_ready", [node], CONNECT_ONESHOT)
		node.connect("tree_exited", self, "_on_scene_exited", [], CONNECT_ONESHOT)
		SoundRelay.set_muted(true)


func _on_scene_exited() -> void:
	SoundRelay.set_muted(false)


# Also on the way out of a closing game, after the tree let go of this node: nothing to stop.
func _stop_watching_scenes() -> void:
	if not is_inside_tree():
		return
	if get_tree().is_connected("node_added", self, "_on_node_added"):
		get_tree().disconnect("node_added", self, "_on_node_added")


func _on_scene_ready(scene: Node) -> void:
	_stop_watching_scenes()
	_scene_id = scene.get_instance_id()
	CoopService.listening_for_inputs = false
	if _kind == END_RUN:
		# Popups, pages and the wheel for looking; the buttons get no mouse event.
		var mouse: Node = load(MOUSE_SCRIPT).new()
		mouse.name = END_RUN_MOUSE
		mouse.menu_puppet = self
		scene.add_child(mouse)
	else:
		# The mouse never reaches the copy's controls (Back, the run options).
		var glass := Control.new()
		glass.name = GLASS
		glass.anchor_right = 1.0
		glass.anchor_bottom = 1.0
		glass.mouse_filter = Control.MOUSE_FILTER_STOP
		scene.add_child(glass)
	if scene.get("_button_pressed") == false:
		scene._button_pressed = true  # BaseEndRun: restart / new run / exit are the host's
	if _kind == RESUME:
		# CoopResume steps to the next saved player on every join and then loads the shop, and
		# goes to the title screen on cancel: the host's state decides both here.
		CoopService.disconnect("connected_players_updated", scene, "_on_connected_players_updated")
		scene.set_process_input(false)
	_apply(scene, _state)
	if state_stream != null:
		state_stream.retry()  # the cursors that waited for this scene


func _process(delta: float) -> void:
	var scene := current()
	if scene == null or _state.empty():
		return
	if _kind == CHARACTERS or _kind == RESUME:
		_advance_join(delta)
	# The scene's own handlers (a cursor arriving, its deferred first focus) clear selections
	# and turn the join listening back on; the host's state stands.
	CoopService.listening_for_inputs = false
	_apply_selected(scene, _state)
	var focused: Control = scene.get_focus_owner()
	if focused != null and scene.is_a_parent_of(focused):
		focused.release_focus()  # the keyboard presses nothing here


func _apply(scene: Node, state: Dictionary) -> void:
	var inventories = state.grids.get("inventories")
	var grids_changed: bool = hash(inventories) != _grids_key
	if grids_changed:
		_grids_key = hash(inventories)
		PuppetMenu.set_inventories(_inventories(inventories))
	var count := _count(state)
	if count != CoopService.connected_players.size() and _grid_ready_for(count):
		# CharacterSelection builds a joining player's grid from this (the host's list above).
		VirtualDevices.fill_puppet_slots(count)
		CoopService.emit_signal("connected_players_updated", CoopService.connected_players)
	if grids_changed:
		_apply_grids(scene, inventories)
	_apply_selected(scene, state)
	var host_first = state.get("host_first")
	CoopService.bt_remote_host_first = (
		_kind == CHARACTERS and typeof(host_first) == TYPE_BOOL and host_first
	)
	if _kind == CHARACTERS:
		_apply_run_options(scene, state)
		_apply_join(scene, state.get("join"))
		_apply_tiers(scene, inventories)
	elif _kind == WEAPONS:
		_apply_picks(scene, state.get("picks"))
		_apply_character_shown(scene, state.get("character_shown"))
	elif _kind == END_RUN:
		_apply_pages(scene, state.get("pages"))
	elif _kind == RESUME:
		_apply_join(scene, state.get("join"))
		_apply_shown(scene, state.get("shown"))


# The end of a run whose run state came but could not be read (RunStateCodec logged why) shows
# this client's own run state, as of the last wave, when it has the host's players.
static func _keeps_run(kind: String, payload, count: int) -> bool:
	if kind != END_RUN or not RunStateCodec.is_payload(payload) or count == 0:
		return false
	if RunData.get_player_count() != count:
		return false
	ModLoaderLog.warning("End of run: shows this client's own run state", LOG_NAME)
	return true


static func _count(state: Dictionary) -> int:
	return int(clamp(state.get("count", 0), 0, MAX_PLAYERS))


# The host's state names a joining player before its grids carry the character grid. The player
# is added once they do: CharacterSelection puts its cursor on the grid's first element.
func _grid_ready_for(count: int) -> bool:
	if _kind != CHARACTERS or count <= CoopService.connected_players.size():
		return true
	var elements = PuppetMenu.elements(0)
	return elements == null or not elements.empty()


# An id this machine does not know (content only the host has) is left out and logged: the
# cursors behind it are then one off.
func _inventories(inventories) -> Array:
	var built := []
	if typeof(inventories) != TYPE_ARRAY:
		return built
	for inventory in inventories.slice(0, MAX_PLAYERS - 1):
		var elements := []
		var unlocked := []
		for entry in _entries(inventory):
			if entry[1] & MenuSync.FLAG_RANDOM:
				continue
			var item = _find_item(entry[0])
			if item == null:
				ModLoaderLog.warning("The host offers %s, unknown here" % entry[0], LOG_NAME)
				continue
			item = item.duplicate()
			item.tier = entry[2]
			elements.append(item)
			if not entry[1] & MenuSync.FLAG_LOCKED:
				unlocked.append(item.my_id_hash)
		built.append({"elements": elements, "unlocked": unlocked})
	return built


# One inventory of the grids as [[id, flags, tier]] (network data).
static func _entries(inventory) -> Array:
	var entries := []
	if typeof(inventory) != TYPE_ARRAY:
		return entries
	for entry in inventory.slice(0, MAX_ELEMENTS - 1):
		if typeof(entry) != TYPE_ARRAY or entry.size() != 3:
			continue
		if typeof(entry[0]) != TYPE_STRING or entry[0].length() > MAX_ID_LENGTH:
			continue
		if typeof(entry[1]) != TYPE_INT or typeof(entry[2]) != TYPE_INT:
			continue
		entries.append(entry)
	return entries


func _find_item(my_id: String):
	if _items.empty():
		for list in [
			ItemService.characters, ItemService.weapons, ItemService.items, ItemService.difficulties
		]:
			for item in list:
				_items[item.my_id] = item
	return _items.get(my_id)


# What a grid of the copy shows, like MenuSync._grids describes the host's (without tiers).
static func _shown(inventory: Node) -> Array:
	var shown := []
	for element in MenuSync._elements_of(inventory):
		var locked: bool = element.item != null and element.item.get("is_locked") == true
		shown.append(
			[element.item.my_id if element.item != null else "", element.is_random, locked]
		)
	return shown


# The grids changed while the screen is up (a zone's colours, the first player joining): a grid
# that differs from the host's is built again, as BaseSelection._set_base_ui_player_count does.
func _apply_grids(scene: Node, inventories) -> void:
	if typeof(inventories) != TYPE_ARRAY or not scene.has_method("_get_inventories"):
		return
	var own: Array = scene._get_inventories()
	for i in min(own.size(), inventories.size()):
		var wanted := []
		for entry in _entries(inventories[i]):
			if entry[1] & MenuSync.FLAG_RANDOM or _find_item(entry[0]) != null:
				wanted.append(
					[
						entry[0],
						entry[1] & MenuSync.FLAG_RANDOM != 0,
						entry[1] & MenuSync.FLAG_LOCKED != 0,
					]
				)
		if _shown(own[i]) != wanted and own[i].is_visible_in_tree():
			_rebuild(scene, own[i], i)


func _rebuild(scene: Node, inventory: Node, index: int) -> void:
	var cursors := {}  # emulator -> element index
	for p in MAX_PLAYERS:
		var emulator = Utils.get_focus_emulator(p, scene)
		var control = emulator.focused_control if emulator != null else null
		if control != null and is_instance_valid(control) and control.get_parent() == inventory:
			cursors[emulator] = control.get_index()
			emulator.focused_control = null
	var possible: Array = scene._get_all_possible_elements(index)
	scene.displayed_elements[index] = scene._get_displayed_elements(
		possible, scene._get_unlocked_elements(index)
	)
	inventory.clear_elements()
	if possible.size() > 1 and scene.add_random_element:
		inventory.add_special_element(scene.random_icon, true)
	inventory.set_elements(scene.displayed_elements[index], false, false)
	scene._refresh_item_set_requirements()
	for emulator in cursors:
		var last: int = inventory.get_child_count() - 1
		if last >= 0:
			emulator.focused_control = inventory.get_child(int(min(cursors[emulator], last)))


# The colour of a character cell is the highest danger level beaten with that character.
# CharacterSelectionInventory.update_elements_color would take it from this machine's progress.
func _apply_tiers(scene: Node, inventories) -> void:
	if typeof(inventories) != TYPE_ARRAY or inventories.empty():
		return
	var entries := _entries(inventories[0])
	var elements := MenuSync._elements_of(scene._get_inventories()[0])
	for i in min(entries.size(), elements.size()):
		var element = elements[i]
		if element.item == null or element.item.my_id != entries[i][0]:
			continue
		if element.item.tier != entries[i][2]:
			var item = element.item.duplicate()
			item.tier = entries[i][2]
			element.item = item
			element.update_background_color()


# BaseSelection._has_player_selected and the panel's "selected" look, without the game's
# _set_selected_element (it ends the screen once everybody selected).
func _apply_selected(scene: Node, state: Dictionary) -> void:
	var has_selected = scene.get("_has_player_selected")
	var selected = state.get("selected")
	if not (has_selected is Array) or typeof(selected) != TYPE_ARRAY:
		return
	var panels: Array = scene._get_panels()
	var characters = scene.get("_player_characters")
	for p in min(RunData.get_player_count(), has_selected.size()):
		var wanted: bool = p < selected.size() and selected[p] == true
		has_selected[p] = wanted
		# A panel showing the player's character is not shown as selected (WeaponSelection._input).
		var look: bool = wanted and not _character_shown(state, p)
		if panels[p].selected != look:
			panels[p].selected = look
		if characters is Array:
			# CharacterSelection: a chosen character keeps its panel while the cursor moves on.
			if wanted and characters[p] == null:
				var element = scene._latest_focused_element[p]
				characters[p] = element.item if is_instance_valid(element) else null
			elif not wanted:
				characters[p] = null


# Zone, its background, and the endless toggle, without the scene's own handlers (they write
# ProgressData.settings).
func _apply_run_options(scene: Node, state: Dictionary) -> void:
	var endless = state.get("endless")
	if typeof(endless) == TYPE_BOOL:
		RunData.is_endless_run = endless
		if scene._endless_button.pressed != endless:
			scene._endless_button.set_pressed_no_signal(endless)
	if not scene._coop_button.pressed:
		scene._coop_button.set_pressed_no_signal(true)
	var zone = state.get("zone")
	if typeof(zone) != TYPE_ARRAY or zone.size() != 2:
		return
	if typeof(zone[0]) != TYPE_INT or typeof(zone[1]) != TYPE_BOOL:
		return
	# get_meta logs an engine error for a missing key, even with a default.
	if scene.has_meta("bt_zone") and scene.get_meta("bt_zone") == zone:
		return
	var button: OptionButton = scene._zone_selection_button
	var index: int = scene._random_zone_index
	var background: Texture = scene._ui_random_zone_background.texture
	if not zone[1]:
		var data = null
		for known in ZoneService.zones:
			if known.my_id == zone[0]:
				data = known
		if data == null:
			return  # a zone this machine does not have
		RunData.current_zone = zone[0]
		background = data.ui_background
		index = -1  # stays as it is when this machine's button does not offer the zone
		for i in scene._random_zone_index:
			if button.get_item_id(i) == zone[0]:
				index = i
	scene.set_meta("bt_zone", zone)
	if index >= 0:
		button.selected = index
	RunData.reset_background()
	scene._background.texture = background
	for panel in scene._get_panels():
		panel._update_bg()


# null: the host lets nobody join right now. The state comes in steps of 0.1 and a hold takes
# 0.7 s, so _advance_join fills the wheels in between and the host's values only correct them.
func _apply_join(_scene: Node, join) -> void:
	var progress = null
	if typeof(join) == TYPE_ARRAY:
		progress = []
		for value in join.slice(0, MAX_PLAYERS - 1):
			if typeof(value) == TYPE_REAL or typeof(value) == TYPE_INT:
				progress.append(clamp(value, 0.0, 1.0))
	if progress == _join_received:
		return
	var shown = CoopService.bt_remote_progress
	if progress != null and shown is Array and _join_received is Array:
		if shown.size() == progress.size() and _join_received.size() == progress.size():
			for i in progress.size():
				# Lower than the host said before: a new hold. Else the wheel never runs back.
				if progress[i] >= _join_received[i]:
					progress[i] = max(progress[i], shown[i])
	_join_received = progress.duplicate() if progress is Array else null
	CoopService.bt_remote_progress = progress
	CoopService._update_connection_progress()


func _advance_join(delta: float) -> void:
	var shown = CoopService.bt_remote_progress
	if not shown is Array or shown.empty():
		return
	for i in shown.size():
		shown[i] = min(shown[i] + delta / CoopService.HOLD_DURATION, 1.0)
	CoopService._update_connection_progress()


# CoopResume: the saved player the host's screen shows (the next one to join).
static func _apply_shown(scene: Node, shown) -> void:
	if typeof(shown) != TYPE_INT or shown < 0 or shown >= RunData.get_player_count():
		return
	if scene._player_label.player_index != shown:
		scene._update_player_index(shown)


# WeaponSelection: the "x2" on an element a player picked more than once.
func _apply_picks(scene: Node, picks) -> void:
	if typeof(picks) != TYPE_ARRAY:
		return
	var inventories: Array = scene._get_inventories()
	for p in min(RunData.get_player_count(), min(picks.size(), inventories.size())):
		if typeof(picks[p]) != TYPE_ARRAY or scene._get_required_pick_count(p) <= 1:
			continue
		var elements := MenuSync._elements_of(inventories[p])
		var picked := []
		for index in picks[p]:
			if typeof(index) == TYPE_INT and index >= 0 and index < elements.size():
				picked.append(elements[index])
		if picked == scene._picked_elements[p]:
			continue
		scene._picked_elements[p] = picked
		for element in elements:
			scene._update_pick_count_label(element, p)


static func _character_shown(state: Dictionary, p: int) -> bool:
	var shown = state.get("character_shown")
	return typeof(shown) == TYPE_ARRAY and p < shown.size() and shown[p] == true


# WeaponSelection: a player holding ui_info sees their character instead of the weapon under
# their cursor. A player without weapon slots shows it for good (WeaponSelection._ready).
func _apply_character_shown(scene: Node, shown) -> void:
	if typeof(shown) != TYPE_ARRAY:
		return
	var panels: Array = scene._get_panels()
	for p in min(RunData.get_player_count(), min(shown.size(), panels.size())):
		if not RunData.player_has_weapon_slots(p):
			continue
		var panel = panels[p]
		var character = RunData.get_player_character(p)
		var showing: bool = MenuSync.shows_character(panel, character)
		if shown[p] == true and not showing:
			panel.set_data(character, p)
			panel.selected = false
		elif shown[p] == false and showing:
			var element = scene._displayed_panel_data_element[p]
			if element != null and is_instance_valid(element):
				scene._display_element_panel_data(element, p)
			panel.selected = scene._has_player_selected[p]


# A page the mouse turned here (sync/end_run_mouse.gd) stays until the host's page moves.
func _apply_pages(scene: Node, pages) -> void:
	if typeof(pages) != TYPE_ARRAY:
		return
	var containers: Array = scene.player_containers
	var applied := []
	for p in min(RunData.get_player_count(), min(pages.size(), containers.size())):
		var carousel = containers[p].carousel
		var page = pages[p]
		if typeof(page) != TYPE_INT or page < 0:
			applied.append(-1)
			continue
		applied.append(page)
		if host_page(p) != page and carousel.index != min(page, carousel._get_max_index()):
			carousel.index = page
	_pages = applied


# The host's page of player p's end-of-run panel, -1 if none came.
func host_page(p: int) -> int:
	return _pages[p] if p >= 0 and p < _pages.size() else -1


func _on_lobby_left(transport: Node) -> void:
	release(not transport.was_host)


func release(as_client: bool) -> void:
	var mirrored := _screen != 0
	forget()
	PuppetMenu.clear()
	if mirrored and as_client:
		# What _enter set for the copies; this machine's own character selection starts solo.
		RunData.play_mode = RunData.PlayMode.SOLO
		RunData.menu_selection_back = false
