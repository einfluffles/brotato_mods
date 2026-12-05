extends Reference
# The client's puppets of the host's entities, one instance per BattleClient: spawned, moved and
# despawned for the two snapshots around render time (_apply_entities); the ones that are no
# Entity are pooled here. The battle's scene, types, looks, poses, pickups and warm pools stay the
# client's (_client).

const BattleScene := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/battle_scene.gd"
)
const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const PuppetEntity := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/puppet_entity.gd"
)
const AnimMirror := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/anim_mirror.gd")
const FeedbackMirror := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/feedback_mirror.gd"
)
const Puddles := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/puddles.gd")
const PetWeapons := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/pet_weapons.gd")
const WarmPools := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/warm_pools.gd")
const ClientReport := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/client_report.gd"
)
const CURSED_TAG := "cursed"  # see BattleHost._type_key
# A killing blow's damage event arrives with the snapshot that drops the enemy, which the client
# despawns a frame or two before replaying the event: keep the target findable for a moment.
const DESPAWN_GRACE_MSEC := 1000
# A jump faster than this is a pooled node reused for a new entity under an old id: no lerp.
const MAX_INTERP_SPEED := 6000.0  # px/s
# Past its newest position an entity moves on at the speed of its last two for at most this long,
# or for SnapshotBudget.MAX_AGE + 1 of the host's snapshot intervals if that is longer: the host
# sends a moving entity's position every MAX_AGE snapshots at least.
const MAX_MOVE_ON_MSEC := 9 * 1000.0 / 30.0
# Between two positions sent a jump longer than this is not slid over: it waits at the older one,
# then jumps (and a spawn marker starts again). Not for projectiles: the game's own fly at up to
# 3000 px/s, only MAX_INTERP_SPEED holds for them.
const TELEPORT_PX := 400.0
# For a unit the limit grows with the time between the two (sent every MAX_AGE snapshots, a charge
# goes far), up to UNIT_JUMP_PX. The game's fastest charges are about 1200 px/s.
const UNIT_JUMP_SPEED := 2400.0  # px/s
const UNIT_JUMP_PX := 1200.0
const BLEND_MSEC := 100.0  # a correction (a stop, a turn) is blended in over this long
const MAX_POOLED_PER_TYPE := 128  # non-Entity puppets (projectiles, gold, consumables)
const BRACHIOSAURUS_FOOT := (
	"res://entities/units/enemies/jungle/bosses/brachiosaurus/"
	+ "brachiosaurus_foot/brachiosaurus_foot.tscn"
)
const BOSS_PARTS := {BRACHIOSAURUS_FOOT: "Brachiosaurus"}  # scene -> boss node its _ready finds
const PUPPET_TYPE_META := "brotato_together_puppet_type"
const KIND_UNIT := 1  # its sprite's facing and flip_h come with the flags
const KIND_PROJECTILE := 2  # its rotation is the host's angle (sync/facing.gd)
const KIND_BIRTH := 4  # a spawn marker: started when it appears
const KIND_ANIMATED := 8  # has an update_animation of its own (pets)
const KIND_POSE := 16  # its scene has parts sync/pose.gd moves
const SnapshotBudget := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot_budget.gd"
)

var render_t := 0.0  # host time drawn last

var _client: Node  # BattleClient
# _entities, _last_positions and _despawned are BattleClient's too: clear them, never reassign.
var _entities := {}  # net id -> node
var _entity_types := {}  # net id -> type idx of its node
var _entity_kinds := {}  # net id -> KIND_* bits of its node
var _applied_to := {}  # the snapshot _apply_entities ran for last
var _no_pose := PoolRealArray()
var _puppet_pool := {}  # type idx -> pooled non-Entity puppets (out of the tree)
var _last_positions := {}  # net id / "p<i>" -> Vector2
var _despawned := {}  # net id -> [node, expires msec], for late damage events
# net id -> [position, velocity (px/ms), from host t, until host t, at most ms, newest t of its
# track, correction, host t it started at]: how an entity without a position in one of the two
# snapshots around render time moves (_moved_on)
var _motions := {}


func _init(client: Node) -> void:
	_client = client


