extends Reference
# Suite fx_template_path: the paths production uses for FX templates, through the real host and
# client. The host, on a recording session (StateStreamTests.FakeSession): its entry hook watches
# main from its ready, so a node made in a physics frame before _start_battle is mirrored; a new
# template goes out once to every ready peer; a late BATTLE_START is followed by every template; a
# wrapped fx id skips ids alive and those of the last snapshot, then reuses a free one. The
# client, through BattleClient._on_message and _on_snapshot: templates of another battle or from
# another peer are ignored, those of the late join are defined and used, sent again they keep
# their prototypes, a reused fx id replaces its node and drops its values, a pooled puppet's FX
# child is freed and made again, an older snapshot changes nothing newer, a template that comes
# after the snapshot naming its node builds that node, and a template that comes while the next
# start is queued is defined when it runs.

const Protocol := preload("res://mods-unpacked/einfluffles-BrotatoTogether/net/protocol.gd")
const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const FxCodec := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_codec.gd")
const FxHost := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_host.gd")
const FxClient := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_client.gd")
const StateStreamTests := preload(
	"res://mods-unpacked/einfluffles-TogetherTests/state_stream_tests.gd"
)
const BATTLE_SCENE := "res://main.tscn"
const TEX := "res://particles/sprites/particle_10.png"
const TEX2 := "res://particles/sprites/particle_11.png"
const HOST := 5151
const P1 := 5252
const P2 := 5353
const STRANGER := 5454  # a peer that is not the host
const GOLD_AT := Vector2(200, 200)  # far from the players: nobody picks it up
const WRAP := 65535  # FxHost._new_id's last id: the next one is 1 again
const NEWER_ID := 900  # fx ids of the hand-made snapshots, unused by the host
const KEPT_ID := 901
const QUEUED_ID := 950
const LATE_ID := 960
const AGE_MSEC := 1000  # every snapshot this old when it comes
const RENDER_WAIT_MSEC := 3000
const LOAD_TIMEOUT_MSEC := 20000

var t: Node
var _host_session: Node = null  # the host's recording session (peers P1, later P2)
var _client_session: Node = null  # the client's (its host is HOST)


func _init(test_mod: Node) -> void:
	t = test_mod


func run(together: Node):
	var host: Node = together.battle_host
	var client: Node = together.battle_client
	_host_session = StateStreamTests.FakeSession.new()
	_host_session.transport = StateStreamTests.FakeTransport.new()
	_host_session.peers[P1] = {"ready": true}
	_client_session = StateStreamTests.FakeSession.new()
	_client_session.host = false
	_client_session.transport = StateStreamTests.FakeTransport.new()
	_client_session.transport.host_id = HOST
	var saved_session: Node = host.session
	host.session = _host_session
	host.set_process(false)  # the battle starts by hand
	host.set_physics_process(false)  # it would send snapshots through the session's transport
	var h: Dictionary = yield(_host_side(host), "completed")
	host.session = saved_session
	host._watch_entry()  # the fake peers had it watch the tree
	for peer in [P1, P2]:
		host.run_sender.forget(peer)
		host.runtime_scenes.forget(peer)
	host.set_physics_process(true)
	if not h.empty():
		yield(_client_side(client, h), "completed")
	client._leave_battle()
	Puppet.set_active(false)
	host.set_process(true)
	_host_session.free()
	_client_session.free()


