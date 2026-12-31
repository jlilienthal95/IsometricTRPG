class_name EffectSystemTests
extends TestSuite

func _init() -> void:
	suite_name = "EffectSystem"

func run() -> void:
	_test_percentage_damage()
	_test_column_estimate()
	_test_unit_control()
	_test_neutral_alignment()
	await _test_victory_by_effect()
	await _test_wind_settles()
	await _test_wind_moves_objects()
	await _test_ground_glow()
	await _test_gust_moves_together()
	await _test_move_prediction()
	await _test_wind_expires_together()
	_test_registry_coverage()
	_test_store_apply_and_refresh()
	await _test_apply_and_neutralize()
	await _test_tick_lifecycle()
	await _test_burning_spread_step_by_step()
	await _test_object_effects()
	await _test_config_driven_statuses()
	await _test_unit_effect_countdown()
	await _test_windy_heading()
	await _test_magnetised_heading()
	await _test_unit_status_visual()

func _test_registry_coverage() -> void:
	# every declared effect id must have a handler whose get_effect_id matches
	# its registry key — a mismatch means EFFECT consts or class names drifted
	var missing: Array = []
	var mismatched: Array = []
	for id in EffectId.Id.values():
		if id == EffectId.Id.NONE:
			continue
		var handler = EffectRegistry.get_handler(id)
		if handler == null:
			missing.append(EffectId.Id.keys()[id])
		elif handler.get_effect_id() != id:
			mismatched.append(EffectId.Id.keys()[id])
	check(missing.is_empty(), "registry: every EffectId has a handler", "missing: " + str(missing))
	check(mismatched.is_empty(), "registry: every handler's EFFECT matches its key", "mismatched: " + str(mismatched))

func _test_store_apply_and_refresh() -> void:
	var effects: Array[EffectInstance] = []
	var inst = EffectStore.apply_effect(effects, EffectId.Id.BURNING, 3)
	check_eq(effects.size(), 1, "store: apply adds exactly one instance")
	check_eq(inst.effect_id, EffectId.Id.BURNING, "store: instance carries the right id")
	check_eq(inst.rounds_remaining, 3, "store: instance carries the right duration")
	var refreshed = EffectStore.apply_effect(effects, EffectId.Id.BURNING, 5)
	check_eq(effects.size(), 1, "store: re-apply refreshes, does not stack")
	check_eq(refreshed, inst, "store: re-apply returns the same instance")
	check_eq(inst.rounds_remaining, 5, "store: re-apply resets duration")
	check(EffectStore.remove_effect(effects, EffectId.Id.BURNING), "store: remove reports success")
	check_eq(effects.size(), 0, "store: remove empties the list")
	check(not EffectStore.remove_effect(effects, EffectId.Id.BURNING), "store: removing absent effect reports failure")

func _make_executor(grid: BattleGrid) -> EffectExecutor:
	var executor = EffectExecutor.new()
	add_child(executor)
	executor.setup(grid, null, null, null)
	return executor

func _make_mover(grid: BattleGrid) -> UnitMover:
	var mover = UnitMover.new()
	add_child(mover)
	var camera = TestSuite.CameraDummy.new()
	add_child(camera)
	mover.setup(grid, null, func(_cell): return Vector2.ZERO, camera)
	return mover

func _test_apply_and_neutralize() -> void:
	var grid = TestSuite.make_flat_grid(3, 3)
	add_child(grid)
	var executor = _make_executor(grid)
	var tile = grid.get_tile(Vector3i(1, 1, 0))
	# handlers resolve on apply, and BURNING is put out at once on terrain outside
	# EffectRules.SUSCEPTIBLE_TERRAIN (NORMAL included). Only the centre tile is
	# wood, so the burn sticks without spreading to the neighbours.
	tile.terrain_type = BattleTileData.TerrainType.WOOD

	await executor.apply_effect(tile, EffectId.Id.BURNING, 3)
	check(tile.has_effect(EffectId.Id.BURNING), "apply: tile stores burning")
	check_eq(grid.get_cells_with_effect(EffectId.Id.BURNING), [Vector3i(1, 1, 0)], "apply: grid index registered the cell")

	# SOAKED neutralizes BURNING per EffectRules.NEUTRALIZE_MAP —
	# verify BOTH halves: burning removed AND soaked present, plus index updates
	await executor.apply_effect(tile, EffectId.Id.SOAKED, 2)
	check(not tile.has_effect(EffectId.Id.BURNING), "neutralize: burning removed by soaked")
	check(tile.has_effect(EffectId.Id.SOAKED), "neutralize: soaked itself applied")
	check_eq(grid.get_cells_with_effect(EffectId.Id.BURNING), [], "neutralize: burning unregistered from grid index")
	check_eq(grid.get_cells_with_effect(EffectId.Id.SOAKED), [Vector3i(1, 1, 0)], "neutralize: soaked registered in grid index")

func _test_tick_lifecycle() -> void:
	var grid = TestSuite.make_flat_grid(3, 3)
	add_child(grid)
	var executor = _make_executor(grid)
	var mover = _make_mover(grid)
	var tile = grid.get_tile(Vector3i(0, 0, 0))	# NORMAL terrain: burning won't spread/convert
	var context = EffectContext.create(grid, mover, executor)

	await executor.apply_effect(tile, EffectId.Id.SOAKED, 2)
	var inst = tile.get_effect(EffectId.Id.SOAKED)
	check_eq(inst.ticks_active, 0, "tick: fresh instance has 0 ticks")
	check_eq(inst.rounds_remaining, 2, "tick: fresh instance has full duration")

	await executor.process_tick(tile, inst, context, true)
	check_eq(inst.ticks_active, 1, "tick 1: ticks_active incremented")
	check_eq(inst.rounds_remaining, 1, "tick 1: duration decremented")
	check(tile.has_effect(EffectId.Id.SOAKED), "tick 1: effect survives with duration left")

	await executor.process_tick(tile, inst, context, true)
	check_eq(inst.rounds_remaining, 0, "tick 2: duration reached zero")
	check(not tile.has_effect(EffectId.Id.SOAKED), "tick 2: effect removed at zero duration")
	check_eq(grid.get_cells_with_effect(EffectId.Id.SOAKED), [], "tick 2: grid index cleaned up")

