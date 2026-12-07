extends Reference
# Rules drops and crates_and_percent_damage in a real main.tscn (paused; the hooks are called
# directly): the chances the game rolls, recorded by the test mod's Utils extension, at waves 19,
# 20, 21, 35 and 60 with each rule on and off; crates of always-drop units; the health-% divisor of
# new and pooled enemies; the charm chance. Then a run that is not endless, and the hooks' cost.

const Settings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const MAIN := "res://main.tscn"
const TITLE := "res://ui/menus/title_screen/title_screen.tscn"
const ENEMY := "res://entities/units/enemies/crash_zone/basic/baby_alien/baby_alien.tscn"
const LOOTER := "res://entities/units/enemies/crash_zone/basic/looter/looter.tscn"
const ELITE := "res://entities/units/enemies/crash_zone/elites/butcher/butcher.tscn"
const BOSS := "res://entities/units/enemies/crash_zone/bosses/predator/predator.tscn"
const TREE := "res://entities/units/neutral/tree.tscn"
const CHARM_EXTENSION := (
	"res://mods-unpacked/einfluffles-BrotatoEndless/extensions/effect_behaviors/"
	+ "charm_enemy_effect_behavior.gd"
)
const MAIN_SCRIPT := "res://main.gd"
const CHARM_SCRIPT := "res://effect_behaviors/enemies/charm_enemy_effect_behavior.gd"
const LOOT_EXTENSION := "res://mods-unpacked/einfluffles-BrotatoEndless/extensions/main_loot.gd"
const WAVES := [19, 20, 21, 35, 60]
const DROPS_ONLY := [true, true, true, false]
const CRATES_ONLY := [true, true, false, true]
const ALL_ON := [true, true, true, true]
const ALL_OFF := [false, false, false, false]
const CHARM_VALUE := 10  # % of the hitbox's charm effect
const EVOLVED_CHARM := 20  # % of the player's evolved charm effect
const PERF_CALLS := 20000
const PERF_SAMPLES := 5
const MAX_OVERHEAD_USEC := 5.0  # per call of an inactive hook; loose, other shards run alongside

var _t: Node = null
var _main = null
var _utils = Utils  # its loot-suite members are not in the game's script
var _run = RunData
var _wave := 0  # the wave _set_run set
var _last_crate := 0  # _crate_of's


func run(t: Node):
	_t = t
	var tree: SceneTree = t.get_tree()
	yield(tree, "idle_frame")
	t.run_of(1)
	tree.change_scene(MAIN)
	yield(t.frames(3), "completed")
	_main = tree.current_scene
	tree.paused = true
	_t.check(_main != null and _main.filename == MAIN, "main.tscn is up")
	if _main == null or _main.filename != MAIN:
		return
	_main._items_spawned_this_wave = 0
	_extensions_apply()
	_swap_levels()
	_materials()
	_consumables()
	yield(_crates(), "completed")
	_mutation_fruit()
	_divisor()
	_charm()
	_not_endless()
	_perf()
	_stop()
	tree.paused = false
	_run.is_endless_run = false
	RunData.reset()
	tree.change_scene(TITLE)
	yield(t.frames(3), "completed")


func _extensions_apply() -> void:
	_t.check(_has_extension(_main.get_script(), LOOT_EXTENSION), "main.gd's extension applies")
	var behavior: Node = _charm_data().scene.instance()
	_t.check(
		_has_extension(behavior.get_script(), CHARM_EXTENSION),
		"the charm behaviour's extension applies, although EffectBehaviorService loads its scene"
	)
	behavior.free()


func _swap_levels() -> void:
	_set_run(true, ALL_ON, 35)
	Settings.begin_wave_swap()
	var outer := RunData.current_wave
	Settings.begin_wave_swap(false)
	var inner := RunData.current_wave
	var inner_active := Settings.is_active(Settings.DROPS)
	Settings.begin_wave_swap()
	var innermost := RunData.current_wave
	Settings.end_wave_swap()
	var back_inner := RunData.current_wave
	Settings.end_wave_swap()
	var back_outer := RunData.current_wave
	Settings.end_wave_swap()
	_t.check(
		[outer, inner, innermost, back_inner, back_outer, RunData.current_wave]
		== [20, 35, 20, 35, 20, 35],
		"a real-wave level inside a swap, and a swap inside it: each end goes back one level"
	)
	_t.check(inner_active and not Settings.is_wave_swapped(), "is_active by the real wave; all ended")


