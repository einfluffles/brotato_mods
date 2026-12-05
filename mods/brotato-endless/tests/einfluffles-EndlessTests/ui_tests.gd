extends Reference
# The game's screens with brotato:endless++: Endless++ in character selection's run options
# (keyboard, mouse, co-op pads, only player 1), the wave-20 shop (solo and co-op: the line and
# Endless++, the change in RunData), the shops after it (the line only), the pause menu of an
# endless run, and the Harvesting and Piggy Bank texts with the rules on and off.

const Settings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const RulesLine := preload("res://mods-unpacked/einfluffles-BrotatoEndless/ui/rules_line.gd")
const ALL_ON := {
	"harvesting": true, "piggy_bank": true, "drops": true, "crates_and_percent_damage": true
}
const SOME := {
	"harvesting": true, "piggy_bank": false, "drops": true, "crates_and_percent_damage": false
}
const HARVESTING_ENDLESS := "BEN_INFO_POS_STAT_HARVESTING"
const HARVESTING_LIMITED := "INFO_POS_STAT_HARVESTING_LIMITED"
const PIGGY_LIMITED := "EFFECT_GAIN_PCT_GOLD_START_WAVE_LIMITED"
const PIGGY := "EFFECT_GAIN_PCT_GOLD_START_WAVE"

var _t: Node = null
var _locale := ""


func run(t: Node):
	_t = t
	_locale = TranslationServer.get_locale()
	TranslationServer.set_locale("en")
	yield(t.get_tree(), "idle_frame")
	yield(_run_options_solo(), "completed")
	yield(_run_options_coop(), "completed")
	yield(_shop_solo(), "completed")
	yield(_shop_coop(), "completed")
	yield(_shops_after(), "completed")
	yield(_pause_menu(), "completed")
	_tooltips()
	TranslationServer.set_locale(_locale)
	CoopService.clear_coop_players()
	RunData.reset()
	yield(t.open_scene(MenuData.title_screen_scene), "completed")


func _solo_menu() -> void:
	_t.get_tree().paused = false
	CoopService.clear_coop_players()
	RunData.reset()
	RunData.set_coop_run(false)
	RunData.play_mode = RunData.PlayMode.SOLO
	RunData.menu_selection_back = false


static func rules_button(scene: Node) -> Button:
	return scene._run_options_panel.get("endless_rules_button")


func _run_options_solo():
	_solo_menu()
	Settings.remember(ALL_ON)
	var scene: Node = yield(_t.open_scene(MenuData.character_selection_scene), "completed")
	var button := rules_button(scene)
	var endless: Control = scene._endless_button
	_t.check(button != null, "character selection's run options have Endless++")
	if button == null:
		return
	_t.check(
		button.get_parent() == endless.get_parent() and button.get_index() == endless.get_index() + 1,
		"right below the game's Endless switch"
	)
	_t.check(
		button.is_visible_in_tree() and not button.disabled and button.text == Settings.TITLE_KEY,
		"shown, usable, titled %s" % tr(button.text)
	)
	var popup: PopupMenu = button.popup
	yield(_t.shot("run_options"), "completed")

	button.grab_focus()
	yield(_t.key(KEY_ENTER), "completed")
	_t.check(popup.visible, "Enter on it opens the list of rules")
	var names := []
	for i in popup.get_item_count():
		names.append(popup.get_item_text(i))
	_t.check(names == Settings.NAME_KEYS, "the four rules (%s)" % [names])
	_t.check(_icons_on(popup) == [true, true, true, true], "each a switch, all on as chosen")
	yield(_t.shot("run_options_open"), "completed")
	yield(_t.key(KEY_DOWN), "completed")
	yield(_t.key(KEY_ENTER), "completed")
	var expected := ALL_ON.duplicate()
	expected["piggy_bank"] = false
	_t.check(not popup.visible, "a pick toggles the switch and closes the list")
	_t.check(_t.same(Settings.chosen(), expected), "Down, Enter: Piggy Bank off and remembered")
	_t.check(_t.same(Settings.run_rules(), expected), "and the run's")
	_t.check(button.has_focus(), "the keyboard focus is back on Endless++")

	yield(_t.key(KEY_ENTER), "completed")
	_t.check(popup.visible and _icons_on(popup) == [true, false, true, true], "it shows the choice")
	yield(_t.key(KEY_ESCAPE), "completed")
	yield(_t.frames(3), "completed")
	_t.check(not popup.visible, "Esc closes the list")
	_t.check(
		_t.get_tree().current_scene == scene and not scene.get("__going_back"),
		"and does not leave character selection"
	)
	_t.check(_t.same(Settings.chosen(), expected), "and changes nothing")

	yield(_t.click(button), "completed")
	_t.check(popup.visible, "a click opens the list too")
	popup.emit_signal("id_pressed", Settings.DROPS)
	expected["drops"] = false
	_t.check(_t.same(Settings.chosen(), expected), "a click on Drops turns it off")
	popup.hide()

	# The run starts with the choice (difficulty selection, as the game goes on).
	RunData.reset()
	RunData.set_player_count(1, true)
	RunData.add_character(ItemService.characters[0], 0)
	var difficulty: Node = yield(
		_t.open_scene(MenuData.difficulty_selection_scene), "completed"
	)
	var element = null
	for child in difficulty._get_inventories()[0].get_children():
		if child is InventoryElement and child.item != null and not child.is_special:
			element = child
			break
	if element != null:
		difficulty._on_element_pressed(element, 0)
	_t.check(_t.same(Settings.run_rules(), expected), "the next run has the panel's rules")
	Settings.remember(ALL_ON)
	yield(_t.frames(3), "completed")  # the wave the game goes on to


