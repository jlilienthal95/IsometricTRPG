class_name Pathfinder
extends Node

var _grid: BattleGrid = null

func setup(grid: BattleGrid) -> void:
	_grid = grid

# public interface
func get_cells_in_range(origin: Vector3i, query: RangeQuery, acting_unit: Unit = null) -> Dictionary:
	var result = _run_dijkstra(origin, query, acting_unit)
	var visited = result[0]
	var reachable: Dictionary = {} # Vector3i : target_isValid

	# enemy-occupied cells the unit could otherwise reach. They block movement,
	# so Dijkstra never visits them. They're still shown (red, invalid) so an
	# enemy in range reads the same as an ally you can't stop on, instead of
	# showing as a gap in the range
	for cell: Vector3i in result[2].keys():
		if result[2][cell] >= query.min_range:
			reachable[cell] = false
	
	for cell: Vector3i in visited.keys():
		var cost = visited[cell]
		if cost < query.min_range:
			continue
		if cost > query.max_range:
			continue
		if cell == origin:
			continue

		reachable[cell] = true

		if query.requires_unit and not _grid.is_cell_occupied(cell):
			reachable[cell] = false
			continue
		if query.requires_empty and _grid.is_cell_occupied(cell):
			reachable[cell] = false
			continue

	return reachable

func get_movement_path(origin: Vector3i, destination: Vector3i, query: RangeQuery, acting_unit: Unit = null) -> Array[MovementStep]:
	var result = _run_dijkstra(origin, query, acting_unit, destination)
	var came_from = result[1]
	
	if not came_from.has(destination) and destination != origin:
		push_error("Pathfinder: no path found to destination: " + str(destination))
		return []
	
	# walk backwards from destination to origin
	var raw_path: Array[Vector3i] = []
	var current = destination
	while current != origin:
		raw_path.append(current)
		current = came_from[current]
	raw_path.reverse()
	
	# convert to MovementSteps
	return generate_movement_steps(origin, raw_path)

# the walk to every cell in range, from one search: { cell: cells in order }.
# The same walks get_movement_path would give
func get_paths(origin: Vector3i, query: RangeQuery, acting_unit: Unit = null) -> Dictionary:
	var came_from: Dictionary = _run_dijkstra(origin, query, acting_unit)[1]
	var paths := {}
	for destination: Vector3i in came_from:
		var path: Array[Vector3i] = []
		var current: Vector3i = destination
		while current != origin:
			path.append(current)
			current = came_from[current]
		path.reverse()
		paths[destination] = path
	return paths

# Like get_movement_path but also returns the path's total move cost, so callers
# stitching multiple legs together (waypoint routing) can budget against range.
# Returns { "steps": Array[MovementStep], "cost": int } — cost -1 = no path.
func get_movement_path_with_cost(origin: Vector3i, destination: Vector3i, query: RangeQuery, acting_unit: Unit = null) -> Dictionary:
	var empty: Array[MovementStep] = []
	if destination == origin:
		return {"steps": empty, "cost": 0}
	var result = _run_dijkstra(origin, query, acting_unit, destination)
	var visited = result[0]
	var came_from = result[1]
	if not came_from.has(destination):
		return {"steps": empty, "cost": -1}

	var raw_path: Array[Vector3i] = []
	var current = destination
	while current != origin:
		raw_path.append(current)
		current = came_from[current]
	raw_path.reverse()
	return {"steps": generate_movement_steps(origin, raw_path), "cost": int(visited.get(destination, -1))}

