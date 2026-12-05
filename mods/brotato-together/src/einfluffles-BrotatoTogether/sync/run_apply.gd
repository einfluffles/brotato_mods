extends Reference
# Client: the run state of a run whose parts moved since RunStore.state_for last built one, made
# from that state's objects instead of a full deserialize (docs/implementation.md, "Partial apply
# on a client"). Only the parts that moved are read again:
#   "c": a fresh copy of its fields, as deserialize_run_state copies them; the two it turns into
#     objects (COMMON_OBJECTS) come from the last state, or when they moved (a diff by field
#     against the part c of the last state) are looked up again as the game does;
#   "s": the shop's own fields; offered and locked items deserialized per player whose list moved;
#   "t": RunData.tracked_item_effects as resume_from_state reads it;
#   "g<N>": the patches' splices and patched elements (one list step for items and weapons) keep
#     the other objects of the kept lists; only the new ones are deserialized. Weapons whose
#     runtime fields alone moved (a wave's damage) are set from the part;
#   "p<N>": HOT and WARM fields set on the kept PlayerRunData as PlayerRunData.deserialize sets
#     them, effect lists made again where they can share with a weapon (sync/run_warm.gd); any
#     other field: the player is deserialized as before (its items kept).
# build() decides everything before it changes a kept object, and says why when it cannot.

const EffectArgs := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/effect_args.gd")
const RunDiff := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_diff.gd")
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const RunWarm := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_warm.gd")
const LOADER := "res://singletons/progress_data_loader_v3.gd"
const PLAYER := "res://singletons/player_run_data.gd"
const SHOP_LISTS := ["shop_items", "locked_shop_items"]
const GEAR_LISTS := ["items", "weapons"]  # what a g part holds
const SHOP_PLAYERS := 4  # deserialize_run_state's [[], [], [], []]
# The fields of part "c" that deserialize_run_state turns into objects (game 1.2.0.4 to 1.2.0.6).
# It copies every other one as it is: counters, wave, spawns, settings and a mod's fields.
const COMMON_OBJECTS := ["current_background", "challenges_completed_this_run"]
# Fields of part "c" whose move always goes the full way (a player count that moved adds or
# removes parts first).
const COMMON_WHOLE := ["has_run_state", "players_data"]
# What PlayerRunData.serialize writes (game 1.2.0.4 and 1.2.0.6): a player part with another field
# (a mod's) goes the full way.
const PLAYER_FIELDS := [
	"current_character",
	"current_health",
	"max_health_end_of_wave",
	"current_level",
	"current_xp",
	"gold",
	"meca_parts",
	"selected_weapon",
	"extra_selected_weapons",
	"selected_item",
	"weapons",
	"items",
	"appearances",
	"effects",
	"active_sets",
	"active_set_effects",
	"unique_effects",
	"additional_weapon_effects",
	"tier_iv_weapon_effects",
	"tier_i_weapon_effects",
	"chal_recycling_current",
	"consumables_picked_up_this_run",
	"curse_locked_shop_items_pity",
	"banned_items",
	"upgrades_taken",
	"remaining_ban_token",
	"ban_token_last_gain_wave",  # since game 1.2.0.5
	"uses_ban",
]


