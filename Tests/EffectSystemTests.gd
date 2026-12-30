class_name EffectSystemTests
extends TestSuite

func _init() -> void:
	suite_name = "EffectSystem"

func run() -> void:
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
	# damage_multiplier is 0.5 (BurningHandler.get_effect_config), so
	# base_amount = int(Constants.BASE_DAMAGE_UNIT * 0.5) = 5, and
	# EffectDamageResolver applies +/-20% variance (int(5*0.2)=1) with no
	# weakness bonus (this test object has none configured) — so the actual
	# damage must land in [4, 5], not merely "greater than zero"
	var base_amount := int(Constants.BASE_DAMAGE_UNIT * 0.5)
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
	check_eq(object.data.current_hp, mini(hp_before + int(Constants.BASE_DAMAGE_UNIT * 0.25), object.data.max_hp),
		"config: REGEN heals heal_multiplier * BASE_DAMAGE_UNIT")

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
	check(visuals.animation_for(EffectId.Id.ELECTRIFIED) == visual and visual.get_parent().get_children().filter(func(c): return c is AnimatedSprite2D and c != unit.unit_sprite).size() == 1, "unit visual: reapplying keeps the one visual")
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
	unit.queue_free()
	executor.queue_free()
	grid.queue_free()
