class_name DebugExplainerTests
extends TestSuite

# DebugExplainer: each debug action is explained in plain lines, with the
# reason taken from the same rules the effects follow.

var _grid: BattleGrid
var _executor: EffectExecutor

func _init() -> void:
	suite_name = "DebugExplainer"

func run() -> void:
	await _test_went_out_on_wrong_terrain()
	await _test_applied_and_neutralized()
	await _test_side_effects_and_terrain()
	await _test_heading()
	await _test_remove_and_clear()
	await _test_nothing_changed()
	await _test_unit_targets()

func _setup(terrain: BattleTileData.TerrainType = BattleTileData.TerrainType.NORMAL) -> void:
	_grid = TestSuite.make_flat_grid(3, 3, terrain)
	add_child(_grid)
	_executor = EffectExecutor.new()
	add_child(_executor)
	_executor.setup(_grid, null, null, null)

func _teardown() -> void:
	_grid.queue_free()
	_executor.queue_free()

const CELLS: Array[Vector3i] = [Vector3i(0, 0, 0), Vector3i(1, 0, 0)]

# runs `work` between begin and finish and returns the explanation
func _explain(work: Callable, action: Dictionary) -> Array[String]:
	var explainer := DebugExplainer.new()
	explainer.begin(_grid, _executor)
	await work.call()
	action["cells"] = CELLS
	return explainer.finish(action)

func _apply(effect_id: EffectId.Id, direction := Direction.NONE) -> Array[String]:
	return await _explain(func():
		var context := EffectContext.create(_grid, null, _executor)
		context.direction = direction
		for cell in CELLS:
			await _executor.apply_effect(_grid.get_tile(cell), effect_id, -1, context)
	, {"kind": "apply", "effect_id": effect_id, "direction": direction})

func _test_went_out_on_wrong_terrain() -> void:
	_setup()
	var lines := await _apply(EffectId.Id.BURNING)
	check_eq(lines, ["BURNING went out at once on 2 tiles: NORMAL can't sustain it (needs WOOD, DRY_GRASS)"],
		"went out: names the terrain and what the effect needs")
	_teardown()

func _test_applied_and_neutralized() -> void:
	_setup(BattleTileData.TerrainType.WOOD)
	check_eq(await _apply(EffectId.Id.BURNING), ["BURNING applied on 2 tiles"], "applied: plain apply on sustaining terrain")
	check_eq(await _apply(EffectId.Id.BURNING), ["BURNING refreshed on 2 tiles"], "refreshed: reapplying says so")
	var lines := await _apply(EffectId.Id.SOAKED)
	check(lines.has("SOAKED neutralized BURNING on 2 tiles"), "neutralized: names what cancelled what", str(lines))
	_teardown()

func _test_side_effects_and_terrain() -> void:
	_setup()
	var lines := await _apply(EffectId.Id.FROZEN)
	check(lines.has("FROZEN applied on 2 tiles"), "side effects: the effect itself", str(lines))
	check(lines.has("+SLIPPERY on 2 tiles (set off by FROZEN)"), "side effects: effects it lays down, credited to it", str(lines))
	check(lines.has("terrain NORMAL -> ICE on 2 tiles"), "side effects: terrain it converts", str(lines))
	_teardown()

func _test_heading() -> void:
	_setup()
	check_eq(await _apply(EffectId.Id.WINDY, Direction.NE), ["WINDY applied, heading NE on 2 tiles"], "heading: a directional effect reports it")
	var lines := await _apply(EffectId.Id.SOAKED, Direction.SE)
	check_eq(lines, ["SOAKED applied (it has no heading: SE ignored) on 2 tiles"], "heading: an effect without one says it was ignored")
	_teardown()

func _test_remove_and_clear() -> void:
	_setup()
	await _apply(EffectId.Id.SOAKED)
	var lines := await _explain(func():
		for cell in CELLS:
			await _executor.remove_effect(_grid.get_tile(cell), EffectId.Id.SOAKED)
	, {"kind": "remove", "effect_id": EffectId.Id.SOAKED})
	check_eq(lines, ["removed SOAKED from 2 tiles"], "remove: what came off and where")
	lines = await _explain(func(): pass, {"kind": "remove", "effect_id": EffectId.Id.BURNING})
	check_eq(lines, ["BURNING wasn't on any target"], "remove: says when there was nothing to remove")
	_teardown()

func _test_nothing_changed() -> void:
	_setup()
	check_eq(await _explain(func(): pass, {"kind": "tick"}), ["no change"], "no change: says so rather than nothing")
	_teardown()

# effects aimed at the unit standing on a tile: named by the unit, immunity
# explained, and a tile + unit pair described as such
func _test_unit_targets() -> void:
	_setup()
	var data := TestSuite.make_unit_data()
	data.name = "Pip"
	var unit := TestSuite.try_make_unit(self, data, _grid, CELLS[0])
	if unit == null:
		_teardown()
		return
	var at_unit := func(effect_id: EffectId.Id, targets: Array) -> Array[String]:
		return await _explain(func():
			for t in targets:
				await _executor.apply_effect(t, effect_id)
		, {"kind": "apply", "effect_id": effect_id, "targets": targets.map(DebugExplainer.key_of)})
	check_eq(await at_unit.call(EffectId.Id.SOAKED, [unit]), ["SOAKED applied on Pip"], "units: named by the unit")
	unit.data.immunities.append(EffectId.Id.FROZEN)
	check_eq(await at_unit.call(EffectId.Id.FROZEN, [unit]), ["FROZEN had no effect on Pip: immune to it"], "units: immunity explained")
	var tile := _grid.get_tile(CELLS[0])
	var lines: Array[String] = await at_unit.call(EffectId.Id.BURNING, [tile, unit])
	check(lines.has("BURNING went out at once on (0, 0, 0): NORMAL can't sustain it (needs WOOD, DRY_GRASS)"), "units: tile and unit reported separately", str(lines))
	check(lines.any(func(l): return l.begins_with("BURNING") and l.contains("Pip")), "units: the unit's own result is reported", str(lines))
	var removed := await _explain(func():
		await _executor.remove_effect(unit, EffectId.Id.SOAKED)
	, {"kind": "remove", "effect_id": EffectId.Id.SOAKED, "targets": [DebugExplainer.key_of(unit)]})
	check(removed.has("removed SOAKED from Pip"), "units: removal named by the unit", str(removed))
	unit.queue_free()
	_teardown()
