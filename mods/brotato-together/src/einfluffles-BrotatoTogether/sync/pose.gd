extends Reference
# Entity parts that game physics code turns, moves, shows or hides relative to the entity. Puppets
# freeze physics, so the host sends these values and clients interpolate. The layout depends only
# on the scene, so both sides derive it from a pristine instance. The parts:
# - stampede dinos (GoTowardsBorderOppositeMovementBehavior): the whole unit turns along its run
# - Pivot children (predator, giant, jellyfish): spinning rings of enemy bullets, plus each
#   EnemyProjectileRotating's distance from the center
# - catling gun pet: both gun pivots (rotation + scale.y mirror)
# - enemy lasers: aim and beam / aura visibility
# - brachiosaurus foot: visibility of its shadow / foot / release sprites, foot flip_h
# - bosses and elites (Boss), the scapegoat and the dino egg pets: their health as a fraction, for
#   the life bar over them; the scapegoat also its healing particles while players revive it
# - dig sites (DigSite): progress as a fraction, and whether one is dug (particles, sound)
# - the Poacher's hunting areas (PoacherZone): their scale, which relocate() pops from 0
# - the builder's turret: sprite size and height (BuilderTurret.set_size) and level texture, which
#   set_data and the wave's end take from the owner's structure range
# - the Ammosaurus pet's weapon (sync/pet_weapons.gd): aim and attack motion, like a player's
# - the Hungry Hungry Dinosaur pet (game 1.2.0.6): the fruits it ate (up to its full size), which
#   its _update_size grows its sprite, shadow and hitbox by. Sparse: sent for GROWTH_REPEAT
#   snapshots after it changes (also under a new net id), then every GROWTH_REFRESH snapshots,
#   staggered by net id; a puppet keeps its size in between. The only part of its scene.
# Optional group, sent after the base values only while active (the value count tells the client):
# - PIVOTS: boss pivots added at runtime (eel, tyrannosaurus, brachiosaurus `pivots_scene`)
# - JUMP: JumpAttackBehavior's landing warning (position) and ground shadow (height, size)
# - WARNING_LINE: WarningChargingAttackBehavior's red charge line (direction)

enum Kind {
	ROTATION,
	POSITION_X,
	SCALE_Y,
	POSITION_Y,
	SCALE,
	BITS,
	LINE_ANGLE,
	HEALTH,
	DIG_PROGRESS,
	DIG_STATE,
	SIZE,
	TEXTURE,
	WEAPON,
	GROWTH,
}
enum Group { NONE, PIVOTS, JUMP, WARNING_LINE }

const Snapshot := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/snapshot.gd")
const PuppetEntity := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/puppet_entity.gd"
)

# Largest in the game: eel/tyrannosaurus/brachiosaurus runtime pivots, 16 pivots + 16 bullets.
const MAX_VALUES: int = Snapshot.MAX_POSE_VALUES
const STAMPEDE_SHAKE_SEC := 1.2  # GoTowardsBorderOppositeMovementBehavior.get_movement
const HEALTH_STEPS := 1000  # a puppet's life bar is told "value of HEALTH_STEPS"
const HEALTH_META := "brotato_together_health"
const LASER_SPRITES := ["Sprite", "aura_0", "aura_1", "aura_2"]
const HEAL_PARTICLES := "Animation/heal_particles"  # Scapegoat's %heal_particles
const DIG_EMITTING := 1  # DigSite._dig_particles.emitting: body_enter played as it turned on
const DIG_DIGGING := 2  # DigSite.is_being_dug(): the dig sound loops
const FOOT_BITS := [
	["Animation/Sprite", "visible"],
	["Sprite2", "visible"],
	["Sprite3", "visible"],
	["Sprite2", "flip_h"],
]
const WEAPON_VALUES: int = Snapshot.WEAPON_STRIDE  # a pet weapon's, as a player weapon's
const GROWTH_META := "brotato_together_growth"
const GROWTH_REPEAT := 4  # snapshots a dinosaur's growth is sent for after it changes
const GROWTH_REFRESH := 30  # snapshots between resends (1 s at 30 Hz), for a lost one
const GROWTH_KEEP := 64  # host: dinosaurs remembered at most (a few per wave)

