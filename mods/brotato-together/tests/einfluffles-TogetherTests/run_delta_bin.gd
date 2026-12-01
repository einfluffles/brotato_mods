extends Reference
# For the run_delta suite (run_delta_tests.gd), on the fixture run: run parts as bin_keys on the
# wire (protocol 38) and list edits that keep a list's size.
#   - every part the client holds is the host's encoded part exactly (STRICT): ints stay ints
#     (part c), NaN stays NaN, also through a patch and the hot path, and the game keeps a NaN xp;
#   - a patch that leaves null where false belongs passes hash() but not the check of the bytes;
#   - the bounds on what a client takes: parts per run, bytes per part;
#   - an item consumed on reroll (replaced_by), a mutation (removed, the mutant appended) and an
#     insert in the middle: the gear part goes as a small patch of splices, exact.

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
const RunStore := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_store.gd")
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const PEER := 4848
const SMALL_GEAR_PATCH := 4096  # bytes of a g part patch that adds one item, before zstd

var t: Node
var link_script: GDScript


func _init(test_mod: Node, link: GDScript) -> void:
	t = test_mod
	link_script = link


func run() -> void:
	_test_exact()
	_test_blind_spot()
	_test_bounds()
	_test_consumed()
	_test_mutated()
	_test_inserted()
	_test_nan()  # last: it applies the client's run state to RunData


# Every part the client holds, as decoded, is what the host encoded (key_shape of its compact
# form), types and bits; the c part's ints are ints on the client and in its run state.
func _test_exact() -> void:
	var link = link_script.new([PEER])
	var data := RunStateCodec.serialize()
	link.update(data)
	var run: Dictionary = link.send(PEER)
	var state: Dictionary = link.take(PEER, run)
	var store = link.stores[PEER]
	var differ := []
	var split := RunPipeline.split(data)
	var host_ids = RunPipeline.host_gear_ids()
	for key in split:
		var sent = RunPipeline.shape(RunPipeline.compact(key, split[key], host_ids))
		var held: Dictionary = store._find(key, run.ids[key])
		if held.empty() or not RunDiff.same(store._read(key, held), sent, RunDiff.STRICT):
			differ.append(key)
	var common = store.raws(run.ids).c
	var ints := []
	for field in ["current_wave", "nb_of_waves", "retries", "bonus_gold", "current_difficulty"]:
		if typeof(data.get(field)) == TYPE_INT:
			if typeof(common.get(field)) != TYPE_INT or typeof(state.get(field)) != TYPE_INT:
				ints.append(field)
	t._check(
		differ.empty() and ints.empty() and RunOracle.mismatch(data, state).empty(),
		"bin_keys: every part as the host encoded it, c's ints as ints, exact %s %s" % [differ, ints]
	)


# A NaN xp arrives as NaN (JSON sent 0), whole and through the hot path, and the game keeps it.
func _test_nan() -> void:
	var player = RunData.players_data[0]
	var saved: float = player.current_xp
	player.current_xp = NAN
	var link = link_script.new([PEER])
	var store = link.stores[PEER]
	var data := RunStateCodec.serialize()
	link.update(data)
	var state: Dictionary = link.take(PEER, link.send(PEER))
	var whole: bool = not state.empty() and is_nan(state.players_data[0].current_xp)
	var hot: int = store.hot_set
	var steps := []
	for xp in [3.5, NAN]:
		player.current_xp = xp
		if is_nan(xp):
			RunData.add_gold(1, 0)  # else the part is the whole one's again, which the client has
		data = RunStateCodec.serialize()
		link.update(data)
		state = link.take(PEER, link.send(PEER))
		var got = state.players_data[0].current_xp if not state.empty() else null
		steps.append(typeof(got) == TYPE_REAL and (is_nan(got) if is_nan(xp) else got == xp))
	RunData.add_gold(-1, 0)
	t._check(
		whole and steps == [true, true] and store.hot_set == hot + 2,
		"bin_keys: a NaN xp arrives as NaN, whole and on the hot path (%s, %s, hot %d)"
		% [whole, steps, store.hot_set - hot]
	)
	RunStateCodec.apply(state)
	t._check(
		is_nan(RunData.players_data[0].current_xp),
		"bin_keys: the game keeps the NaN xp in its run (resume_from_state)"
	)
	RunData.players_data[0].current_xp = saved


