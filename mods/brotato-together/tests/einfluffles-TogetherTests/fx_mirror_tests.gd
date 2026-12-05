extends Reference
# Suite fx_mirror: visual nodes another mod makes in code during a wave (Kozmik's pop sprites,
# hazards, auras on players, tags on enemies, labels, rects, tethers) reach clients as nodes of
# their class without script, under the same parent, with the host's animated values. Nodes of
# scenes, under a CanvasLayer or another mod's sub-node, non-visual ones and the game's own
# warning line stay the host's. Also: shared templates, sparse values, the wire and the client's
# rules, and what 85 tweened sprites cost.

const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const FxCodec := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_codec.gd")
const FxHost := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_host.gd")
const FxClient := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_client.gd")
const FxRules := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_rules.gd")
const SceneDescription := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/scene_description.gd"
)
const HAZARD := preload("res://mods-unpacked/einfluffles-TogetherTests/fixtures/fx_hazard.gd")
const WARNING_HOLDER := preload(
	"res://mods-unpacked/einfluffles-TogetherTests/fixtures/fx_warning_holder.gd"
)
const HAZARD_PATH := "res://mods-unpacked/einfluffles-TogetherTests/fixtures/fx_hazard.gd"
const DISK_SCENE := "res://mods-unpacked/einfluffles-TogetherTests/fixtures/disk_scene.tscn"
const ENEMY := "res://entities/units/enemies/crash_zone/basic/baby_alien/baby_alien.tscn"
const TEX := "res://particles/sprites/particle_10.png"
const TEX2 := "res://particles/sprites/particle_11.png"
const AGE_MSEC := 1000  # every snapshot this old when it comes: the host clock runs with ours
const RENDER_WAIT_MSEC := 3000
const QUIET := 20  # snapshots without a change: past REPEAT and through one REFRESH
const SHARED := 200
const BANDWIDTH_NODES := 85  # Kozmik's own cap per helper
const BANDWIDTH_SNAPSHOTS := 30

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(together: Node):
	_test_wire()
	_test_rules()
	var host: Node = together.battle_host
	var client: Node = together.battle_client
	var tree := t.get_tree()
	host.set_process(false)
	tree.change_scene("res://main.tscn")
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	var main := tree.current_scene
	var before_watch := _sprite(TEX)  # made before the mirror watches: the client made its own
	main.add_child(before_watch)
	host._start_battle(main)
	host.session._add_peer(-7).ready = true  # FX capture needs one (BattleHost._build_snapshot)
	var spawner = main.get("_entity_spawner")
	var enemy: Node = t._spawn_on_host(spawner, ENEMY, EntityType.ENEMY, Vector2(600, 400))
	enemy.propagate_call("set_physics_process", [false])
	var n := _make_nodes(main, enemy)
	var host_ids := {}  # name -> fx id
	var msgs := []
	var counts := []  # host snapshot count of each msg
	var host_values := []  # pop_main's position, scale, modulate at each msg
	for i in 4:
		counts.append(host._snapshot_count)
		msgs.append(_snapshot(host))
		host_values.append([n.pop_main.position, n.pop_main.scale, n.pop_main.modulate])
		if i == 0:
			host_ids = _ids(host, n)
			_check_host_side(host, n, before_watch, msgs[0], enemy)
		yield(tree, "physics_frame")
		yield(tree, "physics_frame")
	var templates_before: int = host._fx.templates.size()
	n.label.text = "2"
	n.rect.color = Color.blue
	n.rect.rect_size = Vector2(60, 8)
	n.line.points = PoolVector2Array([Vector2(0, 0), Vector2(50, 50), Vector2(100, 0)])
	n.line.width = 9.0
	n.aura.emitting = false
	n.pop_main.set_texture(load(TEX2))  # Kozmik's animated sprites: interpolate_callback
	var changed_at: int = host._snapshot_count
	counts.append(changed_at)
	msgs.append(_snapshot(host))
	t._check(
		host._fx.templates.size() == templates_before,
		"changed values and a texture swap make no new template"
	)
	for _i in QUIET:
		yield(tree, "physics_frame")
		counts.append(host._snapshot_count)
		msgs.append(_snapshot(host))
	var quiet_end := msgs.size()
	n.hazard.queue_free()
	yield(tree, "idle_frame")
	counts.append(host._snapshot_count)
	msgs.append(_snapshot(host))
	_check_sparse(msgs, counts, host_ids.rect, changed_at, quiet_end)
	yield(_test_shared(host, main, tree), "completed")
	yield(_test_bandwidth(host, main, tree), "completed")

	var start: Dictionary = bytes2var(var2bytes(host._battle_start_body()), false)
	start["fx"] = {}
	for idx in host._fx.templates.size():
		start.fx[idx] = bytes2var(var2bytes(host._fx.templates[idx]), false)
	var enemy_id: int = enemy.get_meta(host.NET_ID_META)
	host.session.peers.erase(-7)
	host._end_battle()
	t._check(
		not tree.is_connected("node_added", host._fx, "_on_node_added"),
		"the host stops watching new nodes when the battle ends"
	)

	client._on_battle_start(start)
	yield(client, "battle_entered")
	yield(_feed(client, msgs[0]), "completed")
	var c := _client_nodes(client, host_ids)
	_check_spawned(client, c, host_values[0], enemy_id)
	yield(_feed(client, msgs[1]), "completed")
	yield(_feed(client, msgs[2]), "completed")
	_check_blend(client, msgs[1], msgs[2], c.pop_main)
	yield(_feed(client, msgs[4]), "completed")
	_check_changed(c)
	var hazard_ref = weakref(c.hazard)
	var body_ref = weakref(c.body)
	yield(_feed(client, msgs[-1]), "completed")
	yield(tree, "idle_frame")
	t._check(
		not client._fx._nodes.has(host_ids.hazard) and hazard_ref.get_ref() == null,
		"a node the host freed is freed on the client"
	)
	t._check(
		not client._fx._nodes.has(host_ids.body) and body_ref.get_ref() == null,
		"its child goes with it"
	)
	t._check(
		is_instance_valid(c.pop_main) and client._fx._nodes.has(host_ids.pop_main),
		"the other nodes stay"
	)
	client._leave_battle()
	t._check(client._fx._nodes.empty(), "leaving the battle drops the FX nodes")
	Puppet.set_active(false)
	host.set_process(true)


