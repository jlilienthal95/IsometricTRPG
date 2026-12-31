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
	await _test_walk_through_ally()
	_test_arrow_stops_in_target()
	await _test_arrow_flight()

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
	force.crash_multiplier = 1.0
	force.movement_type = MovementSequence.MovementType.PUSH	# forced, like wind
	force.transfers_momentum = transfers
	var completions := [0]
	mover.movement_complete.connect(func(_a): completions[0] += 1)
	await force.execute(units[0], Direction.SE, max_tiles, EffectContext.create(grid, mover, executor), false)
	var result := {
		"at": units.map(func(u): return u.grid_position.x),
		"hurt": range(units.size()).map(func(i): return hp[i] - units[i].data.current_hp),
		"sessions": completions[0],
		"crash": EffectDamageResolver.portion(units[0], 1.0),	# the units are identical
	}
	result["pans"] = camera.pan_calls.duplicate()
	result["follows"] = camera.follow_calls.map(func(f): return [units.find(f["node"]), f["at"]])
	result["starts"] = range(units.size()).map(func(i): return _world_pos(Vector3i(cells[i], 0, 0)))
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
	check_eq(r["follows"], [[0, r["starts"][0]], [1, r["starts"][1]]], "camera: follows each shoved unit from before it moves")
	check_eq(r["pans"], [r["starts"][0], r["starts"][1]], "camera: pans to each unit first, and not per step")

	r = await _cradle(7, [0, 2, 3], 5)
	check_eq(r["at"], [1, 2, 6], "cradle: a unit wedged in the middle passes it straight through to the far one")
	check_eq(r["hurt"], [0, 0, r["crash"]], "cradle: only the far one crashes (into the map edge)")

	r = await _cradle(3, [0, 2], 4)
	check_eq(r["at"], [1, 2], "cradle: a unit with nowhere to go stops the slider")
	check_eq(r["hurt"], [r["crash"], r["crash"]], "cradle: and then it's a crash for both")

	r = await _cradle(7, [0, 2], 4, false)
	check_eq(r["at"], [1, 2], "cradle off: the struck unit stays put")
	check_eq(r["hurt"], [r["crash"], r["crash"]], "cradle off: a plain collision, both hurt")

	r = await _cradle(4, [0], 6)
	check_eq(r["at"], [3], "crash: a lone slide stops at the map edge")
	check_eq(r["hurt"], [r["crash"]], "crash: and takes the crash damage")

# walking through an ally shares its tile only in passing; player and AI moves
# both run through here
func _test_walk_through_ally() -> void:
	for row in [[2, 2, "past"], [1, 0, "ending on the ally"]]:
		var grid = TestSuite.make_flat_grid(3, 1)
		add_child(grid)
		var mover = UnitMover.new()
		add_child(mover)
		var camera = TestSuite.CameraDummy.new()
		add_child(camera)
		mover.setup(grid, null, _world_pos, camera)
		var units: Array[Unit] = []
		for x in 2:
			var data := TestSuite.make_unit_data()
			var unit := TestSuite.try_make_unit(self, data, grid, Vector3i(x, 0, 0))
			unit.global_position = _world_pos(unit.grid_position)
			units.append(unit)
		var steps: Array[MovementStep] = []
		for x in range(1, row[0] + 1):
			var step := MovementStep.new()
			step.cell = Vector3i(x, 0, 0)
			steps.append(step)
		await mover.start_sequence(units[0], MovementSequence.create(steps))
		var held := range(3).map(func(x): return units.find(grid.get_tile(Vector3i(x, 0, 0)).unit_ref))
		var expected: Array = [-1, 1, 0] if row[1] == 2 else [0, 1, -1]
		check_eq(held, expected, "walk %s: each unit holds its own tile" % row[2])
		check_eq(units[0].grid_position, Vector3i(row[1], 0, 0), "walk %s: the walker knows where it is" % row[2])
		check_eq(units[0].global_position, _world_pos(Vector3i(row[1], 0, 0)), "walk %s: and is drawn there" % row[2])
		for unit in units:
			unit.queue_free()
		for node in [grid, mover, camera]:
			node.queue_free()

