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
#
# base_hash(my_id) is the hash of the base as a client parses it (0: no resource). The host
# announces it once per id and peer (ids_in, base_hash); the client compares it with its own
# (accept) and returns the ids whose base differs (another version of a mod, a resource changed at
# run time, a missing mod), which the host then sends that peer in full (full_ids). An id the
# client has no matching hash for is never expanded: expand_part names it in "need" instead.
#
# One instance per side and session: compact on the host, expand on the client. Caches (bases,
# encodings, expansions, accepted ids) hold at most MAX_CACHE entries each; clear() empties them.
# What compact_part and ids_in return shares data with the caches and with their argument: read
# only. What expand_part returns is the caller's own (fresh copies).

const EffectArgs := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/effect_args.gd")
const FiniteJson := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/finite_json.gd")
const MAX_CACHE := 8192
const SHOP := "s"
const GEAR_FIELDS := ["weapons", "items"]
const SHOP_FIELDS := ["shop_items", "locked_shop_items"]
const RAW := 0  # first element of an entry that was an Array already

# Host: what compact_part made of the entries since the last reset ("plain": [my_id], "patched":
# [my_id, set...], "full": dictionaries, "raw": [0, value]). For the replay's reports.
var counts := {}
# my_id -> {"fields": {field: var2bytes(value)}, "texts": {field: JSON.print(value)}, "json": the
# base as parsed, "check": hash(json)}, or null when no resource has the id (cached only while
# there is room: ids come from peers)
var _bases := {}
var _encoded := {}  # host: var2bytes(item) -> its compact form (without full_ids)
var _expanded := {}  # client: var2bytes(entry) -> the item's dictionary (read only)
var _accepted := {}  # client: ids whose base hash is the host's -> true


func _init() -> void:
	reset_counts()


# Every cache emptied (a new session: another host, other game data).
func clear() -> void:
	_bases.clear()
	_encoded.clear()
	_expanded.clear()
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
	var key := var2bytes(item)
	var known = _encoded.get(key)
	if known == null:
		known = _encode(item, my_id)
		_remember(_encoded, key, known)
	if typeof(known) != TYPE_ARRAY:
		counts.full += 1
	elif known.size() == 1:
		counts.plain += 1
	else:
		counts.patched += 1
	return known


# The ids a compact part names by id, each once: what the host announces (base_hash) to a peer it
# has not announced them to.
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


# The hash of the base of my_id as a client parses it; 0 when no resource has the id.
func base_hash(my_id: String) -> int:
	var base = _base(my_id)
	return base["check"] if base != null else 0


# {my_id: base_hash} for ids (what the host announces).
func hashes(ids: Array) -> Dictionary:
	var result := {}
	for my_id in ids:
		if typeof(my_id) == TYPE_STRING:
			result[my_id] = base_hash(my_id)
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


# The host's base hashes ({my_id: hash}, as announced): the ids whose own base matches are
# expanded from then on. Returns the ids whose own base differs or is missing (and any beyond
# MAX_CACHE): the host should send them in full. A later announcement of an id replaces the
# earlier one.
func accept(host_hashes: Dictionary) -> Array:
	var differ := []
	for my_id in host_hashes:
		if typeof(my_id) != TYPE_STRING:
			continue
		var value = host_hashes[my_id]
		var own := base_hash(my_id)
		var number := typeof(value) == TYPE_INT or typeof(value) == TYPE_REAL
		if own != 0 and number and int(value) == own:
			if _accepted.has(my_id) or _accepted.size() < MAX_CACHE:
				_accepted[my_id] = true
				continue
		_accepted.erase(my_id)
		differ.append(my_id)
	return differ


# Whether entries of my_id are expanded (its hash was accepted).
func accepted(my_id: String) -> bool:
	return _accepted.has(my_id)


# A decoded compact part as compact_part was given it (the part itself for other keys):
# {"value": the part or null, "need": ids that cannot be expanded here (not accepted: ask the host
# for them in full), "error": "" or why the part is malformed}. value is null whenever need or
# error is not empty.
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


# One compact entry as its item's dictionary (a fresh copy); null when it cannot be expanded
# (context.need gets the id, or context.error the reason).
func expand_item(entry, context: Dictionary):
	if typeof(entry) != TYPE_ARRAY:
		return entry
	if entry.size() == 2 and _is_raw_tag(entry[0]):
		return entry[1]
	if entry.empty() or entry.size() > 3 or typeof(entry[0]) != TYPE_STRING:
		context.error = "malformed entry"
		return null
	var my_id: String = entry[0]
	if not _accepted.has(my_id):
		context.need[my_id] = true
		return null
	var key := var2bytes(entry)
	var known = _expanded.get(key)
	if known == null:
		known = _apply(_base(my_id), entry)
		if known == null:
			context.error = "malformed entry of %s" % my_id
			return null
		_remember(_expanded, key, known)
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


# --- Both ---


# part with every entry of its entry fields mapped (compact or expand, by context.compact). shop:
# the entries are [item, wave value] per player (the shop's part), else items (a gear part).
func _map(part, shop: bool, context: Dictionary):
	if typeof(part) != TYPE_DICTIONARY:
		return part
	var result: Dictionary = part.duplicate()
	for field in SHOP_FIELDS if shop else GEAR_FIELDS:
		var list = part.get(field)
		if typeof(list) != TYPE_ARRAY:
			continue
		if not shop:
			result[field] = _map_list(list, context)
			continue
		var players := []
		for entries in list:
			var is_list := typeof(entries) == TYPE_ARRAY
			players.append(_map_shop_list(entries, context) if is_list else entries)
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
			var copy: Array = entry.duplicate()
			copy[0] = _one(entry[0], context)
			mapped.append(copy)
		else:
			mapped.append(entry)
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
	if my_id == "":
		return null  # get_element_safe would look for a value instead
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
	return {"fields": fields, "texts": texts, "json": json, "check": hash(json)}


static func _resource(my_id: String):
	for list in [ItemService.items, ItemService.weapons, ItemService.characters]:
		var resource = ItemService.get_element_safe(list, my_id)
		if resource != null:
			return resource
	return null


static func _remember(cache: Dictionary, key, value) -> void:
	if cache.size() >= MAX_CACHE:
		cache.clear()
	cache[key] = value