func _make_nodes(main: Node, enemy: Node) -> Dictionary:
	var n := {}
	# Kozmik's P1FX.pop_sprite: added, then placed, then tweened.
	n.pop_main = _sprite(TEX)
	n.pop_main.modulate = Color(1, 0.8, 0.6, 0.96)
	n.pop_main.scale = Vector2(0.5, 0.5)
	main.add_child(n.pop_main)
	n.pop_main.global_position = Vector2(300.25, 310.75)
	var tween := Tween.new()
	tween.playback_process_mode = Tween.TWEEN_PROCESS_PHYSICS  # 1/60 s per physics frame
	n.pop_main.add_child(tween)
	tween.interpolate_property(n.pop_main, "scale", Vector2(0.5, 0.5), Vector2(1.5, 1.5), 1.0)
	tween.interpolate_property(n.pop_main, "modulate:a", 0.96, 0.0, 1.0)
	tween.start()
	n.pop_gpe = _sprite(TEX)
	n.pop_gpe.z_index = 0
	main._gpe_container.add_child(n.pop_gpe)
	n.pop_gpe.global_position = Vector2(500, 200)
	n.hazard = HAZARD.new()
	n.hazard.kind = "mine"
	main.add_child(n.hazard)
	n.hazard.global_position = Vector2(700, 300)
	n.body = _sprite(TEX2)
	n.body.scale = Vector2(0.3, 0.3)
	n.hazard.add_child(n.body)
	n.aura = CPUParticles2D.new()
	n.aura.amount = 12
	n.aura.emitting = true
	main._players[0].add_child(n.aura)
	n.tag = _sprite(TEX)
	n.tag.position = Vector2(0, -40)
	enemy.add_child(n.tag)
	n.label = Label.new()
	n.label.text = "3"
	main.add_child(n.label)
	n.rect = ColorRect.new()
	n.rect.color = Color.red
	n.rect.rect_size = Vector2(40, 6)
	main.add_child(n.rect)
	n.rect.rect_position = Vector2(-20, 100)
	n.line = Line2D.new()
	n.line.width = 5.0
	n.line.points = PoolVector2Array([Vector2(0, 0), Vector2(100, 0)])
	main.add_child(n.line)
	# Not for clients.
	n.scene_node = load(DISK_SCENE).instance()
	main.add_child(n.scene_node)
	var layer := CanvasLayer.new()
	main.add_child(layer)
	n.layer_child = _sprite(TEX)
	layer.add_child(n.layer_child)
	n.timer = Timer.new()
	main.add_child(n.timer)
	n.sub_child = _sprite(TEX)
	enemy.sprite.add_child(n.sub_child)  # under a node of the enemy's scene, not the enemy
	var holder := WARNING_HOLDER.new()
	enemy.add_child(holder)
	n.warning = Line2D.new()
	holder._warning_line = n.warning
	enemy.add_child(n.warning)  # as WarningChargingAttackBehavior.init does
	return n