# hash() does not tell null from false: a patch that sets uses_ban to null instead of false gives
# the host's hash, and the client refuses it on its bytes (R4's blind spot).
func _test_blind_spot() -> void:
	var link = link_script.new([PEER])
	var store = link.stores[PEER]
	link.update(RunStateCodec.serialize())
	link.take(PEER, link.send(PEER))
	RunData.add_gold(2, 0)
	var data := RunStateCodec.serialize()
	link.update(data)
	var run: Dictionary = link.send(PEER)
	var part: Dictionary = run.parts.get("p0", {})
	var patch = RunPipeline.decode(part.size, part.data)[0]
	var host_value = RunPipeline.value_of(link.cache.parts.p0)
	var forged = null
	if typeof(patch) == TYPE_ARRAY and typeof(host_value.get("uses_ban")) == TYPE_BOOL:
		patch[1]["uses_ban"] = ["=", null if not host_value.uses_ban else 1]
		forged = RunDiff.apply(host_value, ["d", {"uses_ban": patch[1].uses_ban}, []])
		var packed := RunPartCodec.pack(var2bytes(patch))
		part.size = packed.size
		part.data = packed.data
	var refused: int = store.refused
	link.take(PEER, run)
	t._check(
		forged != null and hash(forged) == hash(host_value) and store.refused == refused + 1,
		"check: null for false hashes as the host's part and is refused on its bytes"
	)
	link.answer()
	var state: Dictionary = link.take(PEER, link.send(PEER))
	t._check(RunOracle.mismatch(data, state).empty(), "check: asked for again, then exact")
	RunData.add_gold(-2, 0)


# A client takes at most RunPipeline.MAX_KEYS parts in a run (and holds at most that many keys
# over all runs) and RunPartCodec.MAX_SIZE bytes per part or patch; nothing past them is decoded.
# It decodes no more than RunStore.MAX_HELD bytes in all, and expands no part of more than
# RunPipeline.MAX_ENTRIES entries by id.
func _test_bounds() -> void:
	var store = RunStore.new()
	var small := RunPartCodec.pack(var2bytes({"has_run_state": true}))
	var many := {"ids": {}, "parts": {}}
	for i in RunPipeline.MAX_KEYS + 1:
		many.ids["k%d" % i] = [i, small.size]
		many.parts["k%d" % i] = small
	var big := RunPartCodec.pack(var2bytes({"x": 1}))
	big.size = RunPartCodec.MAX_SIZE + 1
	var oversized := {"ids": {"c": [1, big.size]}, "parts": {"c": big}}
	t._check(
		not store.ingest(many) and store.parsed == 0 and not store.ingest(oversized)
		and store.has_all({"c": [1, big.size]}) == false,
		"bounds: a run of %d parts and a part over %d bytes are not taken"
		% [RunPipeline.MAX_KEYS + 1, RunPartCodec.MAX_SIZE]
	)
	var taken := 0
	for i in RunPipeline.MAX_KEYS + 1:
		var run := {"ids": {"k%d" % i: [i, small.size]}, "parts": {"k%d" % i: small}}
		taken += 1 if store.ingest(run) else 0
	t._check(
		taken == RunPipeline.MAX_KEYS and store._parts.size() == RunPipeline.MAX_KEYS,
		"bounds: runs one key each, the store holds %d keys at most" % RunPipeline.MAX_KEYS
	)
	store = RunStore.new()
	var filler := PoolByteArray()
	filler.resize(RunPartCodec.MAX_SIZE - 64)
	var large := RunPartCodec.pack(var2bytes({"x": filler}))
	var count: int = RunStore.MAX_HELD / large.size + 1
	var heavy := {"ids": {}, "parts": {}}
	for i in count:
		heavy.ids["k%d" % i] = [i, large.size]
		heavy.parts["k%d" % i] = large
	store.ingest(heavy)
	var read: Dictionary = store.raws(heavy.ids)
	var decoded := 0
	for key in read:
		decoded += 1 if read[key] != null else 0
	t._check(
		decoded == count - 1 and store.unreadable == 1,
		"bounds: %d parts of %d KB, %d decoded (%d MB held at most)"
		% [count, large.size / 1024, decoded, RunStore.MAX_HELD / 1048576]
	)
	store = RunStore.new()
	var items := []
	for i in RunPipeline.MAX_ENTRIES + 1:
		items.append(["item_bt_%d" % i])
	var gear := RunPartCodec.pack(var2bytes({"weapons": [], "items": items}))
	var gear_run := {"ids": {"g0": [1, gear.size]}, "parts": {"g0": gear}}
	store.ingest(gear_run)
	t._check(
		store.raws(gear_run.ids).g0 == null and store.unreadable == 1,
		"bounds: a gear part of %d entries by id is not expanded" % (RunPipeline.MAX_ENTRIES + 1)
	)