static func _icons_on(popup: PopupMenu) -> Array:
	var on := []
	for i in popup.get_item_count():
		on.append(popup.get_item_icon(i) == preload("res://ui/menus/global/check_button_on.png"))
	return on


func _run_options_coop():
	_solo_menu()
	Settings.remember(ALL_ON)
	for i in 2:
		CoopService.connected_players.push_back(
			[_t.FIRST_DEVICE + i, CoopService.PlayerType.GAMEPAD_XBOX]
		)
	RunData.set_coop_run(true)
	RunData.play_mode = RunData.PlayMode.COOP
	RunData.menu_selection_back = true
	var scene: Node = yield(_t.open_scene(MenuData.character_selection_scene), "completed")
	var button := rules_button(scene)
	var first = Utils.get_focus_emulator(0, scene)
	var second = Utils.get_focus_emulator(1, scene)
	_t.check(
		RunData.is_coop_run and first != null and second != null and button != null,
		"co-op character selection with two pads"
	)
	if button == null or first == null or second == null:
		return
	var popup: PopupMenu = button.popup
	_t.check(
		first._find_control_base_data(button) != null
		and second._find_control_base_data(button) == null,
		"only player 1's cursor can reach Endless++"
	)
	yield(_t.shot("run_options_coop"), "completed")

	# Player 2's press, should one get there all the same.
	FocusEmulatorSignal.emit(button, "pressed", 1)
	_t.check(not popup.visible, "player 2's accept on it opens nothing")
	FocusEmulatorSignal.emit(popup, "id_pressed", 1, Settings.HARVESTING)
	_t.check(_t.same(Settings.chosen(), ALL_ON), "nor does player 2's pick change a rule")
	button.emit_signal("pressed")
	_t.check(not popup.visible, "nor the mouse, while player 1 plays on a pad")

	first.focused_control = button
	yield(_t.tap("ui_accept", 0), "completed")
	_t.check(popup.visible, "player 1's accept opens the list")
	yield(_t.tap("ui_down", 0), "completed")
	yield(_t.tap("ui_down", 0), "completed")
	yield(_t.tap("ui_accept", 0), "completed")
	var expected := ALL_ON.duplicate()
	expected["drops"] = false
	_t.check(_t.same(Settings.chosen(), expected), "down, down, accept: Drops off")
	_t.check(
		not popup.visible and first.focused_control == button,
		"the cursor stays on Endless++ (%s)" % first.focused_control
	)
	yield(_t.tap("ui_accept", 0), "completed")
	yield(_t.tap("ui_cancel", 0), "completed")
	_t.check(not popup.visible, "player 1's cancel closes the list")
	_t.check(_t.get_tree().current_scene == scene, "and stays on the screen")
	Settings.remember(ALL_ON)
	CoopService.clear_coop_players()


static func fits(control: Control) -> bool:
	return control.get_viewport_rect().encloses(control.get_global_rect())


