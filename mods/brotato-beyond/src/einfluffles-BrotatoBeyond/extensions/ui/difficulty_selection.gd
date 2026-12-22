extends "res://ui/menus/run/difficulty_selection/difficulty_selection.gd"
# The tiers in the game's difficulty grid, after Danger 5 and Nightmare: each with Danger 5's icon
# and its badge, unlocked for a character that beat Danger 5 (tier 1) or the tier before, in this
# zone (every tier also needs the game's Danger 5 record). As the game does for its difficulties,
# one player's character is enough in co-op.

const BeyondTiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")
const BeyondProgress := preload(
	"res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/progress.gd"
)
const BeyondBadge := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/badge.gd")
const BEYOND_UNLOCK_KEY := "BYD_UNLOCK"

var _beyond_badges_queued := false


func _ready() -> void:
	for inventory in _get_inventories():
		inventory.connect("elements_changed", self, "_beyond_queue_badges")
	beyond_show_badges()
	_beyond_focus_selected()


# Also after brotato:together builds a client's grid again (set_elements without this screen).
func beyond_show_badges() -> void:
	_beyond_badges_queued = false
	for inventory in _get_inventories():
		for element in inventory.get_children():
			var tier := BeyondTiers.tier_of_item(element.item)
			BeyondBadge.show_tier(element, tier if not element.is_special else 0)


func _beyond_queue_badges() -> void:
	if not _beyond_badges_queued:
		_beyond_badges_queued = true
		call_deferred("beyond_show_badges")


func _get_unlocked_elements(player_index: int) -> Array:
	var unlocked: Array = ._get_unlocked_elements(player_index)
	if BeyondProgress.is_mirroring():
		return unlocked  # a brotato:together client shows the host's list
	for tier in range(1, BeyondTiers.COUNT + 1):
		var item = BeyondTiers.item_of(tier)
		if item != null and not item.my_id_hash in unlocked and beyond_is_unlocked(tier):
			unlocked.push_back(item.my_id_hash)
	return unlocked


func beyond_is_unlocked(tier: int) -> bool:
	if DebugService.unlock_all_difficulties:
		return true
	var progress = BeyondProgress.shared()
	for player_data in RunData.players_data:
		var character = player_data.current_character
		if character == null:
			continue
		var info = ProgressData.get_character_difficulty_info(
			character.my_id_hash, RunData.current_zone
		)
		if info.max_difficulty_beaten.difficulty_value < BeyondTiers.BASE_DIFFICULTY:
			continue
		if tier == 1:
			return true
		if progress != null and progress.max_beaten(character.my_id, RunData.current_zone) >= tier - 1:
			return true
	return false


func _on_element_pressed(element, inventory_player_index: int) -> void:
	var was_selected := difficulty_selected
	var tier := BeyondTiers.tier_of_item(element.item) if not element.is_special else 0
	if tier == 0 or was_selected:
		._on_element_pressed(element, inventory_player_index)
	else:
		var item = element.item
		element.item = BeyondTiers.run_item(tier)
		._on_element_pressed(element, inventory_player_index)
		element.item = item
	if difficulty_selected and not was_selected and not RunData.is_coop_run:
		_beyond_remember(tier)


func _on_element_focused(
	element, inventory_player_index: int, display_panel_data: bool = true
) -> void:
	._on_element_focused(element, inventory_player_index, display_panel_data)
	var tier := BeyondTiers.tier_of_item(element.item)
	if tier == 0 or not _locked_panel1.visible:
		return
	var needed := BeyondTiers.base_name_text() if tier == 1 else BeyondTiers.name_text(tier - 1)
	_locked_panel1.set_description(Text.text(BEYOND_UNLOCK_KEY, [needed]))


func _beyond_remember(tier: int) -> void:
	var progress = BeyondProgress.shared()
	var character = RunData.get_player_character(0)
	if progress == null or character == null or not BeyondProgress.may_write():
		return
	if progress.selected(character.my_id, RunData.current_zone) == tier:
		return
	progress.set_selected(character.my_id, RunData.current_zone, tier)
	progress.save()


# The game puts the cursor on the difficulty picked last (by value); a tier is picked at value 5.
func _beyond_focus_selected() -> void:
	if RunData.is_coop_run or RunData.players_data.empty():
		return
	var progress = BeyondProgress.shared()
	var character = RunData.get_player_character(0)
	if progress == null or character == null:
		return
	var tier: int = progress.selected(character.my_id, RunData.current_zone)
	var info = ProgressData.get_character_difficulty_info(
		character.my_id_hash, RunData.current_zone
	)
	if tier == 0 or info.difficulty_selected_value != BeyondTiers.BASE_DIFFICULTY:
		return
	# After the game's focus, which goes through Utils.focus_player_control too.
	for element in _inventory1.get_children():
		if BeyondTiers.tier_of_item(element.item) == tier and not element.is_special:
			Utils.call_deferred("focus_player_control", element, 0)
			return
