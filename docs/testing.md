# Testing

How the mods' tests run: headless in the toolchain container (`tools/check.sh`), and in a real game
window on Windows (`tools\check-window.ps1`). Both need the decompiled game in `reference/`
([Game code](game-code.md)). [Play locally](#play-locally) starts brotato:together as host and clients in
several game windows on one PC, without Steam, and [Pair tests](#pair-tests) run its scenarios
with a host and a client as two headless games (`tools/check-pair.sh`).

## Headless

`tools/check.sh [mods/<folder> ...]` boots the game headless with each mod and its test mod. It
fails when the test mod does not print `MOD-TESTS: PASS`, on any script error in mod code, on a
game-script error or a `get_meta` / `get_child` / `get_node` engine error while the tests run, and
when a mod of the repo did not load its translations (its `mod_main.gd` must log
`Init (<n> translated texts)` with n > 0, and the loader must not warn about the mod's own file).

- A test mod is split into named suites. `tools/check.sh -s <suite>[,<suite>]` runs only those, in
  one game process. `-q` prints failures, info lines and the summary only.
- `-p` runs every mod from a zip, as players get it: see [Mods from zips](#mods-from-zips).
- `tests/<test_mod_id>/shards.txt` lists one group of suites per line. A full check starts one game
  process per line, all at the same time.
- A line that ends in `+<mod folder>` also loads that mod's `src/` in its process. brotato:trade
  uses this for its tests next to brotato:together. A process sees only the mods mounted for it.
- On a slow mount (a Windows drive under WSL) the game runs from a copy of `reference/` in
  `~/.cache/brotato-modtools`, because the game reads about 17000 files while booting and such a
  mount makes that slow. The copy is refreshed when `reference/project.godot` changes.
  `MOD_CHECK_CACHE=1` or `0` forces the copy on or off, and `MOD_CHECK_RESYNC=1` refreshes it.
- Headless frames are uncapped, and a loaded machine (all shards at once, a second check, `-p`)
  stalls some of them. A test that waits for something the mod or the game times with the wall
  clock waits for that condition, with a generous limit, rather than for a fixed time of about the
  same length: the pause menu's back guard (`_past_back_guard` in the together tests), a client's
  render delay, which a stall makes longer (`own_pickups`' `_feed_until`). A SceneTreeTimer is no
  exact wall-clock wait either: its first step is the whole frame it was made in.
- Each game process may run `GAME_TIMEOUT` seconds (480, in `tools/check.sh`).
- A `shards.txt` line that ends in `!plain` runs without `PACKAGED_ENV` in a packaged check (see
  [Mods from zips](#mods-from-zips)). Filling every allocation made the run state suites
  (`run_apply`, `run_delta` and their lines) about six times slower: over 8 minutes for
  `run_apply`, which takes about 80 s with folders or from zips without it. It also skews
  `shop_gear_change`'s comparison of two timings. These suites read no files from the zips,
  which is what `PACKAGED_ENV` is there to catch.
- The scripts use podman, or docker when podman is missing (`CONTAINER=...` picks one).
- Besides `src/` and `tests/`, a mod folder can have `dev/<dev_mod_id>/`: dev-only mods that
  `tools/check.sh` and `tools\check-window.ps1` mount for the tests too, and that are never
  packaged. Every process loads them, so they must stay inert in a test run. See below.

### Mods from zips

Players get each mod as the zip `tools/package.sh` builds (the Workshop item), and the Mod Loader
mounts it into `res://` with `ProjectSettings.load_resource_pack`. The engine then reads the mod's
files through another `FileAccess` than for a folder in `mods-unpacked/`, and the two do not
behave the same: Godot 3.6's zip reader leaves its end-of-file flag uninitialized until the first
read, so `File.get_csv_line` (and any loop on `eof_reached()` before a read) can return nothing or
never end. The 2026-11-25 releases read no translations that way and showed every text as its key
(`BT_INVITE_FRIENDS`), although every test with folders passed. Whether a given game hits it
depends on memory contents: the Windows game did every time, the Linux container in some runs
only. So the mods read their files in one piece (`get_buffer`, `get_as_text`), and the tests also
run on zips, with glibc filling every new allocation with a nonzero byte (`MALLOC_PERTURB_=1`,
its per-thread cache off: `PACKAGED_ENV` in `tools/game-env.sh`), so that such a read fails in
every packaged run, as in the Windows game:

- `tools/check.sh -p` (packaged): `src/` as package.sh's zips (built into a temporary folder;
  `dist/` is not touched), `tests/` and `dev/` zipped the same way by the script (never by
  package.sh: its zip guard keeps them out of a release), all of a process's mods in one folder of
  zips, mounted as `/mods` and passed as `--mods-path=/mods`. A game that has loaded a zip no
  longer lists `res://mods-unpacked/`, so zips and folders cannot be mixed in one game: in this
  mode every mod of a process is a zip. The Steam build (feature `steam`) has the Mod Loader take
  zips from the Workshop's subscriptions, which need Steam; the run mounts a copy of the Mod
  Loader's `steam` options profile with `steam_workshop_enabled = false` over it, in the container
  only, so the Mod Loader takes `--mods-path` instead.
- `tools/check-pair.sh` runs packaged by default (`-u`: folders), see [Pair tests](#pair-tests).
- `tools/local-check.sh` runs `tools/check.sh` and then `tools/check.sh -p` for the release check.
  The memory fill makes allocations slower; `upgrades_change`'s check that compares timings of
  two code paths (a crate item's state against before issue #110) is an info line under it, and
  `shop_gear_change`, which compares two timings as well, runs without it (`!plain`, above).
  Checks of a cost (that one without the fill, the damage meter's measurement in a late run) take
  the main thread's CPU time (`/proc/thread-self/schedstat`, `_cpu_usec` in the together tests;
  the wall clock where that is missing), the fastest of several samples: other work on the
  machine (the other shards, a second check) then neither counts nor makes a sample faster.

## Local play (emulator)

brotato:together's `dev/einfluffles-TogetherLocal` is the local-play dev mod: a Steam stand-in
(`steam_emulator.gd`) the real transport binds instead of GodotSteam, so host and clients can run
without Steam's networking. In a test run it refuses to start (no `BT_LOCAL_ROLE`, the Steam
build's feature `steam`, no `BT_LOCAL_DIR` holding the user folder) and logs one line; the suites
check that.

- `wire_memory.gd` puts two or more emulators in one process with one clock that moves only when a
  test steps it. Pacing, latency, loss, reordering, stalls and failures are therefore exact, and a
  suite on it runs the same every time without waiting in real time.
- `emulator` tests the stand-in itself, `emulator_transport` a real `Transport` and `Session` per
  player on it (handshake, messages, send results and the full resync, leave, kick, failures),
  `emulator_wire` the wire between game processes (`wire_tcp.gd`) with real sockets on 127.0.0.1,
  all ends in one process, `emulator_profiles` the link profiles and, with a real `Transport` and
  `Session` per player, that `bad` brings out the host's path, Slow answer, traffic and gap lines
  and `lan` none of them (that part waits in real time, about 9 s).
- The dev mod's design, activation rules and coverage of GodotSteam:
  [Local play](../mods/brotato-together/docs/implementation.md#local-play-dev-mod).

## Pair tests

`tools/check-pair.sh [-q] [scenario ...]` runs brotato:together's local-play scenarios with a host
and one or more clients as headless game processes, each scenario in its own container (four at
once, `PAIR_JOBS`). Without names it runs every scenario in `HEADLESS` of the dev mod's
`scenarios.gd` (all but `language`, `damage_tiers` and `jungle_decor`, which only take
screenshots, and the `endless_` ones, which load brotato:endless++ and run when named). The whole
set takes about two minutes.

```
CONTAINER=docker tools/check-pair.sh                  # all of them
CONTAINER=docker tools/check-pair.sh kick bad_resync  # some
tools/check-pair.sh endless_rules endless_shop_change endless_resume  # with brotato:endless++
```

- The game is the one `tools/check.sh` boots (`reference/` or its copy), with its `project.godot`
  replaced, in the container only, by one without the feature `steam`: the game's local build, as
  in [Play locally](#play-locally). The mods are brotato:together's `src/` and the dev mod, not
  the test mod: by default as zips ([Mods from zips](#mods-from-zips): package.sh's zip of
  brotato:together, the dev mod zipped by the script, both in the run's folder under `zips/`,
  loaded through `--mods-path`; the local build's Mod Loader takes no Workshop items), with `-u`
  as folders in `mods-unpacked/`.
- Every game of this worktree's build must log `Init (<n> translated texts)` with n > 0, and the
  shared lobby step (`scenario_steps.gd`'s `texts_check`) checks that each game's lobby frame on
  the title screen shows the mod's texts, not their keys (`BT_...`; the director's `query` has
  them as `frame_texts`). A game that runs a ref's build is left out of both.
- Each process has its own `HOME` and `XDG_DATA_HOME` (user folder `/pair/<name>/data/Brotato`),
  the dev mod's `BT_LOCAL_*` variables as `tools\play-local.ps1` sets them (role, id, name, a port
  and a random token for the wire on 127.0.0.1 inside the container, its folder, the link profile
  `lan`), the host `BT_LOCAL_AUTOHOST=1` and the clients `+connect_lobby <the host's first lobby>`.
  The dev mod's refusal rules hold there as in a window: stock Godot has no Steam singleton, the
  copy has no feature `steam`, and the user folder lies under the process's `BT_LOCAL_DIR`.
- A scenario's launch settings (`LAUNCH` in `scenarios.gd`, the same ones `-Scenario` uses in
  windows) decide the rest: `clients` (games `client1` to `clientN`), `host_dlcs` and `client_dlcs`
  (`BT_LOCAL_DLCS`), `no_join` (no autohost, no `+connect_lobby`), and `client_ref` or `host_ref`:
  that side runs brotato:together of a git ref (`last_release`: the newest tag
  `brotato-together/*` whose protocol, `net/protocol.gd`'s `VERSION`, is not this worktree's;
  only such a build is turned away, and right after a release the newest tag has this worktree's
  protocol). Without such a tag the scenario is skipped, not failed, with a warning that names
  the variable to set (`PAIR_CLIENT_REF`, below), repeated on stderr after the last line;
  `tools/check-pair.sh --last-release` prints the tag. Its `src/` comes from `git archive` into
  the run's folder (`refs/`; Git for Windows through WSL's interop when the checkout is a Windows
  worktree: the interop drains a Windows process's stdin, so `git.exe` gets `/dev/null`) and is
  mounted with this worktree's dev mod over a second mount of the same game, `/proj-ref`: nothing
  is copied.
  `PAIR_CLIENT_REF=<ref>` or `PAIR_HOST_REF=<ref>` replace the ref of such a scenario (the other
  direction: `PAIR_HOST_REF=brotato-together/2026-11-23-1930`).
  `with=mods/<folder>[,...]` loads more mods of this worktree in every game (as brotato:together:
  package.sh's zips, with `-u` folders; `-With` in windows), whose translations must load too. Not
  together with a ref. The scenario reaches such a mod through the director's `call` (a static
  function of its script, by path) instead of a preload, which would break every other scenario.
- A client's `RunStore.fallbacks` is not 0 in a normal pair run: a gear part that came whole
  (`part gN came whole`, RunStore's expected reason) falls back one to three times in a short one,
  with or without other mods. Check the reason (`store.last_fallback`), not the count.
- `BT_LOCAL_SCENARIO`, `BT_LOCAL_RUN` and `BT_LOCAL_PEERS` make each game run its part of the
  scenario from the start (see below), print `PAIR-TESTS: PASS` or `PAIR-TESTS: FAIL <why>` and
  close. A scenario passes when every game prints PASS within `PAIR_TIMEOUT` (420 s), with no
  script error in mod code and none of the engine errors `tools/check.sh` fails on.
- On a failure it prints every game's steps, checks and verdicts, their script errors and the
  mods' warnings, and keeps the scenario's folder (`host/`, `client1/`, ...: `stdout.log`, the user
  folder, `out/` with every answer). `PAIR_KEEP=1` keeps passed ones too, `PAIR_DIR` picks the
  folder, `-q` prints the summary lines only.
- A game that crashes while closing, after its verdict (signal 11 or any other crash handler
  output), fails the scenario too. Such a crash was once blamed on Godot's headless build; it was
  the mod's: Engine metas held script objects (the client's menu grids, the borrowed DLC's
  caches) that Godot frees only after GDScript is gone. `mod_main.gd` removes the mod's Engine
  metas when its node is freed, so a new crash at close means a new holder of that kind.
- `PAIR_BREAK=token` gives the clients another wire token than the host: the host's game refuses
  them, the lobby never fills, and every scenario that joins must fail (about three minutes, the
  first wait's timeout). A check of the layer itself.
- `tools/local-check.sh` runs the pair tests after `tools/check.sh` when brotato:together is among
  its mods. For now they are informative: a failure is printed and named in the commit status's
  description, but the status is still posted. `PAIR_BLOCKING=1` at the top of the script makes a
  failure stop the check, once they have run stable for a few releases. Not in GitHub's CI:
  `reference/` never goes there.

**One scenario, every game.** The scenarios are GDScript, `scenarios.gd` in the dev mod (its
shared steps in `scenario_steps.gd`), and `scenario_runner.gd` runs one in every game of a session
at once: each game runs the same scenario code. A step names the games that act
(`r.on("host", {...})`, `r.on("all", {...})`, `r.on(clients(r), {...})`, or a command per game);
each of them carries out its director command and writes the answer to its `out/` folder, and
every game reads the others' answers from their folders (the instance folders are siblings). So
each step is a meeting point, every game sees the same answers, takes the same branches and comes
to the same checks. The same code runs in game windows through `tools\play-local.ps1 -Scenario
<name>` (the director's `scenario` command, with screenshots). There is no other scenario
mechanism: `tools\play-scenarios.ps1` only starts them and collects what they say.

| Scenario | Games | What it checks |
|---|---|---|
| `join` | host, client | The client joins through `+connect_lobby`: both in one lobby, the host's session has the client ready and the client has the host's `WELCOME`, no lobby error. |
| `join_wave_shop` | host, client | Lobby, Start, both join character selection, character, weapon and difficulty by accept, wave 1 with XP and gold, the level-up panels, the shop; the client buys the item under its cursor (checked on the host: gold down, one more item or weapon). |
| `resume_leave_rejoin` | host, client | Wave 1 into the shop; the host quits to the title screen and continues the saved run. On the co-op resume screen the client takes saved player 1, leaves (the host gets saved player 1 back and stays on the screen), joins again, takes saved player 1 again; the host takes saved player 2 and the shop loads with both. |
| `host_quits` | host, client | The host's game closes mid-wave: the client drops back to its title screen with "The host left the lobby", out of client mode. |
| `client_quits` | host, client | The client's game closes mid-wave: the host plays on in its lobby with the client's slot kept, and the closing game logs no script error. |
| `kick` | host, client | The host kicks the client: it leaves with "The host removed you from the lobby"; it can join again. |
| `version_mismatch` | host, client | One build, in memory: the client leaves, takes another brotato:together version (the director's `mod_version`) and joins again: the host rejects its `HELLO` with the code `mod` and both versions, shown in its language; with its own version it joins. |
| `mod_mismatch` | host, client | The client leaves, switches to German, reports a mod the host lacks (the director's `mods`) and joins again: the host rejects its `HELLO` with the code `mods`, and the client's error is its German text (the director's `text`) naming that mod; with its real mods it joins. |
| `version_mismatch_build` | host, client on the last release (`no_join=1 client_ref=last_release`) | A real older build: nobody joins by itself; the host opens its lobby, the clients switch to German and accept an invite. The lobby's mod tag (mod id and protocol) turns each client away before `HELLO`: it is not in the lobby and its error line names both tags; a client of this worktree (`-HostRef`, `PAIR_HOST_REF`) shows the German `BT_ERR_LOBBY_VERSION` word for word (the director's `text`). The host keeps its lobby, alone, with no error. |
| `bad_resync` | host, client | Both games on the `bad` profile, the host's next reliable send fails (`fail_send`): the host runs a full resync for the client, and both still get through character selection into a wave with the session up. |
| `three_players` | host, two clients (`clients=2`; in windows `-Clients 3`: three) | All in the lobby, each joins character selection in turn (player index = join order), character, weapon and difficulty, wave 1 with its level-up panels, the shop; every client buys the item under its cursor (checked on the host per player). |
| `clients_hold_first` | host, two clients (`clients=2`) | In character selection the clients hold accept for 3 s before the host's player has joined: nobody joins, no hold progress shows on the host or on the clients (the director's `press` with `probe_ms`), the clients' free slots say "Waiting for the host to join first" instead of the hold hint, and the host's screen says "Join first so your friends can join". The host joins: the hint is back everywhere, each client's hold shows its progress on the host and on its own screen, and all three are in. |
| `dlc_borrow` | host with every DLC, client with none (`host_dlcs=all client_dlcs=none`) | At the title screen in the lobby the client's game is its own (the borrowed DLC is parked); from character selection on it uses the host's DLC it lacks and its lobby details say "Using the host's DLC for this session: ..." (also on the lobby page, opened from the pause menu in the shop); back at the title screen it is parked again, and after leaving the lobby the client has only its own. |
| `language` | host, client | Windows only (screenshots): both games switch to German and Russian at the title screen, in character selection, in the wave and in the shop. |
| `damage_tiers` | host, client | Windows only (screenshots): in wave 1 every player gets a weapon of tier II, III and IV (the director's `debug` with `weapons`); the damage meter at each life bar outlines its sources in their tier's color. |
| `jungle_decor` | host, client | Windows only (screenshots): wave 2 on the jungle's background (the director's `debug` with `background`): the client shows the ferns, trees and rocks where the host has them, and the ferns the enemies walked through lie flat as on the host, not over the dropped fruit. The host's and the client's logs show the same "Zone decor from seed" line. |
| `dig_sites` | host, client | The host gets the Archaeologist's dig sites (two a wave from wave 2 on, the director's `debug` with `dig_sites`) and the Poacher's hunting area (one a wave, `poacher_zones`), digs one site up each wave (`dig`) and moves the area as a bonus kill in it does (`poach`); in waves 2 to 4, before and after, the client shows as many sites and areas as the host, each at one of the host's positions (within 4 px) and alike in the rest (dug up or owner, container), so none it rolled itself; after each `poach` the client has shown the same poacher marks as the host (place, the area flashing, container), the wave's own kills in the area included. The shop's Go goes through `debug` with `go`. |
| `fx_panels` | host, client | In wave 1 the host draws three area telegraphs in code as Kozmik does (a `Panel` with an inline `StyleBoxFlat` in a `Node2D` in the fire puddles container, the director's `debug` with `panels`): the client shows the same Panels (place, size, background and border colour, container) through the FX mirror, and they take no mouse there. |
| `endless_rules` | host, two clients, all with brotato:endless++ (`clients=2 with=mods/brotato-endless`) | The host's player 1 picks rules (remembered on its machine); client1 remembers other ones, client2 has them as its Mod Loader config (the director's `mod_config`). In wave 1 and the shop after it every game's run has the host's rules (the director's `call` of the mod's `rules/settings.gd`), nobody can change them and a client's `set_rules` is refused and changes nothing; each client built its run states on RunApply's fast path (the `store` in the state: partial ones, no mismatch, a fallback only for a gear part that came whole, as without the mod). |
| `endless_shop_change` | host, two clients, with brotato:endless++ | Wave 1 ends as wave 19 (the director's `debug` with `wave`): in the wave-20 shop only the host's player 1 can change the rules, a client's `set_rules` is refused; the host's change reaches every client's run (its fingerprint does not see it: brotato:endless++ forces a refresh) and its machine remembers it. In wave 20 the rules are fixed and still the changed ones everywhere; the fast path as in `endless_rules`. |
| `endless_resume` | host, client, with brotato:endless++ | Wave 1 into the shop with the host's rules; the host quits to the title screen, its machine now remembers other rules, and it continues the saved run with the client (as `resume_leave_rejoin`): every game's run has the saved rules, nobody can change them; the fast path as in `endless_rules`. |

Every scenario but `language`, `damage_tiers` and `jungle_decor` runs in both places, headless here and in windows; the windows add
a screenshot of every game after every step.

To add a scenario: a function `scenario_<name>(r)` in `scenarios.gd` (the shared steps are in
`scenario_steps.gd`: `lobby_step` (with `texts_check`), `character_join_step`, `select_until`, `wave_to_shop`,
`clients_buy`, `host_quits_run`, `join_hold`, `state_when_size`, `clients(r)`; they work for any
number of clients), its name in `NAMES` and, when it has checks, in `HEADLESS`, its launch
settings in `LAUNCH` when it needs any, and its row here. Every step begins with
`yield(r.step("<label>"), "completed")`. Rules: branch and loop only on answers (`r.state(name)`,
the answers of `r.on`) and on counts, never on a game's own clock or state, since each game
decides for itself; a text that depends on a game's language comes from that game (the director's
`text`), not from the game that checks; wait for states (`wait_for`) rather than fixed times; give
a check a text with the values it saw (`r.check(condition, text)`). A command the director lacks
goes into `director.gd` (its table in the implementation notes). Run it here
(`tools/check-pair.sh <name>`) and once in windows (`tools\play-local.ps1 -Scenario <name>`).

## Play locally

On Windows, one command starts a host and a client of brotato:together as two game windows side by
side, connected without Steam:

```
tools\play-local.ps1
```

(`powershell -ExecutionPolicy Bypass -File tools\play-local.ps1` if scripts are blocked.) It needs
`reference/` and the installed game. What you get, after about a minute on the first start (it
copies the game) and 10 to 45 s after that:

- Two windows, the host on the left. The host opens a lobby at the title screen by itself, the
  client joins it through the real launch option `+connect_lobby <lobby id>`, as Steam starts a
  game for an invite. Both show the lobby with both players. From there it is the real game: Start
  on the host, then each player holds Enter (or Space) in its own window to join a slot.
- Keyboard and mouse act in the focused window. Gamepads drive the host's game only (`-Joypad`
  moves them, below): Windows gives every game process the pads' input, whatever window has the
  focus, so each game drops the pads that are not its own. Neither window pauses or mutes when it
  loses focus; the clients are silent.
- The mods come from this worktree: brotato:together's `src/`, the dev mod, and brotato:trade
  (`-With none` leaves it out). The game is the installed game's engine (`BrotatoLocal.exe`, copied)
  on a copy of `reference/` without the feature `steam`, so it runs as the game's local build:
  Steam is never started or initialised, there are no achievements or Steam saves, and both DLCs
  count as owned.
- Each game has its own user folder (saves, settings, logs). The real saves in `%APPDATA%\Brotato`
  are never read or written.

Options:

| Option | What |
|---|---|
| `-Clients 1..3` | More clients (two or more: a 2x2 grid of smaller windows). |
| `-HostDlcs`, `-ClientDlcs` | The DLCs the host's or the clients' games own: `all` (default), `none`, or ids (`abyssal_terrors`, `primal_dread`, comma-separated). The local build asks the game's `DebugService.owned_dlc_ids`, which the dev mod sets before the game reads its DLCs. A client without the host's DLC borrows it for the session, as with Steam. |
| `-ClientRef <git ref>`, `-HostRef <git ref>` | The clients (or the host) run brotato:together and the `-With` mods of another commit, for example the last release tag. Its `mods\` come from `git archive` into `play\refs\<commit>` (the checkout is not touched) and run from a second game copy, `play\game-ref` (made once, about 560 MB). The dev mod stays this worktree's; a build from before the local-play seam (`Transport.bind_steam`) is bound the way its own setup bound Steam. Not both at once. |
| `-Joypad <who>` | Which game the gamepads drive: `host` (default), `client1`..`client3`, `none`, `all`, or pads by device number per game: `"host=0,client1=1"` (two pads, two players). The others drop them (below). |
| `-Engine godot` | Stock Godot 3.6.2 (downloaded once, as for `check-window.ps1`) instead of the game's engine: a debug build, so the version shows `-debug` and the game's debug keys work. |
| `-NoJoin` | Nobody hosts or joins by itself. Host in the host window; Invite (title screen or lobby page) sends every client an accepted invite. |
| `-Mute client\|all\|none` | Who is silent (default `client`). |
| `-With mods\<folder>[,...]`, `-With none` | Other mods to load (default `mods\brotato-trade`). |
| `-Run <name>`, `-Fresh` | Instance folders under `play\<name>` (default `default`, kept between starts, so unlocks and saved runs stay); `-Fresh` starts from empty ones. |
| `-GameDir <folder>` | The installed game, when it is not found in Steam's libraries. |
| `-Stop` | Closes the windows of the running session (the games leave as a closed window does), then ends what is left. Closing the windows by hand does the same; a new start closes the previous session first. |
| `-Screenshot <name> [-On <instance>]` | Every running game (or one) saves its window to `<instance>\shots\<name>.png`. |
| `-Key <name> [-HoldMs <msec>] [-On <instance>]` | A key press in a game, by Godot key name (`Enter`, `Escape`, `Right`, `D`, ...). Joining a co-op slot needs a hold: `-Key Enter -HoldMs 1500 -On client1`. |
| `-Profile <name>` | The link profile every game starts with: `lan` (default), `relay-good`, `relay-typical`, `bad`, `stall`, or `none` (no latency at all). See below. |
| `-Profile <name> -On <instance>\|all` | Switches a running game's profile (`-On all`: every game) through the director's `set_profile` and prints the profile each game answers with. A game's profile is the line for what it sends, so `-Profile bad -On client1` makes only the client's way to the host bad. |
| `-FailSession [-Reason <n>] [-On <instance>]` | That game's sessions fail at both ends with Steam's end reason (default 5003, timed out); the next message opens new ones (`fail_session`). |
| `-FailSend [-Count <n>] [-On <instance>]` | The game's next reliable send(s) fail with LimitExceeded; on the host the mod then runs a full resync for that client (`fail_send`). |
| `-Stall <msec> [-On <instance>]` | Nothing the game sends moves for that long (`stall`). |
| `-Do <command> [-On <instance>]` | Any director command (below), as `key=value` pairs (`-Do "cmd=button name=StartButton" -On host`, `-Do "cmd=wait_for scene=coop_resume timeout_sec=20"`) or a JSON object; prints the answer with the screen's state. Windows PowerShell drops the double quotes of an argument to another `powershell.exe`, so JSON only works from cmd or with `& tools\play-local.ps1` in the same session. |
| `-Scenario <name>` | A scripted scenario in fresh games (below); exits with `PASS` (0) or `FAIL` (1). |

Everything is in `%LOCALAPPDATA%\brotato-modtools\play`: `game\` (the game copy, refreshed when
`reference/project.godot` changes, mods replaced on every start), `engine\` (refreshed when the
installed `Brotato.exe` changes), with `-ClientRef` / `-HostRef` also `game-ref\` and `refs\`, and
per instance `<run>\host`, `<run>\client1`, ...: `appdata\`
(the instance's `APPDATA`; Mod Loader log in `appdata\Brotato\logs\modloader.log`),
`stdout.log`, `stderr.log`, `instance.json` (what was started: pid, arguments, paths),
`status.json` (written by the dev mod every second: role, wire, link, lobby, members, scene, the
lobby's last error, the build's lobby tag, DLCs, gamepads),
`control\`, `out\` and `shots\` (the director's commands, answers and screenshots). A scenario's
run is `play\scenario-<name>\` with `scenario.log` (every command, answer and check).

### Director and scenarios

Every game of a local session has a director (the dev mod's `director.gd`): it takes JSON commands
from the instance's `control\` folder, one at a time, and answers each in `out\<id>.json` with
`ok`, `error`, a `result` and the screen's `state` (scene, players, run, lobby, the co-op resume
screen's saved player, ...). It drives the menus as a player does: keys through the game's input,
buttons by focus and accept. Commands: `press`, `button`, `wait_for`, `query`, `screenshot`,
`host_lobby`, `join`, `invite`, `leave`, `kick`, `debug`, `language`, `mod_version`, `mods`,
`text`, `joypad`, `scenario`, `quit`, and on the link of what the game sends `set_profile`,
`fail_session`, `fail_send` and `stall`; fields and state:
[the director](../mods/brotato-together/docs/implementation.md#local-play-dev-mod).
`-Key`, `-Screenshot`, `-Do` and the link switches (`-Profile` with `-On`, `-FailSession`,
`-FailSend`, `-Stall`) send them to a running session: the director is the one way to control a
running game.

Screenshots come from the game's own viewport, so windows on top of it do not matter; a
minimised window is drawn once for its screenshot.

`tools\play-local.ps1 -Scenario <name>` starts fresh games (run `scenario-<name>`, empty user
folders), plays the scenario through the directors, takes a screenshot of every game after every
step (`<instance>\shots\<NN>-<step>.png`, `<NN>-failed.png` when a step fails), closes the games
and prints `PASS <name>` (exit 0) or `FAIL <name>` (exit 1). The steps live in the dev mod's
`scenarios.gd`, the same ones [Pair tests](#pair-tests) run headless (the table of scenarios is
there): the launcher sends every game the director's `scenario` command at once, each runs its
part in step with the others and takes its screenshots, and the launcher shows the host's steps
as they come. The host's runs use the game's own test settings (`debug`: invulnerable, short
waves), so nobody dies and a wave takes 10 to 30 s.

In `resume_leave_rejoin` the client joins first on the resume screen: had the host taken one of
the two saved players first, the client's join would take the last one and load the shop at once.

A scenario's launch settings (`LAUNCH` in `scenarios.gd`: the clients of `three_players`, the
other build of `version_mismatch_build`, the DLCs of `dlc_borrow`) apply unless the same option
is given; `-Run` and the others work as for any start.

Which build refuses whom: the lobby carries brotato:together's tag (mod id and protocol, for
example `einfluffles-BrotatoTogether/p41`), and a client that finds another tag than its own leaves
the lobby at once (`BT_ERR_LOBBY_VERSION`). So two builds with different protocols never get as
far as `HELLO`: the codes of `WELCOME` (protocol, game, mod version, other mods; Join
compatibility in the implementation notes) are reached only by builds that share the tag, for
example two builds of one protocol with different mod versions. The last release before the translations shows its
refusal in English, whatever the language.

Gamepads (`-Joypad`): the game's engine polls XInput and DirectInput itself, so every game process
gets every pad's input whether or not its window has the focus. Each game blocks the pads that
are not its own (the dev mod's `joypad_filter.gd`, `BT_LOCAL_JOYPAD`): the engine reads a pad
through the mapping of its GUID and drops what the mapping does not name, so a blocked pad gets a
GUID and a mapping of its own that name nothing. It stays connected for the game (its name, the
"Hold to join" hint) but sends nothing. A pad that connects later is blocked when the engine
reports it. `status.json` lists every pad with `blocked` and `mapped_guid` (the blocked GUID,
`btlocalblockedNN`, on Windows). Keys and buttons the director sends come in after the mapping and
are never filtered. Checked on 2026-11-25 with pads reported to the engine as its driver reports
them (the director's `joypad` command), not yet with a real pad's input: with a pad switched on,
`tools\play-local.ps1 -Clients 2 -Joypad client1` should move a player in the client1 window only.

For an agent: run a scenario, read its `scenario.log`, then look at the screenshots of the steps
the change is about. To try something else, start a session (`tools\play-local.ps1`) and drive it
step by step with `-Do`, reading each answer's `state`. Only one local session runs at a time on a
PC: a start closes the previous one, and every start fills `play\game\mods-unpacked` from its own
worktree.

The launcher deletes each instance's logs before a start: the game reads the last log at boot
and turns all mods off after an error in it that names a mod. Expected in `stderr.log`: none with
`-Engine godot`; with the game's engine one line "User class not found, Steam may not be
initialized: getSteamID" (the dev mod asking whether Steam is logged on) and "CrashReporter:
Failed to find engine logs" (the deleted logs).

Link profiles, from the measured sessions
([Link profiles](../mods/brotato-together/docs/implementation.md#link-profiles) has the numbers
and their sources):

| Profile | Steam ping | What the host's log shows |
|---|---|---|
| `lan` | 2 ms | the first path line per client, nothing else from the network |
| `relay-good` | 26 ms | as `lan`, a POP change line after 10 minutes |
| `relay-typical` | 40 ms, 0.5 % loss | a short stall every minute or two: now and then a gap line or a Slow answer |
| `bad` | 200 ms, 3 % loss, 64 KB/s | path changes, Slow answers with the traffic summary, "Reliable burst" in the shop, input gaps after its stalls (every 4 to 10 s) |
| `stall` | 16 ms | the direct route of 2026-11-16: gaps of 300 ms to 3.3 s, the long ones about every half minute |

The log is each game's `appdata\Brotato\logs\modloader.log`; `status.json` has the profile and
per client Steam's numbers (ping, queue, pending bytes, quality, bytes per second).

What it shows and what it cannot: the mod's transport runs unchanged on the stand-in, so lobby,
handshake, sessions, sends, leaves and kicks take the same code paths as with Steam, and the
profiles put measured latency, jitter, loss, slow lines and stalls under them. The line itself is
still loopback in the end: no real Steam relay, NAT or route choice, no real Steam overlay,
invites, friends-only lobbies, DLC ownership, achievements or Workshop. Both games share one PC's
CPU and GPU, and the game copy is decompiled code, not the shipped `.pck`. Real sessions between
two Steam accounts stay the check before a release.

Where the emulator is kinder than Steam, on purpose for now: a profile's loss drops or delays a
whole message whatever its size, while Steam splits a message into packets of about 1200 B and a
large one loses more often. A host whose game is killed is noticed at once (its wire closes),
while with Steam the client hears nothing for much longer, so `session.gd`'s host timeout
(`HOST_TIMEOUT_MSEC`) is only reached with the `stall` profile or `-Stall`. And the emulator
emits its callbacks in the dev mod's `_process`, after the transport has polled its messages in
the same frame; GodotSteam runs Steam's at its own point of the frame (embedded callbacks, the
game's `steam.gd`), so a callback and the messages around it can come in another order.

Limits of the options: at most three clients (the wire takes three, the game four players).
`-ClientRef` / `-HostRef` need a build the dev mod can bind: one with `Transport.bind_steam`, or one
whose transport's setup is the one the dev mod repeats for older builds (checked with
`brotato-together/2026-11-23-1930`). `-HostDlcs` / `-ClientDlcs` decide what the game counts as
owned, not what Steam would sell. Gamepad routing is per device number, which Windows gives in the
order the pads were connected.

## Run state replay

`tools/run-state-replay.sh` (container) and `tools\run-state-replay.ps1` (the game's own engine,
`BrotatoLocal.exe` from [Play locally](#play-locally)) measure how brotato:together sends the run
state, on run states from real saves. They load the dev mod
`mods/brotato-together/dev/einfluffles-RunStateReplay`, which captures three sequences as the host
serializes them (from PoC 1, `docs/proposals/run-state-delta-poc.md` on the branch
`poc/run-state-delta`):

- **saves**: each `run_*.json` loaded and serialized with its own shop (wave to wave), read in
  descending name order (`run_05.json` first);
- **shop**: the newest save in the game's real co-op shop: rerolls (free and paid), lock, unlock,
  buys through the item's button, two tier I weapons added and combined;
- **levelup**: then xp to a level, upgrades and a crate item, as under the level-up panels.

Each sequence goes through the mod's production code, one host and one client (`replay.gd`):
`RunCache.update` (the part loop of `refresh`), `RunSender`, `var2bytes` and `bytes2var`,
`RunStore.ingest`, `raws` and `state_for`. The report (`report-<label>.md` and `.json` in the out
folder) has per state the parts sent, bytes, the game's serialize, host ms and client ms (decode,
parse, deserialize), and whether the client's run state is exact under the oracle
(`run_oracle.gd`, also used by the tests) and the parts it holds join to the host's state. Times
are the median of `-n` replays (default 3); the game's random numbers are seeded before each
capture, so two runs capture the same states. Since protocol 37 a part sent as a patch is marked
with a `*`, and "asked again" counts the parts the client asked for whole (`RUN_NEED`; the replay
sends them in the same row): a clean replay has none. Since protocol 38 the parts are bin_keys, and
the client's "parse" is zstd, the binary decode and a patch's check over the bytes; the parts it
holds are compared with the host's state as JSON sees both. The client is new for every sequence,
so its parse includes the base checks of every item id it sees for the first time. Since R6 a
checked replay runs before the timed ones: its client compares every run state it builds from the
last one (`sync/run_apply.gd`) with a whole deserialize under the oracle, and a difference makes
that state not exact; the `-n` timed replays run without that check. "partial" counts the states
built that way.

```
MSYS_NO_PATHCONV=1 wsl.exe -e sh -c 'cd /mnt/c/<worktree> && CONTAINER=docker \
  tools/run-state-replay.sh -m <Kozmik-CosmicPotato.zip> <saves folder> <out folder>'
tools\run-state-replay.ps1 -Data <saves folder> -Out <out folder> -m <mod zip>,<mod folder>
```

- `-m` adds a mod the saves need, as a folder with a `manifest.json` or as a zip (a Workshop zip).
  Without it the game silently drops that mod's items and weapons; the report's notes list what
  each save loads and what the game here does not. Both DLCs are registered by the dev mod in the
  container; the local build owns them.
- Every mod is loaded from a zip, as Workshop mods come. The container runs without `-p`'s
  `MALLOC_PERTURB_` and tcache switch, which slow every allocation and distort the times.
- `-s saves,shop,levelup` picks sequences, `-l` names the report.
- `-u` (`-Survey` on Windows; `REPLAY_SURVEY=1` for the dev mod) switches on `RunPartCodec`'s
  survey: every place of the host's data that JSON would have changed and bin_keys sends as it is
  (an int key outside a player's effects, a Vector2, an Object, a pool array, ...), each path once.
  The paths are printed as `REPLAY: survey: ...` lines and listed in the report's notes ("nothing"
  when there is none). The survey walks every encoded part: host times are not comparable with a
  replay without it.
- Saves are players' private data: the scripts read them in place (mounted read only), and they
  never go into the repo. The same goes for other people's mods.
- Without `REPLAY_OUT` the dev mod does nothing, so `tools/check.sh` loads it with the other dev
  mods; the `run_oracle` suite replays both screen sequences on a fixture run.

## With real graphics

The container's Godot is headless: its graphics and audio drivers are dummies. Costs that only
exist with a real driver do not show there, such as uploads to the GPU, the driver waiting for the
GPU, shaders, particles and sounds. On Windows, `tools\check-window.ps1` runs a mod's tests in a
real game window instead (`powershell -ExecutionPolicy Bypass -File ...` if scripts are blocked).

- It uses the official Godot build of `-GodotVersion` (default 3.6.2, as in `tools/Containerfile`),
  downloaded once to `%LOCALAPPDATA%\brotato-modtools`, or the exe given with `-Godot`. The game
  itself runs a custom 3.7 build.
- The game runs from a copy of `reference/` there, refreshed when `reference/project.godot`
  changes. The copy's `project.godot` gets its own user folder, `%APPDATA%\BrotatoModTests`: the
  game's own one holds the real saves and logs.
- `-Engine game` runs the game's own engine instead: `BrotatoLocal.exe` as
  [Play locally](#play-locally) copies it to `%LOCALAPPDATA%\brotato-modtools\play\engine` (run
  `tools\play-local.ps1` once first), or a copy of the engine under another name given with
  `-Godot` (the installed `Brotato.exe` next to its `.pck` would run the real game and ignore the
  copy; the script refuses it). Its game copy, `reference-local`, is a second full copy of the
  game next to the other one (about 570 MB) and lacks the line `_custom_features="steam"` as
  `play-local.ps1`'s does: with it the game's engine would start through Steam. Use it for numbers
  of the release build the players run (`-Suites late_load` for the entity load harness), not as
  a correctness gate: a release build prints no `SCRIPT ERROR` line for a script error (it may
  crash instead), and its stdout is buffered, so a crash or a timeout leaves no output.
- `-Mod mods\<folder>` picks the mod (default brotato-together). Without `-Suites`, every line of
  its test mod's `shards.txt` runs in its own game process, one after the other, with the mods its
  `+<mod folder>` names (`tools\check-window.ps1 -Mod mods\brotato-trade` runs brotato:trade's
  tests, the together ones next to brotato:together). `-Suites <suite>[,<suite>]` runs those in one
  process, `-With mods\<folder>` loads another mod next to them. `-All` prints the ok lines too.
- The full log of the last run is `%LOCALAPPDATA%\brotato-modtools\check-window.log`, its errors
  (Godot prints them to stderr) `check-window.err.log` next to it. A run fails on every script
  error except the missing Steam's, and on every engine error not listed in `$KnownErrors` at the
  top of the script (Steam, the deleted logs, the engine's reports at exit). That is stricter than
  `tools/check.sh`: an error at boot that names no mod (issue #91) fails it too.
- The test copy's logs are deleted before each run: the game reads the last one at boot and, when
  an error in it names `mods-unpacked`, turns all mods off ("Recovering from unexpected error in
  mod ...").
- Frames are much shorter than headless. A test that waits a few frames for something that takes
  real time (the game's buttons ignore a second press within 0.05 s) can pass headless and fail
  here.
- Times are this machine's. Compare them with each other (one scene against another, a frame
  against the next), not with what a player's log shows.

Example: brotato:together's `wave_start` suite showed this way that instancing an enemy waits for
the GPU once per frame (its burning particles), which the headless run could not show.
