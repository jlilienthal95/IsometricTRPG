class_name MovementExecutionTests
extends TestSuite

# Integration tests that drive the REAL UnitMover step pipeline with tweens.
# Uses BattleObject actors (no sprite assets required) so the suite runs even
# in an assets-stripped checkout; the pipeline is identical for units since
# UnitMover is actor-generic.

func _init() -> void:
	suite_name = "MovementExecution"

# minimal camera double satisfying UnitMover's pan_to call
func run() -> void:
	await _test_object_slide_execution()
	await _test_damage_events()
	await _test_newtons_cradle()

func _world_pos(cell: Vector3i) -> Vector2:
	return Vector2(cell.x * 32, cell.y * 32)

func _test_object_slide_execution() -> void:
	var grid = TestSuite.make_flat_grid(3, 1)
	add_child(grid)
	var mover = UnitMover.new()
	add_child(mover)
	var camera = TestSuite.CameraDummy.new()
	add_child(camera)
	mover.setup(grid, null, _world_pos, camera)

	var barrel = TestSuite.new_object()
	add_child(barrel)
	barrel.setup(TestSuite.make_object_data(false), Vector3i(0, 0, 0), grid)
	grid.place_object(barrel, Vector3i(0, 0, 0))
	barrel.global_position = _world_pos(Vector3i(0, 0, 0))

	# build a two-step slide path by hand (a barrel rolling two tiles)
	var steps: Array[MovementStep] = []
	for cell in [Vector3i(1, 0, 0), Vector3i(2, 0, 0)]:
		var step = MovementStep.new()
		step.cell = cell
		steps.append(step)

	var completed: Array = []
	mover.movement_complete.connect(func(actor): completed.append(actor))

	mover.start_sequence(barrel, MovementSequence.create(steps))
	# examine the process, not just the outcome: the mover must be mid-flight now
	check(completed.is_empty(), "slide: movement_complete not fired synchronously")

	await mover.movement_complete

	check_eq(completed, [barrel], "slide: movement_complete fired exactly once, with the actor")
	check_eq(barrel.grid_position, Vector3i(2, 0, 0), "slide: actor grid_position at destination")
	check_null(grid.get_tile(Vector3i(0, 0, 0)).object_ref, "slide: origin occupancy cleared")
	check_null(grid.get_tile(Vector3i(1, 0, 0)).object_ref, "slide: intermediate occupancy cleared")
	check_eq(grid.get_tile(Vector3i(2, 0, 0)).object_ref, barrel, "slide: destination occupancy set")
	check_eq(barrel.global_position, _world_pos(Vector3i(2, 0, 0)), "slide: world position matches destination")
	check_eq(camera.pan_calls.size(), 2, "slide: camera panned once per step")
	if camera.pan_calls.size() == 2:
		check_eq(camera.pan_calls[0], _world_pos(Vector3i(1, 0, 0)), "slide: first pan targets step 1")
		check_eq(camera.pan_calls[1], _world_pos(Vector3i(2, 0, 0)), "slide: second pan targets step 2")

	# guard behavior: a second sequence while idle works again
	var back: Array[MovementStep] = []
	var s = MovementStep.new()
	s.cell = Vector3i(1, 0, 0)
	back.append(s)
	mover.start_sequence(barrel, MovementSequence.create(back))
	await mover.movement_complete
	check_eq(barrel.grid_position, Vector3i(1, 0, 0), "slide: mover reusable after completion")

