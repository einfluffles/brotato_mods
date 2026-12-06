# brotato:endless++: plan

Status: plan of 2026-12-05. Phase 0 done ([audit](audit.md)); the maintainer's decisions are in. Written for the Claude that builds it. Every merge
needs the maintainer's explicit OK, as for the other mods.

## 1. What the mod is

Brotato's endless mode switches several things off or decays them once wave 20 is over. Builds that
scale on them (harvest, Saver, Farmer, Chainsaw) are dead in endless. brotato:endless++ removes
those limits. It must work solo, in local co-op and online with
[brotato:together](../../brotato-together), and it must not slow brotato:together down.

| | |
|---|---|
| Display name | brotato:endless++ |
| Folder | `mods/brotato-endless/` |
| Mod id | `einfluffles-BrotatoEndless` (namespace `einfluffles`, name `BrotatoEndless`; no `+` in the id) |
| Shape | Like brotato:trade: `src/`, `tests/einfluffles-EndlessTests/`, `docs/`, README, CHANGELOG, `workshop.json`, `preview.svg`, `translations.csv` (13 languages) |
| Optional dependency | `einfluffles-BrotatoTogether` |

### Rules (all four in scope, each a switch)

Checked against the game code (1.2.0.6) in the [audit](audit.md); the maintainer's decisions of
2026-12-05 are in. Finding numbers (#) refer to the audit.

| Rule (switch id) | What the game does after wave 20 | With the switch on |
|---|---|---|
| `harvesting` | Harvesting no longer grows at the end of a wave (5% base, Crown +8, Farmer +3); it loses 20% instead, from the end of wave 21 (#1). From wave 20 on, Crown leaves the shop pool (#3). | Harvesting grows at the end of every wave as it does up to wave 20, Crown and Farmer included. No decay. Crown stays in the pool. |
| `piggy_bank` | Piggy Bank pays nothing from wave 21 (#2). From wave 20 on, it leaves the shop pool (#3). | Piggy Bank pays as up to wave 20 and stays in the pool. A negative sum (Entrepreneur) keeps the game's -100% after wave 20: a character trait, not endless balancing. |
| `drops` | Material drop chance `max(50%, 100% - 1.5% x wave)` keeps falling (no endless switch; 70% at wave 20, 50% from wave 34) (#4). Consumable chance is divided by 1 + endless factor (#5). DLC2 mutation fruit chance falls every 10 waves (#10). | The chances of wave 20: materials 70% (x0.65 in horde waves), consumables undivided, mutation fruit at its base chance. |
| `crates_and_percent_damage` | Elites, bosses and looters no longer guarantee a crate; bosses no longer drop a legendary one (#6, #7). Health-% damage (Chainsaw, Giant Belt, Greek Fire) is divided by max(1, endless factor x 0.2), from wave 39 (#8). Charm chance is divided by max(1, endless factor / 2), from wave 34 (#9). | Elites, bosses and looters drop as up to wave 20. Health-% damage and charm chance are not divided. |

Player bans always apply: the game removes ban tokens before the endless filter. The reduced-drop
characters' lower material value is not wave-related and stays.

Each rule is active from the wave where its limit starts: the shop pool from wave 20
(`current_wave >= nb_of_waves`), everything else after wave 20.

### Not changed (out of scope)

Enemy HP, damage and speed scaling, i-frame scaling, the DLC1 cursed and DLC2 mutated item
modifiers that stop growing at wave 21 (#11), the enemy cap, boss and elite waves, the end
of horde waves, shop prices and reroll costs (their endless factor stays; it is the counterweight
to unlimited harvesting), wave length. No caps on harvesting or Piggy Bank: the maintainer's call
(2026-12-05) is that the enemy cap and players who pick up materials instantly (Gecko, Sifd) keep
it in check. Caps come back on the table only if phase 5 measures lag or desync.

## 2. Settings: per run, chosen by the host

The maintainer wants the rules to be **lobby settings that the host sets for everyone**.

- **Where they are chosen.** An "Endless++" button in character selection's run options (the box
  with the game's Endless toggle). It opens a small panel with the four switches. In co-op only
  the player who owns the run options (player 1, the host online) can change them.
- **Defaults.** All four on. The panel remembers the last choice on this machine
  (`user://einfluffles-BrotatoEndless/last_rules.json`), so a host does not pick again every run.
  The Mod Loader `config_schema` holds the same four booleans as the first-run default.
- **Lifetime.** The choice is made when the run starts and is stored **in the run state**. It
  then travels with the save (a resumed run keeps its rules) and with brotato:together's run state
  to clients. A client's own config and remembered choice are never used for a run it joined.
- **Change in the wave-20 shop.** Player 1 may change the rules again in the wave-20 shop, where
  the game offers endless (decided 2026-12-05). After that shop they are fixed. Under
  brotato:together the host must make the change reach clients: brotato:together's run
  fingerprint does not include a mod's field, so the change goes with `is_endless_run` or forces
  a run-state refresh (audit, "Settings in the run state").
- **Visible to everyone.** A short read-only line ("Endless++: harvesting, piggy bank, drops,
  crates") where players look before and during endless: the wave-20 shop next to the Endless
  toggle and the pause menu. Clients see it from the run state.
- **Endless off.** The rules only act when `RunData.is_endless_run` is on and the wave is past 20.
  A normal run is untouched whatever the switches say.


## 3. Fitting brotato:together

What brotato:together already gives and requires (see its
[implementation notes](../../brotato-together/docs/implementation.md), sections 3, 5 and 7):

- **Same mods everywhere.** `session/compat.gd` rejects a client whose mod ids or versions differ
  from the host's. So every player needs brotato:endless++ in the same version; nothing to build
  for that. Settings are *not* compared, which is why they must live in the run state (section 2).
- **The host owns the run.** Battle, end-of-wave harvesting, drops, crates and shop rolls run on the
  host only; a client's battle is a frozen puppet copy. The rules therefore need no networking of
  their own: they act on the host, and the result reaches clients with the run state and the
  snapshots. A client only needs the settings for what it displays (tooltips, the read-only line).
- **No new intents.** Only the host's player 1 sets the rules, before the run, on the host's own
  screen. No client press ever changes them.

Rules for the code, so brotato:together stays on its fast path:

1. **Do not extend `PlayerRunData` or `ProgressDataLoaderV3`.** brotato:together's run apply falls
   back to deserializing the whole run on every state when either is extended
   (`sync/run_apply.gd`, `_plain`; implementation notes, "Partial apply on a client"). That costs
   tens of ms per state in a late run.
2. **Change stats only through the game's own functions** (`RunData.add_stat` and the like). A
   value written straight into `effects` is caught by brotato:together's once-a-second safety net
   and logged as a warning on every change ("changed without a change of its fingerprint").
3. **Settings in part `c`.** Extra top-level fields of the run state's common part are copied
   through on the fast path (`RunApply._common_objects`: "the rest of part c is copied"). Phase 0
   showed that a field added by an extension of `RunData` (`get_state` / `resume_from_state`)
   survives the save loader and brotato:together's fast path (audit, "Settings in the run state").
   So the settings are stored there, under `einfluffles_endless_rules`, and nothing changes in
   brotato:together.
4. **Before the run** (character selection) a client does not need the settings; the read-only
   line appears once the run state has them. Mirroring the panel itself on client screens is a
   stretch goal (it would go through `sync/menu_puppet.gd`'s run options).

Performance to watch (phase 5): with `drops` on, endless waves keep twice as many materials on the
ground as the game's 50%. Materials are not under the enemy cap and are entities in every
snapshot. brotato:together measured late endless waves at 1200 to 1300 entities (implementation
notes, "Position budget"). Measure, do not cap pre-emptively. Measured 2026-12-06
([audit](audit.md#late-endless-load-phase-5)): materials never exceed the game's own cap of 50
lying pieces (`MAX_GOLDS`), with the rules off as well; what grows is lying fruit, up to 130 more
resting entities in a heavy 4-player wave (+233 B and +0.6 ms host build a snapshot).

## 4. Phases

Each phase is one PR (phase 3 may be one PR per rule). Run `tools/lint.sh` and
`tools/check.sh mods/brotato-endless` (and `mods/brotato-together` when it is touched) before
asking for review. `reference/` is never committed.

### Phase 0: audit (no mod code)

In the decompiled game (`reference/`, see [Game code](../../../docs/game-code.md)), find every
place where endless or a wave past 20 changes a player-side value. Search for `is_endless_run`,
`endless`, `get_endless_factor` (or whatever the factor is called), comparisons of the wave with 20
or `nb_of_waves`, `piggy`, `crown`, `harvesting`, `legendary`, `item_box`, and the pool filter added
in New Dawn.

Output: `mods/brotato-endless/docs/audit.md` with one row per finding: file :: function, the
condition, the formula, which rule it belongs to, and the planned hook (which function to extend,
and how it computes the wave-20 value). Add the hook points to
[docs/brotato-hooks.md](../../../docs/brotato-hooks.md) as a new section, in its style. Also answer
section 3, rule 3 (does an extra `RunData` field survive the loader?), with a test in a scratch
headless run. Stop and report to the maintainer before phase 1 if the code disagrees with the
table in section 1.

### Phase 1: scaffold

Folder, `manifest.json` (copy brotato:trade's shape: `optional_dependencies`, `config_schema`
with the four booleans), `mod_main.gd`, `l10n.gd` (own copy, as brotato:trade does), empty
`translations.csv`, README skeleton, CHANGELOG, `workshop.json` without a live id yet, test mod
with an empty suite. Check that `tools/package.sh`, `check.sh` and the release workflows pick the
new folder up; fix the tools if they list mods by hand.

### Phase 2: settings model

`rules/settings.gd`: the four switches, defaults, the remembered choice, read and write of the
run-state field (section 3), the change in the wave-20 shop, and `is_active(rule)` = switch on
and endless run and the rule's wave reached (the pool from wave 20, the rest after it). Every rule
hook asks only `is_active`. The hooks that swap the wave keep the real wave in the settings model,
so nested hooks decide with it (audit, "Notes for phase 3").

### Phase 3: the four rules

One script extension per game function the audit names, each a thin wrapper: when `is_active`
is false, the game's own code runs unchanged; when true, compute what wave 20 would give. Keep the
endless factor itself untouched (enemy scaling and prices depend on it); change only the
player-side uses. Mind the Mod Loader's backup problem for scripts whose class defines
`duplicate()` (`Effect` and other resources; [brotato-hooks.md](../../../docs/brotato-hooks.md)
section 6 and brotato:together's `extensions/script_backup.gd`).

### Phase 4: UI and texts

The Endless++ button and panel in the run options and, for player 1, in the wave-20 shop next to
the game's endless choice; the read-only line in the wave-20 shop and the pause menu, and the tooltips the game shows for Harvesting and Piggy Bank (the "decreases after
wave 20" texts must not lie when a rule is on). All texts in `translations.csv`, 13 languages,
checked by an `l10n` suite like brotato:trade's.

### Phase 5: brotato:together and performance

- Pair tests (`tools/check-pair.sh`) with both mods: the host's choice reaches every client's run
  state; a client's own different config changes nothing; a resumed online run keeps the rules;
  `RunStore.fallbacks` does not grow because of endless++. Done 2026-12-06: scenarios
  `endless_rules`, `endless_shop_change` and `endless_resume` ([testing](../../../docs/testing.md)),
  run by name.
- A late-endless measurement with all rules on (wave 40 and wave 60, 2 and 4 players), using
  brotato:together's `late_load` suite and host report: snapshot size, entity count, host build
  time. Compare with the rules off. Report numbers to the maintainer; caps or a material-merge
  setting are only built if this shows a problem. Done 2026-12-06 with the opt-in suite
  `late_load` (its own measurement in `main.tscn`, brotato:together's snapshot code): numbers and
  findings in the [audit](audit.md#late-endless-load-phase-5); no problem found, no cap built.
- An online playtest with the maintainer.

### Phase 6: release

README (how to play, the rules table, Together notes, limitations, tests), preview art, CHANGELOG,
then [Releasing](../../../docs/releasing.md). The Workshop item is created once by the maintainer;
its id goes into `workshop.json`. The Workshop text says that every player in an online lobby
needs the mod, and that the host's choice applies.

## 5. Tests (`tests/einfluffles-EndlessTests`)

| Suite | Covers |
|---|---|
| `rules` | Each rule on and off at waves 19, 20, 21, 35 and 60: harvesting growth with and without Crown and Farmer, Piggy Bank payout (Entrepreneur's -100% unchanged), material, consumable and mutation fruit chances, elite, boss and looter crates, health-% damage, charm chance. A non-endless run is unchanged with every switch on. |
| `pool` | Crown offered from wave 20 with `harvesting` on, Piggy Bank with `piggy_bank` on, neither with the switch off; a player's ban still wins. |
| `settings` | Defaults, the remembered choice, the field in the run state, save and resume, a change in the wave-20 shop and none after it, only player 1 can change the panel. |
| `together` | With brotato:together loaded: host's settings on a client, a change in the wave-20 shop reaches the client, a client's local config ignored, no extra run-apply fallbacks. |
| `l10n` | As brotato:trade's. |
| `ui` | The Endless++ button and list in the run options, the solo and co-op wave-20 shops (only player 1, on screen in every language), the rules line in the shop and the pause menu, the tooltips. |
| `together_ui` | With brotato:together loaded: a client shows the host's rules and cannot change them. |
| `late_load` | Opt-in (`tools/check.sh -s together,late_load mods/brotato-endless`, about 2.5 min): late endless waves 40 and 60, 2 and 4 players, rules off and on, played by the game's spawner and loot code; what lies on the ground and what brotato:together's snapshots of it cost. |

The rules suites are split by branch: `economy` (harvesting, Piggy Bank), `pool` and
`together_economy`, and `loot` (drops, crates, health-% damage, charm, with timings).
