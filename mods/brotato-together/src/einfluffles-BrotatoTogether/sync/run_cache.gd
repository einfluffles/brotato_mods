extends Reference
# Host: a section's run state, serialized only when a cheap fingerprint of it changed, a check
# was forced, or SAFETY_NET_MSEC passed (serializing a late run costs tens of ms). Only a part
# (RunPipeline.split) whose hash changed is compacted (gear by id) and encoded, and only one whose
# bytes changed too is compressed and gets a new id.

const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunGearIds := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_gear_ids.gd")
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunPartCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_part_codec.gd"
)
const LOG_NAME := "einfluffles-BrotatoTogether:RunCache"
# What the fingerprint cannot see (a stat or effect written directly) is at most this late.
const SAFETY_NET_MSEC := 1000
const MISS_DEPTH := 4  # path levels the miss warning names: down to a weapon's field
const MISS_PATHS := 6  # paths the miss warning lists

var label := ""  # the screen, for the miss warning and RunSender's counters
var title := ""  # the screen as its provider names it (the log line when it closes)
# key -> RunPipeline.entry ({hash, id, size, data, bytes}) of the run state as of the last change,
# in RunPipeline.split's order, with ids (the item ids its compact form names, RunGearIds.ids_in).
# RunPipeline.value_of adds value (its bytes decoded), RunSender patches (the patches made to it).
var parts := {}
var gear_ids = null  # the RunGearIds it compacts with (null: RunPipeline.host_gear_ids())
var rev := 0  # bumped whenever an id of parts changes (but see alone_msec)
# part key -> msec: a change of only such parts bumps rev at most once per that time since the
# last bump (the shortest hold of the parts held counts). parts takes the change at once, so any
# state that goes out for another reason carries it, and the first check after the hold sends
# what is still held (unless every peer has it, _release). Empty (the default): every change
# bumps rev. Only the level-up panels hold.
var alone_msec := {}
# WeakRef to the RunSender that last offered parts (RunSender.offer; weak: it holds the cache).
# Its all_have(ids) tells a held change that every peer has already.
var sender: WeakRef = null
var serialized := 0
var packs := 0  # parts compressed
var missed := 0  # changes only a forced check or the safety net found
var last_miss := ""  # the warning of the last miss
var too_big := false  # a part or a run a client refuses was logged (once per cache)

var _screen_id := 0  # instance id of the screen parts belong to (0: none)
var _fingerprint := []
var _checked_msec := 0
var _force_frame := -1  # a check from this idle frame on, whatever the fingerprint says
var _force_expected := false  # that check expects a change: not a miss
var _bumped_msec := 0  # when rev was last bumped
var _held_msec := 0  # the hold of a held change (alone_msec) that rev does not name yet; 0: none


func _init(screen_label := "run", hold := {}) -> void:
	label = screen_label
	alone_msec = hold


# A full check at the first refresh from frames_ahead idle frames on (1: after deferred game
# code, like the shop's Buy and Steal).
func force(frames_ahead := 0) -> void:
	_force_frame = int(max(_force_frame, Engine.get_idle_frames() + frames_ahead))


# force for a change the fingerprint cannot see, made on purpose (another mod's run state
# field): what it finds is sent without counting a miss.
func force_change(frames_ahead := 0) -> void:
	force(frames_ahead)
	_force_expected = true


func clear() -> void:
	if _screen_id == 0 and parts.empty():
		return
	parts = {}
	_screen_id = 0
	_fingerprint = []
	_force_frame = -1
	_force_expected = false
	_held_msec = 0