func _test_burning_spread_step_by_step() -> void:
	# cross of wood: center burning must spread to exactly the 4 cardinal
	# neighbors after one tick — assert the exact affected set, not just "spread"
	var grid = TestSuite.make_flat_grid(3, 3, BattleTileData.TerrainType.WOOD)
	add_child(grid)
	var executor = _make_executor(grid)
	var mover = _make_mover(grid)
	var context = EffectContext.create(grid, mover, executor)
	var center = grid.get_tile(Vector3i(1, 1, 0))

	await executor.apply_effect(center, EffectId.Id.BURNING)
	check_eq(grid.get_cells_with_effect(EffectId.Id.BURNING).size(), 1, "spread: only origin burning before tick")

	var inst = center.get_effect(EffectId.Id.BURNING)
	await executor.process_tick(center, inst, context, false)	# no duration decrement — isolate spread

	var burning_cells = grid.get_cells_with_effect(EffectId.Id.BURNING)
	var expected = [Vector3i(1, 1, 0), Vector3i(2, 1, 0), Vector3i(0, 1, 0), Vector3i(1, 2, 0), Vector3i(1, 0, 0)]
	for cell in expected:
		check(burning_cells.has(cell), "spread: %s burning after 1 tick" % str(cell))
	check_eq(burning_cells.size(), expected.size(), "spread: EXACTLY the cross is burning (no diagonal leak)")
	var corner = grid.get_tile(Vector3i(0, 0, 0))
	check(not corner.has_effect(EffectId.Id.BURNING), "spread: diagonal corner NOT ignited")

	# threshold consequence: after DURATION_THRESHOLD_TICKS the wood converts to ash and fire dies
	var threshold = EffectRules.DURATION_THRESHOLD_TICKS[EffectId.Id.BURNING]
	while inst.ticks_active < threshold:
		await executor.process_tick(center, inst, context, false)
	check_eq(center.terrain_type, BattleTileData.TerrainType.ASH, "threshold: wood converted to ash at %d ticks" % threshold)
	check(not center.has_effect(EffectId.Id.BURNING), "threshold: burning expired on conversion")

func _test_object_effects() -> void:
	# objects are handled exactly like terrain for effects: they store
	# instances, register in the grid index, and tick via the handler
	var grid = TestSuite.make_flat_grid(2, 2)
	add_child(grid)
	var executor = _make_executor(grid)
	var mover = _make_mover(grid)
	var context = EffectContext.create(grid, mover, executor)

	var object = TestSuite.new_object()
	add_child(object)
	object.setup(TestSuite.make_object_data(false, 100), Vector3i(0, 0, 0), grid)
	grid.place_object(object, Vector3i(0, 0, 0))

	await executor.apply_effect(object, EffectId.Id.BURNING, 3)
	check(object.has_effect(EffectId.Id.BURNING), "object: stores burning like a tile")
	check_eq(grid.get_objects_with_effect(EffectId.Id.BURNING), [object], "object: registered in grid object index")

	var hp_before: int = object.data.current_hp
	var inst = object.get_effect(EffectId.Id.BURNING)
	await executor.process_tick(object, inst, context, false)
	# exact expected range, not just "some damage happened": burning's
	# damage_multiplier is 0.5 (BurningHandler.get_effect_config), so the base
	# is that portion of max HP, with downward variance and no weakness or
	# resistance (this test object has none configured)
	var base_amount := EffectDamageResolver.portion(object, 0.5)
	var variance := int(base_amount * EffectDamageResolver.VARIANCE_PERCENT)
	var expected_min := base_amount - variance
	var expected_max := base_amount
	var actual_damage: int = hp_before - object.data.current_hp
	check(actual_damage >= expected_min and actual_damage <= expected_max,
		"object: burning tick damage within exact expected variance range",
		"expected [%d, %d], got %d (hp %d -> %d)" % [expected_min, expected_max, actual_damage, hp_before, object.data.current_hp])

# statuses implemented purely through EffectConfig: POISON damages and REGEN heals
# through the generic pipeline, with no code in their handlers
func _test_config_driven_statuses() -> void:
	var grid = TestSuite.make_flat_grid(3, 3)
	add_child(grid)
	var executor = _make_executor(grid)
	var mover = _make_mover(grid)
	var context = EffectContext.create(grid, mover, executor)

	var object = TestSuite.new_object()
	add_child(object)
	object.setup(TestSuite.make_object_data(false, 100), Vector3i(1, 1, 0), grid)
	grid.place_object(object, Vector3i(1, 1, 0))

	await executor.apply_effect(object, EffectId.Id.POISON)
	var hp_before: int = object.data.current_hp
	await executor.process_tick(object, object.get_effect(EffectId.Id.POISON), context, false)
	check(object.data.current_hp < hp_before, "config: POISON deals damage with no handler code",
		"hp %d -> %d" % [hp_before, object.data.current_hp])

	await executor.apply_effect(object, EffectId.Id.REGEN)
	hp_before = object.data.current_hp
	await executor.process_tick(object, object.get_effect(EffectId.Id.REGEN), context, false)
	check_eq(object.data.current_hp, mini(hp_before + EffectDamageResolver.portion(object, 0.25), object.data.max_hp),
		"config: REGEN heals heal_multiplier share of max HP")

	var status = EffectRegistry.get_handler(EffectId.Id.ATTACK_UP).get_effect_config()
	check(status.is_beneficial and not status.spreads_on_entry and not status.spreads_to_occupants,
		"config: for_unit_status() buffs never touch tiles")
	check(not EffectRegistry.get_handler(EffectId.Id.FROZEN).get_effect_config().spreads_on_entry,
		"config: FROZEN doesn't freeze passers-by (spreads_on_entry off)")
	# FROZEN freezes an object but doesn't damage it
	await executor.apply_effect(object, EffectId.Id.FROZEN)
	hp_before = object.data.current_hp
	await executor.process_tick(object, object.get_effect(EffectId.Id.FROZEN), context, false)
	check(object.has_effect(EffectId.Id.FROZEN), "frozen: object keeps the effect")
	check_eq(object.data.current_hp, hp_before, "frozen: object takes no damage (damages_objects off)")
	object.queue_free()
	grid.queue_free()