var _layouts := {}  # scene path -> layout Dictionary (see _derive)
# Host: net id -> [fruits sent, snapshot count of their last change, the node's instance id].
var _grown := {}


func layout(entity: Node) -> Dictionary:
	return layout_of(entity.filename)


func layout_of(scene_path: String) -> Dictionary:
	if not _layouts.has(scene_path):
		_layouts[scene_path] = _derive(scene_path)
	return _layouts[scene_path]


# Host: current values, or empty when the scene has no parts or some base part is gone (the game
# frees a unit's pivots when it dies and does not restore them on pool reuse), or its sparse part
# (GROWTH) is not due in this snapshot. net_id, count: the entity's and the snapshot's (-1: due).
func capture(entity: Node, net_id := -1, count := -1) -> PoolRealArray:
	var lay := layout(entity)
	var values := []  # an Array, not a pool array: _read appends to it
	if not _read(entity, lay.parts, values):
		return PoolRealArray()
	if lay.growth and not _growth_due(entity, values[0], net_id, count):
		return PoolRealArray()
	if lay.group != Group.NONE and _group_active(entity, lay):
		var extra := []
		if _read(entity, lay.group_parts, extra):
			values += extra
	return PoolRealArray(values)


# Client: interpolate between two captures (b is the newer one; either may be empty). Called for
# every mirrored entity: no values for a scene with parts means the host's are gone.
func apply(entity: Node, a: PoolRealArray, b: PoolRealArray, t: float) -> void:
	var lay := layout(entity)
	var base: Array = lay.parts
	var group: Array = lay.group_parts
	if base.empty() and group.empty():
		return
	var active: bool = not group.empty() and b.size() == base.size() + group.size()
	if not active and b.size() != base.size():
		if b.empty():
			_show_pivots(entity, lay, false)
			_set_group(entity, lay, false)
		return  # otherwise host and client disagree about the scene: leave the puppet as it is
	if not base.empty():
		_restore_pivots(entity, lay)
		_show_pivots(entity, lay, true)
	_set_group(entity, lay, active)
	if a.size() != b.size():
		a = b
	_write(entity, base, a, b, t, 0)
	if active:
		_write(entity, group, a, b, t, base.size())
	if entity is CatlingGun:
		_order_catling_guns(entity)


# Client, right after a new entity got its first position: one-shot telegraphs the host shows
# from a spawn (stampede dinos shake the grass where they will burst out).
func spawned(entity: Node, main: Node) -> void:
	if layout(entity).stampede and main.has_method("_shake_zone_sprites"):
		main._shake_zone_sprites(entity.global_position, STAMPEDE_SHAKE_SEC)


# Client: the unit's own handler moves its bar (and hides it when the "life bars on bosses" option
# is off here); Boss, Scapegoat and DinoEgg have the same on_health_updated. Boss.init makes the
# brachiosaurus' bar across the screen; puppets never run it. The dino egg shows its bar from its
# first hit on, like on the host (dino_egg.tscn hides it).
static func _show_health(boss: Node, fraction: float) -> void:
	var value := int(round(clamp(fraction, 0.0, 1.0) * HEALTH_STEPS))
	if boss.has_meta(HEALTH_META) and boss.get_meta(HEALTH_META) == value:
		return
	var untouched_egg: bool = (
		boss is DinoEgg and not boss.has_meta(HEALTH_META) and value == HEALTH_STEPS
	)
	boss.set_meta(HEALTH_META, value)
	if untouched_egg:
		return
	var fullscreen: bool = "use_fullscreen_lifebar" in boss and boss.use_fullscreen_lifebar
	if fullscreen and not is_instance_valid(boss._fullscreen_lifebar_canvas):
		boss.life_bar.hide()
		var canvas: Node = boss.FULLSCREEN_BOSS_LIFEBAR.instance()
		boss.get_tree().current_scene.add_child(canvas)
		canvas.get_node("BossName").text = boss.tr(boss.fullscreen_boss_name)
		boss._fullscreen_lifebar_canvas = canvas
		boss._fullscreen_lifebar = canvas.get_node("UIProgressBar")
	boss.on_health_updated(boss, value, HEALTH_STEPS)