# The host's half. What the client replays: the snapshots, the start, the templates as sent and
# the fx ids; {} when the battle scene did not load.
func _host_side(host: Node):
	var tree := t.get_tree()
	host._watch_entry()  # between battles, with a ready peer
	var old_id: int = tree.current_scene.get_instance_id() if tree.current_scene != null else 0
	tree.change_scene(BATTLE_SCENE)
	var main: Node = yield(_scene_loaded(old_id), "completed")
	if main == null:
		t._check(false, "the host's battle scene loads")
		return {}
	t._check(
		host._fx.watching(main),
		"ready hook: the host watches main from its ready, before the battle starts"
	)
	yield(tree, "physics_frame")
	var early := _sprite(TEX)
	early.centered = false  # a template of its own
	main.add_child(early)  # in a physics frame before _start_battle
	early.position = Vector2(100, 100)
	host._start_battle(main)
	var msgs := {}
	msgs.a = _snapshot(host)
	var early_id := _id_of(host, early)
	var listed = _listed(msgs.a).get(early_id)
	t._check(
		early_id > 0 and listed != null and listed[1] != null,
		"ready hook: a node made in a physics frame before _start_battle is mirrored (fx id %d)"
		% early_id
	)

	var gold: Node = yield(_spawn_gold(main), "completed")
	var n := {}
	n.label = _label("7")
	main.add_child(n.label)
	n.label_b = _label("8")  # the same template: text is a value
	main.add_child(n.label_b)
	n.rect = ColorRect.new()
	n.rect.color = Color.red
	main.add_child(n.rect)
	n.spark = _sprite(TEX2)
	gold.add_child(n.spark)
	var before: int = host._fx.templates.size()
	_host_session.sent.clear()
	msgs.b = _snapshot(host)
	_check_broadcast(host, before, n)
	_host_session.sent.clear()
	msgs.c = _snapshot(host)
	t._check(
		_sent(Protocol.Msg.FX_TEMPLATE).empty(),
		"broadcast: a template already sent does not go out again"
	)
	var late := _check_late_join(host)

	# Wrap: id 1 is the first node's, alive and in the last snapshot. The gold leaves the
	# snapshots for one capture: the spark's id stays alive but is not listed.
	t._check(early_id == 1, "the battle's first FX node has fx id 1 (%d)" % early_id)
	var spark_id := _id_of(host, n.spark)
	var live: Dictionary = host._live_ids.duplicate()
	live.erase(gold.get_meta(host.NET_ID_META) if gold.has_meta(host.NET_ID_META) else -1)
	var types := funcref(host, "_type_idx")
	host._fx.capture(main, live, host._snapshot_count, types, funcref(host, "_on_fx_template"))
	var alive: Dictionary = host._fx._ids.duplicate()
	var last: Dictionary = host._fx._last_ids.duplicate()
	var open := _first_free(alive, last)
	t._check(
		alive.has(spark_id) and not last.has(spark_id) and spark_id < open,
		"wrap: the spark's id (%d) is alive, not listed, below the first free one (%d)"
		% [spark_id, open]
	)
	n.wrapped = Node2D.new()
	main.add_child(n.wrapped)
	host._fx._next_id = WRAP
	_host_session.sent.clear()
	msgs.d = _snapshot(host)
	var more := []  # the Node2D template, as P2 got it
	for sent in _sent(Protocol.Msg.FX_TEMPLATE):
		if sent[0] == P2:
			more.append(sent[2])
	var wrapped_id := _id_of(host, n.wrapped)
	t._check(
		wrapped_id > 0 and wrapped_id == open,
		"wrap: the id after %d skips ids alive or last listed (%d, first free %d)"
		% [WRAP, wrapped_id, open]
	)
	early.queue_free()
	for _i in 2:  # freed at the end of a frame
		yield(tree, "idle_frame")
	t._check(
		not host._fx._ids.has(early_id) and host._fx._last_ids.has(early_id),
		"wrap: a freed node's id is free but still in the last snapshot"
	)
	n.after_free = Node2D.new()
	main.add_child(n.after_free)
	host._fx._next_id = WRAP
	msgs.e = _snapshot(host)
	var after_free_id := _id_of(host, n.after_free)
	t._check(
		after_free_id > 0 and after_free_id != early_id,
		"wrap: an id the last snapshot listed is skipped (%d)" % after_free_id
	)
	t._check(not _listed(msgs.e).has(early_id), "wrap: the freed node is no longer listed")
	n.reused = _label("reused")  # another template than the freed Sprite's
	main.add_child(n.reused)
	host._fx._next_id = WRAP
	msgs.f = _snapshot(host)
	var reused_id := _id_of(host, n.reused)
	t._check(
		early_id > 0 and reused_id == early_id,
		"wrap: then the free id is reused (%d for the freed %d)" % [reused_id, early_id]
	)

	var h := {"msgs": msgs, "late": late, "more": more, "battle_id": host._battle_id}
	h.ids = {"early": early_id, "reused": reused_id}
	for key in ["label", "label_b", "rect", "spark"]:
		h.ids[key] = _id_of(host, n[key])
	h.gold_id = gold.get_meta(host.NET_ID_META) if gold.has_meta(host.NET_ID_META) else -1
	h.templates = bytes2var(var2bytes(host._fx.templates), false)
	h.t_label = _template_of(host, n.label)
	h.t_rect = _template_of(host, n.rect)
	h.t_early = listed[1][0] if listed != null and listed[1] != null else -1
	h.start = bytes2var(var2bytes(host._battle_start_body()), false)
	host._end_battle()
	return h


