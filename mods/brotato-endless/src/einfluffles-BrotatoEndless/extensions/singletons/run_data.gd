extends "res://singletons/run_data.gd"
# The run's rules (rules/settings.gd) in the run state, as plain bools under one namespaced key:
# the save loader and brotato:together's run state carry it as it is.

const EndlessSettings := preload(
	"res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd"
)

var einfluffles_endless_on: Array = EndlessSettings.switches(null)  # by rule index
var einfluffles_endless_started := false  # started, resumed or restarted since the last reset
var einfluffles_endless_swaps := 0  # EndlessSettings.begin_wave_swap's in progress
var einfluffles_endless_real_wave := 0  # current_wave before the first of them
var einfluffles_endless_swap_bits := 0  # bit n: level n swapped (else the real wave)


# A restart keeps the run's rules, as it keeps is_endless_run.
func reset(restart: bool = false) -> void:
	.reset(restart)
	einfluffles_endless_swaps = 0
	einfluffles_endless_started = restart
	if not restart:
		einfluffles_endless_on = EndlessSettings.switches(null)


func get_state() -> Dictionary:
	var state := .get_state()
	state[EndlessSettings.STATE_KEY] = EndlessSettings.rules_of(einfluffles_endless_on)
	return state


# A state without the key (an older save, a run without the mod) gets the defaults, never this
# machine's choice: host and clients must agree.
func resume_from_state(state: Dictionary) -> void:
	.resume_from_state(state)
	einfluffles_endless_swaps = 0
	einfluffles_endless_started = true
	einfluffles_endless_on = EndlessSettings.switches(state.get(EndlessSettings.STATE_KEY))