func clear() -> void:
	_entities.clear()
	_entity_types.clear()
	_entity_kinds.clear()
	_applied_to = {}
	_free_puppet_pool()
	_last_positions.clear()
	_despawned.clear()
	_motions.clear()


# Every rendered frame, for every mirrored entity: nothing here asks a node what it is (see
# _kind_of), and a node that did not move is not moved.
func _apply_entities(from: Dictionary, to: Dictionary, alpha: float) -> void:
	var new_to: bool = not to == _applied_to  # the set of entities only changes with it
	_applied_to = to
	var ids: PoolIntArray = to.ids
	var types: PoolIntArray = to.types
	var positions: PoolVector2Array = to.positions
	var flags: PoolByteArray = to.flags
	var poses: Dictionary = to.poses
	var from_positions: PoolVector2Array = from.positions
	var from_poses: Dictionary = from.poses
	var angles: Dictionary = to.get("angles_by_id", {})
	var from_angles: Dictionary = from.get("angles_by_id", {})
	Snapshot.index_of(from, 0)  # builds the index
	var from_index: Dictionary = from.index
	var max_jump: float = MAX_INTERP_SPEED * max(to.t - from.t, 1) / 1000.0
	var pose = _client._pose
	var tracks: Dictionary = _client._resolve_cache.get("tracks", {})
	var rt: float = from.t + alpha * (to.t - from.t)
	render_t = rt
	var interval: float = _client._resolve_cache.get("interval", 0.0)
	var horizon: float = max(MAX_MOVE_ON_MSEC, (SnapshotBudget.MAX_AGE + 1) * interval)
	for i in ids.size():
		var id := ids[i]
		var node = _entities.get(id)
		var placed := true
		var fresh := false
		if new_to and node != null and _entity_types.get(id) != types[i]:
			_despawn(node)  # the host reused the id for another kind of entity
			node = null
		if node == null or not is_instance_valid(node):
			node = null if _client._pickups.holds(id) else _spawn(types[i])
			if node == null:
				continue
			_entities[id] = node
			_entity_types[id] = types[i]
			_entity_kinds[id] = _kind_of(node)
			_client._pickups.spawned(id, node)
			_last_positions.erase(id)
			_forget_despawned(node)  # reused from the pool: no longer the old id's target
			placed = false
			fresh = true
		var kind: int = _entity_kinds[id]
		var position := positions[i]
		var j: int = from_index.get(id, -1)
		# A projectile's rotation is the host's (sync/facing.gd); a spinning one turns between
		# the two snapshots.
		var facing = angles.get(id) if kind & KIND_PROJECTILE else null
		if facing != null:
			var before = from_angles.get(id)
			if before != null and before != facing:
				facing = lerp_angle(before, facing, alpha)
			if node.rotation != facing:
				node.rotation = facing
		var bit: int = i * Snapshot.FLAG_BITS
		var node_flags: int = flags[bit >> 3] >> (bit & 7)
		var moved_on := false
		if node_flags & Snapshot.FLAG_REST or j >= 0 and _rests(from.flags, j):
			# Not sent in one of the two snapshots: on from its positions sent (Snapshot.resolve).
			var track = tracks.get(id)
			var motion = _motions.get(id)
			var at = null
			if (
				track != null and motion != null and rt >= motion[2] and rt < motion[3]
				and track[-2] == motion[5] and rt >= motion[7] + BLEND_MSEC
			):  # the common case of _moved_on, without its calls
				at = motion[0] + motion[1] * clamp(rt - motion[2], 0.0, motion[4])
			elif track != null:
				var jump: float = INF if kind & KIND_PROJECTILE else TELEPORT_PX
				var jump_speed: float = UNIT_JUMP_SPEED if kind & KIND_UNIT else 0.0
				at = _moved_on(id, track, rt, horizon, jump, jump_speed)
				motion = _motions.get(id)
				if at != null and at.distance_to(_last_positions.get(id, at)) > jump:
					_last_positions.erase(id)  # see the teleport below
					placed = false
			if at != null:
				moved_on = true
				position = at
				if kind & KIND_PROJECTILE and facing == null and not kind & KIND_POSE:
					var velocity: Vector2 = motion[1]
					if velocity != Vector2.ZERO and node.rotation != velocity.angle():
						node.rotation = velocity.angle()
		if not moved_on and not _motions.empty():
			_motions.erase(id)  # drawn from the snapshots: a later motion starts from there
		if j >= 0 and not moved_on:
			var start := from_positions[j]
			if start != position:
				if start.distance_to(position) <= max_jump:
					# Until its angle arrives it faces where it flies (not a laser: its aim
					# is a pose value).
					if kind & KIND_PROJECTILE and facing == null and not kind & KIND_POSE:
						var angle: float = (position - start).angle()
						if node.rotation != angle:
							node.rotation = angle
					position = start.linear_interpolate(position, alpha)
				else:
					# Teleport: no motion, no lerp across the map. A spawn marker the host
					# moved counts down again.
					_last_positions.erase(id)
					placed = false
		var last: Vector2 = _last_positions.get(id, position)
		if not placed or position != last:
			node.global_position = position
			_last_positions[id] = position
			if not placed and kind & KIND_BIRTH:
				PuppetEntity.start_birth(node, str(_client._type_data.get(types[i])))
			if fresh:
				pose.spawned(node, _client._main)
		if kind & KIND_ANIMATED and not node.dead:
			node.update_animation(position - last)
		if kind & KIND_UNIT:
			var sprite = node.sprite
			if (sprite.scale.x < 0) != bool(node_flags & Snapshot.FLAG_FACING_LEFT):
				sprite.scale.x = -sprite.scale.x
			if sprite.flip_h != bool(node_flags & Snapshot.FLAG_FLIP_H):
				sprite.flip_h = not sprite.flip_h
		# A projectile seen once without its angle has no direction yet: it would sit there for
		# a snapshot with the rotation of the pooled puppet's last flight.
		var unaimed: bool = kind & KIND_PROJECTILE and j < 0 and facing == null
		var hidden: bool = node_flags & Snapshot.FLAG_HIDDEN or unaimed
		if node.visible == hidden:
			node.visible = not hidden
		if kind & KIND_POSE:  # also without values: the host's parts are gone then
			pose.apply(node, from_poses.get(j, _no_pose), poses.get(i, _no_pose), alpha)
	if not new_to:
		return
	var alive := {}
	for id in ids:
		alive[id] = true
	var now := OS.get_ticks_msec()
	for id in _entities.keys():
		if not alive.has(id):
			FeedbackMirror.gold_gone(_client._main, _entities[id])  # picked up: its sparkle
			_despawned[id] = [_entities[id], now + DESPAWN_GRACE_MSEC]
			_drop_entity(id)
	for id in _despawned.keys():
		if now > _despawned[id][1]:
			_despawned.erase(id)
	_client._looks.apply(_entities, to.get("looks_by_id", {}))


