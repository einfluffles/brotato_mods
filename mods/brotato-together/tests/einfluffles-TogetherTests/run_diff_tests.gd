extends Reference
# Suite run_diff: the run state's structural patches (sync/run_diff.gd): diff(old, new) and
# apply(base, patch) in both comparison modes, on random values and on the fixture run's states,
# and malformed patches refused.
#   random: PAIRS pairs of nested values (dictionaries with keys like 1 and "1", arrays, ints,
#     floats, strings, NaN, inf, -0.0) per mode: apply(old, diff(old, new)) is new, old is
#     unchanged, diff is null exactly when old and new are equal; in AS_JSON also as R4 would send
#     it (the parsed texts diffed, the patch as text, the client's result hashing as the host's
#     parse of new); in STRICT also with the patch through var2bytes
#   keys: the order of keys after apply, int and string keys that look alike (active_sets)
#   hash: what hash() does not tell apart (true and 1, null and false, ...), and diff does
#   network: malformed patches and fuzzed ones give null and a reason and leave base as it was; the
#     depth and node limits on both sides; small patches that would copy a large value again and
#     again (an element index named twice) refused at once
#   fixture: every part of every pair of consecutive states of the fixture run (shop and level-up
#     sequences, and a state the game deserialized), and one changed leaf in a 400 KB part

const FiniteJson := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/finite_json.gd")
const RunDiff := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_diff.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunFixture := preload("res://mods-unpacked/einfluffles-TogetherTests/run_fixture.gd")
const Sequences := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay_sequences.gd")
const RunDiffEdits := preload("res://mods-unpacked/einfluffles-TogetherTests/run_diff_edits.gd")
const PAIRS := 2000
const FUZZ := 2000
const SEED := 20261130
const GEN_DEPTH := 4
const KEYS := ["a", "b", "c", "1", "2", 1, 2]
const STRINGS := ["", "a", "1", "x y", "nan", "äö"]
const SPECIALS := [NAN, INF, -INF, null, true, false]  # and -0.0 (_value)
const JUNK := [
	-1, 0, 1, 2.5, NAN, INF, 1e30, "=", "d", "a", "x", "q", null, [], {}, ["="], ["=", 1, 2],
	["d", {}, []], ["a", []], ["x", 0, 0, []], [0, ["=", 1]], [-1, ["=", 1]], [1.5, ["=", 1]],
]
const BIG_PART := 400 * 1024  # characters of JSON text
const SMALL_PATCH := 200  # bytes, before compression
const SHOWN := 3  # failing cases named per check
const AMPLIFY_MSEC := 1000  # a refusal is immediate; the probes took 20 s and 118 s before
const SPLICES := "m"  # RunDiff.SPLICES
const LONG_LIST := 20000
const LONG_LIST_MSEC := 3000

var _t: Node = null
var _rng := RandomNumberGenerator.new()
var _fixture = RunFixture.new()


func _init(test_mod: Node) -> void:
	_t = test_mod


func run(_together: Node):
	_rng.seed = SEED
	_test_modes()
	_test_hash()
	_test_order()
	_test_keys()
	_test_random(RunDiff.STRICT, "STRICT")
	_test_random(RunDiff.AS_JSON, "AS_JSON")
	_test_transport()
	_test_malformed()
	_test_limits()
	_test_fuzz()
	_test_lists()
	_test_list_fuzz()
	_test_list_cost()
	RunDiffEdits.new(_t).run()
	_fixture.setup(_t)
	yield(_test_fixture(), "completed")
	_fixture.teardown()


func _test_modes() -> void:
	var json := RunDiff.AS_JSON
	var strict := RunDiff.STRICT
	_t._check(RunDiff.same(1, 1.0, json) and not RunDiff.same(1, 1.0, strict), "same: 1 and 1.0")
	_t._check(RunDiff.same(NAN, NAN, json) and RunDiff.same(NAN, NAN, strict), "same: NaN, NaN")
	var zero := _negative_zero()
	_t._check(var2bytes(zero) != var2bytes(0.0), "a negative zero (made at run time)")
	_t._check(
		not RunDiff.same(zero, 0.0, json) and not RunDiff.same(zero, 0.0, strict), "same: -0.0, 0.0"
	)
	_t._check(not RunDiff.same(1, "1", json) and not RunDiff.same(true, 1, json), "same: types")
	_t._check(
		RunDiff.same({"1": [1.0]}, {1: [1]}, json) and not RunDiff.same({"1": 1}, {1: 1}, strict),
		"same: keys by name in AS_JSON, by type in STRICT"
	)
	var ab := {"a": 1, "b": 2}
	var ba := {"b": 2, "a": 1}
	_t._check(not RunDiff.same(ab, ba, json) and not RunDiff.same(ab, ba, strict), "same: order")
	_t._check(RunDiff.diff({"a": [1, 2]}, {"a": [1.0, 2.0]}, json) == null, "diff: ints as floats")
	var patch = RunDiff.diff({"a": [1, 2]}, {"a": [1.0, 2]}, strict)
	var result = RunDiff.apply({"a": [1, 2]}, patch, strict)
	_t._check(typeof(result.a[0]) == TYPE_REAL, "diff STRICT: an int that became a float")
	_t._check(RunDiff.diff([NAN], [NAN], strict) == null, "diff: NaN to NaN is no change")
	var inf := INF
	var other_nan: float = inf - inf  # a NaN of other bits than NAN's
	var nan_patch = RunDiff.diff({"x": NAN}, {"x": other_nan}, strict)
	var nan_result = RunDiff.apply({"x": NAN}, nan_patch, strict)
	_t._check(
		(
			var2bytes(other_nan) != var2bytes(NAN)
			and RunDiff.same(NAN, other_nan, json)
			and not RunDiff.same(NAN, other_nan, strict)
			and nan_patch != null
			and var2bytes(nan_result) == var2bytes({"x": other_nan})
		),
		"STRICT: NaNs of other bits differ (INF - INF and NAN), the patch gives the new bits"
	)
	_t._check(RunDiff.diff([0.0], [zero], strict) != null, "diff STRICT: 0.0 to -0.0")
	_t._check(
		RunDiff.diff([0.0], [zero], json) != null and var2bytes(_parsed([zero])[0]) == var2bytes(zero),
		"diff AS_JSON: 0.0 to -0.0 (JSON prints -0)"
	)
	_t._check(RunDiff.top_keys(RunDiff.diff(ab, {"a": 2}, json)) == ["a", "b"], "top_keys")
	_t._check(RunDiff.top_keys(RunDiff.diff([1], [2], json)) == null, "top_keys: an array patch")
	var null_patch := RunDiff.try_apply({"a": 1}, RunDiff.diff({"a": 1}, null, json), json)
	_t._check(null_patch == [null, ""], "try_apply: a value made null")


