extends Reference
# Suite host_report: the host's telemetry lines in the log (sync/host_report.gd): the numbers of
# a scripted battle against what the test counts itself, nothing personal in them, and what the
# report costs per snapshot.

const HostReport := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/host_report.gd")
const HAZARD := preload("res://mods-unpacked/einfluffles-TogetherTests/fixtures/fx_hazard.gd")
const ENEMY := "res://entities/units/enemies/crash_zone/basic/baby_alien/baby_alien.tscn"
const TEX := "res://particles/sprites/particle_10.png"
const MOD_ID := "einfluffles-TogetherTests"
const MOD_TEXTURE := "res://mods-unpacked/einfluffles-TogetherTests/host_report.png"
const PEER := 76561198000000042  # made up; sends to it go nowhere without Steam
const PEER_NAME := "Report Tester"
const PROBE := -1  # a key of BattleHost._live_ids that only the last snapshot's has
# A script that names its node's class itself.
const ODD_CLASS := "extends Panel\n\n\nfunc get_class():\n\treturn \"Player 76561198000000042\"\n"
const ENEMIES := 4
const STEPS := 400  # a full window and a partial one
const COST_SNAPSHOTS := 900
const COST_NODES := 2000
const COST_ROUNDS := 5
const MAX_COST_USEC := 20.0  # the brief's 0.02 ms per snapshot

var t: Node
var _texture: Texture  # of the test mod (MOD_TEXTURE)


# Its clock moves by the scripted steps, one per call. Notes where in BattleHost._physics_process
# begin and snapshot run: before _build_snapshot (the last snapshot's _live_ids), before the send.
class ScriptedReport extends "res://mods-unpacked/einfluffles-BrotatoTogether/sync/host_report.gd":
	var steps := []
	var calls := 0
	var usec := 0
	var host: Node = null
	var steam = null  # StubSteam
	var probe := 0
	var at_begin := []  # whether the last snapshot's _live_ids were there
	var at_snapshot := []  # snapshots sent

	func _now() -> int:
		usec += steps[calls] if calls < steps.size() else 1
		calls += 1
		return usec

	func begin(main: Node) -> void:
		at_begin.append(host._live_ids.has(probe))
		.begin(main)

	func snapshot(bytes: int, entities: int, fx, types: int) -> void:
		at_snapshot.append(steam.snapshots)
		.snapshot(bytes, entities, fx, types)


# GodotSteam's send, counting snapshots.
class StubSteam:
	extends Reference
	var snapshots := 0

	# gdlint: disable=function-name
	func sendMessageToUser(_steam_id, _data, _flags, channel) -> int:
		snapshots += 1 if channel == 1 else 0  # SteamTransport.CHANNEL_UNRELIABLE
		return 1
	# gdlint: enable=function-name


class StubFx:
	extends Reference
	var counters := {"live": 3, "spawned": 0, "describes": 0, "dropped": {}}
	var templates := [null, null]

	func capture(_main, _live, _count, _type_idx, _new_template) -> Array:
		return []


class Window:
	extends Reference
	var n := 0
	var sums := [0, 0, 0, 0, 0, 0]  # HostReport.Stat
	var most := [0, 0, 0, 0, 0, 0]

	func add(values: Array) -> void:
		n += 1
		for i in values.size():
			sums[i] += values[i]
			most[i] = max(most[i], values[i])


func _init(test_mod: Node) -> void:
	t = test_mod


func run(together: Node):
	_test_names()
	_test_no_battle()
	yield(_test_battle(together), "completed")
	_test_cost()


