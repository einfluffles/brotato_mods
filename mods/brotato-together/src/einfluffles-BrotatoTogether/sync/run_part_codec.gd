extends Reference
# A run part (RunParts.split's parts, or any other plain value of the run state) as bytes and
# back, in one of two formats (docs/implementation.md, "Part encodings"):
#   JSON:     FiniteJson.to_text (NaN and inf as 0), UTF-8, zstd; JSON.parse. Protocol 37's wire
#             format, kept for comparisons (tests).
#   BIN_KEYS: var2bytes(key_shape(part)), zstd; decoded with objects off. Ints stay ints, floats
#             keep every digit, NaN and inf stay what they are. The wire format since protocol 38.
# Both compress with zstd at the engine's defaults (its settings are read at startup only).
#
# key_shape: var2bytes keeps dictionary keys as they are, and the game's deserializer reads a
# player's effects by String keys (PlayerRunData._deserialize_effects: `key is String`, then
# `"extra_enemies_next_wave" == key`). With the host's int keys a debug build stops there with a
# script error, and the game's release build reads every effect under the previous key's hash
# (silently wrong effects). So a player's effects (and the dictionaries nested in them) and its
# active_sets get string keys, as JSON gives them; everything else keeps its types. Every other
# place the game reads a run state either has string keys already (items, weapons, effects'
# own dictionaries) or casts its keys (tracked_item_effects: Utils.convert_dictionary_to_hash;
# time_shifter_wave_mapping: int(wave)).
#
# What decode guarantees: no script error, nothing instantiated, the size capped, a bounded depth.
# The declared size is capped (MAX_SIZE), objects are off (an object comes back as an
# EncodedObjectAsID at most, never instantiated), and only a Dictionary or an Array is a value.
# BIN_KEYS stops at the engine's 1024 levels of nesting, JSON text past JsonDepth.MAX_DEPTH is not
# parsed (JSON.parse has no limit and overflows the stack).
# Not guaranteed, in either format: time. Dictionary keys that collide in their hash make the
# engine's decoders quadratic (625 KB of them: 3 s). Every message from the host goes through the
# same decoder (Protocol.decode, up to Steam's 512 KB per message), so a hostile host can stall a
# client that way already. MAX_SIZE (half of the JSON parts' 8 MB) bounds a part at 8 times a
# message's bytes; an accepted risk (docs/implementation.md, "bin_keys on the wire").
# bytes2var itself is not used on received bytes: on bad bytes it is a script error that ends the
# calling function in a debug build and returns the error message as a String in the game's
# release build. StreamPeerBuffer.get_var runs the same decoder and returns null in both.
#
# Survey (off by default, set_survey): on encode in BIN_KEYS, logs each place of the host's data
# that JSON would have changed and bin_keys does not: a non-string dictionary key outside the
# places key_shape knows and those the game casts (CAST_KEYS), a value of a type JSON lacks
# (Vector2, an Object, a pool array, ...).
# For a new mod's data (bin_keys sends it as the host has it).

enum Format { JSON, BIN_KEYS }

const FiniteJson := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/finite_json.gd")
const JsonDepth := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/json_depth.gd")
const LOG_NAME := "einfluffles-BrotatoTogether:RunPartCodec"
# Uncompressed bytes of a part or patch: 6 times a late run's largest part in full (a player's
# gear, 288 items: 660 KB), about the items today's 8 MB of JSON text held once gear goes by id.
const MAX_SIZE := 4 * 1024 * 1024
# Engine meta: {on, logged {path: true}}; paths are logged once per game, at most MAX_SURVEY_PATHS.
const SURVEY_META := "bt_run_part_survey"
const MAX_SURVEY_PATHS := 256
const SHAPED_FIELDS := ["effects", "active_sets"]  # a player's int-keyed dictionaries
# Survey paths (their ends) whose int keys the game casts itself (RunData.resume_from_state).
const CAST_KEYS := ["tracked_item_effects[]", "time_shifter_wave_mapping"]
# Types a JSON text has: what JSON.parse gives (ints only from bin_keys, where they stay).
const JSON_TYPES := [
	TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_REAL, TYPE_STRING, TYPE_ARRAY, TYPE_DICTIONARY
]


