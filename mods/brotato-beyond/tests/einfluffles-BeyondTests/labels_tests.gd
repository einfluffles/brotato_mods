extends Reference
# The end of run screen and the pause menu name the tier where the game writes "Danger 5".

const Tiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")

var _t: Node = null


func run(t: Node):
	_t = t
	for coop in [false, true]:
		for won in [true, false]:
			if coop:
				t.coop_run(2)
				RunData.current_difficulty = 5
				for effect in Tiers.run_item(2).effects:
					effect.apply(0)
			else:
				t.solo_run(0, Tiers.run_item(2))
			RunData.current_wave = 7
			RunData.run_won = won
			t.get_tree().change_scene(RunData.get_end_run_scene_path())
			yield(t.frames(3), "completed")
			var info: String = t.get_tree().current_scene._run_info.text
			_t.check(
				"Beyond II" in info and not Tiers.base_name_text() in info,
				"%s, %s: %s" % ["co-op" if coop else "solo", "won" if won else "lost", info]
			)
	t.solo_run(0, Tiers.base_difficulty())
	RunData.run_won = true
	t.get_tree().change_scene(RunData.get_end_run_scene_path())
	yield(t.frames(3), "completed")
	var plain: String = t.get_tree().current_scene._run_info.text
	_t.check(Tiers.base_name_text() in plain, "a D5 run keeps its name: %s" % plain)

	t.solo_run(0, Tiers.run_item(3))
	var menu = load("res://ui/menus/ingame/ingame_main_menu.tscn").instance()
	t.add_child(menu)
	menu.init(0)
	var label: String = menu._difficulty_label.text
	_t.check(label.begins_with("Beyond III"), "pause menu: %s" % label)
	menu.queue_free()
	RunData.run_won = false
	t.get_tree().change_scene(MenuData.title_screen_scene)
	yield(t.frames(3), "completed")