# What hash() cannot tell apart (docs/implementation.md, "Patches"): a check of a patched part by
# hash() alone cannot see these, nor can the hash of its var2bytes. diff and same() can.
func _test_hash() -> void:
	var zero := _negative_zero()
	var cases := [
		[true, 1, "true and 1"],
		[null, false, "null and false"],
		[null, 0, "null and 0"],
		[JSON.parse("[null]").result, JSON.parse("[false]").result, "parsed [null] and [false]"],
		[zero, 0.0, "-0.0 and 0.0"],
		[1, 4294967297, "1 and 4294967297 (32 bits)"],
		[[1, 0], [0, 33], "[1, 0] and [0, 33] (linear)"],
	]
	for case in cases:
		var told := true
		var old := [case[0]]
		var new := [case[1]]
		for mode in [RunDiff.AS_JSON, RunDiff.STRICT]:
			told = told and not RunDiff.same(old, new, mode)
			told = told and _applies(old, RunDiff.diff(old, new, mode), new, mode)
		_t._check(
			hash(case[0]) == hash(case[1]) and told,
			"hash(): %s hash alike, diff tells them apart" % case[2]
		)
	_t._check(
		hash(var2bytes([8449])) == hash(var2bytes([2])) and var2bytes(true).size() == 8,
		"hash() of var2bytes: [8449] and [2] hash alike; true and 1 have 8 bytes each"
	)
	var vector := Vector2(NAN, 0)
	var pool := PoolRealArray([NAN])
	_t._check(
		RunDiff.same(vector, Vector2(NAN, 0)) and RunDiff.diff(vector, Vector2(NAN, 0)) == null
		and RunDiff.same(pool, PoolRealArray([NAN]), RunDiff.STRICT),
		"same() and diff agree on a Vector2 and a pool array with NaN (by bytes)"
	)


# The order of keys after apply is new's, also through JSON text (R4 hashes the result).
func _test_order() -> void:
	var old := {"a": 1, "b": 2, "c": 3}
	var cases := [
		[{"a": 1, "c": 3, "d": 4}, "d", "a key removed, one added"],
		[{"a": 1, "b": 2, "c": 3, "z": 1, "y": 2}, "d", "keys added in order"],
		[{"c": 3, "a": 1, "b": 2}, "=", "keys moved"],
		[{"a": 1, "c": 3, "b": 5}, "=", "a key removed and added again"],
		[{"b": 2, "c": 4}, "d", "the first key removed"],
	]
	for case in cases:
		for mode in [RunDiff.AS_JSON, RunDiff.STRICT]:
			var patch = RunDiff.diff(old, case[0], mode)
			var result = RunDiff.apply(old, patch, mode)
			var sent = RunDiff.apply(_parsed(old), _parsed(patch), mode)
			_t._check(
				patch[0] == case[1]
				and result.keys() == case[0].keys()
				and hash(result) == hash(case[0])
				and hash(sent) == hash(_parsed(case[0])),
				"order, mode %d: %s (%s)" % [mode, case[2], patch]
			)