static func _rests(flags: PoolByteArray, i: int) -> bool:
	var bit: int = i * Snapshot.FLAG_BITS
	return ((flags[bit >> 3] >> (bit & 7)) & Snapshot.FLAG_REST) != 0


# Where an entity is at render time rt (host msec) from its track (Snapshot.resolve), or null
# when every position kept is newer than rt (the caller takes the snapshots' own then). A change
# of course (a new position, a stop, a turn) is blended in over BLEND_MSEC, a teleport (a jump
# longer than `jump` px, see _slides) is not.
func _moved_on(
	id: int, track: Array, rt: float, horizon: float, jump := TELEPORT_PX, jump_speed := 0.0
):
	var motion = _motions.get(id)
	if motion == null or rt < motion[2] or rt >= motion[3] or track[-2] != motion[5]:
		var next = _motion(track, rt, horizon, jump, jump_speed)
		if next == null:
			_motions.erase(id)
			return null
		if motion != null:
			var correction: Vector2 = _at(motion, rt) - _at(next, rt)
			if correction.length() <= jump:
				next[6] = correction
				next[7] = rt
		motion = next
		_motions[id] = motion
	return _at(motion, rt)


# A correction never takes it past the position it moves toward.
static func _at(motion: Array, rt: float) -> Vector2:
	var velocity: Vector2 = motion[1]
	var at: Vector2 = motion[0] + velocity * clamp(rt - motion[2], 0.0, motion[4])
	var fade: float = 1.0 - (rt - motion[7]) / BLEND_MSEC
	if fade <= 0.0:
		return at
	var corrected: Vector2 = at + motion[6] * fade
	if motion[3] < INF and velocity != Vector2.ZERO:
		var end: Vector2 = motion[0] + velocity * motion[4]
		if (corrected - end).dot(velocity) > 0.0:
			return end
	return corrected


