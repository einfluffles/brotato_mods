extends Node
# Headless tests of brotato:endless++, run by tools/check.sh (suites and shards: see there).

const DIR := "res://mods-unpacked/einfluffles-EndlessTests/"
const SUITES := [
	"settings", "together", "economy", "pool", "together_economy", "loot", "ui", "together_ui", "l10n",
	"late_load"
]
# Run only when named, in no line of shards.txt (heavy): the together suite's line loads
# brotato:together, so tools/check.sh -s together,late_load mods/brotato-endless

const OPT_IN := ["late_load"]
const WATCHDOG_SEC := 120.0
const SLOW_SUITES := {"late_load": 300.0}  # extra watchdog seconds
const TOGETHER := "/root/ModLoader/einfluffles-BrotatoTogether"
const FIRST_DEVICE := 1  # device 0 is the keyboard to CoopService
const LAST_RULES := "user://einfluffles-BrotatoEndless/last_rules.json"

var _failures := []
var _suite = null  # the running suite's object, kept alive across its yields
var _last_rules = null  # the remembered choice before the tests (null: none)
var _deadline := 0  # msec; on the wall clock: late_load speeds up the game's time


func _init() -> void:
	ModLoaderMod.install_script_extension(DIR + "extensions/utils.gd")


func _ready() -> void:
	pause_mode = PAUSE_MODE_PROCESS
	call_deferred("_run")


func _run() -> void:
	yield(get_tree().create_timer(1.0), "timeout")
	print("MOD-TESTS: START")
	var suites := _selected_suites()
	var limit := WATCHDOG_SEC
	for suite in suites:
		limit += SLOW_SUITES.get(suite, 0.0)
	_deadline = OS.get_ticks_msec() + int(limit * 1000)
	_last_rules = _read(LAST_RULES)
	for suite in suites:
		var started := OS.get_ticks_msec()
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
		if suite in wanted or wanted.empty() and not suite in OPT_IN:
			selected.append(suite)
	for suite in wanted:
		check(suite in SUITES, "suite %s exists" % suite)
	return selected


# A run in its shop state: `count` players (co-op on pads from 2), the run started.
func run_of(count: int) -> void:
	get_tree().paused = false
	CoopService.clear_coop_players()
	if count > 1:
		for i in count:
			CoopService.connected_players.push_back(
				[FIRST_DEVICE + i, CoopService.PlayerType.GAMEPAD_XBOX]
			)
	RunData.reset()
	RunData.set_coop_run(count > 1)
	RunData.set_player_count(count)
	for i in count:
		RunData.add_character(ItemService.characters[i], i)
	RunData.set("einfluffles_endless_started", true)
	RunData.current_wave = 2


func open_shop():
	get_tree().change_scene(RunData.get_shop_scene_path())
	yield(frames(3), "completed")
	return get_tree().current_scene


func open_scene(path: String):
	get_tree().change_scene(path)
	yield(frames(3), "completed")
	return get_tree().current_scene


# A press and release of action_<device> of a co-op player, as a pad gives it to the emulators.
func tap(action: String, player: int):
	var device: int = CoopService.get_remapped_player_device(player)
	for pressed in [true, false]:
		var event := InputEventAction.new()
		event.action = "%s_%s" % [action, device]
		event.pressed = pressed
		event.strength = 1.0 if pressed else 0.0
		event.device = device
		Input.parse_input_event(event)
		Input.flush_buffered_events()
		yield(get_tree(), "idle_frame")
	yield(get_tree(), "idle_frame")


func key(scancode: int):
	for pressed in [true, false]:
		var event := InputEventKey.new()
		event.scancode = scancode
		event.physical_scancode = scancode
		event.pressed = pressed
		Input.parse_input_event(event)
		Input.flush_buffered_events()
		yield(get_tree(), "idle_frame")
	yield(get_tree(), "idle_frame")


func click(control: Control):
	var at: Vector2 = control.get_global_transform_with_canvas().xform(control.rect_size / 2.0)
	at = control.get_viewport().get_final_transform().xform(at)
	for step in ["move", "down", "up"]:
		var event: InputEventMouse = InputEventMouseMotion.new()
		if step != "move":
			event = InputEventMouseButton.new()
			event.button_index = BUTTON_LEFT
			event.pressed = step == "down"
		event.position = at
		event.global_position = at
		Input.parse_input_event(event)
		Input.flush_buffered_events()
		yield(frames(2), "completed")


# A picture of the screen into $ENDLESS_SHOTS (a run with a window, never headless).
func shot(name: String):
	yield(frames(3), "completed")
	var folder := OS.get_environment("ENDLESS_SHOTS")
	if folder == "":
		return
	var image := get_viewport().get_texture().get_data()
	image.flip_y()
	var path := folder.plus_file(name + ".png")
	info("screenshot %s: %s" % [path, "saved" if image.save_png(path) == OK else "failed"])


func same(a, b) -> bool:
	return typeof(a) == typeof(b) and var2bytes(a) == var2bytes(b)


func frames(count: int):
	for _i in count:
		yield(get_tree(), "idle_frame")


func check(condition: bool, label: String) -> void:
	print("  %s %s" % ["ok  " if condition else "FAIL", label])
	if not condition:
		_failures.append(label)


func info(text: String) -> void:
	print("  info: " + text)


func _process(_delta: float) -> void:
	if _deadline > 0 and OS.get_ticks_msec() > _deadline:
		_deadline = 0
		check(false, "watchdog: tests did not finish in time")
		_finish()


func _finish() -> void:
	_deadline = 0
	_restore(LAST_RULES, _last_rules)
	print("MOD-TESTS: %s" % ("PASS" if _failures.empty() else "FAIL %s" % [_failures]))
	get_tree().quit(0 if _failures.empty() else 1)


func _read(path: String):
	var file := File.new()
	if not file.file_exists(path) or file.open(path, File.READ) != OK:
		return null
	var text := file.get_as_text()
	file.close()
	return text


func _restore(path: String, text) -> void:
	if text == null:
		Directory.new().remove(path)
		return
	var file := File.new()
	if file.open(path, File.WRITE) == OK:
		file.store_string(text)
		file.close()