# Keys that look alike: 1 and "1". The game keeps int keys next to the string keys it read in a
# player's active_sets after a deserialize.
func _test_keys() -> void:
	var json := RunDiff.AS_JSON
	var strict := RunDiff.STRICT
	var parsed: Dictionary = _parsed({"5": 1, "7": 2})
	var game := {"5": 1, "7": 2, 5: 1, 7: 2}
	_t._check(RunDiff.diff(parsed, game, json) == null, "keys: active_sets with int keys too")
	var twice := {"5": 1, 5: 3}
	_t._check(_parsed(twice).get("5", 0.0) == 3.0,"keys: JSON.parse keeps a key's later value")
	var patch = RunDiff.diff({"5": 1.0}, twice, json)
	var result = RunDiff.apply({"5": 1.0}, _parsed(patch), json)
	_t._check(hash(result) == hash(_parsed(twice)), "keys: AS_JSON reads a key twice as JSON does")
	result = RunDiff.apply({1: "a"}, RunDiff.diff({1: "a"}, {"1": "a"}, strict), strict)
	_t._check(
		result.keys() == ["1"] and typeof(result.keys()[0]) == TYPE_STRING,
		"keys STRICT: an int key that became a string"
	)
	var mixed := {1: "a", "1": "b"}
	var swapped := {"1": "b", 1: "c"}
	patch = bytes2var(var2bytes(RunDiff.diff(mixed, swapped, strict)))
	result = RunDiff.apply(mixed, patch, strict)
	_t._check(var2bytes(result) == var2bytes(swapped), "keys STRICT: 1 and \"1\" in one dictionary")
	result = RunDiff.apply({"1": 0.0, 1: 2}, ["d", {"1": ["=", 5]}, []], json)
	_t._check(result.size() == 1 and result["1"] == 5, "keys AS_JSON: a base with int keys")
	_t._check(RunDiff.named({1: 1, "2": 2}).keys() == ["1", "2"], "keys: named()")


func _test_random(mode: int, name: String) -> void:
	var bad := []
	var bad_null := []
	var nodes := 0
	var collisions := []
	for i in PAIRS:
		var pair := _pair(i)
		var old = pair[0]
		var new = pair[1]
		var before := var2bytes(old)
		var patch = RunDiff.diff(old, new, mode)
		if (patch == null) != RunDiff.same(old, new, mode):
			bad_null.append(i)
		var ok := _applies(old, patch, new, mode)
		if mode == RunDiff.STRICT:
			ok = ok and _applies(old, bytes2var(var2bytes(patch)), new, mode)
		if not ok or var2bytes(old) != before:
			bad.append(i)
		nodes += _count(patch)
		var collision := _collision(old, new)
		if not collision.empty():
			collisions.append(collision)
	_t._check(
		bad.empty(),
		"random %s: apply(old, diff(old, new)) is new, old unchanged (%d pairs, seed %d) %s"
		% [name, PAIRS, SEED, _shown(bad)]
	)
	_t._check(bad_null.empty(), "random %s: diff null exactly on equal pairs %s" % [name, bad_null])
	print("  info: random %s: %d patch nodes over %d pairs" % [name, nodes, PAIRS])
	if not collisions.empty():
		print(
			"  info: random %s: %d pairs with equal hash() and other values, as %s and %s"
			% [name, collisions.size(), collisions[0][0], collisions[0][1]]
		)


# The first pair of subtrees at one path of old and new whose hash() is equal while their values
# differ, also as JSON sees them ([] when none): how often a check by hash() alone misses one.
static func _collision(old, new) -> Array:
	if typeof(old) != typeof(new):
		return []
	if typeof(old) != TYPE_DICTIONARY and typeof(old) != TYPE_ARRAY:
		return []
	if hash(old) == hash(new) and not RunDiff.same(old, new, RunDiff.AS_JSON):
		return [old, new]
	var keys = old.keys() if typeof(old) == TYPE_DICTIONARY else range(min(old.size(), new.size()))
	for key in keys:
		if typeof(old) == TYPE_DICTIONARY and not new.has(key):
			continue
		var found := _collision(old[key], new[key])
		if not found.empty():
			return found
	return []


# Whether patch turns old into new: in STRICT the same bytes, in AS_JSON the same parsed text.
func _applies(old, patch, new, mode: int) -> bool:
	var result := RunDiff.try_apply(old, patch, mode)
	if result[1] != "":
		return false
	if mode == RunDiff.STRICT:
		return var2bytes(result[0]) == var2bytes(new) and hash(result[0]) == hash(new)
	return var2bytes(_parsed(result[0])) == var2bytes(_parsed(new))


# As R4 sends a part: the host diffs its parse of the old and new texts (or, C*, its own data),
# the patch travels as text, the client applies it to its parse of the old text and checks the
# result's hash against the hash of the host's parse of the new text.
func _test_transport() -> void:
	var bad := []
	var bad_raw := []
	for i in PAIRS:
		var pair := _pair(i)
		var old = _parsed(pair[0])
		var new = _parsed(pair[1])
		var patch = RunDiff.diff(old, new, RunDiff.AS_JSON)
		var result := RunDiff.try_apply(old, _parsed(patch), RunDiff.AS_JSON)
		if result[1] != "" or hash(result[0]) != hash(new) or var2bytes(result[0]) != var2bytes(new):
			bad.append(i)
		patch = RunDiff.diff(pair[0], pair[1], RunDiff.AS_JSON)
		result = RunDiff.try_apply(old, _parsed(patch), RunDiff.AS_JSON)
		if result[1] != "" or hash(result[0]) != hash(new):
			bad_raw.append(i)
	_t._check(
		bad.empty(), "transport: the client's result hashes as the host's parse %s" % _shown(bad)
	)
	_t._check(bad_raw.empty(), "transport: also when diffing unparsed data %s" % _shown(bad_raw))