# unit effects count down at the end of the unit's own turn (BattleManager);
# FROZEN runs its own thaw clock and must not be double-counted
func _test_unit_effect_countdown() -> void:
	var grid = TestSuite.make_flat_grid(3, 3)
	add_child(grid)
	var executor = _make_executor(grid)
	var unit = TestSuite.try_make_unit(self, TestSuite.make_unit_data(), grid, Vector3i(1, 1, 0))
	var bm = BattleManager
	var saved_grid = bm._grid
	var saved_exec = bm._effect_executor
	bm._grid = grid
	bm._effect_executor = executor

	await executor.apply_effect(unit, EffectId.Id.ATTACK_UP, 2)
	await bm._process_unit_turn_end_effects(unit)
	check_eq(unit.data.get_effect(EffectId.Id.ATTACK_UP).rounds_remaining, 1, "countdown: 2-round effect has 1 left after one turn end")
	await bm._process_unit_turn_end_effects(unit)
	check(not unit.has_effect(EffectId.Id.ATTACK_UP), "countdown: expires after its last turn end")

	await executor.apply_effect(unit, EffectId.Id.REGEN, -1)
	unit.data.get_effect(EffectId.Id.REGEN).rounds_remaining = -1
	await bm._process_unit_turn_end_effects(unit)
	check(unit.has_effect(EffectId.Id.REGEN), "countdown: permanent (-1) effects never expire")
	await executor.remove_effect(unit, EffectId.Id.REGEN)

	# off the ice, FROZEN thaws over THAW_TURNS of its own clock, not twice as fast
	await executor.apply_effect(unit, EffectId.Id.FROZEN)
	await bm._process_unit_turn_end_effects(unit)
	check(unit.has_effect(EffectId.Id.FROZEN), "countdown: frozen survives 1 turn end off ice (manages its own duration)")
	await bm._process_unit_turn_end_effects(unit)
	check(not unit.has_effect(EffectId.Id.FROZEN), "countdown: frozen thaws after THAW_TURNS")

	bm._grid = saved_grid
	bm._effect_executor = saved_exec
	unit.queue_free()
	grid.queue_free()

# WINDY takes its heading from whatever applied it (the context's direction),
# keeps it, is redirected by a later gust, and never spreads to its neighbours
func _test_windy_heading() -> void:
	var grid = TestSuite.make_flat_grid(3, 3)
	add_child(grid)
	var executor = _make_executor(grid)
	var center = grid.get_tile(Vector3i(1, 1, 0))
	var gust := EffectContext.create(grid, null, executor)
	gust.direction = Direction.NE
	await executor.apply_effect(center, EffectId.Id.WINDY, -1, gust)
	check_eq(center.get_effect(EffectId.Id.WINDY).direction, Direction.NE, "windy: takes its heading from the applying context")

	await executor.apply_effect(center, EffectId.Id.WINDY)
	check_eq(center.get_effect(EffectId.Id.WINDY).direction, Direction.NE, "windy: a heading-less reapplication keeps the heading")

	var crosswind := EffectContext.create(grid, null, executor)
	crosswind.direction = Direction.SE
	await executor.apply_effect(center, EffectId.Id.WINDY, -1, crosswind)
	check_eq(center.get_effect(EffectId.Id.WINDY).direction, Direction.SE, "windy: a new gust redirects the tile (latest wind wins)")

	var still = grid.get_tile(Vector3i(0, 0, 0))
	await executor.apply_effect(still, EffectId.Id.WINDY)
	check_eq(still.get_effect(EffectId.Id.WINDY).direction, Direction.NONE, "windy: applied with no heading, it has none")

	var spread: Array = []
	for cell in grid.get_all_cells():
		if cell != center.cell and cell != still.cell and grid.get_tile(cell).has_effect(EffectId.Id.WINDY):
			spread.append(cell)
	check(spread.is_empty(), "windy: never spreads to neighbouring tiles", "spread to " + str(spread))
	var config: EffectConfig = EffectRegistry.get_handler(EffectId.Id.WINDY).get_effect_config()
	check(config.propagation_style == EffectHandler.PropagationStyle.NONE and not config.spreads_on_entry
		and not config.spreads_to_occupants and not config.spreads_to_tile_on_turn_end,
		"windy: config has every spread switch off")

	var burning_ctx := EffectContext.create(grid, null, executor)
	burning_ctx.direction = Direction.SW
	var wood = grid.get_tile(Vector3i(2, 2, 0))
	wood.terrain_type = BattleTileData.TerrainType.WOOD
	await executor.apply_effect(wood, EffectId.Id.BURNING, 3, burning_ctx)
	check_eq(wood.get_effect(EffectId.Id.BURNING).direction, Direction.NONE, "heading: an effect with no use for one ignores it")
	grid.queue_free()
	executor.queue_free()

# MAGNETISED takes a heading the same way WINDY does, so its tiles show the
# drifting chevrons (in its own grey)
func _test_magnetised_heading() -> void:
	var grid = TestSuite.make_flat_grid(3, 3)
	add_child(grid)
	var executor = _make_executor(grid)
	var tile = grid.get_tile(Vector3i(1, 1, 0))
	var field := EffectContext.create(grid, null, executor)
	field.direction = Direction.SW
	await executor.apply_effect(tile, EffectId.Id.MAGNETISED, -1, field)
	check(tile.has_effect(EffectId.Id.MAGNETISED), "magnetised: lands on a plain tile")
	check_eq(tile.get_effect(EffectId.Id.MAGNETISED).direction, Direction.SW, "magnetised: heading comes from the context")
	field.direction = Direction.NE
	await executor.apply_effect(tile, EffectId.Id.MAGNETISED, -1, field)
	check_eq(tile.get_effect(EffectId.Id.MAGNETISED).direction, Direction.NE, "magnetised: a new field redirects")
	var other = grid.get_tile(Vector3i(0, 0, 0))
	await executor.apply_effect(other, EffectId.Id.MAGNETISED)
	check_eq(other.get_effect(EffectId.Id.MAGNETISED).direction, Direction.NONE, "magnetised: no heading, no arrow")
	executor.queue_free()
	grid.queue_free()

