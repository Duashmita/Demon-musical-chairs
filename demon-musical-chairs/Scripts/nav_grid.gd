extends RefCounted
class_name NavGrid
## The map of where mannequins can walk, and pathfinding on it.
##
## The level is made of 32x32 tiles. A tile is walkable if it is floor on the
## "Ground" layer or on a visible bridge layer. The cliff faces under each
## platform and the brick sides of bridges are not floor. Each bridge joins
## its platforms at the tiles under its two end markers (PathPoints/Bridges).
##
## Positions come in two kinds:
##   cell  = Vector2i tile coordinate, e.g. (14, 4)
##   point = Vector2 pixel position in the world, e.g. (464.0, 128.0)
## cell_of() and world_of() convert between them.
##
## Pathfinding uses Godot's AStarGrid2D. find_path() returns a list of world
## points to walk through, one per tile.

## Rows of the tileset image (art/tilesets/tileset.tres) that are NOT floor:
## row 5 is the cliff face under platforms, row 13 the brick side of bridges.
const BLOCKED_ATLAS_ROWS := [5, 13]

## The four straight directions, used for neighbour checks.
const SIDES := [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]

## Godot's A* pathfinder over the tile grid.
var astar := AStarGrid2D.new()
## The level's Ground layer; all cell <-> point conversions go through it.
var ground: TileMapLayer
## Every walkable cell, stored as dictionary keys (value is always true).
var walkable := {}
## Walkable cells that are bridge tiles (subset of `walkable`).
var bridge_cells := {}
## Walkable cells on the Ground layer only (no bridges). Used for spawning.
var floor_cells: Array[Vector2i] = []


## Work out which cells are walkable and set up the pathfinder.
## `bridge_layers` are the TileMapLayers under the level's Bridges node;
## hidden ones are skipped. `blocked_points` are world points that should
## not be walkable (the music box). `bridge_ends` says where each bridge
## meets a platform: bridge name -> list of world points. These come from
## the invisible markers in the level's PathPoints/Bridges node.
func build(ground_layer: TileMapLayer, bridge_layers: Array, blocked_points: Array,
		bridge_ends: Dictionary) -> void:
	ground = ground_layer
	walkable.clear()
	bridge_cells.clear()
	floor_cells.clear()

	# 1. Platform floor from the Ground layer.
	for c in ground.get_used_cells():
		if _is_floor(ground, c):
			walkable[c] = true
			floor_cells.append(c)

	for layer in bridge_layers:
		if not layer.is_visible_in_tree():
			continue   # hidden bridge = not there

		# 2. The floor tiles of this bridge. A bridge layer can be offset
		#    from Ground, so convert each of its cells through world space.
		var this_bridge: Array[Vector2i] = []
		for c in layer.get_used_cells():
			if _is_floor(layer, c):
				var cell := cell_of(layer.to_global(layer.map_to_local(c)))
				walkable[cell] = true
				bridge_cells[cell] = true
				this_bridge.append(cell)

		# 3. Join the bridge to the platforms at its ends. A vertical bridge
		#    ends against a platform's cliff face, which isn't floor, so the
		#    tile under each end marker is made walkable: it's the step from
		#    the bridge up onto the platform.
		if bridge_ends.has(layer.name):
			for end_point in bridge_ends[layer.name]:
				walkable[cell_of(end_point)] = true
		else:
			# No markers for this bridge (e.g. a newly added one): fall back
			# to opening every platform tile the bridge touches.
			for cell in this_bridge:
				for side in SIDES:
					if ground.get_cell_source_id(cell + side) != -1:
						walkable[cell + side] = true

	# 4. The music box stands on the floor; mannequins walk around it.
	for p in blocked_points:
		walkable.erase(cell_of(p))

	# 5. Set up A*: a rectangle covering every walkable cell, with everything
	#    solid except the walkable cells.
	if walkable.is_empty():
		return
	var top_left: Vector2i = walkable.keys()[0]
	var bottom_right: Vector2i = top_left
	for c in walkable:
		top_left = Vector2i(mini(top_left.x, c.x), mini(top_left.y, c.y))
		bottom_right = Vector2i(maxi(bottom_right.x, c.x), maxi(bottom_right.y, c.y))
	astar = AStarGrid2D.new()
	astar.region = Rect2i(top_left, bottom_right - top_left + Vector2i.ONE)
	# Diagonal steps are allowed, but never cutting past a wall corner.
	astar.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_ONLY_IF_NO_OBSTACLES
	astar.update()
	astar.fill_solid_region(astar.region, true)
	for c in walkable:
		astar.set_point_solid(c, false)


