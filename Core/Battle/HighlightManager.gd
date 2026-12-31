class_name HighlightManager
extends Node

# Selection overlays: the movement/target range and the previewed move path.
# These are transient UI state that is redrawn on every hover and cleared on every
# selection change. Persistent effect visuals (tints, lights, force arrows) belong
# to TileVisualManager, which follows effect lifecycles, not selection.

const HIGHLIGHT_SCENE = preload("res://Scenes/Battle/HighlightTile.tscn")
const TILE_TINT_SHADER = preload("res://Scenes/Battle/tile_tint.gdshader")

# z tiers for tile overlays, stacked bottom to top. Arrows are drawn by
# TileVisualManager but share this ordering through highlight_z().
enum Tier { RANGE = 1, PATH = 2, ARROW = 3 }

# All overlay colors go through the tint shader, not modulate. The highlight art
# is blue, and modulate (a multiply) can only darken it, so it can't make it
# brighter or a different color. Range colors are a little more transparent than
# the path so the route still stands out on top of them.
const RANGE_COLOR := Color(0.0, 0.508, 0.913, 0.8)				# reachable tiles: bright blue
const RANGE_INVALID_COLOR := Color(1.0, 0.2, 0.2, 0.75)		# in range but not a valid target: red
const PATH_COLOR := Color(0.25, 1.0, 0.35, 0.9)				# route tiles: green
const PATH_WAYPOINT_COLOR := Color(1.0, 0.8, 0.1, 0.98)		# waypoints: gold
const PATH_INVALID_COLOR := Color(1.0, 0.15, 0.15, 0.9)		# route exceeds range: red
const AFFECTED_COLOR := Color(1.0, 0.55, 0.1, 0.9)				# tiles an ability will hit: orange
const DIMMED_COLOR := Color(0.45, 0.45, 0.5, 0.55)				# a direction not being hovered: grey

var _grid: BattleGrid = null

# range overlays, cleared on selection change
var _active_highlights: Array[Node2D] = []
# move-path preview overlays. Kept in a separate list so the route can be redrawn
# on every hover without touching the range highlight underneath.
var _active_path_highlights: Array[Node2D] = []
# the squares beside a chosen tile while its direction is being picked
var _direction_highlights: Array[Node2D] = []

# tint materials are built once and shared by every overlay of that role
var _materials: Dictionary = {}		# Color -> ShaderMaterial

func setup(grid: BattleGrid) -> void:
	_grid = grid

# z-index for a tile overlay. Normally it's at terrain level, below actors. On an
# object-top tile it draws in the object's top stack, above the object sprite
# (see DepthOrder).
func highlight_z(cell: Vector3i, tier: int) -> int:
	return DepthOrder.overlay_z(_grid, cell, tier)

# =============================================================================
# RANGE
# =============================================================================

# cells: Vector3i -> bool. true = valid (blue), false = in range but invalid (red)
func show_move_range(cells: Dictionary, get_world_pos: Callable) -> void:
	clear_highlights()
	for cell in cells:
		var color := RANGE_COLOR if cells[cell] else RANGE_INVALID_COLOR
		_active_highlights.append(_spawn_overlay(cell, get_world_pos, Tier.RANGE, color))

func clear_highlights() -> void:
	_free_all(_active_highlights)

# =============================================================================
# MOVE PATH
# =============================================================================

# Draws the previewed route on top of the range highlight. Every tile the unit
# will cross is shown, player-placed waypoints get their own color, and the whole
# route turns red when it goes past the unit's range. Cleared and redrawn on every hover.
func show_move_path(path_cells: Array, waypoint_cells: Array, get_world_pos: Callable, valid: bool = true) -> void:
	clear_move_path()
	for cell in path_cells:
		var color := PATH_COLOR
		if not valid:
			color = PATH_INVALID_COLOR
		elif waypoint_cells.has(cell):
			color = PATH_WAYPOINT_COLOR
		_active_path_highlights.append(_spawn_overlay(cell, get_world_pos, Tier.PATH, color))

# the tiles a chosen ability will hit (e.g. a whole line), drawn over the range
# highlight on the path tier. Cleared by clear_move_path / clear.
func show_affected_cells(cells: Array, get_world_pos: Callable) -> void:
	clear_move_path()
	for cell in cells:
		_active_path_highlights.append(_spawn_overlay(cell, get_world_pos, Tier.PATH, AFFECTED_COLOR))

func clear_move_path() -> void:
	_free_all(_active_path_highlights)

# =============================================================================
# DIRECTION PICK
# =============================================================================

# an orange square at a spot beside the chosen tile. Takes a world position, not
# a lookup, because past a map edge there is no tile there.
func show_direction_square(cell: Vector3i, world_pos: Vector2) -> Node2D:
	var square := _spawn_overlay(cell, func(_c): return world_pos, Tier.RANGE, AFFECTED_COLOR)
	_direction_highlights.append(square)
	return square

func set_direction_square_dimmed(square: Node2D, dimmed: bool) -> void:
	square.get_node("Sprite2D").material = _tint_material(DIMMED_COLOR if dimmed else AFFECTED_COLOR)

func clear_direction_squares() -> void:
	_free_all(_direction_highlights)

# =============================================================================
# SHARED
# =============================================================================

# clears every selection overlay (range and path)
func clear() -> void:
	clear_highlights()
	clear_move_path()
	clear_direction_squares()

func _spawn_overlay(cell: Vector3i, get_world_pos: Callable, tier: int, color: Color) -> Node2D:
	var highlight: Node2D = HIGHLIGHT_SCENE.instantiate()
	add_child(highlight)
	highlight.global_position = get_world_pos.call(cell)
	highlight.z_index = highlight_z(cell, tier)
	# reset the scene's built-in 0.47 alpha modulate so the tint's own alpha
	# decides how opaque the overlay is
	var sprite: CanvasItem = highlight.get_node("Sprite2D")
	sprite.modulate = Color.WHITE
	sprite.material = _tint_material(color)
	# on a half-step tile the fill stops at the banks, like what stands there
	var tile: BattleTileData = _grid.get_tile(cell) if _grid != null else null
	if Footing.is_sunk(tile):
		sprite.material = sprite.material.duplicate()
		Footing.apply(sprite.material, Footing.rim(_grid, tile))
	return highlight

func _tint_material(color: Color) -> ShaderMaterial:
	if not _materials.has(color):
		var mat := ShaderMaterial.new()
		mat.shader = TILE_TINT_SHADER
		mat.set_shader_parameter("tint", color)
		_materials[color] = mat
	return _materials[color]

func _free_all(nodes: Array[Node2D]) -> void:
	for node in nodes:
		node.queue_free()
	nodes.clear()
