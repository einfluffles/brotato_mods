extends Node
# brotato:endless++: endless mode without the game's limits after wave 20 on harvesting, Piggy
# Bank, drops and crates. Each rule is a switch the host picks per run (rules/settings.gd).

const MOD_ID := "einfluffles-BrotatoEndless"
const MOD_DIR := "res://mods-unpacked/einfluffles-BrotatoEndless/"
const LOG_NAME := MOD_ID + ":Main"
const EXTENSIONS := [
	"extensions/singletons/run_data.gd",
	"extensions/ui/difficulty_selection.gd",
	"extensions/main_economy.gd",
	"extensions/singletons/item_service.gd",
	"extensions/main_loot.gd",
	"extensions/effect_behaviors/charm_enemy_effect_behavior.gd",
	"extensions/singletons/text.gd",
	"extensions/ui/run_options_panel.gd",
	"extensions/ui/shop.gd",
	"extensions/ui/coop_shop_player_container.gd",
	"extensions/ui/ingame_main_menu.gd",
]
const L10n := preload("res://mods-unpacked/einfluffles-BrotatoEndless/l10n.gd")


func _init() -> void:
	for extension in EXTENSIONS:
		ModLoaderMod.install_script_extension(MOD_DIR + extension)
	var keys := L10n.load_csv(MOD_DIR + "translations.csv")
	ModLoaderLog.info("Init (%d translated texts)" % keys, LOG_NAME)
