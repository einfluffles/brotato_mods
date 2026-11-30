extends Reference
# Suite run_oracle: the run state oracle (dev/einfluffles-RunStateReplay/run_oracle.gd) and the
# run state replay on the fixture run (run_fixture.gd): a DLC state and items that differ from
# their resource (cursed, mutated, a weapon's dmg_dealt_last_wave, another mod's field) go
# through the production pipeline (RunPipeline, RunSender, RunStore) and come out exact; the
# oracle finds a changed value, an item the game drops and a field another mod's item lost, and
# compares parsed structures where the texts of equal states differ (active_sets).

const ReplayDlcs := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay_dlcs.gd")
const FiniteJson := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/finite_json.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunStore := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_store.gd")
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const Replay := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay.gd")
const ReplayReport := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay_report.gd")
const Sequences := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay_sequences.gd")
const RunFixture := preload("res://mods-unpacked/einfluffles-TogetherTests/run_fixture.gd")
const UNKNOWN_ID := "item_bt_no_such_item"

var _t: Node = null
var _fixture = RunFixture.new()


func _init(test_mod: Node) -> void:
	_t = test_mod


func run(_together: Node):
	_fixture.setup(_t)
	_test_fixture()
	var data := RunStateCodec.serialize()
	_test_dlc_state(data)
	_test_exact(data, "fixture run")
	_test_finds(data)
	_test_active_sets()
	yield(_test_replay(), "completed")
	_fixture.teardown()


# The fixture has what it is for, as the host serializes it.
func _test_fixture() -> void:
	var entries: Dictionary = _fixture.entries
	var data := RunStateCodec.serialize()
	var p0: Dictionary = data.players_data[0]
	var p1: Dictionary = data.players_data[1]
	_t._check(_find(p0.items, entries.cursed).get("is_cursed", false), "fixture: a cursed item")
	var mutant := _find(p0.items, entries.mutant, "is_mutant")
	_t._check(
		mutant.get("is_mutant", false) and mutant.mutation_removed_effects.size() == 1,
		"fixture: a mutated item with a removed effect"
	)
	var damage = _find(p0.weapons, entries.weapon).get("dmg_dealt_last_wave")
	_t._check(damage == str(RunFixture.WEAPON_DAMAGE), "fixture: a weapon with dmg_dealt_last_wave")
	_t._check(
		_find(p1.items, entries.foreign).get("charge") == RunFixture.FOREIGN_CHARGE,
		"fixture: another mod's item with a field of its own"
	)
	_t._check(entries.dlc_weapon != "", "fixture: a DLC weapon")


# The DLC state: every weapon and item loads here (DLCs available), and dropped() sees what a
# game without them loses.
func _test_dlc_state(data: Dictionary) -> void:
	_t._check(RunOracle.dropped(data).empty(), "DLC state: the game here loads every entry")
	if _fixture.dlcs.ids.empty():
		print("  info: this game owns the DLCs; the check without them is skipped")
		return
	ReplayDlcs.restore(_fixture.dlcs)
	var lost := RunOracle.dropped(data)
	_fixture.dlcs = ReplayDlcs.own_all()
	_t._check(
		lost.has(_fixture.entries.dlc_weapon),
		"DLC state: without the DLCs the game drops their entries (%s)" % [lost]
	)


# The host's run state through the production pipeline to a client: exact under the oracle.
func _test_exact(data: Dictionary, what: String) -> void:
	var rows := Replay.replay({"steps": [{"label": what, "data": data}]}, true)
	_t._check(
		rows[0].exact and rows[0].parts,
		"%s: exact through RunPipeline, RunSender and RunStore (%s, %s)"
		% [what, ReplayReport.kb(rows[0].bytes), rows[0].mismatch]
	)


func _test_finds(data: Dictionary) -> void:
	var store = RunStore.new()
	var run: Dictionary = bytes2var(var2bytes(RunPipeline.pack_all(data)))
	store.ingest(run)
	var state: Dictionary = store.state_for(run.ids)
	_t._check(RunOracle.mismatch(data, state).empty(), "oracle: the client's state as sent")
	state.players_data[0].gold += 1
	var paths := RunOracle.mismatch(data, state)
	_t._check("players_data[0].gold" in paths, "oracle: a changed value (%s)" % [paths])
	state.players_data[0].gold -= 1
	var foreign = null
	for item in state.players_data[1].items:
		if item.my_id == RunFixture.FOREIGN_ID:
			foreign = item
	_t._check(foreign != null and foreign.charge == RunFixture.FOREIGN_CHARGE, "foreign field read")
	if foreign != null:
		foreign.charge = 0
		paths = RunOracle.mismatch(data, state)
		_t._check(not paths.empty(), "oracle: another mod's field lost (%s)" % [paths])
		foreign.charge = RunFixture.FOREIGN_CHARGE
	var unknown: Dictionary = data.duplicate(true)
	var item: Dictionary = unknown.players_data[0].items[0].duplicate(true)
	item.my_id = UNKNOWN_ID
	unknown.players_data[0].items.append(item)
	_t._check(
		RunOracle.dropped(unknown).get(UNKNOWN_ID) == 1, "oracle: an item the game drops is named"
	)
	_t._check(not RunOracle.same({"a": [1.0]}, {"a": [1.0, 2.0]}), "same: arrays by size")
	_t._check(RunOracle.same({"a": 1.0, "b": "x"}, {"b": "x", "a": 1.0}), "same: any key order")


# A run state the game deserialized keeps int keys next to the string keys of active_sets: the
# host's text prints those keys twice, and only a comparison of parsed structures calls the
# client's state exact.
func _test_active_sets() -> void:
	var state := RunStateCodec.deserialize(RunOracle.parsed(RunStateCodec.serialize()))
	RunStateCodec.apply(state)
	var data := RunStateCodec.serialize()
	var text := FiniteJson.to_text(data)
	_t._check(
		text != JSON.print(JSON.parse(text).result),
		"active_sets after a deserialize: the host's text prints keys twice"
	)
	_test_exact(data, "run state deserialized by the host")


func _test_replay():
	var sequences = Sequences.new(_t.get_tree())
	var shop = sequences.capture_shop()
	if shop is GDScriptFunctionState:
		shop = yield(shop, "completed")
	for seq in [shop, sequences.capture_levelup()]:
		var result := {"name": seq.name, "rows": Replay.measure(seq, 1)}
		var summary := Replay.summary(result.rows)
		var bad := []
		for row in result.rows:
			if not row.exact or not row.parts:
				bad.append("%s: %s" % [row.label, row.mismatch])
		_t._check(
			bad.empty() and summary.states > 2,
			"replay %s: every state exact (%d) %s" % [seq.name, summary.states, bad]
		)
		print("  info: " + ReplayReport.line(result))
	for note in sequences.notes:
		print("  info: replay note: " + note)
	# The shop goes before the fixture does (an empty scene: no game screen code runs).
	var empty := PackedScene.new()
	var root := Node.new()
	empty.pack(root)
	root.free()
	_t.get_tree().change_scene_to(empty)
	yield(_t.get_tree(), "idle_frame")


# The entry of list with that my_id (and that flag true, when given); {} when none.
static func _find(list: Array, my_id: String, flag := "") -> Dictionary:
	for entry in list:
		if entry.get("my_id") == my_id and (flag == "" or entry.get(flag, false)):
			return entry
	return {}
