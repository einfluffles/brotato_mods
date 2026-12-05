extends Reference
# Suite fx_mirror, second part: what review found. A Label with theme overrides, templates shared
# across positions and particle directions, a texture whose type comes late, a puppet's own node
# standing in for the host's (not a warning line), the client's bounds on a template, the codec's
# text cut and colour, and FX under an entity that leaves the snapshots and comes back.

const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const FxCodec := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_codec.gd")
const FxHost := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_host.gd")
const FxClient := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_client.gd")
const FxRules := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_rules.gd")
const WARNING_HOLDER := preload(
	"res://mods-unpacked/einfluffles-TogetherTests/fixtures/fx_warning_holder.gd"
)
const ENEMY := "res://entities/units/enemies/crash_zone/basic/baby_alien/baby_alien.tscn"
const TEX := "res://particles/sprites/particle_10.png"
const LATE_TEX := "res://particles/sprites/particle_12.png"
const FONT := "res://resources/fonts/actual/base/font_26.tres"
const AGE_MSEC := 1000
const RENDER_WAIT_MSEC := 3000

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(together: Node):
	_test_codec()
	_test_bounds()
	var host: Node = together.battle_host
	var client: Node = together.battle_client
	var tree := t.get_tree()
	host.set_process(false)
	tree.change_scene("res://main.tscn")
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	var main := tree.current_scene
	host._start_battle(main)
	host.session._add_peer(-7).ready = true  # FX capture needs one (BattleHost._build_snapshot)
	var spawner = main.get("_entity_spawner")
	var enemies := []
	for i in 3:
		var enemy: Node = t._spawn_on_host(
			spawner, ENEMY, EntityType.ENEMY, Vector2(300 + i * 200, 400)
		)
		enemy.propagate_call("set_physics_process", [false])
		enemies.append(enemy)
	var n := _make_nodes(main, enemies)
	var msg := _snapshot(host)
	var ids := {}
	for key in n:
		var record = host._fx._records.get(n[key].get_instance_id())
		ids[key] = record[FxHost.Rec.ID] if record != null else -1
	var spawn_of := {}
	for key in n:
		var record = host._fx._records.get(n[key].get_instance_id())
		spawn_of[key] = record[FxHost.Rec.SPAWN] if record != null else null
	_check_host(host, spawn_of)
	yield(_test_entity_gone(host, main, enemies[2], ids), "completed")

	var start: Dictionary = bytes2var(var2bytes(host._battle_start_body()), false)
	var late_idx: int = host._types.get(LATE_TEX, -1)
	start.types.erase(late_idx)  # its TYPE_DEF comes later
	var held := {}  # templates the client gets once its puppets exist
	start["fx"] = {}
	for idx in host._fx.templates.size():
		var description = bytes2var(var2bytes(host._fx.templates[idx]), false)
		if spawn_of.glow != null and idx == spawn_of.glow[0]:
			held[idx] = description
		elif spawn_of.tether != null and idx == spawn_of.tether[0]:
			held[idx] = description
		else:
			start.fx[idx] = description
	var net_ids := [enemies[0].get_meta(host.NET_ID_META), enemies[1].get_meta(host.NET_ID_META)]
	host.session.peers.erase(-7)
	host._end_battle()

	client._on_battle_start(start)
	yield(client, "battle_entered")
	yield(_feed(client, msg), "completed")
	var c := {}
	for key in ids:
		var record = client._fx._nodes.get(ids[key])
		c[key] = record[0] if record != null else null
	_check_label(c.label)
	t._check(
		c.rect_a != null and c.rect_b != null
		and c.rect_b.rect_position.distance_to(Vector2(200, 50)) < 1.0
		and c.rect_b.rect_size.distance_to(Vector2(30, 4)) < 1.0,
		"a shared ColorRect template takes each node's own position and size"
	)
	t._check(
		c.sparks_b != null and c.sparks_b.direction.distance_to(Vector2(0, 1)) < 0.01,
		"a particle direction follows as a value (%s)" % [c.sparks_b.direction if c.sparks_b else null]
	)
	yield(_test_late_texture(client, c.late, late_idx), "completed")
	yield(_test_twins(client, held, ids, net_ids), "completed")
	client._leave_battle()
	Puppet.set_active(false)
	host.set_process(true)


