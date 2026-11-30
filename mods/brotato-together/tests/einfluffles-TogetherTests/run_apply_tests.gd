extends Reference
# Suite run_apply: a client applying a patched run part to its live run state instead of a full
# deserialize (sync/run_apply.gd), checked against the full deserialize, and its fallbacks.
# Registered empty by R0; R6 fills it.

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	print("  info: no checks yet (R6 adds them)")
	yield(t.get_tree(), "idle_frame")
