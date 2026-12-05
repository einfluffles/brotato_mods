extends Reference
# The mod's texts in the game's languages: translations.csv (columns, keys, placeholders), the
# game's keys the mod reuses, every key the sources name, the game's fonts for every text, and
# the layout in every language: Endless++ in the run options, its list, the line in the solo
# shop and in a four-player co-op shop, following a language change.

const L10n := preload("res://mods-unpacked/einfluffles-BrotatoEndless/l10n.gd")
const Settings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const RulesLine := preload("res://mods-unpacked/einfluffles-BrotatoEndless/ui/rules_line.gd")
const MOD_DIR := "res://mods-unpacked/einfluffles-BrotatoEndless/"
const CSV := MOD_DIR + "translations.csv"
const HEADER := [
	"key", "en", "fr", "zh", "ja", "ko", "zh_TW", "ru", "pl", "es", "pt", "de", "tr", "it"
]
const PREFIX := "BEN_"
const VANILLA_KEYS := [
	"EFFECT_GAIN_PCT_GOLD_START_WAVE", "EFFECT_GAIN_PCT_GOLD_START_WAVE_LIMITED",
	"INFO_POS_STAT_HARVESTING_LIMITED"
]
const MAX_LINES := 4  # the line with every rule on
const MAX_LIST_WIDTH := 640  # the list of rules, at most two thirds of a 2-player shop panel

var _t: Node = null
var _rows := {}  # key -> {locale: text}
var _locale := ""
var _language = null


func run(t: Node):
	_t = t
	_locale = TranslationServer.get_locale()
	_language = ProgressData.settings.language
	_csv()
	_vanilla()
	_sources()
	yield(_run_options(), "completed")
	yield(_shop(1), "completed")
	yield(_shop(4), "completed")
	ProgressData.settings.language = _language
	TranslationServer.set_locale(_locale)
	CoopService.clear_coop_players()
	RunData.reset()
	yield(t.open_scene(MenuData.title_screen_scene), "completed")


func _csv() -> void:
	var file := File.new()
	_t.check(file.open(CSV, File.READ) == OK, "the mod ships translations.csv")
	if not file.is_open():
		return
	var rows := L10n.parse_csv(file.get_buffer(file.get_len()).get_string_from_utf8())
	file.close()
	var header: Array = rows[0] if not rows.empty() else []
	_t.check(header == HEADER, "its columns are the game's languages in the game's order")
	var cells_ok := true
	var placeholders_ok := true
	var keys_ok := true
	for r in range(1, rows.size()):
		var row: Array = rows[r]
		if row.size() == 1 and row[0] == "":
			continue
		if row.size() != HEADER.size():
			cells_ok = false
			_t.check(false, "%s has %d cells" % [row[0] if not row.empty() else "?", row.size()])
			continue
		var key: String = row[0]
		keys_ok = keys_ok and key.begins_with(PREFIX) and not key in _rows
		var texts := {}
		var english := _placeholders(row[1])
		for column in range(1, HEADER.size()):
			texts[HEADER[column]] = row[column]
			if row[column].strip_edges().empty():
				cells_ok = false
				_t.check(false, "%s: %s is filled" % [key, HEADER[column]])
			elif _placeholders(row[column]) != english:
				placeholders_ok = false
				_t.check(false, "%s: %s has the placeholders of en" % [key, HEADER[column]])
		_rows[key] = texts
	_t.check(not _rows.empty() and keys_ok, "its keys are unique and start with %s" % PREFIX)
	_t.check(cells_ok, "every language has every text (%d keys)" % _rows.size())
	_t.check(placeholders_ok, "every text has the {n} placeholders of its English one")


static func _placeholders(text: String) -> Array:
	var found := []
	var regex := RegEx.new()
	regex.compile("\\{\\d+\\}")
	for hit in regex.search_all(text):
		found.append(hit.get_string())
	found.sort()
	return found


func _vanilla() -> void:
	var vanilla_ok := true
	var own_ok := true
	for locale in ProgressData.languages:
		TranslationServer.set_locale(locale)
		for key in VANILLA_KEYS:
			if tr(key) == key:
				vanilla_ok = false
				_t.check(false, "the game has %s in %s" % [key, locale])
		for key in _rows:
			if tr(key) != _rows[key][locale]:
				own_ok = false
				_t.check(false, "%s in %s: %s" % [key, locale, tr(key)])
	TranslationServer.set_locale(_locale)
	_t.check(
		vanilla_ok,
		"the game's keys the mod uses exist in all %d languages" % ProgressData.languages.size()
	)
	_t.check(own_ok, "the mod's keys show the CSV's text in every language")
	var clash := []
	for path in ProjectSettings.get_setting("locale/translations"):
		var translation = load(path)
		for key in _rows:
			if translation is Translation and translation.get_message(key) != "":
				clash.append("%s in %s" % [key, path.get_file()])
	_t.check(clash.empty(), "without the CSV the game knows none of the mod's keys %s" % [clash])


func _sources() -> void:
	var regex := RegEx.new()
	regex.compile("\"(%s[A-Z0-9_]+)\"" % PREFIX)
	var used := {}
	for path in _scripts(MOD_DIR):
		var file := File.new()
		file.open(path, File.READ)
		for hit in regex.search_all(file.get_as_text()):
			used[hit.get_string(1)] = path.get_file()
		file.close()
	var missing := []
	for key in used:
		if not key in _rows:
			missing.append("%s (%s)" % [key, used[key]])
	var unused := []
	for key in _rows:
		if not key in used:
			unused.append(key)
	_t.check(
		not used.empty() and missing.empty(), "every key the sources name is in the CSV %s" % [missing]
	)
	_t.check(unused.empty(), "and the sources use every key of the CSV %s" % [unused])


