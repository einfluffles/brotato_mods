# Run state deltas: proof of concept

Status: measurement only, 2026-11-30. Nothing here ships as is. The PoC code was throwaway
measurement code (a dev mod and a runner script on a local branch) and is not in the repo; file
names such as `poc_diff.gd` below refer to it. Its results feed the
[next-wave plan](next-wave-plan.md): C became R1 and R4, D became R2 and R4, B's client half
became R4's hot values, and recommendation 3 became R6. How to reproduce the numbers with the
repo's replay tool: [Rerunning the measurement](#rerunning-the-measurement).

## Question

The host sends the run state (shop and level-up panels) as parts (`sync/run_parts.gd`): `c`, `s`
(shop fields), `t` (`tracked_item_effects`), per player `p<N>` (player without gear) and `g<N>`
(`{weapons, items}`, every item in full). A changed part is sent whole, and the client
decompresses, parses and deserializes it again. Real sessions: 180 KB per shop screen on
average, up to 2.4 MB; client frames of 50 ms or more spend 11.4 ms in run parse and 15.4 ms in
deserialize. Which of these cut bytes and client CPU, and at what host cost?

- **A**: today's code (`RunParts.split`, `RunParts.entry`, `RunCache`'s part loop, `Sender`,
  `Store.state_for` with its kept items).
- **B**: hot values (`gold`, `current_xp`, `current_level`, `current_health`,
  `max_health_end_of_wave`, `meca_parts`, `chal_recycling_current`,
  `consumables_picked_up_this_run`, `curse_locked_shop_items_pity`, `remaining_ban_token`) out of
  `p<N>` into a small part `h<N>`; a client whose only change for a player is in those sets them
  on its `PlayerRunData` instead of deserializing the player again.
- **C**: a part the client has an older version of travels as a structural patch against that
  version (dictionary keys, array elements, array splices; `poc_diff.gd`). The host diffs its own
  parse of the old and new text (what the client has), the client patches its parsed copy
  (copying only the containers on the patched paths, so the old version stays intact for the
  kept-items logic) and checks the result against the hash of the host's parse. A patch only goes
  out when it is less than half the part's text. The client's hot-value shortcut of B also works
  here: a `p<N>` patch whose top-level keys are all hot values skips the deserialize.
- **C\***: C with the diff on the host's serializer dictionaries (no parse on the host) and the
  client checking `[length, String.hash()]` of its printed result against the host's text.
- **D**: weapons and items of `g<N>`, and the offered and locked items of `s`, by id: `[my_id]`
  when the item serializes exactly as the game's resource of that id (after `EffectArgs` settled
  the resource's effects), `[my_id, patch]` when it differs, the full dictionary when no resource
  has the id. The host sends the hash of each base once per id; the client compares its own.

Every combination was replayed on the same captured states, one client, 2-player run.

## Setup

- Data: four consecutive real saves (endless wave 40 to 41, 2 players, 276 to 288 and 166 to 172
  items, 7 and 6 weapons) from a run with Kozmik-CosmicPotato and both DLCs. The saves are
  private, read from a local folder and never copied into the repo.
