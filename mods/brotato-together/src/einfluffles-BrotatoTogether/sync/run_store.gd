extends Reference
# Client: the run parts (sync/run_parts.gd) the host delivered, by key and id, and the run state
# they make. One for BATTLE_START, the shop and the level-up panels (mod_main.gd). Parts are read
# through sync/run_pipeline.gd (decode, expand with this side's RunGearIds).
#
# A part comes whole ({size, data}) or as a patch against a version stored here ({size, data,
# base, check, md5}, sync/run_sender.gd). A patch is applied as its body arrives (ingest), to the
# decoded value of its base, and the result's bytes must have the MD5 of the host's and the result
# hash as the host's value (RunPipeline.check). Every way it can fail (base not stored,
# patch unreadable or malformed, check failed), and a part whose entries cannot be expanded (an
# item id this game has another base for), drops the part and asks the host for it again
# (Msg.RUN_NEED), once until a whole part of that key arrives.
#
# Hot values: a player part ("p<N>") made by patches that touched only HOT's keys since the
# version state_for last built that player from sets those values on its PlayerRunData, as
# PlayerRunData.deserialize reads them, instead of deserializing the player again.
#
# Partial apply (sync/run_apply.gd): a run whose parts moved by patches since the last state_for
# is built from that state's objects; anything it does not follow falls back to the full
# deserialize (counted, logged at most every FALLBACK_LOG_MSEC, with the players such a state
# still deserialized, by reason). With verify (debug builds), every such state is compared with a
# whole deserialize (oracle, or RunApply.mismatch, and RunWarm.sharing): on a difference the whole
# one is used.

signal parts_needed(keys, full_ids)  # asked for again (also sent to the host when a client)

const ClientReport := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/client_report.gd"
)
const EffectArgs := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/effect_args.gd")
const Protocol := preload("res://mods-unpacked/einfluffles-BrotatoTogether/net/protocol.gd")
const RunDiff := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_diff.gd")
const RunGearIds := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_gear_ids.gd")
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunPartCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_part_codec.gd"
)
const RunApply := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_apply.gd")
const RunWarm := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_warm.gd")
const LOG_NAME := "einfluffles-BrotatoTogether:RunParts"
const KEEP := 2  # versions per key: a body still pending in one section while another moved on
# A player's fields PlayerRunData.deserialize reads plainly (_set_hot does as it does).
const HOT := [
	"gold",
	"current_xp",
	"current_level",
	"current_health",
	"max_health_end_of_wave",
	"meca_parts",
	"chal_recycling_current",
	"consumables_picked_up_this_run",
	"curse_locked_shop_items_pity",
	"remaining_ban_token",
	"ban_token_last_gain_wave",  # since game 1.2.0.5, moves with remaining_ban_token
]
# Fields of HOT deserialize reads without a check for the key ("remaining_ban_token" only with
# "uses_ban"): without one, the player is deserialized instead.
const HOT_NEEDED := [
	"gold", "current_xp", "current_level", "chal_recycling_current", "consumables_picked_up_this_run"
]
const HOT_CHAIN := 8  # older versions a hot version remembers
const TRAIL := 8  # patches a version remembers it was made by (RunApply follows them)
# Decoded bytes of the patches all versions held remember (their trails), a patch counted once per
# version that remembers it: a new version keeps the newest steps that fit, the older ones are
# dropped (RunApply finds no trail from them then). Real patches are about 1 KB; a buy beside a
# mutated Tumor that was not last re-sends it whole (it moves across the list, which an "e" node
# cannot express), about 22 KB late in a run. At most MAX_KEYS x (KEEP + 1)
# versions of TRAIL steps each, never more than these bytes in all (values up to 7 times that).
const MAX_TRAILS := 4 * 1024 * 1024
const FALLBACK_LOG_MSEC := 60000
const MISMATCHES := "bt_run_apply_mismatches"  # Engine meta: mismatches of every store (the tests)
# Decoded bytes of all versions held (a late run's whole state is about 1.3 MB, two versions per
# key): a part or a patched one past it is refused. Decoded values take up to about 7 times their
# bytes (empty arrays).
const MAX_HELD := 16 * 1024 * 1024
# What the entries by id of all versions held expand to (RunGearIds.expanded_size: their bases'
# bytes plus EXPANDED_ENTRY each; a patched version counts the ones it shares with its base too):
# a part past it is not expanded. An entry takes about 3 times its base's bytes plus 600 B of
# memory, so this holds about 100 MB at most; a late run weighs about 1 MB per player and version.
const MAX_EXPANDED := 32 * 1024 * 1024
const EXPANDED_ENTRY := 1024
const NEED_WAIT_MSEC := 3000  # a part asked for again and not here by then: a full resync

