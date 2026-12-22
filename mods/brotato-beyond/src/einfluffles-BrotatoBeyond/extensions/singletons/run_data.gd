extends "res://singletons/run_data.gd"
# A restart keeps the tier (reset(true) applies Danger 5's effects again), and a won tier run is
# recorded for every player's character, as the game records a won danger level.

const BeyondTiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")
const BeyondProgress := preload(
	"res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/progress.gd"
)


func reset(restart: bool = false) -> void:
	var tier := BeyondTiers.current_tier() if restart else 0
	.reset(restart)
	if tier > 0:
		BeyondTiers.apply_extra(tier)


func apply_run_won() -> void:
	var tier := BeyondTiers.current_tier()
	.apply_run_won()
	if tier > 0:
		beyond_record_win(tier)


func beyond_record_win(tier: int) -> void:
	var progress = BeyondProgress.shared()
	if progress == null or not BeyondProgress.may_write():
		return
	var changed := false
	for player_index in get_player_count():
		var character = get_player_character(player_index)
		if character != null:
			changed = progress.record(character.my_id, current_zone, tier) or changed
	if changed:
		progress.save()