func _test_malformed() -> void:
	var dict := {"a": [1, 2, 3], "b": {"c": 1}}
	var list := [1, 2, 3]
	var replace := ["=", 0]
	var cases := [
		[list, ["q", 1], "a wrong tag"],
		[list, [1, 2], "a tag that is not a string"],
		[list, [], "an empty node"],
		[list, "=", "a node that is not an array"],
		[list, {"=": 1}, "a dictionary as node"],
		[list, ["="], "= without its value"],
		[list, ["=", 1, 2], "= with one more value"],
		[list, ["a", [[3, replace]]], "an index past the end"],
		[list, ["a", [[-1, replace]]], "a negative index"],
		[list, ["a", [[0.5, replace]]], "a fractional index"],
		[list, ["a", [[NAN, replace]]], "a NaN index"],
		[list, ["a", [[INF, replace]]], "an infinite index"],
		[list, ["a", [["0", replace]]], "a string index"],
		[list, ["a", [[0]]], "an element without a node"],
		[list, ["a", [5]], "an element that is not a pair"],
		[list, ["a", 5], "elements that are not a list"],
		[list, ["x", -1, 0, []], "a negative splice"],
		[list, ["x", 0, -1, []], "a negative deleted count"],
		[list, ["x", 2, 2, []], "a splice past the end"],
		[list, ["x", 4, 0, []], "a splice start past the end"],
		[list, ["x", 0, 0, 5], "splice values that are not a list"],
		[list, ["x", 0, 0], "a splice without values"],
		[list, ["d", {}, []], "a dictionary patch for an array"],
		[dict, ["a", []], "an elements patch for a dictionary"],
		[dict, ["x", 0, 0, []], "a splice for a dictionary"],
		[dict, ["d", {"b": ["d", {"c": ["d", {}, []]}, []]}, []], "a dictionary patch for an int"],
		[dict, ["d", {}, ["zz"]], "a key to remove that base lacks"],
		[dict, ["d", {"a": replace}, ["a"]], "a key patched and removed"],
		[dict, ["d", {"zz": ["d", {}, []]}, []], "a dictionary patch for a missing key"],
		[dict, ["d", {1: replace}, []], "a key that is not a name (AS_JSON)"],
		[dict, ["d", {}, [1]], "a removed key that is not a name (AS_JSON)"],
		[dict, ["d", {}, "a"], "removed keys that are not a list"],
		[dict, ["d", [], []], "changes that are not a dictionary"],
		[dict, ["d", {"a": ["a", [[0, ["q"]]]]}, []], "a bad node deep inside"],
		[list, ["a", [[1, replace], [1, replace]]], "an index twice"],
		[list, ["a", [[2, replace], [0, replace]]], "indices descending"],
		[list, ["m", []], "no splices"],
		[list, ["m", 5], "splices that are not a list"],
		[list, ["m", [[0, 0]]], "a splice without values in m"],
		[list, ["m", [5]], "a splice that is not a list in m"],
		[list, ["m", [[0, 2, []], [1, 0, [4]]]], "splices that overlap"],
		[list, ["m", [[2, 0, []], [0, 1, []]]], "splices descending"],
		[list, ["m", [[2, 2, []]]], "a splice in m past the end"],
		[list, ["m", [[-1, 0, []]]], "a negative splice in m"],
		[list, ["m", [[0, 0, []]], 1], "m with one more value"],
		[dict, ["m", [[0, 0, []]]], "splices for a dictionary"],
	]
	for case in cases:
		var before := var2bytes(case[0])
		var result := RunDiff.try_apply(case[0], case[1], RunDiff.AS_JSON)
		_t._check(
			result[0] == null
			and result[1] != ""
			and RunDiff.apply(case[0], case[1], RunDiff.AS_JSON) == null
			and var2bytes(case[0]) == before,
			"malformed: %s refused (%s)" % [case[2], result[1]]
		)
	var typed := RunDiff.try_apply({1: "a", "1": "b"}, ["d", {}, [1]], RunDiff.STRICT)
	_t._check(
		typed[1] == "" and typed[0].keys() == ["1"], "STRICT: an int key removed, \"1\" kept"
	)
	var float_index := ["a", [[1.0, ["=", 0]]]]
	_t._check(
		RunDiff.try_apply(list, float_index, RunDiff.STRICT)[1] != ""
		and RunDiff.try_apply(list, float_index, RunDiff.AS_JSON)[1] == "",
		"an index 1.0: refused in STRICT, index 1 in AS_JSON (JSON.parse gives floats)"
	)
	_test_amplification()


# A small patch that names one element many times would copy a large value each time (minutes on
# a client): indices must ascend, so it is refused at once.
func _test_amplification() -> void:
	var big := []
	big.resize(200000)
	var pairs := [[0, ["=", big]]]
	for _i in 10000:
		pairs.append([0, ["a", []]])
	_refused_fast([0], ["a", pairs], "an element patched again 10000 times after a 200000 array")
	var keys := {}
	for i in 5000:
		keys["k%d" % i] = i
	pairs = []
	for _i in RunDiff.MAX_NODES - 10:
		pairs.append([0, ["d", {}, []]])
	_refused_fast([keys], ["a", pairs], "a 5000 key dictionary patched %d times" % pairs.size())


