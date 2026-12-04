extends Reference
# The run state's way from the host's serializer to a client's deserializer, one function per
# stage, so that a later change replaces one stage and not the code around it
# (docs/implementation.md, "Run state pipeline").
#
# Host (RunCache.update, pack_all): split(data) -> per part whose hash changed compact(key, part)
#   (gear and shop entries by id, RunGearIds) -> shape(part) -> encode(key, shaped) (bin_keys,
#   RunPartCodec) -> id(bytes) (from their MD5); entry() keeps the result as the host sends it.
#   RunSender makes a patch of it per peer (patch()), from the entries' values as a client decodes
#   them.
# Client (RunStore._raw, state_for): decode(size, data) -> expand(key, raw) -> join(parts); a
#   patched part is checked against the host's bytes (check()).
#   RunStore.state_for joins only the players whose parts changed (RunParts.put_back and
#   RunParts.merge, join's pieces) and keeps the others.

const RunDiff := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_diff.gd")
const RunGearIds := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_gear_ids.gd")
const RunPartCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_part_codec.gd"
)
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const MAX_ANNOUNCE := 1024  # base checks in one run (RunSender); a client ignores more
const MAX_PLAYERS := 4  # the game's (CoopService.UI_MAX_PLAYER_COUNT)
# Parts in one run and keys a RunStore holds: c, s, t and a p and a g part per player.
const MAX_KEYS := 11
# Entries by id in one part: each expands to a whole item (about 2 KB). A late run has about 300
# per player.
const MAX_ENTRIES := 4096
const HOST_GEAR_IDS := "bt_host_gear_ids"  # Engine meta: the host's RunGearIds


# RunStateCodec.serialize()'s dictionary in parts, in order (RunParts.split).
static func split(data: Dictionary) -> Dictionary:
	return RunParts.split(data)


# The host's RunGearIds (RunSender.reset clears it per session): RunCache compacts with it,
# RunSender announces its base checks. Owned by them; the meta holds a weak reference only, so
# that no script instance outlives the game's scripts at exit.
static func host_gear_ids():
	var held = Engine.get_meta(HOST_GEAR_IDS).get_ref() if Engine.has_meta(HOST_GEAR_IDS) else null
	if held == null:
		held = RunGearIds.new()
		Engine.set_meta(HOST_GEAR_IDS, weakref(held))
	return held


# A part as it travels, before it is encoded: the entries of "g<N>" and "s" by id
# (RunGearIds.compact_part, full_ids: those in full), other parts as they are. gear_ids null: the
# part itself. Shares data with part: read only.
static func compact(key: String, part, gear_ids = null, full_ids := {}):
	if gear_ids == null:
		return part
	return gear_ids.compact_part(key, part, full_ids)


# part with string keys where the game's deserializer reads them (RunPartCodec.key_shape: a
# player's effects and active_sets). Copies only those; read only.
static func shape(part):
	return RunPartCodec.key_shape(part)


# shape()'s result as it travels (bin_keys): what its id measures and what is compressed. key: the
# part's name in the survey's paths.
static func encode(key: String, shaped) -> PoolByteArray:
	return RunPartCodec.to_bytes(shaped, key, true)


# A part's id: [63 bits of the MD5 of the bytes sent, their size]. Ids are compared, never the
# content. Not hash(bytes): it is linear, an int that moves by a multiple of 8447 keeps it.
static func id(bytes: PoolByteArray) -> Array:
	return id_of(md5(bytes), bytes.size())


# id() from the bytes' MD5 (sum) and size.
static func id_of(sum: PoolByteArray, size: int) -> Array:
	var buffer := StreamPeerBuffer.new()
	buffer.data_array = sum
	return [buffer.get_64() & 0x7FFFFFFFFFFFFFFF, size]


# A part as the host keeps it: {hash (of the part as split() made it), id, size, data, bytes, md5}
# (encoded, hashed and compressed once; bytes: its encode() when already done).
static func entry(part, part_hash: int, bytes := PoolByteArray()) -> Dictionary:
	if bytes.empty():
		bytes = encode("", shape(part))
	var packed := RunPartCodec.pack(bytes)
	var sum := md5(bytes)
	return {
		"hash": part_hash,
		"id": id_of(sum, bytes.size()),
		"size": packed.size,
		"data": packed.data,
		"bytes": bytes,
		"md5": sum,
	}


