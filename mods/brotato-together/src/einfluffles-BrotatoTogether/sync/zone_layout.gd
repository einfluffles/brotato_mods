extends Reference
# The zone's decor (the jungle's ferns, trees, rocks and mushrooms) on host and clients alike.
# GenerationStructureZoneManager._generate_all_structures places it from main._ready with the
# global random generator, so every machine would draw its own. The host picks a seed per battle
# before its scene's _ready and sends it with BATTLE_START; the generation on each machine runs
# from that seed (extensions/singletons/generation_zone_manager.gd), so the layouts match.
# Readable from the extension through Engine meta (the extension is loaded at mod init).

const META_KEY := "brotato_together_zone_seed"
const LOG_NAME := "einfluffles-BrotatoTogether:ZoneLayout"
const MAX_SEED := 0x7fffffff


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


# The decor the generation added: each container's children from the given index on. A hash of
# their places and textures, to compare host and client in the logs and the tests.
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
	return {"count": parts.size(), "hash": PoolStringArray(parts).join(";").hash()}
