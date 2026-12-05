extends Reference
# Suite run_gear_ids: weapons, items and the shop's items by id against the game's resources
# (sync/run_gear_ids.gd), host to client through printed and parsed text as on the wire: every
# weapon, item and character of ItemService (both DLCs made available) and a cursed copy of each
# that can be cursed round-trip; on the fixture run (run_fixture.gd) cursed, mutated, foreign-mod
# and unknown entries round-trip and the client's run state is exact under the oracle; compact
# gear is at most MAX_SHARE of the full size; a base that differs between host and client (a
# changed resource, a change of a shared effect after a base was taken) falls back to the full
# entry and stays exact; malformed and too deeply nested entries are refused without a script
# error; caches are bounded by count and bytes; an expansion shares nothing with the decoded part;
# many unknown ids in one announcement are cheap.

const RunGearIds := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_gear_ids.gd")
const EffectArgs := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/effect_args.gd")
const FiniteJson := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/finite_json.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const RunFixture := preload("res://mods-unpacked/einfluffles-TogetherTests/run_fixture.gd")
const UNKNOWN_ID := "item_bt_no_such_item"
const MAX_SHARE := 0.6  # compact gear and shop text against the full text, on the fixture

var _t: Node = null
var _fixture = RunFixture.new()


func _init(test_mod: Node) -> void:
	_t = test_mod


func run(_together: Node):
	_fixture.setup(_t)
	_test_catalog()
	_test_fixture()
	_test_forms()
	_test_other_base()
	_test_get_text()
	_test_malformed()
	_test_caches()
	_test_deep()
	_test_copies()
	_test_many_ids()
	_fixture.teardown()
	yield(_t.get_tree(), "idle_frame")


# Host to client: compact, announce the ids' checks, print and parse as the wire does, expand.
# expand_part's result plus "compact" (the host's part) and "differ" (what accept returned).
static func _trip(host, client, key: String, part, full_ids := {}) -> Dictionary:
	var compact = host.compact_part(key, part, full_ids)
	var differ: Array = client.accept(host.checks(RunGearIds.ids_in(key, compact)))
	var result: Dictionary = client.expand_part(key, RunOracle.parsed(compact))
	result["compact"] = compact
	result["differ"] = differ
	return result


static func _text_size(value) -> int:
	return FiniteJson.to_text(value).length()


# Whether expanded is full as a client parses it: equal under the oracle, and strictly (the same
# printed text and hash, so the same key order too).
static func _exact(full, expanded) -> bool:
	var want = RunOracle.parsed(full)
	return (
		RunOracle.same(want, expanded)
		and JSON.print(want) == JSON.print(expanded)
		and hash(want) == hash(expanded)
	)


# Every weapon, item and character of ItemService, and a cursed copy of each weapon and item that
# can be cursed: by id and back, equal to the full entry as a client parses it.
func _test_catalog() -> void:
	var host = RunGearIds.new()
	var client = RunGearIds.new()
	var curse = ItemService.get_dlc_data_by_id(RunFixture.CURSE_DLC)
	var gear := {"weapons": [], "items": []}
	var plain := 0
	var cursed := 0
	for field in ["weapons", "items", "characters"]:
		for resource in ItemService.get(field):
			host.base_check(resource.my_id)  # settles its effects first, as the host's own run does
			gear["weapons" if field == "weapons" else "items"].append(resource.serialize())
			plain += 1
			if field == "characters" or curse == null:
				continue
			if not ItemService.can_item_be_cursed(resource):
				continue
			var copy = curse.curse_item(resource, 0, true, RunFixture.CURSE_MODIFIER)
			if copy.is_cursed:
				gear["weapons" if field == "weapons" else "items"].append(copy.serialize())
				cursed += 1
	var result := _trip(host, client, "g0", gear)
	_t._check(
		result.error == "" and result.need.empty() and result.differ.empty(),
		"catalog: every id is expanded (%s, need %s)" % [result.error, result.need]
	)
	_t._check(
		_exact(gear, result.value),
		"catalog: %d entries and %d cursed copies equal the full ones" % [plain, cursed]
	)
	var counts: Dictionary = host.counts
	_t._check(
		counts.plain == plain and counts.full == 0 and counts.patched == cursed,
		"catalog: resources by [my_id], cursed copies patched (%s)" % [counts]
	)
	_t._check(curse != null and cursed > 0, "catalog: cursed copies made (%d)" % cursed)
	print(
		"  info: catalog %d entries: full %.1f KB, compact %.1f KB"
		% [
			plain + cursed,
			_text_size(gear) / 1024.0,
			_text_size(result.compact) / 1024.0,
		]
	)


