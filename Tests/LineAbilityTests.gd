class_name LineAbilityTests
extends TestSuite

# AbilityLine: straight-line ability shapes that follow terrain elevation, and
# the targeting built on them (TurnContext: every line tile selectable, one AI
# choice per direction).

func _init() -> void:
	suite_name = "LineAbility"

func run() -> void:
	_test_flat_line()
	_test_elevation()
	_test_direction_and_targeting()
	_test_column()
	_test_column_targeting()

func _line_ability(max_range: int = 99, min_range: int = 1) -> AbilityData:
	var ability = AbilityData.new()
	ability.range_shape = AbilityData.RangeShape.STRAIGHT
	ability.max_range = max_range
	ability.min_range = min_range
	ability.max_elevation_difference = 1
	return ability

func _test_flat_line() -> void:
	var grid = TestSuite.make_flat_grid(6, 3)
	var origin := Vector3i(0, 1, 0)
	var full := AbilityLine.cells(grid, origin, Direction.SE, _line_ability())
	check_eq(full, [Vector3i(1, 1, 0), Vector3i(2, 1, 0), Vector3i(3, 1, 0), Vector3i(4, 1, 0), Vector3i(5, 1, 0)], "flat: runs to the map edge")
	check_eq(AbilityLine.cells(grid, origin, Direction.SE, _line_ability(3)).size(), 3, "flat: max_range caps the length")
	check_eq(AbilityLine.cells(grid, origin, Direction.SE, _line_ability(3, 2)), [Vector3i(2, 1, 0), Vector3i(3, 1, 0)], "flat: min_range skips the first tiles")
	check(AbilityLine.cells(grid, origin, Direction.NW, _line_ability()).is_empty(), "flat: off the edge = empty line")
	check(AbilityLine.cells(grid, origin, Direction.NONE, _line_ability()).is_empty(), "flat: no direction = empty line")
	grid.free()

# a raised tile two levels up sits at footprint (3,1): cell (3-2, 1-2, 2)
func _test_elevation() -> void:
	var grid = TestSuite.make_flat_grid(6, 3)
	grid._grid.erase(Vector3i(3, 1, 0))
	var raised = BattleTileData.new()
	raised.is_walkable = true
	grid.add_tile(Vector3i(1, -1, 2), raised)
	var origin := Vector3i(0, 1, 0)

	var blocked := AbilityLine.cells(grid, origin, Direction.SE, _line_ability())
	check_eq(blocked, [Vector3i(1, 1, 0), Vector3i(2, 1, 0)], "elevation: a 2-level wall stops a jump-1 line")

	var climbing := _line_ability()
	climbing.max_elevation_difference = 2
	check_eq(AbilityLine.cells(grid, origin, Direction.SE, climbing),
		[Vector3i(1, 1, 0), Vector3i(2, 1, 0), Vector3i(1, -1, 2), Vector3i(4, 1, 0), Vector3i(5, 1, 0)],
		"elevation: the line climbs onto the raised tile and drops back down")

	var ignoring := _line_ability()
	ignoring.ignores_elevation = true
	check_eq(AbilityLine.cells(grid, origin, Direction.SE, ignoring).size(), 5, "elevation: ignores_elevation passes any height")
	check_eq(AbilityLine.footprint(Vector3i(1, -1, 2)), Vector2i(3, 1), "footprint: elevation-shifted cell maps back to its ground position")
	grid.free()