func _check_host_side(host: Node, n: Dictionary, before_watch: Node, msg: Array, enemy: Node):
	var records: Dictionary = host._fx._records
	for key in ["pop_main", "pop_gpe", "hazard", "body", "aura", "tag", "label", "rect", "line"]:
		t._check(records.has(n[key].get_instance_id()), "host mirrors %s" % key)
	for key in ["scene_node", "layer_child", "timer", "sub_child", "warning"]:
		t._check(not records.has(n[key].get_instance_id()), "host leaves %s alone" % key)
	t._check(
		not records.has(before_watch.get_instance_id()),
		"a node made before the mirror watched stays the host's"
	)
	var snap := Snapshot.parse(msg[1])
	t._check(not snap.empty() and snap.fx.size() == 9, "the first snapshot lists 9 FX nodes")
	if snap.empty():
		return
	var by_id := {}
	for entry in snap.fx:
		by_id[entry[0]] = entry
	var ids := _ids(host, n)
	var expect := {
		"pop_main": [FxCodec.Parent.MAIN, 0],
		"pop_gpe": [FxCodec.Parent.CONTAINER, FxCodec.CONTAINERS.find("_gpe_container")],
		"hazard": [FxCodec.Parent.MAIN, 0],
		"body": [FxCodec.Parent.FX, ids.hazard],
		"aura": [FxCodec.Parent.PLAYER, 0],
		"tag": [FxCodec.Parent.ENTITY, enemy.get_meta(host.NET_ID_META)],
	}
	for key in expect:
		var entry = by_id.get(ids[key])
		var spawn = entry[1] if entry != null else null
		t._check(
			spawn != null and [spawn[1], spawn[2]] == expect[key],
			"%s goes with parent %s (%s)" % [key, expect[key], spawn]
		)
	var hazard_template: Array = host._fx.templates[by_id[ids.hazard][1][0]]
	t._check(
		hazard_template[0] == "Node2D" and not "kind" in hazard_template[1],
		"a scripted node's template is its class without script variables (%s)" % [hazard_template]
	)


func _ids(host: Node, n: Dictionary) -> Dictionary:
	var ids := {}
	for key in n:
		var record = host._fx._records.get(n[key].get_instance_id())
		ids[key] = record[FxHost.Rec.ID] if record != null else -1
	return ids


func _client_nodes(client: Node, ids: Dictionary) -> Dictionary:
	var c := {}
	for key in ids:
		var record = client._fx._nodes.get(ids[key])
		c[key] = record[0] if record != null else null
	return c


