extends Node2D

# --- TEST HOOK ---
# Set BEFORE this scene is added to the tree to spawn a randomized scenario
# instead of the hardcoded Marta/Theo/Auburn setup. Used exclusively by
# Tests/BattleTestRunner.gd — never set during normal gameplay.
var test_scenario: BattleScenario = null

# --- node references ---
@onready var _battle_grid: BattleGrid = $BattleGrid
@onready var _action_resolver: ActionResolver = $ActionResolver
@onready var _input_handler: InputHandler = $InputHandler
@onready var _battle_ui: BattleUI = $CanvasLayer/BattleUI
@onready var _battle_hud: BattleHUD = $CanvasLayer/BattleUI/BattleHUD
@onready var _character_info: CharacterInfo = $CanvasLayer/BattleUI/CharacterInfo
@onready var _pathfinder: Pathfinder = $Pathfinder
@onready var _cursor: Cursor = $Cursor
@onready var _unit_mover: UnitMover = $UnitMover
@onready var _unit_ability_executor: UnitAbilityExecutor = $UnitAbilityExecutor
@onready var _tile_visual_manager: TileVisualManager = $TileVisualManager
@onready var _highlight_manager: HighlightManager = $HighlightManager
@onready var _battle_camera: BattleCamera = $BattleCamera
@onready var _terrain_layers: Node2D = $TerrainLayers
@onready var _effect_executor: EffectExecutor = $EffectExecutor
@onready var _turn_queue: TurnQueue = $TurnQueue
@onready var _ai_brain: AIBrain = $AIBrain
@onready var _mouse_detect_rect: MouseDetectRect = $CanvasLayer/BattleUI/BattleHUD/MouseDetectRect

# units to spawn — preloaded so exports can never fail to find them
# TODO: replace with proper spawn system driven by battle/GameState configuration
const MARTA_DATA = preload("res://Scenes/Battle/Units/Marta/Marta.tres")
const THEO_DATA = preload("res://Scenes/Battle/Units/Theo/Theo.tres")
const AUBURN_DATA = preload("res://Scenes/Battle/Units/Auburn/Auburn.tres")

# --- state ---
# _turn_context is the single source of truth for "who's acting" plus all pathfinding
# data derived from them. It's built atomically in _on_active_unit_changed, the one signal
# BattleManager fires whenever the active unit changes — nothing else may assign to it,
# so there is no second cached unit reference that can desync from BattleManager.active_unit.
var _turn_context: TurnContext = null
#var _previous_unit: Unit = null
var _previous_cell: Vector3i = Vector3i(999,999,999)

# movement routing state (MOVE_SELECT only): the planner accumulates waypoints
# for the active move, and _pending_move_steps carries the confirmed route to
# _on_unit_moved so execution follows the player's chosen path, not a fresh
# shortest one. _last_move_preview_cell is the cell the hover preview last drew
# to, so a newly placed waypoint can redraw without waiting for mouse motion.
var _move_planner: MovePlanner = MovePlanner.new()
var _pending_move_steps: Array[MovementStep] = []
var _last_move_preview_cell: Vector3i = Vector3i(999, 999, 999)

# created in code (not the scene tree) so the scene file needs no edits;
# owns all cinematic presentation, reacting to BattleEvents
var _cinematic_director: CinematicDirector = null

# column casts (DIRECTION_SELECT only): the four squares beside the chosen tile,
# keyed by the 2D cell that picks each, what's drawn for each (to restyle on
# hover), and the arrow previewing the hovered direction on the chosen tile
var _direction_markers: Dictionary = {}		# Vector2i -> Direction.Cardinal
var _marker_visuals: Dictionary = {}		# Direction.Cardinal -> { square, arrow, cell }
var _preview_arrow: Node2D = null

# =============================================================================
# SETUP
# =============================================================================

func _ready() -> void:
	randomize()
	_build_grid()
	_setup_systems()
	if test_scenario != null:
		_spawn_from_scenario(test_scenario)
	else:
		_spawn_actors()

# builds the logical grid from all elevation layers and sets their z indices
func _build_grid() -> void:
	for layer in _terrain_layers.get_children():
		var elevation := _layer_elevation(layer)
		if elevation < 0 or not layer.visible:	# a hidden layer isn't part of the map
			continue
		var z_offset = layer.get_meta("z_offset", 0)
		layer.z_index = DepthOrder.terrain_z(elevation, z_offset)
		_battle_grid.build_from_tilemap(layer, elevation)
	_battle_grid.build_occlusion_map()

