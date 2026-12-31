class_name Footing
extends RefCounted

# Geometry of half-step tiles: where a sunk surface is on screen and which of
# the full-height tiles in front of it hide the bottom of whatever is on it.
# Nothing is re-layered; the hidden pixels are cut out by footing.gdshaderinc.

# front neighbours of a cell: screen right (+x), screen left (+y), and the corner
const RIGHT := Vector3i(1, 0, 0)
const LEFT := Vector3i(0, 1, 0)
const FRONT := Vector3i(1, 1, 0)

# true for a half-step tile drawn by a terrain layer (object tops aren't)
static func is_sunk(tile: BattleTileData) -> bool:
	return tile != null and tile.surface_drop > 0 and tile.source_layer != null

# a full-height tile that stands in front of its sunk neighbours
static func is_bank(grid: BattleGrid, cell: Vector3i) -> bool:
	var tile := grid.get_tile(cell)
	return tile != null and tile.surface_drop == 0 and not tile.is_object_top

# world position of the middle of a sunk tile's surface
static func surface(tile: BattleTileData) -> Vector2:
	var layer := tile.source_layer
	var centre := layer.to_global(layer.map_to_local(Vector2i(tile.cell.x, tile.cell.y)))
	return centre + Vector2(0, tile.surface_drop - Constants.TILE_ORIGIN_OFFSET)

# shader parameters cutting away what the banks around a sunk tile hide
static func rim(grid: BattleGrid, tile: BattleTileData) -> Dictionary:
	if not is_sunk(tile):
		return { "rim_on": false }
	return {
		"rim_on": true,
		"rim_center": surface(tile),
		"rim_right": is_bank(grid, tile.cell + RIGHT),
		"rim_left": is_bank(grid, tile.cell + LEFT),
		"rim_front": is_bank(grid, tile.cell + FRONT),
	}

static func apply(material: ShaderMaterial, parameters: Dictionary) -> void:
	for name in parameters:
		material.set_shader_parameter(name, parameters[name])
