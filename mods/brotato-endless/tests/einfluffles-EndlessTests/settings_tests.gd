extends Reference
# rules/settings.gd and the RunData extension: defaults, the remembered choice, the field in the
# run state through save and resume, the run start, changes in the wave-20 shop, is_active.

const Settings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const MOD_ID := "einfluffles-BrotatoEndless"
const KEY := "einfluffles_endless_rules"
const SOME := {
	"harvesting": true, "piggy_bank": false, "drops": true, "crates_and_percent_damage": false
}
const OTHER := {
	"harvesting": false, "piggy_bank": true, "drops": false, "crates_and_percent_damage": true
}

var _t: Node = null


func run(t: Node):
	_t = t
	yield(t.get_tree(), "idle_frame")
	_texts()
	_defaults()
	_remembered()
	_run_state()
	_save_and_continue()
	_normalized()
	_missing_key()
	yield(_run_start(), "completed")
	yield(_can_change(), "completed")
	_is_active()
	_wave_swap()
	ProgressData.reset_and_save_new_run_state()
	RunData.reset()


func _texts() -> void:
	_t.check(
		Settings.IDS == ["harvesting", "piggy_bank", "drops", "crates_and_percent_damage"],
		"the four rule ids"
	)
	for key in Settings.NAME_KEYS + [Settings.TITLE_KEY]:
		_t.check(tr(key) != key, "%s has a text (%s)" % [key, tr(key)])


func _defaults() -> void:
	Directory.new().remove(Settings.LAST_RULES_PATH)
	var all_on := {
		"harvesting": true, "piggy_bank": true, "drops": true, "crates_and_percent_damage": true
	}
	_t.check(_t.same(Settings.defaults(), all_on), "defaults: all four on")
	_t.check(_t.same(Settings.chosen(), all_on), "nothing remembered: the config's, all on")
	RunData.reset()
	_t.check(_t.same(Settings.run_rules(), all_on), "a reset run has all four on")


func _remembered() -> void:
	_t.check(Settings.remember(SOME), "a choice is remembered")
	_t.check(File.new().file_exists(Settings.LAST_RULES_PATH), "in " + Settings.LAST_RULES_PATH)
	_t.check(_t.same(Settings.chosen(), SOME), "and read back")
	Directory.new().remove(Settings.LAST_RULES_PATH)

	var mod = ModLoaderStore.mod_data.get(MOD_ID)
	var config = mod.current_config if mod != null and mod.current_config != null else null
	if config == null and mod != null:
		config = mod.configs.get("default")
	_t.check(config != null and config.data.has("drops"), "the mod has its config")
	if config != null:
		var saved: Dictionary = config.data.duplicate()
		config.data["drops"] = false
		var expected := Settings.defaults()
		expected["drops"] = false
		_t.check(_t.same(Settings.chosen(), expected), "without a remembered choice: the config's")
		config.data = saved

	var file := File.new()
	file.open(Settings.LAST_RULES_PATH, File.WRITE)
	file.store_string("{not json")
	file.close()
	_t.check(_t.same(Settings.chosen(), Settings.defaults()), "an unreadable file: the config's")
	Directory.new().remove(Settings.LAST_RULES_PATH)


func _run_state() -> void:
	RunData.reset()
	_t.check(Settings.set_rules(SOME), "before the run the rules can be set")
	_t.check(_t.same(Settings.run_rules(), SOME), "and are the run's")
	_t.check(_t.same(Settings.chosen(), SOME), "and remembered")
	var state: Dictionary = RunData.get_state()
	_t.check(_t.same(state.get(KEY), SOME), "RunData.get_state has the field")
	var plain := true
	for id in Settings.IDS:
		plain = plain and typeof(state[KEY][id]) == TYPE_BOOL
	_t.check(plain and state[KEY].size() == 4, "four plain bools")
	_t.check(_t.same(ProgressData.get_run_state().get(KEY), SOME), "so has get_run_state")


