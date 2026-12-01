#!/usr/bin/env bash
# Run state replay (measurement, not a test; docs/testing.md, "Run state replay"): boots the
# decompiled game (reference/) headless in the container with brotato:together and the dev mod
# mods/brotato-together/dev/einfluffles-RunStateReplay, which replays run states captured from the
# saves in <saves dir> through the mod's production run state code and writes report-<label>.md
# and .json to <out dir>.
#
# Every mod is loaded from a zip (--mods-path, the Workshop switched off as in tools/check.sh -p),
# because a Workshop mod comes as one and zips and folders cannot be mixed in one game. Both DLCs
# are made available by the dev mod (replay_dlcs.gd: registered as the game does for owned DLCs).
# Saves from a modded game need those mods too, or the game silently drops their items: -m takes a
# mod folder (one with a manifest.json; zipped here) or a mod zip (a Workshop zip, copied). Unlike
# tools/check.sh -p, the game runs without MALLOC_PERTURB_ and with glibc's tcache: both slow
# every allocation and distort the parse and deserialize times this measures.
#
# Usage: tools/run-state-replay.sh [-n repeat] [-s sequences] [-l label] [-u] [-m mod]...
#            <saves dir> <out dir>
#   <saves dir>  folder with run_*.json (the game's save format), read in descending name order;
#                mounted read only and never copied. Never put such saves in the repo.
#   -n  replays per sequence (default 3; times are the median per state)
#   -s  comma-separated: saves, shop, levelup (default all)
#   -l  the report's name (default docker)
#   -u  survey on (REPLAY_SURVEY=1): what JSON would change and bin_keys keeps, per path
#   -m  a mod folder or zip the saves need (repeatable)
# Environment: CONTAINER as for tools/check.sh, REPLAY_TIMEOUT (seconds, default 3600).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ -f "$ROOT/reference/project.godot" ] || { echo "reference/ missing" >&2; exit 1; }
usage="Usage: $0 [-n repeat] [-s sequences] [-l label] [-u] [-m mod folder or zip]... <saves dir> <out dir>"
repeat=3
sequences=""
replay_label="docker"
survey=""
mods=()
while getopts "n:s:l:um:" opt; do
  case "$opt" in
    n) repeat="$OPTARG" ;;
    s) sequences="$OPTARG" ;;
    l) replay_label="$OPTARG" ;;
    u) survey=1 ;;
    m) mods+=("$OPTARG") ;;
    *) echo "$usage" >&2; exit 2 ;;
  esac
done
shift $((OPTIND - 1))
[ $# -eq 2 ] || { echo "$usage" >&2; exit 2; }
saves="$(cd "$1" && pwd)" || exit 2
mkdir -p "$2" && out="$(cd "$2" && pwd)" || exit 2
# shellcheck source=tools/game-env.sh
. "$ROOT/tools/game-env.sh"

work="$(mktemp -d "${TMPDIR:-/tmp}/run-state-replay.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mod="$ROOT/mods/brotato-together"
folders=("$mod/src/einfluffles-BrotatoTogether" "$mod/dev/einfluffles-RunStateReplay")
zips=()
for entry in "${mods[@]}"; do
  if [ -d "$entry" ] && [ -f "$entry/manifest.json" ]; then
    folders+=("$(cd "$entry" && pwd)")
  elif [ -f "$entry" ] && [ "${entry##*.}" = zip ]; then
    zips+=("$entry")
  else
    echo "-m $entry: neither a mod folder (with a manifest.json) nor a zip" >&2
    exit 2
  fi
done
zip_folders "$work/zips" "${folders[@]}" || exit 1
for zip in "${zips[@]}"; do cp "$zip" "$work/zips/" || exit 1; done
steam_profile "$work/steam.tres" || exit 1

log="$out/godot-$replay_label.log"
name="run-state-replay-$$"
: > "$log"
# A script error in the replay's own code would leave the game running until the timeout.
(
  while sleep 2; do
    "$RUNTIME" inspect "$name" > /dev/null 2>&1 || [ ! -s "$log" ] || break
    if grep -q "Parse Error" "$log" \
      || grep -A1 "SCRIPT ERROR" "$log" | grep -q "einfluffles-RunStateReplay"; then
      echo "REPLAY: script error in the replay, stopping" >> "$log"
      "$RUNTIME" kill "$name" > /dev/null 2>&1
      break
    fi
  done
) &
watchdog=$!
"$RUNTIME" run --rm --name "$name" "${run_as[@]}" -e HOME=/tmp \
  -e REPLAY_DATA=/data -e REPLAY_OUT=/out -e REPLAY_SEQUENCES="$sequences" \
  -e REPLAY_REPEAT="$repeat" -e REPLAY_LABEL="$replay_label" -e REPLAY_SURVEY="$survey" \
  -v "$GAME:/proj${label:+:${label#,}}" --tmpfs "$empty_mods" \
  -v "$work/zips:/mods:ro$label" -v "$work/steam.tres:/proj/$STEAM_PROFILE:ro$label" \
  -v "$saves:/data:ro$label" -v "$out:/out$label" \
  brotato-modtools timeout "${REPLAY_TIMEOUT:-3600}" godot3 --path /proj --no-window \
  --mods-path=/mods > "$log" 2>&1
status=$?
kill "$watchdog" 2> /dev/null
# Script errors, without the missing Steam's at boot (tools/game-env.sh).
errors="$(without_known_artifacts "$log" | grep -A1 "SCRIPT ERROR" | grep "at: " \
  | grep -v "SteamPlatform\." | sort | uniq -c | sort -rn | head -20)"
[ -z "$errors" ] || { echo "Script errors (count, place):"; echo "$errors"; }
grep "^REPLAY: " "$log"
grep -q "^REPLAY: DONE" "$log" || { echo "FAILED (exit $status, log: $log)"; exit 1; }
echo "report: $out/report-$replay_label.md (log: $log)"
