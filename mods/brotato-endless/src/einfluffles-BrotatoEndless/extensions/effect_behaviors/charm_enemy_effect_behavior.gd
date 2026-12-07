extends "res://effect_behaviors/enemies/charm_enemy_effect_behavior.gd"
# Rule crates_and_percent_damage (audit #9): the charm chance without the endless divisor, by a
# wave swap around the rolls. Per hit, but only enemies spawned while someone has a charm effect
# carry this behaviour. charm() itself runs with the real wave: it rescales the enemy's damage.

const EndlessSettings := preload(
	"res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd"
)


func on_hurt(hitbox: Hitbox) -> void:
	if not EndlessSettings.is_active(EndlessSettings.CRATES_AND_PERCENT_DAMAGE):
		.on_hurt(hitbox)
		return
	EndlessSettings.begin_wave_swap()
	.on_hurt(hitbox)
	EndlessSettings.end_wave_swap()


func on_taken_damage(args: TakeDamageArgs) -> int:
	if not EndlessSettings.is_active(EndlessSettings.CRATES_AND_PERCENT_DAMAGE):
		return .on_taken_damage(args)
	EndlessSettings.begin_wave_swap()
	var hit_type: int = .on_taken_damage(args)
	EndlessSettings.end_wave_swap()
	return hit_type


func charm(from_player_index: int) -> void:
	if not EndlessSettings.is_wave_swapped():
		.charm(from_player_index)
		return
	EndlessSettings.begin_wave_swap(false)
	.charm(from_player_index)
	EndlessSettings.end_wave_swap()
