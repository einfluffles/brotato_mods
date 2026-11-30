extends Reference
# The run state's way from the host's serializer to a client's deserializer, one function per
# stage, so that a later change replaces one stage and not the code around it
# (docs/implementation.md, "Run state pipeline").
#
# Host (RunCache.update, pack_all): split(data) -> per part whose hash changed compact(key, part)
#   (gear and shop entries by id, RunGearIds) -> encode(key, part) -> id(part_hash, encoded);
#   entry() keeps the result as the host sends it. RunSender makes a patch of it per peer.
# Client (RunStore._raw, state_for): decode(size, data) -> expand(key, raw) -> join(parts).
#   RunStore.state_for joins only the players whose parts changed (RunParts.put_back and
#   RunParts.merge, join's pieces) and keeps the others.

const FiniteJson := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/finite_json.gd")
const RunDiff := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_diff.gd")
const RunGearIds := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_gear_ids.gd")
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
# Arrays and objects nested in a received text, at most: JSON.parse has no limit of its own and
# overflows the stack on deep enough input. Real parts nest under 10 levels, patches under 40.
const MAX_TEXT_DEPTH := 256
const DEPTH_STEP := 8  # levels one pass of within_depth removes
const MAX_ANNOUNCE := 1024  # base checks in one run (RunSender); a client ignores more
const HOST_GEAR_IDS := "bt_host_gear_ids"  # Engine meta: the host's RunGearIds


# RunStateCodec.serialize()'s dictionary in parts, in order (RunParts.split).
static func split(data: Dictionary) -> Dictionary:
	return RunParts.split(data)


# The host's RunGearIds, one per game (RunSender.reset clears it per session): RunCache compacts
# with it, RunSender announces its base checks.
static func host_gear_ids():
	if not Engine.has_meta(HOST_GEAR_IDS):
		Engine.set_meta(HOST_GEAR_IDS, RunGearIds.new())
	return Engine.get_meta(HOST_GEAR_IDS)


# A part as it travels, before its text is printed: the entries of "g<N>" and "s" by id
# (RunGearIds.compact_part, full_ids: those in full), other parts as they are. gear_ids null: the
# part itself. Shares data with part: read only.
static func compact(key: String, part, gear_ids = null, full_ids := {}):
	if gear_ids == null:
		return part
	return gear_ids.compact_part(key, part, full_ids)


# The part as text: what its id measures and what is compressed. key: the part's name in the
# warning paths of FiniteJson ("" in none).
static func encode(key: String, part) -> String:
	return FiniteJson.to_text(part, key)


# A part's id: [hash(part), length of its encoded text]. Ids are compared, never the content.
static func id(part_hash: int, encoded: String) -> Array:
	return [part_hash, encoded.length()]


# A part as the host keeps it: {hash, id, size, data, text} (encoded and compressed once; text:
# its encode() when already done).
static func entry(part, part_hash: int, text := "") -> Dictionary:
	if text == "":
		text = encode("", part)
	var packed := RunStateCodec.pack(text)
	return {
		"hash": part_hash,
		"id": id(part_hash, text),
		"size": packed.size,
		"data": packed.data,
		"text": text,
	}


# Every part of data in the wire format (RunParts' header) with the base checks of the ids it
# names: what a client with nothing needs. gear_ids null: the host's.
static func pack_all(data: Dictionary, gear_ids = null) -> Dictionary:
	if gear_ids == null:
		gear_ids = host_gear_ids()
	var parts := split(data)
	var run := {"ids": {}, "parts": {}, "bases": {}}
	for key in parts:
		var part = compact(key, parts[key], gear_ids)
		var packed := entry(part, hash(parts[key]), encode(key, part))
		run.ids[key] = packed.id
		run.parts[key] = {"size": packed.size, "data": packed.data}
		for my_id in RunGearIds.ids_in(key, part):
			run.bases[my_id] = gear_ids.base_check(my_id)
	return run


