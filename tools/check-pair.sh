#!/usr/bin/env bash
# Pair tests: brotato:together's local-play scenarios with a host and one or more clients as
# headless game processes, linked as in tools\play-local.ps1's windows: the dev mod
# mods/brotato-together/dev/einfluffles-TogetherLocal puts its Steam emulator under the mod's
# unchanged transport and connects the games over TCP on 127.0.0.1 (inside the container).
# One container per scenario, at most PAIR_JOBS at once.
#
# The game is reference/ (or tools/check.sh's copy of it, tools/game-env.sh) with its
# project.godot replaced, in the container only, by one without the feature "steam": the game's
# local build. Each process gets its own HOME and XDG_DATA_HOME (its user folder is
# /pair/<name>/data/Brotato, not $HOME/.local/share/Brotato), the dev mod's BT_LOCAL_* variables
# and BT_LOCAL_SCENARIO: it runs its part of the scenario (scenarios.gd, in step with the other
# games: scenario_runner.gd), prints "PAIR-TESTS: PASS" or "PAIR-TESTS: FAIL <why>" and closes.
# The dev mod's refusal rules hold as in a window: stock Godot has no Steam singleton, the copy
# has no feature "steam", the user folder lies under BT_LOCAL_DIR. The clients join through the
# launch option "+connect_lobby <the host's first lobby>", as in a window.
#
# A scenario's launch settings come from scenarios.gd's LAUNCH, as for tools\play-local.ps1:
# clients (games client1..N), host_dlcs / client_dlcs (BT_LOCAL_DLCS), no_join (no autohost, no
# +connect_lobby) and client_ref / host_ref: that side runs brotato:together of a git ref
# (last_release: the newest tag brotato-together/* whose protocol, net/protocol.gd's VERSION, is
# not this worktree's; with none such the scenario is skipped with a warning, not failed). Its src/
# comes from git archive into the run's folder and is mounted, with this worktree's dev mod, over
# a second mount of the same game at /proj-ref; nothing is copied. with=mods/<folder>[,...]: this
# worktree's build loads those mods too (their src/, packaged or not as brotato:together; not with
# another build's side), and each game must log their translations as well.
#
# A scenario passes when every game prints PASS within PAIR_TIMEOUT, without a script error in mod
# code. On a failure every log's relevant lines are printed; the folders are kept. The games'
# containers have no network (--network none): the wire runs on the container's own loopback.
#
# The mods come as players get them (packaged, the default): brotato:together as the zip
# tools/package.sh builds, the dev mod and a ref's src/ zipped the same way (into the run's folder,
# never by package.sh), loaded by the Mod Loader from a folder of zips (--mods-path; the local
# build's Mod Loader takes no Workshop items) instead of folders in mods-unpacked/. A file in a zip
# reads differently from one in a folder (docs/testing.md). -u mounts the folders instead.
# Every game of this worktree's build must also log "Init (<n> translated texts)" with n > 0 and
# show the mod's texts in its lobby frame (scenario_steps.gd's texts_check), not their keys.
#
# Usage: tools/check-pair.sh [-q] [-u] [scenario ...]   (default: every one in scenarios.gd's HEADLESS)
#        tools/check-pair.sh --last-release        prints the tag last_release names, or nothing
#   -q  print the summary lines only
#   -u  unpacked: the mods' folders in mods-unpacked/, not zips
# Environment:
#   CONTAINER, MOD_CHECK_CACHE, MOD_CHECK_RESYNC   as for tools/check.sh
#   PAIR_JOBS     scenarios at once (default 4)
#   PAIR_TIMEOUT  seconds a scenario's games may run (default 420)
#   PAIR_BREAK    token: the clients get another wire token than the host, so their handshake
#                 fails and every scenario must fail (a check of this script)
#   PAIR_KEEP     1: keep the folders of passed scenarios too
#   PAIR_DIR      where the scenario folders go (default: a new folder under TMPDIR)
#   PAIR_CLIENT_REF, PAIR_HOST_REF   a git ref for the scenarios whose LAUNCH names another build:
#                 the clients' (or the host's) build instead of the scenario's own
set -uo pipefail

