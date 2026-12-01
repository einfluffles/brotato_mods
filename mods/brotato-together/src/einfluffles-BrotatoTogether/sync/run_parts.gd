extends Reference
# The run state in parts, so that a state stream body carries only the parts a client lacks.
#
# split(data) cuts RunStateCodec.serialize()'s dictionary into ordered parts:
#   "c": the dictionary with players_data replaced by its size and the keys of OWN_PARTS kept as
#     null (counters, spawns and whatever other mods add stay here);
#   per key of OWN_PARTS ("s", "t"): those keys of the dictionary that it has, so that a change
#     of one of them does not send the whole "c" again;
#   per player p "g<p>": {weapons, items} (the big lists);
#   per player p "p<p>": the rest of the player's dictionary (weapons and items kept as null, so
#     that join puts them back at their place).
# A part's id is [63 bits of the MD5 of its bytes as sent, their size] (RunPipeline.id): ids are
# compared, never the content.
# The stages a part goes through (encode, id, decode, ...): run_pipeline.gd. The host's record of
# what each peer has: run_sender.gd. The client's parts and the run they make: run_store.gd.
#
# Wire format (the body's "run"): {"ids": {key: id}, "parts": {key: part}, "bases": {...}}: every
# key of the run with its id, and the parts the client does not have yet, each whole or as a patch
# against a version it has, with the base checks of the item ids they name (run_sender.gd).
# {} when the run is the one the client was last sent: the client's store fills in its last ids,
# in place (ingest), so that every later reader of the body sees them.

const FiniteJson := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/finite_json.gd")
const COMMON := "c"
# Keys of the run state that move more often than the rest of "c", each set in a part of its own.
# "s": the shop's own save fields (ProgressData.get_run_state's arguments and the locked items),
# which every reroll, buy, lock and steal changes. "t": what items and pets count during a wave
# (RunData.add_tracked_value), also under the level-up panels.
const OWN_PARTS := {
	"s": [
		"shop_items",
		"reroll_count",
		"paid_reroll_count",
		"initial_free_rerolls",
		"free_rerolls",
		"item_steals",
		"locked_shop_items",
	],
	"t": ["tracked_item_effects"],
}
const GEAR_FIELDS := ["weapons", "items"]


static func split(data: Dictionary) -> Dictionary:
	var parts := {}
	var common: Dictionary = data.duplicate()
	parts[COMMON] = common
	for key in OWN_PARTS:
		var own := {}
		for field in OWN_PARTS[key]:
			if common.has(field):
				own[field] = common[field]
				common[field] = null  # its place in the text, for join
		parts[key] = own
	var players = data.get("players_data")
	if typeof(players) != TYPE_ARRAY:
		return parts
	common["players_data"] = players.size()
	for p in players.size():
		var rest = players[p]
		var gear := {}
		if typeof(rest) == TYPE_DICTIONARY:
			rest = rest.duplicate()
			for field in GEAR_FIELDS:
				if rest.has(field):
					gear[field] = rest[field]
					rest[field] = null
		parts["g%d" % p] = gear
		parts["p%d" % p] = rest
	return parts


static func join(parts: Dictionary) -> Dictionary:
	var common = parts.get(COMMON)
	if typeof(common) != TYPE_DICTIONARY:
		return {}
	var data: Dictionary = common.duplicate()
	if not put_back(data, parts, false):
		return {}
	var count = data.get("players_data")
	if typeof(count) != TYPE_INT and typeof(count) != TYPE_REAL:
		return data  # nothing split off (no players list)
	var players := []
	for p in int(count):
		players.append(merge(parts.get("p%d" % p), parts.get("g%d" % p)))
	data["players_data"] = players
	return data


# The paths under which old and new differ, for RunCache's miss warning: dictionary keys joined
# by ".", array elements as "[i]", depth levels down ("p1.effects.stat_max_hp"). An array whose
# size changed ends the path with both sizes; a key on one side only is " (added)" / " (removed)".
static func changed_paths(old, new, depth := 3) -> Array:
	var paths := []
	_changed_paths(old, new, "", depth, paths)
	return paths


static func _changed_paths(old, new, path: String, depth: int, paths: Array) -> void:
	if typeof(old) == typeof(new) and hash(old) == hash(new):
		return
	if typeof(old) == TYPE_DICTIONARY and typeof(new) == TYPE_DICTIONARY and depth > 0:
		for key in new:
			var sub := _path(path, key)
			if old.has(key):
				_changed_paths(old[key], new[key], sub, depth - 1, paths)
			else:
				paths.append(sub + " (added)")
		for key in old:
			if not new.has(key):
				paths.append(_path(path, key) + " (removed)")
		return
	if typeof(old) == TYPE_ARRAY and typeof(new) == TYPE_ARRAY:
		if old.size() != new.size():
			paths.append("%s (%d -> %d)" % [path, old.size(), new.size()])
		elif depth > 0:
			for i in new.size():
				_changed_paths(old[i], new[i], "%s[%d]" % [path, i], depth - 1, paths)
		else:
			paths.append("%s (%d)" % [path, new.size()])
		return
	paths.append(path)


# A key the game hashed by its name (FiniteJson's paths name them the same way).
static func _path(path: String, key) -> String:
	return FiniteJson._path(path, key)


# Same keys and ids (dictionaries compare by reference in Godot 3).
static func same_ids(a, b) -> bool:
	if typeof(a) != TYPE_DICTIONARY or typeof(b) != TYPE_DICTIONARY or a.size() != b.size():
		return false
	for key in a:
		if not same_id(a[key], b.get(key)):
			return false
	return true


# A player's dictionary from its "p" and "g" parts (shared, not copied).
static func merge(rest, gear):
	if typeof(rest) != TYPE_DICTIONARY:
		return rest
	var player: Dictionary = rest.duplicate()
	if typeof(gear) == TYPE_DICTIONARY:
		for field in gear:
			player[field] = gear[field]
	return player


# The keys of OWN_PARTS back into data (the common part, copied), at the place split left them
# in. own: key -> part (parsed) for every key of OWN_PARTS; false when one is missing or not a
# dictionary (nothing may be dropped silently). deep: copies of the values (the game writes
# into what it deserializes).
static func put_back(data: Dictionary, own: Dictionary, deep: bool) -> bool:
	for key in OWN_PARTS:
		var part = own.get(key)
		if typeof(part) != TYPE_DICTIONARY:
			return false
		for field in OWN_PARTS[key]:
			if not part.has(field):
				continue  # not in the run state split (no null left for it in "c" either)
			var value = part[field]
			if deep and (typeof(value) == TYPE_ARRAY or typeof(value) == TYPE_DICTIONARY):
				value = value.duplicate(true)
			data[field] = value
	return true


static func same_id(a, b) -> bool:
	return typeof(a) == TYPE_ARRAY and typeof(b) == TYPE_ARRAY and a == b
