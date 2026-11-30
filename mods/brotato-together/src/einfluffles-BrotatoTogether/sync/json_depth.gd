extends Reference
# The nesting depth of JSON text a client got from the host, checked before JSON.parse: the
# engine's parser has no limit of its own and overflows the stack on deep enough input. Run parts
# (RunPipeline.decode), the menus' run state (RunStateCodec.parse) and a crate item's text
# (UpgradesSync) go through within().

# Arrays and objects nested in a received text, at most. A late run's parts nest up to 16 levels, a
# patch adds two per level of the path it patches.
const MAX_DEPTH := 256
const STEP := 8  # levels one pass of within() removes


# Whether text nests at most depth arrays and objects (outside strings; depth rounded up to a
# multiple of STEP) and its brackets pair. Native string work only, no loop over the text: escaped
# backslashes and quotes out, then all but brackets and quotes, then strings (a quote left without
# a partner: JSON.parse fails there anyway), then each pass removes every bracket group at most
# STEP levels deep. A run of more opening brackets than the passes left can remove is refused at
# once.
static func within(text: String, depth := MAX_DEPTH) -> bool:
	var rest := text.replace("\\\\", "").replace("\\\"", "")
	rest = _regex("[^\\[\\]{}\"]+").sub(rest, "", true)
	rest = _regex("\"[^\"]*\"").sub(rest, "", true)
	rest = rest.replace("{", "[").replace("}", "]")
	var groups := _regex(_groups(STEP))
	var passes := int(ceil(float(depth) / STEP))
	for i in passes:
		if rest.empty():
			return true
		if rest.find(repeated("[", (passes - i) * STEP + 1)) >= 0:
			return false
		rest = groups.sub(rest, "", true)
	return rest.empty()


# text count times (Godot 3's String has no repeat()).
static func repeated(text: String, count: int) -> String:
	var result := ""
	var piece := text
	while count > 0:
		if count & 1:
			result += piece
		piece += piece
		count >>= 1
	return result


static func _regex(pattern: String) -> RegEx:
	var regex := RegEx.new()
	regex.compile(pattern)
	return regex


# A pattern for a bracket group at most levels deep ("[]", "[[][]]", ...), possessive: no
# backtracking.
static func _groups(levels: int) -> String:
	var pattern := "\\[\\]"
	for _i in levels - 1:
		pattern = "\\[(?:%s)*+\\]" % pattern
	return pattern