# The fixture run (plus shop and locked entries made of its gear) split into parts, every part
# through the trip: each equal to the full part as parsed, and the client's run state exact
# under the oracle.
func _test_fixture() -> void:
	var data := RunStateCodec.serialize()
	_add_shop(data)
	var host = RunGearIds.new()
	var client = RunGearIds.new()
	var parts := RunPipeline.split(data)
	var expanded := {}
	var compact := {}
	var bad := []
	var full_size := 0
	var compact_size := 0
	var start := OS.get_ticks_usec()
	for key in parts:
		var result := _trip(host, client, key, parts[key])
		compact[key] = result.compact
		expanded[key] = result.value
		if result.value == null or not _exact(parts[key], result.value):
			bad.append("%s %s %s" % [key, result.error, result.need])
		if RunGearIds.has_entries(key):
			full_size += _text_size(parts[key])
			compact_size += _text_size(result.compact)
	var first := OS.get_ticks_usec() - start
	_t._check(bad.empty(), "fixture: every part equals the full one as parsed %s" % [bad])
	var state: Dictionary = ProgressDataLoaderV3.new().deserialize_run_state(
		RunPipeline.join(expanded)
	)
	EffectArgs.settle(state, false)
	var paths := RunOracle.mismatch(data, state)
	_t._check(paths.empty(), "fixture: the client's run state is exact under the oracle %s" % [paths])
	var share := float(compact_size) / max(1, full_size)
	_t._check(
		share <= MAX_SHARE,
		"fixture: compact gear and shop %.0f%% of the full text (%d of %d characters)"
		% [share * 100, compact_size, full_size]
	)
	start = OS.get_ticks_usec()
	for key in parts:
		host.compact_part(key, parts[key])
	print(
		"  info: fixture compact %.1f ms first, %.1f ms cached; %s"
		% [first / 1000.0, (OS.get_ticks_usec() - start) / 1000.0, host.counts]
	)
	_check_forms(compact)


# The fixture's entries in the forms they are made for.
func _check_forms(compact: Dictionary) -> void:
	var entries: Dictionary = _fixture.entries
	var cursed := _patched(compact.g0.items, entries.cursed, "is_cursed")
	_t._check(cursed.has("curse_factor"), "fixture: the cursed item is patched (%s)" % [cursed.keys()])
	var mutant := _patched(compact.g0.items, entries.mutant, "is_mutant")
	_t._check(
		mutant.has("mutation_removed_effects"),
		"fixture: the mutated item is patched (%s)" % [mutant.keys()]
	)
	var weapon := _patched(compact.g0.weapons, entries.weapon, "dmg_dealt_last_wave")
	_t._check(weapon.size() == 1, "fixture: the weapon's damage alone is patched (%s)" % [weapon])
	var foreign := _patched(compact.g1.items, entries.foreign, "charge")
	_t._check(
		foreign.keys() == ["charge"] and foreign.charge == RunFixture.FOREIGN_CHARGE,
		"fixture: the foreign item's own field alone is patched (%s)" % [foreign]
	)
	var dlc_plain := 0
	for entry in compact.g1.items:
		if typeof(entry) == TYPE_ARRAY and entry.size() == 1:
			dlc_plain += 1
	_t._check(dlc_plain >= RunFixture.DLC_ITEMS, "fixture: DLC items by [my_id] (%d)" % dlc_plain)
	var shop_ids := RunGearIds.ids_in("s", compact.s)
	_t._check(
		entries.cursed in shop_ids and entries.foreign in shop_ids,
		"fixture: shop entries by id (%s)" % [shop_ids]
	)


