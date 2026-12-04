extends Reference
# Suite run_apply: a client applying a patched run part to its live run state instead of a full
# deserialize (sync/run_apply.gd), checked against the full deserialize, and its fallbacks; the
# check of a patched part from its base's chunks (RunPipeline.tree / patched / tree_sum).

const RunDiff := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_diff.gd")
const RunGearIds := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_gear_ids.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunFixture := preload("res://mods-unpacked/einfluffles-TogetherTests/run_fixture.gd")
const RunCache := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_cache.gd")
const RunSender := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_sender.gd")
const RunStore := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_store.gd")
const RunApply := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_apply.gd")
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const Replay := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay.gd")
const FUZZ_ROUNDS := 300
const FUZZ_STEPS := 6
const LATE_ITEMS := 240  # per player, as run_delta_late.gd
const TIMED := 7
const APPLY_TIMED := 5
const PEER := 4646
const OFFERS := 4  # offered items per player
const WAVE_VALUE := 3
const DINO := "item_hungry_hungry_dinosaur"
const LOADER_EXTENSION := (
	"res://mods-unpacked/einfluffles-TogetherTests/fixtures/loader_extension.gd"
)

var t: Node
var _fixture = RunFixture.new()
var _offers := []  # per player [[item, wave value], ...]: the shop's arguments
var _rolls := 0


# A host (RunCache, RunSender) and one client's RunStore, compared with a whole deserialize after
# every partial state under RunOracle (Replay.Compare).
class Link:
	extends Reference
	var cache = RunCache.new("apply")
	var sender = RunSender.new()
	var store = RunStore.new()
	var data := {}

	func _init() -> void:
		RunPipeline.host_gear_ids().clear()
		sender.reset()
		store.verify = true
		store.oracle = Replay.Compare.new()

	# The client's run state after the host serialized data and sent it.
	func step(serialized: Dictionary) -> Dictionary:
		return take(send(serialized))

	# The run as sent for serialized (var2bytes).
	func send(serialized: Dictionary) -> PoolByteArray:
		data = serialized
		cache.update(data)
		sender.offer(cache)
		var bytes := var2bytes(sender.run_for(PEER))
		sender.commit(PEER)
		return bytes

	# The client's run state from bytes, as the replay times it (decode, parse, deserialize).
	func take(bytes: PoolByteArray) -> Dictionary:
		var run = bytes2var(bytes, false)
		if not store.ingest(run):
			return {}
		store.raws(run.ids)
		return store.state_for(run.ids)


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	_test_tree_fuzz()
	_test_tree_shapes()
	_test_paths("base game")
	_fixture.setup(t)
	_test_player_fields()
	_test_paths("both DLCs")
	_test_dinosaurs()
	_test_fallbacks()
	_test_trail_bound()
	_test_game_writes()
	_test_mismatch()
	_test_loader_extended()
	_late_gear()
	_tree_numbers()
	_apply_numbers()
	_fixture.teardown()
	yield(t.get_tree(), "idle_frame")


# Every path kind RunApply follows, one step each, against the whole deserialize (the store's
# oracle) and the host's run state (RunOracle): which objects it keeps and which it makes anew.
func _test_paths(label: String) -> void:
	_rolls = 0
	_offers = [_roll(0), _roll(1)]
	for p in 2:
		_drop_lost(p)  # the test mod's run has a DLC item without the DLC
		for i in 12:  # patches under half of the part
			RunData.add_item(ItemService.items[(11 + i * 5 + p) % ItemService.items.size()], p)
	var link := Link.new()
	var state := link.step(_serialized())
	var wrong := []
	if state.empty():
		t._check(false, "partial apply, %s: a first run state" % label)
		return
	var common := [
		RunData.current_wave,
		RunData.loot_aliens_killed_this_run,
		RunData.challenges_completed_this_run.duplicate(),
		RunData.current_background,
	]
	var steps := [
		"s: reroll p0",
		"s: lock p1",
		"t: a tracked value",
		"c: a wave's end",
		"c: a challenge and the background",
		"p hot: gold",
		"p warm: an effect, upgrades, bans",
		"g splice: an item bought",
		"g splice: an item removed from the middle",
		"g weapons: a wave's damage",
		"g weapons: a weapon added",
		"p other: active sets",
	]
	for name in steps:
		var before := state
		var counts := [link.store.partial, link.store.fallbacks, link.store.mismatches]
		var why := _change(name)
		state = link.step(_serialized())
		var problem := _kept(name, before, state)
		if state.empty():
			problem = "no run state"
		elif link.store.partial != counts[0] + 1 or link.store.fallbacks != counts[1]:
			problem = "not partial (%s)" % link.store.last_fallback
		elif link.store.mismatches != counts[2]:
			problem = "differs from the whole deserialize"
		elif not RunOracle.mismatch(link.data, state).empty():
			problem = "not exact: %s" % [RunOracle.mismatch(link.data, state)]
		if why != "" or problem != "":
			wrong.append("%s: %s%s" % [name, why, problem])
	RunData.current_wave = common[0]
	RunData.loot_aliens_killed_this_run = common[1]
	RunData.challenges_completed_this_run = common[2]
	RunData.current_background = common[3]
	t._check(
		wrong.empty(),
		"partial apply, %s: %d path kinds exact, objects kept where they did not move %s"
		% [label, steps.size(), wrong]
	)


