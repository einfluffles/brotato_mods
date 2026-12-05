extends Reference
# The "e" patch node (RunDiff.EDITS: elements patched and splices of one list, protocol 40).
# run() is part of suite run_diff (run_diff_tests.gd), delta() of suite run_delta
# (run_delta_tests.gd).
#   pairs: lists with one element changed inside plus one inserted, appended or removed, in both
#     modes: apply(old, diff(old, new)) is new, old unchanged, through var2bytes too; every patched
#     element's patch is inside it and under half its bytes; patched() of each "e" is exact
#   shapes: which node diff gives (a pair that fails the size rule stays a splice, an entry that
#     gains its set), and the rejected sub-diff's nodes not counted toward MAX_NODES
#   readers: one table of cases (a splice at a patched index, before and after it, around it),
#     each read by every reader: RunDiff.apply, RunPipeline.patched (untouched kids taken from the
#     base tree), RunPipeline.expand_patched (a gear list and a shop list one level down) and
#     RunApply._list_step through the gear step, for items and for weapons (kept slots)
#   malformed: "e" nodes that do not fit refused by every reader with a reason, no script error;
#     MAX_NODES and MAX_DEPTH
#   delta: a buy beside a grown Tumor: the gear patch is an "e" node under 2 KB, the client stays
#     partial, exact, and deserializes exactly the Tumor and the new item; a wrong "e" patch ends
#     in RUN_NEED and an exact state; a weapon changed while one is added after it and an effect
#     list (full-serialization key) changed and grown: an "e" node each, the client keeps the
#     player and the untouched objects, exact by RunOracle, RunApply.mismatch and RunWarm.sharing

const RunApply := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_apply.gd")
const RunDiff := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_diff.gd")
const RunGearIds := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_gear_ids.gd")
const RunPartCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_part_codec.gd"
)
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const RunWarm := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_warm.gd")
const RunTrails := preload("res://mods-unpacked/einfluffles-TogetherTests/run_trails.gd")
const PAIRS := 2000
const SEED := 20261204
const SHOWN := 3
const SMALL_PATCH := 2048  # decoded bytes of the gear patch of a buy beside a grown Tumor
const TUMOR_BYTES := 22 * 1024
const P := 1  # the player of the delta tests
const CURSE_DLC := "abyssal_terrors"
const CURSE_MODIFIER := 0.5
const PEER := 4646
const MANY := 50001  # changed ints in a list: two such sub-diffs pass MAX_NODES together
# The readers' table: a base of 4 elements; pairs: base indices patched; splices [start, deleted,
# inserted count]; the new list: an int k is base's k kept, "p<k>" base's k patched, "i<n>" the
# n-th inserted value; null: refused.
const CASES := [
	["insert at a patched index (before it)", [1], [[1, 0, 1]], [0, "i0", "p1", 2, 3]],
	["insert right after a patched index", [1], [[2, 0, 1]], [0, "p1", "i0", 2, 3]],
	["remove right before a patched index", [1], [[0, 1, 0]], ["p1", 2, 3]],
	["replace right after a patched index", [1], [[2, 1, 2]], [0, "p1", "i0", "i1", 3]],
	["append after a patched last element", [3], [[4, 0, 1]], [0, 1, 2, "p3", "i0"]],
	["insert at 0 before a patched first", [0], [[0, 0, 1]], ["i0", "p0", 1, 2, 3]],
	["a splice between two patched", [0, 3], [[1, 2, 1]], ["p0", "i0", "p3"]],
	["insert then remove at one start", [3], [[0, 0, 1], [0, 1, 0]], ["i0", 1, 2, "p3"]],
	["two splices around a patched", [2], [[1, 1, 0], [3, 0, 2]], [0, "p2", "i0", "i1", 3]],
	["a patched index inside a deleted range", [1], [[0, 2, 0]], null],
	["a patched index at a deleted range's start", [2], [[2, 1, 1]], null],
	["a patched index at a deleted range's end", [2], [[1, 1, 0]], [0, "p2", 3]],
]

var _t: Node
var _rng := RandomNumberGenerator.new()
var _list_key: int = Keys.explode_on_hit_hash  # a full-serialization key (effect list edits)


func _init(test_mod: Node) -> void:
	_t = test_mod


func run() -> void:
	_rng.seed = SEED
	_test_pairs(RunDiff.STRICT, "STRICT")
	_test_pairs(RunDiff.AS_JSON, "AS_JSON")
	_test_shapes()
	_test_rejected_nodes()
	_test_readers()
	_test_malformed()
	_test_limits()


# --- Pairs ---


