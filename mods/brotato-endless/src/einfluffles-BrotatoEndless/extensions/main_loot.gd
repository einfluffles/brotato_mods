extends "res://main.gd"
# Rules drops and crates_and_percent_damage (audit #4 to #8, #10): wave swaps around the loot
# code, which runs per death on the host only. Every wave read in these paths comes before their
# first yield (spawn_consumables, spawn_gold on a pool miss), so a swap ends when super returns.
# spawn_mutation_fruit (#10) is only called from spawn_loot, whose drops swap covers it.

# Own name: main_economy.gd, also an extension of main.gd, declares EndlessSettings.
const LootSettings := preload(
	"res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd"
)


# Material chance of wave 20; consumables and mutation fruit as below.
func spawn_loot(unit: Unit, entity_type: int, args: Entity.DieArgs) -> void:
	if not LootSettings.is_active(LootSettings.DROPS):
		.spawn_loot(unit, entity_type, args)
		return
	LootSettings.begin_wave_swap()
	.spawn_loot(unit, entity_type, args)
	LootSettings.end_wave_swap()


# Always-drop units (elites, bosses, looters) go by crates_and_percent_damage: the guaranteed
# crate, a boss's legendary one. Every other unit by drops: the consumable chance undivided.
# The other rule's swap from spawn_loot does not reach a unit of this one.
func spawn_consumables(unit: Unit) -> void:
	if not RunData.is_endless_run:
		.spawn_consumables(unit)
		return
	var swap := LootSettings.is_active(
		LootSettings.CRATES_AND_PERCENT_DAMAGE
		if unit.stats.always_drop_consumables
		else LootSettings.DROPS
	)
	if not swap and not LootSettings.is_wave_swapped():
		.spawn_consumables(unit)
		return
	LootSettings.begin_wave_swap(swap)
	.spawn_consumables(unit)
	LootSettings.end_wave_swap()


# Health-% damage (#8): init_current_stats set the divisor for this spawn, new or pooled.
func _on_EntitySpawner_enemy_respawned(enemy: Enemy) -> void:
	if LootSettings.is_active(LootSettings.CRATES_AND_PERCENT_DAMAGE):
		enemy._health_bonus_endless_divisor = 1.0
	._on_EntitySpawner_enemy_respawned(enemy)
