extends Reference
# Part of suite fx_rules (fx_rules_tests.gd runs it): a Panel with an inline StyleBoxFlat, the
# way Kozmik draws its area telegraphs and countdown pills, reaches a client with the host's rect,
# background and border under the host's parent. The node setups follow Kozmik's scripts
# (CosmicEnemies' solar wind strip, CosmicZones' spore tide lane, slag band and countdown pill),
# written out here as plain nodes. Also: 20 equal strips make one template, a stylebox colour
# changed after the spawn makes none, and the client's Panels take no mouse.

const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const FxHost := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_host.gd")
const FxRules := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_rules.gd")
const SceneDescription := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/scene_description.gd"
)
const AGE_MSEC := 1000  # every snapshot this old when it comes (fx_mirror_tests.gd)
const RENDER_WAIT_MSEC := 3000
const STRIPS := 20
# The zone's rect as ZoneService gives it, on the wire's half-pixel grid.
const ZONE := Rect2(-960, -540, 1920, 1080)
const PROBE_FRAMES := 5
const PROBE_MSEC := 100
const DRAWS := 100
const DRAW_SIZE := Vector2(16383, 16383)  # the largest rect_size the wire carries

var t: Node
var _inline: int = SceneDescription.Tag.INLINE


func _init(test_mod: Node) -> void:
	t = test_mod


# A Panel's StyleBoxFlat at and past every limit: held to its ranges (one warning each), the
# Panel takes no mouse or focus on a client whatever the host sends, another inline stylebox
# class refuses the template, one of another class as the override is dropped. Drawing the most
# a template holds on the largest rect the wire carries stays cheap, and the Panel lives in the
# tree for PROBE_FRAMES frames.
func test_stylebox():
	yield(t.get_tree(), "idle_frame")  # a function state even when it returns early
	var big := 1 << 30
	var hostile := [
		"anti_aliasing", true, "anti_aliasing_size", 1e30, "border_blend", true,
		"border_width_bottom", big, "border_width_left", big, "border_width_right", big,
		"border_width_top", -5, "content_margin_left", 1e30, "content_margin_top", -1e30,
		"corner_detail", big, "corner_radius_bottom_left", -7, "corner_radius_bottom_right", big,
		"corner_radius_top_left", big, "corner_radius_top_right", big, "draw_center", true,
		"expand_margin_bottom", -1e30, "expand_margin_left", 1e30, "expand_margin_right", 1e30,
		"expand_margin_top", 1e30, "shadow_color", Color(1, 0, 0, 1),
		"shadow_offset", Vector2(1e30, -1e30), "shadow_size", big, "skew", Vector2(1e30, -1e30),
	]
	var properties := [
		"mouse_filter", Control.MOUSE_FILTER_STOP, "focus_mode", Control.FOCUS_ALL,
		"custom_styles/panel", [_inline, 0],
	]
	var warned := {}
	var panel = _build(["Panel", properties, [["StyleBoxFlat", "", hostile]]], warned)
	var box = panel.get_stylebox("panel") if panel is Panel else null
	t._check(box is StyleBoxFlat, "a Panel with a hostile StyleBoxFlat builds (%s)" % [panel])
	if not box is StyleBoxFlat:
		if panel is Node:
			panel.free()
		return
	var held := {
		"anti_aliasing_size": 10.0,
		"border_width_left": FxRules.MAX_BORDER,
		"border_width_top": 0,
		"content_margin_left": FxRules.MAX_EXTENT,
		"content_margin_top": -1.0,
		"corner_detail": FxRules.MAX_CORNER_DETAIL,
		"corner_radius_bottom_left": 0,
		"corner_radius_top_left": FxRules.MAX_CORNER_RADIUS,
		"expand_margin_bottom": 0.0,
		"expand_margin_left": FxRules.MAX_EXPAND,
		"shadow_offset": Vector2(FxRules.MAX_EXTENT, -FxRules.MAX_EXTENT),
		"shadow_size": FxRules.MAX_SHADOW,
		"skew": Vector2(1, -1),
	}
	var wrong := []
	for name in held:
		var got = box.get(name)
		if typeof(got) != typeof(held[name]) or got != held[name]:
			wrong.append("%s %s" % [name, got])
	var notes: Dictionary = warned.get(FxRules.RULE_WARNINGS, {})
	t._check(
		wrong.empty() and notes.has("hold StyleBoxFlat.corner_detail"),
		"its values are held to their ranges, with warnings up to the cap (wrong %s, warned %s)" % [
			wrong, notes.keys()
		]
	)
	t._check(
		panel.mouse_filter == Control.MOUSE_FILTER_IGNORE and panel.focus_mode == Control.FOCUS_NONE,
		"a Panel the host sends with mouse_filter STOP and focus takes neither on a client"
	)
	_test_others()
	var raw := StyleBoxFlat.new()  # the same values without the rules, as the engine takes them
	for j in range(0, hostile.size(), 2):
		raw.set(hostile[j], hostile[j + 1])
	var strip := StyleBoxFlat.new()  # Kozmik's strip
	strip.set_border_width_all(3)
	var rid: RID = panel.get_canvas_item()
	var usec := []
	for style in [strip, box, raw]:
		var start := OS.get_ticks_usec()
		for _i in DRAWS:
			style.draw(rid, Rect2(Vector2.ZERO, DRAW_SIZE))
			VisualServer.canvas_item_clear(rid)
		usec.append(float(OS.get_ticks_usec() - start) / DRAWS)
	print("  info: StyleBoxFlat draw on %s: %.1f us Kozmik's strip, %.1f us the most a template" % [
		DRAW_SIZE, usec[0], usec[1]
	] + " holds, %.1f us the same without the rules" % usec[2])
	t._check(
		usec[1] * DRAWS < PROBE_MSEC * 1000,
		"probe %d draws of the most a StyleBoxFlat holds: %.1f ms (at most %d)" % [
			DRAWS, usec[1] * DRAWS / 1000.0, PROBE_MSEC
		]
	)
	panel.rect_size = DRAW_SIZE
	t.add_child(panel)
	for _i in PROBE_FRAMES:
		yield(t.get_tree(), "idle_frame")
	t._check(is_instance_valid(panel) and panel.is_inside_tree(), "and lives in the tree")
	panel.queue_free()
	yield(t.get_tree(), "idle_frame")


