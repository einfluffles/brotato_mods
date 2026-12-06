extends Reference
# For upgrades_change_tests.gd: a change of the tracked values alone (part t) under the level-up
# panels waits for UpgradesSync.TRACKED_HOLD_MSEC (RunCache.alone_msec) before it is sent. Any
# state sent meanwhile carries it, and the next screen's first state gives the client the host's
# exact t. The hold's clock is aged by hand (RunCache._bumped_msec), as _age_safety_net ages the
# safety net's.

const RunCache := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_cache.gd")
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const RunOracle := preload("res://mods-unpacked/einfluffles-RunStateReplay/run_oracle.gd")
const MINES := 20  # Bot-O-Mine's mines under the panels, one a second
const TICK_MSEC := 100  # UpgradesSync.CHECK_INTERVAL
const LABEL := "hold test"  # the next screen's RunCache (its counters are dropped)


# One check after a change of t alone: serialized, nothing sent, rev as it was. The first check
# after the hold sends t alone: found where nearly every check ends (the fingerprint's early
# return), or with safety_net on the safety net's serialization.
static func expect_held(tests, label: String, change: FuncRef, safety_net: bool) -> void:
	var cache = tests._cache
	cache._checked_msec = OS.get_ticks_msec()
	cache._bumped_msec = OS.get_ticks_msec()  # a state just went out
	var serialized: int = cache.serialized
	var rev: int = cache.rev
	var t_id: Array = cache.parts.t.id
	change.call_func()
	tests._stream.step(1.0)
	tests._t._check(
		(
			tests._take().empty()
			and cache.serialized == serialized + 1
			and cache.rev == rev
			and cache.parts.t.id != t_id
		),
		"upgrades change: %s alone is held (serialized, rev kept, nothing sent)" % label
	)
	cache._bumped_msec -= tests._sync.TRACKED_HOLD_MSEC
	if safety_net:
		tests._age_safety_net()
	tests._stream.step(1.0)
	var sent: Array = tests._take()
	var keys: Array = sent[0][2].run.parts.keys() if sent.size() == 1 else []
	var how := "the safety net's serialization" if safety_net else "an unchanged fingerprint"
	tests._t._check(
		(
			sent.size() == 1
			and keys == ["t"]
			and cache.rev == rev + 1
			and cache.serialized == serialized + (2 if safety_net else 1)
			and cache.missed == 0
		),
		"upgrades change: %s goes out alone once the hold passed, on %s (%s)" % [label, how, keys]
	)
	if sent.size() == 1:
		tests._run = tests._run_of(sent)
	tests._check_client("upgrades change: " + label + " after the hold")


# Bot-O-Mine under the panels: MINES mines a second apart, a check every TICK_MSEC (aged clock).
# At most one state per hold (and one for the start) goes out, each with t alone, and after each
# the client's run is the host's (RunOracle). The last mine still held: the next screen's first
# state (a RunCache of its own, as the shop's and BATTLE_START's, through the shared RunSender)
# gives the client the host's exact t, and the panels then send nothing more for it.
static func mines(tests) -> void:
	_only_peer(tests)
	var cache = tests._cache
	var hold: int = tests._sync.TRACKED_HOLD_MSEC
	var states := 0
	var wrong := []  # what was not exact after a state
	var other_keys := []
	cache._bumped_msec = OS.get_ticks_msec()  # a state just went out
	cache._checked_msec = OS.get_ticks_msec()
	var per_mine := 1000 / TICK_MSEC
	for tick in MINES * per_mine:
		if tick % per_mine == 0:
			RunData.add_tracked_value(1, Keys.item_bot_o_mine_hash, 1, 1)  # as bot_o_mine.gd does
		var sent: Array = _tick(tests)
		states += sent.size()
		for message in sent:
			var keys: Array = message[2].run.get("parts", {}).keys()
			if keys != ["t"]:
				other_keys.append(keys)
		if not sent.empty():
			var exact := _mismatch(tests)
			if not exact.empty():
				wrong.append("%d ms: %s" % [tick * TICK_MSEC, exact])
	var most: int = int(ceil(MINES * 1000.0 / hold)) + 1
	tests._t._check(
		states > 0 and states <= most and other_keys.empty(),
		(
			"upgrades change: %d mines a second apart under the panels go out in %d states"
			+ " (at most %d), each with t alone (others: %s)"
		)
		% [MINES, states, most, other_keys]
	)
	tests._t._check(
		wrong.empty(),
		"upgrades change: after each of them the client's run is the host's (%s)" % [wrong]
	)
	cache._bumped_msec -= hold
	_tick(tests)
	tests._t._check(
		cache._held_msec == 0 and _mismatch(tests).empty(),
		"upgrades change: the last mines go out once the hold passed, the client's run exact"
	)
	cache._bumped_msec = OS.get_ticks_msec()  # a state just went out
	RunData.add_tracked_value(1, Keys.item_bot_o_mine_hash, 1, 1)
	var rev: int = cache.rev
	var sent: Array = _tick(tests)
	tests._t._check(
		sent.empty() and cache.rev == rev and not _mismatch(tests).empty(),
		"upgrades change: a mine right after a state is held, the client's t one behind"
	)
	_next_screen(tests)
	_expect_settled(tests, "the next screen", rev)
	tests._check_client("upgrades change: Bot-O-Mine under the panels")


