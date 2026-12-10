extends Reference
# A won run (RunData.apply_run_won, as the game calls it) records the tier for every player's
# character, and the game still records Danger 5. Not while brotato:together mirrors a run.

const Tiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")
const PUPPET := "brotato_together_puppet"
const OWN := "brotato_together_own_progress"

var _t: Node = null


func run(t: Node):
	_t = t
	var progress = t.progress()
	var first: String = t.character(0).my_id
	var second: String = t.character(1).my_id

	t.solo_run(0, Tiers.base_difficulty())
	RunData.apply_run_won()
	_t.check(progress.max_beaten(first, 0) == 0, "a D5 win is no tier")

	t.solo_run(0, Tiers.run_item(2))
	RunData.apply_run_won()
	_t.check(progress.max_beaten(first, 0) == 2, "a tier 2 win records tier 2")
	var info = ProgressData.get_character_difficulty_info(t.character(0).my_id_hash, 0)
	_t.check(info.max_difficulty_beaten.difficulty_value == 5, "the game records it as D5")
	_t.check(File.new().file_exists(progress.file_path()), "the record is saved")

	t.solo_run(0, Tiers.run_item(1))
	RunData.apply_run_won()
	_t.check(progress.max_beaten(first, 0) == 2, "a lower tier keeps the record")

	t.coop_run(2)
	for effect in Tiers.run_item(1).effects:
		effect.apply(0)
	RunData.current_difficulty = 5
	RunData.apply_run_won()
	_t.check(progress.max_beaten(second, 0) == 1, "co-op: every player's character")

	t.solo_run(1, Tiers.run_item(3))
	Engine.set_meta(PUPPET, true)
	RunData.beyond_record_win(3)
	_t.check(progress.max_beaten(second, 0) == 1, "nothing while mirroring the host's run")
	Engine.set_meta(OWN, true)
	RunData.beyond_record_win(3)
	_t.check(progress.max_beaten(second, 0) == 3, "the client's own progress from the host")
	Engine.remove_meta(OWN)
	Engine.remove_meta(PUPPET)
	yield(t.frames(1), "completed")
