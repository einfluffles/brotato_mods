extends Reference
# rules/settings.gd: the rule ids and their texts.

const Settings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")

var _t: Node = null


func run(t: Node):
	_t = t
	yield(t.get_tree(), "idle_frame")
	_t.check(
		Settings.IDS == ["harvesting", "piggy_bank", "drops", "crates_and_percent_damage"],
		"the four rule ids"
	)
	for key in Settings.NAME_KEYS + [Settings.TITLE_KEY]:
		_t.check(tr(key) != key, "%s has a text (%s)" % [key, tr(key)])