# During a hold, a state sent for another reason carries the held t: a view change (to every
# peer, rev as it was), a resync (peer_ready) and a resend (RunSender.need). Once the hold has
# passed, nothing more goes out for it.
static func rides(tests) -> void:
	_only_peer(tests)
	var cache = tests._cache
	var other = tests._ui._get_player_container(1)
	_held_mine(tests)
	var rev: int = cache.rev
	other.carousel.index = 1 - other.carousel.index
	var sent: Array = _tick(tests)
	var keys: Array = sent[0][2].run.get("parts", {}).keys() if sent.size() == 1 else []
	tests._t._check(
		sent.size() == 1 and keys == ["t"] and cache.rev == rev and _mismatch(tests).empty(),
		"upgrades change: a page flip during the hold carries the held t, rev kept (%s)" % [keys]
	)
	_expect_settled(tests, "a page flip", rev)
	_held_mine(tests)
	rev = cache.rev
	# A real peer_ready reaches the stream and every provider. The fake session's reaches only the
	# test stream (its resync), so the panels' handler is called by hand; nothing else listens to
	# it, so no BattleHost BATTLE_START commits t here.
	tests._stream.session.emit_signal("peer_ready", tests.PEER)
	tests._sync._on_peer_ready(tests.PEER)
	tests._stream.step(0.0)
	sent = tests._take()
	keys = sent[0][2].run.get("parts", {}).keys() if sent.size() == 1 else []
	tests._t._check(
		sent.size() == 1 and keys.has("t") and cache.rev == rev and _mismatch(tests).empty(),
		"upgrades change: a resync during the hold carries the held t, rev kept (%s)" % [keys]
	)
	_expect_settled(tests, "a resync", rev)
	_held_mine(tests)
	rev = cache.rev
	var sender = tests._sync.run_sender
	var stream = sender._stream
	sender._stream = tests._stream  # the stream the panels go through here
	sender.need(tests.PEER, ["g0"], [])
	sender._stream = stream
	sent = _tick(tests)
	keys = sent[0][2].run.get("parts", {}).keys() if sent.size() == 1 else []
	tests._t._check(
		sent.size() == 1 and keys.has("t") and cache.rev == rev and _mismatch(tests).empty(),
		"upgrades change: a resend (RunSender.need) during the hold carries the held t (%s)"
		% [keys]
	)
	_expect_settled(tests, "a resend", rev)
	other.carousel.index = 1 - other.carousel.index
	sent = _tick(tests)
	if not sent.empty():
		tests._run = tests._run_of(sent)
	tests._check_client("upgrades change: held t riding along")


# A mine laid right after a state: held, nothing sent.
static func _held_mine(tests) -> void:
	tests._cache._bumped_msec = OS.get_ticks_msec()
	RunData.add_tracked_value(1, Keys.item_bot_o_mine_hash, 1, 1)
	tests._t._check(
		_tick(tests).empty() and tests._cache._held_msec > 0,
		"upgrades change: a mine right after a state is held"
	)


# The held t went to the peer with another state: once the hold has passed, no state goes out
# for it and rev stays.
static func _expect_settled(tests, how: String, rev: int) -> void:
	tests._cache._bumped_msec -= tests._sync.TRACKED_HOLD_MSEC
	var sent: Array = _tick(tests)
	tests._t._check(
		sent.empty() and tests._cache.rev == rev and tests._cache._held_msec == 0,
		"upgrades change: after %s the hold ends without another state (%d sent)"
		% [how, sent.size()]
	)
	if not sent.empty():
		tests._run = tests._run_of(sent)


# Records of other suites' peers would keep every hold (RunSender.all_have): PEER is the only one,
# the others are forgotten as a peer that left is. Later suites must not rely on earlier records.
static func _only_peer(tests) -> void:
	var sender = tests._sync.run_sender
	for steam_id in sender._sent.keys():
		if steam_id != tests.PEER:
			sender.forget(steam_id)


# One check of the stream TICK_MSEC later (the hold's and the safety net's clocks aged by it):
# what it sent, the client's store fed.
static func _tick(tests) -> Array:
	tests._cache._bumped_msec -= TICK_MSEC
	tests._cache._checked_msec -= TICK_MSEC
	tests._stream.step(tests._sync.CHECK_INTERVAL)
	return tests._take()


# The paths where the client's run (what it was sent last) differs from the host's now.
static func _mismatch(tests) -> Array:
	var state: Dictionary = tests._client.state_for(tests._client_ids)
	return RunOracle.mismatch(RunStateCodec.serialize(), state)


static func _next_screen(tests) -> void:
	var sender = tests._sync.run_sender
	var next = RunCache.new(LABEL)
	next.refresh(tests._main)
	sender.offer(next)
	var run: Dictionary = sender.run_for(tests.PEER)
	sender.commit(tests.PEER)
	sender.summary(LABEL)
	var ingested: bool = tests._client.ingest(run)
	tests._client_ids = run.get("ids", {})  # what the client's run is now
	var state: Dictionary = tests._client.state_for(run.get("ids", {}))
	var exact: Array = RunOracle.mismatch(RunStateCodec.serialize(), state)
	var want = RunOracle.expected(RunStateCodec.serialize()).get("tracked_item_effects")
	var got = RunOracle.reread(state).get("tracked_item_effects")
	tests._t._check(
		(
			ingested
			and run.get("parts", {}).has("t")
			and exact.empty()
			and want != null
			and RunOracle.same(want, got)
		),
		(
			"upgrades change: the next screen's first state gives the client the host's"
			+ " tracked values exactly (parts %s, run %s)"
		)
		% [run.get("parts", {}).keys(), exact]
	)
	sender.offer(tests._cache)  # the panels' stream goes on