func _test_pairs(mode: int, name: String) -> void:
	var bad := []
	var bad_rule := []
	var bad_tree := []
	var tags := {}
	for i in PAIRS:
		var old := _list()
		var new := _edited(old)
		var before := var2bytes(old)
		var patch = RunDiff.diff(old, new, mode)
		var tag = patch[0] if typeof(patch) == TYPE_ARRAY else null
		tags[tag] = tags.get(tag, 0) + 1
		var ok := _applies(old, patch, new, mode) and var2bytes(old) == before
		if mode == RunDiff.STRICT:
			ok = ok and _applies(old, bytes2var(var2bytes(patch)), new, mode)
		if not ok:
			bad.append(i)
		if tag != RunDiff.EDITS:
			continue
		for found in _patched_at(patch, old.size()):
			var sub: Array = found[1]
			var whole: int = var2bytes(new[found[0]]).size()
			if sub[0] == RunDiff.SET or var2bytes(sub).size() * 2 >= whole:
				bad_rule.append(i)
		if mode == RunDiff.STRICT:
			var tree = RunPipeline.patched(RunPipeline.tree(old), new, patch, 1)
			if RunPipeline.tree_bytes(tree) != var2bytes(new) or not _split(tree):
				bad_tree.append(i)
	_t._check(
		bad.empty() and tags.get(RunDiff.EDITS, 0) > PAIRS / 4,
		(
			"edits %s: one element changed inside plus inserts, appends, removals: patch(old) is"
			% name
			+ " new, old unchanged (%d pairs, seed %d, nodes %s) %s" % [PAIRS, SEED, tags, _shown(bad)]
		)
	)
	_t._check(
		bad_rule.empty(),
		"edits %s: each patched element's patch is inside it, under half its bytes %s"
		% [name, _shown(bad_rule)]
	)
	if mode == RunDiff.STRICT:
		_t._check(
			bad_tree.empty(),
			"edits: patched() of every \"e\" node is var2bytes of the result, split %s"
			% _shown(bad_tree)
		)


# A list of 0 to 24 items whose effects lists make them large (a Tumor's grow by mutations).
func _list() -> Array:
	var list := []
	for _i in _rng.randi_range(0, 24):
		list.append(_item())
	return list


func _item():
	if _rng.randi() % 8 == 0:
		return _rng.randi_range(0, 3)  # a value no patch goes into
	var effects := []
	for e in _rng.randi_range(0, 30):
		effects.append({"key": "stat_%d" % (e % 7), "value": _rng.randi_range(-5, 5)})
	return {"my_id": "item_%d" % _rng.randi_range(0, 9), "value": _rng.randi(), "effects": effects}


# old with one element changed inside (a value, or an effect added) and one to three of: an
# element inserted, appended, removed, another one changed, or the last one changed and moved
# behind an appended one (as the game re-appends a Tumor after a bought item).
func _edited(old: Array) -> Array:
	var new: Array = old.duplicate(true)
	_change_one(new)
	for _edit in _rng.randi_range(1, 3):
		var at := _rng.randi_range(0, new.size())
		match _rng.randi() % 5:
			0:
				new.insert(at, _item())
			1:
				new.append(_item())
			2:
				if at < new.size():
					new.remove(at)
			3:
				if not new.empty():
					var last = new.pop_back()
					var changed := [last]
					_change_one(changed)
					new.append(_item())
					new.append(changed[0])
			_:
				_change_one(new)
	return new


func _change_one(list: Array) -> void:
	if list.empty():
		return
	var item = list[_rng.randi() % list.size()]
	if typeof(item) != TYPE_DICTIONARY:
		return
	if _rng.randi() % 2 == 0:
		item.value = _rng.randi()
	else:
		item.effects.append({"key": "stat_mutated", "value": _rng.randi_range(1, 9)})


# [new index, patch] of each element an "e" node patches, from its steps over a base of size.
static func _patched_at(node: Array, size: int) -> Array:
	var found := []
	var steps = RunDiff.edit_steps(node, size)
	if typeof(steps) == TYPE_STRING:
		return found
	var at := 0
	for step in steps:
		match step[0]:
			RunDiff.KEEP:
				at += step[2] - step[1]
			RunDiff.PATCH:
				found.append([at, node[1][step[2]][1]])
				at += 1
			RunDiff.INSERT:
				at += node[2][step[1]][2].size()
	return found


# Whether a tree is split into kids (not one leaf of the whole value).
static func _split(tree) -> bool:
	return typeof(tree) == TYPE_DICTIONARY and tree.has("kids")


# Whether patch turns old into new: in STRICT the same bytes and hash, in AS_JSON the same text.
static func _applies(old, patch, new, mode: int) -> bool:
	var result := RunDiff.try_apply(old, patch, mode)
	if result[1] != "":
		return false
	if mode == RunDiff.STRICT:
		return var2bytes(result[0]) == var2bytes(new) and hash(result[0]) == hash(new)
	return JSON.print(result[0]) == JSON.print(new)


