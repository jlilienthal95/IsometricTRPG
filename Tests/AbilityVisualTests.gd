class_name AbilityVisualTests
extends TestSuite

# Every ability effect scene, exercised through the same calls the executor
# makes: spawn at the caster, travel to a target, and per-tile playback (line
# abilities). Also checks every ability's animation_id actually resolves to a
# registered scene and animation, so a naming slip (the "call_Wind" registry
# key) or a deleted visual method fails here instead of silently showing
# nothing in battle.

const TIMEOUT := 6.0	# seconds any one visual may take before it counts as hung

var _grid: BattleGrid
var _caster: Unit
var _camera: TestSuite.CameraDummy

func _init() -> void:
	suite_name = "AbilityVisuals"

func run() -> void:
	_test_ability_animation_ids_resolve()
	_grid = TestSuite.make_flat_grid(3, 3)
	add_child(_grid)
	_caster = TestSuite.try_make_unit(self, TestSuite.make_unit_data(), _grid, Vector3i(1, 1, 0))
	_camera = TestSuite.CameraDummy.new()
	add_child(_camera)
	if _caster == null:
		skip("visuals: spawn / travel / per-tile", "Unit scene unavailable")
	else:
		for key in AbilitySceneRegistry.SCENES:
			await _test_visual(key)
	_camera.queue_free()
	_grid.queue_free()

# every authored ability that names an animation must find a scene for it, and
# that scene's sprite must have an animation by that exact name
func _test_ability_animation_ids_resolve() -> void:
	for path in TestSuite.list_files("res://Data/Abilities", [".tres"]):
		var ability := load(path) as AbilityData
		if ability == null or ability.animation_id == "":
			continue
		var id := ability.animation_id
		check(AbilitySceneRegistry.SCENES.has(id), "animation_id: %s -> registered scene \"%s\"" % [path.get_file(), id],
			"registry keys: %s" % ", ".join(AbilitySceneRegistry.SCENES.keys()))
		if not AbilitySceneRegistry.SCENES.has(id):
			continue
		var visual: Node = AbilitySceneRegistry.SCENES[id].instantiate()
		var sprite := visual.get_node_or_null("AbilitySprite")
		if sprite is AnimatedSprite2D:
			check(sprite.sprite_frames != null and sprite.sprite_frames.has_animation(id),
				"animation_id: %s's scene has an animation named \"%s\"" % [path.get_file(), id])
		visual.free()

func _ability_for(key: String) -> AbilityData:
	for path in TestSuite.list_files("res://Data/Abilities", [".tres"]):
		var ability := load(path) as AbilityData
		if ability != null and ability.animation_id == key:
			return ability
	var stand_in := AbilityData.new()
	stand_in.animation_id = key
	stand_in.max_range = 3
	return stand_in

func _spawn(key: String, ability: AbilityData) -> AbilityVisual:
	var visual := AbilitySceneRegistry.SCENES[key].instantiate() as AbilityVisual
	if visual == null:
		return null
	add_child(visual)
	visual.spawn(_caster.global_position, _caster, ability)
	return visual

func _test_visual(key: String) -> void:
	var ability := _ability_for(key)

	# spawn: an AbilityVisual, placed at the caster, drawn above the terrain
	var visual := _spawn(key, ability)
	check(visual != null, "%s: scene root is an AbilityVisual" % key)
	if visual == null:
		return
	check(visual.has_node("AbilitySprite"), "%s: has an AbilitySprite" % key)
	check_eq(visual.global_position, _caster.global_position, "%s: spawns at the caster" % key)

	# travel (single-target abilities): reaches the end and completes
	var target := _caster.global_position + Vector2(48, 24)
	# recorded from signals: some visuals free themselves once they arrive
	var animated: bool = visual.get_node("AbilitySprite") is AnimatedSprite2D
	var state := {"done": false, "started": visual.has_started_animation()}
	visual.visual_complete.connect(func(): state["done"] = true)
	visual.animation_started.connect(func(): state["started"] = true)
	visual.travel(target, ability, _camera)
	var finished: bool = await wait_until(func(): return state["done"], TIMEOUT)
	check(finished, "%s: travel completes" % key)
	check(state["started"] or not animated, "%s: its animation started during travel" % key)

	# per-tile playback (line abilities): plays on the tile, then frees itself
	# tracked by signals, not by holding the node: it frees itself when done
	var tile_visual := _spawn(key, ability)
	var tile_pos := _caster.global_position + Vector2(-64, 32)
	var tile_state := {"complete": false, "freed": false}
	tile_visual.visual_complete.connect(func(): tile_state["complete"] = true)
	tile_visual.tree_exited.connect(func(): tile_state["freed"] = true)
	tile_visual.play_on_tile(tile_pos, ability)
	check_eq(tile_visual.global_position, tile_pos, "%s: per-tile instance is centered on its tile" % key)
	var completed: bool = await wait_until(func(): return tile_state["complete"], TIMEOUT)
	check(completed, "%s: per-tile instance plays once and completes (no hang on looping animations)" % key)
	await wait_until(func(): return tile_state["freed"], 1.0)
	check(tile_state["freed"], "%s: per-tile instance frees itself" % key)
