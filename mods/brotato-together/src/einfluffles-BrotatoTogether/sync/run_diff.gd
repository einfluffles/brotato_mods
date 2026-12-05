extends Reference
# Structural patches of run state values (docs/implementation.md, "Patches"): diff(old, new) gives
# a patch that turns old into new, apply(base, patch) applies one. Ported from PoC 1's
# poc_diff.gd (branch poc/run-state-delta). RunSender and RunStore send run parts with it.
#
# A patch node is an array:
#   ["=", value]                     the value replaced
#   ["d", {key: node}, [removed]]    a dictionary: these keys patched, or added (at the end, in
#                                    this order); these keys removed
#   ["a", [[index, node], ...]]      an array of unchanged size: these elements patched, indices
#                                    strictly ascending
#   ["x", start, deleted, [values]]  an array splice (an append is ["x", size, 0, [...]])
#   ["m", [[start, deleted, [values]], ...]]  several splices, starts in base's indices, each at
#                                    or after the end of the one before (a removal from the middle
#                                    and an append: the elements between keep their values)
#   ["e", [[index, node], ...], [[start, deleted, [values]], ...]]  an array's edits: elements
#                                    patched as in "a" and splices as in "m", both in base's
#                                    indices; no patched index inside a deleted range; a splice
#                                    that starts at a patched index inserts before that element;
#                                    neither list empty (edit_steps reads it). diff makes it when
#                                    a list grows or shrinks while an element changes inside: the
#                                    removed and inserted elements of one place are paired
#                                    (_element_patch)
# diff gives null when old and new are equal, and apply(base, null) is base.
#
# Two comparison modes, chosen by the caller (the same one for diff and apply):
#   AS_JSON: values as their JSON text has them: an int equals a float of its value, NaN equals
#     NaN, and a dictionary key is its name (str(key), as JSON.print prints it): 1 and "1" are one
#     key, and of a dictionary that has both, the later value at the earlier place counts, as
#     JSON.parse reads a text that has a key twice (the game keeps such keys in a player's
#     active_sets after a deserialize). Patch keys are names, indices ints or floats with an int's
#     value (JSON.parse gives floats). For a client's parsed copy of a part and the host's parse of
#     its own text.
#   STRICT: types and bits: 1 is not 1.0, a key is itself; a NaN equals a NaN of the same bits
#     (INF - INF is not NAN). Patch keys are the keys, indices ints. For data that travels with
#     var2bytes.
# In both, -0.0 is not 0.0 (JSON.print prints "-0"), and the order of a dictionary's keys counts: a
# patched dictionary has new's order, so that hash() of the result is hash() of new. Any other
# value (a pool array, a vector) is compared by its var2bytes and replaced whole. Values are data:
# no objects.
#
# apply copies only the containers on patched paths: base is never changed, and the result shares
# every untouched subtree with base (and the values of "=" nodes with the patch). Each container of
# base is copied at most once, so its work is that of the containers it touches plus the patch's
# size. It takes patches from the network: anything that does not fit base (a node of another
# shape, an index that is not ascending or past the end, a splice past the end, a dictionary patch
# for an array, a key to remove that base lacks, a key that is not a name in AS_JSON, nodes nested
# deeper than MAX_DEPTH or more than MAX_NODES of them) makes it return null, never a script error;
# try_apply also says why. diff's own patches always fit: deeper than MAX_DEPTH it replaces the
# value, and past MAX_NODES nodes it replaces the whole value.

const AS_JSON := 0
const STRICT := 1
const MAX_DEPTH := 64  # node nesting; the outermost node is at depth 1
const MAX_NODES := 100000  # node arrays in one patch
const SET := "="
const DICT := "d"
const ELEMENTS := "a"
const SPLICE := "x"
const SPLICES := "m"
const EDITS := "e"
const KEEP := 0  # edit_steps' steps
const PATCH := 1
const INSERT := 2
# Edits (removals plus insertions) an array diff looks for between the common start and end of
# two lists; more go as one splice or element by element. Its work grows with list size times this.
const MAX_EDITS := 16
# Types same() compares with ==; the others (but containers and floats) by var2bytes.
const PLAIN_TYPES := [TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING, TYPE_OBJECT]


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
	return try_apply(base, patch, mode)[0]