FIRST_LOBBY=$(((1 << 55) + (1 << 8) + 1))  # steam_emulator.gd: the host's (number 1) first lobby

# --- In the container: one scenario's games ---
# PAIR_CLIENTS, PAIR_HOST_DLCS, PAIR_CLIENT_DLCS, PAIR_NO_JOIN, PAIR_REF_SIDE, PAIR_REF_LABEL: the
# scenario's launch settings (set by the outside part).
if [ "${1:-}" = --inside ]; then
  scenario="$2"
  ulimit -c 0  # a crash leaves no core file
  hex() { head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
  port=$((20000 + RANDOM % 20000))
  token="$(hex)"
  run="$scenario-$(hex | head -c 8)"
  names=(host)
  for ((c = 1; c <= ${PAIR_CLIENTS:-1}; c++)); do names+=("client$c"); done
  pids=()
  for i in "${!names[@]}"; do
    name="${names[$i]}"
    dir="/pair/$name"
    mkdir -p "$dir/home" "$dir/data"
    role=host
    args=()
    env_more=()
    [ "${PAIR_NO_JOIN:-0}" = 1 ] || env_more=(BT_LOCAL_AUTOHOST=1)
    instance_token="$token"
    dlcs="${PAIR_HOST_DLCS:-}"
    if [ "$i" -gt 0 ]; then
      role=client
      env_more=()
      [ "${PAIR_NO_JOIN:-0}" = 1 ] || args=(+connect_lobby "$FIRST_LOBBY")
      [ "${PAIR_BREAK:-}" = token ] && instance_token="$(hex)"
      dlcs="${PAIR_CLIENT_DLCS:-}"
    fi
    project=/proj
    mods=/mods
    if [ "${PAIR_REF_SIDE:-}" = "$role" ]; then
      project=/proj-ref
      mods=/mods-ref
      env_more+=(BT_LOCAL_REF="$PAIR_REF_LABEL")
    fi
    [ "${PAIR_PACKAGED:-0}" = 1 ] && args=(--mods-path="$mods" "${args[@]}")
    [ -z "$dlcs" ] || env_more+=(BT_LOCAL_DLCS="$dlcs")
    env HOME="$dir/home" XDG_DATA_HOME="$dir/data" BT_LOCAL_ROLE="$role" BT_LOCAL_ID="$((i + 1))" \
      BT_LOCAL_NAME="$([ "$i" = 0 ] && echo Host || echo "Client $i")" BT_LOCAL_PORT="$port" \
      BT_LOCAL_TOKEN="$instance_token" BT_LOCAL_DIR="$dir" BT_LOCAL_PROFILE=lan \
      BT_LOCAL_SCENARIO="$scenario" BT_LOCAL_RUN="$run" BT_LOCAL_PEERS="$(IFS=,; echo "${names[*]}")" \
      "${env_more[@]}" timeout "${PAIR_TIMEOUT:-420}" godot3 --path "$project" --no-window "${args[@]}" \
      > "$dir/stdout.log" 2>&1 &
    pids+=($!)
  done
  wait "${pids[@]}"
  exit 0
fi

# --- Outside: the containers and the report ---
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MOD="$ROOT/mods/brotato-together"
SCENARIOS_GD="$MOD/dev/einfluffles-TogetherLocal/scenarios.gd"
PROTOCOL_GD=mods/brotato-together/src/einfluffles-BrotatoTogether/net/protocol.gd

# git for this checkout. A Windows worktree's .git names a Windows path that WSL's git cannot
# follow: then Git for Windows, through WSL's interop. The interop forwards stdin to a Windows
# process and drains it, so git.exe gets none (in a loop over read it would eat the loop's input).
git_here() {
  if git -C "$ROOT" rev-parse --git-dir > /dev/null 2>&1; then
    git -C "$ROOT" "$@"
  else
    (cd "$ROOT" && git.exe "$@" < /dev/null)
  fi
}

# brotato:together's protocol (net/protocol.gd: "const VERSION := <n>") in a git ref, or in this
# worktree without one; nothing when the file or the line is missing; false when git fails.
protocol_of() {
  local listed
  if [ -n "${1:-}" ]; then
    listed="$(git_here ls-tree --name-only "$1" -- "$PROTOCOL_GD")" || return 1
    [ -n "$listed" ] || return 0
    git_here show "$1:$PROTOCOL_GD" || return 1
  else
    cat "$ROOT/$PROTOCOL_GD"
  fi | tr -d '\r' | sed -n 's/^const VERSION := \([0-9][0-9]*\).*/\1/p' | head -1
}

# last_release: the newest tag brotato-together/* whose protocol is not this worktree's. The
# lobby's tag names mod and protocol, so only a build of another protocol is turned away (right
# after a release the newest tag has this worktree's). Nothing when there is no such tag.
last_release() {
  local own tags tag theirs
  own="$(protocol_of)"
  [ -n "$own" ] || { echo "no const VERSION in $PROTOCOL_GD" >&2; return 1; }
  tags="$(git_here for-each-ref --sort=-creatordate --format='%(refname:short)' \
    'refs/tags/brotato-together/*')" || { echo "git for-each-ref failed" >&2; return 1; }
  # An array, not a loop over read: nothing in the loop can eat the list.
  mapfile -t tags < <(printf '%s\n' "$tags" | tr -d '\r')
  for tag in "${tags[@]}"; do
    [ -n "$tag" ] || continue
    theirs="$(protocol_of "$tag")" || { echo "cannot read $PROTOCOL_GD of $tag" >&2; return 1; }
    if [ -n "$theirs" ] && [ "$theirs" != "$own" ]; then
      echo "$tag"
      return 0
    fi
  done
}

if [ "${1:-}" = --last-release ]; then
  last_release
  exit
fi

[ -f "$ROOT/reference/project.godot" ] || { echo "reference/ missing: decompile the game first (docs/game-code.md)" >&2; exit 1; }

quiet=0
packaged=1
while getopts "qu" opt; do
  case "$opt" in
    q) quiet=1 ;;
    u) packaged=0 ;;
    *) echo "Usage: tools/check-pair.sh [-q] [-u] [scenario ...]" >&2; exit 2 ;;
  esac
