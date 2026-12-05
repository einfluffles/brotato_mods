extends Reference
# Part of suite run_apply (run_apply_tests.gd): a kept player whose weapons or effect lists move
# (sync/run_warm.gd). Every step is compared with a whole deserialize: the store's oracle (which
# also compares which list elements are a weapon's own effect objects, RunWarm.sharing), the
# type-exact RunApply.mismatch, RunWarm.sharing again and the host's state (RunOracle); and
# counted: partial up, no player deserialized. What still deserializes the player: each exact and
# counted by its reason. The time of a weapon added against the deserialize mode.
#
# The game's weapons put no effect of theirs into a list of a full-serialization key (1.2.0.6),
# but PlayerRunData.deserialize gives such a list a weapon's own object wherever an element hashes
# as that weapon's effect (an item's equal effect, a mod's). The test puts the effects of one
# weapon kind into a list once (_with_list), as such a source would; later copies of that kind and
# their removal move which object the unchanged list holds.

const RunApply := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_apply.gd")
const RunWarm := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_warm.gd")
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const P := 1
const TIMED := 5
const LIST_EFFECTS := 100  # effect objects under full-serialization keys in the timed player
const MECA_DLC := "primal_dread"
const CASES := [
	"a weapon added",
	"a weapon with effects in a list added",
	"a second copy of it added",
	"the first of two equal ones removed",
	"a copy to combine added",
	"combine",
	"recycle",
	"meca upgrade",
	"a set's first weapon",
	"a set from 1 to 2",
	"a set from 2 to 1",
	"items with weapon effects bought",
	"a tier I weapon under them",
	"a tier IV weapon under them",
	"an item with a structure bought",
	"a wave's damage and a weapon added",
	"the game wrote on the weapons, a weapon added",
]

var t: Node
var link_class  # run_apply_tests.gd's Link
var serialized: FuncRef  # the run state as the host serializes it
var _list_weapon = null  # a weapon kind whose effects the test puts into _list_key's list
var _list_key: int = Keys.explode_on_hit_hash
var _set_weapon = null
var _original := []  # the weapon objects P had: never written on
var _notes := []
var _state := {}  # the client's last run state (_step)
var _most_shared := 0  # list elements of P that are a weapon's own effect, most in one state


func _init(test_mod: Node, link, serialize: FuncRef) -> void:
	t = test_mod
	link_class = link
	serialized = serialize


func run() -> void:
	var original = RunData.players_data[P]
	RunData.players_data[P] = original.duplicate()  # its lists change here, not the run's
	_original = original.weapons.duplicate()
	for p in RunData.get_player_count():  # an item this game leaves out (_test_fallbacks)
		for item in RunData.players_data[p].items.duplicate():
			if item.my_id == "item_bt_unknown":
				RunData.remove_item(item, p)
	_list_weapon = _weapon_where("effects")
	_set_weapon = _weapon_where("set")
	if _list_weapon == null or _set_weapon == null:
		t._check(false, "warm player: weapons with effects and with a set of their own")
	else:
		_cases()
		_fallbacks()
		_numbers()
	RunData.players_data[P] = original
	RunData.reset_run_caches()
	LinkedStats.reset()


# Every case of CASES on the host's player P, one state each, kept and exact.
func _cases() -> void:
	var link = link_class.new()
	_state = link.step(serialized.call_func())
	var wrong := []
	for name in CASES:
		if _state.empty():
			wrong.append("%s: no state before it" % name)
			break
		if name.begins_with("the game wrote"):  # as a wave writes on the weapons it was given
			for weapon in _state.players_data[P].weapons:
				weapon.dmg_dealt_last_wave += 99
				weapon.tracked_value += 7
		var given = _state.players_data[P].duplicate()  # as resume_from_state hands it to RunData
		var before := _bytes_besides_weapons(given)
		var why := _change(name)
		if why == "":
			why = _step(link, true)
		if why == "" and _bytes_besides_weapons(given) != before:
			why = "the last state's RunData player changed"
		if why != "":
			wrong.append("%s: %s" % [name, why])
	t._check(
		wrong.empty() and _most_shared >= 1,
		(
			"warm player: %d steps of weapons and effect lists keep the player, exact, shared as a"
			% CASES.size()
			+ " whole deserialize shares (up to %d weapon effects in a list) %s %s"
			% [_most_shared, wrong, _notes]
		)
	)


# A player as the game serializes it but its weapons (the run's weapon objects are the state's:
# the game writes on them, and refresh_weapons sets them from the part).
static func _bytes_besides_weapons(player) -> PoolByteArray:
	var data: Dictionary = player.serialize()
	data.erase("weapons")
	return var2bytes(data)