# A ColorRect takes no mouse on a client either; StyleBoxTexture inline refuses the template, a
# Gradient as the override is dropped.
func _test_others() -> void:
	var plain = _build(["ColorRect", [], []])
	t._check(
		plain is ColorRect and plain.mouse_filter == Control.MOUSE_FILTER_IGNORE,
		"a ColorRect with the default mouse_filter (STOP) takes no mouse on a client either"
	)
	var texture_box = _build(
		["Panel", ["custom_styles/panel", [_inline, 0]], [["StyleBoxTexture", "", []]]]
	)
	t._check(texture_box is String, "an inline StyleBoxTexture refuses the template")
	var warned := {}
	var gradient = _build(
		["Panel", ["custom_styles/panel", [_inline, 0]], [["Gradient", "", []]]], warned
	)
	t._check(
		gradient is Panel
		and warned.get(FxRules.RULE_WARNINGS, {}).has("drop Panel.custom_styles/panel"),
		"a Gradient as the Panel's stylebox is dropped, the Panel builds"
	)
	for built in [plain, texture_box, gradient]:
		if built is Node:
			built.free()


# The client's way to a node (FxRules.build).
static func _build(description, warned := {}):
	var built = FxRules.build(description, FxRules.skipped(), warned)
	return built[1] if built is Array else built


func run(together: Node):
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
	var shapes := {
		"strip": _strip(main),
		"lane": _lane(main),
		"slag": _slag(main),
		"pill": _pill(main),
	}
	var msg := _snapshot(host)
	var ids := {}  # shape -> [holder fx id, panel fx id]
	var spawns := {}  # shape -> the panel's spawn
	for key in shapes:
		var holder: Node = shapes[key].get_parent()
		var records: Array = [_record(host, holder), _record(host, shapes[key])]
		ids[key] = [-1, -1]
		if records.has(null):
			t._check(false, "the host mirrors Kozmik's %s and its holder" % key)
			continue
		ids[key] = [records[0][FxHost.Rec.ID], records[1][FxHost.Rec.ID]]
		spawns[key] = records[1][FxHost.Rec.SPAWN]
	_check_host(host, spawns)
	yield(_test_strips(host, main, tree, shapes.strip, spawns), "completed")

	var start: Dictionary = bytes2var(var2bytes(host._battle_start_body()), false)
	start["fx"] = {}
	for idx in host._fx.templates.size():
		start.fx[idx] = bytes2var(var2bytes(host._fx.templates[idx]), false)
	var host_shapes := {}
	for key in shapes:
		var panel: Panel = shapes[key]
		var style: StyleBoxFlat = panel.get_stylebox("panel")
		host_shapes[key] = [panel.rect_position, panel.rect_size, style.duplicate()]
	host.session.peers.erase(-7)
	host._end_battle()

	client._on_battle_start(start)
	yield(client, "battle_entered")
	yield(_feed(client, msg), "completed")
	var parents := {
		"strip": client._main._fire_puddles_container,
		"lane": client._main._gpe_container,
		"slag": client._main._fire_puddles_container,
		"pill": client._main,
	}
	for key in shapes:
		_check_client(client, key, ids[key], host_shapes[key], parents[key])
	client._leave_battle()
	Puppet.set_active(false)
	host.set_process(true)


