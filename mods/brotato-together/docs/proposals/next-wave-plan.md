# brotato:together: plan for the next wave

Status: plan of 2026-11-30, status updated 2026-12-01: every open item but F2 is built, gate
reviewed and in the stack. Tracking issue:
[#201](https://github.com/einfluffles/brotato_mods/issues/201). Nothing of the stack below is
merged yet; every merge needs the maintainer's explicit OK.

Update 2026-12-05: the stack is merged and shipped with the release of 2026-12-05 15:47 UTC
(protocol 41), F2 (Panel and StyleBoxFlat) included. The status below is that of 2026-12-01,
kept as history. How the code works now: [implementation notes](../implementation.md).

Documents that belong to this plan:

- This plan: status, workstreams, protocol strategy, conflict map, briefs, validation.
- [Run state deltas: proof of concept](run-state-delta-poc.md) (PoC 1): patches against the
  client's version, items by id, hot values.
- [Run state format: proof of concept](run-state-format-poc.md) (PoC 2): bin_keys instead of
  JSON text, compressors, part ids.
- [Wave start and level-up panels](wave-start-and-panels.md) (spike I1): where the wave-entry
  stall and the level-up panel cost go on a client, and the PRs W1, P1, P3 and W3.
- The FX mirror proposal (`docs/proposals/fx-mirror.md`) is on the branch of
  [#189](https://github.com/einfluffles/brotato_mods/pull/189), not on main yet.

Basis: main at c5d1e57 (protocol 35), #189 (protocol 36), the two proof-of-concept branches
(local, measurement code only, not in the repo), the host logs of two real sessions on
2026-11-29, and local runs with the game's engine. Effort is not a criterion here; outcome and
safe parallel work are.

## 0. Status

| Item | What | PR | State |
|---|---|---|---|
| FX mirror | mirror code-made visual nodes to clients (protocol 36) | [#189](https://github.com/einfluffles/brotato_mods/pull/189) | draft, base of the FX stream |
| F0 | split the FX mirror into host, client and rules | [#190](https://github.com/einfluffles/brotato_mods/pull/190) | in stack, reviewed |
| F1 | FX template rules (allowlist, ranges, finite values, host pre-check) | [#199](https://github.com/einfluffles/brotato_mods/pull/199) | in stack, reviewed |
| F2 | Panel and StyleBoxFlat | none | not started (paused) |
| F3 | host capture cost | [#200](https://github.com/einfluffles/brotato_mods/pull/200) | in stack, reviewed |
| F4 | client apply cost and the twin fix | [#195](https://github.com/einfluffles/brotato_mods/pull/195) | in stack, reviewed |
| F5 | tests for the real template path | [#197](https://github.com/einfluffles/brotato_mods/pull/197) | in stack, reviewed |
| R0 | run parts split, pipeline seam, replay tool, run oracle | [#192](https://github.com/einfluffles/brotato_mods/pull/192) | in stack, reviewed |
| R1 | `run_diff` library | [#196](https://github.com/einfluffles/brotato_mods/pull/196) | in stack, reviewed |
| R2 | `run_gear_ids` library | [#198](https://github.com/einfluffles/brotato_mods/pull/198) | in stack, reviewed |
| R3 | `run_part_codec` library (JSON and bin_keys) | [#194](https://github.com/einfluffles/brotato_mods/pull/194) | in stack, reviewed |
| R4 | wiring: patches, items by id, hot values (protocol 37) | [#211](https://github.com/einfluffles/brotato_mods/pull/211) | in stack, reviewed |
| R5 | bin_keys switch, splices for shifted lists (protocol 38) | [#212](https://github.com/einfluffles/brotato_mods/pull/212) | in stack, reviewed |
| R6 | partial client deserialize | [#213](https://github.com/einfluffles/brotato_mods/pull/213) | in stack, reviewed |
| T1 | host telemetry and the unsupported-node report | [#207](https://github.com/einfluffles/brotato_mods/pull/207) | in stack, reviewed |
| S0 | load harness for 420, 800 and 1300 entities | [#191](https://github.com/einfluffles/brotato_mods/pull/191) | in stack, reviewed |
| S1 | room in `battle_client.gd` and `snapshot.gd` | [#206](https://github.com/einfluffles/brotato_mods/pull/206) | in stack, reviewed |
| S2 | position budget with priorities (protocol 39) | [#214](https://github.com/einfluffles/brotato_mods/pull/214) | in stack, reviewed; gate: T1 real-session data ([#203](https://github.com/einfluffles/brotato_mods/issues/203)) |
| I1 | spike: wave-entry stall and level-up panels | none (report) | done: [report](wave-start-and-panels.md) |
| W1 | keep `main.tscn`'s dependencies loaded for the session (from I1) | [#208](https://github.com/einfluffles/brotato_mods/pull/208) | in stack, reviewed |
| P1 | build the level-up gear rows during the wave (from I1) | [#210](https://github.com/einfluffles/brotato_mods/pull/210) | in stack, reviewed |
| P3 | cheaper own panel start (from I1) | [#210](https://github.com/einfluffles/brotato_mods/pull/210) | in stack, reviewed |
| W3 | fill the warm pools over several frames (from I1) | [#209](https://github.com/einfluffles/brotato_mods/pull/209) | in stack, reviewed; real session open |
| Tools | `check-window.ps1 -Engine game`, `check-pair.sh` in Windows worktrees | [#204](https://github.com/einfluffles/brotato_mods/pull/204), [#205](https://github.com/einfluffles/brotato_mods/pull/205) | in stack, reviewed |

**Stack** (GitHub stack #193), bottom to top: #191 (S0), #192 (R0), #189 (FX mirror), #190 (F0),
#194 (R3), #195 (F4), #197 (F5), #196 (R1), #198 (R2), #199 (F1), #200 (F3), #202 (this plan),
#204 and #205 (tools), #206 (S1), #207 (T1), #208 (W1), #209 (W3), #210 (P1 + P3), #211 (R4),
#212 (R5), #213 (R6), #214 (S2), then this status update. S0 and R0 change nothing for players
and can merge first. What still needs Windows, late-run saves or real sessions is collected in
[#203](https://github.com/einfluffles/brotato_mods/issues/203).

## 1. What the evidence says, in one page

| Problem | Evidence | Source |
|---|---|---|
| Client frames of 50 ms or more in a wave are run-state handling | 339 windows, worst 75 ms on average: run parse 11.4, deserialize 15.4, level-up panels 16.7 | real session |
| Run parts are resent whole | shop 180 KB per screen on average, up to 2.4 MB; level-up 112 KB, up to 1.56 MB | real session |
| Patches plus items by id fix bytes and parse | shop 222.8 to 16.7 KB, level-up 87.1 to 5.2 KB, parse 64 to 1.6 ms, exact on all states | PoC 1, Docker |
| bin_keys halves encode and decode | host 38.0 to 14.7 ms, client 17.8 to 7.3 ms, bytes +26% | PoC 2, game engine |
| Deserialize is what is left | about 43 ms for a full state whatever the format | PoC 2, game engine |
| Entities reach 1171 to 1275 | three times the largest tested case (420) | real session |
| Relay loss is close to zero | 3 network gaps against 281 own stalls; Steam connection quality 1 / 1 | real session |
| FX mirror with Kozmik weapons is cheap, spawn cost dominates | 3 to 6 nodes, 0.10 to 0.25 ms per snapshot, 40 to 60 B | game engine, local |
| A hostile FX template could freeze a client | unbounded per-frame and start-up work in particle and animation properties; fixed by F1 (#199) | engine probes |
| Kozmik's area telegraphs are Panels | `Panel` + `StyleBoxFlat` not in the class lists | Kozmik source |
| Real sessions log neither host build time nor snapshot bytes | absent from both logs | real session |
| Wave entry stalls a client about 600 ms, level-up panels rebuild every wave | see the [I1 report](wave-start-and-panels.md) | real session, game engine local |

"Real session" means the host logs of two real two-machine sessions of 2026-11-29 (Steam relay,
real game build). Those logs and the saves used below are private and never enter the repo.

## 2. Workstreams and PRs

Four streams. Letters are stream ids, numbers the order inside a stream.

```text
FX   (base: #189's branch docs/fx-mirror-proposal)
  F0 split + scaffolding -> F1 rules ----> F2 Panel/StyleBoxFlat
                         -> F3 host capture cost
                         -> F4 client apply cost + twin fix
                         -> F5 FX_TEMPLATE path tests
  then #189 merges into main as one unit (protocol 36)

RUN  (base: main)
  R0 split + pipeline seam + replay tool + scaffolding
    -> R1 run_diff library      \
    -> R2 run_gear_ids library   > parallel, new files only
    -> R3 run_part_codec library/
    -> R4 wiring: patches + items by id + hot values (wire change)
    -> R5 bin_keys switch (wire change)
    -> R6 partial client deserialize (client only)

TEL  (base: main after #189)
  T1 host telemetry + unsupported-node report

SNAP (base: main; code after #189)
  S0 load harness for 1300 entities (tests only)
  S1 prep refactor of battle_client.gd and snapshot.gd (after #189 merges)
  S2 position budget with priorities (after S0 numbers, T1 data and S1)

Spike (report only, no PR): I1 wave-entry stall and level-up panels
  -> W1 keep main.tscn loaded
  -> P1 + P3 level-up panels without the per-wave rebuild
  -> W3 warm pools over frames (after a real session with W1)
```

### What waits, and why

- **Generic replication of existing nodes** (tints, hidden sprites, weapon sprite tweens): needs
  T1's unsupported-node counts from a real Kozmik session to size it, and it reworks `pose.gd` and
  `looks.gd`, which S2 also reads. After S2.
- **Mod-facing API and extension-state replication**: no data yet on which mods players run. After
  T1's report has been in a release.
- **Acked snapshot deltas, independent chunks, engine interpolation, per-kind send rates,
  threads**: loss is near zero and the mirror is not the stutter. Revisit when T1 shows snapshot
  bytes at 1000+ entities after S2.
- **Cheap cursed items** (re-deriving a curse from `curse_factor`): PoC 1 did not try it; half of a
  late run's items fall back to a patch against their base, which already works.
- **CanvasLayer HUD parents, stylebox colours changed after spawn, code-made textures** in the FX
  mirror: after a real session with #189 shows which of them matter.

## 3. Protocol version strategy

- `Protocol.VERSION` is a join gate, and numbers are free. **Every merged PR that changes what goes
  over the wire bumps it by one**, so two dev builds can never pair up wrongly. The number is set in
  the last rebase before merge (`main's value + 1`), never earlier, so parallel PRs do not fight
  over it.
- **Releases are batched**, three of them:
  - Release A: #189 with F0, F1, F3, F4 and F5 (F2 if it is ready), plus T1. Protocol 36. T1
    changes no message.
  - Release B: R4 and R5 (37, then 38), with R6 if it is ready, and W1 / P1 / P3 if they are
    ready (none of them changes the wire). Players see one jump.
  - Release C: S2. No layout change is planned (see S2); it bumps only if the client must tell
    the two behaviours apart.
- **#189 merges first and is not folded.** F0 to F5 are PRs into its branch, so #189 lands on
  main as one reviewed unit with protocol 36. RUN branches off main and never touches FX files, so
  it only rebases over `net/protocol.gd`, the changelog and the README lines.
- Wire-changing PRs: R4, R5. Not wire-changing: F1 to F5 (inside 36), R0 to R3, R6, T1, S0, S1,
  W1, P1, P3, W3.

## 4. Conflict map

Files near the lint limit: `sync/battle_client.gd` 997 (998 with #189), `sync/snapshot.gd` 981
(990), `sync/upgrades_sync.gd` 976, `sync/shop_sync.gd` 960, tests `mod_main.gd` 975 (998 once F0
and R0 are both in).

| PR | Owns (edits freely) | Touches lightly | Must not touch |
|---|---|---|---|
| F0 | `sync/fx_mirror.gd` (split into `fx_host.gd`, `fx_client.gd`, `fx_rules.gd`), tests `mod_main.gd`, `shards.txt`, README suite table | `battle_host.gd`, `battle_client.gd` (preload names only) | run-state files |
| F1 | `fx_rules.gd`, `scene_description.gd` (`rebuild_node`, `_apply`), `fx_rules_tests.gd` | `fx_client.gd` (`_rebuild` only), `fx_host.gd` (`_template_of` pre-check only) | `fx_codec.gd` |
| F2 | `fx_rules.gd` (class lists), `fx_rules_tests.gd` | docs FX section | everything else |
| F3 | `fx_host.gd`, `fx_host_perf_tests.gd` | `battle_host.gd` (the one `capture` call) | `fx_client.gd` |
| F4 | `fx_client.gd` (`apply`, `_apply_values`, `_spawn`, `_twin`), `fx_client_perf_tests.gd` | none | `fx_host.gd`, `_rebuild` |
| F5 | `fx_template_path_tests.gd` | none | all source files |
| R0 | `run_parts.gd` (split into `run_sender.gd`, `run_store.gd`), new `run_pipeline.gd`, `dev/einfluffles-RunStateReplay/`, tests `mod_main.gd`, `shards.txt` | `mod_main.gd`, `shop_sync.gd`, `upgrades_sync.gd`, `battle_host.gd`, `battle_client.gd`, `upgrades_gear.gd` (preload names only) | FX files, `snapshot.gd` |
| R1 | new `run_diff.gd`, `run_diff_tests.gd` | none | all existing source |
| R2 | new `run_gear_ids.gd`, `run_gear_ids_tests.gd` | none | all existing source |
| R3 | new `run_part_codec.gd`, `run_part_codec_tests.gd` | none | all existing source |
| R4 | `run_sender.gd`, `run_store.gd`, `run_pipeline.gd`, `run_cache.gd`, `run_delta_tests.gd` | `net/protocol.gd`, `state_stream.gd`, `shop_sync.gd`, `upgrades_sync.gd` (a few lines each) | FX files, `snapshot.gd`, `battle_client.gd` beyond the store call |
| R5 | `run_part_codec.gd`, `run_pipeline.gd`, `run_cache.gd`, `run_state_codec.gd` | `net/protocol.gd`, `finite_json.gd` users | as R4 |
| R6 | `run_store.gd`, new `run_apply.gd`, `run_apply_tests.gd` | `shop_sync.gd`, `upgrades_sync.gd`, `upgrades_gear.gd` | host files |
| T1 | new `sync/host_report.gd`, `host_report_tests.gd` | `battle_host.gd` (three hook lines), `fx_host.gd` (read a counters dictionary) | client files |
| S0 | `late_load_tests.gd` | none | all source files |
| S1 | `battle_client.gd`, `snapshot.gd` (moves only) | their users' preloads | behaviour |
| S2 | `battle_host.gd` (`_build_snapshot`), new `snapshot_budget.gd`, the file S1 created for the client's entity apply | `snapshot.gd` (`resolve`) | run-state files |
| W1 | new `sync/scene_keep.gd`, `wave_start_tests.gd` | `mod_main.gd` (one line) | owned files of every stream |
| P1 + P3 | `upgrades_gear.gd` (chunked prebuild, fast path), `gear_rebuild_tests.gd` | `upgrades_sync.gd` (`_on_battle_entered`, `_on_own_panel_changed`, net zero lines) | run-state files |
| W3 | `sync/warm_pools.gd` | `battle_client.gd` (the one `_warm.fill` call, net zero lines) | everything else |

Rules that keep parallel work apart:

1. **Scaffolding PRs own the shared registries.** F0 and R0 register every later suite (empty test
   files that pass), add the README suite rows and the doc section stubs. Later PRs edit only their
   own test file and their own doc section.
2. **Every later test suite goes through `_coop_suite`.** The tests' `mod_main.gd` is at 998 of
   1000 lines once F0 and R0 are both in, so no suite gets its own `_suite_<name>` function. A
   suite's `run()` may yield or not.
3. **One bullet per PR at the end of CHANGELOG "Unreleased"**, and only if players notice the
   change.
4. **`net/protocol.gd` is edited only by R4 and R5** in this wave. Exception: #189's final rebase
   fixes the stale `sync/fx_mirror.gd` comment in it (not R4).
5. Each contributor or agent works on its own branch, never on main, never on someone else's
   branch.
6. Kozmik files and the real saves never enter the repo. Tests in CI use DLC states and a
   synthetic "foreign mod" fixture; Kozmik and the real saves are for local validation only.
7. **Dev mods must not preload `src/` files at load time:** `tools/check-pair.sh` and
   `tools\play-local.ps1` load every dev mod next to an older release of brotato:together.
8. **W1, P1 + P3 and W3** touch files that R0, R6 and S1 also touch: P1 + P3 branch after R0
   merges and land before R6 (or R6 rebases onto them); W3 lands before S1 or goes into S1's new
   file after it.

## 5. Briefs

Common to every brief: Godot 3 GDScript; lint limits 1000 lines per file and 100 characters per
line; no em dashes in any text; `tools/check.sh` and `tools/lint.sh` clean; docs in
`docs/implementation.md` updated in the PR's own section; no push to main or to someone else's
branch; merges need the maintainer's OK. The decompiled game is under `reference/` (local, not in
the repo; see the repo README). Each PR passes a gate review before merge; the heavy gates are F1
(security), R4 (the commit point and the fallback) and R5 (exact values in every consumer).

### F0: split the FX mirror, scaffold the stream (#190)

- **Base:** `docs/fx-mirror-proposal` (#189). PR into that branch.
- **Goal:** no behaviour change. `sync/fx_mirror.gd` becomes `fx_host.gd` (watch, capture, values,
  templates), `fx_client.gd` (take, define, resolve, apply, twins) and `fx_rules.gd` (CLASSES,
  RESOURCE_CLASSES, limits, `texture_path`, `_game_owned`). Register empty suites `fx_rules`,
  `fx_host_perf`, `fx_client_perf`, `fx_template_path` (files, `SUITES`, `shards.txt`, README rows).
- **Acceptance:** the `fx_mirror` suite's checks pass unchanged in count; `git diff --stat` shows
  moves; no file over 700 lines.
- **Do not:** change any wire byte, rename a public method the tests call without updating them,
  fix bugs on the way.
- **Gate review:** diff is moves only (compare function bodies), preload cycles (the reason
  `fx_codec.gd` is separate), suite count.
- **As built:** a suite without its own `_suite_<name>` runs through the new `_coop_suite(name)`.
  F1 to F5 add nothing to `fx_mirror_tests.gd` (712 lines).

### F1: template rules (allowlist, ranges, finite values, host pre-check) (#199)

- **Base:** F0.
- **Goal:** a host cannot freeze or bloat a client through a template, and the host does not send
  what a client would reject.
- **Decisions made:** a per-class allowlist of template properties in `fx_rules.gd` (class to
  property to rule: any, range, enum, resource class, path extension). A property outside it is
  dropped on both sides with one warning naming class and property, not a rejection of the
  template. Inline resources get the same treatment per resource class. Every float in a template
  must be finite. Properties with per-frame or start-up cost (particle warm-up, amount, emission
  rate, speed scales, animation speeds, line precision) get ranges; the bounds are in
  `FxRules.RULES`. The rules must keep particle warm-up bounded on every start of a node, not only
  the first, including starts caused by values that arrive with snapshots. The host runs the
  client rules once per new template and, on failure, does not record the node.
- **Implementation notes:** the host pre-check is one call at the top of `fx_host.gd`
  `_template_of`, with the logic in `fx_rules.gd`, so F3's template cache in the same function
  merges trivially. `fx_rules.gd` `SKIPPED` must never be mutated (use `skipped()`). Host and
  client use the same function (`FxRules.build`).
- **Acceptance:** tests in `fx_rules_tests.gd`: the hostile templates found during the reviews
  (kept in the suite, not described here) are built, added to the tree and survive 5 frames with
  bounded engine work; NaN and inf are refused; a property outside the allowlist is dropped and the
  node still builds; every template the existing `fx_mirror` suite makes still passes; a node the
  client would reject is absent from the host's snapshot.
- **Tests required:** as above, plus one case per class in CLASSES with every allowlisted property
  set.
- **Do not:** add classes (F2), change `fx_codec.gd`, loosen `SceneDescription.rebuild` for scenes.
- **Gate review:** try to break it: every stored property of each class against the engine source
  for loops, allocations and file access; theme overrides; inline resources nested in inline
  resources; that the host pre-check and the client use the same function.

### F2: Panel and StyleBoxFlat (not started, paused)

- **Base:** F1 merged into the #189 branch.
- **Goal:** Kozmik's area telegraphs (solar wind strip, tide lane, slag band) and countdown pills
  reach clients.
- **Decisions made:** `Panel` joins CLASSES, `StyleBoxFlat` the FX resource classes, with allowlist
  entries (colours, border widths 0 to 64, corner radii 0 to 256, corner detail 1 to 20, shadow
  size 0 to 64, anti-aliasing). `custom_styles/panel` passes as the other overrides do. A stylebox
  colour changed after spawn is not followed: document it. Use F1's rule kinds as built in #199
  (`FxRules.RULES`, the per-class lookup through the parent class, `ENUM` and `RANGE` rules), and
  give every stored property of `StyleBoxFlat` a rule, because `describe_node` sends all of them.
- **Acceptance:** a test builds Kozmik's three shapes as its scripts do (the strip in
  `cosmic_boss_signatures.gd`, the lane in `nebula_rift_mechanics.gd`, the pill in
  `cosmic_kit_fx.gd`; copied as plain node setups, no Kozmik file in the repo), and the client has
  a Panel with the same rect, background and border colour under the right parent. Template count
  for 20 equal strips: 1.
- **Do not:** add `CanvasLayer` parents or containers.
- **Gate review:** stylebox properties against the engine for unbounded cost; mouse filter on
  clients (a Panel defaults to STOP, as on the host). F3's signature (#200) reads every stored
  name of a class: check that the new class and resource class are covered there too.

### F3: host capture cost (#200)

- **Base:** F0. Parallel with F1, F4, F5 (as built: rebased onto F1).
- **Goal:** cut the cost per new node and per snapshot, and make the cost visible.
- **Decisions made:** (1) cache the template index by a cheap signature before describing: class,
  script path, and the raw values of the template properties read in a fixed order; a full
  describe only on a signature miss. (2) at most 16 full describes per snapshot; the rest stay
  pending for the next one. (3) values: compare raw values first, quantize only what changed; a
  property that has not changed for 15 snapshots is read only on the node's refresh. (4) no capture
  when no peer is ready. (5) a public counters dictionary: nodes live, spawned, describes, dropped
  by reason and by mod id (the `res://mods-unpacked/<id>/` of the node's script or texture, else
  "unknown"), for T1.
- **Acceptance** (a stub project on the game's engine, `BrotatoLocal.exe`: not in the repo, a
  minimal project that spawns and tweens sprites under the mirror and times `capture`): steady
  capture of 85 sprites with scale and alpha changing at most 0.45 ms per snapshot (before: 1.46);
  a new node whose template exists at most 60 us (before: about 229); 200 sprites spawned in one
  frame cost at most 6 ms in any one snapshot. Wire bytes for the suite's bandwidth case within 5%
  of before. In `tools\play-local.ps1` with the Kozmik weapon scenario: FX capture at most 0.08 ms
  on average (before: 0.10 to 0.25).
- **Tests required:** `fx_host_perf_tests.gd` with relative checks (cached spawn at least 3 times
  cheaper than a describe) so CI does not depend on machine speed; a value that changes after 15
  quiet snapshots still reaches the client within one refresh; the cap leaves no node unsent after
  enough snapshots.
- **Do not:** change the wire format or the client.
- **Gate review:** the signature cannot map two different templates to one index (test with nodes
  that differ in one template property); the slow-read path cannot lose a change for longer than
  REFRESH; pending nodes freed before their turn.

### F4: client apply cost and the twin fix (#195)

- **Base:** F0. Parallel with F1, F3, F5.
- **Goal:** the per-frame cost follows what changed, not what exists.
- **Decisions made:** per (from, to) pair, compute once per node the indices whose values differ or
  are not yet applied; per frame touch only those; a node with none is skipped. `_spawn` under an
  entity returns false while its texture type is unknown, so a twin is not missed.
- **Acceptance** (the stub project on `BrotatoLocal.exe`, a second benchmark scene for the client
  side, not in the repo): 85 sprites with 2 of 11 values changing at most 0.30 ms per frame
  (before: 0.78); 85 static sprites at most 0.05 ms. Visual result identical: the existing blend
  checks pass.
- **Tests required:** `fx_client_perf_tests.gd` (relative: static nodes at least 5 times cheaper
  than changing ones); a twin test where the `TYPE_DEF` arrives three frames after the spawn and
  exactly one glow exists.
- **Do not:** touch `_rebuild`, `fx_host.gd`, `battle_client.gd`. (F1 adds two lines to
  `_set_value`'s `"amount"` branch for the warm-up bound; that merges cleanly with F4's methods.)
- **Gate review:** a value that reverts between two snapshots; a node whose parent returns from the
  pool; the retry of a late texture still works.

### F5: tests for the real template path (#197)

- **Base:** F0. Tests only.
- **Goal:** the paths production uses are exercised.
- **Acceptance:** `fx_template_path_tests.gd` covers: a template delivered as an `FX_TEMPLATE`
  message through `BattleClient._on_message`; one that arrives while the battle start is queued and
  is defined when it runs; one for another battle id that is ignored; the host's broadcast on a new
  template (a recording session stub); every template resent after a late `BATTLE_START`; the
  `ready` hook path (a node made in the first physics frame is mirrored); a pooled puppet whose FX
  child is freed and made again; two snapshots arriving out of order; an fx id reused after a wrap.
- **Do not:** change source files. A bug found is reported in the PR text for the owning stream.
- **Gate review:** each test fails when the code path it names is disabled (mutation check on two
  or three of them).

### R0: split run parts, pipeline seam, replay tool (#192)

- **Base:** main.
- **Goal:** no behaviour change, and a place for each later stage.
- **Decisions made:** `RunParts.Sender` and `RunParts.Store` move to `run_sender.gd` and
  `run_store.gd`. New `run_pipeline.gd` with the stages as functions that are identity today:
  host `split -> compact(key, part) -> encode(part) -> id`, client
  `decode -> expand(key, part) -> join`. New dev mod `dev/einfluffles-RunStateReplay` and
  `tools/run-state-replay.sh` / `.ps1`: PoC 1's sequences (saves, shop, level-up) replayed through
  the production `RunCache`, sender and store, reporting bytes, host ms, client ms (parse,
  deserialize) and exactness per state, on Docker and on `BrotatoLocal.exe`, with `-m` for mod
  folders or zips. A shared test helper `run_oracle.gd`: deserialize, serialize again and compare
  with the same done to the host's data (parsed structures, never text). Register empty suites
  `run_diff`, `run_gear_ids`, `run_part_codec`, `run_delta`, `run_apply`, `host_report`.
- **Acceptance:** all existing suites pass unchanged; the replay tool reproduces PoC 1's scheme A
  within 5% on the maintainer's late-run saves (shop later states about 222.8 KB, level-up about
  87.1 KB).
- **Tests required:** the oracle on a DLC state (as `dlc_borrow_tests.gd` makes the DLCs
  available) and on a fixture with a cursed item, a mutated item, a weapon with
  `dmg_dealt_last_wave`, and a synthetic foreign-mod item whose resource adds a field.
- **Do not:** change the wire, copy the saves or Kozmik into the repo.
- **Gate review:** moves only; the replay tool measures production code, not copies of it.
- **As built:** the replay matches PoC 1's bytes exactly for saves and level-up (shop 223.7 against
  222.8 KB, the shop offered other items), 30 of 30 states exact under the oracle, on Docker and
  on the game's engine. How to run it: `docs/testing.md`, "Run state replay" (added by #192).

### R1: run_diff library (#196)

- **Base:** R0. New files only.
- **Goal:** `run_diff.gd`: `diff(old, new)` and `apply(base, patch)`, ported from PoC 1's diff
  (measurement code, not in the repo; the patch format is described in the
  [PoC 1 report](run-state-delta-poc.md)).
- **Decisions made:** patch nodes as in the PoC (`=`, `d`, `a`, `x`). `apply` copies only the
  containers on patched paths and never changes the base. Two comparison modes, chosen by the
  caller: as JSON sees values (int 1 equals float 1.0) and strict (types and bits, NaN equals
  NaN). `apply` validates everything from the network: node shape, indices, splice bounds, depth
  at most 64, at most 100000 nodes; it refuses anything else, with a reason.
- **Acceptance:** property tests: for 2000 random pairs of nested values (dictionaries, arrays,
  ints, floats, strings, NaN), `apply(old, diff(old, new))` equals new in the chosen mode and old
  is unchanged; for every pair of consecutive states of the fixture run, the same; a patch for one
  changed leaf in a 400 KB part is under 200 B before compression. Malformed patches (wrong tag,
  index past the end, negative splice, a patch for a dictionary applied to an array) are refused
  without a script error, and the applier's work is bounded by what the patch touches.
- **Do not:** wire it in.
- **Gate review:** fuzz the applier; key order after `apply` (the check in R4 hashes the result);
  int and string keys that look alike.

### R2: run_gear_ids library (#198)

- **Base:** R0. New files only.
- **Goal:** `run_gear_ids.gd`: weapons, items, and the shop's offered and locked items as `[my_id]`,
  `[my_id, patch]` or the full dictionary, ported from PoC 1's items-by-id code.
- **Decisions made:** the base of an id is the resource's `serialize()` after `EffectArgs` settled
  it. The host announces `hash(base)` once per id and peer; a client whose own base hashes
  differently asks for that item in full from then on. An id without a resource travels in full.
  Caches are bounded (by count and bytes) and cleared per session.
- **Acceptance:** for every item, weapon and character of `ItemService` with both DLCs:
  `expand(compact(x))` equals x under the oracle. On the fixture: plain, cursed, mutated,
  foreign-mod and unknown-id items all round-trip. Compact gear of the fixture is at most 60% of
  the full size.
- **Do not:** try to re-derive curses; wire it in.
- **Gate review:** a base that differs between host and client (simulate by changing a resource on
  one side) falls back and stays correct; shared-resource mutation by `Effect.get_text`.

### R3: run_part_codec library (#194)

- **Base:** R0. New files only.
- **Goal:** `run_part_codec.gd`: encode a part to `{size, data}` and decode a payload to a value
  or null, for both formats: today's FiniteJson text and bin_keys.
- **Decisions made:** bin_keys is `var2bytes(key_shape(part))` then zstd at the engine's defaults;
  `key_shape` gives string keys only to a player's `effects` (and the dictionaries nested in it)
  and `active_sets`, ported from PoC 2. Decode: size cap as
  `RunStateCodec.MAX_UNCOMPRESSED_SIZE`, decoding in a function of its own, and a type check of the
  result, because the release build returns the error text as a String where a debug build raises
  a script error. A debug survey (host, off by default) logs any non-string key outside the known
  places and any value of a type JSON lacks.
- **As built:** received bytes are decoded with `StreamPeerBuffer.get_var(false)` instead of
  `bytes2var(data, false)` (same engine decoder; it returns null in both builds instead of a
  script error in debug builds; about 0.1 ms more per full state). An object nested inside a
  decoded value comes back as an `EncodedObjectAsID` and is never instantiated.
- **Acceptance:** on the fixture and on a DLC state: bin_keys decoded, deserialized and serialized
  again equals the JSON path under the oracle; raw var2bytes without `key_shape` is shown to fail
  the same test (so the test would catch a regression); NaN and inf survive bin_keys; cut, random,
  oversized and over-deep inputs return null without a script error. On `BrotatoLocal.exe` with
  the replay tool's full state: client decode at most 9 ms (JSON 17.8), host encode at most 17 ms
  (JSON 38.0).
- **Tests required:** as above; the comparison must be on serialized-again results, not on the
  absence of errors.
- **Do not:** wire it in; use deflate, gzip, FastLZ or key interning.
- **Gate review:** every place the game compares a key with a String (`_deserialize_effects` and
  others in `reference/`); the type check on every decode path.

### R4: wiring: patches, items by id, hot values (wire change) (#211)

- **Base:** main with R1, R2 and R3 merged. Still on JSON text.
- **Goal:** a changed part travels as a patch against the version the client has; gear by id; a
  change in hot values only does not deserialize.
- **Decisions made:**
  - The sender keeps, per peer and key, the parsed version it committed as sent, and diffs against
    that, never against its own last state. A body dropped or coalesced before sending is not
    committed.
  - `RunPipeline.compact` / `expand` (R0) are stateless and per screen, and `compact` runs before
    the unchanged-hash early exit in `RunCache.update`. R4 owns these files: add a per-peer step in
    `RunSender` (base hash per peer, full-entry fallback) and a store context on the client, and do
    not pay compaction for unchanged parts (R2 measured 30 to 44 us per entry even when cached).
  - Each patch carries the id of the base version it was made against; the client applies it only
    when that id matches the version it stores.
  - A patch goes out only when it is under half the part; otherwise the whole part.
  - The client applies the patch to its parsed copy and checks `hash()` of the result against the
    host's hash of its own parse of the new text. On a failed check, a missing base or a malformed
    patch it drops the part and sends a new reliable message "part needed" (key); the host forgets
    what that peer has for the key and sends the whole part. Record the known blind spot of
    `hash()` (R1 lists it: a wrong patch that leaves `null` where `false` belongs passes).
  - Compare parsed data, never text: the game leaves int and string keys side by side in
    `active_sets`.
  - `compact` and `expand` of the pipeline use R2 for `g<N>` and `s`. Cap the number of ids per
    base announcement.
  - Hot values on the client: a `p<N>` patch whose top-level keys are all in the list (gold,
    current_xp, current_level, current_health, max_health_end_of_wave, meca_parts,
    chal_recycling_current, consumables_picked_up_this_run, curse_locked_shop_items_pity,
    remaining_ban_token) sets them on the `PlayerRunData` and skips the deserialize. No separate
    hot part.
  - Late join, resync and `peer_ready`: whole parts, as today.
  - **Parse depth:** R4 stays on JSON, so it must bound the nesting depth of received text before
    `JSON.parse`, or ship together with R5 (whose decoder has a depth limit).
  - `Protocol.VERSION` plus one, set at the last rebase.
- **Acceptance** (replay tool, the maintainer's late-run saves with both DLCs and the three Cosmic
  mods, Docker): exact on every state under the oracle; shop later states at most 20 KB (today
  222.8), level-up at most 7 KB (87.1), wave to wave at most 40 KB (162.7); client parse over the
  shop sequence at most 3 ms (63.6); an xp-only change at most 1 ms on the client (7.8 to 9.6);
  host part loop over the shop sequence at most 230 ms (PoC 214, today 113; R5 brings it down).
- **Tests required** (`run_delta_tests.gd`): the three sequences on the fixture with the oracle
  after every state; a forced wrong patch leads to "part needed" and a correct state; a peer that
  resyncs gets whole parts; a body coalesced away is not treated as sent; two peers on different
  versions each get the right patch; `t` changes (a reroll with a counting item) travel as one
  value; a paid reroll hits the hot path and the gold is right; deeply nested input is refused
  before parsing.
- **Do not:** change the encoding (R5), deserialize partially (R6), touch FX or snapshot files.
- **Gate review:** the commit point of "sent" under backpressure and coalescing in
  `state_stream.gd`; every exit of the client's patch path ends in a correct state or a request;
  the hot list against `PlayerRunData.deserialize` in `reference/` (each field read plainly);
  memory of kept versions per peer; the depth guard; replay numbers reproduced.
- **As built (#211):** as decided, plus a 3 s wait for asked-for parts and a throttled `RUN_NEED`.
  The "client parse at most 3 ms" target came from PoC 1's parse-only column; the replay tool's
  "parse" now includes patch apply, check, expansion and base checks (PoC equivalent about 9 ms).
  Judge R4 by bytes, exactness and the client total instead. Shifted lists (an item removed from
  the middle) sent the gear part whole; R5 fixed that.

### R5: bin_keys switch (wire change) (#212)

- **Base:** R4.
- **Goal:** parts and patches travel as bin_keys; the host stops printing JSON for run parts.
- **Decisions made:** the pipeline's `encode` and `decode` use R3's bin_keys. A part's id is
  `[hash(bytes), bytes.size()]` of the bytes sent. `RunCache` compares bytes instead of text and
  `miss_paths` reads decoded data. The host diffs the key-shaped data directly in strict mode (the
  client decodes exactly that), so the host's parse of its own text goes away; pass
  `shaped := true` so the data is not shaped twice. Patches addressing `effects` or `active_sets`
  use the string keys `key_shape` makes. If `hash()` of the key-shaped data and of its decoded copy
  can differ for any state, the host hashes the decoded copy instead: prove which with a test. The
  patch check compares `[hash(bytes), bytes.size()]` of `var2bytes(result)` plus `hash(result)`;
  for a real checksum use MD5 through `HashingContext` over the bytes (R1's review measured 0.8 ms
  for a 700 KB part, SHA-256 1.8 ms). `decode` returns a failure reason (`[value, why]`, like
  `RunPipeline.decode`). `Protocol.VERSION` plus one.
- **Bounds on crafted input:** both decoders can be made slow by crafted input that stays within
  the 8 MB size cap, and highly compressible nested input can expand far beyond its wire size.
  R5's gate must decide bounds for decode time and expansion (for example a smaller per-part cap,
  a key-count or element-count limit) or record why it accepts the risk.
- **Types:** R2's bases are JSON-typed (every number a float) while bin_keys full entries keep
  ints. Check that deserialization does not mind floats in expanded by-id entries, or keep the
  bases JSON-typed.
- **Acceptance** (replay tool, same saves): exact on every state; on `BrotatoLocal.exe` a full
  state: host encode at most 17 ms (38.0), client decode at most 9 ms (17.8); host part loop over
  the shop sequence at most 120 ms on Docker (today 113, R4 about 214); shop later states at most
  25 KB, level-up at most 9 KB (bin_keys costs about 26% in bytes).
- **Tests required:** every R4 test passes unchanged; the oracle on DLC states; a NaN `current_xp`
  arrives as NaN and the game keeps it; ints in part `c` arrive as ints and the shop and level-up
  suites still pass; `hash(x) == hash(bytes2var(var2bytes(x)))` on every fixture part; the chosen
  bounds on crafted input.
- **Do not:** keep a JSON fallback on the wire; change what the battle start's whole run uses
  without measuring it with the replay tool first.
- **Gate review:** behaviour changes from exact values (NaN no longer 0, ints no longer floats) in
  every consumer of the parsed state (`shop_sync.gd`, `upgrades_sync.gd`, `upgrades_gear.gd`,
  `battle_client.gd`); the survey's output on the real saves with the Cosmic mods; the decode
  bounds.
- **As built (#212):** the part id is 63 bits of MD5 of the bytes plus the size (`[hash(bytes),
  size]` collided on plain int changes); the host diffs the decoded copy of its own bytes (the
  game mutates `elites_spawn` in place); patches carry the result's MD5; a bounded Myers splice
  node `m` (R1 follow-up) handles shifted lists; bounds: 4 MB per part, 4 players, 11 keys, 16 MB
  held, by-id expansion weighed and capped at 32 MB. Accepted risk: hash-colliding dictionary keys
  make the engine's decoder quadratic, as for every host message.

### R6: partial client deserialize (#213)

- **Base:** R5 (or R4 if R5 is late; it is client only).
- **Goal:** the largest remaining client cost goes: a change of `s` alone does not rebuild the run
  state, and a buy does not rebuild the whole player.
- **Decisions made:** new `run_apply.gd` maps patched paths to updates of the live objects:
  `s` to the shop's own fields; `t` to `RunData.tracked_item_effects`; `g<N>` splices to adding or
  removing that item or weapon on the kept lists; `p<N>` paths outside the hot list to a player
  deserialize as today. Anything it does not know falls back to today's path. After every partial
  apply in debug and test builds, an oracle compares with a full deserialize. `run_oracle.gd` lives
  in the dev mod and cannot be preloaded from `src/`: use an injected hook (tests and the replay
  set it) or a compare of its own in `src/`.
- **Acceptance** (replay tool): exact on every state; client time over the shop sequence at most
  45 ms on Docker (R4 about 95, today 161.8); a reroll at most 1 ms (about 3), a buy at most 5 ms
  (10 to 13).
- **Tests required** (`run_apply_tests.gd`): each path kind against the full deserialize on the
  fixture and a DLC state; an unknown path falls back; a foreign-mod field in a player falls back.
- **Do not:** change the host or the wire.
- **Gate review:** every game cache that `resume_from_state` or `deserialize` refreshes (item
  counts, `LinkedStats`, sets) is refreshed by the partial path too; fallbacks are counted and
  logged.
- **As built (#213):** also sets WARM player fields (existing effect values, appearances,
  upgrades, bans) without a deserialize, else a buy stays at 7 ms; checks kept weapons against
  the part every state, because the game writes `dmg_dealt_last_wave`, tracked values and
  projectile effect values into them during a wave. Reroll 1.22 ms (target 1: the game's own item
  deserialize).

### T1: host telemetry and the unsupported-node report (#207)

- **Base:** main after #189 merged.
- **Goal:** real sessions log what the roadmap needs.
- **Decisions made:** new `sync/host_report.gd`, one line per 10 s of battle in the host's log:
  snapshot build ms (average, worst), of which FX capture; bytes per snapshot (average, largest)
  and packets at 1200 B; entities (average, largest); FX nodes, spawns, describes; templates and
  types. One line per battle end: FX nodes not mirrored, by reason and mod id, top 5. No message
  changes, no new client data.
- **What F3 (#200) gives it:** `FxHost.counters` with `live`, `spawned`, `describes` and
  `dropped[reason][mod id]`. Two limits: the `parent` reason also counts the game's own code-made
  nodes anywhere in the tree (a HUD sprite under a `CanvasLayer` counts as `parent` / `unknown`),
  and classes outside `FxRules.CLASSES` are filtered before counting, so unsupported classes need
  a counter of their own if the report is to name them.
- **Acceptance:** the lines appear in `tools\play-local.ps1` runs; cost of the report itself under
  0.02 ms per snapshot; no Steam ids or player names in the lines.
- **Tests required** (`host_report_tests.gd`): the numbers of a scripted battle match what the
  test counts itself.
- **Do not:** touch client files or `fx_host.gd` beyond reading its counters.
- **Gate review:** nothing personal in the log; the timing wraps the right calls.
- **As built (#207):** counts unsupported code-made visual nodes itself (under `main`,
  `_gpe_container` and the players; pooled containers not watched, to stay in budget); 4.4 us per
  snapshot. A vanilla battle ends with a `parent (unknown)` baseline readers should subtract.

### S0: load harness for 1300 entities (#191)

- **Base:** main. Tests only.
- **Goal:** numbers for 800 and 1300 entities, as the real sessions had: host build ms, snapshot
  bytes and packets, client mirror ms per frame and parse ms, headless and on `BrotatoLocal.exe`.
- **Acceptance:** `late_load_tests.gd` prints them for 420, 800 and 1300 entities with the
  enemy, projectile and gold mix of the 2026-11-29 session; the 420 case matches the recorded
  2.7 KB within 10%.
- **Gate review:** the mix is realistic (resting share, projectile share).
- **As built:** at 1300 entities the host builds a snapshot in about 9 ms on the game's engine and
  sends about 8 KB in 7 packets, so S2 is needed. Times are printed, never checked.
  `RECORDED_BYTES` moves with snapshot format changes such as S2's budget.
- **Tools follow-up:** the game-engine numbers came from a private copy of `reference/` without
  the "steam" feature, as `tools\play-local.ps1` makes one. `tools\check-window.ps1` keeps that
  feature in its game copy and so could not run on `BrotatoLocal.exe`. Done in #204:
  `tools\check-window.ps1 -Engine game`.

### S1: room in battle_client.gd and snapshot.gd (#206)

- **Base:** main after #189 merged. Moves only.
- **Decisions made:** the client's entity apply and spawn (`_apply_entities`, `_spawn`, `_despawn`
  and their helpers) move to `sync/entity_mirror.gd`; the event codec of `snapshot.gd`
  (`_put_event`, `_get_event` and their helpers) to `sync/snapshot_events.gd`. Target: both files
  under 800 lines.
- **Gate review:** moves only; suite counts unchanged.
- **As built (#206):** composition instead of inheritance (Godot 3 static code cannot read a base
  script's constants); seven wire helpers copied into `snapshot_events.gd`, identical.

### S2: position budget with priorities (#214)

- **Base:** S1, with S0's numbers and one real session of T1 data in hand. Decision gate first: if
  the host's build at 1300 entities is under 4 ms and bytes under 3 packets, S2 shrinks to the byte
  half or waits. S0 measured about 9 ms and 7 packets, so S2 is needed unless T1's real data
  disagrees.
- **Decisions made:** no new layout. An entity that is listed without a position already means
  "unchanged" (`FLAG_REST`). The host gives each moving entity a priority that grows every
  snapshot it was not sent, weighted by kind (players' shots and bosses first), distance to the
  nearest player and speed, and sends positions until a byte budget is used (default 2 packets,
  2400 B); the others go as resting. Looks, poses and animations are captured only for entities
  whose position is sent or that are within the view of a player. The client keeps, per entity,
  the time of its last position and moves it toward the newest one at the speed the last two
  positions imply, instead of freezing and jumping.
- **Acceptance:** at 1300 entities: every snapshot at most 2400 B plus events; no entity older
  than 8 snapshots; host build at most 60% of S0's number, measured as an A/B on the same machine
  and session; at 200 entities bytes and motion are unchanged (every position fits). Update
  `RECORDED_BYTES` in `late_load_tests.gd`.
- **Tests required:** starvation (every entity is sent within 8 snapshots under a full budget);
  a boss and projectiles near a player are in every snapshot; the client's motion between sparse
  updates stays within 16 px of the host's path for a walker at 300 px/s.
- **Gate review:** fairness of the accumulator; hit numbers and pickups still find their entity;
  whether the changed motion needs a protocol bump.
- **As built (#214):** engages only above 3400 B; 2400 B cannot hold with every entity listed and
  the 8-snapshot floor. First tier as decided by the maintainer: bosses and enemy shots near a
  player every snapshot, the players' own shots near a player ranked with at least 64 positions a
  snapshot. Measured (headless): 800 entities 4852 to 3388 B, 1300 entities 7979 to 4421 B; host
  build 122 to 126% while engaged, client mirror about +1 ms. The 60% host target is not reachable
  with this design. Protocol 39. The T1 decision gate is still open (#203).

### I1 (spike, report only): wave-entry stall and level-up panels (done)

- **Question:** where do the 600 ms at every wave start go on a client ("rest" in the client
  report: scene load), and what do the 16.7 ms of "level-up panels" do after the run-state work?
- **Result:** [Wave start and level-up panels](wave-start-and-panels.md). More than half of the
  wave-entry stall is the game reloading `main.tscn`'s sub-scenes every wave; the level-up panel
  cost is the gear rows built from empty in every wave's new scene, plus a fixed own-panel start.
  Recommended PRs:
  - **W1:** keep `main.tscn` loaded for the session (host and clients). Measured locally: client
    stall median from 728 / 800 ms to 356 / 339 ms, host from about 830 to about 435 ms. A
    candidate for Release B.
  - **P1 + P3:** build the level-up gear rows during the wave in chunks, with an unchanged-content
    fast path, and make the own panel start cheaper. Expected: the first level-up apply of a wave
    from 29 to 112 ms to about 10 ms (game engine local). P3 alone is a small, safe first step
    (8 to 12 ms less every wave).
  - **W3:** fill the warm pools over several frames, after one real session with W1.
  - Not now: pre-instancing the battle scene with a manual swap, freeing the shop a frame late.

## 6. Validation before each release

| Release | Repeat | Success |
|---|---|---|
| A (36: FX mirror + T1) | F1's hostile-template tests; the stub benchmarks on `BrotatoLocal.exe`; `tools\play-local.ps1 -Engine game -With mods\brotato-trade,<Kozmik>` with the weapon scenario under the `relay-typical` and `bad` link profiles; then one real two-machine session in a Kozmik zone with a boss | no freeze from any hostile template; capture and apply numbers of F3 and F4; no rejected-template warnings from Kozmik; T1's report lists what is not mirrored; a client sees the Panel telegraphs (if F2 is in); host build at the session's peak entity count is logged |
| B (run state) | the replay tool on the maintainer's late-run saves (Docker and game engine, both DLCs and the three Cosmic mods loaded, 288 of 288 items); `tools/check-pair.sh` scenarios; a real session past wave 30 | exact on every state; shop at most 25 KB per sequence (today 222.8); in the real log: bytes per shop screen at most 30 KB on average (today 180), "upgrades" bursts at most 10 KB (today 44 to 50), battle windows with a 50 ms frame at most half of today's share, run parse in the worst frame at most 3 ms (today 11.4); zero "part needed" requests in a clean session; with W1: the client's "entered main.tscn" stall about 300 ms (today about 600) |
| C (budget) | S0 at 800 and 1300 entities; a real endless session past wave 35 | snapshot at most 2 packets plus events at any entity count; host build at 1300 at most 60% of before; no visible freezing of enemies on a client |

A release is not cut on headless numbers alone: each needs its real session, because both PoCs
showed that debug and release builds fail differently and that a missing DLC or mod silently
drops items.

**Pair checks from Windows worktrees:** `tools/check-pair.sh` skipped `version_mismatch_build`
silently there (git.exe drained `last_release`'s tag list from stdin). Fixed in #205; a remaining
skip is a warning naming `PAIR_CLIENT_REF`.

## 7. Schedule

```text
Done or in review:   F0 F1 F3 F4 F5   R0-R6   S0 S1 S2   T1   I1 W1 W3 P1 P3   (stack #193)
After the FX stack and the local Kozmik check:  #189 merges (protocol 36)
After #189 merges:             T1   S1                (2 in parallel)
After F1 merged into #189:     F2 (paused)
After R1 + R2 + R3 merge:      R4
After R4:                      R5, then R6 (R6 may start on R4)
After R0 merges:               W1, P1 + P3            (W1 needs nothing, P1 + P3 before R6)
After T1:                      Release A, real session
After S1 + S0 numbers + T1 data:  S2 (decision gate)
After R5 (and R6 if ready):    Release B, real session (with W1, P1 + P3 if ready)
After a real session with W1:  W3
After S2:                      Release C
```

Each merge needs the maintainer's OK.

## 8. Evidence that would change this plan

- T1 shows the host's build time, not bytes, is the limit at 1000 entities: S2 leads with the
  capture half and moves ahead of R6.
- A real Kozmik session shows many unmirrored nodes of one kind (HUD layers, tints): that item
  moves from "waits" to the wave after F2.
- R4's replay shows the host's diff cost hurting host frames: R5 moves before the release of R4
  becomes a requirement rather than a preference (it already removes the host's parse).
- R6's fallback count is high in real sessions: the partial path covers too little; widen it
  before spending on anything else in RUN.
- W1's real session still shows more than about 300 ms per wave start: revisit pre-instancing the
  battle scene and the late free of the shop (see the I1 report).

## 9. Review notes

Notes from the gate reviews of 2026-11-30 that do not belong to one brief. Notes about a single
PR are in that PR's brief above and in the PR text.

- The tests' `mod_main.gd` is at 998 of 1000 lines once F0 and R0 are both in: every later suite
  goes through `_coop_suite` (rule 2 of the conflict map).
- #189's final rebase fixes the stale `sync/fx_mirror.gd` comment in `net/protocol.gd` (not R4).
- R0 and F0 both edit the tests' `mod_main.gd`, `shards.txt` and the README suite table; their
  runner hunks are byte-identical, so whichever merges second keeps one copy and adds its own
  `SUITES` entries.
- Branches that preload `RunParts.Store` or `RunParts.Sender`, or call `RunParts.entry` /
  `pack_all`, break once R0 merges: switch them to `run_store.gd`, `run_sender.gd` and
  `RunPipeline`.
- Dev mods must not preload `src/` files at load time (rule 7 of the conflict map); R0's replay
  mod loads its scripts with `load()` only when a replay runs.
- The two small tools items are done: #204 (`tools\check-window.ps1` on the game's engine) and
  #205 (`tools/check-pair.sh` in Windows worktrees).