var misses := 0  # bodies that named a part neither stored nor delivered
var parsed := 0  # parts decompressed and decoded
var unreadable := 0  # parts that did not decode (each logged once, never decoded again)
var items_made := 0  # gear items deserialized (not kept from the last state)
var patched := 0  # patches applied
var refused := 0  # patches refused and parts not expandable (each asked for again)
var hot_set := 0  # players whose hot values were set without a deserialize
var partial := 0  # run states built by RunApply
var fallbacks := 0  # run states RunApply could not build (the full deserialize instead)
var mismatches := 0  # RunApply's states that verify found different from a whole deserialize
var players_rebuilt := 0  # players deserialized inside RunApply's states (reasons: the log line)
var last_rebuilt := ""  # why RunApply last deserialized a player inside a partial state
var last_fallback := ""  # why RunApply last could not build a state
var max_trails := MAX_TRAILS  # tests lower it
var warm := true  # RunApply sets WARM fields too (false: HOT only, as the plan's R6 brief)
var loader := RunApply.LOADER  # the run state deserializer RunApply checks (tests: an extension)
# The debug oracle deserializes the run whole again: about 100 to 200 ms per partial state late in
# a run, which timing tests on patched bodies measure too.
var verify := OS.is_debug_build()
var oracle: Object = null  # compare(partial, whole) -> differing paths; null: RunApply.mismatch
var session: Object = null  # ask_resync on a missing part, RUN_NEED (session/session.gd)
var gear_ids = RunGearIds.new()  # this side's: expands the entries by id
# key -> [{id, size, data, raw (decoded, or null), value (expanded, or null), bad (unreadable),
# hot (older ids it differs from in HOT values only), trail ([base id, patch, its decoded bytes]
# it was made by, oldest first), tree (raw's bytes in chunks, a patched version's:
# RunPipeline.patched), length, expanded (_version)}], newest first
var _parts := {}
var _ids := {}  # the ids of the last state_for
var _last_ids := {}  # the ids of the last run ingested (a run without ids names them)
var _kept := {}  # RunApply.kept_of the last state_for's run state, "common": its part c
var _aligned := {}  # player -> its items line up with its g part's, one for one
var _lookups := {}  # RunApply's indices of ItemService's lists
var _fallback_reasons := {}  # why -> count since the last log line
var _rebuilt_reasons := {}  # why a player of a partial state was deserialized -> count, as above
var _fallback_logged := -FALLBACK_LOG_MSEC
var _players := []  # its PlayerRunData objects
var _changed := []  # the players it rebuilt or set hot values on
var _gear := {}  # player -> true when its g part changed (or it is new)
var _needed := {}  # key -> msec it was asked for again (until a whole part of it comes)
var _resync_run := ""  # var2str of the ids ask_resync_once asked a resync for last
var _too_big := {}  # key -> id of a part over RunPartCodec.MAX_SIZE a run delivered
var _too_big_asked := {}  # key -> id of such a part a resync was asked for


func setup(netplay_session: Node) -> void:
	session = netplay_session
	session.transport.connect("lobby_left", self, "clear")


# ingest for a body as it arrives: a missing part is logged and the host asked for a full
# resync, unless it is a part asked for again less than NEED_WAIT_MSEC ago and wait (a section
# whose state the host resends with the part). what: the section.
func take(run, what: String, wait := true) -> bool:
	var started := OS.get_ticks_usec()
	var complete := ingest(run)
	ClientReport.mark(ClientReport.Mark.PARSE, OS.get_ticks_usec() - started)
	if complete or (wait and _waiting(run)):
		return complete
	if _too_big_again(run):
		ModLoaderLog.warning(
			(
				"The %s state names a run part over %d bytes, more than this client reads;"
				% [what, RunPartCodec.MAX_SIZE]
				+ " a resync was asked for once, no further one"
			),
			LOG_NAME
		)
		return false
	ModLoaderLog.warning(
		"The %s state names a run part this client does not have; asking for a resync" % what,
		LOG_NAME
	)
	if session != null:
		session.ask_resync()
	return false


# A full resync for a run that makes no run state (BattleRun), once per run: a resync that brings
# the same run again (readable, but no run state the game accepts) is only logged.
func ask_resync_once(ids) -> void:
	var run := var2str(ids)
	if run == _resync_run:
		ModLoaderLog.warning("The same run makes no run state again; no further resync", LOG_NAME)
		return
	_resync_run = run
	if session != null:
		session.ask_resync()


# Whether every part run names and this store lacks is one over RunPartCodec.MAX_SIZE (a resync
# brings the same bytes again) that a resync was asked for already; marks the others as asked.
func _too_big_again(run) -> bool:
	if typeof(run) != TYPE_DICTIONARY or typeof(run.get("ids")) != TYPE_DICTIONARY:
		return false
	var missing := []
	for key in run.ids:
		if _find(key, run.ids[key]).empty():
			if not RunParts.same_id(_too_big.get(key), run.ids[key]):
				return false
			missing.append(key)
	var again := not missing.empty()
	for key in missing:
		if not RunParts.same_id(_too_big_asked.get(key), run.ids[key]):
			again = false
			_keep_id(_too_big_asked, key, run.ids[key])
	return again