# A run change of one path kind on the host's RunData; "" or why it could not be made.
func _change(name: String) -> String:
	var players: Array = RunData.players_data
	match name:
		"s: reroll p0":
			_offers[0] = _roll(0)
		"s: lock p1":
			RunData.lock_player_shop_item(_offers[1][0][0], WAVE_VALUE, 1)
		"t: a tracked value":
			var key = RunData.tracked_item_effects[0].keys()[0]
			RunData.add_tracked_value(0, key, 3)
		"c: a wave's end":  # the wave number and a counter of part c, nothing else
			RunData.current_wave += 1
			RunData.loot_aliens_killed_this_run += 2
		"c: a challenge and the background":
			var challenge = null
			for data in ChallengeService.challenges:
				if challenge == null and not data in RunData.challenges_completed_this_run:
					challenge = data
			var background = null
			for data in ItemService.backgrounds:
				if background == null and data != RunData.current_background:
					background = data
			if challenge == null or background == null:
				return "no challenge or background to change to"
			RunData.challenges_completed_this_run.append(challenge)
			RunData.current_background = background
		"p hot: gold":
			RunData.add_gold(13, 1)
		"p warm: an effect, upgrades, bans":
			players[0].effects[Keys.stat_luck_hash] += 3
			players[0].upgrades_taken.append(Keys.generate_hash("upgrade_bt_test"))
			players[0].banned_items.append(_offers[0][1][0].my_id)
		"g splice: an item bought":
			RunData.add_item(_offers[0][0][0], 0)
		"g splice: an item removed from the middle":
			var items: Array = players[1].items
			if items.size() < 3:
				return "too few items"
			RunData.remove_item(items[items.size() / 2], 1)
		"g weapons: a wave's damage":  # RunData.add_weapon_dmg_dealt, a tracked value
			for p in 2:
				for weapon in players[p].weapons:
					weapon.dmg_dealt_last_wave += 40 + p
			if not players[1].weapons.empty():
				players[1].weapons[0].on_tracked_value_updated(2)
		"g weapons: a weapon added":
			RunData.add_weapon(_find(ItemService.weapons, "weapon_knife_1"), 1)
		"p other: active sets":
			players[0].active_sets[Keys.generate_hash("set_bt_test")] = 1
	return ""


# "" or which object a step should have kept (or made anew) and did not.
static func _kept(name: String, before: Dictionary, after: Dictionary) -> String:
	if before.empty() or after.empty():
		return ""
	var old: Array = before.players_data
	var new: Array = after.players_data
	match name:
		"s: reroll p0":
			if after.shop_items[1][0][0] != before.shop_items[1][0][0]:
				return "p1's offered items made again"
			if after.shop_items[0][0][0] == before.shop_items[0][0][0]:
				return "p0's offered items kept"
		"p hot: gold", "p warm: an effect, upgrades, bans":
			if new[0] != old[0] or new[1] != old[1]:
				return "a player made again"
		"c: a wave's end", "c: a challenge and the background":
			if new[0] != old[0] or new[1] != old[1]:
				return "a player made again"
			if after.shop_items[0][0][0] != before.shop_items[0][0][0]:
				return "offered items made again"
			var challenges: Array = after.challenges_completed_this_run
			if name.ends_with("wave's end"):
				if after.current_background != before.current_background:
					return "the background looked up again"
			elif challenges.empty() or not challenges.back() in ChallengeService.challenges:
				return "the challenge is not the game's object"
			elif not after.current_background in ItemService.backgrounds:
				return "the background is not the game's object"
		"g splice: an item bought", "g splice: an item removed from the middle":
			var p := 0 if name.ends_with("bought") else 1
			if new[p] != old[p]:
				return "the player made again"
			var shared := 0
			for item in new[p].items:
				shared += 1 if item in old[p].items else 0
			if shared != int(min(old[p].items.size(), new[p].items.size())):
				return "items made again (%d kept)" % shared
		"g weapons: a wave's damage":
			for p in 2:
				if new[p] != old[p]:
					return "player %d made again" % p
		"g weapons: a weapon added", "p other: active sets":
			var p := 1 if name.begins_with("g") else 0
			if new[p] == old[p]:
				return "the player not deserialized"
			for item in new[p].items:
				if not item in old[p].items:
					return "items made again"
	return ""


