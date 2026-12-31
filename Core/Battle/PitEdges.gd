class_name PitEdges
extends Node2D

# Keeps the front of a half-step tile crisp: redraws its surface over the grass
# that spills onto it from the banks, and draws a thin line along each bank.

const TUFTS := 2.0		# pixels of grass left standing above an edge
const EDGE_COLOR := Color(0.07, 0.09, 0.04, 0.85)

var _grid: BattleGrid = null
var _pieces: Dictionary = {}	# Vector3i -> Node2D

func setup(grid: BattleGrid) -> void:
	_grid = grid
	for cell in grid.get_all_cells():
		rebuild(grid.get_tile(cell))

# call again whenever the tile's art changes
func rebuild(tile: BattleTileData) -> void:
	if not Footing.is_sunk(tile):
		return
	if _pieces.has(tile.cell):
		_pieces[tile.cell].free()
	var piece := Node2D.new()
	piece.z_as_relative = false
	piece.z_index = DepthOrder.terrain_z(tile.elevation)
	add_child(piece)
	_pieces[tile.cell] = piece
	var centre := Footing.surface(tile)
	_add_surface(piece, tile, centre)
	if Footing.is_bank(_grid, tile.cell + Footing.RIGHT):
		_add_line(piece, centre, 1)
	if Footing.is_bank(_grid, tile.cell + Footing.LEFT):
		_add_line(piece, centre, -1)

static func _diamond(c: Vector2, raise: float = 0.0) -> PackedVector2Array:
	return PackedVector2Array([c + Vector2(0, -8 - raise), c + Vector2(16, -raise), c + Vector2(16, 0),
		c + Vector2(0, 8), c + Vector2(-16, 0), c + Vector2(-16, -raise)])

func _add_surface(piece: Node2D, tile: BattleTileData, centre: Vector2) -> void:
	var layer := tile.source_layer
	var cell := Vector2i(tile.cell.x, tile.cell.y)
	var source := layer.tile_set.get_source(layer.get_cell_source_id(cell)) as TileSetAtlasSource
	if source == null:
		return
	var region := source.get_tile_texture_region(layer.get_cell_atlas_coords(cell))
	var origin: Vector2i = layer.get_cell_tile_data(cell).texture_origin
	var image_at := layer.to_global(layer.map_to_local(cell)) - Vector2(origin) - Vector2(region.size) / 2.0
	var shapes: Array = [_diamond(centre)]
	for side in [[Footing.RIGHT, Vector2(16, 0)], [Footing.LEFT, Vector2(-16, 0)], [Footing.FRONT, Vector2(0, 8)]]:
		if not Footing.is_bank(_grid, tile.cell + side[0]):
			continue
		var left: Array = []
		for shape in shapes:
			left.append_array(Geometry2D.clip_polygons(shape, _diamond(centre + side[1], TUFTS)))
		shapes = left
	for shape in shapes:
		var polygon := Polygon2D.new()
		polygon.texture = source.texture
		polygon.polygon = shape
		var uv := PackedVector2Array()
		for point in shape:
			uv.append(point - image_at + Vector2(region.position))
		polygon.uv = uv
		piece.add_child(polygon)

# a 2:1 pixel stair from the bottom point of the surface up one side
func _add_line(piece: Node2D, from: Vector2, side: int) -> void:
	for i in 8:
		var pixel := ColorRect.new()
		pixel.color = EDGE_COLOR
		pixel.size = Vector2(2, 1)
		pixel.position = from + Vector2(i * 2 * side - (2 if side < 0 else 0), -i - 1)
		pixel.mouse_filter = Control.MOUSE_FILTER_IGNORE
		piece.add_child(pixel)