# ids[key] = id, at most RunPipeline.MAX_KEYS keys (emptied first when full).
static func _keep_id(ids: Dictionary, key, id) -> void:
	if not ids.has(key) and ids.size() >= RunPipeline.MAX_KEYS:
		ids.clear()
	ids[key] = id.duplicate()


func clear() -> void:
	_too_big.clear()
	_too_big_asked.clear()
	_resync_run = ""
	_parts.clear()
	_ids = {}
	_last_ids = {}
	_kept = {}
	_aligned = {}
	_lookups = {}
	_players = []
	_changed = []
	_gear = {}
	_needed.clear()
	gear_ids.clear()


# Stores the delivered parts and applies the patches; false when an id is neither stored nor
# delivered, a patch failed (asked for again), or the run is malformed. A run without ids ({}:
# unchanged) gets the last ingested ones, in place. latest: the newest body (a run ingested again
# later must not move the ids a run without ids gets).
func ingest(run, latest := true) -> bool:
	if typeof(run) != TYPE_DICTIONARY:
		return false
	if not run.has("ids") and not run.has("parts"):
		run["ids"] = _last_ids.duplicate()
		run["parts"] = {}
	var ids = run.get("ids")
	var parts = run.get("parts")
	if typeof(ids) != TYPE_DICTIONARY or typeof(parts) != TYPE_DICTIONARY or ids.empty():
		misses += 1
		return false
	if ids.size() > RunPipeline.MAX_KEYS or parts.size() > RunPipeline.MAX_KEYS:
		misses += 1
		return false
	for key in ids:
		if typeof(key) != TYPE_STRING or not _is_id(ids[key]):
			return false
	var bases = run.get("bases")
	if typeof(bases) == TYPE_DICTIONARY and bases.size() <= RunPipeline.MAX_ANNOUNCE:
		gear_ids.accept(bases)  # one that differs: its parts are asked for again on expanding
	if latest:
		_last_ids = ids.duplicate()
	var complete := true
	var asked := []
	for key in ids:
		var part = parts.get(key)
		if _over_size(part):
			_keep_id(_too_big, key, ids[key])
		if _is_part(part) and part.has("base"):
			var known := _find(key, ids[key])
			if not known.empty() and latest:
				_store(key, known)  # the version the host now has for this peer: to the front
			elif known.empty() and not _needed.has(key):
				var why := _apply_patch(key, ids[key], part, latest)
				if why != "" and latest:  # an older body's base may just be gone: no request
					_refuse(key, why)
					asked.append(key)
		elif _is_part(part) and latest:
			# Replaces a stored version of that id made by patches or with other bytes (a peer's
			# own variant has the part's id): a resync also mends what hash() could not see.
			var stored := _find(key, ids[key])
			if not stored.empty() and (stored.size == 0 or stored.data != part.data):
				_drop(key, ids[key])
			_store(key, _version(ids[key], part))
			_needed.erase(key)
		elif _is_part(part) and _find(key, ids[key]).empty():
			_store(key, _version(ids[key], part), false)
		if _find(key, ids[key]).empty():
			complete = false
	if not asked.empty():
		_ask(asked, [])
	if not complete:
		misses += 1
	return complete


# The ids of a body's run with its parts stored. A body that did not come through the stream's
# accept_state is ingested here. null when malformed.
func ids_for(run):
	if typeof(run) != TYPE_DICTIONARY:
		return null
	if not has_all(run.get("ids")):
		ingest(run, false)
	return run.get("ids")


func has_all(ids) -> bool:
	if typeof(ids) != TYPE_DICTIONARY:
		return false
	for key in ids:
		if _find(key, ids[key]).empty():
			return false
	return true


# Whether a part of ids is stored but unreadable (its bytes do not decode, or its entries are
# malformed). Unlike a missing part, a resync would not help: the host sends the same bytes again.
# A reader keeps the run state it has, as if the run had not changed.
func has_unreadable(ids) -> bool:
	if typeof(ids) != TYPE_DICTIONARY:
		return false
	for key in ids:
		var found := _find(key, ids[key])
		if not found.empty() and _raw(key, ids[key]) == null and found.bad:
			return true
	return false


# key -> the part as split() made it (null when missing or unreadable). Parts stay as read here:
# never hand them to the game's code, which writes into what it reads.
func raws(ids: Dictionary) -> Dictionary:
	var result := {}
	for key in ids:
		result[key] = _raw(key, ids[key])
	return result


