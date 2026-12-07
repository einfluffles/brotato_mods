# brotato:endless++

Endless mode in [Brotato](https://store.steampowered.com/app/1942280/Brotato/) without the limits
the game puts on harvesting, Piggy Bank, drops and crates after wave 20, so the builds that scale
on them keep working.

**Status (2026-12-07):** all four rules, the UI and the brotato:together support are built and
had their first playtest; not on the Workshop yet. The [plan](docs/plan.md) has the phases; the
[audit](docs/audit.md) has what the game changes after wave 20 and what late endless waves cost
with the rules on.

Mod id: `einfluffles-BrotatoEndless` · source: [`src/einfluffles-BrotatoEndless`](src/einfluffles-BrotatoEndless) · license: [MIT](../../LICENSE)

## Requirements

- Brotato with its Mod Loader. Solo, local co-op, and online with
  [brotato:together](../brotato-together), where every player needs this mod in the same version.

## Rules

Each rule is a switch, all on by default. The host picks them for the run; they only act in an
endless run, once the game's own limit would start.

| Rule | With the switch on |
|---|---|
| Harvesting | Harvesting grows at the end of every wave as up to wave 20, Crown and Farmer included, without decay. Crown stays in the shop. |
| Piggy Bank | Piggy Bank pays as up to wave 20 and stays in the shop. |
| Drops | Material, consumable and mutation fruit chances stay at wave 20's. |
| Crates and % damage | Elites, bosses and looters drop crates as up to wave 20; health-% damage and charm chance are not divided. |

## How to play

- **Character selection:** Run options → **Endless++** opens the list; pick a rule to switch it.
  The choice is remembered for the next run.
- **Wave-20 shop:** **Endless++** is in the title row (solo) or above the Endless button (co-op);
  it changes the rules of this run before you pick Endless. Later it is fixed.
- The shops from wave 20 on and the pause menu of an endless run show the rules in force.
- Only player 1 changes the rules; online, the host's player 1, and every client follows.

## Tests

`tools/check.sh mods/brotato-endless` runs the headless suites of
[`tests/einfluffles-EndlessTests`](tests/einfluffles-EndlessTests) ([Testing](../../docs/testing.md)):
the settings, the rules' economy and loot, the shop pool, the UI and the texts, alone and with
brotato:together.

- `tools/check.sh -s together,late_load mods/brotato-endless`: the opt-in `late_load` suite, loot
  and snapshot size of late endless waves with the rules off and on (a few minutes).
- `tools/check-pair.sh endless_rules endless_shop_change endless_resume`: online with
  brotato:together, a host and clients as headless games
  ([Pair tests](../../docs/testing.md#pair-tests)).
