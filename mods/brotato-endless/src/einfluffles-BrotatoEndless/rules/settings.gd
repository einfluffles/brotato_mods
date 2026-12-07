extends Reference
# The four rules of brotato:endless++, each a switch. The run's switches live in RunData
# (extensions/singletons/run_data.gd) and travel with the run state: the save, and brotato:together
# to clients. This machine's choice (the panel's, remembered here; the Mod Loader config the first
# time) only goes into a run this machine starts.
# RunData's members are read through an untyped variable: the game's script does not declare them.

const Together := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/together.gd")

const MOD_ID := "einfluffles-BrotatoEndless"
const LOG_NAME := MOD_ID + ":Settings"
const IDS := ["harvesting", "piggy_bank", "drops", "crates_and_percent_damage"]
# Rule indices, in the order of IDS.
const HARVESTING := 0
const PIGGY_BANK := 1
const DROPS := 2
const CRATES_AND_PERCENT_DAMAGE := 3
# Display names, by rule (translations.csv).
const NAME_KEYS := [
	"BEN_RULE_HARVESTING", "BEN_RULE_PIGGY_BANK", "BEN_RULE_DROPS", "BEN_RULE_CRATES"
]
const TITLE_KEY := "BEN_TITLE"
const STATE_KEY := "einfluffles_endless_rules"
const LAST_RULES_PATH := "user://einfluffles-BrotatoEndless/last_rules.json"
const SHOP_SCENES := ["res://ui/menus/shop/shop.tscn", "res://ui/menus/shop/coop_shop.tscn"]


# Whether rule (HARVESTING, ...) acts now: its switch is on, the run is endless and the game's
# limit has started. pool: the shop pool's use, from wave 20; every other use after wave 20.
# Cheap and allocation-free, for hooks that run per enemy death.
static func is_active(rule: int, pool := false) -> bool:
	var run = RunData
	if not run.is_endless_run or not run.einfluffles_endless_on[rule]:
		return false
	var wave: int = (
		run.einfluffles_endless_real_wave
		if run.einfluffles_endless_swaps > 0
		else run.current_wave
	)
	return wave >= run.nb_of_waves if pool else wave > run.nb_of_waves


# The run's switch, whatever the wave.
static func is_on(rule: int) -> bool:
	var run = RunData
	return run.einfluffles_endless_on[rule]


# The run's rules by id.
static func run_rules() -> Dictionary:
	var run = RunData
	return rules_of(run.einfluffles_endless_on)


# What the panel shows: the run's rules once it has started, before that this machine's choice.
static func shown() -> Dictionary:
	var run = RunData
	return run_rules() if run.einfluffles_endless_started else chosen()


# The rule will act in this run (an endless run, its switch on), whatever the wave: the game's
# texts about the wave-20 limit then do not apply.
static func will_act(rule: int) -> bool:
	return RunData.is_endless_run and is_on(rule)


# Wave swaps (phase 3): RunData.current_wave reads nb_of_waves until the matching end_wave_swap.
# Nested swaps keep the first one's real wave, which is_active and real_wave go by. swap false:
# the real wave until the matching end, for a hook whose own rule is off inside another's swap.
static func begin_wave_swap(swap := true) -> void:
	var run = RunData
	var depth: int = run.einfluffles_endless_swaps
	if depth == 0:
		run.einfluffles_endless_real_wave = run.current_wave
	var bit := 1 << depth
	if swap:
		run.einfluffles_endless_swap_bits |= bit
	else:
		run.einfluffles_endless_swap_bits &= ~bit
	run.einfluffles_endless_swaps = depth + 1
	run.current_wave = run.nb_of_waves if swap else run.einfluffles_endless_real_wave


# Back to what the enclosing level had.
static func end_wave_swap() -> void:
	var run = RunData
	var depth: int = run.einfluffles_endless_swaps - 1
	if depth < 0:
		return
	run.einfluffles_endless_swaps = depth
	if depth > 0 and run.einfluffles_endless_swap_bits & (1 << (depth - 1)) != 0:
		run.current_wave = run.nb_of_waves
	else:
		run.current_wave = run.einfluffles_endless_real_wave


static func is_wave_swapped() -> bool:
	var run = RunData
	return run.einfluffles_endless_swaps > 0