# {state, changed (players rebuilt or set), gear (player -> its g part moved), players,
# aligned (player -> its items line up with its g part's), hot (players set HOT values only),
# why ("" or why it cannot), dirty (kept objects changed before it found it cannot), items (gear
# items deserialized), rebuilt (per player deserialized, why: RunStore counts them)}. store: the
# RunStore whose last state_for this follows; hot, hot_needed: RunStore.HOT, HOT_NEEDED.
static func build(store, ids: Dictionary, hot: Array, hot_needed: Array) -> Dictionary:
	var made := {
		"state": {}, "changed": [], "gear": {}, "players": [], "aligned": {}, "hot": 0, "why": "",
		"dirty": false, "items": 0, "rebuilt": [],
	}
	var old: Dictionary = store._ids
	if old.size() != ids.size():
		return _no(made, "parts were added or removed")
	for key in ids:
		if not old.has(key):
			return _no(made, "parts were added or removed")
	if not _plain(store.loader):  # its deserialize_run_state may read any part
		return _no(made, "a mod extends the run state's deserializer")
	var common = store._raw("c", ids.c)
	var last: Dictionary = store._kept
	if typeof(common) != TYPE_DICTIONARY or not common.get("has_run_state", false):
		return _no(made, "part c has no run state")
	var count = common.get("players_data")
	if typeof(count) != TYPE_INT and typeof(count) != TYPE_REAL:
		return _no(made, "part c has no player count")
	if int(count) != store._players.size() or last.empty():
		return _no(made, "the player count moved")
	var objects := _common_objects(store, ids, old, common)
	if objects.why != "":
		return _no(made, objects.why)
	var plans := []
	for p in int(count):
		var plan := _player_plan(store, ids, old, p, hot, hot_needed)
		if plan.why != "":
			return _no(made, plan.why)
		plans.append(plan)
	var shop := _shop(store, ids, old, last)
	if shop.why != "":
		return _no(made, shop.why)
	var tracked = store._raw("t", ids.get("t"))
	if typeof(tracked) != TYPE_DICTIONARY:
		return _no(made, "part t is not readable")
	# Decided: from here on kept objects change (a failure now leaves them "dirty").
	var state: Dictionary = common.duplicate(true)  # the game writes into what it reads
	for field in tracked:
		state[field] = _copy(tracked[field])
	for field in shop.fields:
		state[field] = shop.fields[field]
	state["current_background"] = objects.background
	var done = objects.challenges
	state["challenges_completed_this_run"] = done.duplicate() if done is Array else []
	for p in plans.size():
		var player = _player(store, plans[p], p, hot)
		if player == null:
			made.dirty = true
			return _no(made, "an item or effect of player %d did not deserialize" % p)
		made.players.append(player)
		made.aligned[p] = plans[p].aligned
		made.items += plans[p].raws.size()
		if plans[p].mode != "keep":
			made.changed.append(p)
			made.gear[p] = plans[p].gear
			if plans[p].mode == "warm" and not plans[p].gear and _all_in(plans[p].fields, hot):
				made.hot += 1
			if plans[p].mode == "deserialize":
				made.rebuilt.append(plans[p].reason)
	state["players_data"] = made.players
	made.state = state
	return made


static func _no(made: Dictionary, why: String) -> Dictionary:
	made.why = why
	return made


# The objects of COMMON_OBJECTS for the new state: {background, challenges, why}. common: the new
# part c. Part c unchanged, or a field of them that did not move: the last state's objects. One that
# moved: looked up as deserialize_run_state does (it changes nothing kept). The rest of part c is
# copied as the game copies it, so a move of any other field follows too, but COMMON_WHOLE.
static func _common_objects(
	store, ids: Dictionary, old: Dictionary, common: Dictionary
) -> Dictionary:
	var last: Dictionary = store._kept
	var objects := {
		"background": last.get("current_background"),
		"challenges": last.get("challenges_completed_this_run"),
		"why": "",
	}
	if RunParts.same_id(ids.get("c"), old.get("c")):
		return objects
	var before = last.get("common")
	if typeof(before) != TYPE_DICTIONARY:
		return _no(objects, "the last part c is not kept")
	for field in moved_fields(before, common):
		if field in COMMON_WHOLE:
			return _no(objects, "part c: %s moved" % field)
		match field:
			"current_background":
				var named = common.get(field)
				if typeof(named) != TYPE_STRING and typeof(named) != TYPE_NIL:
					return _no(objects, "part c: the background is not a name")
				if ItemService.backgrounds.empty():
					return _no(objects, "the game has no backgrounds")
				objects.background = ItemService.backgrounds[0]
				for data in ItemService.backgrounds:
					if data.name.to_lower() == named:
						objects.background = data
						break
			"challenges_completed_this_run":
				var raw = common.get(field)
				if typeof(raw) != TYPE_ARRAY:
					return _no(objects, "part c: the challenges are not a list")
				var challenges := []
				for id in Utils.convert_to_hash_array(raw.duplicate()):
					if typeof(id) != TYPE_INT and typeof(id) != TYPE_REAL:
						return _no(objects, "part c: a challenge is not an id")
					for data in ChallengeService.challenges:
						if data.my_id_hash == id:
							challenges.push_back(data)
							break
				objects.challenges = challenges
	return objects


