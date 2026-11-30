extends Reference
# One sequence of captured run states (replay_sequences.gd) sent from a host to one client through
# brotato:together's production code, as the shop and the level-up panels send them:
#   host:   RunCache.update (the part loop of RunCache.refresh, after the game's serialize: split,
#           compact, encode, compress, ids), RunSender.offer, run_for and commit
#   wire:   var2bytes of the run as run_for made it (the run of one state body)
#   client: bytes2var ("decode"), RunStore.ingest and raws ("parse": decompress and parse what is
#           new), RunStore.state_for ("deserialize": the game's deserializer, kept items)
# The game's serialize is the same whatever happens after it and not in the host's time (the
# sequence has it per state). The first replay also checks every state: the client's run state
# against the host's under RunOracle ("exact"), and the parts the client holds, joined, against
# the host's serialized run state as the client parses it ("parts").

const RunCache := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_cache.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunSender := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_sender.gd")
const RunStore := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_store.gd")
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const PEER := 4747
const TIMES := ["host_usec", "decode_usec", "parse_usec", "deserialize_usec", "client_usec"]


# Per state {label, keys (parts sent), bytes, host_usec, decode_usec, parse_usec,
# deserialize_usec, client_usec, serialize_usec, exact, parts, mismatch}: times are the median of
# repeat replays, the rest from the first.
static func measure(seq: Dictionary, repeat := 1) -> Array:
	var runs := []
	for i in int(max(1, repeat)):
		runs.append(replay(seq, i == 0))
	var rows: Array = runs[0]
	for i in rows.size():
		for key in TIMES:
			var values := []
			for run in runs:
				values.append(run[i][key])
			values.sort()
			rows[i][key] = values[values.size() / 2]
	return rows


# One replay of seq with a new host and client. check: also the oracle per state.
static func replay(seq: Dictionary, check: bool) -> Array:
	var cache = RunCache.new("replay")
	var sender = RunSender.new()
	var store = RunStore.new()
	var rows := []
	for step in seq.steps:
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
		var row := {
			"label": step.label,
			"keys": run.get("parts", {}).keys(),
			"bytes": bytes.size(),
			"host_usec": host_usec,
			"decode_usec": decode_usec,
			"parse_usec": parse_usec,
			"deserialize_usec": deserialize_usec,
			"client_usec": decode_usec + parse_usec + deserialize_usec,
			"serialize_usec": step.get("serialize_usec", 0),
		}
		if check:
			row["mismatch"] = RunOracle.mismatch(step.data, state)
			row["exact"] = row.mismatch.empty()
			var joined: Dictionary = RunPipeline.join(store.raws(ids)) if complete else {}
			row["parts"] = RunOracle.same(joined, RunOracle.parsed(step.data))
		rows.append(row)
	return rows


# The sequence in numbers: {states, first_bytes, later_bytes, largest_later, and per time of TIMES
# the sum over the later states, exact (states exact), parts (states whose parts joined match)}.
# Later: every state after the first, which is a full send (also a late join's and a resync's).
static func summary(rows: Array) -> Dictionary:
	var result := {
		"states": rows.size(),
		"first_bytes": rows[0].bytes if not rows.empty() else 0,
		"later_bytes": 0,
		"largest_later": 0,
		"exact": 0,
		"parts": 0,
	}
	for key in TIMES:
		result[key] = 0
	for i in rows.size():
		var row: Dictionary = rows[i]
		result.exact += 1 if row.get("exact", false) else 0
		result.parts += 1 if row.get("parts", false) else 0
		if i == 0:
			continue
		result.later_bytes += row.bytes
		result.largest_later = int(max(result.largest_later, row.bytes))
		for key in TIMES:
			result[key] += row[key]
	return result