# The run state of ids, deserialized ({} when a part is missing or unreadable): from the last one's
# objects where RunApply can, else the full way.
func state_for(ids) -> Dictionary:
	if typeof(ids) != TYPE_DICTIONARY:
		return {}
	if not _kept.empty() and has_all(ids):
		var made: Dictionary = RunApply.build(self, ids, HOT, HOT_NEEDED)
		if made.why == "" and verify:
			made = _verified(ids, made)
		if made.why == "":
			partial += 0 if made.get("whole", false) else 1
			_count_rebuilt([] if made.get("whole", false) else made.get("rebuilt", []))
			hot_set += made.hot
			items_made += made.get("items", 0)
			_commit(ids, made)
			return made.state
		_fell_back(made.why)
		if made.dirty:  # kept objects changed: none is kept, also if the whole way fails
			_ids = {}
			_players = []
			_kept = {}
			_aligned = {}
			return _whole(ids)
	return _full_state(ids)


# The run state of ids made the way it was before RunApply: only changed players deserialized,
# their unchanged items kept (_kept_items), HOT values set where only they moved.
func _full_state(ids: Dictionary) -> Dictionary:
	var common = _raw("c", ids.get("c"))
	if typeof(common) != TYPE_DICTIONARY:
		return {}
	var count = common.get("players_data")
	if typeof(count) != TYPE_INT and typeof(count) != TYPE_REAL:
		return {}
	if not (count >= 0 and count <= RunPipeline.MAX_PLAYERS):
		return {}
	var changed := []
	var gear := {}
	var hot := {}  # player -> its "p" part, for _set_hot
	var kept := []  # per changed player: _kept_items, or null
	var input: Dictionary = common.duplicate(true)  # the game writes into its input
	var own := {}
	for key in RunParts.OWN_PARTS:
		own[key] = _raw(key, ids.get(key))
	if not RunParts.put_back(input, own, true):
		return {}
	input["players_data"] = []
	for p in int(count):
		var p_key: String = "p%d" % p
		var g_key: String = "g%d" % p
		var same_gear: bool = (
			RunParts.same_id(ids.get(g_key), _ids.get(g_key)) and p < _players.size()
		)
		var player_gear = _raw(g_key, ids.get(g_key))
		# The game writes on the weapons of a state it was given: kept, they are checked and set.
		var kept_weapons: bool = (
			same_gear and RunWarm.weapons_match(_players[p], player_gear)
		)
		if kept_weapons and RunParts.same_id(ids.get(p_key), _ids.get(p_key)):
			continue
		var rest = _raw(p_key, ids.get(p_key))
		if kept_weapons and _hot_since(p_key, ids.get(p_key), _ids.get(p_key), rest):
			hot[p] = rest
			continue
		if rest == null or player_gear == null:
			return {}
		changed.append(p)
		gear[p] = not same_gear
		var player = RunParts.merge(rest, player_gear)
		var items = null
		if typeof(player) == TYPE_DICTIONARY:
			items = _kept_items(p, player_gear, same_gear)
		kept.append(items)
		if items != null:
			player = player.duplicate()
			player["items"] = items.raws  # only these are deserialized
		var made = player.get("items") if typeof(player) == TYPE_DICTIONARY else null
		items_made += made.size() if typeof(made) == TYPE_ARRAY else 0
		input.players_data.append(player.duplicate(true))
	var state: Dictionary = ProgressDataLoaderV3.new().deserialize_run_state(input)
	EffectArgs.settle(state, false)  # its effects came with their custom args
	var fresh = state.get("players_data")
	if typeof(fresh) != TYPE_ARRAY or fresh.size() != changed.size():
		return {}  # no run state (a player that is not one)
	for i in kept.size():
		if kept[i] != null:
			fresh[i].items = _join_items(kept[i], fresh[i].items)
	var players := []
	for p in int(count):
		var index := changed.find(p)
		players.append(fresh[index] if index >= 0 else _players[p])
		if index < 0:
			RunWarm.refresh_weapons(_players[p], _raw("g%d" % p, ids.get("g%d" % p)))
		if hot.has(p):
			_set_hot(_players[p], hot[p])
			hot_set += 1
	state["players_data"] = players
	var made := {
		"state": state, "players": players, "changed": changed + hot.keys(), "gear": gear,
		"aligned": _aligned_of(ids, players, changed),
	}
	_commit(ids, made)
	return state


# The run state of ids deserialized whole, nothing kept ({} when the game makes none).
func _whole(ids: Dictionary) -> Dictionary:
	var state := RunApply.whole_state(raws(ids))
	var players = state.get("players_data")
	if typeof(players) != TYPE_ARRAY:
		return {}
	var all := range(players.size())
	var gear := {}
	for p in all:
		gear[p] = true
	var made := {
		"state": state, "players": players, "changed": all, "gear": gear,
		"aligned": _aligned_of(ids, players, all),
	}
	_commit(ids, made)
	return state