# The set of the compact entry of my_id in list whose set has field ({} when none).
static func _patched(list: Array, my_id: String, field: String) -> Dictionary:
	for entry in list:
		if typeof(entry) == TYPE_ARRAY and entry.size() > 1 and entry[0] == my_id:
			if entry[1].has(field):
				return entry[1]
	return {}


# Offered and locked shop entries from the fixture's gear: [entry, wave value] per player.
func _add_shop(data: Dictionary) -> void:
	var p0: Dictionary = data.players_data[0]
	var p1: Dictionary = data.players_data[1]
	var pick := [p0.items.back(), p0.items[0], p0.weapons.back(), p1.items[0]]
	for entry in p1.items:
		if entry.my_id == RunFixture.FOREIGN_ID:
			pick.append(entry)
		if entry.get("is_cursed", false) or entry.get("is_mutant", false):
			pick.append(entry)
	for entry in p0.items:
		if entry.get("is_cursed", false):
			pick.append(entry)
	data.shop_items = [[[pick[0], 10], [pick[1], 12], [pick[2], 30]], [], [], []]
	data.locked_shop_items = [[[pick[3], 4]], [], [], []]
	for i in range(4, pick.size()):
		data.shop_items[1].append([pick[i], 5 + i])


# Unknown ids, entries that are not items, an id the peer wants in full, and fields removed,
# added or in another order.
func _test_forms() -> void:
	var host = RunGearIds.new()
	var client = RunGearIds.new()
	var base: Dictionary = ItemService.items[0].serialize()
	var unknown := base.duplicate()
	unknown.my_id = UNKNOWN_ID
	var removed := base.duplicate()
	removed.erase("tracking_text")
	var added := base.duplicate()
	added["bt_extra"] = [1, {"a": 2}]
	var reordered := {}
	var keys := base.keys()
	keys.invert()
	for key in keys:
		reordered[key] = base[key]
	var odd_id := base.duplicate()
	odd_id.my_id = 12
	var parsed = RunOracle.parsed(base)  # floats where the resource has ints, as a loaded run
	var items := [unknown, "a string", [1, 2], null, base, removed, added, reordered, odd_id, parsed]
	var gear := {"weapons": [], "items": items, "bt_other": 3}
	var result := _trip(host, client, "g0", gear)
	var compact: Array = result.compact.items
	_t._check(
		_exact(gear, result.value),
		"forms: every entry round-trips (%s %s)" % [result.error, result.need]
	)
	_t._check(typeof(compact[0]) == TYPE_DICTIONARY, "forms: an unknown id travels in full")
	_t._check(
		compact[1] == "a string" and compact[3] == null and compact[2] == [RunGearIds.RAW, [1, 2]],
		"forms: a string and null pass, an array is tagged (%s)" % [compact.slice(1, 3)]
	)
	_t._check(compact[4] == [base.my_id], "forms: the resource's own entry is [my_id]")
	_t._check(compact[9] == [base.my_id], "forms: an entry that prints the same is [my_id]")
	_t._check(
		compact[5].size() == 3 and compact[5][1].empty() and compact[5][2] == ["tracking_text"],
		"forms: a removed field (%s)" % [compact[5]]
	)
	_t._check(
		compact[6].size() == 2 and compact[6][1].keys() == ["bt_extra"],
		"forms: an added field (%s)" % [compact[6]]
	)
	_t._check(
		result.value != null and result.value.items[6].keys() == RunOracle.parsed(added).keys(),
		"forms: an added field keeps its place"
	)
	_t._check(
		typeof(compact[7]) == TYPE_DICTIONARY and typeof(compact[8]) == TYPE_DICTIONARY,
		"forms: fields in another order and a my_id that is not a String travel in full"
	)
	_t._check(not UNKNOWN_ID in RunGearIds.ids_in("g0", result.compact), "forms: unknown not named")
	var full := _trip(host, client, "g0", gear, {base.my_id: true})
	_t._check(
		typeof(full.compact.items[4]) == TYPE_DICTIONARY
		and typeof(full.compact.items[5]) == TYPE_DICTIONARY
		and _exact(gear, full.value),
		"forms: an id the peer wants in full travels in full and round-trips"
	)
	var other := _trip(host, client, "p0", gear)
	_t._check(
		other.compact == gear and _exact(gear, other.value),
		"forms: parts without entries pass unchanged"
	)


