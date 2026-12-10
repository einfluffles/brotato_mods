extends "res://singletons/progress_data.gd"
# The mod's records follow the game's profile reset and copy (the options' profile page).

const BeyondProgress := preload(
	"res://mods-unpacked/einfluffles-BrotatoBeyond/beyond/progress.gd"
)


func reset_save_profile(id: int) -> void:
	.reset_save_profile(id)
	var progress = BeyondProgress.shared()
	if progress != null:
		progress.reset_profile(id)


func copy_save_profile(from_id: int, to_id: int) -> void:
	.copy_save_profile(from_id, to_id)
	var progress = BeyondProgress.shared()
	if progress != null:
		progress.copy_profile(from_id, to_id)