# part as it travels: {"size": uncompressed bytes, "data": zstd of them} (RunStateCodec.pack's
# shape). key: the part's name, for the warnings of FiniteJson and of the survey.
static func encode(part, format: int = Format.BIN_KEYS, key := "") -> Dictionary:
	return pack(to_bytes(part, format, key))


# part's uncompressed bytes: what a part id measures ([hash(bytes), bytes.size()]) and what a host
# compares to tell an unchanged part. shaped: part is key_shape's result already.
static func to_bytes(
	part, format: int = Format.BIN_KEYS, key := "", shaped := false
) -> PoolByteArray:
	if format == Format.JSON:
		return FiniteJson.to_text(part, key).to_utf8()
	if not shaped:
		part = key_shape(part)
	if survey_on():
		report(survey(part, key))
	return var2bytes(part)


static func pack(bytes: PoolByteArray) -> Dictionary:
	return {"size": bytes.size(), "data": bytes.compress(File.COMPRESSION_ZSTD)}


# A received part's value: [a Dictionary or an Array, ""], or [null, why] when payload is not one
# of encode's in that format: not {size, data}, a size over MAX_SIZE, data that does not
# decompress to it, bytes that do not decode, or a value of another type.
static func decode(payload, format: int = Format.BIN_KEYS) -> Array:
	if not is_payload(payload):
		return [null, "not a part of at most %d bytes" % MAX_SIZE]
	var bytes: PoolByteArray = payload.data.decompress(payload.size, File.COMPRESSION_ZSTD)
	if bytes.size() != payload.size:
		return [null, "does not decompress to its size"]
	return from_bytes(bytes, format)


# {size, data} with an int size from 1 to MAX_SIZE and data as bytes.
static func is_payload(payload) -> bool:
	return (
		typeof(payload) == TYPE_DICTIONARY
		and typeof(payload.get("size")) == TYPE_INT
		and typeof(payload.get("data")) == TYPE_RAW_ARRAY
		and payload.size > 0
		and payload.size <= MAX_SIZE
	)


# to_bytes' bytes back to the value: [a Dictionary or an Array, ""], or [null, why].
static func from_bytes(bytes: PoolByteArray, format: int = Format.BIN_KEYS) -> Array:
	if bytes.empty() or bytes.size() > MAX_SIZE:
		return [null, "%d bytes" % bytes.size()]
	if format == Format.JSON:
		return _from_json(bytes)
	var value = _from_binary(bytes)
	var kind := typeof(value)
	if kind != TYPE_DICTIONARY and kind != TYPE_ARRAY:
		return [null, "not decodable (got type %d)" % kind]
	return [value, ""]


static func _from_json(bytes: PoolByteArray) -> Array:
	var text := bytes.get_string_from_utf8()
	if not JsonDepth.within(text):
		return [null, "nested deeper than %d levels" % JsonDepth.MAX_DEPTH]
	var parsed := JSON.parse(text)
	if parsed.error != OK:
		return [null, "%s (JSON error %d)" % [parsed.error_string, parsed.error]]
	var kind := typeof(parsed.result)
	if kind != TYPE_DICTIONARY and kind != TYPE_ARRAY:
		return [null, "not a JSON object or array"]
	return [parsed.result, ""]


# bytes2var(bytes, false) that returns null on bad bytes in every build. get_var reads a 32-bit
# length first (StreamPeer.put_var's layout), then decodes exactly that many bytes.
static func _from_binary(bytes: PoolByteArray):
	var buffer := StreamPeerBuffer.new()
	buffer.put_32(bytes.size())
	buffer.put_data(bytes)
	buffer.seek(0)
	return buffer.get_var(false)


# value with string keys where the game's deserializer needs them: in a player's dictionary (one
# with a Dictionary "effects" or "active_sets": a "p<N>" part, or an element of a run state's
# players_data) those two fields with every key str(), nested dictionaries included. Anything
# else is value itself; copies are shallow except along the changed fields. A run state (a
# players_data Array) is checked first: another mod's top-level "effects" must not make it a player.
static func key_shape(value):
	if typeof(value) != TYPE_DICTIONARY:
		return value
	var players = value.get("players_data")
	if typeof(players) != TYPE_ARRAY:
		if not _is_player(value):
			return value
		var player: Dictionary = value.duplicate()
		for field in SHAPED_FIELDS:
			if typeof(player.get(field)) == TYPE_DICTIONARY:
				player[field] = string_keys(player[field])
		return player
	var state: Dictionary = value.duplicate()
	var shaped := []
	shaped.resize(players.size())
	for i in players.size():
		shaped[i] = key_shape(players[i])
	state["players_data"] = shaped
	return state