# The client's game data differs from the host's for one id (a resource changed on one side): the
# client names it, cannot expand it, and gets it in full from then on, exactly.
func _test_other_base() -> void:
	var host = RunGearIds.new()
	var changed: ItemData = ItemService.items[0]
	var same: ItemData = ItemService.items[1]
	var gear := {"weapons": [], "items": [changed.serialize(), same.serialize()]}
	var compact = host.compact_part("g0", gear)
	changed.value += 1
	var client = RunGearIds.new()
	var differ: Array = client.accept(host.checks(RunGearIds.ids_in("g0", compact)))
	var refused: Dictionary = client.expand_part("g0", RunOracle.parsed(compact))
	var full_ids := {}
	for my_id in differ:
		full_ids[my_id] = true
	var result := _trip(host, client, "g0", gear, full_ids)
	changed.value -= 1
	_t._check(differ == [changed.my_id], "other base: the client names the id (%s)" % [differ])
	_t._check(
		refused.value == null and refused.need == [changed.my_id],
		"other base: the entry is not expanded against another base (%s)" % [refused.need]
	)
	_t._check(
		typeof(result.compact.items[0]) == TYPE_DICTIONARY
		and typeof(result.compact.items[1]) == TYPE_ARRAY
		and _exact(gear, result.value),
		"other base: in full from then on, the others by id, and exact"
	)
	_t._check(
		client.accept({UNKNOWN_ID: 5, same.my_id: "x"}) == [UNKNOWN_ID, same.my_id]
		and not client.accepted(same.my_id),
		"other base: an id without a resource and a hash that is not a number are refused"
	)


# Effect.get_text adds custom args to an effect the first time it is shown, and the items of a run
# share their effect objects with the resource (Resource.duplicate copies the effects list, not
# the effects). Whether a side has shown the text or not, the base is the same (settled up front),
# where the plain serialize() differs. A later change of the resource is another matter: a base
# taken after it differs (that side gets the entry in full, exact), one taken before stays a
# snapshot (the entry by id, exact).
func _test_get_text() -> void:
	var found := _custom_args_effect()
	if found.empty():
		_t._check(false, "get_text: an item with a custom-args effect exists")
		return
	var resource = found.resource
	var original = found.effect
	var index: int = resource.effects.find(original)
	var my_id: String = resource.my_id
	resource.effects[index] = _unshown(original)
	resource.effects[index].get_text(0)
	var shown: Array = RunGearIds.new().base_check(my_id)
	resource.effects[index] = _unshown(original)
	var raw: Array = RunGearIds._base_of(resource.serialize()).check
	var host = RunGearIds.new()
	var announced: Dictionary = host.checks([my_id])
	var early = RunGearIds.new()
	early.accept(announced)
	resource.effects[index]._add_custom_args()  # changed after the bases were taken
	var later = RunGearIds.new()
	var differ: Array = later.accept(announced)
	var gear := {"weapons": [], "items": [resource.serialize()]}
	var to_early := _trip(host, early, "g0", gear)
	var to_later := _trip(host, later, "g0", gear, {my_id: true})
	resource.effects[index] = original
	_t._check(
		shown == announced[my_id] and raw != shown,
		"get_text: shown or not, the base is the same (the plain serialize differs)"
	)
	_t._check(differ == [my_id], "get_text: a base taken after a change differs (%s)" % [differ])
	_t._check(
		typeof(to_early.compact.items[0]) == TYPE_ARRAY
		and _exact(gear, to_early.value),
		"get_text: a base taken before is kept, the entry patched and exact"
	)
	_t._check(
		typeof(to_later.compact.items[0]) == TYPE_DICTIONARY
		and _exact(gear, to_later.value),
		"get_text: the side whose base differs gets the entry in full, exact"
	)


