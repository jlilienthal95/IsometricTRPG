class_name BattleSceneTests
extends TestSuite

# Abilities cast for real inside battle_scene.tscn: the actual executor,
# camera, director, effect scenes and unit sprites, and the abilities exactly
# as authored (hit chance, power, rider effects) — not copies trimmed down to
# isolate one thing. Catches the class of bug unit tests can't see: a hit on the
# wrong animation frame, an effect that never appears, a line that skips tiles,
# MP spent twice, or a cast that never finishes (Call Wind's WINDY beats once
# soft-locked the director: every cast here must report ability_complete).
#
# Depends on the authored battle (Marta, Theo, Auburn and their abilities);
# anything missing is skipped, not failed. Takes ~40 s: every cast plays in
# full. Runs last so it can't leave global battle state behind for others.
# Targets are kept alive (999 HP) so a lethal blow can't end the battle midway.

const BATTLE_SCENE := "res://Scenes/Battle/battle_scene.tscn"
const CALL_WIND := "res://Data/Abilities/Call_Wind/Call_Wind.tres"
const CAST_TIMEOUT := 30.0
const RNG_SEED := 20261229	# damage variance / crits: same rolls every run

var _scene: Node
var _executor: UnitAbilityExecutor
var _stuck := false	# a cast never finished: later casts would be refused

func _init() -> void:
	suite_name = "BattleScene"

func run() -> void:
	if not ResourceLoader.exists(BATTLE_SCENE):
		skip("battle scene casts", "battle_scene.tscn missing")
		return
	seed(RNG_SEED)
	_scene = load(BATTLE_SCENE).instantiate()
	add_child(_scene)
	_executor = _scene.get_node("UnitAbilityExecutor")
	# the casts are driven from here: however the units are authored, keep the AI
	# out (the first turn is still deferred at this point)
	var authored := {}
	for u in _scene.get_node("TurnQueue").get_all_units():
		authored[u.data] = u.data.controller
		u.data.controller = UnitData.Controller.PLAYER
	var ready: bool = await wait_until(func(): return _unit("Marta") != null and _unit("Theo") != null, 10.0)
	if not ready:
		skip("battle scene casts", "Marta / Theo not spawned")
	else:
		await wait_until(func(): return not _executor._is_executing, CAST_TIMEOUT)
		_test_direction_names()
		await _test_hit_frames()
		await _test_move_nowhere()
		await _test_ai_stay_put()
		_test_stranding_both_controls()
		await _test_ai_retargets()
		await _test_mp_spent_once()
		await _test_debug_panel()
		await _test_effect_hits_staged()
		await _test_half_steps()
		await _test_line_ability()	# the wind pushes units off their tiles
		await _test_battle_end()	# very last: it ends the battle
	for data in authored:
		data.controller = authored[data]
	_scene.queue_free()
	BattleManager.reset()
	await get_tree().process_frame