# --- Shapes ---


func _test_shapes() -> void:
	var big := _big_item("item_tumor", 400)
	var grown: Dictionary = big.duplicate(true)
	grown.effects.append({"key": "stat_mutated", "value": 1})
	var small := [["item_a"], ["item_b"], big, ["item_c"]]
	var bought := [["item_a"], ["item_b"], grown, ["item_c"], ["item_new"]]
	var last := [["item_a"], big]
	var last_bought := [["item_a"], grown, ["item_new"]]
	var moved_last := [["item_a"], ["item_new"], grown]
	var removed := [["item_b"], grown, ["item_c"]]
	var gained := [["item_a"], ["item_b", {"value": 3}], big, ["item_c"], ["item_new"]]
	var swapped := [["item_a"], ["item_other"], big, ["item_c"], ["item_new"]]
	var cases := [
		["a buy beside a grown item", small, bought, RunDiff.EDITS, 1],
		["the grown item last, a buy appended", last, last_bought, RunDiff.EDITS, 1],
		["a buy appended, then the grown item (the game)", last, moved_last, RunDiff.EDITS, 1],
		["a removal beside a grown item", small, removed, RunDiff.EDITS, 1],
		["an entry that gains its set (size rule): a splice", small, gained, RunDiff.SPLICES, 0],
		["another id in its place (size rule): a splice", small, swapped, RunDiff.SPLICES, 0],
		["a number in its place: a splice", [1, 2, 3], [1, 5, 3, 4], RunDiff.SPLICES, 0],
	]
	for case in cases:
		for mode in [RunDiff.STRICT, RunDiff.AS_JSON]:
			var patch = RunDiff.diff(case[1], case[2], mode)
			var patched: int = patch[1].size() if patch != null and patch[0] == RunDiff.EDITS else 0
			_t._check(
				(
					typeof(patch) == TYPE_ARRAY
					and patch[0] == case[3]
					and patched == case[4]
					and _applies(case[1], patch, case[2], mode)
				),
				(
					"edits, mode %d: %s: %s, %d patched (%d B)"
					% [
						mode,
						case[0],
						patch[0] if patch != null else null,
						patched,
						var2bytes(patch).size()
					]
				)
			)


static func _big_item(my_id: String, effects: int) -> Dictionary:
	var list := []
	for e in effects:
		list.append({"key": "stat_%d" % (e % 7), "value": e})
	return {"my_id": my_id, "value": 1, "effects": list}


# A sub-diff a pair does not take (MANY "=" nodes, over half the element's bytes) does not count
# toward MAX_NODES: with it counted the part's patch would replace the part whole.
func _test_rejected_nodes() -> void:
	var ints := []
	var others := []
	for i in MANY:
		ints.append(i)
		others.append(-i - 1)
	var old := {"gear": [ints, "x"], "list": ints}
	var new := {"gear": [others, "x", "y"], "list": others}
	var started := OS.get_ticks_msec()
	var patch = RunDiff.diff(old, new, RunDiff.STRICT)
	var tags := []
	if typeof(patch) == TYPE_ARRAY and patch[0] == RunDiff.DICT:
		tags = [patch[1].gear[0], patch[1].list[0]]
	_t._check(
		(
			tags == [RunDiff.SPLICES, RunDiff.ELEMENTS]
			and _applies(old, patch, new, RunDiff.STRICT)
		),
		(
			"edits: a rejected pair's %d nodes do not count toward MAX_NODES (%s, %d ms)"
			% [MANY, tags, OS.get_ticks_msec() - started]
		)
	)


# --- Readers ---


func _test_readers() -> void:
	var client := RunGearIds.new()
	var ids := []
	for i in 10:
		ids.append(ItemService.items[i * 7].my_id)
	client.accept(client.checks(ids))
	for case in CASES:
		_read_apply(case)
		_read_tree(case)
		_read_gear(case, client, ids)
		_read_shop(case, client, ids)
		_read_slots(case)
	client.clear()


# The "e" node of a case: pairs patched by pair_node, splices inserting values(n) (n counts on).
static func _node(case: Array, pair_node: Array, values: FuncRef) -> Array:
	var pairs := []
	for i in case[1]:
		pairs.append([i, pair_node.duplicate(true)])
	var splices := []
	var n := 0
	for splice in case[2]:
		var inserted := []
		for _i in splice[2]:
			inserted.append(values.call_func(n))
			n += 1
		splices.append([splice[0], splice[1], inserted])
	return [RunDiff.EDITS, pairs, splices]


