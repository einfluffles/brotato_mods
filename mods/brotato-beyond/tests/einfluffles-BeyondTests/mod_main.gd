extends Node
# Headless tests of brotato:beyond, run by tools/check.sh (suites and shards: see there).

const DIR := "res://mods-unpacked/einfluffles-BeyondTests/"
const BEYOND := "/root/ModLoader/einfluffles-BrotatoBeyond"
const TOGETHER := "/root/ModLoader/einfluffles-BrotatoTogether"
const SUITES := ["tiers", "progress", "win", "labels", "l10n", "selection", "grid", "together"]
const WATCHDOG_SEC := 120.0
const SAVE_DIR := "user://beyond_tests"

var _failures := []
var _suite = null  # the running suite's object, kept alive across its yields


func _ready() -> void:
	pause_mode = PAUSE_MODE_PROCESS
	call_deferred("_run")


func _run() -> void:
	yield(get_tree().create_timer(1.0), "timeout")
	print("MOD-TESTS: START")
	get_tree().create_timer(WATCHDOG_SEC).connect("timeout", self, "_on_watchdog")
	for suite in _selected_suites():
		var started := OS.get_ticks_msec()
		fresh_progress()
		_suite = load(DIR + suite + "_tests.gd").new()
		yield(_suite.run(self), "completed")
		_suite = null
		print("  info: suite %s took %.1f s" % [suite, (OS.get_ticks_msec() - started) / 1000.0])
	_finish()


func _selected_suites() -> Array:
	var wanted := []
	for entry in OS.get_environment("MOD_TEST_SUITES").split(",", false):
		wanted.append(entry.strip_edges())
	var selected := []
	for suite in SUITES:
		if wanted.empty() or suite in wanted:
			selected.append(suite)
	for suite in wanted:
		check(suite in SUITES, "suite %s exists" % suite)
	return selected


# The mod's progress, empty, in a folder of the tests (never the game's save folder).
func fresh_progress():
	var dir := Directory.new()
	if not dir.dir_exists(SAVE_DIR):
		dir.make_dir_recursive(SAVE_DIR)
	if dir.open(SAVE_DIR) == OK:
		dir.list_dir_begin(true, true)
		var name := dir.get_next()
		while name != "":
			dir.remove(name)
			name = dir.get_next()
	var progress = load("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/progress.gd").new()
	progress.save_dir_override = SAVE_DIR
	get_node(BEYOND).progress = progress
	return progress


func progress():
	return get_node(BEYOND).progress


func character(index := 0):
	return ItemService.characters[index]


# A solo run of `character_index`, in zone 0, at `difficulty` with its effects (no scene).
func solo_run(character_index := 0, difficulty = null) -> void:
	get_tree().paused = false
	CoopService.clear_coop_players()
	RunData.reset()
	RunData.set_coop_run(false)
	RunData.set_player_count(1)
	RunData.add_character(character(character_index), 0)
	RunData.current_zone = 0
	if difficulty != null:
		RunData.current_difficulty = difficulty.value
		for effect in difficulty.effects:
			effect.apply(0)


func coop_run(count: int) -> void:
	get_tree().paused = false
	CoopService.clear_coop_players()
	for i in count:
		CoopService.connected_players.push_back([1 + i, CoopService.PlayerType.GAMEPAD_XBOX])
	RunData.reset()
	RunData.set_coop_run(true)
	RunData.set_player_count(count)
	for i in count:
		RunData.add_character(character(i), i)
	RunData.current_zone = 0


# The game's record of the highest danger level beaten with a character in zone 0, and the
# next one selectable, as a win there leaves them.
func set_danger_beaten(character_index: int, value: int) -> void:
	var info = ProgressData.get_character_difficulty_info(character(character_index).my_id_hash, 0)
	info.max_difficulty_beaten.difficulty_value = value
	info.max_selectable_difficulty = int(min(value + 1, ProgressData.MAX_DIFFICULTY))


func frames(count: int):
	for _i in count:
		yield(get_tree(), "idle_frame")


func check(condition: bool, label: String) -> void:
	print("  %s %s" % ["ok  " if condition else "FAIL", label])
	if not condition:
		_failures.append(label)


func _on_watchdog() -> void:
	check(false, "watchdog: tests did not finish within %d s" % WATCHDOG_SEC)
	_finish()


func _finish() -> void:
	print("MOD-TESTS: %s" % ("PASS" if _failures.empty() else "FAIL %s" % [_failures]))
	get_tree().quit(0 if _failures.empty() else 1)
