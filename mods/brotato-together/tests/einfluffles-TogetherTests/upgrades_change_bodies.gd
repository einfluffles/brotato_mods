extends Reference
# For upgrades_change_tests.gd: the level-up panels' states as clients get them, for its client
# replay: every part (a copy, the fallback of a client's partial apply), and as the stream sends
# them, patches against what one peer was sent (sync/run_apply.gd's way); helpers of its sequence
# and replay.

const StateStream := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/state_stream.gd"
)
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
const RunStore := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_store.gd")
const PEER := 4646  # the client that gets the patched bodies
const WHOLE := 2  # a record's body with every part
const PATCHED := 3  # and with patches


# Appends [kind, player, body (every part), body (patched)] of the panels' state now to bodies,
# only when its run differs from the one recorded last (a free reroll changes no part).
static func record(upgrades: Node, bodies: Array, kind: String, p: int) -> void:
	var body = upgrades.state_body(StateStream.UPGRADES)
	if typeof(body) != TYPE_DICTIONARY:
		return
	body = bytes2var(var2bytes(body))
	if not bodies.empty() and RunParts.same_ids(body.run.ids, bodies[-1][WHOLE].run.ids):
		return
	if bodies.empty():
		upgrades.run_sender.forget(PEER)  # its first body whole
	var patched: Dictionary = body.duplicate()
	patched["run"] = upgrades.state_patch(StateStream.UPGRADES, PEER).run
	upgrades.state_sent(StateStream.UPGRADES, PEER)
	bodies.append([kind, p, body, bytes2var(var2bytes(patched))])


# Whether the record at index i of bodies moved run part key against the record before it.
static func moved(bodies: Array, i: int, key: String) -> bool:
	var before: Dictionary = bodies[i - 1][WHOLE].run.ids if i > 0 else {}
	return not RunParts.same_id(bodies[i][WHOLE].run.ids.get(key), before.get(key))


# What an upgrade does that takes a stat over a challenge's goal with an item reward not unlocked
# yet (ChallengeService.unlock_reward): the challenge goes into the run (part c), next to the
# choice's change of the player. Without touching ProgressData, which other suites read.
static func complete_challenge() -> void:
	for chal in ChallengeService.challenges:
		if not chal in RunData.challenges_completed_this_run:
			RunData.challenges_completed_this_run.push_back(chal)
			return


# What applying a crate item's state cost before issue #110, in CPU usec: that player deserialized
# with all of its items, its gear page rebuilt (the game's update_inventory). t: the test mod
# (_cpu_usec), ui: the level-up panels. The elements it frees go at the end of the frame.
static func old_crate_apply(t: Node, ui: Node, p: int, body: Dictionary, players: int) -> int:
	var store = RunStore.new()
	var run: Dictionary = body.run.duplicate(true)
	store.ingest(run)
	var started: int = t._cpu_usec()
	store.state_for(run.ids)
	var whole: int = t._cpu_usec() - started  # every player: a client had the others already
	started = t._cpu_usec()
	ui._get_player_container(p).update_inventory()
	var rebuild: int = t._cpu_usec() - started
	return whole / players + rebuild
