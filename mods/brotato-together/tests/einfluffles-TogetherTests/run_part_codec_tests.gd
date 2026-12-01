extends Reference
# Suite run_part_codec: run parts as FiniteJson text and as bin_keys (sync/run_part_codec.gd) on
# the fixture run (run_fixture.gd: both DLCs, a cursed and a mutated item, a weapon with
# dmg_dealt_last_wave, another mod's item). Every part through the codec, joined, deserialized by
# the game and serialized again equals the JSON path under the oracle (run_oracle.gd), in both
# formats; raw var2bytes without key_shape leaves the int keys the game's reader compares with a
# String; NaN and inf survive bin_keys; malformed input decodes to null.
#
# The game's deserializer is never run on raw var2bytes data here: in this debug build it stops
# with a script error (a String compared with an int in PlayerRunData._deserialize_effects), and
# tools/check.sh fails on any. A release build (the game's engine) reads it without an error and
# gets wrong effects: there the oracle check of raw data runs too and must find a mismatch.

const RunPartCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_part_codec.gd"
)
const RunPipeline := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd")
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const RunFixture := preload("res://mods-unpacked/einfluffles-TogetherTests/run_fixture.gd")
const JsonDepth := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/json_depth.gd")
const JSON_FORMAT: int = RunPartCodec.Format.JSON
const BIN_KEYS: int = RunPartCodec.Format.BIN_KEYS
const FORMATS := {"json": JSON_FORMAT, "bin_keys": BIN_KEYS}
const TIMED := 5  # runs per timing (the median is printed)
const DEPTH := 2000

var _t: Node = null
var _fixture = RunFixture.new()


func _init(test_mod: Node) -> void:
	_t = test_mod


func run(_together: Node):
	_fixture.setup(_t)
	var data := RunStateCodec.serialize()
	_test_oracle(data, "fixture run")
	_test_raw(data)
	_test_bytes(data)
	_test_host_unchanged(data)
	_test_survey(data)
	_test_non_finite(data)
	_measure(data)
	_test_deserialized_host()
	_fixture.teardown()
	_test_malformed()


# Every part through the codec in each format, joined, deserialized and serialized again: the JSON
# path's result (the oracle's expected) in both.
func _test_oracle(data: Dictionary, what: String) -> void:
	var parts := RunPipeline.split(data)
	for name in FORMATS:
		var decoded := _round_trip(parts, FORMATS[name])
		var state := RunStateCodec.deserialize(RunPipeline.join(decoded))
		var paths := RunOracle.mismatch(data, state) if not state.empty() else ["(no state)"]
		_t._check(
			decoded.size() == parts.size() and paths.empty(),
			(
				"%s, %s: deserialized and serialized again equals the JSON path %s"
				% [what, name, paths]
			)
		)


# Raw var2bytes (no key_shape) keeps a player's int keys, which the game's reader compares with
# a String; bin_keys gives every one of them a String. In a release build the oracle check runs on
# the raw data too and must fail.
func _test_raw(data: Dictionary) -> void:
	var parts := RunPipeline.split(data)
	var raw := {}
	for key in parts:
		raw[key] = bytes2var(var2bytes(parts[key]), false)
	var shaped := _round_trip(parts, BIN_KEYS)
	var raw_keys := _int_keys(RunPipeline.join(raw))
	_t._check(
		not raw_keys.empty(),
		(
			"raw var2bytes: int keys where the game reads Strings (%d, e.g. %s)"
			% [raw_keys.size(), raw_keys.slice(0, 1)]
		)
	)
	var shaped_keys := _int_keys(RunPipeline.join(shaped))
	_t._check(shaped_keys.empty(), "bin_keys: only String keys there %s" % [shaped_keys])
	var players: Array = data.players_data
	_t._check(
		players[0].effects.size() > 100 and not players[0].active_sets.empty(),
		"fixture: a player's effects and active_sets have keys to shape"
	)
	if OS.is_debug_build():
		print("  info: raw var2bytes through the game's deserializer: release builds only")
		return
	var state := RunStateCodec.deserialize(RunPipeline.join(raw))
	var paths := RunOracle.mismatch(data, state) if not state.empty() else ["(no state)"]
	_t._check(not paths.empty(), "raw var2bytes: the oracle finds wrong effects %s" % [paths])


