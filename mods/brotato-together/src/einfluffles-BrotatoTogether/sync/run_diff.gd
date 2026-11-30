extends Reference
# Structural patches of run state values (docs/implementation.md, "Patches"): diff(old, new) gives
# a patch that turns old into new, apply(base, patch) applies one. Ported from PoC 1's
# poc_diff.gd (branch poc/run-state-delta). Nothing sends patches yet.
#
# A patch node is an array:
#   ["=", value]                     the value replaced
#   ["d", {key: node}, [removed]]    a dictionary: these keys patched, or added (at the end, in
#                                    this order); these keys removed
#   ["a", [[index, node], ...]]      an array of unchanged size: these elements patched
#   ["x", start, deleted, [values]]  an array splice (an append is ["x", size, 0, [...]])
# diff gives null when old and new are equal, and apply(base, null) is base.
#
# Two comparison modes, chosen by the caller (the same one for diff and apply):
#   AS_JSON: values as their JSON text has them: an int equals a float of its value, NaN equals
#     NaN, and a dictionary key is its name (str(key), as JSON.print prints it): 1 and "1" are one
#     key, and of a dictionary that has both, the later value at the earlier place counts, as
#     JSON.parse reads a text that has a key twice (the game keeps such keys in a player's
#     active_sets after a deserialize). Patch keys are names. For a client's parsed copy of a part
#     and the host's parse of its own text.
#   STRICT: types and bits: 1 is not 1.0, -0.0 is not 0.0, a key is itself; NaN equals NaN. Patch
#     keys are the keys. For data that travels with var2bytes.
# In both, the order of a dictionary's keys counts: a patched dictionary has new's order, so that
# hash() of the result is hash() of new (a client can check a patch by that). A pool array is a
# value of its own (replaced whole). Values are data: no objects.
#
# apply copies only the containers on patched paths: base is never changed, and the result shares
# every untouched subtree with base (and the values of "=" nodes with the patch). It takes patches
# from the network: anything that does not fit base (a node of another shape, an index or splice
# past the end, a dictionary patch for an array, a key to remove that base lacks, a key that is not
# a name in AS_JSON, nodes nested deeper than MAX_DEPTH or more than MAX_NODES of them) makes it
# return null, never a script error. diff's own patches always fit: deeper than MAX_DEPTH it
# replaces the value, and past MAX_NODES nodes it replaces the whole value.

const AS_JSON := 0
const STRICT := 1
const MAX_DEPTH := 64  # node nesting; the outermost node is at depth 1
const MAX_NODES := 100000  # node arrays in one patch
const SET := "="
const DICT := "d"
const ELEMENTS := "a"
const SPLICE := "x"


# The patch from old to new (null when they are equal in mode).
static func diff(old, new, mode := AS_JSON):
	var ctx := {"mode": mode, "nodes": 0}
	var node = _diff(old, new, ctx, 1)
	if ctx.nodes > MAX_NODES:
		return [SET, new]
	return node


# base with patch applied, or null when the patch does not fit base. A patch whose whole value is
# null also gives null: try_apply tells the two apart.
static func apply(base, patch, mode := AS_JSON):
	var result := try_apply(base, patch, mode)
	return result[0] if not result.empty() else null


# [base with patch applied], or [] when the patch does not fit base.
static func try_apply(base, patch, mode := AS_JSON) -> Array:
	if typeof(patch) == TYPE_NIL:
		return [base]
	var ctx := {"mode": mode, "nodes": 0, "ok": true}
	var value = _apply(base, patch, ctx, 1)
	return [value] if ctx.ok else []


# The top-level keys a patch changes, adds or removes in a dictionary: [] for none (null patch),
# null when the patch is not a dictionary patch (a whole value or an array).
static func top_keys(patch):
	if typeof(patch) == TYPE_NIL:
		return []
	if typeof(patch) != TYPE_ARRAY or patch.size() != 3 or not _tag_is(patch, DICT):
		return null
	if typeof(patch[1]) != TYPE_DICTIONARY or typeof(patch[2]) != TYPE_ARRAY:
		return null
	var keys: Array = patch[1].keys()
	keys.append_array(patch[2])
	return keys


