extends Reference
# The highest tier each character has beaten, per zone, in a file of its own next to the game's
# save of the current profile (<save dir>/beyond_v1_<profile>.json). The game's save is never
# written: without the mod, or after a game update, it stays as the game knows it.
#
# File: {"version": 1, "beaten": {character my_id: {zone id: tier}},
#        "selected": {character my_id: {zone id: tier}}} (the tier picked last, for the cursor).

const Tiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")
const VERSION := 1
const FILE_NAME := "/beyond_v1_%d.json"
const NODE_PATH := "/root/ModLoader/einfluffles-BrotatoBeyond"
const LOG_NAME := "einfluffles-BrotatoBeyond:Progress"
# brotato:together's flags (its session/puppet.gd): a client mirroring the host's run writes no
# progress of its own, except inside the host's PROGRESS message (own progress).
const PUPPET_META := "brotato_together_puppet"
const DLC_BORROW_META := "brotato_together_dlc_borrow"
const OWN_PROGRESS_META := "brotato_together_own_progress"

var save_dir_override := ""  # tests

var _path := ""
var _beaten := {}
var _selected := {}


# The mod's instance (mod_main.gd), null before the mod is ready.
static func shared():
	var tree = Engine.get_main_loop()
	var node = tree.root.get_node_or_null(NODE_PATH) if tree is SceneTree else null
	return node.progress if node != null else null


static func is_mirroring() -> bool:
	return Engine.has_meta(PUPPET_META) and Engine.get_meta(PUPPET_META)


static func may_write() -> bool:
	if DebugService.disable_saving:
		return false
	if is_mirroring() or Engine.has_meta(DLC_BORROW_META):
		return Engine.has_meta(OWN_PROGRESS_META)
	return true


func max_beaten(character_id: String, zone_id: int) -> int:
	_load()
	return _tier_in(_beaten, character_id, zone_id)


# The lowest over the zones, as the game colours a character for a random zone.
func max_beaten_every_zone(character_id: String) -> int:
	_load()
	var lowest := -1
	for zone_id in ZoneService.zones.size():
		var tier := _tier_in(_beaten, character_id, zone_id)
		lowest = tier if lowest == -1 else int(min(lowest, tier))
	return int(max(lowest, 0))


# True when the tier is higher than the character's record there.
func record(character_id: String, zone_id: int, tier: int) -> bool:
	_load()
	if tier <= _tier_in(_beaten, character_id, zone_id):
		return false
	_put_tier(_beaten, character_id, zone_id, tier)
	return true


func selected(character_id: String, zone_id: int) -> int:
	_load()
	return _tier_in(_selected, character_id, zone_id)


func set_selected(character_id: String, zone_id: int, tier: int) -> void:
	_load()
	_put_tier(_selected, character_id, zone_id, tier)


func save() -> void:
	_load()
	var file := File.new()
	var tmp := _path + ".tmp"
	if file.open(tmp, File.WRITE) != OK:
		ModLoaderLog.error("Cannot write %s" % tmp, LOG_NAME)
		return
	file.store_string(to_json({"version": VERSION, "beaten": _beaten, "selected": _selected}))
	file.close()
	var dir := Directory.new()
	if dir.rename(tmp, _path) != OK:
		ModLoaderLog.error("Cannot replace %s" % _path, LOG_NAME)


func file_path() -> String:
	return profile_path(ProgressData.current_profile_id)


func profile_path(profile_id: int) -> String:
	var dir: String = save_dir_override if save_dir_override != "" else ProgressData.SAVE_DIR
	return dir + FILE_NAME % profile_id


# The game reset a profile (ProgressData.reset_save_profile): its records go too.
func reset_profile(profile_id: int) -> void:
	var dir := Directory.new()
	if dir.file_exists(profile_path(profile_id)):
		dir.remove(profile_path(profile_id))
	_path = ""


# The game copied a profile (ProgressData.copy_save_profile): the records come along.
func copy_profile(from_id: int, to_id: int) -> void:
	var dir := Directory.new()
	if dir.file_exists(profile_path(from_id)):
		dir.copy(profile_path(from_id), profile_path(to_id))
	elif dir.file_exists(profile_path(to_id)):
		dir.remove(profile_path(to_id))
	_path = ""


# Reads the file again when the profile (or the save dir) changed since the last read.
func _load() -> void:
	var path := file_path()
	if path == _path:
		return
	_path = path
	_beaten = {}
	_selected = {}
	var file := File.new()
	if not file.file_exists(path) or file.open(path, File.READ) != OK:
		return
	var parsed = parse_json(file.get_as_text())
	file.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		ModLoaderLog.warning("%s is no JSON object: kept as .bad, starting empty" % path, LOG_NAME)
		Directory.new().copy(path, path + ".bad")
		return
	_beaten = _read_table(parsed.get("beaten"))
	_selected = _read_table(parsed.get("selected"))


static func _read_table(value) -> Dictionary:
	var table := {}
	if typeof(value) != TYPE_DICTIONARY:
		return table
	for character_id in value:
		var zones = value[character_id]
		if typeof(character_id) != TYPE_STRING or typeof(zones) != TYPE_DICTIONARY:
			continue
		for zone in zones:
			var tier = zones[zone]
			if typeof(zone) != TYPE_STRING or not zone.is_valid_integer():
				continue
			if typeof(tier) != TYPE_REAL and typeof(tier) != TYPE_INT:
				continue
			if not table.has(character_id):
				table[character_id] = {}
			table[character_id][zone] = int(clamp(tier, 0, Tiers.COUNT))
	return table


static func _tier_in(table: Dictionary, character_id: String, zone_id: int) -> int:
	return int(table.get(character_id, {}).get(str(zone_id), 0))


static func _put_tier(table: Dictionary, character_id: String, zone_id: int, tier: int) -> void:
	if not table.has(character_id):
		table[character_id] = {}
	table[character_id][str(zone_id)] = tier