# spawn_loot: an enemy's last roll is the material roll.
func _materials() -> void:
	var enemy = _spawn(ENEMY, EntityType.ENEMY)
	for horde in [false, true]:
		_main._is_horde_wave = horde
		for on in [false, true]:
			var got := []
			var expected := []
			for wave in WAVES:
				_set_run(true, DROPS_ONLY if on else ALL_OFF, wave)
				var rolls := _loot(enemy)
				got.append(rolls.back())
				expected.append(_material_chance(20 if on and wave > 20 else wave, horde))
			_t.check(
				_same(got, expected),
				"material chance, drops %s%s: %s" % ["on" if on else "off", ", horde" if horde else "", got]
			)
	_main._is_horde_wave = false


func _consumables() -> void:
	var units := {"enemy": _spawn(ENEMY, EntityType.ENEMY), "tree": _spawn(TREE, EntityType.NEUTRAL)}
	for label in units:
		for on in [false, true]:
			var got := []
			var expected := []
			for wave in WAVES:
				_set_run(true, DROPS_ONLY if on else ALL_OFF, wave)
				got.append(_loot(units[label])[0])
				expected.append(_consumable_chance(units[label], wave, on))
			_t.check(
				_same(got, expected),
				"consumable chance of a %s, drops %s: %s" % [label, "on" if on else "off", got]
			)
	# The crates rule alone leaves a normal enemy's chance alone.
	_set_run(true, CRATES_ONLY, 35)
	var chance: float = _loot(units.enemy)[0]
	_t.check(
		is_equal_approx(chance, _consumable_chance(units.enemy, 35, false)),
		"crates_and_percent_damage alone: a normal enemy's chance still divided"
	)


# Always-drop units after a crate this wave: the item chance is 1 up to wave 20 (or with the rule),
# else halved. The other rule's swap from spawn_loot (drops on, crates off) must not reach them.
func _crates():
	var units := {
		"elite": _spawn(ELITE, EntityType.BOSS),
		"boss": _spawn(BOSS, EntityType.BOSS),
		"looter": _spawn(LOOTER, EntityType.ENEMY),
	}
	for label in units:
		var unit = units[label]
		_t.check(unit.stats.always_drop_consumables, "the %s always drops" % label)
		for switches in [ALL_OFF, CRATES_ONLY, DROPS_ONLY]:
			var on: bool = switches[Settings.CRATES_AND_PERCENT_DAMAGE]
			var got := []
			var expected := []
			for wave in WAVES:
				_set_run(true, switches, wave)
				_main._items_spawned_this_wave = 1
				got.append(_loot(unit)[1])
				expected.append(_item_chance(unit, 20 if on and wave > 20 else wave))
			_t.check(
				_same(got, expected),
				"item chance of the %s, switches %s: %s" % [label, switches, got]
			)
	for label in ["elite", "boss"]:
		for switches in [ALL_OFF, CRATES_ONLY, DROPS_ONLY]:
			var on: bool = switches[Settings.CRATES_AND_PERCENT_DAMAGE]
			var got := []
			var expected := []
			for wave in WAVES:
				_set_run(true, switches, wave)
				yield(_crate_of(units[label]), "completed")
				got.append(_last_crate == Keys.consumable_legendary_item_box_hash)
				expected.append(wave <= 20 or on)
			_t.check(
				got == expected,
				"the %s's crate is legendary, switches %s: %s" % [label, switches, got]
			)
	_set_run(true, ALL_ON, 60)
	yield(_crate_of(units.looter), "completed")
	_t.check(_last_crate == Keys.consumable_item_box_hash, "a looter's crate is a regular one")
	_main._items_spawned_this_wave = 0


func _mutation_fruit() -> void:
	var dlc = ItemService.get_dlc_data_by_id("primal_dread")
	_t.check(dlc != null, "DLC2 data reachable without owning it")
	if dlc == null:
		return
	var saved_stats: Array = ProgressData.active_dlc_stats.duplicate()
	var items: Array = RunData.players_data[0].items
	var added := 0
	for item in ItemService.items:
		if added < dlc.mutation_fruit_min_items and ItemService.can_item_be_mutated(item):
			items.append(item)
			added += 1
	if not ProgressData.active_dlc_stats.has("evolution"):
		ProgressData.active_dlc_stats.append("evolution")
	var enemy = _spawn(ENEMY, EntityType.ENEMY)
	enemy._is_mutant = true
	for on in [false, true]:
		var got := []
		var expected := []
		for wave in WAVES:
			_set_run(true, DROPS_ONLY if on else ALL_OFF, wave)
			RunData.mutation_fruit_misses = 0
			RunData.mutation_fruits_dropped_this_wave = 0
			var rolls := _loot(enemy)
			got.append(rolls[rolls.size() - 2])  # before the material roll
			RunData.current_wave = 20 if on and wave > 20 else wave
			expected.append(
				min(1.0, dlc.get_mutation_fruit_base_chance() * DebugService.evolution_consumables_drop_mult)
			)
		_t.check(
			_same(got, expected), "mutation fruit chance, drops %s: %s" % ["on" if on else "off", got]
		)
	enemy._is_mutant = false
	RunData.mutation_fruit_misses = 0
	for _i in added:
		items.pop_back()
	ProgressData.active_dlc_stats = saved_stats