# Returns whether rev moved (parts changed and were not held, or a held change is due). screen:
# the node the run state is shown on (another one starts over); save_args:
# ProgressData.get_run_state's arguments; extra: the caller's part of the fingerprint (ints and
# floats only).
func refresh(screen: Object, save_args := [], extra := []) -> bool:
	var fingerprint := fingerprint(save_args, extra)
	var same_screen: bool = screen.get_instance_id() == _screen_id and not parts.empty()
	var frame := Engine.get_idle_frames()
	var forced: bool = _force_frame >= 0 and frame >= _force_frame
	var now := OS.get_ticks_msec()
	var unchanged: bool = same_screen and same_values(fingerprint, _fingerprint)
	if unchanged and not forced and now - _checked_msec < SAFETY_NET_MSEC:
		return _release()  # nearly every check ends here: a held change must not wait on it
	if not same_screen:
		clear()
		_screen_id = screen.get_instance_id()
	var expected := false
	if forced:
		_force_frame = -1
		expected = _force_expected
		_force_expected = false
	_fingerprint = fingerprint
	_checked_msec = now
	var data := RunStateCodec.serialize(save_args)
	serialized += 1
	return update(data, unchanged and not expected)


# The part loop of refresh for a serialized run state (RunStateCodec.serialize), through the
# pipeline's host stages: returns whether rev moved (as refresh). unchanged: the fingerprint did not
# move (a change is then a miss, logged). The run state replay (dev mod) calls it with captured
# states.
func update(data: Dictionary, unchanged := false) -> bool:
	if gear_ids == null:
		gear_ids = RunPipeline.host_gear_ids()
	var fresh := {}
	var moved := []  # keys whose id changed, came or went
	var split := RunPipeline.split(data)
	_check_keys(split.size())
	for key in split:
		var part_hash := hash(split[key])
		var old = parts.get(key)
		if old != null and old.hash == part_hash:
			fresh[key] = old
			continue
		var part = RunPipeline.compact(key, split[key], gear_ids)
		var bytes := RunPipeline.encode(key, RunPipeline.shape(part))
		if old != null and bytes == old.bytes:
			old.hash = part_hash  # the same compact form (an int where the base has a float)
			fresh[key] = old
			continue
		fresh[key] = RunPipeline.entry(part, part_hash, bytes)
		fresh[key]["ids"] = RunGearIds.ids_in(key, part)
		_check_size(key, bytes.size(), RunPipeline.entry_count(key, part))
		packs += 1
		if old == null or old.id != fresh[key].id:
			moved.append(key)
	for key in parts:
		if not fresh.has(key):
			moved.append(key)
	var before := parts
	parts = fresh
	if moved.empty():
		return _release()
	var hold := _hold_of(moved)
	if unchanged:
		missed += 1
		last_miss = (
			"%s run state changed without a change of its fingerprint: %s; %s"
			% [
				label,
				miss_text(miss_paths(before, fresh, gear_ids)),
				"sent" if hold == 0 else "held, sent within %d ms" % hold,
			]
		)
		ModLoaderLog.warning(last_miss, LOG_NAME)
	if hold > 0:
		_held_msec = hold if _held_msec == 0 else int(min(_held_msec, hold))
		return _release()
	_bump()
	return true


func _bump() -> void:
	rev += 1
	_bumped_msec = OS.get_ticks_msec()
	_held_msec = 0  # what was held goes with this revision


# A held change whose hold has passed since the last bump bumps rev: whether it did. Not when
# every peer has it already (it went with a view change, a resync or a resend): then the hold
# only starts over, and no state goes out for it.
func _release() -> bool:
	if _held_msec == 0 or OS.get_ticks_msec() - _bumped_msec < _held_msec:
		return false
	var by = sender.get_ref() if sender != null else null
	if by != null and by.all_have(_held_ids()):
		_held_msec = 0
		_bumped_msec = OS.get_ticks_msec()
		return false
	_bump()
	return true


# {key: id} of the parts alone_msec names.
func _held_ids() -> Dictionary:
	var ids := {}
	for key in alone_msec:
		if parts.has(key):
			ids[key] = parts[key].id
	return ids


# The hold of a change of these keys: the shortest of theirs, 0 when one of them is not held.
func _hold_of(keys: Array) -> int:
	var hold := 0
	for key in keys:
		var msec: int = alone_msec.get(key, 0)
		if msec <= 0:
			return 0
		hold = msec if hold == 0 else int(min(hold, msec))
	return hold