static func _scripts(dir_path: String) -> Array:
	var found := []
	var dir := Directory.new()
	if dir.open(dir_path) != OK:
		return found
	dir.list_dir_begin(true, true)
	var entry := dir.get_next()
	while entry != "":
		if dir.current_is_dir():
			found += _scripts(dir_path.plus_file(entry))
		elif entry.ends_with(".gd"):
			found.append(dir_path.plus_file(entry))
		entry = dir.get_next()
	dir.list_dir_end()
	return found


# Every character of every text in the font that draws it (the game's fonts carry Noto Sans CJK
# fallbacks; a missing one shows as a box).
func _check_chars(font: Font, keys: Array, label: String) -> void:
	var missing := []
	if not font is DynamicFont:
		_t.check(false, "%s: no DynamicFont" % label)
		return
	var chars: String = font.get_available_chars()
	if chars.find("A") == -1 or chars.find("無") == -1 or chars.find("ᚠ") != -1:
		missing.append("the check cannot tell (A, 無, no runic ᚠ)")
	for key in keys:
		for locale in _rows[key]:
			var text: String = _rows[key][locale]
			for i in text.length():
				if text[i] != " " and chars.find(text[i]) == -1:
					missing.append("%s %s '%s'" % [key, locale, text[i]])
	_t.check(missing.empty(), "%s: the font has every character %s" % [label, missing])


# Endless++ and its list in every language: the title fits the button, the list fits beside it.
func _run_options():
	CoopService.clear_coop_players()
	RunData.reset()
	RunData.set_coop_run(false)
	RunData.play_mode = RunData.PlayMode.SOLO
	RunData.menu_selection_back = false
	var scene: Node = yield(_t.open_scene(MenuData.character_selection_scene), "completed")
	var button: Button = scene._run_options_panel.endless_rules_button
	var popup: PopupMenu = button.popup
	_check_chars(
		button.get_font("font"), [Settings.TITLE_KEY] + Settings.NAME_KEYS, "Endless++ and its list"
	)
	var panel_width: float = scene._run_options_panel.rect_size.x
	var wide := []
	var widths := []
	for locale in HEADER.slice(1, HEADER.size() - 1):
		ProgressData.change_language(locale)
		yield(_t.frames(1), "completed")
		var font: Font = button.get_font("font")
		var title: float = font.get_string_size(tr(button.text)).x
		var room: float = (
			button.rect_size.x - button.get_stylebox("normal").get_minimum_size().x
			- button.icon.get_width() - button.get_constant("hseparation")
		)
		if title > room:
			wide.append("title %s %d > %d px" % [locale, title, room])
		button.open()
		yield(_t.frames(1), "completed")
		var list: float = popup.rect_size.x
		widths.append("%s %d" % [locale, list])
		if list > MAX_LIST_WIDTH:
			wide.append("list %s %d px" % [locale, list])
		popup.hide()
	_t.check(
		panel_width > 0 and scene._run_options_panel.is_a_parent_of(button),
		"(Endless++ sits in the run options box, %d px wide)" % panel_width
	)
	_t.check(wide.empty(), "Endless++ and its list fit in every language %s" % [wide])
	_t.info("list widths: %s" % [widths])
	_t.check(
		scene._run_options_panel.rect_size.y <= 600,
		"the run options box stays in shape (%d px high)" % scene._run_options_panel.rect_size.y
	)
	ProgressData.change_language("en")
	yield(_t.frames(1), "completed")


# The wave-20 shop with every rule on, in every language: the line fits (solo: one line under the
# title, co-op: MAX_LINES), Endless++ and Go stay on screen, and the line follows a language change.
func _shop(count: int):
	_t.run_of(count)
	RunData.current_wave = 19
	Settings._write_run(Settings.defaults())
	var shop: Node = yield(_t.open_shop(), "completed")
	var holder: Node = shop if count == 1 else shop._get_coop_player_container(0)
	var line: Label = holder.endless_rules_line
	var keys := ["BEN_RULES_ON", "BEN_RULES_OFF", "BEN_LIST_SEPARATOR"] + Settings.NAME_KEYS
	_check_chars(line.get_font("font"), keys, "the line")
	var max_lines := 1 if count == 1 else MAX_LINES
	var long := []
	var seen := []
	for locale in HEADER.slice(1, HEADER.size() - 1):
		ProgressData.change_language(locale)
		yield(_t.frames(2), "completed")
		var expected := RulesLine.text_for(Settings.switches(Settings.defaults()))
		if line.text != expected:
			long.append("%s does not follow (%s)" % [locale, line.text])
		if line.get_line_count() > max_lines:
			long.append("%s %d lines" % [locale, line.get_line_count()])
		for control in [line, holder.endless_rules_button, shop._get_go_button(0)]:
			if not control.get_viewport_rect().encloses(control.get_global_rect()):
				long.append("%s: %s off screen" % [locale, control.name])
		var row_end: float = shop._get_reroll_button(0).get_global_rect().end.x
		if count == 1 and line.get_global_rect().end.x > row_end:
			long.append("%s: the line wider than the title row" % locale)
		seen.append(line.text)
	_t.check(seen[0] != seen[1], "the line follows a language change")
	_t.check(
		long.empty(),
		"%s shop: the line fits %d line(s), Endless++ and Go on screen in every language %s"
		% ["solo" if count == 1 else "4-player", max_lines, long]
	)
	ProgressData.change_language("en")
	yield(_t.frames(1), "completed")