# bin_keys bytes are stable: a decoded part encodes to the same bytes (what the part ids, the
# patch check and RunCache's unchanged check rely on), and they are what the pipeline sends.
func _test_bytes(data: Dictionary) -> void:
	var parts := RunPipeline.split(data)
	var stable := []
	var sent := []
	for key in parts:
		var bytes := RunPartCodec.to_bytes(parts[key], BIN_KEYS, key)
		var again := RunPartCodec.to_bytes(RunPartCodec.from_bytes(bytes)[0], BIN_KEYS, key)
		if again == bytes:
			stable.append(key)
		if bytes == RunPipeline.encode(key, RunPipeline.shape(parts[key])):
			sent.append(key)
	_t._check(stable.size() == parts.size(), "bin_keys: decoded parts encode to the same bytes")
	_t._check(sent.size() == parts.size(), "bin_keys: the bytes RunPipeline.encode sends")
	var payload := RunPartCodec.encode(parts.c, JSON_FORMAT, "c")
	_t._check(
		(
			RunStateCodec.is_payload(payload)
			and RunPartCodec.decode(payload, JSON_FORMAT)[0] is Dictionary
		),
		"json: a payload of RunStateCodec.pack's shape"
	)


# key_shape copies what it changes: the host's data keeps its int keys.
func _test_host_unchanged(data: Dictionary) -> void:
	var before := _int_keys(data).size()
	var shaped = RunPartCodec.key_shape(data)
	var parts := RunPipeline.split(data)
	var sizes := 0
	for key in parts:
		sizes += RunPartCodec.encode(parts[key], BIN_KEYS, key).size
	_t._check(
		sizes > 0 and before > 0 and _int_keys(data).size() == before and _int_keys(shaped).empty(),
		"key_shape: the host's data keeps its int keys (%d)" % before
	)
	var item := {"my_id": "x", "effects": [{"key": "stat"}]}
	_t._check(RunPartCodec.key_shape(item) == item, "key_shape: an item's effects list untouched")
	var player := {"effects": {1: {2: [{3: 4}]}}, "active_sets": {5: 1}, "gold": 3}
	var shaped_player: Dictionary = RunPartCodec.key_shape(player)
	_t._check(
		(
			shaped_player.effects.has("1")
			and shaped_player.effects["1"].has("2")
			and shaped_player.effects["1"]["2"][0].has("3")
			and shaped_player.active_sets.has("5")
			and typeof(shaped_player.gold) == TYPE_INT
			and player.effects.has(1)
		),
		"key_shape: nested keys as Strings, values keep their types"
	)
	# Another mod's top-level "effects" in a run state: its players are still shaped.
	var odd_state := {"effects": {7: 1}, "players_data": [player.duplicate(true)]}
	var shaped_state: Dictionary = RunPartCodec.key_shape(odd_state)
	_t._check(
		shaped_state.players_data[0].effects.has("1") and shaped_state.effects.has(7),
		"key_shape: a run state with a top-level effects still shapes its players"
	)


# The fixture has nothing JSON would change beyond what key_shape handles; a Vector2, a pool
# array and an int key outside a player's effects are found and logged once.
func _test_survey(data: Dictionary) -> void:
	var found := RunPartCodec.survey(RunPartCodec.key_shape(data))
	_t._check(found.empty(), "survey: nothing on the fixture run %s" % [found])
	var odd := {
		"players_data": [{"effects": {1: 2}, "active_sets": {}, "spot": Vector2(1, 2)}],
		"waves": {3: [PoolIntArray([1])]},
		"tracked_item_effects": [{4: 1}],  # the game casts these keys
	}
	found = RunPartCodec.survey(RunPartCodec.key_shape(odd), "run")
	var want := [
		"run.players_data[].spot (Vector2)", "run.waves (int keys)", "run.waves.*[] (PoolIntArray)"
	]
	var all_found := found.size() == want.size()
	for path in want:
		all_found = all_found and path in found
	_t._check(all_found, "survey: finds a Vector2, an int key and a pool array %s" % [found])
	var was_on := RunPartCodec.survey_on()
	RunPartCodec.set_survey(true)
	var first := RunPartCodec.encode(odd, BIN_KEYS, "x")
	var logged: Dictionary = Engine.get_meta(RunPartCodec.SURVEY_META).logged
	var count := logged.size()
	var second := RunPartCodec.encode(odd, BIN_KEYS, "x")
	_t._check(
		count >= 3 and logged.size() == count and first.data == second.data,
		"survey: each path logged once"
	)
	RunPartCodec.set_survey(was_on)
	_t._check(RunPartCodec.survey_on() == was_on, "survey: off again")