static func _is_player(value: Dictionary) -> bool:
	for field in SHAPED_FIELDS:
		if typeof(value.get(field)) == TYPE_DICTIONARY:
			return true
	return false


# value with every dictionary key as a String (str(), as JSON.print writes them); values keep
# their types. Containers are copied, everything else shared.
static func string_keys(value):
	var kind := typeof(value)
	if kind == TYPE_DICTIONARY:
		var out := {}
		for key in value:
			var item = value[key]
			var item_kind := typeof(item)
			if item_kind == TYPE_DICTIONARY or item_kind == TYPE_ARRAY:
				item = string_keys(item)
			out[key if typeof(key) == TYPE_STRING else str(key)] = item
		return out
	if kind == TYPE_ARRAY:
		var out := []
		out.resize(value.size())
		for i in value.size():
			var item = value[i]
			var item_kind := typeof(item)
			if item_kind == TYPE_DICTIONARY or item_kind == TYPE_ARRAY:
				item = string_keys(item)
			out[i] = item
		return out
	return value


static func set_survey(on: bool) -> void:
	if not on:
		if Engine.has_meta(SURVEY_META):
			Engine.get_meta(SURVEY_META).on = false
		return
	if not Engine.has_meta(SURVEY_META):
		Engine.set_meta(SURVEY_META, {"on": true, "logged": {}})
	Engine.get_meta(SURVEY_META).on = true


static func survey_on() -> bool:
	return Engine.has_meta(SURVEY_META) and Engine.get_meta(SURVEY_META).on


# Where value (key_shape's result) has what JSON would change and bin_keys keeps: ["path (what)"],
# one entry per path, array indices as [] and the keys under a non-string key as *.
# root: value's path ("p0").
static func survey(value, root := "") -> Array:
	var found := {}
	_walk(value, root, found)
	return found.keys()


static func _walk(value, path: String, found: Dictionary) -> void:
	var kind := typeof(value)
	if kind == TYPE_DICTIONARY:
		for key in value:
			if typeof(key) == TYPE_STRING:
				_walk(value[key], key if path == "" else "%s.%s" % [path, key], found)
			else:
				if not _casts_keys(path):
					found["%s (%s keys)" % [path, _type_name(typeof(key))]] = true
				_walk(value[key], path + ".*", found)
	elif kind == TYPE_ARRAY:
		for item in value:
			_walk(item, path + "[]", found)
	elif not kind in JSON_TYPES:
		found["%s (%s)" % [path, _type_name(kind)]] = true


static func _casts_keys(path: String) -> bool:
	for known in CAST_KEYS:
		if path == known or path.ends_with("." + known):
			return true
	return false


static func _type_name(kind: int) -> String:
	var names := {
		TYPE_INT: "int",
		TYPE_REAL: "float",
		TYPE_VECTOR2: "Vector2",
		TYPE_RECT2: "Rect2",
		TYPE_VECTOR3: "Vector3",
		TYPE_COLOR: "Color",
		TYPE_NODE_PATH: "NodePath",
		TYPE_OBJECT: "Object",
		TYPE_RAW_ARRAY: "PoolByteArray",
		TYPE_INT_ARRAY: "PoolIntArray",
		TYPE_REAL_ARRAY: "PoolRealArray",
		TYPE_STRING_ARRAY: "PoolStringArray",
		TYPE_VECTOR2_ARRAY: "PoolVector2Array",
		TYPE_COLOR_ARRAY: "PoolColorArray",
	}
	return names.get(kind, "type %d" % kind)


# Logs each of found's paths once per game (MAX_SURVEY_PATHS at most): the log keeps every line.
static func report(found: Array) -> void:
	if found.empty() or not Engine.has_meta(SURVEY_META):
		return
	var logged: Dictionary = Engine.get_meta(SURVEY_META).logged
	for path in found:
		if logged.has(path) or logged.size() >= MAX_SURVEY_PATHS:
			continue
		logged[path] = true
		ModLoaderLog.warning(
			"Run part survey: %s, which JSON would change and bin_keys keeps" % path, LOG_NAME
		)