# A copy of effect as it is before its text was ever shown (its custom args not added).
static func _unshown(effect):
	var copy = effect.duplicate()
	if effect._custom_args_added:
		copy._remove_custom_args()
	return copy


# An item resource with an effect whose text adds custom args, and that effect ({} when none).
static func _custom_args_effect() -> Dictionary:
	for resource in ItemService.items:
		for effect in resource.effects:
			if effect is TempStatsPerIntervalEffect or effect is BurnChanceEffect:
				return {"resource": resource, "effect": effect}
	return {}


# Malformed entries from the network: refused with an error, never a script error.
func _test_malformed() -> void:
	var host = RunGearIds.new()
	var client = RunGearIds.new()
	var my_id: String = ItemService.items[0].my_id
	client.accept(host.checks([my_id]))
	var cases := [
		[[]],
		[[5]],
		[[my_id, "not a set"]],
		[[my_id, {}, "not a list"]],
		[[my_id, {}, ["no_such_field"]]],
		[[my_id, {"name": "x"}, ["name"]]],
		[[my_id, {}, [3]]],
		[[my_id, {}, [], 1]],
	]
	var passed := []
	for items in cases:
		var result: Dictionary = client.expand_part("g0", {"weapons": [], "items": items})
		if result.value != null or result.error == "":
			passed.append(items)
	_t._check(passed.empty(), "malformed: each entry refused with an error %s" % [passed])
	var shop: Dictionary = client.expand_part("s", {"shop_items": [3, [[]], [["x"]]]})
	_t._check(shop.value != null, "malformed: shop lists that hold no entries pass (%s)" % [shop])
	_t._check(
		client.expand_part("g0", 7).value == 7 and client.expand_part("g0", {}).value.empty(),
		"malformed: a gear part that is not a dictionary passes as it is"
	)
	var unknown: Dictionary = client.expand_part("g0", {"items": [[UNKNOWN_ID]]})
	_t._check(unknown.need == [UNKNOWN_ID], "malformed: an id never announced is needed")


# Caches: bounded, cleared, and expansions are copies the caller may change.
func _test_caches() -> void:
	var bounded = RunGearIds.new()
	for i in RunGearIds.MAX_CACHE + 5:
		bounded._remember("encoded", var2bytes(i), i)
	_t._check(
		bounded._encoded.size() <= RunGearIds.MAX_CACHE,
		"caches: bounded by count (%d)" % bounded._encoded.size()
	)
	var big := PoolByteArray()
	big.resize(5 * 1024 * 1024)
	for i in 5:
		big[0] = i
		bounded._remember("expanded", big, i)
	_t._check(
		bounded._cache_bytes.expanded <= RunGearIds.MAX_CACHE_BYTES and bounded._expanded.size() < 5,
		"caches: bounded by bytes (%d entries)" % bounded._expanded.size()
	)
	var host = RunGearIds.new()
	var client = RunGearIds.new()
	var item: Dictionary = ItemService.items[0].serialize()
	var gear := {"items": [item, item]}
	var result := _trip(host, client, "g0", gear)
	var expanded: Array = result.value.items if result.value != null else []
	if expanded.size() == 2:
		expanded[0].name = "changed"
		expanded[0].effects.append("changed")
	var again: Dictionary = client.expand_part("g0", RunOracle.parsed(result.compact))
	_t._check(
		expanded.size() == 2
		and expanded[1].name == item.name
		and _exact(gear, again.value),
		"caches: an expansion is the caller's own copy"
	)
	client.clear()
	_t._check(
		not client.accepted(item.my_id) and client.expand_part("g0", result.compact).value == null,
		"caches: clear() forgets the accepted ids"
	)


