extends Reference
# Suite run_delta: run parts sent as patches against what each peer has, items by id and hot
# values (sync/run_sender.gd, sync/run_store.gd, sync/run_pipeline.gd) on the fixture run
# (run_fixture.gd): the replay's three sequences exact under the oracle after every state, every
# way a patch can fail ends in "part needed" and an exact state, resync and held bodies, two peers
# on different versions, tracked values and a paid reroll in the real shop, hot values as the
# game's deserialize sets them, an item whose base differs on the client, and the depth guard.

const Protocol := preload("res://mods-unpacked/einfluffles-BrotatoTogether/net/protocol.gd")
const StateStream := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/state_stream.gd"
)
const RunCache := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_cache.gd")
const RunDiff := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_diff.gd")
const JsonDepth := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/json_depth.gd")
const RunGearIds := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_gear_ids.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunSender := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_sender.gd")
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunStore := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_store.gd")
const UpgradesSync := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/upgrades_sync.gd"
)
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const Replay := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay.gd")
const ReplayReport := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay_report.gd")
const Sequences := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay_sequences.gd")
const SessionScript := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/session.gd")
const BattleRun := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/battle_run.gd")
const RunFixture := preload("res://mods-unpacked/einfluffles-TogetherTests/run_fixture.gd")
const StateStreamTests := preload(
	"res://mods-unpacked/einfluffles-TogetherTests/state_stream_tests.gd"
)
const P1 := 4646
const P2 := 4747
const BUNNY := "item_dangerous_bunny"
const LATE_ITEMS := 240  # per player for the late run's numbers, every other one cursed
const WAVES := 3  # wave to wave states of the fixture's saves sequence

var t: Node
var _fixture = RunFixture.new()


# One host (a RunCache and a RunSender, the host's RunGearIds cleared) and a RunStore per peer
# whose RUN_NEED requests are kept here (answer() hands them to the sender).
class Link:
	extends Reference
	var cache = RunCache.new("delta")
	var sender = RunSender.new()
	var stores := {}
	var asked := []  # [peer, keys, full ids]

	func _init(peers: Array) -> void:
		RunPipeline.host_gear_ids().clear()
		sender.reset()
		for peer in peers:
			stores[peer] = RunStore.new()
			stores[peer].connect("parts_needed", self, "_on_needed", [peer])

	func _on_needed(keys: Array, full_ids: Array, peer: int) -> void:
		asked.append([peer, keys, full_ids])

	func update(data: Dictionary) -> void:
		cache.update(data)
		sender.offer(cache)

	# The run the peer gets, as it comes off the wire; recorded as sent.
	func send(peer: int) -> Dictionary:
		var run: Dictionary = sender.run_for(peer)
		sender.commit(peer)
		return bytes2var(var2bytes(run), false)

	# The peer's store takes run; its run state ({} when incomplete).
	func take(peer: int, run: Dictionary) -> Dictionary:
		var store = stores[peer]
		if not store.ingest(run):
			return {}
		return store.state_for(run.ids)

	func answer() -> void:
		for request in asked:
			sender.need(request[0], request[1], request[2])
		asked.clear()


# A client's transport for a real Session: messages counted, not sent.
class ClientTransport:
	extends Node
	signal lobby_left
	const CHANNEL_RELIABLE := 0
	var host_id := 11
	var local_id := 12
	var sent := 0

	func is_active() -> bool:
		return true

	func is_host() -> bool:
		return false

	func get_persona_name(_steam_id: int) -> String:
		return "client"

	func send(_steam_id: int, _channel: int, _data: PoolByteArray) -> void:
		sent += 1

	func connection_status(_steam_id: int) -> Dictionary:
		return {}


# The host's session as RunSender.setup sees it, with the full resyncs it was asked for.
class HostSession:
	extends "res://mods-unpacked/einfluffles-TogetherTests/state_stream_tests.gd".FakeSession
	signal peer_removed(steam_id)
	var resyncs := []

	func request_resync(steam_id: int) -> void:
		resyncs.append(steam_id)


# A provider of one heavy section over a Link's cache and sender, as ShopSync is.
class Provider:
	extends Reference
	var link = null
	var key := "a"

	func state_key(_section: int) -> String:
		return key

	func state_body(_section: int):
		link.sender.offer(link.cache)
		return {"run": link.cache.all()}

	func state_patch(_section: int, steam_id: int) -> Dictionary:
		return {"run": link.sender.run_for(steam_id)}

	func state_sent(_section: int, steam_id: int) -> void:
		link.sender.commit(steam_id)


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	_fixture.setup(t)
	_test_depth()
	_test_refusals()
	_test_session()
	_test_resync()
	_test_held()
	_test_two_peers()
	_test_half()
	_test_hot_fields()
	_test_hot_path()
	_test_other_base()
	_test_battle_start()
	yield(_test_store_order(), "completed")
	_test_front()
	_test_resync_retry()
	yield(_test_sequences(), "completed")
	_fixture.teardown()
	_fixture.setup(t)
	yield(_late_numbers(), "completed")
	_fixture.teardown()
	yield(_blank_scene(), "completed")


