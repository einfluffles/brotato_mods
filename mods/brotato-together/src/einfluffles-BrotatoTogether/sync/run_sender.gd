extends Reference
# Host: per peer, the run parts (sync/run_parts.gd) it was last sent, so that a body carries only
# what that peer lacks. One for BATTLE_START, the shop and the level-up panels (mod_main.gd): a
# part a peer has from one of them is not sent again by another.
#
# A part the peer has another version of goes as a patch (RunDiff, STRICT) from the version it
# has to the new one, both as the client decodes their bytes, when the patch's bytes are under half
# the part's; else whole (RunPipeline.patch). A patch names the id of its base and carries hash()
# of the new value and MD5 of its bytes, which the client checks after applying it with the bytes
# of the result against the part's id (RunPipeline.check). Gear and shop entries travel by id
# (RunCache compacts them): the base check of an id goes to a peer once, with the first part that
# names it, at most RunPipeline.MAX_ANNOUNCE per run (the rest go to that peer in full), and an id
# the peer asked for in full (its game has another base) is sent to it in full from then on.
#
# What a peer has is what it was sent: run_for builds a body's run, commit records it right after
# the body went out (StateStream's state_sent). A body built and not sent (held by Steam's queue,
# message_for) is never recorded, so the next one is made against what the peer has. A peer that
# could not apply a patch, or expand a part, asks for it again (Msg.RUN_NEED): its record of that
# part is forgotten, so the next body sends it whole, and the shop or panels resend their state;
# with neither showing (a BATTLE_START it could not use) the peer gets a full resync.

const Protocol := preload("res://mods-unpacked/einfluffles-BrotatoTogether/net/protocol.gd")
const RunDiff := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_diff.gd")
const RunGearIds := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_gear_ids.gd")
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const StateStream := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/state_stream.gd"
)
const LOG_NAME := "einfluffles-BrotatoTogether:RunParts"
const MAX_NEED_KEYS := 64  # keys in one RUN_NEED
const MAX_ID_LENGTH := 128  # characters of an item id a peer asks for in full
const NEED_LOG_MSEC := 10000  # one RUN_NEED warning per peer in this time

# screen label -> {states, run_states, run_bytes, view_bytes, largest, largest_of (its parts as
# text), patches, parts {key: count}}
var stats := {}
var needs := 0  # parts peers asked for again
var gear_ids = null  # the host's RunGearIds (RunPipeline.host_gear_ids())
var _session: Object = null
var _stream: Object = null  # StateStream: resends the shop or panels to a peer that asked
var _cache = null  # the RunCache whose parts run_for offers
# steam_id -> {key: form it has}. A form is a RunCache entry, or the peer's variant of one
# (_form), with value (its bytes decoded, once a patch needs it) and patches (made to it).
var _sent := {}
var _announced := {}  # steam_id -> {my_id: true}: base checks it was sent
var _full := {}  # steam_id -> {my_id: true}: ids it gets in full
var _variants := {}  # steam_id -> {key: [entry, size of its full ids, form]}
var _offers := {}  # steam_id -> what its last run_for offered (run_for has the fields)
var _forgotten := {}  # steam_id -> idle frame of its last forget
var _serial := 0  # the next form's serial (_patch)
var _need_logs := {}  # steam_id -> [msec of its last RUN_NEED warning, requests since unlogged]
var _form_failed := false  # the host's own expansion failed once (logged once)
# steam_id -> {key: true}: parts it asked for again after a patch (no ids in full), sent whole
# until a screen closes: a part that holds an Object never decodes to the host's bytes, so each
# patch of it would cost a refusal, a RUN_NEED and the whole part anyway.
var _whole := {}


func _init() -> void:
	gear_ids = RunPipeline.host_gear_ids()


func setup(session: Node, stream: Node = null) -> void:
	_session = session
	_stream = stream
	session.connect("peer_removed", self, "_on_peer_removed")
	session.connect("message", self, "_on_message")
	session.transport.connect("lobby_left", self, "reset")


# The parts the next run_for offers: the provider's RunCache, right after its refresh. The cache
# asks back (weakly) whether every peer has a change it holds (all_have).
func offer(cache) -> void:
	_cache = cache
	if cache.sender == null or cache.sender.get_ref() != self:
		cache.sender = weakref(self)


