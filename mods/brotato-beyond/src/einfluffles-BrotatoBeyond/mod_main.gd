extends Node
# brotato:beyond: three difficulty tiers past Danger 5 (beyond/tiers.gd), with the highest beaten
# per character as a badge in the character selection (beyond/progress.gd, beyond/badge.gd).

const MOD_ID := "einfluffles-BrotatoBeyond"
const MOD_DIR := "res://mods-unpacked/einfluffles-BrotatoBeyond/"
const LOG_NAME := MOD_ID + ":Main"
const EXTENSIONS := [
	"extensions/singletons/run_data.gd",
	"extensions/singletons/progress_data.gd",
	"extensions/ui/difficulty_selection.gd",
	"extensions/ui/character_selection_inventory.gd",
	"extensions/ui/character_info_panel.gd",
	"extensions/ui/ingame_main_menu.gd",
	"extensions/ui/end_run.gd",
	"extensions/ui/coop_end_run.gd",
]

var progress: Reference = null


func _init() -> void:
	for extension in EXTENSIONS:
		ModLoaderMod.install_script_extension(MOD_DIR + extension)
	var keys: int = load(MOD_DIR + "l10n.gd").load_csv(MOD_DIR + "translations.csv")
	ModLoaderLog.info("Init (%d translated texts)" % keys, LOG_NAME)


func _ready() -> void:
	progress = load(MOD_DIR + "beyond/progress.gd").new()
	# Deferred: ItemService, an autoload after ModLoader, is not in the tree yet.
	call_deferred("_register_tiers")


func _register_tiers() -> void:
	var tiers = load(MOD_DIR + "beyond/tiers.gd")
	if tiers.register():
		ModLoaderLog.info("%d tiers past Danger 5" % tiers.COUNT, LOG_NAME)