# NaN and inf: bin_keys carries them and the game keeps a NaN xp; JSON sends 0.
func _test_non_finite(data: Dictionary) -> void:
	var host: Dictionary = data.duplicate()
	var players: Array = host.players_data.duplicate()
	players[0] = players[0].duplicate()
	players[0]["current_xp"] = NAN
	host["players_data"] = players
	host["bt_codec_inf"] = [INF, -INF, NAN]
	var parts := RunPipeline.split(host)
	var decoded := _round_trip(parts, BIN_KEYS)
	var values = decoded.c.get("bt_codec_inf", [])
	_t._check(
		(
			is_nan(decoded.p0.current_xp)
			and values.size() == 3
			and is_inf(values[0])
			and values[0] > 0
			and is_inf(values[1])
			and values[1] < 0
			and is_nan(values[2])
		),
		"bin_keys: NaN, inf and -inf survive"
	)
	var state := RunStateCodec.deserialize(RunPipeline.join(decoded))
	var player = state.get("players_data", [null])[0]
	_t._check(player is Object and is_nan(player.current_xp), "bin_keys: the game keeps a NaN xp")
	var json := _round_trip(parts, JSON_FORMAT)
	_t._check(
		json.p0.current_xp == 0.0 and json.c.bt_codec_inf == [0.0, 0.0, 0.0],
		"json: NaN and inf arrive as 0 (FiniteJson)"
	)


# A run state the game deserialized keeps int keys next to the string keys of active_sets
# (PlayerRunData.deserialize): key_shape merges them as JSON does.
func _test_deserialized_host() -> void:
	var state := RunStateCodec.deserialize(RunOracle.parsed(RunStateCodec.serialize()))
	RunStateCodec.apply(state)
	_test_oracle(RunStateCodec.serialize(), "run state deserialized by the host")


# Sizes and times of both formats on the fixture run (info only): host encode (key_shape or
# FiniteJson, bytes, zstd) and client decode (decompress, parse) over all parts.
func _measure(data: Dictionary) -> void:
	var parts := RunPipeline.split(data)
	for name in FORMATS:
		var format: int = FORMATS[name]
		var encode_usec := []
		var decode_usec := []
		var raw := 0
		var packed := 0
		for _i in TIMED:
			var payloads := {}
			var started := OS.get_ticks_usec()
			for key in parts:
				payloads[key] = RunPartCodec.encode(parts[key], format, key)
			encode_usec.append(OS.get_ticks_usec() - started)
			var values := {}
			started = OS.get_ticks_usec()
			for key in payloads:
				values[key] = RunPartCodec.decode(payloads[key], format)[0]
			decode_usec.append(OS.get_ticks_usec() - started)
			raw = 0
			packed = 0
			for key in payloads:
				raw += payloads[key].size
				packed += payloads[key].data.size()
		print(
			(
				(
					"  info: %s, fixture run (%d parts): %.1f KB raw, %.1f KB zstd, host encode %.2f ms,"
					+ " client decode %.2f ms (median of %d)"
				)
				% [
					name,
					parts.size(),
					raw / 1024.0,
					packed / 1024.0,
					_median(encode_usec) / 1000.0,
					_median(decode_usec) / 1000.0,
					TIMED,
				]
			)
		)


