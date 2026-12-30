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
	var ready: bool = await wait_until(func(): return _unit("Marta") != null and _unit("Theo") != null, 10.0)
	if not ready:
		skip("battle scene casts", "Marta / Theo not spawned")
	else:
		await wait_until(func(): return not _executor._is_executing, CAST_TIMEOUT)
		_test_direction_names()
		await _test_hit_frames()
		await _test_mp_spent_once()
		await _test_debug_panel()
		await _test_effect_hits_staged()
		await _test_line_ability()	# last: the wind pushes units off their tiles
	_scene.queue_free()
	BattleManager.reset()
	await get_tree().process_frame

func _unit(unit_name: String) -> Unit:
	for u in BattleManager.player_units + BattleManager.enemy_units:
		if u is Unit and u.data.name == unit_name:
			return u
	return null

func _grid() -> BattleGrid:
	return _scene.get("_battle_grid")

# starts a real cast; pair with _finished() to wait for it
func _cast(caster: Unit, cell: Vector3i, ability: AbilityData) -> Dictionary:
	var state := {"complete": false}
	_executor.ability_complete.connect(func(): state["complete"] = true, CONNECT_ONE_SHOT)
	_executor.execute_ability(caster, cell, ability, _scene.get_node("BattleCamera"),
		_scene.get_node("ActionResolver"), _scene.get_node("EffectExecutor"))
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
	var lines := AbilityLine.all_lines(_grid(), marta.grid_position, ability)
	var direction = null
	var on_line: Array[Unit] = []
	for d in lines:
		var units: Array[Unit] = []
		for cell in lines[d]:
			for actor in _grid().get_actors_stacked_at(cell):
				if actor is Unit:
					units.append(actor)
		if direction == null or units.size() > on_line.size():
			direction = d
			on_line = units
	if direction == null:
		skip("line ability", "Marta has no line to cast along")
		return
	var line: Array = lines[direction]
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

	# a non-striking line (Call Wind) must never roll against them: no dodge
	var dodged := {}
	var watchers := {}
	for u in on_line:
		var w := func(anim_name: StringName): if anim_name == &"missed": dodged[u] = true
		watchers[u] = w
		u.unit_animation_player.animation_started.connect(w)

	var positions := {}	# instance id -> where it played
	var state := _cast(marta, line[0], ability)
	var deadline := Time.get_ticks_msec() + int(CAST_TIMEOUT * 1000.0)
	while not state["complete"] and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
		for v in _visuals():
			if not positions.has(v.get_instance_id()):
				positions[v.get_instance_id()] = v.global_position
	var finished: bool = await _finished(state, "Call Wind along a line of %d tiles" % line.size())
	BattleEvents.tile_effect_applied.disconnect(on_beat)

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
			check(lost % WindyHandler.CRASH_DAMAGE == 0, "line (no strike): %s takes only crash damage, no hit" % u.data.name, "lost %d" % lost)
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
	check(beats["queued"] > 0, "line: the tile effects queued their cinematic beats")
	if ability.effect_timing == AbilityData.EffectTiming.AFTER_ANIMATION:
		check_eq(beats["visuals_playing_at_first"], 0, "line (after animation): no effect lands while the line is still animating")
	if ability.effects.has(EffectId.Id.WINDY):
		# a gust shoves whoever stands in it down the line (FEATHERed first)
		for u in on_line:
			check(Direction.between(start[u], u.grid_position) == direction,
				"line: the wind pushes %s %s down the line" % [u.data.name, Direction.name_of(direction)],
				"%s -> %s" % [start[u], u.grid_position])
	check(not _executor._director.is_busy(), "line: every queued beat played (director idle at the end)")

