extends Reference
# One sequence of captured run states (replay_sequences.gd) sent from a host to one client through
# brotato:together's production code, as the shop and the level-up panels send them:
#   host:   RunCache.update (the part loop of RunCache.refresh, after the game's serialize: split,
#           compact, encode (bin_keys), compress, ids), RunSender.offer, run_for (patches) and
#           commit
#   wire:   var2bytes of the run as run_for made it (the run of one state body)
#   client: bytes2var ("decode"), RunStore.ingest and raws ("parse": decompress, decode and check
#           what is new), RunStore.state_for ("deserialize": the game's deserializer, kept items)
# The game's serialize is the same whatever happens after it and not in the host's time (the
# sequence has it per state). The first replay also checks every state: the client's run state
# against the host's under RunOracle ("exact"), and the parts the client holds, joined, against
# the host's serialized run state, both printed and parsed as JSON ("parts": by-id entries expand to
# their base's JSON-typed values, full ones keep the host's ints).

const RunCache := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_cache.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunSender := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_sender.gd")
const RunStore := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_store.gd")
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const PEER := 4747
const TIMES := ["host_usec", "decode_usec", "parse_usec", "deserialize_usec", "client_usec"]


# RunStore's oracle in a checked replay: a state RunApply built against the whole deserialize,
# under RunOracle.
class Compare:
	extends Reference

	func compare(partial: Dictionary, whole: Dictionary) -> Array:
		var want := RunOracle.reread(whole)
		var got := RunOracle.reread(partial)
		if want.empty() or got.empty():
			return ["(no run state)"]
		return [] if RunOracle.same(want, got) else RunOracle.paths(want, got)


# The parts the client asked for again (RunStore's parts_needed), for RunSender.need.
class Loop:
	extends Reference
	var asked := []  # [keys, full ids]

	func need(keys: Array, full_ids: Array) -> void:
		asked.append([keys, full_ids])


# Per state {label, keys (parts sent, a patch's with a "*"), asked, bytes, host_usec,
# decode_usec, parse_usec, deserialize_usec, client_usec, serialize_usec, exact, parts,
# mismatch, applied}: times are the median of repeat timed replays, the rest from a checked one
# before them (its RunStore compares every partial state with a whole deserialize, which is not
# timed).
static func measure(seq: Dictionary, repeat := 1) -> Array:
	var rows: Array = replay(seq, true)
	var runs := []
	for _i in int(max(1, repeat)):
		runs.append(replay(seq, false))
	for i in rows.size():
		for key in TIMES:
			var values := []
			for run in runs:
				values.append(run[i][key])
			values.sort()
			rows[i][key] = values[values.size() / 2]
	return rows