done
shift $((OPTIND - 1))

# A list constant of scenarios.gd ("const NAMES := [" up to "]"), one name per line.
gd_list() { sed -n "/^const $1 := \[/,/\]/p" "$SCENARIOS_GD" | grep -o '"[a-z_]*"' | tr -d '"'; }
mapfile -t known < <(gd_list NAMES)
if [ $# -gt 0 ]; then scenarios=("$@"); else mapfile -t scenarios < <(gd_list HEADLESS); fi
[ ${#scenarios[@]} -gt 0 ] || { echo "no scenarios found in $SCENARIOS_GD" >&2; exit 2; }
for scenario in "${scenarios[@]}"; do
  case " ${known[*]} " in *" $scenario "*) ;; *) echo "no scenario '$scenario' (one of ${known[*]})" >&2; exit 2 ;; esac
done

# shellcheck source=tools/game-env.sh
. "$ROOT/tools/game-env.sh"

work="${PAIR_DIR:-$(mktemp -d "${TMPDIR:-/tmp}/check-pair.XXXXXX")}"
mkdir -p "$work"
# The local build's project.godot: the Steam build's line removed, the user folder as assumed.
project="$work/project.godot"
grep -v -x '_custom_features="steam"' "$ROOT/reference/project.godot" > "$project"
removed=$(($(wc -l < "$ROOT/reference/project.godot") - $(wc -l < "$project")))
[ "$removed" = 1 ] || { echo "project.godot has no line _custom_features=\"steam\"" >&2; exit 1; }
for needed in 'config/name="Brotato"' 'config/use_custom_user_dir=true'; do
  grep -q -x -F "$needed" "$project" || { echo "project.godot lacks $needed: the user folder is unknown" >&2; exit 1; }
done

mounts=(-v "$project:/proj/project.godot:ro$label")
dev_dirs=()
for dir in "$MOD"/dev/*/; do [ -d "$dir" ] && dev_dirs+=("${dir%/}"); done
if [ "$packaged" = 1 ]; then
  # /mods: package.sh's zip of brotato:together and the dev mod's zip(s).
  rm -rf "$work/zips" && mkdir -p "$work/zips/main"
  package_zips "$work/zips" || exit 1
  for dir in "$MOD"/src/*/; do
    cp "$(src_zip "$work/zips" "$dir")" "$work/zips/main/$(basename "$dir").zip" || exit 1
  done
  zip_folders "$work/zips/dev" "${dev_dirs[@]}" || exit 1
  cp "$work/zips/dev/"*.zip "$work/zips/main/"
  mounts+=("${PACKAGED_ENV[@]}")
else
  for dir in "$MOD"/src/*/ "${dev_dirs[@]}"; do
    mounts+=(-v "${dir%/}:/proj/mods-unpacked/$(basename "$dir"):ro$label")
  done
fi
mounts+=(-v "$ROOT/tools/check-pair.sh:/pair-tool/check-pair.sh:ro$label")

# A scenario's LAUNCH settings in scenarios.gd ("<name>": "key=value ..."), one per line.
launch_of() {
  sed -n '/^const LAUNCH := {/,/^}/p' "$SCENARIOS_GD" \
    | sed -n "s/^[[:space:]]*\"$1\": \"\([^\"]*\)\".*/\1/p" | tr ' ' '\n' | grep -v '^$' || true
}