# The fields of two parts c (as split made them) that differ by their bytes or one of them lacks.
static func moved_fields(before: Dictionary, after: Dictionary) -> Array:
	var moved := []
	for field in after:
		if not before.has(field) or var2bytes(before[field]) != var2bytes(after[field]):
			moved.append(field)
	for field in before:
		if not after.has(field):
			moved.append(field)
	return moved


# What to do with player p: {mode ("keep", "warm": set fields on the kept player, "deserialize"),
# rest, gear_raw (its parts as split made them), slots (per item of its new list the kept object
# or null), raws (the new items to deserialize, in order), weapons (the same for its weapons when
# they moved, else null), weapon_raws (the new weapons, in order), effects (plain keys whose values
# moved), lists (effect list keys to rebuild, RunWarm.list_keys; list_nodes: their patches, oldest
# first; list_slots: per key the kept objects or null, _list_slots), fields (what its patches
# touched), gear (whether its g part moved), aligned, why (it cannot), reason (why the player is
# deserialized: RunStore counts it)}.
static func _player_plan(
	store, ids: Dictionary, old: Dictionary, p: int, hot: Array, hot_needed: Array
) -> Dictionary:
	var p_key := "p%d" % p
	var g_key := "g%d" % p
	var plan := {
		"mode": "keep", "rest": null, "gear_raw": null, "slots": [], "raws": [], "weapons": null,
		"weapon_raws": [], "effects": [], "lists": [], "list_nodes": {}, "list_slots": {},
		"fields": [], "gear": false,
		"aligned": store._aligned.get(p, false), "why": "", "reason": "",
	}
	var player = store._players[p]
	var same_p := RunParts.same_id(ids.get(p_key), old.get(p_key))
	var same_g := RunParts.same_id(ids.get(g_key), old.get(g_key))
	if same_p and same_g:
		plan.gear_raw = store._raw(g_key, ids.get(g_key))
		if RunWarm.weapons_match(player, plan.gear_raw):
			return plan
	plan.rest = store._raw(p_key, ids.get(p_key))
	plan.gear_raw = store._raw(g_key, ids.get(g_key))
	if typeof(plan.rest) != TYPE_DICTIONARY or typeof(plan.gear_raw) != TYPE_DICTIONARY:
		return _no(plan, "player %d's parts are not readable" % p)
	for field in plan.rest:
		if not field in PLAYER_FIELDS:
			return _no(plan, "player %d has a field this game does not write (a mod's)" % p)
	var items = plan.gear_raw.get("items")
	if typeof(items) != TYPE_ARRAY:
		return _no(plan, "player %d has no items list" % p)
	plan.gear = not same_g
	var slots := {"items": player.items.duplicate(), "weapons": player.weapons.duplicate()}
	if not same_g:
		var nodes = store.trail(g_key, old.get(g_key), ids.get(g_key))
		if nodes == null:
			return _no(plan, "part %s came whole" % g_key)
		if not plan.aligned:
			return _no(plan, "player %d's items do not line up with its part" % p)
		var weapons := false
		for node in nodes:
			var step := _gear_step(node, slots)
			if step.why != "":
				return _no(plan, "part %s: %s" % [g_key, step.why])
			slots = step.slots
			weapons = weapons or step.weapons
		# A wave's damage: only what refresh_weapons sets from the part moved (checked per weapon).
		if weapons and RunWarm.runtime_only(store._raw(g_key, old.get(g_key)), plan.gear_raw):
			slots.weapons = player.weapons.duplicate()
		if slots.items.size() != items.size():
			return _no(plan, "player %d's items do not line up with its part" % p)
		for i in slots.items.size():
			if slots.items[i] == null:
				if typeof(items[i]) != TYPE_DICTIONARY:
					return _no(plan, "player %d has an item that is not one" % p)
				plan.raws.append(items[i])
		plan.aligned = true
	plan.slots = slots.items  # g unchanged: the kept items as they are (also one the game left out)
	plan.mode = "warm"
	var moved := _weapon_plan(store, plan, player, slots.weapons)
	if not same_p:
		var nodes = store.trail(p_key, old.get(p_key), ids.get(p_key))
		var fields = _fields(nodes, plan, hot, player.effects) if nodes != null else null
		if nodes == null:
			_rebuilt(plan, "part %s came whole" % p_key)
		elif fields != null and not (store.warm or _all_in(fields, hot)):
			_rebuilt(plan, "WARM is off")
		elif fields != null:
			plan.fields = fields
			for field in hot_needed + RunWarm.WARM_NEEDED:
				if not plan.rest.has(field):
					_rebuilt(plan, "%s is missing" % field)
			if plan.rest.has("uses_ban") and not plan.rest.has("remaining_ban_token"):
				_rebuilt(plan, "remaining_ban_token is missing")
			for field in RunWarm.SET_FIELDS:
				if field in fields and plan.mode == "warm" and not RunWarm.fields_readable(plan.rest):
					_rebuilt(plan, "%s is not readable" % field)
	if plan.mode == "warm" and (moved or not plan.lists.empty()):
		if not store.warm:
			_rebuilt(plan, "WARM is off")
		else:
			var lists := RunWarm.list_keys(
				player, plan.rest.get("effects"), plan.gear_raw.weapons, plan.lists, moved
			)
			plan.lists = lists.keys
			_list_slots(plan, player)
			if lists.why != "":
				_rebuilt(plan, lists.why)
	# A mod's PlayerRunData may keep more than the game's fields, which only its deserialize sets.
	if not _plain(PLAYER):
		_rebuilt(plan, "a mod extends PlayerRunData")
	return plan