- Game: the decompiled game headless in Docker (stock Godot 3.6), brotato:together and
  Kozmik-CosmicPotato (its Workshop zip; 24% of the run's items are its items) loaded as zips,
  both DLCs made available as the repo's DLC tests do (otherwise the game drops 50 items per
  player). All 473 entries load (the PoC's report listed the counts per save).
- Sequences, each captured as the host would serialize it (`RunStateCodec.serialize` with the
  shop's arguments):
  1. **saves**: each save loaded (`RunStateCodec.apply`) and serialized with its own shop: wave
     to wave.
  2. **shop**: the newest save in the real coop shop scene, driven through the game's functions:
     rerolls (free and paid), lock, unlock, buys (through the item's button), two tier I weapons
     added and combined (`_on_item_combine_button_pressed`; the run's weapons are all tier IV).
  3. **level-up**: then `RunData.add_xp` up to a level, `RunData.add_upgrade` (4 times,
     alternating players) and a crate item, serialized without shop arguments as under the panels.
- Measured per state: bytes on the wire (`var2bytes` of the message for one client: the parts as
  sent, zstd inside), host ms (part loop, diff, compression; the game's serialize, 13 to 14 ms per
  state here, is the same for every scheme and left out), client ms (bytes2var, decompress,
  parse, patch, expand, checks, `Store.state_for` with the game's deserializer). Median of 3
  replays. Docker (WSL) on one Windows PC, stock Godot: compare schemes with each other, not with
  players' frame times. A container of another session ran next to part of the runs; two full
  runs agree within about 5%.
- Correctness per state and scheme: the client's parts joined and printed equal the host's text as
  parsed, and the client's deserialized run state serialized again equals the game's own reading
  of the host's text (`deserialize_run_state` of it, serialized again).

## Results

Steady state: every state after the first (the first is a full send in every scheme; it is also
the late join and resync size). Times in ms at stock speed, summed over the later states.

**Shop** (15 changes after entering the shop):

| scheme | first state | later states | largest later | host ms later | client ms later | parse | deserialize | correct |
|---|---|---|---|---|---|---|---|---|
| A (today) | 60.7 KB | 222.8 KB | 35.5 KB | 113.4 | 161.8 | 63.6 | 94.3 | yes |
| B | 61.2 KB | 213.2 KB | 35.8 KB | 204.4 | 140.8 | 48.2 | 91.0 | yes |
| C | 60.7 KB | 25.0 KB | 2.6 KB | 286.4 | 96.5 | 2.5 | 89.0 | yes |
| D | 46.1 KB | 146.9 KB | 22.5 KB | 170.9 | 130.2 | 27.4 | 96.4 | yes |
| B+C | 61.2 KB | 26.7 KB | 2.8 KB | 281.8 | 96.1 | 2.3 | 88.7 | yes |
| B+D | 46.6 KB | 136.9 KB | 22.8 KB | 170.1 | 115.4 | 25.8 | 82.9 | yes |
| C+D | 46.1 KB | **16.7 KB** | 2.4 KB | 213.7 | **95.0** | 1.6 | 85.8 | yes |
| B+C+D | 46.6 KB | 18.4 KB | 2.6 KB | 215.0 | 100.9 | 1.6 | 90.8 | yes |
| C\*+D | 46.1 KB | 17.5 KB | 2.5 KB | 180.2 | 140.2 | 0.9 | 83.4 | yes |
| B+C\*+D | 46.6 KB | 19.1 KB | 2.7 KB | 178.8 | 138.6 | 1.0 | 82.9 | yes |

Per state (bytes; host ms / client ms for A and C+D):

| # | state | A | C | D | C+D | A host / client | C+D host / client |
|---|---|---|---|---|---|---|---|
| 1 | reroll p0 (free) | 4.3 KB | 2.2 KB | 2.8 KB | 888 B | 3.4 / 4.0 | 6.0 / 4.5 |
| 2 | reroll p0 (free) | 3.8 KB | 1.3 KB | 2.7 KB | 812 B | 2.1 / 3.6 | 3.5 / 3.0 |
| 4 | lock p0 | 2.8 KB | 924 B | 1.8 KB | 544 B | 1.9 / 3.6 | 2.8 / 3.0 |
| 5 | buy p0 | 35.5 KB | 2.6 KB | 22.5 KB | 2.4 KB | 19.9 / 23.1 | 37.0 / 13.3 |
| 7 | buy p1 | 28.7 KB | 1.9 KB | 18.7 KB | 1.7 KB | 13.2 / 16.0 | 26.2 / 10.7 |
| 8 | unlock p0 | 2.4 KB | 528 B | 1.5 KB | 528 B | 1.8 / 2.8 | 2.3 / 2.2 |
| 9 | reroll p1 (paid: gold) | 9.8 KB | 2.3 KB | 8.6 KB | 1.0 KB | 3.3 / 9.9 | 7.1 / 3.1 |
| 11 | 2 weapons added p1 | 26.6 KB | 1.8 KB | 17.4 KB | 1.1 KB | 12.9 / 18.3 | 25.3 / 10.8 |
| 12 | combine p1 | 25.7 KB | 1.4 KB | 16.5 KB | 780 B | 12.8 / 16.5 | 24.7 / 10.3 |

**Level-up panels** (9 changes):

| scheme | first state | later states | largest later | host ms later | client ms later | parse | deserialize | correct |
|---|---|---|---|---|---|---|---|---|
| A (today) | 59.3 KB | 87.1 KB | 31.5 KB | 41.6 | 89.1 | 18.3 | 68.5 | yes |
| B | 59.9 KB | 62.8 KB | 31.5 KB | 64.6 | 55.4 | 12.6 | 41.7 | yes |
| C | 59.3 KB | 5.6 KB | 1.1 KB | 94.2 | 44.3 | 1.1 | 41.5 | yes |
| D | 45.2 KB | 75.1 KB | 19.3 KB | 65.5 | 81.9 | 12.0 | 69.2 | yes |
| B+C | 59.9 KB | 6.3 KB | 1.1 KB | 83.1 | 43.9 | 0.8 | 41.5 | yes |
| B+D | 45.7 KB | 50.6 KB | 19.4 KB | 58.5 | 49.1 | 8.5 | 39.6 | yes |
| C+D | 45.2 KB | **5.2 KB** | 764 B | 81.3 | **43.2** | 1.5 | 39.9 | yes |
| B+C+D | 45.7 KB | 5.9 KB | 828 B | 70.3 | 43.1 | 1.2 | 40.2 | yes |
| C\*+D | 45.2 KB | 5.5 KB | 788 B | 68.0 | 62.6 | 0.2 | 40.7 | yes |
| B+C\*+D | 45.7 KB | 6.1 KB | 868 B | 60.6 | 56.0 | 0.3 | 39.9 | yes |

An xp step (a level up) costs the client 7.8 to 9.6 ms in A (the p part parsed, the player
deserialized) and 0.2 to 0.7 ms with the hot-value shortcut (B, C and their combinations). An
upgrade changes the player's effects and costs a deserialize in every scheme (7 to 9.4 ms).

**Saves, wave to wave** (3 changes):

| scheme | first state | later states | largest later | host ms later | client ms later | parse | deserialize | correct |
|---|---|---|---|---|---|---|---|---|
| A (today) | 58.5 KB | 162.7 KB | 60.7 KB | 87.7 | 119.8 | 53.1 | 64.1 | yes |
| B | 59.1 KB | 163.9 KB | 61.3 KB | 166.1 | 113.5 | 42.7 | 71.1 | yes |
| C | 58.5 KB | 48.1 KB | 31.2 KB | 247.0 | 81.2 | 10.6 | 67.6 | yes |
| D | 44.0 KB | 95.8 KB | 38.6 KB | 141.7 | 88.6 | 21.4 | 62.9 | yes |
| B+C | 59.1 KB | 48.9 KB | 31.6 KB | 246.9 | 80.8 | 10.5 | 67.2 | yes |
| B+D | 44.5 KB | 96.9 KB | 39.1 KB | 142.4 | 89.6 | 21.3 | 63.6 | yes |
| C+D | 44.0 KB | **34.6 KB** | 20.6 KB | 185.9 | **78.5** | 5.9 | 66.0 | yes |
| B+C+D | 44.5 KB | 35.4 KB | 21.0 KB | 185.6 | 77.0 | 6.3 | 64.4 | yes |
| C\*+D | 44.0 KB | 34.8 KB | 20.7 KB | 159.9 | 112.6 | 5.6 | 64.8 | yes |
| B+C\*+D | 44.5 KB | 35.6 KB | 21.0 KB | 158.9 | 113.3 | 5.6 | 66.1 | yes |

The game's serialize (the same for every scheme, not in these numbers) took 12 to 17 ms per
state. The full per-state tables of every scheme were in the PoC's generated report (not in the
repo; the replay tool reproduces scheme A, see below). An earlier complete run gave the same
picture within about 5% (its shop offered other items, so its bytes differ slightly).

### Reading

- **Bytes**: C cuts the shop's steady state by 9x, C+D by 13x (223 KB to 17 KB for 15 changes;
  a buy goes from 35 KB to 2.4 KB, a reroll from about 4 KB to under 1.2 KB). Level-up: 17x. Wave
  to wave: 4.7x. Applied to the real logs' 180 KB per shop screen on average (2.4 MB worst), that
  is roughly 15 to 20 KB (200 KB worst).
- **Client CPU**: parse nearly disappears (shop: 64 ms to 2 ms over 15 changes). What is left is
  the game's deserialize, about the same in every scheme (10 to 13 ms per buy at stock speed: the
  changed player rebuilt, its kept items not), plus about 3 ms per reroll (the run state
  dictionary and the shop items deserialized again for an `s` change). Client time over the later
  states drops by 41% (shop) to 52% (level-up); for xp and gold-only changes by 70 to 98%.
- **Host CPU** goes up: C+D's part loop costs about 1.9x A's in the shop (214 vs 113 ms over 15
  changes; a buy 37 vs 20 ms at stock speed), from parsing the changed parts' own text (the diff
  and the check run on what the client parses) and from the diff. D alone is cheaper than C on
  the host (item encodings are cached by the hash of the item's dictionary) and makes C's parse
  smaller (the compact `g` is less than half of the full one). C\* saves 16% of C's host time,
  but its client check (printing the patched part) costs the client more than that.
- **B's separate part adds nothing once C is there** (B+C ≈ C, B+C+D ≈ C+D within noise): the
  patch of a gold change is already a few bytes, and the client recognizes a hot-only patch from
  its top-level keys. B alone helps only paid rerolls and xp steps. Its client shortcut is what is
  worth keeping.
- **D alone** is a modest win (shop 34%, first state 24%) because half of the late run's entries
  are cursed or mutated items whose effects differ from their resource (see below). Its value is
  with C (33% fewer bytes than C alone in the shop, a smaller `g` to parse and diff on the host)
  and for the first state, late joins and resyncs.

## What `t` does

No false positive: every change of `t` in the measured states is a real value change, its text
always changed with its hash (no case of "hash moved, text the same", no NaN, no reordering). In
the measured shop every reroll (free or paid) added to `item_dangerous_bunny` (materials saved by
rerolls; the run has 3) and every buy to `item_coupon` (`BaseShop._on_RerollButton_pressed` and
`on_shop_item_bought` call `RunData.add_tracked_value`; `item_spyglass`, `item_bone_dice` and
`item_titanium_excess` count there too). With 4 dictionaries of about 93 values
and today's whole-part resend, that is 1 to 2 KB per reroll; as a patch it is one value (tens of
bytes). Wave to wave, about 50 tracked values move at once.

## What moves in `p<N>`

Rerolls: `gold` only when the reroll is paid (free rerolls move only `s` and `t`). Buys: `gold`,
`effects`, sometimes `appearances` and `unique_effects`. Weapon add and combine: `effects`,
`active_sets`, `active_set_effects`. Level ups: `current_level`, `current_xp`. Upgrades: `effects`,
`upgrades_taken`. Wave to wave also `current_health`, `max_health_end_of_wave`,
`consumables_picked_up_this_run`, `curse_locked_shop_items_pity`.

## Items against the game's resources (D)

In the last shop state, of 478 entries 216 serialize exactly as their resource. Of the 262 that
differ, 125 are cursed (`is_cursed`, `curse_factor`, an extra `stat_curse` effect and scaled
effect values: the effects list differs as a whole), 122 mutated (`is_mutant`,
`mutation_removed_effects`, replaced effects), 15 neither: weapons with `dmg_dealt_last_wave` and
scaled `stats`, and 10 items whose effects carry an extra custom arg (`item_metronome` and the
like: `custom_args` that a text added at run time). The full `g` parts: 715 KB of JSON, by id
323 KB. Making cursed items cheap would mean re-deriving the curse from `curse_factor` with the
game's own function, which this PoC did not try.

## Found on the way

- **The host's text can have duplicate keys.** After a save is loaded,
  `PlayerRunData.deserialize` adds int keys to `active_sets` next to the string keys it read
  (`active_sets[int(k)] = ...`), so the host's JSON prints each key twice. `JSON.parse` keeps one,
  so today's scheme works, but "client prints its copy and compares with the host's text" never
  matches. Any check must compare parsed structures (C) or clean the data first (C\*).
- **Diffs on the serializer's dictionaries are fragile.** The first run of C\* cleaned
  `active_sets` only when a key was there twice; after the combine the game rebuilt it with int
  keys only, the diff of a string-keyed version against an int-keyed one emitted "set" and
  "remove" for the same keys, and the client's state lost three sets. The client's check flagged
  every such patch (in a real implementation it would ask for the whole part). C, diffing what the
  client parses, has no such case.
- **Timing setup**: `tools/check.sh -p`'s `MALLOC_PERTURB_` and disabled tcache (needed for the
  zip reader bug in packaged tests) slow every allocation; with them, one scheme's parse of the
  same texts measured 4x another's. The PoC runner leaves them out.

