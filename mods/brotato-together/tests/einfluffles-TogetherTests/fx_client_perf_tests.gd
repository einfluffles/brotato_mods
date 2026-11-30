extends Reference
# Suite fx_client_perf: what applying the FX section costs a client per frame
# (sync/fx_client.gd): static nodes against changing ones, and a twin whose texture type comes
# late. Checks are relative. Registered empty by F0; F4 fills it.

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	print("  info: no checks yet (F4 adds them)")
	yield(t.get_tree(), "idle_frame")