# elevation encoded in a terrain layer's name: the first run of digits
# ("Elevation4", "Elevation4W_Top", "Elevation3W_Bottom" -> 4, 4, 3).
# Returns -1 for any node that isn't an elevation layer. Shared by grid build
# and marker spawning so both resolve a layer to the same elevation.
func _layer_elevation(layer: Node) -> int:
	if not layer is TileMapLayer:
		return -1
	var num_str := ""
	for c in str(layer.name):
		if c.is_valid_int():
			num_str += c
		elif num_str != "":
			break
	return num_str.to_int() if num_str != "" else -1

# wires up all system references and signal connections
func _setup_systems() -> void:
	# input
	_input_handler.setup(_terrain_layers.get_node("Elevation0"), _battle_grid)
	_input_handler.cell_selected.connect(_on_cell_selected)
	_input_handler.cell_hovered.connect(_on_cell_hovered)
	_input_handler.cell_cancelled.connect(_on_cell_cancelled)
	_input_handler.waypoint_placed.connect(_on_waypoint_placed)

	# CharacterInfo follows the CURSOR's cell, not the raw mouse cell, so a
	# frozen cursor keeps the panel pinned to the tile it froze on
	_cursor.setup(_battle_grid)
	_cursor.cell_changed.connect(_on_cursor_cell_changed)

	# cinematic director — reacts to BattleEvents on its own once set up
	_cinematic_director = CinematicDirector.new()
	_cinematic_director.name = "CinematicDirector"
	add_child(_cinematic_director)
	_cinematic_director.setup(_battle_ui, _battle_camera, grid_to_world)

	# camera panning — needs the director to know when a cinematic owns the camera
	_mouse_detect_rect.setup(_battle_camera, _input_handler, _cinematic_director)

	# hud — subscribes itself to BattleManager/BattleEvents signals (reactive)
	_battle_ui.setup()
	_character_info.refresh()

	# pathfinder
	_pathfinder.setup(_battle_grid)

	# selection overlays (range / move path), then tile effect visuals
	_highlight_manager.setup(_battle_grid)
	_tile_visual_manager.setup(_battle_grid, _terrain_layers, _highlight_manager)

	# battle camera
	_battle_camera.setup(_cursor)

	# battle manager
	BattleManager.setup(_battle_grid, _battle_camera, _cinematic_director, _unit_mover, _unit_ability_executor, _effect_executor, _turn_queue, _input_handler)
	BattleManager.state_changed.connect(_on_battle_state_changed)
	BattleManager.active_unit_changed.connect(_on_active_unit_changed)
	BattleManager.unit_moved.connect(_on_unit_moved)
	BattleManager.ability_selected.connect(_on_ability_selected)
	BattleManager.unit_executed_ability.connect(_on_unit_ability)


	# unit ability executor
	_unit_ability_executor.setup(_battle_grid, _unit_mover, _cinematic_director)

	# effect executor
	_effect_executor.setup(_battle_grid, _unit_mover, _battle_camera, _tile_visual_manager, _cinematic_director)
	
	# unit mover
	_unit_mover.setup(_battle_grid, _effect_executor, stand_position, _battle_camera)

	_battle_grid.tile_occupancy_changed.connect(func(tile, _actor, entered):
		_tile_visual_manager.refresh(tile)
	)
	_battle_grid.rider_dropped.connect(_on_rider_dropped)
	
	# ai systems
	_ai_brain.setup(_battle_grid, _pathfinder, _turn_queue, _input_handler)
	
	DebugLog.battle_state("battle_scene systems ready")