# private helpers
func _run_dijkstra(origin: Vector3i, query: RangeQuery, acting_unit: Unit = null, destination: Vector3i = Vector3i(9999, 9999, 9999)) -> Array:
	var visited: Dictionary = {}
	var came_from: Dictionary = {}
	var enemy_blocked: Dictionary = {}	# Vector3i -> cost: in range, rejected only because an enemy is on it
	var queue: Array = []
	
	visited[origin] = 0
	queue.append([origin, 0])
	
	while queue.size() > 0:
		# always process lowest cost first
		var lowest_idx = 0
		for i in range(queue.size()):
			if queue[i][1] < queue[lowest_idx][1]:
				lowest_idx = i
		var current = queue[lowest_idx]
		queue.remove_at(lowest_idx)
		
		var cell: Vector3i = current[0]
		var cost: int = current[1]
		
		# early exit if we reached the destination
		if cell == destination:
			break
		
		if cost >= query.max_range:
			continue
		
		for neighbor in _get_neighbors(cell):
			if visited.has(neighbor):
				continue
			var tile = _grid.get_tile(neighbor)
			if tile == null:
				continue
			if not _passes_filters(neighbor, cell, query, acting_unit):
				if query.blocked_by_enemies and _passes_filters(neighbor, cell, query, acting_unit, true):
					var blocked_cost = cost + _calculate_move_cost(neighbor, cell, query)
					if blocked_cost <= query.max_range and blocked_cost < enemy_blocked.get(neighbor, 1 << 30):
						enemy_blocked[neighbor] = blocked_cost
				continue
			# an ally can be walked past, but not where ice or wind would leave the
			# walker nowhere to go. Shown like any tile in range it can't take
			if query.blocked_by_enemies and _would_strand(neighbor, cell, acting_unit):
				var stranded_cost = cost + _calculate_move_cost(neighbor, cell, query)
				if stranded_cost <= query.max_range and stranded_cost < enemy_blocked.get(neighbor, 1 << 30):
					enemy_blocked[neighbor] = stranded_cost
				continue
			var move_cost = _calculate_move_cost(neighbor, cell, query)
			var new_cost = cost + move_cost
			visited[neighbor] = new_cost
			came_from[neighbor] = cell
			queue.append([neighbor, new_cost])
	
	return [visited, came_from, enemy_blocked]

# ignore_enemies: evaluate every rule except enemy blocking. Used to tell "an
# enemy stands here" apart from "this tile is unreachable anyway".
func _passes_filters(neighbor: Vector3i, cell: Vector3i, query: RangeQuery, acting_unit: Unit, ignore_enemies: bool = false) -> bool:
	var tile = _grid.get_tile(neighbor)
	# _grid.is_walkable folds in non-walkable objects (a barrel blocks the tile
	# it sits on; a crate does not) — never read tile.is_walkable directly here
	if query.blocked_by_unwalkable and not _grid.is_walkable(neighbor):
		return false
	if query.blocked_by_enemies and not ignore_enemies and _grid.is_cell_occupied(neighbor):
		var occupant = _grid.get_unit_at(neighbor)
		if occupant != null and not _is_ally(occupant, acting_unit):
			return false
	if query.blocked_by_allies and _grid.is_cell_occupied(neighbor):
		var occupant = _grid.get_unit_at(neighbor)
		if occupant != null and _is_ally(occupant, acting_unit):
			return false
	if not query.ignore_elevation:
		var elevation_diff := absf(_grid.height(neighbor) - _grid.height(cell))
		if elevation_diff > query.jump_height:
			return false
	return true
	
# stepping from `from` onto an ally's tile where a force would act on the walker
# with no free tile to push it onto. Ice carries it the way it's walking, so
# this depends on the approach; wind blows its own way and can't lift the immune
func _would_strand(cell: Vector3i, from: Vector3i, acting_unit: Unit) -> bool:
	var tile: BattleTileData = _grid.get_tile(cell)
	if acting_unit == null or tile.unit_ref == null or tile.unit_ref == acting_unit:
		return false
	var pushes: Array[Direction.Cardinal] = []
	if tile.has_effect(EffectId.Id.SLIPPERY):
		pushes.append(Direction.between(from, cell))
	if tile.has_effect(EffectId.Id.WINDY) and not acting_unit.data.immunities.has(EffectId.Id.FEATHER):
		pushes.append(tile.get_effect(EffectId.Id.WINDY).direction)
	return pushes.any(func(direction): return direction != Direction.NONE \
		and not ForcedMovement.has_room(_grid, cell, direction, acting_unit))

