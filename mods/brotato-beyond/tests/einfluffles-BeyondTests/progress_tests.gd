extends Reference
# The mod's own progress file: records, the lowest over zones, the cursor's tier, reading it back
# in a new instance, a broken file, and who may write while brotato:together mirrors a run.

const Progress := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/progress.gd")
const PUPPET := "brotato_together_puppet"
const BORROW := "brotato_together_dlc_borrow"
const OWN := "brotato_together_own_progress"

var _t: Node = null


func run(t: Node):
	_t = t
	var progress = t.progress()
	var id: String = t.character(0).my_id
	_t.check(progress.max_beaten(id, 0) == 0, "nothing beaten at first")
	_t.check(progress.record(id, 0, 2), "a first record")
	_t.check(not progress.record(id, 0, 1), "a lower tier is no record")
	_t.check(progress.record(id, 0, 3), "a higher tier is")
	_t.check(progress.max_beaten(id, 0) == 3, "the record is the highest")
	_t.check(progress.max_beaten(id, 1) == 0, "per zone")
	var zones: int = ZoneService.zones.size()
	_t.check(
		progress.max_beaten_every_zone(id) == (3 if zones == 1 else 0),
		"every zone: the lowest (%d zones)" % zones
	)
	for zone in zones:
		progress.record(id, zone, 1 if zone > 0 else 3)
	_t.check(progress.max_beaten_every_zone(id) == (3 if zones == 1 else 1), "every zone again")
	progress.set_selected(id, 0, 2)
	progress.save()
	_t.check(File.new().file_exists(progress.file_path()), "saved: %s" % progress.file_path())
	_t.check(
		progress.file_path().ends_with("/beyond_v1_%d.json" % ProgressData.current_profile_id),
		"one file per profile"
	)

	var again = Progress.new()
	again.save_dir_override = t.SAVE_DIR
	_t.check(again.max_beaten(id, 0) == 3, "read back: the record")
	_t.check(again.selected(id, 0) == 2, "read back: the tier picked last")
	_t.check(again.max_beaten(t.character(1).my_id, 0) == 0, "read back: others have none")

	var file := File.new()
	file.open(progress.file_path(), File.WRITE)
	file.store_string("{\"beaten\": {\"x\": {\"0\": \"high\", \"zone\": 2}}, \"selected\": 7")
	file.close()
	var broken = Progress.new()
	broken.save_dir_override = t.SAVE_DIR
	_t.check(broken.max_beaten("x", 0) == 0, "a broken file reads as empty")
	file.open(progress.file_path(), File.WRITE)
	file.store_string("{\"beaten\": {\"x\": {\"0\": \"high\", \"1\": 2}}, \"selected\": 7}")
	file.close()
	var partly = Progress.new()
	partly.save_dir_override = t.SAVE_DIR
	_t.check(
		partly.max_beaten("x", 0) == 0 and partly.max_beaten("x", 1) == 2,
		"a bad value is skipped, the good ones read"
	)
	_t.check(partly.selected("x", 0) == 0, "a bad table reads as empty")

	file.open(progress.file_path(), File.WRITE)
	file.store_string("{\"beaten\": {\"x\": {\"0\": 99, \"1\": -4}}}")
	file.close()
	var clamped = Progress.new()
	clamped.save_dir_override = t.SAVE_DIR
	_t.check(
		clamped.max_beaten("x", 0) == 3 and clamped.max_beaten("x", 1) == 0,
		"values outside the tiers are clamped"
	)
	file.open(progress.file_path(), File.WRITE)
	file.store_string("not json")
	file.close()
	var kept = Progress.new()
	kept.save_dir_override = t.SAVE_DIR
	_t.check(kept.max_beaten("x", 0) == 0, "an unreadable file reads as empty")
	_t.check(File.new().file_exists(progress.file_path() + ".bad"), "and is kept as .bad")

	var profiles = Progress.new()
	profiles.save_dir_override = t.SAVE_DIR
	profiles.record("y", 0, 2)
	profiles.save()
	var current: int = ProgressData.current_profile_id
	var other := current + 1
	profiles.copy_profile(current, other)
	_t.check(File.new().file_exists(profiles.profile_path(other)), "a copied profile has the file")
	profiles.reset_profile(current)
	_t.check(not File.new().file_exists(profiles.file_path()), "a reset profile loses it")
	_t.check(profiles.max_beaten("y", 0) == 0, "and its records in memory")
	profiles.reset_profile(other)

	_t.check(Progress.may_write(), "writes outside brotato:together")
	Engine.set_meta(PUPPET, true)
	_t.check(not Progress.may_write(), "no write while mirroring the host's run")
	Engine.set_meta(OWN, true)
	_t.check(Progress.may_write(), "writes the client's own progress from the host's run")
	Engine.remove_meta(OWN)
	Engine.remove_meta(PUPPET)
	Engine.set_meta(BORROW, {})
	_t.check(not Progress.may_write(), "no write with the host's DLC borrowed")
	Engine.remove_meta(BORROW)
	yield(t.frames(1), "completed")
