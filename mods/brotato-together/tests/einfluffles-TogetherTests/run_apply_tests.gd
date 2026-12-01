extends Reference
# Suite run_apply: a client applying a patched run part to its live run state instead of a full
# deserialize (sync/run_apply.gd), checked against the full deserialize, and its fallbacks; the
# check of a patched part from its base's chunks (RunPipeline.tree / patched / tree_sum).

const RunDiff := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_diff.gd")
const RunGearIds := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_gear_ids.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunFixture := preload("res://mods-unpacked/einfluffles-TogetherTests/run_fixture.gd")
const EffectArgs := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/effect_args.gd")
const FUZZ_ROUNDS := 300
const FUZZ_STEPS := 6
const LATE_ITEMS := 240  # per player, as run_delta_late.gd
const TIMED := 7

var t: Node
var _fixture = RunFixture.new()


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	_test_tree_fuzz()
	_test_tree_shapes()
	_fixture.setup(t)
	_late_gear()
	_tree_numbers()
	_pieces()
	_fixture.teardown()
	yield(t.get_tree(), "idle_frame")


# A patched part's bytes from its base's chunks are var2bytes' bytes, their MD5 and size too, over
# chains of random patches (RunDiff, STRICT) of random parts with NaN, -0.0, infinities, 64-bit
# ints, empty containers, int and String keys side by side.
func _test_tree_fuzz() -> void:
	seed(61)
	var wrong := []
	var steps := 0
	for round_index in FUZZ_ROUNDS:
		var value := _random_part()
		var tree = RunPipeline.tree(value) if round_index % 2 == 0 else null
		for _step in FUZZ_STEPS:
			var next = _mutated(value)
			var node = RunDiff.diff(value, next, RunDiff.STRICT)
			if node == null:
				continue
			var applied = RunDiff.apply(value, node, RunDiff.STRICT)
			tree = RunPipeline.patched(tree, applied, node)
			steps += 1
			var bytes := var2bytes(applied)
			var sum := RunPipeline.tree_sum(tree)
			if RunPipeline.tree_bytes(tree) != bytes:
				wrong.append("round %d: bytes" % round_index)
			elif sum[0] != RunPipeline.md5(bytes) or sum[1] != bytes.size():
				wrong.append("round %d: MD5 or size" % round_index)
			value = applied
	t._check(
		wrong.empty() and steps > FUZZ_ROUNDS * 2,
		"check chunks: %d random patches give var2bytes' bytes and MD5 %s" % [steps, wrong.slice(0, 4)]
	)


# Patches of every node shape (whole values, splices, several splices, elements, keys added and
# removed, nodes it does not follow) on a part with a list and a dictionary one level down.
func _test_tree_shapes() -> void:
	var base := {
		"items": [{"a": 1}, {"b": NAN}, {"c": -0.0}, [], {}],
		"effects": {"1": 2, 1: "x", "big": 1 << 40, "inf": INF},
		"gold": 3,
	}
	var nodes := [
		["d", {"items": ["x", 1, 1, [{"z": 1 << 50}]]}, []],
		["d", {"items": ["m", [[0, 1, []], [5, 0, [{"e": -INF}, []]]]]}, []],
		["d", {"items": ["a", [[2, ["d", {"c": ["=", 0.0]}, []]]]]}, []],
		["d", {"items": ["=", []]}, []],
		["d", {"effects": ["d", {"1": ["=", null], "new": ["=", {}]}, ["inf"]]}, []],
		["d", {"gold": ["=", 4], "added": ["=", [NAN, -0.0]]}, ["effects"]],
		["=", {"other": true}],
	]
	var wrong := []
	for i in nodes.size():
		var applied = RunDiff.apply(base, nodes[i], RunDiff.STRICT)
		if applied == null:
			wrong.append("%d: does not apply" % i)
			continue
		for tree in [null, RunPipeline.tree(base)]:
			var made = RunPipeline.patched(tree, applied, nodes[i])
			if RunPipeline.tree_bytes(made) != var2bytes(applied):
				wrong.append(i)
			var again = RunPipeline.patched(made, applied, ["d", {}, []])
			if RunPipeline.tree_bytes(again) != var2bytes(applied):
				wrong.append("%d again" % i)
	var odd = RunPipeline.patched(RunPipeline.tree(base), base, ["?", 1])
	if RunPipeline.tree_bytes(odd) != var2bytes(base):
		wrong.append("an unknown node")
	t._check(wrong.empty(), "check chunks: every node shape gives var2bytes' bytes %s" % [wrong])


