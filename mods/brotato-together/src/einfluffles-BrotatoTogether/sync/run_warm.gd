extends Reference
# Client: what sync/run_apply.gd sets on a kept PlayerRunData instead of deserializing it again
# (docs/implementation.md, "Partial apply on a client"): HOT and WARM fields, weapons that moved,
# effect lists rebuilt, each as PlayerRunData.deserialize sets them on a new player (game 1.2.0.4
# to 1.2.0.6, reference/singletons/player_run_data.gd). Every value is a deep copy of the part,
# set as a new container: a container the last state handed out (RunData.players_data duplicates
# a player's lists shallowly) is never written into.
#
# Weapons share their effects with the player's effect lists (PlayerRunData._cache_effect_hashes,
# _get_or_deserialize_effect: per list element the weapon effect of the same hash, last weapon
# first, each once). list_keys() picks the keys whose objects can share with a weapon before or
# after; rebuild() makes them with the game's own functions, so the sharing is a whole
# deserialize's. sharing() is what the store's oracle compares, as serialize cannot see it.

const EffectArgs := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/effect_args.gd")
# What the game writes on a run's weapons during a wave (RunData.add_weapon_dmg_dealt,
# WeaponData.on_tracked_value_updated, the resets at a wave's start). Items: nothing (game 1.2.0.4).
const WEAPON_RUNTIME := ["dmg_dealt_last_wave", "tracked_value", "tracked_value_added_this_wave"]
# What a weapon's add or removal moves in a player part besides weapons, effects and HOT
# (RunData.update_sets, update_item_related_effects): set as the game's deserialize sets them.
const SET_FIELDS := [
	"active_sets",
	"active_set_effects",
	"unique_effects",
	"additional_weapon_effects",
	"tier_iv_weapon_effects",
	"tier_i_weapon_effects",
]
# Player fields besides RunStore.HOT set on the kept player (warm): effects whose values changed
# (not added or removed; lists of the game's objects made again, list_keys), appearances,
# upgrades, bans and SET_FIELDS.
const WARM := [
	"effects",
	"appearances",
	"upgrades_taken",
	"banned_items",
	"active_sets",
	"active_set_effects",
	"unique_effects",
	"additional_weapon_effects",
	"tier_iv_weapon_effects",
	"tier_i_weapon_effects",
]
# What deserialize reads without a check for the key: without one the player is deserialized.
const WARM_NEEDED := [
	"appearances",
	"upgrades_taken",
	"banned_items",
	"active_sets",
	"active_set_effects",
	"unique_effects",
	"additional_weapon_effects",
	"tier_iv_weapon_effects",
	"tier_i_weapon_effects",
]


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
# during a wave (WEAPON_RUNTIME, refresh_weapons sets it from the part). The game writes into the
# objects of a run state it was given, and a kept player's are those.
static func weapons_match(player: Object, gear) -> bool:
	var raws = gear.get("weapons") if typeof(gear) == TYPE_DICTIONARY else null
	if typeof(raws) != TYPE_ARRAY or raws.size() != player.weapons.size():
		return false
	for i in raws.size():
		if not weapon_matches(player.weapons[i], raws[i]):
			return false
	return true


# Whether a kept weapon object is its entry raw: the same id, the runtime fields there to set, and
# the same effect values (WeaponService.set_projectile_effects adds to a weapon's own effects').
static func weapon_matches(weapon: Object, raw) -> bool:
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