# TODO: replace with proper spawn system driven by battle/GameState configuration
#
# Walks every ActorMarker placed in the map, resolves it to a grid cell, and
# spawns whatever BattleActorData it holds — a Unit or a BattleObject, treated
# symmetrically here. Affiliation (player/enemy/neutral) is read directly from
# the actor's own data (BattleActorData.type), never from a second field on
# the marker — a marker used to carry its own separate actor_type export that
# defaulted to PLAYER and was never actually wired to the authored data, so
# every spawned actor silently registered as a player regardless of what its
# .tres said. Only Units currently join the turn queue (objects don't take
# turns), but both types go through the same affiliation read so a future
# object-based win condition (e.g. PROTECT_ONE on a barrel) has a real type
# to check instead of assuming "not player-controlled" means "enemy" — see
# BattleActorData.Type, which has three values, not two.
func _spawn_actors() -> void:
	var player_units: Array[BattleActor] = []
	var enemy_units: Array[BattleActor] = []
	var neutral_units: Array[BattleActor] = []

	for marker in get_tree().get_nodes_in_group("actor_markers"):
		if not marker is ActorMarker:
			continue
		if marker.actor_data == null:
			push_warning("battle_scene: ActorMarker '%s' has no actor_data assigned — skipping" % marker.name)
			continue

		# markers are parented under the ElevationN layer they stand on — the
		# parent is what disambiguates elevation, since a world position alone
		# maps to the same (x,y) on every layer
		var elevation := _layer_elevation(marker.get_parent())
		if elevation < 0:
			push_warning("battle_scene: ActorMarker '%s' must be a child of an Elevation layer (parent is '%s') — skipping" % [marker.name, marker.get_parent().name])
			continue
		var cell := world_to_grid(marker.global_position, elevation)
		if _battle_grid.get_tile(cell) == null:
			push_warning("battle_scene: ActorMarker '%s' resolved to %s, which has no tile — skipping" % [marker.name, cell])
			continue
		#print("[SPAWN] marker: %s | global_pos: %s | elevation: %d | resolved_cell: %s" % [
			#marker.name,
			#marker.global_position,
			#elevation,
			#cell
		#])

		if marker.actor_data is UnitData:
			var unit_data: UnitData = marker.actor_data
			var unit: Unit = _spawn_unit(cell, unit_data)
			if unit == null:
				push_error("battle_scene: _spawn_unit returned null for '%s'" % unit_data.name)
				continue
			_register_by_affiliation(unit, unit_data.type, player_units, enemy_units, neutral_units)

		elif marker.actor_data is BattleObjectData:
			var object_data: BattleObjectData = marker.actor_data.duplicate_for_instance()
			var object := _spawn_object(cell, object_data, object_data.scene)
			if object == null:
				push_error("battle_scene: _spawn_object returned null for '%s'" % object_data.object_name)
				# objects don't join player_units/enemy_units — they don't take turns —
				# but they still exist on the grid and are affiliation-aware for
				# win-condition checks (see BattleManager.current_win_condition)

		else:
			push_warning("battle_scene: ActorMarker '%s' has unrecognized actor_data type" % marker.name)

	_turn_queue.setup(player_units, enemy_units, neutral_units)
	#TODO: Uncomment this before release/export
	#await _battle_ui.on_battle_start()
	BattleManager.call_deferred("start_battle", player_units, enemy_units)

# sorts a newly spawned unit into the correct turn-queue array based on its
# authored affiliation
func _register_by_affiliation(unit: Unit, type: BattleActorData.Type, player_units: Array[BattleActor], enemy_units: Array[BattleActor], neutral_units: Array[BattleActor]) -> void:
	match type:
		BattleActorData.Type.PLAYER:
			player_units.append(unit)
		BattleActorData.Type.ENEMY:
			enemy_units.append(unit)
		BattleActorData.Type.NEUTRAL:
			neutral_units.append(unit)

# instantiates a Unit scene, resolves its stats, and places it on the grid
# uses unit_data.get_scene() (unit override -> job scene -> generic Unit.tscn)
# rather than a single hardcoded scene, so each job/unit can carry its own
# inherited scene instead of swapping sprite_frames at runtime
func _spawn_unit(cell: Vector3i, unit_data: UnitData) -> BattleActor:
	var unit_scene: PackedScene = unit_data.get_scene()
	var unit: Unit = unit_scene.instantiate()
	unit_data.resolve()
	unit.global_position = stand_position(cell)
	add_child(unit)
	unit.setup(unit_data, cell)
	_battle_grid.place_unit(unit, cell)
	_battle_camera.snap_to(unit.global_position)
	return unit

# instantiates a BattleObject and places it on the grid — mirror of _spawn_unit
func _spawn_object(cell: Vector3i, object_data: BattleObjectData, scene: PackedScene) -> BattleObject:
	var object: BattleObject = scene.instantiate()
	var visual_pos := stand_position(cell)
	object.global_position = visual_pos
	add_child(object)
	object.setup(object_data, cell, _battle_grid)
	_battle_grid.place_object(object, cell)
	
	#print("[SPAWN] object: %s | grid_cell: %s | visual_pos: %s | tile_origin: %s" % [
		#object_data.object_name,
		#cell,
		#visual_pos,
		#grid_to_world(cell)
	#])
	
	return object
	