func _refused_fast(base, patch, what: String) -> void:
	var started := OS.get_ticks_msec()
	var result := RunDiff.try_apply(base, patch, RunDiff.STRICT)
	var msec := OS.get_ticks_msec() - started
	_t._check(
		result[1] != "" and msec < AMPLIFY_MSEC,
		"amplification: %s refused in %d ms (%s)" % [what, msec, result[1]]
	)


# Depth and node limits: apply refuses past them, diff's own patches stay within them.
func _test_limits() -> void:
	var deep = _nested(RunDiff.MAX_DEPTH + 6, 0)
	var deeper = _nested(RunDiff.MAX_DEPTH + 6, 1)
	for mode in [RunDiff.AS_JSON, RunDiff.STRICT]:
		var patch = RunDiff.diff(deep, deeper, mode)
		_t._check(
			_depth(patch) <= RunDiff.MAX_DEPTH and _applies(deep, patch, deeper, mode),
			"limits, mode %d: a change %d levels down (patch depth %d)"
			% [mode, RunDiff.MAX_DEPTH + 6, _depth(patch)]
		)
	_t._check(
		RunDiff.try_apply(deep, _nested_patch(RunDiff.MAX_DEPTH), RunDiff.STRICT)[1] == "",
		"limits: a patch %d nodes deep applies" % RunDiff.MAX_DEPTH
	)
	_t._check(
		RunDiff.try_apply(deep, _nested_patch(RunDiff.MAX_DEPTH + 1), RunDiff.STRICT)[1] != "",
		"limits: a patch %d nodes deep is refused" % (RunDiff.MAX_DEPTH + 1)
	)
	var zeros := []
	zeros.resize(RunDiff.MAX_NODES + 1)
	for i in zeros.size():
		zeros[i] = 0
	var ones := []
	for i in zeros.size():
		ones.append(1)
	var patch = RunDiff.diff(zeros, ones, RunDiff.STRICT)
	_t._check(
		patch[0] == "=" and _applies(zeros, patch, ones, RunDiff.STRICT),
		"limits: diff past %d nodes replaces the whole value" % RunDiff.MAX_NODES
	)
	var pairs := []
	for i in RunDiff.MAX_NODES - 1:
		pairs.append([i, ["=", 1]])
	_t._check(
		RunDiff.try_apply(zeros, ["a", pairs], RunDiff.STRICT)[1] == "",
		"limits: a patch of %d nodes applies" % RunDiff.MAX_NODES
	)
	pairs.append([RunDiff.MAX_NODES - 1, ["=", 1]])
	_t._check(
		RunDiff.try_apply(zeros, ["a", pairs], RunDiff.STRICT)[1] != "",
		"limits: a patch of %d nodes is refused" % (RunDiff.MAX_NODES + 1)
	)


# The game's list edits that keep a list's size (an item consumed or mutated: removed from the
# middle, its successor appended), an insert in the middle and a few others: patches that send only
# what was added, and apply to new.
func _test_lists() -> void:
	var items := _items(60)
	var added := {"my_id": "item_new", "value": 99, "effects": [{"key": "stat_luck", "value": 3}]}
	var shifted: Array = items.duplicate()
	shifted.remove(20)
	shifted.append(added)
	var inserted: Array = items.duplicate()
	inserted.insert(30, added)
	var twice: Array = items.duplicate()
	twice.remove(40)
	twice.remove(10)
	twice.append(added)
	twice.append(items[0])
	var front: Array = items.duplicate()
	front.pop_front()
	front.append(added)
	var in_place: Array = items.duplicate(true)
	in_place[25].value += 1
	var cases := [
		["one removed from the middle, one appended", shifted, SPLICES, 1],
		["one inserted in the middle", inserted, RunDiff.SPLICE, 1],
		["two removed, two appended", twice, SPLICES, 2],
		["the first removed, one appended", front, SPLICES, 1],
		["one changed in place", in_place, RunDiff.ELEMENTS, 1],
	]
	for case in cases:
		for mode in [RunDiff.STRICT, RunDiff.AS_JSON]:
			var patch = RunDiff.diff(items, case[1], mode)
			var sent := _sets(patch)
			var ok: bool = (
				typeof(patch) == TYPE_ARRAY
				and patch[0] == case[2]
				and sent.size() == case[3]
				and _applies(items, patch, case[1], mode)
				and _applies(items, bytes2var(var2bytes(patch)), case[1], mode)
			)
			_t._check(
				ok,
				"lists, mode %d: %s: %s, %d values sent (%d B)"
				% [mode, case[0], patch[0] if patch else null, sent.size(), var2bytes(patch).size()]
			)
	var rerolled := _items(60, "other")
	var patch = RunDiff.diff(items, rerolled, RunDiff.STRICT)
	_t._check(
		_applies(items, patch, rerolled, RunDiff.STRICT),
		"lists: every element replaced (a reroll) still applies (%s)" % patch[0]
	)


