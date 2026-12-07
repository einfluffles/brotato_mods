extends Reference
# The shop pool (extensions/singletons/item_service.gd, an extension of the ItemService autoload):
# from wave 20 Crown stays with harvesting on, Piggy Bank with piggy_bank on, neither with the
# switch off; a player's ban still wins; the game's lifting of character bans is unchanged.
# Each roll's tier holds only the item and one other item that no filter removes, so "never" is
# exact and "offered" fails by chance with 2^-ROLLS.

const Settings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const Economy := preload("res://mods-unpacked/einfluffles-EndlessTests/economy_tests.gd")
const WAVES := [19, 20, 21, 35, 60]
const ROLLS := 40

var _t: Node = null


func run(t: Node):
	_t = t
	yield(t.get_tree(), "idle_frame")
	_extended()
	_items()
	_player_ban()
	_character_ban()
	_public_roll()
	RunData.reset()


func _extended() -> void:
	var script: Script = ItemService.get_script()
	_t.check(
		script.get_base_script() != null and ItemService.get("EndlessSettings") is Script,
		"the ItemService autoload runs the extension"
	)


func _items() -> void:
	for case in [["item_crown", Settings.HARVESTING], ["item_piggy_bank", Settings.PIGGY_BANK]]:
		var id: String = case[0]
		var rule: int = case[1]
		Economy.start_run(_t, [Economy.WELL_ROUNDED])
		for endless in [true, false]:
			for wave in WAVES:
				for on in ([true, false] if endless else [true]):
					RunData.is_endless_run = endless
					RunData.current_wave = wave
					Settings._write_run(Economy.rules_with(rule, on))
					var offered: bool = wave < RunData.nb_of_waves or (endless and on)
					var count := _offered(id)
					_t.check(
						(count > 0) == offered,
						"%s wave %d, %s %s: %s %s (%d of %d)" % [
							"endless" if endless else "not endless", wave, Settings.IDS[rule],
							"on" if on else "off", id, "offered" if offered else "never", count, ROLLS
						]
					)
	_t.check(
		ItemService.banned_items_for_endless == [Keys.item_piggy_bank_hash, Keys.item_crown_hash],
		"the game's endless list is back after the rolls"
	)


func _player_ban() -> void:
	Economy.start_run(_t, [Economy.WELL_ROUNDED])
	RunData.is_endless_run = true
	RunData.current_wave = 21
	Settings._write_run(Settings.defaults())
	RunData.players_data[0].banned_items.push_back(Keys.item_crown_hash)
	_t.check(_offered("item_crown") == 0, "a player's ban of Crown wins over harvesting")
	_t.check(_offered("item_piggy_bank") > 0, "while Piggy Bank, not banned, is offered")


# A character's own item bans: kept before wave 20, lifted from it, whatever the rules.
func _character_ban() -> void:
	var character = null
	var banned = null
	for candidate in ItemService.characters:
		if (
			candidate.banned_items.empty() or not candidate.wanted_tags.empty()
			or not candidate.banned_item_groups.empty()
		):
			continue
		Economy.start_run(_t, [candidate.my_id])
		if not RunData.get_player_effect(Keys.remove_shop_items_hash, 0).empty():
			continue
		banned = Economy.find(ItemService.get_items(), candidate.banned_items[0])
		if banned != null:
			character = candidate
			break
	_t.check(character != null, "a character that bans an item")
	if character == null:
		return
	RunData.is_endless_run = true
	for wave in [19, 20, 21]:
		for on in [true, false]:
			RunData.current_wave = wave
			var rules := Settings.defaults() if on else Settings.normalized(
				{"harvesting": false, "piggy_bank": false}
			)
			Settings._write_run(rules)
			var lifted: bool = wave >= RunData.nb_of_waves
			_t.check(
				(_offered(banned.my_id) > 0) == lifted,
				"%s's ban of %s at wave %d, rules %s: %s" % [
					character.my_id, banned.my_id, wave, "on" if on else "off",
					"lifted" if lifted else "kept"
				]
			)


# The game's own entry reaches the extension: tier 2 items sharing Crown's tag.
func _public_roll() -> void:
	Economy.start_run(_t, [Economy.WELL_ROUNDED])
	RunData.is_endless_run = true
	RunData.current_wave = 25
	Settings._write_run(Settings.defaults())
	var crown = Economy.find(ItemService.get_items(), "item_crown")
	var seen := false
	for _i in ROLLS * 5:
		var item = ItemService.get_rand_item_of_tier(crown.tier, 0, true, crown.tags)
		if item.my_id_hash == crown.my_id_hash:
			seen = true
			break
	_t.check(seen, "get_rand_item_of_tier offers Crown at wave 25 with harvesting on")


# How often item `id` comes out of ROLLS rolls of its tier holding only it and one plain item.
func _offered(id: String) -> int:
	var item = Economy.find(ItemService.get_items(), id)
	var args := _only(item)
	var count := 0
	for _i in ROLLS:
		var rolled = ItemService._get_rand_item_for_wave(
			RunData.current_wave, 0, ItemService.TierData.ITEMS, args
		)
		if rolled.my_id_hash == item.my_id_hash:
			count += 1
	return count


func _only(item) -> Object:
	var args = ItemService.GetRandItemForWaveArgs.new()
	args.fixed_tier = item.tier
	args.skip_item_effect_modifications = true
	args.owned_and_shop_items = []
	var other = null
	for candidate in ItemService._tiers_data[item.tier][ItemService.TierData.ITEMS]:
		if (
			other == null and candidate.my_id_hash != item.my_id_hash
			and candidate.max_nb == -1
			and not ItemService.banned_items_for_endless.has(candidate.my_id_hash)
			and not RunData.get_player_character(0).banned_items.has(candidate.my_id)
		):
			other = candidate
			continue
		if candidate.my_id_hash != item.my_id_hash:
			args.excluded_items.append([candidate])
	if other == null:
		_t.check(false, "tier %d has another item next to %s" % [item.tier, item.my_id])
	return args