# One replay of seq with a new host and client. check: also the oracle per state. A part the
# client asks for again goes to RunSender.need and the state is sent once more, in the same row
# (asked: the parts asked for).
static func replay(seq: Dictionary, check: bool) -> Array:
	RunPipeline.host_gear_ids().clear()  # a new host: its bases are taken again
	var cache = RunCache.new("replay")
	var sender = RunSender.new()
	var store = RunStore.new()
	# Timed replays measure the partial apply alone; a checked one compares each with a whole
	# deserialize (a release without RunApply ignores both).
	store.set("verify", check)
	store.set("oracle", Compare.new() if check else null)
	var loop := Loop.new()
	store.connect("parts_needed", loop, "need")
	var rows := []
	for step in seq.steps:
		var counts := _counts(store)
		var started := OS.get_ticks_usec()
		cache.update(step.data)
		sender.offer(cache)
		var run: Dictionary = sender.run_for(PEER)
		sender.commit(PEER)
		var host_usec := OS.get_ticks_usec() - started
		var bytes := var2bytes(run)
		started = OS.get_ticks_usec()
		var received = bytes2var(bytes)
		var decode_usec := OS.get_ticks_usec() - started
		started = OS.get_ticks_usec()
		var complete: bool = store.ingest(received)
		var ids = received.get("ids") if typeof(received) == TYPE_DICTIONARY else null
		if complete:
			store.raws(ids)
		var parse_usec := OS.get_ticks_usec() - started
		started = OS.get_ticks_usec()
		var state: Dictionary = store.state_for(ids) if complete else {}
		var deserialize_usec := OS.get_ticks_usec() - started
		var keys := _keys(run)
		var asked := 0
		if not loop.asked.empty():  # the resend after RUN_NEED
			for request in loop.asked:
				sender.need(PEER, request[0], request[1])
				asked += request[0].size()
			loop.asked.clear()
			run = sender.run_for(PEER)
			sender.commit(PEER)
			var again := var2bytes(run)
			bytes.append_array(again)
			received = bytes2var(again)
			complete = store.ingest(received)
			ids = received.get("ids") if typeof(received) == TYPE_DICTIONARY else null
			state = store.state_for(ids) if complete else {}
			keys.append_array(_keys(run))
		var row := {
			"label": step.label,
			"keys": keys,
			"asked": asked,
			"bytes": bytes.size(),
			"host_usec": host_usec,
			"decode_usec": decode_usec,
			"parse_usec": parse_usec,
			"deserialize_usec": deserialize_usec,
			"client_usec": decode_usec + parse_usec + deserialize_usec,
			"serialize_usec": step.get("serialize_usec", 0),
		}
		var now := _counts(store)
		row["applied"] = "partial" if now[0] > counts[0] else "full"
		if check:
			row["mismatch"] = RunOracle.mismatch(step.data, state)
			if now[1] > counts[1]:
				row.mismatch.append("(RunApply differed from a whole deserialize)")
			row["exact"] = row.mismatch.empty()
			var joined: Dictionary = RunPipeline.join(store.raws(ids)) if complete else {}
			row["parts"] = RunOracle.same(RunOracle.parsed(joined), RunOracle.parsed(step.data))
		rows.append(row)
	var rebuilt = store.get("players_rebuilt")  # players deserialized inside partial states
	if check and rebuilt != null:
		print("REPLAY: %s: players deserialized in partial states %d (last: %s)" % [
			seq.get("name", "?"), rebuilt, store.get("last_rebuilt")
		])
	return rows


# [states RunApply built, its states that differed from a whole deserialize] (0 without RunApply).
static func _counts(store) -> Array:
	var partial = store.get("partial")
	var mismatches = store.get("mismatches")
	return [partial if partial != null else 0, mismatches if mismatches != null else 0]


# The keys of the parts a run delivers, a patch's with a "*".
static func _keys(run: Dictionary) -> Array:
	var keys := []
	var parts: Dictionary = run.get("parts", {})
	for key in parts:
		keys.append(key + "*" if parts[key].has("base") else key)
	return keys


# The sequence in numbers: {states, first_bytes, later_bytes, largest_later, and per time of TIMES
# the sum over the later states, exact (states exact), parts (states whose parts joined match),
# asked (parts the client asked for again), partial (states RunApply built)}. Later: every state
# after the first, which is a full send (also a late join's and a resync's).
static func summary(rows: Array) -> Dictionary:
	var result := {
		"states": rows.size(),
		"first_bytes": rows[0].bytes if not rows.empty() else 0,
		"later_bytes": 0,
		"largest_later": 0,
		"exact": 0,
		"parts": 0,
		"asked": 0,
		"partial": 0,
	}
	for key in TIMES:
		result[key] = 0
	for i in rows.size():
		var row: Dictionary = rows[i]
		result.exact += 1 if row.get("exact", false) else 0
		result.parts += 1 if row.get("parts", false) else 0
		result.asked += row.get("asked", 0)
		result.partial += 1 if row.get("applied", "") == "partial" else 0
		if i == 0:
			continue
		result.later_bytes += row.bytes
		result.largest_later = int(max(result.largest_later, row.bytes))
		for key in TIMES:
			result[key] += row[key]
	return result