func _spawn_from_scenario(scenario: BattleScenario) -> void:
	var open_cells: Array[Vector3i] = []
	for cell in _battle_grid.get_all_cells():
		if _battle_grid.is_walkable(cell) and not _battle_grid.is_cell_occupied(cell):
			open_cells.append(cell)
	open_cells.shuffle()

	var player_units: Array[BattleActor] = []
	var enemy_units: Array[BattleActor] = []

	for spec in scenario.player_unit_specs:
		if open_cells.is_empty():
			push_warning("BattleTestRunner: ran out of open cells — player roster truncated")
			break
		var unit = _spawn_unit(open_cells.pop_back(), spec["unit_data"])
		var seed_effect: int = spec.get("seed_effect", EffectId.Id.NONE)
		if seed_effect != EffectId.Id.NONE:
			unit.data.apply_effect(seed_effect)
		player_units.append(unit)

	for spec in scenario.enemy_unit_specs:
		if open_cells.is_empty():
			push_warning("BattleTestRunner: ran out of open cells — enemy roster truncated")
			break
		var unit = _spawn_unit(open_cells.pop_back(), spec["unit_data"])
		var seed_effect: int = spec.get("seed_effect", EffectId.Id.NONE)
		if seed_effect != EffectId.Id.NONE:
			unit.data.apply_effect(seed_effect)
		enemy_units.append(unit)

	var object_scene_path := "res://Scenes/Battle/Objects/Object.tscn"
	if ResourceLoader.exists(object_scene_path):
		var object_scene: PackedScene = load(object_scene_path)
		for spec in scenario.object_specs:
			if open_cells.is_empty():
				break
			_spawn_object(open_cells.pop_back(), spec, object_scene)
	elif not scenario.object_specs.is_empty():
		push_warning("BattleTestRunner: no BattleObject.tscn found — skipping %d object spawns" % scenario.object_specs.size())

	_turn_queue.setup(player_units, enemy_units)
	BattleManager.call_deferred("start_battle", player_units, enemy_units)	

# =============================================================================
# GRID / WORLD
# =============================================================================

# converts a grid cell (Vector3i) to a world position using the correct elevation layer
func grid_to_world(cell: Vector3i) -> Vector2:
	#fetch BattleTileData from cell vector
	var tile = _battle_grid.get_tile(cell)
	if tile == null:
		return Vector2.ZERO
	# object-top tiles live at an elevation with no layer of its own; fall back to
	# any layer (all share position, so the (x,y) mapping is identical)
	var layer: TileMapLayer = _battle_grid.get_layer(cell.z)
	if layer == null:
		layer = _battle_grid.get_reference_layer()
	if layer == null:
		return Vector2.ZERO
	var local_pos = layer.map_to_local(Vector2i(cell.x, cell.y))
	var world_pos = layer.to_global(local_pos)
	world_pos.y += tile.surface_drop - Constants.TILE_ORIGIN_OFFSET
	return world_pos

# where an actor on this cell is drawn: the surface, or below it when wading.
# grid_to_world is the surface itself (highlights, cursor, tile effects)
func stand_position(cell: Vector3i) -> Vector2:
	var tile := _battle_grid.get_tile(cell)
	if tile == null:
		return Vector2.ZERO
	return grid_to_world(cell) + Vector2(0, tile.stand_drop() - tile.surface_drop)

# converts a world position (Vector2) to a grid cell (Vector3i) at the given elevation
# exact inverse of grid_to_world. Pure conversion: it does not check that a tile
# exists there — callers validate with _battle_grid.get_tile(). (It used to return
# Vector3i.ZERO on a miss, which is a real cell and silently spawned actors at 0,0,0.)
func world_to_grid(world_pos: Vector2, elevation: int) -> Vector3i:
	# same fallback as grid_to_world: all layers share position, so any one
	# gives the same (x,y) mapping for elevations without a layer of their own
	var layer: TileMapLayer = _battle_grid.get_layer(elevation)
	if layer == null:
		layer = _battle_grid.get_reference_layer()
	if layer == null:
		push_error("battle_scene: world_to_grid called with no terrain layers built")
		return Vector3i(0, 0, elevation)
	var cell_2d := layer.local_to_map(layer.to_local(world_pos + Vector2(0, Constants.TILE_ORIGIN_OFFSET)))
	var cell := Vector3i(cell_2d.x, cell_2d.y, elevation)
	# a point on a half-step surface: take it if its centre is the nearer one
	var low_2d := layer.local_to_map(layer.to_local(world_pos + Vector2(0, Constants.TILE_ORIGIN_OFFSET - Constants.HALF_STEP_PX)))
	var low := Vector3i(low_2d.x, low_2d.y, elevation)
	var sunk := _battle_grid.get_tile(low)
	if sunk != null and sunk.surface_drop > 0 \
			and world_pos.distance_to(grid_to_world(low)) < world_pos.distance_to(grid_to_world(cell)):
		return low
	return cell