func _make_nodes(main: Node, enemies: Array) -> Dictionary:
	var n := {}
	n.label = Label.new()
	n.label.text = "4.2s"
	n.label.add_font_override("font", load(FONT))
	n.label.add_color_override("font_color", Color(1, 0.5, 0.25, 1))
	main.add_child(n.label)
	# The stampede's line and Kozmik's countdown bars: ColorRects that differ in place only.
	n.rect_a = ColorRect.new()
	n.rect_a.color = Color.red
	main.add_child(n.rect_a)
	n.rect_a.rect_position = Vector2(-100, 300)
	n.rect_a.rect_size = Vector2(4000, 6)
	n.rect_b = ColorRect.new()
	n.rect_b.color = Color.red
	main.add_child(n.rect_b)
	n.rect_b.rect_position = Vector2(200, 50)
	n.rect_b.rect_size = Vector2(30, 4)
	# Kozmik's charge sparks: one direction per charge.
	n.sparks_a = CPUParticles2D.new()
	n.sparks_a.direction = Vector2(1, 0)
	main.add_child(n.sparks_a)
	n.sparks_b = CPUParticles2D.new()
	n.sparks_b.direction = Vector2(0, 1)
	main.add_child(n.sparks_b)
	n.late = Sprite.new()
	n.late.texture = load(LATE_TEX)
	n.late.centered = false  # a template of its own
	main.add_child(n.late)
	n.late.position = Vector2(50, 50)
	# Kozmik's cosmic_neutral glow: made in the entity's _ready, which a puppet runs too.
	n.glow = Sprite.new()
	n.glow.texture = load(TEX)
	n.glow.offset = Vector2(0, -3)  # a template of its own
	n.glow.modulate = Color(1, 1, 1, 0.45)
	enemies[1].add_child(n.glow)
	# Kozmik's tether on an enemy: a Line2D, as is a warning line.
	n.tether = Line2D.new()
	n.tether.width = 7.0
	n.tether.points = PoolVector2Array([Vector2.ZERO, Vector2(40, 0)])
	enemies[0].add_child(n.tether)
	# Item 7: an FX node under an entity, with a child of its own.
	n.ring = Node2D.new()
	enemies[2].add_child(n.ring)
	n.ring_child = Sprite.new()
	n.ring_child.texture = load(TEX)
	n.ring.add_child(n.ring_child)
	return n


func _check_host(host: Node, spawn_of: Dictionary) -> void:
	for key in spawn_of:
		t._check(spawn_of[key] != null, "host mirrors %s" % key)
	if spawn_of.values().has(null):
		return
	t._check(
		spawn_of.rect_a[0] == spawn_of.rect_b[0],
		"ColorRects at other places share a template (margins are not in it)"
	)
	t._check(
		spawn_of.sparks_a[0] == spawn_of.sparks_b[0],
		"particles that differ in direction only share a template"
	)
	var template: Array = host._fx.templates[spawn_of.label[0]]
	var names: Array = template[1]
	t._check(
		names.has("custom_fonts/font") and names.has("custom_colors/font_color"),
		"a Label's template holds its theme overrides"
	)


# Its entity leaves the snapshots: the node and its FX child are not listed; back, both go out
# with their spawn data again.
func _test_entity_gone(host: Node, main: Node, enemy: Node, ids: Dictionary):
	var types := funcref(host, "_type_idx")
	var templates := funcref(host, "_on_fx_template")
	var live: Dictionary = host._live_ids.duplicate()
	live.erase(enemy.get_meta(host.NET_ID_META))
	var count: int = host._snapshot_count + 7
	var listed := _listed(host._fx.capture(main, live, count, types, templates))
	t._check(
		not listed.has(ids.ring) and not listed.has(ids.ring_child),
		"an FX node under an entity that left the snapshots, and its child, are not listed"
	)
	yield(t.get_tree(), "physics_frame")
	listed = _listed(host._fx.capture(main, host._live_ids, count + 1, types, templates))
	var ring = listed.get(ids.ring)
	var child = listed.get(ids.ring_child)
	t._check(
		ring != null and child != null and ring[1] != null and child[1] != null,
		"listed again, both go out with their spawn data"
	)
	t._check(
		child != null and child[2][_prop("texture")] != null,
		"and with all their values"
	)
	host._fx._last_ids.clear()  # leave the ids as the snapshots know them


static func _listed(entries: Array) -> Dictionary:
	var by_id := {}
	for entry in entries:
		by_id[entry[0]] = entry
	return by_id


func _check_label(label) -> void:
	t._check(label is Label, "the client mirrors a Label with theme overrides")
	if not label is Label:
		return
	var font = label.get("custom_fonts/font")
	t._check(
		font is Font and font.resource_path == FONT,
		"its font override comes along (%s)" % [font]
	)
	t._check(
		label.has_color_override("font_color")
		and label.get("custom_colors/font_color").is_equal_approx(Color(1, 0.5, 0.25, 1)),
		"its colour override comes along"
	)


