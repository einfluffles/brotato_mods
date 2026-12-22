# brotato:beyond

Three difficulty tiers past Danger 5 for
[Brotato](https://store.steampowered.com/app/1942280/Brotato/): Danger 5 with tougher enemies,
without Nightmare's bullet hell and darkness waves. Each character's highest tier shows as a
badge in the character selection.

**Status (2026-12-10):** first version, not on the Workshop yet. Covered by headless tests
(8 suites), and the two screens it changes were checked in the game's own engine. Not played
yet.

Workshop: not uploaded yet · mod id: `einfluffles-BrotatoBeyond` · source: [`src/einfluffles-BrotatoBeyond`](src/einfluffles-BrotatoBeyond) · license: [MIT](../../LICENSE)

## Requirements

- Brotato with its Mod Loader. Solo, local co-op and online co-op with
  [brotato:together](../brotato-together) (every player needs the mod; together refuses a join
  otherwise).

## Playing

The tiers are in the game's difficulty selection, after Danger 5 and Nightmare: three Danger 5
icons with a numbered badge. Each is a Danger 5 run (new enemies, elites and hordes, two bosses)
with stronger enemies:

| | Enemy health | Enemy damage | Enemy speed |
|---|---|---|---|
| Danger 5 (game) | +40% | +40% | +0% |
| Nightmare (game, with bullet hell and darkness) | +60% | +60% | +10% |
| **Beyond I** | +55% | +55% | +5% |
| **Beyond II** | +70% | +70% | +10% |
| **Beyond III** | +90% | +90% | +15% |

- **Unlocking:** Beyond I unlocks for a character that won Danger 5 (or Nightmare) in that zone,
  each further tier when the character also won the one before in that zone. A locked tier says what
  unlocks it. In co-op one player's character is enough, as for the game's own difficulties.
  Unlike the game's difficulties, which unlock for every character once any character won the one
  before, the tiers unlock per character, so each badge is earned with that character.
- **Records:** a won tier is recorded for every player's character. The character selection
  shows the highest tier beaten as a badge in the corner of the character's icon. The icon keeps
  the game's colour (highest danger beaten) and Nightmare frame. For a random zone the badge
  shows the lowest tier over all zones, as the colour does. The info panel's *Max difficulty
  beaten* names the tier (after Nightmare: "Nightmare / Beyond II").
- **During the run:** the pause menu and the end of run screen name the tier instead of Danger 5.
  *Restart* keeps the tier. The cursor of the difficulty selection comes back to the tier you
  picked last (solo).
- **Profiles:** resetting a profile in the options clears its tier records too, and copying a
  profile copies them.
- **The game's own progress:** a won tier also counts as a won Danger 5 run for the game (its
  records, challenges and the Nightmare unlock), since it is Danger 5 with stronger enemies.

### Online

With brotato:together the host picks the tier, as any difficulty. The run carries it to every
player without anything new on the network: the tier is the host's enemy scaling, which the run
state already has. When the host wins, every client records the tier for its own save, as it
records the game's progress. On a client, the badges in the character selection show that
client's own records, while the icon colours are the host's (brotato:together sends those).

## Limitations

- Endless records are the game's (as Danger 5); the mod keeps no endless record per tier.
- A tier record keeps no run options: a tier won with the enemy sliders of the options lowered
  reads as "Beyond II" in the info panel, without the game's note on the scaling.