# The list a case expects: kept(k), patched(k) and inserted(n) give its elements.
static func _expected(case: Array, kept: FuncRef, patched: FuncRef, inserted: FuncRef) -> Array:
	var list := []
	for token in case[3]:
		if typeof(token) == TYPE_INT:
			list.append(kept.call_func(token))
		elif token.begins_with("p"):
			list.append(patched.call_func(int(token.substr(1))))
		else:
			list.append(inserted.call_func(int(token.substr(1))))
	return list


func _read_apply(case: Array) -> void:
	var base := []
	for k in 4:
		base.append({"v": k})
	var node := _node(case, ["d", {"w": ["=", 1]}, []], funcref(self, "_dict_inserted"))
	var result := RunDiff.try_apply(base, node, RunDiff.STRICT)
	var ok: bool = result[1] != ""
	if case[3] != null:
		var expected := _expected(
			case, funcref(self, "_dict_value"), funcref(self, "_dict_patched"),
			funcref(self, "_dict_inserted")
		)
		ok = result[1] == "" and var2bytes(result[0]) == var2bytes(expected)
	_t._check(ok, "edits, apply: %s (%s)" % [case[0], result[1]])


func _dict_value(k: int) -> Dictionary:
	return {"v": k}


func _dict_patched(k: int) -> Dictionary:
	return {"v": k, "w": 1}


func _dict_inserted(n: int) -> Dictionary:
	return {"v": n + 100}


# RunPipeline.patched from a base tree whose kids are marker bytes: kept elements are the markers,
# patched and inserted ones encoded; a refused node: the value encoded afresh, no marker.
func _read_tree(case: Array) -> void:
	var base := []
	var markers := []
	for k in 4:
		base.append({"v": k})
		markers.append(var2bytes("marker %d" % k))
	var base_tree := {"head": RunPipeline._head(TYPE_ARRAY, 4), "kids": markers}
	var node := _node(case, ["d", {"w": ["=", 1]}, []], funcref(self, "_dict_inserted"))
	var value = RunDiff.apply(base, node, RunDiff.STRICT)
	if case[3] == null:
		var tree = RunPipeline.patched(base_tree, base, node, 1)
		_t._check(
			RunPipeline.tree_bytes(tree) == var2bytes(base),
			"edits, patched: %s: encoded afresh" % case[0]
		)
		return
	var tree = RunPipeline.patched(base_tree, value, node, 1)
	var wanted := []
	for i in case[3].size():
		var token = case[3][i]
		wanted.append(markers[token] if typeof(token) == TYPE_INT else var2bytes(value[i]))
	var whole = RunPipeline.patched(RunPipeline.tree(base), value, node, 1)
	var kids := {"g": [var2bytes("g"), RunPipeline.tree(base)]}
	var part_tree = RunPipeline.patched(
		{"head": RunPipeline._head(TYPE_DICTIONARY, 1), "kids": kids},
		{"g": value},
		["d", {"g": node}, []]
	)
	_t._check(
		(
			_split(tree)
			and tree.kids == wanted
			and RunPipeline.tree_bytes(whole) == var2bytes(value)
			and RunPipeline.tree_bytes(part_tree) == var2bytes({"g": value})
		),
		"edits, patched: %s: untouched kids from the base tree, the bytes exact" % case[0]
	)


# RunPipeline.expand_patched of a gear part (g0's items): kept entries shared with the base's
# expansion, the rest expanded; equal to a whole expansion. A refused node: no value.
func _read_gear(case: Array, client, ids: Array) -> void:
	var raw := {"weapons": [], "items": []}
	for k in 4:
		raw.items.append([ids[k]])
	var base_value = client.expand_part("g0", raw).value
	var node := _node(case, ["=", [ids[6]]], funcref(self, "_entry"))
	var patch := ["d", {"items": node}, []]
	var new_raw = RunDiff.apply(raw, patch, RunDiff.STRICT)
	if case[3] == null:
		var made := RunPipeline.expand_patched("g0", base_value, raw, patch, client)
		_t._check(made.value == null and new_raw == null, "edits, expand: %s: no value" % case[0])
		return
	var made := RunPipeline.expand_patched("g0", base_value, new_raw, patch, client)
	var whole = client.expand_part("g0", new_raw).value
	var shared: bool = made.value != null
	for i in case[3].size():
		var token = case[3][i]
		if shared and typeof(token) == TYPE_INT:
			shared = made.value["items"][i] == base_value["items"][token]  # the same dictionary
	_t._check(
		shared and var2bytes(made.value) == var2bytes(whole),
		"edits, expand: %s: kept entries shared, equal to a whole expansion" % case[0]
	)