# plan.list_slots: per key of plan.lists that holds a list of the game's objects on the kept player
# and in the part, the kept list after its patches (_list_step: the kept object per element, null
# where one moved), or null (made whole again: patches it does not follow, a list that no longer
# lines up with the kept one, an effect the game left out).
static func _list_slots(plan: Dictionary, player: Object) -> void:
	for key in plan.lists:
		var kept = player.effects.get(int(key))
		var value = plan.rest.effects[key]
		var slots = null
		if (
			RunData.effect_keys_full_serialization.has(int(key))
			and typeof(kept) == TYPE_ARRAY
			and typeof(value) == TYPE_ARRAY
		):
			slots = kept.duplicate()
			for node in plan.list_nodes.get(key, []):
				var follows: bool = slots != null and typeof(node) == TYPE_ARRAY and not node.empty()
				slots = _list_step(node, slots) if follows else null
			if slots != null and slots.size() != value.size():
				slots = null
		plan.list_slots[key] = slots


# The player is deserialized (its items kept), for reason: the first one counts.
static func _rebuilt(plan: Dictionary, reason: String) -> void:
	if plan.mode != "deserialize":
		plan.mode = "deserialize"
		plan.reason = reason


# plan.weapons and weapon_raws from slots (per weapon of the new part the kept object or null, null
# when a patch of them was not followed): whether the weapons moved. A kept weapon must still be
# its entry (the game wrote on it: RunWarm.weapon_matches), a new one must be one this game makes
# (deserialize would skip it, and the list would no longer line up): else the player is
# deserialized.
static func _weapon_plan(store, plan: Dictionary, player: Object, slots) -> bool:
	var raws = plan.gear_raw.get("weapons")
	if typeof(raws) != TYPE_ARRAY:
		_rebuilt(plan, "no weapons list")
		return false
	if slots == null:
		_rebuilt(plan, "a weapons patch it does not follow")
		return false
	if slots.size() != raws.size():
		_rebuilt(plan, "its weapons do not line up with its part")
		return false
	var kept: Array = player.weapons
	var moved: bool = slots.size() != kept.size()
	for i in slots.size():
		var raw = raws[i]
		if slots[i] == null:
			var named: bool = (
				typeof(raw) == TYPE_DICTIONARY and typeof(raw.get("my_id")) == TYPE_STRING
			)
			if not named or _resource(store, "weapons", raw.my_id) == null:
				_rebuilt(plan, "a weapon this game does not have")
				return false
			plan.weapon_raws.append(raw)
			moved = true
		elif not RunWarm.weapon_matches(slots[i], raw):
			_rebuilt(plan, "a kept weapon the game wrote on")
			return false
		else:
			moved = moved or slots[i] != kept[i]
	plan.weapons = slots if moved else null
	return moved


