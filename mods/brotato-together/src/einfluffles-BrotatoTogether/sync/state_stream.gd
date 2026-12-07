extends Node
# One ordered, reliable stream of host state in sections (STATE: [section, revision, body]).
# A key change bumps the section's revision and goes to every ready peer; a section that turns
# inactive sends a null body once. On peer_ready the peer gets every section again, in order.

const Protocol := preload("res://mods-unpacked/einfluffles-BrotatoTogether/net/protocol.gd")
const LOG_NAME := "einfluffles-BrotatoTogether:StateStream"

# Section ids, in apply order on the client and send order on resync: state that builds controls
# comes before the cursors that point at them.
const RUN_SHOP := 0
const UPGRADES := 1
const MENU := 2
const MENU_GRIDS := 3
const RETRY := 4
const PAUSE_BATTLE := 5
const PAUSE_SHOP := 6
const PICKUPS := 7
const DAMAGE := 8
const CURSORS := 9
const SCROLLS := 10  # after the cursors: a popup a cursor opens is there to be scrolled
const INPUT_TYPES := 11
const NAMES := [
	"shop", "upgrades", "menu", "menu_grids", "retry", "pause_battle", "pause_shop", "pickups",
	"damage", "cursors", "scrolls", "input_types",
]
const DEFAULT_INTERVAL := 0.1
const DEFAULT_TIMEOUT_SEC := 10.0
# Heavy sections: a peer with more reliable bytes than this waiting in Steam's send queue gets
# the next state later (about 94 ms of queue at Steam's default 262144 B/s).
const HOLD_BYTES := 24 * 1024
const MAX_HOLD_MSEC := 2000  # then sent anyway: a state late is better than none
# The sections that build the gear rows the cursors name: a peer gets no cursors before what they
# owe it (_builders_out, _behind_builders).
const BUILDERS := [RUN_SHOP, UPGRADES]

var session: Node = null
var hold_lines := []  # host: the lines logged about holds when a heavy section closed last

# host: section -> {provider, patched, interval, left, key, rev, flush_frame, dirty {steam_id},
#   heavy, holds {steam_id: msec its hold began}, held {steam_id: [holds, longest msec]}}
var _providers := {}
var _resyncs := {}  # host: steam_id -> true, peers that became ready since the last step
# client: section -> {handler, clears, timeout_msec}
var _handlers := {}
var _revs := {}  # section -> last revision received
var _live := {}  # sections with a state received since the last clear
var _pending := {}  # section -> {body, rev, msec}: latest body its handler could not apply yet


func setup(netplay_session: Node) -> void:
	session = netplay_session
	session.connect("message", self, "_on_message")
	session.connect("peer_ready", self, "_on_peer_ready")
	session.transport.connect("lobby_left", self, "_on_lobby_left")


func _ready() -> void:
	pause_mode = PAUSE_MODE_PROCESS


func _process(delta: float) -> void:
	step(delta)


func step(delta: float) -> void:
	if session.is_host() and not _providers.empty():
		_host_step(delta)
	if not _pending.empty():
		retry()


# The provider object has
#   state_key(section) -> String: the section's state right now, "" = inactive. Called every
#     interval, so it must be cheap, and it must cover everything the body depends on, the
#     per-peer part included. One exception: a run part that RunCache.alone_msec holds (the
#     panels' t) changes the body before the key; it goes with the next state, or when its hold
#     ends. Harmless: a client goes by the run's part ids, not by revisions.
#   state_body(section): plain data, built only when something is sent, shared by every peer.
#   state_patch(section, steam_id) -> Dictionary (optional): merged into a copy of the body for
#     that peer. Needs a Dictionary body.
#   state_sent(section, steam_id) (optional): called right after the body went to the peer.
# heavy: a new state waits while the peer's Steam send queue is over HOLD_BYTES (_unheld).
func register_provider(
	section: int, provider: Object, interval := DEFAULT_INTERVAL, heavy := false
) -> void:
	assert(section >= 0 and section < NAMES.size())
	_providers[section] = {
		"heavy": heavy,
		"holds": {},
		"held": {},
		"provider": provider,
		"patched": provider.has_method("state_patch"),
		"sent": provider.has_method("state_sent"),
		"interval": interval,
		"left": 0.0,
		"checked": -1,  # the idle frame of the last check
		"key": "",
		"rev": 0,
		"flush_frame": -1,
		"hold": false,
		"dirty": {},
	}


