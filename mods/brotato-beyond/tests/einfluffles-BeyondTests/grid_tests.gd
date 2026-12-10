extends Reference
# The character selection: the badge of each character's highest tier in the zone (the lowest
# over the zones for a random zone), and the info panel's "Max difficulty beaten".

const Tiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")
const Badge := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/badge.gd")

var _t: Node = null


func run(t: Node):
	_t = t
	var progress = t.progress()
	var first = t.character(0)
	var second = t.character(1)
	progress.record(first.my_id, 0, 2)
	t.solo_run(0)
	ProgressData.settings.zone_is_random = false
	ProgressData.settings.zone_selected = 0
	t.get_tree().change_scene(MenuData.character_selection_scene)
	yield(t.frames(3), "completed")
	var scene = t.get_tree().current_scene
	var grid = scene._inventory1
	_t.check(_badge(grid, first) == 2, "the screen as the game opens it shows tier 2")
	scene._set_base_ui_player_count(1, false, true)
	yield(t.frames(2), "completed")
	_t.check(_badge(grid, first) == 2, "after the game builds the grid again")

	grid.update_elements_color(0)
	_t.check(_badge(grid, first) == 2, "zone 0: the first character shows tier 2")
	_t.check(_badge(grid, second) == 0, "zone 0: the second shows none")
	var zones: int = ZoneService.zones.size()
	grid.update_elements_color(-1)
	_t.check(
		_badge(grid, first) == (2 if zones == 1 else 0),
		"random zone: the lowest over %d zones" % zones
	)
	for zone in zones:
		progress.record(first.my_id, zone, 3)
	grid.update_elements_color(-1)
	_t.check(_badge(grid, first) == 3, "random zone: tier 3 everywhere")
	grid.update_elements_color(0)
	_t.check(_badge(grid, first) == 3, "the badge follows a new record")

	var panel = scene._info_panel
	t.set_danger_beaten(0, 5)
	RunData.current_zone = 0
	panel.set_element(first.my_id_hash)
	_t.check(
		panel._max_diff_value.text == "Beyond III",
		"info panel after D5: %s" % panel._max_diff_value.text
	)
	t.set_danger_beaten(0, 6)
	panel.set_element(first.my_id_hash)
	var text: String = panel._max_diff_value.text
	_t.check(
		text.ends_with(" / Beyond III") and text.length() > 13, "info panel after Nightmare: %s" % text
	)
	t.set_danger_beaten(1, 5)
	panel.set_element(second.my_id_hash)
	_t.check(
		not "Beyond" in panel._max_diff_value.text,
		"no tier, no change: %s" % panel._max_diff_value.text
	)
	panel.set_element(-1)
	t.set_danger_beaten(0, 5)
	t.get_tree().change_scene(MenuData.title_screen_scene)
	yield(t.frames(3), "completed")


func _badge(grid, character) -> int:
	for element in grid.get_children():
		if element.item != null and element.item.my_id == character.my_id:
			return Badge.tier_shown(element)
	return -1
