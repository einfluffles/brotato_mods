extends "res://singletons/generation_zone_manager.gd"
# The zone's decor from the host's seed in an online battle (sync/zone_layout.gd), so host and
# clients see the same ferns, trees and rocks. Without a seed (no online battle) it places at
# random as the game does.

const ZoneLayout := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/zone_layout.gd")


func _generate_all_structures() -> void:
	var value := ZoneLayout.take()
	if value < 0:
		._generate_all_structures()
		return
	var containers := [get_parent().get("_entities_container"), get_parent().get("_tile_map")]
	var firsts := []
	for container in containers:
		firsts.append(container.get_child_count() if is_instance_valid(container) else 0)
	seed(value)
	._generate_all_structures()
	randomize()
	ZoneLayout.number_ferns(containers[0], firsts[0])
	var made: Dictionary = ZoneLayout.fingerprint(containers, firsts)
	if made.count > 0:  # a zone without decor (the base game's) logs nothing
		ModLoaderLog.info(
			"Zone decor from seed %d: %d sprites, fingerprint %d" % [value, made.count, made.hash],
			ZoneLayout.LOG_NAME
		)