static func _derive(scene_path: String) -> Dictionary:
	var lay := {
		"parts": [],  # [NodePath, Kind(, extra)] always sent
		"group": Group.NONE,
		"group_node": NodePath(),  # PIVOTS: runtime root name; JUMP: warning; LINE: behavior
		"group_parts": [],
		"shadow": NodePath(),  # JUMP: ground shadow
		"pivots_scene": null,
		"pivot_names": [],  # direct Pivot children (restored on reused puppets)
		"stampede": false,
		"growth": false,  # the parts are GROWTH alone (sparse)
	}
	if scene_path == "" or not ResourceLoader.exists(scene_path):
		return lay
	var scene = load(scene_path)
	if not scene is PackedScene:
		return lay
	var pristine: Node = scene.instance()
	var parts: Array = lay.parts
	if pristine is Unit:
		var movement = pristine.get_node_or_null("MovementBehavior")
		if movement is GoTowardsBorderOppositeMovementBehavior:
			parts.append([NodePath("."), Kind.ROTATION])
			lay.stampede = true
	for child in pristine.get_children():
		if child is Pivot:
			lay.pivot_names.append(String(child.name))
			_add_pivot(pristine, child, parts)
	if pristine is CatlingGun:
		for gun_name in ["Gun_pivot_l", "Gun_pivot_r"]:
			var gun = _unique(pristine, gun_name)
			if gun != null:
				parts.append([pristine.get_path_to(gun), Kind.ROTATION])
				parts.append([pristine.get_path_to(gun), Kind.SCALE_Y])
	if pristine is EnemyLaser or pristine is EnemyLaserFollow:
		parts.append([NodePath("."), Kind.ROTATION])
		var bits := []
		for sprite_name in LASER_SPRITES:
			bits.append([NodePath(sprite_name), "visible"])
		parts.append([NodePath("."), Kind.BITS, bits])
	if pristine is BrachiosaurusFoot:
		var bits := []
		for bit in FOOT_BITS:
			bits.append([NodePath(bit[0]), bit[1]])
		parts.append([NodePath("."), Kind.BITS, bits])
	if pristine is Boss or pristine is Scapegoat or pristine is DinoEgg:
		parts.append([NodePath("."), Kind.HEALTH])
	if pristine is Scapegoat:  # Scapegoat._physics_process turns them on while it is revived
		parts.append([NodePath("."), Kind.BITS, [[NodePath(HEAL_PARTICLES), "emitting"]]])
	if pristine is DigSite:
		parts.append([NodePath("."), Kind.DIG_PROGRESS])
		parts.append([NodePath("."), Kind.DIG_STATE])
	if pristine is PoacherZone:
		parts.append([NodePath("."), Kind.SCALE])
	if pristine is BuilderTurret:
		var sprite := NodePath("Animation/Sprite")
		parts.append([sprite, Kind.SIZE])
		parts.append([sprite, Kind.POSITION_Y])
		parts.append([NodePath("."), Kind.TEXTURE, "turret_sprites"])
	if pristine is Ammosaurus:  # its _weapon, as Snapshot.pack_weapons packs a player's
		for k in WEAPON_VALUES:
			parts.append([NodePath("."), Kind.WEAPON, k])
	if pristine is HungryHungryDinosaur and pristine.has_method("_update_size") and parts.empty():
		parts.append([NodePath("."), Kind.GROWTH])
		lay.growth = true
	_derive_group(pristine, lay)
	pristine.free()
	if parts.size() > MAX_VALUES:
		lay.parts = parts.slice(0, MAX_VALUES - 1)
	if lay.parts.size() + lay.group_parts.size() > MAX_VALUES:
		lay.group = Group.NONE
		lay.group_parts = []
	return lay