# Whether a and b are equal in mode (the order of dictionary keys counts).
static func same(a, b, mode := AS_JSON) -> bool:
	var ta := typeof(a)
	var tb := typeof(b)
	if ta != tb:
		return mode == AS_JSON and _is_number(ta) and _is_number(tb) and float(a) == float(b)
	match ta:
		TYPE_REAL:
			return _same_real(a, b, mode)
		TYPE_DICTIONARY, TYPE_ARRAY:
			var hashes := hash(a) == hash(b)
			if hashes and var2bytes(a) == var2bytes(b):
				return true
			if mode == STRICT and not hashes:
				return false  # equal values in STRICT hash equally
			if ta == TYPE_ARRAY:
				return _same_array(a, b, mode)
			return _same_dict(a, b, mode)
	return a == b


static func _is_number(type: int) -> bool:
	return type == TYPE_INT or type == TYPE_REAL


static func _same_real(a: float, b: float, mode: int) -> bool:
	if is_nan(a) or is_nan(b):
		return is_nan(a) and is_nan(b)
	if a != b:
		return false
	return mode == AS_JSON or a != 0.0 or var2bytes(a) == var2bytes(b)  # -0.0 is not 0.0


static func _same_array(a: Array, b: Array, mode: int) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if not same(a[i], b[i], mode):
			return false
	return true


static func _same_dict(a: Dictionary, b: Dictionary, mode: int) -> bool:
	if mode == AS_JSON:
		a = named(a)
		b = named(b)
	if a.size() != b.size():
		return false
	var a_keys := a.keys()
	var b_keys := b.keys()
	for i in a_keys.size():
		if not _same_key(a_keys[i], b_keys[i]) or not same(a[a_keys[i]], b[b_keys[i]], mode):
			return false
	return true


# Keys of any types (== between a String and an int is a script error).
static func _same_key(a, b) -> bool:
	return typeof(a) == typeof(b) and a == b


# A dictionary as JSON.parse would read JSON.print's text of it, one level deep: every key as its
# name, a name twice with the later value at the earlier place. The dictionary itself when all its
# keys are strings.
static func named(dict: Dictionary) -> Dictionary:
	for key in dict:
		if typeof(key) != TYPE_STRING:
			var names := {}
			for k in dict:
				names[str(k)] = dict[k]
			return names
	return dict


# Equal hash and bytes: equal in both modes, without walking the values in script.
static func _identical(a, b) -> bool:
	return hash(a) == hash(b) and var2bytes(a) == var2bytes(b)


static func _node(ctx: Dictionary, node: Array) -> Array:
	ctx.nodes += 1
	return node


static func _diff(old, new, ctx: Dictionary, depth: int):
	var type := typeof(old)
	if type == typeof(new) and (type == TYPE_DICTIONARY or type == TYPE_ARRAY):
		if _identical(old, new):
			return null
		if depth < MAX_DEPTH and ctx.nodes <= MAX_NODES:
			if type == TYPE_DICTIONARY:
				return _diff_dict(old, new, ctx, depth)
			return _diff_array(old, new, ctx, depth)
	if same(old, new, ctx.mode):
		return null
	return _node(ctx, [SET, new])


static func _diff_dict(old: Dictionary, new: Dictionary, ctx: Dictionary, depth: int):
	var before := old
	var after := new
	if ctx.mode == AS_JSON:
		before = named(old)
		after = named(new)
	if not _order_kept(before, after):
		# An added key goes to the end on the other side, a moved key does not move there.
		return _node(ctx, [SET, new])
	var changed := {}
	var removed := []
	for key in after:
		if before.has(key):
			var sub = _diff(before[key], after[key], ctx, depth + 1)
			if sub != null:
				changed[key] = sub
		else:
			changed[key] = _node(ctx, [SET, after[key]])
	for key in before:
		if not after.has(key):
			removed.append(key)
	if changed.empty() and removed.empty():
		return null  # the hashes differ, the values do not (an int against a float of its value)
	return _node(ctx, [DICT, changed, removed])


# Whether new's keys are old's that it keeps, in old's order, followed by the ones it adds.
static func _order_kept(old: Dictionary, new: Dictionary) -> bool:
	var keys := new.keys()
	var i := 0
	for key in old:
		if new.has(key):
			if not _same_key(keys[i], key):
				return false
			i += 1
	for k in range(i, keys.size()):
		if old.has(keys[k]):
			return false
	return true