static func _all_in(fields: Array, allowed: Array) -> bool:
	for field in fields:
		if not field in allowed:
			return false
	return true


# The fields p's patches touched, effects' keys into plan.effects (plain values) and plan.lists
# (lists of the game's objects); null when one is neither HOT nor WARM or effects moved in a way
# RunWarm does not follow (the player is deserialized then). effects: the kept player's.
static func _fields(nodes: Array, plan: Dictionary, hot: Array, effects: Dictionary):
	var fields := []
	for node in nodes:
		var keys = RunDiff.top_keys(node)
		if typeof(keys) != TYPE_ARRAY:
			_rebuilt(plan, "a patch of its whole player part")
			return null
		for field in keys:
			if not (field in hot or field in RunWarm.WARM):
				_rebuilt(plan, "field %s" % field)
				return null
			if not field in fields:
				fields.append(field)
			if field != "effects":
				continue
			var inner = node[1].get(field)
			if typeof(inner) != TYPE_ARRAY or inner.size() != 3 or inner[0] != RunDiff.DICT:
				_rebuilt(plan, "effects removed or replaced whole")
				return null
			if typeof(inner[1]) != TYPE_DICTIONARY or not inner[2].empty():
				_rebuilt(plan, "an effects key removed")
				return null
			for key in inner[1]:
				var list := _list_effect(key, effects)
				if not (list or _plain_effect(key, effects)):
					_rebuilt(plan, "effects key %s added" % [key])
					return null
				if list:
					plan.list_nodes[key] = plan.list_nodes.get(key, []) + [inner[1][key]]
				var into: Array = plan.lists if list else plan.effects
				if not key in into:
					into.append(key)
	return fields


# An effect PlayerRunData._deserialize_effects only copies, and that the player has already: the
# host's effects always hold the game's defaults, so one the player lacks was added (it would go
# to the end of the dictionary, not keep a place).
static func _plain_effect(key, effects: Dictionary) -> bool:
	if typeof(key) != TYPE_STRING or not key.is_valid_integer():
		return false
	var key_hash := int(key)
	return (
		effects.has(key_hash)
		and not RunData.effect_keys_full_serialization.has(key_hash)
		and not RunData.effect_keys_with_weapon_stats.has(key_hash)
	)


# An effect _deserialize_effects makes objects of (RunWarm.rebuild), that the player has already.
static func _list_effect(key, effects: Dictionary) -> bool:
	if typeof(key) != TYPE_STRING or not key.is_valid_integer():
		return false
	var key_hash := int(key)
	return (
		effects.has(key_hash)
		and (
			RunData.effect_keys_full_serialization.has(key_hash)
			or RunData.effect_keys_with_weapon_stats.has(key_hash)
		)
	)


# slots ({items, weapons}: per element the kept object, or null for one to make anew) after one
# patch of a g part: {slots, weapons (a patch of them), why}. The weapons' slots are null when
# _list_step does not follow their patch (the player is deserialized then).
static func _gear_step(node, slots: Dictionary) -> Dictionary:
	var step := {"slots": slots, "weapons": false, "why": ""}
	var keys = RunDiff.top_keys(node)
	if typeof(keys) != TYPE_ARRAY:
		return _no(step, "a patch of its whole value")
	for field in keys:
		if not field in GEAR_LISTS:
			return _no(step, "a patch of %s" % field)
	var made := slots.duplicate()
	for field in keys:
		step.weapons = step.weapons or field == "weapons"
		var list = node[1].get(field)
		var listed = null
		if typeof(list) == TYPE_ARRAY and not list.empty() and slots[field] != null:
			listed = _list_step(list, slots[field])
		if field == "items" and (typeof(list) != TYPE_ARRAY or list.empty()):
			return _no(step, "a malformed items patch")
		if field == "items" and listed == null:
			return _no(step, "an items patch it does not follow (%s)" % [list[0]])
		made[field] = listed
	step.slots = made
	return step