# Malformed input: null, never a script error (tools/check.sh fails on one).
func _test_malformed() -> void:
	var sample := var2bytes({"a": [1, 2.5, "x"], "b": {"c": null}})
	var text := JSON.print({"a": [1, 2.5, "x"]}).to_utf8()
	var random := PoolByteArray()
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	for _i in 256:
		random.append(rng.randi() % 256)
	var huge_array := var2bytes([]).subarray(0, 3)  # an array's header
	huge_array.append_array(PoolByteArray([255, 255, 255, 127]))  # 2^31 - 1 elements, none there
	var huge_string := var2bytes("x").subarray(0, 3)
	huge_string.append_array(PoolByteArray([255, 255, 255, 127]))  # 2^31 - 1 bytes, none there
	var nested := PoolByteArray()
	var level := var2bytes([null]).subarray(0, 7)  # an array's header, one element
	for _i in DEPTH:
		nested.append_array(level)
	nested.append_array(var2bytes(null))
	var bin_cases := {
		"valid bytes cut in half": sample.subarray(0, 11),
		"256 random bytes": random,
		"an array claiming 2^31 - 1 elements": huge_array,
		"a string claiming 2^31 - 1 bytes": huge_string,
		"arrays nested %d deep" % DEPTH: nested,
		"an object in full": var2bytes(Reference.new(), true),
		"an object as its id": var2bytes(Reference.new()),
		"a String (a release build's error text)": var2bytes("Not enough bytes"),
		"an int": var2bytes(3),
		"JSON text": text,
		"nothing": PoolByteArray(),
	}
	for what in bin_cases:
		_t._check(_refused(RunPartCodec.from_bytes(bin_cases[what])), "bin_keys: %s is null" % what)
	_t._check(
		RunPartCodec.from_bytes(sample)[0] is Dictionary, "bin_keys: the sample itself decodes"
	)
	var json_cases := {
		"text cut in half": text.subarray(0, text.size() / 2 - 1),
		"256 random bytes": random,
		"a JSON string": JSON.print("text").to_utf8(),
		"bin_keys bytes": sample,
		"arrays nested %d deep" % DEPTH: JsonDepth.repeated("[", DEPTH).to_utf8(),
	}
	for what in json_cases:
		_t._check(
			_refused(RunPartCodec.from_bytes(json_cases[what], JSON_FORMAT)),
			"json: %s is null" % what
		)
	_test_payloads(sample, random)


func _test_payloads(sample: PoolByteArray, random: PoolByteArray) -> void:
	var good := RunPartCodec.pack(sample)
	var oversized := RunPartCodec.pack(sample)
	oversized.size = RunPartCodec.MAX_SIZE + 1
	var bigger := RunPartCodec.pack(sample)
	bigger.size = sample.size() + 1
	var cut := RunPartCodec.pack(sample)
	cut.data = cut.data.subarray(0, cut.data.size() / 2)
	var cases := {
		"a size over MAX_SIZE": oversized,
		"a size larger than the data": bigger,
		"compressed data cut in half": cut,
		"random data": {"size": 64, "data": random},
		"zstd of random bytes": RunPartCodec.pack(random),
		"no size": {"data": good.data},
		"a size of 0": {"size": 0, "data": good.data},
		"a float size": {"size": float(good.size), "data": good.data},
		"data as an Array": {"size": good.size, "data": Array(good.data)},
		"an Array": [good.size, good.data],
		"null": null,
	}
	for what in cases:
		_t._check(_refused(RunPartCodec.decode(cases[what])), "payload: %s is null" % what)
	_t._check(RunPartCodec.decode(good)[0] is Dictionary, "payload: the sample itself decodes")


func _round_trip(parts: Dictionary, format: int) -> Dictionary:
	var decoded := {}
	for key in parts:
		var value = RunPartCodec.decode(RunPartCodec.encode(parts[key], format, key), format)[0]
		if value != null:
			decoded[key] = value
	return decoded


# Paths of the non-String keys of the players' effects (nested too) and active_sets in a run
# state: the keys PlayerRunData.deserialize reads as Strings.
static func _int_keys(data: Dictionary) -> Array:
	var found := []
	var players = data.get("players_data", [])
	for p in players.size():
		if typeof(players[p]) != TYPE_DICTIONARY:
			continue
		for field in RunPartCodec.SHAPED_FIELDS:
			_collect(players[p].get(field, {}), "p%d.%s" % [p, field], found)
	return found


static func _collect(value, path: String, found: Array) -> void:
	if typeof(value) == TYPE_DICTIONARY:
		for key in value:
			if typeof(key) != TYPE_STRING:
				found.append("%s.%s" % [path, key])
			_collect(value[key], "%s.%s" % [path, key], found)
	elif typeof(value) == TYPE_ARRAY:
		for item in value:
			_collect(item, path + "[]", found)


# [null, why] with a reason.
static func _refused(result: Array) -> bool:
	return typeof(result[0]) == TYPE_NIL and result[1] != ""


static func _median(values: Array) -> int:
	values.sort()
	return values[values.size() / 2]