# An entry's part as a client decodes it, decoded from its bytes once (null when they do not
# decode). The host diffs these, not what it encoded: those share containers with the game's data,
# which changes some of them in place later (RunData.elites_spawn's entries, for one).
static func value_of(entry: Dictionary):
	if not entry.has("value"):
		entry["value"] = RunPartCodec.from_bytes(entry.bytes)[0]
	return entry.value


# The patch from entry old (what the peer has) to new as it travels ({size, data, base, check,
# md5}: base old's id, check hash() of new's value, md5 that of new's bytes: a peer's variant of a
# part has the part's id, not its own), or null when its bytes are not under half of new's, or
# when diff finds the values equal although their bytes differ (then new goes whole).
static func patch(old: Dictionary, new: Dictionary):
	var before = value_of(old)
	var after = value_of(new)
	if before == null or after == null:
		return null
	var node = RunDiff.diff(before, after, RunDiff.STRICT)
	if node == null:
		return null
	var bytes := var2bytes(node)
	if bytes.size() * 2 >= new.size:
		return null
	var packed := RunPartCodec.pack(bytes)
	if not new.has("md5"):
		new["md5"] = md5(new.bytes)
	return {
		"size": packed.size,
		"data": packed.data,
		"base": old.id.duplicate(),
		"check": hash(after),
		"md5": new.md5,
	}


# "" when value (a part patched on a client) is what the host encoded: the same MD5 of its bytes
# and the same hash() of the value (the patch's check); else why not. hash() of a value is blind
# to some changes (null and false, docs/implementation.md, "Patches"); the bytes' MD5 is not.
# bytes: var2bytes(value) when known, else it is encoded here.
static func check(value, part: Dictionary, bytes = null) -> String:
	if bytes == null:
		bytes = var2bytes(value)
	if typeof(bytes) != TYPE_RAW_ARRAY:
		return "the patched part does not encode"
	return check_sum(value, part, md5(bytes))


# check() with the MD5 of value's bytes known (tree_sum); sum null: they do not encode.
static func check_sum(value, part: Dictionary, sum) -> String:
	if typeof(part.get("check")) != TYPE_INT or typeof(part.get("md5")) != TYPE_RAW_ARRAY:
		return "the patch has no check"
	if typeof(sum) != TYPE_RAW_ARRAY:
		return "the patched part does not encode"
	if sum != part.md5:
		return "the patched part's bytes are not the host's (MD5)"
	if hash(value) != part.check:
		return "the patched part does not hash as the host's"
	return ""


# A value's var2bytes in chunks (a "tree"), kept per version so that the check of a patched copy
# encodes only what its patch touched. A leaf is the PoolByteArray of a value. A container is
# {head (its type and size), kids}: a dictionary's kids {key: [key's bytes, value's tree]} in its
# order, a list's [tree per element]. tree() splits value one level (each key's or element's value
# a leaf); patched() splits a list or a dictionary in a dictionary part (a player's items, its
# effects) once a patch touches inside it. A split dictionary is fed to MD5 as one chunk, joined
# once ("joined"): hundreds of small chunks cost more than encoding it.
static func tree(value):
	match typeof(value):
		TYPE_DICTIONARY:
			var kids := {}
			for key in value:
				kids[key] = [var2bytes(key), var2bytes(value[key])]
			return {"head": _head(TYPE_DICTIONARY, value.size()), "kids": kids, "flat": true}
		TYPE_ARRAY:
			var kids := []
			for element in value:
				kids.append(var2bytes(element))
			return {"head": _head(TYPE_ARRAY, value.size()), "kids": kids}
	return var2bytes(value)


