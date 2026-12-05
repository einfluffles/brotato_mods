extends Label
# "Endless++: Harvesting, Piggy Bank, ..." from the run's rules (RunData, so a brotato:together
# client reads the host's run state). Follows a change of the rules and of the language.

const LineSettings := preload("res://mods-unpacked/einfluffles-BrotatoEndless/rules/settings.gd")
const FONT := preload("res://resources/fonts/actual/base/font_22.tres")
const ON_KEY := "BEN_RULES_ON"
const OFF_KEY := "BEN_RULES_OFF"
const SEPARATOR_KEY := "BEN_LIST_SEPARATOR"

var _shown_mask := -1


func _init() -> void:
	name = "EndlessRulesLine"
	autowrap = true
	align = ALIGN_CENTER
	mouse_filter = MOUSE_FILTER_IGNORE
	size_flags_horizontal = SIZE_EXPAND_FILL
	add_font_override("font", FONT)


func _ready() -> void:
	set_process(is_visible_in_tree())
	update_text()


func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSLATION_CHANGED:
		_shown_mask = -1
	elif what == NOTIFICATION_VISIBILITY_CHANGED and is_inside_tree():
		set_process(is_visible_in_tree())


func _process(_delta: float) -> void:
	update_text()


func update_text() -> void:
	var run = RunData
	var on: Array = run.einfluffles_endless_on
	var mask := 0
	for i in on.size():
		if on[i]:
			mask |= 1 << i
	if mask != _shown_mask:
		_shown_mask = mask
		text = text_for(on)


static func text_for(on: Array) -> String:
	var names := PoolStringArray()
	for i in on.size():
		if on[i]:
			names.append(TranslationServer.translate(LineSettings.NAME_KEYS[i]))
	if names.empty():
		return TranslationServer.translate(OFF_KEY)
	var joined := names.join(TranslationServer.translate(SEPARATOR_KEY))
	return TranslationServer.translate(ON_KEY).replace("{0}", joined)