func _check_spawned(client: Node, c: Dictionary, host_values: Array, enemy_id: int) -> void:
	var main: Node = client._main
	for key in ["pop_main", "pop_gpe", "hazard", "body", "aura", "tag", "label", "rect", "line"]:
		t._check(
			c[key] != null and c[key].get_script() == null,
			"client has %s, without script" % key
		)
	if c.values().has(null):
		return
	var pop: Sprite = c.pop_main
	t._check(pop is Sprite and pop.get_parent() == main, "pop sprite under the client's main")
	t._check(
		pop.texture != null and pop.texture.resource_path == TEX,
		"with the host's texture (%s)" % [pop.texture]
	)
	t._check(
		pop.position.distance_to(host_values[0]) <= 0.25,
		"at the host's position (%s, host %s)" % [pop.position, host_values[0]]
	)
	t._check(
		pop.scale.distance_to(host_values[1]) <= 0.002,
		"with the host's scale (%s, host %s)" % [pop.scale, host_values[1]]
	)
	t._check(
		_color_close(pop.modulate, host_values[2]),
		"with the host's modulate (%s, host %s)" % [pop.modulate, host_values[2]]
	)
	t._check(c.pop_gpe.get_parent() == main._gpe_container, "pop sprite under the GPE container")
	t._check(
		c.hazard.get_class() == "Node2D" and c.hazard.get("kind") == null,
		"the hazard is a plain Node2D"
	)
	t._check(
		c.body.get_parent() == c.hazard and c.body.scale.distance_to(Vector2(0.3, 0.3)) < 0.002,
		"its sprite under it"
	)
	t._check(
		c.aura is CPUParticles2D and c.aura.get_parent() == main._players[0] and c.aura.emitting,
		"emitting aura under the player's puppet"
	)
	t._check(c.aura.amount == 12, "aura with the host's amount (%d)" % c.aura.amount)
	var puppet = client._entities.get(enemy_id)
	t._check(puppet != null and c.tag.get_parent() == puppet, "tag under the enemy's puppet")
	t._check(
		c.tag.position.distance_to(Vector2(0, -40)) < 0.5,
		"at its place on the puppet (%s)" % c.tag.position
	)
	t._check(c.label is Label and c.label.text == "3", "label with the host's text")
	t._check(
		c.rect is ColorRect and _color_close(c.rect.color, Color.red)
		and c.rect.rect_size == Vector2(40, 6) and c.rect.rect_position == Vector2(-20, 100),
		"rect with the host's colour, size and place"
	)
	t._check(
		c.line is Line2D and c.line.width == 5.0
		and c.line.points == PoolVector2Array([Vector2(0, 0), Vector2(100, 0)]),
		"line with the host's points and width"
	)


func _check_changed(c: Dictionary) -> void:
	t._check(is_instance_valid(c.label) and c.label.text == "2", "label text follows")
	t._check(
		(
			_color_close(c.rect.color, Color.blue)
			and c.rect.rect_size.distance_to(Vector2(60, 8)) < 0.5
		),
		"rect colour and size follow (%s, %s)" % [c.rect.color, c.rect.rect_size]
	)
	t._check(
		(
			abs(c.line.width - 9.0) < 0.1
			and c.line.points.size() == 3
			and c.line.points[1] == Vector2(50, 50)
		),
		"line points and width follow (%s, %s)" % [c.line.points, c.line.width]
	)
	t._check(not c.aura.emitting, "aura stops emitting")
	t._check(
		c.pop_main.texture != null and c.pop_main.texture.resource_path == TEX2,
		"a swapped texture follows"
	)


# Between two snapshots the client draws a mix of both.
func _check_blend(client: Node, msg_a: Array, msg_b: Array, node: Node) -> void:
	var cache := {}
	var views := []
	var at := 0
	for msg in [msg_a, msg_b]:
		var view := Snapshot.parse(msg[1])
		view.t = at
		at += 33
		Snapshot.resolve(view, cache)
		FxClient.resolve(view, cache)
		views.append(view)
	var scale_index := _prop("scale")
	var id: int = client._fx._nodes.keys()[0]
	for key in client._fx._nodes:
		if client._fx._nodes[key][0] == node:
			id = key
	var a: Vector2 = views[0].fx_by_id[id][1][scale_index]
	var b: Vector2 = views[1].fx_by_id[id][1][scale_index]
	client._fx.apply(client._main, client._entities, client._types, views[0], views[1], 0.5)
	var mid := a.linear_interpolate(b, 0.5)
	t._check(
		a != b and node.scale.distance_to(mid) < 0.002,
		"halfway between two snapshots the scale is halfway (%s of %s..%s)" % [node.scale, a, b]
	)