# A stored part's or a patch's value: [value, ""], or [null, why] when it cannot be read. The text
# is not parsed when it nests deeper than MAX_TEXT_DEPTH.
static func decode(size: int, data: PoolByteArray) -> Array:
	var text := data.decompress(size, File.COMPRESSION_ZSTD).get_string_from_utf8()
	if not within_depth(text):
		return [null, "nested deeper than %d levels, or brackets that do not pair" % MAX_TEXT_DEPTH]
	var result := JSON.parse(text)
	if result.error != OK:
		return [
			null,
			"%s (JSON error %d at line %d)" % [result.error_string, result.error, result.error_line],
		]
	return [result.result, ""]


# Whether JSON text nests at most depth arrays and objects (outside strings; depth rounded up to a
# multiple of DEPTH_STEP) and its brackets pair. Native string work only, no loop over the text:
# escapes out, strings out (left a quote with no partner: JSON.parse fails there anyway), all
# but brackets out, then each pass removes every bracket group at most DEPTH_STEP levels deep. A
# run of more opening brackets than the passes left can remove is refused at once.
static func within_depth(text: String, depth := MAX_TEXT_DEPTH) -> bool:
	var rest := text.replace("\\\\", "").replace("\\\"", "")
	rest = _regex("\"[^\"]*\"").sub(rest, "", true)
	rest = _regex("[^\\[\\]{}]+").sub(rest, "", true)
	rest = rest.replace("{", "[").replace("}", "]")
	var groups := _regex(_groups(DEPTH_STEP))
	var passes := int(ceil(float(depth) / DEPTH_STEP))
	for i in passes:
		if rest.empty():
			return true
		if rest.find(repeated("[", (passes - i) * DEPTH_STEP + 1)) >= 0:
			return false
		rest = groups.sub(rest, "", true)
	return rest.empty()


# text count times (Godot 3's String has no repeat()).
static func repeated(text: String, count: int) -> String:
	var result := ""
	var piece := text
	while count > 0:
		if count & 1:
			result += piece
		piece += piece
		count >>= 1
	return result


static func _regex(pattern: String) -> RegEx:
	var regex := RegEx.new()
	regex.compile(pattern)
	return regex


# A pattern for a bracket group at most levels deep ("[]", "[[][]]", ...), possessive: no
# backtracking.
static func _groups(levels: int) -> String:
	var pattern := "\\[\\]"
	for _i in levels - 1:
		pattern = "\\[(?:%s)*+\\]" % pattern
	return pattern


# A decoded part as split() made it: {"value": the part or null, "need": ids gear_ids cannot
# expand, "error": "" or why it is malformed} (RunGearIds.expand_part). gear_ids null: the part
# itself.
static func expand(key: String, raw, gear_ids = null) -> Dictionary:
	if gear_ids == null:
		return {"value": raw, "need": [], "error": ""}
	return gear_ids.expand_part(key, raw)


# expand() of raw, the patched copy of a part whose expansion is base_value: only the entries patch
# touched are expanded, everything else is shared with base_value (read only, as all a client
# keeps). value is null as well when patch is not a dictionary patch of the shape this follows:
# then expand raw whole.
static func expand_patched(key: String, base_value, raw, patch, gear_ids) -> Dictionary:
	var result := {"value": null, "need": [], "error": ""}
	if gear_ids == null or not RunGearIds.has_entries(key):
		result.value = raw
		return result
	if typeof(patch) == TYPE_NIL:
		result.value = base_value
		return result
	if typeof(base_value) != TYPE_DICTIONARY or typeof(raw) != TYPE_DICTIONARY:
		return result
	if typeof(RunDiff.top_keys(patch)) != TYPE_ARRAY:
		return result
	var shop := key == RunGearIds.SHOP
	var lists: Array = RunGearIds.SHOP_FIELDS if shop else RunGearIds.GEAR_FIELDS
	var level := 0 if shop else -1
	var changes: Dictionary = patch[1]
	var value := {}
	for field in raw:
		var made := [false, null]
		var old = base_value.get(field)
		if not changes.has(field):
			made = [base_value.has(field), old]
		elif field in lists and typeof(raw[field]) == TYPE_ARRAY:
			made = _list(key, field, old, raw[field], changes[field], level, gear_ids, result)
		else:
			var expanded: Dictionary = gear_ids.expand_part(key, {field: raw[field]})
			made = _taken(expanded, result, field)
		if not made[0]:
			result.value = null
			return result
		value[field] = made[1]
	result.value = value
	return result