# An item with replaced_by in the middle of the gear, consumed as a reroll consumes it
# (RunData.remove_item: removed, its replacement appended): the g part keeps its size and goes
# as splices, not element by element; exact.
func _test_consumed() -> void:
	var consumed = null
	for item in ItemService.items:
		if item.replaced_by != null and not item.is_cursed:
			consumed = item
			break
	if consumed == null:
		t._check(false, "lists: an item with replaced_by")
		return
	var at: int = RunData.players_data[0].items.size()
	RunData.add_item(consumed, 0)
	for i in 6:
		RunData.add_item(ItemService.items[i * 7 + 1], 0)
	_shifted(
		"an item consumed on reroll (%s)" % consumed.my_id,
		funcref(self, "_consume"),
		[RunData.players_data[0].items[at]]
	)


func _consume(item) -> void:
	RunData.remove_item(item, 0)


# A mutation: the item removed from the middle, a mutant copy appended
# (RunData.try_mutate_item_on_equip).
func _test_mutated() -> void:
	var items: Array = RunData.players_data[0].items
	_shifted("a mutation", funcref(self, "_mutate"), [items[items.size() / 2]])


func _mutate(item) -> void:
	var mutant = item.duplicate()
	mutant.effects = item.effects.duplicate()
	if not mutant.effects.empty():
		mutant.mutation_removed_effects = [mutant.effects.pop_back()]
	mutant.is_mutant = true
	RunData.remove_item(item, 0, false, false)
	RunData.add_item(mutant, 0)


# An item inserted in the middle (the game appends; the format must cover it).
func _test_inserted() -> void:
	_shifted("an insert in the middle", funcref(self, "_insert"), [ItemService.items[11]])


func _insert(item) -> void:
	var items: Array = RunData.players_data[0].items
	items.insert(items.size() / 2, item.duplicate())


# change.call_funcv(args) on the host's run, then: g0 goes as a patch of splices under
# SMALL_GEAR_PATCH bytes, the client is exact and its patched expansion equals a whole one.
func _shifted(what: String, change: FuncRef, args: Array) -> void:
	var link = link_script.new([PEER])
	var store = link.stores[PEER]
	link.update(RunStateCodec.serialize())
	link.take(PEER, link.send(PEER))
	change.call_funcv(args)
	var data := RunStateCodec.serialize()
	link.update(data)
	var run: Dictionary = link.send(PEER)
	var part: Dictionary = run.parts.get("g0", {})
	var patch = RunPipeline.decode(part.size, part.data)[0] if part.has("base") else null
	var state: Dictionary = link.take(PEER, run)
	var version: Dictionary = store._find("g0", run.ids.g0)
	var whole = store.gear_ids.expand_part("g0", version.get("raw")).value
	var node = patch[1].get("items") if typeof(patch) == TYPE_ARRAY else null
	t._check(
		(
			typeof(node) == TYPE_ARRAY
			and node[0] in [RunDiff.SPLICE, RunDiff.SPLICES]
			and part.size < SMALL_GEAR_PATCH
			and RunDiff.same(version.value, whole, RunDiff.STRICT)
			and RunOracle.mismatch(data, state).empty()
		),
		"lists, %s: g0 as %s of %d B (the part %d B), exact"
		% [what, node[0] if typeof(node) == TYPE_ARRAY else "whole", part.size, run.ids.g0[1]]
	)
