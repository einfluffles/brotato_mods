extends Reference
# Suite zone_decor: the jungle's decor (ferns, trees, rocks) on a client. It places it from the
# host's seed, so it stands where the host has it, and the client's puppets flatten the ferns they
# walk through, as the host's bodies do (sync/zone_layout.gd, sync/undergrowth.gd). Without
# that, dropped fruit sat under upright ferns on clients. The headless game runs a base-game
# wave with the jungle's background set.

const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const PuppetEntity := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/puppet_entity.gd"
)
const ZoneLayout := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/zone_layout.gd")
const Undergrowth := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/undergrowth.gd")
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const BattleScene := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/battle_scene.gd")

const JUNGLE := "res://zones/backgrounds/background_data_jungle_1.tres"
const ENEMY_LAYER := 4  # enemy.tscn: the ferns' areas watch it
const NEUTRAL_LAYER := 1  # neutral.tscn (trees): they do not
const FAR := 200.0  # px between the ferns a test uses and the players

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(together: Node):
	_test_seed_values()
	var saved = RunData.current_background
	RunData.current_background = jungle()
	yield(_test_battle(together), "completed")
	RunData.current_background = saved
	ZoneLayout.clear()


# The jungle's background with its randomly placed decor only: the trees around the zone read a
# shader parameter that a headless game does not have.
static func jungle() -> Resource:
	var background: Resource = load(JUNGLE).duplicate()
	var placed := []
	for structure in background.structures_generation:
		if structure is RandomGenerationParent:
			placed.append(structure)
	background.structures_generation = placed
	return background


func _test_seed_values() -> void:
	ZoneLayout.set_seed(12345)
	t._check(ZoneLayout.take() == 12345 and ZoneLayout.take() == -1, "a seed is used once")
	for bad in ["12", -3, 1.5, null, 1 << 40]:
		ZoneLayout.set_seed(bad)
		t._check(ZoneLayout.take() == -1, "no seed from %s" % var2str(bad).strip_edges())


func _test_battle(together: Node):
	var host: Node = together.battle_host
	var client: Node = together.battle_client
	var tree := t.get_tree()
	host.set_process(false)
	var hooked := not tree.is_connected("node_added", host, "_on_node_added")
	if hooked:  # the host watches for the scene only while it has a ready peer
		tree.connect("node_added", host, "_on_node_added")
	tree.change_scene("res://main.tscn")
	yield(tree, "idle_frame")
	if hooked:
		tree.disconnect("node_added", host, "_on_node_added")
	yield(tree, "idle_frame")
	var main := tree.current_scene
	host._start_battle(main)
	var host_decor := _decor(main)
	var players: Array = main.get("_players")
	var picked := _ferns(main, players)
	t._check(picked.size() >= 3, "the wave has ferns away from the players (%d)" % picked.size())
	if picked.size() < 3:
		host._end_battle()
		host.set_process(true)
		return
	# A: flattened by the host before the client comes in (a mid-wave join), B: by a player the
	# client mirrors once it is in, C: named by a resync while the client's scene loads.
	var flat_number: int = picked[0].get_meta(ZoneLayout.FERN_META)
	var walk_number: int = picked[1].get_meta(ZoneLayout.FERN_META)
	var late_number: int = picked[2].get_meta(ZoneLayout.FERN_META)
	var walk_at: Vector2 = picked[1].global_position
	t._check(
		not picked[0].get_meta(ZoneLayout.FERN_META) in Array(ZoneLayout.flattened(main)),
		"an upright fern is not named as flattened"
	)
	picked[0].destroy_sprite()  # as the game does when a body enters it
	yield(tree, "idle_frame")  # its area stops at the end of the frame (set_deferred)
	var start: Dictionary = bytes2var(var2bytes(host._battle_start_body()), false)
	players[players.size() - 1].global_position = walk_at
	var snapshot: Array = bytes2var(var2bytes(host._build_snapshot()), false)
	host._end_battle()
	t._check(typeof(start.get("zone_seed")) == TYPE_INT, "BATTLE_START carries the decor seed")
	var flat = start.get("zone_flat")
	t._check(
		flat is PoolIntArray and flat_number in Array(flat) and not walk_number in Array(flat),
		"and the number of the fern the host flattened (%s, A %d)" % [flat, flat_number]
	)

	var background = RunData.current_background
	client._on_battle_start(start)
	# The run it applied names the background, which the headless game does not own.
	RunData.current_background = background
	var loading_resync := start.duplicate()
	var named: Array = Array(flat) if flat is PoolIntArray else []
	loading_resync["zone_flat"] = PoolIntArray(named + [late_number])
	client._on_battle_start(loading_resync)  # the scene is still loading
	yield(client, "battle_entered")
	var cmain: Node = client._main
	var client_decor := _decor(cmain)
	t._check(
		host_decor.size() > 50 and client_decor == host_decor,
		"client decor stands where the host's does (%d / %d)" % [client_decor.size(), host_decor.size()]
	)
	var ground: Node = cmain.get("_tile_map")
	t._check(
		_numbered(cmain, flat_number).get_parent() == ground,
		"the client lays down the fern the host flattened before it came in"
	)
	t._check(
		_numbered(cmain, late_number).get_parent() == ground,
		"and the one a resync named while its scene loaded"
	)
	yield(_test_client_steps(client, cmain, snapshot, walk_number), "completed")
	_test_resync(client, cmain, start)
	_test_trample(cmain)
	client._leave_battle()
	Puppet.set_active(false)
	host.set_process(true)