func _entry(n: int) -> Array:
	return [ItemService.items[(n + 6) * 7].my_id]


# The same for the shop's part, the "e" node in a player's list (one level down).
func _read_shop(case: Array, client, ids: Array) -> void:
	var player := []
	for k in 4:
		player.append([[ids[k]], k])
	var raw := {"shop_items": [[], player], "locked_shop_items": [[], []]}
	var base_value = client.expand_part("s", raw).value
	var node := _node(case, ["=", [[ids[6]], 50]], funcref(self, "_shop_entry"))
	var patch := ["d", {"shop_items": ["a", [[1, node]]]}, []]
	var new_raw = RunDiff.apply(raw, patch, RunDiff.STRICT)
	if case[3] == null:
		var made := RunPipeline.expand_patched("s", base_value, raw, patch, client)
		_t._check(made.value == null and new_raw == null, "edits, shop: %s: no value" % case[0])
		return
	var made := RunPipeline.expand_patched("s", base_value, new_raw, patch, client)
	var whole = client.expand_part("s", new_raw).value
	var shared: bool = made.value != null
	for i in case[3].size():
		var token = case[3][i]
		if shared and typeof(token) == TYPE_INT:
			var item = made.value.shop_items[1][i][0]
			shared = item == base_value.shop_items[1][token][0]
	_t._check(
		shared and var2bytes(made.value) == var2bytes(whole),
		"edits, shop: %s: kept entries shared, equal to a whole expansion" % case[0]
	)


func _shop_entry(n: int) -> Array:
	return [_entry(n), n + 100]


# RunApply's list step through the gear step, for items and for weapons: kept slots where the node
# keeps elements, nulls for the rest. An items node it refuses is the step's why; a weapons node,
# null weapon slots (the player is deserialized then).
func _read_slots(case: Array) -> void:
	var slots := ["s0", "s1", "s2", "s3"]
	var node := _node(case, ["=", ["x"]], funcref(self, "_entry"))
	for field in RunApply.GEAR_LISTS:
		var gear := {"items": [], "weapons": []}
		gear[field] = slots
		var step: Dictionary = RunApply._gear_step(["d", {field: node}, []], gear)
		var made = step.slots.get(field) if step.why == "" else null
		if case[3] == null:
			_t._check(
				made == null and (step.why != "" or field == "weapons"),
				"edits, list step (%s): %s: refused (%s)" % [field, case[0], step.why]
			)
			continue
		var wanted := []
		for token in case[3]:
			wanted.append(slots[token] if typeof(token) == TYPE_INT else null)
		_t._check(
			step.why == "" and made == wanted,
			"edits, list step (%s): %s: %s (%s)" % [field, case[0], made, step.why]
		)


# --- Malformed ---


# "e" nodes that do not fit a base of 3: every reader refuses them, apply with a reason.
func _test_malformed() -> void:
	var p := ["=", {"v": 9}]
	var x := {"v": 7}
	var nodes := [
		["descending indices", ["e", [[2, p], [1, p]], [[3, 0, [x]]]]],
		["an index twice", ["e", [[1, p], [1, p]], [[3, 0, [x]]]]],
		["a float index (STRICT)", ["e", [[1.0, p]], [[3, 0, [x]]]]],
		["a float splice start (STRICT)", ["e", [[0, p]], [[1.0, 0, [x]]]]],
		["a negative index", ["e", [[-1, p]], [[3, 0, [x]]]]],
		["an index past the end", ["e", [[3, p]], [[0, 0, [x]]]]],
		["no patched elements", ["e", [], [[3, 0, [x]]]]],
		["no splices", ["e", [[1, p]], []]],
		["a splice past the end", ["e", [[0, p]], [[2, 2, []]]]],
		["overlapping splices", ["e", [[0, p]], [[1, 1, []], [1, 1, []]]]],
		["descending splices", ["e", [[0, p]], [[2, 0, [x]], [1, 0, [x]]]]],
		["two parts only", ["e", [[0, p]]]],
		["four parts", ["e", [[0, p]], [[1, 0, [x]]], []]],
		["a pair without its node", ["e", [[0]], [[1, 0, [x]]]]],
		["a splice without values", ["e", [[0, p]], [[1, 0]]]],
		["pairs not a list", ["e", {}, [[1, 0, [x]]]]],
		["splices not a list", ["e", [[0, p]], "x"]],
		["a pair that is no node", ["e", [[0, "q"]], [[1, 0, [x]]]]],
	]
	var base := [{"v": 0}, {"v": 1}, {"v": 2}]
	var before := var2bytes(base)
	var raw := {"weapons": [], "items": [["a"], ["b"], ["c"]]}
	for case in nodes:
		var node: Array = case[1]
		var applied := RunDiff.try_apply(base, node, RunDiff.STRICT)
		var tree = RunPipeline.patched(RunPipeline.tree(base), base, node, 1)
		var abc := ["a", "b", "c"]
		var slots: Dictionary = RunApply._gear_step(
			["d", {"items": node}, []], {"items": abc, "weapons": []}
		)
		var weapons: Dictionary = RunApply._gear_step(
			["d", {"weapons": node}, []], {"items": [], "weapons": abc}
		)
		var listed := RunPipeline._list(
			"g0", "items", raw.items, raw.items, node, -1, RunGearIds.new(), {"need": [], "error": ""}
		)
		var readers_refuse: bool = (
			slots.why != ""
			and weapons.slots.weapons == null
			and not listed[0]
			and RunPipeline.tree_bytes(tree) == var2bytes(base)
		)
		if case[0] == "a pair that is no node":
			readers_refuse = true  # the readers take a patched element's new value whole
		_t._check(
			(
				applied[0] == null
				and applied[1] != ""
				and readers_refuse
				and var2bytes(base) == before
			),
			"edits, malformed: %s: refused (%s)" % [case[0], applied[1]]
		)
	var json := RunDiff.try_apply(base, ["e", [[1.0, p]], [[3.0, 0, [x]]]], RunDiff.AS_JSON)
	_t._check(
		json[1] == "" and var2bytes(json[0]) == var2bytes([{"v": 0}, {"v": 9}, {"v": 2}, x]),
		"edits, AS_JSON: float indices with an int's value fit (%s)" % json[1]
	)
	_t._check(
		RunDiff.try_apply({"a": 1}, ["e", [[0, p]], [[0, 0, []]]], RunDiff.STRICT)[1] != "",
		"edits: refused for a dictionary"
	)