func _divisor() -> void:
	for on in [false, true]:
		var fresh := []
		var pooled := []
		var expected := []
		var reused := true
		for wave in WAVES + [40]:
			_set_run(true, CRATES_ONLY if on else ALL_OFF, wave)
			var enemy = _spawn(ENEMY, EntityType.ENEMY, true)
			fresh.append(enemy._health_bonus_endless_divisor)
			enemy.despawn()  # pooled, as at the end of its death animation
			var again = _spawn(ENEMY, EntityType.ENEMY)
			reused = reused and again == enemy
			pooled.append(again._health_bonus_endless_divisor)
			expected.append(1.0 if on else max(1.0, RunData.get_endless_factor() * 0.2))
		_t.check(reused, "the second spawn is the pooled enemy")
		_t.check(
			_same(fresh, expected) and _same(pooled, expected),
			"health-%% divisor, crates %s, new %s, pooled %s" % ["on" if on else "off", fresh, pooled]
		)


func _charm() -> void:
	var player = _main._players[0]
	var hitbox := Hitbox.new()
	hitbox.from = player
	var effect := DoubleValueEffect.new()
	effect.custom_key_hash = Keys.charm_on_hit_hash
	effect.value = CHARM_VALUE
	effect.value2 = 100
	hitbox.effects = [effect]
	var evolved: Array = RunData.get_player_effects(0)[Keys.charm_evolved_on_hit_hash]
	evolved.append([EVOLVED_CHARM])
	var enemy = _spawn(ENEMY, EntityType.ENEMY)
	var behavior = _charm_of(enemy)
	for on in [false, true]:
		var hurt := []
		var taken := []
		var expected_hurt := []
		var expected_taken := []
		var hits_normal := true
		for wave in WAVES:
			_set_run(true, CRATES_ONLY if on else ALL_OFF, wave)
			var divisor: float = 1.0 if on else max(1.0, RunData.get_endless_factor() / 2.0)
			enemy.current_stats.health = enemy.max_stats.health - 1
			_record()
			behavior.on_hurt(hitbox)
			hurt.append(_stop().back())
			enemy.current_stats.health = 0
			enemy._is_mutant = true
			_record()
			var hit_type: int = behavior.on_taken_damage(TakeDamageArgs.new(0))
			taken.append(_stop().back())
			hits_normal = hits_normal and hit_type == HitType.NORMAL
			enemy._is_mutant = false
			expected_hurt.append(CHARM_VALUE / 100.0 / divisor)
			expected_taken.append(EVOLVED_CHARM / 100.0 / divisor)
		var label := "crates on" if on else "crates off"
		_t.check(_same(hurt, expected_hurt), "charm chance on a hit, %s: %s" % [label, hurt])
		_t.check(_same(taken, expected_taken), "evolved charm chance, %s: %s" % [label, taken])
		_t.check(hits_normal, "on_taken_damage's hit type comes through")
	enemy.current_stats.health = enemy.max_stats.health

	# A charm from a swapped roll rescales the enemy's damage with the real wave.
	_set_run(true, CRATES_ONLY, 60)
	var rolled = _spawn(ENEMY, EntityType.ENEMY)
	var rolled_behavior = _charm_of(rolled)
	rolled.current_stats.health = rolled.max_stats.health - 1
	_record(true)
	rolled_behavior.on_hurt(hitbox)
	_stop()
	var direct = _spawn(ENEMY, EntityType.ENEMY)
	_charm_of(direct).charm(0)
	_t.check(
		rolled_behavior.charmed and RunData.current_wave == 60,
		"a successful roll charms, the wave is back"
	)
	_t.check(
		rolled.current_stats.damage == direct.current_stats.damage,
		"the charmed enemy's damage is the real wave's (%d / %d)" % [
			rolled.current_stats.damage, direct.current_stats.damage
		]
	)
	evolved.pop_back()
	hitbox.free()


