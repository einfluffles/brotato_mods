extends Reference
# Every DLC registered as if this game owned it, for the replay and the run state tests: headless
# the game owns none, and a run state with DLC entries loses them silently without (the game drops
# what it cannot find). Registered as ItemService.init_dlc_content does for an owned DLC, without
# DlcBorrow's session marker: the session gives borrowed DLCs back on its next frame when this
# game is no client (Session._process), which would undo it mid-sequence. restore() puts back what
# own_all() changed (DlcBorrow's fields).

const DlcBorrow := preload("res://mods-unpacked/einfluffles-BrotatoTogether/session/dlc_borrow.gd")


# Returns the stash for restore(); its "ids" are the DLCs registered here ([] when all were owned).
static func own_all() -> Dictionary:
	var stash := {"ids": [], "progress": {}, "items": {}}
	for field in DlcBorrow.progress_fields():
		stash.progress[field] = ProgressData.get(field).duplicate()
	for field in DlcBorrow.ITEM_SERVICE_FIELDS:
		stash.items[field] = ItemService.get(field).duplicate(true)
	for update in ItemService.update_data_list:
		if update == null or update.dlc_data == null:
			continue
		if update.update_type != UpdateData.UpdateType.DLC:
			continue
		if not update.id in ProgressData.available_dlc_ids:
			stash.ids.append(update.id)
			ProgressData.available_dlc_ids.append(update.id)
			update.dlc_data.add_resources()
	DlcBorrow._invalidate_item_lists()
	ProgressData.refresh_active_update_data()
	return stash


static func restore(stash: Dictionary) -> void:
	var ids: Array = stash.get("ids", [])
	for i in range(ids.size() - 1, -1, -1):
		var dlc_data = ItemService.get_dlc_data_by_id(ids[i])
		dlc_data.remove_resources()
		DlcBorrow._drop_music(dlc_data)
	for field in stash.get("progress", {}):
		DlcBorrow._assign(ProgressData, field, stash.progress[field])
	for field in stash.get("items", {}):
		ItemService.set(field, stash.items[field])
	DlcBorrow._invalidate_item_lists()