# Each copy of the Hungry Hungry Dinosaur keeps its own fruits eaten and damage dealt (game
# 1.2.0.6: a HungryHungryDinosaurEffect of its own in the player's pets, which the item's tooltip
# finds by the copy's rank among the player's dinosaurs). A client's run state has every copy's,
# in order, after a full send and after each patch: a buy, a third dinosaur, a reroll, a meal
# under the level-up panels, a wave's end, a sale. Game 1.2.0.4 keeps no state per copy: the
# same steps, exact.
func _test_dinosaurs() -> void:
	var dino = _find(ItemService.items, DINO)
	if dino.my_id != DINO:
		t._check(false, "dinosaurs: %s is in the game" % DINO)
		return
	_offers = [_roll(0), _roll(1)]
	var count: int = RunData.players_data[0].items.size()
	RunData.add_item(dino, 0)
	RunData.add_item(dino, 0)
	_feed_dinos([[7, 120], [2, 15]])
	var link := Link.new()
	var wrong := []
	_check_dinos("full", link, link.step(_serialized()), wrong)
	var steps := ["buy", "dinosaur bought", "reroll", "meal", "wave end", "sale"]
	for name in steps:
		match name:
			"buy":
				RunData.add_item(_offers[0][0][0], 0)
			"dinosaur bought":
				RunData.add_item(dino, 0)
			"reroll":
				_offers[0] = _roll(0)
			"meal":  # the first copy eats and bites (HungryHungryDinosaur.eat, _on_Hitbox_hit)
				_feed_dinos([[8, 135]])
				RunData.add_tracked_value(0, Keys.item_hungry_hungry_dinosaur_hash, 1, 1)
			"wave end":
				RunData.current_wave += 1
			"sale":
				RunData.remove_item(_dinos(RunData.players_data[0])[1], 0)
		_check_dinos(name, link, link.step(_serialized()), wrong)
	RunData.current_wave -= 1
	var copies: Array = _states(RunData.players_data[0])
	var own: bool = copies.size() >= 2 and copies[0][0] != null
	if own and copies[0] == copies[1]:
		wrong.append("the host's copies are alike")
	for item in RunData.players_data[0].items.slice(count, RunData.players_data[0].items.size()):
		RunData.remove_item(item, 0)
	t._check(
		wrong.empty(),
		(
			"dinosaurs: every copy's own state (%s) on the client, %d steps exact (%d partial) %s"
			% [
				"fruits, damage" if own else "none in this game",
				steps.size() + 1,
				link.store.partial,
				wrong,
			]
		)
	)


# What eat and a bite leave on player 0's dinosaur copies: [fruits eaten, damage dealt] each, in
# the order of its pets (game 1.2.0.6; nothing in 1.2.0.4).
static func _feed_dinos(values: Array) -> void:
	var pets := []
	for pet in RunData.get_player_effect(Keys.stat_pets_hash, 0):
		if pet is HungryHungryDinosaurEffect and "fruits_eaten" in pet:
			pets.append(pet)
	for i in min(values.size(), pets.size()):
		pets[i].fruits_eaten = values[i][0]
		pets[i].damage_dealt = values[i][1]


func _check_dinos(name: String, link: Link, state: Dictionary, wrong: Array) -> void:
	if state.empty():
		wrong.append("%s: no run state" % name)
		return
	var exact: Array = RunOracle.mismatch(link.data, state)
	var host := _states(RunData.players_data[0])
	var client := _states(state.players_data[0])
	var items := [_dinos(RunData.players_data[0]).size(), _dinos(state.players_data[0]).size()]
	if not exact.empty():
		wrong.append("%s: not exact %s" % [name, exact])
	elif link.store.mismatches != 0:
		wrong.append("%s: differs from the whole deserialize" % name)
	elif host != client or items[0] != items[1] or items[0] != host.size():
		wrong.append("%s: copies %s %s, host %s %s" % [name, items[1], client, items[0], host])


# [fruits eaten, damage dealt, added by a mutation] of player's dinosaur pets, in order.
static func _states(player) -> Array:
	var states := []
	for pet in player.effects.get(Keys.stat_pets_hash, []):
		if pet is HungryHungryDinosaurEffect:
			var mutation = pet.get("added_by_mutation")
			states.append([pet.get("fruits_eaten"), pet.get("damage_dealt"), mutation])
	return states


static func _dinos(player) -> Array:
	var found := []
	for item in player.items:
		if item.my_id == DINO:
			found.append(item)
	return found