# Every switch on, not endless: the game's own numbers.
func _not_endless() -> void:
	var enemy = _spawn(ENEMY, EntityType.ENEMY)
	var elite = _spawn(ELITE, EntityType.BOSS)
	var unchanged := true
	for wave in WAVES:
		_set_run(false, ALL_ON, wave)
		var rolls := _loot(enemy)
		unchanged = (
			unchanged
			and is_equal_approx(rolls.back(), _material_chance(wave, false))
			and is_equal_approx(rolls[0], _consumable_chance(enemy, wave, false))
		)
		_main._items_spawned_this_wave = 1
		unchanged = unchanged and is_equal_approx(_loot(elite)[1], _item_chance(elite, wave))
		_main._items_spawned_this_wave = 0
		var spawned = _spawn(ENEMY, EntityType.ENEMY)
		unchanged = unchanged and is_equal_approx(
			spawned._health_bonus_endless_divisor, max(1.0, RunData.get_endless_factor() * 0.2)
		)
		_t.check(not Settings.is_wave_swapped() and RunData.current_wave == wave, "no swap left")
	_t.check(
		unchanged, "not endless, every switch on: materials, consumables, crates, divisor unchanged"
	)


# N calls of a hook against the game's own function (a fresh, unextended copy of its script).
func _perf() -> void:
	var wrapped_main = _main.get_script().new()
	var wrapped_charm = _charm_data().scene.instance()
	var vanilla_main = _below(wrapped_main.get_script(), LOOT_EXTENSION).new()
	var vanilla_charm = _below(wrapped_charm.get_script(), CHARM_EXTENSION).new()
	_t.check(
		(
			not _has_extension(vanilla_main.get_script(), LOOT_EXTENSION)
			and _has_extension(wrapped_main.get_script(), LOOT_EXTENSION)
			and not _has_extension(vanilla_charm.get_script(), CHARM_EXTENSION)
			and _has_extension(wrapped_charm.get_script(), CHARM_EXTENSION)
		),
		"timed: the game's scripts against the hooked ones"
	)
	_t.check(
		(
			load(MAIN_SCRIPT) == wrapped_main.get_script()
			and load(CHARM_SCRIPT) == wrapped_charm.get_script()
		),
		"the hooked scripts are the ones loaded by path"
	)
	vanilla_charm.charmed = true
	wrapped_charm.charmed = true
	var enemy = _spawn(ENEMY, EntityType.ENEMY)
	var args := Entity.DieArgs.new()
	var hitbox := Hitbox.new()
	var living: int = RunData.current_living_enemies
	var cases := [
		["not endless", false, 21],
		["endless, wave 19", true, 19],
		["endless, wave 21 (swap)", true, 21],
	]
	for case in cases:
		_set_run(case[1], ALL_ON, case[2])
		var lines := []
		var started := OS.get_ticks_usec()
		for _call in PERF_CALLS:
			Settings.is_active(Settings.DROPS)
		lines.append("is_active alone %.3f usec" % (float(OS.get_ticks_usec() - started) / PERF_CALLS))
		enemy.can_drop_loot = false
		var loot := _compare(vanilla_main, wrapped_main, "spawn_loot", [enemy, EntityType.ENEMY, args])
		enemy.can_drop_loot = true
		_record()
		var consumables := _compare(vanilla_main, wrapped_main, "spawn_consumables", [enemy])
		_stop()
		var respawned := _compare(
			vanilla_main, wrapped_main, "_on_EntitySpawner_enemy_respawned", [enemy]
		)
		var hurt := _compare(vanilla_charm, wrapped_charm, "on_hurt", [hitbox])
		for entry in [
			["spawn_loot (returns at once)", loot],
			["spawn_consumables", consumables],
			["_on_EntitySpawner_enemy_respawned", respawned],
			["charm on_hurt (returns at once)", hurt],
		]:
			lines.append("%s %.3f / %.3f usec" % [entry[0], entry[1][0], entry[1][1]])
		_t.info("hook cost, %s, game / with the hook, per call (best of %d x %d): %s" % [
			case[0], PERF_SAMPLES, PERF_CALLS, "; ".join(PoolStringArray(lines))
		])
		if case[2] < 21 or not case[1]:
			var worst: float = max(
				max(loot[1] - loot[0], consumables[1] - consumables[0]),
				max(respawned[1] - respawned[0], hurt[1] - hurt[0])
			)
			_t.check(
				worst < MAX_OVERHEAD_USEC,
				"%s: an inactive hook costs %.3f usec at most" % [case[0], worst]
			)
	RunData.current_living_enemies = living
	vanilla_main.free()
	wrapped_main.free()
	vanilla_charm.free()
	wrapped_charm.free()
	hitbox.free()