# Solo, the wave-20 shop: Endless++ in the title row, the line under the title.
func _shop_solo():
	_t.run_of(1)
	Settings._write_run(SOME)
	RunData.current_wave = 19
	var shop: Node = yield(_t.open_shop(), "completed")
	var line: Label = shop.get("endless_rules_line")
	var button: Button = shop.get("endless_rules_button")
	_t.check(line != null and button != null, "the solo shop has the line and Endless++")
	if line == null or button == null:
		return
	_t.check(
		line.is_visible_in_tree() and button.is_visible_in_tree() and not button.disabled,
		"both shown in the wave-20 shop"
	)
	_t.check(
		button.get_parent() == shop._title.get_parent() and line.get_parent() == shop._title,
		"Endless++ in the title row, the line under the title"
	)
	_t.check(line.text == RulesLine.text_for(Settings.switches(SOME)), "the line: %s" % line.text)
	_t.check(
		fits(shop._go_button) and fits(shop._endless_button) and fits(button),
		"Endless, Go and Endless++ stay on screen"
	)
	var reroll: Control = shop._get_reroll_button(0)
	_t.check(
		line.get_global_rect().end.y <= shop._get_shop_items_container(0).get_global_rect().position.y
		and line.get_global_rect().end.x <= reroll.get_global_rect().end.x,
		"the line stays above the items"
	)
	button.grab_focus()
	yield(_t.key(KEY_RIGHT), "completed")
	var right: bool = button.get_focus_owner() == reroll
	yield(_t.key(KEY_LEFT), "completed")
	_t.check(right and button.has_focus(), "the cursor goes Endless++ <-> Reroll")
	yield(_t.shot("shop_wave_20"), "completed")

	button.grab_focus()
	yield(_t.key(KEY_ENTER), "completed")
	_t.check(button.popup.visible, "Enter opens the list")
	yield(_t.shot("shop_wave_20_open"), "completed")
	yield(_t.key(KEY_ENTER), "completed")
	var expected := SOME.duplicate()
	expected["harvesting"] = false
	_t.check(_t.same(Settings.run_rules(), expected), "a pick changes the run's rules")
	_t.check(_t.same(RunData.get_state().get(Settings.STATE_KEY), expected), "in its state")
	yield(_t.frames(2), "completed")
	_t.check(line.text == RulesLine.text_for(Settings.switches(expected)), "the line follows")

	yield(_t.key(KEY_ENTER), "completed")
	yield(_t.key(KEY_ESCAPE), "completed")
	yield(_t.frames(3), "completed")
	_t.check(
		not button.popup.visible and not _t.get_tree().paused,
		"Esc closes the list without pausing"
	)
	yield(_t.key(KEY_ESCAPE), "completed")
	_t.check(_t.get_tree().paused, "(Esc pauses the shop otherwise)")
	shop._pause_menu.unpause()
	yield(_t.frames(2), "completed")

	Settings._write_run(ALL_ON)


func _shop_coop():
	_t.run_of(2)
	Settings._write_run(SOME)
	RunData.current_wave = 19
	var shop: Node = yield(_t.open_shop(), "completed")
	var panels := [shop._get_coop_player_container(0), shop._get_coop_player_container(1)]
	var line: Label = panels[0].get("endless_rules_line")
	var button: Button = panels[0].get("endless_rules_button")
	_t.check(line != null and button != null, "player 1's panel of the co-op shop has them")
	if line == null or button == null:
		return
	_t.check(
		line.is_visible_in_tree() and button.is_visible_in_tree() and not button.disabled
		and button.get_index() + 1 == panels[0]._endless_button.get_index(),
		"shown above the Endless switch in the wave-20 shop"
	)
	_t.check(fits(panels[0].go_button), "(Go stays on screen)")
	_t.check(
		not panels[1].endless_rules_line.visible and not panels[1].endless_rules_button.visible,
		"player 2's panel has neither"
	)
	yield(_t.shot("coop_shop_wave_20"), "completed")
	var first = Utils.get_focus_emulator(0, shop)
	var second = Utils.get_focus_emulator(1, shop)
	_t.check(
		first._find_control_base_data(button) != null
		and second._find_control_base_data(button) == null,
		"only player 1's cursor can reach Endless++"
	)
	FocusEmulatorSignal.emit(button, "pressed", 1)
	_t.check(not button.popup.visible, "player 2's accept does nothing")
	first.focused_control = button
	yield(_t.tap("ui_accept", 0), "completed")
	_t.check(button.popup.visible, "player 1's opens the list")
	yield(_t.shot("coop_shop_wave_20_open"), "completed")
	yield(_t.tap("ui_accept", 0), "completed")
	var expected := SOME.duplicate()
	expected["harvesting"] = false
	_t.check(_t.same(Settings.run_rules(), expected), "and a pick changes the run's rules")
	yield(_t.frames(2), "completed")
	_t.check(line.text == RulesLine.text_for(Settings.switches(expected)), "the line follows")
	Settings._write_run(ALL_ON)