# finds the first valid reachable Vector3i cell matching the clicked Vector2i position
# returns null if no valid cell is found — always reads from _turn_context, so the check
# is always against whichever unit is actually active, never a stale reference
func _find_reachable_cell(cell: Vector2i):
	if _turn_context == null:
		return null
	var tile = _battle_grid.get_tile_at_highest_elevation(cell)
	if tile == null:
		return null
	var target = Vector3i(cell.x, cell.y, tile.elevation)
	var targeting = BattleManager.current_state == BattleManager.BattleState.TARGET_SELECT
	if _turn_context.is_reachable(target, targeting):
		return target
	return null

# =============================================================================
# INPUT HANDLERS
# =============================================================================

# moves the cursor to the hovered cell. CharacterInfo is NOT updated here — it
# reacts to the cursor's own cell_changed signal (see _on_cursor_cell_changed),
# so a frozen cursor (which we stop moving below) keeps the panel pinned.
func _on_cell_hovered(cell: Vector2i) -> void:
	if _battle_grid == null:
		return
	# the direction preview follows the mouse itself, not the cursor: squares past
	# the map edge have no tile for the cursor to move to
	if BattleManager.current_state == BattleManager.BattleState.DIRECTION_SELECT:
		_preview_direction(_direction_at(cell))
		if _direction_markers.has(cell) and _battle_grid.get_tile_at_highest_elevation(cell) == null:
			return
	var tile = _battle_grid.get_tile_at_highest_elevation(cell)
	if tile == null:
		if _cursor.is_visible and not _cursor.get_is_frozen():
			_cursor.hide_cursor()
		return
	var destination = grid_to_world(Vector3i(cell.x, cell.y, tile.elevation))
	if not _cursor.is_visible:
		_cursor.show_cursor()

	if not _cursor.get_is_frozen():
		_cursor.move_cursor(destination, Vector3i(cell.x, cell.y, tile.elevation))

# reflects whatever the cursor is now pointing at in the CharacterInfo panel.
# get_actor_at checks both units AND objects (unit takes priority if both
# somehow occupy the same cell) — using get_unit_at here would silently never
# show CharacterInfo for objects at all.
func _on_cursor_cell_changed(cell: Vector3i) -> void:
	var actor: BattleActor = _battle_grid.get_actor_at(cell)
	if actor != null:
		_character_info.set_hovered_actor(actor)
	else:
		_character_info.clear_hovered_actor()

	if BattleManager.current_state == BattleManager.BattleState.MOVE_SELECT:
		_update_move_preview(cell)
	elif BattleManager.current_state == BattleManager.BattleState.TARGET_SELECT:
		_update_target_preview(cell)

# Draws the route the unit would take to the hovered cell — through any placed
# waypoints — so the player sees exactly which tiles (and hazards) they'll cross
# before committing. Only reachable cells preview; anything else clears it.
func _update_move_preview(cell: Vector3i) -> void:
	_last_move_preview_cell = cell
	if not _turn_context.reachable_move_cells.has(cell):
		_highlight_manager.clear_move_path()
		return
	var plan = _move_planner.plan_to(cell)
	var path_cells: Array = []
	for step in plan["steps"]:
		path_cells.append(step.cell)
	_highlight_manager.show_move_path(path_cells, plan["waypoint_cells"], grid_to_world, plan["valid"])

# Line abilities: hovering any tile of a direction's line marks that whole line
# as the tiles the ability will hit. Anything else clears the preview.
func _update_target_preview(cell: Vector3i) -> void:
	if _turn_context == null or _turn_context.ability_lines.is_empty():
		return
	var line := _turn_context.line_for_cell(cell)
	if line.is_empty():
		_highlight_manager.clear_move_path()
		return
	_highlight_manager.show_affected_cells(line, grid_to_world)

