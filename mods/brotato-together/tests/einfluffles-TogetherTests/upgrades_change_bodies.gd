extends Reference
# For upgrades_change_tests.gd: the level-up panels' states as clients get them, for its client
# replay: every part (a copy, the fallback of a client's partial apply), and as the stream sends
# them, patches against what one peer was sent (sync/run_apply.gd's way).

const StateStream := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/state_stream.gd"
)
const RunParts := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_parts.gd")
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
