class_name TestSuite
extends Node

# Base class for all test suites. Non-assumptive testing contract:
# never assert only the final outcome — assert every intermediate state a
# process passes through, so a passing test proves the mechanism, not a
# coincidence. Helpers below are designed for that: check every step, and
# failures report expected vs actual with a label describing the step.

# Stand-in for BattleCamera: UnitMover.setup() takes a typed BattleCamera, so the
# stub has to extend it. It records pans instead of tweening, and skips
# make_current() so it doesn't steal the test runner's viewport.
class CameraDummy:
	extends BattleCamera
	var pan_calls: Array = []
	var follow_calls: Array = []	# { node, at: where it stood when following began }
	func _init() -> void:
		# BattleCamera's @onready grabs $AnimationPlayer; give it one so it resolves
		var anim := AnimationPlayer.new()
		anim.name = "AnimationPlayer"
		add_child(anim)
	func _ready() -> void:
		pass	# skips BattleCamera's make_current() (see above)
	func pan_to(target_pos: Vector2, _duration: float = 0.0) -> void:
		pan_calls.append(target_pos)
	func follow(node: Node2D, _speed: float = 10.0) -> void:
		follow_calls.append({ "node": node, "at": node.global_position })

var suite_name: String = "TestSuite"
var results: Array = []	# { label: String, passed: bool, detail: String }

func run() -> void:
	push_error("TestSuite.run() not overridden in " + suite_name)

func check(condition: bool, label: String, detail: String = "") -> void:
	results.append({ "label": label, "passed": condition, "detail": detail })

func check_eq(actual, expected, label: String) -> void:
	var passed = actual == expected
	var detail = "" if passed else "expected %s, got %s" % [str(expected), str(actual)]
	results.append({ "label": label, "passed": passed, "detail": detail })

func check_ne(actual, not_expected, label: String) -> void:
	var passed = actual != not_expected
	var detail = "" if passed else "value should not equal %s" % str(not_expected)
	results.append({ "label": label, "passed": passed, "detail": detail })

func check_null(value, label: String) -> void:
	check_eq(value, null, label)

func check_not_null(value, label: String) -> void:
	var passed = value != null
	results.append({ "label": label, "passed": passed, "detail": "" if passed else "value was null" })

func skip(label: String, reason: String) -> void:
	results.append({ "label": label + " [SKIPPED]", "passed": true, "detail": reason })

# every file under dir (recursive) whose name ends with one of exts, skipping
# hidden folders (.godot) and any path containing one of skip_prefixes
static func list_files(dir_path: String, exts: Array, skip_prefixes: Array = []) -> Array[String]:
	var found: Array[String] = []
	for prefix in skip_prefixes:
		if dir_path.begins_with(prefix):
			return found
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return found
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		var path := dir_path.path_join(entry)
		if dir.current_is_dir():
			if not entry.begins_with("."):
				found.append_array(list_files(path, exts, skip_prefixes))
		else:
			for ext in exts:
				if entry.ends_with(ext):
					found.append(path)
					break
		entry = dir.get_next()
	dir.list_dir_end()
	found.sort()
	return found

# waits up to timeout seconds for condition to become true; returns whether it did
func wait_until(condition: Callable, timeout: float) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout * 1000.0)
	while not condition.call():
		if Time.get_ticks_msec() > deadline:
			return false
		await get_tree().process_frame
	return true

func passed_count() -> int:
	var n = 0
	for r in results:
		if r.passed:
			n += 1
	return n

func failed_count() -> int:
	return results.size() - passed_count()

# =============================================================================
# SHARED FIXTURES
# =============================================================================

# builds a flat rectangular grid of walkable NORMAL tiles at elevation 0,
# spanning x in [0, width) and y in [0, height)
static func make_flat_grid(width: int, height: int, terrain: BattleTileData.TerrainType = BattleTileData.TerrainType.NORMAL) -> BattleGrid:
	var grid = BattleGrid.new()
	for x in range(width):
		for y in range(height):
			var tile = BattleTileData.new()
			tile.terrain_type = terrain
			tile.is_walkable = true
			grid.add_tile(Vector3i(x, y, 0), tile)
	return grid

static func make_job(hp_mod: float = 1.0, mp_mod: float = 1.0, atk_mod: float = 1.0, def_mod: float = 1.0, move_bonus: int = 0, jump_bonus: int = 0, speed: JobData.SpeedRank = JobData.SpeedRank.NORMAL) -> JobData:
	var job = JobData.new()
	job.job_name = "TestJob"
	job.hp_modifier = hp_mod
	job.mp_modifier = mp_mod
	job.attack_modifier = atk_mod
	job.defense_modifier = def_mod
	job.move_range_bonus = move_bonus
	job.jump_height_bonus = jump_bonus
	job.speed_rank = speed
	return job

static func make_unit_data(job: JobData = null) -> UnitData:
	var data = UnitData.new()
	data.name = "TestUnit"
	data.job = job
	return data

static func make_object_data(walkable: bool, hp: int = 10) -> BattleObjectData:
	var data = BattleObjectData.new()
	data.object_name = "TestObject"
	data.is_walkable = walkable
	data.base_max_hp = hp
	return data

# Test doubles built from the real scenes. Bare Unit.new() / BattleObject.new()
# have no child nodes, so their @onready sprite/animation refs are null and
# _ready, play_hit and the damage popup crash. The scenes are cheap, so tests use them.
const UNIT_SCENE_PATH := "res://Scenes/Battle/Units/Unit.tscn"
const OBJECT_SCENE_PATH := "res://Scenes/Battle/Objects/Object.tscn"

# data is assigned before the node enters the tree, so Unit._ready sees it
static func new_unit(data: UnitData = null) -> Unit:
	var unit: Unit = load(UNIT_SCENE_PATH).instantiate()
	unit.data = data if data != null else UnitData.new()
	return unit

static func new_object() -> BattleObject:
	return load(OBJECT_SCENE_PATH).instantiate()

# instantiates a real Unit scene if its assets are available; returns null otherwise
# (the project zip omits assets, so integration tests self-skip gracefully)
static func try_make_unit(parent: Node, data: UnitData, grid: BattleGrid, cell: Vector3i) -> Unit:
	if not ResourceLoader.exists("res://Scenes/Battle/Units/Unit.tscn"):
		return null
	var unit: Unit = load("res://Scenes/Battle/Units/Unit.tscn").instantiate()
	data.resolve()
	parent.add_child(unit)
	unit.setup(data, cell)
	grid.place_unit(unit, cell)
	return unit