# The shops after wave 20 of an endless run: the line, no Endless++.
func _shops_after():
	for count in [1, 2]:
		_t.run_of(count)
		RunData.is_endless_run = true
		RunData.current_wave = 20
		Settings._write_run(SOME)
		var shop: Node = yield(_t.open_shop(), "completed")
		var holder: Node = shop if count == 1 else shop._get_coop_player_container(0)
		var line: Label = holder.endless_rules_line
		var button: Button = holder.endless_rules_button
		var label := "solo" if count == 1 else "co-op"
		_t.check(
			line.is_visible_in_tree() and line.text == RulesLine.text_for(Settings.switches(SOME)),
			"%s shop after wave 20: the line (%s)" % [label, line.text]
		)
		_t.check(not button.visible and not Settings.can_change(), "%s: no Endless++" % label)
		if count == 1:
			yield(_t.shot("shop_wave_21"), "completed")
	RunData.current_wave = 5
	RunData.is_endless_run = false
	var early: Node = yield(_t.open_shop(), "completed")
	_t.check(
		not early._get_coop_player_container(0).endless_rules_line.visible,
		"a shop before wave 20 shows nothing"
	)


func _pause_menu():
	_t.run_of(1)
	RunData.is_endless_run = true
	RunData.current_wave = 24
	Settings._write_run(
		{"harvesting": false, "piggy_bank": false, "drops": false, "crates_and_percent_damage": false}
	)
	var shop: Node = yield(_t.open_shop(), "completed")
	shop._pause_menu.pause(0)
	yield(_t.frames(2), "completed")
	var menu: Node = shop._pause_menu._main_menu
	var line: Label = menu.get("endless_rules_line")
	_t.check(
		line != null and line.is_visible_in_tree() and line.text == tr("BEN_RULES_OFF"),
		"the pause menu of an endless run: %s" % (line.text if line != null else "no line")
	)
	yield(_t.shot("pause_endless"), "completed")
	shop._pause_menu.unpause()
	yield(_t.frames(2), "completed")
	RunData.is_endless_run = false
	shop._pause_menu.pause(0)
	yield(_t.frames(2), "completed")
	_t.check(line != null and not line.visible, "a run that is not endless: no line")
	shop._pause_menu.unpause()
	yield(_t.frames(2), "completed")


func _tooltips() -> void:
	_t.run_of(1)
	var limited := _harvesting_text(HARVESTING_LIMITED)
	var endless := _harvesting_text(HARVESTING_ENDLESS)
	var piggy = ItemService.get_element(ItemService.get_items(), Keys.generate_hash("item_piggy_bank"))
	var piggy_limited := tr(PIGGY_LIMITED).replace("{0}", "+20%").replace("{1}", "20")
	var piggy_endless := tr(PIGGY).replace("{0}", "+20%")
	_t.check(limited != endless and piggy_limited != piggy_endless, "(the texts differ)")
	var cases := [
		# [endless run, wave, harvesting on, piggy bank on, endless texts]
		[false, 5, true, true, false],
		[false, 19, true, true, false],  # the wave-20 shop before Endless is picked
		[true, 19, true, true, true],  # ... and after
		[true, 19, false, false, false],
		[true, 30, true, false, true],
		[true, 30, false, true, true],
	]
	for case in cases:
		RunData.is_endless_run = case[0]
		RunData.current_wave = case[1]
		Settings._write_run(
			{"harvesting": case[2], "piggy_bank": case[3], "drops": true,
			"crates_and_percent_damage": true}
		)
		var harvesting: String = ItemService.get_stat_description_text(Keys.stat_harvesting_hash, 10, 0)
		var effect: String = piggy.effects[0].get_text(0, false)
		var label := "%s wave %d, harvesting %s, piggy bank %s" % [
			"endless" if case[0] else "not endless", case[1], case[2], case[3]
		]
		var want_harvesting: bool = case[4] and case[2]
		var want_piggy: bool = case[4] and case[3]
		_t.check(
			harvesting == (endless if want_harvesting else limited),
			"%s: Harvesting %s" % [label, "without the limit" if want_harvesting else "the game's"]
		)
		_t.check(
			effect == (piggy_endless if want_piggy else piggy_limited),
			"%s: Piggy Bank %s (%s)" % [label, "without the limit" if want_piggy else "the game's", effect]
		)
	_t.info("Harvesting in an endless run: %s" % endless)
	RunData.is_endless_run = true
	var growth := str(RunData.get_player_effect(Keys.harvesting_growth_hash, 0))
	_t.check(
		ItemService.get_stat_description_text(Keys.stat_harvesting_hash, -5, 0)
		== Text.text("INFO_NEG_STAT_HARVESTING", ["5", growth, "20", "20"]),
		"negative harvesting keeps the game's text"
	)
	RunData.is_endless_run = false


# The tooltip for 10 harvesting with key, as the game fills it in.
func _harvesting_text(key: String) -> String:
	var growth: String = "%d%%" % RunData.get_player_effect(Keys.harvesting_growth_hash, 0)
	return tr(key).replace("{0}", "10").replace("{1}", growth).replace("{2}", "20").replace(
		"{3}", "20%"
	)
