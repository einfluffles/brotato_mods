extends Node
# Session state on top of the transport: role, handshake, per-peer liveness and RTT.

# Became ready, or needs a full resync (every sync module resends its whole state on this).
signal peer_ready(steam_id)
signal peer_removed(steam_id)
signal message(steam_id, msg_type, body)
# Client: a message of the host, emitted right before `message`.
signal host_message(msg_type, body)

const Protocol := preload("res://mods-unpacked/einfluffles-BrotatoTogether/net/protocol.gd")
const Compat := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/compat.gd")
const DlcBorrow := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/dlc_borrow.gd")
const Traffic := preload("res://mods-unpacked/einfluffles-BrotatoTogether/net/traffic.gd")
const LOG_NAME := "einfluffles-BrotatoTogether:Session"
const PING_INTERVAL_MSEC := 1000
const PEER_STALE_MSEC := 5000
const HOST_TIMEOUT_MSEC := 15000  # client gives up on a silent host (crash, network loss)
const HELLO_INTERVAL_MSEC := 1000
const RESYNC_INTERVAL_MSEC := 1000  # at most one full resync per peer and interval
const SLOW_ANSWER_MSEC := 150  # a PONG this late is logged with where the time went
# Transport.connection_status: what Steam measures itself, and what waits in its send queue.
const STEAM_STATUS_KEYS := [
	"ping", "queue_time", "pending_reliable", "pending_unreliable", "sent_unacknowledged_reliable",
	"send_rate", "local_quality", "remote_quality",
]
const STEAM_STATUS_TEXT := (
	"; Steam: ping %s ms, send queue %s us, pending %s + %s B, unacked %s B, rate %s B/s,"
	+ " quality %s / %s"
)

var transport: Node = null
# steam_id -> {name, ready, rtt_ms, answer_ms, last_seen_msec, resync, last_resync_msec}
# answer_ms: from a PING until its PONG is handled, both sides' frames included. rtt_ms: that
# without what the two messages waited for their frame (transport.held_msec).
var peers := {}
var slow_answers := 0  # logged so far
# Client in its own menus: the host's DLC is handed back meanwhile (set_borrow_parked).
var borrow_parked := false
var traffic = Traffic.new()

var _host_dlcs = null  # client: the DLCs of the host's WELCOME

var _frame_msec := 0  # when _process ran last
var _next_ping_msec := 0
var _next_send_warning_msec := 0
var _next_hello_msec := -1  # client: next HELLO (re)send, -1 when not waiting for WELCOME
var _received_usec := 0  # Steam's receive time of the message being handled (see arrival_msec)


func setup(steam_transport: Node) -> void:
	transport = steam_transport
	transport.connect("lobby_ready", self, "_on_lobby_ready")
	transport.connect("lobby_left", self, "_on_lobby_left")
	transport.connect("peer_joined", self, "_on_peer_joined")
	transport.connect("peer_left", self, "_on_peer_left")
	transport.connect("message_received", self, "_on_message_received")
	transport.connect("send_failed", self, "_on_send_failed")


func is_host() -> bool:
	return transport.is_host()


func is_client() -> bool:
	return transport.is_active() and not transport.is_host()


# A client the host has welcomed (borrowed DLC may only exist in this state).
func is_ready_client() -> bool:
	var host_id: int = transport.host_id
	return is_client() and peers.has(host_id) and peers[host_id].ready


func send_reliable(steam_id: int, msg_type: int, body = null) -> void:
	var data := Protocol.encode(msg_type, body)
	transport.send(steam_id, transport.CHANNEL_RELIABLE, data)
	_note_reliable(steam_id, msg_type, body, data.size())


func _note_reliable(steam_id: int, msg_type: int, body, size: int) -> void:
	var now := OS.get_ticks_msec()
	var text := Traffic.label(msg_type, body)
	traffic.note(steam_id, text, size, now)
	if not traffic.line_due(steam_id, now) or not traffic.query_due(steam_id, size, now):
		return
	var pending := _pending_reliable(transport.connection_status(steam_id))
	var peer_name: String = peers[steam_id].name if peers.has(steam_id) else str(steam_id)
	var line: String = traffic.burst_line(steam_id, peer_name, text, size, pending, now)
	if line != "":
		ModLoaderLog.info(line, LOG_NAME)


static func _pending_reliable(status: Dictionary) -> int:
	var pending = status.get("pending_reliable", 0)
	return int(pending) if typeof(pending) == TYPE_INT or typeof(pending) == TYPE_REAL else 0


