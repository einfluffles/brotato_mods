# Run state format PoC: binary instead of JSON text

Status: measurement proof of concept, 2026-11-30, not a shippable change. The PoC code was
throwaway measurement code (a dev mod and runner scripts on a local branch) and is not in the
repo; names such as `formats.gd`, `bench.gd` and `checks.gd` below refer to it. Its results feed
the [next-wave plan](next-wave-plan.md): bin_keys became R3
([#194](https://github.com/einfluffles/brotato_mods/pull/194), the codec library) and R5 (the
switch). How to reproduce: [Rerun](#rerun).

Question: should brotato:together send its run state parts (sync/run_parts.gd) as var2bytes
instead of FiniteJson text, and is any other built-in encoding or compression worth it?

## Short answer

Yes, but only in one specific shape, and the win is limited to the parse half of the client cost:

- Send each part as `var2bytes` of the host's data **with only the int-keyed dictionaries of a
  player (`effects`, the dictionaries nested in it, `active_sets`) given string keys**
  ("bin_keys" below), zstd as today, decoded with `bytes2var(data, false)`.
- On the game's own engine (release build) for a late endless run (2 players, 276 to 288 items,
  7 weapons): client decompress + decode of a full state **17.8 ms -> 7.3 ms**, host encode of
  all parts **38.0 ms -> 14.7 ms**. The game's deserialize_run_state is unchanged
  (44.6 vs 42.7 ms, noise). Wire bytes grow **+26 %** (59.2 -> 74.5 KB zstd for all parts).
- Raw var2bytes of the host's data (no key change) is **not** an option: int dictionary keys
  break `PlayerRunData._deserialize_effects` (debug build: script errors and no players; release
  build: silently wrong effects).
- A fully JSON-shaped copy (every int as float, every key as string) is correct too, but its
  GDScript walk eats most of the host win (25.9 ms).
- Key interning, deflate, gzip, FastLZ and other zstd settings are not worth it (details below).
- Do the patches / items-by-id work ([PoC 1](run-state-delta-poc.md)) first: it cuts both parse and
  deserialize, while the encoding only cuts parse. The two combine cleanly.

## Setup

- Data: four consecutive real run states (endless wave 40 to 41, 2 players, 276 to 288 and 166
  to 172 items, 7 and 6 weapons; 786 to 825 KB JSON each) from a private save folder, passed to
  the runner as an argument, never copied into the repo. The runs used DLC items
  (Abyssal Terrors, Primal Dread) and the Cosmic Potato mods (Kozmik-CosmicPotato, -Enemies,
  -Zones, their Workshop zips). Without them the game drops ~100 items and every
  weapon on deserialize, so both runners load them (DLCs: the game's local build owns both;
  mods: unpacked folders for Docker, the Workshop zips for the game's engine). Every run below
  deserialized 288 of 288 items, 7 of 7 weapons (and so on per state).
- Host data: each saved state is deserialized once by the game (deserialize_run_state, as the
  client does), then every iteration runs RunStateCodec.serialize's steps on those objects
  (EffectArgs.settle + serialize_run_state) and RunParts.split. So player data has the host's
  real types (the game casts them), but the top-level fields in part "c" are floats (they came
  from JSON and the game copies them as they are); on a real host they are ints.
- Engines: "game engine" is BrotatoLocal.exe (the installed game's engine, Godot 3.7-dev custom,
  release build, Windows, `--no-window`). "Docker" is stock Godot 3.6.2 headless (debug build,
  Linux) in the brotato-modtools container. Not the same machine load: Docker runs in WSL, and
  other containers may have been running at the same time.
- 9 recorded iterations per state after one warm-up, medians over 4 states x 9 iterations.
- Before each timed step a small untimed var2bytes/JSON.print/duplicate runs (bench.gd
  `_settle`): right after a large free (a decoded state), the next allocation costs 1 to 6 ms
  whatever it is for, and without this that cost landed on part "c" (2 KB).

Encodings (each zstd at the engine's settings, level 3):

| name | host | client |
|---|---|---|
| json | today: FiniteJson.to_text, to_utf8 | get_string_from_utf8, JSON.parse |
| bin | var2bytes of the host's data as it is | bytes2var(data, false) |
| bin_shaped | var2bytes of a JSON-shaped copy (ints as floats, keys as strings, Formats.json_shape) | bytes2var |
| bin_keys | var2bytes of the host's data, only a player's effects and active_sets with string keys (Formats.key_shape) | bytes2var |
| bin_interned | var2bytes of [key table, tree with dictionaries as [key indices, values...]] (Formats.intern) | bytes2var + Formats.unintern |

## Results

Times in ms, bytes in KB. "host" = hash(part) + encode + compress. "client" = decompress +
decode. "total" = sum over the parts (what a full sync sends), "whole" = the state as one
payload (for comparison only).

### All parts, both engines

| encoding | raw KB | zstd KB | host (game) | client (game) | host (Docker) | client (Docker) |
|---|---|---|---|---|---|---|
| json | 808.4 | 59.2 | 38.04 | 17.75 | 31.90 | 16.30 |
| bin | 1285.1 | 73.4 | 13.50 | 7.35 | 11.62 | 7.62 |
| bin_shaped | 1292.4 | 75.2 | 25.93 | 7.23 | 27.34 | 7.56 |
| bin_keys | 1291.2 | 74.5 | 14.72 | 7.32 | 13.36 | 7.67 |
| bin_interned | 715.4 | 72.5 | 18.52 | 12.39 | 22.52 | 15.09 |

Split of the client time (game engine): decompress 0.23 (json) / 0.32 (binary) ms, the rest is
decode: JSON.parse 17.52, bytes2var 7.0, bytes2var + unintern 12.1.

### Per part, game engine (json vs bin_keys)

| part | json raw | json zstd | json host | json client | bin_keys raw | bin_keys zstd | bin_keys host | bin_keys client |
|---|---|---|---|---|---|---|---|---|
| c | 1.5 | 0.7 | 0.10 | 0.05 | 2.1 | 0.9 | 0.04 | 0.02 |
| s | 22.1 | 2.6 | 1.06 | 0.50 | 35.1 | 3.3 | 0.40 | 0.22 |
| t | 5.4 | 1.0 | 0.35 | 0.14 | 10.1 | 1.2 | 0.12 | 0.07 |
| g0 | 412.3 | 23.4 | 19.28 | 9.11 | 660.4 | 29.9 | 6.77 | 3.70 |
| p0 | 51.9 | 6.7 | 2.33 | 1.10 | 79.6 | 8.1 | 1.54 | 0.45 |
| g1 | 277.8 | 18.7 | 13.09 | 6.13 | 445.7 | 23.5 | 4.69 | 2.51 |
| p1 | 36.3 | 6.0 | 1.70 | 0.78 | 56.3 | 7.5 | 1.14 | 0.33 |
| **total** | 808.4 | 59.2 | 38.04 | 17.75 | 1291.2 | 74.5 | 14.72 | 7.32 |

The PoC also produced full per-part tables of every encoding (with hash / encode / compress /
decompress / decode columns) for both engines; they are not in the repo (see [Rerun](#rerun)).

### Client deserialize (game engine; whole state, every item deserialized, no kept items)

| encoding | deep copy | deserialize_run_state + settle | free |
|---|---|---|---|
| json | 4.68 | 44.57 | 2.64 |
| bin_shaped | 4.02 | 43.20 | 2.55 |
| bin_keys | 4.02 | 42.67 | 2.55 |

Docker: 63.9 / 63.3 / 63.3 ms. The input format does not change what the game's deserializers
cost (their work is building item and effect objects). In the real client most items are kept
(Store._kept_items), which is why the report shows 15.4 ms there.

What that means for the real client figures (run parse 11.4 ms, deserialize 15.4 ms on
average): with bin_keys the parse step would shrink by the measured factor (7.32 / 17.75), to
about 4.7 ms; deserialize stays at 15.4 ms.

### Compressors (all parts, game engine)

| payload | compressor | KB | compress | decompress |
|---|---|---|---|---|
| json | zstd | 59.2 | 0.89 | 0.22 |
| json | deflate | 66.3 | 5.67 | 0.69 |
| json | gzip | 66.4 | 5.55 | 0.61 |
| json | fastlz | 121.5 | 0.83 | 0.38 |
| bin | zstd | 73.4 | 1.08 | 0.30 |
| bin | deflate | 98.2 | 11.13 | 1.02 |
| bin | gzip | 98.2 | 11.00 | 0.91 |
| bin | fastlz | 185.6 | 1.23 | 0.54 |
| bin_interned | zstd | 72.5 | 0.89 | 0.27 |
| bin_interned | deflate | 80.6 | 8.89 | 0.75 |

zstd at its defaults wins on size and time for every payload. Its settings
(`compression/formats/zstd/compression_level`, `long_distance_matching`, `window_log_size`, and the
zlib/gzip levels) are read by the engine at startup: `ProjectSettings.set_setting` at runtime
has no effect (measured: same bytes). Only an override.cfg next to the game could change them,
which a Workshop mod cannot ship. For reference, a Docker run with an override.cfg of zstd level
19 + long distance matching: json 59.2 -> 44.0 KB, but compressing all parts takes 172 ms
instead of 0.7 ms. Not usable for live sends.

### Part ids without JSON text

Today a part id is [hash(part), length of its JSON text], so RunCache prints JSON for every part
whose hash changed. Costs over all parts (game engine):

| step | ms |
|---|---|
| hash(part) | 0.80 |
| JSON.print(part) | 29.66 |
| FiniteJson.to_text(part) | 35.10 |
| var2bytes(part) | 11.28 |
| hash(bytes) | 0.81 |
| HashingContext SHA-256 of bytes | 3.01 |
| var2bytes + bytes == old bytes | 11.52 |

With a binary encoding the bytes are the payload anyway, so the id costs nothing extra:
[hash(part), bytes.size()] as today, or [hash(bytes), bytes.size()] (0.8 ms for all parts) which
names exactly what was sent. RunCache's "same text, keep the id" check becomes `bytes ==
old_bytes` (0.2 ms). (PoolByteArray has no sha256_string in Godot 3; HashingContext works.)

## Correctness

Per state, each encoding's client result was compared with the host's parts (strict: same types,
same keys, floats bit for bit; and as JSON sees it), then deserialized by the game, serialized
again and compared with the json path and with the host's data.

- **json** (today): ~10,000 type differences per state (every int arrives as a float, every key as
  a string), plus 20 to 22 float values that JSON.print shortens (`puddle_scale` 1.35 as float32
  arrives as the double 1.35). NaN and inf arrive as 0 (FiniteJson).
- **bin**: client data equals the host's data exactly. But the game cannot deserialize it:
  `PlayerRunData._deserialize_effects` compares each effects key with a String
  (`"extra_enemies_next_wave" == key`). Debug build: script errors, deserialize_run_state makes 0
  of 2 players. Release build (the game's engine): no error, effects come out wrong (277 to 280
  values differ after serializing again, e.g. an effect 1.0 read as 0, lists emptied).
- **bin_shaped**: client data equals what JSON.parse gives (except the 20 to 22 float digits JSON
  drops, which binary keeps). Deserialized and serialized again: the same JSON text as the json
  path and 0 strict differences to the host's data.
- **bin_keys**: deserialized and serialized again: the same JSON text as the json path. Strict
  differences to the host's data: 7 per state, all in `active_sets` and all an artifact of this
  PoC's host data: the game's own deserializer leaves both "123" and 123 keys in active_sets
  (`active_sets[int(k)] = int(active_sets[k])` without erasing k), and since this PoC's host
  state was itself deserialized from JSON, it has both; stringifying the keys merges them. JSON
  merges them the same way today (duplicate object keys, the last wins). A real host's
  active_sets has only int keys.
- **Item sweep**: every item (339), weapon (386) and character (81) of ItemService, including
  the DLC and Cosmic Potato ones: serialize(), deserialize_and_merge from json, bin and
  bin_shaped, serialize() again. All give the same JSON text; bin keeps the original values
  exactly (21 strict differences in total vs 5830 for json). So int values are fine for items,
  weapons and effects; only the int dictionary keys of a player break the game.
- **Where the host's data is not JSON-shaped** (survey of a full state): 10,390 int values,
  7,259 floats; non-string keys only in players_data[].effects (592 keys), dictionaries inside
  those effects (89) and players_data[].active_sets (7); no value of a type JSON lacks (no
  Vector2, Color, Object), with the DLCs and the three Cosmic mods.
- **NaN and inf**: all binary encodings carry them (p0 current_xp NaN, [inf, -inf, NaN]), and the
  game keeps a NaN current_xp after deserializing. json sends 0.
- **bytes2var(data, false) on bad input**: an object encoded in full is refused
  (ERR_UNAUTHORIZED); an object encoded as an id comes back as an EncodedObjectAsID; cut and
  random inputs fail, inputs that declare impossible lengths fail fast without allocating, and
  nesting past the engine's limit of 1024 fails ("Variant is too deep"), while JSON.parse has no
  depth limit. **How it fails differs by build**: in a debug build the
  failing bytes2var is a script error that ends the calling function; in the game's release
  build it returns the error message as a String. Callers must decode in a function of their own
  and check the result's type (net/protocol.gd's decode already does both).

## Risks

- **Protocol bump.** The parts' "data" changes meaning (bytes2var instead of UTF-8 JSON), so
  host and client must agree: bump the protocol version (session/compat.gd rejects a mismatch).
  RunCache.miss_paths parses `text` with JSON.parse and would read the bytes instead.
- **Other mods adding data.** Today JSON turns anything into JSON (a Vector2 into the string
  "(1, 2)", an Object into "[Object:123]", every key into a string). With var2bytes a Vector2 or
  Color arrives as itself (better), an Object as an EncodedObjectAsID (an object where game code
  might expect a string or dictionary), and an int-keyed dictionary outside a player's effects /
  active_sets keeps its int keys (bin_keys stringifies only the known places). None of these
  appear with the DLCs and the Cosmic mods, but a mod could add them. Options: a debug-only
  survey of the host's data (checks.gd `_survey`), or bin_shaped (no new risk compared with
  today, +11 ms host time).
- **Different values on the client.** The client gets what the host has instead of JSON's
  version: ints stay ints in part "c" (the game copies those fields into RunData unchanged; today
  clients run with floats there), NaN stays NaN instead of 0, floats keep all digits. All of
  these match the host better, but they are behaviour changes to test (e.g. comparisons with a
  NaN effect chance are false where 0 was "never").
- **Bytes2var safety.** Objects off: no object is ever instantiated; lengths are checked against
  the buffer; nesting is capped at 1024 (JSON.parse has no cap). The error behaviour differs by
  build (above): decode in its own function and check `typeof(result) == TYPE_DICTIONARY`.
- **Memory.** The uncompressed binary is 1.6x the JSON text (g0: 660 vs 412 KB). Against
  RunStateCodec.MAX_UNCOMPRESSED_SIZE (8 MB per part) that still leaves room for ~3,500 items in
  one player's g part (JSON: ~5,600). Decompress allocates the declared size, capped as today.
- **Wire bytes +26 %.** A full sync 59 -> 75 KB, one changed g part 23 -> 30 KB, over the
  reliable stream. Interning wins back only 2 KB (zstd already removes repeated keys) for twice
  the decode time.
- **Debug vs release.** The raw `bin` failure shows that the same input can be a loud error in
  the Docker tests and silent corruption in the game: tests of a binary path should compare
  serialized-again results (as checks.gd does), not just look for script errors.

## Recommendation

1. Prefer the patches / items-by-id work first. The encoding only cuts the parse half of the
   client's cost (~11.4 -> ~4.7 ms estimated) and the host's print; deserialize (15.4 ms in the
   real client) is untouched by the format and only shrinks by deserializing less.
2. Then switch the run parts to bin_keys in one protocol bump:
   - host: `var2bytes(key_shape(part))`, zstd; id = [hash(part) or hash(bytes), bytes.size()];
     RunCache compares bytes instead of text; FiniteJson is no longer needed for run parts;
   - client: decompress (size capped as today), `bytes2var(data, false)` in its own function,
     `typeof == TYPE_DICTIONARY` check, then the unchanged join / deserialize path;
   - a test that deserializes and serializes again and compares with the json path, on a state
     with DLC items (and in the release engine if possible).
3. Keep zstd at its defaults. Do not use deflate / gzip / FastLZ, key interning, or engine
   compression settings.

How it combines with patches and items by id: those payloads are plain dictionaries and arrays
too, so the same var2bytes + zstd codec carries them (patches gain the same 2x decode speed and
keep exact values, NaN included). Two things to keep consistent: a patch that addresses a
player's effects or active_sets must use the same string keys key_shape produces (or the patch
applier stringifies them the same way), and a part / item id derived from bytes must be computed
from the exact bytes sent (after key_shape), so host and client agree. Items by id makes the g
parts small and rarely sent, which shrinks the absolute gain of the encoding; it stays
worthwhile for joins and full resyncs, where every part goes out at once.

## Rerun

The PoC's runner (a dev mod with the measurement, correctness and format code, plus a Docker
script and a PowerShell script for `BrotatoLocal.exe`) is not in the repo. Its generated per-part
reports (every encoding with hash, encode, compress, decompress and decode columns, for the game's
engine, for Docker, and for Docker with zstd level 19 and long distance matching) are not in the
repo either; the tables above carry their totals.

What the repo has instead, once the stack is merged:

- **R0 ([#192](https://github.com/einfluffles/brotato_mods/pull/192))** adds the replay tool:
  `tools/run-state-replay.sh` (container, stock Godot) and `tools/run-state-replay.ps1`
  (`BrotatoLocal.exe`; run `tools\play-local.ps1` once first). It replays the saves, shop and
  level-up sequences through the production run state code and reports bytes, host ms, client ms
  (decode, parse, deserialize) and exactness under the oracle. `docs/testing.md`, "Run state
  replay", describes it after the merge.
- **R3 ([#194](https://github.com/einfluffles/brotato_mods/pull/194))** adds the bin_keys codec
  (`sync/run_part_codec.gd`, with `key_shape`, the size cap, the type-checked decode and the
  debug survey) and its suite, which checks the correctness results above (bin_keys equal to the
  JSON path under the oracle, raw var2bytes shown to fail, NaN and inf kept, bad input refused).
  #194 also measured the codec on the game's engine through the replay tool with a scratch bench
  mod: json and bin_keys exact on all 4 states, decode times as above.
- **R5** switches the pipeline to bin_keys; from then on the replay tool measures the format
  directly. Until then, compare the formats by timing `run_part_codec.gd`'s `encode` and
  `decode` on the replay's states.

```sh
# Docker (from WSL, repo root): the saves need their mods, or the game drops their items
tools/run-state-replay.sh -n 9 -m <Kozmik-CosmicPotato> -m <Kozmik-CosmicEnemies> \
  -m <Kozmik-CosmicZones> <saves dir> <out dir>
```

```powershell
# The game's engine (PowerShell, repo root)
tools\run-state-replay.ps1 -Data <saves dir> -Out <out dir> -Repeat 9 -m <mod zip>,<mod zip>
```

The saves folder holds run_*.json files, each `{"current_run_state": {...}}` (the game's
ProgressDataLoaderV3 save format). `-m` takes a mod folder or its Workshop zip. The saves used
for this report are private and never enter the repo; any late-run save of your own with the
mods it needs works.