func _save_and_continue() -> void:
	_t.run_of(1)
	RunData.is_endless_run = true
	RunData.current_wave = 21
	Settings._write_run(OTHER)

	var serialized: Dictionary = ProgressDataLoaderV3.new().serialize_run_state(
		ProgressData.get_run_state()
	)
	var parsed = JSON.parse(JSON.print(serialized)).result
	var state: Dictionary = ProgressDataLoaderV3.new().deserialize_run_state(parsed)
	Settings._write_run(SOME)
	RunData.resume_from_state(state)
	_t.check(_t.same(Settings.run_rules(), OTHER), "the save loader and JSON keep the field")

	ProgressData.save_run_state()
	var loader := ProgressDataLoaderV3.new(ProgressData.SAVE_DIR, ProgressData.current_profile_id)
	loader.load_run_save_file()
	_t.check(loader.run_state_deserialized.has(KEY), "the run save file has it")
	ProgressData.saved_run_state = ProgressData._get_empty_run_state()
	ProgressData.load_game_file()  # as at boot
	RunData.reset()
	Settings._write_run(SOME)
	RunData.continue_current_run_in_shop()  # the main menu's Continue
	_t.check(_t.same(Settings.run_rules(), OTHER), "Continue restores the run's rules")
	_t.check(RunData.is_endless_run and RunData.current_wave == 21, "and the rest of the run")
	_t.check(RunData.get("einfluffles_endless_started"), "a resumed run has started")


func _normalized() -> void:
	var raw := {
		"harvesting": 0.0, "piggy_bank": 1.0, "drops": 0, "crates_and_percent_damage": false,
	}
	var expected := {
		"harvesting": false, "piggy_bank": true, "drops": false, "crates_and_percent_damage": false
	}
	_t.check(_t.same(Settings.normalized(raw), expected), "numbers (JSON's floats) become bools")
	_t.check(_t.same(Settings.normalized(null), Settings.defaults()), "nothing: the defaults")
	var odd: Dictionary = Settings.normalized({"drops": "no", "piggy_bank": false, "x": 1})
	_t.check(
		_t.same(odd, {
			"harvesting": true, "piggy_bank": false, "drops": true,
			"crates_and_percent_damage": true
		}),
		"unknown values are on, other keys dropped (%s)" % [odd]
	)

	var state: Dictionary = ProgressData.get_run_state()
	state[KEY] = raw
	RunData.resume_from_state(state)
	var rules := Settings.run_rules()
	var plain := true
	for id in Settings.IDS:
		plain = plain and typeof(rules[id]) == TYPE_BOOL
	_t.check(plain and _t.same(rules, expected), "a state with floats resumes as bools")


func _missing_key() -> void:
	Settings.remember(SOME)
	var state: Dictionary = ProgressData.get_run_state()
	state.erase(KEY)
	Settings._write_run(OTHER)
	RunData.resume_from_state(state)
	_t.check(
		_t.same(Settings.run_rules(), Settings.defaults()),
		"a state without the field: all on, not this machine's choice"
	)


func _run_start():
	Settings.remember(OTHER)
	RunData.reset()
	_t.check(_t.same(Settings.run_rules(), Settings.defaults()), "a new run starts from the defaults")
	_t.check(Settings.can_change(), "before the run: the rules can change")
	_t.check(not Settings.can_change(1), "but only by player 1")
	RunData.add_character(ItemService.characters[0], 0)
	_t.get_tree().change_scene(MenuData.difficulty_selection_scene)
	yield(_t.frames(3), "completed")
	var scene: Node = _t.get_tree().current_scene
	var element = null
	for child in scene._get_inventories()[0].get_children():
		if child is InventoryElement and child.item != null and not child.is_special:
			element = child
			break
	_t.check(element != null, "the difficulty selection has a difficulty to pick")
	if element == null:
		return
	scene._on_element_pressed(element, 0)
	_t.check(scene.difficulty_selected, "a difficulty is picked")
	_t.check(_t.same(Settings.run_rules(), OTHER), "the run starts with this machine's choice")
	_t.check(not Settings.can_change(), "the run has started: no change outside the wave-20 shop")
	# Before the battle loads, as the game's restart does it.
	Settings.remember(SOME)
	RunData.reset(true)
	_t.check(_t.same(Settings.run_rules(), OTHER), "a restart keeps the run's rules")
	yield(_t.frames(3), "completed")
	yield(_t.open_shop(), "completed")
	RunData.reset()
	_t.check(_t.same(Settings.run_rules(), Settings.defaults()), "a new run does not")


