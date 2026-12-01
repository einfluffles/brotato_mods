extends Reference
# For the run_delta suite (run_delta_tests.gd), on the fixture run: run parts as bin_keys on the
# wire (protocol 38) and list edits that keep a list's size.
#   - every part the client holds is the host's encoded part exactly (STRICT): ints stay ints
#     (part c), NaN stays NaN, also through a patch and the hot path, and the game keeps a NaN xp;
#   - a patch that leaves null where false belongs passes hash() but not the check of the bytes;
#   - the bounds on what a client takes: parts per run, bytes per part, players, entries by id
#     expanded in all, with what they cost at most; a part over the size asks one resync;
#   - an item consumed on reroll (replaced_by), a mutation (removed, the mutant appended) and an
#     insert in the middle: the gear part goes as a small patch of splices, exact;
#   - ids: gold 1000 and 9447 (one hash() of the bytes) are two ids; NaNs of other bits patch
#     exactly; a part with an Object (never patchable) goes whole after one refusal.

const RunDiff := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_diff.gd")
const RunGearIds := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_gear_ids.gd")
const RunPartCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_part_codec.gd"
)
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const CodecTests := preload(
	"res://mods-unpacked/einfluffles-TogetherTests/run_part_codec_tests.gd"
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


# A client's session as RunStore.take uses it: resyncs counted.
class Resyncs:
	extends Reference
	var count := 0

	func ask_resync() -> void:
		count += 1

	func is_client() -> bool:
		return false


func _init(test_mod: Node, link: GDScript) -> void:
	t = test_mod
	link_script = link


func run() -> void:
	_test_exact()
	_test_blind_spot()
	_test_bounds()
	_test_players()
	_test_expanded()
	_test_too_big()
	_test_collision()
	_test_nan_bits()
	_test_object()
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
	_measure_held()


# What decoding costs at most within RunStore.MAX_HELD: parts of MAX_SIZE nested empty arrays (the
# most memory per byte), as many as it lets the store decode (info).
func _measure_held() -> void:
	var store = RunStore.new()
	var packed := RunPartCodec.pack(CodecTests._empty_arrays((RunPartCodec.MAX_SIZE - 8) / 8))
	var count: int = RunStore.MAX_HELD / packed.size + 1
	var run := {"ids": {}, "parts": {}}
	for i in count:
		run.ids["k%d" % i] = [i, packed.size]
		run.parts["k%d" % i] = packed
	store.ingest(run)
	var memory := OS.get_static_memory_usage()
	var started := OS.get_ticks_usec()
	var read: Dictionary = store.raws(run.ids)
	var usec := OS.get_ticks_usec() - started
	var grown := OS.get_static_memory_usage() - memory
	var decoded := 0
	for key in read:
		decoded += 1 if read[key] != null else 0
	print(
		(
			"  info: bounds: %d parts of %d KB empty arrays (%d B zstd each): %d decoded in %d ms,"
			% [count, packed.size / 1024, packed.data.size(), decoded, usec / 1000]
			+ " %.0f MB of memory" % (grown / 1048576.0)
		)
	)
	t._check(decoded == count - 1, "bounds: decoded within MAX_HELD (%d of %d)" % [decoded, count])


# MAX_KEYS is the parts of the game's 4 players; a c part naming more players makes no run state,
# and no player part of it is read.
func _test_players() -> void:
	t._check(
		RunPipeline.MAX_KEYS == 1 + RunParts.OWN_PARTS.size() + 2 * RunPipeline.MAX_PLAYERS,
		"bounds: MAX_KEYS (%d) is c, s, t and 2 parts per player" % RunPipeline.MAX_KEYS
	)
	var store = RunStore.new()
	var run := {"ids": {}, "parts": {}}
	var values := {"c": {"players_data": RunPipeline.MAX_PLAYERS + 1}, "s": {}, "t": {}}
	values["p0"] = {"gold": 1}
	for key in values:
		var packed := RunPartCodec.pack(var2bytes(values[key]))
		run.ids[key] = [run.ids.size(), packed.size]
		run.parts[key] = packed
	store.ingest(run)
	var state: Dictionary = store.state_for(run.ids)
	t._check(
		state.empty() and store._find("p0", run.ids.p0).raw == null,
		"bounds: a run of %d players makes no run state" % (RunPipeline.MAX_PLAYERS + 1)
	)


# What the entries by id of all versions a store holds expand to: at most RunStore.MAX_EXPANDED
# (bases' bytes plus EXPANDED_ENTRY per entry). Gear parts of one id, the one with the largest base
# and the one with the smallest, as many entries as fit (MAX_ENTRIES at most) and parts until one
# does not fit (MAX_KEYS at most): those past the bound are not expanded (info: what the others
# cost). A late run's weight: run_delta_late.gd.
func _test_expanded() -> void:
	var gear_ids = RunGearIds.new()
	var sizes := {}
	for list in [ItemService.items, ItemService.weapons, ItemService.characters]:
		for resource in list:
			var check: Array = gear_ids.base_check(resource.my_id)
			if not check.empty():
				sizes[resource.my_id] = check[1]
	var ids: Array = sizes.keys()
	var biggest: String = ids[0]
	var smallest: String = ids[0]
	for my_id in ids:
		biggest = my_id if sizes[my_id] > sizes[biggest] else biggest
		smallest = my_id if sizes[my_id] < sizes[smallest] else smallest
	for my_id in [biggest, smallest]:
		_expand_bounded(my_id, sizes[my_id], gear_ids.base_check(my_id))


func _expand_bounded(my_id: String, base: int, check: Array) -> void:
	var weight: int = base + RunStore.EXPANDED_ENTRY
	var count := int(min(RunPipeline.MAX_ENTRIES, RunStore.MAX_EXPANDED / weight / 2))
	var fit: int = RunStore.MAX_EXPANDED / (count * weight)
	var parts := int(min(fit + 1, RunPipeline.MAX_KEYS))
	var items := []
	for _i in count:
		items.append([my_id])
	var packed := RunPartCodec.pack(var2bytes({"weapons": [], "items": items}))
	var run := {"ids": {}, "parts": {}, "bases": {my_id: check}}
	for p in parts:
		run.ids["g%d" % p] = [p, packed.size]
		run.parts["g%d" % p] = packed
	var store = RunStore.new()
	store.ingest(run)
	var memory := OS.get_static_memory_usage()
	var started := OS.get_ticks_usec()
	var read: Dictionary = store.raws(run.ids)
	var usec := OS.get_ticks_usec() - started
	var grown := OS.get_static_memory_usage() - memory
	var expanded := 0
	for key in read:
		expanded += 1 if read[key] != null else 0
	print(
		(
			"  info: bounds: %d gear parts of %d x %s (base %d B; %d KB, %d B zstd each):"
			% [parts, count, my_id, base, packed.size / 1024, packed.data.size()]
			+ " %d expanded in %d ms, %.0f MB of memory (%d B per entry)"
			% [expanded, usec / 1000, grown / 1048576.0, grown / max(1, expanded * count)]
		)
	)
	var expected := int(min(fit, parts))
	t._check(
		expanded == expected and store.unreadable == parts - expected,
		"bounds: entries by id expand to %d MB at most in all (%s: %d of %d parts)"
		% [RunStore.MAX_EXPANDED / 1048576, my_id, expanded, parts]
	)


# A part over RunPartCodec.MAX_SIZE: a resync once per key and id, then only a warning (the host
# sends the same bytes again, or nothing as it thinks the client has them).
func _test_too_big() -> void:
	var store = RunStore.new()
	var resyncs := Resyncs.new()
	store.session = resyncs
	var big := RunPartCodec.pack(var2bytes({"x": 1}))
	big.size = RunPartCodec.MAX_SIZE + 1
	var small := RunPartCodec.pack(var2bytes({"y": 1}))
	var counts := []
	var steps := [
		[[7, big.size], true, false],  # [id of c, c delivered, t named]
		[[7, big.size], false, false],
		[[7, big.size], true, false],
		[[9, big.size], true, false],
		[[9, big.size], false, true],
	]
	for step in steps:
		var run := {"ids": {"c": step[0], "s": [8, small.size]}, "parts": {"s": small}}
		if step[1]:
			run.parts["c"] = big
		if step[2]:
			run.ids["t"] = [10, small.size]
		store.take(run, "test")
		counts.append(resyncs.count)
	t._check(
		counts == [1, 1, 1, 2, 3],
		"bounds: a part over MAX_SIZE asks one resync per id, another missing part does %s" % [counts]
	)


# hash() of bytes is linear: gold 1000 and 9447 give p0 the same hash() and size. The ids (MD5)
# differ: the client gets 9447, also after 5000 (it then holds the versions of 1000 and 5000).
func _test_collision() -> void:
	var player = RunData.players_data[0]
	var saved: int = player.gold
	var bytes := []
	for gold in [1000, 9447]:
		player.gold = gold
		var parts := RunPipeline.split(RunStateCodec.serialize())
		bytes.append(RunPipeline.encode("p0", RunPipeline.shape(parts.p0)))
	var collide: bool = (
		hash(bytes[0]) == hash(bytes[1])
		and bytes[0].size() == bytes[1].size()
		and bytes[0] != bytes[1]
	)
	var results := []
	for golds in [[1000, 9447], [1000, 5000, 9447]]:
		var link = link_script.new([PEER])
		var got := []
		for gold in golds:
			player.gold = gold
			link.update(RunStateCodec.serialize())
			var state: Dictionary = link.take(PEER, link.send(PEER))
			got.append(state.players_data[0].gold if not state.empty() else null)
		results.append(got)
	player.gold = saved
	t._check(
		collide and results == [[1000, 9447], [1000, 5000, 9447]],
		"ids: gold 1000 and 9447 (one hash() of the bytes) through cache, sender and store %s"
		% [results]
	)


# A NaN of other bits (INF - INF) where NAN was: a patch that gives the host's bytes, not a refused
# one. A patch between values diff finds equal and bytes that differ is not made (sent whole).
func _test_nan_bits() -> void:
	var inf := INF
	var other: float = inf - inf
	var link = link_script.new([PEER])
	var store = link.stores[PEER]
	var data := RunStateCodec.serialize()
	data["bt_nan"] = [NAN, 1]
	link.update(data)
	link.take(PEER, link.send(PEER))
	data = data.duplicate()
	data["bt_nan"] = [other, 2]
	link.update(data)
	var run: Dictionary = link.send(PEER)
	link.take(PEER, run)
	var held = store.raws(run.ids).c.get("bt_nan")
	t._check(
		(
			run.parts.has("c")
			and run.parts.c.has("base")
			and store.refused == 0
			and var2bytes(held) == var2bytes([other, 2])
		),
		"STRICT: a NaN of other bits goes as a patch the client accepts, with the host's bits"
	)
	var old := {"value": {"a": 1}, "bytes": var2bytes({"a": 1}), "id": [1, 1], "size": 64}
	var new := {"value": {"a": 1}, "bytes": var2bytes({"a": 2}), "id": [2, 1], "size": 64}
	t._check(RunPipeline.patch(old, new) == null, "patch: no difference found, other bytes: whole")


# An Object in a part decodes to an EncodedObjectAsID that never encodes to the host's bytes: the
# first patch is refused, and from then on the part goes to that peer whole, not as a patch.
func _test_object() -> void:
	var link = link_script.new([PEER])
	var store = link.stores[PEER]
	var thing := Reference.new()
	var data := RunStateCodec.serialize()
	data["bt_object"] = [thing, 0]
	link.update(data)
	link.take(PEER, link.send(PEER))
	var steps := []
	for step in 3:
		data = data.duplicate()
		data["bt_object"] = [thing, step + 1]
		link.update(data)
		var run: Dictionary = link.send(PEER)
		var patched: bool = run.parts.has("c") and run.parts.c.has("base")
		link.take(PEER, run)
		link.answer()
		steps.append([patched, store.refused])
	t._check(
		steps == [[true, 1], [false, 1], [false, 1]],
		"a part with an Object: one refused patch, then whole %s" % [steps]
	)
	link.sender.close(link.cache)
	t._check(link.sender._whole.empty(), "a part with an Object: forgotten when the screen closes")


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