# cosmic_boss_signatures.gd _wind_start: the burning wall's strip at the zone's right edge.
func _strip(main: Node) -> Panel:
	var strip := Rect2(ZONE.end.x - 170.0, ZONE.position.y, 170.0, ZONE.size.y)
	var holder := Node2D.new()
	var cr := Panel.new()
	var sb_w := StyleBoxFlat.new()
	sb_w.bg_color = Color(1.0, 0.34, 0.08, 0.24)
	sb_w.border_color = Color(1.0, 0.62, 0.16, 0.90)
	sb_w.set_border_width_all(3)
	cr.add_stylebox_override("panel", sb_w)
	cr.rect_position = strip.position
	cr.rect_size = strip.size
	cr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(cr)
	main._fire_puddles_container.add_child(holder)  # KFX.add_floor(holder, false)
	return cr


# nebula_rift_mechanics.gd _start_spore_tide: the lane the tide sweeps (TIDE_HALF_H 115).
func _lane(main: Node) -> Panel:
	var y := 120.0
	var lane := Node2D.new()
	lane.z_index = 0
	var lr := Panel.new()
	var sb_t := StyleBoxFlat.new()
	sb_t.bg_color = Color(0.32, 0.95, 0.78, 0.14)
	sb_t.border_color = Color(0.42, 1.0, 0.82, 0.80)
	sb_t.set_border_width_all(3)
	lr.add_stylebox_override("panel", sb_t)
	lr.rect_position = Vector2(ZONE.position.x, y - 115.0)
	lr.rect_size = Vector2(ZONE.size.x, 115.0 * 2.0)
	lr.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lane.add_child(lr)
	main._gpe_container.add_child(lane)  # FX.add_floor(lane, true)
	return lr


# solar_forge_mechanics.gd _start_slag_flood: the band at the zone's bottom (SLAG_BAND_H 195).
func _slag(main: Node) -> Panel:
	var band := Rect2(ZONE.position.x, ZONE.end.y - 195.0, ZONE.size.x, 195.0)
	var node := Node2D.new()
	node.z_index = 0
	node.modulate = Color(1.0, 0.42, 0.12, 0.25)
	var bg := Panel.new()
	var sb_s := StyleBoxFlat.new()
	sb_s.bg_color = Color(1.0, 0.32, 0.08, 0.32)
	sb_s.border_color = Color(1.0, 0.62, 0.18, 0.92)
	sb_s.set_border_width_all(3)
	bg.add_stylebox_override("panel", sb_s)
	bg.rect_position = band.position
	bg.rect_size = band.size
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	node.add_child(bg)
	main._fire_puddles_container.add_child(node)  # FX.add_floor(node, false)
	return bg


# cosmic_zone_fx.gd countdown: the matte pill behind the seconds left.
func _pill(main: Node) -> Panel:
	var holder := Node2D.new()
	holder.z_index = 20
	main.add_child(holder)
	holder.global_position = Vector2(300, 200) + Vector2(0.0, -76.0)
	holder.scale = Vector2(1.18, 1.18)
	var pill := Panel.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.05, 0.05, 0.06, 0.86)
	sb.border_color = Color(0.32, 0.32, 0.36, 0.90)
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(3)
	pill.add_stylebox_override("panel", sb)
	pill.rect_position = Vector2(-42.0, -20.0)
	pill.rect_size = Vector2(84.0, 38.0)
	pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.add_child(pill)
	return pill