# JSON.parse has no depth limit: a received text nested deeper than JsonDepth.MAX_DEPTH is refused
# before it is parsed (a few hundred thousand levels overflow the stack).
func _test_depth() -> void:
	var limit: int = JsonDepth.MAX_DEPTH
	var part := RunPipeline.encode("g0", RunStateCodec.serialize().players_data[0])
	var inside := "[%s]" % JSON.print(JsonDepth.repeated("[", limit + 10) + "{")
	var cases := [
		["[]", true, "an empty array"],
		[part, true, "a player's part"],
		[_nest(limit), true, "exactly %d levels" % limit],
		[_nest(limit + 1), false, "%d levels" % (limit + 1)],
		[_branches(limit), true, "%d levels, a sibling on each" % limit],
		[_branches(limit + 1), false, "%d levels, a sibling on each" % (limit + 1)],
		[inside, true, "brackets inside a string"],
		["[\"a\\\"[[[\", \"\\\\\", [1]]", true, "escaped quotes and backslashes"],
		["{\"a\":[{\"b\":[]}]}", true, "objects and arrays mixed"],
		["[[]", false, "an unpaired bracket"],
		["[\"]\"", false, "an unpaired bracket next to a string"],
	]
	var wrong := []
	for case in cases:
		if JsonDepth.within(case[0]) != case[1]:
			wrong.append(case[2])
	t._check(wrong.empty(), "depth guard: as JSON nests, strings left out (%s)" % [wrong])
	var deep := _nest(200000)
	var packed := RunStateCodec.pack(deep)
	var started := OS.get_ticks_usec()
	var decoded := RunPipeline.decode(packed.size, packed.data)
	var usec := OS.get_ticks_usec() - started
	t._check(
		decoded[0] == null and "nested deeper" in decoded[1],
		"depth guard: 200000 levels refused before JSON.parse (%d ms)" % (usec / 1000)
	)
	var store = RunStore.new()
	var run := {"ids": {"c": [1, deep.length()]}, "parts": {"c": packed}}
	store.ingest(run)
	t._check(
		store.raws(run.ids).c == null and store.unreadable == 1 and store.has_unreadable(run.ids),
		"depth guard: a whole part nested too deep is unreadable, nothing parsed"
	)
	var readable: bool = not RunStateCodec.parse(RunStateCodec.pack(part)).empty()
	t._check(
		RunStateCodec.parse(packed).empty() and readable,
		"depth guard: the menus' run state too (RunStateCodec.parse)"
	)
	UpgradesSync._show_item(null, deep, "item_bt_none")  # JSON.parse here would end the game
	t._check(true, "depth guard: a crate item's text too (UpgradesSync._show_item)")


static func _nest(levels: int) -> String:
	return JsonDepth.repeated("[", levels) + JsonDepth.repeated("]", levels)


# levels nested arrays, each with an empty array before the next: no long run of "[".
static func _branches(levels: int) -> String:
	var text := "[]"
	for _i in levels - 1:
		text = "[[]," + text + "]"
	return text


# Every way a patch can fail drops the part and asks for it again; the host's answer is the
# part whole, and the client's state is exact.
func _test_refusals() -> void:
	var tests := [
		["the check fails", "check"],
		["its base is not stored", "base"],
		["it does not fit its base", "shape"],
		["it is not readable", "text"],
		["it is nested too deep", "deep"],
		["it has no check", "no check"],
	]
	for test in tests:
		var link := Link.new([P1])
		var data := RunStateCodec.serialize()
		link.update(data)
		link.take(P1, link.send(P1))
		RunData.add_gold(3, 0)
		data = RunStateCodec.serialize()
		link.update(data)
		var run := link.send(P1)
		var part: Dictionary = run.parts.get("p0", {})
		var patched: bool = part.has("base")
		_spoil(part, test[1])
		var state := link.take(P1, run)
		var store = link.stores[P1]
		var asked: Array = link.asked.duplicate(true)
		link.answer()
		var again := link.send(P1)
		var whole: bool = again.parts.has("p0") and not again.parts.p0.has("base")
		state = link.take(P1, again)
		t._check(
			(
				patched
				and asked == [[P1, ["p0"], []]]
				and store.refused == 1
				and whole
				and RunOracle.mismatch(data, state).empty()
			),
			"wrong patch, %s: part needed, sent whole, exact (%s)" % [test[0], asked]
		)
		RunData.add_gold(-3, 0)


static func _spoil(part: Dictionary, how: String) -> void:
	match how:
		"check":
			part.check += 1
		"base":
			part.base = [part.base[0] + 1, part.base[1]]
		"shape":
			var packed := RunStateCodec.pack('["a", [[0, ["=", 1]]]]')
			part.size = packed.size
			part.data = packed.data
		"text":
			var packed := RunStateCodec.pack('["d", {"gold": ')
			part.size = packed.size
			part.data = packed.data
		"deep":
			var packed := RunStateCodec.pack(_nest(300))
			part.size = packed.size
			part.data = packed.data
		"no check":
			part.erase("check")