# made (RunApply.build's shape) as what this store last built.
func _commit(ids: Dictionary, made: Dictionary) -> void:
	_ids = ids.duplicate()
	_kept = RunApply.kept_of(made.state)
	_kept["common"] = _raw("c", ids.get("c"))  # as read, never written into (RunApply diffs it)
	_players = made.players
	_changed = made.changed
	_changed.sort()
	_gear = made.gear
	_aligned = made.aligned


# made, or the whole deserialize of ids in its place when they differ (logged).
func _verified(ids: Dictionary, made: Dictionary) -> Dictionary:
	var whole := RunApply.whole_state(raws(ids))
	if whole.empty() or typeof(whole.get("players_data")) != TYPE_ARRAY:
		made.why = "the whole run state does not deserialize"
		made.dirty = true  # build changed kept objects
		return made
	var paths: Array = (
		oracle.compare(made.state, whole) if oracle != null
		else RunApply.mismatch(made.state, whole)
	)
	# Which list element is a weapon's own effect object: serialize cannot see it.
	if paths.empty() and var2bytes(RunWarm.sharing(made.state)) != var2bytes(RunWarm.sharing(whole)):
		paths = ["(effects shared with weapons)"]
	if paths.empty():
		return made
	mismatches += 1
	var all_stores: int = Engine.get_meta(MISMATCHES) if Engine.has_meta(MISMATCHES) else 0
	Engine.set_meta(MISMATCHES, all_stores + 1)
	ModLoaderLog.warning(
		"Partial run state differs from a whole deserialize (%s); using the whole one" % [paths],
		LOG_NAME
	)
	var all := range(whole.players_data.size())
	var gear := {}
	for p in all:
		gear[p] = true
	return {
		"state": whole, "players": whole.players_data, "changed": all, "gear": gear,
		"aligned": _aligned_of(ids, whole.players_data, all), "hot": 0, "why": "", "whole": true,
	}


# _aligned after a state: per player whether its items line up with its g part's (the rebuilt
# ones counted, the others as they were).
func _aligned_of(ids: Dictionary, players: Array, rebuilt: Array) -> Dictionary:
	var aligned := {}
	for p in players.size():
		if not p in rebuilt:
			aligned[p] = _aligned.get(p, false)
			continue
		var gear = _raw("g%d" % p, ids.get("g%d" % p))
		var items = gear.get("items") if typeof(gear) == TYPE_DICTIONARY else null
		aligned[p] = typeof(items) == TYPE_ARRAY and items.size() == players[p].items.size()
	return aligned


# A gear part sent whole (its patch was not under half of it).
static func _expected(why: String) -> bool:
	return why.begins_with("part g") and why.ends_with("came whole")


func _fell_back(why: String) -> void:
	fallbacks += 1
	last_fallback = why
	_count(_fallback_reasons, why)
	if not _expected(why):  # else counted, and in the next line logged
		_log_counts()


# Players RunApply deserialized inside a partial state, counted by why (its plan's reason).
func _count_rebuilt(reasons: Array) -> void:
	for why in reasons:
		players_rebuilt += 1
		last_rebuilt = why
		_count(_rebuilt_reasons, why)
	if not reasons.empty():
		_log_counts()


static func _count(counts: Dictionary, why: String) -> void:
	if counts.has(why) or counts.size() < 16:
		counts[why] = counts.get(why, 0) + 1


# One info line at most every FALLBACK_LOG_MSEC (no names): the states built the full way and the
# players deserialized inside partial ones since the last line, by reason, the most first.
func _log_counts() -> void:
	var now := OS.get_ticks_msec()
	if now - _fallback_logged < FALLBACK_LOG_MSEC:
		return
	ModLoaderLog.info(
		(
			"Run state built the full way (%d in all, %d partial): %s;"
			% [fallbacks, partial, _top(_fallback_reasons)]
			+ " players deserialized in partial states (%d in all): %s"
			% [players_rebuilt, _top(_rebuilt_reasons)]
		),
		LOG_NAME
	)
	_fallback_reasons.clear()
	_rebuilt_reasons.clear()
	_fallback_logged = now


# "why: count; ..." the largest counts first ("none" when empty).
func _top(counts: Dictionary) -> String:
	var pairs := []
	for why in counts:
		pairs.append([counts[why], why])
	pairs.sort_custom(self, "_more")
	var reasons := []
	for pair in pairs:
		reasons.append("%s: %d" % [pair[1], pair[0]])
	return "; ".join(PoolStringArray(reasons)) if not reasons.empty() else "none"


static func _more(a: Array, b: Array) -> bool:
	return a[0] > b[0]


