extends Reference
# The run state's way from the host's serializer to a client's deserializer, one function per
# stage, so that a later change replaces one stage and not the code around it
# (docs/implementation.md, "Run state pipeline"). Every stage is today's behaviour; compact and
# expand pass the part through unchanged.
#
# Host (RunCache.update, pack_all): split(data) -> per part compact(key, part) -> encode(key,
#   part) -> id(part_hash, encoded); entry() keeps the result as the host sends it.
# Client (RunStore._raw, state_for): decode(size, data) -> expand(key, raw) -> join(parts).
#   RunStore.state_for joins only the players whose parts changed (RunParts.put_back and
#   RunParts.merge, join's pieces) and keeps the others.

const FiniteJson := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/finite_json.gd")
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)


# RunStateCodec.serialize()'s dictionary in parts, in order (RunParts.split).
static func split(data: Dictionary) -> Dictionary:
	return RunParts.split(data)


# A part as it travels, before its hash is taken. Today the part itself.
static func compact(_key: String, part):
	return part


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


# Every part of data in the wire format (RunParts' header): what a client with nothing needs.
static func pack_all(data: Dictionary) -> Dictionary:
	var parts := split(data)
	var run := {"ids": {}, "parts": {}}
	for key in parts:
		var part = compact(key, parts[key])
		var packed := entry(part, hash(part), encode(key, part))
		run.ids[key] = packed.id
		run.parts[key] = {"size": packed.size, "data": packed.data}
	return run


# A stored part's value: [value, ""], or [null, why] when it cannot be read.
static func decode(size: int, data: PoolByteArray) -> Array:
	var text: PoolByteArray = data.decompress(size, File.COMPRESSION_ZSTD)
	var result := JSON.parse(text.get_string_from_utf8())
	if result.error != OK:
		return [
			null,
			"%s (JSON error %d at line %d)" % [result.error_string, result.error, result.error_line],
		]
	return [result.result, ""]


# A decoded part as split() made it. Today the part itself.
static func expand(_key: String, raw):
	return raw


# The run state dictionary from its parts (RunParts.join; {} when "c" or a part of its own is
# missing).
static func join(parts: Dictionary) -> Dictionary:
	return RunParts.join(parts)
