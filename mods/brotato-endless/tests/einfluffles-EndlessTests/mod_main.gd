extends Node
# Headless tests of brotato:endless++, run by tools/check.sh (suites and shards: see there).

const DIR := "res://mods-unpacked/einfluffles-EndlessTests/"
const SUITES := ["settings"]
const WATCHDOG_SEC := 120.0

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


func frames(count: int):
	for _i in count:
		yield(get_tree(), "idle_frame")


func check(condition: bool, label: String) -> void:
	print("  %s %s" % ["ok  " if condition else "FAIL", label])
	if not condition:
		_failures.append(label)


func info(text: String) -> void:
	print("  info: " + text)


func _on_watchdog() -> void:
	check(false, "watchdog: tests did not finish within %d s" % WATCHDOG_SEC)
	_finish()


func _finish() -> void:
	print("MOD-TESTS: %s" % ("PASS" if _failures.empty() else "FAIL %s" % [_failures]))
	get_tree().quit(0 if _failures.empty() else 1)