# Toward the next position sent after rt at the speed that takes it there in time, or past the
# newest at the speed of the last two for at most horizon ms. A jump (_slides) waits at the older
# position. See _motions for the entries.
static func _motion(
	track: Array, rt: float, horizon: float, jump := TELEPORT_PX, jump_speed := 0.0
):
	var newest: int = track[-2]
	var k: int = track.size() - 2
	while k >= 0 and track[k] > rt:
		k -= 2
	if k < 0:
		return null
	var t: int = track[k]
	var position: Vector2 = track[k + 1]
	var velocity := Vector2.ZERO
	if k + 2 < track.size():
		var span: int = track[k + 2] - t
		if _slides(track[k + 3] - position, span, jump, jump_speed):
			velocity = (track[k + 3] - position) / float(span)
		return [position, velocity, float(t), float(track[k + 2]), float(span), newest, Vector2(), 0.0]
	if k >= 2:
		var span: int = max(t - track[k - 2], 1)
		if _slides(position - track[k - 1], span, jump, jump_speed):
			velocity = (position - track[k - 1]) / float(span)
	return [position, velocity, float(t), INF, horizon, newest, Vector2(), 0.0]


# Longer than `jump` px, or than jump_speed (px/s) over msec up to UNIT_JUMP_PX, or faster than
# MAX_INTERP_SPEED: a jump.
static func _slides(moved: Vector2, msec: int, jump: float, jump_speed := 0.0) -> bool:
	var length := moved.length()
	var limit: float = max(jump, min(jump_speed * msec / 1000.0, UNIT_JUMP_PX))
	return length <= limit and length <= MAX_INTERP_SPEED * msec / 1000.0


# What a puppet needs every frame, decided once when it spawns.
func _kind_of(node: Node) -> int:
	var kind := 0
	if node is Unit and node.sprite != null:
		kind |= KIND_UNIT
	if node is Projectile:
		kind |= KIND_PROJECTILE
	elif node is EntityBirth:
		kind |= KIND_BIRTH
	elif node.has_method("update_animation"):
		# Unit.update_animation only faces the motion, which the host's flags decide; pets
		# switch their animations in it.
		if not (node is Enemy or node is Neutral or node is Structure):
			kind |= KIND_ANIMATED
	var layout: Dictionary = _client._pose.layout(node)
	if not layout.parts.empty() or not layout.group_parts.empty():
		kind |= KIND_POSE
	return kind


func _drop_entity(id: int) -> void:
	_despawn(_entities[id])
	_entities.erase(id)
	_entity_types.erase(id)
	_entity_kinds.erase(id)
	_last_positions.erase(id)
	_motions.erase(id)


func _forget_despawned(node: Node) -> void:
	for id in _despawned.keys():
		if _despawned[id][0] == node:
			_despawned.erase(id)


