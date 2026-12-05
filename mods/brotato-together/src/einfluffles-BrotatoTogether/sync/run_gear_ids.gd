extends Reference
# Weapons and items by id (docs/implementation.md, "Items by id"). Host and client almost always
# have the same game data (the join check compares mods and versions), so most entries of a run
# state serialize exactly as the game's own resource of their id does. An entry of a player's
# gear part ("g<N>": {weapons, items}) or of the shop's part ("s": shop_items and
# locked_shop_items, per player a list of [item, wave value]) travels compact as:
#   [my_id]                  it prints the same JSON as the base of my_id;
#   [my_id, set]             these top-level fields differ from the base or are new (the new ones
#                            follow the base's fields, in the order of set);
#   [my_id, set, removed]    and these fields of the base are not in it;
#   its dictionary           in full: no resource has the id here, the peer asked for the id in
#                            full (full_ids), my_id or a field name is not a String, or its fields
#                            are in an order the forms above cannot give;
#   [0, value]               an entry that is an Array already (the game never makes one; kept
#                            apart from the forms above).
# Anything else (a String the game skips, null) passes through. The patch is on top-level fields
# only: a cursed or mutated item's effects differ as a whole anyway (each value scaled, effects
# replaced), so a deeper patch would gain little.
#
# The base of an id: the resource ItemService has for it (items, then weapons, then characters),
# serialized after EffectArgs gave its effects their custom args. Effect.get_text adds them to the
# shared effect the first time a text is shown; settled up front, the base is the same whatever
# texts either side has shown. A base is taken once per id and session and kept as it was (a
# snapshot), so a later change of the resource does not change what this side encodes or expands.
# The ids are looked up in an index of ItemService's lists, built once per instance.
#
# base_check(my_id) is [hash, size] of var2bytes of the base as a client parses it ([]: no
# resource); var2bytes tells null from false and 0.0 from -0.0, which hash() of the parsed base
# does not. The host announces it once per id and peer (ids_in, checks); the client compares it
# with its own (accept) and returns the ids whose base differs (another version of a mod, a
# resource changed at run time, a missing mod, a platform that prints a float otherwise), which
# the host then sends that peer in full (full_ids). An id the client has no matching check for is
# never expanded: expand_part names it in "need" instead. The caller caps the ids per
# announcement (accept refuses those past MAX_CACHE in one call without looking them up).
#
# One instance per side and session: compact on the host, expand on the client. Caches (bases,
# encodings, expansions, accepted ids) hold at most MAX_CACHE entries each, the encodings and
# expansions also at most MAX_CACHE_BYTES of keys; clear() empties them. What compact_part and
# ids_in return shares data with the caches and with their argument: read only. What expand_part
# returns shares nothing with its argument or the caches: the caller (and the game it hands the
# result to) may change it. A container nested deeper than MAX_DEPTH in an entry or the part is
# malformed (var2bytes fails past 1024 levels, hash() and duplicate() past 100).

const EffectArgs := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/effect_args.gd")
const FiniteJson := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/finite_json.gd")
const MAX_CACHE := 8192
const MAX_CACHE_BYTES := 16 * 1024 * 1024
const MAX_DEPTH := 64  # container levels of an entry or of a part's other fields
const SHOP := "s"
const GEAR_FIELDS := ["weapons", "items"]
const SHOP_FIELDS := ["shop_items", "locked_shop_items"]
const RAW := 0  # first element of an entry that was an Array already

# Host: what compact_part made of the entries since the last reset ("plain": [my_id], "patched":
# [my_id, set...], "full": dictionaries, "raw": [0, value]). For the replay's reports.
var counts := {}
# my_id -> {"fields": {field: var2bytes(value)}, "texts": {field: JSON.print(value)}, "json": the
# base as parsed, "check": [hash, size]}, or null when no resource has the id (cached only while
# there is room: ids come from peers)
var _bases := {}
var _index = null  # my_id -> resource (ItemService's lists, the first list that has it wins)
var _encoded := {}  # host: var2bytes(item) -> its compact form (without full_ids)
var _expanded := {}  # client: var2bytes(entry) -> the item's dictionary (read only)
var _cache_bytes := {"encoded": 0, "expanded": 0}  # bytes of their keys
var _accepted := {}  # client: ids whose base check is the host's -> true


func _init() -> void:
	reset_counts()


# Every cache emptied (a new session: another host, other game data).
func clear() -> void:
	_bases.clear()
	_index = null
	_encoded.clear()
	_expanded.clear()
	_cache_bytes = {"encoded": 0, "expanded": 0}
	_accepted.clear()
	reset_counts()


