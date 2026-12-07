extends Reference
# brotato:endless++ next to brotato:together (this process loads both): the host's rules reach a
# client's run state on RunApply's fast path, a client never writes its own, and a change in the
# wave-20 shop goes out although the run's fingerprint does not see it.

const Settings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const Together := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/together.gd")
const RunCache := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_cache.gd")
const RunSender := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_sender.gd")
const RunStore := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_store.gd")
const RunPipeline := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_pipeline.gd"
)
const RunStateCodec := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/run_state_codec.gd"
)
const ShopSync := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/shop_sync.gd")
const KEY := "einfluffles_endless_rules"
const PEER := 4646
const LOBBY := 99
const HOST_RULES := {
	"harvesting": true, "piggy_bank": false, "drops": true, "crates_and_percent_damage": false
}
const CLIENT_OWN := {
	"harvesting": false, "piggy_bank": true, "drops": false, "crates_and_percent_damage": true
}
const CHANGED := {
	"harvesting": false, "piggy_bank": false, "drops": true, "crates_and_percent_damage": true
}

var _t: Node = null
var _together: Node = null
var _sender = null
var _store = null
var _host_state := {}  # the client's run state of the fast path


func run(t: Node):
	_t = t
	yield(t.get_tree(), "idle_frame")
	_together = t.get_node_or_null(t.TOGETHER)
	t.check(_together != null, "brotato:together is loaded (shards.txt: +brotato-together)")
	if _together == null:
		return
	_t.check(Together.is_loaded() and not Together.is_client(), "offline: not a client")
	_fast_path()
	_client()
	yield(_shop_change(), "completed")
	RunData.reset()


func _fast_path() -> void:
	_new_pipe()
	_t.run_of(2)
	RunData.is_endless_run = true
	RunData.current_wave = 12
	Settings._write_run(HOST_RULES)
	var cache = RunCache.new("endless")

	cache.update(RunStateCodec.serialize([]))
	var first := _deliver(cache)
	_t.check(_t.same(first.get(KEY), HOST_RULES), "the first run state has the host's rules")
	_t.check(_store.fallbacks == 0, "no fallback (%s)" % _store.last_fallback)

	RunData.current_wave += 1
	cache.update(RunStateCodec.serialize([]))
	_host_state = _deliver(cache)
	_t.check(
		_store.partial == 1 and _store.fallbacks == 0 and _store.mismatches == 0,
		"the next one is built on the fast path (partial %d, fallbacks %d, mismatches %d)"
		% [_store.partial, _store.fallbacks, _store.mismatches]
	)
	_t.check(_t.same(_host_state.get(KEY), HOST_RULES), "and has them too")

	Settings._write_run(CLIENT_OWN)
	RunStateCodec.apply(_host_state)
	_t.check(_t.same(Settings.run_rules(), HOST_RULES), "a client's run takes the host's rules")


# A client's own choice and config never reach its run.
func _client() -> void:
	var transport: Node = _together.session.transport
	var saved := [transport.lobby_id, transport.host_id]
	Settings.remember(CLIENT_OWN)
	transport.lobby_id = LOBBY
	transport.host_id = transport.local_id + 1
	_t.check(Together.is_client() and not Together.is_host(), "a client (faked lobby)")
	RunData.reset()
	Settings.on_run_start()
	_t.check(
		_t.same(Settings.run_rules(), Settings.defaults()),
		"a client's run start writes nothing of its own"
	)
	_t.check(not Settings.can_change(), "a client cannot change the rules")
	_t.check(not Settings.set_rules(CLIENT_OWN), "set_rules refuses")
	_t.check(_t.same(Settings.run_rules(), Settings.defaults()), "and changes nothing")
	RunStateCodec.apply(_host_state)
	_t.check(_t.same(Settings.run_rules(), HOST_RULES), "the host's run state brings the rules")
	transport.lobby_id = saved[0]
	transport.host_id = saved[1]


func _shop_change():
	_new_pipe()
	Settings.remember(HOST_RULES)
	_t.run_of(2)
	RunData.is_endless_run = true
	RunData.current_wave = 19
	Settings._write_run(HOST_RULES)
	var shop: Node = yield(_t.open_shop(), "completed")
	var cache = _together.shop_sync.run_cache
	var args := ShopSync.shop_args(shop)
	cache.clear()
	_t.check(cache.refresh(shop, args), "the host's shop run state")
	# Within RunCache's safety net second.
	Settings._write_run(CHANGED)
	_t.check(
		not cache.refresh(shop, args), "the fingerprint does not see a change of the rules alone"
	)
	Settings._write_run(HOST_RULES)
	_t.check(_t.same(_deliver(cache).get(KEY), HOST_RULES), "reaches the client with the rules")

	var transport: Node = _together.session.transport
	var saved := [transport.lobby_id, transport.host_id]
	transport.lobby_id = LOBBY
	transport.host_id = transport.local_id
	_t.check(Together.is_host(), "the host (faked lobby)")
	_t.check(Settings.can_change(), "player 1 of the host can change the rules here")
	var changed := Settings.set_rules(CHANGED)
	transport.lobby_id = saved[0]
	transport.host_id = saved[1]
	_t.check(changed, "and does")

	var missed: int = cache.missed
	_t.check(cache.refresh(shop, args), "the next check sends the run state again")
	var state := _deliver(cache)
	_t.check(
		_store.partial == 1 and _store.fallbacks == 0 and _store.mismatches == 0,
		"on the fast path (partial %d, fallbacks %d, mismatches %d)"
		% [_store.partial, _store.fallbacks, _store.mismatches]
	)
	_t.check(_t.same(state.get(KEY), CHANGED), "with the new rules")
	Settings._write_run(HOST_RULES)
	RunStateCodec.apply(state)
	_t.check(_t.same(Settings.run_rules(), CHANGED), "which a client's run takes")
	if cache.has_method("force_change"):
		_t.check(cache.missed == missed, "not counted as a miss (force_change)")
	else:
		_t.info("older brotato:together: the refresh counted as %d miss(es)" % (cache.missed - missed))
	cache.clear()


func _new_pipe() -> void:
	RunPipeline.host_gear_ids().clear()
	_sender = RunSender.new()
	_sender.reset()
	_store = RunStore.new()
	_store.verify = true  # each partial state compared with a whole deserialize


# The cache's run state as a client's RunStore builds it.
func _deliver(cache) -> Dictionary:
	_sender.offer(cache)
	var bytes := var2bytes(_sender.run_for(PEER))
	_sender.commit(PEER)
	var run = bytes2var(bytes, false)
	if not _store.ingest(run):
		_t.check(false, "the client's store takes the run")
		return {}
	return _store.state_for(run.ids)
