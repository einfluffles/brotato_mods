extends Reference
# Suite pet_life: pets whose life the host decides. The scapegoat's and the dino egg's life bars
# show the host's health (the egg's only from its first hit, as on the host). A scapegoat that dies
# and is revived stays one puppet under one net id, which lies "dead", rises and walks again,
# with the healing particles while it is revived. A destroyed dino egg goes away on clients. The
# Hungry Hungry Dinosaur (game 1.2.0.6) grows with the fruits it ate on the host's puppets too:
# its size goes out only for a few snapshots after it changes and on a slow refresh, and the
# puppet keeps it in between.

const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const Pose := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/pose.gd")

const GOAT := "res://entities/units/pet/scapegoat/scapegoat.tscn"
const GOAT_EFFECT := "res://items/all/03_paws_n_claws/scapegoat/scapegoat_effect_0.tres"
const EGG := "res://entities/units/pet/dino_egg/dino_egg.tscn"
const EGG_EFFECT := "res://items/all/04_primal_dread/dino_egg/dino_egg_1_effect_0.tres"
const DINO := "res://entities/units/pet/hungry_hungry_dinosaur/hungry_hungry_dinosaur.tscn"
const DINO_EFFECT := (
	"res://items/all/04_primal_dread/hungry_hungry_dinosaur/hungry_hungry_dinosaur_effect_0.tres"
)
const DINO_HALF := 10  # fruits: halfway to its full size (fruits_for_max_size 20)
const DINO_MORE := 30  # past its full size
const AGE_MSEC := 1000  # every snapshot this old when it comes: the host clock runs with ours
const RENDER_WAIT_MSEC := 3000  # at most, for the render time to reach a snapshot

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(together: Node):
	var host: Node = together.battle_host
	var client: Node = together.battle_client
	var tree := t.get_tree()
	host.set_process(false)
	var bars_option: bool = ProgressData.settings.hp_bar_on_bosses
	ProgressData.settings.hp_bar_on_bosses = true
	var eggs_destroyed: Array = RunData.dino_egg_destroyed.duplicate()
	CoopService.clear_coop_players()
	for i in 2:
		CoopService.connected_players.push_back([i, CoopService.PlayerType.GAMEPAD_XBOX])
	tree.change_scene("res://main.tscn")
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	var main := tree.current_scene
	host._start_battle(main)
	var spawner = main.get("_entity_spawner")
	var goat: Node = t._spawn_on_host(
		spawner, GOAT, EntityType.PET, Vector2(400, 400), load(GOAT_EFFECT)
	)
	var egg: Node = t._spawn_on_host(spawner, EGG, EntityType.PET, Vector2(700, 400), load(EGG_EFFECT))
	for pet in [goat, egg]:
		pet.propagate_call("set_physics_process", [false])  # the test decides life and death
		pet._hurtbox.disable()
	# Its own copy of the effect, as HungryHungryDinosaurEffect.apply gives each item copy one.
	var dino_effect: Resource = load(DINO_EFFECT).duplicate()
	var dino: Node = t._spawn_on_host(spawner, DINO, EntityType.PET, Vector2(1000, 400), dino_effect)
	dino.propagate_call("set_physics_process", [false])  # the test feeds it
	var growth: bool = dino.has_method("_update_size")  # game 1.2.0.6

	var msgs := {}
	msgs["full"] = _snapshot(host)  # pets get their net id here (no spawner signal)
	var goat_id: int = goat.get_meta(host.NET_ID_META)
	var egg_id: int = egg.get_meta(host.NET_ID_META)
	var dino_id: int = dino.get_meta(host.NET_ID_META)
	goat.current_stats.health = goat.max_stats.health / 2
	egg.current_stats.health = egg.max_stats.health / 2
	var goat_half: float = 100.0 * goat.current_stats.health / goat.max_stats.health
	var egg_half: float = 100.0 * egg.current_stats.health / egg.max_stats.health
	var sizes := {"full": _size_of(dino)}  # the host dinosaur's size per message
	if growth:
		_feed_dino(dino, DINO_HALF)
	sizes["half"] = _size_of(dino)
	msgs["half"] = _snapshot(host)
	var growth_sent := [_growth_of(msgs.full, dino_id), _growth_of(msgs.half, dino_id)]
	# Unchanged from here: GROWTH_REPEAT - 1 more, then one refresh in any GROWTH_REFRESH in a row.
	var later := 0
	for _i in Pose.GROWTH_REPEAT - 1 + Pose.GROWTH_REFRESH:
		var msg := _snapshot(host)
		if not _growth_of(msg, dino_id).empty():
			later += 1
		elif not msgs.has("quiet"):
			msgs["quiet"] = msg
	if growth:
		_check_growth_sent(growth_sent, later, msgs.has("quiet"))
	else:
		t._check(
			Pose.new().layout_of(DINO).parts.empty() and growth_sent[1].empty(),
			"game 1.2.0.4: the dinosaur does not grow, nothing of it is posed"
		)
	if growth:
		_feed_dino(dino, DINO_MORE)
	sizes["more"] = _size_of(dino)
	goat.current_stats.health = 0
	goat.die()  # the game's death: "dead", not "death", and the goat stays where it fell
	egg.current_stats.health = 0
	egg.die()
	t._check(goat.dead and egg.dead, "host pets died")
	msgs["dead"] = _snapshot(host)
	# What Scapegoat._physics_process does while players stand by the goat, then _rising().
	goat.current_stats.health = goat.max_stats.health / 2
	goat.heal_particles.emitting = true
	goat._animation_player.play("rising")
	msgs["rising"] = _snapshot(host)
	goat.current_stats.health = goat.max_stats.health
	goat.heal_particles.emitting = false
	goat._rising()
	msgs["risen"] = _snapshot(host)
	goat.current_stats.health = goat.max_stats.health * 3 / 4
	msgs["hurt"] = _snapshot(host)
	var egg_type := -1
	for key in host._types:
		if key.begins_with(EGG):
			egg_type = host._types[key]
	var start: Dictionary = bytes2var(var2bytes(host._battle_start_body()), false)
	host._end_battle()
	RunData.dino_egg_destroyed = eggs_destroyed

	for key in ["dead", "rising", "risen"]:
		t._check(
			Snapshot.index_of(Snapshot.parse(msgs[key][1]), goat_id) != -1,
			"host keeps the scapegoat's net id while it is %s" % key
		)

	client._on_battle_start(start)
	yield(client, "battle_entered")
	yield(_feed(client, msgs.full), "completed")
	var cgoat = client._entities.get(goat_id)
	var cegg = client._entities.get(egg_id)
	t._check(cgoat != null and cegg != null, "client mirrors the scapegoat and the egg")
	if cgoat == null or cegg == null:
		_leave(client, host, bars_option)
		return
	var cdino = client._entities.get(dino_id)
	t._check(cdino != null, "client mirrors the dinosaur")
	var wrong_sizes := []
	if growth and cdino != null:
		_compare_size(cdino, sizes.full, "full", wrong_sizes)
	t._check(not cegg.life_bar.visible, "an untouched egg shows no life bar, like the host")

	yield(_feed(client, msgs.half), "completed")
	t._check(
		abs(cgoat.life_bar.value - goat_half) < 1.0,
		"scapegoat life bar shows the host's health (%s of %.0f)" % [_bar(cgoat), goat_half]
	)
	t._check(
		cegg.life_bar.visible and abs(cegg.life_bar.value - egg_half) < 1.0,
		"dino egg life bar shows the host's health (%s of %.0f)" % [_bar(cegg), egg_half]
	)
	if growth and cdino != null:
		_compare_size(cdino, sizes.half, "half", wrong_sizes)
		yield(_feed(client, msgs.quiet), "completed")
		_compare_size(cdino, sizes.half, "kept without its value", wrong_sizes)

	yield(_feed(client, msgs.dead), "completed")
	if growth and cdino != null:
		_compare_size(cdino, sizes.more, "full size", wrong_sizes)
		t._check(
			wrong_sizes.empty() and sizes.half[0] > 1.2 and sizes.more[0] > sizes.half[0],
			(
				"dinosaur puppet grows as the host's (scale %.2f, %.2f) %s"
				% [sizes.half[0], sizes.more[0], wrong_sizes]
			)
		)
	t._check(
		client._entities.get(goat_id) == cgoat and not cgoat.dead,
		"a dead scapegoat stays mirrored as the same puppet"
	)
	yield(_await_animation(cgoat, "dead"), "completed")  # a loaded machine renders it later
	var anim: String = cgoat._animation_player.assigned_animation
	t._check(anim == "dead", "scapegoat puppet lies dead (%s)" % anim)
	t._check(cgoat.life_bar.value < 1.0, "dead scapegoat's bar is empty (%s)" % _bar(cgoat))
	yield(tree.create_timer(1.5), "timeout")  # pet.tscn's "death" pools it after 1 s
	t._check(
		not client._entities.has(egg_id) and cegg.dead and not cegg.is_inside_tree(),
		(
			"destroyed dino egg goes away on the client (dead %s, in tree %s)"
			% [cegg.dead, cegg.is_inside_tree()]
		)
	)
	_test_egg_reuse(client, cegg, egg_type)

	yield(_feed(client, msgs.rising), "completed")
	t._check(cgoat.heal_particles.emitting, "reviving scapegoat shows the healing particles")
	yield(_await_animation(cgoat, "rising"), "completed")
	anim = cgoat._animation_player.assigned_animation
	t._check(anim == "rising", "scapegoat puppet plays rising (%s)" % anim)
	t._check(
		abs(cgoat.life_bar.value - goat_half) < 1.0,
		"reviving scapegoat's bar fills (%s)" % _bar(cgoat)
	)

	yield(_feed(client, msgs.risen), "completed")
	yield(_await_animation(cgoat, "move"), "completed")
	anim = cgoat._animation_player.assigned_animation
	t._check(anim == "move", "revived scapegoat walks again (%s)" % anim)
	t._check(not cgoat.heal_particles.emitting, "healing particles stop when it rose")
	var goats := _scapegoats(client._main)
	t._check(
		client._entities.get(goat_id) == cgoat and goats.size() == 1 and goats[0] == cgoat,
		"one scapegoat on the client after a revive, the same puppet (%d)" % goats.size()
	)

	ProgressData.settings.hp_bar_on_bosses = false
	yield(_feed(client, msgs.hurt), "completed")
	t._check(
		not cgoat.life_bar.visible,
		"with life bars on bosses off here, the scapegoat's bar hides (%s)" % _bar(cgoat)
	)
	ProgressData.settings.hp_bar_on_bosses = true

	# An older host drops a dead goat from its snapshots: the puppet stays lying, as before.
	client._mirror._despawn(cgoat)
	t._check(
		not cgoat.dead and cgoat.is_inside_tree(),
		"a scapegoat that leaves the snapshots stays on the client (dead %s)" % cgoat.dead
	)
	_leave(client, host, bars_option)