# A change of one case on the host's player; "" or why it could not be made.
func _change(name: String) -> String:
	var player = RunData.players_data[P]
	match name:
		"a weapon added":
			RunData.add_weapon(_find(ItemService.weapons, "weapon_pistol_1"), P)
		"a weapon with effects in a list added", "a second copy of it added", "a copy to combine added":
			var copy = RunData.add_weapon(_list_weapon, P)
			# Each copy its own damage, so that no part version comes back (a version the store
			# still holds keeps the trail it was first made by).
			copy.dmg_dealt_last_wave = CASES.find(name) + 1
			if name.ends_with("in a list added"):
				_with_list(copy)
			# Else the list stays as it is: its element is now the new copy's object (a whole
			# deserialize gives the last weapon's first), with no patch of the list.
		"the first of two equal ones removed":  # its twin stays, the list too: the twin's object
			RunData.add_gold(1, P)  # its part never comes back to a version the store holds
			RunData.remove_weapon(_added(_list_weapon.my_id), P)
		"combine":
			var pair := []
			for weapon in player.weapons:
				if weapon.my_id == _list_weapon.my_id and not weapon in _original:
					pair.append(weapon)
			if pair.size() < 2:
				return "no pair to combine"
			pair[0].tracked_value = 3
			pair[1].tracked_value = 4
			RunData.combine_weapon(pair[0], pair[1], P)
		"recycle":
			var weapon = _added("")
			if weapon == null:
				return "no weapon to recycle"
			RunData.recycle_weapon(weapon, P)
		"meca upgrade":
			var weapon = player.weapons[0] if player.weapons.size() > 1 else null
			var pistol = _find(ItemService.weapons, "weapon_pistol_1")
			if ItemService.get_dlc_data_by_id(MECA_DLC) == null or weapon == null:
				_notes.append("meca upgrade: no %s here" % MECA_DLC)
				RunData.add_weapon(pistol, P)  # still a state with a weapon moved
				return ""
			RunData.players_data[P].meca_parts += 5
			var upgraded = RunData.meca_upgrade_weapon(weapon, pistol, P)
			if upgraded == null or player.weapons.back() == upgraded:
				return "not replaced at its index"
		"a set's first weapon", "a set from 1 to 2", "a set from 2 to 1":
			if name.ends_with("first weapon"):  # a set the player has none of now
				_set_weapon = _weapon_where("set")
			if _set_weapon == null:
				return "no weapon of a set the player has none of"
			var set_hash: int = _set_weapon.sets[0].my_id_hash
			var count: int = player.active_sets.get(set_hash, 0)
			if name.ends_with("2 to 1"):
				RunData.remove_weapon(_added(_set_weapon.my_id), P)
				RunData.add_gold(1, P)  # as above: no part version comes back
			else:
				RunData.add_weapon(_set_weapon, P).dmg_dealt_last_wave = count + 1
			var now: int = player.active_sets.get(set_hash, 0)
			if name.ends_with("1 to 2") and (count != 1 or now != 2):
				return "the set went from %d to %d" % [count, now]
			if name.ends_with("2 to 1") and (count != 2 or now != 1):
				return "the set went from %d to %d" % [count, now]
		"items with weapon effects bought":
			var found := 0
			for key in ["unique", "additional", "tier_iv", "tier_i"]:
				var item = _item_with("%s_weapon_effects" % key)
				if item != null:
					RunData.add_item(item, P)
					found += 1
			if found < 4:
				return "%d of 4 kinds of weapon effects found" % found
		"a tier I weapon under them":
			RunData.add_weapon(_find(ItemService.weapons, "weapon_knife_1"), P)
		"a tier IV weapon under them":
			var legendary = null
			for weapon in ItemService.weapons:
				if legendary == null and weapon.tier == Tier.LEGENDARY:
					legendary = weapon
			if legendary == null:
				return "no tier IV weapon"
			RunData.add_weapon(legendary, P)
		"an item with a structure bought":
			var turret = _item_with("structures")
			if turret == null:
				return "no item with a structure"
			var count: int = player.weapons.size()
			RunData.add_item(turret, P)
			if player.weapons.size() != count:
				return "a weapon moved"
		"a wave's damage and a weapon added":  # the runtime fields of kept weapons, list moved
			for weapon in player.weapons:
				if not weapon in _original:
					weapon.dmg_dealt_last_wave += 40
					weapon.on_tracked_value_updated(2)
			RunData.add_weapon(_find(ItemService.weapons, "weapon_pistol_1"), P)
		"the game wrote on the weapons, a weapon added":
			RunData.add_weapon(_find(ItemService.weapons, "weapon_pistol_1"), P)
	return ""