# Random edits of lists (removals, inserts, appends, changes in place, moves) of small values,
# items and duplicates: apply(old, diff(old, new)) is new in both modes, also after var2bytes.
func _test_list_fuzz() -> void:
	var bad := []
	var tags := {}
	for i in PAIRS:
		var old := []
		for _j in _rng.randi_range(0, 40):
			old.append(_list_value())
		var new: Array = old.duplicate(true)
		for _edit in _rng.randi_range(1, 6):
			var at := _rng.randi_range(0, new.size())
			match _rng.randi() % 6:
				0:
					if at < new.size():
						new.remove(at)
				1:
					new.insert(at, _list_value())
				2:
					new.append(_list_value())
				3:
					if at < new.size():
						new[at] = _list_value()
				4:
					if at < new.size():
						var moved = new[at]
						new.remove(at)
						new.insert(_rng.randi_range(0, new.size()), moved)
				_:
					if at < new.size() and typeof(new[at]) == TYPE_DICTIONARY:
						new[at]["value"] = _rng.randi_range(0, 3)
		var mode: int = RunDiff.STRICT if i % 2 == 0 else RunDiff.AS_JSON
		var before := var2bytes(old)
		var patch = RunDiff.diff(old, new, mode)
		if patch != null:
			tags[patch[0]] = tags.get(patch[0], 0) + 1
		var ok := _applies(old, patch, new, mode) and var2bytes(old) == before
		if mode == RunDiff.STRICT:
			ok = ok and _applies(old, bytes2var(var2bytes(patch)), new, mode)
		if not ok:
			bad.append(i)
	_t._check(
		bad.empty(),
		"list fuzz: %d edited lists, patch(old) is new %s (nodes %s)" % [PAIRS, _shown(bad), tags]
	)


func _list_value():
	match _rng.randi() % 4:
		0:
			return _rng.randi_range(0, 5)
		1:
			return ["item_%d" % _rng.randi_range(0, 5)]
	return {"my_id": "item_%d" % _rng.randi_range(0, 8), "value": _rng.randi_range(0, 3)}


# The diff of long lists stays linear: one removal and an append in 20000 elements, and more edits
# than RunDiff.MAX_EDITS spread over them (the edit script search gives up).
func _test_list_cost() -> void:
	var long := []
	for i in LONG_LIST:
		long.append(["item_%d" % i])
	var shifted: Array = long.duplicate()
	shifted.remove(LONG_LIST / 2)
	shifted.append(["item_new"])
	var scattered: Array = long.duplicate()
	for i in range(0, LONG_LIST, LONG_LIST / (RunDiff.MAX_EDITS * 2)):
		scattered[i] = ["changed_%d" % i]
	for case in [["one removal and an append", shifted], ["scattered changes", scattered]]:
		var started := OS.get_ticks_msec()
		var patch = RunDiff.diff(long, case[1], RunDiff.STRICT)
		var msec := OS.get_ticks_msec() - started
		_t._check(
			_applies(long, patch, case[1], RunDiff.STRICT) and msec < LONG_LIST_MSEC,
			"list cost: %d elements, %s: %d ms (%s, %d B)"
			% [LONG_LIST, case[0], msec, patch[0], var2bytes(patch).size()]
		)


func _items(count: int, prefix := "item") -> Array:
	var items := []
	for i in count:
		items.append({"my_id": "%s_%d" % [prefix, i], "value": i, "effects": [{"key": "k", "value": i}]})
	return items


# The values a patch sends whole: "=" nodes and splice values.
static func _sets(node) -> Array:
	var found := []
	if typeof(node) != TYPE_ARRAY or node.empty():
		return found
	match node[0]:
		RunDiff.SET:
			found.append(node[1])
		RunDiff.DICT:
			for key in node[1]:
				found.append_array(_sets(node[1][key]))
		RunDiff.ELEMENTS:
			for pair in node[1]:
				found.append_array(_sets(pair[1]))
		RunDiff.SPLICE:
			found.append_array(node[3])
		SPLICES:
			for splice in node[1]:
				found.append_array(splice[2])
	return found


# Patches of random pairs with random damage, applied to their base or to another value: no
# script error, a result or null, the base unchanged.
func _test_fuzz() -> void:
	var refused := 0
	var changed := []
	for i in FUZZ:
		var pair := _pair(i)
		var mode: int = RunDiff.STRICT if i % 2 == 0 else RunDiff.AS_JSON
		var patch = RunDiff.diff(pair[0], pair[1], mode)
		if typeof(patch) == TYPE_ARRAY:
			patch = patch.duplicate(true)
			for _edit in _rng.randi_range(1, 3):
				_damage(patch)
		var base = pair[0] if i % 4 < 3 else _pair(i + FUZZ)[0]
		var before := var2bytes(base)
		var result := RunDiff.try_apply(base, patch, mode)
		if result[1] != "":
			refused += 1
		if var2bytes(base) != before:
			changed.append(i)
	_t._check(changed.empty(), "fuzz: %d damaged patches, base unchanged %s" % [FUZZ, changed])
	print("  info: fuzz: %d of %d damaged patches refused" % [refused, FUZZ])