# The client side through a session: a refused patch is a RUN_NEED to the host, not a resync,
# until NEED_WAIT_MSEC passed; the host takes RUN_NEED, forgets the part for that peer and resends
# the active section to it, and ignores malformed requests.
func _test_session() -> void:
	var link := Link.new([P1])
	var store = link.stores[P1]
	var client := StateStreamTests.FakeSession.new()
	client.transport = StateStreamTests.FakeTransport.new()
	client.host = false
	client.peers[client.transport.host_id] = {"ready": true}
	store.session = client
	link.update(RunStateCodec.serialize())
	store.take(link.send(P1), "test")
	RunData.add_gold(1, 0)
	link.update(RunStateCodec.serialize())
	var run := link.send(P1)
	run.parts.p0.check += 1
	var taken: bool = store.take(run, "test")
	var sent: Array = client.sent[0] if client.sent.size() == 1 else []
	t._check(
		(
			not taken
			and client.resyncs_asked == 0
			and sent.size() == 3
			and sent[1] == Protocol.Msg.RUN_NEED
			and var2str(sent[2]) == var2str({"keys": ["p0"], "full": []})
		),
		"session: a refused patch sends RUN_NEED for the part, no resync (%s)" % [sent]
	)
	store.take(run, "test")
	t._check(client.sent.size() == 1, "session: asked once until the part comes whole")
	store._needed.p0 -= RunStore.NEED_WAIT_MSEC + 1
	store.take(run, "test")
	t._check(client.resyncs_asked == 1, "session: no whole part in time: a full resync")
	client.free()

	var host := HostSession.new()
	host.transport = StateStreamTests.FakeTransport.new()
	host.peers[P1] = {"ready": true}
	var stream: Node = StateStream.new()
	stream.setup(host)
	var provider := Provider.new()
	provider.link = link
	stream.register_provider(StateStream.RUN_SHOP, provider, 0.1, true)
	stream.register_provider(StateStream.UPGRADES, Provider.new())
	stream._providers[StateStream.UPGRADES].provider.key = ""
	stream.step(1.0)  # both checked: the shop active, the panels not
	host.sent.clear()
	var sender = link.sender
	sender.setup(host, stream)
	var before: int = sender.needs
	for body in [null, {"keys": "p0", "full": []}, {"keys": ["p0"]}, {"keys": [], "full": 3}]:
		host.emit_signal("message", P1, Protocol.Msg.RUN_NEED, body)
	var too_many := []
	too_many.resize(RunSender.MAX_NEED_KEYS + 1)
	host.emit_signal("message", P1, Protocol.Msg.RUN_NEED, {"keys": too_many, "full": []})
	t._check(sender.needs == before, "host: malformed RUN_NEED bodies are ignored")
	host.emit_signal("message", P1, Protocol.Msg.RUN_NEED, {"keys": ["p0", 7], "full": []})
	t._check(
		(
			sender.needs == before + 1
			and not sender.sent_to(P1).has("p0")
			and stream._providers[StateStream.RUN_SHOP].dirty.has(P1)
			and not stream._providers[StateStream.UPGRADES].dirty.has(P1)
			and host.resyncs.empty()
		),
		"host: RUN_NEED forgets the part for that peer and resends the active section only"
	)
	stream.step(1.0)
	var resent: Array = host.sent[0][2] if host.sent.size() == 1 else []
	var p0 = resent[2].run.parts.get("p0", {}) if resent.size() == 3 else {}
	t._check(
		not p0.empty() and not p0.has("base"),
		"host: the resend carries the part whole (%d messages)" % host.sent.size()
	)
	provider.key = ""  # the shop closed, the stream has not checked it since
	host.emit_signal("message", P1, Protocol.Msg.RUN_NEED, {"keys": ["p1"], "full": []})
	t._check(
		host.resyncs == [P1] and not stream._providers[StateStream.RUN_SHOP].dirty.has(P1),
		"host: with no shop or panels to resend (also one closed since its last check), a resync"
	)
	var logged: Array = sender._need_logs.get(P1, [])
	t._check(
		logged.size() == 2 and logged[1] == 1,
		"host: RUN_NEED warnings at most one per peer and interval, the others counted (%s)" % [logged]
	)
	var named: String = link.cache.parts.g0.ids[0] if not link.cache.parts.g0.ids.empty() else ""
	var long := JsonDepth.repeated("x", RunSender.MAX_ID_LENGTH + 1)
	sender.need(P1, [], [named, long, "item_bt_named_nowhere"])
	var full: Dictionary = sender._full.get(P1, {})
	t._check(
		named != "" and full.keys() == [named],
		"host: ids in full only when short and named by a part (%s)" % [full.keys()]
	)
	stream.free()
	host.free()
	RunData.add_gold(-1, 0)