# a == b, with a NaN equal to a NaN (a player's current_xp can be one, and NaN != NaN would make
# every check serialize). The loop only runs when == finds a difference.
static func same_values(a: Array, b: Array) -> bool:
	if a == b:
		return true
	if a.size() != b.size():
		return false
	for i in a.size():
		if typeof(a[i]) != typeof(b[i]):
			return false
		if a[i] != b[i] and not (typeof(a[i]) == TYPE_REAL and is_nan(a[i]) and is_nan(b[i])):
			return false
	return true


# A part a client refuses (over RunPartCodec.MAX_SIZE or RunPipeline.MAX_ENTRIES): logged once
# per cache.
func _check_size(key: String, size: int, entries: int) -> void:
	if too_big or (size <= RunPartCodec.MAX_SIZE and entries <= RunPipeline.MAX_ENTRIES):
		return
	too_big = true
	ModLoaderLog.error(
		(
			"Run part %s is %d bytes with %d entries, more than a client reads (%d, %d);"
			% [key, size, entries, RunPartCodec.MAX_SIZE, RunPipeline.MAX_ENTRIES]
			+ " it cannot follow this run"
		),
		LOG_NAME
	)


# More parts than a client takes (more than RunPipeline.MAX_PLAYERS players): logged once per cache.
func _check_keys(count: int) -> void:
	if too_big or count <= RunPipeline.MAX_KEYS:
		return
	too_big = true
	ModLoaderLog.error(
		(
			"The run state has %d parts, more than a client reads (%d, %d players);"
			% [count, RunPipeline.MAX_KEYS, RunPipeline.MAX_PLAYERS]
			+ " it cannot follow this run"
		),
		LOG_NAME
	)


# The paths that moved between two sets of parts ({key: RunPipeline.entry}), for the miss warning:
# entries by id expanded (gear_ids: the RunGearIds that compacted them, null: the host's).
static func miss_paths(before: Dictionary, after: Dictionary, gear_ids = null) -> Array:
	if gear_ids == null:
		gear_ids = RunPipeline.host_gear_ids()
	var old := {}
	var new := {}
	for key in after:
		var was = before.get(key)
		if was == null or was.id != after[key].id:
			new[key] = _readable(key, after[key], gear_ids)
			if was != null:
				old[key] = _readable(key, was, gear_ids)
	for key in before:
		if not after.has(key):
			old[key] = _readable(key, before[key], gear_ids)
	return RunParts.changed_paths(old, new, MISS_DEPTH)


# A part as a client decodes it, its entries by id expanded with the host's own bases.
static func _readable(key: String, entry: Dictionary, gear_ids):
	var decoded = RunPipeline.value_of(entry)
	if entry.get("ids", []).empty():
		return decoded
	gear_ids.accept(gear_ids.checks(entry.ids))
	var expanded: Dictionary = gear_ids.expand_part(key, decoded)
	return expanded.value if expanded.value != null else decoded


# "a, b, c, d, e, f, +3 more" (MISS_PATHS paths at most); "no value" when the bytes differ but
# not the hashes of what they decode to.
static func miss_text(paths: Array) -> String:
	if paths.empty():
		return "no value"
	var text := ", ".join(PoolStringArray(paths.slice(0, int(min(paths.size(), MISS_PATHS)) - 1)))
	if paths.size() > MISS_PATHS:
		text += ", +%d more" % (paths.size() - MISS_PATHS)
	return text


# The run state's bytes as encoded, all parts (uncompressed).
func byte_size() -> int:
	var size := 0
	for key in parts:
		size += parts[key].id[1]
	return size