# One list of a g patch (items or weapons, compact entries alike) or an effect list: slots after a
# splice (x), several (m), patched elements (a) or both (e), nulls where an element is made anew;
# null for any other node or one that does not fit.
static func _list_step(node: Array, slots: Array):
	match node[0]:
		RunDiff.SPLICE:
			if node.size() == 4:
				return _spliced(slots, [[node[1], node[2], node[3]]])
		RunDiff.SPLICES:
			if node.size() == 2:
				return _spliced(slots, node[1])
		RunDiff.ELEMENTS:
			if node.size() == 2:
				return _changed(slots, node[1])
		RunDiff.EDITS:
			var made = _edited(node, slots)
			if typeof(made) == TYPE_ARRAY:
				return made
	return null


# slots with splices ([start, deleted, values], starts in slots' indices, ascending): nulls for
# the inserted values; null when they do not fit.
static func _spliced(slots: Array, splices):
	if typeof(splices) != TYPE_ARRAY:
		return null
	var made := []
	var at := 0
	for splice in splices:
		if typeof(splice) != TYPE_ARRAY or splice.size() != 3 or typeof(splice[2]) != TYPE_ARRAY:
			return null
		if typeof(splice[0]) != TYPE_INT or typeof(splice[1]) != TYPE_INT:
			return null
		var start: int = splice[0]
		var deleted: int = splice[1]
		if start < at or deleted < 0 or start + deleted > slots.size():
			return null
		for i in range(at, start):
			made.append(slots[i])
		for _i in splice[2].size():
			made.append(null)
		at = start + deleted
	for i in range(at, slots.size()):
		made.append(slots[i])
	return made


# slots with elements patched ([index, node] pairs): nulls there; null when they do not fit.
static func _changed(slots: Array, pairs):
	if typeof(pairs) != TYPE_ARRAY:
		return null
	var made := slots.duplicate()
	for pair in pairs:
		if typeof(pair) != TYPE_ARRAY or pair.size() != 2 or typeof(pair[0]) != TYPE_INT:
			return null
		if pair[0] < 0 or pair[0] >= made.size():
			return null
		made[pair[0]] = null
	return made


# slots after an "e" node (RunDiff.edit_steps): kept ones where the node keeps them, nulls for the
# patched and inserted elements (each deserialized again whole); why not, as a String.
static func _edited(node, slots: Array):
	var steps = RunDiff.edit_steps(node, slots.size())
	if typeof(steps) == TYPE_STRING:
		return steps
	var made := []
	for step in steps:
		match step[0]:
			RunDiff.KEEP:
				for i in range(step[1], step[2]):
					made.append(slots[i])
			RunDiff.PATCH:
				made.append(null)
			RunDiff.INSERT:
				for _i in node[2][step[1]][2].size():
					made.append(null)
	return made


# The shop's own fields of the new state: {fields: field -> value, why}. A player's offered or
# locked items are deserialized again only when that list moved (compared as they came, by id);
# the others keep their objects.
static func _shop(store, ids: Dictionary, old: Dictionary, last: Dictionary) -> Dictionary:
	var shop := {"fields": {}, "why": ""}
	var raw = store._raw("s", ids.get("s"))
	var sent = store.decoded("s", ids.get("s"))
	if typeof(raw) != TYPE_DICTIONARY or typeof(sent) != TYPE_DICTIONARY:
		return _no(shop, "part s is not readable")
	var moved := not RunParts.same_id(ids.get("s"), old.get("s"))
	var before = store.decoded("s", old.get("s")) if moved else sent
	if typeof(before) != TYPE_DICTIONARY:
		before = {}
	var made := []
	for field in raw:
		if not field in SHOP_LISTS:
			shop.fields[field] = _copy(raw[field])
			continue
		var lists = raw[field]
		var kept = last.get(field)
		if typeof(lists) != TYPE_ARRAY or lists.size() > SHOP_PLAYERS:
			return _no(shop, "part s has a malformed %s" % field)
		if typeof(kept) != TYPE_ARRAY or kept.size() != SHOP_PLAYERS:
			return _no(shop, "the last state has no %s" % field)
		var result := [[], [], [], []]
		var new_lists = sent.get(field)
		var old_lists = before.get(field)
		for p in lists.size():
			if typeof(lists[p]) != TYPE_ARRAY:
				return _no(shop, "part s has a malformed %s" % field)
			var same: bool = not moved or _same_at(old_lists, new_lists, p)
			var entries: Array = kept[p] if same else _shop_items(store, lists[p], field)
			for entry in entries:
				if entry == null:
					return _no(shop, "an offered item is malformed")
				result[p].append([entry[0], entry[1]])
				if not same:
					made.append(entry)
		shop.fields[field] = result
	_settle_items(made)
	return shop