static func _derive_group(pristine: Node, lay: Dictionary) -> void:
	var pivots_scene = pristine.get("pivots_scene")
	if pivots_scene is PackedScene:
		var runtime: Node = pivots_scene.instance()
		var group_parts := []
		_add_pivots_below(runtime, runtime, String(runtime.name) + "/", group_parts)
		if not group_parts.empty():
			lay.group = Group.PIVOTS
			lay.group_node = NodePath(runtime.name)
			lay.group_parts = group_parts
			lay.pivots_scene = pivots_scene
		runtime.free()
		return
	for node in _descendants(pristine):
		if node is JumpAttackBehavior:
			var warning = _unique(pristine, "Land_shadow_warning")
			if not warning is Node2D:
				continue
			var path := pristine.get_path_to(warning)
			lay.group = Group.JUMP
			lay.group_node = path
			lay.group_parts = [[path, Kind.POSITION_X], [path, Kind.POSITION_Y]]
			var shadow = _unique(pristine, "Shadow")
			if shadow is Node2D:
				lay.shadow = pristine.get_path_to(shadow)
				lay.group_parts.append([lay.shadow, Kind.POSITION_Y])
				lay.group_parts.append([lay.shadow, Kind.SCALE])
			return
		if node is WarningChargingAttackBehavior:
			lay.group = Group.WARNING_LINE
			lay.group_node = pristine.get_path_to(node)
			lay.group_parts = [[lay.group_node, Kind.LINE_ANGLE]]
			return


static func _add_pivot(root: Node, pivot: Node, parts: Array, prefix := "") -> void:
	parts.append([NodePath(prefix + String(root.get_path_to(pivot))), Kind.ROTATION])
	for bullet in pivot.get_children():
		if bullet is EnemyProjectileRotating:
			parts.append([NodePath(prefix + String(root.get_path_to(bullet))), Kind.POSITION_X])


# Runtime pivot scenes nest them: Pivots/BulletsFar/Pivot*/EnemyProjectile.
static func _add_pivots_below(root: Node, node: Node, prefix: String, parts: Array) -> void:
	for child in node.get_children():
		if child is Pivot:
			_add_pivot(root, child, parts, prefix)
		else:
			_add_pivots_below(root, child, prefix, parts)


static func _descendants(node: Node) -> Array:
	var found := []
	for child in node.get_children():
		found.append(child)
		found += _descendants(child)
	return found


# Unique-name node of a scene (also outside the tree), by name as a fallback.
static func _unique(root: Node, node_name: String) -> Node:
	var node = root.get_node_or_null("%" + node_name)
	return node if node != null else root.find_node(node_name, true, false)


static func _group_active(entity: Node, lay: Dictionary) -> bool:
	match lay.group:
		Group.PIVOTS:
			var pivots = entity.get("pivots")
			return (
				is_instance_valid(pivots)
				and pivots is Node
				and pivots.get_parent() == entity
				and NodePath(pivots.name) == lay.group_node
				and not pivots.is_queued_for_deletion()
			)
		Group.JUMP:
			var warning = entity.get_node_or_null(lay.group_node)
			return warning != null and warning.visible
		Group.WARNING_LINE:
			var line = _warning_line(entity, lay)
			return line != null and line.visible and line.get_parent() != null
	return false


