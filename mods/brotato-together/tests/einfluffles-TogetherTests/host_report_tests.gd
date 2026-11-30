extends Reference
# Suite host_report: the host's telemetry lines in the log (sync/host_report.gd): the numbers of
# a scripted battle against what the test counts itself, nothing personal in them. Registered empty
# by R0; T1 fills it.

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	print("  info: no checks yet (T1 adds them)")
	yield(t.get_tree(), "idle_frame")