func _spawn(type_idx: int) -> Node:
	var scene = _client._types.get(type_idx)
	if not scene is PackedScene or not _boss_present(scene):
		return null
	# Units go through main's pool like in the game: they return themselves to it when their
	# death animation ends (Entity.free_entity), and are reused from it here. Other puppets
	# (projectiles, gold, consumables) use the client's own pool per type (_despawn).
	var pool_id: int = scene.get_instance_id()
	if not _client._main._pool.has(pool_id):
		_client._main._pool[pool_id] = []
	var pooled = _pop_valid(_client._main._pool[pool_id])
	if pooled == null:
		pooled = _pop_valid(_puppet_pool.get(type_idx, []))
	var started := OS.get_ticks_usec()
	var node: Node = pooled if pooled != null else scene.instance()
	var container = _container_for(node)
	if container == null:
		if node != pooled:
			node.free()
		return null
	if not node is Entity:
		node.set_meta(PUPPET_TYPE_META, type_idx)
	container.add_child(node)
	if node is Entity:
		node.pool_id = pool_id
		if node == pooled:
			PuppetEntity.revive(node)
			var prepared := WarmPools.take(node)
			if prepared != "":
				_client._warm.note_taken(prepared)
	if node is Projectile:
		_client._anim_mirror.strip_projectile(node)  # its own pool logic must not run here
		PuppetEntity.start_projectile_animation(node)
	var data = _client._type_data.get(type_idx)
	if data != null and node is Consumable:
		node.consumable_data = data
		node.set_texture(data.icon)
	if node is Structure:
		# Pooled puppets are shared between cursed and normal variants of a scene.
		var cursed: bool = data is String and data == CURSED_TAG
		var particles = node.curse_particle_instance
		if cursed and not is_instance_valid(particles):
			node.add_curse_particles()
		elif not cursed and is_instance_valid(particles):
			particles.queue_free()
			node.curse_particle_instance = null
	if Puddles.is_puddle(node):
		Puddles.start(node, data)
	elif node is PoacherZone:
		BattleScene.start_poacher_zone(node, data)
	PetWeapons.start(node, data)  # an Ammosaurus' weapon, before puppetize stops it
	if not node is Hole:  # its body is what the own player's prediction runs into
		PuppetEntity.puppetize(node)
	AnimMirror.detach_game_handlers(node)
	if node != pooled:
		ClientReport.fresh(scene.resource_path.get_file(), OS.get_ticks_usec() - started)
		if node is Entity:
			_client._warm.note_fresh(scene.resource_path)
	return node


static func _pop_valid(pool: Array):
	while not pool.empty():
		var candidate = pool.pop_back()
		if is_instance_valid(candidate):
			return candidate
	return null


func _boss_present(scene: PackedScene) -> bool:
	var boss_name = BOSS_PARTS.get(scene.resource_path)
	return boss_name == null or _client._main.find_node(boss_name, true, false) != null


func _container_for(node: Node) -> Node:
	if node is PlayerProjectile:
		return _client._main.get("_player_projectiles")
	if node is Projectile:
		return _client._main.get("_enemy_projectiles")
	if node is EntityBirth:
		return _client._main.get("_births_container")
	if Puddles.is_puddle(node):
		return Puddles.container(_client._main, node)
	if node is DigSite:
		return BattleScene.dig_site_container(_client._main)
	if node is PoacherZone:
		return BattleScene.poacher_zone_container(_client._main)
	if node is Hole:
		return _client._main.get("_gpe_container")
	if node.get_script() != null and node.get_script().resource_path.begins_with("res://items/"):
		return _client._main.get("_materials_container")
	return _client._main.get("_entities_container")


# Units play their real death animation (cleaning_up: no loot, stats or challenge side effects)
# and pool themselves afterwards; everything else goes to the client's pool for its type.
func _despawn(node) -> void:
	if not is_instance_valid(node):
		return
	if node is Entity:
		if not node.dead:
			PuppetEntity.despawn(node)
		return
	if Puddles.is_puddle(node) and not node._is_dying:
		var fade := Puddles.fade_out(node)
		var timer := _client.get_tree().create_timer(fade, false)
		timer.connect("timeout", self, "_on_puddle_faded", [node, _client._battle_id])
		return
	_pool_puppet(node)


# The fade ran on (the puddle's own despawn timer is paused on a puppet); a puppet of a battle
# that is over goes with its scene, never into the next battle's pool.
func _on_puddle_faded(node, battle_id: int) -> void:
	if not is_instance_valid(node):
		return
	if battle_id != _client._battle_id:
		node.queue_free()
		return
	_pool_puppet(node)


func _pool_puppet(node: Node) -> void:
	var type_idx = node.get_meta(PUPPET_TYPE_META) if node.has_meta(PUPPET_TYPE_META) else null
	var pool: Array = _puppet_pool.get(type_idx, [])
	if type_idx == null or pool.size() >= MAX_POOLED_PER_TYPE or node.get_parent() == null:
		node.queue_free()
		return
	node.get_parent().remove_child(node)
	pool.append(node)
	_puppet_pool[type_idx] = pool


# Pooled puppets are out of the tree: the scene change wouldn't free them.
func _free_puppet_pool() -> void:
	for pool in _puppet_pool.values():
		for node in pool:
			if is_instance_valid(node):
				node.free()
	_puppet_pool.clear()