# Whether every peer with a record has been sent these ids ({key: id}); false with no peer or no
# id. A peer without a record gets every part with its next state anyway (forget: a resync, a
# joiner).
func all_have(ids: Dictionary) -> bool:
	if _sent.empty() or ids.empty():
		return false
	for steam_id in _sent:
		var had: Dictionary = _sent[steam_id]
		for key in ids:
			var form = had.get(key)
			if form == null or not RunParts.same_id(form.id, ids[key]):
				return false
	return true


func run_for(steam_id: int) -> Dictionary:
	var ids := {}
	var parts := {}
	var has := {}
	var bases := {}
	var patches := 0
	var had: Dictionary = _sent.get(steam_id, {})
	var whole: Dictionary = _whole.get(steam_id, {})
	var label := ""
	if _cache != null:
		label = _cache.label
		for key in _cache.parts:
			var entry: Dictionary = _cache.parts[key]
			ids[key] = entry.id
			var old = had.get(key)
			if old != null and RunParts.same_id(old.id, entry.id):
				continue
			_announce(steam_id, entry, bases)
			var form := _form(steam_id, key, entry)
			has[key] = form
			var part = _patch(old, form) if old != null and not whole.has(key) else null
			if part != null:
				patches += 1
			else:
				part = {"size": form.size, "data": form.data}
			parts[key] = part
	var run := {"ids": ids, "parts": parts}
	if not bases.empty():
		run["bases"] = bases
	if parts.empty() and not ids.empty() and had.size() == ids.size():
		run = {}  # what the peer was last sent: the client takes its last ids
	_offers[steam_id] = {
		"label": label,
		"ids": ids,
		"has": has,
		"keys": parts.keys(),
		"patches": patches,
		"parts": parts,  # for the counters' largest state (_count)
		"checks": bases,  # {my_id: base check} announced with it
		"bytes": var2bytes(run).size(),
		"frame": Engine.get_idle_frames(),
	}
	return run


# The last run_for for the peer went out. view_bytes: the rest of the body, for the counters. Only
# a run_for of this idle frame counts: the senders commit right after the send, and an older offer
# (one built and not sent; then a null body went out) was never sent.
func commit(steam_id: int, view_bytes := 0) -> void:
	var offer = _offers.get(steam_id)
	_offers.erase(steam_id)
	if offer == null or offer.frame != Engine.get_idle_frames():
		return
	var had: Dictionary = _sent.get(steam_id, {})
	var now := {}
	for key in offer.ids:
		var form = offer.has.get(key, had.get(key))
		if form != null:  # null: asked for again since run_for, so not recorded
			now[key] = form
	_sent[steam_id] = now
	var announced: Dictionary = _announced.get(steam_id, {})
	for my_id in offer.checks:
		announced[my_id] = true
	_announced[steam_id] = announced
	_count(offer, view_bytes)


# Idempotent per idle frame: every provider calls it from its own peer_ready handler, and the
# second call of one emission must not drop a commit made in between. The ids the peer gets in
# full stay (its game data did not change).
func forget(steam_id: int) -> void:
	var frame := Engine.get_idle_frames()
	if _forgotten.get(steam_id, -1) == frame:
		return
	_forgotten[steam_id] = frame
	_sent.erase(steam_id)
	_offers.erase(steam_id)
	_announced.erase(steam_id)
	_variants.erase(steam_id)
	_whole.erase(steam_id)