func reset_counts() -> void:
	counts = {"plain": 0, "patched": 0, "full": 0, "raw": 0}


# Whether the part of that key has entries by id ("s", "g0", "g1", ...).
static func has_entries(key: String) -> bool:
	return key == SHOP or (key.begins_with("g") and key.substr(1).is_valid_integer())


# --- Host ---


# The part with its entries compact (the part itself for other keys). full_ids: {my_id: true} the
# peer asked for in full.
func compact_part(key: String, part, full_ids := {}):
	if not has_entries(key):
		return part
	return _map(part, key == SHOP, {"compact": true, "full_ids": full_ids})


# One entry compact (see the top of this file).
func compact_item(item, full_ids := {}):
	if typeof(item) == TYPE_ARRAY:
		counts.raw += 1
		return [RAW, item]
	if typeof(item) != TYPE_DICTIONARY:
		return item
	var my_id = item.get("my_id")
	if typeof(my_id) != TYPE_STRING or full_ids.has(my_id):
		counts.full += 1
		return item
	var key = var2bytes(item)
	if typeof(key) != TYPE_RAW_ARRAY:  # the release build's error text
		counts.full += 1
		return item
	var known = _encoded.get(key)
	if known == null:
		known = _encode(item, my_id)
		_remember("encoded", key, known)
	if typeof(known) != TYPE_ARRAY:
		counts.full += 1
	elif known.size() == 1:
		counts.plain += 1
	else:
		counts.patched += 1
	return known


# The ids a compact part names by id, each once: what the host announces (checks) to a peer it has
# not announced them to.
static func ids_in(key: String, compact) -> Array:
	var ids := {}
	if has_entries(key) and typeof(compact) == TYPE_DICTIONARY:
		var shop := key == SHOP
		for field in SHOP_FIELDS if shop else GEAR_FIELDS:
			for entry in _entries(compact.get(field), shop):
				if typeof(entry) == TYPE_ARRAY and not entry.empty():
					if typeof(entry[0]) == TYPE_STRING:
						ids[entry[0]] = true
	return ids.keys()


# [hash, size] of the base of my_id as a client parses it; [] when no resource has the id.
func base_check(my_id: String) -> Array:
	var base = _base(my_id)
	return base.check if base != null else []


# {my_id: base_check} for ids (what the host announces).
func checks(ids: Array) -> Dictionary:
	var result := {}
	for my_id in ids:
		if typeof(my_id) == TYPE_STRING:
			result[my_id] = base_check(my_id)
	return result


# item's compact form against the base of my_id; the item itself when it has to travel in full.
func _encode(item: Dictionary, my_id: String):
	var base = _base(my_id)
	if base == null:
		return item
	var fields: Dictionary = base.fields
	var order := []  # the fields in the order expanding gives them
	var removed := []
	for field in fields:
		if item.has(field):
			order.append(field)
		else:
			removed.append(field)
	var added := []
	for field in item:
		if typeof(field) != TYPE_STRING:
			return item
		if not fields.has(field):
			added.append(field)
	if order + added != item.keys():
		return item
	# A field is the base's when its value is (var2bytes: the same types and bits) or prints the
	# same JSON (a run loaded from a save has floats where the resource has ints): either way the
	# client parses the same value from the base as from the full entry.
	var texts: Dictionary = base.texts
	var set := {}
	for field in order:
		var value = item[field]
		if var2bytes(value) != fields[field] and JSON.print(value) != texts[field]:
			set[field] = value
	for field in added:
		set[field] = item[field]
	if removed.empty():
		return [my_id] if set.empty() else [my_id, set]
	return [my_id, set, removed]


# --- Client ---


# The host's base checks ({my_id: [hash, size]}, as announced): the ids whose own base matches
# are expanded from then on. Returns the ids whose own base differs or is missing (and any past
# MAX_CACHE, in the cache or in this call, unlooked): the host should send them in full. A later
# announcement of an id replaces the earlier one.
func accept(host_checks: Dictionary) -> Array:
	var differ := []
	var looked := 0
	for my_id in host_checks:
		if typeof(my_id) != TYPE_STRING:
			continue
		looked += 1
		if looked <= MAX_CACHE and _same_check(host_checks[my_id], base_check(my_id)):
			if _accepted.has(my_id) or _accepted.size() < MAX_CACHE:
				_accepted[my_id] = true
				continue
		_accepted.erase(my_id)
		differ.append(my_id)
	return differ


