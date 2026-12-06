extends Reference
# Client: the zone decor that bodies trample. The jungle's ferns (SpriteDestructible) stand among
# the entities, drawn over the consumables, until a body enters their area: then the game swaps
# in a flattened sprite and moves them into the ground (destroy_sprite). Puppets have no physics
# layers (sync/puppet_entity.gd), so on a client nothing but the holes would flatten them and
# dropped fruit would sit under upright ferns. Here every puppet whose layer (before puppetize)
# the fern's area watches flattens it once it comes within reach: the fern's circle plus the
# body's. No bytes: the layout is the host's (sync/zone_layout.gd), and a client that comes into
# a running battle lays down the ferns the host has flattened (BATTLE_START's zone_flat). One
# instance per battle.

enum Fern { NODE, CENTER, RADIUS, MASK }

const PuppetEntity := preload(
	"res://mods-unpacked/einfluffles-BrotatoTogether/sync/puppet_entity.gd"
)
const ZoneLayout := preload("res://mods-unpacked/einfluffles-BrotatoTogether/sync/zone_layout.gd")
const CELL := 64.0  # px; a fern's circle is 19
const STEP_MSEC := 33  # between two checks: an enemy at 400 px/s moves 13 px, a reach is 30+
const DEFAULT_RADIUS := 16.0  # a body without a shape of a known kind
const DEFAULT_FERN_RADIUS := 19.0  # fern.tscn's circle

var upright := 0  # ferns not flattened yet (by this or by the game's own areas: the holes)
var _cells := {}  # Vector2 (cell) -> Array of Fern records
var _cell_of := {}  # a fern's instance id -> its cell, while it stands
var _reach := 0.0  # the largest fern circle
var _bodies := {}  # instance id -> [layer, radius, shape node] (layer 0: tramples nothing)
var _next_msec := 0


# main: the puppet battle after its _ready (the decor is placed then). flat: the numbers of the
# ferns the host has flattened (BattleScene.start_flat).
func setup(main: Node, flat := {}) -> void:
	var container = main.get("_entities_container")
	if not is_instance_valid(container):
		return
	for child in container.get_children():
		if ZoneLayout.is_fern(child):
			_add(child)
	lay_down(flat)


# Flattens the standing ferns with these numbers (a resync's BATTLE_START, or setup's).
func lay_down(flat: Dictionary) -> void:
	if flat.empty():
		return
	for cell in _cells.keys():
		var records: Array = _cells[cell]
		for i in range(records.size() - 1, -1, -1):
			var fern = records[i][Fern.NODE]
			if (
				is_instance_valid(fern)
				and fern.has_meta(ZoneLayout.FERN_META)
				and flat.has(fern.get_meta(ZoneLayout.FERN_META))
			):
				_remove(cell, i)
				_flatten(fern)


func _add(fern: Node2D) -> void:
	var area: Area2D = fern.area2d
	if not area.monitoring:
		return
	var center := fern.global_position
	var radius := DEFAULT_FERN_RADIUS
	for child in area.get_children():
		if child is CollisionShape2D and child.shape != null:
			center = child.global_position
			radius = _shape_radius(child)
			break
	var record := [fern, center, radius, area.collision_mask]
	var cell := _cell(center)
	if not _cells.has(cell):
		_cells[cell] = []
	_cells[cell].append(record)
	_cell_of[fern.get_instance_id()] = cell
	_reach = max(_reach, radius)
	upright += 1
	# The game's own flattening (a hole's body at the wave's start): out of the count at once.
	area.connect("body_entered", self, "_on_body_entered", [fern.get_instance_id()])


func _on_body_entered(_body, fern_id: int) -> void:
	var cell = _cell_of.get(fern_id)
	if cell == null:
		return
	var records: Array = _cells[cell]
	for i in records.size():
		var fern = records[i][Fern.NODE]
		if is_instance_valid(fern) and fern.get_instance_id() == fern_id:
			_remove(cell, i)
			return


func _remove(cell: Vector2, i: int) -> void:
	var records: Array = _cells[cell]
	var fern = records[i][Fern.NODE]
	if is_instance_valid(fern):
		_cell_of.erase(fern.get_instance_id())
	records.remove(i)
	upright -= 1


# entities: the puppets (net id -> node), players: main._players.
func step(entities: Dictionary, players: Array, now_msec: int) -> void:
	if upright <= 0 or now_msec < _next_msec:
		return
	_next_msec = now_msec + STEP_MSEC
	for node in entities.values():
		_check(node)
	for player in players:
		_check(player)


func _check(node) -> void:
	if not is_instance_valid(node):
		return
	var body = _bodies.get(node.get_instance_id())
	if body == null:
		body = _body(node)
		_bodies[node.get_instance_id()] = body
	if body[0] == 0:  # most puppets: projectiles, pickups, trees
		return
	var dead = node.get("dead")
	if not node.visible or dead is bool and dead or not node.is_inside_tree():
		return
	var at: Vector2 = body[2].global_position if is_instance_valid(body[2]) else node.global_position
	var radius: float = body[1]
	var reach := radius + _reach
	var low := _cell(at - Vector2(reach, reach))
	var high := _cell(at + Vector2(reach, reach))
	for x in range(int(low.x), int(high.x) + 1):
		for y in range(int(low.y), int(high.y) + 1):
			var cell := Vector2(x, y)
			var records = _cells.get(cell)
			if records == null:
				continue
			for i in range(records.size() - 1, -1, -1):
				var fern: Array = records[i]
				var touch: float = fern[Fern.RADIUS] + radius
				if (
					fern[Fern.MASK] & body[0] != 0
					and at.distance_squared_to(fern[Fern.CENTER]) < touch * touch
				):
					_remove(cell, i)
					_flatten(fern[Fern.NODE])


# The game's own: also flattened by one of the client's bodies (the hole layout) or freed.
static func _flatten(fern) -> void:
	if is_instance_valid(fern) and fern.area2d.monitoring:
		fern.destroy_sprite()


static func _body(node: Node) -> Array:
	var layer := 0
	if node.has_meta(PuppetEntity.LAYER_META):
		layer = node.get_meta(PuppetEntity.LAYER_META)
	var shape = node.get("_collision")
	if not shape is CollisionShape2D or shape.shape == null:
		return [layer, DEFAULT_RADIUS, null]
	return [layer, _shape_radius(shape), shape]


# How far the shape reaches from its center: a capsule's round end, a rectangle's longer half.
static func _shape_radius(node: CollisionShape2D) -> float:
	var shape: Shape2D = node.shape
	var scale := node.global_scale
	var factor: float = max(abs(scale.x), abs(scale.y))
	if shape is CircleShape2D:
		return shape.radius * factor
	if shape is CapsuleShape2D:
		return (shape.radius + shape.height / 2.0) * factor
	if shape is RectangleShape2D:
		return max(shape.extents.x, shape.extents.y) * factor
	return DEFAULT_RADIUS


static func _cell(at: Vector2) -> Vector2:
	return Vector2(floor(at.x / CELL), floor(at.y / CELL))