# [base with patch applied, ""], or [null, why] when the patch does not fit base.
static func try_apply(base, patch, mode := AS_JSON) -> Array:
	if typeof(patch) == TYPE_NIL:
		return [base, ""]
	var ctx := {"mode": mode, "nodes": 0, "why": ""}
	var value = _apply(base, patch, ctx, 1)
	return [value, ""] if ctx.why == "" else [null, ctx.why]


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


# Whether a and b are equal in mode (the order of dictionary keys counts). Containers nested
# deeper than MAX_DEPTH are compared by their var2bytes.
static func same(a, b, mode := AS_JSON) -> bool:
	return _same(a, b, mode, 1)


static func _same(a, b, mode: int, depth: int) -> bool:
	var ta := typeof(a)
	var tb := typeof(b)
	if ta != tb:
		if mode != AS_JSON or not _is_number(ta) or not _is_number(tb):
			return false
		return float(a) == float(b) and not _negative_zero(float(a)) and not _negative_zero(b)
	match ta:
		TYPE_REAL:
			return _same_real(a, b, mode)
		TYPE_DICTIONARY, TYPE_ARRAY:
			var hashes := hash(a) == hash(b)
			if hashes and var2bytes(a) == var2bytes(b):
				return true
			if (mode == STRICT and not hashes) or depth >= MAX_DEPTH:
				return false  # STRICT: equal values hash equally; too deep: the bytes decide
			if ta == TYPE_ARRAY:
				return _same_array(a, b, mode, depth)
			return _same_dict(a, b, mode, depth)
	if ta in PLAIN_TYPES:
		return a == b
	return var2bytes(a) == var2bytes(b)


static func _is_number(type: int) -> bool:
	return type == TYPE_INT or type == TYPE_REAL


static func _same_real(a: float, b: float, mode: int) -> bool:
	if is_nan(a) or is_nan(b):
		if mode == STRICT:
			return var2bytes(a) == var2bytes(b)
		return is_nan(a) and is_nan(b)
	return a == b and (a != 0.0 or _negative_zero(a) == _negative_zero(b))


# Whether value is -0.0 (== 0.0 is true for it, its bits differ).
static func _negative_zero(value) -> bool:
	return typeof(value) == TYPE_REAL and value == 0.0 and var2bytes(value) != var2bytes(0.0)


static func _same_array(a: Array, b: Array, mode: int, depth: int) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if not _same(a[i], b[i], mode, depth + 1):
			return false
	return true


static func _same_dict(a: Dictionary, b: Dictionary, mode: int, depth: int) -> bool:
	if mode == AS_JSON:
		a = named(a)
		b = named(b)
	if a.size() != b.size():
		return false
	var a_keys := a.keys()
	var b_keys := b.keys()
	for i in a_keys.size():
		if not _same_key(a_keys[i], b_keys[i]):
			return false
		if not _same(a[a_keys[i]], b[b_keys[i]], mode, depth + 1):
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
	var common := int(min(old_size, new_size))
	var start := 0
	while start < common and same(old[start], new[start], ctx.mode):
		start += 1
	var tail := 0
	var last_old := old_size - 1
	var last_new := new_size - 1
	while tail < common - start and same(old[last_old - tail], new[last_new - tail], ctx.mode):
		tail += 1
	var old_hashes := _hashes(old, start, old_size - tail)
	var new_hashes := _hashes(new, start, new_size - tail)
	var differing := 0  # equal size: elements whose hash moved
	if old_size == new_size:
		for i in old_hashes.size():
			differing += 1 if old_hashes[i] != new_hashes[i] else 0
	var hunks = _hunks(old_hashes, new_hashes)
	var kept := old_hashes.size()
	if hunks != null and not hunks.empty() and _matched(old, new, start, hunks, kept, ctx.mode):
		var inserted := 0
		var edits := 0
		for hunk in hunks:
			inserted += hunk[3]
			edits += hunk[1] + hunk[3]
		var useful: bool = (old_size == new_size and edits <= differing) or (
			old_size != new_size and inserted < new_hashes.size()
		)
		if useful or old_size != new_size:
			var node = _edits(old, new, start, hunks, ctx, depth, useful)
			if node != null:
				return node
	if old_size == new_size:
		var subs := []
		for i in range(start, old_size - tail):
			var sub = _diff(old[i], new[i], ctx, depth + 1)
			if sub != null:
				subs.append([i, sub])
		return _node(ctx, [ELEMENTS, subs]) if not subs.empty() else null
	var values := []
	for i in range(start, new_size - tail):
		values.append(new[i])
	return _node(ctx, [SPLICE, start, old_size - tail - start, values])


