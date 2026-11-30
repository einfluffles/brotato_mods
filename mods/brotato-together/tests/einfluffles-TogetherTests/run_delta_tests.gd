extends Reference
# Suite run_delta: run parts sent as patches against what each peer has, items by id and hot
# values (sync/run_sender.gd, sync/run_store.gd): the sequences on the fixture exact after every
# state, a wrong patch answered with "part needed". Registered empty by R0; R4 fills it.

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	print("  info: no checks yet (R4 adds them)")
	yield(t.get_tree(), "idle_frame")