# A resync (peer_ready forgets the peer) sends every part whole, and the bases again; the client
# keeps working with what it had.
func _test_resync() -> void:
	var link := Link.new([P1])
	link.update(RunStateCodec.serialize())
	var first := link.send(P1)
	link.take(P1, first)
	RunData.add_gold(2, 1)
	var data := RunStateCodec.serialize()
	link.update(data)
	link.sender.forget(P1)
	var run := link.send(P1)
	var whole: bool = run.parts.size() == run.ids.size()
	for key in run.parts:
		whole = whole and not run.parts[key].has("base")
	var state := link.take(P1, run)
	t._check(
		(
			whole
			and run.get("bases", {}).size() == first.get("bases", {}).size()
			and RunOracle.mismatch(data, state).empty()
		),
		"resync: every part whole, the bases again, exact"
	)
	RunData.add_gold(-2, 1)


# A heavy section held for a peer (Steam's queue) builds no body for it, and a body built and not
# sent (message_for) records nothing: the body the peer gets later is made against what it has.
func _test_held() -> void:
	var link := Link.new([P1, P2])
	var session := StateStreamTests.FakeSession.new()
	session.transport = StateStreamTests.FakeTransport.new()
	session.peers[P1] = {"ready": true}
	session.peers[P2] = {"ready": true}
	var stream: Node = StateStream.new()
	stream.setup(session)
	var provider := Provider.new()
	provider.link = link
	stream.register_provider(StateStream.RUN_SHOP, provider, 0.1, true)
	link.update(RunStateCodec.serialize())
	stream.step(1.0)
	for message in _sent(session):
		link.take(message[0], message[1][2].run)
	var record: Dictionary = link.sender.sent_to(P1)
	session.transport.statuses[P1] = {"pending_reliable": StateStream.HOLD_BYTES + 1}
	var to_p2 := 0
	for p in [0, 1]:
		RunData.add_gold(1, p)
		link.update(RunStateCodec.serialize())
		provider.key = "a%d" % p
		stream.step(1.0)
		for message in _sent(session):
			if message[0] == P2:
				to_p2 += 1
				link.take(P2, message[1][2].run)
			else:
				to_p2 -= 100
	stream.message_for(StateStream.RUN_SHOP, P1)
	var kept: bool = link.sender.sent_to(P1).hash() == record.hash()
	session.transport.statuses.erase(P1)
	var data := RunStateCodec.serialize()
	stream.step(1.0)
	var sent := _sent(session)
	var body: Dictionary = sent[0][1][2] if sent.size() == 1 and sent[0][0] == P1 else {}
	var state: Dictionary = link.take(P1, body.run) if not body.empty() else {}
	var keys: Array = body.run.parts.keys() if not body.empty() else []
	keys.sort()
	t._check(
		(
			to_p2 == 2
			and kept
			and keys == ["p0", "p1"]
			and body.run.parts.p0.has("base")
			and RunOracle.mismatch(data, state).empty()
		),
		"held: nothing recorded for the held peer, then one body against what it has (%s)" % [keys]
	)
	stream.free()
	session.free()
	for p in [0, 1]:
		RunData.add_gold(-1, p)


func _sent(session: Node) -> Array:
	var messages := []
	for sent in session.sent:
		if sent[1] == Protocol.Msg.STATE:
			messages.append([sent[0], sent[2]])
	session.sent.clear()
	return messages


# Two peers on different versions of a part get a patch each, against the version each has.
func _test_two_peers() -> void:
	var link := Link.new([P1, P2])
	link.update(RunStateCodec.serialize())
	for peer in [P1, P2]:
		link.take(peer, link.send(peer))
	RunData.add_gold(4, 0)
	link.update(RunStateCodec.serialize())
	link.take(P1, link.send(P1))
	RunData.add_gold(5, 0)
	var data := RunStateCodec.serialize()
	link.update(data)
	var runs := {}
	var exact := true
	for peer in [P1, P2]:
		runs[peer] = link.send(peer)
		exact = exact and RunOracle.mismatch(data, link.take(peer, runs[peer])).empty()
	var bases := [runs[P1].parts.p0.get("base"), runs[P2].parts.p0.get("base")]
	t._check(
		exact and bases[0] != null and bases[1] != null and bases[0] != bases[1],
		"two peers on different versions: a patch each against its own, both exact (%s)" % [bases]
	)
	RunData.add_gold(-9, 0)


# A change that is not under half the part goes whole; no change at all goes as {}.
func _test_half() -> void:
	var link := Link.new([P1])
	var data := RunStateCodec.serialize()
	link.update(data)
	link.take(P1, link.send(P1))
	link.update(data)
	var same := link.send(P1)
	var changed: Dictionary = data.duplicate(true)
	var items: Array = changed.players_data[1].items
	for i in items.size():
		items[i] = {"my_id": "item_bt_other_%d" % i, "charge": i}
	link.update(changed)
	var run := link.send(P1)
	var state := link.take(P1, run)
	t._check(same.empty(), "half: an unchanged run goes as {}")
	t._check(
		run.parts.has("g1") and not run.parts.g1.has("base") and not state.empty(),
		"half: a part replaced whole goes whole"
	)