# routes cell selection to the appropriate BattleManager action based on current state
func _on_cell_selected(cell: Vector2i) -> void:
	match BattleManager.current_state:
		BattleManager.BattleState.MOVE_SELECT:
			var target = _find_reachable_cell(cell)
			if target != null:
				# commit the FULL planned route (through any waypoints), not a fresh
				# shortest path — but only if it fits range; an over-budget detour is
				# ignored so the click can't silently drop waypoints or overspend
				var plan = _move_planner.plan_to(target)
				if plan["valid"]:
					_previous_cell = _turn_context.unit.grid_position
					_pending_move_steps = plan["steps"]
					await BattleManager.confirm_move(target)
		BattleManager.BattleState.TARGET_SELECT:
			var target = _find_reachable_cell(cell)
			if target != null:
				await BattleManager.confirm_target(target)
		BattleManager.BattleState.DIRECTION_SELECT:
			var direction := _direction_at(cell)
			if direction != Direction.NONE:
				await BattleManager.confirm_direction(direction)
		_:
			var tile: BattleTileData = _battle_grid.get_tile_at_highest_elevation(cell)
			if tile == null:
				return
			var full_cell := Vector3i(cell.x, cell.y, tile.elevation)
			var has_actor := tile.unit_ref != null or tile.object_ref != null
			# every click re-evaluates the clicked cell, overriding any prior
			# freeze: land on an actor -> (re)freeze the cursor there; land on
			# empty ground -> release the freeze so the cursor follows the mouse
			# again. Moving the cursor first covers the case where an existing
			# freeze had it parked on a different cell.
			_cursor.unfreeze_cursor()
			_cursor.move_cursor(grid_to_world(full_cell), full_cell)
			if has_actor:
				_cursor.freeze_cursor()

# Shift+click during move selection: add the clicked reachable cell as a route
# waypoint (if the detour through it still fits range), then redraw the preview.
func _on_waypoint_placed(cell: Vector2i) -> void:
	# waypoints are a move-selection concept only; a shift-click anywhere else
	# should behave like a plain click rather than being silently swallowed
	if BattleManager.current_state != BattleManager.BattleState.MOVE_SELECT:
		_on_cell_selected(cell)
		return
	var target = _find_reachable_cell(cell)
	if target == null:
		return
	if _move_planner.add_waypoint(target):
		# redraw against wherever the cursor currently points so the newly forced
		# detour is reflected immediately, without waiting for the next mouse move
		_update_move_preview(_last_move_preview_cell)

# =============================================================================
# COLUMN DIRECTION PICK
# =============================================================================

# which way a click at this 2D cell would blow: a direction square first, else
# the tile there, if it's in line with the chosen one
func _direction_at(cell: Vector2i) -> Direction.Cardinal:
	if _direction_markers.has(cell):
		return _direction_markers[cell]
	var tile = _battle_grid.get_tile_at_highest_elevation(cell)
	if tile == null:
		return Direction.NONE
	return AbilityLine.pick_direction(BattleManager.target_origin, Vector3i(cell.x, cell.y, tile.elevation))

# highlights the whole column and points an arrow the hovered way
func _preview_direction(direction: Direction.Cardinal) -> void:
	_clear_preview_arrow()
	_style_direction_markers(direction)
	if direction == Direction.NONE:
		_highlight_manager.clear_move_path()
		return
	var origin := BattleManager.target_origin
	_highlight_manager.show_affected_cells(AbilityLine.column(_battle_grid, origin, direction), grid_to_world)
	_preview_arrow = _make_arrow(Vector2i(origin.x, origin.y), origin.z, direction, _tile_visual_manager.get_effect_color(EffectId.Id.WINDY))

# With a direction hovered, its square stays orange; the opposite one is part of
# the same column, so its arrow turns to blow that way too; the two sides are
# greyed out. With none hovered, all four are orange and point outward.
func _style_direction_markers(selected: Direction.Cardinal) -> void:
	for side in _marker_visuals:
		var visual: Dictionary = _marker_visuals[side]
		var opposite: bool = selected != Direction.NONE and side == Direction.opposite(selected)
		var dimmed: bool = selected != Direction.NONE and side != selected and not opposite
		_highlight_manager.set_direction_square_dimmed(visual["square"], dimmed)
		var heading: Direction.Cardinal = selected if opposite else side
		if visual["heading"] != heading:
			visual["arrow"].queue_free()
			visual["arrow"] = _make_arrow(Vector2i(visual["cell"].x, visual["cell"].y), visual["cell"].z, heading, Color.WHITE)
			visual["heading"] = heading
		visual["arrow"].modulate.a = EffectVisualStyle.ARROW_DIMMED_OPACITY if dimmed else EffectVisualStyle.ARROW_OPACITY

# an orange square and an outward arrow on each side of the chosen tile
func _show_direction_markers() -> void:
	var markers := AbilityLine.direction_markers(_battle_grid, BattleManager.target_origin)
	for cell in markers:
		var cell_2d := Vector2i(cell.x, cell.y)
		_direction_markers[cell_2d] = markers[cell]
		var layer := _layer_for(cell.z)
		var world := layer.to_global(layer.map_to_local(cell_2d)) - Vector2(0, Constants.TILE_ORIGIN_OFFSET)
		_marker_visuals[markers[cell]] = {
			"cell": cell,
			"heading": markers[cell],
			"square": _highlight_manager.show_direction_square(cell, world),
			"arrow": _make_arrow(cell_2d, cell.z, markers[cell], Color.WHITE),
		}