# Whether two lists hold the same value at p (by their bytes).
static func _same_at(a, b, p: int) -> bool:
	return (
		typeof(a) == TYPE_ARRAY
		and typeof(b) == TYPE_ARRAY
		and p < a.size()
		and p < b.size()
		and var2bytes(a[p]) == var2bytes(b[p])
	)


# A player's offered (or locked) items as deserialize_run_state makes them ([item, wave value]);
# null in place of an entry it would stop at.
static func _shop_items(store, list: Array, field: String) -> Array:
	var made := []
	for entry in list:
		if typeof(entry) != TYPE_ARRAY or entry.size() < 2:
			return [null]
		if field == "shop_items" and entry[0] is String:
			continue
		if typeof(entry[0]) != TYPE_DICTIONARY or typeof(entry[0].get("my_id")) != TYPE_STRING:
			return [null]
		var my_id: String = entry[0].my_id
		for data in [_resource(store, "items", my_id), _resource(store, "weapons", my_id)]:
			if data != null:
				data = data.duplicate()
				data.deserialize_and_merge(entry[0].duplicate(true))
				made.append([data, _copy(entry[1])])
	return made


# ItemService.get_element_safe(ItemService.<list>, my_id) through an index of that list (its first
# element of each id), made again when the list is another one (its size or hash moved).
static func _resource(store, list: String, my_id: String):
	if my_id == "":
		return ItemService.get_element_safe(ItemService.get(list), my_id)
	var elements: Array = ItemService.get(list)
	var check := [elements.size(), hash(elements)]
	var cached = store._lookups.get(list)
	if cached == null or cached[0] != check:
		var index := {}
		for element in elements:
			if element != null and not index.has(element.my_id):
				index[element.my_id] = element
		cached = [check, index]
		store._lookups[list] = cached
	return cached[1].get(my_id)


# Player p of the new state per its plan, or null when an item or a rebuilt effect did not
# deserialize (nothing kept was changed then).
static func _player(store, plan: Dictionary, p: int, hot: Array):
	var player = store._players[p]
	if plan.mode == "keep":
		RunWarm.refresh_weapons(player, plan.gear_raw)
		return player
	if plan.mode == "deserialize":
		return _deserialized(plan)
	var made := []
	for raw in plan.raws:
		var item = _item(store, raw)
		if item == null:
			return null
		made.append(item)
	var weapons: Array = player.weapons
	var new_weapons := []
	if plan.weapons != null:  # as deserialize makes a weapon (its resource checked in the plan)
		weapons = []
		for slot in plan.weapons:
			if slot == null:
				var raw: Dictionary = plan.weapon_raws[new_weapons.size()]
				slot = _resource(store, "weapons", raw.my_id).duplicate()
				slot.deserialize_and_merge(raw.duplicate(true))
				new_weapons.append(slot)
			weapons.append(slot)
	var effects = plan.rest.get("effects") if typeof(plan.rest) == TYPE_DICTIONARY else null
	var lists = RunWarm.rebuild(
		player, plan.lists, effects if effects is Dictionary else {}, weapons, plan.list_slots
	)
	# Decided for this player (an earlier one may have changed already: the caller marks dirty).
	if lists == null:
		return null
	_settle_items(made + new_weapons)
	var items := []
	var next := 0
	for slot in plan.slots:
		if slot != null:
			items.append(slot)
		else:
			items.append(made[next])
			next += 1
	RunWarm.warm(store, player, plan, lists, hot)
	if plan.weapons != null:
		player.weapons = weapons
	RunWarm.refresh_weapons(player, plan.gear_raw)
	player.items = items
	return player


# A new PlayerRunData from plan's parts, only its new items deserialized, the kept ones put back
# at their places; null when an item did not deserialize.
static func _deserialized(plan: Dictionary):
	var data: Dictionary = RunParts.merge(plan.rest, plan.gear_raw)
	data["items"] = plan.raws
	var player = PlayerRunData.new().deserialize(data.duplicate(true))
	if player.items.size() != plan.raws.size():
		return null
	EffectArgs.settle({"players_data": [player]}, false)  # walks its new items only
	var items := []
	var next := 0
	for slot in plan.slots:
		if slot != null:
			items.append(slot)
		else:
			items.append(player.items[next])
			next += 1
	player.items = items
	return player