func send_unreliable(steam_id: int, msg_type: int, body = null) -> void:
	transport.send(steam_id, transport.CHANNEL_UNRELIABLE, Protocol.encode(msg_type, body))


func broadcast_reliable(msg_type: int, body = null) -> void:
	for steam_id in peers:
		if peers[steam_id].ready:
			send_reliable(steam_id, msg_type, body)


func broadcast_unreliable(msg_type: int, body = null) -> void:
	for steam_id in peers:
		if peers[steam_id].ready:
			send_unreliable(steam_id, msg_type, body)


func kick(steam_id: int) -> void:
	if not is_host() or not peers.has(steam_id):
		return
	ModLoaderLog.info("Kicking %s (%s)" % [peers[steam_id].name, steam_id], LOG_NAME)
	send_reliable(steam_id, Protocol.Msg.KICK)
	transport.kick(steam_id)
	_on_peer_left(steam_id)  # also when the transport did not know it


# Client in its own menus: the borrowed DLC is given back, so they run on this machine's own
# content and saves. No-op without a welcome that lent something.
func set_borrow_parked(parked: bool) -> void:
	borrow_parked = parked
	if parked:
		DlcBorrow.revert()
	elif is_ready_client() and not DlcBorrow.is_active():
		_log_borrowed(DlcBorrow.borrow(_host_dlcs))


func _log_borrowed(borrowed: Array) -> void:
	if not borrowed.empty():
		ModLoaderLog.info("Using the host's DLC: %s" % [borrowed], LOG_NAME)


func is_peer_stale(steam_id: int) -> bool:
	return OS.get_ticks_msec() - peers[steam_id].last_seen_msec > PEER_STALE_MSEC


func _process(_delta: float) -> void:
	if DlcBorrow.is_active() and not is_ready_client():
		DlcBorrow.revert()  # safety net: borrowed DLC never outlives client mode
	if not transport.is_active():
		return
	var now := OS.get_ticks_msec()
	_frame_msec = now
	if is_client() and _host_timed_out(now):
		ModLoaderLog.warning("No messages from the host for a while; leaving", LOG_NAME)
		transport.emit_signal("lobby_failed", tr("BT_ERR_HOST_LOST"))
		transport.leave_lobby()
		return
	resend_hello(now)
	process_resyncs(now)
	if now >= _next_ping_msec:
		_next_ping_msec = now + PING_INTERVAL_MSEC
		for steam_id in peers:
			if peers[steam_id].ready:
				send_unreliable(steam_id, Protocol.Msg.PING, {"t": now})


func _host_timed_out(now: int) -> bool:
	var host_id: int = transport.host_id
	if not peers.has(host_id) or not peers[host_id].ready:
		return false
	return now - peers[host_id].last_seen_msec > HOST_TIMEOUT_MSEC


# The first HELLO can be lost while Steam's member list on the host lags behind the join.
func resend_hello(now: int) -> void:
	if _next_hello_msec < 0 or now < _next_hello_msec or not is_client():
		return
	var host_id: int = transport.host_id
	if not peers.has(host_id) or peers[host_id].ready:
		_next_hello_msec = -1
		return
	_next_hello_msec = now + HELLO_INTERVAL_MSEC
	var persona: String = transport.get_persona_name(transport.local_id)
	send_reliable(host_id, Protocol.Msg.HELLO, Compat.local_info(persona))


# Host: peers whose reliable stream lost a message get everything again (peer_ready path).
# Client: a resync asked for within RESYNC_INTERVAL_MSEC of the last one goes out after it.
func process_resyncs(now: int) -> void:
	if not is_host():
		if is_ready_client() and peers[transport.host_id].resync:
			ask_resync()
		return
	for steam_id in peers.keys():
		var peer: Dictionary = peers[steam_id]
		if not peer.resync or not peer.ready:
			continue
		if now - peer.last_resync_msec < RESYNC_INTERVAL_MSEC:
			continue
		peer.resync = false
		peer.last_resync_msec = now
		ModLoaderLog.info("Full resync for %s (%s)" % [peer.name, steam_id], LOG_NAME)
		emit_signal("peer_ready", steam_id)


func request_resync(steam_id: int) -> void:
	if peers.has(steam_id):
		peers[steam_id].resync = true


# Client: the host's state named something this client lacks (a run part). The host takes a
# HELLO from a ready peer as a missed WELCOME and resyncs it fully.
func ask_resync() -> void:
	if not is_ready_client():
		return
	var host: Dictionary = peers[transport.host_id]
	var now := OS.get_ticks_msec()
	host.resync = now - host.last_resync_msec < RESYNC_INTERVAL_MSEC  # then later (process_resyncs)
	if host.resync:
		return
	host.last_resync_msec = now
	ModLoaderLog.info("Asking the host for a full resync", LOG_NAME)
	var persona: String = transport.get_persona_name(transport.local_id)
	send_reliable(transport.host_id, Protocol.Msg.HELLO, Compat.local_info(persona))