- Another mod that changes `danger_enemy_health`, `_damage` or `_speed` would make a tier run
  read as Danger 5 (see [How it works](#how-it-works)).

## How it works

- **The tiers are difficulties.** `beyond/tiers.gd` adds three copies of Danger 5 to
  `ItemService.difficulties`, ids `beyond_tier_1` to `_3`, with the tier's numbers in Danger 5's
  enemy health and damage effects and an enemy speed effect. Their `value` is 101 to 103, so the
  game's lookups of a difficulty by value (labels, the end of run reward) never find them. In the
  list, the difficulty selection and a brotato:together client's copy of it show them.
- **A tier run is a Danger 5 run.** Pressing a tier hands the game's `_on_element_pressed` a copy
  of value 5, so `RunData.current_difficulty` is 5 and only Danger 5's code paths run (no
  Nightmare events). The tier is read back from player 1's `danger_enemy_*` effects
  (`Tiers.current_tier`), which only difficulties write. The run save, a restart and
  brotato:together's run state carry those effects, so the mod keeps no run state. A restart
  (`RunData.reset(true)`) applies Danger 5's effects again; the extension adds the tier's part.
- **Records** go to `beyond_v1_<profile>.json` next to the game's save (`beyond/progress.gd`),
  never into the game's save. `RunData.apply_run_won` records the tier for each player's
  character. A brotato:together client writes only inside the host's PROGRESS message (the
  `brotato_together_own_progress` flag), never while it mirrors the run otherwise.
- **The badge** (`beyond/badge.gd`) is a `Panel` added to the game's `InventoryElement` whenever
  a grid's elements change or the character grid is coloured. The game builds the character grid
  again after colouring it (`init_coop_service`, a player joining), and brotato:together builds a
  client's grids itself, so the badges follow the inventory's `elements_changed`. A client's
  difficulty grid keeps the host's unlocked tiers.

| Game script | Extension | What for |
|---|---|---|
| `singletons/run_data.gd` | `extensions/singletons/run_data.gd` | Restart keeps the tier, a win records it |
| `singletons/progress_data.gd` | `extensions/singletons/progress_data.gd` | A profile's reset and copy take the records along |
| `difficulty_selection.gd` | `extensions/ui/difficulty_selection.gd` | Unlocking, starting a tier run, badges, the unlock hint, the cursor |
| `character_selection_inventory.gd` | `extensions/ui/character_selection_inventory.gd` | Badges |
| `character_info_panel.gd` | `extensions/ui/character_info_panel.gd` | The tier as *Max difficulty beaten* |
| `ingame_main_menu.gd`, `end_run.gd`, `coop_end_run.gd` | `extensions/ui/...` | The tier's name in the run's labels |

## Languages

The tier names and the unlock hint are in all 13 of the game's languages
(`translations.csv`). Corrections are welcome.

## Tests

`tests/einfluffles-BeyondTests` is a dev-only test mod. Run it with
`tools/check.sh mods/brotato-beyond`, or one suite with `tools/check.sh -s <suite>`.
[Testing](../../docs/testing.md) explains how a check runs.

| Suite | What it covers |
|---|---|
| `tiers` | The tiers in the difficulty list (after Danger 5 and Nightmare, once), their effects, the game's lookups by value still finding Danger 5, reading the tier of a run, a restart, the run save of a player as JSON, the names in the run's labels. |
| `progress` | Records per character and zone, the lowest over zones, the cursor's tier, the file read back, a broken file, writing next to brotato:together's flags. |
| `win` | `apply_run_won` records the tier for every player's character (solo, co-op), the game's Danger 5 record, a lower tier, a Danger 5 win; nothing while a client mirrors a run, the client's own progress from the host. |
| `labels` | The end of run screen (solo, co-op, won, lost) and the pause menu name the tier; a Danger 5 run keeps its name. |
| `l10n` | `translations.csv` (header, every cell, the placeholder) and the texts in the game. |
| `selection` | The real difficulty selection: locked tiers and their hint, unlocking by Danger 5 and by the tier before, badges, starting a tier run, the cursor on the tier picked last, a game difficulty clearing it, co-op, the debug unlock. |
| `grid` | The real character selection: badges per zone and for a random zone, a new record, the info panel after Danger 5 and after Nightmare. |
| `together` | With brotato:together loaded: a client's copy of the difficulty grid finds the tiers, a client records a won tier only from the host's PROGRESS. |