# A patch over RunStore.TRAIL_PATCH is applied but not remembered (the trail is not in the store's
# held bytes): the next state deserializes that player, exact.
func _test_trail_bound() -> void:
	var link := Link.new()
	var banned: Array = RunData.players_data[1].banned_items
	banned.append(_text("x", 4 * RunStore.TRAIL_PATCH))
	link.step(_serialized())
	banned.append(_text("y", RunStore.TRAIL_PATCH + 100))
	var data := _serialized()
	var run = bytes2var(link.send(data), false)
	var patched: bool = run.parts.has("p1") and run.parts.p1.has("base")
	link.store.ingest(run)
	var version: Dictionary = link.store._find("p1", run.ids.p1)
	var state: Dictionary = link.store.state_for(run.ids)
	t._check(
		(
			patched
			and not version.empty()
			and version.trail.empty()
			and link.store.partial == 1
			and RunOracle.mismatch(data, state).empty()
		),
		"partial apply: a patch over %d B is not remembered, the player deserialized, exact"
		% RunStore.TRAIL_PATCH
	)
	banned.resize(banned.size() - 2)


static func _text(letter: String, length: int) -> String:
	var text := letter
	while text.length() < length:
		text += text
	return text


# The game writes on the objects of a run state it was given, which a client keeps for the next
# one: in a battle a weapon's damage and tracked value, and a projectile effect's value
# (WeaponService.set_projectile_effects). The next state has the host's values again: when another
# player moved (partial), when the player itself moved (hot), at a wave's end (part c moved,
# partial) and the full way (a mod's loader).
func _test_game_writes() -> void:
	_offers = [_roll(0), _roll(1)]
	var link := Link.new()
	var state := link.step(_serialized())
	var wrong := []
	for case in ["other player", "hot", "effect", "wave end", "full way"]:
		var weapon = null
		for candidate in state.players_data[0].weapons:
			if weapon == null and (case != "effect" or not candidate.effects.empty()):
				weapon = candidate
		if weapon == null:
			wrong.append("%s: no weapon" % case)
			continue
		weapon.dmg_dealt_last_wave += 99
		weapon.on_tracked_value_updated(3)
		if case == "effect":
			weapon.effects[0].value += 5
		match case:
			"hot":
				RunData.add_gold(1, 0)
			"wave end":
				RunData.current_wave += 1
			"full way":
				link.store.loader = LOADER_EXTENSION
				RunData.add_gold(1, 1)
			_:
				RunData.add_gold(1, 1)
		var counts := [link.store.mismatches, link.store.partial]
		var data := _serialized()
		state = link.step(data)
		var partial: bool = link.store.partial == counts[1] + 1
		if link.store.mismatches != counts[0] or partial != (case != "full way"):
			wrong.append("%s: %s" % [case, link.store.last_fallback])
		elif not RunOracle.mismatch(data, state).empty():
			wrong.append("%s: not exact" % case)
	RunData.current_wave -= 1
	t._check(
		wrong.empty(),
		"partial apply: what the game writes on kept weapons is the host's again, exact %s" % [wrong]
	)


# The debug builds' own oracle (RunApply.mismatch) tells types apart, unlike a compare after a
# JSON round trip: two whole deserializes of a run are alike; a gold, an item's value, an offered
# item's wave value as a float and an effect as a float are each found.
func _test_mismatch() -> void:
	_offers = [_roll(0), _roll(1)]
	var link := Link.new()
	link.step(_serialized())
	var raws: Dictionary = link.store.raws(link.store._ids)
	var wrong := []
	if not RunApply.mismatch(RunApply.whole_state(raws), RunApply.whole_state(raws)).empty():
		wrong.append("alike")
	for name in ["gold", "item", "shop item", "effect type"]:
		var forged := RunApply.whole_state(raws)
		var player = forged.players_data[0]
		match name:
			"gold":
				player.gold += 1
			"item":
				player.items[0].value += 1
			"shop item":
				forged.shop_items[0][0][1] = float(forged.shop_items[0][0][1])
			"effect type":
				var luck = player.effects[Keys.stat_luck_hash]
				player.effects[Keys.stat_luck_hash] = float(luck) if luck is int else int(luck)
		if RunApply.mismatch(RunApply.whole_state(raws), forged).empty():
			wrong.append(name)
	t._check(wrong.empty(), "partial apply: RunApply.mismatch finds what differs %s" % [wrong])