# After REPEAT snapshots without a change a node sends nothing but its id, except in its
# refresh; a client that missed its spawn builds it from the refresh.
func _check_sparse(msgs: Array, counts: Array, id: int, changed_at: int, quiet_end: int) -> void:
	var quiet_ok := true
	var refreshes := 0
	var cache := {}
	var late_ok := true
	var late_built := false
	var at := 0
	for k in range(0, quiet_end):
		var count: int = counts[k]
		var snap := Snapshot.parse(msgs[k][1])
		var entry = null
		for e in snap.fx:
			if e[0] == id:
				entry = e
		var refresh: bool = (count + id) % FxHost.REFRESH == 0
		if count - changed_at >= FxHost.REPEAT and count - counts[0] >= FxHost.REPEAT:
			var sent := 0
			for value in entry[2]:
				sent += 0 if value == null else 1
			if refresh:
				refreshes += 1
				quiet_ok = quiet_ok and entry[1] != null and sent >= 5
			else:
				quiet_ok = quiet_ok and entry[1] == null and sent == 0
			# A client that joins now: nothing to build until the refresh.
			snap.t = at
			at += 33
			Snapshot.resolve(snap, cache)
			FxClient.resolve(snap, cache)
			var has: bool = snap.fx_by_id.has(id)
			late_ok = late_ok and (has == (refresh or late_built))
			late_built = late_built or has
	t._check(refreshes >= 1, "the quiet snapshots include a refresh (%d)" % refreshes)
	t._check(quiet_ok, "a quiet node sends only its id, and everything in a refresh")
	t._check(late_ok and late_built, "a client that missed the spawn builds the node from a refresh")
	if late_built:
		var values: Array = cache.fx[id][2]
		t._check(
			_color_close(values[_prop("color")], Color.blue),
			"with the host's values"
		)


func _test_shared(host: Node, main: Node, tree: SceneTree):
	var before: int = host._fx.templates.size()
	var sprites := []
	for i in SHARED:
		var sprite := _sprite(TEX)
		sprite.scale = Vector2.ONE * (0.2 + i * 0.01)
		main.add_child(sprite)
		sprite.global_position = Vector2(i * 7, 200 + i)
		sprites.append(sprite)
	_snapshot(host)
	var used := {}
	for sprite in sprites:
		var record = host._fx._records.get(sprite.get_instance_id())
		used[record[FxHost.Rec.SPAWN][0] if record != null else -1] = true
	t._check(
		host._fx.templates.size() - before <= 1 and used.size() == 1 and not used.has(-1),
		(
			"%d pop sprites share one template (%d new, %d used)"
			% [SHARED, host._fx.templates.size() - before, used.size()]
		)
	)
	for sprite in sprites:
		sprite.queue_free()
	yield(tree, "idle_frame")
	_snapshot(host)


func _test_bandwidth(host: Node, main: Node, tree: SceneTree):
	var sprites := []
	for i in BANDWIDTH_NODES:
		var sprite := _sprite(TEX)
		main._gpe_container.add_child(sprite)
		sprite.global_position = Vector2(100 + (i % 10) * 60, 100 + (i / 10) * 60)
		var tween := Tween.new()
		tween.playback_process_mode = Tween.TWEEN_PROCESS_PHYSICS
		sprite.add_child(tween)
		tween.interpolate_property(sprite, "scale", Vector2(0.4, 0.4), Vector2(1.6, 1.6), 3.0)
		tween.interpolate_property(sprite, "modulate:a", 1.0, 0.1, 3.0)
		tween.start()
		sprites.append(sprite)
	var first := _snapshot(host)
	var ids := {}
	for sprite in sprites:
		var record = host._fx._records.get(sprite.get_instance_id())
		if record != null:
			ids[record[FxHost.Rec.ID]] = true
	t._check(ids.size() == BANDWIDTH_NODES, "%d tweened sprites mirrored" % ids.size())
	var spawn_bytes := _section_bytes(first, ids)
	var total := 0
	var largest := 0
	var counted := 0
	for k in BANDWIDTH_SNAPSHOTS:
		yield(tree, "physics_frame")  # two physics frames per snapshot: 30 Hz of a tween
		yield(tree, "physics_frame")
		var msg := _snapshot(host)
		if k >= FxHost.REPEAT:
			total += _section_bytes(msg, ids)
			largest = int(max(largest, _size(msg)))
			counted += 1
	var per_snapshot := float(total) / max(counted, 1)
	print(
		(
			"  info: FX bandwidth: %d tweened sprites (scale and alpha change every snapshot): "
			+ "%.0f B per snapshot (%.1f B per node), %.1f KB/s per client at 30 Hz; "
			+ "spawn snapshot %d B for them; whole snapshots up to %d B"
		)
		% [
			BANDWIDTH_NODES,
			per_snapshot,
			per_snapshot / BANDWIDTH_NODES,
			per_snapshot * 30.0 / 1024.0,
			spawn_bytes,
			largest,
		]
	)
	t._check(per_snapshot > 0, "tweened sprites cost bytes in every snapshot")
	for sprite in sprites:
		sprite.queue_free()
	yield(tree, "idle_frame")