# A BATTLE_START no screen resends: one whose part is refused, or dropped when it is read (an id
# whose base differs here), asks for a full resync.
func _test_battle_start() -> void:
	var client := StateStreamTests.FakeSession.new()
	client.transport = StateStreamTests.FakeTransport.new()
	client.host = false
	var link := Link.new([P1])
	var store = link.stores[P1]
	store.session = client
	link.update(RunStateCodec.serialize())
	var first := {"run": link.send(P1)}
	var took: bool = BattleRun.take(store, first)
	RunData.add_gold(1, 0)
	link.update(RunStateCodec.serialize())
	var refused := {"run": link.send(P1)}
	refused.run.parts.p0.check += 1
	var waited: bool = not BattleRun.take(store, refused)
	t._check(
		took and waited and client.resyncs_asked == 1,
		"battle start: a refused patch asks for a full resync, not only for the part"
	)
	var other = ItemService.items[7]
	RunData.add_item(other, 0)
	var fresh := Link.new([P1])
	var data := RunStateCodec.serialize()
	fresh.update(data)
	other.value += 1  # the client's base of it, taken now, differs
	fresh.stores[P1].session = client
	var start := {"run": fresh.send(P1)}
	var took_new: bool = BattleRun.take(fresh.stores[P1], start)
	var state := BattleRun.state(fresh.stores[P1], start)
	other.value -= 1
	t._check(
		took_new and state.empty() and client.resyncs_asked == 2 and fresh.asked.size() > 0,
		"battle start: a part dropped as it is read asks for the part and a full resync"
	)
	client.free()
	RunData.add_gold(-1, 0)


# A run ingested again later (ids_for, a pending body) changes nothing the newest bodies rely on:
# its whole parts go behind the newest versions, a patch that no longer fits asks nothing, and an
# open request stays open. A whole part of an id already stored (a resync, a peer's variant)
# replaces it. An offer built and not sent is not recorded when a later body goes out.
func _test_store_order():
	var link := Link.new([P1])
	var store = link.stores[P1]
	link.update(RunStateCodec.serialize())
	var old := link.send(P1)
	link.take(P1, old)
	for gold in [1, 2]:
		RunData.add_gold(gold, 0)
		link.update(RunStateCodec.serialize())
		link.take(P1, link.send(P1))
	var newest: Array = store._parts.p0[0].id
	store._parts.p0.resize(1)  # the old version is gone
	store.ingest(old, false)
	t._check(
		store._parts.p0[0].id == newest and store._parts.p0.size() == 2 and link.asked.empty(),
		"store: an older run ingested again goes behind the newest version"
	)
	var stale := link.send(P1)  # nothing changed: {}
	RunData.add_gold(4, 0)
	var data := RunStateCodec.serialize()
	link.update(data)
	link.sender.run_for(P1)  # built, never sent
	yield(t.get_tree(), "idle_frame")
	link.sender.commit(P1)  # a later null body's state_sent
	var record: Dictionary = link.sender.sent_to(P1)
	var run := link.send(P1)
	t._check(
		stale.empty() and run.parts.p0.has("base") and record.p0 == newest,
		"sender: an offer of an earlier frame is not recorded as sent"
	)
	var state := link.take(P1, run)
	var version: Dictionary = store._find("p0", run.ids.p0)
	version.raw = {"tampered": true}
	link.sender.forget(P1)
	state = link.take(P1, link.send(P1))
	t._check(
		not store.raws({"p0": run.ids.p0}).p0.has("tampered")
		and RunOracle.mismatch(data, state).empty(),
		"store: a whole part replaces the stored version of its id (a resync mends it)"
	)
	RunData.add_gold(-7, 0)


# A patch whose target version the client already holds (a value set back) moves that version to
# the front: it is what the host makes its next patch against. A run that makes no run state at a
# battle start asks for a resync once, not with every resync's start again.
func _test_front() -> void:
	var link := Link.new([P1])
	var store = link.stores[P1]
	link.update(RunStateCodec.serialize())
	link.take(P1, link.send(P1))
	var first: Array = store._parts.p0[0].id
	RunData.add_gold(3, 0)
	link.update(RunStateCodec.serialize())
	link.take(P1, link.send(P1))
	RunData.add_gold(-3, 0)
	var data := RunStateCodec.serialize()
	link.update(data)
	var run := link.send(P1)
	var state := link.take(P1, run)
	t._check(
		run.parts.p0.has("base")
		and store._parts.p0[0].id == first
		and RunOracle.mismatch(data, state).empty(),
		"store: a patch to a version already held moves it to the front"
	)
	var client := StateStreamTests.FakeSession.new()
	client.host = false
	var lone = RunStore.new()
	lone.session = client
	var common := RunStateCodec.pack(JSON.print({"has_run_state": true}))
	var empty := RunStateCodec.pack("{}")
	var bad := {
		"ids": {"c": [1, 2], "s": [3, 2], "t": [4, 2]},
		"parts": {"c": common, "s": empty, "t": empty},
	}
	for _i in 2:
		BattleRun.state(lone, {"run": bad.duplicate(true)})
	t._check(client.resyncs_asked == 1, "battle start: a run with no run state: one resync")
	client.free()