func _add_peer(steam_id: int) -> Dictionary:
	if not peers.has(steam_id):
		peers[steam_id] = {
			"name": transport.get_persona_name(steam_id),
			"ready": false,
			"rtt_ms": -1,
			"answer_ms": -1,
			"last_seen_msec": OS.get_ticks_msec(),
			"resync": false,
			"last_resync_msec": -RESYNC_INTERVAL_MSEC,
		}
	return peers[steam_id]


func _on_lobby_ready(_lobby_id: int, _is_host: bool) -> void:
	DlcBorrow.revert()  # a new lobby (either role) starts with this machine's own DLC only
	_forget_host_dlcs()
	peers.clear()
	_next_hello_msec = -1


func _on_lobby_left() -> void:
	DlcBorrow.revert()  # every way out of a lobby; the title screen loads after (deferred)
	_forget_host_dlcs()
	_next_hello_msec = -1
	for steam_id in peers.keys():
		emit_signal("peer_removed", steam_id)
	peers.clear()
	traffic.clear()


func _forget_host_dlcs() -> void:
	_host_dlcs = null
	borrow_parked = false


func _on_peer_joined(steam_id: int) -> void:
	if is_host():
		_add_peer(steam_id)  # becomes ready after HELLO
	elif steam_id == transport.host_id:
		_add_peer(steam_id)
		_next_hello_msec = 0
		resend_hello(OS.get_ticks_msec())


# Reliable messages are state the client can't do without (BATTLE_START, TYPE_DEF, STATE,
# ...): a failed send means a full resync. Unreliable ones are superseded by the next anyway.
func _on_send_failed(steam_id: int, channel: int, result) -> void:
	if channel != transport.CHANNEL_RELIABLE:
		return  # the transport warns once a second; the Mod Loader keeps every log entry
	var peer = peers.get(steam_id)
	if is_host() and peer != null and peer.ready:
		if not peer.resync:
			ModLoaderLog.warning(
				"Reliable send to %s failed (result %s); full resync queued" % [steam_id, result],
				LOG_NAME
			)
		peer.resync = true
	elif OS.get_ticks_msec() >= _next_send_warning_msec:
		_next_send_warning_msec = OS.get_ticks_msec() + 1000
		ModLoaderLog.warning("Reliable send to %s failed (result %s)" % [steam_id, result], LOG_NAME)


func _on_peer_left(steam_id: int) -> void:
	if peers.erase(steam_id):
		emit_signal("peer_removed", steam_id)
	traffic.forget(steam_id)


func _on_message_received(
	steam_id: int, _channel: int, data: PoolByteArray, received_usec := 0
) -> void:
	var decoded = Protocol.decode(data)
	if decoded == null:
		ModLoaderLog.debug("Malformed message from %s" % steam_id, LOG_NAME)
		return
	var msg_type: int = decoded[0]
	var body = decoded[1]
	var peer := _add_peer(steam_id)
	peer.last_seen_msec = OS.get_ticks_msec()
	match msg_type:
		Protocol.Msg.HELLO:
			_handle_hello(steam_id, body)
		Protocol.Msg.WELCOME:
			_handle_welcome(steam_id, body)
		Protocol.Msg.PING:
			send_unreliable(steam_id, Protocol.Msg.PONG, _pong(body, received_usec))
		Protocol.Msg.PONG:
			_handle_pong(steam_id, body, received_usec)
		Protocol.Msg.KICK:
			_handle_kick(steam_id)
		_:
			if peer.ready:
				if is_client() and steam_id == transport.host_id:
					emit_signal("host_message", msg_type, body)
				_received_usec = received_usec
				emit_signal("message", steam_id, msg_type, body)
				_received_usec = 0


# During a "message" handler: when Steam received that message, in OS.get_ticks_msec() time (now
# when unknown). Unlike the handler's own time it leaves out how long this game's frame took.
func arrival_msec() -> int:
	return OS.get_ticks_msec() - transport.held_msec(_received_usec)


func _pong(body, received_usec: int):
	if typeof(body) != TYPE_DICTIONARY:
		return body
	var pong: Dictionary = body.duplicate()
	pong["held"] = transport.held_msec(received_usec)
	return pong