func _test_late_texture(client: Node, sprite, idx: int):
	t._check(
		sprite is Sprite and sprite.texture == null,
		"a sprite whose texture type has not come shows without it"
	)
	t._check(idx >= 0 and not client._types.has(idx), "the type is not defined on the client")
	client._define_type(idx, LATE_TEX)
	for _i in 3:
		yield(t.get_tree(), "idle_frame")
	t._check(
		sprite is Sprite and sprite.texture == load(LATE_TEX),
		"the texture is applied once its type comes"
	)


# The templates come after the puppets got nodes of their own: the glow stands in for the host's,
# the warning line does not stand in for the tether.
func _test_twins(client: Node, held: Dictionary, ids: Dictionary, net_ids: Array):
	var tethered = client._entities.get(net_ids[0])
	var glowing = client._entities.get(net_ids[1])
	t._check(tethered != null and glowing != null, "the client has both puppets")
	if tethered == null or glowing == null:
		return
	var own_glow := Sprite.new()
	own_glow.texture = load(TEX)
	glowing.add_child(own_glow)
	var holder := WARNING_HOLDER.new()
	tethered.add_child(holder)
	var line := Line2D.new()
	holder._warning_line = line
	tethered.add_child(line)
	for idx in held:
		client._fx.define(idx, held[idx])
	for _i in 3:
		yield(t.get_tree(), "idle_frame")
	var twin = client._fx._twins.get(ids.glow)
	t._check(
		twin != null and twin[1] == own_glow.get_instance_id()
		and not client._fx._nodes.has(ids.glow),
		"the puppet's own glow stands in for the host's"
	)
	t._check(_sprites(glowing) == 1, "one glow on the puppet (%d)" % _sprites(glowing))
	var tether = client._fx._nodes.get(ids.tether)
	t._check(
		tether != null and tether[0] != line and tether[0].get_parent() == tethered
		and not client._fx._twins.has(ids.tether),
		"a puppet's warning line does not stand in for a Line2D the host mirrors"
	)


static func _sprites(node: Node) -> int:
	var count := 0
	for child in node.get_children():
		if child is Sprite and child.owner == null and child.filename == "":
			count += 1
	return count


func _test_codec() -> void:
	var text := ""
	for _i in 150:
		text += "é"  # 2 bytes each: 300 B
	var values := []
	values.resize(FxCodec.PROPS.size())
	values[_prop("text")] = FxCodec.quantize(FxCodec.Kind.TEXT, text)
	values[_prop("modulate")] = FxCodec.quantize(FxCodec.Kind.COLOR, Color(1, 1, 1, 1))
	var buf := StreamPeerBuffer.new()
	FxCodec.write(buf, [[1, null, values]])
	var read := StreamPeerBuffer.new()
	read.data_array = buf.data_array
	var entries = FxCodec.read(read)
	var got = entries[0][2] if entries is Array and entries.size() == 1 else null
	var cut: String = got[_prop("text")] if got != null else ""
	t._check(
		cut.length() > 100 and cut == text.left(cut.length()),
		"a text cut at 255 B keeps whole characters (%d of 150)" % cut.length()
	)
	var color = got[_prop("modulate")] if got != null else null
	t._check(color == Color(1, 1, 1, 1), "colour 1.0 comes back exactly (%s)" % [color])


func _test_bounds() -> void:
	var points := PoolVector2Array()
	for i in 1000:
		points.append(Vector2(i, i))
	var cases := {
		"over MAX_TEMPLATE_BYTES": ["Polygon2D", ["polygon", points], []],
		"a value snapshots carry (amount)": ["CPUParticles2D", ["amount", 5], []],
		"a value snapshots carry (position)": ["Sprite", ["position", Vector2(1, 1)], []],
	}
	for label in cases:
		var built = FxClient.new()._rebuild(cases[label])
		t._check(built is String, "client rejects a template with %s (%s)" % [label, built])
		if built is Node:
			built.free()
	var particles = FxClient.new()._rebuild(["CPUParticles2D", ["fixed_fps", 100000], []])
	t._check(
		particles is CPUParticles2D and particles.fixed_fps == FxRules.MAX_FIXED_FPS,
		"particles' fixed_fps is held to %d" % FxRules.MAX_FIXED_FPS
	)
	if particles is Node:
		particles.free()
	var line = FxClient.new()._rebuild(["Line2D", ["round_precision", 1000000], []])
	t._check(
		line is Line2D and line.round_precision == FxRules.MAX_ROUND_PRECISION,
		"a line's round_precision is held to %d" % FxRules.MAX_ROUND_PRECISION
	)
	if line is Node:
		line.free()


static func _prop(name: String) -> int:
	for i in FxCodec.PROPS.size():
		if FxCodec.PROPS[i][0] == name:
			return i
	return -1


func _snapshot(host: Node) -> Array:
	return bytes2var(var2bytes(host._build_snapshot()), false)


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