func _check_host(host: Node, spawns: Dictionary) -> void:
	if spawns.size() != 4:
		return
	var templates := {}
	for key in spawns:
		templates[spawns[key][0]] = true
	t._check(
		templates.size() == 4,
		"the four shapes differ in their stylebox only: four Panel templates (%d)" % templates.size()
	)
	var warned: Dictionary = host._fx._warned
	t._check(
		warned.get(FxRules.RULE_WARNINGS, {}).empty(),
		"Kozmik's Panels drop and hold nothing (%s)" % [warned.get(FxRules.RULE_WARNINGS, {})]
	)
	var description: Array = host._fx.templates[spawns.pill[0]]
	var size := var2bytes(description).size()
	t._check(
		description[0] == "Panel" and description[2].size() == 1
		and description[2][0][0] == "StyleBoxFlat" and size <= FxRules.MAX_TEMPLATE_BYTES,
		"the pill's template is a Panel with one inline StyleBoxFlat (%d B)" % size
	)
	print("  info: Kozmik's countdown pill as an FX template: %d B" % size)


# STRIPS more strips (as many solar winds): no new template, no new describe (the host's
# signature reads the stylebox). Then the wind's pulse (_wind_step sets bg_color every frame).
func _test_strips(host: Node, main: Node, tree: SceneTree, first: Panel, spawns: Dictionary):
	var count: int = host._fx.templates.size()
	var describes: int = host._fx.counters.describes
	var strips := []
	for _i in STRIPS:
		strips.append(_strip(main))
	for _i in 3:  # MAX_DESCRIBES a snapshot, whatever the signatures save
		_snapshot(host)
		yield(tree, "physics_frame")
	var used := {}
	for strip in strips:
		var record = _record(host, strip)
		used[record[FxHost.Rec.SPAWN][0] if record != null else -1] = true
	t._check(
		used.size() == 1 and spawns.has("strip") and used.has(spawns.strip[0]),
		"%d equal strips use one template, the first strip's (%s)" % [STRIPS, used.keys()]
	)
	t._check(
		host._fx.templates.size() == count and host._fx.counters.describes == describes,
		"and make no new template and no describe (%d, %d)" % [
			host._fx.templates.size() - count, host._fx.counters.describes - describes
		]
	)
	var style: StyleBoxFlat = first.get_stylebox("panel")
	var spawned := style.bg_color
	style.bg_color = Color(1.0, 0.34, 0.08, 0.34)
	_snapshot(host)
	t._check(
		host._fx.templates.size() == count,
		"a stylebox colour changed after the spawn makes no template (clients keep the first)"
	)
	style.bg_color = spawned
	for strip in strips:
		strip.get_parent().free()


func _check_client(client: Node, key: String, ids: Array, host: Array, parent: Node) -> void:
	var holder = client._fx._nodes.get(ids[0])
	var record = client._fx._nodes.get(ids[1])
	var panel = record[0] if record != null else null
	t._check(panel is Panel and holder != null, "client has Kozmik's %s as a Panel" % key)
	if not panel is Panel or holder == null:
		return
	t._check(
		panel.get_parent() == holder[0] and holder[0].get_parent() == parent,
		"%s: under its holder, under the host's parent (%s)" % [key, holder[0].get_parent()]
	)
	t._check(
		panel.rect_position.distance_to(host[0]) < 0.5 and panel.rect_size.distance_to(host[1]) < 0.5,
		"%s: the host's rect (%s, host %s)" % [
			key, Rect2(panel.rect_position, panel.rect_size), Rect2(host[0], host[1])
		]
	)
	var style = panel.get_stylebox("panel")
	var want: StyleBoxFlat = host[2]
	t._check(
		style is StyleBoxFlat
		and style.bg_color.is_equal_approx(want.bg_color)
		and style.border_color.is_equal_approx(want.border_color),
		"%s: the host's background and border colour" % key
	)
	if not style is StyleBoxFlat:
		return
	var same := true
	for margin in [MARGIN_LEFT, MARGIN_TOP, MARGIN_RIGHT, MARGIN_BOTTOM]:
		same = same and style.get_border_width(margin) == want.get_border_width(margin)
	for corner in [CORNER_TOP_LEFT, CORNER_TOP_RIGHT, CORNER_BOTTOM_RIGHT, CORNER_BOTTOM_LEFT]:
		same = same and style.get_corner_radius(corner) == want.get_corner_radius(corner)
	t._check(same, "%s: the host's border widths and corner radii" % key)
	t._check(
		panel.mouse_filter == Control.MOUSE_FILTER_IGNORE and panel.focus_mode == Control.FOCUS_NONE,
		"%s: takes no mouse and no focus on the client" % key
	)


static func _record(host: Node, node: Node):
	return host._fx._records.get(node.get_instance_id())


func _snapshot(host: Node) -> Array:
	return bytes2var(var2bytes(host._build_snapshot()), false)


# As fx_mirror_tests.gd: the newest snapshot, then frames until the client renders it.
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