## True if tile `c` on `layer` is floor (not a cliff face or brick side).
func _is_floor(layer: TileMapLayer, c: Vector2i) -> bool:
	var atlas_row := layer.get_cell_atlas_coords(c).y
	return not BLOCKED_ATLAS_ROWS.has(atlas_row)


## World point -> the cell it is in.
func cell_of(point: Vector2) -> Vector2i:
	return ground.local_to_map(ground.to_local(point))


## Cell -> the world point at its centre.
func world_of(cell: Vector2i) -> Vector2:
	return ground.to_global(ground.map_to_local(cell))


## True if a mannequin's feet can be at this world point.
func is_walkable_point(point: Vector2) -> bool:
	return walkable.has(cell_of(point))


## The walkable cell closest to `cell` (itself if it is walkable).
## Mannequins standing right on an edge can be just outside the floor, so
## paths start from the nearest real floor cell. Returns `cell` unchanged if
## nothing walkable is within 3 cells.
func nearest_walkable(cell: Vector2i) -> Vector2i:
	var best := cell
	var best_dist := INF
	for dx in range(-3, 4):
		for dy in range(-3, 4):
			var c := cell + Vector2i(dx, dy)
			var dist: float = Vector2(dx, dy).length()
			if walkable.has(c) and dist < best_dist:
				best = c
				best_dist = dist
	return best


## Path from world point `from` to world point `to`, as a list of world
## points to walk through. The last point is `to` itself, so a mannequin
## ends exactly on a chair's centre. Empty if there is no way there.
func find_path(from: Vector2, to: Vector2) -> PackedVector2Array:
	var path := PackedVector2Array()
	var start := nearest_walkable(cell_of(from))
	var goal := nearest_walkable(cell_of(to))
	if not walkable.has(start) or not walkable.has(goal):
		return path
	for cell in astar.get_id_path(start, goal):
		path.append(world_of(cell))
	if path.is_empty():
		return path
	path.remove_at(0)        # that's the cell we are already standing in
	path.append(to)          # finish on the exact target point
	return path


## Total walking distance in pixels from `from` along `path`.
static func path_length(from: Vector2, path: PackedVector2Array) -> float:
	var total := 0.0
	var previous := from
	for p in path:
		total += previous.distance_to(p)
		previous = p
	return total


## Every walkable cell you can walk to from `start` (flood fill).
## Used to tell which parts of the map are joined up by visible bridges.
func reachable_from(start: Vector2i) -> Dictionary:
	start = nearest_walkable(start)
	var seen := {start: true}
	var to_visit: Array[Vector2i] = [start]
	while not to_visit.is_empty():
		var c: Vector2i = to_visit.pop_back()
		for side in SIDES:
			var next: Vector2i = c + side
			if walkable.has(next) and not seen.has(next):
				seen[next] = true
				to_visit.append(next)
	return seen


## Path to a random spot you can reach, between 32 and `max_dist` pixels
## away. NPCs use this to wander while the music plays.
func random_path_near(from: Vector2, max_dist: float) -> PackedVector2Array:
	var options: Array[Vector2i] = []
	for c in reachable_from(cell_of(from)):
		var dist: float = world_of(c).distance_to(from)
		if dist >= 32.0 and dist <= max_dist:
			options.append(c)
	if options.is_empty():
		return PackedVector2Array()
	return find_path(from, world_of(options.pick_random()))