# hold: no check at all before that frame (a check in between would send the state half done).
func flush(section: int, hold := false) -> void:
	if _providers.has(section):
		_providers[section].flush_frame = Engine.get_idle_frames() + 1
		_providers[section].hold = hold


func mark_dirty(section: int, steam_id := 0) -> void:
	if not _providers.has(section):
		return
	var dirty: Dictionary = _providers[section].dirty
	if steam_id != 0:
		dirty[steam_id] = true
	else:
		for peer in _ready_peers():
			dirty[peer] = true


# The section's state again to that peer with its next check, if it is active (a run part the
# peer asked for again, RunSender.need). Returns whether it is: the provider is asked now, as the
# last check's key can be a screen that has closed since.
func resend(section: int, steam_id: int) -> bool:
	if not _providers.has(section):
		return false
	var key = _providers[section].provider.call("state_key", section)
	if typeof(key) != TYPE_STRING or key == "":
		return false
	_providers[section].dirty[steam_id] = true
	return true


# [section, revision, body] for the section's state right now (null body: inactive), with the
# revision of the last check. Builds the body, sends nothing.
func message_for(section: int, steam_id: int) -> Array:
	var entry: Dictionary = _providers[section]
	var key = entry.provider.call("state_key", section)
	var body = null
	if typeof(key) == TYPE_STRING and key != "":
		body = _patched(section, entry, entry.provider.call("state_body", section), steam_id)
	return [section, entry.rev, body]


func _host_step(delta: float) -> void:
	var frame := Engine.get_idle_frames()
	if not _resyncs.empty():
		if _held(frame):
			return  # no check at all this frame: the resync waits for the hold (one frame)
		_resync()
	var peers = null  # built only when a section is due
	for section in NAMES.size():
		var entry = _providers.get(section)
		if entry == null:
			continue
		entry.left -= delta
		var flushed: bool = entry.flush_frame >= 0 and frame >= entry.flush_frame
		var held: bool = entry.hold and entry.flush_frame >= 0 and not flushed
		if held or (entry.left > 0.0 and not flushed):
			continue
		if peers == null:
			peers = _ready_peers()
			if peers.empty():
				return  # checked on peer_ready instead
		_check(section, entry, peers, 0)


# Sends the section to every ready peer when its key changed, else to the dirty ones and to
# resend_to (0: nobody).
func _check(section: int, entry: Dictionary, peers: Array, resend_to: int) -> void:
	entry.left = entry.interval
	entry.checked = Engine.get_idle_frames()
	if entry.flush_frame >= 0 and Engine.get_idle_frames() >= entry.flush_frame:
		entry.flush_frame = -1  # a check before its frame (a resync) leaves the flush armed
	var key = entry.provider.call("state_key", section)
	if typeof(key) != TYPE_STRING:
		return  # provider error: keep what was sent, check again next interval
	var targets := []
	if key != entry.key:
		if section == CURSORS and key != "" and not _builders_out(peers):
			entry.left = 0.0  # checked again next frame
			return
		entry.key = key
		entry.rev += 1
		targets = peers
	else:
		for peer in peers:
			if entry.dirty.has(peer) or peer == resend_to:
				targets.append(peer)
	entry.dirty.clear()
	if section == CURSORS and key != "":
		targets = _behind_builders(entry, targets)
	if targets.empty() or (key == "" and entry.rev == 0):
		return  # nobody to send to, or never active: nothing to clear
	if entry.heavy and key != "":
		targets = _unheld(entry, targets)
		if targets.empty():
			return  # every target held: no body built
	var body = entry.provider.call("state_body", section) if key != "" else null
	for peer in targets:
		var message := [section, entry.rev, _patched(section, entry, body, peer)]
		session.send_reliable(peer, Protocol.Msg.STATE, message)
		if entry.sent:
			entry.provider.call("state_sent", section, peer)
		if entry.heavy:
			_end_hold(entry, peer)
	if entry.heavy and key == "" and not entry.held.empty():
		_log_holds(section, entry)