# brotato:together's src/ of a git ref (last_release: see last_release) in $work/refs/<commit>:
# sets ref_label and ref_dir. Returns 3 (and sets skip_why) when last_release names no tag;
# <variable>: the one that would name a ref instead (PAIR_CLIENT_REF, PAIR_HOST_REF).
prepare_ref() {
  local ref="$1" variable="$2" commit
  if [ "$ref" = last_release ]; then
    ref="$(last_release)" || return 1
    if [ -z "$ref" ]; then
      skip_why="no tag brotato-together/* has another protocol than this worktree's"
      skip_why+=" (p$(protocol_of)); to run it: $variable=<ref of another protocol>"
      return 3
    fi
  fi
  commit="$(git_here rev-parse --verify -q "$ref^{commit}" | tr -d '\r')"
  [ -n "$commit" ] || { echo "no commit for the ref '$ref'" >&2; return 1; }
  ref_label="$ref (${commit:0:12})"
  ref_dir="$work/refs/${commit:0:12}"
  [ -f "$ref_dir/.complete" ] && return 0
  rm -rf "$ref_dir" && mkdir -p "$ref_dir"
  git_here archive --format=tar "$commit" mods/brotato-together/src | tar -x -C "$ref_dir" \
    || { echo "git archive of $ref failed" >&2; return 1; }
  echo "$ref $commit" > "$ref_dir/.complete"
}

