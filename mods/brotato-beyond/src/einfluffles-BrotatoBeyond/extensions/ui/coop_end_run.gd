extends "res://ui/menus/run/coop_end_run.gd"
# The end of run screen names the tier where the game writes "Danger 5" (BaseEndRun._ready).

const BeyondTiers := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/tiers.gd")


func _ready() -> void:
	_run_info.text = BeyondTiers.renamed_anywhere(_run_info.text, BeyondTiers.current_tier())