# An item of a player's list as PlayerRunData.deserialize makes it, or null when it would skip it.
static func _item(store, raw: Dictionary):
	var my_id = raw.get("my_id")
	if typeof(my_id) != TYPE_STRING:
		return null
	var data = _resource(store, "items", my_id)
	if data == null:
		data = _resource(store, "characters", my_id)
	if data == null:
		return null
	data = data.duplicate()
	data.deserialize_and_merge(raw.duplicate(true))
	return data


# EffectArgs.settle for these [item, ...] entries only (their effects came with their custom args).
static func _settle_items(entries: Array) -> void:
	if entries.empty():
		return
	var list := []
	for entry in entries:
		list.append(entry if entry is Array else [entry])
	EffectArgs.settle({"shop_items": [list]}, false)


static func _copy(value):
	if typeof(value) == TYPE_ARRAY or typeof(value) == TYPE_DICTIONARY:
		return value.duplicate(true)
	return value


# Whether the game's script at path is its own, not extended by a mod (a Mod Loader extension
# takes over the path and extends the game's script).
static func _plain(path: String) -> bool:
	var script = load(path)
	return script is Script and script.get_base_script() == null


# What build() takes from a run state, before the game gets it (BaseShop keeps the offered lists
# as its own and changes them): its background, challenges and shop lists, the lists copied.
static func kept_of(state: Dictionary) -> Dictionary:
	var done = state.get("challenges_completed_this_run")
	var kept := {
		"current_background": state.get("current_background"),
		"challenges_completed_this_run": done.duplicate() if done is Array else [],
	}
	for field in SHOP_LISTS:
		var lists = state.get(field)
		if typeof(lists) != TYPE_ARRAY:
			continue
		var copies := []
		for list in lists:
			var copy := []
			for entry in list if typeof(list) == TYPE_ARRAY else []:
				copy.append(entry.duplicate() if entry is Array else entry)
			copies.append(copy)
		kept[field] = copies
	return kept


# The run state of raws (key -> part as split made it) deserialized whole, nothing kept: what
# build() is compared with ({} when the game makes none).
static func whole_state(raws: Dictionary) -> Dictionary:
	var data := RunParts.join(raws)
	if data.empty():
		return {}
	var state: Dictionary = ProgressDataLoaderV3.new().deserialize_run_state(data.duplicate(true))
	EffectArgs.settle(state, false)
	return state


# The paths under which two deserialized run states serialize differently ([] when alike):
# containers element by element and key by key in any order, NaN equal to NaN.
static func mismatch(a: Dictionary, b: Dictionary) -> Array:
	var loader = ProgressDataLoaderV3.new()
	var left: Dictionary = loader.serialize_run_state(a)
	var right: Dictionary = loader.serialize_run_state(b)
	if var2bytes(left) == var2bytes(right):
		return []
	var paths := []
	_differ(left, right, "", paths)
	return paths


static func _differ(a, b, path: String, paths: Array) -> void:
	if paths.size() >= 6:
		return
	if typeof(a) != typeof(b):
		paths.append(path)
		return
	match typeof(a):
		TYPE_DICTIONARY:
			if a.size() != b.size():
				paths.append("%s (%d -> %d keys)" % [path, a.size(), b.size()])
				return
			for key in a:
				if not b.has(key):
					paths.append("%s.%s (removed)" % [path, key])
				else:
					_differ(a[key], b[key], "%s.%s" % [path, key], paths)
		TYPE_ARRAY:
			if a.size() != b.size():
				paths.append("%s (%d -> %d)" % [path, a.size(), b.size()])
				return
			for i in a.size():
				_differ(a[i], b[i], "%s[%d]" % [path, i], paths)
		TYPE_REAL:
			if a != b and not (is_nan(a) and is_nan(b)):
				paths.append(path)
		TYPE_OBJECT:
			if a != b:
				paths.append(path)
		_:
			if a != b:
				paths.append(path)