# The bytes of the FX entries of ids in a snapshot, as FxCodec writes them.
static func _section_bytes(msg: Array, ids: Dictionary) -> int:
	var snap := Snapshot.parse(msg[1])
	var entries := []
	for entry in snap.fx:
		if not ids.has(entry[0]):
			continue
		var wire := []
		for i in entry[2].size():
			var value = entry[2][i]
			wire.append(null if value == null else FxCodec.quantize(FxCodec.PROPS[i][1], value))
		entries.append([entry[0], entry[1], wire])
	var buf := StreamPeerBuffer.new()
	FxCodec.write(buf, entries)
	return buf.data_array.size()


func _test_wire() -> void:
	var values := []
	values.resize(FxCodec.PROPS.size())
	var raw := {
		"position": Vector2(12.25, -7.5),
		"rotation": 1.0,
		"scale": Vector2(0.5, -2.0),
		"z_index": -3,
		"modulate": Color(1.5, 0.2, 1.0, 0.5),
		"visible": false,
		"texture": 7,
		"frame": 3,
		"rect_rotation": 45.0,
		"text": "héllo",
		"width": 3.5,
		"points": PoolVector2Array([Vector2(1, 2), Vector2(3.5, -4)]),
	}
	for name in raw:
		var i := _prop(name)
		values[i] = FxCodec.quantize(FxCodec.PROPS[i][1], raw[name])
	var empty := []
	empty.resize(FxCodec.PROPS.size())
	var buf := StreamPeerBuffer.new()
	FxCodec.write(buf, [[5, [2, FxCodec.Parent.ENTITY, 300], values], [3, null, empty]])
	buf.seek(0)
	var read = FxCodec.read(buf)
	var ok: bool = read != null and read.size() == 2 and buf.get_available_bytes() == 0
	ok = ok and read[0][0] == 5 and read[1][0] == 3 and read[1][1] == null
	ok = ok and read[0][1] == [2, FxCodec.Parent.ENTITY, 300]
	var mismatches := []
	if ok:
		for name in raw:
			var got = read[0][2][_prop(name)]
			if not _close(raw[name], got):
				mismatches.append("%s %s != %s" % [name, got, raw[name]])
		for value in read[1][2]:
			ok = ok and value == null
	t._check(ok and mismatches.empty(), "FX entries survive the wire %s" % [mismatches])

	var base := Snapshot.encode(
		{
			"battle_id": 1,
			"t": 10,
			"wave_time_left": 5.0,
			"players": [],
			"ids": PoolIntArray(),
			"types": PoolIntArray(),
			"positions": PoolVector2Array(),
			"flags": PoolByteArray(),
			"poses": {},
			"events": [],
		}
	)
	var head := base.subarray(0, base.size() - 2)  # without the empty FX section
	var valid := _fx_bytes([[10, 1, 0, 0, 0, 0]])
	var parsed := Snapshot.parse(head + valid)
	t._check(
		not parsed.empty() and parsed.fx.size() == 1 and parsed.fx[0][0] == 5,
		"a snapshot with an FX entry parses"
	)
	var width_mask := 1 << _prop("width")
	var nan := StreamPeerBuffer.new()
	FxCodec._put_varint(nan, 1)
	FxCodec._put_varint(nan, 10)
	nan.put_u8(0)
	FxCodec._put_varint(nan, width_mask)
	nan.put_float(NAN)
	var bad := {
		"truncated": valid.subarray(0, valid.size() - 2),
		"bad parent kind": _fx_bytes([[10, 1, 0, FxCodec.Parent.size(), 0, 0]]),
		"mask out of range": _fx_bytes([[10, 0, 1 << FxCodec.PROPS.size()]]),
		"duplicate id": _fx_bytes([[10, 0, 0], [0, 0, 0]]),
		"unknown head bit": _fx_bytes([[10, 2, 0]]),
		"NaN width": nan.data_array,
		"trailing byte": valid + PoolByteArray([0]),
	}
	for label in bad:
		t._check(Snapshot.parse(head + bad[label]).empty(), "malformed FX section rejected: %s" % label)