# The effect list keys of effects (the new player part's) to rebuild, in the part's order: touched
# (keys of the game's two object lists the patches touched), plus every weapon-related one when the
# weapons moved or a touched key is weapon-related. A key is weapon-related when an element of it
# has the effect id of an effect of a weapon of the old (player's) or the new (raws) list: only such
# an element can be a weapon's object in a whole deserialize. {keys, why}: why when one cannot be
# rebuilt the way the game makes it (the player is deserialized then).
static func list_keys(
	player: Object, effects, raws: Array, touched: Array, moved: bool
) -> Dictionary:
	var made := {"keys": [], "why": ""}
	if typeof(effects) != TYPE_DICTIONARY:
		made.why = "effects are not a dictionary"
		return made
	var ids := {}
	for weapon in player.weapons:
		for effect in weapon.effects:
			ids[effect.get_id()] = true
	for raw in raws:
		var list = raw.get("effects") if typeof(raw) == TYPE_DICTIONARY else null
		for effect in list if typeof(list) == TYPE_ARRAY else []:
			if typeof(effect) == TYPE_DICTIONARY:
				ids[effect.get("effect_id")] = true
	var all := moved
	for key in touched:
		all = all or (key in effects and _related(effects[key], ids))
	for key in effects:
		var named: bool = typeof(key) == TYPE_STRING and not key.is_valid_integer()
		var key_hash := 0
		if named:
			key_hash = Keys.generate_hash(key)
		elif typeof(key) in [TYPE_STRING, TYPE_INT, TYPE_REAL]:
			key_hash = int(key)
		var full: bool = RunData.effect_keys_full_serialization.has(key_hash)
		if not (key in touched or (all and full and _related(effects[key], ids))):
			continue
		var why := _list_why(player, key_hash, effects[key])
		if typeof(key) != TYPE_STRING or named:
			why = "a key that is not a hash"
		if why != "":
			made.why = "effects key %s: %s" % [key, why]
			return made
		made.keys.append(key)
	if made.keys.size() < touched.size():
		made.why = "an effects key is not in the part"
	return made


# Whether a serialized list (or one effect) of a full-serialization key has an element of ids.
static func _related(value, ids: Dictionary) -> bool:
	for element in value if typeof(value) == TYPE_ARRAY else [value]:
		if typeof(element) == TYPE_DICTIONARY and ids.has(element.get("effect_id")):
			return true
	return false


# "" when _deserialize_effects makes key_hash's value of serialized as it is, on a player that has
# the key (else it would go to the end of the dictionary or be left out); else why not.
static func _list_why(player: Object, key_hash: int, serialized) -> String:
	if not player.effects.has(key_hash):
		return "the player does not have it"
	if RunData.effect_keys_with_weapon_stats.has(key_hash):
		return "" if typeof(serialized) == TYPE_ARRAY else "not a list"
	if not RunData.effect_keys_full_serialization.has(key_hash):
		return "not a list of objects"
	if typeof(serialized) == TYPE_ARRAY:
		return ""
	if typeof(serialized) != TYPE_DICTIONARY:
		return "neither a list nor an effect"
	if key_hash == Keys.burn_chance_hash or effect_class(serialized.get("effect_id")) != null:
		return ""
	return "an effect this game does not have"


# The game's effect script of an effect id (_get_or_deserialize_effect's scan), or null.
static func effect_class(effect_id):
	for effect in ItemService.effects:
		if effect.get_id() == effect_id:
			return effect
	return null


