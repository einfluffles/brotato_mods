extends "res://singletons/utils.gd"
# For the loot suite: while chances is an Array, every chance roll is recorded and decided by
# success instead of randf.

var einfluffles_endless_chances = null
var einfluffles_endless_success := false


func get_chance_success(chance: float) -> bool:
	if einfluffles_endless_chances == null:
		return .get_chance_success(chance)
	einfluffles_endless_chances.append(chance)
	return einfluffles_endless_success