static func _read(entity: Node, parts: Array, values: Array) -> bool:
	for part in parts:
		var node = entity.get_node_or_null(part[0])
		if node == null or node.is_queued_for_deletion():
			return false
		match part[1]:
			Kind.ROTATION:
				values.append(wrapf(node.rotation, -PI, PI))  # pivots spin without bound
			Kind.POSITION_X:
				values.append(node.position.x)
			Kind.POSITION_Y:
				values.append(node.position.y)
			Kind.SCALE_Y:
				values.append(node.scale.y)
			Kind.SCALE:
				values.append(node.scale.x)
			Kind.SIZE:
				values.append(node.scale.y)
			Kind.TEXTURE:
				values.append(node.get(part[2]).find(node.sprite.texture))
			Kind.BITS:
				var bits := 0
				for k in part[2].size():
					var target = node.get_node_or_null(part[2][k][0])
					if target != null and target.get(part[2][k][1]):
						bits |= 1 << k
				values.append(bits)
			Kind.HEALTH:
				var most: float = max(1.0, node.max_stats.health)
				values.append(clamp(node.current_stats.health / most, 0.0, 1.0))
			Kind.DIG_PROGRESS:
				values.append(node.get_progress_ratio())
			Kind.DIG_STATE:
				var state := 0
				if node._dig_particles.emitting:
					state |= DIG_EMITTING
				if not node.dug_up and node.is_being_dug():
					state |= DIG_DIGGING
				values.append(state)
			Kind.LINE_ANGLE:
				var line = node.get("_warning_line")
				if not is_instance_valid(line) or line.points.size() < 1:
					return false
				values.append(line.points[0].angle())
			Kind.WEAPON:
				var weapon = node.get("_weapon")
				if not is_instance_valid(weapon) or weapon.sprite == null:
					return false
				values.append(_weapon_value(weapon, part[2]))
			Kind.GROWTH:  # past fruits_for_max_size it grows no more
				values.append(min(node._get_fruits_eaten(), max(node.fruits_for_max_size, 1)))
	return true


# Whether a dinosaur's growth goes out in this snapshot (see the top of this file).
func _growth_due(entity: Node, fruits: float, net_id: int, count: int) -> bool:
	if net_id < 0:
		return true
	var last = _grown.get(net_id)
	var instance := entity.get_instance_id()
	if last == null or last[0] != fruits or last[2] != instance or count < last[1]:
		if last == null and _grown.size() >= GROWTH_KEEP:
			_grown.clear()
		_grown[net_id] = [fruits, count, instance]
		return true
	return count - last[1] < GROWTH_REPEAT or (count + net_id) % GROWTH_REFRESH == 0


# Rotation, sprite x, sprite y, sprite rotation: the order of Snapshot.pack_weapons.
static func _weapon_value(weapon: Node, k: int) -> float:
	match k:
		0:
			return wrapf(weapon.rotation, -PI, PI)
		1:
			return weapon.sprite.position.x
		2:
			return weapon.sprite.position.y
	return wrapf(weapon.sprite.rotation, -PI, PI)


static func _write(
	entity: Node, parts: Array, a: PoolRealArray, b: PoolRealArray, t: float, offset: int
) -> void:
	for i in parts.size():
		var part: Array = parts[i]
		var node = entity.get_node_or_null(part[0])
		if node == null:
			continue
		var from: float = a[offset + i]
		var to: float = b[offset + i]
		match part[1]:
			Kind.ROTATION:
				node.rotation = lerp_angle(from, to, t)
			Kind.POSITION_X:
				node.position.x = lerp(from, to, t)
			Kind.POSITION_Y:
				node.position.y = lerp(from, to, t)
			Kind.SCALE_Y:
				node.scale.y = -1.0 if to < 0.0 else 1.0
			Kind.SCALE:
				var s: float = lerp(from, to, t)
				node.scale = Vector2(s, s)
			Kind.SIZE:  # keeps the facing flag's sign of scale.x
				var size: float = lerp(from, to, t)
				node.scale = Vector2(-size if node.scale.x < 0.0 else size, size)
			Kind.TEXTURE:
				_show_texture(node, node.get(part[2]), int(to))
			Kind.HEALTH:
				_show_health(node, to)
			Kind.BITS:
				var bits := int(to)
				for k in part[2].size():
					var target = node.get_node_or_null(part[2][k][0])
					var on := bool(bits & (1 << k))
					if target != null and bool(target.get(part[2][k][1])) != on:
						target.set(part[2][k][1], on)
			Kind.LINE_ANGLE:
				_draw_warning_line(node, lerp_angle(from, to, t))
			Kind.DIG_PROGRESS:
				_show_dig_progress(node, to)
			Kind.DIG_STATE:
				_show_dig_state(node, int(to))
			Kind.WEAPON:
				_show_weapon(node.get("_weapon"), part[2], from, to, t)
			Kind.GROWTH:
				_show_growth(node, int(to))