# Every part in the wire format (RunParts header) with the base checks of the ids it names: what
# a client with nothing needs. The providers' bodies keep it although run_for replaces their run
# per peer: a body is whole on its own (tests hand it to a client), and the checks are cached.
func all() -> Dictionary:
	var run := {"ids": {}, "parts": {}}
	var named := {}
	for key in parts:
		run.ids[key] = parts[key].id
		run.parts[key] = {"size": parts[key].size, "data": parts[key].data}
		for my_id in parts[key].get("ids", []):
			named[my_id] = true
	if not named.empty():
		run["bases"] = gear_ids.checks(named.keys())
	return run


# The shared part: cheap values (ints and floats only) that every mutation of the run moves. Sizes
# and the last element stand for the item lists, so the cost does not grow with them.
# - gold (RunData.add_gold / remove_gold: buy, rerolls, recycling, ban, a crate item discarded)
# - items: add_item_triggering_stat_gain_effects pushes at the end, try_mutate_item_on_equip
#   (DLC) replaces one (recently_mutated)
# - weapons by instance (add_weapon, combine_weapon, recycle_weapon, meca_upgrade_weapon)
# - upgrades_taken (RunData.add_upgrade), banned_items, remaining_ban_token, locked items
# - wave, endless, bonus gold, retries, health, level, xp, pending mutations
# - RunData.tracked_item_effects, hashed by content (add_tracked_value): the battle goes on under
#   the level-up panels, and a pet like Bot-O-Mine counts its mines there (4 dictionaries of
#   about 93 small values)
# A stat or effect written alone (the effects' sizes stay) is left to the safety net.
# save_args: lists of [item, wave value] (the shop's offered items) go in by item instance.
static func fingerprint(save_args := [], extra := []) -> Array:
	var background = RunData.current_background
	var values := [
		RunData.players_data.size(),
		RunData.current_wave,
		RunData.is_endless_run,
		RunData.bonus_gold,
		RunData.total_bonus_gold,
		RunData.retries,
		RunData.nb_of_waves,
		RunData.current_difficulty,
		background.get_instance_id() if background is Object else 0,
		RunData.max_endless_wave_record_beaten,
		RunData.challenges_completed_this_run.size(),
		RunData.shop_effects_checked,
		RunData.locked_shop_items.size(),
		hash(RunData.tracked_item_effects),
	]
	for args in save_args:
		values.append(args.size())
		for p in args.size():
			if args[p] is Array:  # offered items: [item, wave value]
				values.append(args[p].size())
				for entry in args[p]:
					values.append(_id(entry[0]))
					values.append(entry[1])
			else:
				values.append(args[p])
	values.append_array(extra)
	var all_locked: Array = RunData.locked_shop_items
	for p in RunData.players_data.size():
		_player_values(values, RunData.players_data[p])
		var locked: Array = all_locked[p] if p < all_locked.size() else []
		values.append(locked.size())
		for entry in locked:
			values.append(_id(entry[0]))
			values.append(entry[1])
	return values


static func _player_values(values: Array, data) -> void:
	values.append_array(
		[
			data.get_instance_id(),
			_id(data.current_character),
			data.gold,
			data.meca_parts,
			data.current_health,
			data.max_health_end_of_wave,
			data.current_level,
			data.current_xp,
			data.pending_mutations,
			data.remaining_ban_token,
			data.uses_ban,
			data.chal_recycling_current,
			data.consumables_picked_up_this_run,
			data.curse_locked_shop_items_pity,
			data.items.size(),
			_id(data.items.back()) if not data.items.empty() else 0,
			data.banned_items.size(),
			data.upgrades_taken.size(),
			data.appearances.size(),
			data.recently_mutated.size(),
			data.extra_selected_weapons.size(),
			data.active_set_effects.size(),
			data.unique_effects.size(),
			data.additional_weapon_effects.size(),
			data.tier_iv_weapon_effects.size(),
			data.tier_i_weapon_effects.size(),
			data.effects.size(),
			data.weapons.size(),
		]
	)
	for weapon in data.weapons:
		values.append(_id(weapon))


static func _id(object) -> int:
	return object.get_instance_id() if object is Object else 0