# the tip finishes just short of the target's middle, whichever way it flies
func _test_arrow_stops_in_target() -> void:
	for facing in [1.0, -1.0]:
		var arrow: ArrowVisual = load("res://Data/Abilities/Arrow.tscn").instantiate()
		add_child(arrow)
		arrow.scale.x = facing
		var target := Vector2(96.0 * facing, -48.0)
		var sprite: Sprite2D = arrow.get_child(0)
		var tip_length := sprite.get_rect().size.x * sprite.scale.x / 2.0
		var path := ArrowVisual.flight(sprite.position * arrow.scale, target, tip_length, 192.0)
		var center := target + ArrowVisual.BODY_CENTER
		var tip: Vector2 = path["to"] + ArrowVisual.heading_at(path, 1.0).normalized() * tip_length
		var side := "right" if facing > 0 else "left"
		check(tip.distance_to(center) < 6.0, "arrow %s: the tip stops at the body" % side, str(tip - center))
		check((tip.x - center.x) * facing <= 0.0, "arrow %s: and doesn't pass through it" % side, str(tip - center))
		arrow.queue_free()

# every offset an arrow can be shot at (both facings, up and down hill), flown
# for real: the drawn tip ends in the target's body and never swings about
func _test_arrow_flight() -> void:
	var ability: AbilityData = load("res://Data/Abilities/Fight_Archer.tres")
	var scene: PackedScene = load("res://Data/Abilities/Arrow.tscn")
	var caster := Vector2(1000, 1000)
	var shots: Array = []
	for x in range(-ability.max_range, ability.max_range + 1):
		for y in range(-ability.max_range, ability.max_range + 1):
			var steps := absi(x) + absi(y)
			if steps < ability.min_range or steps > ability.max_range:
				continue
			for z in range(-ability.max_elevation_difference, ability.max_elevation_difference + 1):
				var target := caster + Vector2((x - y) * 16.0, (x + y) * 8.0 - z * 16.0)
				var arrow: ArrowVisual = scene.instantiate()
				add_child(arrow)
				arrow.global_position = caster
				arrow.scale.x = -1.0 if target.x < caster.x + 8.0 else 1.0
				arrow.drives_camera = false
				var shot := { "cell": Vector3i(x, y, z), "target": target, "arrow": arrow, "done": false }
				var sprite: Sprite2D = arrow.get_child(0)
				arrow.visual_complete.connect(func():
					shot["tip"] = sprite.global_transform * Vector2(sprite.get_rect().size.x / 2.0, 0)
					shot["done"] = true)
				shots.append(shot)
				arrow.travel(target, ability, null)
	await wait_until(func(): return shots.all(func(s): return s["done"]), 10.0)

	var missed: Array = []
	var swinging: Array = []
	for shot in shots:
		var aim: Vector2 = shot["target"] + ArrowVisual.BODY_CENTER
		if not shot["done"] or shot["tip"].distance_to(aim) > ArrowVisual.TIP_SHORT + 0.5:
			missed.append(shot["cell"])
		# the same path, sampled: turns one way only, never doubles back, never stalls
		var from: Vector2 = caster + Vector2(7 * (-1 if shot["target"].x < caster.x + 8.0 else 1), -9)
		var path := ArrowVisual.flight(from, shot["target"], 8.85, ability.max_range * Constants.TILE_WORLD_SIZE)
		var last := ArrowVisual.heading_at(path, 0.0)
		var turn := 0.0
		var side := 0.0
		var fine := last.length() >= ArrowVisual.MIN_FLIGHT * 0.3
		for i in range(1, 21):
			var heading := ArrowVisual.heading_at(path, i / 20.0)
			var step := last.angle_to(heading)
			if absf(step) > 0.001:
				fine = fine and (side == 0.0 or signf(step) == side)
				side = signf(step)
			turn += absf(step)
			fine = fine and heading.length() >= ArrowVisual.MIN_FLIGHT * 0.3
			last = heading
		if not fine or turn > deg_to_rad(110.0):
			swinging.append(shot["cell"])
	check(shots.size() > 700, "arrow flight: every range, direction and height was shot", str(shots.size()))
	check(missed.is_empty(), "arrow flight: the tip ends in the target's body", "%d missed, e.g. %s" % [missed.size(), missed.slice(0, 5)])
	check(swinging.is_empty(), "arrow flight: it turns smoothly, one way", "%d bad, e.g. %s" % [swinging.size(), swinging.slice(0, 5)])

	var job: JobData = load("res://Scenes/Battle/Units/Archer/Archer.tres")
	var frames: PackedInt32Array = job.caster_volley_frames.get(AbilityData.UnitAnimation.ATTACK_FINISHER, PackedInt32Array())
	var strike: int = job.caster_impact_frames[AbilityData.UnitAnimation.ATTACK_FINISHER]
	check_eq(frames.size() + 1, 10, "volley: the finisher looses ten arrows")
	check(Array(frames).all(func(f): return f < strike), "volley: the striking arrow is the last")