# [true, the expansion of new (a list of field, patched by node from the list whose expansion is
# old)], or [false, null]. level: the shop's per-player lists (0) or one player's [item, value]
# lists (1); -1: a gear list of items.
static func _list(
	key: String, field: String, old, new: Array, node, level: int, gear_ids, result: Dictionary
) -> Array:
	if typeof(old) != TYPE_ARRAY or typeof(node) != TYPE_ARRAY or node.empty():
		return [false, null]
	match node[0]:
		RunDiff.SET:
			return _elements(key, field, new, level, gear_ids, result)
		RunDiff.SPLICE:
			if node.size() != 4 or typeof(node[3]) != TYPE_ARRAY:
				return [false, null]
			var start := int(node[1])
			var deleted := int(node[2])
			var count: int = node[3].size()
			if start < 0 or start + deleted > old.size():
				return [false, null]
			if old.size() - deleted + count != new.size():
				return [false, null]
			var inserted := []
			for i in count:
				inserted.append(new[start + i])
			var made := _elements(key, field, inserted, level, gear_ids, result)
			if not made[0]:
				return made
			var list := []
			for i in start:
				list.append(old[i])
			list.append_array(made[1])
			for i in range(start + deleted, old.size()):
				list.append(old[i])
			return [true, list]
		RunDiff.ELEMENTS:
			return _elements_patched(key, field, old, new, node, level, gear_ids, result)
	return [false, null]


static func _elements_patched(
	key: String, field: String, old: Array, new: Array, node: Array, level: int, gear_ids,
	result: Dictionary
) -> Array:
	if node.size() != 2 or typeof(node[1]) != TYPE_ARRAY or old.size() != new.size():
		return [false, null]
	var list := old.duplicate()
	var indices := []
	var elements := []
	for pair in node[1]:
		if typeof(pair) != TYPE_ARRAY or pair.size() != 2:
			return [false, null]
		var i := int(pair[0])
		if i < 0 or i >= new.size():
			return [false, null]
		if level == 0 and typeof(new[i]) == TYPE_ARRAY:
			var made := _list(key, field, old[i], new[i], pair[1], 1, gear_ids, result)
			if not made[0]:
				return made
			list[i] = made[1]
		else:
			indices.append(i)
			elements.append(new[i])
	var made := _elements(key, field, elements, level, gear_ids, result)
	if not made[0]:
		return made
	for j in indices.size():
		list[indices[j]] = made[1][j]
	return [true, list]


# [true, elements expanded], or [false, null]: elements of a list at level (see _list), through
# RunGearIds.expand_part with them as the part's only field.
static func _elements(
	key: String, field: String, elements: Array, level: int, gear_ids, result: Dictionary
) -> Array:
	var list = [elements] if level == 1 else elements
	var made := _taken(gear_ids.expand_part(key, {field: list}), result, field)
	if made[0] and level == 1:
		made[1] = made[1][0]
	return made


static func _taken(expanded: Dictionary, result: Dictionary, field: String) -> Array:
	result.need.append_array(expanded.need)
	if expanded.error != "" and result.error == "":
		result.error = expanded.error
	if expanded.value == null:
		return [false, null]
	return [true, expanded.value[field]]


# The run state dictionary from its parts (RunParts.join; {} when "c" or a part of its own is
# missing).
static func join(parts: Dictionary) -> Dictionary:
	return RunParts.join(parts)
