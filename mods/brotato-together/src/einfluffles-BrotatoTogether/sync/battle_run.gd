extends Reference
# Client: the run a BATTLE_START starts the battle from, sent in parts (sync/run_parts.gd).
# take() must see every body in the order the host sent them, also a start that is only adopted
# or queued; state() runs when the start does.

const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)


# A start the store cannot complete is not resent by any screen (a part asked for again comes with
# the shop's or the panels' state): it asks for a full resync, also for a part asked for again.
static func take(store, body) -> bool:
	return typeof(body) == TYPE_DICTIONARY and store.take(body.get("run"), "battle start", false)


# {} when a part is missing or dropped (the host is asked for a resync) or the run is unreadable.
static func state(store, body: Dictionary) -> Dictionary:
	var ids = store.ids_for(body.get("run"))
	var state: Dictionary = store.timed_state(ids) if store.has_all(ids) else {}
	if state.empty() and store.session != null and not store.has_unreadable(ids):
		store.session.ask_resync()
	return state


static func apply(state: Dictionary) -> void:
	RunStateCodec.apply(state)