# The destroyed egg's puppet comes back from main's pool for a new egg: no bar until its first
# hit, no health of the last one.
func _test_egg_reuse(client: Node, pooled: Node, egg_type: int) -> void:
	var node = client._mirror._spawn(egg_type)
	t._check(node == pooled, "a new egg reuses the pooled puppet")
	if node != pooled:
		return
	t._check(
		not node.dead and not node.life_bar.visible and not node.has_meta(Pose.HEALTH_META),
		"reused egg shows no bar and keeps no health (%s)" % _bar(node)
	)
	t._check(node.player_index == -1, "reused pet puppet drops die_visual's stand-in player")
	client._mirror._despawn(node)


func _check_growth_sent(sent: Array, later: int, quiet: bool) -> void:
	t._check(
		Array(sent[0]) == [0.0] and Array(sent[1]) == [float(DINO_HALF)],
		"host sends a new dinosaur's fruits and their change (%s, %s)" % sent
	)
	var repeats: int = Pose.GROWTH_REPEAT - 1
	t._check(
		later == repeats + 1 and quiet,
		(
			"an unchanged size goes out %d more times, then once per %d snapshots (%d of %d)"
			% [repeats, Pose.GROWTH_REFRESH, later, repeats + Pose.GROWTH_REFRESH]
		)
	)


