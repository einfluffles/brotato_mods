extends Reference
# Suite fx_client_perf: what applying the FX section costs a client per frame
# (sync/fx_client.gd), and that the cheaper apply draws the same. Static nodes against changing
# ones (relative, so CI does not depend on machine speed), the plan per snapshot pair, values
# that revert, a late texture, a twin whose texture type comes after its node, and a node whose
# parent returns from the pool. Views are made by hand: [spawn, values] per fx id, as
# FxClient.resolve leaves them.

const FxCodec := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_codec.gd")
const FxClient := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/fx_client.gd")
const SPRITE := ["Sprite", [], []]
const NODES := 85  # Kozmik's cap per helper
const PAIRS := 10
const ALPHAS := [0.1, 0.4, 0.7, 1.0]
const MIN_RATIO := 5.0  # static nodes cost at most a fifth of changing ones
const NET_ID := 5
const TEX_TYPE := 3

var t: Node
var _main: Node2D
var _tex: ImageTexture


func _init(test_mod: Node) -> void:
	t = test_mod


func run(_together: Node):
	_main = Node2D.new()
	t.add_child(_main)
	var img := Image.new()
	img.create(8, 8, false, Image.FORMAT_RGBA8)
	_tex = ImageTexture.new()
	_tex.create_from_image(img)
	_test_plan()
	_test_cost()
	_test_reverts()
	_test_late_texture()
	yield(_test_twin(), "completed")
	yield(_test_pooled_parent(), "completed")
	_main.queue_free()


# Values as resolve leaves them: a sprite's eleven, scale and alpha from step.
static func _values(i: int, step: int) -> Array:
	var values := []
	values.resize(FxCodec.PROPS.size())
	values[_prop("position")] = Vector2(i * 3, i * 2)
	values[_prop("rotation")] = 0.0
	values[_prop("scale")] = Vector2.ONE * (1.0 + step * 0.01)
	values[_prop("z_index")] = 0
	values[_prop("modulate")] = Color(1, 1, 1, 1.0 - step * 0.02)
	values[_prop("self_modulate")] = Color(1, 1, 1, 1)
	values[_prop("visible")] = true
	values[_prop("texture")] = 0
	values[_prop("frame")] = 0
	values[_prop("flip_h")] = false
	values[_prop("flip_v")] = false
	return values


# Snapshot views 0..count-1 of nodes sprites under main; changing: scale and alpha per view.
static func _views(nodes: int, count: int, changing: bool) -> Array:
	var views := []
	for n in count:
		var by_id := {}
		for i in nodes:
			by_id[i + 1] = [[0, FxCodec.Parent.MAIN, 0], _values(i, n if changing else 0)]
		views.append({"t": n * 33, "fx_by_id": by_id})
	return views


static func _client() -> FxClient:
	var client := FxClient.new()
	client.define(0, SPRITE.duplicate(true))
	return client


func _apply(client: FxClient, from: Dictionary, to: Dictionary, alpha: float) -> void:
	client.apply(_main, {}, {TEX_TYPE: _tex}, from, to, alpha)


# Per snapshot pair a changing sprite plans its two changing values, a static one nothing.
func _test_plan() -> void:
	var client := _client()
	var views := _views(NODES, 3, true)
	_apply(client, views[0], views[1], 1.0)
	_apply(client, views[1], views[2], 0.1)
	var blend_ok := client._busy.size() == NODES
	for record in client._busy:
		var blend: Array = record[FxClient.Rec.BLEND]
		blend_ok = blend_ok and blend.size() == 2 and blend.has(_prop("scale"))
		blend_ok = blend_ok and blend.has(_prop("modulate"))
		blend_ok = blend_ok and record[FxClient.Rec.SET].empty()
	t._check(blend_ok, "a changing sprite blends its 2 changing values of 11, nothing else")
	client.clear()
	client = _client()
	views = _views(NODES, 3, false)
	_apply(client, views[0], views[1], 1.0)
	var spawned := client._nodes.size()
	_apply(client, views[1], views[2], 0.1)
	t._check(
		spawned == NODES and client._busy.empty(),
		"a static sprite has nothing to set in the next pair (%d made, %d busy)" % [
			spawned, client._busy.size()
		]
	)
	client.clear()