# With a mod's extension of ProgressDataLoaderV3 (it may read any part) even a t-only change takes
# the full way (RunStore.loader names the script checked: here an extension of the game's).
func _test_loader_extended() -> void:
	var link := Link.new()
	link.step(_serialized())
	link.store.loader = LOADER_EXTENSION
	RunData.add_tracked_value(0, RunData.tracked_item_effects[0].keys()[0], 2)
	var data := _serialized()
	var state := link.step(data)
	t._check(
		(
			link.store.partial == 0
			and "extends" in link.store.last_fallback
			and RunOracle.mismatch(data, state).empty()
		),
		"partial apply: a mod's ProgressDataLoaderV3 sends a t-only change the full way, exact"
	)


# What does not follow: a field of part c that always goes the full way, a part that came whole,
# another mod's field in a player, a player whose items no longer line up with its part (one this
# game leaves out), and with verify, a partial state that differs (forged) gives the whole
# deserialize. Each exact.
func _test_fallbacks() -> void:
	_offers = [_roll(0), _roll(1)]
	var common := Link.new()
	common.step(_serialized())
	RunData.current_wave += 1
	var moved := _serialized()
	moved.has_run_state = 1  # still a run state to the game, but a field of RunApply.COMMON_WHOLE
	var common_state := common.step(moved)
	RunData.current_wave -= 1
	t._check(
		(
			common.store.fallbacks == 1
			and common.store.partial == 0
			and common.store.last_fallback == "part c: has_run_state moved"
			and RunOracle.mismatch(common.data, common_state).empty()
		),
		"partial apply: part c with has_run_state moved goes the full way, exact (%s)"
		% common.store.last_fallback
	)
	var link := Link.new()
	link.step(_serialized())
	var cases := {
		"whole": "came whole",
		"foreign": "a mod's",
		"lost": "do not line up",
	}
	var wrong := []
	for name in cases:
		var fallbacks: int = link.store.fallbacks
		var data := _serialized()
		match name:
			"whole":
				RunData.players_data[0].weapons[0].dmg_dealt_last_wave += 1
				data = _serialized()
				link.sender.forget(PEER)
			"foreign":
				data.players_data[1]["bt_foreign"] = 7
			"lost":
				# An item this game does not have (deserialize leaves it out), then one bought.
				var unknown = ItemService.items[3].duplicate()
				unknown.my_id = "item_bt_unknown"
				RunData.add_item(unknown, 0)
				link.step(_serialized())
				fallbacks = link.store.fallbacks
				RunData.add_item(ItemService.items[4], 0)
				data = _serialized()
		var state := link.step(data)
		if link.store.fallbacks != fallbacks + 1 or not cases[name] in link.store.last_fallback:
			wrong.append("%s: %s" % [name, link.store.last_fallback])
		elif not RunOracle.mismatch(link.data, state).empty():
			wrong.append("%s: not exact" % name)
	t._check(wrong.empty(), "partial apply: what it does not follow falls back, exact %s" % [wrong])
	var whole := Link.new()
	whole.step(_serialized())
	RunData.add_gold(5, 0)
	whole.sender.forget(PEER)
	var player_whole := whole.step(_serialized())
	t._check(
		whole.store.partial == 1 and RunOracle.mismatch(whole.data, player_whole).empty(),
		"partial apply: a player part that came whole is deserialized, the rest kept, exact"
	)
	var forged := Link.new()
	forged.store.oracle = Forged.new()
	forged.step(_serialized())
	RunData.add_gold(3, 1)
	var meta: String = RunStore.MISMATCHES
	var before: int = Engine.get_meta(meta) if Engine.has_meta(meta) else 0
	var state := forged.step(_serialized())
	t._check(
		(
			forged.store.mismatches == 1
			and forged.store.partial == 0
			and RunOracle.mismatch(forged.data, state).empty()
			and Engine.get_meta(meta) == before + 1
		),
		"partial apply: a state the oracle finds different is replaced by the whole deserialize"
	)
	# Forged: the test mod fails at its end on any other (mod_main._finish).
	if before == 0:
		Engine.remove_meta(meta)
	else:
		Engine.set_meta(meta, before)


# An oracle that finds every partial state different.
class Forged:
	extends Reference

	func compare(_partial: Dictionary, _whole: Dictionary) -> Array:
		return ["(forged)"]


# The shop's arguments with the current offers.
# RunApply.PLAYER_FIELDS names every field this game's PlayerRunData.serialize writes: a new one
# (game 1.2.0.5's ban_token_last_gain_wave) would send every player part the full way.
func _test_player_fields() -> void:
	var unknown := []
	for field in RunStateCodec.serialize().players_data[0]:
		if not field in RunApply.PLAYER_FIELDS:
			unknown.append(field)
	t._check(unknown.empty(), "every field the game writes on a player is known (%s)" % [unknown])


func _serialized() -> Dictionary:
	return RunStateCodec.serialize([_offers, [1, 2], [0, 1], [1, 1], [0, 0], [0, 1]])