# Containers nested past what var2bytes (1024 levels), hash() and duplicate() (100) take, in each
# place an expansion copies from: refused with an error, never a script error or a shared key.
func _test_deep() -> void:
	var host = RunGearIds.new()
	var client = RunGearIds.new()
	var my_id: String = ItemService.items[0].my_id
	client.accept(host.checks([my_id]))
	var deep := []
	for i in 1100:
		deep = [deep]
	var cases := {
		"patched entry": {"items": [[my_id, {"effects": deep}]]},
		"full entry": {"items": [{"my_id": UNKNOWN_ID, "effects": deep}]},
		"array entry": {"items": [[RunGearIds.RAW, deep]]},
		"other field": {"items": [], "bt_other": deep},
	}
	var passed := []
	for what in cases:
		var result: Dictionary = client.expand_part("g0", cases[what])
		if result.value != null or result.error == "":
			passed.append(what)
	var shop: Dictionary = client.expand_part("s", {"shop_items": [[[[my_id], deep]]]})
	if shop.value != null or shop.error == "":
		passed.append("shop value")
	_t._check(passed.empty(), "deep: refused with an error everywhere %s" % [passed])
	var shallow: Dictionary = client.expand_part("g0", {"items": [[my_id, {"effects": [[[1]]]}]]})
	_t._check(shallow.value != null, "deep: a few levels pass (%s)" % shallow.error)


# What expand_part returns shares nothing with the decoded part: full entries, array entries,
# the part's other fields and the shop's wave values are copies too.
func _test_copies() -> void:
	var host = RunGearIds.new()
	var client = RunGearIds.new()
	var item: Dictionary = ItemService.items[0].serialize()
	var unknown := item.duplicate(true)
	unknown.my_id = UNKNOWN_ID
	var gear := {"items": [unknown, [1, [2]], item], "bt_other": {"a": [1]}}
	var compact = host.compact_part("g0", gear)
	client.accept(host.checks(RunGearIds.ids_in("g0", compact)))
	var raw = RunOracle.parsed(compact)
	var before := JSON.print(raw)
	var value = client.expand_part("g0", raw).value
	if value != null:
		value.items[0].effects.append("changed")
		value.items[0].name = "changed"
		value.items[1][1].append(3)
		value.bt_other.a.append(2)
		value.items[2].tags.append("changed")
	_t._check(
		value != null and JSON.print(raw) == before,
		"copies: changing the expansion leaves the decoded part as it was"
	)
	var shop := {"shop_items": [[[unknown, {"wave": [1]}]]], "reroll_count": 2}
	var shop_raw = RunOracle.parsed(host.compact_part("s", shop))
	var shop_before := JSON.print(shop_raw)
	var shop_value = client.expand_part("s", shop_raw).value
	if shop_value != null:
		shop_value.shop_items[0][0][1].wave.append(2)
		shop_value.shop_items[0][0][0].name = "changed"
	_t._check(
		shop_value != null and JSON.print(shop_raw) == shop_before,
		"copies: the shop's entries and wave values are copies"
	)


# Many unknown ids in one announcement: looked up in the index (no scan of ItemService's lists),
# those past MAX_CACHE refused unlooked.
func _test_many_ids() -> void:
	var host = RunGearIds.new()
	var client = RunGearIds.new()
	var announced := {}
	for i in 30000:
		announced["item_bt_unknown_%d" % i] = [1, 2]
	var my_id: String = ItemService.items[0].my_id
	announced[my_id] = host.base_check(my_id)
	var start := OS.get_ticks_msec()
	var differ: Array = client.accept(announced)
	var took := OS.get_ticks_msec() - start
	_t._check(
		differ.size() == 30001 and differ.back() == my_id and not client.accepted(my_id),
		"many ids: unknown ones refused, a known one past MAX_CACHE too (%d)" % differ.size()
	)
	_t._check(took < 2000, "many ids: 30001 ids in %d ms" % took)
	_t._check(
		client.accept({my_id: announced[my_id]}).empty() and client.accepted(my_id),
		"many ids: the known one in an announcement of its own is accepted"
	)