# the authored pool and lava: where things are drawn on a half step, and what
# the mouse picks there. A player and an AI move through the same mover
func _test_half_steps() -> void:
	var grid := _grid()
	var water: Array = grid.get_all_cells().filter(func(c):
		var t := grid.get_tile(c)
		return t.surface_drop > 0 and t.terrain_type == BattleTileData.TerrainType.WATER and not grid.is_cell_occupied(c))
	if water.is_empty():
		skip("half steps", "no free half-step water on the map")
		return
	water.sort()
	var cell: Vector3i = water[0]
	var tile := grid.get_tile(cell)
	var layer: TileMapLayer = tile.source_layer
	var full: Vector2 = layer.to_global(layer.map_to_local(Vector2i(cell.x, cell.y))) - Vector2(0, Constants.TILE_ORIGIN_OFFSET)
	var surface: Vector2 = _scene.grid_to_world(cell)
	check(tile.is_walkable, "half step: water can be waded")
	check_eq(surface - full, Vector2(0, Constants.HALF_STEP_PX), "half step: the surface is half a step down")
	check_eq(_scene.stand_position(cell) - surface, Vector2(0, Constants.WATER_WADE_DEPTH), "half step: a unit stands below the water")
	check_eq(grid.pick_cell(grid.get_reference_layer(), surface + Vector2(0, -3)), Vector2i(cell.x, cell.y), "half step: the mouse picks the sunk surface")
	check_eq(_scene.world_to_grid(surface, cell.z), cell, "half step: world_to_grid inverts grid_to_world")

	var unit := _unit("Marta")
	var home: Vector3i = unit.grid_position
	grid.move_actor(unit, home, cell, true)
	unit.global_position = _scene.stand_position(cell)
	unit.update_z_index()
	check_eq(unit.wade_depth, float(Constants.WATER_WADE_DEPTH), "half step: wading unit is submerged")
	check(not unit.unit_shadow.visible, "half step: no shadow in water")
	var visuals: TileVisualManager = _scene.get_node("TileVisualManager")
	tile.set_terrain(BattleTileData.TerrainType.ICE, true)
	visuals.refresh(tile)
	await get_tree().create_timer(0.3).timeout
	check_eq(unit.global_position, surface, "half step: frozen water is stood on")
	check_eq(unit.wade_depth, 0.0, "half step: nothing submerged on ice")
	check(layer.get_cell_alternative_tile(Vector2i(cell.x, cell.y)) != 0, "half step: ice is drawn lowered")
	tile.restore_base_terrain()
	visuals.refresh(tile)
	await get_tree().create_timer(0.3).timeout
	check_eq(unit.global_position, _scene.stand_position(cell), "half step: thawed water is waded again")
	check_eq(layer.get_cell_alternative_tile(Vector2i(cell.x, cell.y)), 0, "half step: the authored water is back")
	# the rules read height, not the cell's z
	check_eq(grid.height(cell), float(cell.z - 1), "half step: wading is a level down")
	var bank: Vector3i = cell + Vector3i(-1, 0, 0)
	check_eq(grid.height(bank), float(cell.z), "half step: the bank is at full height")
	var pathfinder: Pathfinder = _scene.get("_pathfinder")
	var steps := pathfinder.generate_movement_steps(bank, [cell] as Array[Vector3i])
	check(steps[0].is_jump, "half step: getting into water is a jump")
	check(unit.data.jump_height >= 1, "half step: everyone can climb back out")
	check(not ForcedMovement.has_room(grid, cell, Direction.between(cell, bank)), "half step: no push up out of the water")
	check(ForcedMovement.has_room(grid, bank, Direction.between(bank, cell), unit), "half step: a push can drop into the water")
	tile.set_terrain(BattleTileData.TerrainType.ICE, true)
	check_eq(grid.height(cell), cell.z - 0.5, "half step: ice is half a level down")
	check(not ForcedMovement.has_room(grid, cell, Direction.between(cell, bank)), "half step: a slide stops at the bank")
	tile.restore_base_terrain()

	grid.move_actor(unit, cell, home, true)
	unit.global_position = _scene.stand_position(home)
	unit.update_z_index()
	check_eq(unit.wade_depth, 0.0, "half step: dry again on land")

func _unit(unit_name: String) -> Unit:
	for u in BattleManager.player_units + BattleManager.enemy_units:
		if u is Unit and u.data.name == unit_name:
			return u
	return null

func _grid() -> BattleGrid:
	return _scene.get("_battle_grid")

# starts a real cast; pair with _finished() to wait for it
func _cast(caster: Unit, cell: Vector3i, ability: AbilityData, direction: Direction.Cardinal = Direction.NONE) -> Dictionary:
	var state := {"complete": false}
	_executor.ability_complete.connect(func(): state["complete"] = true, CONNECT_ONE_SHOT)
	_executor.execute_ability(caster, cell, ability, _scene.get_node("BattleCamera"),
		_scene.get_node("ActionResolver"), _scene.get_node("EffectExecutor"), direction)
	return state

# every cast must end in ability_complete, with the director drained: a beat
# that never returns leaves the executor waiting forever and the turn stuck
func _finished(state: Dictionary, label: String) -> bool:
	var done: bool = await wait_until(func(): return state["complete"], CAST_TIMEOUT)
	check(done, "finishes: %s" % label,
		"no ability_complete after %ds (director busy: %s)" % [CAST_TIMEOUT, _executor._director.is_busy()])
	if not done:
		_stuck = true
	return done

func _make_durable(unit: Unit) -> void:
	unit.data.max_hp = 999
	unit.data.current_hp = 999

# a "move" that goes nowhere (an AI staying put after it has acted, or aiming
# for a tile it can no longer reach) must still finish: it once completed before
# anyone was listening, and the turn hung
func _test_move_nowhere() -> void:
	await wait_until(func(): return BattleManager.active_unit is Unit, 5.0)
	var unit: Unit = BattleManager.active_unit
	BattleManager.change_state(BattleManager.BattleState.MOVE_SELECT)
	BattleManager.confirm_move(unit.grid_position)	# not awaited: it may never return
	var done: bool = await wait_until(func(): return BattleManager.current_state == BattleManager.BattleState.ACTION_SELECT, 5.0)
	check(done, "move: staying put finishes", "state stuck at %s" % BattleManager.current_state)