# The dinosaur's own _update_size for the host's fruits, through a stand-in of the effect it reads
# them from (a puppet never gets its PetEffect: update_data is the host's).
static func _show_growth(pet: Node, fruits: int) -> void:
	if pet.has_meta(GROWTH_META) and pet.get_meta(GROWTH_META) == fruits:
		return
	pet.set_meta(GROWTH_META, fruits)
	var effect = pet._effect
	if not effect is HungryHungryDinosaurEffect:
		effect = HungryHungryDinosaurEffect.new()
		pet._effect = effect
	effect.fruits_eaten = fruits
	pet._update_size()


# One of the scene's textures by index; another value (-1: none of them) leaves the puppet's own.
static func _show_texture(entity: Node, textures: Array, index: int) -> void:
	if index >= 0 and index < textures.size() and entity.sprite.texture != textures[index]:
		entity.sprite.texture = textures[index]


# Snapshot.apply_weapons for one value of the pet's weapon. Without a weapon (a malformed type
# key, an owner this run doesn't have) there is nothing to aim. A client that doesn't know the
# weapon aims the pet's default one (PetWeapons.start).
static func _show_weapon(weapon, k: int, from: float, to: float, t: float) -> void:
	if not is_instance_valid(weapon) or weapon.sprite == null:
		return
	match k:
		0:
			weapon.rotation = lerp_angle(from, to, t)
		1:
			weapon.sprite.position.x = lerp(from, to, t)
		2:
			weapon.sprite.position.y = lerp(from, to, t)
		3:
			weapon.sprite.rotation = lerp_angle(from, to, t)


# The sprite DigSite._draw picks for the host's progress; dug up at 1, as _complete leaves it.
static func _show_dig_progress(site: Node, ratio: float) -> void:
	ratio = clamp(ratio, 0.0, 1.0)
	var dug_up := ratio >= 1.0
	if is_equal_approx(site.get_progress_ratio(), ratio) and site.dug_up == dug_up:
		return
	site.progress = ratio * site.dig_time
	site.dug_up = dug_up
	site.update()


# What DigSite does as players enter and leave it, and the sound _physics_process loops.
static func _show_dig_state(site: Node, state: int) -> void:
	var emitting := bool(state & DIG_EMITTING)
	if site._dig_particles.emitting != emitting:
		site._dig_particles.emitting = emitting
		if emitting:
			site.get_node("%AnimationPlayer").play("body_enter")
	var audio: AudioStreamPlayer2D = site._dig_audio
	if state & DIG_DIGGING and not site.dug_up and not audio.playing and not site.dig_sounds.empty():
		audio.stream = site.dig_sounds.pick_random()
		audio.pitch_scale = rand_range(0.9, 1.1)
		audio.play(0)


# Same points as WarningChargingAttackBehavior.show_warning, from the direction's angle.
static func _draw_warning_line(behavior: Node, angle: float) -> void:
	var line = behavior.get("_warning_line")
	if not is_instance_valid(line):
		return
	var direction := Vector2.RIGHT.rotated(angle)
	var length: float = behavior.warning_line_length + behavior.warning_line_forward_offset
	line.points = PoolVector2Array([direction * 50.0, direction * length])