static func _hashes(list: Array, from: int, to: int) -> Array:
	var hashes := []
	hashes.resize(to - from)
	for i in hashes.size():
		hashes[i] = hash(list[from + i])
	return hashes


# The shortest edit script from a to b (lists of hashes) with at most MAX_EDITS removals plus
# insertions (Myers' greedy algorithm, its work at most the lists' sizes times MAX_EDITS), as
# hunks [a's index, removed, b's index, inserted] in ascending order; null when it takes more.
static func _hunks(a: Array, b: Array):
	var n := a.size()
	var m := b.size()
	var offset := MAX_EDITS + 1
	var v := []
	v.resize(2 * offset + 1)
	for i in v.size():
		v[i] = 0
	var trace := []
	for d in MAX_EDITS + 1:
		trace.append(v.duplicate())
		for k in range(-d, d + 1, 2):
			var x: int
			if k == -d or (k != d and v[offset + k - 1] < v[offset + k + 1]):
				x = v[offset + k + 1]
			else:
				x = v[offset + k - 1] + 1
			var y := x - k
			while x < n and y < m and a[x] == b[y]:
				x += 1
				y += 1
			v[offset + k] = x
			if x >= n and y >= m:
				return _backtrack(trace, n, m, offset)
	return null


static func _backtrack(trace: Array, n: int, m: int, offset: int) -> Array:
	var edits := []  # [a's index, b's index, removal], last first
	var x := n
	var y := m
	for d in range(trace.size() - 1, -1, -1):
		var v: Array = trace[d]
		var k := x - y
		var prev_k: int
		if k == -d or (k != d and v[offset + k - 1] < v[offset + k + 1]):
			prev_k = k + 1
		else:
			prev_k = k - 1
		var prev_x: int = v[offset + prev_k]
		var prev_y := prev_x - prev_k
		while x > prev_x and y > prev_y:
			x -= 1
			y -= 1
		if d > 0:
			edits.append([prev_x, prev_y, x != prev_x])
		x = prev_x
		y = prev_y
	edits.invert()
	var hunks := []
	for edit in edits:
		var last = hunks.back() if not hunks.empty() else null
		if last == null or edit[0] != last[0] + last[1] or edit[1] != last[2] + last[3]:
			last = [edit[0], 0, edit[1], 0]
			hunks.append(last)
		if edit[2]:
			last[1] += 1
		else:
			last[3] += 1
	return hunks


# Whether the elements hunks keep (equal by hash) are equal in mode: a hash collision must not
# make a patch that drops a change.
# size: old's elements between the common start and end.
static func _matched(
	old: Array, new: Array, start: int, hunks: Array, size: int, mode: int
) -> bool:
	var i := 0
	var j := 0
	for hunk in hunks + [[size, 0, 0, 0]]:
		while i < hunk[0]:
			if not same(old[start + i], new[start + j], mode):
				return false
			i += 1
			j += 1
		i += hunk[1]
		j += hunk[3]
	return true


# The node for hunks (in the lists' indices from start). In a hunk that removes r elements and
# inserts i, min(r, i) removed elements are paired with as many inserted ones, in order: aligned at
# the hunk's start (the first removed with the first inserted), or at its end when that pairs more
# (the game appends a bought item and then the Tumor it removed: [Tumor] -> [item, new Tumor]). A
# pair whose patch _element_patch takes goes as that patch, the rest of the hunk as splices around
# it. With patches: "e" ("a" when no splice is left); without: one splice as "x", more as "m", or
# null when not splices (the caller sends the list otherwise).
static func _edits(
	old: Array, new: Array, start: int, hunks: Array, ctx: Dictionary, depth: int, splices: bool
):
	var pairs := []
	var made := []
	for hunk in hunks:
		var at: int = start + hunk[0]  # in old
		var from: int = start + hunk[2]  # in new
		var paired := int(min(hunk[1], hunk[3]))
		var best := _aligned(old, new, [at, from], [0, 0], paired, ctx, depth)
		if hunk[1] != hunk[3] and best.count < paired:
			var skip := [hunk[1] - paired, hunk[3] - paired]
			var end := _aligned(old, new, [at, from], skip, paired, ctx, depth)
			best = end if end.count > best.count else best
		ctx.nodes += best.nodes
		var lead: Array = best.skip
		var open = null  # the splice being made: [start, deleted, values]
		if lead[0] > 0 or lead[1] > 0:
			open = [at, lead[0], new.slice(from, from + lead[1] - 1) if lead[1] > 0 else []]
		for j in paired:
			var sub = best.subs[j]
			if sub != null:
				if open != null:
					made.append(open)
					open = null
				pairs.append([at + lead[0] + j, sub])
				continue
			if open == null:
				open = [at + lead[0] + j, 0, []]
			open[1] += 1
			open[2].append(new[from + lead[1] + j])
		var removed: int = hunk[1] - lead[0] - paired  # after the pairs
		if removed > 0 or hunk[3] > lead[1] + paired:
			if open == null:
				open = [at + lead[0] + paired, 0, []]
			open[1] += removed
			for i in range(lead[1] + paired, hunk[3]):
				open[2].append(new[from + i])
		if open != null:
			made.append(open)
	if pairs.empty():
		return _splices(made, ctx) if splices else null
	if made.empty():
		return _node(ctx, [ELEMENTS, pairs])
	ctx.nodes += made.size()  # a splice counts as a node, as apply counts it
	return _node(ctx, [EDITS, pairs, made])