# The patches a version of key is made by since the version from_id ([] when they are the same):
# oldest first, null when it was not made by patches from that version (whole, or too long ago).
func trail(key: String, from_id, to_id):
	if RunParts.same_id(from_id, to_id):
		return []
	var found := _find(key, to_id)
	if found.empty():
		return null
	var steps: Array = found.trail
	for i in range(steps.size() - 1, -1, -1):
		if RunParts.same_id(steps[i][0], from_id):
			var nodes := []
			for j in range(i, steps.size()):
				nodes.append(steps[j][1])
			return nodes
	return null


# state_for with the client report's marks (run parse, deserialize).
func timed_state(ids) -> Dictionary:
	var started := OS.get_ticks_usec()
	if typeof(ids) == TYPE_DICTIONARY:
		raws(ids)  # decompresses, parses and expands the parts not read yet
	ClientReport.mark(ClientReport.Mark.PARSE, OS.get_ticks_usec() - started)
	started = OS.get_ticks_usec()
	var state := state_for(ids)
	ClientReport.mark(ClientReport.Mark.DESERIALIZE, OS.get_ticks_usec() - started)
	return state


# Whether the player part of id differs from the one of old (the version the player was last
# built from) in HOT values only, and rest (its part) has what _set_hot reads.
func _hot_since(key: String, id, old, rest) -> bool:
	if typeof(rest) != TYPE_DICTIONARY or not _is_id(old):
		return false
	var found := _find(key, id)
	if found.empty() or not (old in found.hot):
		return false
	for field in HOT_NEEDED:
		if not rest.has(field):
			return false
	return not rest.has("uses_ban") or rest.has("remaining_ban_token")


# HOT's values of data (a player's part) on player, as PlayerRunData.deserialize sets them on a
# new one (reference/singletons/player_run_data.gd).
static func _set_hot(player: Object, data: Dictionary) -> void:
	player.current_health = (
		int(data.current_health) if data.has("current_health") else PlayerRunData.DEFAULT_MAX_HP
	)
	player.current_level = int(data.current_level)
	player.current_xp = data.current_xp
	player.gold = int(data.gold)
	player.meca_parts = int(data.meca_parts) if data.has("meca_parts") else 0
	player.chal_recycling_current = data.chal_recycling_current
	player.consumables_picked_up_this_run = data.consumables_picked_up_this_run
	player.curse_locked_shop_items_pity = (
		data.curse_locked_shop_items_pity if "curse_locked_shop_items_pity" in data else 0
	)
	player.max_health_end_of_wave = (
		int(data.max_health_end_of_wave) if "max_health_end_of_wave" in data else 0
	)
	player.remaining_ban_token = data.remaining_ban_token if data.has("uses_ban") else 0
	if "ban_token_last_gain_wave" in player:  # game 1.2.0.5 on
		player.ban_token_last_gain_wave = (
			int(data.ban_token_last_gain_wave) if data.has("ban_token_last_gain_wave") else -1
		)


# The item objects of p's last PlayerRunData its new items can keep: only the others are
# deserialized (late in a run most of a state's cost is ~250 items, most of them unchanged).
# An item is kept when its dictionary in the part hashes the same. {slots: per new item the
# kept object or null, raws: the dictionaries to deserialize}, null when nothing can be kept.
func _kept_items(p: int, player_gear, same_gear: bool):
	if p >= _players.size() or typeof(player_gear) != TYPE_DICTIONARY:
		return null
	var old_gear = player_gear if same_gear else _raw("g%d" % p, _ids.get("g%d" % p))
	var new_raws = player_gear.get("items")
	var old_raws = old_gear.get("items") if typeof(old_gear) == TYPE_DICTIONARY else null
	if typeof(new_raws) != TYPE_ARRAY or typeof(old_raws) != TYPE_ARRAY:
		return null
	var old_items: Array = _players[p].items
	var old_list := []
	for raw in old_raws:
		if typeof(raw) == TYPE_DICTIONARY:  # the game skips the others
			old_list.append(raw)
	if old_list.size() != old_items.size():
		return null  # an item the game left out: no longer index for index
	var pool := {}  # hash of an old item's dictionary -> its indices
	for i in old_list.size():
		if not old_items[i] is Object or old_list[i].get("my_id") != old_items[i].my_id:
			return null
		if not same_gear:
			var key := hash(old_list[i])
			if not pool.has(key):
				pool[key] = []
			pool[key].append(i)
	if same_gear:
		return {"slots": old_items.duplicate(), "raws": []}
	var slots := []
	var raws := []
	for raw in new_raws:
		if typeof(raw) != TYPE_DICTIONARY:
			continue
		var indices: Array = pool.get(hash(raw), [])
		var index: int = indices[0] if not indices.empty() else -1
		if index >= 0 and old_items[index].my_id == raw.get("my_id"):
			indices.pop_front()
			slots.append(old_items[index])
		else:
			slots.append(null)
			raws.append(raw)
	return {"slots": slots, "raws": raws}