# The tree of value, patched by node from the value whose tree is base: what node leaves alone is
# taken from base, the rest encoded. level 0: the part, 1: a list or dictionary in it (a change
# deeper encodes the element it is in). A shape it does not follow encodes that value afresh, which
# is always exact. base null: the base has no tree yet; value's is made whole, the containers node
# touches split.
static func patched(base, value, node, level := 0):
	if typeof(node) != TYPE_ARRAY or node.size() < 2:
		return tree(value)
	if node[0] == RunDiff.DICT and typeof(value) == TYPE_DICTIONARY:
		var changes = node[1]
		if typeof(changes) != TYPE_DICTIONARY:
			return tree(value)
		var old_kids = base.kids if typeof(base) == TYPE_DICTIONARY else {}
		if typeof(old_kids) != TYPE_DICTIONARY:
			return tree(value)
		if level > 0:
			var flat = _values_patched(old_kids, value, node)
			if flat == null:
				return tree(value)
			return {"head": _head(TYPE_DICTIONARY, value.size()), "kids": flat, "flat": true}
		var kids := {}
		for key in value:
			var old = old_kids.get(key)
			var kind := typeof(value[key])
			var split: bool = (
				changes.has(key)
				and _inside(changes[key])
				and (kind == TYPE_ARRAY or kind == TYPE_DICTIONARY)
			)
			if old != null and not changes.has(key):
				kids[key] = old
			elif split:
				var kid = old[1] if old != null else null
				kids[key] = [var2bytes(key), patched(kid, value[key], changes[key], 1)]
			else:
				kids[key] = [var2bytes(key), var2bytes(value[key])]
		return {"head": _head(TYPE_DICTIONARY, value.size()), "kids": kids}
	if typeof(base) != TYPE_DICTIONARY or typeof(value) != TYPE_ARRAY:
		return tree(value)
	if typeof(base.kids) != TYPE_ARRAY:
		return tree(value)
	var kids = null
	match node[0]:
		RunDiff.ELEMENTS:
			kids = _elements_tree(base.kids, value, node[1])
		RunDiff.SPLICE:
			if node.size() == 4:
				kids = _splices_tree(base.kids, value, [[node[1], node[2], node[3]]])
		RunDiff.SPLICES:
			kids = _splices_tree(base.kids, value, node[1])
		RunDiff.EDITS:
			kids = _edits_tree(base.kids, value, node)
	if kids == null:
		return tree(value)
	return {"head": _head(TYPE_ARRAY, value.size()), "kids": kids}


# The kids of a split dictionary (old_kids: their leaves) patched by node, a dictionary patch that
# changes values only; null when it adds or removes keys (value is split again).
static func _values_patched(old_kids: Dictionary, value: Dictionary, node: Array):
	if node.size() != 3 or typeof(node[2]) != TYPE_ARRAY or not node[2].empty():
		return null
	if old_kids.size() != value.size():
		return null
	var kids := old_kids.duplicate()
	for key in node[1]:
		if not kids.has(key) or not value.has(key):
			return null
		kids[key] = [kids[key][0], var2bytes(value[key])]
	return kids


# Whether node patches inside its value (not a value replaced whole).
static func _inside(node) -> bool:
	return typeof(node) == TYPE_ARRAY and not node.empty() and node[0] != RunDiff.SET


# The kids of a list patched element by element (pairs: [index, node]), or null.
static func _elements_tree(old: Array, value: Array, pairs):
	if typeof(pairs) != TYPE_ARRAY or old.size() != value.size():
		return null
	var kids := old.duplicate()
	for pair in pairs:
		if typeof(pair) != TYPE_ARRAY or pair.size() != 2 or typeof(pair[0]) != TYPE_INT:
			return null
		if pair[0] < 0 or pair[0] >= value.size():
			return null
		kids[pair[0]] = var2bytes(value[pair[0]])
	return kids


# The kids of a list patched by splices ([start, deleted, values], starts in old's indices,
# ascending), or null.
static func _splices_tree(old: Array, value: Array, splices):
	if typeof(splices) != TYPE_ARRAY:
		return null
	var kids := []
	var at := 0
	for splice in splices:
		if typeof(splice) != TYPE_ARRAY or splice.size() != 3 or typeof(splice[2]) != TYPE_ARRAY:
			return null
		if typeof(splice[0]) != TYPE_INT or typeof(splice[1]) != TYPE_INT:
			return null
		var start: int = splice[0]
		var deleted: int = splice[1]
		if start < at or deleted < 0 or start + deleted > old.size():
			return null
		for i in range(at, start):
			kids.append(old[i])
		var shift := kids.size()
		if shift + splice[2].size() > value.size():
			return null
		for i in splice[2].size():
			kids.append(var2bytes(value[shift + i]))
		at = start + deleted
	for i in range(at, old.size()):
		kids.append(old[i])
	return kids if kids.size() == value.size() else null