# the same through the AI's own move step: staying put, or aiming at a tile
# that's taken by the time it gets there, is skipped rather than attempted
func _test_ai_stay_put() -> void:
	var unit: Unit = BattleManager.active_unit
	var brain: AIBrain = _scene.get("_ai_brain")
	var other := _unit("Theo" if unit.data.name != "Theo" else "Marta")
	unit.data.has_moved = false
	BattleManager.change_state(BattleManager.BattleState.ACTION_SELECT)
	for target in [unit.grid_position, other.grid_position]:
		var action := ActionCandidate.new()
		action.move_cell = target
		var at := unit.grid_position
		await brain._execute_move(unit, action)
		check(unit.grid_position == at and unit.can_move() and BattleManager.current_state == BattleManager.BattleState.ACTION_SELECT,
			"AI move: %s is skipped" % ("staying put" if target == at else "a taken tile"))

# the player's highlighted range and the AI's candidate moves must agree about
# an icy ally they'd be stranded on
func _test_stranding_both_controls() -> void:
	var grid := _grid()
	var pathfinder: Pathfinder = _scene.get("_pathfinder")
	var walker := _unit("Marta")
	var query := RangeQuery.for_movement(walker.data)
	var player := TurnContext.for_unit(walker, pathfinder)
	var ai := ActionEnumerator.get_reachable_tiles(walker, grid.get_tile(walker.grid_position), pathfinder)
	check_eq(ai, pathfinder.get_cells_in_range(walker.grid_position, query, walker), "stranding: the AI's moves come from the movement query")
	player.refresh_move_range(pathfinder)
	var expected := ai.duplicate()
	expected.erase(walker.grid_position)
	check_eq(player.reachable_move_cells, expected, "stranding: and so does the player's range")

# the AI plans its cast before it moves; if the target is gone by then (blown
# away by wind), it must not attack the empty tile
func _test_ai_retargets() -> void:
	var unit: Unit = BattleManager.active_unit
	var brain: AIBrain = _scene.get("_ai_brain")
	var pathfinder: Pathfinder = _scene.get("_pathfinder")
	var grid := _grid()
	var foes: Array = _scene.get_node("TurnQueue").get_all_units().filter(func(u): return unit.data.is_hostile_to(u.data) and u.is_alive())
	var strike: AbilityData = unit.data.job.fight_ability
	var context := TurnContext.for_unit(unit, pathfinder)
	var spots: Array = []	# free tiles beside the unit that it can hit
	context.select_ability(strike, pathfinder)
	for direction in Direction.ALL:
		var cell = AbilityLine.surface_cell(grid, AbilityLine.footprint(unit.grid_position + Direction.to_vector(direction)))
		if cell != null and grid.get_actor_at(cell) == null and context.is_reachable(cell, true):
			spots.append(cell)
	if foes.is_empty() or spots.size() < 2:
		skip("AI retarget", "no foe or no room beside the active unit")
		return
	var foe: Unit = foes[0]
	var home := foe.grid_position
	var hp := foe.data.current_hp
	_make_durable(foe)
	grid.move_actor(foe, home, spots[1])
	var action := ActionCandidate.new()
	action.ability = strike
	action.move_cell = unit.grid_position
	action.target_cell = spots[0]	# where it was when the turn was planned
	brain._turn_context = context
	brain._board_context = brain._build_board_context(unit)
	var aimed: Array = []
	var used: Array = []
	var on_cast := func(_u, cell, ability, _c, _d):
		aimed.append(cell)
		used.append(ability)
	BattleManager.unit_executed_ability.connect(on_cast)
	unit.data.has_acted = false
	BattleManager.change_state(BattleManager.BattleState.ACTION_SELECT)
	await brain._execute_ability(unit, action)
	BattleManager.unit_executed_ability.disconnect(on_cast)
	check(not aimed.is_empty() and aimed[0] != spots[0], "AI retarget: it doesn't attack the tile its target left", str(aimed))
	check(aimed.is_empty() or AbilityLine.is_column_ability(used[0]) or (grid.get_actor_at(aimed[0]) != null and unit.data.is_hostile_to(grid.get_actor_at(aimed[0]).data)), "AI retarget: it aims at an opponent's new tile", str(aimed))
	grid.move_actor(foe, foe.grid_position, home)
	foe.data.current_hp = hp
	unit.data.has_acted = false