# MAX_NODES counts each splice of an "e" node, MAX_DEPTH the patched elements' nodes; diff's own
# "e" nodes stay within both.
func _test_limits() -> void:
	var splices := []
	for i in RunDiff.MAX_NODES:
		splices.append([1, 0, [i]])
	var many := RunDiff.try_apply([1, 2], ["e", [[0, ["=", 0]]], splices], RunDiff.STRICT)
	_t._check(
		many[0] == null and "nodes" in many[1],
		"edits: %d splices pass MAX_NODES (%s)" % [splices.size(), many[1]]
	)
	var deep := ["=", 1]
	var deep_base = 1
	for _i in RunDiff.MAX_DEPTH:
		deep = ["a", [[0, deep]]]
		deep_base = [deep_base]
	var nested := RunDiff.try_apply([deep_base, 2], ["e", [[0, deep]], [[2, 0, [3]]]], RunDiff.STRICT)
	_t._check(
		nested[0] == null and "deeper" in nested[1],
		"edits: a patched element nested past MAX_DEPTH (%s)" % nested[1]
	)
	var old_leaf := {"effects": _big_item("x", 50).effects, "leaf": 1}
	var new_leaf := {"effects": old_leaf.effects, "leaf": 2}
	for _i in RunDiff.MAX_DEPTH + 4:
		old_leaf = {"k": old_leaf, "pad": _big_item("y", 30).effects}
		new_leaf = {"k": new_leaf, "pad": old_leaf.pad}
	var old := [["a"], old_leaf]
	var new := [["a"], new_leaf, ["b"]]
	var patch = RunDiff.diff(old, new, RunDiff.STRICT)
	_t._check(
		_applies(old, patch, new, RunDiff.STRICT) and _depth(patch) <= RunDiff.MAX_DEPTH,
		"edits: a change deeper than MAX_DEPTH in a paired element applies (%s, depth %d)"
		% [patch[0], _depth(patch)]
	)


# Nesting of patch nodes, "e" included (0 for null).
static func _depth(node) -> int:
	if typeof(node) != TYPE_ARRAY or node.empty() or typeof(node[0]) != TYPE_STRING:
		return 0
	var below := 0
	match node[0]:
		RunDiff.DICT:
			for key in node[1]:
				below = int(max(below, _depth(node[1][key])))
		RunDiff.ELEMENTS, RunDiff.EDITS:
			for pair in node[1]:
				below = int(max(below, _depth(pair[1])))
	return below + 1


static func _shown(cases: Array) -> String:
	if cases.empty():
		return ""
	return "%d failed: %s" % [cases.size(), cases.slice(0, SHOWN - 1)]


# --- Delta (suite run_delta) ---