## Risks

- **Hash collisions**: ids are `[hash, text length]` with Godot's 32-bit `hash()`, as today. A
  collision on the host (old and new part with the same id) skips a change, today and with
  patches. New with C: a collision in the patch check (the patched copy wrong but hashing like the
  host's parse) would leave the client wrong until the part changes again. 32 bits per check and
  part change make that very unlikely; a periodic full-state check (the client reporting the hash
  of each part's parse, the host comparing) or a second hash (`String.sha256_text` of a canonical
  print) would close it.
- **Divergence**: the client's copy is only as good as the patches it got. The check after every
  patch catches a wrong one; the client must then drop the part and ask for it whole (a "need
  part" message, or `ask_resync`), and the host must forget what it believes the client has for
  that key (`Sender.forget` per key).
- **Order and reliability**: STATE is one ordered reliable stream, and `Store.take` ingests every
  body as it arrives (also those a pending section does not apply yet), so the base of a patch
  always arrives before the patch. The host must diff against what it committed as sent
  (`Sender._sent`), not against its last state; the client must keep the versions a pending body
  still names (`Store.KEEP`). A body that is dropped or replaced before sending (the stream's
  coalescing) must not be committed. A resync and `peer_ready` already forget the peer: the next
  body is whole, as now.
- **Late join and resync**: whole parts as today; D makes them about 25% smaller.
- **Protocol bump**: new body format (patches, bases); old and new builds cannot mix
  (`Protocol.VERSION` bump, the join check already refuses mismatched versions).
- **Other mods adding fields**: patches are structural and need no knowledge of fields, so a mod's
  extra keys travel like the game's (this run's Cosmic Potato items did). D falls back to the full
  dictionary for an id without a resource, and its base hash per id catches a mod whose resources
  differ between host and client (which the join check should already prevent). The hot-value
  shortcut must stay limited to fields `PlayerRunData.deserialize` reads plainly: a mod that
  derives state from `gold` during deserialize would be skipped by it.
- **Shared resources**: D's base is the resource's `serialize()`; `Effect.get_text` mutates the
  shared effects of a resource (custom args), which is why the base is taken after
  `EffectArgs` settled them. Another run-time mutation of shared resources would make host and
  client bases differ: the base hash catches it and the item falls back to the full dictionary.
- **Host CPU**: C+D roughly doubles the host's part loop on a buy (one parse of each changed
  part's text, the diff). At stock speed 37 ms instead of 20 ms in a frame that already serializes
  (12 to 17 ms). It runs only when a part changed, but it is a host frame cost.

## Recommendation

1. **C: patches against the version the client has**, for every part, with the check on the
   client against the hash of the host's own parse, the whole part as fallback (on a failed check,
   a missing base, a patch over half the part, a resync, a late join). Include B's client half:
   a player patch with only hot values sets them on the `PlayerRunData` instead of deserializing.
   Do not split a separate hot part (B's wire half): C covers it. This is most of the byte win
   (9x shop, 16x level-up) and removes the parse cost. Needs: `Sender` diffing against `_sent`
   (keeping the parsed sent version per peer and key), `Store` applying patches with copy on
   write, a "part needed" request, a protocol bump.
2. **D: items by id** in `g<N>` and in the shop's offered and locked items, with the base hash per
   id. Another 33% fewer bytes on top of C in the shop, 24% smaller first states, and a cheaper
   host diff. Build it as a representation of the parts (it composes with C as measured).
3. **Client deserialize**, now the largest remaining client cost: a change of `s` alone (every
   reroll, lock) could update the shop's fields without rebuilding the whole run state; a buy
   rebuilds the player (10 to 13 ms at stock speed), where applying the patched paths (effects,
   gold, the new item) to the existing `PlayerRunData` would avoid most of it. Measure this next;
   it decides the 50 ms frames more than bytes do.
4. **Host CPU**, if the host's frame time is a concern after 1 and 2: parse only patched parts
   (whole sends need no parse), and consider C\* (no host parse) only with all key types
   normalized before the diff.

## Rerunning the measurement

The PoC's own runner is not in the repo. R0
([#192](https://github.com/einfluffles/brotato_mods/pull/192)) adds a replay tool that runs the
same three sequences (saves, shop, level-up) through the mod's production run state code instead
of copies of it: the dev mod `dev/einfluffles-RunStateReplay`, `tools/run-state-replay.sh` for
the container (stock Godot, Docker) and `tools/run-state-replay.ps1` for the game's engine
(`BrotatoLocal.exe`). Once #192 is merged, `docs/testing.md` ("Run state replay") describes it.

```sh
tools/run-state-replay.sh -n 3 -m <Kozmik-CosmicPotato zip or folder> <saves dir> <out dir>
```

- `<saves dir>` holds `run_*.json` files in the game's save format, read in descending name
  order. It is mounted read only and never copied. Never put such saves in the repo.
- `-m` loads a mod the saves need (repeatable). Without the Cosmic Potato mod the game silently
  drops its items, and the oracle's `dropped()` names them.
- `-s saves,shop,levelup` picks sequences; `<out dir>/report-<label>.md` and `.json` hold the
  tables.

On the maintainer's saves, R0's replay of today's code matches scheme A above exactly in bytes
for the saves and level-up sequences, and within 0.5% for the shop (its shop offered other
items), with all 30 states exact under the oracle. Schemes B to D become measurable through the
same tool as R4 to R6 wire them in; their acceptance numbers in the plan refer to this tool. The
saves used here are private and are not available to other contributors: any late-run save of
your own (endless, many items, ideally with mods) shows the same shape of results.