# The FX_TEMPLATE messages of the snapshot that found the new nodes.
func _check_broadcast(host: Node, before: int, n: Dictionary) -> void:
	var made: int = host._fx.templates.size() - before
	var sent := _sent(Protocol.Msg.FX_TEMPLATE)
	var ok: bool = made >= 3 and sent.size() == made
	for k in sent.size():
		var body = sent[k][2]
		ok = ok and sent[k][0] == P1 and typeof(body) == TYPE_DICTIONARY
		ok = ok and body.get("battle_id") == host._battle_id and body.get("idx") == before + k
		ok = ok and before + k < host._fx.templates.size()
		ok = ok and _same(body.get("data"), host._fx.templates[before + k])
	t._check(
		ok,
		"broadcast: each new template goes to the ready peer once, in order (%d sent, %d new)"
		% [sent.size(), made]
	)
	var label := _template_of(host, n.label)
	t._check(
		label >= 0 and label == _template_of(host, n.label_b),
		"broadcast: two labels share one template"
	)


# A peer that becomes ready mid-battle: BATTLE_START, then every template of the battle.
func _check_late_join(host: Node) -> Array:
	_host_session.peers[P2] = {"ready": true}
	_host_session.sent.clear()
	host._on_peer_ready(P2)
	var order := []
	var late := []
	var to_others := 0
	for sent in _host_session.sent:
		if sent[0] != P2:
			to_others += 1 if sent[1] == Protocol.Msg.FX_TEMPLATE else 0
		elif sent[1] == Protocol.Msg.BATTLE_START:
			order.append("start")
		elif sent[1] == Protocol.Msg.FX_TEMPLATE:
			order.append(sent[2].get("idx"))
			late.append(sent[2])
	var count: int = host._fx.templates.size()
	var expected := ["start"] + range(count)
	t._check(
		count > 0 and order == expected,
		"late BATTLE_START: every template follows it, in order (%s)" % [order]
	)
	var ok := true
	for body in late:
		ok = ok and body.get("battle_id") == host._battle_id
		ok = ok and _same(body.get("data"), host._fx.templates[body.idx])
	t._check(ok, "late BATTLE_START: the templates as the host has them, of this battle")
	t._check(to_others == 0, "late BATTLE_START: the other peer gets no template again")
	return late