# The client's own Undergrowth, set up with the scene and stepped by its frames: a mirrored player
# that the host moved onto fern B flattens it.
func _test_client_steps(client: Node, cmain: Node, snapshot: Array, number: int):
	var growth = client._undergrowth
	var fern := _numbered(cmain, number)
	t._check(growth.upright > 0, "the client counts its upright ferns (%d)" % growth.upright)
	t._check(
		cmain.get("_players")[0].has_meta(PuppetEntity.LAYER_META),
		"a puppet player keeps its physics layer as meta"
	)
	t._check(fern.area2d.monitoring, "fern B stands before the snapshot")
	var snap := Snapshot.parse(snapshot[1])
	snap.t = OS.get_ticks_msec() - 3000  # past the render delay: shown as it is
	client._on_snapshot(snap)
	for _i in 4:
		yield(t.get_tree(), "idle_frame")
	t._check(
		fern.get_parent() == cmain.get("_tile_map"),
		"the client's frames flatten fern B under the mirrored player"
	)


# A resync's BATTLE_START of the running battle names more flattened ferns: laid down at once.
func _test_resync(client: Node, cmain: Node, start: Dictionary) -> void:
	var standing := _ferns(cmain, cmain.get("_players"))
	if standing.empty():
		t._check(false, "a fern stands for the resync")
		return
	var resync := start.duplicate()
	resync["zone_flat"] = PoolIntArray([standing[0].get_meta(ZoneLayout.FERN_META)])
	client._on_battle_start(resync)
	t._check(
		standing[0].get_parent() == cmain.get("_tile_map"),
		"a resync lays down the ferns the host flattened since"
	)
	var bad := start.duplicate()
	bad["zone_flat"] = [-1, "x"]
	t._check(BattleScene.flat_ferns(bad).empty(), "malformed fern numbers are ignored")
	bad["zone_flat"] = [5, -1, 1 << 20, 7]
	t._check(
		BattleScene.flat_ferns(bad).keys() == [5, 7],
		"out-of-range numbers are skipped, the others kept (%s)" % [BattleScene.flat_ferns(bad).keys()]
	)
	bad.erase("zone_seed")
	bad["zone_flat"] = PoolIntArray([1])
	t._check(BattleScene.flat_ferns(bad).empty(), "fern numbers without a seed are ignored")


static func _numbered(main: Node, number: int) -> Node:
	for container in [main.get("_entities_container"), main.get("_tile_map")]:
		for child in container.get_children():
			if child.has_meta(ZoneLayout.FERN_META) and child.get_meta(ZoneLayout.FERN_META) == number:
				return child
	return null


# Puppets of the host's bodies flatten the ferns they reach; bodies the ferns ignore do not.
func _test_trample(cmain: Node) -> void:
	var growth = Undergrowth.new()  # not the client's, which its own frames step too
	growth.setup(cmain)
	var ferns := _ferns(cmain, cmain.get("_players"))
	t._check(ferns.size() >= 3, "client has upright ferns away from the players (%d)" % ferns.size())
	if ferns.size() < 3:
		return
	var enemy := _body(cmain, ENEMY_LAYER, ferns[0].global_position)
	var tree_like := _body(cmain, NEUTRAL_LAYER, ferns[1].global_position)
	var now := OS.get_ticks_msec() + 1000
	growth.step({1: enemy, 2: tree_like}, [], now)
	var upright: int = growth.upright
	var flat: Node = ferns[0]
	var tile_map: Node = cmain.get("_tile_map")
	t._check(
		flat.get_parent() == tile_map and flat.texture in flat.all_sprites_destroyed,
		"an enemy puppet flattens the fern it walks through"
	)
	t._check(
		ferns[1].get_parent() != tile_map and ferns[1].area2d.monitoring,
		"a body the fern does not watch leaves it standing"
	)
	t._check(
		ferns[2].get_parent() != tile_map and ferns[2].area2d.monitoring,
		"a fern far from every body stands"
	)
	var texture: Texture = flat.texture
	growth.step({1: enemy}, [], now + 1000)
	t._check(
		flat.texture == texture and growth.upright == upright,
		"a fern is flattened once (%d upright, %d before)" % [growth.upright, upright]
	)
	enemy.global_position = ferns[2].global_position
	growth.step({1: enemy}, [], now + 1010)
	t._check(ferns[2].area2d.monitoring, "no check before the next step is due")
	growth.step({1: enemy}, [], now + 2000)
	t._check(ferns[2].get_parent() == tile_map, "the next step flattens the next fern")
	enemy.queue_free()
	tree_like.queue_free()


# A host body's puppet: no layer, its old one kept by puppetize.
static func _body(main: Node, layer: int, at: Vector2) -> Node:
	var body := KinematicBody2D.new()
	body.collision_layer = layer
	main.add_child(body)
	PuppetEntity.puppetize(body)
	body.global_position = at
	return body


# Upright ferns, farther than FAR from every given node and from each other.
static func _ferns(main: Node, away := []) -> Array:
	var found := []
	for child in main.get("_entities_container").get_children():
		if not child.has_method("destroy_sprite") or not child.area2d.monitoring:
			continue
		var near := false
		for other in away + found:
			near = near or other.global_position.distance_to(child.global_position) < FAR
		if not near:
			found.append(child)
	return found


# Every decor sprite's place and facing, sorted: a flattened fern keeps its place.
static func _decor(main: Node) -> Array:
	var all := []
	for container in [main.get("_entities_container"), main.get("_tile_map")]:
		for child in container.get_children():
			if child is Sprite:
				all.append("%d,%d,%s" % [
					round(child.global_position.x), round(child.global_position.y), child.flip_h
				])
	all.sort()
	return all