# The next state from the host's run on link: "" or what is wrong with it. warm: no player
# deserialized; else exactly one (link.store.last_rebuilt says why).
func _step(link, warm: bool) -> String:
	var store = link.store
	var counts := [store.partial, store.fallbacks, store.mismatches, store.players_rebuilt]
	var kept = store._players[P] if P < store._players.size() else null
	var data: Dictionary = serialized.call_func()
	var state: Dictionary = link.step(data)
	_state = state
	if state.empty():
		return "no run state"
	if store.partial != counts[0] + 1 or store.fallbacks != counts[1]:
		return "not partial (%s)" % store.last_fallback
	if store.mismatches != counts[2]:
		return "differs from the whole deserialize"
	if store.players_rebuilt != counts[3] + (0 if warm else 1):
		return "players deserialized: %d (%s)" % [
			store.players_rebuilt - counts[3], store.last_rebuilt
		]
	if warm and state.players_data[P] != kept:
		return "the player made again"
	var whole := RunApply.whole_state(store.raws(store._ids))
	var paths := RunApply.mismatch(state, whole)
	if not paths.empty():
		return "not type exact %s" % [paths]
	var shared: Array = RunWarm.sharing(whole)
	var places := 0
	for list in shared[P]:
		for place in list[1]:
			places += 1 if typeof(place) == TYPE_ARRAY else 0
	_most_shared = int(max(_most_shared, places))
	if var2bytes(RunWarm.sharing(state)) != var2bytes(shared):
		return "shares other objects with its weapons"
	paths = RunOracle.mismatch(data, state)
	return "" if paths.empty() else "not exact %s" % [paths]


# What still deserializes the player (inside a partial state) or the state: exact and counted.
func _fallbacks() -> void:
	var wrong := []
	for name in ["stale", "unknown", "effects key added", "a mod's field", "warm off"]:
		var link = link_class.new()
		var state: Dictionary = link.step(serialized.call_func())
		var expected := ""
		var unknown = null
		var added = Keys.generate_hash("bt_warm_test_effect")
		match name:
			"stale":  # the game wrote on a kept weapon's effect (set_projectile_effects)
				var written := false
				for weapon in state.players_data[P].weapons:
					if not written and not weapon.effects.empty():
						weapon.effects[0].value += 5
						written = true
				expected = "the game wrote"
			"unknown":
				unknown = _list_weapon.duplicate()
				unknown.my_id = "weapon_bt_unknown"
				expected = "does not have"
			"effects key added":
				RunData.players_data[P].effects[added] = 1
				expected = "added"
			"warm off":
				link.store.warm = false
				expected = "WARM is off"
		RunData.add_weapon(unknown if unknown != null else _set_weapon, P)
		var why := ""
		if name == "a mod's field":
			var counts := [link.store.fallbacks, link.store.partial]
			var data: Dictionary = serialized.call_func()
			data.players_data[P]["bt_foreign"] = 7
			state = link.step(data)
			if link.store.fallbacks != counts[0] + 1 or link.store.partial != counts[1]:
				why = "not counted as a fallback (%s)" % link.store.last_fallback
			elif not RunOracle.mismatch(link.data, state).empty():
				why = "not exact"
		else:
			why = _step(link, false)
			if why == "" and not expected in link.store.last_rebuilt:
				why = "deserialized for %s" % link.store.last_rebuilt
		RunData.players_data[P].effects.erase(added)
		if unknown != null:  # and back: the kept player lacks it (a list it no longer lines up with)
			RunData.remove_weapon(unknown, P)
			why += _exact(link)
		if why != "":
			wrong.append("%s: %s" % [name, why])
	t._check(
		wrong.empty(),
		"warm player: a stale weapon, an unknown weapon id, an effects key added, a mod's field"
		+ " and WARM off still deserialize, exact and counted %s" % [wrong]
	)


# "" when the next state is exact, else why not.
func _exact(link) -> String:
	var data: Dictionary = serialized.call_func()
	var state: Dictionary = link.step(data)
	if link.store.mismatches != 0 or not RunOracle.mismatch(data, state).empty():
		return "; not exact after it"
	return ""


