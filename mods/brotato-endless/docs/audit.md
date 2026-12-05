# brotato:endless++: audit of the game's endless limits

Phase 0 of the [plan](plan.md), done 2026-12-05 against game **1.2.0.6** (`reference/`, freshly
decompiled; `reference/` had been 1.2.0.4). Line numbers are for 1.2.0.6 and will shift; search by
function name. The hook points are also in [brotato-hooks.md](../../../docs/brotato-hooks.md),
section 16.

## How the game decides "endless"

- No player-side site checks `RunData.is_endless_run`. Every one compares `RunData.current_wave`
  with `RunData.nb_of_waves`, which is always 20 (`run_data.gd:206`; only a save state writes it).
- `current_wave` is a plain `int` without setget. It moves on when the player leaves the shop
  (`base_shop.gd:423`), so during wave N and in the shop after it, `current_wave == N`.
- The endless factor: `run_data.gd :: get_endless_factor(p_wave = -1)`.
  `w = max(0, wave - 20)`, `factor = (w * (w + 1) / 2) / 100 * (2.0 + max(0, (wave - 35) * 0.2))`.
  It is 0 up to wave 20, then 0.3 (25), 1.1 (30), 2.4 (35), 6.3 (40), 23.25 (50), 57.4 (60).
- `is_active(rule)` therefore cannot be one condition. Most limits start **after** wave 20
  (`current_wave > nb_of_waves`), but the shop pool filter starts **at** wave 20
  (`current_wave >= nb_of_waves`, which includes the first endless shop).

## Findings

| # | File :: function | Condition | Formula | Rule | Hook |
|---|---|---|---|---|---|
| 1 | `main.gd :: _on_HarvestingTimer_timeout` (1858) | `current_wave > nb_of_waves` | Decay: `remove_stat(harvesting, ceil(h * ENDLESS_HARVESTING_DECREASE / 100))`, 20%. Otherwise growth: `add_stat(harvesting, ceil(h * harvesting_growth / 100))` and Crown's tracked value | `harvesting` | Override. Active: do not call super; run the growth branch for every player with `h > 0` (about 15 lines, `RunData.add_stat` and `add_tracked_value`) |
| 2 | `main.gd :: _on_EntitySpawner_players_spawned` (1767-1780) | `pct > 0 and current_wave <= nb_of_waves`, or `pct < 0`; a negative pct is forced to -100 after wave 20 | `add_gold(gold * pct / 100)` | `piggy_bank` | Override. Active: store each player's gold, call super, then for pct > 0 pay `before * pct / 100` with `RunData.add_gold` and the tracked value. A negative pct keeps the game's -100% (decided) |
| 3 | `item_service.gd :: _get_rand_item_for_wave` (627-651) | `current_wave < nb_of_waves` else branch | Removes `banned_items_for_endless` = Piggy Bank and Crown (item rolls only); also **lifts** the character's own `banned_items` and `banned_item_groups` | Piggy Bank: `piggy_bank`; Crown: `harvesting` | Override. Active (wave >= 20): swap `banned_items_for_endless` for a copy without the items whose rule is on, call super, restore. No `yield` in the function |
| 4 | `main.gd :: spawn_loot` (684-687) | none (all waves from 5) | Material chance `1.0` before wave 5, else `max(0.5, 1 - 0.015 * wave)`; x0.65 in horde waves | `drops` | Override. Active: set `current_wave = nb_of_waves` around super, restore. Hot (every death): inactive path is a cached bool and super |
| 5 | `item_service.gd :: get_consumable_to_drop` (307-308) | `current_wave > nb_of_waves` | Consumable chance `/= 1 + endless_factor`; also hits trees and crates from normal enemies | `drops` | Through 7 |
| 6 | `item_service.gd :: get_consumable_to_drop` (319) | `unit is Boss and current_wave <= nb_of_waves` | Item tier legendary, else uncommon | `crates_and_percent_damage` | Through 7 |
| 7 | `main.gd :: spawn_consumables` (715) | `always_drop_consumables and item_drop_chance >= 1 and current_wave <= nb_of_waves` | `item_chance = 1.0`; after wave 20 `item_drop_chance * (1 + luck) / (1 + crates this wave) * (1 + crate_chance%)`, a fruit when it fails | `crates_and_percent_damage` | Override. Active wave swap: for a non-always-drop unit when `drops` is active, for an always-drop unit when `crates` is active. Covers 5 and 6 |
| 8 | `enemy.gd :: init_current_stats` (92), used in `get_damage_value` (418, 426, 438) | `get_endless_factor() * 0.2 > 1`, from wave 39 | Chainsaw, Giant Belt, Greek Fire damage `/ max(1, factor * 0.2)`: 1.06 (39), 1.26 (40), 4.65 (50), 11.48 (60) | `crates_and_percent_damage` | No script extension: from a `main.gd :: _ready` extension, connect `EntitySpawner.enemy_respawned` (emitted for new and pooled enemies) and set `enemy._health_bonus_endless_divisor = 1.0` while active. `get_damage_value` is per hit: do not hook it |
| 9 | `charm_enemy_effect_behavior.gd :: on_hurt` (64), `on_taken_damage` (89) | `factor / 2 > 1`, from wave 34 | Charm chance `/ max(1, factor / 2)` (DLC1 Romantic, Flute; DLC2 Virus) | `crates_and_percent_damage` | Wave swap in an extension of both functions. Per hit, but the behaviour exists only while someone owns a charm effect. Extension of a preloaded scene script: verify it applies |
| 10 | `dlc_2_data.gd :: get_mutation_fruit_base_chance` (336) | `current_wave > nb_of_waves` | 0.04, minus 0.01 per 10 waves past 20, min 0.01 | `drops` | `DLCData` defines `duplicate()` (backup problem): wave swap in `main.gd :: spawn_mutation_fruit` instead |
| 11 | `dlc_1_data.gd :: _get_cursed_item_effect_modifier` (419, 425), `dlc_2_data.gd :: _get_item_effect_modifier` (1153) | `min(20, wave - 1)` | Cursed (DLC1) and mutated (DLC2) item modifiers stop growing at wave 21 | none (out of scope, decided) | none |
| 12 | `item_service.gd :: get_upgrades` (909-915) | `current_wave < nb_of_waves` | Character `banned_upgrades` lifted from wave 20 | none (favours the player) | none |
| 13 | `item_service.gd :: get_recycling_value` (1111) | `current_wave <= nb_of_waves` | After wave 20 the recycle value ignores the price stat and the endless factor | none (price) | none |

