extends Reference
# The Poacher's hunting areas, run by suite dig_site (dig_site_tests.gd): the client shows the
# host's areas where the host has them (not its own random ones), in the gameplay elements'
# container, in their owner's colour, and follows one the host moves (its spawn pop too). Then
# the poacher mark on a kill in an area (poacher_mark_tests.gd).

const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const BattleScene := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/battle_scene.gd")
const PoacherMarkTests := preload(
	"res://mods-unpacked/einfluffles-TogetherTests/poacher_mark_tests.gd"
)

const OWNERS := 2  # one area for each of players 1 and 2
const POP_SEC := 0.4  # PoacherZone.spawn_duration is 0.2 s
const SETTLE_SEC := 0.5  # past BattleClient.INTERP_DELAY_MSEC

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(together: Node):
	var host: Node = together.battle_host
	var client: Node = together.battle_client
	var tree := t.get_tree()
	host.set_process(false)
	var saved := _give_zones()
	tree.change_scene("res://main.tscn")
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	var main := tree.current_scene
	host._start_battle(main)
	var zones := BattleScene.poacher_zones(main)
	t._check(zones.size() == OWNERS, "host wave has %d hunting areas (%d)" % [OWNERS, zones.size()])
	if zones.size() != OWNERS:
		_restore(saved)
		host._end_battle()
		host.set_process(true)
		return
	var gpe: Node = main.get("_gpe_container")
	var owners := []
	var positions := []
	for zone in zones:
		owners.append(zone.player_index)
		positions.append(zone.global_position)
	t._check(
		zones[0].get_parent() == gpe and owners.has(0) and owners.has(1),
		"in the gameplay elements, one for each player (%s)" % [owners]
	)
	var msgs := [_snapshot(host)]
	var moved: Node = zones[owners.find(0)]
	# A kill in it gave player 1 the bonus: the game moves the area (enemy.gd die).
	RunData.emit_signal("poacher_bonus_gained", 0, moved.global_position)
	var moved_to: Vector2 = moved.global_position
	var popping: float = moved.scale.x
	t._check(
		moved_to != positions[owners.find(0)] and popping < 0.5,
		"host moves player 1's area and pops it (%s, scale %.2f)" % [moved_to, popping]
	)
	msgs.append(_snapshot(host))
	yield(tree.create_timer(POP_SEC), "timeout")
	var full: float = moved.scale.x
	msgs.append(_snapshot(host))
	var marks = PoacherMarkTests.new(t)
	msgs.append(marks.host_kill(host, main, zones[owners.find(1)], msgs))
	var start: Dictionary = bytes2var(var2bytes(host._battle_start_body()), false)
	host._end_battle()

	client._on_battle_start(start)  # its own behaviour rolls areas of its own here
	yield(client, "battle_entered")
	_restore(saved)
	var cmain: Node = client._main
	t._check(BattleScene.poacher_zones(cmain).empty(), "client drops the areas it rolled itself")
	yield(_feed(client, msgs[0], 3000), "completed")
	var shown := BattleScene.poacher_zones(cmain)
	var at := []
	for zone in shown:
		at.append(zone.global_position)
	var same := shown.size() == OWNERS
	for position in positions:
		same = same and _near(at, position) != -1
	t._check(same, "client shows the host's areas where it has them (%s / %s)" % [at, positions])
	if not same:
		_leave(client, host)
		return
	var cgpe: Node = cmain.get("_gpe_container")
	# Headless, a shader parameter reads back as null: set_owner_player's own material for each
	# owner (a copy of the scene's) stands for its colour.
	var colours := true
	var materials := {}
	for k in OWNERS:
		var zone: Node = shown[_near(at, positions[k])]
		colours = colours and zone.get_parent() == cgpe and zone.player_index == owners[k]
		materials[zone.sprite.material] = true
	t._check(
		colours and materials.size() == OWNERS,
		"in the client's gameplay elements, in their owner's colour"
	)
	var cmoved: Node = shown[_near(at, positions[owners.find(0)])]
	var cother: Node = shown[_near(at, positions[owners.find(1)])]
	yield(t.get_tree(), "physics_frame")
	t._check(not cmoved.monitoring, "a puppet area watches no bodies")

	yield(_feed(client, msgs[1], 2000), "completed")
	t._check(
		cmoved.global_position.distance_to(moved_to) < 1.0 and is_equal_approx(cmoved.scale.x, popping),
		"client moves the area with the host (%s, scale %.2f)" % [
			cmoved.global_position, cmoved.scale.x
		]
	)
	t._check(
		cother.global_position.distance_to(positions[owners.find(1)]) < 1.0,
		"the other area stays"
	)
	yield(_feed(client, msgs[2], 1000), "completed")
	t._check(
		is_equal_approx(cmoved.scale.x, full) and full > 0.9,
		"and shows it popped back to full size (%.2f of %.2f)" % [cmoved.scale.x, full]
	)
	yield(marks.client_kill(client, msgs[3], cother, cmoved), "completed")
	_leave(client, host)


# One hunting area for each owner, as the Poacher's effect gives one (its .tres values).
func _give_zones() -> Array:
	var saved := []
	for i in OWNERS:
		var effects: Dictionary = RunData.players_data[i].effects
		saved.append(effects.get(Keys.gain_stat_for_killed_enemies_in_zone_hash, []))
		effects[Keys.gain_stat_for_killed_enemies_in_zone_hash] = [
			[Keys.stat_percent_damage_hash, 15, 3, 1, 0, 0]
		]
	return saved


func _restore(saved: Array) -> void:
	for i in saved.size():
		RunData.players_data[i].effects[Keys.gain_stat_for_killed_enemies_in_zone_hash] = saved[i]


func _snapshot(host: Node) -> Array:
	return bytes2var(var2bytes(host._build_snapshot()), false)


# Newest, and render time is past it once SETTLE_SEC have gone by: the client shows it as it is
# (the clock takes the youngest snapshot's age, so right away it draws between the last two).
func _feed(client: Node, msg: Array, age_msec: int):
	var snap := Snapshot.parse(msg[1])
	snap.t = OS.get_ticks_msec() - age_msec
	client._on_snapshot(snap)
	yield(t.get_tree().create_timer(SETTLE_SEC), "timeout")


static func _near(at: Array, position: Vector2) -> int:
	for k in at.size():
		if at[k].distance_to(position) < 1.0:
			return k
	return -1


func _leave(client: Node, host: Node) -> void:
	client._leave_battle()
	Puppet.set_active(false)
	host.set_process(true)