# A cursor changed: the gear it names may have changed in the same frame (an item that came in
# before it shifts it), and a client resolves the cursor on the rows it has. False while a builder
# section is held for game code that runs deferred (flush(section, true)): the cursor waits for
# that frame. A builder not checked this frame yet is checked now, ahead of its interval, so a
# change of it goes out first.
func _builders_out(peers: Array) -> bool:
	var frame := Engine.get_idle_frames()
	for section in BUILDERS:
		var entry = _providers.get(section)
		if entry == null:
			continue
		if entry.hold and entry.flush_frame >= 0 and frame < entry.flush_frame:
			return false
		if entry.checked != frame:
			_check(section, entry, peers, 0)
	return true


# The cursors' targets that no builder section owes a state (held by Steam's queue, or marked
# dirty). The others stay dirty here and get the cursors with a later check.
func _behind_builders(entry: Dictionary, targets: Array) -> Array:
	var free := []
	for peer in targets:
		var owed := false
		for section in BUILDERS:
			var builder = _providers.get(section)
			owed = owed or (builder != null and builder.dirty.has(peer))
		if owed:
			entry.dirty[peer] = true
		else:
			free.append(peer)
	return free


# The targets that get a heavy section now. The others (Steam's queue to them over HOLD_BYTES)
# stay dirty for the next check: what Steam has queued cannot be withdrawn, an unsent state can
# still be replaced. Never held: a peer held for MAX_HOLD_MSEC, or one Steam has no status for.
func _unheld(entry: Dictionary, targets: Array) -> Array:
	var now := OS.get_ticks_msec()
	var free := []
	for peer in targets:
		var since = entry.holds.get(peer)
		if (since == null or now - since < MAX_HOLD_MSEC) and _queued(peer) > HOLD_BYTES:
			if since == null:
				entry.holds[peer] = now
				var held: Array = entry.held.get(peer, [0, 0])
				held[0] += 1
				entry.held[peer] = held
			entry.dirty[peer] = true
		else:
			free.append(peer)
	return free


func _queued(peer: int) -> int:
	var transport = session.transport
	if transport == null or not transport.has_method("connection_status"):
		return -1
	var status = transport.connection_status(peer)
	if typeof(status) != TYPE_DICTIONARY:
		return -1
	var pending = status.get("pending_reliable")
	if typeof(pending) != TYPE_INT and typeof(pending) != TYPE_REAL:
		return -1
	return int(pending)


func _end_hold(entry: Dictionary, peer: int) -> void:
	var since = entry.holds.get(peer)
	if since == null:
		return
	entry.holds.erase(peer)
	var held: Array = entry.held[peer]
	held[1] = int(max(held[1], OS.get_ticks_msec() - since))


# One line per peer the section was held for since it turned active (the screen closed now). A
# hold still open (the peer left meanwhile) counts until now.
func _log_holds(section: int, entry: Dictionary) -> void:
	for peer in entry.holds.keys():
		_end_hold(entry, peer)
	var what: String = NAMES[section].capitalize()
	hold_lines.clear()
	for peer in entry.held:
		var held: Array = entry.held[peer]
		var line := (
			"%s state held %d times for %s, longest %d ms (Steam's queue over %d KB)"
			% [what, held[0], _peer_name(peer), held[1], HOLD_BYTES / 1024]
		)
		ModLoaderLog.info(line, LOG_NAME)
		hold_lines.append(line)
	entry.held.clear()


func _peer_name(steam_id: int) -> String:
	var peer = session.peers.get(steam_id)
	if typeof(peer) == TYPE_DICTIONARY and peer.has("name"):
		return str(peer.name)
	return str(steam_id)


func _patched(section: int, entry: Dictionary, body, steam_id: int):
	if not entry.patched or typeof(body) != TYPE_DICTIONARY:
		return body
	var patch = entry.provider.call("state_patch", section, steam_id)
	if typeof(patch) != TYPE_DICTIONARY:
		return body
	var own: Dictionary = body.duplicate()
	for field in patch:
		own[field] = patch[field]
	return own