Out of scope, as the plan says (enemy, price, UI, meta): `get_value`, `get_reroll_price`,
`entity_service.gd` enemy damage/health/speed, `player.gd :: get_iframes`, curse spawn chance,
`team_evolution.gd`, `get_additional_elites_endless`, `wave_manager.gd`, `zone_service.gd`, boss
HP tweaks at wave 20, bullet hell and fog caps, the endless record and score, UI. The herbalist
challenge (`player.gd:1140`) only counts up to wave 20.

## Where the code disagrees with the plan's table

1. **Drops: the material chance has no endless switch.** The same formula runs all game: 70% at
   wave 20, 68.5% at 21, 55% at 30, and the 50% floor from wave 34 on. "The drop chances of wave
   20" is still well defined (freeze at 70%, 65% x 0.7 in horde waves), but it is a buff to a
   whole-run decay, not the undoing of an endless switch.
2. **Drops: there is no 25% floor.** Reduced-drop characters lower the **material value**
   (`main.gd :: get_gold_value`: `gold_drops + enemy_gold_drops`, averaged over players with
   integer division), floored at half the base value (`MIN_GOLD_CHANCE = 0.5`) at every wave. The
   wiki's 25% is 50% chance x 50% value. Nothing to hook. The list of characters: `gold_drops`
   Farmer, Streamer -50, Survivor -25, Hiker (DLC1) -50; `enemy_gold_drops` Cryptid, Explorer,
   Archaeologist, Buccaneer (DLC1) -50, Fisherman -40.
3. **Consumables:** the divisor also hits trees and crates from normal enemies (a crate needs the
   consumable roll first). Mutation fruit decays separately (finding 10).
4. **Crates:** elites and bosses still always drop something after wave 20: a regular crate with
   odds that fall per crate already dropped **this wave** (not per wave number), else a fruit.
   **Looters** (crash zone looter, abyss looting pig, jungle harpymimus) lose their guaranteed
   crate in the same place.
5. **Health-% damage:** matches the plan, but the divisor only starts at wave 39.
6. **Shop pool:** the filter starts at wave 20, so the first endless shop already lacks Piggy Bank
   and Crown. It also lifts the character's own item bans (and `get_upgrades` its upgrade bans).
   A player's ban tokens are always applied, so "a player's own bans still apply" holds without
   code.
7. **Piggy Bank:** after wave 20 a **negative** sum is forced to -100%: Entrepreneur (-100) with
   1 to 4 Piggy Banks loses all gold instead of 80 to 20%.
8. **Crown and Farmer** have no extra growth code of their own: they add +8 and +3 to the
   `harvesting_growth` effect (5% base). They stop because the whole growth branch is skipped.
   The plan's behaviour is right.
9. **Timing:** harvesting still grows at the end of wave 20 and Piggy Bank still pays at the start
   of wave 20. The game's Piggy Bank text ("stops working at wave 20") is slightly wrong in the
   game itself.