func _client_side(client: Node, h: Dictionary):
	var tree := t.get_tree()
	var battle: int = h.battle_id
	client._on_battle_start(_start_copy(h.start, battle))  # no "fx": templates come as messages
	yield(client, "battle_entered")
	if h.t_label < 0 or h.t_rect < 0 or h.t_early < 0:
		t._check(false, "the host has the label, rect and first node's templates")
		return
	var wrong := ["Polygon2D", [], []]  # no node of the host's is one
	_deliver(client, HOST, {"battle_id": battle + 1, "idx": h.t_label, "data": wrong})
	_deliver(client, HOST, {"battle_id": battle - 1, "idx": h.t_rect, "data": wrong})
	_deliver(client, STRANGER, {"battle_id": battle, "idx": h.t_early, "data": wrong})
	var protos: Dictionary = client._fx._prototypes
	t._check(
		not protos.has(h.t_label) and not protos.has(h.t_rect),
		"FX_TEMPLATE of another battle is ignored"
	)
	t._check(not protos.has(h.t_early), "FX_TEMPLATE from a peer other than the host is ignored")
	for body in h.late + h.more:
		_deliver(client, HOST, body)
	var ok: bool = protos.size() == h.templates.size()
	for idx in h.templates.size():
		var proto = protos.get(idx)
		ok = ok and proto is Node and proto.get_class() == h.templates[idx][0]
	t._check(
		ok,
		"FX_TEMPLATE through BattleClient._on_message defines each template as the host's class"
		+ " (%d of %d)" % [protos.size(), h.templates.size()]
	)
	_test_resync(client, h)
	yield(_feed(client, h.msgs.a), "completed")
	yield(_feed(client, h.msgs.b), "completed")
	var c := _client_nodes(client, h.ids)
	t._check(
		c.label is Label and c.label.text == "7" and c.label_b is Label and c.label_b.text == "8"
		and c.rect is ColorRect and c.early is Sprite,
		"the client builds the listed nodes from those templates"
	)
	var gold = client._entities.get(h.gold_id)
	t._check(
		gold != null and c.spark != null and c.spark.get_parent() == gold,
		"an FX child of the gold hangs under its puppet"
	)
	yield(_test_reused_id(client, h, c.early), "completed")
	yield(_test_pooled(client, h, gold), "completed")
	yield(tree.create_timer(0.1), "timeout")  # the next snapshots are newer than all before
	yield(_test_out_of_order(client, h), "completed")
	yield(_test_template_after_snapshot(client, h), "completed")
	yield(_test_queued_start(client, h), "completed")


# The snapshot without the freed node is lost: the next one names its id with another template.
func _test_reused_id(client: Node, h: Dictionary, old):
	var id: int = h.ids.early
	yield(_feed(client, h.msgs.d), "completed")
	var texture := _prop("texture")
	var state = client._resolve_cache.get("fx", {}).get(id)
	t._check(
		old is Sprite and state != null and state[2][texture] != null,
		"reused id: the client has the old Sprite and its texture value"
	)
	var old_ref = weakref(old) if old != null else null
	yield(_feed(client, h.msgs.f), "completed")  # msgs.e did not come
	var record = client._fx._nodes.get(id)
	var node = record[0] if record != null else null
	t._check(
		node is Label and node.text == "reused" and node.get_parent() == client._main,
		"reused id: the new node of the other template replaces the old one"
	)
	t._check(
		old_ref != null and old_ref.get_ref() == null, "reused id: the old node is freed"
	)
	state = client._resolve_cache.fx.get(id)
	t._check(
		state != null and state[2][texture] == null,
		"reused id: none of the old node's values stay (its texture)"
	)