func _test_fixture():
	var sequences = Sequences.new(_t.get_tree())
	var shop = sequences.capture_shop()
	if shop is GDScriptFunctionState:
		shop = yield(shop, "completed")
	var steps: Array = shop.steps.duplicate()
	steps.append_array(sequences.capture_levelup().steps)
	var totals := {"parts": 0, "text": 0, "patch": 0, "bad": []}
	for i in range(1, steps.size()):
		_diff_states(steps[i - 1].data, steps[i].data, steps[i].label, totals)
	# A run state the game deserialized: int keys next to string keys in active_sets.
	var data := RunStateCodec.serialize()
	RunStateCodec.apply(RunStateCodec.deserialize(_parsed(data)))
	var again := RunStateCodec.serialize()
	_diff_states(data, again, "deserialized by the game", totals)
	_t._check(
		totals.bad.empty() and steps.size() > 10 and totals.parts > 0,
		"fixture: every changed part of %d consecutive states patched exactly %s"
		% [steps.size(), totals.bad]
	)
	print(
		"  info: fixture: %d changed parts, %d KB of text, %d KB of patches (AS_JSON)"
		% [totals.parts, totals.text / 1024, totals.patch / 1024]
	)
	_test_big_part(_parsed(again))
	# The shop goes before the fixture does (an empty scene: no game screen code runs).
	var empty := PackedScene.new()
	var root := Node.new()
	empty.pack(root)
	root.free()
	_t.get_tree().change_scene_to(empty)
	yield(_t.get_tree(), "idle_frame")


# Every part of two run states: STRICT on the host's data, AS_JSON as R4 would send it.
func _diff_states(old_data: Dictionary, new_data: Dictionary, label: String, totals: Dictionary):
	var old_parts := RunPipeline.split(old_data)
	var new_parts := RunPipeline.split(new_data)
	for key in new_parts:
		var old = old_parts.get(key)
		var new = new_parts[key]
		var before := var2bytes(old)
		var ok := _applies(old, RunDiff.diff(old, new, RunDiff.STRICT), new, RunDiff.STRICT)
		var old_parse = _parsed(old)
		var new_parse = _parsed(new)
		var patch = RunDiff.diff(old_parse, new_parse, RunDiff.AS_JSON)
		var result := RunDiff.try_apply(old_parse, _parsed(patch), RunDiff.AS_JSON)
		ok = ok and result[1] == "" and hash(result[0]) == hash(new_parse)
		if not ok or var2bytes(old) != before:
			totals.bad.append("%s %s" % [label, key])
		if patch != null:
			totals.parts += 1
			totals.text += _text(new).length()
			totals.patch += _text(patch).length()


# One changed leaf in a part of 400 KB of JSON text: a patch of under 200 bytes.
func _test_big_part(state: Dictionary) -> void:
	var gear: Dictionary = RunPipeline.split(state).g0
	var items: Array = gear.items
	var count := items.size()
	var length := _text(gear).length()
	while count > 0 and length < BIG_PART:
		var item = items[items.size() % count].duplicate(true)
		items.append(item)
		length += _text(item).length() + 1
	var new: Dictionary = gear.duplicate(true)
	var leaf: String = _bump_leaf(new.items[int(items.size() / 2.0)]) if count > 0 else ""
	var kb := _text(gear).length() / 1024
	for mode in [RunDiff.AS_JSON, RunDiff.STRICT]:
		var started := OS.get_ticks_usec()
		var patch = RunDiff.diff(gear, new, mode)
		var diff_usec := OS.get_ticks_usec() - started
		started = OS.get_ticks_usec()
		RunDiff.try_apply(gear, patch, mode)
		var apply_usec := OS.get_ticks_usec() - started
		var size := _text(patch).length()
		_t._check(
			leaf != "" and _applies(gear, patch, new, mode) and size < SMALL_PATCH,
			"big part, mode %d: one leaf (%s) in %d KB, patch of %d B of text"
			% [mode, leaf, kb, size]
		)
		print(
			"  info: big part, mode %d: diff %.1f ms, apply %.1f ms, patch %d B as var2bytes"
			% [mode, diff_usec / 1000.0, apply_usec / 1000.0, var2bytes(patch).size()]
		)


# The first number in value (depth first) plus one; its path, or "" when there is none.
static func _bump_leaf(value, path := "") -> String:
	var keys = value.keys() if typeof(value) == TYPE_DICTIONARY else range(value.size())
	for key in keys:
		match typeof(value[key]):
			TYPE_INT, TYPE_REAL:
				value[key] += 1
				return "%s/%s" % [path, key]
			TYPE_DICTIONARY, TYPE_ARRAY:
				var found := _bump_leaf(value[key], "%s/%s" % [path, key])
				if found != "":
					return found
	return ""


# A random pair [old, new] (i picks the kind): equal, unrelated, or new a changed copy of old.
func _pair(i: int) -> Array:
	var old = _container(1)
	match i % 10:
		0:
			return [old, old.duplicate(true)]
		1:
			return [old, _container(1)]
	return [old, _mutate(old, 1)]


func _container(depth: int):
	return _dict(depth) if _rng.randi() % 2 == 0 else _array(depth)


func _value(depth: int):
	match _rng.randi_range(0, 9 if depth < GEN_DEPTH else 4):
		0:
			return _rng.randi_range(-2, 2)
		1:
			return float(_rng.randi_range(-2, 2))
		2:
			return _rng.randf_range(-50.0, 50.0)
		3:
			return STRINGS[_rng.randi() % STRINGS.size()]
		4:
			var special := _rng.randi() % (SPECIALS.size() + 1)
			return SPECIALS[special] if special < SPECIALS.size() else _negative_zero()
		5, 6, 7:
			return _dict(depth + 1)
	return _array(depth + 1)


