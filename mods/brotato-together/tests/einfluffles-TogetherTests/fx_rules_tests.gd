extends Reference
# Suite fx_rules: what a client accepts in an FX template and what the host does not send
# (sync/fx_rules.gd): the per-class allowlist, ranges and finite values, the hostile probes, and
# the host's pre-check. Registered empty by F0; F1 and F2 fill it.

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	print("  info: no checks yet (F1 adds them)")
	yield(t.get_tree(), "idle_frame")