func _can_change():
	Settings.remember(SOME)
	_t.run_of(1)
	Settings._write_run(SOME)
	RunData.current_wave = 10
	yield(_t.open_shop(), "completed")
	_t.check(not Settings.can_change(), "the wave-11 shop: no change")
	_t.check(not Settings.set_rules(OTHER), "set_rules refuses")
	_t.check(_t.same(Settings.run_rules(), SOME), "and changes nothing")

	RunData.current_wave = 19
	yield(_t.open_shop(), "completed")
	_t.check(Settings.is_wave_20_shop(), "the shop before wave 20 is the wave-20 shop")
	_t.check(Settings.can_change(), "there player 1 can change the rules")
	_t.check(not Settings.can_change(1), "nobody else")
	_t.check(Settings.set_rules(OTHER), "set_rules takes the change")
	_t.check(_t.same(Settings.run_rules(), OTHER), "the run has the new rules")
	_t.check(_t.same(Settings.chosen(), OTHER), "and they are remembered")
	_t.check(_t.same(RunData.get_state().get(KEY), OTHER), "the run state too")

	RunData.current_wave = 20
	yield(_t.open_shop(), "completed")
	_t.check(not Settings.is_wave_20_shop(), "the shop after wave 20 is not")
	_t.check(not Settings.can_change(), "after the wave-20 shop: no change")
	_t.check(not Settings.set_rules(SOME), "set_rules refuses")
	_t.check(_t.same(Settings.run_rules(), OTHER), "and the rules stay")


func _is_active() -> void:
	_t.run_of(1)
	RunData.is_endless_run = true
	var pool := []
	var other := []
	for wave in [19, 20, 21]:
		RunData.current_wave = wave
		pool.append(Settings.is_active(Settings.PIGGY_BANK, true))
		other.append(Settings.is_active(Settings.PIGGY_BANK))
	_t.check(pool == [false, true, true], "the shop pool's use: from wave 20 (%s)" % [pool])
	_t.check(other == [false, false, true], "every other use: after wave 20 (%s)" % [other])
	var all := []
	for rule in Settings.IDS.size():
		all.append(Settings.is_active(rule))
	_t.check(all == [true, true, true, true], "at wave 21 every rule acts")

	Settings._write_run(SOME)
	_t.check(
		not Settings.is_active(Settings.PIGGY_BANK) and not Settings.is_active(Settings.PIGGY_BANK, true)
		and Settings.is_active(Settings.HARVESTING),
		"a switch that is off: its rule never acts"
	)
	_t.check(not Settings.is_on(Settings.PIGGY_BANK) and Settings.is_on(Settings.DROPS), "is_on")

	RunData.is_endless_run = false
	all = []
	for rule in Settings.IDS.size():
		all.append(Settings.is_active(rule) or Settings.is_active(rule, true))
	_t.check(all == [false, false, false, false], "not an endless run: nothing acts at wave 21")


func _wave_swap() -> void:
	_t.run_of(1)
	RunData.is_endless_run = true
	RunData.current_wave = 25
	Settings.begin_wave_swap()
	_t.check(RunData.current_wave == 20 and Settings.real_wave() == 25, "a swap: wave 20, real 25")
	_t.check(Settings.is_active(Settings.DROPS), "is_active goes by the real wave")
	Settings.begin_wave_swap()
	Settings.end_wave_swap()
	_t.check(
		RunData.current_wave == 20 and Settings.real_wave() == 25,
		"a nested swap keeps the outer one's"
	)
	Settings.end_wave_swap()
	_t.check(RunData.current_wave == 25 and Settings.real_wave() == 25, "the last end restores it")
	Settings.end_wave_swap()
	_t.check(RunData.current_wave == 25, "an end too many changes nothing")
	Settings.begin_wave_swap()
	RunData.reset()
	_t.check(Settings.real_wave() == RunData.current_wave, "a reset drops a swap left open")