# A client's resync asked for within the interval of the last one goes out once it passed.
func _test_resync_retry() -> void:
	var session: Node = SessionScript.new()
	session.transport = ClientTransport.new()
	var host: int = session.transport.host_id
	session.peers[host] = {
		"name": "host", "ready": true, "rtt_ms": -1, "answer_ms": -1,
		"last_seen_msec": OS.get_ticks_msec(), "resync": false, "last_resync_msec": -10000,
	}
	session.ask_resync()
	session.ask_resync()
	var sent: int = session.transport.sent
	session.process_resyncs(OS.get_ticks_msec())
	var early: int = session.transport.sent
	session.peers[host].last_resync_msec -= session.RESYNC_INTERVAL_MSEC
	session.process_resyncs(OS.get_ticks_msec())
	t._check(
		sent == 1 and early == 1 and session.transport.sent == 2 and not session.peers[host].resync,
		"session: a resync asked for too soon goes out after the interval (%d, %d, %d)"
		% [sent, early, session.transport.sent]
	)
	session.transport.free()
	session.free()


# _set_hot sets each hot value as PlayerRunData.deserialize sets it on a new player: the same
# value and type, also for values the part lacks.
func _test_hot_fields() -> void:
	var raw: Dictionary = RunOracle.parsed(RunStateCodec.serialize()).players_data[0]
	var moved: Dictionary = raw.duplicate(true)
	var deltas := {
		"gold": 5, "current_xp": 1.5, "current_level": 1, "current_health": -1,
		"max_health_end_of_wave": 2, "meca_parts": 1, "chal_recycling_current": 1,
		"consumables_picked_up_this_run": 1, "curse_locked_shop_items_pity": 1,
		"remaining_ban_token": 1,
	}
	for field in RunStore.HOT:
		moved[field] = float(raw.get(field, 0)) + deltas[field]
	var cases := {"every hot value moved": moved}
	var lacking: Dictionary = moved.duplicate(true)
	for field in ["current_health", "max_health_end_of_wave", "meca_parts"]:
		lacking.erase(field)
	lacking.erase("curse_locked_shop_items_pity")
	cases["optional ones missing"] = lacking
	var no_ban: Dictionary = moved.duplicate(true)
	no_ban.erase("uses_ban")
	cases["without uses_ban"] = no_ban
	for label in cases:
		var full := PlayerRunData.new().deserialize(cases[label].duplicate(true))
		var hot := PlayerRunData.new().deserialize(raw.duplicate(true))
		RunStore._set_hot(hot, cases[label])
		var differ := []
		for field in RunStore.HOT:
			var a = full.get(field)
			var b = hot.get(field)
			if typeof(a) != typeof(b) or a != b:
				differ.append("%s %s/%s" % [field, a, b])
		t._check(differ.empty(), "hot values, %s: as deserialize sets them (%s)" % [label, differ])
	var fields := PoolStringArray(RunStore.HOT)
	print("  info: hot values: %s" % ", ".join(fields))


# A player part patched in hot values only sets them on the kept PlayerRunData, also over two
# patches before the next state_for; any other change deserializes the player.
func _test_hot_path() -> void:
	var link := Link.new([P1])
	var store = link.stores[P1]
	link.update(RunStateCodec.serialize())
	var state := link.take(P1, link.send(P1))
	var player = state.players_data[0]
	var hot_before: int = store.hot_set
	var data := {}
	for change in ["gold", "xp"]:
		if change == "gold":
			RunData.add_gold(7, 0)
		else:
			RunData.players_data[0].current_xp += 2.0
		data = RunStateCodec.serialize()
		link.update(data)
		store.ingest(link.send(P1))
	var ids: Dictionary = link.sender.sent_to(P1)
	state = store.state_for(ids)
	var kept: bool = state.players_data[0] == player
	t._check(
		(
			kept
			and store.hot_set == hot_before + 1
			and store.changed_players() == [0]
			and not store.gear_changed(0)
			and state.players_data[0].gold == RunData.players_data[0].gold
			and RunOracle.mismatch(data, state).empty()
		),
		"hot path: gold then xp, one state_for: the player kept, values set, exact"
	)
	RunData.players_data[0].effects[Keys.stat_luck_hash] += 3
	data = RunStateCodec.serialize()
	link.update(data)
	state = link.take(P1, link.send(P1))
	t._check(
		(
			not state.empty()
			and state.players_data[0] != player
			and store.hot_set == hot_before + 1
			and RunOracle.mismatch(data, state).empty()
		),
		"hot path: an effect changed: the player deserialized again, exact"
	)
	RunData.players_data[0].effects[Keys.stat_luck_hash] -= 3
	RunData.add_gold(-7, 0)
	RunData.players_data[0].current_xp -= 2.0


