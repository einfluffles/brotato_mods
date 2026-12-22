extends Reference
# The tiers in ItemService.difficulties, reading the tier of a run back from its enemy scaling,
# a restart, the run save of a player, and the game's lookups of a difficulty by value.

const Tiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")

var _t: Node = null


func run(t: Node):
	_t = t
	_registered()
	_effects()
	_detection()
	_restart()
	_run_save()
	_names()
	yield(t.frames(1), "completed")


func _registered() -> void:
	var list: Array = ItemService.difficulties
	var count := list.size()
	_t.check(Tiers.register(), "register() again is fine")
	_t.check(list.size() == count, "no tier is added twice")
	var base = Tiers.base_difficulty()
	var base_at := list.find(base)
	var nightmare_at := -1
	for i in list.size():
		if list[i].value == 6:
			nightmare_at = i
	for tier in range(1, Tiers.COUNT + 1):
		var item = Tiers.item_of(tier)
		_t.check(item != null, "tier %d is a difficulty" % tier)
		if item == null:
			continue
		var at := list.find(item)
		_t.check(at > base_at and at > nightmare_at, "tier %d comes after D5 and Nightmare" % tier)
		_t.check(item.value == Tiers.VALUE_BASE + tier, "tier %d has value %d" % [tier, item.value])
		_t.check(item.icon == base.icon and item.tier == base.tier, "tier %d looks like D5" % tier)
		_t.check(not item.unlocked_by_default, "tier %d starts locked" % tier)
		_t.check(Tiers.tier_of_item(item) == tier, "tier_of_item(tier %d)" % tier)
	_t.check(Tiers.tier_of_item(base) == 0, "D5 is no tier")
	_t.check(Tiers.tier_of_item(null) == 0, "null is no tier")
	_t.check(
		ItemService.get_element(list, Keys.empty_hash, 5) == base,
		"the game's lookup of value 5 finds D5"
	)
	var last_five = null  # end_run.gd's reward loop: the last difficulty of that value
	for difficulty in list:
		if difficulty.value == 5:
			last_five = difficulty
	_t.check(last_five == base, "the end of run reward for value 5 is D5")


func _effects() -> void:
	var base = Tiers.base_difficulty()
	for tier in range(1, Tiers.COUNT + 1):
		var item = Tiers.item_of(tier)
		var stats: Dictionary = Tiers.STATS[tier - 1]
		var others := 0
		var found := {}
		for effect in item.effects:
			var stat := ""
			for key in Tiers.EFFECT_KEYS:
				if Tiers.EFFECT_KEYS[key] == effect.key:
					stat = key
			if stat == "":
				others += 1
				_t.check(effect in base.effects, "tier %d keeps D5's %s" % [tier, effect.key])
				continue
			found[stat] = effect.value
			_t.check(
				effect.key_hash == Keys.generate_hash(effect.key),
				"tier %d: %s has its own key hash" % [tier, effect.key]
			)
		var base_others := 0
		for effect in base.effects:
			if not effect.key in Tiers.EFFECT_KEYS.values():
				base_others += 1
		_t.check(others == base_others, "tier %d has every other effect of D5" % tier)
		for stat in stats:
			_t.check(
				found.get(stat) == stats[stat],
				"tier %d: enemy %s +%d%% (%s)" % [tier, stat, stats[stat], found.get(stat)]
			)
		var run_item = Tiers.run_item(tier)
		_t.check(run_item.value == 5, "tier %d starts the run at value 5" % tier)
		var same: bool = run_item.effects.size() == item.effects.size()
		for i in min(run_item.effects.size(), item.effects.size()):
			same = same and run_item.effects[i] == item.effects[i]
		_t.check(same, "tier %d starts with its own effects" % tier)
	_t.check(Tiers.run_item(0) == null and Tiers.run_item(4) == null, "no run item out of range")


func _detection() -> void:
	_t.solo_run(0, Tiers.base_difficulty())
	_t.check(Tiers.current_tier() == 0, "a D5 run is no tier run")
	_t.solo_run(0, ItemService.get_element(ItemService.difficulties, Keys.empty_hash, 6))
	_t.check(Tiers.current_tier() == 0, "a Nightmare run is no tier run")
	_t.solo_run(0, null)
	_t.check(Tiers.current_tier() == 0, "a D0 run is no tier run")
	for tier in range(1, Tiers.COUNT + 1):
		_t.solo_run(0, Tiers.run_item(tier))
		_t.check(RunData.current_difficulty == 5, "tier %d runs at difficulty 5" % tier)
		_t.check(Tiers.current_tier() == tier, "a tier %d run reads as tier %d" % [tier, tier])


func _restart() -> void:
	var health := Keys.generate_hash("danger_enemy_health")
	var speed := Keys.generate_hash("danger_enemy_speed")
	for tier in range(1, Tiers.COUNT + 1):
		_t.solo_run(0, Tiers.run_item(tier))
		RunData.reset(true)
		_t.check(Tiers.current_tier() == tier, "a restart keeps tier %d" % tier)
		_t.check(
			RunData.get_player_effect(health, 0) == Tiers.STATS[tier - 1].health
			and RunData.get_player_effect(speed, 0) == Tiers.STATS[tier - 1].speed,
			"a restart of tier %d has its health and speed once" % tier
		)
	_t.solo_run(0, Tiers.base_difficulty())
	RunData.reset(true)
	_t.check(
		RunData.get_player_effect(health, 0) == 40 and Tiers.current_tier() == 0,
		"a restart of D5 stays D5"
	)
	RunData.reset()
	_t.check(Tiers.current_tier() == 0, "a new run is no tier run")


# The run save and brotato:together's run state carry the player's effects as JSON.
func _run_save() -> void:
	_t.solo_run(0, Tiers.run_item(3))
	var data = parse_json(to_json(RunData.players_data[0].serialize()))
	var player = PlayerRunData.new().deserialize(data)
	RunData.players_data[0] = player
	_t.check(Tiers.current_tier() == 3, "the run save keeps the tier")


func _names() -> void:
	var base_text := Tiers.base_name_text()
	_t.check(base_text != "" and base_text != "DIFFICULTY_5", "D5 has a name: %s" % base_text)
	_t.check(Tiers.name_text(2) == "Beyond II", "tier 2 is Beyond II in English")
	var label := "%s - Wave 7" % base_text
	_t.check(Tiers.renamed(label, 2) == "Beyond II - Wave 7", "renamed: %s" % label)
	_t.check(Tiers.renamed(label, 0) == label, "renamed without a tier")
	var lost := "Wave 7 - %s" % base_text
	_t.check(
		Tiers.renamed_anywhere(lost, 1) == "Wave 7 - Beyond I", "renamed_anywhere: %s" % lost
	)