func _test_direction_and_targeting() -> void:
	var grid = TestSuite.make_flat_grid(5, 5)
	var origin := Vector3i(2, 2, 0)
	check_eq(AbilityLine.direction_to(origin, Vector3i(4, 2, 0)), Direction.SE, "direction: +x is SE")
	check_eq(AbilityLine.direction_to(origin, Vector3i(2, 0, 0)), Direction.NE, "direction: -y is NE")
	check_eq(AbilityLine.direction_to(origin, Vector3i(1, -1, 2)), Direction.SE, "direction: read from footprints, not raw elevated coords")

	var pathfinder = Pathfinder.new()
	pathfinder.setup(grid)
	var context = TurnContext.new()
	context.select_ability(_line_ability(), pathfinder, origin)
	check_eq(context.reachable_target_cells.size(), 8, "targeting: every tile of all four lines is selectable (4 x 2)")
	check_eq(context.line_for_cell(Vector3i(4, 2, 0)), [Vector3i(3, 2, 0), Vector3i(4, 2, 0)], "targeting: hovering a tile picks its whole line")
	check_eq(context.target_choices().size(), 4, "targeting: the AI gets one choice per direction")
	pathfinder.free()
	grid.free()

func _column_ability() -> AbilityData:
	var ability := _line_ability(4, 0)
	ability.line_through_target = true
	ability.ignores_elevation = true
	ability.effects[EffectId.Id.WINDY] = 0
	return ability

func _test_column() -> void:
	var grid = TestSuite.make_flat_grid(5, 4)
	var through := Vector3i(2, 1, 0)
	check_eq(AbilityLine.column(grid, through, Direction.SE),
		[Vector3i(0, 1, 0), Vector3i(1, 1, 0), Vector3i(2, 1, 0), Vector3i(3, 1, 0), Vector3i(4, 1, 0)],
		"column: edge to edge through the chosen tile, upwind first")
	check_eq(AbilityLine.column(grid, through, Direction.NE),
		[Vector3i(2, 3, 0), Vector3i(2, 2, 0), Vector3i(2, 1, 0), Vector3i(2, 0, 0)],
		"column: the other axis, ordered the way it blows")
	grid._grid.erase(Vector3i(3, 1, 0))
	check_eq(AbilityLine.column(grid, through, Direction.SE).size(), 4, "column: a gap is skipped, not a stop")

	check_eq(AbilityLine.pick_direction(through, Vector3i(0, 1, 0)), Direction.NW, "pick: a tile in line gives its side")
	check_eq(AbilityLine.pick_direction(through, through), Direction.NONE, "pick: the chosen tile itself is no direction")
	check_eq(AbilityLine.pick_direction(through, Vector3i(3, 2, 0)), Direction.NONE, "pick: off the column is no direction")

	check_eq(AbilityLine.direction_markers(grid, through),
		{ Vector3i(3, 1, 0): Direction.SE, Vector3i(1, 1, 0): Direction.NW, Vector3i(2, 2, 0): Direction.SW, Vector3i(2, 0, 0): Direction.NE },
		"markers: one on each side of the chosen tile")
	check_eq(AbilityLine.direction_markers(grid, Vector3i(0, 0, 0)),
		{ Vector3i(1, 0, 0): Direction.SE, Vector3i(-1, 0, 0): Direction.NW, Vector3i(0, 1, 0): Direction.SW, Vector3i(0, -1, 0): Direction.NE },
		"markers: still four at a corner")
	check_null(grid.get_tile(Vector3i(-1, 0, 0)), "markers: nothing is added to the grid")
	grid.free()

func _test_column_targeting() -> void:
	var grid = TestSuite.make_flat_grid(11, 11)
	var origin := Vector3i(5, 5, 0)
	var pathfinder = Pathfinder.new()
	pathfinder.setup(grid)
	var context = TurnContext.new()
	context.select_ability(_column_ability(), pathfinder, origin)
	check(context.is_reachable(origin, true), "range: the caster's own tile can be chosen")
	check(context.is_reachable(Vector3i(9, 5, 0), true), "range: 4 steps away is in")
	check(not context.is_reachable(Vector3i(10, 5, 0), true), "range: 5 steps away is out")
	check_eq(context.reachable_target_cells.size(), 41, "range: the whole diamond")
	check(context.ability_lines.is_empty(), "range: no lines from the caster")
	check_eq(context.column_choices().size(), 36, "AI: each column and heading once (9 + 9 columns, 2 ways)")
	pathfinder.free()
	grid.free()