# What HungryHungryDinosaur.eat leaves on the effect, and its _update_size.
static func _feed_dino(dino: Node, fruits: int) -> void:
	dino._effect.fruits_eaten = fruits
	dino._update_size()


# [sprite scale y, sprite position, shadow scale, shadow position] (1.2.0.4: no shadow member).
static func _size_of(dino: Node) -> Array:
	var shadow = dino.get("_shadow")
	if shadow == null:
		return [dino.sprite.scale.y, dino.sprite.position]
	return [dino.sprite.scale.y, dino.sprite.position, shadow.scale, shadow.position]


func _compare_size(pet: Node, host_size: Array, label: String, wrong: Array) -> void:
	var size := _size_of(pet)
	var same := size.size() == host_size.size() and is_equal_approx(size[0], host_size[0])
	for i in range(1, min(size.size(), host_size.size())):
		same = same and size[i].is_equal_approx(host_size[i])
	if not same:
		wrong.append("%s: %s, host %s" % [label, size, host_size])


static func _growth_of(msg: Array, id: int) -> PoolRealArray:
	var snap: Dictionary = Snapshot.parse(msg[1])
	var index: int = Snapshot.index_of(snap, id)
	return snap.poses.get(index, PoolRealArray()) if index != -1 else PoolRealArray()


func _leave(client: Node, host: Node, bars_option: bool) -> void:
	client._leave_battle()
	Puppet.set_active(false)
	ProgressData.settings.hp_bar_on_bosses = bars_option
	host.set_process(true)


func _snapshot(host: Node) -> Array:
	return bytes2var(var2bytes(host._build_snapshot()), false)


# The newest snapshot, then frames until the client renders it (its events fired, poses at its
# values).
func _feed(client: Node, msg: Array):
	var snap := Snapshot.parse(msg[1])
	snap.t = OS.get_ticks_msec() - AGE_MSEC
	client._on_snapshot(snap)
	var until := OS.get_ticks_msec() + RENDER_WAIT_MSEC
	var frames := 0
	while frames < 3 or (client.interp_lag_msec > 0 and OS.get_ticks_msec() < until):
		yield(t.get_tree(), "idle_frame")
		frames += 1


func _await_animation(pet: Node, animation: String):
	var until := OS.get_ticks_msec() + RENDER_WAIT_MSEC
	yield(t.get_tree(), "idle_frame")
	while pet._animation_player.assigned_animation != animation and OS.get_ticks_msec() < until:
		yield(t.get_tree(), "idle_frame")


static func _scapegoats(main: Node) -> Array:
	var found := []
	for child in main.get("_entities_container").get_children():
		if child is Scapegoat:
			found.append(child)
	return found


static func _bar(pet) -> String:
	if pet == null:
		return "none"
	return "%.0f%s" % [pet.life_bar.value, "" if pet.life_bar.visible else " hidden"]