func _layer_for(elevation: int) -> TileMapLayer:
	var layer: TileMapLayer = _battle_grid.get_layer(elevation)
	return layer if layer != null else _battle_grid.get_reference_layer()

# works for cells with no tile: only the layer's cell-to-world mapping is used
func _make_arrow(cell_2d: Vector2i, elevation: int, direction: Direction.Cardinal, color: Color) -> Node2D:
	var layer := _layer_for(elevation)
	var arrow := DirectionArrow.new()
	arrow.setup(direction, color)
	add_child(arrow)
	var offset := Vector2(0, TileVisualManager.LIGHT_Y_OFFSET - Constants.TILE_ORIGIN_OFFSET / 2.0)
	arrow.global_position = (layer.to_global(layer.map_to_local(cell_2d)) + offset).round()
	arrow.z_index = DepthOrder.floating_z(_battle_grid, Vector3i(cell_2d.x, cell_2d.y, elevation))
	return arrow

func _clear_preview_arrow() -> void:
	if _preview_arrow != null:
		_preview_arrow.queue_free()
		_preview_arrow = null

func _clear_direction_select() -> void:
	_clear_preview_arrow()
	for visual in _marker_visuals.values():
		visual["arrow"].queue_free()
	_marker_visuals.clear()
	_direction_markers = {}
	_highlight_manager.clear_direction_squares()

# cancels the current sub-selection and returns to ACTION_SELECT
func _on_cell_cancelled() -> void:
	# in move selection, cancel first peels back the most recent waypoint (undo)
	# and only falls through to leaving the move once no waypoints remain
	if BattleManager.current_state == BattleManager.BattleState.MOVE_SELECT and _move_planner.pop_waypoint():
		_update_move_preview(_last_move_preview_cell)
		return
	_cursor.unfreeze_cursor()
	# a move that struck a hazard along the way is locked in — no take-backs once
	# the unit has already paid the price for the path it chose
	if (BattleManager.current_state == BattleManager.BattleState.ACTION_SELECT and
		_previous_cell != Vector3i(999,999,999)) and \
		not _turn_context.unit.data.has_acted and \
		not _unit_mover.struck_hazard:
		_battle_grid.move_actor(_turn_context.unit, _turn_context.unit.grid_position, _previous_cell)
		_turn_context.unit.global_position = grid_to_world(_previous_cell)
		_battle_camera.pan_to(grid_to_world(_previous_cell))
		_turn_context.unit.reset_move()
		_battle_hud.refresh()
		_previous_cell = Vector3i(999, 999, 999)
	else:
		BattleManager.cancel_action()

# =============================================================================
# BATTLE STATE
# =============================================================================

# responds to battle state changes by updating highlights and clearing stale query data
func _on_battle_state_changed(new_state: BattleManager.BattleState) -> void:
	_clear_direction_select()
	match new_state:
		BattleManager.BattleState.DIRECTION_SELECT:
			_highlight_manager.clear()
			_highlight_manager.show_move_range({ BattleManager.target_origin: true }, grid_to_world)
			_show_direction_markers()
		BattleManager.BattleState.MOVE_SELECT:
			# the board may have shifted since this turn began (a shove, a gust)
			_turn_context.refresh_move_range(_pathfinder)
			# the range lives in _turn_context only — display that, never a separate copy
			_highlight_manager.show_move_range(_turn_context.reachable_move_cells, grid_to_world)
			# arm the route planner for this move; waypoints start empty (fast/default
			# path is the plain shortest route until the player shift-clicks detours)
			_move_planner.begin(_pathfinder, _turn_context.unit, _turn_context.unit.grid_position, _turn_context.move_query)
			_last_move_preview_cell = Vector3i(999, 999, 999)
			await get_tree().create_timer(1).timeout
		BattleManager.BattleState.ACTION_SELECT:
			# the active unit died mid-turn: its turn is over
			if not BattleManager.active_unit.is_alive():
				BattleManager.resolve_outcome()
				if BattleManager.battle_over:
					return
				_turn_queue.start_next_turn()
			_move_planner.clear()
			_highlight_manager.clear()
			if _turn_context != null:
				_turn_context.clear_ability()
		BattleManager.BattleState.ABILITIES_SELECT:
			pass
		BattleManager.BattleState.TARGET_SELECT:
			_highlight_manager.clear_move_path()	# a direction preview, after cancel
			_highlight_manager.show_move_range(_turn_context.reachable_target_cells, grid_to_world)
			# the cursor may already sit on a line: preview it without waiting for a move
			_update_target_preview(_cursor.cell)
		BattleManager.BattleState.RESOLVING:
			_highlight_manager.clear()
			if _turn_context.unit.data.has_moved && _turn_context.unit.data.has_acted:
				_previous_cell = Vector3i(999,999,999)
		BattleManager.BattleState.TERRAIN_TURN:
			if _battle_grid.active_effect_cells.is_empty() and _battle_grid.active_effect_objects.is_empty():
				DebugLog.battle_state("terrain turn has nothing to tick — skipping straight to next turn")
				BattleManager.end_turn()
				return

			var processor = TerrainTurnProcessor.new()
			# the processor opens AND closes its own (lazy) cinematic sequence
			# via begin_batch/end_batch — no end_sequence() to balance here, or
			# the bars would fade out even on a turn that opened nothing.
			await processor.process_terrain_turn(_battle_grid, _unit_mover, _effect_executor, _cinematic_director)
			await _cinematic_director.wait_until_idle()
			await get_tree().create_timer(0.5).timeout
			BattleManager.end_turn()
		BattleManager.BattleState.BATTLE_END:
			BattleManager.reset()