func generate_movement_steps(origin: Vector3i, raw_path: Array[Vector3i]) -> Array[MovementStep]:
	var steps: Array[MovementStep] = []
	var prev = origin
	for cell in raw_path:
		var step = MovementStep.new()
		step.cell = cell
		step.elevation_delta = cell.z - prev.z
		# a half step is walked over; a full level or more is a jump
		step.is_jump = absf(_grid.height(cell) - _grid.height(prev)) >= 1.0
		var tile = _grid.get_tile(cell)
		step.terrain_type = tile.terrain_type if tile else 0
		steps.append(step)
		prev = cell
	return steps

func _calculate_move_cost(neighbor: Vector3i, cell: Vector3i, query: RangeQuery) -> int:
	var tile = _grid.get_tile(neighbor)
	var move_cost: int = _get_move_cost(tile) if query.respect_terrain_cost else 1
	if neighbor.x == cell.x and neighbor.y == cell.y:
		move_cost += 1
	return move_cost

func _get_neighbors(cell: Vector3i) -> Array[Vector3i]:
	var neighbors: Array[Vector3i] = []
	
	# cardinal neighbors at same elevation
	for direction in Direction.ALL:
		neighbors.append(Direction.step(cell, direction))
	
	# elevation neighbors
	for n in range(1, 15):
		neighbors.append(Vector3i(cell.x - (n+1), cell.y - n, cell.z + n))	# front up
		neighbors.append(Vector3i(cell.x - (n-1), cell.y - n, cell.z + n))	# behind up
		neighbors.append(Vector3i(cell.x - n, cell.y - (n+1), cell.z + n))	# left up
		neighbors.append(Vector3i(cell.x - n, cell.y - (n-1), cell.z + n))	# right up
		neighbors.append(Vector3i(cell.x + (n+1), cell.y + n, cell.z - n))	# front down
		neighbors.append(Vector3i(cell.x + (n-1), cell.y + n, cell.z - n))	# behind down
		neighbors.append(Vector3i(cell.x + n, cell.y + (n+1), cell.z - n))	# left down
		neighbors.append(Vector3i(cell.x + n, cell.y + (n-1), cell.z - n))	# right down
	
	# same xy vertical
	neighbors.append(Vector3i(cell.x, cell.y, cell.z + 1))
	neighbors.append(Vector3i(cell.x, cell.y, cell.z - 1))
	
	return neighbors

func _is_ally(unit_a: Unit, unit_b: Unit) -> bool:
	if unit_a == null or unit_b == null:
		return false
	return unit_a == unit_b or unit_a.data.is_ally_of(unit_b.data)

func _get_move_cost(tile: BattleTileData) -> int:
	match tile.terrain_type:
		BattleTileData.TerrainType.NORMAL:	return 1
		#BattleTileData.TerrainType.SAND:	return 2
		#BattleTileData.TerrainType.FOREST:	return 3
		#BattleTileData.TerrainType.WATER:	return 2
		#BattleTileData.TerrainType.ICE:		return 1
		#BattleTileData.TerrainType.LAVA:	return 2
		#BattleTileData.TerrainType.ROCK:	return 3
		_:									return 1

func build_move_query(unit_data: UnitData, is_player: bool) -> RangeQuery:
	return RangeQuery.for_movement(unit_data)

func build_ability_query(ability_data: AbilityData) -> RangeQuery:
	var query = RangeQuery.new()
	query.show_full_range = true
	query.max_range = ability_data.max_range
	query.min_range = ability_data.min_range
	query.ignore_elevation = ability_data.ignores_elevation
	query.jump_height = ability_data.max_elevation_difference
	return query
	
func debug_reachable(origin: Vector3i, query: RangeQuery, acting_unit: Unit = null) -> void:
	var result = _run_dijkstra(origin, query, acting_unit)
	var visited = result[0]
	
	var by_elevation: Dictionary = {}
	for cell in visited.keys():
		var cost = visited[cell]
		if not by_elevation.has(cell.z):
			by_elevation[cell.z] = []
		by_elevation[cell.z].append([cell, cost])
	
	#for elev in by_elevation.keys():