func _ready_peers() -> Array:
	var peers := []
	for steam_id in session.peers:
		if session.peers[steam_id].ready:
			peers.append(steam_id)
	return peers


func _held(frame: int) -> bool:
	for entry in _providers.values():
		if entry.hold and entry.flush_frame >= 0 and frame < entry.flush_frame:
			return true
	return false


# Queued for the next step: what other modules send from their own peer_ready handlers must be
# on the reliable channel first, and Godot 3 calls a signal's targets by object id, not in
# connection order, so running last in the emission cannot be arranged.
func _on_peer_ready(steam_id: int) -> void:
	if session.is_host():
		_resyncs[steam_id] = true


# Every section again for each queued peer, in section order (sections that changed meanwhile go
# to everyone). A peer gone or no longer ready by now gets nothing (_check sends to ready peers).
func _resync() -> void:
	var peers := _ready_peers()
	for steam_id in _resyncs:
		for section in NAMES.size():
			if _providers.has(section):
				_check(section, _providers[section], peers, steam_id)
	_resyncs.clear()


# The handler object has
#   apply_state(section, body, revision) -> bool: false = not now (scene still loading). The
#     latest body then stays pending and is retried every frame until it applies, a newer one
#     replaces it, a null clears it or timeout_sec passes. Must be idempotent: a resync or a
#     mark_dirty resend applies an equal revision again.
#   clear_state(section) (optional): the host has no state for the section any more.
#   accept_state(section, body, revision) (optional): called for every body that is not stale,
#     as it arrives. A pending body that a newer one replaces is never applied, so what must not
#     wait for the apply (the run parts a body delivers, sync/run_parts.gd) is stored here.
func register_handler(section: int, handler: Object, timeout_sec := DEFAULT_TIMEOUT_SEC) -> void:
	assert(section >= 0 and section < NAMES.size())
	_handlers[section] = {
		"handler": handler,
		"clears": handler.has_method("clear_state"),
		"accepts": handler.has_method("accept_state"),
		"timeout_msec": int(timeout_sec * 1000.0),
	}


func is_pending(section: int) -> bool:
	return _pending.has(section)


func _on_message(steam_id: int, msg_type: int, body) -> void:
	if msg_type != Protocol.Msg.STATE or not session.is_client():
		return
	if steam_id == session.transport.host_id:
		receive(body)


func receive(message) -> void:
	if typeof(message) != TYPE_ARRAY or message.size() != 3:
		return
	var section = message[0]
	var rev = message[1]
	if typeof(section) != TYPE_INT or typeof(rev) != TYPE_INT or rev < 0:
		return
	if not _handlers.has(section) or rev < _revs.get(section, -1):
		return  # unknown section, nobody handles it, or stale
	_revs[section] = rev
	var body = message[2]
	if body == null:
		_pending.erase(section)
		if _live.erase(section) and _handlers[section].clears:
			_handlers[section].handler.call("clear_state", section)
		return
	_live[section] = true
	if _handlers[section].accepts:
		_handlers[section].handler.call("accept_state", section, body, rev)
	_pending[section] = {"body": body, "rev": rev, "msec": OS.get_ticks_msec()}
	retry()


func retry() -> void:
	var now := OS.get_ticks_msec()
	for section in NAMES.size():
		var pending = _pending.get(section)
		if pending == null:
			continue
		var entry: Dictionary = _handlers[section]
		if now - pending.msec > entry.timeout_msec:
			_pending.erase(section)
			ModLoaderLog.debug("%s state never applied; dropped" % NAMES[section], LOG_NAME)
			continue
		var applied = entry.handler.call("apply_state", section, pending.body, pending.rev)
		if typeof(applied) != TYPE_BOOL:
			_pending.erase(section)
			ModLoaderLog.warning("%s handler failed; state dropped" % NAMES[section], LOG_NAME)
		elif applied:
			_pending.erase(section)


func _on_lobby_left() -> void:
	_revs.clear()
	_live.clear()
	_pending.clear()
	_resyncs.clear()
	for entry in _providers.values():
		entry.left = 0.0
		entry.key = ""
		entry.rev = 0
		entry.flush_frame = -1
		entry.dirty.clear()
		entry.holds.clear()
		entry.held.clear()