# The client's game has another base for an item id (a resource changed on one side): it asks for
# the part with that id in full; the host sends that peer a variant, by id but for that item, and
# patches against it from then on. Exact all along.
func _test_other_base() -> void:
	var resource = ItemService.items[5]
	var my_id: String = resource.my_id
	RunData.add_item(resource, 0)
	var link := Link.new([P1])
	var data := RunStateCodec.serialize()
	link.update(data)  # the host's bases are taken here
	resource.value += 1
	var run := link.send(P1)
	var state := link.take(P1, run)
	var asked: Array = link.asked.duplicate(true)
	link.answer()
	run = link.send(P1)
	state = link.take(P1, run)
	resource.value -= 1
	var keys := []
	var full := true
	for request in asked:
		keys.append_array(request[1])
		full = full and request[2] == [my_id]
	var part = run.parts.get("g0", {})
	t._check(
		(
			"g0" in keys
			and full
			and not part.empty()
			and not part.has("base")
			and RunOracle.mismatch(data, state).empty()
		),
		"other base: the part asked for with the id in full, then exact (%s)" % [asked]
	)
	RunData.add_gold(6, 0)
	RunData.add_item(ItemService.items[3], 0)
	data = RunStateCodec.serialize()
	link.update(data)
	run = link.send(P1)
	state = link.take(P1, run)
	t._check(
		(
			run.parts.get("g0", {}).has("base")
			and link.asked.empty()
			and RunOracle.mismatch(data, state).empty()
		),
		"other base: later changes are patches against the peer's own version, exact"
	)
	RunData.add_gold(-6, 0)


# The replay's three sequences on the fixture through the production code: exact after every
# state, nothing asked for again, patches after the first state; a patched part's entries
# expanded from its base's equal a whole expansion; in the real shop a reroll moves t by one value
# (a counting item) and a paid reroll takes the hot path with the right gold.
func _test_sequences():
	var sequences = Sequences.new(t.get_tree())
	RunData.add_item(Sequences.find(ItemService.items, BUNNY), 0)
	var saves := []
	for wave in WAVES:
		RunData.current_wave += 1
		RunData.add_gold(11, wave % 2)
		RunData.players_data[1].current_health -= 1
		RunData.add_item(ItemService.items[wave * 5 + 2], wave % 2)
		saves.append({"label": "wave %d" % RunData.current_wave, "run": _parsed_run()})
	var captured := [sequences.capture_saves(saves)]
	var shop = sequences.capture_shop()
	if shop is GDScriptFunctionState:
		shop = yield(shop, "completed")
	captured.append(shop)
	yield(_test_real_shop(), "completed")
	captured.append(sequences.capture_levelup())
	for seq in captured:
		var rows := Replay.replay(seq, true)
		var summary := Replay.summary(rows)
		var bad := []
		var patched := 0
		for row in rows:
			if not row.exact or not row.parts:
				bad.append("%s: %s" % [row.label, row.mismatch])
			for key in row["keys"]:
				patched += 1 if key.ends_with("*") else 0
		t._check(
			bad.empty() and summary.asked == 0 and summary.states > 2 and patched > 0,
			(
				"sequence %s: every state exact (%d), %d patches, none asked again %s"
				% [seq.name, summary.states, patched, bad]
			)
		)
		print("  info: " + ReplayReport.line({"name": seq.name, "rows": rows}))
		_check_expansions(seq)
	for note in sequences.notes:
		print("  info: replay note: " + note)


func _parsed_run() -> Dictionary:
	return RunOracle.parsed(RunStateCodec.serialize())


# Every patched version's entries expanded from its base's value equal a whole expansion.
func _check_expansions(seq: Dictionary) -> void:
	var link := Link.new([P1])
	var store = link.stores[P1]
	var checked := 0
	var differ := []
	for step in seq.steps:
		link.update(step.data)
		var run := link.send(P1)
		link.take(P1, run)
		for key in run.parts:
			if not run.parts[key].has("base") or not RunGearIds.has_entries(key):
				continue
			var version: Dictionary = store._find(key, run.ids[key])
			var whole: Dictionary = store.gear_ids.expand_part(key, version.raw)
			checked += 1
			if not RunDiff.same(version.value, whole.value, RunDiff.STRICT):
				differ.append("%s %s" % [step.label, key])
	t._check(
		checked > 0 and differ.empty(),
		"%s: %d patched gear parts expanded from their base equal whole ones %s"
		% [seq.name, checked, differ]
	)


# In the real shop (capture_shop left it current): a reroll with a counting item moves t by one
# value; a paid reroll changes the player's gold only, which the client sets without a deserialize.
func _test_real_shop():
	var shop: Node = t.get_tree().current_scene
	var link := Link.new([P1])
	var store = link.stores[P1]
	link.update(RunStateCodec.serialize(Sequences.shop_args(shop)))
	var state := link.take(P1, link.send(P1))
	var player = state.players_data[0] if not state.empty() else null
	shop._free_rerolls[0] = 0
	var gold: int = RunData.get_player_gold(0)
	var hot_before: int = store.hot_set
	shop._on_RerollButton_pressed(0)
	yield(t.get_tree(), "idle_frame")
	var data := RunStateCodec.serialize(Sequences.shop_args(shop))
	link.update(data)
	var run := link.send(P1)
	state = link.take(P1, run)
	var tracked = _decoded(run.parts.get("t", {}))
	var sets := _sets(tracked)
	t._check(
		run.parts.get("t", {}).has("base") and sets.size() == 1 and typeof(sets[0]) == TYPE_REAL,
		"real shop: a reroll with a counting item moves t by one value (%s)" % [sets]
	)
	t._check(
		(
			RunData.get_player_gold(0) < gold
			and run.parts.get("p0", {}).has("base")
			and store.hot_set == hot_before + 1
			and state.players_data[0] == player
			and state.players_data[0].gold == RunData.get_player_gold(0)
			and RunOracle.mismatch(data, state).empty()
		),
		"real shop: a paid reroll takes the hot path, the gold is right, exact"
	)