# OFFERS items for player p, other ones on every call, and a weapon.
func _roll(p: int) -> Array:
	_rolls += 1
	var offers := []
	for i in OFFERS - 1:
		var item = ItemService.items[(_rolls * 7 + i * 3 + p) % ItemService.items.size()]
		offers.append([item, WAVE_VALUE])
	offers.append([ItemService.weapons[(_rolls * 5 + p) % ItemService.weapons.size()], WAVE_VALUE])
	return offers


# Takes player p's items this game cannot deserialize out of the run.
static func _drop_lost(p: int) -> void:
	for item in RunData.players_data[p].items.duplicate():
		if _lost(item.my_id):
			RunData.remove_item(item, p)


static func _lost(my_id: String) -> bool:
	for list in [ItemService.items, ItemService.characters]:
		for element in list:
			if element.my_id == my_id:
				return false
	return true


static func _find(list: Array, my_id: String):
	for element in list:
		if element.my_id == my_id:
			return element
	return list[0]


# A patched part's bytes from its base's chunks are var2bytes' bytes, their MD5 and size too, over
# chains of random patches (RunDiff, STRICT) of random parts with NaN, -0.0, infinities, 64-bit
# ints, empty containers, int and String keys side by side.
func _test_tree_fuzz() -> void:
	seed(61)
	var wrong := []
	var steps := 0
	for round_index in FUZZ_ROUNDS:
		var value := _random_part()
		var tree = RunPipeline.tree(value) if round_index % 2 == 0 else null
		for _step in FUZZ_STEPS:
			var next = _mutated(value)
			var node = RunDiff.diff(value, next, RunDiff.STRICT)
			if node == null:
				continue
			var applied = RunDiff.apply(value, node, RunDiff.STRICT)
			tree = RunPipeline.patched(tree, applied, node)
			steps += 1
			var bytes := var2bytes(applied)
			var sum := RunPipeline.tree_sum(tree)
			if RunPipeline.tree_bytes(tree) != bytes:
				wrong.append("round %d: bytes" % round_index)
			elif sum[0] != RunPipeline.md5(bytes) or sum[1] != bytes.size():
				wrong.append("round %d: MD5 or size" % round_index)
			value = applied
	t._check(
		wrong.empty() and steps > FUZZ_ROUNDS * 2,
		"check chunks: %d random patches give var2bytes' bytes and MD5 %s" % [steps, wrong.slice(0, 4)]
	)


# Patches of every node shape (whole values, splices, several splices, elements, keys added and
# removed, nodes it does not follow) on a part with a list and a dictionary one level down.
func _test_tree_shapes() -> void:
	var base := {
		"items": [{"a": 1}, {"b": NAN}, {"c": -0.0}, [], {}],
		"effects": {"1": 2, 1: "x", "big": 1 << 40, "inf": INF},
		"gold": 3,
	}
	var nodes := [
		["d", {"items": ["x", 1, 1, [{"z": 1 << 50}]]}, []],
		["d", {"items": ["m", [[0, 1, []], [5, 0, [{"e": -INF}, []]]]]}, []],
		["d", {"items": ["a", [[2, ["d", {"c": ["=", 0.0]}, []]]]]}, []],
		["d", {"items": ["=", []]}, []],
		["d", {"effects": ["d", {"1": ["=", null], "new": ["=", {}]}, ["inf"]]}, []],
		["d", {"gold": ["=", 4], "added": ["=", [NAN, -0.0]]}, ["effects"]],
		["=", {"other": true}],
	]
	var wrong := []
	for i in nodes.size():
		var applied = RunDiff.apply(base, nodes[i], RunDiff.STRICT)
		if applied == null:
			wrong.append("%d: does not apply" % i)
			continue
		for tree in [null, RunPipeline.tree(base)]:
			var made = RunPipeline.patched(tree, applied, nodes[i])
			if RunPipeline.tree_bytes(made) != var2bytes(applied):
				wrong.append(i)
			var again = RunPipeline.patched(made, applied, ["d", {}, []])
			if RunPipeline.tree_bytes(again) != var2bytes(applied):
				wrong.append("%d again" % i)
	var odd = RunPipeline.patched(RunPipeline.tree(base), base, ["?", 1])
	if RunPipeline.tree_bytes(odd) != var2bytes(base):
		wrong.append("an unknown node")
	t._check(wrong.empty(), "check chunks: every node shape gives var2bytes' bytes %s" % [wrong])