func _test_names() -> void:
	var cases := {
		"res://mods-unpacked/Kozmik-Zones/effects/hazard.gd": "Kozmik-Zones",
		"res://mods-unpacked/a b/x.png": "other",
		"res://mods-unpacked/C:\\Users\\x/x.png": "other",
		"res://mods-unpacked/%s/x.png" % "a".repeat(HostReport.MAX_NAME_LENGTH + 1): "other",
		"res://mods-unpacked/x.gd": "unknown",
		"user://mods-unpacked/a/x.gd": "unknown",
		"": "unknown",
	}
	var wrong := []
	for path in cases:
		if HostReport.mod_id(path) != cases[path]:
			wrong.append([path, HostReport.mod_id(path)])
	t._check(wrong.empty(), "mod ids are the plain folder name under mods-unpacked: %s" % [wrong])
	var report := HostReport.new()
	var line := report._end_line({"parent\nx": {"C:/Users/Some Name": 2}, "cap": {"a b": 1}})
	t._check(
		line == "Battle end: 3 code-made visual nodes not mirrored: 2 other (other), 1 cap (other)",
		"reasons and mod ids that are not plain show as other: %s" % line
	)


func _test_no_battle() -> void:
	var report := HostReport.new()
	report.snapshot(100, 1, StubFx.new(), 1)
	report.battle_end(StubFx.new())
	t._check(report.last_lines.empty(), "outside a battle the report logs nothing")


func _test_battle(together: Node):
	var host: Node = together.battle_host
	var session: Node = host.session
	var transport: Node = session.transport
	var tree := t.get_tree()
	t._check(
		HostReport.SNAPSHOT_HZ == host.SNAPSHOT_HZ,
		"a line covers %d s of battle" % HostReport.LINE_SEC
	)
	host.set_process(false)
	host.set_physics_process(false)  # driven by hand below
	tree.change_scene("res://main.tscn")
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	var main := tree.current_scene
	host._start_battle(main)
	var spawner = main.get("_entity_spawner")
	var enemies := []
	for i in ENEMIES:
		var enemy: Node = t._spawn_on_host(
			spawner, ENEMY, EntityType.ENEMY, Vector2(300 + i * 200, 400)
		)
		enemy.propagate_call("set_physics_process", [false])
		enemies.append(enemy)
	var lobby: int = transport.lobby_id
	var host_id: int = transport.host_id
	var steam = transport.steam
	transport.lobby_id = 99
	transport.host_id = transport.local_id  # this game is the host
	session._add_peer(PEER).ready = true
	session.peers[PEER].name = PEER_NAME
	var report := ScriptedReport.new()
	report.host = host
	report.steam = StubSteam.new()
	report.probe = PROBE
	transport.steam = report.steam
	host._report._stop()
	host._report = report
	host._watch_fx(main)  # as at main's ready, without the game's own nodes of it
	_texture = _mod_texture()
	# a mod's add_child deferred in its _ready: before any snapshot
	main.add_child(PanelContainer.new())
	var types: int = host._types.size()
	for path in [TEX, ENEMY]:
		types += 0 if host._types.has(path) else 1

	var own := []  # the test's mirrored nodes
	var window := Window.new()
	var lines := []
	var entities := []
	host._live_ids[PROBE] = true
	for step in STEPS:
		var fx_usec: int = 100 + step * 37 % 500
		var rest: int = 300 + step * 91 % 2000
		report.steps += [1000, 40, fx_usec, rest]
		_script(step, main, enemies[0], own)
		host._physics_process(1.0 / host.SNAPSHOT_HZ)
		var bytes: int = host.snapshot_bytes
		var packets: int = int(ceil(bytes / 1200.0))
		var live: int = host._live_ids.size()
		host._live_ids[PROBE] = true
		entities.append(live)
		window.add([40 + fx_usec + rest, fx_usec, bytes, packets, live, own.size()])
		if step == HostReport.SNAPSHOTS_PER_LINE - 1:
			lines = report.last_lines
			var expected := _line(10, window, 6, 4, 3, types)
			t._check(lines == [expected], "after 10 s a line:\n%s\n%s" % [lines, [expected]])
			window = Window.new()
	t._check(
		entities.min() == ENEMIES and entities.max() == ENEMIES,
		"the snapshots held the test's enemies (%d to %d)" % [entities.min(), entities.max()]
	)
	t._check(
		not false in report.at_begin and report.at_snapshot == range(STEPS),
		"the build is timed from before _build_snapshot to before the send"
	)
	var unsupported := []
	for reason in report._unsupported:
		for mod in report._unsupported[reason]:
			unsupported.append("%s (%s) %d" % [reason, mod, report._unsupported[reason][mod]])
	unsupported.sort()
	var counted := [
		"class Light2D (%s) 1" % MOD_ID, "class NinePatchRect (%s) 1" % MOD_ID,
		"class PanelContainer (unknown) 2", "class Particles2D (%s) 1" % MOD_ID,
		"class ProgressBar (unknown) 1", "class TextureRect (%s) 1" % MOD_ID,
		"class other (unknown) 1",
	]
	t._check(
		unsupported == counted,
		"visual classes FxHost leaves out are counted, in subtrees too, non-visual ones not:\n%s"
		% [unsupported]
	)
	host._end_battle()
	var end := (
		"Battle end: 12 code-made visual nodes not mirrored: 3 parent (%s)"
		+ ", 2 class PanelContainer (unknown), 1 class Light2D (%s), 1 class NinePatchRect (%s)"
		+ ", 1 class Particles2D (%s)"
		+ "; 4 more in 4 other kinds"
	)
	var expected := [_line(13, window, 1, 0, 3, types), end % [MOD_ID, MOD_ID, MOD_ID, MOD_ID]]
	t._check(
		report.last_lines == expected,
		"at the battle's end the rest of the window and what was not mirrored:\n%s\n%s"
		% [report.last_lines, expected]
	)
	var personal := []
	for line in lines + report.last_lines:
		for text in [str(PEER), PEER_NAME, "/", "res:", "user:", "Player"]:
			if text in line:
				personal.append(text)
	t._check(personal.empty(), "no Steam id, name or path in the lines %s" % [personal])
	t._check(report._watched.empty(), "the report lets go of the battle's nodes")
	session.peers.erase(PEER)
	transport.steam = steam
	transport.lobby_id = lobby
	transport.host_id = host_id
	host._report = HostReport.new()
	host.set_process(true)
	host.set_physics_process(true)
	_texture = null