static func _same_check(value, own: Array) -> bool:
	if own.empty() or typeof(value) != TYPE_ARRAY or value.size() != own.size():
		return false
	for i in own.size():
		var number := typeof(value[i]) == TYPE_INT or typeof(value[i]) == TYPE_REAL
		if not number or int(value[i]) != own[i]:
			return false
	return true


# Whether entries of my_id are expanded (its check was accepted).
func accepted(my_id: String) -> bool:
	return _accepted.has(my_id)


# The bytes of the bases a decoded compact part's entries by id expand to (accepted ids; each
# entry is a copy of its base), plus per_entry for each: about what expand_part makes beyond the
# part's own bytes. 0 for other parts.
func expanded_size(key: String, raw, per_entry := 0) -> int:
	if not has_entries(key) or typeof(raw) != TYPE_DICTIONARY:
		return 0
	var shop := key == SHOP
	var size := 0
	for field in SHOP_FIELDS if shop else GEAR_FIELDS:
		for entry in _entries(raw.get(field), shop):
			if typeof(entry) != TYPE_ARRAY or entry.empty() or typeof(entry[0]) != TYPE_STRING:
				continue
			var base = _base(entry[0]) if _accepted.has(entry[0]) else null
			if base != null:
				size += base.check[1] + per_entry
	return size


# A decoded compact part as compact_part was given it (the part itself for other keys):
# {"value": the part or null, "need": ids that cannot be expanded here (not accepted: announce
# them again, or ask the host for them in full when accept refused them), "error": "" or why the
# part is malformed}. value is null whenever need or error is not empty; else it shares nothing
# with raw or the caches (a part of another key is raw itself).
func expand_part(key: String, raw) -> Dictionary:
	var result := {"value": raw, "need": [], "error": ""}
	if not has_entries(key):
		return result
	var context := {"compact": false, "need": {}, "error": ""}
	var value = _map(raw, key == SHOP, context)
	result.need = context.need.keys()
	result.error = context.error
	if result.need.empty() and result.error == "":
		result.value = value
	else:
		result.value = null
	return result


# One compact entry as its item's dictionary (a fresh copy, as everything it returns); null when
# it cannot be expanded (context.need gets the id, or context.error the reason).
func expand_item(entry, context: Dictionary):
	if typeof(entry) != TYPE_ARRAY:
		return _own(entry, context)
	if entry.size() == 2 and _is_raw_tag(entry[0]):
		return _own(entry[1], context)
	if entry.empty() or entry.size() > 3 or typeof(entry[0]) != TYPE_STRING:
		context.error = "malformed entry"
		return null
	var my_id: String = entry[0]
	if not _accepted.has(my_id):
		context.need[my_id] = true
		return null
	if entry.size() > 1 and not _within(entry, MAX_DEPTH):
		context.error = "entry of %s nested too deep" % my_id
		return null
	var key = var2bytes(entry)
	if typeof(key) != TYPE_RAW_ARRAY:
		context.error = "entry of %s not encodable" % my_id
		return null
	var known = _expanded.get(key)
	if known == null:
		known = _apply(_base(my_id), entry)
		if known == null:
			context.error = "malformed entry of %s" % my_id
			return null
		_remember("expanded", key, known)
	return known.duplicate(true)


# The base's parsed copy with entry's set and removed applied (shares data with both: read only);
# null when entry is malformed or the base is gone.
static func _apply(base, entry: Array):
	if base == null:
		return null
	var set = entry[1] if entry.size() > 1 else {}
	var removed = entry[2] if entry.size() > 2 else []
	if typeof(set) != TYPE_DICTIONARY or typeof(removed) != TYPE_ARRAY:
		return null
	var result: Dictionary = base.json.duplicate()
	for field in removed:
		if typeof(field) != TYPE_STRING or not result.has(field) or set.has(field):
			return null
		result.erase(field)
	for field in set:
		result[field] = set[field]
	return result


static func _is_raw_tag(value) -> bool:
	return (typeof(value) == TYPE_INT or typeof(value) == TYPE_REAL) and value == RAW


# A copy of value that shares nothing with it (value itself when it is no container); null, with
# context.error set, when it is nested deeper than MAX_DEPTH.
static func _own(value, context: Dictionary):
	var kind := typeof(value)
	if kind != TYPE_DICTIONARY and kind != TYPE_ARRAY:
		return value
	if not _within(value, MAX_DEPTH):
		context.error = "nested too deep"
		return null
	return value.duplicate(true)