# Frames over PAIRS pairs, ALPHAS each: static sprites cost a fraction of changing ones.
func _test_cost() -> void:
	var changing := _cost(true)
	var still := _cost(false)
	print("  info: %d sprites, apply per frame: 2 of 11 changing %.0f us, static %.0f us" % [
		NODES, changing, still
	])
	t._check(
		still * MIN_RATIO <= changing,
		"static sprites cost at most 1/%d of changing ones (%.0f us, %.0f us)" % [
			MIN_RATIO, still, changing
		]
	)


func _cost(changing: bool) -> float:
	var views := _views(NODES, PAIRS + 2, changing)
	var rounds := []
	for _r in 5:
		var client := _client()
		_apply(client, views[0], views[1], 0.5)
		var total := 0
		for n in range(1, PAIRS + 1):
			for alpha in ALPHAS:
				var start := OS.get_ticks_usec()
				_apply(client, views[n], views[n + 1], alpha)
				total += OS.get_ticks_usec() - start
		rounds.append(total / float(PAIRS * ALPHAS.size()))
		client.clear()
	rounds.sort()
	return rounds[rounds.size() / 2]


# A blended value that goes back, a set one that goes back, a pair left before its end.
func _test_reverts() -> void:
	var client := _client()
	var a := _values(0, 0)
	var b := _values(0, 10)
	b[_prop("visible")] = false
	var views := []
	for values in [a, b, a, a]:
		views.append({"t": views.size() * 33, "fx_by_id": {1: [[0, FxCodec.Parent.MAIN, 0], values]}})
	_apply(client, views[0], views[1], 0.5)
	var record = client._nodes.get(1)
	var node: Sprite = record[FxClient.Rec.NODE] if record != null else null
	if node == null:
		t._check(false, "the reverting sprite is made")
		return
	var scale_a: Vector2 = a[_prop("scale")]
	var scale_b: Vector2 = b[_prop("scale")]
	t._check(
		node.scale.is_equal_approx(scale_a.linear_interpolate(scale_b, 0.5)) and not node.visible,
		"halfway to b: scale halfway, visible as b"
	)
	_apply(client, views[1], views[2], 0.25)
	t._check(
		node.scale.is_equal_approx(scale_b.linear_interpolate(scale_a, 0.25)) and node.visible,
		"back to a, a quarter on: scale blends back from b, visible as a again"
	)
	_apply(client, views[2], views[3], 0.1)  # equal snapshots, the last pair left at 0.25
	t._check(
		node.scale == scale_a and node.modulate == a[_prop("modulate")],
		"two equal snapshots after a pair left early: the sprite shows them (%s)" % [node.scale]
	)
	t._check(client._busy.empty(), "and has nothing more to set")
	client.clear()


# A sprite under main whose texture type has not come: made without, set once the type comes,
# within the same snapshot pair.
func _test_late_texture() -> void:
	var client := _client()
	var values := _values(0, 0)
	values[_prop("texture")] = TEX_TYPE + 2  # type TEX_TYPE + 1, not defined yet
	var from := {"t": 0, "fx_by_id": {1: [[0, FxCodec.Parent.MAIN, 0], values]}}
	var to := {"t": 33, "fx_by_id": {1: [[0, FxCodec.Parent.MAIN, 0], values.duplicate()]}}
	var types := {TEX_TYPE: _tex}
	for alpha in [0.1, 0.4]:
		client.apply(_main, {}, types, from, to, alpha)
	var record = client._nodes.get(1)
	var node: Sprite = record[FxClient.Rec.NODE] if record != null else null
	t._check(node != null and node.texture == null, "a sprite whose type has not come shows without")
	types[TEX_TYPE + 1] = _tex
	client.apply(_main, {}, types, from, to, 0.7)
	t._check(node != null and node.texture == _tex, "its texture is set once the type comes")
	t._check(client._busy.empty(), "and nothing is left to set")
	client.clear()