# The patches of count pairs of a hunk (places: its start in old and in new) whose first pair skips
# skip[0] removed and skip[1] inserted elements: {subs (a patch or null per pair), count (the
# patches), nodes (theirs), skip}. Nothing is counted in ctx.
static func _aligned(
	old: Array, new: Array, places: Array, skip: Array, count: int, ctx: Dictionary, depth: int
) -> Dictionary:
	var aligned := {"subs": [], "count": 0, "nodes": 0, "skip": skip}
	for j in count:
		var inner := {"mode": ctx.mode, "nodes": ctx.nodes + aligned.nodes}
		var a = old[places[0] + skip[0] + j]
		var b = new[places[1] + skip[1] + j]
		var sub = _element_patch(a, b, inner, depth)
		aligned.subs.append(sub)
		if sub != null:
			aligned.count += 1
			aligned.nodes = inner.nodes - ctx.nodes
	return aligned


# The patch of a removed element a by the inserted b that takes its place, or null when b goes
# whole: they are not containers of one type, the patch replaces the value, or its bytes are not
# under half of b's (the rule parts follow, RunPipeline.patch). ctx (a copy) counts its nodes; a
# patch not taken must not count toward MAX_NODES.
static func _element_patch(a, b, ctx: Dictionary, depth: int):
	var type := typeof(a)
	if type != typeof(b) or (type != TYPE_ARRAY and type != TYPE_DICTIONARY):
		return null
	var before: int = ctx.nodes
	var sub = _diff(a, b, ctx, depth + 1)
	var taken: bool = typeof(sub) == TYPE_ARRAY and not _tag_is(sub, SET) and ctx.nodes <= MAX_NODES
	if not taken or var2bytes(sub).size() * 2 >= var2bytes(b).size():
		ctx.nodes = before
		return null
	return sub


# The node for splices ([start, deleted, values], in old's indices): one as "x", more as "m".
static func _splices(splices: Array, ctx: Dictionary) -> Array:
	if splices.size() == 1:
		return _node(ctx, [SPLICE, splices[0][0], splices[0][1], splices[0][2]])
	ctx.nodes += splices.size() - 1
	return _node(ctx, [SPLICES, splices])


# Ends apply with why (the first refusal counts).
static func _fail(ctx: Dictionary, why: String, depth: int):
	if ctx.why == "":
		ctx.why = "%s (node depth %d)" % [why, depth]
	return null


static func _tag_is(node: Array, tag: String) -> bool:
	return typeof(node[0]) == TYPE_STRING and node[0] == tag


static func _apply(base, node, ctx: Dictionary, depth: int):
	ctx.nodes += 1
	if depth > MAX_DEPTH:
		return _fail(ctx, "nodes nested deeper than %d" % MAX_DEPTH, depth)
	if ctx.nodes > MAX_NODES:
		return _fail(ctx, "more than %d nodes" % MAX_NODES, depth)
	if typeof(node) != TYPE_ARRAY or node.empty() or typeof(node[0]) != TYPE_STRING:
		return _fail(ctx, "a node that is not an array with a tag", depth)
	match node[0]:
		SET:
			if node.size() == 2:
				return node[1]
			return _fail(ctx, "\"=\" without exactly one value", depth)
		DICT:
			return _apply_dict(base, node, ctx, depth)
		ELEMENTS:
			return _apply_elements(base, node, ctx, depth)
		SPLICE:
			return _apply_splice(base, node, ctx, depth)
		SPLICES:
			return _apply_splices(base, node, ctx, depth)
		EDITS:
			return _apply_edits(base, node, ctx, depth)
	return _fail(ctx, "an unknown tag", depth)


