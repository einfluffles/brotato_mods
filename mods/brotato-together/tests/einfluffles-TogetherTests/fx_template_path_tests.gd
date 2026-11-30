extends Reference
# Suite fx_template_path: the paths production uses for FX templates: FX_TEMPLATE through
# BattleClient._on_message, a queued battle start, late joins, the ready hook, pooled puppets,
# snapshots out of order and fx ids reused after a wrap. Registered empty by F0; F5 fills it.

var t: Node


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	print("  info: no checks yet (F5 adds them)")
	yield(t.get_tree(), "idle_frame")