# the blow that wins the battle: the action that was resolving finishes, and
# nothing (the player's menu, or an AI turn with its move still to come) may
# carry the battle on. It once reopened the action menu with no active unit
func _test_battle_end() -> void:
	if _stuck:
		return
	await wait_until(func(): return BattleManager.active_unit is Unit, 5.0)
	var unit: Unit = BattleManager.active_unit
	var brain: AIBrain = _scene.get("_ai_brain")
	var enemies: Array = _scene.get_node("TurnQueue").get_all_living_enemies()
	var results: Array = []
	var on_end := func(won: bool): results.append(won)
	BattleManager.battle_ended.connect(on_end)
	for enemy in enemies:
		enemy.data.is_dead = true
		BattleEvents.actor_died.emit(enemy)
	# the AI's own move step, going somewhere real
	unit.data.has_moved = false
	BattleManager.change_state(BattleManager.BattleState.ACTION_SELECT)
	var pathfinder: Pathfinder = _scene.get("_pathfinder")
	var reachable := ActionEnumerator.get_reachable_tiles(unit, _grid().get_tile(unit.grid_position), pathfinder)
	var follow_up := ActionCandidate.new()
	follow_up.move_cell = reachable.keys().filter(func(c): return reachable[c])[0]
	follow_up.ability = unit.data.job.fight_ability
	_scene.get("_turn_context").refresh_move_range(pathfinder)
	await brain._execute_move(unit, follow_up)
	check_eq(results, [true], "battle end: winning ends the turn by itself")
	var players: Array = []
	check(BattleManager.battle_over and BattleManager.active_unit == null, "battle end: decided, nobody is active")
	await brain._execute_ability(unit, follow_up)
	BattleManager.change_state(BattleManager.BattleState.ACTION_SELECT)
	check_eq(BattleManager.current_state, BattleManager.BattleState.SETUP, "battle end: nothing carries the battle on")
	BattleManager.battle_ended.disconnect(on_end)
	for actor in enemies + players:
		actor.data.is_dead = false

# effect damage outside a cast (a turn-end FROZEN tick, a standalone hit) must
# have the camera on the unit BEFORE it lands: when the HP changes, a sequence
# is already open. And it's framed once: no second zoom from the hp beat after.
func _test_effect_hits_staged() -> void:
	var theo := _unit("Theo")
	var director: CinematicDirector = _executor._director
	var effects: EffectExecutor = _scene.get_node("EffectExecutor")
	await director.wait_until_idle()
	_make_durable(theo)
	var staged_at_hit: Array = []
	var on_hp := func(actor, _amount, _hp):
		if actor == theo:
			staged_at_hit.append(director.is_sequence_active())
	BattleEvents.hp_changed.connect(on_hp)

	# the turn end, as BattleManager.end_turn runs it (lazy batch)
	await effects.apply_effect(theo, EffectId.Id.FROZEN)
	var hp_before := theo.data.current_hp
	director.begin_batch(theo)
	await BattleManager._process_unit_turn_end_effects(theo)
	await director.wait_until_idle()
	await director.end_batch()
	check(theo.data.current_hp < hp_before, "staged: the FROZEN tick hurts at turn end")
	check(not staged_at_hit.is_empty() and staged_at_hit.all(func(v): return v),
		"staged: the camera is on the unit before the tick lands", str(staged_at_hit))
	check(not director.is_sequence_active(), "staged: the turn-end sequence closes afterwards")

	# a hit with no batch and no cast: framed on its own, exactly once
	staged_at_hit.clear()
	var openings := [0]
	var was_open := [false]
	var watch := func():
		var open := director.is_sequence_active()
		if open and not was_open[0]:
			openings[0] += 1
		was_open[0] = open
	get_tree().process_frame.connect(watch)
	await effects.apply_damage(theo, 3)
	await director.wait_until_idle()
	await wait_until(func(): return not director.is_busy(), 5.0)
	get_tree().process_frame.disconnect(watch)
	check(staged_at_hit == [true], "staged: a standalone effect hit is framed before it lands", str(staged_at_hit))
	check_eq(openings[0], 1, "staged: and framed once (the hp beat doesn't zoom again)")

	BattleEvents.hp_changed.disconnect(on_hp)
	if theo.has_effect(EffectId.Id.FROZEN):
		await effects.remove_effect(theo, EffectId.Id.FROZEN)
	await director.wait_until_idle()