# link_script: run_delta_tests.gd's Link (a host and a RunStore per peer).
func delta(link_script: GDScript) -> void:
	var tumor = RunTrails._grow_tumor(1, TUMOR_BYTES)
	if tumor == null:
		_t._check(false, "edits: a Tumor of %d B (the DLC is there)" % TUMOR_BYTES)
		return
	var before := RunStateCodec.serialize()
	RunData.add_item(ItemService.items[3], 1)
	RunData._add_mutation_to_tumor(null, 1, ItemService.get_dlc_data_by_id("primal_dread"))
	var after := RunStateCodec.serialize()
	_test_tumor_buy(link_script, before, after, tumor)
	_test_wrong_edits(link_script, before, after)
	RunData.remove_item(tumor, 1)
	RunData.players_data[1].recently_mutated.erase(tumor)
	RunData.remove_item(RunData.players_data[1].items.back(), 1)  # the item bought
	_test_weapon_edits(link_script)
	_test_effect_list_edits(link_script)


func _test_tumor_buy(link_script: GDScript, before: Dictionary, after: Dictionary, tumor) -> void:
	var link = link_script.new([PEER])
	var store = link.stores[PEER]
	link.update(before)
	link.take(PEER, link.send(PEER))
	var made: int = store.items_made
	var partial: int = store.partial
	link.update(after)
	var run: Dictionary = link.send(PEER)
	var part: Dictionary = run.parts.get("g1", {})
	var node = _decoded(part)
	var items = node[1].get("items") if typeof(node) == TYPE_ARRAY and node[0] == "d" else null
	var tag = items[0] if typeof(items) == TYPE_ARRAY else null
	var state: Dictionary = link.take(PEER, run)
	_t._check(
		(
			part.has("base")
			and tag == RunDiff.EDITS
			and part.get("size", SMALL_PATCH) < SMALL_PATCH
			and store.partial == partial + 1
			and store.fallbacks == 0
			and store.mismatches == 0
			and store.items_made - made == 2
			and link.asked.empty()
			and not state.empty()
			and RunOracle.mismatch(after, state).empty()
		),
		(
			"edits: a buy beside a Tumor of %d B: gear patch %s of %d B decoded, partial, exact,"
			% [var2bytes(tumor.serialize()).size(), tag, part.get("size", -1)]
			+ " %d items deserialized (2: the Tumor and the new one) %s"
			% [store.items_made - made, store.last_fallback]
		)
	)


# A wrong "e" patch (an inserted value that is not the host's): its check fails, the part is
# asked for again (RUN_NEED), sent whole, and the state is exact.
func _test_wrong_edits(link_script: GDScript, before: Dictionary, after: Dictionary) -> void:
	var link = link_script.new([PEER])
	var store = link.stores[PEER]
	link.update(before)
	link.take(PEER, link.send(PEER))
	link.update(after)
	var run: Dictionary = link.send(PEER)
	var part: Dictionary = run.parts.get("g1", {})
	var node = _decoded(part)
	var edits = node[1].get("items") if typeof(node) == TYPE_ARRAY and node[0] == "d" else null
	var spoiled: bool = typeof(edits) == TYPE_ARRAY and edits[0] == RunDiff.EDITS
	if spoiled:
		edits[2][0][2] = [["item_bt_not_the_hosts"]]
		var packed := RunPartCodec.pack(var2bytes(node))
		part.size = packed.size
		part.data = packed.data
	link.take(PEER, run)
	var asked: Array = link.asked.duplicate(true)
	link.answer()
	var again: Dictionary = link.send(PEER)
	var sent: Dictionary = again.get("parts", {})
	var whole: bool = sent.has("g1") and not sent.g1.has("base")
	var state: Dictionary = link.take(PEER, again)
	_t._check(
		(
			spoiled
			and asked == [[PEER, ["g1"], []]]
			and store.refused == 1
			and whole
			and not state.empty()
			and RunOracle.mismatch(after, state).empty()
		),
		"edits: a wrong \"e\" patch: part needed (%s), sent whole, exact" % [asked]
	)


# A cursed weapon (its compact entry carries its effects and stats) whose damage of the last wave
# changes while a pistol is added after it: the weapons patch is an "e" node, the client keeps
# the player and its other weapons, exact as a whole deserialize makes it.
func _test_weapon_edits(link_script: GDScript) -> void:
	var curse = ItemService.get_dlc_data_by_id(CURSE_DLC)
	var cursed = null
	for weapon in ItemService.weapons if curse != null else []:
		if cursed == null and not weapon.effects.empty() and weapon.upgrades_into != null:
			var made = curse.curse_item(weapon, P, true, CURSE_MODIFIER)
			cursed = made if made.is_cursed else null
	if cursed == null:
		_t._check(false, "edits: a cursed weapon with effects (%s is there)" % CURSE_DLC)
		return
	var weapon = RunData.add_weapon(cursed, P)
	weapon.dmg_dealt_last_wave = 100
	var why := _kept_after(link_script, "g%d" % P, ["weapons"])
	RunData.remove_weapon(weapon, P)
	RunData.remove_weapon(RunData.players_data[P].weapons.back(), P)  # the pistol
	_t._check(why == "", "edits: a weapon changed and one added, \"e\" weapons patch: %s" % why)