# The values of keys (list_keys, in the part's order) as a whole deserialize makes them for player
# with weapons (the new list, kept objects and new ones), by key hash, each converted as
# deserialize converts the dictionary; null when a key comes out missing (nothing is changed).
# The game's own functions decide on deep copies: _cache_effect_hashes once, then per key in order
# _deserialize_effects, so weapon effects are taken in a whole deserialize's order. slots (key ->
# the kept list after its patches, RunApply._list_slots, or null) keeps the objects of elements
# that did not move and cannot be a weapon's: an element whose effect id, key and text key are no
# weapon effect's (_print), or whose hash _get_or_deserialize_effect finds no weapon effect for,
# and whose kept object is no weapon's own. Every other element goes through
# _get_or_deserialize_effect as in the game. New effect objects are settled here.
static func rebuild(
	player: Object, keys: Array, effects: Dictionary, weapons: Array, slots: Dictionary
):
	if keys.empty():
		return {}
	var hashes := {}
	player._cache_effect_hashes(weapons, hashes)
	var texts := {}  # _print of the weapon effects
	var owned := {}  # instance ids of the kept weapons' effects (before this state)
	for list in hashes.values():
		for effect in list:
			texts[_print(effect.get_id(), effect.key, effect.text_key)] = true
	for weapon in player.weapons:
		for effect in weapon.effects:
			owned[effect.get_instance_id()] = true
	var made := {}
	var fresh := []  # new effect objects, settled as EffectArgs.settle(state, false) does
	for key in keys:
		var key_hash := int(key)
		var value
		if slots.get(key) is Array:
			value = _kept_list(player, effects[key], slots[key], hashes, texts, owned, fresh)
		else:
			var result: Dictionary = player._deserialize_effects({key: _copy(effects[key])}, hashes)
			if not result.has(key_hash):
				return null
			value = result[key_hash]
			if RunData.effect_keys_full_serialization.has(key_hash):
				fresh += value if typeof(value) == TYPE_ARRAY else [value]
		made[key_hash] = Utils.convert_dictionary_to_hash({key_hash: value}, true)[key_hash]
	EffectArgs.settle_effects(fresh, false)
	return made


# One list of a full-serialization key as _deserialize_effects makes it (see rebuild); its new
# objects appended to fresh.
static func _kept_list(
	player: Object, serialized: Array, slots: Array, hashes: Dictionary, texts: Dictionary,
	owned: Dictionary, fresh: Array
) -> Array:
	var list := []
	for i in serialized.size():
		var element = serialized[i]
		if typeof(element) != TYPE_DICTIONARY:
			continue
		var slot = slots[i]
		if slot != null and not owned.has(slot.get_instance_id()):
			# Equal sorted JSON needs equal strings: an element whose print no weapon effect has
			# cannot take a weapon's object, and needs no hash.
			var text := _print(element.get("effect_id"), element.get("key"), element.get("text_key"))
			if not texts.has(text):
				list.push_back(slot)
				continue
			var found = hashes.get(player._unsorted_dictionary_hash(element))
			if not (found and found.size() > 0 and found.back().get_id() == element.effect_id):
				list.push_back(slot)
				continue
		var instance = player._get_or_deserialize_effect(element.duplicate(true), hashes)
		if instance:
			list.push_back(instance)
			fresh.append(instance)
	return list


# An effect's effect id, key and text key as one text, a value that is not a String as "?" (equal
# texts are needed for an equal sorted JSON, not enough).
static func _print(effect_id, key, text_key) -> String:
	var parts := []
	for value in [effect_id, key, text_key]:
		parts.append(value if typeof(value) == TYPE_STRING else "?")
	return "\n".join(PoolStringArray(parts))


# Whether data (a player part) has SET_FIELDS in the shapes PlayerRunData.deserialize reads
# without a script error: else the player is deserialized, as before.
static func fields_readable(data: Dictionary) -> bool:
	for field in SET_FIELDS:
		if not data.has(field):
			return false
	if typeof(data.active_sets) != TYPE_DICTIONARY:
		return false
	for list in [data.active_set_effects, data.additional_weapon_effects]:
		if typeof(list) != TYPE_ARRAY:
			return false
	for entry in data.active_set_effects:
		if typeof(entry) != TYPE_ARRAY or entry.size() < 2 or typeof(entry[1]) != TYPE_DICTIONARY:
			return false
	for field in ["unique_effects", "tier_iv_weapon_effects", "tier_i_weapon_effects"]:
		var least := 1 if field == "unique_effects" else 2
		if typeof(data[field]) != TYPE_ARRAY:
			return false
		for entry in data[field]:
			if typeof(entry) != TYPE_ARRAY or entry.size() < least:
				return false
			for i in least:
				if not typeof(entry[i]) in [TYPE_INT, TYPE_REAL, TYPE_STRING]:
					return false
	return true