# Whether value has at most depth levels of containers below it.
static func _within(value, depth: int) -> bool:
	var kind := typeof(value)
	if kind != TYPE_DICTIONARY and kind != TYPE_ARRAY:
		return true
	if depth <= 0:
		return false
	for child in value.values() if kind == TYPE_DICTIONARY else value:
		var inner := typeof(child)
		if (inner == TYPE_DICTIONARY or inner == TYPE_ARRAY) and not _within(child, depth - 1):
			return false
	return true


# --- Both ---


# part with every entry of its entry fields mapped (compact or expand, by context.compact). shop:
# the entries are [item, wave value] per player (the shop's part), else items (a gear part).
# Expanding copies the part's other fields too.
func _map(part, shop: bool, context: Dictionary):
	if typeof(part) != TYPE_DICTIONARY:
		return part if context.compact else _own(part, context)
	var entry_fields: Array = SHOP_FIELDS if shop else GEAR_FIELDS
	var result := {}
	for field in part:
		var list = part[field]
		if not field in entry_fields or typeof(list) != TYPE_ARRAY:
			result[field] = list if context.compact else _own(list, context)
		elif not shop:
			result[field] = _map_list(list, context)
		else:
			var players := []
			for entries in list:
				if typeof(entries) == TYPE_ARRAY:
					players.append(_map_shop_list(entries, context))
				else:
					players.append(entries if context.compact else _own(entries, context))
			result[field] = players
	return result


func _map_list(list: Array, context: Dictionary) -> Array:
	var mapped := []
	for entry in list:
		mapped.append(_one(entry, context))
	return mapped


func _map_shop_list(list: Array, context: Dictionary) -> Array:
	var mapped := []
	for entry in list:
		if typeof(entry) == TYPE_ARRAY and not entry.empty():
			var copy := [_one(entry[0], context)]
			for i in range(1, entry.size()):
				copy.append(entry[i] if context.compact else _own(entry[i], context))
			mapped.append(copy)
		else:
			mapped.append(entry if context.compact else _own(entry, context))
	return mapped


func _one(entry, context: Dictionary):
	if context.compact:
		return compact_item(entry, context.full_ids)
	return expand_item(entry, context)


# The entries of a field's list: the items of a gear part, the first elements of a shop part's
# [item, value] lists.
static func _entries(list, shop: bool) -> Array:
	if typeof(list) != TYPE_ARRAY:
		return []
	if not shop:
		return list
	var entries := []
	for player in list:
		if typeof(player) != TYPE_ARRAY:
			continue
		for entry in player:
			if typeof(entry) == TYPE_ARRAY and not entry.empty():
				entries.append(entry[0])
	return entries


# The base of my_id (see the top of this file), null when no resource has it.
func _base(my_id: String):
	if _bases.has(my_id):
		return _bases[my_id]
	var base = null
	var resource = _resource(my_id)
	if resource != null:
		EffectArgs._item(resource, {"seen": {}, "add": true, "count": 0})
		base = _base_of(resource.serialize())
	if base != null or _bases.size() < MAX_CACHE:
		_bases[my_id] = base  # a known id always: its snapshot must not be taken again
	return base


static func _base_of(data):
	if typeof(data) != TYPE_DICTIONARY:
		return null
	var fields := {}
	var texts := {}
	for field in data:
		if typeof(field) != TYPE_STRING:
			return null
		fields[field] = var2bytes(data[field])
		texts[field] = JSON.print(data[field])
	var json = JSON.parse(FiniteJson.to_text(data)).result
	if typeof(json) != TYPE_DICTIONARY or json.size() != fields.size():
		return null
	var bytes = var2bytes(json)
	if typeof(bytes) != TYPE_RAW_ARRAY:
		return null
	return {"fields": fields, "texts": texts, "json": json, "check": [hash(bytes), bytes.size()]}


# The resource of my_id in ItemService's items, weapons or characters (as the game looks them
# up), from an index built once per instance; null when none has it.
func _resource(my_id: String):
	if _index == null:
		_index = {}
		for list in [ItemService.items, ItemService.weapons, ItemService.characters]:
			for resource in list:
				if resource != null and not _index.has(resource.my_id):
					_index[resource.my_id] = resource
	return _index.get(my_id)


# Keeps value under key in the encodings or expansions (which), emptied first when it is full by
# count or by MAX_CACHE_BYTES of keys (an entry's key is its size, about).
func _remember(which: String, key: PoolByteArray, value) -> void:
	var cache: Dictionary = _encoded if which == "encoded" else _expanded
	if cache.size() >= MAX_CACHE or _cache_bytes[which] + key.size() > MAX_CACHE_BYTES:
		cache.clear()
		_cache_bytes[which] = 0
	cache[key] = value
	_cache_bytes[which] += key.size()
