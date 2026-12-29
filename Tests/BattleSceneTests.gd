class_name BattleSceneTests
extends TestSuite

# Abilities cast for real inside battle_scene.tscn: the actual executor,
# camera, effect scenes and unit sprites, not stand-ins. Catches the class of
# bug unit tests can't see: a hit landing on the wrong animation frame, an
# effect that never appears, a line that skips tiles, MP spent twice or not at
# all.
#
# Depends on the authored battle (Marta, Theo, Auburn and their abilities);
# anything missing is skipped, not failed. Takes ~30 s: every cast plays in
# full. Runs last so it can't leave global battle state behind for others.

const BATTLE_SCENE := "res://Scenes/Battle/battle_scene.tscn"
const CAST_TIMEOUT := 30.0

var _scene: Node
var _executor: UnitAbilityExecutor

func _init() -> void:
	suite_name = "BattleScene"

func run() -> void:
	if not ResourceLoader.exists(BATTLE_SCENE):
		skip("battle scene casts", "battle_scene.tscn missing")
		return
	_scene = load(BATTLE_SCENE).instantiate()
	add_child(_scene)
	_executor = _scene.get_node("UnitAbilityExecutor")
	var ready: bool = await wait_until(func(): return _unit("Marta") != null and _unit("Theo") != null, 10.0)
	if not ready:
		skip("battle scene casts", "Marta / Theo not spawned")
	else:
		await wait_until(func(): return not _executor._is_executing, CAST_TIMEOUT)
		await _test_hit_frames()
		await _test_line_ability()
		await _test_mp_spent_once()
	_scene.queue_free()
	BattleManager.reset()
	await get_tree().process_frame

func _unit(unit_name: String) -> Unit:
	for u in BattleManager.player_units + BattleManager.enemy_units:
		if u is Unit and u.data.name == unit_name:
			return u
	return null

# a copy that always hits and adds no status effects, so the cast is all timing
func _sure_hit(path: String) -> AbilityData:
	var ability := (load(path) as AbilityData).duplicate()
	ability.base_hit_chance = 2.0
	ability.effects.clear()
	return ability

func _cast(caster: Unit, cell: Vector3i, ability: AbilityData) -> void:
	_executor.execute_ability(caster, cell, ability, _scene.get_node("BattleCamera"),
		_scene.get_node("ActionResolver"), _scene.get_node("EffectExecutor"))

func _make_durable(unit: Unit) -> void:
	unit.data.max_hp = 999
	unit.data.current_hp = 999

func _visuals() -> Array:
	var found := []
	for n in _scene.get_children():
		if n is AbilityVisual and not n.is_queued_for_deletion():
			found.append(n)
	return found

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
		var label: String = case[1].get_file().get_basename()
		var caster := _unit(case[0])
		var target := _unit("Auburn") if case[0] != "Auburn" else _unit("Theo")
		if caster == null or target == null or not ResourceLoader.exists(case[1]):
			skip("hit frame: " + label, "unit or ability missing")
			continue
		_make_durable(target)
		var ability := _sure_hit(case[1])
		var melee := ability.animation_id == ""
		_cast(caster, target.grid_position, ability)
		var frame_at_impact := -1
		while _executor._is_executing and frame_at_impact < 0:
			await get_tree().process_frame
			if str(camera.cam_animation_player.current_animation) == "shake":
				if melee:
					frame_at_impact = caster.unit_sprite.frame
				else:
					for v in _visuals():
						var sprite = v.get_node_or_null("AbilitySprite")
						if sprite is AnimatedSprite2D:
							frame_at_impact = sprite.frame
		await wait_until(func(): return not _executor._is_executing, CAST_TIMEOUT)
		check(absi(frame_at_impact - ability.impact_frame) <= 1,
			"hit frame: %s strikes on frame %d of %s" % [label, ability.impact_frame, "the swing" if melee else "its effect"],
			"frame on screen at impact: %d" % frame_at_impact)

# a line ability: one effect per tile, centered on it, every unit on the line hit once
func _test_line_ability() -> void:
	var path := "res://Data/Abilities/Call_Wind/Call_Wind.tres"
	var marta := _unit("Marta")
	if not ResourceLoader.exists(path):
		skip("line ability", "Call_Wind.tres missing")
		return
	var ability := _sure_hit(path)
	var lines := AbilityLine.all_lines(_scene.get("_battle_grid"), marta.grid_position, ability)
	var direction = null
	var on_line: Array[Unit] = []
	for d in lines:
		var units: Array[Unit] = []
		for cell in lines[d]:
			for actor in _scene.get("_battle_grid").get_actors_stacked_at(cell):
				if actor is Unit:
					units.append(actor)
		if units.size() > on_line.size():
			direction = d
			on_line = units
	if direction == null:
		skip("line ability", "no line from Marta reaches a unit")
		return
	var line: Array = lines[direction]
	var hp := {}
	for u in on_line:
		_make_durable(u)
		hp[u] = u.data.current_hp

	var positions := {}	# instance id -> where it played
	_cast(marta, line[0], ability)
	while _executor._is_executing:
		await get_tree().process_frame
		for v in _visuals():
			if not positions.has(v.get_instance_id()):
				positions[v.get_instance_id()] = v.global_position
	var expected: Array = []
	for cell in line:
		expected.append(_scene.grid_to_world(cell))
	check_eq(positions.size(), line.size(), "line: one effect instance per tile (%d tiles)" % line.size())
	check_eq(positions.values(), expected, "line: each instance plays centered on its tile, in order")
	for u in on_line:
		check(u.data.current_hp < hp[u], "line: %s on the line was hit" % u.data.name)

# every cast pays its MP exactly once: at a unit, at an empty tile, along a line
func _test_mp_spent_once() -> void:
	var marta := _unit("Marta")
	var flame := _sure_hit("res://Data/Abilities/Flame/Flame.tres")
	var empty = null
	for cell in _scene.get("_battle_grid").get_all_cells():
		var tile: BattleTileData = _scene.get("_battle_grid").get_tile(cell)
		if not tile.is_object_top and tile.unit_ref == null and tile.object_ref == null:
			empty = cell
			break
	var cases := [["unit target", _unit("Auburn").grid_position, flame], ["empty tile", empty, flame]]
	if ResourceLoader.exists("res://Data/Abilities/Call_Wind/Call_Wind.tres"):
		var wind := _sure_hit("res://Data/Abilities/Call_Wind/Call_Wind.tres")
		var lines := AbilityLine.all_lines(_scene.get("_battle_grid"), marta.grid_position, wind)
		if not lines.is_empty():
			cases.append(["line", lines.values()[0][0], wind])
	for case in cases:
		_make_durable(_unit("Auburn"))
		var ability: AbilityData = case[2]
		marta.data.current_mp = marta.data.max_mp
		var before: int = marta.data.current_mp
		_cast(marta, case[1], ability)
		await wait_until(func(): return not _executor._is_executing, CAST_TIMEOUT)
		check_eq(before - marta.data.current_mp, ability.mp_cost, "mp: %s cast at a %s costs its %d MP once" % [ability.ability_name, case[0], ability.mp_cost])