static func _decoded(part: Dictionary):
	if not part.has("size"):
		return null
	return RunPipeline.decode(part.size, part.data)[0]


# The values of a patch's "=" nodes.
static func _sets(node) -> Array:
	var found := []
	if typeof(node) != TYPE_ARRAY or node.empty():
		return found
	match node[0]:
		RunDiff.SET:
			found.append(node[1])
		RunDiff.DICT:
			for key in node[1]:
				found.append_array(_sets(node[1][key]))
		RunDiff.ELEMENTS:
			for pair in node[1]:
				found.append_array(_sets(pair[1]))
		RunDiff.SPLICE:
			found.append_array(node[3])
	return found


# The fixture with a late run's gear (LATE_ITEMS items per player, every other one cursed): the
# three sequences' numbers (printed only; the acceptance numbers come from real saves). Seeded as
# the replay seeds them, so that two builds capture the same states.
func _late_numbers():
	seed(1)
	var curse = ItemService.get_dlc_data_by_id(RunFixture.CURSE_DLC)
	for p in 2:
		for i in LATE_ITEMS:
			var item = ItemService.items[(i * 13 + p) % ItemService.items.size()]
			if i % 2 == 1 and ItemService.can_item_be_cursed(item):
				item = curse.curse_item(item, 0, true, RunFixture.CURSE_MODIFIER)
			RunData.add_item(item, p)
	RunData.current_wave = 40
	var parts := RunPipeline.split(RunStateCodec.serialize())
	var deepest := 0
	for key in parts:
		var text := RunPipeline.encode(key, parts[key])
		var levels := JsonDepth.STEP
		while not JsonDepth.within(text, levels):
			levels += JsonDepth.STEP
		deepest = int(max(deepest, levels))
	var gear := RunPipeline.encode("g0", RunPipeline.compact("g0", parts.g0, RunGearIds.new()))
	var started := OS.get_ticks_usec()
	for _i in 5:
		JsonDepth.within(gear)
	var guard := (OS.get_ticks_usec() - started) / 5
	started = OS.get_ticks_usec()
	for _i in 5:
		JSON.parse(gear)
	print(
		(
			"  info: late parts nest at most %d levels; g0 as sent (%d KB): guard %d usec, parse %d"
			% [deepest, gear.length() / 1024, guard, (OS.get_ticks_usec() - started) / 5]
		)
	)
	var sequences = Sequences.new(t.get_tree())
	var saves := []
	for wave in WAVES:
		RunData.current_wave += 1
		RunData.add_gold(20, 0)
		RunData.add_item(ItemService.items[wave * 3], 1)
		saves.append({"label": "wave %d" % RunData.current_wave, "run": _parsed_run()})
	seed(1)
	var captured := [sequences.capture_saves(saves)]
	seed(1)
	var shop = sequences.capture_shop()
	if shop is GDScriptFunctionState:
		shop = yield(shop, "completed")
	captured.append(shop)
	seed(1)
	captured.append(sequences.capture_levelup())
	for seq in captured:
		var result := {"name": "late " + seq.name, "rows": Replay.measure(seq, 5)}
		print("  info: " + ReplayReport.line(result))
		for row in result.rows:
			print(
				(
					"  info:   %s: %s, %s, host %s ms, client parse %s ms, deserialize %s ms"
					% [
						row.label,
						", ".join(PoolStringArray(row["keys"])),
						ReplayReport.kb(row.bytes),
						ReplayReport.ms(row.host_usec),
						ReplayReport.ms(row.parse_usec),
						ReplayReport.ms(row.deserialize_usec),
					]
				)
			)
		print("  info:   of the later parse, base checks of new ids: %s ms" % _base_checks(seq))


# The client's time in RunGearIds.accept over a sequence's later states (once per id and session:
# the replay's client is new for every sequence).
func _base_checks(seq: Dictionary) -> String:
	var link := Link.new([P1])
	var usec := 0
	for i in seq.steps.size():
		link.update(seq.steps[i].data)
		var run := link.send(P1)
		var started := OS.get_ticks_usec()
		link.stores[P1].gear_ids.accept(run.get("bases", {}))
		if i > 0:
			usec += OS.get_ticks_usec() - started
		link.take(P1, run)
	return ReplayReport.ms(usec)


func _blank_scene():
	var empty := PackedScene.new()
	var root := Node.new()
	empty.pack(root)
	root.free()
	t.get_tree().change_scene_to(empty)
	yield(t.get_tree(), "idle_frame")
