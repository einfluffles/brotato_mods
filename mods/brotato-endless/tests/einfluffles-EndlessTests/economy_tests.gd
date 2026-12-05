extends Reference
# Rules harvesting and piggy_bank (extensions/main_economy.gd) on the game's own main.gd: each rule
# on and off at waves 19, 20, 21, 35 and 60, and a run that is not endless with every switch on.

const Settings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const WAVES := [19, 20, 21, 35, 60]
const WELL_ROUNDED := "character_well_rounded"
const FARMER := "character_farmer"
const ENTREPRENEUR := "character_entrepreneur"
const START_HARVESTING := 100
const START_GOLD := 100
const BASE_GROWTH := 5
const CROWN_GROWTH := 8
const FARMER_GROWTH := 3
const PIGGY_PCT := 20

var _t: Node = null
var _stats_added := 0


func run(t: Node):
	_t = t
	yield(t.get_tree(), "idle_frame")
	_harvesting()
	yield(_piggy_bank(), "completed")
	RunData.reset()


# A run in its wave: one player per character id (co-op from 2), items by player.
static func start_run(t: Node, character_ids: Array, items := {}) -> void:
	t.run_of(character_ids.size())  # CoopService's players
	RunData.reset()
	RunData.set_coop_run(character_ids.size() > 1)
	RunData.set_player_count(character_ids.size())
	for i in character_ids.size():
		RunData.add_character(find(ItemService.characters, character_ids[i]), i)
		for id in items.get(i, []):
			RunData.add_item(find(ItemService.get_items(), id), i)
	RunData.set("einfluffles_endless_started", true)


static func find(list: Array, id: String):
	return ItemService.get_element(list, Keys.generate_hash(id))


# Every switch on but rule's, which is `on`.
static func rules_with(rule: int, on: bool) -> Dictionary:
	var rules := Settings.defaults()
	rules[Settings.IDS[rule]] = on
	return rules


func _harvesting() -> void:
	var characters := [WELL_ROUNDED, WELL_ROUNDED, FARMER, FARMER]
	start_run(_t, characters, {1: ["item_crown"], 3: ["item_crown"]})
	var growth := []
	for i in characters.size():
		RunData.add_stat(Keys.stat_harvesting_hash, START_HARVESTING, i)
		growth.append(
			BASE_GROWTH + (CROWN_GROWTH if i % 2 == 1 else 0)
			+ (FARMER_GROWTH if characters[i] == FARMER else 0)
		)
	var effects := []
	for i in characters.size():
		effects.append(RunData.get_player_effect(Keys.harvesting_growth_hash, i))
	_t.check(effects == growth, "harvesting growth: none, Crown, Farmer, both (%s)" % [effects])

	var main: Node = load("res://main.tscn").instance()
	RunData.connect("stat_added", self, "_on_stat_added")
	for endless in [true, false]:
		for wave in WAVES:
			for on in ([true, false] if endless else [true]):
				RunData.is_endless_run = endless
				RunData.current_wave = wave
				Settings._write_run(rules_with(Settings.HARVESTING, on))
				var grows: bool = wave <= RunData.nb_of_waves or (endless and on)
				_harvest_once(main, growth, grows, "%s wave %d, harvesting %s" % [
					"endless" if endless else "not endless", wave, "on" if on else "off"
				])
	RunData.disconnect("stat_added", self, "_on_stat_added")
	main.free()


func _harvest_once(main: Node, growth: Array, grows: bool, label: String) -> void:
	var before := []
	var crown := []
	var expected := []
	var expected_crown := []
	for i in growth.size():
		var h: int = Utils.get_stat(Keys.stat_harvesting_hash, i)
		before.append(h)
		crown.append(RunData.tracked_item_effects[i].get(Keys.item_crown_hash, 0))
		if grows:
			expected.append(h + int(ceil(h * growth[i] / 100.0)))
			expected_crown.append(crown[i] + (int(ceil(h * CROWN_GROWTH / 100.0)) if i % 2 == 1 else 0))
		else:
			expected.append(h - int(ceil(h * RunData.ENDLESS_HARVESTING_DECREASE / 100.0)))
			expected_crown.append(crown[i])
	_stats_added = 0
	main._on_HarvestingTimer_timeout()
	var after := []
	var crown_after := []
	for i in growth.size():
		after.append(int(Utils.get_stat(Keys.stat_harvesting_hash, i)))
		crown_after.append(RunData.tracked_item_effects[i].get(Keys.item_crown_hash, 0))
	_t.check(
		after == expected,
		"%s: harvesting %s (%s -> %s, expected %s)"
		% [label, "grows" if grows else "decays", before, after, expected]
	)
	_t.check(crown_after == expected_crown, "%s: Crown's tracked value (%s)" % [label, crown_after])
	if grows:
		_t.check(_stats_added == growth.size(), "%s: through RunData.add_stat" % label)


func _on_stat_added(stat: int, _value, _f, _player_index: int) -> void:
	if stat == Keys.stat_harvesting_hash:
		_stats_added += 1


# Players: Piggy Bank; Entrepreneur; Entrepreneur and Piggy Bank; neither.
func _piggy_bank():
	for endless in [true, false]:
		for wave in WAVES:
			for on in ([true, false] if endless else [true]):
				var pays: bool = wave <= RunData.nb_of_waves or (endless and on)
				var label := "%s wave %d, piggy_bank %s" % [
					"endless" if endless else "not endless", wave, "on" if on else "off"
				]
				var expected := [
					START_GOLD + (START_GOLD * PIGGY_PCT / 100 if pays else 0),
					0,
					START_GOLD + START_GOLD * (PIGGY_PCT - 100) / 100 if wave <= RunData.nb_of_waves else 0,
					START_GOLD,
				]
				yield(_wave_start(endless, wave, on, expected, pays, label), "completed")


func _wave_start(endless: bool, wave: int, on: bool, expected: Array, pays: bool, label: String):
	start_run(
		_t,
		[WELL_ROUNDED, ENTREPRENEUR, ENTREPRENEUR, WELL_ROUNDED],
		{0: ["item_piggy_bank"], 2: ["item_piggy_bank"]}
	)
	for i in expected.size():
		RunData.players_data[i].gold = START_GOLD
	RunData.is_endless_run = endless
	RunData.current_wave = wave
	Settings._write_run(rules_with(Settings.PIGGY_BANK, on))
	var tracked_before: int = RunData.tracked_item_effects[0][Keys.item_piggy_bank_hash]
	_t.get_tree().change_scene("res://main.tscn")
	yield(_t.frames(2), "completed")
	var gold := []
	for i in expected.size():
		gold.append(RunData.get_player_gold(i))
	_t.check(gold == expected, "%s: gold %s (expected %s)" % [label, gold, expected])
	var tracked: int = RunData.tracked_item_effects[0][Keys.item_piggy_bank_hash] - tracked_before
	_t.check(
		tracked == (START_GOLD * PIGGY_PCT / 100 if pays else 0),
		"%s: Piggy Bank's tracked value +%d" % [label, tracked]
	)
	yield(leave_battle(_t), "completed")


# An empty scene: the battle stops before the next test changes the run under it.
static func leave_battle(t: Node):
	var empty := PackedScene.new()
	var node := Node.new()
	empty.pack(node)
	node.free()
	t.get_tree().change_scene_to(empty)
	yield(t.frames(2), "completed")
