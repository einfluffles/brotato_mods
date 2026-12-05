extends Node
# Run state replay (dev only, never packaged; tools/run-state-replay.sh and .ps1 start it): run
# states captured from real saves, replayed through brotato:together's production run state code
# (replay.gd), with a report of bytes, host and client times and exactness per state. Inert
# without REPLAY_OUT, so tools/check.sh can load it with the other dev mods (the tests use
# run_oracle.gd, replay_sequences.gd and replay.gd).
#
# Environment:
#   REPLAY_DATA       folder with run_*.json saves ({"current_run_state": {...}}, the game's save
#                     format), read in descending name order (run_05.json first: the higher number
#                     the older save). Never copy such saves into the repo: players' private data.
#   REPLAY_OUT        where report-<label>.md and report-<label>.json go
#   REPLAY_SEQUENCES  comma-separated: saves, shop, levelup (empty: all); shop and levelup start
#                     from the newest save
#   REPLAY_REPEAT     replays per sequence (default 3): times are the median per state
#   REPLAY_LABEL      the report's name (default "replay"; the runners pass docker or game-engine)
#   REPLAY_SEED       seed of the game's random numbers before each capture (default 1)
#   REPLAY_SURVEY     1: RunPartCodec's survey on (what JSON would change and bin_keys keeps, per
#                     path; costs host time); its paths are printed and in the report's notes

# Its scripts are loaded in _run, never preloaded: they preload brotato:together's run state
# files, and tools/check-pair.sh and play-local.ps1 load every dev mod next to an older release
# of brotato:together that lacks them (a parse error there turns mods off at the next boot).
const DIR := "res://mods-unpacked/einfluffles-RunStateReplay/"
const CODEC := "res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_part_codec.gd"
const PREFIX := "REPLAY: "

var _out := ""


func _ready() -> void:
	_out = OS.get_environment("REPLAY_OUT")
	set_process(_out != "")
	if _out == "":
		return
	pause_mode = PAUSE_MODE_PROCESS
	call_deferred("_run")


# Desktop platforms flush parsed input events every frame; the headless platform never does.
func _process(_delta: float) -> void:
	Input.flush_buffered_events()


func _run() -> void:
	yield(get_tree().create_timer(1.0), "timeout")
	print(PREFIX + "start")
	var label := _env("REPLAY_LABEL", "replay")
	var repeat := int(max(1, int(_env("REPLAY_REPEAT", "3"))))
	var wanted := OS.get_environment("REPLAY_SEQUENCES")
	var random_seed := int(_env("REPLAY_SEED", "1"))
	var replay_dlcs = load(DIR + "replay_dlcs.gd")
	var sequences_script = load(DIR + "replay_sequences.gd")
	var replay = load(DIR + "replay.gd")
	var report = load(DIR + "replay_report.gd")
	var codec = load(CODEC) if OS.get_environment("REPLAY_SURVEY") == "1" else null
	if codec != null:
		codec.set_survey(true)
	var owned: Array = replay_dlcs.own_all().ids
	ItemService.init_unlocked_pool()  # the shop's pools with them
	var sequences = sequences_script.new(get_tree())
	sequences.notes.append(
		"DLCs: %s%s"
		% [
			", ".join(PoolStringArray(ProgressData.available_dlc_ids)),
			" (made available here)" if not owned.empty() else "",
		]
	)
	sequences.notes.append("Mods: %s" % ", ".join(PoolStringArray(_mods())))
	var saves := _saves(OS.get_environment("REPLAY_DATA"))
	if saves.empty():
		_quit("no readable run_*.json in REPLAY_DATA", 1)
		return
	var captured := []
	if _wants(wanted, "saves"):
		seed(random_seed)
		captured.append(sequences.capture_saves(saves))
	if _wants(wanted, "shop") or _wants(wanted, "levelup"):
		seed(random_seed)
		if sequences_script.load_run(saves[-1].run).empty():
			_quit("%s: not loadable" % saves[-1].label, 1)
			return
		var shop = sequences.capture_shop()
		if shop is GDScriptFunctionState:
			shop = yield(shop, "completed")
		if _wants(wanted, "shop"):
			captured.append(shop)
		if _wants(wanted, "levelup"):
			seed(random_seed)
			captured.append(sequences.capture_levelup())
	var results := []
	for seq in captured:
		print(PREFIX + "replaying %s (%d states, %d times)" % [seq.name, seq.steps.size(), repeat])
		var result := {"name": seq.name, "rows": replay.measure(seq, repeat)}
		results.append(result)
		print(PREFIX + report.line(result))
	if codec != null:
		var paths: Array = codec.surveyed()
		sequences.notes.append(
			"Survey (JSON would change, bin_keys keeps): %s"
			% ("nothing" if paths.empty() else ", ".join(PoolStringArray(paths)))
		)
		print(PREFIX + "survey: %d paths" % paths.size())
		for path in paths:
			print(PREFIX + "survey: " + path)
	var text: String = report.markdown(results, sequences.notes, label, repeat)
	_write("report-%s.md" % label, text)
	_write(
		"report-%s.json" % label,
		JSON.print({"label": label, "results": results, "notes": sequences.notes}, "\t")
	)
	for note in sequences.notes:
		print(PREFIX + "note: " + note)
	_quit("done", 0)


static func _env(name: String, default: String) -> String:
	var value := OS.get_environment(name)
	return value if value != "" else default


static func _wants(wanted: String, name: String) -> bool:
	return wanted == "" or name in wanted.split(",", false)


# [{label, run}] of the run_*.json in dir_path, oldest (highest number) first.
static func _saves(dir_path: String) -> Array:
	var names := []
	var dir := Directory.new()
	if dir_path == "" or dir.open(dir_path) != OK:
		return []
	dir.list_dir_begin(true, true)
	var name := dir.get_next()
	while name != "":
		if name.begins_with("run_") and name.ends_with(".json"):
			names.append(name)
		name = dir.get_next()
	dir.list_dir_end()
	names.sort()
	names.invert()
	var saves := []
	for file_name in names:
		var file := File.new()
		if file.open(dir_path.plus_file(file_name), File.READ) != OK:
			continue
		var parsed = JSON.parse(file.get_as_text()).result
		file.close()
		if typeof(parsed) == TYPE_DICTIONARY and parsed.has("current_run_state"):
			saves.append({"label": file_name, "run": parsed.current_run_state})
	return saves


static func _mods() -> Array:
	var ids := []
	var loader = Engine.get_main_loop().root.get_node_or_null("ModLoader")
	if loader != null:
		for child in loader.get_children():
			ids.append(child.name)
	return ids


func _write(name: String, text: String) -> void:
	var file := File.new()
	if file.open(_out.plus_file(name), File.WRITE) != OK:
		print(PREFIX + "cannot write %s" % name)
		return
	file.store_string(text)
	file.close()


func _quit(why: String, code: int) -> void:
	print(PREFIX + ("DONE" if code == 0 else "FAILED: %s" % why))
	get_tree().quit(code)