# the debug panel, driven through its own buttons: pick an effect and a
# heading, Apply, Clear all. Debug changes must land at once (no sequence, no
# zoom: quick mode) and hand the heading to the effect like a cast does.
func _test_debug_panel() -> void:
	if _stuck:
		return
	var debug = _scene.get_node_or_null("Debug")
	var panel = _scene.get_node_or_null("CanvasLayer/DebugPanel")
	if debug == null or panel == null:
		skip("debug panel", "no Debug node / DebugPanel")
		return
	var cells: Array[Vector3i] = []
	for cell in _grid().get_all_cells():
		var tile: BattleTileData = _grid().get_tile(cell)
		if not tile.is_object_top and tile.unit_ref == null and tile.object_ref == null and tile.active_effects.is_empty():
			cells.append(cell)
		if cells.size() == 3:
			break
	debug._selected_cells.assign(cells)
	panel.refresh_selection_info(debug._selected_cells, _grid())
	var director: CinematicDirector = _executor._director
	var camera = _scene.get_node("BattleCamera")
	var zoom_before: Vector2 = camera.zoom
	_press(panel, "WINDY")
	_press(panel, "NE")
	var opened := false
	var start := Time.get_ticks_msec()
	_press(panel, "Apply")
	while (director.is_busy() or Time.get_ticks_msec() - start < 100) and Time.get_ticks_msec() - start < 5000:
		await get_tree().process_frame
		opened = opened or director.get_sequence_depth() > 0 or camera.zoom != zoom_before
	var headings: Array = []
	for cell in cells:
		var gust: EffectInstance = _grid().get_tile(cell).get_effect(EffectId.Id.WINDY)
		headings.append(Direction.name_of(gust.direction) if gust != null else "missing")
	check_eq(headings, ["NE", "NE", "NE"], "debug panel: Apply puts WINDY heading NE on every selected tile")
	check(not opened, "debug panel: applying skips cinematics (no sequence, no zoom)")
	var indicators: Dictionary = _scene.get_node("TileVisualManager")._effect_direction_indicators
	var drifting := cells.filter(func(c): return indicators.has(c) and indicators[c].get_children().any(func(n): return n is WindDrift))
	check_eq(drifting.size(), cells.size(), "debug panel: every windy tile has motes drifting over it")
	var in_front := drifting.all(func(c): return indicators[c].get_children().any(func(n): return n is WindDrift and n._front.z_index == DepthOrder.floating_z(_grid(), c)))
	check(in_front, "debug panel: with a layer of them above the actors on each tile")
	var layers := _scene.get_node("TerrainLayers").get_children().filter(func(n): return n is TileMapLayer)
	check(layers.all(func(l): return l.rendering_quadrant_size == 1), "tile glow: no block of tiles shares the 16-light limit")
	check(not director.quick, "debug panel: quick mode is switched back off afterwards")
	_press(panel, "Clear all")
	await wait_until(func(): return not director.is_busy(), 5.0)
	var left := 0
	for cell in cells:
		left += _grid().get_tile(cell).active_effects.size()
	check_eq(left, 0, "debug panel: Clear all strips every effect from the selection")
	debug._selected_cells.clear()

func _find_button(node: Node, text: String) -> Button:
	if node is Button and node.text == text:
		return node
	for child in node.get_children():
		var found := _find_button(child, text)
		if found != null:
			return found
	return null

func _press(panel: Node, text: String) -> void:
	var button := _find_button(panel, text)
	if button == null:
		check(false, "debug panel: has a '%s' button" % text)
		return
	if button.toggle_mode:
		button.button_pressed = true
	button.pressed.emit()

func _visuals() -> Array:
	var found := []
	for n in _scene.get_children():
		if n is AbilityVisual and not n.is_queued_for_deletion():
			found.append(n)
	return found

# Direction's names describe the screen: each step must actually draw along its
# named diagonal in this map's tilemap (NE = right and up, etc.)
func _test_direction_names() -> void:
	var layer: TileMapLayer = _grid().get_reference_layer()
	if layer == null:
		skip("direction names", "no tilemap layer")
		return
	var origin := layer.map_to_local(Vector2i(4, 4))
	var expected := {"NE": Vector2(1, -1), "SE": Vector2(1, 1), "SW": Vector2(-1, 1), "NW": Vector2(-1, -1)}
	for step in Direction.ALL:
		var v := Direction.to_vector(step)
		var screen := layer.map_to_local(Vector2i(4 + v.x, 4 + v.y)) - origin
		var dir_name := Direction.name_of(step)
		check_eq(Vector2(signf(screen.x), signf(screen.y)), expected[dir_name],
			"direction: %s draws toward the screen's %s" % [dir_name, dir_name])