# A late player (LIST_EFFECTS effect objects under full-serialization keys) takes a weapon: the
# client's state_for kept and set against its deserialize mode (WARM off), medians of TIMED fresh
# clients. Printed; kept at most a quarter of deserialized.
func _numbers() -> void:
	var turret = _item_with("structures")
	var player = RunData.players_data[P]
	for _i in LIST_EFFECTS * 2:
		if turret != null and _list_effects(player) < LIST_EFFECTS:
			RunData.add_item(turret, P)
	# A weapon whose effect sits in the large list (as a wrench's turret in a session's save),
	# then its twin: the list's element becomes the twin's object, every other one is kept.
	_with_list(RunData.add_weapon(_list_weapon, P), Keys.structures_hash)
	var before: Dictionary = serialized.call_func()
	RunData.add_weapon(_list_weapon, P)
	var after: Dictionary = serialized.call_func()
	var medians := {}
	var wrong := []
	for mode in ["kept", "deserialized"]:
		var times := []
		for _i in TIMED:
			var link = link_class.new()
			link.store.verify = false
			link.store.warm = mode == "kept"
			link.step(before)
			var run = bytes2var(link.send(after), false)
			link.store.ingest(run)
			link.store.raws(run.ids)
			var rebuilt: int = link.store.players_rebuilt
			var started := OS.get_ticks_usec()
			var state: Dictionary = link.store.state_for(run.ids)
			times.append(OS.get_ticks_usec() - started)
			if (link.store.players_rebuilt == rebuilt) != (mode == "kept"):
				wrong.append("%s: %s" % [mode, link.store.last_rebuilt])
			var whole := RunApply.whole_state(link.store.raws(run.ids))
			if var2bytes(RunWarm.sharing(state)) != var2bytes(RunWarm.sharing(whole)):
				wrong.append("%s: shares other objects" % mode)
			if not RunOracle.mismatch(after, state).empty():
				wrong.append("%s: not exact" % mode)
			# Freed here, not when the next round's state takes the name (inside its timing).
			state = {}
			whole = {}
			link = null
		times.sort()
		medians[mode] = times[TIMED / 2]
	var line := (
		"%d items, %d list effects: a twin weapon added, kept %.2f ms, deserialized %.2f ms"
		% [
			player.items.size(), _list_effects(player), medians.kept / 1000.0,
			medians.deserialized / 1000.0,
		]
	)
	t._check(
		wrong.empty() and _list_effects(player) >= LIST_EFFECTS,
		"warm player: a late player's weapon added, kept and deserialized, exact %s" % [wrong]
	)
	t._check(
		medians.kept * 4 <= medians.deserialized,
		"warm player: a weapon added to a late player kept in a quarter of its deserialize (%s)"
		% line
	)
	print("  info: client, " + line)


# Effect objects under the player's full-serialization keys.
static func _list_effects(player) -> int:
	var count := 0
	for key in RunData.effect_keys_full_serialization:
		var value = player.effects.get(key)
		count += value.size() if typeof(value) == TYPE_ARRAY else 0
	return count


# weapon's effects into the list of _list_key, as an equal item effect or a mod would put them.
func _with_list(weapon, key := 0) -> void:
	for effect in weapon.effects:
		RunData.players_data[P].effects[key if key != 0 else _list_key].append(effect)


# The first weapon of P this test added (of my_id, "": any).
func _added(my_id: String):
	for weapon in RunData.players_data[P].weapons:
		if not weapon in _original and (my_id == "" or weapon.my_id == my_id):
			return weapon
	return null


# A tier I weapon that combines and has effects ("effects"), or that has a set P has none of
# ("set"); null when the game has none.
static func _weapon_where(what: String):
	var player = RunData.players_data[P]
	for weapon in ItemService.weapons:
		if weapon.tier != Tier.COMMON or weapon.upgrades_into == null:
			continue
		if what == "effects" and not weapon.effects.empty():
			return weapon
		if what == "set" and weapon.effects.empty() and not weapon.sets.empty():
			var set = weapon.sets[0]
			var other := false  # a set of a weapon the cases add as well
			for my_id in ["weapon_pistol_1", "weapon_knife_1"]:
				for other_set in _find(ItemService.weapons, my_id).sets:
					other = other or other_set.my_id_hash == set.my_id_hash
			if not (other or player.active_sets.has(set.my_id_hash) or set.set_bonuses.empty()):
				return weapon
	return null


# An item or character with an effect stored under key (its key or its custom key), or a
# structure ("structures"); null when there is none.
static func _item_with(key: String):
	for list in [ItemService.items, ItemService.characters]:
		for item in list:
			for effect in item.effects:
				if key == "structures" and effect is StructureEffect:
					return item
				if effect.get("custom_key") == key or effect.get("key") == key:
					return item
	return null


static func _find(list: Array, my_id: String):
	for element in list:
		if element.my_id == my_id:
			return element
	return list[0]
