extends Reference
# Suite run_part_codec: run parts as FiniteJson text and as bin_keys (sync/run_part_codec.gd):
# both formats equal under the oracle, NaN and inf kept, malformed input refused. Registered empty
# by R0; R3 fills it.

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	print("  info: no checks yet (R3 adds them)")
	yield(t.get_tree(), "idle_frame")
