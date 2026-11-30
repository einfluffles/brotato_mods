extends Reference
# Suite run_gear_ids: weapons, items and the shop's items by id against the game's resources
# (sync/run_gear_ids.gd): every entry of ItemService round-trips under the oracle, cursed, mutated,
# foreign-mod and unknown entries too, and a base that differs falls back. Registered empty by R0;
# R2 fills it.

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	print("  info: no checks yet (R2 adds them)")
	yield(t.get_tree(), "idle_frame")