# A part as the fixture's are: lists of dictionaries, a dictionary of values, values.
func _random_part() -> Dictionary:
	var part := {}
	for i in 1 + randi() % 4:
		match randi() % 3:
			0:
				var list := []
				for _j in randi() % 8:
					list.append(_random_value(2))
				part["list%d" % i] = list
			1:
				var values := {}
				for j in randi() % 8:
					values[_random_key(j)] = _random_value(1)
				part["dict%d" % i] = values
			2:
				part[i if randi() % 2 == 0 else str(i)] = _random_value(0)
	return part


func _random_key(i: int):
	match randi() % 3:
		0:
			return i
		1:
			return str(i)
	return "key%d" % i


func _random_value(depth: int):
	var kinds := 12 if depth > 0 else 10
	match randi() % kinds:
		0:
			return null
		1:
			return randi() % 2 == 0
		2:
			return randi() % 100 - 50
		3:
			return (1 << 40) + randi()  # past 32 bits
		4:
			return randf() * 100.0
		5:
			return NAN
		6:
			return -0.0
		7:
			return INF if randi() % 2 == 0 else -INF
		8:
			return "s%d" % (randi() % 1000)
		9:
			return [] if randi() % 2 == 0 else {}
		10:
			var list := []
			for _i in randi() % 4:
				list.append(_random_value(depth - 1))
			return list
	var values := {}
	for i in randi() % 4:
		values[_random_key(i)] = _random_value(depth - 1)
	return values


# A changed copy of part (a value, a list's elements removed, inserted or changed, a key added or
# removed), sharing what it leaves alone.
func _mutated(part: Dictionary) -> Dictionary:
	var next := part.duplicate()
	var keys := next.keys()
	if keys.empty():
		next["new"] = _random_value(1)
		return next
	var key = keys[randi() % keys.size()]
	var value = next[key]
	match typeof(value):
		TYPE_ARRAY:
			var list: Array = value.duplicate()
			match randi() % 4:
				0:
					if not list.empty():
						list.remove(randi() % list.size())
				1:
					list.insert(randi() % (list.size() + 1), _random_value(2))
				2:
					list.append(_random_value(2))
				3:
					if not list.empty():
						list[randi() % list.size()] = _random_value(2)
			next[key] = list
		TYPE_DICTIONARY:
			var values: Dictionary = value.duplicate()
			var inner := values.keys()
			if inner.empty() or randi() % 3 == 0:
				values[_random_key(randi() % 20)] = _random_value(1)
			elif randi() % 2 == 0:
				values.erase(inner[randi() % inner.size()])
			else:
				values[inner[randi() % inner.size()]] = _random_value(1)
			next[key] = values
		_:
			if randi() % 4 == 0:
				next.erase(key)
			else:
				next[key] = _random_value(0)
	return next


# The fixture with a late run's gear, as run_delta_late.gd makes it.
static func _late_gear() -> void:
	seed(1)
	var curse = ItemService.get_dlc_data_by_id(RunFixture.CURSE_DLC)
	for p in 2:
		for i in LATE_ITEMS:
			var item = ItemService.items[(i * 13 + p) % ItemService.items.size()]
			if i % 2 == 1 and ItemService.can_item_be_cursed(item):
				item = curse.curse_item(item, 0, true, RunFixture.CURSE_MODIFIER)
			RunData.add_item(item, p)
	RunData.current_wave = 40


# The client's check of a late gear part (as sent, by id) and a player part, from the base's
# chunks: the first patch of a chain (the base has none), a later one (from the first one's),
# against var2bytes and MD5 of the whole result. Medians of TIMED, printed.
func _tree_numbers() -> void:
	var parts := RunPipeline.split(RunStateCodec.serialize())
	var gear: Dictionary = RunPipeline.compact("g0", parts.g0, RunGearIds.new())
	gear = bytes2var(var2bytes(RunPipeline.shape(gear)))
	var player: Dictionary = bytes2var(var2bytes(RunPipeline.shape(parts.p0)))
	var lines := []
	var same := true
	for case in [["gear, an item consumed", gear, "items"], ["player, xp", player, "current_xp"]]:
		var first_value := _changed(case[1], case[2], 1)
		var node = RunDiff.diff(case[1], first_value, RunDiff.STRICT)
		var applied = RunDiff.apply(case[1], node, RunDiff.STRICT)
		var later_value := _changed(applied, case[2], 2)
		var later_node = RunDiff.diff(applied, later_value, RunDiff.STRICT)
		var later = RunDiff.apply(applied, later_node, RunDiff.STRICT)
		var times := {"whole": [], "first": [], "later": []}
		for _i in TIMED:
			var started := OS.get_ticks_usec()
			RunPipeline.md5(var2bytes(applied))
			times.whole.append(OS.get_ticks_usec() - started)
			started = OS.get_ticks_usec()
			var first = RunPipeline.patched(null, applied, node)
			var sum: Array = RunPipeline.tree_sum(first)
			times.first.append(OS.get_ticks_usec() - started)
			same = same and sum[0] == RunPipeline.md5(var2bytes(applied))
			started = OS.get_ticks_usec()
			sum = RunPipeline.tree_sum(RunPipeline.patched(first, later, later_node))
			times.later.append(OS.get_ticks_usec() - started)
			same = same and sum[0] == RunPipeline.md5(var2bytes(later))
		var line: String = "%s (%d KB):" % [case[0], var2bytes(applied).size() / 1024]
		for step in times:
			times[step].sort()
			line += " %s %d" % [step, times[step][TIMED / 2]]
		lines.append(line + " usec")
	t._check(same, "check chunks: a late gear and player part's MD5 from chunks is var2bytes'")
	for line in lines:
		print("  info: check of a patched part: " + line)