static func _apply_dict(base, node: Array, ctx: Dictionary, depth: int):
	if typeof(base) != TYPE_DICTIONARY:
		return _fail(ctx, "a dictionary patch for a value of type %d" % typeof(base), depth)
	if node.size() != 3 or typeof(node[1]) != TYPE_DICTIONARY or typeof(node[2]) != TYPE_ARRAY:
		return _fail(ctx, "a dictionary patch of another shape", depth)
	var json: bool = ctx.mode == AS_JSON
	var copy: Dictionary = named(base) if json else base
	if copy == base:  # == on dictionaries: the same one
		copy = base.duplicate()
	var changes: Dictionary = node[1]
	for key in changes:
		if json and typeof(key) != TYPE_STRING:
			return _fail(ctx, "a key that is not a name", depth)
		# A key base lacks is added by a "=" node; any other node fails on the null base.
		copy[key] = _apply(copy.get(key), changes[key], ctx, depth + 1)
		if ctx.why != "":
			return null
	for key in node[2]:
		if json and typeof(key) != TYPE_STRING:
			return _fail(ctx, "a key to remove that is not a name", depth)
		if not copy.has(key) or changes.has(key):
			return _fail(ctx, "a key to remove that base lacks or that is also patched", depth)
		copy.erase(key)
	return copy


# Indices strictly ascending: no element is patched twice, so no value is copied again.
static func _apply_elements(base, node: Array, ctx: Dictionary, depth: int):
	if typeof(base) != TYPE_ARRAY:
		return _fail(ctx, "an elements patch for a value of type %d" % typeof(base), depth)
	if node.size() != 2 or typeof(node[1]) != TYPE_ARRAY:
		return _fail(ctx, "an elements patch of another shape", depth)
	var copy: Array = base.duplicate()
	var previous := -1
	for pair in node[1]:
		if typeof(pair) != TYPE_ARRAY or pair.size() != 2:
			return _fail(ctx, "an element that is not [index, node]", depth)
		var i := _index(pair[0], copy.size() - 1, ctx.mode)
		if i < 0:
			return _fail(ctx, "an element index out of range or not an int", depth)
		if i <= previous:
			return _fail(ctx, "element indices not ascending", depth)
		previous = i
		copy[i] = _apply(copy[i], pair[1], ctx, depth + 1)
		if ctx.why != "":
			return null
	return copy


static func _apply_splice(base, node: Array, ctx: Dictionary, depth: int):
	if typeof(base) != TYPE_ARRAY:
		return _fail(ctx, "a splice for a value of type %d" % typeof(base), depth)
	if node.size() != 4 or typeof(node[3]) != TYPE_ARRAY:
		return _fail(ctx, "a splice of another shape", depth)
	return _apply_splices(base, [SPLICES, [[node[1], node[2], node[3]]]], ctx, depth)


# Each splice's start at or after the end of the one before: base is copied once.
static func _apply_splices(base, node: Array, ctx: Dictionary, depth: int):
	if typeof(base) != TYPE_ARRAY:
		return _fail(ctx, "a splice for a value of type %d" % typeof(base), depth)
	if node.size() != 2 or typeof(node[1]) != TYPE_ARRAY or node[1].empty():
		return _fail(ctx, "splices of another shape", depth)
	var size: int = base.size()
	var copy := []
	var at := 0
	for n in node[1].size():
		var splice = node[1][n]
		if typeof(splice) != TYPE_ARRAY or splice.size() != 3 or typeof(splice[2]) != TYPE_ARRAY:
			return _fail(ctx, "a splice of another shape", depth)
		ctx.nodes += 1 if n > 0 else 0  # the node itself counted the first, as diff does
		if ctx.nodes > MAX_NODES:
			return _fail(ctx, "more than %d nodes" % MAX_NODES, depth)
		var start := _index(splice[0], size, ctx.mode)
		var deleted := _index(splice[1], size, ctx.mode)
		if start < 0 or deleted < 0 or start + deleted > size:
			return _fail(ctx, "a splice out of range", depth)
		if start < at:
			return _fail(ctx, "splices that overlap or do not ascend", depth)
		for i in range(at, start):
			copy.append(base[i])
		copy.append_array(splice[2])
		at = start + deleted
	for i in range(at, size):
		copy.append(base[i])
	return copy


