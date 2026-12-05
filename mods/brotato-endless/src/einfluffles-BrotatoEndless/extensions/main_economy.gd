extends "res://main.gd"
# Rules harvesting and piggy_bank: the end-of-wave growth and the start-of-wave payout of waves up
# to 20, after wave 20 too. A brotato:together client runs the game's code: the host's results
# arrive with the run state.

const EndlessSettings := preload(
	"res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd"
)
const EndlessTogether := preload(
	"res://mods-unpacked/einfluffles-BrotatoEndless/rules/together.gd"
)


# Active: the game's growth branch (main.gd, up to wave 20) for every player, no decay.
func _on_HarvestingTimer_timeout() -> void:
	if not EndlessSettings.is_active(EndlessSettings.HARVESTING) or EndlessTogether.is_client():
		._on_HarvestingTimer_timeout()
		return
	for player_index in RunData.get_player_count():
		var harvesting_stat = Utils.get_stat(Keys.stat_harvesting_hash, player_index)
		if harvesting_stat <= 0:
			continue
		var harvesting_growth = RunData.get_player_effect(Keys.harvesting_growth_hash, player_index)
		var val = ceil(harvesting_stat * (harvesting_growth / 100.0))

		var has_crown = false
		var crown_value = 0
		for item in RunData.get_player_items_ref(player_index):
			if item.my_id_hash == Keys.item_crown_hash:
				has_crown = true
				crown_value = item.effects[0].value
				break

		if has_crown:
			RunData.add_tracked_value(
				player_index,
				Keys.item_crown_hash,
				ceil(harvesting_stat * (crown_value / 100.0)) as int
			)

		if val > 0:
			RunData.add_stat(Keys.stat_harvesting_hash, val, player_index)


# Active: a positive gain_pct_gold_start_wave pays on the gold before the wave as up to wave 20.
# A negative sum keeps the game's -100% (Entrepreneur's trait).
func _on_EntitySpawner_players_spawned(players: Array) -> void:
	if not EndlessSettings.is_active(EndlessSettings.PIGGY_BANK) or EndlessTogether.is_client():
		._on_EntitySpawner_players_spawned(players)
		return
	var gold_before := []
	for i in players.size():
		gold_before.append(RunData.get_player_gold(i))
	._on_EntitySpawner_players_spawned(players)
	for i in gold_before.size():
		var pct_val = RunData.get_player_effect(Keys.gain_pct_gold_start_wave_hash, i)
		if pct_val <= 0:
			continue
		var val = gold_before[i] * (pct_val / 100.0)
		RunData.add_gold(val, i)
		RunData.add_tracked_value(i, Keys.item_piggy_bank_hash, val)