# The script the extension at path extends: the game's own.
func _below(script: Script, path: String) -> Script:
	while script != null:
		if script.has_meta("extension_script_path") and script.get_meta("extension_script_path") == path:
			return script.get_base_script()
		script = script.get_base_script()
	return null


# [game, hook]: the best usec per call of PERF_SAMPLES runs of PERF_CALLS calls each.
func _compare(vanilla: Object, wrapped: Object, method: String, args: Array) -> Array:
	var best := [INF, INF]
	for _sample in PERF_SAMPLES:
		var objects := [vanilla, wrapped]
		for i in 2:
			var target: Object = objects[i]
			if _utils.einfluffles_endless_chances != null:
				_utils.einfluffles_endless_chances = []
			var started := OS.get_ticks_usec()
			for _call in PERF_CALLS:
				target.callv(method, args)
			best[i] = min(best[i], float(OS.get_ticks_usec() - started) / PERF_CALLS)
	return best


# The crate a successful roll gives (both rolls succeed), once the consumable is in the tree.
func _crate_of(unit):
	_main._items_spawned_this_wave = 1
	_record(true)
	_main.spawn_consumables(unit)
	_stop()
	yield(_t.frames(2), "completed")
	var consumable = _main._consumables.back()
	_last_crate = consumable.consumable_data.my_id_hash if consumable != null else 0
	for each in _main._consumables.duplicate():
		_main.despawn_consumable(each)


func _loot(unit) -> Array:
	_record()
	var entity_type: int = EntityType.NEUTRAL if unit is Neutral else EntityType.ENEMY
	_main.spawn_loot(unit, entity_type, Entity.DieArgs.new())
	var wave: int = RunData.current_wave
	if Settings.is_wave_swapped() or wave != _wave:
		_t.check(false, "spawn_loot left a swap open (wave %d, set %d)" % [wave, _wave])
	return _stop()


func _material_chance(wave: int, horde: bool) -> float:
	var chance: float = 1.0 if wave < 5 else max(0.5, 1.0 - wave * 0.015)
	return chance * 0.65 if horde else chance


func _consumable_chance(unit, wave: int, undivided: bool) -> float:
	var chance: float = min(1.0, unit.stats.base_drop_chance * (1.0 + _luck()))
	if wave > RunData.nb_of_waves and not undivided:
		chance /= 1.0 + RunData.get_endless_factor(wave)
	return chance


func _item_chance(unit, wave: int) -> float:
	if unit.stats.item_drop_chance >= 1.0 and wave <= RunData.nb_of_waves:
		return 1.0
	var chance: float = unit.stats.item_drop_chance * (1.0 + _luck()) / 2.0
	return chance + chance * RunData.sum_all_player_effects(Keys.crate_chance_hash) / 100.0


func _luck() -> float:
	return Utils.get_stat(Keys.stat_luck_hash, 0) / 100.0


func _set_run(endless: bool, switches: Array, wave: int) -> void:
	_run.is_endless_run = endless
	_run.einfluffles_endless_on = switches.duplicate()
	RunData.current_wave = wave
	_wave = wave


func _spawn(path: String, type: int, fresh := false):
	var scene: PackedScene = load(path)
	if fresh and _main._pool.has(scene.get_instance_id()):
		_main._pool[scene.get_instance_id()].clear()
	var position: Vector2 = _main._players[0].global_position + Vector2(300, 0)
	var request := SpawnRequest.new(type, scene, position)
	return _main._entity_spawner._spawn_entity_from_request(request, position)


func _charm_data():
	for data in EffectBehaviorService.enemy_effect_behaviors:
		var probe: Node = data.scene.instance()
		var charm: bool = probe is CharmEnemyEffectBehavior
		probe.free()
		if charm:
			return data
	return null


func _charm_of(enemy):
	var behavior = _charm_data().scene.instance().init(enemy)
	enemy.effect_behaviors.add_child(behavior)
	return behavior


func _has_extension(script: Script, path: String) -> bool:
	while script != null:
		if script.has_meta("extension_script_path") and script.get_meta("extension_script_path") == path:
			return true
		script = script.get_base_script()
	return false


func _record(success := false) -> void:
	_utils.einfluffles_endless_chances = []
	_utils.einfluffles_endless_success = success


func _stop() -> Array:
	var rolls = _utils.einfluffles_endless_chances
	_utils.einfluffles_endless_chances = null
	return rolls if rolls != null else []


func _same(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if not is_equal_approx(a[i], b[i]):
			return false
	return true
