extends "res://singletons/text.gd"
# The Harvesting tooltip and Piggy Bank's text without the wave-20 limit while that rule will act.
# Hooked at the lookup: Effect defines duplicate() (the Mod Loader's backup problem).

const TextSettings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const HARVESTING_LIMITED := "INFO_POS_STAT_HARVESTING_LIMITED"
const HARVESTING_ENDLESS := "BEN_INFO_POS_STAT_HARVESTING"
const PIGGY_LIMITED := "EFFECT_GAIN_PCT_GOLD_START_WAVE_LIMITED"
const PIGGY_ENDLESS := "EFFECT_GAIN_PCT_GOLD_START_WAVE"


func _init() -> void:
	keys_needing_percent[HARVESTING_ENDLESS.to_lower()] = [1]


func text(key: String, args: Array = [], arg_signs: Array = []) -> String:
	if key == HARVESTING_LIMITED and TextSettings.will_act(TextSettings.HARVESTING):
		key = HARVESTING_ENDLESS
	elif key == PIGGY_LIMITED and TextSettings.will_act(TextSettings.PIGGY_BANK):
		key = PIGGY_ENDLESS
	return .text(key, args, arg_signs)