# an effect's "<effect>_unit" visual on a unit: plays in bursts (not a constant
# loop), ELECTRIFIED pulses the sprite blue, and removal clears both
func _test_unit_status_visual() -> void:
	var grid = TestSuite.make_flat_grid(3, 3)
	add_child(grid)
	var executor = _make_executor(grid)
	var unit := TestSuite.try_make_unit(self, TestSuite.make_unit_data(), grid, Vector3i(1, 1, 0))
	if unit == null:
		skip("unit status visual", "Unit.tscn missing")
		executor.queue_free(); grid.queue_free()
		return
	var mat := unit.unit_sprite.material as ShaderMaterial
	await executor.apply_effect(unit, EffectId.Id.ELECTRIFIED)
	var visuals := unit.status_visuals
	var visual = visuals.animation_for(EffectId.Id.ELECTRIFIED)
	check(visual != null and visual.is_playing(), "unit visual: ELECTRIFIED starts a burst")
	await executor.apply_effect(unit, EffectId.Id.ELECTRIFIED)
	check(visuals.animation_for(EffectId.Id.ELECTRIFIED) == visual and visual.get_parent().get_children().filter(func(c): return c is AnimatedSprite2D and c != unit.unit_sprite and not c.is_queued_for_deletion()).size() == 1, "unit visual: reapplying keeps the one visual")
	var peak := 0.0
	var rested := false
	var replayed := false
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 4500 and not replayed:
		await get_tree().process_frame
		peak = max(peak, mat.get_shader_parameter("tint_amount"))
		if not visual.is_playing() and not visual.visible:
			rested = true
		elif rested and visual.is_playing():
			replayed = true
	check(rested, "unit visual: rests (hidden) between bursts instead of looping")
	check(replayed, "unit visual: plays again within the 1-3 s gap")
	check(peak > 0.1 and peak <= ActorStatusVisuals.TINT_PEAK + 0.001, "unit visual: the sprite pulses blue, softly", str(peak))
	await executor.remove_effect(unit, EffectId.Id.ELECTRIFIED)
	check(not visuals.is_showing(EffectId.Id.ELECTRIFIED) and (not is_instance_valid(visual) or visual.is_queued_for_deletion()), "unit visual: removal takes the visual away")
	await get_tree().process_frame
	check_eq(mat.get_shader_parameter("tint_amount"), 0.0, "unit visual: and the tint")
	await visuals.show_effect(EffectId.Id.BURNING)
	var smoke = visuals.animation_for(EffectId.Id.BURNING)
	check(smoke.z_index < 0 and is_equal_approx(unit.global_position.y - smoke.global_position.y, 26.0), "unit visual: BURNING smokes from behind the shoulders")
	var steady := true
	var started := Time.get_ticks_msec()
	while Time.get_ticks_msec() - started < 2500:	# longer than one pass of the loop
		await get_tree().process_frame
		steady = steady and smoke.visible and smoke.is_playing()
	check(steady, "unit visual: BURNING loops without resting")
	await visuals.hide_effect(EffectId.Id.BURNING)
	unit.queue_free()
	executor.queue_free()
	grid.queue_free()

# damage is a share of max HP; weakness applies once; elements can be resisted
func _test_percentage_damage() -> void:
	var data := UnitData.new()
	data.max_hp = 200
	var unit := Unit.new()
	unit.data = data
	check_eq(EffectDamageResolver.portion(unit, 1.0), 20, "percent: 10% of max HP at multiplier 1")
	check_eq(EffectDamageResolver.portion(unit, 0.25), 5, "percent: scales with the multiplier")
	data.weaknesses.append(EffectId.Id.BURNING)
	var hit := EffectDamageResolver.resolve(unit, EffectId.Id.BURNING, 1.0, ElementData.Element.FIRE)
	check(hit >= 24 and hit <= 30, "percent: weakness is 1.5x once", "got %d" % hit)
	data.elemental_affinities[ElementData.Element.FIRE] = 0.0
	check_eq(EffectDamageResolver.resolve(unit, EffectId.Id.BURNING, 1.0, ElementData.Element.FIRE), 0, "percent: full resistance takes nothing")
	unit.free()

# the AI's rough wind guess: one crash each, two when a liftable unit is upwind,
# own side counted against it
func _test_column_estimate() -> void:
	check_eq(EffectRules.DEFAULT_DURATION[EffectId.Id.WINDY], 4, "wind: lasts 4 rounds")
	var grid = TestSuite.make_flat_grid(6, 3)
	var units: Array[Unit] = []
	for i in 3:
		var data := UnitData.new()
		data.max_hp = 100
		data.current_hp = 100
		data.type = BattleActorData.Type.ENEMY if i == 0 else BattleActorData.Type.PLAYER
		var unit := Unit.new()
		unit.data = data
		unit.grid_position = [Vector3i(0, 0, 0), Vector3i(1, 1, 0), Vector3i(3, 1, 0)][i]
		if i > 0:
			grid.place_unit(unit, unit.grid_position)
		units.append(unit)
	var caster := units[0]
	grid.place_unit(caster, caster.grid_position)
	var candidate := ActionCandidate.new()
	candidate.ability = AbilityData.new()
	candidate.ability.effects[EffectId.Id.WINDY] = 0
	candidate.target_cell = Vector3i(2, 1, 0)
	candidate.direction = Direction.SE
	candidate.move_cell = caster.grid_position
	check_eq(ColumnEstimate.net_damage(grid, caster, candidate), 30.0, "estimate: 10 upwind + 20 downwind of opponents")
	candidate.move_cell = Vector3i(5, 1, 0)
	check_eq(ColumnEstimate.net_damage(grid, caster, candidate), 10.0, "estimate: the caster, caught at the far end, counts against")
	units[2].data.immunities.append(EffectId.Id.FEATHER)
	candidate.move_cell = caster.grid_position
	check_eq(ColumnEstimate.net_damage(grid, caster, candidate), 10.0, "estimate: FEATHER-immune units don't count")
	for unit in units:
		unit.free()
	grid.free()

# wind on many tiles leaves in one go on its last round
func _test_wind_expires_together() -> void:
	var grid = TestSuite.make_flat_grid(4, 1)
	add_child(grid)
	var executor = _make_executor(grid)
	var director := CinematicDirector.new()
	add_child(director)
	var context = EffectContext.create(grid, _make_mover(grid), executor)
	var tiles: Array[BattleTileData] = []
	for x in 4:
		tiles.append(grid.get_tile(Vector3i(x, 0, 0)))
	await executor.apply_effect_to_tiles(tiles, EffectId.Id.WINDY, context)
	check(tiles.all(func(t): return t.has_effect(EffectId.Id.WINDY)), "together: every tile is windy")

	var batches: Array = []
	var on_batch := func(gone, _id, _reason): batches.append(gone.size())
	BattleEvents.tile_effects_removed.connect(on_batch)
	var processor := TerrainTurnProcessor.new()
	for i in 3:
		await processor.process_terrain_turn(grid, context.mover, executor, director)
	check(batches.is_empty() and tiles.all(func(t): return t.has_effect(EffectId.Id.WINDY)), "together: still windy after 3 rounds")
	await processor.process_terrain_turn(grid, context.mover, executor, director)
	check_eq(batches, [4], "together: all four expire in one go on the 4th")
	check(not tiles.any(func(t): return t.has_effect(EffectId.Id.WINDY)), "together: no wind left")
	BattleEvents.tile_effects_removed.disconnect(on_batch)
	director.queue_free()

