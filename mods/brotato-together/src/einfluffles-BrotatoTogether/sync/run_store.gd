extends Reference
# Client: the run parts (sync/run_parts.gd) the host delivered, by key and id, and the run state
# they make. One for BATTLE_START, the shop and the level-up panels (mod_main.gd). Parts are read
# through sync/run_pipeline.gd (decode, expand).

const ClientReport := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/client_report.gd"
)
const EffectArgs := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/effect_args.gd")
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const LOG_NAME := "einfluffles-BrotatoTogether:RunParts"
const MAX_UNCOMPRESSED_SIZE := 8 * 1024 * 1024  # RunStateCodec's
const KEEP := 2  # versions per key: a body still pending in one section while another moved on

var misses := 0  # bodies that named a part neither stored nor delivered
var parsed := 0  # parts decompressed and parsed
var unreadable := 0  # parts whose JSON did not parse (each logged once, never parsed again)
var items_made := 0  # gear items deserialized (not kept from the last state)
var session: Object = null  # ask_resync on a missing part (session/session.gd)
# key -> [{id, size, data, raw (parsed, or null), bad (its JSON did not parse)}], newest first
var _parts := {}
var _ids := {}  # the ids of the last state_for
var _last_ids := {}  # the ids of the last run ingested (a run without ids names them)
var _players := []  # its PlayerRunData objects
var _changed := []  # the players it rebuilt
var _gear := {}  # player -> true when its g part changed (or it is new)


func setup(netplay_session: Node) -> void:
	session = netplay_session
	session.transport.connect("lobby_left", self, "clear")


# ingest for a body as it arrives: a missing part is logged and the host asked for a full
# resync. what: the section, for the log.
func take(run, what: String) -> bool:
	if ingest(run):
		return true
	ModLoaderLog.warning(
		"The %s state names a run part this client does not have; asking for a resync" % what,
		LOG_NAME
	)
	if session != null:
		session.ask_resync()
	return false


func clear() -> void:
	_parts.clear()
	_ids = {}
	_last_ids = {}
	_players = []
	_changed = []
	_gear = {}


# Stores the delivered parts; false when an id is neither stored nor delivered (or the run
# is malformed). A run without ids ({}: unchanged) gets the last ingested ones, in place.
func ingest(run) -> bool:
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
	_last_ids = ids.duplicate()
	var complete := true
	for key in ids:
		if typeof(key) != TYPE_STRING or not _is_id(ids[key]):
			return false
		var part = parts.get(key)
		if _is_part(part):
			_store(key, ids[key], part)
		elif _find(key, ids[key]).empty():
			complete = false
	if not complete:
		misses += 1
	return complete


# The ids of a body's run with its parts stored. A body that did not come through the stream's
# accept_state is ingested here. null when malformed.
func ids_for(run):
	if typeof(run) != TYPE_DICTIONARY:
		return null
	if not has_all(run.get("ids")):
		ingest(run)
	return run.get("ids")


func has_all(ids) -> bool:
	if typeof(ids) != TYPE_DICTIONARY:
		return false
	for key in ids:
		if _find(key, ids[key]).empty():
			return false
	return true


# Whether a part of ids is stored but unreadable (its JSON does not parse). Unlike a missing
# part, a resync would not help: the host sends the same text again. A reader keeps the run
# state it has, as if the run had not changed.
func has_unreadable(ids) -> bool:
	if typeof(ids) != TYPE_DICTIONARY:
		return false
	for key in ids:
		var found := _find(key, ids[key])
		if not found.empty() and _raw(key, ids[key]) == null and found.bad:
			return true
	return false


# key -> the parsed part (null when missing or unreadable). Parts stay as parsed here: never
# hand them to the game's code, which writes into what it reads.
func raws(ids: Dictionary) -> Dictionary:
	var result := {}
	for key in ids:
		result[key] = _raw(key, ids[key])
	return result


# The run state of ids, deserialized ({} when a part is missing or unreadable).
func state_for(ids) -> Dictionary:
	if typeof(ids) != TYPE_DICTIONARY:
		return {}
	var common = _raw("c", ids.get("c"))
	if typeof(common) != TYPE_DICTIONARY:
		return {}
	var count = common.get("players_data")
	if typeof(count) != TYPE_INT and typeof(count) != TYPE_REAL:
		return {}
	var changed := []
	var gear := {}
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
		if same_gear and RunParts.same_id(ids.get(p_key), _ids.get(p_key)):
			continue
		var rest = _raw(p_key, ids.get(p_key))
		var player_gear = _raw(g_key, ids.get(g_key))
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
	state["players_data"] = players
	_ids = ids.duplicate()
	_players = players
	_changed = changed
	_gear = gear
	return state


# state_for with the client report's marks (run parse, deserialize).
func timed_state(ids) -> Dictionary:
	var started := OS.get_ticks_usec()
	if typeof(ids) == TYPE_DICTIONARY:
		raws(ids)  # decompresses and parses the parts not parsed yet
	ClientReport.mark(ClientReport.Mark.PARSE, OS.get_ticks_usec() - started)
	started = OS.get_ticks_usec()
	var state := state_for(ids)
	ClientReport.mark(ClientReport.Mark.DESERIALIZE, OS.get_ticks_usec() - started)
	return state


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


func _raw(key, id):
	var found := _find(key, id)
	if found.empty():
		return null
	if found.raw == null and not found.bad:
		var decoded := RunPipeline.decode(found.size, found.data)
		if decoded[1] != "":
			found.bad = true
			unreadable += 1
			ModLoaderLog.warning(
				(
					"Run part %s %s is not readable: %s; the run state stays as it was"
					% [key, id, decoded[1]]
				),
				LOG_NAME
			)
			return null
		found.raw = RunPipeline.expand(key, decoded[0])
		parsed += 1
	return found.raw


func _find(key, id) -> Dictionary:
	if not _is_id(id):
		return {}
	for version in _parts.get(key, []):
		if version.id == id:
			return version
	return {}


# Newest first; one already stored moves to the front with what it parsed.
func _store(key: String, id: Array, part: Dictionary) -> void:
	var versions: Array = _parts.get(key, [])
	var stored := _find(key, id)
	if stored.empty():
		stored = {
			"id": id.duplicate(), "size": part.size, "data": part.data, "raw": null, "bad": false
		}
	else:
		versions.erase(stored)
	versions.push_front(stored)
	if versions.size() > KEEP:
		versions.resize(KEEP)
	_parts[key] = versions


static func _is_id(id) -> bool:
	return (
		typeof(id) == TYPE_ARRAY
		and id.size() == 2
		and typeof(id[0]) == TYPE_INT
		and typeof(id[1]) == TYPE_INT
	)


static func _is_part(part) -> bool:
	return (
		typeof(part) == TYPE_DICTIONARY
		and typeof(part.get("size")) == TYPE_INT
		and typeof(part.get("data")) == TYPE_RAW_ARRAY
		and part.size > 0
		and part.size <= MAX_UNCOMPRESSED_SIZE
	)