# kept's slots filled with made, the items deserialized from its raws (one the game left out
# stays out).
static func _join_items(kept: Dictionary, made: Array) -> Array:
	var items := []
	var next := 0
	var k := 0
	for slot in kept.slots:
		if slot != null:
			items.append(slot)
			continue
		var raw = kept.raws[k]
		k += 1
		if next < made.size() and made[next].my_id == raw.get("my_id"):
			items.append(made[next])
			next += 1
	return items


func changed_players() -> Array:
	return _changed.duplicate()


func gear_changed(p: int) -> bool:
	return _gear.get(p, false)


# The patched version of key stored under id, or why it cannot be.
func _apply_patch(key: String, id: Array, part: Dictionary, latest := true) -> String:
	if not _is_id(part.get("base")):
		return "the patch has no base"
	var base := _find(key, part.base)
	if base.empty():
		return "its base %s is not stored here" % [part.base]
	var old = _read(key, base)
	if old == null:
		return "its base %s is not readable" % [part.base]
	var patch := RunPipeline.decode(part.size, part.data)
	if patch[1] != "":
		return "the patch is not readable: %s" % patch[1]
	var applied := RunDiff.try_apply(old, patch[0], RunDiff.STRICT)
	if applied[1] != "":
		return "the patch does not fit its base: %s" % applied[1]
	var keys = RunDiff.top_keys(patch[0])
	# The result's bytes in chunks: from the base's chunks, only what the patch touched is encoded.
	var tree = RunPipeline.patched(base.tree, applied[0], patch[0])
	var sum := RunPipeline.tree_sum(tree)
	var wrong := RunPipeline.check_sum(applied[0], part, sum[0])
	if wrong != "":
		return wrong
	var length: int = sum[1]
	if length > RunPartCodec.MAX_SIZE or _held() + length > MAX_HELD:
		return "the patched part (%d bytes) is over what a client holds" % length
	var hot := []
	if key.begins_with("p") and typeof(keys) == TYPE_ARRAY and _all_hot(keys):
		hot = [base.id] + base.hot
		hot.resize(int(min(hot.size(), HOT_CHAIN)))
	var version := _version(id, {"size": 0, "data": PoolByteArray()})
	version.raw = applied[0]
	version.length = length
	version.hot = hot
	version.trail = _trail_within(base.trail + [[base.id, patch[0], part.size]])
	version.tree = tree
	var size: int = gear_ids.expanded_size(key, applied[0], EXPANDED_ENTRY)
	# Else _raw expands it whole when it is read (and says why not).
	if base.value != null and _expanded_held() + size <= MAX_EXPANDED:
		var made := RunPipeline.expand_patched(key, base.value, applied[0], patch[0], gear_ids)
		version.value = made.value
		version.expanded = size if made.value != null else 0
	_store(key, version, latest)
	patched += 1
	return ""


static func _all_hot(keys: Array) -> bool:
	for field in keys:
		if not field in HOT:
			return false
	return true


# A part dropped: logged, asked for again with the next _ask.
func _refuse(key: String, why: String) -> void:
	refused += 1
	_needed[key] = OS.get_ticks_msec()
	ModLoaderLog.warning(
		"Run part %s cannot be used: %s; asking the host for it whole" % [key, why], LOG_NAME
	)


# Asks the host for keys whole and for full_ids in full.
func _ask(keys: Array, full_ids: Array) -> void:
	emit_signal("parts_needed", keys, full_ids)
	if session != null and session.is_client():
		session.send_reliable(
			session.transport.host_id, Protocol.Msg.RUN_NEED, {"keys": keys, "full": full_ids}
		)


# Whether every part run names and this store lacks was asked for again less than
# NEED_WAIT_MSEC ago (its whole part is on its way).
func _waiting(run) -> bool:
	if typeof(run) != TYPE_DICTIONARY or typeof(run.get("ids")) != TYPE_DICTIONARY:
		return false
	var now := OS.get_ticks_msec()
	var waiting := false
	for key in run.ids:
		if not _find(key, run.ids[key]).empty():
			continue
		if not _needed.has(key) or now - _needed[key] > NEED_WAIT_MSEC:
			return false
		waiting = true
	return waiting


# The part of key and id as it came (entries by id not expanded; null when missing or unreadable).
func decoded(key, id):
	var found := _find(key, id)
	return null if found.empty() else _read(key, found)