# The kids of a list patched by an "e" node (RunDiff.edit_steps): kept ones from old, patched and
# inserted ones encoded from value; or null.
static func _edits_tree(old: Array, value: Array, node: Array):
	var steps = RunDiff.edit_steps(node, old.size())
	if typeof(steps) == TYPE_STRING:
		return null
	var kids := []
	for step in steps:
		match step[0]:
			RunDiff.KEEP:
				for i in range(step[1], step[2]):
					kids.append(old[i])
			RunDiff.PATCH:
				if kids.size() >= value.size():
					return null
				kids.append(var2bytes(value[kids.size()]))
			RunDiff.INSERT:
				var count: int = node[2][step[1]][2].size()
				if kids.size() + count > value.size():
					return null
				for _i in count:
					kids.append(var2bytes(value[kids.size()]))
	return kids if kids.size() == value.size() else null


# [MD5 of the tree's bytes, their size], or [null, -1] when a value in it did not encode.
static func tree_sum(tree) -> Array:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_MD5)
	var size := _feed(context, tree)
	var sum := context.finish()
	return [sum, size] if size >= 0 else [null, -1]


static func _feed(context: HashingContext, tree) -> int:
	if typeof(tree) == TYPE_RAW_ARRAY:
		context.update(tree)
		return tree.size()
	if typeof(tree) != TYPE_DICTIONARY:
		return -1  # var2bytes' error text (a release build)
	context.update(tree.head)
	var size: int = tree.head.size()
	var dictionary: bool = typeof(tree.kids) == TYPE_DICTIONARY
	if dictionary and tree.get("flat", false) and not tree.kids.empty():
		if not tree.has("joined"):
			tree["joined"] = _joined(tree.kids)
		if typeof(tree.joined) != TYPE_RAW_ARRAY:
			return -1
		context.update(tree.joined)
		return size + tree.joined.size()
	for kid in tree.kids.values() if dictionary else tree.kids:
		if dictionary:
			if typeof(kid[0]) != TYPE_RAW_ARRAY:
				return -1
			context.update(kid[0])
			size += kid[0].size()
			kid = kid[1]
		var fed := _feed(context, kid)
		if fed < 0:
			return -1
		size += fed
	return size


# A flat dictionary node's kids' bytes in one array (null when one did not encode).
static func _joined(kids: Dictionary):
	var bytes := PoolByteArray()
	for kid in kids.values():
		if typeof(kid[0]) != TYPE_RAW_ARRAY or typeof(kid[1]) != TYPE_RAW_ARRAY:
			return null
		bytes.append_array(kid[0])
		bytes.append_array(kid[1])
	return bytes


# The tree's bytes in one array (tests).
static func tree_bytes(tree) -> PoolByteArray:
	if typeof(tree) == TYPE_RAW_ARRAY:
		return tree
	var bytes: PoolByteArray = tree.head
	var dictionary: bool = typeof(tree.kids) == TYPE_DICTIONARY
	for kid in tree.kids.values() if dictionary else tree.kids:
		if dictionary:
			bytes.append_array(kid[0])
			kid = kid[1]
		bytes.append_array(tree_bytes(kid))
	return bytes


# A container's type and size as var2bytes writes them before its elements.
static func _head(type: int, size: int) -> PoolByteArray:
	var buffer := StreamPeerBuffer.new()
	buffer.put_32(type)
	buffer.put_32(size)
	return buffer.data_array


static func md5(bytes: PoolByteArray) -> PoolByteArray:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_MD5)
	context.update(bytes)
	return context.finish()


# Every part of data in the wire format (RunParts' header) with the base checks of the ids it
# names: what a client with nothing needs. gear_ids null: the host's.
static func pack_all(data: Dictionary, gear_ids = null) -> Dictionary:
	if gear_ids == null:
		gear_ids = host_gear_ids()
	var parts := split(data)
	var run := {"ids": {}, "parts": {}, "bases": {}}
	for key in parts:
		var part = compact(key, parts[key], gear_ids)
		var packed := entry(part, hash(parts[key]), encode(key, shape(part)))
		run.ids[key] = packed.id
		run.parts[key] = {"size": packed.size, "data": packed.data}
		for my_id in RunGearIds.ids_in(key, part):
			run.bases[my_id] = gear_ids.base_check(my_id)
	return run


# A stored part's or a patch's value: [value, ""], or [null, why] when it cannot be read
# (RunPartCodec.decode: size capped, objects off, at most 1024 levels deep).
static func decode(size: int, data: PoolByteArray) -> Array:
	return RunPartCodec.decode({"size": size, "data": data})