# Entries of varints: [id zigzag, head, (template, parent kind (u8), parent,) mask].
static func _fx_bytes(entries: Array) -> PoolByteArray:
	var buf := StreamPeerBuffer.new()
	FxCodec._put_varint(buf, entries.size())
	for entry in entries:
		FxCodec._put_varint(buf, entry[0])
		buf.put_u8(entry[1])
		if entry[1] == FxCodec.HEAD_SPAWN:
			FxCodec._put_varint(buf, entry[2])
			buf.put_u8(entry[3])
			FxCodec._put_varint(buf, entry[4])
		FxCodec._put_varint(buf, entry[-1])
	return buf.data_array


# The client's rules for a template from the network.
func _test_rules() -> void:
	var inline: int = SceneDescription.Tag.INLINE
	var good = _rebuild(["Sprite", ["centered", false, "material", [inline, 0]], [
		["CanvasItemMaterial", "", ["blend_mode", CanvasItemMaterial.BLEND_MODE_ADD]]
	]])
	t._check(
		good is Sprite and not good.centered and good.material is CanvasItemMaterial
		and good.material.blend_mode == CanvasItemMaterial.BLEND_MODE_ADD,
		"a template rebuilds as its class, with an inline material"
	)
	if good is Node:
		good.free()
	var bad := {
		"a class outside CLASSES": ["Button", [], []],
		"a script on the node": [
			"Node2D", ["script", [SceneDescription.Tag.PATH, HAZARD_PATH]], []
		],
		"a script on an inline resource": [
			"Sprite", ["material", [inline, 0]], [["CanvasItemMaterial", HAZARD_PATH, []]]
		],
		"an inline resource outside its classes": [
			"Sprite", ["material", [inline, 0]], [["ImageTexture", "", []]]
		],
		"a property the class does not store": ["Sprite", ["no_such_value", 1], []],
		"malformed": ["Sprite", []],
	}
	for label in bad:
		var built = _rebuild(bad[label])
		t._check(built is String, "template rejected: %s (%s)" % [label, built])
		if built is Node:
			built.free()


static func _rebuild(description):
	return SceneDescription.new().rebuild_node(
		description, FxRules.CLASSES, FxRules.RESOURCE_CLASSES
	)


static func _prop(name: String) -> int:
	for i in FxCodec.PROPS.size():
		if FxCodec.PROPS[i][0] == name:
			return i
	return -1


static func _close(a, b) -> bool:
	if b == null:
		return false
	match typeof(a):
		TYPE_VECTOR2:
			return a.distance_to(b) <= 0.5
		TYPE_REAL:
			return abs(a - b) <= 0.01
		TYPE_COLOR:
			return _color_close(a, b)
		TYPE_VECTOR2_ARRAY:
			if a.size() != b.size():
				return false
			for i in a.size():
				if a[i].distance_to(b[i]) > 0.5:
					return false
			return true
	return typeof(a) == typeof(b) and a == b


static func _color_close(a: Color, b: Color) -> bool:
	var step := 1.0 / FxCodec.COLOR_STEPS
	return (
		abs(a.r - b.r) <= step and abs(a.g - b.g) <= step and abs(a.b - b.b) <= step
		and abs(a.a - b.a) <= step
	)


static func _sprite(path: String) -> Sprite:
	var sprite := Sprite.new()
	sprite.texture = load(path)
	return sprite


static func _size(msg: Array) -> int:
	return msg[1].size()


func _snapshot(host: Node) -> Array:
	return bytes2var(var2bytes(host._build_snapshot()), false)


# The newest snapshot, then frames until the client renders it, and two more: the lag is in
# whole ms, so the first frame at 0 can still be a blend just short of it.
func _feed(client: Node, msg: Array):
	var snap := Snapshot.parse(msg[1])
	snap.t = OS.get_ticks_msec() - AGE_MSEC
	client._on_snapshot(snap)
	var until := OS.get_ticks_msec() + RENDER_WAIT_MSEC
	var frames := 0
	while frames < 3 or (client.interp_lag_msec > 0 and OS.get_ticks_msec() < until):
		yield(t.get_tree(), "idle_frame")
		frames += 1
	for _i in 2:
		yield(t.get_tree(), "idle_frame")