func _test_damage_events() -> void:
	var barrel = TestSuite.new_object()
	add_child(barrel)
	barrel.setup(TestSuite.make_object_data(false, 20), Vector3i.ZERO, null)

	var events: Array = []
	var on_hp = func(actor, amount, new_hp): events.append([actor, amount, new_hp])
	BattleEvents.hp_changed.connect(on_hp)

	await barrel.apply_damage(5)
	check_eq(events.size(), 1, "events: damage emitted exactly one hp_changed")
	if events.size() >= 1:
		check_eq(events[0][0], barrel, "events: payload carries the actor")
		check_eq(events[0][1], -5, "events: damage amount is negative")
		check_eq(events[0][2], 15, "events: payload carries post-mutation hp")
	check_eq(barrel.data.current_hp, 15, "events: data hp matches payload")

	await barrel.apply_heal(3)
	check_eq(events.size(), 2, "events: heal emitted exactly one hp_changed")
	if events.size() >= 2:
		check_eq(events[1][1], 3, "events: heal amount is positive")
		check_eq(events[1][2], 18, "events: heal payload hp correct")

	await barrel.apply_heal(100)
	check_eq(barrel.data.current_hp, 20, "events: heal clamped at max_hp")

	BattleEvents.hp_changed.disconnect(on_hp)

# --- Newton's cradle: a slide that runs into a unit at rest hands its momentum
# on (ForcedMovement). Real units on a flat row, a fixed-distance shove SE (+x).

func _cradle(width: int, cells: Array, max_tiles: int, transfers := true) -> Dictionary:
	var grid = TestSuite.make_flat_grid(width, 1)
	add_child(grid)
	var mover = UnitMover.new()
	add_child(mover)
	var camera = TestSuite.CameraDummy.new()
	add_child(camera)
	mover.setup(grid, null, _world_pos, camera)
	var executor = EffectExecutor.new()
	add_child(executor)
	executor.setup(grid, mover, null, null)
	var units: Array[Unit] = []
	for i in cells.size():
		var data := TestSuite.make_unit_data()
		data.name = "U%d" % i
		var unit := TestSuite.try_make_unit(self, data, grid, Vector3i(cells[i], 0, 0))
		if unit == null:
			return {}
		unit.global_position = _world_pos(unit.grid_position)
		units.append(unit)
	var hp := units.map(func(u): return u.data.current_hp)
	var force := ForcedMovement.new()
	force.crash_damage = 5
	force.transfers_momentum = transfers
	var completions := [0]
	mover.movement_complete.connect(func(_a): completions[0] += 1)
	await force.execute(units[0], Direction.SE, max_tiles, EffectContext.create(grid, mover, executor), false)
	var result := {
		"at": units.map(func(u): return u.grid_position.x),
		"hurt": range(units.size()).map(func(i): return hp[i] - units[i].data.current_hp),
		"sessions": completions[0],
	}
	for u in units:
		u.queue_free()
	for n in [grid, mover, camera, executor]:
		n.queue_free()
	return result

func _test_newtons_cradle() -> void:
	var r := await _cradle(7, [0, 2], 4)
	if r.is_empty():
		skip("cradle", "unit scene unavailable")
		return
	check_eq(r["at"], [1, 5], "cradle: the slider stops before the unit it hits, which slides on with what's left (4 - 1 = 3 tiles)")
	check_eq(r["hurt"], [0, 0], "cradle: passing momentum on hurts no one")
	check_eq(r["sessions"], 1, "cradle: the whole exchange is one awaited movement")

	r = await _cradle(7, [0, 2, 3], 5)
	check_eq(r["at"], [1, 2, 6], "cradle: a unit wedged in the middle passes it straight through to the far one")
	check_eq(r["hurt"], [0, 0, 5], "cradle: only the far one crashes (into the map edge)")

	r = await _cradle(3, [0, 2], 4)
	check_eq(r["at"], [1, 2], "cradle: a unit with nowhere to go stops the slider")
	check_eq(r["hurt"], [5, 5], "cradle: and then it's a crash for both")

	r = await _cradle(7, [0, 2], 4, false)
	check_eq(r["at"], [1, 2], "cradle off: the struck unit stays put")
	check_eq(r["hurt"], [5, 5], "cradle off: a plain collision, both hurt")

	r = await _cradle(4, [0], 6)
	check_eq(r["at"], [3], "crash: a lone slide stops at the map edge")
	check_eq(r["hurt"], [5], "crash: and takes the crash damage")