# connects the new active unit's signals to the HUD and updates camera and turn state.
# this is the single authoritative point where "who's acting" is established for the scene —
# _turn_context is built here, atomically, from the same unit reference BattleManager just set
# as active_unit. No other function may assign _turn_context, so there is nowhere for a stale
# unit reference to leak in and desync from BattleManager.active_unit.
# A unit's platform (a walkable object) was destroyed; the grid already dropped
# it onto the object's old base cell — tween it down to that cell's world spot
# and refresh its z-index (it's on real ground now, no longer an object top).
func _on_rider_dropped(rider: BattleActor, cell: Vector3i) -> void:
	rider.update_z_index()
	var target := grid_to_world(cell)
	var tween := rider.create_tween()
	tween.tween_property(rider, "global_position", target, 0.25).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)

func _on_active_unit_changed(unit: Unit) -> void:
	_turn_context = TurnContext.for_unit(unit, _pathfinder)

	_battle_camera.pan_to(grid_to_world(unit.grid_position))
	#_previous_unit = unit
	_previous_cell = Vector3i(999,999,999)
# =============================================================================
# ABILITY / MOVEMENT EXECUTION
# =============================================================================

# stores the selected ability for use when TARGET_SELECT state is entered.
# guards against desync: if this ever fires for a unit other than _turn_context's own,
# that's a bug upstream — fail loudly here rather than silently computing a target range
# for the wrong unit (which is exactly how the original self-targeting bug slipped through).
func _on_ability_selected(unit: Unit, ability: AbilityData) -> void:
	if _turn_context == null or unit != _turn_context.unit:
		push_error("Ability selected for a unit that doesn't match the active turn context")
		return
	_turn_context.select_ability(ability, _pathfinder)

# kicks off unit movement animation via UnitMover using the turn context's move query.
# NOTE: no consume_move here — BattleManager.confirm_move owns turn-resource
# consumption; doing it in both places double-fired the move_consumed signal.
func _on_unit_moved(unit: Unit, to_cell: Vector3i) -> void:
	# prefer the route the player actually planned (through their waypoints);
	# fall back to a fresh shortest path for moves that set none (e.g. AI)
	var steps: Array[MovementStep] = _pending_move_steps
	if steps.is_empty():
		steps = _pathfinder.get_movement_path(unit.grid_position, to_cell, _turn_context.move_query, unit)
	_pending_move_steps = []
	var seq := MovementSequence.create(steps)
	_unit_mover.start_sequence(unit, seq)

# kicks off ability execution via UnitAbilityExecutor.
# NOTE: no consume_ability here — see note on _on_unit_moved.
func _on_unit_ability(caster: Unit, target_cell: Vector3i, ability: AbilityData, camera: BattleCamera, direction: Direction.Cardinal) -> void:
	_unit_ability_executor.execute_ability(caster, target_cell, ability, camera, _action_resolver, _effect_executor, direction)

# =============================================================================
# DEBUG
# =============================================================================

# prints all grid cells with their elevation, terrain type, and walkability
func _debug_print_grid() -> void:
	for cell in _battle_grid.get_all_cells():
		var tile = _battle_grid.get_tile(cell)
		print(cell, " → elevation: ", tile.elevation, " terrain: ", tile.terrain_type, " is_walkable: ", str(tile.is_walkable))
