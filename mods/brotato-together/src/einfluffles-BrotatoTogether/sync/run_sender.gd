extends Reference
# Host: per peer, the ids of the run parts (sync/run_parts.gd) it was last sent, so that a body
# carries only the parts that peer lacks. One for BATTLE_START, the shop and the level-up panels
# (mod_main.gd): a part a peer has from one of them is not sent again by another.

const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const LOG_NAME := "einfluffles-BrotatoTogether:RunParts"

# screen label -> {states, run_states, run_bytes, view_bytes, largest, parts {key: count}}
var stats := {}
var _cache = null  # the RunCache whose parts run_for offers
var _sent := {}  # steam_id -> {key: id} as last committed
var _offers := {}  # steam_id -> [label, ids, keys delivered, run bytes] of the last run_for
var _forgotten := {}  # steam_id -> idle frame of its last forget


func setup(session: Node) -> void:
	session.connect("peer_removed", self, "forget")
	session.transport.connect("lobby_left", self, "reset")


# The parts the next run_for offers: the provider's RunCache, right after its refresh.
func offer(cache) -> void:
	_cache = cache


func run_for(steam_id: int) -> Dictionary:
	var ids := {}
	var parts := {}
	var had: Dictionary = _sent.get(steam_id, {})
	var label := ""
	if _cache != null:
		label = _cache.label
		for key in _cache.parts:
			var part: Dictionary = _cache.parts[key]
			ids[key] = part.id
			if not RunParts.same_id(had.get(key), part.id):
				parts[key] = {"size": part.size, "data": part.data}
	var run := {"ids": ids, "parts": parts}
	if parts.empty() and not ids.empty() and had.size() == ids.size():
		run = {}  # what the peer was last sent: the client takes its last ids
	_offers[steam_id] = [label, ids, parts.keys(), var2bytes(run).size()]
	return run


# The last run_for for the peer went out. view_bytes: the rest of the body, for the counters.
func commit(steam_id: int, view_bytes := 0) -> void:
	var offer = _offers.get(steam_id)
	if offer == null:
		return
	_offers.erase(steam_id)
	_sent[steam_id] = offer[1].duplicate()
	_count(offer, view_bytes)


# Idempotent per idle frame: every provider calls it from its own peer_ready handler, and the
# second call of one emission must not drop a commit made in between.
func forget(steam_id: int) -> void:
	var frame := Engine.get_idle_frames()
	if _forgotten.get(steam_id, -1) == frame:
		return
	_forgotten[steam_id] = frame
	_sent.erase(steam_id)
	_offers.erase(steam_id)


func reset() -> void:
	_sent.clear()
	_offers.clear()
	_forgotten.clear()
	stats.clear()


# The provider's screen is gone: the cache is cleared, with one log line for what it sent.
func close(cache) -> void:
	if cache.parts.empty():
		return
	cache.clear()
	var line := summary(cache.label)
	if line != "":
		ModLoaderLog.info("%s: %s" % [cache.title, line], LOG_NAME)


func sent_to(steam_id: int) -> Dictionary:
	return _sent.get(steam_id, {})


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
		"%d states, %d with run parts (%s: %s), %d view only (%s), largest %s"
		% [
			screen.states,
			screen.run_states,
			_size(screen.run_bytes),
			", ".join(parts),
			screen.states - screen.run_states,
			_size(screen.view_bytes),
			_size(screen.largest),
		]
	)


func _count(offer: Array, view_bytes: int) -> void:
	if not stats.has(offer[0]):
		stats[offer[0]] = {
			"states": 0, "run_states": 0, "run_bytes": 0, "view_bytes": 0, "largest": 0,
			"parts": {},
		}
	var screen: Dictionary = stats[offer[0]]
	var bytes: int = offer[3] + view_bytes
	screen.states += 1
	screen.largest = int(max(screen.largest, bytes))
	if offer[2].empty():
		screen.view_bytes += bytes
		return
	screen.run_states += 1
	screen.run_bytes += bytes
	for key in offer[2]:
		screen.parts[key] = screen.parts.get(key, 0) + 1


static func _size(bytes: int) -> String:
	return "%d B" % bytes if bytes < 1024 else "%.1f KB" % (bytes / 1024.0)