static func _diff_array(old: Array, new: Array, ctx: Dictionary, depth: int):
	var old_size := old.size()
	var new_size := new.size()
	if old_size == new_size:
		var subs := []
		for i in old_size:
			var sub = _diff(old[i], new[i], ctx, depth + 1)
			if sub != null:
				subs.append([i, sub])
		return _node(ctx, [ELEMENTS, subs]) if not subs.empty() else null
	var common := int(min(old_size, new_size))
	var start := 0
	while start < common and same(old[start], new[start], ctx.mode):
		start += 1
	var tail := 0
	var last_old := old_size - 1
	var last_new := new_size - 1
	while tail < common - start and same(old[last_old - tail], new[last_new - tail], ctx.mode):
		tail += 1
	var inserted := []
	for i in range(start, new_size - tail):
		inserted.append(new[i])
	return _node(ctx, [SPLICE, start, old_size - tail - start, inserted])


static func _fail(ctx: Dictionary):
	ctx.ok = false
	return null


static func _tag_is(node: Array, tag: String) -> bool:
	return typeof(node[0]) == TYPE_STRING and node[0] == tag


static func _apply(base, node, ctx: Dictionary, depth: int):
	ctx.nodes += 1
	if depth > MAX_DEPTH or ctx.nodes > MAX_NODES:
		return _fail(ctx)
	if typeof(node) != TYPE_ARRAY or node.empty() or typeof(node[0]) != TYPE_STRING:
		return _fail(ctx)
	match node[0]:
		SET:
			if node.size() == 2:
				return node[1]
		DICT:
			return _apply_dict(base, node, ctx, depth)
		ELEMENTS:
			return _apply_elements(base, node, ctx, depth)
		SPLICE:
			return _apply_splice(base, node, ctx)
	return _fail(ctx)


static func _apply_dict(base, node: Array, ctx: Dictionary, depth: int):
	if node.size() != 3 or typeof(base) != TYPE_DICTIONARY:
		return _fail(ctx)
	if typeof(node[1]) != TYPE_DICTIONARY or typeof(node[2]) != TYPE_ARRAY:
		return _fail(ctx)
	var json: bool = ctx.mode == AS_JSON
	var copy: Dictionary = named(base) if json else base
	if copy == base:  # == on dictionaries: the same one
		copy = base.duplicate()
	var changes: Dictionary = node[1]
	for key in changes:
		if json and typeof(key) != TYPE_STRING:
			return _fail(ctx)
		# A key base lacks is added by a "=" node; any other node fails on the null base.
		copy[key] = _apply(copy.get(key), changes[key], ctx, depth + 1)
		if not ctx.ok:
			return null
	for key in node[2]:
		if json and typeof(key) != TYPE_STRING:
			return _fail(ctx)
		if not copy.has(key) or changes.has(key):
			return _fail(ctx)
		copy.erase(key)
	return copy


static func _apply_elements(base, node: Array, ctx: Dictionary, depth: int):
	if node.size() != 2 or typeof(base) != TYPE_ARRAY or typeof(node[1]) != TYPE_ARRAY:
		return _fail(ctx)
	var copy: Array = base.duplicate()
	for pair in node[1]:
		if typeof(pair) != TYPE_ARRAY or pair.size() != 2:
			return _fail(ctx)
		var i := _index(pair[0], copy.size() - 1)
		if i < 0:
			return _fail(ctx)
		copy[i] = _apply(copy[i], pair[1], ctx, depth + 1)
		if not ctx.ok:
			return null
	return copy


static func _apply_splice(base, node: Array, ctx: Dictionary):
	if node.size() != 4 or typeof(base) != TYPE_ARRAY or typeof(node[3]) != TYPE_ARRAY:
		return _fail(ctx)
	var size: int = base.size()
	var start := _index(node[1], size)
	var deleted := _index(node[2], size)
	if start < 0 or deleted < 0 or start + deleted > size:
		return _fail(ctx)
	var values: Array = node[3]
	var copy := []
	copy.resize(size - deleted + values.size())
	for i in start:
		copy[i] = base[i]
	for i in values.size():
		copy[start + i] = values[i]
	var shift := values.size() - deleted
	for i in range(start + deleted, size):
		copy[i + shift] = base[i]
	return copy


# An index from a patch (an int, or a float with an int's value, as JSON.parse gives it) from 0 to
# last; -1 for anything else.
static func _index(value, last: int) -> int:
	match typeof(value):
		TYPE_INT:
			return value if value >= 0 and value <= last else -1
		TYPE_REAL:
			if is_nan(value) or value < 0.0 or value > last or value != floor(value):
				return -1
			return int(value)
	return -1