# alignment (type) and control are separate: a guest ally is on the player's
# side but the AI plays it
func _test_unit_control() -> void:
	const Type = BattleActorData.Type
	const Controller = UnitData.Controller
	var data := UnitData.new()
	for row in [
			[Type.PLAYER, Controller.DEFAULT, true], [Type.ENEMY, Controller.DEFAULT, false],
			[Type.NEUTRAL, Controller.DEFAULT, false], [Type.PLAYER, Controller.AI, false],
			[Type.ENEMY, Controller.PLAYER, true]]:
		data.type = row[0]
		data.controller = row[1]
		check_eq(data.is_player_controlled(), row[2], "control: %s + %s" % [Type.keys()[row[0]], Controller.keys()[row[1]]])

	# the AI's target filter goes by alignment, so a guest fights for the player
	var grid = TestSuite.make_flat_grid(4, 1)
	add_child(grid)
	var units: Array[Unit] = []
	for i in 3:
		var unit_data := TestSuite.make_unit_data()
		unit_data.type = [Type.PLAYER, Type.PLAYER, Type.ENEMY][i]
		unit_data.current_hp = 10
		var unit: Unit = TestSuite.new_unit(unit_data)
		add_child(unit)
		unit.grid_position = Vector3i(i, 0, 0)
		grid.place_unit(unit, unit.grid_position)
		units.append(unit)
	units[0].data.controller = Controller.AI	# the guest
	var brain := AIBrain.new()
	brain._grid = grid
	brain._board_context = AIContext.new()
	brain._board_context.acting_unit = units[0]
	var actions: Array[ActionCandidate] = []
	for target in [units[1], units[2]]:
		var action := ActionCandidate.new()
		action.ability = AbilityData.new()
		action.ability.intent = AbilityData.Intent.OFFENSIVE
		action.target_cell = target.grid_position
		actions.append(action)
	var allowed: Array = brain._filter_actions(actions)
	check(allowed.size() == 1 and allowed[0].target_cell == units[2].grid_position, "control: a guest attacks enemies, not the player's units")
	brain.free()
	for unit in units:
		unit.queue_free()
	grid.queue_free()

# a neutral grazes until attacked, sides against the attacker, and turns on
# everyone if that side then attacks it
func _test_neutral_alignment() -> void:
	const Type = BattleActorData.Type
	var grid = TestSuite.make_flat_grid(10, 1)
	add_child(grid)
	var units: Array[Unit] = []
	for i in 3:
		var data := TestSuite.make_unit_data()
		data.type = [Type.PLAYER, Type.ENEMY, Type.NEUTRAL][i]
		data.current_hp = 10
		var unit: Unit = TestSuite.new_unit(data)
		add_child(unit)
		unit.grid_position = Vector3i(i, 0, 0)
		grid.place_unit(unit, unit.grid_position)
		units.append(unit)
	var player := units[0]
	var enemy := units[1]
	var bull := units[2]
	var queue := TurnQueue.new()
	var players: Array[BattleActor] = [player]
	var enemies: Array[BattleActor] = [enemy]
	var neutrals: Array[BattleActor] = [bull]
	queue.setup(players, enemies, neutrals)

	check(queue.get_all_living_units().has(bull), "neutral: takes turns")
	check(not queue.get_all_living_enemies().has(bull), "neutral: not needed to win")
	check(not enemy.data.is_hostile_to(bull.data) and not bull.data.is_hostile_to(player.data), "neutral: nobody's opponent while grazing")

	var brain := AIBrain.new()
	brain._grid = grid
	brain._board_context = AIContext.new()
	brain._board_context.acting_unit = bull
	var actions: Array[ActionCandidate] = []
	for x in [3, 9]:
		var move := ActionCandidate.new()
		move.move_cell = Vector3i(x, 0, 0)
		actions.append(move)
	var attack := ActionCandidate.new()
	attack.ability = AbilityData.new()
	attack.target_cell = player.grid_position
	actions.append(attack)
	var grazing: Array = brain._filter_actions(actions)
	check(grazing.size() == 1 and grazing[0].move_cell.x == 3, "neutral: only wanders near home")

	BattleEvents.unit_attacked.emit(bull, player)
	check_eq(bull.data.type, Type.ENEMY, "provoked: sides against the attacker")
	check(enemies.has(bull) and not neutrals.has(bull), "provoked: moves to that side's list")
	check(not bull.data.is_player_controlled(), "provoked: AI controlled")
	BattleEvents.unit_attacked.emit(bull, player)
	check(not bull.data.enraged, "provoked: more hits from the other side change nothing")

	BattleEvents.unit_attacked.emit(bull, enemy)
	check(bull.data.enraged and bull.data.type == Type.NEUTRAL, "betrayed: neutral and enraged")
	check(bull.data.is_hostile_to(player.data) and bull.data.is_hostile_to(enemy.data), "betrayed: attacks everyone")
	check(player.data.is_hostile_to(bull.data) and enemy.data.is_hostile_to(bull.data), "betrayed: anyone may fight back")
	check(queue.get_all_living_enemies().has(bull), "betrayed: must be dealt with to win")

	bull.data._restore_authored_alignment()
	check(bull.data.is_grazing() and bull.data.controller == UnitData.Controller.DEFAULT, "next battle: neutral again")

	BattleEvents.unit_attacked.disconnect(queue._on_unit_attacked)
	BattleManager.turn_ended.disconnect(queue._on_turn_ended)
	queue.free()
	brain.free()
	for unit in units:
		unit.queue_free()
	grid.queue_free()

# a death from anything (here effect damage) decides the battle. An action that
# settles it ends the turn (player and AI actions both resolve through
# _enter_resolving); both sides falling in one turn is a loss
signal _action_done