# The part of key and id as split() made it: decoded, then its entries expanded (null when missing
# or unreadable). One whose entries this game cannot expand is dropped and asked for again.
func _raw(key, id):
	var found := _find(key, id)
	if found.empty():
		return null
	if found.value != null or found.bad:
		return found.value
	var raw = _read(key, found)
	if raw == null:
		return null
	var size: int = gear_ids.expanded_size(key, raw, EXPANDED_ENTRY)
	var expanded := {
		"value": null,
		"need": [],
		"error": "the run parts held here would expand to more than %d bytes" % MAX_EXPANDED,
	}
	if _expanded_held() + size <= MAX_EXPANDED:
		expanded = RunPipeline.expand(key, raw, gear_ids)
	if not expanded.need.empty():
		_parts[key].erase(found)
		_refuse(key, "%d item ids differ from this game's (%s)" % [expanded.need.size(), key])
		_ask([key], expanded.need)
		return null
	if expanded.error != "":
		found.bad = true
		unreadable += 1
		ModLoaderLog.warning(
			(
				"Run part %s %s is not readable: %s; the run state stays as it was"
				% [key, id, expanded.error]
			),
			LOG_NAME
		)
		return null
	found.value = expanded.value
	found.expanded = size
	return found.value


# A version's value as it came (null when unreadable: logged once, never decoded again).
func _read(key, found: Dictionary):
	if found.raw == null and not found.bad:
		var decoded := [null, "the run parts held here would pass %d bytes" % MAX_HELD]
		if _held() + found.size <= MAX_HELD:
			decoded = RunPipeline.decode(found.size, found.data)
		if decoded[1] != "":
			found.bad = true
			unreadable += 1
			ModLoaderLog.warning(
				(
					"Run part %s %s is not readable: %s; the run state stays as it was"
					% [key, found.id, decoded[1]]
				),
				LOG_NAME
			)
			return null
		found.raw = decoded[0]
		found.length = found.size
		parsed += 1
	return found.raw


# Decoded bytes of the versions held (MAX_HELD).
func _held() -> int:
	var held := 0
	for key in _parts:
		for version in _parts[key]:
			held += version.length
	return held


# The newest steps of trail (at most TRAIL) whose patches fit in what max_trails leaves. _held
# does not count trails: a trail never makes a part be refused, it is dropped instead.
func _trail_within(trail: Array) -> Array:
	var room := max_trails - _trails_held()
	var first := trail.size()
	var bytes := 0
	while first > 0 and trail.size() - first < TRAIL and bytes + trail[first - 1][2] <= room:
		first -= 1
		bytes += trail[first][2]
	return [] if first == trail.size() else trail.slice(first, trail.size() - 1)


# Decoded bytes of the patches the versions held remember (MAX_TRAILS), once per version.
func _trails_held() -> int:
	var held := 0
	for key in _parts:
		for version in _parts[key]:
			for step in version.trail:
				held += step[2]
	return held


# What the entries by id of the versions held expanded to (MAX_EXPANDED).
func _expanded_held() -> int:
	var held := 0
	for key in _parts:
		for version in _parts[key]:
			held += version.expanded
	return held


func _find(key, id) -> Dictionary:
	if not _is_id(id):
		return {}
	for version in _parts.get(key, []):
		if version.id == id:
			return version
	return {}


static func _version(id: Array, part: Dictionary) -> Dictionary:
	return {
		"id": id.duplicate(),
		"size": part.size,
		"data": part.data,
		"raw": null,
		"value": null,
		"bad": false,
		"hot": [],
		"tree": null,
		"trail": [],
		"length": 0,  # bytes of raw, once decoded
		"expanded": 0,  # RunGearIds.expanded_size of raw, once expanded
	}


# Newest first; one already stored moves to the front with what it read. front false: a version of
# a run ingested again (ids_for), kept right behind the newest one (one more than KEEP until the
# next newest comes), so that it never pushes out the version the host made its patches against.
func _store(key: String, version: Dictionary, front := true) -> void:
	if not _parts.has(key) and _parts.size() >= RunPipeline.MAX_KEYS:
		return  # only a hostile host names this many: each version decodes to MAX_SIZE
	var versions: Array = _parts.get(key, [])
	var stored := _find(key, version.id)
	if stored.empty():
		stored = version
	else:
		versions.erase(stored)
	versions.insert(0 if front else int(min(1, versions.size())), stored)
	if versions.size() > (KEEP if front else KEEP + 1):
		versions.resize(KEEP if front else KEEP + 1)
	_parts[key] = versions


func _drop(key: String, id: Array) -> void:
	var found := _find(key, id)
	if not found.empty():
		_parts[key].erase(found)


static func _is_id(id) -> bool:
	return (
		typeof(id) == TYPE_ARRAY
		and id.size() == 2
		and typeof(id[0]) == TYPE_INT
		and typeof(id[1]) == TYPE_INT
	)


static func _over_size(part) -> bool:
	return (
		typeof(part) == TYPE_DICTIONARY
		and typeof(part.get("size")) == TYPE_INT
		and part.size > RunPartCodec.MAX_SIZE
	)


static func _is_part(part) -> bool:
	return (
		typeof(part) == TYPE_DICTIONARY
		and typeof(part.get("size")) == TYPE_INT
		and typeof(part.get("data")) == TYPE_RAW_ARRAY
		and part.size > 0
		and part.size <= RunPartCodec.MAX_SIZE
	)
