extends Reference
# The run of the run state suites (run_oracle and the run state suites after it): the test mod's
# two-player co-op run (coop_run) with both DLCs made available (the replay's replay_dlcs.gd) and
# the entries that make an item differ from its resource:
#   p0: a cursed item (abyssal_terrors' curse_item), a mutated item (an effect moved to
#       mutation_removed_effects, as primal_dread's mutant_item does), a pistol with
#       dmg_dealt_last_wave, a DLC weapon
#   p1: another mod's item whose resource adds a field to what it serializes
#       (fixtures/foreign_item.gd; in the base game's item set, so that ItemService.items has it as
#       a mod's extension of _rebuild_items gives it its items), DLC items
#   a DLC background, and gold for the shop
# setup() builds it in RunData; teardown() takes the foreign item out and gives the DLCs back.

const ReplayDlcs := preload("res://mods-unpacked/einfluffles-RunStateReplay/replay_dlcs.gd")
const ForeignItem := preload(
	"res://mods-unpacked/einfluffles-TogetherTests/fixtures/foreign_item.gd"
)
const FOREIGN_ID := "item_bt_foreign_fixture"
const FOREIGN_CHARGE := 7  # the run's item; the registered resource has 0
const WEAPON_DAMAGE := 4321
const CURSE_DLC := "abyssal_terrors"
const CURSE_MODIFIER := 0.5
const DLC_ITEMS := 3  # per DLC, for p1
const GOLD := 500  # each, for the shop's buys and paid rerolls

var dlcs := {}  # ReplayDlcs.own_all()'s stash; its ids: the DLCs this game did not own
var entries := {}  # what setup() made: "cursed", "mutant", "weapon", "foreign" -> my_id
var _foreign = null  # the registered resource


func setup(t: Node) -> void:
	dlcs = ReplayDlcs.own_all()
	t.coop_run(3)
	_foreign = _new_foreign(0)
	ItemService.base_game_item_set.items.append(_foreign)
	ItemService.invalidate_items_cache()
	var cursed = ItemService.get_dlc_data_by_id(CURSE_DLC).curse_item(
		_base_item(1, []), 0, true, CURSE_MODIFIER
	)
	RunData.add_item(cursed, 0)
	var base = _base_item(2, [cursed.my_id])
	var mutant = base.duplicate()
	var effects := []
	for effect in base.effects:
		effects.append(effect.duplicate())
	mutant.mutation_removed_effects = [effects.pop_back()]
	mutant.effects = effects
	mutant.is_mutant = true
	RunData.add_item(mutant, 0)
	var weapon: WeaponData = RunData.players_data[0].weapons.back()
	weapon.dmg_dealt_last_wave = WEAPON_DAMAGE
	RunData.add_item(_new_foreign(FOREIGN_CHARGE), 1)
	var dlc_weapon = null
	for update in _dlc_updates():
		if dlc_weapon == null and not update.item_set.weapons.empty():
			dlc_weapon = update.item_set.weapons[0]
		for i in int(min(DLC_ITEMS, update.item_set.items.size())):
			RunData.add_item(update.item_set.items[i], 1)
		RunData.current_background = update.dlc_data.backgrounds[0]
	if dlc_weapon != null:
		RunData.add_weapon(dlc_weapon, 0)
	for p in RunData.get_player_count():
		RunData.add_gold(GOLD, p)
	entries = {
		"cursed": cursed.my_id if cursed.is_cursed else "",
		"mutant": mutant.my_id,
		"weapon": weapon.my_id,
		"foreign": FOREIGN_ID,
		"dlc_weapon": dlc_weapon.my_id if dlc_weapon != null else "",
	}


func teardown() -> void:
	ItemService.base_game_item_set.items.erase(_foreign)
	ItemService.invalidate_items_cache()
	_foreign = null
	ReplayDlcs.restore(dlcs)
	RunData.reset()


static func _dlc_updates() -> Array:
	var updates := []
	for update in ItemService.update_data_list:
		if update != null and update.update_type == UpdateData.UpdateType.DLC:
			updates.append(update)
	return updates


# A plain item with at least min_effects effects, none of not_ids (the lowest tier first).
static func _base_item(min_effects: int, not_ids: Array):
	for tier in 4:
		for item in ItemService.items:
			if item.tier != tier or item.my_id in not_ids or item.effects.size() < min_effects:
				continue
			if ItemService.can_item_be_cursed(item) and item.max_nb != 1 and not item is ForeignItem:
				return item
	return null


static func _new_foreign(charge: int):
	var item = ForeignItem.new()
	var like = ItemService.items[0]
	item.my_id = FOREIGN_ID
	item.my_id_hash = Keys.generate_hash(FOREIGN_ID)
	item.name = "Foreign Fixture"
	item.icon = like.icon
	item.tier = 0
	item.value = 10
	item.effects = []
	item.tags = []
	item.item_appearances = []
	item.unlocked_by_default = false  # out of the shop's pools
	item.charge = charge
	return item