func _test_victory_by_effect() -> void:
	for row in [["victory", false, true], ["double wipe", true, false]]:
		var grid = TestSuite.make_flat_grid(3, 1)
		add_child(grid)
		var executor = _make_executor(grid)
		var units: Array[Unit] = []
		for i in 2:
			var data := TestSuite.make_unit_data()
			data.type = [BattleActorData.Type.PLAYER, BattleActorData.Type.ENEMY][i]
			data.max_hp = 10
			data.current_hp = 10
			var unit: Unit = TestSuite.new_unit(data)
			add_child(unit)
			unit.grid_position = Vector3i(i, 0, 0)
			grid.place_unit(unit, unit.grid_position)
			units.append(unit)
		var players: Array[BattleActor] = [units[0]]
		var enemies: Array[BattleActor] = [units[1]]
		var queue := TurnQueue.new()
		add_child(queue)
		queue.setup(players, enemies)
		BattleManager.turn_ended.disconnect(queue._on_turn_ended)
		BattleManager._turn_queue = queue
		BattleManager.battle_over = false
		var results: Array = []
		var on_end := func(won: bool): results.append(won)
		BattleManager.battle_ended.connect(on_end)

		await executor.apply_damage(units[1], 999)
		if row[1]:
			await executor.apply_damage(units[0], 999)
		check(results.is_empty(), "%s: not called while the action is still resolving" % row[0])
		get_tree().process_frame.connect(func(): _action_done.emit(), CONNECT_ONE_SHOT)
		await BattleManager._enter_resolving(_action_done, BattleManager.BattleState.ACTION_SELECT)
		check_eq(results, [row[2]], "%s: the turn ends and the result is called" % row[0])

		BattleManager.battle_ended.disconnect(on_end)
		BattleEvents.unit_attacked.disconnect(queue._on_unit_attacked)
		BattleManager.reset()
		BattleManager._turn_queue = null
		BattleManager.battle_over = false
		for node in units + [queue, executor, grid]:
			node.queue_free()
		await get_tree().process_frame

# wind re-acts when a tile is freed. Player and AI actions both finish through
# BattleManager._enter_resolving, which is what's driven here
func _test_wind_settles() -> void:
	var grid = TestSuite.make_flat_grid(8, 1)
	add_child(grid)
	var mover := UnitMover.new()
	add_child(mover)
	var camera = TestSuite.CameraDummy.new()
	add_child(camera)
	var executor := EffectExecutor.new()
	add_child(executor)
	executor.setup(grid, mover, null, null)
	mover.setup(grid, executor, func(c): return Vector2(c.x * 32, 0), camera)
	var make := func(x: int) -> Unit:
		var data := TestSuite.make_unit_data()
		data.max_hp = 100
		data.current_hp = 100
		var unit: Unit = TestSuite.new_unit(data)
		add_child(unit)
		unit.grid_position = Vector3i(x, 0, 0)
		grid.place_unit(unit, unit.grid_position)
		return unit
	# wind blowing SE over tiles 0-3; a pair held against a blocker on tile 3
	var back: Unit = make.call(1)
	var front: Unit = make.call(2)
	var blocker: Unit = make.call(3)
	blocker.data.immunities.append(EffectId.Id.FEATHER)
	for x in 4:
		var tile := grid.get_tile(Vector3i(x, 0, 0))
		tile.apply_effect(EffectId.Id.WINDY)
		tile.get_effect(EffectId.Id.WINDY).direction = Direction.SE
	var at := func(unit: Unit) -> int: return unit.grid_position.x

	await executor.settle_wind()
	check_eq([at.call(back), at.call(front)], [1, 2], "settle: nobody moves (or falls) while blocked")
	check(not front.has_effect(EffectId.Id.FEATHER) and front.data.current_hp == 100, "settle: and nothing happens to them")

	# the blocker leaves; an action resolving (either side's) sets the pair off
	grid.move_actor(blocker, blocker.grid_position, Vector3i(7, 0, 0))
	var previous := BattleManager._effect_executor
	BattleManager._effect_executor = executor
	BattleManager.battle_over = false
	get_tree().process_frame.connect(func(): _action_done.emit(), CONNECT_ONE_SHOT)
	await BattleManager._enter_resolving(_action_done, BattleManager.BattleState.ACTION_SELECT)
	# the front one clears the wind; the one behind blows into it and bumps it on,
	# then, still in the wind, carries on into the tile that freed
	check_eq([at.call(front), at.call(back)], [5, 4], "settle: the front one goes, then the one behind, all the way out")
	check(mover.struck_hazard, "settle: the move that set it off can't be undone")
	check_eq(front.data.get_effect(EffectId.Id.FEATHER).rounds_remaining, -1, "settle: the wind's feather has no time limit")
	BattleManager._effect_executor = previous
	BattleManager.current_state = BattleManager.BattleState.SETUP

	# a fallen unit is blown too, one to a tile; a destroyed object frees the way
	for unit in [back, front]:
		grid.remove_unit(unit.grid_position)
	var body: Unit = make.call(0)
	body.data.is_dead = true
	var barrel: BattleObject = TestSuite.new_object()
	barrel.data = TestSuite.make_object_data(false)
	barrel.data.resolve()
	barrel.data.is_movable = false	# something the wind can't shift
	add_child(barrel)
	grid.place_object(barrel, Vector3i(1, 0, 0))
	await executor.settle_wind()
	check_eq(at.call(body), 0, "settle: an object holds a body back")
	grid.remove_object(Vector3i(1, 0, 0))
	await executor.settle_wind()
	check_eq(at.call(body), 4, "settle: the object gone, the body is blown clear of the wind")

	# a second body blown into it: momentum passes on, one per tile
	var second: Unit = make.call(2)
	second.data.is_dead = true
	await executor.settle_wind()
	check(second.grid_position != body.grid_position and grid.get_tile(second.grid_position).unit_ref == second and grid.get_tile(body.grid_position).unit_ref == body, "settle: bodies never share a tile")
	check(at.call(body) > 4, "settle: a body struck by another gives way", str(at.call(body)))

	# an ability's feather keeps its limit; an immune unit stays put
	var spelled: Unit = make.call(0)
	await executor.apply_effect(spelled, EffectId.Id.FEATHER)
	var heavy: Unit = make.call(1)
	heavy.data.immunities.append(EffectId.Id.FEATHER)
	await executor.settle_wind()
	check_eq(at.call(heavy), 1, "settle: an immune unit stays put")
	grid.remove_unit(heavy.grid_position)
	await executor.settle_wind()
	check(at.call(spelled) > 0 and spelled.data.get_effect(EffectId.Id.FEATHER).rounds_remaining > 0, "settle: an ability's feather still wears off")

	for node in [back, front, blocker, body, second, spelled, heavy, barrel, grid, mover, camera, executor]:
		node.queue_free()

