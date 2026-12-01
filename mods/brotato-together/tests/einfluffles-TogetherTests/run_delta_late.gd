extends Reference
# For the run_delta suite (run_delta_tests.gd): the fixture with a late run's gear (LATE_ITEMS items
# per player, every other one cursed) and the three sequences' numbers, printed only (the
# acceptance numbers come from real saves). Seeded as the replay seeds them, so that two builds
# capture the same states.

const JsonDepth := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/json_depth.gd")
const RunGearIds := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_gear_ids.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const Replay := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay.gd")
const ReplayReport := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay_report.gd")
const Sequences := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay_sequences.gd")
const RunFixture := preload("res://mods-unpacked/einfluffles-TogetherTests/run_fixture.gd")
const LATE_ITEMS := 240  # per player
const WAVES := 3  # states of the saves sequence
const REPEAT := 5  # replays per sequence: times are their median
const PEER := 4646


# link: run_delta_tests.gd's Link class (a host and a client per peer).
static func run(tree: SceneTree, link: GDScript):
	seed(1)
	var curse = ItemService.get_dlc_data_by_id(RunFixture.CURSE_DLC)
	for p in 2:
		for i in LATE_ITEMS:
			var item = ItemService.items[(i * 13 + p) % ItemService.items.size()]
			if i % 2 == 1 and ItemService.can_item_be_cursed(item):
				item = curse.curse_item(item, 0, true, RunFixture.CURSE_MODIFIER)
			RunData.add_item(item, p)
	RunData.current_wave = 40
	_depth_numbers()
	var sequences = Sequences.new(tree)
	var saves := []
	for wave in WAVES:
		RunData.current_wave += 1
		RunData.add_gold(20, 0)
		RunData.add_item(ItemService.items[wave * 3], 1)
		saves.append(
			{
				"label": "wave %d" % RunData.current_wave,
				"run": RunOracle.parsed(RunStateCodec.serialize()),
			}
		)
	seed(1)
	var captured := [sequences.capture_saves(saves)]
	seed(1)
	var shop = sequences.capture_shop()
	if shop is GDScriptFunctionState:
		shop = yield(shop, "completed")
	captured.append(shop)
	seed(1)
	captured.append(sequences.capture_levelup())
	for seq in captured:
		var result := {"name": "late " + seq.name, "rows": Replay.measure(seq, REPEAT)}
		print("  info: " + ReplayReport.line(result))
		for row in result.rows:
			print(
				(
					"  info:   %s: %s, %s, host %s ms, client parse %s ms, deserialize %s ms"
					% [
						row.label,
						", ".join(PoolStringArray(row["keys"])),
						ReplayReport.kb(row.bytes),
						ReplayReport.ms(row.host_usec),
						ReplayReport.ms(row.parse_usec),
						ReplayReport.ms(row.deserialize_usec),
					]
				)
			)
		var checks := _base_checks(seq, link)
		print("  info:   of the later parse, base checks of new ids: %s ms" % checks)


# How deep a late run's parts nest, and the depth guard against JSON.parse on its g0 as sent.
static func _depth_numbers() -> void:
	var parts := RunPipeline.split(RunStateCodec.serialize())
	var deepest := 0
	for key in parts:
		var text := RunPipeline.encode(key, parts[key])
		var levels := JsonDepth.STEP
		while not JsonDepth.within(text, levels):
			levels += JsonDepth.STEP
		deepest = int(max(deepest, levels))
	var gear := RunPipeline.encode("g0", RunPipeline.compact("g0", parts.g0, RunGearIds.new()))
	var started := OS.get_ticks_usec()
	for _i in 5:
		JsonDepth.within(gear)
	var guard := (OS.get_ticks_usec() - started) / 5
	started = OS.get_ticks_usec()
	for _i in 5:
		JSON.parse(gear)
	print(
		(
			"  info: late parts nest at most %d levels; g0 as sent (%d KB): guard %d usec, parse %d"
			% [deepest, gear.length() / 1024, guard, (OS.get_ticks_usec() - started) / 5]
		)
	)


# The client's time in RunGearIds.accept over a sequence's later states (once per id and session:
# the replay's client is new for every sequence).
static func _base_checks(seq: Dictionary, link_script: GDScript) -> String:
	var link = link_script.new([PEER])
	var usec := 0
	for i in seq.steps.size():
		link.update(seq.steps[i].data)
		var run: Dictionary = link.send(PEER)
		var started := OS.get_ticks_usec()
		link.stores[PEER].gear_ids.accept(run.get("bases", {}))
		if i > 0:
			usec += OS.get_ticks_usec() - started
		link.take(PEER, run)
	return ReplayReport.ms(usec)
