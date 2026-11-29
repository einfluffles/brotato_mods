extends Reference
# The Ammosaurus pet copies its owner's best weapon in update_data(), which only the host's
# EntitySpawner runs, so a client's puppet had an empty WeaponHolder. The weapon travels in the
# type key, "<scene>#petweapon:<player>:<tier>:<cursed 0|1>:<weapon_id>", and the client equips
# the same weapon like Ammosaurus._equip does. Its aim and recoil are pose values (sync/pose.gd);
# its shots and sounds are the host's, mirrored like every projectile.

const TAG := "petweapon"
const META := "brotato_together_pet_weapon"
const MAX_PLAYERS := 4
const MAX_TIER := 10


static func tag(pet: Node) -> String:
	var weapon: Node = pet._weapon
	return "%s:%d:%d:%d:%s" % [
		TAG, int(pet.player_index), weapon.tier, 1 if weapon.is_cursed else 0, weapon.weapon_id
	]


static func is_tag(tag: String) -> bool:
	return tag.begins_with(TAG + ":")


# {tag, player, tier, cursed, weapon_id}, or null when the tag is malformed.
static func parse_tag(tag: String):
	var parts := tag.split(":")
	if parts.size() != 5 or parts[0] != TAG:
		return null
	for k in range(1, 4):
		if not parts[k].is_valid_integer():
			return null
	var player := int(parts[1])
	var tier := int(parts[2])
	var cursed := int(parts[3])
	if player < 0 or player >= MAX_PLAYERS or tier < 0 or tier > MAX_TIER or not cursed in [0, 1]:
		return null
	var weapon_id: String = parts[4]
	if not _is_id(weapon_id):
		return null
	return {
		"tag": tag, "player": player, "tier": tier, "cursed": cursed == 1, "weapon_id": weapon_id
	}


static func _is_id(text: String) -> bool:
	if text.empty() or text.length() > 64:
		return false
	for i in text.length():
		var c := text.ord_at(i)
		var lower := c >= 97 and c <= 122  # a-z
		var digit := c >= 48 and c <= 57
		if not (lower or digit or c == 95):  # _
			return false
	return true


# Client, for every new puppet with its type's data (the tag), before the puppet is puppetized
# (that also stops the new weapon's physics). A pooled puppet that holds this weapon already
# keeps it. Other data, a malformed tag or an owner this run doesn't have leaves the pet without
# a weapon (WeaponService would read past RunData's players), also a pooled one that held one.
static func start(pet: Node, tag) -> void:
	if not pet is Ammosaurus:
		return
	var spec = parse_tag(tag) if tag is String else null
	if spec != null and spec.player >= RunData.get_player_count():
		spec = null
	if spec != null:
		# Weapon._ready takes player_index from its grandparent: -1 would read the last player's
		# stats.
		_set_owner(pet, spec.player)
	var held: String = pet.get_meta(META) if pet.has_meta(META) else ""
	if spec != null and held == tag and is_instance_valid(pet._weapon):
		return
	if is_instance_valid(pet._weapon):
		var old: Node = pet._weapon
		if old.get_parent() != null:
			old.get_parent().remove_child(old)
		old.queue_free()
	pet._weapon = null
	pet.set_meta(META, "")
	if spec == null:
		return
	var data = find_weapon(spec.weapon_id, spec.tier)
	if data == null:
		data = pet.default_weapon_data
	if data == null:
		return
	if spec.cursed:
		data = data.duplicate()  # the stats a curse boosts are the host's business
		data.is_cursed = true
	pet._equip(data)
	pet.set_meta(META, spec.tag)


# Pet._ready drew the highlight in the colour of the puppet's player_index (-1: the last slot's);
# Pet.update_highlight only removes the owner's, so the option could no longer turn it off. A
# pooled pet comes back without outlines (Entity.free_entity) and gets the owner's again.
static func _set_owner(pet: Node, player: int) -> void:
	var drawn: Color = (
		CoopService.get_player_color(pet.player_index)
		if RunData.is_coop_run
		else Utils.HIGHLIGHT_COLOR
	)
	drawn.a = 0.5
	if pet.player_index != player and pet.has_outline(drawn):
		pet.remove_outline(drawn)
	pet.player_index = player
	pet.update_highlight()


static func find_weapon(weapon_id: String, tier: int):
	for data in ItemService.weapons:
		if data.weapon_id == weapon_id and data.tier == tier:
			return data
	return null
