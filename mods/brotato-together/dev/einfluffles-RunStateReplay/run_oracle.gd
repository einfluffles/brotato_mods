extends Reference
# The run state oracle: whether a client's run state is the host's, as the game sees it. The
# host's serialized run state (RunStateCodec.serialize's dictionary) goes the game's own way:
# printed as the host prints it (FiniteJson), parsed, deserialized (deserialize_run_state, then
# EffectArgs as on a client) and serialized again. The client's run state (RunStore.state_for)
# is serialized again. Both are printed and parsed (string keys, float numbers) and compared as
# parsed structures, never as text: after a deserialize the game keeps int keys next to the string
# keys of a player's active_sets (PlayerRunData.deserialize), and JSON.print prints such a key
# twice, so texts of equal states can differ.
#
# Shared by the tests (run_oracle_tests.gd and the run state suites after it) and the run state
# replay (replay.gd). The oracle runs on one machine: an item its game cannot load is missing on
# both sides alike, which dropped() finds.

const EffectArgs := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/effect_args.gd")
const FiniteJson := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/finite_json.gd")
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const DEPTH := 6  # path levels mismatch() names
const PATHS := 8  # paths mismatch() lists at most
const GEAR := ["weapons", "items"]


# The paths under which the client's run state differs from the host's ([] when it is exact).
# data: the host's serialized run state; state: the client's deserialized one.
static func mismatch(data: Dictionary, state: Dictionary) -> Array:
	var want := expected(data)
	if want.empty():
		return ["(no host run state)"]
	var got := reread(state)
	if got.empty():
		return ["(no client run state)"]
	if same(want, got):
		return []
	return paths(want, got)


# The host's serialized run state as a client's game ends up with it, serialized again and parsed
# ({} when the game makes no run state of it).
static func expected(data: Dictionary) -> Dictionary:
	var raw = parsed(data)
	if typeof(raw) != TYPE_DICTIONARY:
		return {}
	var state: Dictionary = ProgressDataLoaderV3.new().deserialize_run_state(raw)
	EffectArgs.settle(state, false)  # as RunStore.state_for: its custom args came with it
	return reread(state)


# A deserialized run state serialized again and parsed ({} when there is none).
static func reread(state: Dictionary) -> Dictionary:
	if state.empty() or not state.get("has_run_state", false):
		return {}
	var raw = parsed(ProgressDataLoaderV3.new().serialize_run_state(state))
	return raw if typeof(raw) == TYPE_DICTIONARY else {}


# A value as a client parses it: printed as the host prints it, then parsed.
static func parsed(value):
	return JSON.parse(FiniteJson.to_text(value)).result


# Deep equality of parsed values: dictionaries by keys (in any order), arrays element by element,
# numbers by value.
static func same(a, b) -> bool:
	if typeof(a) != typeof(b):
		return false
	match typeof(a):
		TYPE_DICTIONARY:
			if a.size() != b.size():
				return false
			for key in a:
				if not b.has(key) or not same(a[key], b[key]):
					return false
			return true
		TYPE_ARRAY:
			if a.size() != b.size():
				return false
			for i in a.size():
				if not same(a[i], b[i]):
					return false
			return true
	return a == b


# Where two parsed values differ, PATHS paths at most ("players_data[0].items (250 -> 249)").
static func paths(a, b) -> Array:
	var found := RunParts.changed_paths(a, b, DEPTH)
	if found.empty():
		found = ["(deeper than %d levels)" % DEPTH]
	if found.size() > PATHS:
		var more := found.size() - PATHS
		found = found.slice(0, PATHS - 1)
		found.append("+%d more" % more)
	return found


# Weapons and items of data that its game drops when deserializing it: {my_id: count} ({} when
# every one loads). A save from a game with DLCs or other mods needs them here too.
static func dropped(data: Dictionary) -> Dictionary:
	var raw = parsed(data)
	if typeof(raw) != TYPE_DICTIONARY or typeof(raw.get("players_data")) != TYPE_ARRAY:
		return {}
	var state: Dictionary = ProgressDataLoaderV3.new().deserialize_run_state(raw.duplicate(true))
	var players = state.get("players_data")
	var lost := {}
	for p in raw.players_data.size():
		var player = raw.players_data[p]
		if typeof(player) != TYPE_DICTIONARY:
			continue
		for field in GEAR:
			for entry in player.get(field, []):
				if typeof(entry) == TYPE_DICTIONARY:
					lost[entry.get("my_id")] = lost.get(entry.get("my_id"), 0) + 1
			if typeof(players) == TYPE_ARRAY and p < players.size() and players[p] is Object:
				for element in players[p].get(field):
					lost[element.my_id] = lost.get(element.my_id, 0) - 1
	for my_id in lost.keys():
		if lost[my_id] == 0:
			lost.erase(my_id)
	return lost
