# Wave start and level-up panels on a client (spike I1)

Status: profiling report of 2026-11-30, part of the [next-wave plan](next-wave-plan.md) (spike
I1). Basis: main at c5d1e57 (protocol 35). No PR came out of the spike itself; the recommended
PRs (W1, P1 + P3, W3) are listed in [section 4](#4-recommendation-prs-that-could-follow) and in
the plan's status table. The probe code was throwaway measurement code and is not in the repo;
[section 5](#5-method) describes what it did.

Update 2026-12-05: W1, P1 + P3 and W3 shipped with the release of 2026-12-05 15:47 UTC.

Labels used for every number:

- **real session**: the host logs of two real sessions of 2026-11-29 (Steam relay, real game
  build), ClientReport lines. Clients are "client A" and "client B" per log. The logs are private.
- **game engine local**: `tools\play-local.ps1 -Engine game` (`BrotatoLocal.exe`, the installed
  game's engine, host plus one client as windows on one PC, link profile `lan`, debug short waves,
  brotato-trade loaded as by default). Four sessions: A (12 waves), B (12 waves), C (9 waves),
  D (5 waves). All numbers are the client's unless marked host.
- **Docker**: not used. The questions are about load, `_ready` and draw cost, which a headless
  stock Godot does not reproduce.

Caveat on "game engine local": the local game copy is the decompiled project (`.gd` source and
text resources as loose files); the real game loads `.gdc` bytecode and text `.tscn` from its
pck. Holding scripts made no difference to the stall (session C), so the main finding does not
depend on script compilation, but absolute load times on players' machines differ.

## 1. Short answer

1. **Wave entry (about 600 ms on clients):** more than half of it is the game reloading
   `main.tscn`'s sub-scenes every wave, because nothing keeps them loaded between waves (the
   host's vanilla flow does the same). Keeping `main.tscn` loaded for the session cut the
   client's wave-entry frame from a median of 728 / 800 ms to 356 / 339 ms (sessions A / B,
   6 waves each way), and the host's from 843 / 818 ms to 436 / 434 ms. The reload costs twice:
   the load itself (about 120 ms) and about 260 to 290 ms of deferred work that the load queues
   and the engine runs in the same frame, before the scene swap. About 175 ms of that is the
   first generation of three 512x512 seamless NoiseTextures owned by the acid, fire and petrol
   puddle scenes (57 to 59 ms each, measured on the game's engine).
   What is left (about 340 ms locally) is instancing (about 80 ms), freeing the shop (about 50 ms),
   the game's `_ready` of main's tree (about 170 ms: UI subtree 91, `main._ready` 57, enter 22)
   and the mod's own setup (about 18 ms locally, 25 to 179 ms in the real sessions as "puppet
   setup").
2. **Level-up panels (16.7 ms average, 25 to 104 ms in the windows where they are the worst
   frame):** the first level-up state of every wave builds both players' gear rows from empty,
   because each wave has a new `main.tscn` with empty panels. That part grows with the run
   (9 ms at 26 items to 84 ms at 176 items, session C), which matches the real growth from about
   25 to about 100 ms. The second fixed part is this client's own panel start,
   `_on_own_panel_changed`, at 12 to 19 ms on every first apply: about half of it is three Mod
   Loader info lines, a third a walk of the whole upgrades UI for `_input` (see 3.3).
   Upgrade options and stats add 4 to 9 ms. Later applies in the same wave cost 1.5 to 3 ms.

## 2. Wave entry: where the time goes

### 2.1 Real session

| Log | Client | main.tscn entries | stall median (min to max) | "rest" median | "puppet setup" median (max) |
|---|---|---|---|---|---|
| session 1, with Kozmik | A | 40 | 601.5 (543 to 779) ms | 569.5 ms | 25 (55) ms |
| session 2, without Kozmik | A | 184 | 615.5 (517 to 738) ms | 523 ms | 79.5 (155) ms |
| session 2 | B | 50 | 673 (546 to 789) ms | 544 ms | 134 (179) ms |

- "rest" is flat from wave 1 on (about 500 to 560 ms); "puppet setup" (the mod's warm pools)
  grows over a run, up to 179 ms. Run parse, deserialize and apply are 1 to 6 ms in these frames.
- The shop entry costs about 340 to 360 ms median (182 entries for client A), all "rest".
- Kozmik does not change the picture: its only `main.gd` extension overrides
  `_on_EndWaveTimer_timeout`, nothing in `_ready`.

### 2.2 Game engine local: the frame, step by step

Probe: a node at process priority -2000 timestamps every frame, the old scene's
`tree_exiting`, `node_added` of the new scene, the `ready` of each child of main, main's `ready`,
`frame_pre_draw` / `frame_post_draw`, a late `_process` node (priority 1000000) and deferred
markers; marks inside `BattleClient._on_battle_start` and `_on_battle_scene_ready`.

Client, shop to main, medians (sessions A and B, 12 waves each way):

| Step | not held | held | What it is |
|---|---|---|---|
| whole frame (the stall) | 728 / 800 ms | 356 / 339 ms | `_process` to `_process` |
| BATTLE_START run state (parse, apply) | 3 ms | 3 ms | `BattleRun.state` + `apply` (small at these run sizes) |
| `load("res://main.tscn")` | 118 / 129 ms | 0 ms | 209 of its 557 dependencies were not cached (below) |
| `instance()` (inside `change_scene`) | 78 / 92 ms | 83 / 77 ms | |
| rest of `_process` after `change_scene` | 4 ms | 1 ms | |
| deferred calls before the swap | 260 / 294 ms | 17 / 17 ms | see 2.3 |
| free the shop scene | 46 / 54 ms | 47 / 46 ms | `tree_exiting` 12 ms, delete the rest |
| enter tree and CanvasLayer ready | 22 ms | 22 ms | |
| UI subtree `_ready` | 91 ms (75 to 140) | same | upgrades UIs, pause menu, HUD |
| `main._ready` | 57 ms (24 to 100) | same | game |
| mod: `_freeze` + warm pools | 18 ms (9 to 25) | same | BattleClient, `WarmPools.fill` |
| after ready to draw, first draw | 14 + 3 ms | same | deferred calls after ready, one 32 ms draw seen |

Host, same transition (the game's own `change_scene` from the shop): 843 / 818 ms not held,
436 / 434 ms held. The host reloads `main.tscn` every wave as well; this is vanilla behaviour that
co-op makes visible.

Dependency scan of `main.tscn` 1 s into each shop (recursive `ResourceLoader.get_dependencies`):
557 resources, 209 not cached when not held (86 `.tscn`, 39 `.png`, 28 `.gd`, 9 `.tres`, 45 audio
files), 0 when held. On disk that is about 4.9 MB (3.0 MB wav, 1.2 MB mp3, 0.5 MB tscn,
0.2 MB textures), which is roughly what keeping them costs in memory during the shop.

### 2.3 The deferred gap

`_process` ends about 4 ms after `change_scene` returns; the old scene starts to exit 260 to
330 ms later, so the time is spent in the deferred-call flush that runs before
`SceneTree._change_scene`. It only appears when the sub-scenes were loaded fresh.

Bisect (session C, client, only one resource type held, two waves each):

| Held (dependencies of main.tscn) | stall | load | deferred gap |
|---|---|---|---|
| `.gd` only | 715, 674 ms | 107, 100 ms | 290, 260 ms |
| audio only (wav, mp3, ogg) | 709, 666 ms | 104, 96 ms | 265, 255 ms |
| `.png` + `.tres` | 579, 621 ms | 84, 87 ms | 197, 222 ms |
| `.tscn` only (keeps their inline sub-resources) | 328, 310 ms | 23, 25 ms | 15, 16 ms |

So the gap belongs to the sub-scenes and the resources they own inline, partly to external
`.tres`.

Where it is queued (session D, client, 5 waves, nothing held): a deferred marker queued right
before `load()` and one right after it run 245 to 265 ms apart in the flush; the work queued by
`instance()` (between the second marker and the swap) is 13 to 15 ms. So the load queues it.

What it is: three of the reloaded sub-scenes, `acid_puddle.tscn`, `fire_puddle.tscn` and
`petrol_puddle.tscn`, each own an inline `NoiseTexture` (512x512, seamless, OpenSimplexNoise
period 105.6). A NoiseTexture defers its first update and generates that first one
synchronously on the main thread. Measured on the game's engine (headless `BrotatoLocal.exe -s`,
game engine local): 56.5 to 59.3 ms each, so about 175 ms for the three. The 52 inline
`GradientTexture`s of the reloaded scenes cost about 0.25 ms each (about 13 ms). The remaining
50 to 60 ms of the gap are not attributed further.

### 2.4 Wave entry options

| Option | Effect | Risk / cost |
|---|---|---|
| **W1. Keep `main.tscn` loaded for the session** (hold its PackedScene, which holds every dependency) on clients and on the host while in a lobby | measured, game engine local: client stall median 728 to 356 ms (A), 800 to 339 ms (B), about -370 to -460 ms; host 843 to 436 ms, 818 to 434 ms. Real session estimate: from about 600 to 670 ms to about 300 ms, if the share holds (load plus gap was 52 to 53 % of the local stall) | Low. About 5 MB more memory during the shop. One check needed: resources of main.tscn that the game mutates at run time now survive between waves. The only ones found are reset in every `main._ready` (`_background.texture.gradient.colors[1]`, `_tile_map.tile_set` texture); styleboxes are `duplicate()`d before change. A scene another mod replaces with `take_over_path` still wins (load by path). No wire change. |
| **W1b. Narrow variant: keep only the three puddle scenes loaded** | estimated from 2.3: about -175 ms of the deferred gap; the load (about 120 ms) and the rest of the gap stay | Very low, but leaves more than half of W1's gain; only worth it if W1's memory or the shared-resource check turned out to be a problem. |
| **W2. Pre-instance the battle scene during the shop and swap it in by hand** | estimated from the measured `instance()` cost: -77 to -92 ms off the stall, moved to a shop frame (for example the frame after the own Go press) | Medium. Needs a manual swap instead of `change_scene` (current_scene bookkeeping, `node_added` order for other mods). A shallow audit found no member initializer in main's scripts reading the run state at instance time, but this needs a full audit. |
| **W3. Mod's own setup off the stall frame**: fill warm pools over the next frames with a time budget (for example 6 ms per frame), and free the shop a frame later (remove it from the tree in the swap, free it next frame) | measured parts: warm pools 18 ms local, "puppet setup" 25 to 179 ms real (grows over a run, median 134 ms for client B); shop delete about 35 of its 46 to 54 ms | Low for the warm pools (a spawn that finds the pool empty instances fresh, as today without pools; the pool's own note says each frame with a particle instance can wait for the GPU, so the budget should batch, not trickle). Medium for the late free (custom swap, as W2). |

The rest (about 170 ms: UI subtree, `main._ready`, enter tree) is the game's own `_ready` of a
9500-node tree and has no cheap lever.

## 3. Level-up panels: what they do in the worst frames

### 3.1 Real session

In the windows whose worst frame contains "level-up panels" (27 windows in the Kozmik log,
117 in the other), the panels part has median 32 / 34 ms, p90 61 / 68 ms, max 97 / 104 ms, and
grows over the run (client A: 22 to 31 ms in early waves, 55 to 104 ms late). The same frames
hold run parse about 11 to 15 ms, deserialize 16 to 19 ms, apply 2 to 3 ms and an unmeasured
rest of 15 to 17 ms. The plan's 16.7 ms is the average over all 339 windows, including those
without panels.

### 3.2 Game engine local

`UpgradesSync.apply` split per call (session C: 25 distinct items added per player per shop, so
the gear grows as in a real run):

| Wave, items per player | panels (first apply of the wave) | gear rows | own panel start | upgrade options | stats | later applies |
|---|---|---|---|---|---|---|
| 2, 26 | 28.9 ms | 9.2 | 13.7 | 3.7 | 2.0 | 1.5 to 7.6 ms |
| 4, 76 | 52.7 ms | 29.8 | 15.2 | 4.8 | 2.7 | 1.5 to 2.6 ms |
| 6, 126 | 59.4 ms | 39.6 | 13.9 | 3.5 | 2.1 | 2.2 to 2.9 ms |
| 8, 176 | 111.9 ms | 83.5 | 19.1 | 5.5 | 3.5 | 2.2 to 2.7 ms |
| 9, 201 | 86.6 ms | 66.6 | 13.9 | 3.6 | 2.2 | 4.4 ms |

`ui.show()`, the crate weapons list, the popup mirror, the cursor and `focus_sync.reapply()`
are each 0.2 ms or less. The run state of the same apply (outside the panels mark) was 5 to
47 ms depending on the session, and is the RUN stream's.

Why the gear part is there every wave: `UpgradesGear.rebuild_gear` keeps elements in place where
`sync_inventory` applies, but every wave brings a new `main.tscn` whose gear containers are empty,
so the first apply falls back to the game's `set_data` and instances every element for both
players. The host's game does the same in `UpgradesUI.show_options` (`update_inventory`), so the
host has this spike too.

### 3.3 Own panel start

`UpgradesSync._on_own_panel_changed` runs once per wave, when this client's own panel first
shows upgrades or an item (session D, 5 waves, game engine local):

| Part | Time |
|---|---|
| whole call | 11.7 to 18.6 ms |
| `Utils.set_process_input_where_defined(ui, true)`: a recursive walk of the whole UpgradesUI (both upgrade UIs, four player containers, their gear rows) calling `has_method("_input")` on every node | 4.7 to 6.7 ms |
| `input_sync.set_local_device` + `focus_sync.set_local_emulator`: cheap logic, but two `ModLoaderLog.info` lines ("Local device: ...", "Local buttons drive ...") | 4.5 to 6.4 ms |
| `LocalPanel.set_own` (player type refresh of the container) | 1.8 to 2.0 ms |
| the rest, mostly the "Own level-up panel runs here" log line | about 1 ms |

So about half of it is three log lines (on this machine a Mod Loader log line in this frame costs
2 to 3 ms) and a third is a tree walk that only needs the nodes that define `_input`.

### 3.4 Panel options

| Option | Effect | Risk / cost |
|---|---|---|
| **P1. Build the gear rows during the wave**, after the scene is ready, in chunks (for example one inventory row per frame, or N elements per frame), from the wave-start run state | measured (session B, built in one frame 2 s into the wave): 7.5 to 8.6 ms per player at that time, and the first apply's gear part fell from 14 to 27 ms to 5.0 to 5.4 ms (the `sync_inventory` path). With an unchanged-content fast path (skip when the rows already show the same list, which is the normal case: crate items are added after the first panel) the rest goes to about 0 | Low to medium. Same code path as today's later applies (`sync_inventory`); needs the cursor rules of `rebuild_gear` only when a cursor is on the gear, which it is not during a wave. The chunked builder is new code (the game's `set_data` is all at once). |
| **P2. Build the gear rows lazily**: skip the gear on the first apply, build it over the next frames or when the gear page is shown | estimated: removes 9 to 84 ms (session C) from the apply frame; the cost moves to later frames or to the page switch | Medium. `put_gear_cursor`, popups opened from the gear, `relink_gear` and focus neighbours assume built rows; each needs a "not built yet" case. |
| **P3. Cheaper own panel start**: walk only the nodes that define `_input` (collected once per scene, or only the own container's subtree plus the UI root), and move the three info lines out of this frame (one line, or `call_deferred`) | estimated from 3.3: -8 to -12 ms of the 12 to 19 ms, every wave | Low. The walk's result must stay the same set of nodes (the game's `main._on_EndWaveTimer_timeout` does the same walk on the host); the log lines keep their text. |

## 4. Recommendation: PRs that could follow

None of them changes the wire. File ownership as in the plan's conflict map. State on
2026-11-30: none of them is started.

1. **W1: keep the battle scene loaded** (first, and a candidate for Release B). New small file
   (for example `sync/scene_keep.gd`, holding `load("res://main.tscn")` while the session is in a
   lobby, on host and clients), one line in `mod_main.gd` (R0 touches it for preload names only),
   checks in `wave_start_tests.gd` (no stream owns it). Validation: the ClientReport "entered
   main.tscn" lines of one real session should drop from about 600 to about 300 ms; also watch
   the host's own wave start. Owned files of F, R, S and T streams are untouched.
2. **P1 + P3: level-up panels without the per-wave rebuild.** `sync/upgrades_gear.gd` (chunked
   prebuild, fast path) and a few lines in `sync/upgrades_sync.gd` (`_on_battle_entered`,
   `_on_own_panel_changed`). Both files are touched by R0 (preload names) and R6
   (`upgrades_gear.gd`, `upgrades_sync.gd` lightly), and `upgrades_sync.gd` is at 976 of 1000
   lines, so: branch after R0 merges, land before R6 or rebase R6 onto it, keep
   `upgrades_sync.gd` net zero lines. Tests in `gear_rebuild_tests.gd`. Expected (game engine
   local): the first level-up apply of a wave from 29 to 112 ms to about 10 ms (options, stats,
   a cheaper own panel start). P3 alone is a small, safe first step (-8 to -12 ms every wave).
3. **W3 (warm pools over frames)**, after one real session with W1: `sync/warm_pools.gd` (no
   stream owns it) and the one `_warm.fill` call in `battle_client.gd` (997 lines, S1 moves code
   after #189, so net zero lines and before S1, or after S1 in its new file). Worth it because the
   real "puppet setup" reaches 134 to 179 ms late in a run.
4. Not now: W2 (pre-instance, manual swap) and the late free of the shop. Revisit if W1's real
   session still shows more than about 300 ms.

## 5. Method

- **Probe** (throwaway, not in the repo): a dev mod next to the local-play dev mod with a
  timestamping node at process priority -2000 and a late node at priority 1000000, deferred
  markers around `load()` and `instance()`, a director command to hold `main.tscn` (whole, or
  only the dependencies of one resource type), to add items, to prebuild the gear rows and to
  press Go for all players, and two scenarios (waves in a row, and the hold bisect). Marks inside
  `battle_client.gd` and `upgrades_sync.gd` timed the mod's own steps. Each session wrote one
  JSON line per mark to the local-play instance's folder.
- **NoiseTexture cost:** headless `BrotatoLocal.exe -s` with a script that loads each puddle
  scene and times the first texture update.
- **Real-log analysis:** small scripts over the two host logs' ClientReport lines. No player
  names or Steam ids were copied out of the logs, and the logs themselves stay private.
- **To repeat:** `tools\play-local.ps1 -Engine game` with any scenario that plays several short
  waves, plus timing marks in the places named in 2.2 and 3.3. The ClientReport lines of a real
  session ("entered main.tscn", "level-up panels") give the before and after for W1 and P1 + P3
  without any probe.