# What the battle's code-made nodes do, by step. Counted by the test: spawns 3 + 1 + 2 + 1,
# describes 1 + 1 + 1 + 1 (the Label's fails), templates 3 (sprites, hazard, offset sprites);
# not mirrored: 3 parent, 1 describe and the classes in _test_battle's list. Not seen: non-visual
# nodes, PanelContainers under an enemy, in the pooled effects container (HostReport.WATCHED)
# and added to a code-made node already in the tree.
func _script(step: int, main: Node, enemy: Node, own: Array) -> void:
	match step:
		0:
			for _i in 3:
				own.append(Sprite.new())
				own[-1].texture = load(TEX)
				main.add_child(own[-1])
		10:
			main.add_child(Timer.new())
			var area := Area2D.new()
			area.add_child(CollisionShape2D.new())
			main.add_child(area)
			for node in [AudioStreamPlayer2D.new(), Position2D.new(), RayCast2D.new()]:
				main.add_child(node)
			var layer := CanvasLayer.new()
			main.add_child(layer)
			for _i in 3:
				var hud := Sprite.new()
				hud.texture = _texture
				layer.add_child(hud)
			var label := Label.new()
			label.hint_tooltip = "user://x"  # no description takes it
			main.add_child(label)
			main.add_child(PanelContainer.new())
			enemy.add_child(PanelContainer.new())
			var rect := TextureRect.new()
			rect.texture = _texture
			main.add_child(rect)
			var patch := NinePatchRect.new()
			patch.texture = _texture
			main.get("_gpe_container").add_child(patch)
			main.get("_effects").add_child(PanelContainer.new())
			main.get("_players")[0].add_child(ProgressBar.new())
			var odd := GDScript.new()
			odd.source_code = ODD_CLASS
			odd.reload()
			var named := Panel.new()
			named.set_script(odd)
			main.add_child(named)
			var hazard: Node2D = HAZARD.new()  # the test mod's script
			hazard.add_child(Particles2D.new())  # its mod
			var light := Light2D.new()
			light.texture = _texture
			hazard.add_child(light)
			main.add_child(hazard)
			hazard.add_child(TextureRect.new())  # later
			own.append(hazard)
		100:
			for _i in 2:
				own.append(Sprite.new())
				own[-1].texture = load(TEX)
				own[-1].offset = Vector2(4, -4)  # another template
				main.add_child(own[-1])
		150:
			own.pop_front().free()
		350:
			own.append(Sprite.new())
			own[-1].texture = load(TEX)
			main.add_child(own[-1])