# crates and barrels are blown like anything else, riders and all
func _test_wind_moves_objects() -> void:
	var world := func(c: Vector3i) -> Vector2: return Vector2((c.x - c.y) * 16, (c.x + c.y) * 8)
	var made: Array[Node] = []
	var build := func() -> Dictionary:
		var grid = TestSuite.make_flat_grid(10, 1)
		var mover := UnitMover.new()
		var camera = TestSuite.CameraDummy.new()
		var executor := EffectExecutor.new()
		for node in [grid, mover, camera, executor]:
			add_child(node)
			made.append(node)
		executor.setup(grid, mover, null, null)
		mover.setup(grid, executor, world, camera)
		return { "grid": grid, "mover": mover, "executor": executor }
	var unit_at := func(grid: BattleGrid, cell: Vector3i) -> Unit:
		var data := TestSuite.make_unit_data()
		data.max_hp = 100
		data.current_hp = 100
		var unit: Unit = TestSuite.new_unit(data)
		add_child(unit)
		made.append(unit)
		unit.grid_position = cell
		unit.global_position = world.call(cell)
		grid.place_unit(unit, cell)
		return unit
	var object_at := func(grid: BattleGrid, x: int, walkable: bool) -> BattleObject:
		var object: BattleObject = TestSuite.new_object()
		object.data = TestSuite.make_object_data(walkable, 50)
		object.data.resolve()
		add_child(object)
		made.append(object)
		grid.place_object(object, Vector3i(x, 0, 0))
		return object
	# exactly what Call Wind does: the column of surfaces, all at once
	var call_wind := func(w: Dictionary, from: int, to: int) -> void:
		var tiles: Array[BattleTileData] = []
		for x in range(from, to + 1):
			tiles.append(w.grid.get_tile(AbilityLine.surface_cell(w.grid, Vector2i(x, 0))))
		var context := EffectContext.create(w.grid, w.mover, w.executor)
		context.direction = Direction.SE
		await w.executor.apply_effect_to_tiles(tiles, EffectId.Id.WINDY, context)
		await w.executor.settle_wind()

	# a crate with a unit on top
	var w: Dictionary = build.call()
	var crate: BattleObject = object_at.call(w.grid, 1, true)
	var rider: Unit = unit_at.call(w.grid, Vector3i(0, -1, 1))
	await call_wind.call(w, 0, 4)
	check_eq(crate.grid_position, Vector3i(5, 0, 0), "crate: blown to the end of the wind")
	check_eq(rider.grid_position, Vector3i(4, -1, 1), "crate: its rider goes with it")
	check(w.grid.get_tile(rider.grid_position).unit_ref == rider and w.grid.get_tile(Vector3i(0, -1, 1)) == null, "crate: the old top is gone")
	check(rider.global_position == world.call(rider.grid_position), "crate: the rider is drawn on top", str(rider.global_position))
	check(rider.z_index > crate.z_index, "crate: and over the crate")
	check(rider.data.current_hp == 100 and not rider.has_effect(EffectId.Id.FEATHER), "crate: the rider is carried, not blown")
	check(w.grid.get_tile(Vector3i(1, 0, 0)).has_effect(EffectId.Id.WINDY), "crate: the wind stays where the crate was")

	# a barrel with nothing on it
	w = build.call()
	var barrel: BattleObject = object_at.call(w.grid, 1, false)
	await call_wind.call(w, 0, 4)
	check_eq(barrel.grid_position, Vector3i(5, 0, 0), "barrel: blown down the column")

	# a unit blown into a crate passes its momentum on
	w = build.call()
	var blown: Unit = unit_at.call(w.grid, Vector3i(0, 0, 0))
	crate = object_at.call(w.grid, 2, true)
	await call_wind.call(w, 0, 4)
	check(blown.data.current_hp == 100 and crate.data.current_hp == 50, "bump: no damage when the crate can give way")
	check(crate.grid_position.x >= 5 and blown.grid_position.x >= 4, "bump: both end up out of the wind", str([blown.grid_position, crate.grid_position]))

	# a crate held against something keeps its rider; freed, they go together
	w = build.call()
	crate = object_at.call(w.grid, 1, true)
	rider = unit_at.call(w.grid, Vector3i(0, -1, 1))
	var post: BattleObject = object_at.call(w.grid, 2, false)
	post.data.is_movable = false
	await call_wind.call(w, 0, 4)
	check(crate.grid_position.x == 1 and rider.grid_position == Vector3i(0, -1, 1), "held crate: it and its rider stay put")
	w.grid.remove_object(Vector3i(2, 0, 0))
	await w.executor.settle_wind()
	check(crate.grid_position.x == 5 and rider.grid_position == Vector3i(4, -1, 1), "held crate: freed, they slide off together", str([rider.grid_position, crate.grid_position]))

	for node in made:
		node.queue_free()

# actors ignore the tile lights and reflect the glow of the tile they occupy
func _test_ground_glow() -> void:
	var grid = TestSuite.make_flat_grid(3, 1)
	add_child(grid)
	var manager := TileVisualManager.new()
	add_child(manager)
	manager.setup(grid, null, null)
	var unit := TestSuite.new_unit(TestSuite.make_unit_data())
	add_child(unit)
	grid.place_unit(unit, Vector3i.ZERO)
	var object := TestSuite.new_object()
	object.data = TestSuite.make_object_data(false)
	add_child(object)
	check(unit.unit_sprite.light_mask == 0 and unit.light_mask == 0, "glow: tile lights don't touch a unit")
	check(unit.unit_shadow.light_mask != 0, "glow: its shadow is lit like the ground")
	var late := Node2D.new()
	unit.unit_visual_root.add_child(late)
	check(late.light_mask == 0, "glow: nor anything added to it later")
	var object_body := object.get_node("VisualRoot/ObjectSprite") as AnimatedSprite2D
	check(object_body.light_mask == 0 and object_body.material != unit.unit_sprite.material, "glow: objects too, with their own material")

	var tile := grid.get_tile(Vector3i.ZERO)
	tile.apply_effect(EffectId.Id.WINDY)
	manager._update_effect_light(tile)
	var material := unit.unit_sprite.material as ShaderMaterial
	manager._process(1.0)
	check(unit.ground_glow > 0.0 and material.get_shader_parameter("glow_amount") == unit.ground_glow, "glow: a unit on a lit tile reflects it")
	check(material.get_shader_parameter("glow_color") == manager.get_effect_color(EffectId.Id.WINDY), "glow: in the tile's colour")
	grid.move_actor(unit, Vector3i.ZERO, Vector3i(2, 0, 0))
	manager._process(1.0)
	check_eq(unit.ground_glow, 0.0, "glow: gone once it steps off")
	for node in [unit, object, manager, grid]:
		node.queue_free()