# The puppet made its own glow; the host's comes with a texture whose TYPE_DEF arrives three
# frames after the node: the puppet's stands in, and no second one is made meanwhile.
func _test_twin():
	var client := _client()
	var pup := Node2D.new()
	_main.add_child(pup)
	var own := Sprite.new()
	own.texture = _tex
	pup.add_child(own)
	var values := _values(0, 0)
	values[_prop("texture")] = TEX_TYPE + 1
	var spawn := [0, FxCodec.Parent.ENTITY, NET_ID]
	var from := {"t": 0, "fx_by_id": {1: [spawn, values]}}
	var to := {"t": 33, "fx_by_id": {1: [spawn, values.duplicate()]}}
	var types := {}
	var entities := {NET_ID: pup}
	for alpha in [0.1, 0.4, 0.7]:
		client.apply(_main, entities, types, from, to, alpha)
		yield(t.get_tree(), "idle_frame")
	t._check(
		_sprites(pup) == 1 and client._nodes.empty() and client._twins.empty(),
		"while the texture type is unknown nothing is made under the puppet (%d)" % _sprites(pup)
	)
	types[TEX_TYPE] = _tex  # the TYPE_DEF
	client.apply(_main, entities, types, from, to, 1.0)
	yield(t.get_tree(), "idle_frame")
	var twin = client._twins.get(1)
	t._check(
		twin != null and twin[1] == own.get_instance_id() and not client._nodes.has(1),
		"then the puppet's own glow stands in for the host's"
	)
	t._check(_sprites(pup) == 1, "exactly one glow on the puppet (%d)" % _sprites(pup))
	client.clear()
	pup.queue_free()


# A puppet pooled and back: its FX node goes with it, comes back made again with the pair's
# values, and only once.
func _test_pooled_parent():
	var client := _client()
	var pup := Node2D.new()
	_main.add_child(pup)
	var spawn := [0, FxCodec.Parent.ENTITY, NET_ID]
	var a := _values(0, 0)
	var b := _values(0, 10)
	var from := {"t": 0, "fx_by_id": {1: [spawn, a]}}
	var to := {"t": 33, "fx_by_id": {1: [spawn, b]}}
	var entities := {NET_ID: pup}
	client.apply(_main, entities, {}, from, to, 0.5)
	var first = client._nodes.get(1)
	_main.remove_child(pup)  # pooled
	yield(t.get_tree(), "idle_frame")
	client.apply(_main, entities, {}, from, to, 0.6)
	t._check(
		first != null and not client._nodes.has(1) and client._busy.empty(),
		"a pooled puppet's FX node is dropped and not set"
	)
	_main.add_child(pup)
	client.apply(_main, entities, {}, from, to, 0.7)
	yield(t.get_tree(), "idle_frame")
	var record = client._nodes.get(1)
	var node: Sprite = record[FxClient.Rec.NODE] if record != null else null
	var expected: Vector2 = a[_prop("scale")].linear_interpolate(b[_prop("scale")], 0.7)
	t._check(
		node != null and node.get_parent() == pup and node.scale.is_equal_approx(expected),
		"back from the pool it is made again with the pair's values"
	)
	t._check(_sprites(pup) == 1, "once (%d)" % _sprites(pup))
	client.clear()
	pup.queue_free()


static func _sprites(node: Node) -> int:
	var count := 0
	for child in node.get_children():
		if child is Sprite and not child.is_queued_for_deletion():
			count += 1
	return count


static func _prop(name: String) -> int:
	for i in FxCodec.PROPS.size():
		if FxCodec.PROPS[i][0] == name:
			return i
	return -1