# the moment of impact is the camera shake starting (BattleActor.apply_damage).
# At that moment the frame on screen must be the ability's impact_frame: of the
# caster's swing for melee, of the effect's own animation otherwise.
func _test_hit_frames() -> void:
	var cases := [
		["Theo", "res://Data/Abilities/Fight_Pirate.tres"],
		["Marta", "res://Data/Abilities/Fight_Knight.tres"],
		["Marta", "res://Data/Abilities/Flame/Flame.tres"],
		["Marta", "res://Data/Abilities/Spark/Spark.tres"],
		["Marta", "res://Data/Abilities/Freeze/Freeze.tres"],
	]
	var camera = _scene.get_node("BattleCamera")
	for case in cases:
		if _stuck:
			return
		var label: String = case[1].get_file().get_basename()
		var caster := _unit(case[0])
		var target := _unit("Auburn")
		if caster == null or target == null or not ResourceLoader.exists(case[1]):
			skip("hit frame: " + label, "unit or ability missing")
			continue
		_make_durable(target)
		caster.data.current_mp = caster.data.max_mp
		var ability := load(case[1]) as AbilityData
		var melee := ability.animation_id == ""
		var state := _cast(caster, target.grid_position, ability)
		var frame_at_impact := -1
		while not state["complete"] and frame_at_impact < 0:
			await get_tree().process_frame
			if str(camera.cam_animation_player.current_animation) == "shake":
				if melee:
					frame_at_impact = caster.unit_sprite.frame
				else:
					for v in _visuals():
						var sprite = v.get_node_or_null("AbilitySprite")
						if sprite is AnimatedSprite2D:
							frame_at_impact = sprite.frame
		if not await _finished(state, label):
			return
		if ability.base_hit_chance < 1.0 and frame_at_impact < 0:
			skip("hit frame: " + label, "missed (hit chance %.2f)" % ability.base_hit_chance)
			continue
		check(absi(frame_at_impact - ability.impact_frame) <= 1,
			"hit frame: %s strikes on frame %d of %s" % [label, ability.impact_frame, "the swing" if melee else "its effect"],
			"frame on screen at impact: %d" % frame_at_impact)

# every cast pays its MP exactly once: at a unit or at an empty tile (the line
# case is checked by _test_line_ability, on its one real Call Wind cast)
func _test_mp_spent_once() -> void:
	var marta := _unit("Marta")
	var flame := load("res://Data/Abilities/Flame/Flame.tres") as AbilityData
	var empty = null
	for cell in _grid().get_all_cells():
		var tile: BattleTileData = _grid().get_tile(cell)
		if not tile.is_object_top and tile.unit_ref == null and tile.object_ref == null:
			empty = cell
			break
	for case in [["unit target", _unit("Auburn").grid_position], ["empty tile", empty]]:
		if _stuck:
			return
		_make_durable(_unit("Auburn"))
		marta.data.current_mp = marta.data.max_mp
		var before: int = marta.data.current_mp
		var state := _cast(marta, case[1], flame)
		if not await _finished(state, "Flame at a %s" % case[0]):
			return
		check_eq(before - marta.data.current_mp, flame.mp_cost,
			"mp: Flame cast at a %s costs its %d MP once" % [case[0], flame.mp_cost])