# a gust moves everyone at once, and hurts them only after they've arrived
func _test_gust_moves_together() -> void:
	var grid = TestSuite.make_flat_grid(8, 1)
	var mover := UnitMover.new()
	var camera = TestSuite.CameraDummy.new()
	var executor := EffectExecutor.new()
	for node in [grid, mover, camera, executor]:
		add_child(node)
	var world := func(c: Vector3i) -> Vector2: return Vector2(c.x * 32, 0)
	executor.setup(grid, mover, null, null)
	mover.setup(grid, executor, world, camera)
	var units: Array[Unit] = []
	for x in [0, 3]:
		var data := TestSuite.make_unit_data()
		data.max_hp = 100
		data.current_hp = 100
		var unit: Unit = TestSuite.new_unit(data)
		add_child(unit)
		unit.grid_position = Vector3i(x, 0, 0)
		unit.global_position = world.call(unit.grid_position)
		grid.place_unit(unit, unit.grid_position)
		units.append(unit)
	var tiles: Array[BattleTileData] = []
	for x in 8:
		tiles.append(grid.get_tile(Vector3i(x, 0, 0)))
	var context := EffectContext.create(grid, mover, executor)
	context.direction = Direction.SE
	var state := { "done": false }
	var run := func():
		await executor.apply_effect_to_tiles(tiles, EffectId.Id.WINDY, context)
		state["done"] = true
	run.call()
	await wait_until(func(): return units[1].global_position.x > 96.0, 5.0)
	check_eq(units[0].global_position.x, 0.0, "gust: the front one sets off first")
	await wait_until(func(): return units[0].global_position.x > 0.0, 5.0)
	check(units[1].global_position.x < 224.0, "gust: the one behind follows while it's still going")
	check(units[0].data.current_hp == 100 and units[1].data.current_hp == 100, "gust: nothing hurts while they're in the air")
	await wait_until(func(): return state["done"], 10.0)
	check_eq([units[0].grid_position.x, units[1].grid_position.x], [6, 7], "gust: they end where the push rules put them")
	check_eq([units[0].global_position.x, units[1].global_position.x], [192.0, 224.0], "gust: and are drawn there")
	check(units[1].data.current_hp < 100, "gust: the crash damage lands afterwards", str(units[1].data.current_hp))
	check(not mover.is_gathering() and not mover.is_moving(), "gust: the mover is left ready")
	for node in units + [grid, mover, camera, executor]:
		node.queue_free()

# the AI's idea of where a walk ends must be where it really ends
func _test_move_prediction() -> void:
	# [label, effect, its direction, walk to x, a bystander's x or -1]
	var cases := [
		["against the wind", EffectId.Id.WINDY, Direction.NW, 4, -1],
		["riding the wind", EffectId.Id.WINDY, Direction.SE, 2, -1],
		["into a bystander", EffectId.Id.WINDY, Direction.SE, 2, 6],
		["onto ice", EffectId.Id.SLIPPERY, Direction.NONE, 2, -1],
	]
	for case in cases:
		var grid = TestSuite.make_flat_grid(10, 1)
		var mover := UnitMover.new()
		var camera = TestSuite.CameraDummy.new()
		var executor := EffectExecutor.new()
		for node in [grid, mover, camera, executor]:
			add_child(node)
		var world := func(c: Vector3i) -> Vector2: return Vector2(c.x * 32, 0)
		executor.setup(grid, mover, null, null)
		mover.setup(grid, executor, world, camera)
		var units: Array[Unit] = []
		for x in [0, case[4]]:
			if x < 0:
				continue
			var data := TestSuite.make_unit_data()
			data.max_hp = 100
			data.current_hp = 100
			var unit: Unit = TestSuite.new_unit(data)
			add_child(unit)
			unit.grid_position = Vector3i(x, 0, 0)
			unit.global_position = world.call(unit.grid_position)
			grid.place_unit(unit, unit.grid_position)
			units.append(unit)
		for x in range(2, 9):
			var tile: BattleTileData = grid.get_tile(Vector3i(x, 0, 0))
			tile.apply_effect(case[1])
			tile.get_effect(case[1]).direction = case[2]
		var path: Array[Vector3i] = []
		for x in range(1, case[3] + 1):
			path.append(Vector3i(x, 0, 0))
		var walker := units[0]
		var guess := MovePredictor.predict(grid, walker, walker.grid_position, path)
		var before := units.map(func(u): return u.data.current_hp)
		var pathfinder := Pathfinder.new()
		add_child(pathfinder)
		pathfinder.setup(grid)
		await mover.start_sequence(walker, MovementSequence.create(pathfinder.generate_movement_steps(walker.grid_position, path)))
		check_eq(walker.grid_position, guess["cell"], "predict %s: ends where it said" % case[0])
		for i in units.size():
			check_eq(before[i] - units[i].data.current_hp, int(guess["damage"].get(units[i], 0)), "predict %s: damage to unit %d" % [case[0], i])
		for node in units + [grid, mover, camera, executor, pathfinder]:
			node.queue_free()
		await get_tree().process_frame

	var brain_tier := func(rank: AIProfile.Intelligence, roll: float) -> int: return AIBrain._roll_tier(rank, roll)
	check_eq([brain_tier.call(AIProfile.Intelligence.NORMAL, 0.1), brain_tier.call(AIProfile.Intelligence.NORMAL, 0.5), brain_tier.call(AIProfile.Intelligence.NORMAL, 0.9)], [0, 1, 2], "intelligence: a normal unit can play worse or better than usual")
	check_eq([brain_tier.call(AIProfile.Intelligence.DUMB, 0.5), brain_tier.call(AIProfile.Intelligence.SMART, 0.5)], [0, 2], "intelligence: dumb and smart mostly stay in their own third")