# BattleClient drops an entity that leaves the snapshots into its pool: its FX child leaves the
# tree with it and is freed. Still listed, the next frame takes the puppet back from the pool and
# makes the child again under it.
func _test_pooled(client: Node, h: Dictionary, held):
	var record = client._fx._nodes.get(h.ids.spark)
	var spark = record[0] if record != null else null
	if held == null or spark == null:
		t._check(false, "pooled puppet: the gold and its FX child are on the client")
		yield(t.get_tree(), "idle_frame")
		return
	t._check(not client._fx._missing, "pooled puppet: no listed FX node waits before")
	var spark_ref = weakref(spark)
	client._mirror._drop_entity(h.gold_id)
	t._check(
		not held.is_inside_tree() and is_instance_valid(held),
		"pooled puppet: the gold's puppet is in the pool, out of the tree"
	)
	t._check(
		not client._fx._nodes.has(h.ids.spark),
		"pooled puppet: its FX child is dropped when it leaves the tree"
	)
	for _i in 3:
		yield(t.get_tree(), "idle_frame")
	t._check(
		client._entities.get(h.gold_id) == held and held.is_inside_tree(),
		"pooled puppet: still listed, the same puppet comes back from the pool"
	)
	t._check(spark_ref.get_ref() == null, "pooled puppet: the old FX child is freed, not pooled")
	record = client._fx._nodes.get(h.ids.spark)
	var again = record[0] if record != null else null
	t._check(
		again != null and again != spark and again.get_parent() == held
		and _fx_children(held) == 1,
		"pooled puppet: the FX child is made again under it, once (%d)" % _fx_children(held)
	)


# A newer snapshot, then an older one, then one without values: the older changes nothing. This
# proves FxClient.resolve as BattleClient._on_snapshot calls it, not the order of its buffer.
func _test_out_of_order(client: Node, h: Dictionary):
	var battle: int = h.battle_id
	var at := OS.get_ticks_msec() - AGE_MSEC
	var spawn := [h.t_label, FxCodec.Parent.MAIN, 0]
	var other := [h.t_label, FxCodec.Parent.CONTAINER, 0]  # the id's earlier node
	var newer := _view(h.msgs.f, battle, at, [
		[NEWER_ID, spawn, {"text": "new"}], [KEPT_ID, spawn, {"text": "kept"}]
	])
	var older := _view(h.msgs.f, battle, at - 20, [[NEWER_ID, other, {"text": "old"}]])
	var next := _view(h.msgs.f, battle, at + 20, [[NEWER_ID, null, {}], [KEPT_ID, null, {}]])
	client._on_snapshot(newer)
	client._on_snapshot(older)
	client._on_snapshot(next)
	var resolved = next.get("fx_by_id", {}).get(NEWER_ID)
	t._check(
		resolved != null and resolved[0] == spawn,
		"out of order: an older snapshot's spawn does not replace a newer one (%s)" % [resolved]
	)
	t._check(
		resolved != null and resolved[1][_prop("text")] == "new",
		"out of order: nor do its values"
	)
	t._check(
		next.get("fx_by_id", {}).has(KEPT_ID),
		"out of order: a node the older snapshot does not list is kept"
	)
	yield(_render(client), "completed")
	var c := _client_nodes(client, {"newer": NEWER_ID, "kept": KEPT_ID})
	t._check(
		c.newer is Label and c.newer.text == "new" and c.newer.get_parent() == client._main
		and c.kept is Label and c.kept.text == "kept",
		"out of order: the client shows the newer values"
	)


# A resync (a peer_ready of this client mid-battle) sends every template again: each index keeps
# the prototype it has, none is built twice.
func _test_resync(client: Node, h: Dictionary) -> void:
	var protos: Dictionary = client._fx._prototypes
	var built := {}  # idx -> instance id of its prototype
	for idx in protos:
		built[idx] = protos[idx].get_instance_id() if protos[idx] != null else 0
	for body in h.late:
		_deliver(client, HOST, body)
	var same: bool = not built.empty() and protos.size() == built.size()
	for idx in built:
		var proto = protos.get(idx)
		same = same and proto != null and proto.get_instance_id() == built[idx]
	t._check(same, "resync: templates sent again keep their prototypes (%d)" % built.size())


