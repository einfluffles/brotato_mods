extends Reference
# Suite fx_host_perf: what capturing the FX section costs the host (sync/fx_host.gd): cached
# templates against full describes, the describe cap per snapshot, quiet values read on refresh.
# Checks are relative, so CI does not depend on machine speed. Registered empty by F0; F3 fills it.

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	print("  info: no checks yet (F3 adds them)")
	yield(t.get_tree(), "idle_frame")
