extends Reference
# Suite pet_weapon: the Ammosaurus pet copies its owner's best weapon in update_data(), which only
# the host runs. Two of them (player 0 with the pistol, player 1 with no weapon: the default SMG)
# are replayed on a client, whose puppets must hold the same weapons, aimed like the host's. Also
# the tag's checks and a pooled puppet that is handed the same or another weapon.

const Puppet := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/puppet.gd")
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const PetWeapons := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/pet_weapons.gd")
const PuppetEntity := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/puppet_entity.gd"
)
const SnapshotTests := preload("res://mods-unpacked/einfluffles-TogetherTests/snapshot_tests.gd")
const SCENE := "res://entities/units/pet/ammosaurus/ammosaurus.tscn"
const EFFECT := "res://items/all/04_primal_dread/ammosaurus/ammosaurus_effect_0.tres"
const AIM := 2.5  # host weapon rotation: facing left, so the sprite is flipped
const RECOIL := Vector2(-6.0, 2.0)  # host weapon sprite offset, as an attack's tween moves it
const SPRITE_TURN := 0.3  # host weapon sprite rotation
const SNAPSHOTS := 12

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(together: Node):
	_test_tags()
	var host: Node = together.battle_host
	var client: Node = together.battle_client
	var tree := t.get_tree()
	host.set_process(false)
	tree.change_scene("res://main.tscn")
	yield(tree, "idle_frame")
	yield(tree, "idle_frame")
	var main := tree.current_scene
	host._start_battle(main)
	for player in main.get("_players"):
		player._weapons_container.propagate_call("set_physics_process", [false])
	var spawner = main.get("_entity_spawner")
	var pets := [_spawn(spawner, 0, Vector2(500, 400)), _spawn(spawner, 1, Vector2(800, 400))]
	var weapons := []
	for pet in pets:
		pet.set_physics_process(false)  # parked
		weapons.append(pet._weapon)
	t._check(
		is_instance_valid(weapons[0]) and weapons[0].weapon_id == "weapon_pistol",
		"host pet 0 copies its owner's pistol (%s)" % [_id(weapons[0])]
	)
	t._check(
		is_instance_valid(weapons[1]) and weapons[1].weapon_id == _id(pets[1].default_weapon_data),
		"host pet 1 (owner without weapons) holds the default weapon (%s)" % [_id(weapons[1])]
	)
	if not is_instance_valid(weapons[0]) or not is_instance_valid(weapons[1]):
		host._end_battle()
		host.set_process(true)
		return
	weapons[0].set_physics_process(false)  # aimed by hand below
	weapons[0].rotation = AIM
	weapons[0].sprite.position = RECOIL
	weapons[0].sprite.rotation = SPRITE_TURN
	var recorded := []
	for _i in SNAPSHOTS:
		yield(tree.create_timer(1.0 / 30.0), "timeout")
		recorded.append(bytes2var(var2bytes(host._build_snapshot()), false))
	var start: Dictionary = bytes2var(var2bytes(host._battle_start_body()), false)
	start.types = {}
	for path in host._types:
		start.types[host._types[path]] = path
	var keys := _pet_keys(host._types)
	var host_weapons := []  # the host's scene is gone once the client's battle starts
	for weapon in weapons:
		host_weapons.append(
			{
				"weapon_id": weapon.weapon_id,
				"tier": weapon.tier,
				"is_cursed": weapon.is_cursed,
				"flip_v": weapon.sprite.flip_v,
			}
		)
	host._end_battle()
	t._check(
		keys.size() == 2 and keys[0].begins_with(SCENE + "#petweapon:0:0:0:weapon_pistol"),
		"host type key carries owner, tier, curse and weapon %s" % [keys]
	)
	t._check(
		keys.size() == 2 and keys[1].begins_with(SCENE + "#petweapon:1:"),
		"second pet's key names its owner"
	)
	var last: Dictionary = Snapshot.parse(recorded[-1][1])
	var ids := []
	for pet in pets:
		ids.append(pet.get_meta(host.NET_ID_META))
	var index := Snapshot.index_of(last, ids[0])
	var pose: PoolRealArray = last.poses.get(index, PoolRealArray())
	t._check(
		(
			pose.size() == 4
			and t._angle_diff(pose[0], AIM) < 0.001
			and pose[1] == RECOIL.x
			and pose[2] == RECOIL.y
			and t._angle_diff(pose[3], SPRITE_TURN) < 0.001
		),
		"host sends the pet weapon's aim, sprite offset and sprite rotation %s" % [pose]
	)
	t._check(host_weapons[0].flip_v, "host weapon aimed left has its sprite flipped")

	var highlighting: bool = ProgressData.settings.pet_highlighting
	ProgressData.settings.pet_highlighting = true  # Pet._ready draws the outline
	client._on_battle_start(start)
	yield(client, "battle_entered")
	var replay_start := OS.get_ticks_msec()
	for msg in recorded:
		var snap := SnapshotTests.retimed(msg, recorded, replay_start)
		while OS.get_ticks_msec() < snap.t:
			yield(tree, "idle_frame")
		client._on_snapshot(snap)
	yield(tree.create_timer(0.3), "timeout")
	client.set_process(false)
	var puppets := [client._entities.get(ids[0]), client._entities.get(ids[1])]
	t._check(not (null in puppets), "client mirrors both pets")
	if not (null in puppets):
		for i in 2:
			_check_puppet(puppets[i], host_weapons[i], i)
		var weapon = puppets[0]._weapon
		if is_instance_valid(weapon):
			t._check(
				(
					t._angle_diff(weapon.rotation, AIM) < 0.01
					and weapon.sprite.position == RECOIL
					and t._angle_diff(weapon.sprite.rotation, SPRITE_TURN) < 0.01
				),
				(
					"puppet weapon aimed like the host's (%.2f, %s, %.2f)"
					% [weapon.rotation, weapon.sprite.position, weapon.sprite.rotation]
				)
			)
			t._check(weapon.sprite.flip_v == host_weapons[0].flip_v, "weapon sprite flip mirrored")
		_test_reuse(puppets[0])
		yield(
			_test_pool(client, puppets[1], _type_idx(start.types, keys[0]), host_weapons[0]),
			"completed"
		)
	ProgressData.settings.pet_highlighting = highlighting
	client.set_process(true)
	client._leave_battle()
	Puppet.set_active(false)
	host.set_process(true)