# Call Wind as authored, WINDY included: one effect per tile, centered on it,
# every unit on the line hit, every tile left windy, MP paid once, and the
# cast actually ends (the WINDY beats are what used to hang it)
func _test_line_ability() -> void:
	if _stuck:
		return
	var marta := _unit("Marta")
	if not ResourceLoader.exists(CALL_WIND):
		skip("line ability", "Call_Wind.tres missing")
		return
	var ability := load(CALL_WIND) as AbilityData
	# the in-range tile and heading whose column holds the most units
	var context := TurnContext.for_unit(marta, _scene.get("_pathfinder"))
	context.select_ability(ability, _scene.get("_pathfinder"))
	var origin := marta.grid_position
	var direction := Direction.SE
	var on_line: Array[Unit] = []
	for choice in context.column_choices():
		var units: Array[Unit] = []
		for cell in AbilityLine.column(_grid(), choice["cell"], choice["direction"]):
			for actor in _grid().get_actors_stacked_at(cell):
				if actor is Unit:
					units.append(actor)
		if units.size() > on_line.size():
			origin = choice["cell"]
			direction = choice["direction"]
			on_line = units
	var line: Array = AbilityLine.column(_grid(), origin, direction)
	await _test_two_step_input(marta, ability, context)
	var hp := {}
	var start := {}
	for u in on_line:
		_make_durable(u)
		hp[u] = u.data.current_hp
		start[u] = u.grid_position
	marta.data.current_mp = marta.data.max_mp
	var mp_before: int = marta.data.current_mp

	# every tile-effect beat the cast queues, and how many of them actually ran
	# and, for AFTER_ANIMATION, how many line visuals were still playing when
	# the first one landed (must be none)
	var beats := {"queued": 0, "visuals_playing_at_first": -1}
	var on_beat := func(_tile, _id, _play):
		if beats["queued"] == 0:
			beats["visuals_playing_at_first"] = _visuals().filter(func(v): return not v.is_complete()).size()
		beats["queued"] += 1
	BattleEvents.tile_effect_applied.connect(on_beat)
	var batches: Array = []	# tile counts of the all-at-once applications
	var on_batch := func(tiles, _id):
		beats["visuals_playing_at_first"] = _visuals().filter(func(v): return not v.is_complete()).size()
		batches.append(tiles.size())
	BattleEvents.tile_effects_applied.connect(on_batch)

	# a non-striking line (Call Wind) must never roll against them: no dodge
	var dodged := {}
	var watchers := {}
	for u in on_line:
		var w := func(anim_name: StringName): if String(anim_name).begins_with("missed"): dodged[u] = true
		watchers[u] = w
		u.unit_animation_player.animation_started.connect(w)

	var positions := {}	# instance id -> where it played
	var state := _cast(marta, origin, ability, direction)
	var deadline := Time.get_ticks_msec() + int(CAST_TIMEOUT * 1000.0)
	while not state["complete"] and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
		for v in _visuals():
			if not positions.has(v.get_instance_id()):
				positions[v.get_instance_id()] = v.global_position
	var finished: bool = await _finished(state, "Call Wind along a line of %d tiles" % line.size())
	BattleEvents.tile_effect_applied.disconnect(on_beat)
	BattleEvents.tile_effects_applied.disconnect(on_batch)

	var expected: Array = []
	for cell in line:
		expected.append(_scene.grid_to_world(cell))
	check_eq(positions.size(), line.size(), "line: one effect instance per tile (%d tiles)" % line.size())
	check_eq(positions.values(), expected, "line: each instance plays centered on its tile, in order")
	for u in on_line:
		u.unit_animation_player.animation_started.disconnect(watchers[u])
		if ability.strikes_actors:
			check(u.data.current_hp < hp[u], "line: %s on the line was hit" % u.data.name)
		else:
			# no hit of its own: any damage is crash damage from where it blew them
			var lost: int = hp[u] - u.data.current_hp
			check(lost % EffectDamageResolver.portion(u, WindyHandler.CRASH_MULTIPLIER) == 0, "line (no strike): %s takes only crash damage, no hit" % u.data.name, "lost %d" % lost)
			check(not dodged.has(u), "line (no strike): %s doesn't play a miss" % u.data.name)
	if not finished:
		return
	check_eq(mp_before - marta.data.current_mp, ability.mp_cost,
		"mp: Call Wind cast along a line costs its %d MP once" % ability.mp_cost)
	for effect_id in ability.effects.keys():
		var missing: Array = []
		for cell in line:
			if not _grid().get_tile(cell).has_effect(effect_id):
				missing.append(cell)
		check(missing.is_empty(), "line: every tile gets %s" % EffectId.Id.keys()[effect_id],
			"missing on %s" % str(missing))
	if ability.effects.has(EffectId.Id.WINDY):
		var wrong: Array = []
		for cell in line:
			var gust: EffectInstance = _grid().get_tile(cell).get_effect(EffectId.Id.WINDY)
			if gust != null and gust.direction != direction:
				wrong.append("%s: %s" % [cell, Direction.name_of(gust.direction)])
		check(wrong.is_empty(), "line: every WINDY tile blows %s, the way the line runs" % Direction.name_of(direction),
			"wrong heading on %s" % str(wrong))
	check_eq(batches, [line.size()], "line: the wind appears on every tile at once")
	check_eq(beats["queued"], 0, "line: no camera beat per tile")
	if ability.effect_timing == AbilityData.EffectTiming.AFTER_ANIMATION:
		check_eq(beats["visuals_playing_at_first"], 0, "line (after animation): no effect lands while the line is still animating")
	if ability.effects.has(EffectId.Id.WINDY):
		# nothing is carried upwind (a unit already at the far end stays there)
		var step := Direction.to_vector(direction)
		for u in on_line:
			var moved := AbilityLine.footprint(u.grid_position) - AbilityLine.footprint(start[u])
			check(moved.x * step.x + moved.y * step.y >= 0,
				"line: the wind never pushes %s upwind" % u.data.name,
				"%s -> %s" % [start[u], u.grid_position])
		for cell in line:
			check_eq(_grid().get_tile(cell).get_effect(EffectId.Id.WINDY).rounds_remaining, 4, "line: wind on %s lasts 4 rounds" % str(cell))
	check(not _executor._director.is_busy(), "line: every queued beat played (director idle at the end)")


