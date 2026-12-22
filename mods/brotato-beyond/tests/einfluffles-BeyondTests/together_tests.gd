extends Reference
# Next to brotato:together (this process loads both): a client's copy of the difficulty selection
# finds the tiers by id, and a client records a won tier run only from the host's PROGRESS.

const TOGETHER_DIR := "res://mods-unpacked/einfluffles-BrotatoTogether/"
const Tiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")

var _t: Node = null


func run(t: Node):
	_t = t
	yield(t.get_tree(), "idle_frame")
	var together: Node = t.get_node_or_null(t.TOGETHER)
	t.check(together != null, "brotato:together is loaded (shards.txt: +brotato-together)")
	if together == null:
		return
	for tier in range(1, Tiers.COUNT + 1):
		var found = together.menu_puppet._find_item(Tiers.ID_PREFIX + str(tier))
		_t.check(found == Tiers.item_of(tier), "a client's grid finds tier %d" % tier)

	var progress = t.progress()
	var first: String = t.character(0).my_id
	var second: String = t.character(1).my_id
	var mirror = load(TOGETHER_DIR + "session/puppet.gd")
	t.coop_run(2)
	RunData.current_difficulty = 5
	for effect in Tiers.run_item(2).effects:
		effect.apply(0)
	mirror.set_active(true)
	RunData.apply_run_won()
	_t.check(progress.max_beaten(first, 0) == 0, "a mirrored run alone records nothing")
	together.progress_share.client_apply({"won": true, "stats": {}, "challenges": []})
	_t.check(
		progress.max_beaten(first, 0) == 2 and progress.max_beaten(second, 0) == 2,
		"the host's PROGRESS records tier 2 for both characters"
	)
	mirror.set_active(false)
	yield(t.frames(1), "completed")
