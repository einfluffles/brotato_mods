extends Reference
# Client: the run state of a run whose parts moved since RunStore.state_for last built one, made
# from that state's objects instead of a full deserialize (docs/implementation.md, "Partial apply
# on a client"). Only the parts that moved are read again:
#   "c": a fresh copy of its fields, as deserialize_run_state copies them; the two it turns into
#     objects (COMMON_OBJECTS) come from the last state, or when they moved (a diff by field
#     against the part c of the last state) are looked up again as the game does;
#   "s": the shop's own fields; offered and locked items deserialized per player whose list moved;
#   "t": RunData.tracked_item_effects as resume_from_state reads it;
#   "g<N>": the patches' splices add and remove those items on the kept list; weapons whose
#     runtime fields alone moved (a wave's damage) are set from the part (any other move of the
#     weapons: the player is deserialized, its items kept);
#   "p<N>": HOT and WARM fields set on the kept PlayerRunData as PlayerRunData.deserialize sets
#     them; any other field: the player is deserialized as before (its items kept).
# build() decides everything before it changes a kept object, and says why when it cannot.

const EffectArgs := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/effect_args.gd")
const RunDiff := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_diff.gd")
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const LOADER := "res://singletons/progress_data_loader_v3.gd"
const PLAYER := "res://singletons/player_run_data.gd"
const SHOP_LISTS := ["shop_items", "locked_shop_items"]
# What the game writes on a run's weapons during a wave (RunData.add_weapon_dmg_dealt,
# WeaponData.on_tracked_value_updated, the resets at a wave's start). Items: nothing (game 1.2.0.4).
const WEAPON_RUNTIME := ["dmg_dealt_last_wave", "tracked_value", "tracked_value_added_this_wave"]
const SHOP_PLAYERS := 4  # deserialize_run_state's [[], [], [], []]
# The fields of part "c" that deserialize_run_state turns into objects (game 1.2.0.4 to 1.2.0.6).
# It copies every other one as it is: counters, wave, spawns, settings and a mod's fields.
const COMMON_OBJECTS := ["current_background", "challenges_completed_this_run"]
# Fields of part "c" whose move always goes the full way (a player count that moved adds or
# removes parts first).
const COMMON_WHOLE := ["has_run_state", "players_data"]
# Player fields besides RunStore.HOT set on the kept player (_warm): effects whose values changed
# (not added or removed, none deserialized into objects), appearances, upgrades and bans.
const WARM := ["effects", "appearances", "upgrades_taken", "banned_items"]
const WARM_NEEDED := ["appearances", "upgrades_taken", "banned_items"]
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
# items deserialized)}. store: the
# RunStore whose last state_for this follows; hot, hot_needed: RunStore.HOT, HOT_NEEDED.
static func build(store, ids: Dictionary, hot: Array, hot_needed: Array) -> Dictionary:
	var made := {
		"state": {}, "changed": [], "gear": {}, "players": [], "aligned": {}, "hot": 0, "why": "",
		"dirty": false, "items": 0,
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
		var player = _player(store, plans[p], p)
		if player == null:
			made.dirty = true
			return _no(made, "an item of player %d did not deserialize" % p)
		made.players.append(player)
		made.aligned[p] = plans[p].aligned
		made.items += plans[p].raws.size()
		if plans[p].mode != "keep":
			made.changed.append(p)
			made.gear[p] = plans[p].gear
			if plans[p].mode == "warm" and not plans[p].gear and _all_in(plans[p].fields, hot):
				made.hot += 1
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
# or null), raws (the new items to deserialize, in order), effects (keys whose values moved),
# fields (what its patches touched), gear (whether its g part moved), aligned, why}.
static func _player_plan(
	store, ids: Dictionary, old: Dictionary, p: int, hot: Array, hot_needed: Array
) -> Dictionary:
	var p_key := "p%d" % p
	var g_key := "g%d" % p
	var plan := {
		"mode": "keep", "rest": null, "gear_raw": null, "slots": [], "raws": [], "effects": [],
		"fields": [], "gear": false, "aligned": store._aligned.get(p, false), "why": "",
	}
	var same_p := RunParts.same_id(ids.get(p_key), old.get(p_key))
	var same_g := RunParts.same_id(ids.get(g_key), old.get(g_key))
	var stale := false  # a kept weapon the game changed beyond its runtime fields
	if same_p and same_g:
		plan.gear_raw = store._raw(g_key, ids.get(g_key))
		if weapons_match(store._players[p], plan.gear_raw):
			return plan
		stale = true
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
	var weapons := false
	var kept: Array = store._players[p].items
	var slots := kept.duplicate()
	if not same_g:
		var nodes = store.trail(g_key, old.get(g_key), ids.get(g_key))
		if nodes == null:
			return _no(plan, "part %s came whole" % g_key)
		if not plan.aligned:
			return _no(plan, "player %d's items do not line up with its part" % p)
		for node in nodes:
			var step := _gear_step(node, slots)
			if step.why != "":
				return _no(plan, "part %s: %s" % [g_key, step.why])
			slots = step.slots
			weapons = weapons or step.weapons
		# A wave's damage: only what refresh_weapons sets from the part moved (weapons_match below).
		if weapons and runtime_only(store._raw(g_key, old.get(g_key)), plan.gear_raw):
			weapons = false
		if slots.size() != items.size():
			return _no(plan, "player %d's items do not line up with its part" % p)
		for i in slots.size():
			if slots[i] == null:
				if typeof(items[i]) != TYPE_DICTIONARY:
					return _no(plan, "player %d has an item that is not one" % p)
				plan.raws.append(items[i])
		plan.aligned = true
	plan.slots = slots  # g unchanged: the kept items as they are (also one the game left out)
	plan.mode = "warm"
	if not same_p:
		var nodes = store.trail(p_key, old.get(p_key), ids.get(p_key))
		var fields = null  # whole: deserialized
		if nodes != null:
			fields = _fields(nodes, plan, hot, store._players[p].effects)
		if fields == null or not (store.warm or _all_in(fields, hot)):
			plan.mode = "deserialize"
		else:
			plan.fields = fields
			for field in hot_needed + WARM_NEEDED:
				if not plan.rest.has(field):
					plan.mode = "deserialize"
			if plan.rest.has("uses_ban") and not plan.rest.has("remaining_ban_token"):
				plan.mode = "deserialize"
	# Weapons share their effects with the player's (PlayerRunData._get_or_deserialize_effect). A
	# mod's PlayerRunData may keep more than the game's fields, which only its deserialize sets.
	stale = stale or not weapons_match(store._players[p], plan.gear_raw)
	if weapons or stale or not _plain(PLAYER):
		plan.mode = "deserialize"
	return plan


# Whether the weapons of two versions of a gear part (as split made them, entries expanded) differ
# in WEAPON_RUNTIME only: as many, each the same dictionary without those fields (by its bytes).
# before: null when that version is no longer held.
static func runtime_only(before, after) -> bool:
	var old_list = before.get("weapons") if typeof(before) == TYPE_DICTIONARY else null
	var new_list = after.get("weapons") if typeof(after) == TYPE_DICTIONARY else null
	if typeof(old_list) != TYPE_ARRAY or typeof(new_list) != TYPE_ARRAY:
		return false
	if old_list.size() != new_list.size():
		return false
	for i in new_list.size():
		var old_weapon = old_list[i]
		var new_weapon = new_list[i]
		if typeof(old_weapon) != TYPE_DICTIONARY or typeof(new_weapon) != TYPE_DICTIONARY:
			return false
		old_weapon = old_weapon.duplicate()
		new_weapon = new_weapon.duplicate()
		for field in WEAPON_RUNTIME:
			old_weapon.erase(field)
			new_weapon.erase(field)
		if var2bytes(old_weapon) != var2bytes(new_weapon):
			return false
	return true


# Whether player's weapons are those of gear (its g part) but for what the game writes on them
# during a wave (WEAPON_RUNTIME, refresh_weapons sets it from the part): the same ids and effect
# values (WeaponService.set_projectile_effects adds to a weapon's own effects' values). The game
# writes into the objects of a run state it was given, and a kept player's are those.
static func weapons_match(player: Object, gear) -> bool:
	var raws = gear.get("weapons") if typeof(gear) == TYPE_DICTIONARY else null
	if typeof(raws) != TYPE_ARRAY or raws.size() != player.weapons.size():
		return false
	for i in raws.size():
		var raw = raws[i]
		var weapon = player.weapons[i]
		if typeof(raw) != TYPE_DICTIONARY or raw.get("my_id") != weapon.my_id:
			return false
		if not raw.has("dmg_dealt_last_wave") or not raw.has("tracked_value"):
			return false
		var effects = raw.get("effects")
		if typeof(effects) != TYPE_ARRAY or effects.size() != weapon.effects.size():
			return false
		for j in effects.size():
			if typeof(effects[j]) != TYPE_DICTIONARY:
				return false
			if str(effects[j].get("value")) != str(weapon.effects[j].value):
				return false
	return true


# WEAPON_RUNTIME of player's weapons from gear as WeaponData.deserialize_and_merge reads them
# (weapons_match was true).
static func refresh_weapons(player: Object, gear: Dictionary) -> void:
	for i in player.weapons.size():
		var raw: Dictionary = gear.weapons[i]
		var weapon = player.weapons[i]
		weapon.dmg_dealt_last_wave = raw.dmg_dealt_last_wave as int
		weapon.tracked_value = raw.tracked_value as int
		weapon.tracked_value_added_this_wave = (
			raw.tracked_value_added_this_wave as int
			if "tracked_value_added_this_wave" in raw
			else 0
		)


static func _all_in(fields: Array, allowed: Array) -> bool:
	for field in fields:
		if not field in allowed:
			return false
	return true


# The fields p's patches touched, effects' keys into plan.effects; null when one is neither HOT
# nor WARM or effects moved in a way _warm does not follow. effects: the kept player's.
static func _fields(nodes: Array, plan: Dictionary, hot: Array, effects: Dictionary):
	var fields := []
	for node in nodes:
		var keys = RunDiff.top_keys(node)
		if typeof(keys) != TYPE_ARRAY:
			return null
		for field in keys:
			if not (field in hot or field in WARM):
				return null
			if not field in fields:
				fields.append(field)
			if field != "effects":
				continue
			var inner = node[1].get(field)
			if typeof(inner) != TYPE_ARRAY or inner.size() != 3 or inner[0] != RunDiff.DICT:
				return null  # removed or replaced whole
			if typeof(inner[1]) != TYPE_DICTIONARY or not inner[2].empty():
				return null  # keys removed
			for key in inner[1]:
				if not _plain_effect(key, effects):
					return null
				if not key in plan.effects:
					plan.effects.append(key)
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


# slots after one patch of a g part: {slots, weapons (they moved), why}. Each slot is the kept
# object at that place, or null for an item to deserialize.
static func _gear_step(node, slots: Array) -> Dictionary:
	var step := {"slots": slots, "weapons": false, "why": ""}
	var keys = RunDiff.top_keys(node)
	if typeof(keys) != TYPE_ARRAY:
		return _no(step, "a patch of its whole value")
	for field in keys:
		if field == "weapons":
			step.weapons = true
		elif field != "items":
			return _no(step, "a patch of %s" % field)
	if not "items" in keys:
		return step
	var items = node[1].get("items")
	if typeof(items) != TYPE_ARRAY or items.empty():
		return _no(step, "a malformed items patch")
	var made = null
	match items[0]:
		RunDiff.SPLICE:
			if items.size() == 4:
				made = _spliced(slots, [[items[1], items[2], items[3]]])
		RunDiff.SPLICES:
			if items.size() == 2:
				made = _spliced(slots, items[1])
		RunDiff.ELEMENTS:
			if items.size() == 2:
				made = _changed(slots, items[1])
	if made == null:
		return _no(step, "an items patch it does not follow (%s)" % [items[0]])
	step.slots = made
	return step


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


# Player p of the new state per its plan, or null when an item did not deserialize (nothing
# kept was changed then).
static func _player(store, plan: Dictionary, p: int):
	var player = store._players[p]
	if plan.mode == "keep":
		refresh_weapons(player, plan.gear_raw)
		return player
	if plan.mode == "deserialize":
		return _deserialized(plan)
	var made := []
	for raw in plan.raws:
		var item = _item(store, raw)
		if item == null:
			return null
		made.append(item)
	_settle_items(made)
	var items := []
	var next := 0
	for slot in plan.slots:
		if slot != null:
			items.append(slot)
		else:
			items.append(made[next])
			next += 1
	_warm(store, player, plan)
	refresh_weapons(player, plan.gear_raw)
	player.items = items
	return player


# HOT's and WARM's fields of plan.rest on player, as PlayerRunData.deserialize sets them on a new
# one (reference/singletons/player_run_data.gd).
static func _warm(store, player: Object, plan: Dictionary) -> void:
	var data: Dictionary = plan.rest
	if not _all_in(plan.fields, WARM):  # a HOT one (only items moved: none)
		store._set_hot(player, data)
	if "effects" in plan.fields:
		for key in plan.effects:
			var key_hash := int(key)
			# _deserialize_effects copies the value, deserialize then converts the whole dictionary.
			var value = _copy(data.effects[key])
			player.effects[key_hash] = Utils.convert_dictionary_to_hash({key_hash: value}, true)[
				key_hash
			]
	if "appearances" in plan.fields:
		var appearances := []
		for appearance in data.appearances:
			var made = ItemAppearanceData.new()
			made.deserialize_and_merge(_copy(appearance))
			appearances.push_back(made)
		player.appearances = appearances
	if "upgrades_taken" in plan.fields:
		player.upgrades_taken = Utils.convert_to_hash_array(data.upgrades_taken.duplicate())
	if "banned_items" in plan.fields:
		player.banned_items = data.banned_items.duplicate()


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
