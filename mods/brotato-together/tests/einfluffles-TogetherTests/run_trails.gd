extends Reference
# Part of suite run_apply (run_apply_tests.gd): the patches a client's RunStore remembers (trails,
# RunStore.MAX_TRAILS), which RunApply follows from one run state to the next.

const RunStore := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_store.gd")
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const TIMED := 7
const TUMOR_BYTES := 22 * 1024  # its buy then makes a gear patch as large as a session's (22 KB)
const OLD_TRAIL_PATCH := 16 * 1024  # what a remembered patch was held to before MAX_TRAILS

var t: Node
var link_class  # run_apply_tests.gd's Link
var serialized: FuncRef  # the run state as the host serializes it


func _init(test_mod: Node, link, serialize: FuncRef) -> void:
	t = test_mod
	link_class = link
	serialized = serialize


# A buy by a player with a grown Tumor that is not its last item (a mutation re-appends it, so it
# moves and goes whole: an "e" node only patches an element in place): its gear patch of about
# 22 KB, more than the 16 KB a remembered patch was once held to, keeps its trail and the partial
# path, exact. Printed: the client's time for that buy with the trail and without (the full way,
# as under the old limit), medians of TIMED fresh clients.
func tumor_buy() -> void:
	var tumor = _grow_tumor(1, TUMOR_BYTES)
	if tumor == null:
		t._check(false, "partial apply: a Tumor of %d B (the DLC is there)" % TUMOR_BYTES)
		return
	RunData.add_item(ItemService.items[4], 1)  # bought before: the Tumor is not last
	var before: Dictionary = serialized.call_func()
	# A buy that mutates (an item mutated on equip, or none to mutate: the Tumor counts one more)
	RunData.add_item(ItemService.items[3], 1)
	tumor = RunData._add_mutation_to_tumor(null, 1, ItemService.get_dlc_data_by_id("primal_dread"))
	var after: Dictionary = serialized.call_func()
	var link = link_class.new()
	link.step(before)
	var bytes: PoolByteArray = link.send(after)
	var run = bytes2var(bytes, false)
	var size: int = run.parts.g1.size if run.parts.has("g1") and run.parts.g1.has("base") else 0
	var state: Dictionary = link.take(bytes)
	var version: Dictionary = link.store._find("g1", run.ids.g1)
	t._check(
		(
			size > OLD_TRAIL_PATCH
			and size < 4 * OLD_TRAIL_PATCH
			and version.get("trail", []).size() == 1
			and link.store.partial == 1
			and link.store.fallbacks == 0
			and link.store.mismatches == 0
			and RunOracle.mismatch(after, state).empty()
		),
		(
			"partial apply: a buy beside a Tumor of %d B (gear patch %d B) keeps its trail,"
			% [var2bytes(tumor.serialize()).size(), size]
			+ " partial, exact (%s)" % link.store.last_fallback
		)
	)
	var line := "client, buy beside a Tumor (gear patch %d KB):" % (size / 1024)
	for bound in [RunStore.MAX_TRAILS, OLD_TRAIL_PATCH]:
		var times := []
		for _round in TIMED:
			var timed = link_class.new()
			timed.store.verify = false
			timed.store.max_trails = bound
			timed.step(before)
			bytes = timed.send(after)
			var started := OS.get_ticks_usec()
			timed.take(bytes)
			times.append(OS.get_ticks_usec() - started)
		times.sort()
		line += " %s %.2f ms" % [
			"trail" if bound == RunStore.MAX_TRAILS else "full way", times[TIMED / 2] / 1000.0
		]
	print("  info: " + line)
	RunData.remove_item(tumor, 1)
	RunData.players_data[1].recently_mutated.erase(tumor)
	RunData.remove_item(RunData.players_data[1].items.back(), 1)  # the item bought
	RunData.remove_item(RunData.players_data[1].items.back(), 1)  # the one bought before


# Grows player p's Tumor as mutations do (each one copies an effect of an item into it) until it
# serializes to bytes; null without the DLC.
static func _grow_tumor(p: int, bytes: int):
	var dlc = ItemService.get_dlc_data_by_id("primal_dread")
	if dlc == null:
		return null
	var tumor = null
	for item in ItemService.items:
		tumor = RunData._add_mutation_to_tumor(dlc.copy_effect_for_tumor(item, p), p, dlc)
		if var2bytes(tumor.serialize()).size() >= bytes:
			break
	return tumor


# A store under a lower bound on its trails (RunStore.max_trails): a version keeps the newest steps
# that fit, and a patch past what is left is applied but not remembered (_held does not count
# trails): the next state deserializes that player, exact.
func bound() -> void:
	var link = link_class.new()
	link.store.max_trails = 80 * 1024
	var banned: Array = RunData.players_data[1].banned_items
	banned.append(_text("x", 64 * 1024))
	link.step(serialized.call_func())
	var trails := []
	var exact := true
	for step in [["y", 32 * 1024], ["z", 32 * 1024], ["w", 64 * 1024]]:
		banned.append(_text(step[0], step[1]))
		var data: Dictionary = serialized.call_func()
		var bytes: PoolByteArray = link.send(data)
		var run = bytes2var(bytes, false)
		var patched: bool = run.parts.has("p1") and run.parts.p1.has("base")
		var state: Dictionary = link.take(bytes)
		var version: Dictionary = link.store._find("p1", run.ids.p1)
		trails.append(version.trail.size() if patched and not version.empty() else -1)
		exact = exact and not state.empty() and RunOracle.mismatch(data, state).empty()
	t._check(
		(
			trails == [1, 1, 0]
			and link.store._trails_held() <= link.store.max_trails
			and link.store.partial == 3
			and link.store.mismatches == 0
			and exact
		),
		(
			"partial apply: under a trail bound of 80 KB, patches of 32, 32 and 64 KB keep %s"
			% [trails]
			+ " steps (1, 1, 0), the player deserialized after the last one, exact"
		)
	)
	banned.resize(banned.size() - 4)


# letter doubled until it is length long or longer (a power of 2).
static func _text(letter: String, length: int) -> String:
	var text := letter
	while text.length() < length:
		text += text
	return text
