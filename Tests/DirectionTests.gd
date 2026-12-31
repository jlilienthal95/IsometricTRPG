class_name DirectionTests
extends TestSuite

# Direction: the shared four-way heading used by lines, walking, knockback,
# sliding and pathfinding. (That each name matches its on-screen diagonal is
# checked against the real tilemap in BattleSceneTests.)

func _init() -> void:
	suite_name = "Direction"

func run() -> void:
	_test_set()
	_test_vectors()
	_test_from_vector()
	_test_between()
	_test_turns()
	_test_arrow_art()
	_test_unit_facing()

func _test_set() -> void:
	check_eq(Direction.ALL.size(), 4, "set: four directions")
	check(not Direction.ALL.has(Direction.NONE), "set: NONE is not a direction")
	check_eq(Direction.ALL, [Direction.SE, Direction.NW, Direction.SW, Direction.NE],
		"set: +x, -x, +y, -y order (pathfinding tie-breaks depend on it)")
	check_eq(Direction.NE, Direction.Cardinal.NE, "set: Direction.NE is shorthand for the enum value")

func _test_vectors() -> void:
	var unique := {}
	for d in Direction.ALL:
		var v := Direction.to_vector(d)
		unique[v] = true
		check(absi(v.x) + absi(v.y) == 1 and v.z == 0, "vector: %s is one flat step" % Direction.name_of(d))
		check_eq(Direction.from_vector(v), d, "vector: %s -> offset -> back" % Direction.name_of(d))
		check_eq(Direction.step(Vector3i(5, 5, 2), d), Vector3i(5, 5, 2) + v, "vector: step() moves %s one cell" % Direction.name_of(d))
	check_eq(unique.size(), 4, "vector: all four offsets distinct")
	check_eq(Direction.to_vector(Direction.SE), Vector3i(1, 0, 0), "vector: SE is +x")
	check_eq(Direction.to_vector(Direction.NE), Vector3i(0, -1, 0), "vector: NE is -y")
	check_eq(Direction.to_vector(Direction.NONE), Vector3i.ZERO, "vector: NONE is the zero step")
	check_eq(Direction.step(Vector3i(1, 1, 0), Direction.NONE), Vector3i(1, 1, 0), "vector: stepping NONE stays put")

func _test_from_vector() -> void:
	check_eq(Direction.from_vector(Vector3i(4, 1, 0)), Direction.SE, "from_vector: larger axis wins")
	check_eq(Direction.from_vector(Vector3i(1, -3, 0)), Direction.NE, "from_vector: larger axis wins (y)")
	check_eq(Direction.from_vector(Vector3i(2, 2, 0)), Direction.SE, "from_vector: a perfect diagonal goes to the x axis")
	check_eq(Direction.from_vector(Vector3i(0, 0, 3)), Direction.NONE, "from_vector: z alone is no heading")
	check_eq(Direction.from_vector(Vector3i.ZERO), Direction.NONE, "from_vector: zero is NONE")
	check_eq(Direction.name_of(Direction.from_vector(Vector3i(5, -2, 0))), "SE", "from_vector: a long vector is named by its larger axis")
	check_eq(Direction.name_of(Direction.NONE), "NONE", "name: NONE")

func _test_between() -> void:
	var origin := Vector3i(3, 3, 0)
	check_eq(Direction.between(origin, Vector3i(6, 3, 0)), Direction.SE, "between: flat +x")
	check_eq(Direction.between(origin, Vector3i(3, 1, 0)), Direction.NE, "between: flat -y")
	check_eq(Direction.between(origin, origin), Direction.NONE, "between: same cell")
	# a walk up one level to the NW neighbour: raw delta (-2, -1, +1), which the
	# old sign-per-axis helper turned into a diagonal (-1, -1)
	check_eq(Direction.between(origin, Vector3i(1, 2, 1)), Direction.NW, "between: a step up a ledge is still a plain heading")
	check_eq(Direction.between(Vector3i(1, 2, 1), origin), Direction.SE, "between: and the step back down")
	for d in Direction.ALL:
		for n in range(1, 3):
			var raised: Vector3i = Direction.step(origin, d) - Vector3i(n, n, -n)	# the neighbour n levels up
			check_eq(Direction.between(origin, raised), d,
				"between: %s neighbour %d level(s) up keeps its heading" % [Direction.name_of(d), n])
	check_eq(Direction.between(Vector3i(0, 0, 0), Vector3i(2, 2, 0)), Direction.SE,
		"between: a diagonal source still gives a cardinal push")

func _test_turns() -> void:
	check_eq(Direction.rotate_clockwise(Direction.NE), Direction.SE, "turn: NE clockwise -> SE")
	check_eq(Direction.rotate_clockwise(Direction.NW), Direction.NE, "turn: NW clockwise -> NE")
	check_eq(Direction.rotate_counterclockwise(Direction.NE), Direction.NW, "turn: NE counterclockwise -> NW")
	check_eq(Direction.opposite(Direction.NE), Direction.SW, "opposite: NE <-> SW")
	check_eq(Direction.opposite(Direction.NONE), Direction.NONE, "opposite: NONE stays NONE")
	check_eq(Direction.rotate_clockwise(Direction.NONE), Direction.NONE, "turn: NONE stays NONE")
	for d in Direction.ALL:
		check_eq(Direction.rotate_counterclockwise(Direction.rotate_clockwise(d)), d,
			"turn: %s there and back" % Direction.name_of(d))
		check_eq(Direction.opposite(Direction.opposite(d)), d, "opposite: %s twice is itself" % Direction.name_of(d))
		check_eq(Direction.to_vector(d) + Direction.to_vector(Direction.opposite(d)), Vector3i.ZERO, "opposite: %s cancels out" % Direction.name_of(d))