static func _warning_line(entity: Node, lay: Dictionary):
	var behavior = entity.get_node_or_null(lay.group_node)
	var line = behavior.get("_warning_line") if behavior != null else null
	return line if is_instance_valid(line) and line is Line2D else null


func _set_group(entity: Node, lay: Dictionary, active: bool) -> void:
	match lay.group:
		Group.PIVOTS:
			if active and entity.get_node_or_null(lay.group_node) == null:
				_add_runtime_pivots(entity, lay)
		Group.JUMP:
			var warning = entity.get_node_or_null(lay.group_node)
			if warning != null and warning.visible != active:
				warning.visible = active
				warning.show_behind_parent = true  # JumpAttackBehavior.init
			# Alive puppets have a shadow; the client's own die() hid it before pool reuse.
			var shadow = null if lay.shadow.is_empty() else entity.get_node_or_null(lay.shadow)
			if shadow != null and not shadow.visible:
				shadow.visible = true
				shadow.show_behind_parent = true
		Group.WARNING_LINE:
			var line = _warning_line(entity, lay)
			if line == null:
				return
			if line.get_parent() == null:  # the behavior's init() parents it; puppets skip init
				entity.add_child(line)
			if line.visible != active:
				line.visible = active


# What Eel/Tyranosaurus/Brachiosaurus.on_state_changed do, minus the gameplay: same scene, same
# node name, frozen. The boss's die() frees its bullets like on the host.
static func _add_runtime_pivots(entity: Node, lay: Dictionary) -> void:
	var pivots: Node = lay.pivots_scene.instance()
	if NodePath(pivots.name) != lay.group_node:
		pivots.free()
		return
	entity.add_child(pivots)
	PuppetEntity.puppetize(pivots)
	if "pivots" in entity:
		entity.pivots = pivots


# Pooled puppets lose their Pivot children in die() (the client runs it for the death animation);
# a host entity that has them (all fresh ones) gets them back from a pristine instance.
static func _restore_pivots(entity: Node, lay: Dictionary) -> void:
	var missing := []
	for pivot_name in lay.pivot_names:
		var node = entity.get_node_or_null(pivot_name)
		if node == null or node.is_queued_for_deletion():
			missing.append(pivot_name)
	if missing.empty():
		return
	var pristine: Node = load(entity.filename).instance()
	for pivot_name in missing:
		var pivot = pristine.get_node_or_null(pivot_name)
		if pivot == null:
			continue
		var old = entity.get_node_or_null(pivot_name)
		if old != null:
			old.name = "%s_freed" % pivot_name  # keep the path for the new one
		var index: int = pivot.get_index()
		pristine.remove_child(pivot)
		entity.add_child(pivot)
		entity.move_child(pivot, min(index, entity.get_child_count() - 1))
		var on_died := "_on_Enemy_died"  # Pivot frees itself with its unit
		if pivot.has_method(on_died) and not entity.is_connected("died", pivot, on_died):
			entity.connect("died", pivot, on_died)
		PuppetEntity.puppetize(pivot)
	pristine.free()


static func _show_pivots(entity: Node, lay: Dictionary, shown: bool) -> void:
	for pivot_name in lay.pivot_names:
		var pivot = entity.get_node_or_null(pivot_name)
		if pivot != null and pivot.visible != shown:
			pivot.visible = shown


# Draw order of CatlingGun._orient_gun: a gun pointing to the far side goes behind the body.
static func _order_catling_guns(catling: Node) -> void:
	for gun in [catling._gun_pivot_l, catling._gun_pivot_r]:
		var left: bool = gun == catling._gun_pivot_l
		var in_front: bool = (left and gun.scale.y > 0) or (not left and gun.scale.y < 0)
		var index := 4 if in_front else 1
		if gun.get_index() != min(index, gun.get_parent().get_child_count() - 1):
			gun.get_parent().move_child(gun, index)