# The peer could not use these parts (keys) and needs these ids in full (full_ids): the next body
# sends the parts whole, and the shop and the level-up panels resend their state to it. Only ids
# the offered parts name count (each new one makes that peer's variants again), and the warning
# is logged at most once per NEED_LOG_MSEC and peer. Without ids (a refused patch) those parts go
# to it whole until a screen closes.
func need(steam_id: int, keys: Array, full_ids: Array) -> void:
	var full: Dictionary = _full.get(steam_id, {})
	var offered := _offered_ids(steam_id)
	for my_id in full_ids:
		if typeof(my_id) != TYPE_STRING or my_id.length() > MAX_ID_LENGTH:
			continue
		if offered.has(my_id) and full.size() < RunGearIds.MAX_CACHE:
			full[my_id] = true
	_full[steam_id] = full
	var had: Dictionary = _sent.get(steam_id, {})
	var named := []
	for key in keys:
		if typeof(key) == TYPE_STRING and had.erase(key):
			named.append(key)
	needs += named.size()
	if full_ids.empty() and not named.empty():
		var whole: Dictionary = _whole.get(steam_id, {})
		for key in named:
			whole[key] = true
		_whole[steam_id] = whole
	var logged: Array = _need_logs.get(steam_id, [-NEED_LOG_MSEC, 0])
	var now := OS.get_ticks_msec()
	if now - logged[0] >= NEED_LOG_MSEC:
		ModLoaderLog.warning(
			(
				"Peer %s asked for run parts %s again (%d item ids in full, %d requests unlogged);"
				% [steam_id, named, full_ids.size(), logged[1]]
				+ " sending them whole"
			),
			LOG_NAME
		)
		logged = [now, 0]
	else:
		logged[1] += 1
	_need_logs[steam_id] = logged
	var resent := false
	if _stream != null:
		for section in StateStream.BUILDERS:
			resent = _stream.resend(section, steam_id) or resent
	if not resent and _session != null and _session.has_method("request_resync"):
		_session.request_resync(steam_id)  # in a wave (BATTLE_START): everything again


func reset() -> void:
	_sent.clear()
	_offers.clear()
	_forgotten.clear()
	_announced.clear()
	_full.clear()
	_variants.clear()
	_whole.clear()
	_need_logs.clear()
	stats.clear()
	needs = 0
	gear_ids.clear()


# The provider's screen is gone: the cache is cleared, with one log line for what it sent.
func close(cache) -> void:
	_whole.clear()
	if cache.parts.empty():
		return
	cache.clear()
	var line := summary(cache.label)
	if line != "":
		ModLoaderLog.info("%s: %s" % [cache.title, line], LOG_NAME)


# {key: id} the peer was last sent.
func sent_to(steam_id: int) -> Dictionary:
	var ids := {}
	var had: Dictionary = _sent.get(steam_id, {})
	for key in had:
		ids[key] = had[key].id
	return ids


# One line for the screen's sends so far ("" when none); its counters start over.
func summary(label: String) -> String:
	var screen = stats.get(label)
	stats.erase(label)
	if screen == null or screen.states == 0:
		return ""
	var parts := []
	for key in screen.parts:
		parts.append("%s %d" % [key, screen.parts[key]])
	return (
		"%d states, %d with run parts (%s: %s; %d patches), %d view only (%s), largest %s (%s)"
		% [
			screen.states,
			screen.run_states,
			_size(screen.run_bytes),
			", ".join(parts),
			screen.patches,
			screen.states - screen.run_states,
			_size(screen.view_bytes),
			_size(screen.largest),
			screen.largest_of,
		]
	)


# {my_id: true} for the ids the offered parts and the parts the peer has name.
func _offered_ids(steam_id: int) -> Dictionary:
	var ids := {}
	var forms: Array = _sent.get(steam_id, {}).values()
	if _cache != null:
		forms.append_array(_cache.parts.values())
	for form in forms:
		for my_id in form.get("ids", []):
			ids[my_id] = true
	return ids


# The ids entry names that the peer has no base check for, into bases (the run's announcement).
# Past MAX_ANNOUNCE in one run they go to the peer in full instead.
func _announce(steam_id: int, entry: Dictionary, bases: Dictionary) -> void:
	var named: Array = entry.get("ids", [])
	if named.empty():
		return
	var announced: Dictionary = _announced.get(steam_id, {})
	var full: Dictionary = _full.get(steam_id, {})
	for my_id in named:
		if announced.has(my_id) or full.has(my_id) or bases.has(my_id):
			continue
		if bases.size() < RunPipeline.MAX_ANNOUNCE:
			bases[my_id] = gear_ids.base_check(my_id)
		else:
			full[my_id] = true
	_full[steam_id] = full