# A snapshot names a node whose template has not come yet: it is built once the template comes,
# without another snapshot.
func _test_template_after_snapshot(client: Node, h: Dictionary):
	yield(t.get_tree().create_timer(0.1), "timeout")  # newer than the snapshots before
	var idx: int = h.templates.size()  # an index the host has not used
	var spawn := [idx, FxCodec.Parent.MAIN, 0]
	var at := OS.get_ticks_msec() - AGE_MSEC
	client._on_snapshot(_view(h.msgs.f, h.battle_id, at, [[LATE_ID, spawn, {"text": "late"}]]))
	yield(_render(client), "completed")
	t._check(
		_client_nodes(client, {"late": LATE_ID}).late == null,
		"template after its snapshot: the listed node waits for it"
	)
	var data = h.templates[h.t_label]
	_deliver(client, HOST, {"battle_id": h.battle_id, "idx": idx, "data": data})
	for _i in 3:
		yield(t.get_tree(), "idle_frame")
	var node = _client_nodes(client, {"late": LATE_ID}).late
	t._check(
		node is Label and node.text == "late" and node.get_parent() == client._main,
		"template after its snapshot: the node is built once it comes, with the same snapshot"
	)


# A BATTLE_START that comes while another battle's scene loads is queued; templates of its
# battle wait with it and are defined when it runs.
func _test_queued_start(client: Node, h: Dictionary):
	var battle: int = h.battle_id
	client._on_battle_start(_start_copy(h.start, battle + 1))
	client._on_battle_start(_start_copy(h.start, battle + 2))
	t._check(
		client._queued_start.get("battle_id") == battle + 2,
		"queued start: a start that comes while a scene loads is queued"
	)
	var label_data = h.templates[h.t_label]
	_deliver(client, HOST, {"battle_id": battle + 2, "idx": h.t_label, "data": label_data})
	var rect_data = h.templates[h.t_rect]
	_deliver(client, HOST, {"battle_id": battle + 3, "idx": h.t_rect, "data": rect_data})
	var early_data = h.templates[h.t_early]
	_deliver(client, HOST, {"battle_id": battle + 1, "idx": h.t_early, "data": early_data})
	var protos: Dictionary = client._fx._prototypes
	t._check(
		protos.has(h.t_early) and not protos.has(h.t_label),
		"queued start: the loading battle's template is defined, the queued one's waits"
	)
	var until := OS.get_ticks_msec() + LOAD_TIMEOUT_MSEC
	while (
		not (client._battle_id == battle + 2 and client.is_in_battle())
		and OS.get_ticks_msec() < until
	):
		yield(t.get_tree(), "idle_frame")
	t._check(
		client._battle_id == battle + 2 and client.is_in_battle(),
		"queued start: it runs once the scene loaded"
	)
	protos = client._fx._prototypes
	t._check(
		protos.get(h.t_label) is Label,
		"queued start: a template that came with it is defined when it runs"
	)
	t._check(not protos.has(h.t_rect), "queued start: one of a battle not queued is not kept")
	t._check(not protos.has(h.t_early), "queued start: the replaced battle's templates go")
	var view := _view(
		h.msgs.f, battle + 2, OS.get_ticks_msec() - AGE_MSEC,
		[[QUEUED_ID, [h.t_label, FxCodec.Parent.MAIN, 0], {"text": "queued"}]]
	)
	client._on_snapshot(view)
	yield(_render(client), "completed")
	var node = _client_nodes(client, {"queued": QUEUED_ID}).queued
	t._check(
		node is Label and node.text == "queued" and node.get_parent() == client._main,
		"queued start: its snapshot's node is built from that template"
	)


# As Session delivers it: through the wire, on the client's session.
func _deliver(client: Node, from: int, body) -> void:
	var saved: Node = client.session
	client.session = _client_session
	var msg = Protocol.decode(Protocol.encode(Protocol.Msg.FX_TEMPLATE, body))
	client._on_message(from, msg[0], msg[1])
	client.session = saved


# [steam_id, msg_type, body] the host sent of msg_type.
func _sent(msg_type: int) -> Array:
	var found := []
	for sent in _host_session.sent:
		if sent[1] == msg_type:
			found.append(sent)
	return found


