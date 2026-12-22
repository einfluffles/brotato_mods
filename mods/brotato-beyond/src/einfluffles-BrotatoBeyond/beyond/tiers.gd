extends Reference
# The tiers past Danger 5. A tier run is a Danger 5 run (RunData.current_difficulty 5) whose
# enemy scaling, the danger_enemy_* effects of player 0, is higher. Only the game's difficulties
# write those effects, so the tier is read back from them: the run save, a restart and
# brotato:together's run state carry it without any state of the mod's.
#
# Each tier is a difficulty in ItemService.difficulties (a copy of Danger 5 with its own numbers),
# so that the difficulty selection, and a brotato:together client's copy of it, list it. Its value
# (VALUE_BASE + tier) is no game difficulty; the run starts with a copy of value 5 (run_item).

const BASE_DIFFICULTY := 5
const COUNT := 3
# Enemy health, damage and speed in percent, as the game's danger_enemy_* effects.
const STATS := [
	{"health": 55, "damage": 55, "speed": 5},
	{"health": 70, "damage": 70, "speed": 10},
	{"health": 90, "damage": 90, "speed": 15},
]
const ID_PREFIX := "beyond_tier_"
const VALUE_BASE := 100
const NAME_KEYS := ["BYD_TIER_1", "BYD_TIER_2", "BYD_TIER_3"]
const BADGE_COLORS := [Color("3cdca0"), Color("3c8cff"), Color("e63cc8")]
const EFFECT_KEYS := {
	"health": "danger_enemy_health",
	"damage": "danger_enemy_damage",
	"speed": "danger_enemy_speed",
}
const SPEED_TEXT_KEY := "EFFECT_ENEMY_SPEED"
const LOG_NAME := "einfluffles-BrotatoBeyond:Tiers"


# Adds the tiers to ItemService.difficulties once. False without the game's Danger 5.
static func register() -> bool:
	if item_of(1) != null:
		return true
	var base = base_difficulty()
	if base == null:
		ModLoaderLog.error("No Danger 5 in ItemService.difficulties: no tiers", LOG_NAME)
		return false
	for tier in range(1, COUNT + 1):
		ItemService.difficulties.append(_make(base, tier))
	return true


static func base_difficulty():
	return ItemService.get_element(ItemService.difficulties, Keys.empty_hash, BASE_DIFFICULTY)


static func item_of(tier: int):
	if tier < 1 or tier > COUNT:
		return null
	return ItemService.get_element(ItemService.difficulties, Keys.generate_hash(ID_PREFIX + str(tier)))


# 0 for anything that is no tier.
static func tier_of_item(item) -> int:
	if not item is Resource or not item.get("my_id") is String:
		return 0
	var id: String = item.my_id
	if not id.begins_with(ID_PREFIX):
		return 0
	var tier := int(id.substr(ID_PREFIX.length()))
	return tier if tier >= 1 and tier <= COUNT else 0


# What the difficulty selection starts the run with: the tier's effects at value 5.
static func run_item(tier: int):
	var item = item_of(tier)
	if item == null:
		return null
	var copy = item.duplicate()
	copy.value = BASE_DIFFICULTY
	return copy


# The tier of the run in RunData, 0 for none.
static func current_tier() -> int:
	if RunData.current_difficulty != BASE_DIFFICULTY or RunData.players_data.empty():
		return 0
	var effects: Dictionary = RunData.get_player_effects(0)
	for i in COUNT:
		var matches := true
		for stat in EFFECT_KEYS:
			var value = effects.get(Keys.generate_hash(EFFECT_KEYS[stat]), 0)
			if int(round(value)) != STATS[i][stat]:
				matches = false
				break
		if matches:
			return i + 1
	return 0


# Raises a run that has Danger 5's effects to the tier (RunData.reset(true) applies Danger 5's).
static func apply_extra(tier: int) -> void:
	var base = base_difficulty()
	if base == null or tier < 1 or tier > COUNT or RunData.players_data.empty():
		return
	var effects: Dictionary = RunData.get_player_effects(0)
	for stat in EFFECT_KEYS:
		var key: String = EFFECT_KEYS[stat]
		effects[Keys.generate_hash(key)] += STATS[tier - 1][stat] - _value_in(base, key)
	Utils.reset_stat_cache(0)


static func name_text(tier: int) -> String:
	return TranslationServer.translate(NAME_KEYS[tier - 1]) if tier >= 1 and tier <= COUNT else ""


# Danger 5's name as the game's labels write it ("Danger 5").
static func base_name_text() -> String:
	var base = base_difficulty()
	return Text.text(base.name, [str(BASE_DIFFICULTY)]) if base != null else ""


# A label the game wrote for the run, starting with Danger 5's name, with the tier's instead.
static func renamed(text: String, tier: int) -> String:
	var base_text := base_name_text()
	if tier < 1 or base_text == "" or not text.begins_with(base_text):
		return text
	return name_text(tier) + text.substr(base_text.length())


# The same where the name is not at the start ("Wave 12 - Danger 5" of a lost run).
static func renamed_anywhere(text: String, tier: int) -> String:
	var base_text := base_name_text()
	if tier < 1 or base_text == "":
		return text
	return text.replace(base_text, name_text(tier))


static func _make(base, tier: int) -> Resource:
	var item = base.duplicate()
	item.my_id = ID_PREFIX + str(tier)
	item.my_id_hash = Keys.generate_hash(item.my_id)
	item.name = NAME_KEYS[tier - 1]
	item.value = VALUE_BASE + tier
	item.unlocked_by_default = false
	var stats: Dictionary = STATS[tier - 1]
	var effects := []
	var health_effect = null
	var has_speed := false
	var after_scaling := 0  # the speed line goes next to Danger 5's health and damage lines
	for effect in base.effects:
		var stat := _stat_of(effect.key)
		if stat == "":
			effects.append(effect)
			continue
		var copy = effect.duplicate()
		copy.value = stats[stat]
		effects.append(copy)
		after_scaling = effects.size()
		has_speed = has_speed or stat == "speed"
		if stat == "health":
			health_effect = effect
	if not has_speed and health_effect != null:
		var speed = health_effect.duplicate()
		speed.key = EFFECT_KEYS.speed
		speed.key_hash = Keys.generate_hash(speed.key)
		speed.text_key = SPEED_TEXT_KEY
		speed.value = stats.speed
		effects.insert(after_scaling, speed)
	item.effects = effects
	return item


static func _stat_of(key: String) -> String:
	for stat in EFFECT_KEYS:
		if EFFECT_KEYS[stat] == key:
			return stat
	return ""


static func _value_in(difficulty, key: String) -> int:
	for effect in difficulty.effects:
		if effect.key == key:
			return effect.value
	return 0