10. **New limits** not in the table: charm chance (9), mutation fruit (10), item modifier caps
    (11).

## Decisions (maintainer, 2026-12-05)

1. `drops` undoes both: the material chance stays at wave 20's 70% (x0.65 in horde waves), and the
   consumable chance is not divided. The DLC2 mutation fruit chance (10) joins `drops`.
2. `piggy_bank` does **not** undo the forced -100% of a negative sum: Entrepreneur's loss is a
   character trait, not endless balancing. A positive sum pays as up to wave 20.
3. Crown stays in the shop pool under `harvesting` (harvesting makes it work, so it is buyable).
   Piggy Bank stays in the pool under `piggy_bank`.
4. Looters' guaranteed crate joins `crates_and_percent_damage`.
5. Charm chance (9) joins `crates_and_percent_damage`. The item modifier caps (11) are out of
   scope.
6. Player 1 may change the rules in the wave-20 shop. The change must reach brotato:together
   clients (see below).

## Settings in the run state (plan section 3, rule 3)

**Answer: the field survives both paths. Store the settings in `RunData`'s state; brotato:together
needs no `register_run_value` API.** Proven with a scratch headless test mod (18 checks, both
shards passed, brotato:together loaded in one of them).

- **Save and resume.** `ProgressData.get_run_state` uses `RunData.get_state()`.
  `ProgressDataLoaderV3.serialize_run_state` and `deserialize_run_state` start from
  `state.duplicate()` and rewrite only `players_data`, `current_background`,
  `challenges_completed_this_run`, `locked_shop_items` and `shop_items`. `load_run_save_file` has
  no version check or field whitelist, and `load_with_generic_loader` merges all keys. Continue
  (`continue_current_run_in_shop`) and retry wave (`start_wave_state`) resume through
  `resume_from_state`, so both keep the field.
- **brotato:together.** The host builds the state with `get_run_state` and the game's loader
  (`sync/run_state_codec.gd :: serialize`). `run_parts.gd :: split` puts every top-level key
  except the player data in part `c`, and `RunApply.build` copies part `c` whole on the fast path.
  `_plain` only checks the loader, so a `RunData` extension does not trip it. In the test, a
  change of the field was partial, with `fallbacks` 0 and `mismatches` 0.
- **Rules for the real code:**
  - A namespaced key, `einfluffles_endless_rules`, holding plain values (bools, ints).
  - `resume_from_state` normalizes the types: after JSON (save file, brotato:together's menu
    path) ints come back as floats.
  - A state without the key (older saves, runs started without the mod) gets a defined default.
  - Never put the field in `PlayerRunData`.
  - brotato:together's host only re-sends when the run's fingerprint moves, and the fingerprint
    does not include a mod field. Rules fixed at run start are fine; a change in the wave-20 shop
    must go with `is_endless_run` or force a refresh.
  - brotato:together blocks a client's run save, and a client takes the host's value with every
    run state.

## Notes for phase 3

- Every hook is in a script without `duplicate()`, so the Mod Loader backup problem does not
  apply: `main.gd` (a Node, per wave), `item_service.gd` (autoload Node),
  `charm_enemy_effect_behavior.gd`. `DLCData` and `enemy.gd`'s subclasses are avoided on purpose.
  No mod of the repo extends `main.gd` or `item_service.gd` yet.
- Wave swaps (4, 7, 9, 10) set `RunData.current_wave` for the length of one call and restore it.
  `current_wave` has no setter. `spawn_consumables` and `spawn_gold` `yield` on a pool miss, but
  every wave read is before that, so restoring when super first returns is safe. Keep the real
  wave in a mod variable so nested hooks (`spawn_loot` -> `spawn_consumables` ->
  `spawn_mutation_fruit`) decide with it. Risk: a game update that adds a wave read in these paths
  changes behaviour silently; the `rules` suite must pin the outcomes.
- Harvesting (1) copies the growth branch instead of swapping the wave, because `add_stat` emits
  `stat_added` and listeners would see the swapped wave.
- Co-op: 1 and 2 run once per wave and loop over all players; 3 is per player; 4 to 8 use luck,
  crate chance and drop effects summed over all players. Under brotato:together, loot runs on the
  host only (clients despawn puppets with `enemy_killed_by_player = false`). Phase 5 must check
  whether 1 and 2 also run on a client's frozen `main.tscn`.
- Texts for phase 4: `item_service.gd :: get_stat_description_text` (1205-1207,
  `INFO_POS_STAT_HARVESTING_LIMITED`) and Piggy Bank's
  `effect_gain_pct_gold_start_wave_limited` (shows `nb_of_waves` through `effect.gd :: get_text`).