# A part as the fixture's are: lists of dictionaries, a dictionary of values, values.
func _random_part() -> Dictionary:
	var part := {}
	for i in 1 + randi() % 4:
		match randi() % 3:
			0:
				var list := []
				for _j in randi() % 8:
					list.append(_random_value(2))
				part["list%d" % i] = list
			1:
				var values := {}
				for j in randi() % 8:
					values[_random_key(j)] = _random_value(1)
				part["dict%d" % i] = values
			2:
				part[i if randi() % 2 == 0 else str(i)] = _random_value(0)
	return part


func _random_key(i: int):
	match randi() % 3:
		0:
			return i
		1:
			return str(i)
	return "key%d" % i


func _random_value(depth: int):
	var kinds := 12 if depth > 0 else 10
	match randi() % kinds:
		0:
			return null
		1:
			return randi() % 2 == 0
		2:
			return randi() % 100 - 50
		3:
			return (1 << 40) + randi()  # past 32 bits
		4:
			return randf() * 100.0
		5:
			return NAN
		6:
			return -0.0
		7:
			return INF if randi() % 2 == 0 else -INF
		8:
			return "s%d" % (randi() % 1000)
		9:
			return [] if randi() % 2 == 0 else {}
		10:
			var list := []
			for _i in randi() % 4:
				list.append(_random_value(depth - 1))
			return list
	var values := {}
	for i in randi() % 4:
		values[_random_key(i)] = _random_value(depth - 1)
	return values


# A changed copy of part (a value, a list's elements removed, inserted or changed, a key added or
# removed), sharing what it leaves alone.
func _mutated(part: Dictionary) -> Dictionary:
	var next := part.duplicate()
	var keys := next.keys()
	if keys.empty():
		next["new"] = _random_value(1)
		return next
	var key = keys[randi() % keys.size()]
	var value = next[key]
	match typeof(value):
		TYPE_ARRAY:
			var list: Array = value.duplicate()
			match randi() % 4:
				0:
					if not list.empty():
						list.remove(randi() % list.size())
				1:
					list.insert(randi() % (list.size() + 1), _random_value(2))
				2:
					list.append(_random_value(2))
				3:
					if not list.empty():
						list[randi() % list.size()] = _random_value(2)
			next[key] = list
		TYPE_DICTIONARY:
			var values: Dictionary = value.duplicate()
			var inner := values.keys()
			if inner.empty() or randi() % 3 == 0:
				values[_random_key(randi() % 20)] = _random_value(1)
			elif randi() % 2 == 0:
				values.erase(inner[randi() % inner.size()])
			else:
				values[inner[randi() % inner.size()]] = _random_value(1)
			next[key] = values
		_:
			if randi() % 4 == 0:
				next.erase(key)
			else:
				next[key] = _random_value(0)
	return next


# The fixture with a late run's gear, as run_delta_late.gd makes it.
static func _late_gear() -> void:
	seed(1)
	var curse = ItemService.get_dlc_data_by_id(RunFixture.CURSE_DLC)
	for p in 2:
		for i in LATE_ITEMS:
			var item = ItemService.items[(i * 13 + p) % ItemService.items.size()]
			if i % 2 == 1 and ItemService.can_item_be_cursed(item):
				item = curse.curse_item(item, 0, true, RunFixture.CURSE_MODIFIER)
			RunData.add_item(item, p)
	RunData.current_wave = 40