static func _apply_edits(base, node: Array, ctx: Dictionary, depth: int):
	if typeof(base) != TYPE_ARRAY:
		return _fail(ctx, "edits for a value of type %d" % typeof(base), depth)
	var steps = edit_steps(node, base.size(), ctx.mode)
	if typeof(steps) == TYPE_STRING:
		return _fail(ctx, steps, depth)
	ctx.nodes += node[2].size()
	if ctx.nodes > MAX_NODES:
		return _fail(ctx, "more than %d nodes" % MAX_NODES, depth)
	var copy := []
	for step in steps:
		match step[0]:
			KEEP:
				for i in range(step[1], step[2]):
					copy.append(base[i])
			PATCH:
				copy.append(_apply(base[step[1]], node[1][step[2]][1], ctx, depth + 1))
				if ctx.why != "":
					return null
			INSERT:
				copy.append_array(node[2][step[1]][2])
	return copy


# The new list of an "e" node over a base list of size elements, in order: [KEEP, from, to],
# [PATCH, index, pair], [INSERT, splice, 0] (see KEEP); or why node does not fit such a list, as a
# String. Every reader of "e" follows these steps, so that all read one node alike. Checks the
# shape and the indices only (in mode, STRICT for parts), not the patched elements' nodes.
static func edit_steps(node, size: int, mode := STRICT):
	if typeof(node) != TYPE_ARRAY or node.size() != 3 or not _tag_is(node, EDITS):
		return "edits of another shape"
	var pairs = node[1]
	var splices = node[2]
	if typeof(pairs) != TYPE_ARRAY or typeof(splices) != TYPE_ARRAY:
		return "edits of another shape"
	if pairs.empty() or splices.empty():
		return "edits without patched elements or without splices"
	var patched := []
	for pair in pairs:
		if typeof(pair) != TYPE_ARRAY or pair.size() != 2:
			return "an element that is not [index, node]"
		var i := _index(pair[0], size - 1, mode)
		if i < 0:
			return "an element index out of range or not an int"
		if not patched.empty() and i <= patched.back():
			return "element indices not ascending"
		patched.append(i)
	var steps := []
	var at := 0
	var next := 0
	for s in splices.size():
		var splice = splices[s]
		if typeof(splice) != TYPE_ARRAY or splice.size() != 3 or typeof(splice[2]) != TYPE_ARRAY:
			return "a splice of another shape"
		var start := _index(splice[0], size, mode)
		var deleted := _index(splice[1], size, mode)
		if start < 0 or deleted < 0 or start + deleted > size:
			return "a splice out of range"
		if start < at:
			return "splices that overlap or do not ascend"
		next = _kept_steps(steps, at, start, patched, next)
		if next < patched.size() and patched[next] < start + deleted:
			return "a patched element inside a deleted range"
		steps.append([INSERT, s, 0])
		at = start + deleted
	_kept_steps(steps, at, size, patched, next)
	return steps


# Steps for base's elements from to to: kept, or patched (patched: the indices, next: the first
# not yet stepped); the next one not stepped after them.
static func _kept_steps(steps: Array, from: int, to: int, patched: Array, next: int) -> int:
	while from < to:
		if next < patched.size() and patched[next] < to:
			if patched[next] > from:
				steps.append([KEEP, from, patched[next]])
			steps.append([PATCH, patched[next], next])
			from = patched[next] + 1
			next += 1
		else:
			steps.append([KEEP, from, to])
			from = to
	return next


# An index from a patch from 0 to last: an int, or in AS_JSON also a float with an int's value (as
# JSON.parse gives it); -1 for anything else.
static func _index(value, last: int, mode: int) -> int:
	match typeof(value):
		TYPE_INT:
			return value if value >= 0 and value <= last else -1
		TYPE_REAL:
			if mode != AS_JSON or is_nan(value) or value < 0.0 or value > last:
				return -1
			if value != floor(value):
				return -1
			return int(value)
	return -1