func _handle_pong(steam_id: int, body, received_usec: int) -> void:
	if typeof(body) != TYPE_DICTIONARY or typeof(body.get("t")) != TYPE_INT:
		return
	var answer := OS.get_ticks_msec() - int(body.t)
	if answer < 0:
		return
	var held = body.get("held")
	var held_there: int = held if typeof(held) == TYPE_INT and held > 0 else 0
	var held_here: int = transport.held_msec(received_usec)
	var peer: Dictionary = peers[steam_id]
	peer.answer_ms = answer
	peer.rtt_ms = int(max(0, answer - held_there - held_here))
	if answer >= SLOW_ANSWER_MSEC:
		slow_answers += 1
		ModLoaderLog.info(slow_answer_text(steam_id, held_there, held_here), LOG_NAME)


# Where a late answer's time went: the network, the other game's frame, this one's (0 and 0
# without Steam's receive times), the screen, and Steam's own numbers for the connection.
func slow_answer_text(steam_id: int, held_there: int, held_here: int) -> String:
	var peer: Dictionary = peers[steam_id]
	var scene := get_tree().current_scene
	var text := (
		"Slow answer from %s: %d ms = network %d + its frame %d + this frame %d"
		% [peer.name, peer.answer_ms, peer.rtt_ms, held_there, held_here]
	)
	text += (
		" (%d ms since the last frame, %s)"
		% [OS.get_ticks_msec() - _frame_msec, scene.filename.get_file() if scene != null else "-"]
	)
	return text + steam_status_text(steam_id)


func steam_status_text(steam_id: int) -> String:
	var text := ""
	var status: Dictionary = transport.connection_status(steam_id)
	if not status.empty():
		var values := []
		for key in STEAM_STATUS_KEYS:
			values.append(status.get(key, "?"))
		text = STEAM_STATUS_TEXT % values
		text += traffic.backlog_text(steam_id, _pending_reliable(status), OS.get_ticks_msec())
	var path: String = transport.link_watch.paths.get(steam_id, "")
	if path != "":
		text += "; path: %s" % path
	return text


# Idempotent: answered every time (the client resends until it sees WELCOME).
func _handle_hello(steam_id: int, body) -> void:
	if not is_host():
		return
	var local: Dictionary = Compat.local_info(transport.get_persona_name(transport.local_id))
	# code and args: the client's text in its language; reason: English, for older readers and logs.
	var rejection := Compat.rejection(local, body)
	var accepted: bool = rejection.reason == ""
	var welcome := {"version": Protocol.VERSION, "accepted": accepted, "dlcs": local.dlcs}
	for field in rejection:
		welcome[field] = rejection[field]
	send_reliable(steam_id, Protocol.Msg.WELCOME, welcome)
	if not accepted:
		ModLoaderLog.warning("Rejected %s: %s" % [steam_id, rejection.reason], LOG_NAME)
		return
	var lent := Compat.missing_dlcs(local.dlcs, body.get("dlcs"))
	if not lent.empty() and not peers[steam_id].ready:
		ModLoaderLog.info("%s plays with the host's DLC: %s" % [steam_id, lent], LOG_NAME)
	if peers[steam_id].ready:
		request_resync(steam_id)  # it missed WELCOME, so it dropped what followed too
	else:
		_mark_ready(steam_id)


func _handle_welcome(steam_id: int, body) -> void:
	if steam_id != transport.host_id or typeof(body) != TYPE_DICTIONARY:
		return
	_next_hello_msec = -1
	if body.get("accepted", false):
		if not peers[steam_id].ready:
			# Before peer_ready: the client view and every sync module see the host's DLC.
			_host_dlcs = body.get("dlcs")
			borrow_parked = false
			_log_borrowed(DlcBorrow.borrow(_host_dlcs))
			_mark_ready(steam_id)
	else:
		ModLoaderLog.error("The host rejected the join: %s" % str(body.get("reason", "?")), LOG_NAME)
		var shown: String = Text.text("BT_ERR_REJECTED", [Compat.describe(body)])
		transport.emit_signal("lobby_failed", shown)  # ui/lobby_menu.gd shows it
		transport.leave_lobby()


func _handle_kick(steam_id: int) -> void:
	if not is_client() or steam_id != transport.host_id:
		return
	ModLoaderLog.warning("The host removed you from the lobby", LOG_NAME)
	transport.emit_signal("lobby_failed", tr("BT_ERR_KICKED"))
	transport.leave_lobby()


func _mark_ready(steam_id: int) -> void:
	peers[steam_id].ready = true
	ModLoaderLog.info("Peer ready: %s (%s)" % [peers[steam_id].name, steam_id], LOG_NAME)
	emit_signal("peer_ready", steam_id)