func _spawn(spawner, player_index: int, position: Vector2) -> Node:
	var args = EntitySpawner.SpawnEntityArgs.new(position, EntityType.PET)
	args.player_index = player_index
	return spawner.spawn_entity(load(SCENE), args, load(EFFECT))


func _check_puppet(pet: Node, host_weapon: Dictionary, player_index: int) -> void:
	var weapon = pet._weapon
	var label := "pet %d" % player_index
	t._check(is_instance_valid(weapon), "%s puppet holds a weapon" % label)
	if not is_instance_valid(weapon):
		return
	t._check(
		weapon.weapon_id == host_weapon.weapon_id and weapon.tier == host_weapon.tier,
		"%s puppet weapon %s tier %d" % [label, weapon.weapon_id, weapon.tier]
	)
	t._check(
		weapon.is_cursed == host_weapon.is_cursed and pet.player_index == player_index,
		"%s puppet has the owner and curse of the host's" % label
	)
	t._check(
		weapon.get_parent() == pet._weapon_holder and weapon.player_index == player_index,
		"%s weapon sits in the WeaponHolder and took the owner" % label
	)
	t._check(weapon.current_stats.max_range > 0, "%s weapon stats initialized" % label)
	t._check(
		not weapon.is_physics_processing() and not weapon._range.monitoring,
		"%s weapon is a puppet too (no aiming, no targets)" % label
	)
	_check_highlight(pet, player_index, label)


# Pet._ready outlined the puppet in player -1's colour; the owner's replaces it, and the option
# takes it off again.
func _check_highlight(pet: Node, player_index: int, label: String) -> void:
	var own := _highlight(player_index)
	var stale := _highlight(-1)
	t._check(
		pet.has_outline(own) and not pet.has_outline(stale),
		"%s outlined in its owner's colour %s" % [label, pet._outline_colors]
	)
	ProgressData.settings.pet_highlighting = false
	pet.update_highlight()
	t._check(
		not pet.has_outline(own) and not pet.has_outline(stale),
		"%s outline goes with pet highlighting off %s" % [label, pet._outline_colors]
	)
	ProgressData.settings.pet_highlighting = true
	pet.update_highlight()


static func _highlight(player_index: int) -> Color:
	var color: Color = CoopService.get_player_color(player_index)
	color.a = 0.5
	return color