# The client's time for a late run's reroll (the offers whole, gold), buy (an item spliced in,
# gold and stats, an offer gone) and level-up upgrade, with WARM fields and with HOT ones only (the
# plan's brief). As in a session, the client has seen the offered ids and patched each part before
# (no base checks, no first split of a part's chunks); "first": a new client that has not; "full":
# the way before RunApply (players whose parts moved deserialized, their unchanged items kept).
# Medians of TIMED fresh clients. Printed.
func _apply_numbers() -> void:
	_drop_lost(0)  # _test_fallbacks' item
	_offers = [_roll(0), _roll(1)]
	var states := [_serialized()]
	var first := _roll(0)
	_offers[0] = first
	RunData.add_item(_offers[1][1][0], 1)
	states.append(_serialized())
	_offers[0] = _roll(0)
	RunData.add_gold(-7, 0)
	states.append(_serialized())
	_offers[0] = first
	RunData.add_gold(-7, 0)
	states.append(_serialized())  # reroll
	var bought = _offers[1][0][0]
	_offers[1].remove(0)
	RunData.add_item(bought, 1)
	RunData.add_gold(-40, 1)
	states.append(_serialized())  # buy
	RunData.add_upgrade(ItemService.upgrades[5], 0)
	states.append(_serialized())  # upgrade
	# A wave's end as the first level-up panel sees it: part c (wave, a counter), gold and xp, the
	# weapons' damage of the wave (each player deserialized, its items kept).
	RunData.current_wave += 1
	RunData.loot_aliens_killed_this_run += 1
	for p in 2:
		RunData.add_gold(25, p)
		RunData.players_data[p].current_xp += 30
		for weapon in RunData.players_data[p].weapons:
			weapon.dmg_dealt_last_wave += 100
	states.append(_serialized())  # wave end
	RunData.current_wave -= 1
	var exact := true
	var not_partial := []
	var lines := []
	for mode in ["warm", "hot only", "warm, first", "full (before R6)"]:
		var line: String = "%s:" % mode
		for i in [3, 4, 5, 6]:
			var times := []
			for _round in APPLY_TIMED:
				var link := Link.new()
				link.store.verify = false
				link.store.warm = mode != "hot only"
				for before in range(0 if mode != "warm, first" else i - 1, i):
					link.step(states[before])
				if mode.begins_with("full"):
					link.store._kept = {}  # the full deserialize, kept items as before
				var bytes := link.send(states[i])
				var partial: int = link.store.partial
				var started := OS.get_ticks_usec()
				var state: Dictionary = link.take(bytes)
				times.append(OS.get_ticks_usec() - started)
				exact = exact and RunOracle.mismatch(states[i], state).empty()
				if not mode.begins_with("full") and link.store.partial != partial + 1:
					not_partial.append("%s %d: %s" % [mode, i, link.store.last_fallback])
			times.sort()
			var usec: int = times[APPLY_TIMED / 2]
			line += " %s %.2f ms" % [["reroll", "buy", "upgrade", "wave end"][i - 3], usec / 1000.0]
		lines.append(line)
	t._check(exact, "partial apply: a late run's reroll, buy, upgrade and wave end exact")
	t._check(
		not_partial.empty(),
		"partial apply: a late run's reroll, buy, upgrade and wave end built partially %s"
		% [not_partial]
	)
	for line in lines:
		print("  info: client, late run: " + line)


# A copy of part with field changed as a step of a shop or a level-up changes it: an item consumed
# (one removed from the middle, one appended), or xp and level.
static func _changed(part: Dictionary, field: String, step: int) -> Dictionary:
	var next := part.duplicate()
	if field == "items":
		var items: Array = part.items.duplicate()
		items.remove(40 * step)
		items.append(["item_bt_check_%d" % step])
		next["items"] = items
	else:
		next["current_xp"] = 12.5 * step
		next["current_level"] = 7 + step
	return next