# tile, then direction, through BattleManager and the scene's own handlers
func _test_two_step_input(marta: Unit, ability: AbilityData, context: TurnContext) -> void:
	var state_before := BattleManager.current_state
	var active_before := BattleManager.active_unit
	BattleManager.active_unit = marta
	_scene.set("_turn_context", context)
	BattleManager._current_ability = ability
	BattleManager.current_state = BattleManager.BattleState.TARGET_SELECT
	var mp: int = marta.data.current_mp

	# a corner of the map: two squares float past the edge
	var corner: Vector3i = AbilityLine.column(_grid(), marta.grid_position, Direction.SE)[0]
	corner = AbilityLine.column(_grid(), corner, Direction.SW)[0]
	await BattleManager.confirm_target(corner)
	check_eq(BattleManager.current_state, BattleManager.BattleState.DIRECTION_SELECT, "two-step: picking the tile asks for a direction")
	check_eq(marta.data.current_mp, mp, "two-step: nothing is spent yet")
	var markers: Dictionary = _scene.get("_direction_markers")
	check_eq(markers.size(), 4, "two-step: four direction squares, even at a corner")
	check_eq((_scene.get("_highlight_manager") as HighlightManager)._direction_highlights.size(), 4, "two-step: the orange squares are drawn")
	for cell_2d in markers:
		check_eq(_scene._direction_at(cell_2d), markers[cell_2d], "two-step: clicking a square picks its side")
	_test_direction_hover()
	BattleManager.cancel_action()
	check_eq(BattleManager.current_state, BattleManager.BattleState.TARGET_SELECT, "two-step: cancel returns to picking the tile")
	check((_scene.get("_direction_markers") as Dictionary).is_empty(), "two-step: cancel removes the markers")
	check((_scene.get("_highlight_manager") as HighlightManager)._direction_highlights.is_empty(), "two-step: cancel removes the squares")

	BattleManager.current_state = state_before
	BattleManager.active_unit = active_before
	await get_tree().process_frame

# hovering a direction: it and its opposite stay orange and blow the same way,
# the two sides grey out
func _test_direction_hover() -> void:
	var highlights: HighlightManager = _scene.get("_highlight_manager")
	var visuals: Dictionary = _scene.get("_marker_visuals")
	var dimmed := func(side) -> bool:
		var material: ShaderMaterial = visuals[side]["square"].get_node("Sprite2D").material
		return material.get_shader_parameter("tint") == HighlightManager.DIMMED_COLOR
	for direction in Direction.ALL:
		var label := Direction.name_of(direction)
		_scene._preview_direction(direction)
		var opposite := Direction.opposite(direction)
		check(not dimmed.call(direction) and not dimmed.call(opposite), "hover %s: the column's squares stay orange" % label)
		check_eq(visuals[opposite]["heading"], direction, "hover %s: the opposite arrow turns to match" % label)
		var sides := Direction.ALL.filter(func(d): return d != direction and d != opposite)
		check(sides.all(func(d): return dimmed.call(d) and visuals[d]["arrow"].modulate.a < 0.5), "hover %s: the side squares are greyed out" % label)
	_scene._preview_direction(Direction.NONE)
	check(Direction.ALL.all(func(d): return not dimmed.call(d) and visuals[d]["heading"] == d), "hover off: all four orange and outward again")
	check_eq(highlights._direction_highlights.size(), 4, "hover: still four squares")
