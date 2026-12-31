class_name InputHandler
extends Node

signal cell_selected(cell: Vector2i)
signal cell_hovered(cell: Vector2i)
signal cell_cancelled
signal center_camera_called
# Shift+select — a secondary "route through here" gesture (movement waypoints),
# distinct from a plain select so fast/default movement stays a single click.
signal waypoint_placed(cell: Vector2i)

var _reference_layer: TileMapLayer = null
var _grid: BattleGrid = null
var _last_hovered_cell: Vector2i = Vector2i(-999, 999)

func setup(reference_layer: TileMapLayer, grid: BattleGrid = null) -> void:
	_reference_layer = reference_layer
	_grid = grid

func _unhandled_input(event: InputEvent) -> void:
	if _reference_layer == null:
		return
	if not BattleManager.active_unit == null:
		if event is InputEventMouseMotion and BattleManager.active_unit.data.is_player_controlled():
			var cell = _get_cell_under_mouse()
			if cell != _last_hovered_cell:
				_last_hovered_cell = cell
				emit_signal("cell_hovered", cell)
		if event.is_action_pressed("menu_select"):
			var cell = _get_cell_under_mouse()
			# Shift held turns a select into a waypoint placement; the mouse-button
			# event carries the modifier state directly, so no separate input action
			# is needed (and right-click is already taken by menu_cancel).
			if event is InputEventWithModifiers and event.shift_pressed:
				emit_signal("waypoint_placed", cell)
			else:
				emit_signal("cell_selected", cell)
		if event.is_action_pressed("menu_cancel"):
			emit_signal("cell_cancelled")
		if event.is_action_pressed("center_camera"):
			emit_signal("center_camera_called")

func _get_cell_under_mouse() -> Vector2i:
	var mouse_pos = get_mouse_global_pos()
	if _grid != null:
		return _grid.pick_cell(_reference_layer, mouse_pos)
	var local_pos = _reference_layer.to_local(mouse_pos)
	local_pos.y += Constants.TILE_ORIGIN_OFFSET  # offset upward to account for bottom origin
	return _reference_layer.local_to_map(local_pos)
	
func get_mouse_global_pos() -> Vector2:
	return _reference_layer.get_global_mouse_position()