# A decoded part as split() made it: {"value": the part or null, "need": ids gear_ids cannot
# expand, "error": "" or why it is malformed} (RunGearIds.expand_part). gear_ids null: the part
# itself.
static func expand(key: String, raw, gear_ids = null) -> Dictionary:
	if gear_ids == null:
		return {"value": raw, "need": [], "error": ""}
	if entry_count(key, raw) > MAX_ENTRIES:
		return {"value": null, "need": [], "error": "more than %d entries" % MAX_ENTRIES}
	return gear_ids.expand_part(key, raw)


# The entries of a gear or shop part (its lists' sizes; 0 for other parts).
static func entry_count(key: String, raw) -> int:
	if typeof(raw) != TYPE_DICTIONARY or not RunGearIds.has_entries(key):
		return 0
	var shop := key == RunGearIds.SHOP
	var count := 0
	for field in RunGearIds.SHOP_FIELDS if shop else RunGearIds.GEAR_FIELDS:
		var list = raw.get(field)
		if typeof(list) != TYPE_ARRAY:
			continue
		if not shop:
			count += list.size()
			continue
		for player in list:
			count += player.size() if typeof(player) == TYPE_ARRAY else 0
	return count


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
	if typeof(RunDiff.top_keys(patch)) != TYPE_ARRAY or entry_count(key, raw) > MAX_ENTRIES:
		return result  # expand() says why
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
		RunDiff.SPLICES:
			return _splices(key, field, old, new, node, level, gear_ids, result)
		RunDiff.ELEMENTS:
			return _elements_patched(key, field, old, new, node, level, gear_ids, result)
		RunDiff.EDITS:
			return _edits(key, field, old, new, node, level, gear_ids, result)
	return [false, null]


# _list for several splices: only the values they insert are expanded.
static func _splices(
	key: String, field: String, old: Array, new: Array, node: Array, level: int, gear_ids,
	result: Dictionary
) -> Array:
	if node.size() != 2 or typeof(node[1]) != TYPE_ARRAY:
		return [false, null]
	var plan := []  # [old index to copy up to, deleted, new index of the inserted, count]
	var at := 0
	var shift := 0
	var inserted := []
	for splice in node[1]:
		if typeof(splice) != TYPE_ARRAY or splice.size() != 3 or typeof(splice[2]) != TYPE_ARRAY:
			return [false, null]
		var start := int(splice[0])
		var deleted := int(splice[1])
		var count: int = splice[2].size()
		if start < at or deleted < 0 or start + deleted > old.size():
			return [false, null]
		if start + shift + count > new.size():
			return [false, null]
		for i in count:
			inserted.append(new[start + shift + i])
		plan.append([start, deleted, count])
		shift += count - deleted
		at = start + deleted
	if old.size() + shift != new.size():
		return [false, null]
	var made := _elements(key, field, inserted, level, gear_ids, result)
	if not made[0]:
		return made
	var list := []
	var next := 0
	at = 0
	for step in plan:
		for i in range(at, step[0]):
			list.append(old[i])
		for i in step[2]:
			list.append(made[1][next + i])
		next += step[2]
		at = step[0] + step[1]
	for i in range(at, old.size()):
		list.append(old[i])
	return [true, list]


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


# _list for an "e" node (RunDiff.edit_steps): kept elements from old, patched and inserted ones
# expanded (a shop player's list patched inside follows its own node, as in _elements_patched).
static func _edits(
	key: String, field: String, old: Array, new: Array, node: Array, level: int, gear_ids,
	result: Dictionary
) -> Array:
	var steps = RunDiff.edit_steps(node, old.size())
	if typeof(steps) == TYPE_STRING:
		return [false, null]
	var list := []
	var indices := []  # in list (and new) of the elements to expand
	var elements := []
	for step in steps:
		match step[0]:
			RunDiff.KEEP:
				for i in range(step[1], step[2]):
					list.append(old[i])
			RunDiff.PATCH:
				var at := list.size()
				if at >= new.size():
					return [false, null]
				list.append(null)
				if level == 0 and typeof(new[at]) == TYPE_ARRAY:
					var inner: Array = node[1][step[2]]
					var made := _list(key, field, old[step[1]], new[at], inner[1], 1, gear_ids, result)
					if not made[0]:
						return made
					list[at] = made[1]
				else:
					indices.append(at)
					elements.append(new[at])
			RunDiff.INSERT:
				for _i in node[2][step[1]][2].size():
					if list.size() >= new.size():
						return [false, null]
					indices.append(list.size())
					elements.append(new[list.size()])
					list.append(null)
	if list.size() != new.size():
		return [false, null]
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