# The entry as this peer gets it: the entry itself, or (an id of it to go in full) its variant,
# made from the entry's value: expanded with the host's own bases, compacted again with the
# peer's full ids. The variant keeps the entry's id: the peer stores it under that id.
func _form(steam_id: int, key: String, entry: Dictionary) -> Dictionary:
	var full: Dictionary = _full.get(steam_id, {})
	var named := false
	if not full.empty():
		for my_id in entry.get("ids", []):
			named = named or full.has(my_id)
	if not named:
		return entry
	var mine: Dictionary = _variants.get(steam_id, {})
	var kept = mine.get(key)
	if kept != null and kept[0] == entry and kept[1] == full.size():
		return kept[2]
	gear_ids.accept(gear_ids.checks(entry.ids))  # the host expands with its own bases
	var expanded: Dictionary = gear_ids.expand_part(key, RunPipeline.value_of(entry))
	var form: Dictionary = entry
	if expanded.value != null:
		var part = RunPipeline.compact(key, expanded.value, gear_ids, full)
		form = RunPipeline.entry(part, entry.hash, RunPipeline.encode(key, RunPipeline.shape(part)))
		form.id = entry.id
		form["ids"] = RunGearIds.ids_in(key, part)
	elif not _form_failed:  # the peer gets what it refused and asks again: not to be expected
		_form_failed = true
		ModLoaderLog.warning(
			"Run part %s does not expand with the host's own bases: %s" % [key, expanded.error],
			LOG_NAME
		)
	mine[key] = [entry, full.size(), form]
	_variants[steam_id] = mine
	return form


# The patch from old (what the peer has) to form as it travels (RunPipeline.patch), or null when
# it is not under half of form's bytes. Made once per pair of forms; form keeps it under old's
# serial, not old itself, so that no form keeps the versions before it alive.
func _patch(old: Dictionary, form: Dictionary):
	if not form.has("patches"):
		form["patches"] = {}
	if not old.has("serial"):
		old["serial"] = _serial
		_serial += 1
	if not form.patches.has(old.serial):
		form.patches[old.serial] = RunPipeline.patch(old, form)
	return form.patches[old.serial]


func _on_message(steam_id: int, msg_type: int, body) -> void:
	if msg_type != Protocol.Msg.RUN_NEED or _session == null or not _session.is_host():
		return
	if typeof(body) != TYPE_DICTIONARY:
		return
	var keys = body.get("keys")
	var full = body.get("full")
	if typeof(keys) != TYPE_ARRAY or typeof(full) != TYPE_ARRAY:
		return
	if keys.size() > MAX_NEED_KEYS or full.size() > RunGearIds.MAX_CACHE:
		return
	need(steam_id, keys, full)


func _on_peer_removed(steam_id: int) -> void:
	forget(steam_id)
	_full.erase(steam_id)
	_forgotten.erase(steam_id)
	_need_logs.erase(steam_id)


func _count(offer: Dictionary, view_bytes: int) -> void:
	if not stats.has(offer.label):
		stats[offer.label] = {
			"states": 0, "run_states": 0, "run_bytes": 0, "view_bytes": 0, "largest": 0,
			"largest_of": "", "patches": 0, "parts": {},
		}
	var screen: Dictionary = stats[offer.label]
	var bytes: int = offer.bytes + view_bytes
	screen.states += 1
	if bytes > screen.largest:
		screen.largest = bytes
		screen.largest_of = _parts_text(offer.parts, offer.checks, view_bytes)
	if offer.keys.empty():
		screen.view_bytes += bytes
		return
	screen.run_states += 1
	screen.run_bytes += bytes
	screen.patches += offer.patches
	for key in offer.keys:
		screen.parts[key] = screen.parts.get(key, 0) + 1


# "c 2.1 KB patch, p0 4.2 KB whole, bases 312 B, view 1.9 KB": what a state's bytes were. Only
# for a screen's largest state so far, so that no other send encodes its parts twice.
static func _parts_text(parts: Dictionary, bases: Dictionary, view_bytes: int) -> String:
	var texts := []
	for key in parts:
		var form := " patch" if parts[key].has("base") else " whole"
		texts.append("%s %s%s" % [key, _size(var2bytes(parts[key]).size()), form])
	if not bases.empty():
		texts.append("bases %s" % _size(var2bytes(bases).size()))
	texts.append("view %s" % _size(view_bytes))
	return ", ".join(PoolStringArray(texts))


static func _size(bytes: int) -> String:
	return "%d B" % bytes if bytes < 1024 else "%.1f KB" % (bytes / 1024.0)
