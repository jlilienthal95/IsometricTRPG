class_name AbilityLine
extends RefCounted

# =============================================================================
# Straight-line ability shapes (AbilityData.RangeShape.STRAIGHT).
#
# A line runs from the caster in one of the four cardinal directions, one
# GROUND position at a time, landing on whatever surface tile sits there, so it
# climbs and drops with the terrain. Cells are elevation-shifted (a tile n
# levels up sits at (x - n, y - n, z + n)), so the ground position under a cell
# is its "footprint" (x + z, y + z); stepping the footprint, then finding the
# surface at it, is what makes the line follow elevation correctly.
#
# Length: the ability's max_range (tiles). Cells closer than min_range are
# passed through but not affected. Unless the ability ignores_elevation, a rise
# or drop bigger than max_elevation_difference stops the line (a cliff wall).
# The map edge always stops it.
#
# Shared by targeting (TurnContext), the executor (who gets hit, in order),
# the path visual, and the AI, so all four always agree on the same tiles.
# =============================================================================

# directions are Direction.Cardinal: the same values knockback, sliding and
# effect headings use, so a line's direction passes straight through

static func is_line_ability(ability: AbilityData) -> bool:
	return ability != null and ability.range_shape == AbilityData.RangeShape.STRAIGHT

# the ground position under a cell, independent of its elevation
static func footprint(cell: Vector3i) -> Vector2i:
	return Vector2i(cell.x + cell.z, cell.y + cell.z)

# the walkable-surface cell at a ground position: the highest real tile there
# (object tops are skipped; the object itself occupies the tile below), or null
static func surface_cell(grid: BattleGrid, ground: Vector2i):
	for z in range(Constants.MAX_ELEVATION, -1, -1):
		var cell := Vector3i(ground.x - z, ground.y - z, z)
		var tile := grid.get_tile(cell)
		if tile != null and not tile.is_object_top:
			return cell
	return null

# the cells a line covers from origin in direction, in travel order
static func cells(grid: BattleGrid, origin: Vector3i, direction: Direction.Cardinal, ability: AbilityData) -> Array[Vector3i]:
	var result: Array[Vector3i] = []
	if direction == Direction.NONE:
		return result
	var ground := footprint(origin)
	var offset := Direction.to_vector(direction)
	var ground_step := Vector2i(offset.x, offset.y)
	var prev_z := _ground_z(grid, origin)
	for step in range(1, ability.max_range + 1):
		ground += ground_step
		var cell = surface_cell(grid, ground)
		if cell == null:
			break	# off the map
		if not ability.ignores_elevation and absi(cell.z - prev_z) > ability.max_elevation_difference:
			break	# a wall (or a drop) the ability can't pass
		if step >= ability.min_range:
			result.append(cell)
		prev_z = cell.z
	return result

# every direction's line from origin: { Direction.Cardinal: Array[Vector3i] },
# directions with no cells left out
static func all_lines(grid: BattleGrid, origin: Vector3i, ability: AbilityData) -> Dictionary:
	var lines := {}
	for direction in Direction.ALL:
		var line := cells(grid, origin, direction, ability)
		if not line.is_empty():
			lines[direction] = line
	return lines

# which cardinal direction a target cell lies in from origin (dominant axis of
# the footprint delta). NONE when they share a footprint.
static func direction_to(origin: Vector3i, target: Vector3i) -> Direction.Cardinal:
	return Direction.between(origin, target)

# the elevation the caster stands at: a unit on an object top is level with the
# top, but the line starts from the ground under it
static func _ground_z(grid: BattleGrid, origin: Vector3i) -> int:
	var tile := grid.get_tile(origin)
	if tile != null and tile.is_object_top:
		return tile.object_base.z
	return origin.z