# A scenario's with= (more mods of this worktree): their src/ mod folders in with_dirs_of, one per
# line, and when packaged a folder of zips, /mods' and theirs, in mods_dir_of.
prepare_with() {
  local scenario="$1" folder dir folders=() dirs=() zips
  IFS=',' read -r -a folders <<< "${with_of[$scenario]}"
  for folder in "${folders[@]}"; do
    folder="${folder%/}"
    if [ "$folder" = mods/brotato-together ] || ! compgen -G "$ROOT/$folder/src/*/" > /dev/null; then
      echo "scenarios.gd LAUNCH of $scenario: with names no other mod folder with src/ ('$folder')" >&2
      return 1
    fi
    for dir in "$ROOT/$folder"/src/*/; do dirs+=("${dir%/}"); done
  done
  with_dirs_of[$scenario]="$(printf '%s\n' "${dirs[@]}")"
  [ "$packaged" = 1 ] || return 0
  zips="$work/zips/with-$scenario"
  rm -rf "$zips" && cp -r "$work/zips/main" "$zips" || return 1
  for dir in "${dirs[@]}"; do
    cp "$(src_zip "$work/zips" "$dir")" "$zips/$(basename "$dir").zip" || return 1
  done
  mods_dir_of[$scenario]="$zips"
}

# The mod ids of a scenario's with= mods, one per line.
with_ids() {
  local dir
  while IFS= read -r dir; do
    [ -z "$dir" ] || basename "$dir"
  done <<< "${with_dirs_of[$1]:-}"
}

# Each scenario's launch settings, before any container starts (the refs are unpacked once).
declare -A clients_of host_dlcs_of client_dlcs_of no_join_of ref_side_of ref_label_of ref_dir_of
declare -A with_of with_dirs_of mods_dir_of
declare -A skipped_why  # scenario -> why it does not run (a warning, not a failure)
declare -A ref_zipped  # ref folder -> 1 once its zips are built (packaged)
for scenario in "${scenarios[@]}"; do
  side="" ref=""
  while IFS='=' read -r key value; do
    case "$key" in
      clients) clients_of[$scenario]="$value" ;;
      host_dlcs) host_dlcs_of[$scenario]="$value" ;;
      client_dlcs) client_dlcs_of[$scenario]="$value" ;;
      no_join) no_join_of[$scenario]="$value" ;;
      client_ref | host_ref) side="${key%_ref}" ref="$value" ;;
      with) with_of[$scenario]="$value" ;;
      *) echo "scenarios.gd LAUNCH of $scenario: unknown setting '$key'" >&2; exit 2 ;;
    esac
  done < <(launch_of "$scenario")
  if [ -n "${with_of[$scenario]:-}" ]; then
    [ -z "$side" ] || { echo "scenarios.gd LAUNCH of $scenario: with and a ref together" >&2; exit 2; }
    prepare_with "$scenario" || exit 1
  fi
  [ -n "$side" ] || continue
  if [ -n "${PAIR_HOST_REF:-}" ]; then
    side=host ref="$PAIR_HOST_REF"
  elif [ -n "${PAIR_CLIENT_REF:-}" ]; then
    side=client ref="$PAIR_CLIENT_REF"
  fi
  prepare_ref "$ref" "PAIR_${side^^}_REF"
  case $? in
    0) ;;
    3) skipped_why[$scenario]="$skip_why"; continue ;;
    *) exit 1 ;;
  esac
  if [ "$packaged" = 1 ] && [ -z "${ref_zipped[$ref_dir]:-}" ]; then
    # /mods-ref: the ref's brotato:together and this worktree's dev mod, as zips.
    rm -rf "$ref_dir/zips"
    zip_folders "$ref_dir/zips" "$ref_dir"/mods/brotato-together/src/*/ || exit 1
    cp "$work/zips/dev/"*.zip "$ref_dir/zips/" || exit 1
    ref_zipped[$ref_dir]=1
  fi
  ref_side_of[$scenario]="$side"
  ref_label_of[$scenario]="$ref_label"
  ref_dir_of[$scenario]="$ref_dir"
done

cleanup_done=0
cleanup() {
  [ "$cleanup_done" = 1 ] && return
  local scenario
  for scenario in "${scenarios[@]}"; do
    "$RUNTIME" rm -f "brotato-pair-$$-$scenario" > /dev/null 2>&1 || true
  done
}
trap cleanup EXIT
trap 'exit 130' INT TERM

start_scenario() {
  local scenario="$1" dir="$work/$1" name="brotato-pair-$$-$1" clients="${clients_of[$1]:-1}" c mod
  rm -rf "$dir" && mkdir -p "$dir"
  date +%s > "$dir/started"
  { echo host; for ((c = 1; c <= clients; c++)); do echo "client$c"; done; } > "$dir/names"
  local more=()
  if [ "$packaged" = 1 ]; then
    more=(-v "${mods_dir_of[$1]:-$work/zips/main}:/mods:ro$label")
  else
    while IFS= read -r mod; do
      [ -z "$mod" ] || more+=(-v "$mod:/proj/mods-unpacked/$(basename "$mod"):ro$label")
    done <<< "${with_dirs_of[$1]:-}"
  fi
  # The other build's side: the same game a second time, with that build's mods.
  if [ -n "${ref_side_of[$1]:-}" ]; then
    more+=(-v "$GAME:/proj-ref${label:+:${label#,}}" --tmpfs "/proj-ref${empty_mods#/proj}")
    more+=(-v "$project:/proj-ref/project.godot:ro$label")
    if [ "$packaged" = 1 ]; then
      more+=(-v "${ref_dir_of[$1]}/zips:/mods-ref:ro$label")
    else
      for mod in "${ref_dir_of[$1]}"/mods/brotato-together/src/*/ "${dev_dirs[@]}"; do
        [ -d "$mod" ] && more+=(-v "${mod%/}:/proj-ref/mods-unpacked/$(basename "$mod"):ro$label")
      done
    fi
  fi
  "$RUNTIME" run --rm --name "$name" --network none "${run_as[@]}" -e HOME=/tmp \
    -e PAIR_TIMEOUT="${PAIR_TIMEOUT:-420}" -e PAIR_BREAK="${PAIR_BREAK:-}" -e PAIR_PACKAGED="$packaged" \
    -e PAIR_CLIENTS="$clients" -e PAIR_HOST_DLCS="${host_dlcs_of[$1]:-}" \
    -e PAIR_CLIENT_DLCS="${client_dlcs_of[$1]:-}" -e PAIR_NO_JOIN="${no_join_of[$1]:-0}" \
    -e PAIR_REF_SIDE="${ref_side_of[$1]:-}" -e PAIR_REF_LABEL="${ref_label_of[$1]:-}" \
    -v "$GAME:/proj${label:+:${label#,}}" --tmpfs "$empty_mods" "${mounts[@]}" "${more[@]}" \
    -v "$dir:/pair${label:+:${label#,}}" brotato-modtools bash /pair-tool/check-pair.sh --inside "$scenario" \
    > "$dir/container.log" 2>&1
  date +%s > "$dir/ended"
}

# Script errors in mod code (as tools/check.sh's report): nothing when there are none.
own_errors() {
  own_script_errors "$1"  # tools/game-env.sh
}

# Engine errors that always mean a script bug, from the scenario's start (as tools/check.sh's).
engine_errors() {
  awk '/^PAIR-TESTS: START/{f=1} f' "$1" \
    | grep -E "^ERROR: (The object does not have any 'meta' values|Index p_index = .* is out of bounds \(data\.children|\(?Node not found: |Parameter \"p_node\" is null)" \
    | sort -u || true
}

# A crash after the game's verdict, while it closes (Godot's crash handler, signal 11 included):
# its first line, or nothing. A crash before the verdict leaves none and fails anyway. Such a
# crash was the mod's: Engine metas holding script objects outlived GDScript (mod_main.gd's
# _notification frees them), so it fails the scenario like any other.
closing_crash() {
  awk '/^PAIR-TESTS: (PASS|FAIL)/{f=1} f' "$1"     | grep -m1 -E "^handle_crash|Program crashed|SIGSEGV|[Ss]ignal 11" || true
}

# Translations of this worktree's brotato:together (and with= mods) that did not load in a game of
# the scenario (tools/game-env.sh): nothing when they did, or when the game runs a ref's build.
untranslated() {
  local role=host ids
  [ "$2" = host ] || role=client
  [ "${ref_side_of[$1]:-}" = "$role" ] && return 0
  mapfile -t ids < <(with_ids "$1")
  translations_unloaded "$work/$1/$2/stdout.log" einfluffles-BrotatoTogether "${ids[@]}"
}

# Prints a scenario's result; true when it passed.
report() {
  local scenario="$1" dir="$work/$1" passed=1 checks=0 took name log count errors best="" names mods
  mapfile -t names < "$dir/names"
  mods="TogetherLocal|BrotatoTogether$(with_ids "$1" | sed 's/^/|/' | tr -d '\n')"
  took=$(($(cat "$dir/ended") - $(cat "$dir/started")))
  for name in "${names[@]}"; do
    log="$dir/$name/stdout.log"
    [ -f "$log" ] || { passed=0; continue; }
    grep -q "^PAIR-TESTS: PASS" "$log" || passed=0
    [ -z "$(own_errors "$log")$(engine_errors "$log")$(untranslated "$scenario" "$name")" ] || passed=0
    [ -z "$(closing_crash "$log")" ] || passed=0
    count=$(grep -c "^  ok   " "$log")
    if [ "$count" -gt "$checks" ] || [ -z "$best" ]; then checks=$count; best="$log"; fi
  done
  if [ "$passed" = 1 ]; then
    echo "== $scenario: passed ($checks checks, ${took} s)"
    [ "$quiet" = 1 ] || grep "^  ok   " "$best"
    return 0
  fi
  echo "== $scenario: FAILED (${took} s; folder: $dir)"
  for name in "${names[@]}"; do
    log="$dir/$name/stdout.log"
    echo "-- $name ($log)"
    if [ ! -f "$log" ]; then
      echo "   no log; the container's output:"
      tail -20 "$dir/container.log"
      continue
    fi
    grep -E "^(PAIR-TESTS|step )|^  [^ \"]" "$log" | grep -v "^  ok   " | tail -40
    grep -q "^PAIR-TESTS: \(PASS\|FAIL\)" "$log" || echo "   no PAIR-TESTS verdict (timed out or crashed)"
    errors="$(own_errors "$log")"
    [ -z "$errors" ] || { echo "   script errors in mod code:"; echo "$errors"; }
    errors="$(engine_errors "$log")"
    [ -z "$errors" ] || { echo "   engine errors during the scenario:"; echo "$errors"; }
    errors="$(untranslated "$scenario" "$name")"
    [ -z "$errors" ] || { echo "   translations not loaded:"; echo "$errors"; }
    errors="$(closing_crash "$log")"
    [ -z "$errors" ] || echo "   crashed while closing, after its verdict: $errors"
    grep -E "(WARNING|ERROR).*($mods)" "$log" | tail -12 | sed 's/^/   /'
  done
  return 1
}

echo "pair tests: ${scenarios[*]} (in $work)"
started=$(date +%s)
jobs_max="${PAIR_JOBS:-4}"
running=0
for scenario in "${scenarios[@]}"; do
  [ -z "${skipped_why[$scenario]:-}" ] || continue
  if [ "$running" -ge "$jobs_max" ]; then
    wait -n
    running=$((running - 1))
  fi
  start_scenario "$scenario" &
  running=$((running + 1))
done
wait
cleanup_done=1  # every container has ended (--rm)

failed=0
skipped=0
for scenario in "${scenarios[@]}"; do
  if [ -n "${skipped_why[$scenario]:-}" ]; then
    echo "== $scenario: skipped"
    echo "  warning: ${skipped_why[$scenario]}"
    skipped=$((skipped + 1))
  elif report "$scenario"; then
    [ "${PAIR_KEEP:-0}" = 1 ] || rm -rf "${work:?}/$scenario"
  else
    failed=$((failed + 1))
  fi
done
took=$(($(date +%s) - started))
ran=$((${#scenarios[@]} - skipped))
skip_note=""
[ "$skipped" = 0 ] || skip_note=", $skipped skipped"
# The skips again after the last line, on stderr: a "| tail -1" still shows them.
skip_warnings() {
  for scenario in "${scenarios[@]}"; do
    [ -z "${skipped_why[$scenario]:-}" ] || echo "warning: $scenario skipped: ${skipped_why[$scenario]}" >&2
  done
}
if [ "$failed" -gt 0 ]; then
  echo "FAILED ($failed of $ran scenarios$skip_note, ${took} s)"
  skip_warnings
  exit 1
fi
[ "${PAIR_KEEP:-0}" = 1 ] || [ -n "${PAIR_DIR:-}" ] || rm -rf "$work"
echo "passed ($ran scenarios$skip_note, ${took} s)"
skip_warnings