# The client's check of a late gear part (as sent, by id) and a player part, from the base's
# chunks: the first patch of a chain (the base has none), a later one (from the first one's),
# against var2bytes and MD5 of the whole result. Medians of TIMED, printed.
func _tree_numbers() -> void:
	var parts := RunPipeline.split(RunStateCodec.serialize())
	var gear: Dictionary = RunPipeline.compact("g0", parts.g0, RunGearIds.new())
	gear = bytes2var(var2bytes(RunPipeline.shape(gear)))
	var player: Dictionary = bytes2var(var2bytes(RunPipeline.shape(parts.p0)))
	var lines := []
	var same := true
	for case in [["gear, an item consumed", gear, "items"], ["player, xp", player, "current_xp"]]:
		var first_value := _changed(case[1], case[2], 1)
		var node = RunDiff.diff(case[1], first_value, RunDiff.STRICT)
		var applied = RunDiff.apply(case[1], node, RunDiff.STRICT)
		var later_value := _changed(applied, case[2], 2)
		var later_node = RunDiff.diff(applied, later_value, RunDiff.STRICT)
		var later = RunDiff.apply(applied, later_node, RunDiff.STRICT)
		var times := {"whole": [], "first": [], "later": []}
		for _i in TIMED:
			var started := OS.get_ticks_usec()
			RunPipeline.md5(var2bytes(applied))
			times.whole.append(OS.get_ticks_usec() - started)
			started = OS.get_ticks_usec()
			var first = RunPipeline.patched(null, applied, node)
			var sum: Array = RunPipeline.tree_sum(first)
			times.first.append(OS.get_ticks_usec() - started)
			same = same and sum[0] == RunPipeline.md5(var2bytes(applied))
			started = OS.get_ticks_usec()
			sum = RunPipeline.tree_sum(RunPipeline.patched(first, later, later_node))
			times.later.append(OS.get_ticks_usec() - started)
			same = same and sum[0] == RunPipeline.md5(var2bytes(later))
		var line: String = "%s (%d KB):" % [case[0], var2bytes(applied).size() / 1024]
		for step in times:
			times[step].sort()
			line += " %s %d" % [step, times[step][TIMED / 2]]
		lines.append(line + " usec")
	t._check(same, "check chunks: a late gear and player part's MD5 from chunks is var2bytes'")
	for line in lines:
		print("  info: check of a patched part: " + line)


func _pieces() -> void:
	var data := RunStateCodec.serialize()
	var parts := RunPipeline.split(data)
	var raw = JSON.parse(JSON.print(data)).result
	var times := {}
	var started := OS.get_ticks_usec()
	var items: Array = raw.players_data[0].items
	for i in 20:
		var item = items[i * 3]
		var base = ItemService.get_element_safe(ItemService.items, item.my_id)
		if base == null:
			continue
		var made = base.duplicate()
		made.deserialize_and_merge(item)
	times["item x20"] = OS.get_ticks_usec() - started
	var player: Dictionary = raw.players_data[0].duplicate()
	player["items"] = []
	for step in ["copy", "deser", "settle"]:
		pass
	started = OS.get_ticks_usec()
	var copy: Dictionary = player.duplicate(true)
	times["player copy"] = OS.get_ticks_usec() - started
	started = OS.get_ticks_usec()
	var made = PlayerRunData.new().deserialize(copy)
	times["player deser"] = OS.get_ticks_usec() - started
	started = OS.get_ticks_usec()
	EffectArgs.settle({"players_data": [made]}, false)
	times["player settle"] = OS.get_ticks_usec() - started
	var no_app: Dictionary = player.duplicate(true)
	no_app["appearances"] = []
	started = OS.get_ticks_usec()
	PlayerRunData.new().deserialize(no_app)
	times["player deser no appearances %d" % player.appearances.size()] = OS.get_ticks_usec() - started
	var no_eff: Dictionary = player.duplicate(true)
	no_eff["effects"] = {}
	started = OS.get_ticks_usec()
	PlayerRunData.new().deserialize(no_eff)
	times["player deser no effects %d" % player.effects.size()] = OS.get_ticks_usec() - started
	var no_w: Dictionary = player.duplicate(true)
	no_w["weapons"] = []
	started = OS.get_ticks_usec()
	PlayerRunData.new().deserialize(no_w)
	times["player deser no weapons %d" % player.weapons.size()] = OS.get_ticks_usec() - started
	started = OS.get_ticks_usec()
	PlayerRunData.new()
	times["player new"] = OS.get_ticks_usec() - started
	var common: Dictionary = raw.duplicate(true)
	common["players_data"] = []
	common["shop_items"] = []
	common["locked_shop_items"] = []
	started = OS.get_ticks_usec()
	ProgressDataLoaderV3.new().deserialize_run_state(common)
	times["common deser %d chal" % raw.challenges_completed_this_run.size()] = OS.get_ticks_usec() - started
	started = OS.get_ticks_usec()
	ProgressDataLoaderV3.new()
	times["loader new"] = OS.get_ticks_usec() - started
	print("  info: pieces %s" % [times])


# A copy of part with field changed as a step of a shop or a level-up changes it: an item consumed
# (one removed from the middle, one appended), or xp and level.
static func _changed(part: Dictionary, field: String, step: int) -> Dictionary:
	var next := part.duplicate()
	if field == "items":
		var items: Array = part.items.duplicate()
		items.remove(40 * step)
		items.append(["item_bt_check_%d" % step])
		next["items"] = items
	else:
		next["current_xp"] = 12.5 * step
		next["current_level"] = 7 + step
	return next
