extends Reference
# Suite run_diff: the run state's structural patches (sync/run_diff.gd): diff(old, new) and
# apply(base, patch) in both comparison modes, on random values and on the fixture run's states,
# and malformed patches refused. Registered empty by R0; R1 fills it.

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	print("  info: no checks yet (R1 adds them)")
	yield(t.get_tree(), "idle_frame")
