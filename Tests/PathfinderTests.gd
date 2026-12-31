class_name PathfinderTests
extends TestSuite

func _init() -> void:
	suite_name = "Pathfinder"

# a unit with resolved default stats, backed by the real Unit scene
func _new_unit() -> Unit:
	var data = UnitData.new()
	data.resolve()
	return TestSuite.new_unit(data)

func run() -> void:
	_test_movement_range_exact()
	_test_blocking_object()
	_test_walkable_object_passthrough()
	_test_ability_targeting()
	_test_enemy_in_range_shown_invalid()
	_test_no_stranding_on_allies()
	_test_movement_path_steps()

func _make(grid_w: int, grid_h: int) -> Array:
	var grid = TestSuite.make_flat_grid(grid_w, grid_h)
	add_child(grid)
	var pf = Pathfinder.new()
	add_child(pf)
	pf.setup(grid)
	return [grid, pf]

func _move_query(range_val: int) -> RangeQuery:
	var data = UnitData.new()
	data.base_move_range = range_val
	data.resolve()
	return RangeQuery.for_movement(data)

func _test_movement_range_exact() -> void:
	var setup = _make(5, 5)
	var grid: BattleGrid = setup[0]
	var pf: Pathfinder = setup[1]
	var unit = _new_unit()
	add_child(unit)
	grid.place_unit(unit, Vector3i(2, 2, 0))

	var cells = pf.get_cells_in_range(Vector3i(2, 2, 0), _move_query(1), unit)
	# range 1 from center of an open 5x5: exactly the 4 cardinals, origin excluded
	var expected = [Vector3i(3, 2, 0), Vector3i(1, 2, 0), Vector3i(2, 3, 0), Vector3i(2, 1, 0)]
	check_eq(cells.size(), 4, "range 1: exactly 4 reachable cells")
	for cell in expected:
		check(cells.has(cell) and cells[cell] == true, "range 1: %s reachable and valid" % str(cell))
	check(not cells.has(Vector3i(2, 2, 0)), "range 1: origin excluded")
	check(not cells.has(Vector3i(3, 3, 0)), "range 1: diagonal unreachable")

func _test_blocking_object() -> void:
	# 3x1 corridor with a barrel in the middle: the far cell must be unreachable
	var setup = _make(3, 1)
	var grid: BattleGrid = setup[0]
	var pf: Pathfinder = setup[1]
	var unit = _new_unit()
	add_child(unit)
	grid.place_unit(unit, Vector3i(0, 0, 0))

	var barrel = TestSuite.new_object()
	add_child(barrel)
	barrel.setup(TestSuite.make_object_data(false), Vector3i(1, 0, 0), grid)
	grid.place_object(barrel, Vector3i(1, 0, 0))

	var cells = pf.get_cells_in_range(Vector3i(0, 0, 0), _move_query(2), unit)
	check(not (cells.has(Vector3i(1, 0, 0)) and cells[Vector3i(1, 0, 0)] == true), "barrel: its cell not a valid destination")
	check(not (cells.has(Vector3i(2, 0, 0)) and cells[Vector3i(2, 0, 0)] == true), "barrel: corridor beyond it unreachable")

func _test_walkable_object_passthrough() -> void:
	var setup = _make(3, 1)
	var grid: BattleGrid = setup[0]
	var pf: Pathfinder = setup[1]
	var unit = _new_unit()
	add_child(unit)
	grid.place_unit(unit, Vector3i(0, 0, 0))

	var crate = TestSuite.new_object()
	add_child(crate)
	crate.setup(TestSuite.make_object_data(true), Vector3i(1, 0, 0), grid)
	grid.place_object(crate, Vector3i(1, 0, 0))

	# a walkable object is stand-on-top, not walk-through: its base cell blocks,
	# and place_object() adds a walkable top tile "straight up", which in this
	# iso encoding is a (-h, -h, +h) shift: height 1 at (1,0,0) -> (0,-1,1)
	var cells = pf.get_cells_in_range(Vector3i(0, 0, 0), _move_query(3), unit)
	check(not (cells.has(Vector3i(1, 0, 0)) and cells[Vector3i(1, 0, 0)] == true), "crate: base cell is not a destination")
	check(cells.has(Vector3i(0, -1, 1)) and cells[Vector3i(0, -1, 1)] == true, "crate: its top IS a valid destination")
	check(cells.has(Vector3i(2, 0, 0)) and cells[Vector3i(2, 0, 0)] == true, "crate: corridor beyond reachable by climbing over")

