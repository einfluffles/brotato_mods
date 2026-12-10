extends Reference
# The mod's texts: translations.csv has every language column filled, and the game shows them.

const L10n := preload("res://mods-unpacked/einfluffles-BrotatoBeyond/l10n.gd")
const CSV := "res://mods-unpacked/einfluffles-BrotatoBeyond/translations.csv"
const HEADER := [
	"key", "en", "fr", "zh", "ja", "ko", "zh_TW", "ru", "pl", "es", "pt", "de", "tr", "it"
]
const KEYS := ["BYD_TIER_1", "BYD_TIER_2", "BYD_TIER_3", "BYD_UNLOCK"]

var _t: Node = null


func run(t: Node):
	_t = t
	var file := File.new()
	_t.check(file.open(CSV, File.READ) == OK, "the mod ships translations.csv")
	var rows: Array = L10n.parse_csv(file.get_as_text()) if file.is_open() else []
	file.close()
	_t.check(
		not rows.empty() and str(rows[0]) == str(HEADER), "the header has the game's languages"
	)
	var keys := []
	for r in range(1, rows.size()):
		var row: Array = rows[r]
		keys.append(row[0])
		var full := row.size() == HEADER.size()
		for cell in row:
			full = full and cell != ""
		_t.check(full, "%s: every language" % row[0])
		if row[0] == "BYD_UNLOCK":
			for cell in row.slice(1, row.size() - 1):
				_t.check("{0}" in cell, "BYD_UNLOCK keeps {0}: %s" % cell)
	_t.check(str(keys) == str(KEYS), "the keys: %s" % [keys])
	var locale := TranslationServer.get_locale()
	TranslationServer.set_locale("de")
	_t.check(tr("BYD_TIER_3") == "Jenseits III", "German: %s" % tr("BYD_TIER_3"))
	TranslationServer.set_locale("en")
	_t.check(
		Text.text("BYD_UNLOCK", ["Beyond I"]) == "Win Beyond I with this character to unlock",
		"English with its argument: %s" % Text.text("BYD_UNLOCK", ["Beyond I"])
	)
	TranslationServer.set_locale(locale)
	yield(t.frames(1), "completed")