# the wind arrow art points along its heading's screen diagonal (grid +x is
# screen (16, 8) etc.), and its motion steps along that same diagonal
func _test_arrow_art() -> void:
	for step in Direction.ALL:
		var dir_name := Direction.name_of(step)
		var v := Direction.to_vector(step)
		var screen := Vector2((v.x - v.y) * 16, (v.x + v.y) * 8).normalized()
		var image := DirectionArrow.texture_for(step, Color.GREEN).get_image()
		var sum := Vector2.ZERO
		var count := 0
		var tip := Vector2.ZERO
		var best := -INF
		for y in image.get_height():
			for x in image.get_width():
				if image.get_pixel(x, y).a < 0.99:
					continue
				var p := Vector2(x, y)
				sum += p
				count += 1
				if p.dot(screen) > best:
					best = p.dot(screen)
					tip = p
		check(count > 10, "arrow art: %s has a drawn chevron" % dir_name, "%d px" % count)
		var pointing := (tip - sum / count).normalized()
		check(rad_to_deg(pointing.angle_to(screen)) < 12.0 and rad_to_deg(pointing.angle_to(screen)) > -12.0,
			"arrow art: %s points along its screen diagonal" % dir_name, "off by %.1f deg" % rad_to_deg(pointing.angle_to(screen)))
		var arrow := DirectionArrow.new()
		arrow.setup(step, Color.GREEN)
		check(Vector2(arrow._step).normalized().is_equal_approx(screen), "arrow motion: %s drifts along its heading" % dir_name, str(arrow._step))
		arrow.free()
		# the wind motes: each one ends up further along the heading than it started
		var drift := WindDrift.new()
		drift.setup(step, Color.GREEN)
		var along := true
		for m in drift._motes:
			m["age"] = 0.0
		var starts: Array = drift._motes.map(func(m): return m["start"])
		for i in drift._motes.size():
			var m: Dictionary = drift._motes[i]
			var moved: Vector2 = m["start"] + drift._heading_px * m["speed"] * 0.5 - starts[i]
			along = along and moved.normalized().is_equal_approx(screen)
		check(along and Vector2(drift._step).normalized().is_equal_approx(screen), "wind motes: %s drift along the heading" % dir_name)
		# strays start out with the wind, then leave its path or come to ground
		var leaves := true
		for settles in [true, false]:
			var s: Dictionary = drift._spawn_stray()
			s["settles"] = settles
			var end: float = s["leave"] + WindDrift.SETTLE_SECONDS
			var carried: Vector2 = drift._stray_position(s, s["leave"]) - drift._stray_position(s, 0.0)
			leaves = leaves and carried.dot(drift._heading_px) > 0.0
			if settles:
				leaves = leaves and drift._stray_position(s, end).is_equal_approx(drift._stray_position(s, end + 1.0))
			else:
				var off: Vector2 = drift._stray_position(s, end + 1.0) - drift._stray_position(s, s["leave"])
				leaves = leaves and off.dot(drift._across) * s["side"] > 10.0
		check(leaves, "wind strays: %s ride the wind, then settle or veer off" % dir_name)
		drift.free()

# a unit faces the screen side of its heading, read on the ground (the old
# per-axis rule faced the wrong way stepping up ledges and toward targets that
# were further along x than y)
func _test_unit_facing() -> void:
	check(Direction.is_screen_left(Direction.NW) and Direction.is_screen_left(Direction.SW), "facing: NW and SW are screen-left")
	check(not Direction.is_screen_left(Direction.NE) and not Direction.is_screen_left(Direction.SE), "facing: NE and SE are screen-right")
	var unit := TestSuite.new_unit()
	add_child(unit)
	var faces_left := func(): return unit.unit_visual_root.scale.x < 0
	var origin := Vector3i(3, 3, 0)
	for d in Direction.ALL:
		unit.set_facing_toward(origin, Direction.step(origin, d))
		check_eq(faces_left.call(), Direction.is_screen_left(d), "facing: walking %s" % Direction.name_of(d))
		for n in range(1, 3):
			unit.set_facing(not Direction.is_screen_left(d))	# start the wrong way round
			unit.set_facing_toward(origin, Direction.step(origin, d) - Vector3i(n, n, -n))
			check_eq(faces_left.call(), Direction.is_screen_left(d), "facing: stepping %s up %d level(s)" % [Direction.name_of(d), n])
	unit.set_facing(true)
	unit.set_facing_toward(origin, origin + Vector3i(5, 1, 0))
	check(not faces_left.call(), "facing: a target further along +x than +y is to the right")
	unit.set_facing_toward(origin, origin)
	check(not faces_left.call(), "facing: same cell keeps the facing")
	unit.queue_free()
