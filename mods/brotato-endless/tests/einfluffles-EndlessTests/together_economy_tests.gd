extends Reference
# main_economy.gd on a brotato:together client (this process loads it). The client's main.tscn
# runs main._ready, so the game's wave start (_on_EntitySpawner_players_spawned) runs there too,
# before BattleClient._freeze; the harvesting timer's callback is disconnected by the freeze. The
# rules add nothing on a client: the host's gold and stats arrive with its snapshots and run state.

const Settings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const Economy := preload("res://mods-unpacked/einfluffles-EndlessTests/economy_tests.gd")
const LOBBY := 99
const WAVE := 21  # the wave-19 check shows the game's own code runs there

var _t: Node = null
var _transport: Node = null
var _saved := []


func run(t: Node):
	_t = t
	yield(t.get_tree(), "idle_frame")
	var together: Node = t.get_node_or_null(t.TOGETHER)
	t.check(together != null, "brotato:together is loaded (shards.txt: +brotato-together)")
	if together == null:
		return
	_transport = together.session.transport
	yield(_piggy_bank(false, WAVE), "completed")
	yield(_piggy_bank(true, WAVE), "completed")
	yield(_piggy_bank(true, WAVE - 2), "completed")
	yield(_harvesting(together.battle_client), "completed")
	yield(Economy.leave_battle(_t), "completed")
	RunData.reset()


func _piggy_bank(client: bool, wave: int):
	Economy.start_run(_t, [Economy.WELL_ROUNDED], {0: ["item_piggy_bank"]})
	RunData.players_data[0].gold = Economy.START_GOLD
	RunData.is_endless_run = true
	RunData.current_wave = wave
	Settings._write_run(Settings.defaults())
	var tree: SceneTree = _t.get_tree()
	if client:
		tree.connect("node_added", self, "_on_node_added")
	tree.change_scene("res://main.tscn")
	yield(_t.frames(2), "completed")
	if tree.is_connected("node_added", self, "_on_node_added"):
		tree.disconnect("node_added", self, "_on_node_added")
	var gold: int = RunData.get_player_gold(0)
	var paid := Economy.START_GOLD * (100 + Economy.PIGGY_PCT) / 100
	yield(Economy.leave_battle(_t), "completed")
	if not client:
		_t.check(gold == paid, "host: Piggy Bank pays at wave %d (%d)" % [wave, gold])
	elif wave > RunData.nb_of_waves:
		_t.check(gold == Economy.START_GOLD, "client: no payout at wave %d (%d)" % [wave, gold])
	else:
		_t.check(gold == paid, "client: the game's own payout at wave %d (%d)" % [wave, gold])


# A client for the length of main._ready, as BATTLE_START loads main.tscn.
func _on_node_added(node: Node) -> void:
	if node.filename != "res://main.tscn":
		return
	_t.get_tree().disconnect("node_added", self, "_on_node_added")
	_saved = [_transport.lobby_id, _transport.host_id]
	_transport.lobby_id = LOBBY
	_transport.host_id = _transport.local_id + 1
	node.connect("ready", self, "_on_main_ready", [node], CONNECT_ONESHOT)


func _on_main_ready(_node: Node) -> void:
	_t.check(Settings.Together.is_client(), "main._ready ran on a (faked) client")
	_transport.lobby_id = _saved[0]
	_transport.host_id = _saved[1]


func _harvesting(battle_client: Node):
	Economy.start_run(_t, [Economy.WELL_ROUNDED])
	RunData.is_endless_run = true
	RunData.current_wave = WAVE
	Settings._write_run(Settings.defaults())
	_t.get_tree().change_scene("res://main.tscn")
	yield(_t.frames(2), "completed")
	var main: Node = _t.get_tree().current_scene
	var timer: Timer = main.get_node("HarvestingTimer")
	_t.check(
		timer.is_connected("timeout", main, "_on_HarvestingTimer_timeout"),
		"the battle's harvesting timer calls main"
	)
	battle_client._disconnect_timer_callbacks(main)  # as BattleClient._freeze does
	_t.check(
		not timer.is_connected("timeout", main, "_on_HarvestingTimer_timeout"),
		"not on a client's frozen battle"
	)

	RunData.add_stat(Keys.stat_harvesting_hash, 100, 0)
	var saved := [_transport.lobby_id, _transport.host_id]
	_transport.lobby_id = LOBBY
	_transport.host_id = _transport.local_id + 1
	var h: int = Utils.get_stat(Keys.stat_harvesting_hash, 0)
	main._on_HarvestingTimer_timeout()
	var after: int = Utils.get_stat(Keys.stat_harvesting_hash, 0)
	_transport.lobby_id = saved[0]
	_transport.host_id = saved[1]
	var decayed := h - int(ceil(h * RunData.ENDLESS_HARVESTING_DECREASE / 100.0))
	_t.check(
		after == decayed,
		"called on a client anyway, it is the game's code: %d -> %d (expected %d)" % [h, after, decayed]
	)