# One texture with the path: a second one could not take it.
func _mod_texture() -> Texture:
	var image := Image.new()
	image.create(2, 2, false, Image.FORMAT_RGBA8)
	var texture := ImageTexture.new()
	texture.create_from_image(image)
	texture.resource_path = MOD_TEXTURE
	return texture


func _line(sec: int, w: Window, spawned: int, described: int, templates: int, types: int) -> String:
	var n := float(w.n)
	var text := (
		"Snapshots at %d s of battle (%d): build avg %.2f ms, worst %.2f, of which FX avg %.2f,"
		+ " worst %.2f; %d B avg, %d largest, packets of 1200 B avg %.1f, most %d; entities avg"
		+ " %d, largest %d; FX nodes avg %d, most %d, %d spawned, %d described; %d templates,"
		+ " %d types"
	)
	return text % [
		sec, w.n,
		w.sums[0] / n / 1000.0, w.most[0] / 1000.0, w.sums[1] / n / 1000.0, w.most[1] / 1000.0,
		round(w.sums[2] / n), w.most[2], w.sums[3] / n, w.most[3],
		round(w.sums[4] / n), w.most[4], round(w.sums[5] / n), w.most[5],
		spawned, described, templates, types,
	]


# The report's own work per snapshot (a stub FxHost whose capture does nothing, its own time taken
# off) and per node entering a watched parent: a scene's (most of them), one made in code of a
# class FxHost takes, one counted. CPU time, of each side the fastest of a few rounds.
func _test_cost() -> void:
	var main := Node2D.new()
	t.get_tree().root.add_child(main)
	var fx := StubFx.new()
	var live := {}
	var type_idx := funcref(self, "_test_cost")
	var fastest := [INF, INF]  # stub alone, with the report
	var kinds := [[], [], []]
	for _i in COST_NODES:
		kinds[0].append(Sprite.new())
		kinds[0][-1].filename = "res://x.tscn"
		kinds[1].append(Sprite.new())
		kinds[2].append(PanelContainer.new())
	var per_node := [INF, INF, INF]
	for nodes in kinds:
		_add_remove(main, nodes)  # the first time a node enters the tree costs more
	for _round in COST_ROUNDS:
		var report := HostReport.new()
		var started: int = t._cpu_usec()
		for i in COST_SNAPSHOTS:
			fx.capture(main, live, i, type_idx, type_idx)
		fastest[0] = min(fastest[0], t._cpu_usec() - started)
		started = t._cpu_usec()
		for i in COST_SNAPSHOTS:
			report.begin(main)
			report.capture_fx(fx, main, live, i, type_idx, type_idx)
			report.snapshot(5000, 400, fx, 30)
		fastest[1] = min(fastest[1], t._cpu_usec() - started)
		report._stop()
		for k in kinds.size():
			var bare := _add_remove(main, kinds[k])
			report.watch(main)
			var watched := _add_remove(main, kinds[k])
			report._stop()
			per_node[k] = min(per_node[k], (watched - bare) / float(COST_NODES))
	main.free()
	for nodes in kinds:
		for node in nodes:
			node.free()
	var per_snapshot: float = (fastest[1] - fastest[0]) / float(COST_SNAPSHOTS)
	t._check(
		per_snapshot < MAX_COST_USEC,
		"the report costs under %.0f usec per snapshot (%.1f)" % [MAX_COST_USEC, per_snapshot]
	)
	var text := (
		"  info: host report: %.1f usec per snapshot; per node entering a watched parent %.2f usec"
		+ " (a scene's), %.2f (made in code, mirrored), %.2f (counted)"
	)
	print(text % ([per_snapshot] + per_node))


func _add_remove(main: Node, nodes: Array) -> int:
	var started: int = t._cpu_usec()
	for node in nodes:
		main.add_child(node)
	for node in nodes:
		main.remove_child(node)
	return t._cpu_usec() - started