static func real_wave() -> int:
	var run = RunData
	return run.einfluffles_endless_real_wave if run.einfluffles_endless_swaps > 0 else run.current_wave


# Player 1 only, before the run and in the wave-20 shop; never on a brotato:together client.
static func can_change(player := 0) -> bool:
	if player != 0 or Together.is_client():
		return false
	var run = RunData
	return not run.einfluffles_endless_started or is_wave_20_shop()


# The shop before wave 20, where the game offers endless.
static func is_wave_20_shop() -> bool:
	var tree = Engine.get_main_loop()
	var scene = tree.current_scene if tree is SceneTree else null
	return (
		scene != null
		and scene.filename in SHOP_SCENES
		and RunData.get_next_wave() == RunData.nb_of_waves
	)


# The panel's choice: remembered on this machine and the run's from now on. In the wave-20 shop
# a brotato:together host sends the run state again. False where can_change is.
static func set_rules(rules: Dictionary, player := 0) -> bool:
	if not can_change(player):
		return false
	var clean := normalized(rules)
	remember(clean)
	_write_run(clean)
	var run = RunData
	if run.einfluffles_endless_started:
		Together.refresh_run_state()
	return true


# A new run starts (its difficulty was picked): this machine's choice goes into it. A
# brotato:together client keeps what the host's run state brings.
static func on_run_start() -> void:
	var run = RunData
	run.einfluffles_endless_started = true
	if not Together.is_client():
		_write_run(chosen())


# This machine's choice: the remembered one, else the Mod Loader config, else the defaults.
static func chosen() -> Dictionary:
	var remembered = _read_remembered()
	return normalized(remembered if remembered != null else _config_data())


static func remember(rules: Dictionary) -> bool:
	var dir := Directory.new()
	var folder := LAST_RULES_PATH.get_base_dir()
	var file := File.new()
	if (
		(not dir.dir_exists(folder) and dir.make_dir_recursive(folder) != OK)
		or file.open(LAST_RULES_PATH, File.WRITE) != OK
	):
		ModLoaderLog.warning("Cannot write %s: the choice is not remembered" % LAST_RULES_PATH, LOG_NAME)
		return false
	file.store_string(JSON.print(normalized(rules)))
	file.close()
	return true


static func defaults() -> Dictionary:
	return normalized(null)


# Four bools from whatever a state or file holds: a missing or unreadable switch is on, a
# number counts as a bool (JSON turns ints into floats).
static func normalized(raw) -> Dictionary:
	var given: Dictionary = raw if typeof(raw) == TYPE_DICTIONARY else {}
	var rules := {}
	for id in IDS:
		rules[id] = _switch(given.get(id))
	return rules


# The switches by rule index, as RunData keeps them.
static func switches(raw) -> Array:
	var rules := normalized(raw)
	var on := []
	for id in IDS:
		on.append(rules[id])
	return on


static func rules_of(on: Array) -> Dictionary:
	var rules := {}
	for i in IDS.size():
		rules[IDS[i]] = on[i]
	return rules


static func _switch(value) -> bool:
	match typeof(value):
		TYPE_BOOL:
			return value
		TYPE_INT, TYPE_REAL:
			return value != 0
	return true


static func _write_run(rules: Dictionary) -> void:
	var run = RunData
	run.einfluffles_endless_on = switches(rules)


static func _read_remembered():
	var file := File.new()
	if not file.file_exists(LAST_RULES_PATH) or file.open(LAST_RULES_PATH, File.READ) != OK:
		return null
	var text := file.get_as_text()
	file.close()
	var parsed := JSON.parse(text)
	if parsed.error != OK or typeof(parsed.result) != TYPE_DICTIONARY:
		ModLoaderLog.warning("%s is unreadable: the config's rules instead" % LAST_RULES_PATH, LOG_NAME)
		return null
	return parsed.result


# What the Mod Loader chose (the profile's current_config), else the default config.
static func _config_data() -> Dictionary:
	var mod = ModLoaderStore.mod_data.get(MOD_ID) if ModLoaderStore != null else null
	if mod == null:
		return {}
	var config = mod.current_config
	if config == null:
		config = mod.configs.get("default")
	if config == null or not config.data is Dictionary:
		return {}
	return config.data