func _scene_loaded(old_id: int):
	var tree := t.get_tree()
	var until := OS.get_ticks_msec() + LOAD_TIMEOUT_MSEC
	while OS.get_ticks_msec() < until:
		yield(tree, "idle_frame")
		var scene := tree.current_scene
		if scene != null and scene.get_instance_id() != old_id and scene.filename == BATTLE_SCENE:
			return scene
	return null


func _spawn_gold(main: Node):
	var state = main.spawn_gold(1.0, GOLD_AT, 0)
	if state is GDScriptFunctionState:
		yield(state, "completed")
	else:
		yield(t.get_tree(), "idle_frame")
	var gold: Node = main.get("_active_golds")[-1]
	gold.global_position = GOLD_AT
	gold.push_back_destination = GOLD_AT
	return gold


static func _id_of(host: Node, node: Node) -> int:
	var record = host._fx._records.get(node.get_instance_id())
	return record[FxHost.Rec.ID] if record != null else -1


static func _template_of(host: Node, node: Node) -> int:
	var record = host._fx._records.get(node.get_instance_id())
	return record[FxHost.Rec.SPAWN][0] if record != null else -1


# What FxHost._new_id takes after WRAP: the first id neither alive nor in the last snapshot.
static func _first_free(alive: Dictionary, last: Dictionary) -> int:
	for id in range(1, WRAP):
		if not alive.has(id) and not last.has(id):
			return id
	return -1


static func _client_nodes(client: Node, ids: Dictionary) -> Dictionary:
	var c := {}
	for key in ids:
		var record = client._fx._nodes.get(ids[key])
		c[key] = record[0] if record != null else null
	return c


static func _fx_children(node: Node) -> int:
	var count := 0
	for child in node.get_children():
		if child.has_meta(FxClient.FX_META) and not child.is_queued_for_deletion():
			count += 1
	return count


static func _listed(msg: Array) -> Dictionary:
	var by_id := {}
	for entry in Snapshot.parse(msg[1]).get("fx", []):
		by_id[entry[0]] = entry
	return by_id


# A snapshot of the host's (its entities) with other FX entries: [id, spawn, {prop: value}].
static func _view(msg: Array, battle_id: int, at: int, entries: Array) -> Dictionary:
	var snap := Snapshot.parse(msg[1])
	snap.battle_id = battle_id
	snap.t = at
	var fx := []
	for entry in entries:
		var values := []
		values.resize(FxCodec.PROPS.size())
		for name in entry[2]:
			values[_prop(name)] = entry[2][name]
		fx.append([entry[0], entry[1], values])
	snap.fx = fx
	return snap


static func _start_copy(start: Dictionary, battle_id: int) -> Dictionary:
	var copy: Dictionary = bytes2var(var2bytes(start), false)
	copy.battle_id = battle_id
	return copy


static func _same(a, b) -> bool:
	return var2bytes(a).hex_encode() == var2bytes(b).hex_encode()


static func _prop(name: String) -> int:
	for i in FxCodec.PROPS.size():
		if FxCodec.PROPS[i][0] == name:
			return i
	return -1


static func _sprite(path: String) -> Sprite:
	var sprite := Sprite.new()
	sprite.texture = load(path)
	return sprite


static func _label(text: String) -> Label:
	var label := Label.new()
	label.text = text
	return label


func _snapshot(host: Node) -> Array:
	return bytes2var(var2bytes(host._build_snapshot()), false)


func _feed(client: Node, msg: Array):
	var snap := Snapshot.parse(msg[1])
	snap.t = OS.get_ticks_msec() - AGE_MSEC
	client._on_snapshot(snap)
	yield(_render(client), "completed")


# Frames until the client renders its newest snapshot, and two more: the lag is in whole ms.
func _render(client: Node):
	var until := OS.get_ticks_msec() + RENDER_WAIT_MSEC
	var frames := 0
	while frames < 3 or (client.interp_lag_msec > 0 and OS.get_ticks_msec() < until):
		yield(t.get_tree(), "idle_frame")
		frames += 1
	for _i in 2:
		yield(t.get_tree(), "idle_frame")