# The real pool path: pet 1's puppet returns to main's pool at the end of its death animation
# (Entity.free_entity, which clears its outlines) and is spawned again for pet 0's type.
func _test_pool(client: Node, pet: Node, type_idx: int, host_weapon: Dictionary) -> void:
	pet.free_entity()
	var node = client._mirror._spawn(type_idx)
	yield(t.get_tree(), "idle_frame")  # puppetize turns the areas off deferred
	t._check(node == pet, "pooled puppet reused for the other pet's type")
	if node != pet:
		return
	_check_puppet(node, host_weapon, 0)
	t._check(node._weapon_holder.get_child_count() == 1, "pooled puppet holds one weapon")


static func _type_idx(types: Dictionary, key: String) -> int:
	for idx in types:
		if types[idx] == key:
			return idx
	return -1


# A pooled puppet keeps the weapon it already holds; another type's spec replaces it.
func _test_reuse(pet: Node) -> void:
	var held = pet._weapon
	var tag: String = pet.get_meta(PetWeapons.META) if pet.has_meta(PetWeapons.META) else ""
	t._check(PetWeapons.is_tag(tag), "puppet remembers its weapon tag (%s)" % tag)
	_start(pet, tag)
	t._check(pet._weapon == held, "same weapon again keeps the instance")
	var smg_id := _id(pet.default_weapon_data)
	_start(pet, "petweapon:0:1:0:%s" % smg_id)
	var weapon = pet._weapon
	t._check(
		is_instance_valid(weapon) and weapon != held and weapon.weapon_id == smg_id,
		"another weapon replaces the held one (%s)" % [_id(weapon)]
	)
	t._check(
		not is_instance_valid(held) or held.get_parent() == null,
		"the replaced weapon leaves the holder"
	)
	_start(pet, "petweapon:0:0:1:weapon_not_in_this_game")
	weapon = pet._weapon
	t._check(
		is_instance_valid(weapon) and weapon.weapon_id == smg_id and weapon.is_cursed,
		"unknown weapon: the default one, cursed as told"
	)
	t._check(pet._weapon_holder.get_child_count() == 1, "the holder has one weapon")
	var absent := "petweapon:%d:0:0:%s" % [RunData.get_player_count(), smg_id]
	for data in ["petweapon:7:0:0:weapon_smg", absent, null, "cursed"]:
		_start(pet, data)
		t._check(
			not is_instance_valid(pet._weapon) and pet._weapon_holder.get_child_count() == 0,
			"data that is no valid tag leaves the pet without a weapon: %s" % [data]
		)
		_start(pet, "petweapon:0:1:0:%s" % smg_id)


# What EntityMirror._spawn does with a pooled puppet and its type's data.
static func _start(pet: Node, data) -> void:
	PetWeapons.start(pet, data)
	PuppetEntity.puppetize(pet)


func _test_tags() -> void:
	var spec = PetWeapons.parse_tag("petweapon:3:2:1:weapon_smg")
	t._check(
		(
			spec is Dictionary
			and spec.player == 3
			and spec.tier == 2
			and spec.cursed
			and spec.weapon_id == "weapon_smg"
		),
		"pet weapon tag parsed %s" % [spec]
	)
	for bad in [
		"petweapon:4:0:0:weapon_smg",
		"petweapon:-1:0:0:weapon_smg",
		"petweapon:0:11:0:weapon_smg",
		"petweapon:0:0:2:weapon_smg",
		"petweapon:0:0:0:",
		"petweapon:0:0:0:../weapon",
		"petweapon:0:0:0:Weapon_SMG",
		"petweapon:0:0:weapon_smg",
		"petweapon:x:0:0:weapon_smg",
	]:
		t._check(PetWeapons.parse_tag(bad) == null, "malformed tag rejected: %s" % bad)
	t._check(
		PetWeapons.is_tag("petweapon:0:0:0:a") and not PetWeapons.is_tag("puddle:1:2:3"),
		"pet weapon tags told apart from others"
	)


static func _pet_keys(types: Dictionary) -> Array:
	var keys := []
	for key in types:
		if key.begins_with(SCENE):
			keys.append(key)
	keys.sort()
	return keys


static func _id(data) -> String:
	if data == null or (data is Object and not is_instance_valid(data)):
		return "none"
	return str(data.weapon_id)
