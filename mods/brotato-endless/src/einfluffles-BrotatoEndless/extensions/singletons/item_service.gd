extends "res://singletons/item_service.gd"
# Shop pool from wave 20: Crown stays under the harvesting rule, Piggy Bank under piggy_bank. The
# game's endless list is swapped for one call (no yield in it); player bans apply before it.

const EndlessSettings := preload(
	"res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd"
)


func _get_rand_item_for_wave(
	wave: int, player_index: int, type: int, args: GetRandItemForWaveArgs
) -> ItemParentData:
	var crown := EndlessSettings.is_active(EndlessSettings.HARVESTING, true)
	var piggy := EndlessSettings.is_active(EndlessSettings.PIGGY_BANK, true)
	if type != TierData.ITEMS or not (crown or piggy):
		return ._get_rand_item_for_wave(wave, player_index, type, args)
	var banned: Array = banned_items_for_endless
	var kept := banned.duplicate()
	if crown:
		kept.erase(Keys.item_crown_hash)
	if piggy:
		kept.erase(Keys.item_piggy_bank_hash)
	banned_items_for_endless = kept
	var item = ._get_rand_item_for_wave(wave, player_index, type, args)
	banned_items_for_endless = banned
	return item