func _test_enemy_in_range_shown_invalid() -> void:
	# 4x1 corridor, enemy on cell 1: the enemy cell shows as in range but invalid
	# (red), like an ally you can't stop on. The corridor behind it stays unreachable.
	var setup = _make(4, 1)
	var grid: BattleGrid = setup[0]
	var pf: Pathfinder = setup[1]
	var unit = _new_unit()
	add_child(unit)
	grid.place_unit(unit, Vector3i(0, 0, 0))
	var enemy = _new_unit()
	add_child(enemy)
	grid.place_unit(enemy, Vector3i(1, 0, 0))
	# opposite sides, so the other unit really is an enemy
	unit.data.type = BattleActorData.Type.PLAYER
	enemy.data.type = BattleActorData.Type.ENEMY

	var cells = pf.get_cells_in_range(Vector3i(0, 0, 0), _move_query(3), unit)
	check(cells.has(Vector3i(1, 0, 0)) and cells[Vector3i(1, 0, 0)] == false, "enemy: its cell in range but marked invalid")
	check(not cells.has(Vector3i(2, 0, 0)), "enemy: still blocks the corridor beyond it")

	# out of range: an enemy past max_range must not appear at all
	var far = pf.get_cells_in_range(Vector3i(0, 0, 0), _move_query(0), unit)
	check(not far.has(Vector3i(1, 0, 0)), "enemy: beyond max range not shown")

func _test_ability_targeting() -> void:
	var setup = _make(3, 1)
	var grid: BattleGrid = setup[0]
	var pf: Pathfinder = setup[1]
	var caster = _new_unit()
	add_child(caster)
	grid.place_unit(caster, Vector3i(0, 0, 0))
	var enemy = _new_unit()
	add_child(enemy)
	grid.place_unit(enemy, Vector3i(1, 0, 0))

	var ability = AbilityData.new()
	ability.min_range = 1
	ability.max_range = 1
	ability.target_type = AbilityData.TargetType.SINGLE_ENEMY
	var query = pf.build_ability_query(ability)

	var cells = pf.get_cells_in_range(Vector3i(0, 0, 0), query, caster)
	check(cells.has(Vector3i(1, 0, 0)) and cells[Vector3i(1, 0, 0)] == true, "targeting: adjacent enemy is a VALID target")
	check(not cells.has(Vector3i(0, 0, 0)), "targeting: caster's own cell never targetable")
	# empty in-range cells appear but are marked invalid for requires_unit
	if cells.has(Vector3i(2, 0, 0)):
		check_eq(cells[Vector3i(2, 0, 0)], false, "targeting: empty in-range cell marked invalid")

func _test_movement_path_steps() -> void:
	var setup = _make(3, 1)
	var grid: BattleGrid = setup[0]
	var pf: Pathfinder = setup[1]
	var unit = _new_unit()
	add_child(unit)
	grid.place_unit(unit, Vector3i(0, 0, 0))

	var steps = pf.get_movement_path(Vector3i(0, 0, 0), Vector3i(2, 0, 0), _move_query(3), unit)
	# assert the exact step sequence, not just arrival
	check_eq(steps.size(), 2, "path: two steps for two-cell move")
	if steps.size() == 2:
		check_eq(steps[0].cell, Vector3i(1, 0, 0), "path: first step is the intermediate cell")
		check_eq(steps[1].cell, Vector3i(2, 0, 0), "path: second step is the destination")
		check_eq(steps[0].is_jump, false, "path: flat step not flagged as jump")
		check_eq(steps[0].elevation_delta, 0, "path: flat step has zero elevation delta")

# walking past an ally is only offered where the walk can physically happen. The
# same query serves the player's range and the AI's moves
func _test_no_stranding_on_allies() -> void:
	# 4x1 corridor: walker, ally, then either free floor or a second ally
	for row in [
			[EffectId.Id.SLIPPERY, Direction.NONE, false, true, "ice, room beyond"],
			[EffectId.Id.SLIPPERY, Direction.NONE, true, false, "ice, boxed in"],
			[EffectId.Id.WINDY, Direction.SE, true, false, "wind into a body"],
			[EffectId.Id.WINDY, Direction.NW, true, true, "wind back toward the walker's own (vacated) tile"],
			[EffectId.Id.WINDY, Direction.NE, false, false, "wind into the wall"],
			[EffectId.Id.WINDY, Direction.NONE, true, true, "still air"]]:
		var setup = _make(4, 1)
		var grid: BattleGrid = setup[0]
		var pf: Pathfinder = setup[1]
		var units: Array[Unit] = []
		for x in ([0, 1, 2] if row[2] else [0, 1]):
			var unit = _new_unit()
			unit.data.type = BattleActorData.Type.PLAYER
			add_child(unit)
			grid.place_unit(unit, Vector3i(x, 0, 0))
			units.append(unit)
		var tile := grid.get_tile(Vector3i(1, 0, 0))
		tile.apply_effect(row[0])
		tile.get_effect(row[0]).direction = row[1]
		var cells = pf.get_cells_in_range(Vector3i(0, 0, 0), _move_query(3), units[0])
		check_eq(cells.get(Vector3i(3, 0, 0), false), row[3], "stranding, %s: tiles past the ally" % row[4])
		check(cells.has(Vector3i(1, 0, 0)) and not cells[Vector3i(1, 0, 0)], "stranding, %s: the ally's tile still shows, unusable" % row[4])
		if row[0] == EffectId.Id.WINDY and not row[3]:
			units[0].data.immunities.append(EffectId.Id.FEATHER)
			cells = pf.get_cells_in_range(Vector3i(0, 0, 0), _move_query(3), units[0])
			check(cells.get(Vector3i(3, 0, 0), false), "stranding, %s: an immune walker passes" % row[4])
		for unit in units:
			unit.queue_free()
		grid.queue_free()
		pf.queue_free()