# An effect list under a full-serialization key whose last element changes while another is
# appended: the effects patch of that key is an "e" node and the client keeps the player and the
# list's other objects (RunApply._list_slots), exact as a whole deserialize makes it. Its
# elements' values are not the source's, so none hashes as a weapon's effect.
func _test_effect_list_edits(link_script: GDScript) -> void:
	var source = null
	for weapon in ItemService.weapons:
		if source == null and not weapon.effects.empty():
			source = weapon.effects[0]
	var list: Array = RunData.players_data[P].effects[_list_key]
	var size := list.size()
	for i in 2:
		list.append(source.duplicate())
		list.back().value += 7 + i
	var why := _kept_after(link_script, "p%d" % P, ["effects", _list_key])
	list.resize(size)
	_t._check(why == "", "edits: an effect list changed and grown, \"e\" list patch: %s" % why)


# Takes the run state, makes _change(path), takes the next one; "" when the node at path of part
# key is an "e" node, the store partial without a player deserialized, the player and the list's
# untouched objects kept, and the state exact by RunOracle, RunApply.mismatch and RunWarm.sharing
# against a whole deserialize; else why not.
func _kept_after(link_script: GDScript, key: String, path: Array) -> String:
	var link = link_script.new([PEER])
	var store = link.stores[PEER]
	link.update(RunStateCodec.serialize())
	var last: Dictionary = link.take(PEER, link.send(PEER))
	if last.empty():
		return "no first state"
	var kept = last.players_data[P]
	var old: Array = _kept_list(kept, path)
	_change(path)
	var after := RunStateCodec.serialize()
	link.update(after)
	var counts := [store.partial, store.fallbacks, store.mismatches, store.players_rebuilt]
	var run: Dictionary = link.send(PEER)
	var node = _decoded(run.parts.get(key, {}))
	for field in path:
		var inner = node[1] if typeof(node) == TYPE_ARRAY and node.size() == 3 else {}
		var at = inner.get(field, inner.get(str(field))) if typeof(inner) == TYPE_DICTIONARY else null
		node = at
	var tag = node[0] if typeof(node) == TYPE_ARRAY and not node.empty() else null
	var state: Dictionary = link.take(PEER, run)
	if tag != RunDiff.EDITS or state.empty():
		return "patch %s, state %s" % [tag, not state.empty()]
	if store.partial != counts[0] + 1 or store.fallbacks != counts[1]:
		return "not partial (%s)" % store.last_fallback
	if store.mismatches != counts[2] or store.players_rebuilt != counts[3]:
		return "player deserialized (%s)" % store.last_rebuilt
	var now: Array = _kept_list(state.players_data[P], path)
	var objects_kept: bool = state.players_data[P] == kept and now.size() == old.size() + 1
	for i in old.size() - 1:
		objects_kept = objects_kept and now[i] == old[i]
	if not objects_kept or now[old.size() - 1] == old.back():
		return "objects not kept where the list did not change"
	var whole := RunApply.whole_state(store.raws(store._ids))
	var paths := RunApply.mismatch(state, whole)
	if not paths.empty():
		return "not type exact %s" % [paths]
	if var2bytes(RunWarm.sharing(state)) != var2bytes(RunWarm.sharing(whole)):
		return "shares other objects than a whole deserialize"
	paths = RunOracle.mismatch(after, state)
	return "" if paths.empty() else "not exact %s" % [paths]


# The objects of the list at path ("weapons", or "effects" and a key) of a player.
static func _kept_list(player, path: Array) -> Array:
	if path[0] == "weapons":
		return player.weapons.duplicate()
	return player.effects[int(path[1])].duplicate()


# On the host's player P: the last element of the list at path changes, another one follows it.
func _change(path: Array) -> void:
	var player = RunData.players_data[P]
	if path[0] == "weapons":
		player.weapons.back().dmg_dealt_last_wave += 40
		RunData.add_weapon(_pistol(), P)
		return
	var list: Array = player.effects[int(path[1])]
	list.back().value += 1
	list.append(list.back().duplicate())
	list.back().value += 1


static func _pistol():
	for weapon in ItemService.weapons:
		if weapon.my_id == "weapon_pistol_1":
			return weapon
	return ItemService.weapons[0]


static func _decoded(part: Dictionary):
	if not part.has("size"):
		return null
	return RunPipeline.decode(part.size, part.data)[0]
