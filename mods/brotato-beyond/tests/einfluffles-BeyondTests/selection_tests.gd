extends Reference
# The tiers in the game's difficulty selection: locked with the hint what unlocks them, unlocked
# by D5 or the tier before (one character is enough in co-op), the badge, starting a tier run, and
# the cursor on the tier picked last.

const Tiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")
const Badge := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/badge.gd")

var _t: Node = null


func run(t: Node):
	_t = t
	var progress = t.progress()
	var id: String = t.character(0).my_id

	t.solo_run(0)
	t.set_danger_beaten(0, 4)
	var scene = yield(_open(), "completed")
	var elements := _tiers(scene)
	_t.check(elements.size() == Tiers.COUNT, "the grid lists %d tiers" % elements.size())
	for tier in elements:
		var element = elements[tier]
		_t.check(element.is_special, "D4 beaten: tier %d is locked" % tier)
		_t.check(Badge.tier_shown(element) == 0, "a locked tier has no badge")
	if elements.has(1):
		scene._on_element_focused(elements[1], 0)
		var hint: String = scene._locked_panel1._description.text
		_t.check(
			Tiers.base_name_text() in hint and scene._locked_panel1.visible,
			"tier 1 tells what unlocks it: %s" % hint
		)
	if elements.has(2):
		scene._on_element_focused(elements[2], 0)
		var hint: String = scene._locked_panel1._description.text
		_t.check("Beyond I " in hint, "tier 2 tells what unlocks it: %s" % hint)

	t.set_danger_beaten(0, 5)
	scene = yield(_open(), "completed")
	elements = _tiers(scene)
	_t.check(str(_unlocked(elements)) == str([1]), "D5 beaten: tier 1 (%s)" % [_unlocked(elements)])
	if elements.has(1):
		_t.check(Badge.tier_shown(elements[1]) == 1, "tier 1 has its badge")
	progress.record(id, 0, 2)
	scene = yield(_open(), "completed")
	elements = _tiers(scene)
	_t.check(
		str(_unlocked(elements)) == str([1, 2, 3]),
		"tier 2 beaten: all (%s)" % [_unlocked(elements)]
	)
	for tier in elements:
		_t.check(Badge.tier_shown(elements[tier]) == tier, "tier %d has its badge" % tier)

	if elements.has(3):
		scene._on_element_pressed(elements[3], 0)
		_t.check(RunData.current_difficulty == 5, "tier 3 starts at difficulty 5")
		_t.check(Tiers.current_tier() == 3, "tier 3 starts a tier 3 run")
		_t.check(Tiers.tier_of_item(elements[3].item) == 3, "the element keeps its tier")
		_t.check(progress.selected(id, 0) == 3, "tier 3 is remembered for the cursor")
		var info = ProgressData.get_character_difficulty_info(t.character(0).my_id_hash, 0)
		_t.check(info.difficulty_selected_value == 5, "the game's own cursor is on D5")
		yield(_leave(), "completed")

	t.solo_run(0)
	scene = yield(_open(), "completed")
	yield(t.frames(2), "completed")
	var focused = scene.get_focus_owner()
	_t.check(
		focused != null and Tiers.tier_of_item(focused.item) == 3,
		"the cursor is on tier 3 again"
	)
	var base_element = null
	for element in scene._inventory1.get_children():
		if element.item == Tiers.base_difficulty() or (
			element.item != null and element.item.my_id == Tiers.base_difficulty().my_id
		):
			base_element = element
	if base_element != null:
		scene._on_element_pressed(base_element, 0)
		_t.check(Tiers.current_tier() == 0, "D5 starts a D5 run")
		_t.check(progress.selected(id, 0) == 0, "a game difficulty clears the tier cursor")
		yield(_leave(), "completed")

	t.solo_run(0)
	t.set_danger_beaten(0, 4)
	scene = yield(_open(), "completed")
	_t.check(
		str(_unlocked(_tiers(scene))) == str([]),
		"a tier record without the game's D5 unlocks nothing (%s)" % [_unlocked(_tiers(scene))]
	)
	t.set_danger_beaten(0, 5)
	Engine.set_meta("brotato_together_puppet", true)
	var listed := 0
	for hash_id in scene._get_unlocked_elements(0):
		for tier in range(1, Tiers.COUNT + 1):
			listed += 1 if hash_id == Tiers.item_of(tier).my_id_hash else 0
	Engine.remove_meta("brotato_together_puppet")
	_t.check(listed == 0, "a brotato:together client adds no tier of its own save")
	yield(_leave(), "completed")

	t.coop_run(2)
	t.set_danger_beaten(0, 3)
	t.set_danger_beaten(1, 5)
	scene = yield(_open(), "completed")
	elements = _tiers(scene)
	_t.check(1 in _unlocked(elements), "co-op: one player's character unlocks tier 1")

	t.solo_run(1)
	t.set_danger_beaten(1, 0)
	DebugService.unlock_all_difficulties = true
	scene = yield(_open(), "completed")
	_t.check(str(_unlocked(_tiers(scene))) == str([1, 2, 3]), "the debug option unlocks every tier")
	DebugService.unlock_all_difficulties = false
	yield(_leave(), "completed")


# Out of a started run (main.tscn) or a menu, before the next RunData.reset.
func _leave():
	_t.get_tree().change_scene(MenuData.title_screen_scene)
	yield(_t.frames(3), "completed")


func _open():
	_t.get_tree().change_scene(MenuData.difficulty_selection_scene)
	yield(_t.frames(3), "completed")
	return _t.get_tree().current_scene


# tier -> its element in the first grid.
func _tiers(scene) -> Dictionary:
	var found := {}
	for element in scene._inventory1.get_children():
		var tier := Tiers.tier_of_item(element.item)
		if tier > 0:
			found[tier] = element
	return found


func _unlocked(elements: Dictionary) -> Array:
	var unlocked := []
	for tier in range(1, Tiers.COUNT + 1):
		if elements.has(tier) and not elements[tier].is_special:
			unlocked.append(tier)
	return unlocked