# HOT's and WARM's fields of plan.rest on player, as PlayerRunData.deserialize sets them on a new
# one. lists: rebuild's values for plan.lists.
static func warm(store, player: Object, plan: Dictionary, lists: Dictionary, hot: Array) -> void:
	var data: Dictionary = plan.rest
	for field in plan.fields:
		if field in hot:  # a HOT one (only items moved: none)
			store._set_hot(player, data)
			break
	if "effects" in plan.fields:
		for key in plan.effects:
			var key_hash := int(key)
			# _deserialize_effects copies the value, deserialize then converts the whole dictionary.
			var value = _copy(data.effects[key])
			player.effects[key_hash] = Utils.convert_dictionary_to_hash({key_hash: value}, true)[
				key_hash
			]
	for key_hash in lists:  # rebuild settled their new objects
		player.effects[key_hash] = lists[key_hash]
	var made := []  # new set effects, settled as EffectArgs.settle(state, false) does
	if "appearances" in plan.fields:
		var appearances := []
		for appearance in data.appearances:
			var appearance_data = ItemAppearanceData.new()
			appearance_data.deserialize_and_merge(_copy(appearance))
			appearances.push_back(appearance_data)
		player.appearances = appearances
	if "upgrades_taken" in plan.fields:
		player.upgrades_taken = Utils.convert_to_hash_array(data.upgrades_taken.duplicate())
	if "banned_items" in plan.fields:
		player.banned_items = data.banned_items.duplicate()
	if "active_sets" in plan.fields:
		var sets: Dictionary = data.active_sets.duplicate(true)
		for k in sets.keys():
			sets[int(k)] = int(sets[k])  # String and int keys side by side, as the game leaves them
		player.active_sets = sets
	if "active_set_effects" in plan.fields:
		var set_effects := []
		for entry in data.active_set_effects:
			var effect = effect_class(entry[1].get("effect_id"))
			if effect != null:
				var instance = effect.new()
				instance.deserialize_and_merge(_copy(entry[1]))
				set_effects.push_back([entry[0], instance])
				made.append(instance)
		player.active_set_effects = set_effects
	if "unique_effects" in plan.fields:
		var unique: Array = _copy(data.unique_effects)
		for effect in unique:
			effect[0] = int(effect[0])
		player.unique_effects = unique
	if "additional_weapon_effects" in plan.fields:
		player.additional_weapon_effects = Utils.duplicate_and_cast_id(
			_copy(data.additional_weapon_effects)
		)
	for field in ["tier_iv_weapon_effects", "tier_i_weapon_effects"]:
		if field in plan.fields:
			var tiers: Array = _copy(data[field])
			for effect in tiers:
				effect[0] = int(effect[0])
				effect[1] = int(effect[1])
			player.set(field, tiers)
	EffectArgs.settle_effects(made, false)


# Per player of state, per key of RunData.effect_keys_full_serialization it has, per element of
# its list (one effect: a list of one) the [weapon index, effect index] of the weapon effect that
# element is, or -1. Two states whose players serialize alike and have the same sharing are what
# a whole deserialize makes (RunStore._verified compares it).
static func sharing(state: Dictionary) -> Array:
	var result := []
	var players = state.get("players_data")
	for player in players if typeof(players) == TYPE_ARRAY else []:
		if not player is Object:
			result.append(null)
			continue
		var places := {}
		for w in player.weapons.size():
			var effects: Array = player.weapons[w].effects
			for e in effects.size():
				if effects[e] is Object:
					places[effects[e].get_instance_id()] = [w, e]
		var lists := []
		for key in RunData.effect_keys_full_serialization:
			if not player.effects.has(key):
				continue
			var value = player.effects[key]
			var shared := []
			for element in value if typeof(value) == TYPE_ARRAY else [value]:
				shared.append(places.get(element.get_instance_id(), -1) if element is Object else -1)
			lists.append([key, shared])
		result.append(lists)
	return result


static func _copy(value):
	if typeof(value) == TYPE_ARRAY or typeof(value) == TYPE_DICTIONARY:
		return value.duplicate(true)
	return value
