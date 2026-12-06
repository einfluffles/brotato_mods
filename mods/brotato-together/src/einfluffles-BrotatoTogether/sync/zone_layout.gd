extends Reference
# The zone's decor (the jungle's ferns, trees, rocks and mushrooms) on host and clients alike.
# GenerationStructureZoneManager._generate_all_structures places it from main._ready with the
# global random generator, so every machine would draw its own. The host picks a seed per battle
# before its scene's _ready and sends it with BATTLE_START; the generation on each machine runs
# from that seed (extensions/singletons/generation_zone_manager.gd), so the layouts match.
# Readable from the extension through Engine meta (the extension is loaded at mod init).
# The ferns the decor brings (SpriteDestructible) are numbered in generation order (FERN_META), the
# same on every machine: a BATTLE_START of a running battle names the ones the host has flattened.

const META_KEY := "brotato_together_zone_seed"
const FERN_META := "brotato_together_fern"  # a fern's number in its generation
const LOG_NAME := "einfluffles-BrotatoTogether:ZoneLayout"
const MAX_SEED := 0x7fffffff
const MAX_FERNS := 4096  # numbers a BATTLE_START may name (the jungle makes about 300)


static func new_seed() -> int:
	return randi() & MAX_SEED


# The seed the next generation uses (once), or none: it then places at random as the game does.
static func set_seed(value) -> void:
	if typeof(value) == TYPE_INT and value >= 0 and value <= MAX_SEED:
		Engine.set_meta(META_KEY, value)
	else:
		clear()


static func clear() -> void:
	if Engine.has_meta(META_KEY):
		Engine.remove_meta(META_KEY)


# The seed for this generation, -1 for none; it is used up.
static func take() -> int:
	if not Engine.has_meta(META_KEY):
		return -1
	var value = Engine.get_meta(META_KEY)
	clear()
	return value if typeof(value) == TYPE_INT else -1


static func is_fern(node: Object) -> bool:
	return node.has_method("destroy_sprite") and node.get("area2d") is Area2D


# Numbers the ferns the generation added among the entities (their children from first on), in
# the order it added them. Ferns of a structure spawned on the ground are left out: the game
# regroups the ground's children by texture instance id, which differs from machine to machine
# (no base game fern is spawned there).
static func number_ferns(entities: Node, first: int) -> void:
	if not is_instance_valid(entities):
		return
	var count := 0
	for i in range(first, entities.get_child_count()):
		var node = entities.get_child(i)
		if is_fern(node) and count < MAX_FERNS:
			node.set_meta(FERN_META, count)
			count += 1


# Host: the numbers of the ferns it has flattened (the game moves them into the ground and stops
# their area, SpriteDestructible.destroy_sprite), ascending.
static func flattened(main: Node) -> PoolIntArray:
	var numbers := []
	var ground = main.get("_tile_map") if is_instance_valid(main) else null
	if not is_instance_valid(ground):
		return PoolIntArray()
	for child in ground.get_children():
		if child.has_meta(FERN_META) and is_fern(child) and not child.area2d.monitoring:
			numbers.append(child.get_meta(FERN_META))
	numbers.sort()
	return PoolIntArray(numbers)


# Client: BATTLE_START's zone_flat as a set (number -> true). Entries that are no fern number are
# skipped, and only the first MAX_FERNS entries are read.
static func parse_flat(value) -> Dictionary:
	var numbers := {}
	if typeof(value) != TYPE_INT_ARRAY and typeof(value) != TYPE_ARRAY:
		return numbers
	for i in min(value.size(), MAX_FERNS):
		var number = value[i]
		if typeof(number) == TYPE_INT and number >= 0 and number < MAX_FERNS:
			numbers[number] = true
	return numbers


# The decor the generation added: each container's children from the given index on. A hash of
# their places and textures, to compare host and client in the logs and the tests. Sorted: a
# structure spawned on the ground is regrouped by texture (instance ids, not the same anywhere).
static func fingerprint(containers: Array, firsts: Array) -> Dictionary:
	var parts := []
	for c in containers.size():
		var container: Node = containers[c]
		if not is_instance_valid(container):
			continue
		for i in range(firsts[c], container.get_child_count()):
			var node = container.get_child(i)
			if not node is Sprite:
				continue
			var texture: String = node.texture.resource_path if node.texture != null else ""
			parts.append("%d,%d,%s,%s" % [
				round(node.global_position.x), round(node.global_position.y), texture,
				node.flip_h
			])
	parts.sort()
	return {"count": parts.size(), "hash": PoolStringArray(parts).join(";").hash()}