func _dict(depth: int) -> Dictionary:
	var dict := {}
	for _i in _rng.randi_range(0, 5):
		dict[KEYS[_rng.randi() % KEYS.size()]] = _value(depth)
	return dict


func _array(depth: int) -> Array:
	var list := []
	for _i in _rng.randi_range(0, 6):
		list.append(_value(depth))
	return list


# A changed copy of value (value itself is never changed).
func _mutate(value, depth: int):
	if _rng.randi() % 12 == 0:
		return _value(depth)
	match typeof(value):
		TYPE_DICTIONARY:
			var copy: Dictionary = value.duplicate()
			for _i in _rng.randi_range(1, 3):
				var keys := copy.keys()
				var op := _rng.randi() % 8
				if op < 3 and not keys.empty():
					var key = keys[_rng.randi() % keys.size()]
					copy[key] = _mutate(copy[key], depth + 1)
				elif op < 5:
					copy[KEYS[_rng.randi() % KEYS.size()]] = _value(depth + 1)
				elif op < 7 and not keys.empty():
					copy.erase(keys[_rng.randi() % keys.size()])
				else:
					var shuffled := {}
					keys.invert()
					for key in keys:
						shuffled[key] = copy[key]
					copy = shuffled
			return copy
		TYPE_ARRAY:
			var copy: Array = value.duplicate()
			for _i in _rng.randi_range(1, 3):
				var at := _rng.randi_range(0, copy.size())
				var op := _rng.randi() % 4
				if op == 0 and at < copy.size():
					copy[at] = _mutate(copy[at], depth + 1)
				elif op == 1:
					copy.insert(at, _value(depth + 1))
				elif op == 2 and at < copy.size():
					copy.remove(at)
				else:
					copy.append(_value(depth + 1))
			return copy
	return _value(depth) if _rng.randi() % 4 != 0 else value


# One random edit somewhere in patch (in place): an element or a value replaced by junk, one
# removed, or junk added.
func _damage(patch: Array) -> void:
	var containers := []
	_containers(patch, containers)
	var target = containers[_rng.randi() % containers.size()]
	var junk = JUNK[_rng.randi() % JUNK.size()]
	if typeof(junk) == TYPE_ARRAY or typeof(junk) == TYPE_DICTIONARY:
		junk = junk.duplicate(true)
	if typeof(target) == TYPE_DICTIONARY:
		var keys: Array = target.keys()
		if keys.empty() or _rng.randi() % 3 == 0:
			target[KEYS[_rng.randi() % KEYS.size()]] = junk
		else:
			target[keys[_rng.randi() % keys.size()]] = junk
		return
	match _rng.randi() % 3:
		0:
			target.append(junk)
		1:
			if not target.empty():
				target.remove(_rng.randi() % target.size())
		_:
			if not target.empty():
				target[_rng.randi() % target.size()] = junk


static func _containers(value, out: Array) -> void:
	if typeof(value) == TYPE_ARRAY or typeof(value) == TYPE_DICTIONARY:
		out.append(value)
		var items: Array = value.values() if typeof(value) == TYPE_DICTIONARY else value
		for item in items:
			_containers(item, out)


# {"k": {"k": ... leaf}} levels deep.
static func _nested(levels: int, leaf):
	var value = leaf
	for _i in levels:
		value = {"k": value}
	return value


# ["d", {"k": ["d", ...["=", 2]]}, []] nodes deep.
static func _nested_patch(nodes: int) -> Array:
	var patch := ["=", 2]
	for _i in nodes - 1:
		patch = ["d", {"k": patch}, []]
	return patch


# Nesting of patch nodes (0 for null).
static func _depth(node) -> int:
	if typeof(node) != TYPE_ARRAY or node.empty() or typeof(node[0]) != TYPE_STRING:
		return 0
	var below := 0
	match node[0]:
		"d":
			for key in node[1]:
				below = int(max(below, _depth(node[1][key])))
		"a":
			for pair in node[1]:
				below = int(max(below, _depth(pair[1])))
	return below + 1


static func _count(node) -> int:
	if typeof(node) != TYPE_ARRAY or node.empty() or typeof(node[0]) != TYPE_STRING:
		return 0
	var count := 1
	match node[0]:
		"d":
			for key in node[1]:
				count += _count(node[1][key])
		"a":
			for pair in node[1]:
				count += _count(pair[1])
	return count


# -0.0 (the literal -0.0 is folded to 0.0 when the script is compiled).
static func _negative_zero() -> float:
	var zero := 0.0
	return -zero


# A value as a client parses it(NaN and inf as 0, as FiniteJson prints them, without its
# warning).
static func _parsed(value):
	return JSON.parse(_text(value)).result


static func _text(value) -> String:
	return JSON.print(FiniteJson.finite(value, "", []))


static func _shown(cases: Array) -> String:
	if cases.empty():
		return ""
	return "%d failed: %s" % [cases.size(), cases.slice(0, SHOWN - 1)]
