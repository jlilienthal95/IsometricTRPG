class_name DepthOrder
extends RefCounted

# The single place battle z-indices are computed. Every drawable that sits on
# the grid (terrain layers, actors, tile effect sprites, overlays, cursor, lights)
# asks here instead of re-deriving "lowest occluder" and object-top offsets.
#
# Band layout (stride = Constants.Z_INDEX_LAYER_STRIDE = 4):
#   elevation e terrain ............ e*4 (+ layer z_offset meta)
#   overlays on terrain ............ e*4 + tier (range 1, path 2, arrow 3)
#   tile effect, occluded .......... lowest_occluder*4 - 2
#   actor, occluded ................ lowest_occluder*4 - 1
#   tile effect, unoccluded ........ UNOCCLUDED - 1   (58)
#   actor / object, unoccluded ..... UNOCCLUDED       (59)
#   object-top effect .............. OBJECT_TOP_EFFECT  (60)
#   object-top overlays ............ OBJECT_TOP_OVERLAY + tier (61-63)
#   object-top cursor .............. OBJECT_TOP_CURSOR  (64)
#   unit standing on an object ..... OBJECT_TOP_RIDER   (65)

static func terrain_z(elevation: int, z_offset: int = 0) -> int:
	return elevation * Constants.Z_INDEX_LAYER_STRIDE + z_offset

# an actor (unit or object) standing at cell
static func actor_z(grid: BattleGrid, cell: Vector3i) -> int:
	if _is_object_top(grid, cell):
		return Constants.OBJECT_TOP_RIDER_Z_INDEX
	var lowest := _lowest_occluder_z(grid, cell)
	if lowest < 0:
		return Constants.UNOCCLUDED_ACTOR_Z_INDEX
	return terrain_z(lowest) - 1

# an actor mid-step between two cells. Uses the LOWER of the two, so a unit
# walking out from behind a wall stays behind it until it has actually arrived
# (callers reapply actor_z(to) once the step finishes).
static func moving_actor_z(grid: BattleGrid, from: Vector3i, to: Vector3i) -> int:
	return mini(actor_z(grid, from), actor_z(grid, to))

# a tile effect sprite (fire, ice...): one slot under an actor on the same tile,
# except on an object top, where the surface is the object sprite itself
static func tile_effect_z(grid: BattleGrid, cell: Vector3i) -> int:
	if _is_object_top(grid, cell):
		return Constants.OBJECT_TOP_EFFECT_Z_INDEX
	var lowest := _lowest_occluder_z(grid, cell)
	if lowest < 0:
		return Constants.UNOCCLUDED_TILE_EFFECT_Z_INDEX
	return terrain_z(lowest) - 2

# a flat overlay drawn on a tile (range/path highlight, force arrow). tier: 1..3
static func overlay_z(grid: BattleGrid, cell: Vector3i, tier: int) -> int:
	if _is_object_top(grid, cell):
		return Constants.OBJECT_TOP_OVERLAY_Z_INDEX + tier
	return terrain_z(cell.z) + tier

# the selection cursor; terrain_z is its scene-authored terrain-level z
static func cursor_z(grid: BattleGrid, cell: Vector3i, terrain_level_z: int) -> int:
	if _is_object_top(grid, cell):
		return Constants.OBJECT_TOP_CURSOR_Z_INDEX
	return terrain_level_z

# an effect light on a tile
static func light_z(cell: Vector3i) -> int:
	return terrain_z(cell.z)

static func _is_object_top(grid: BattleGrid, cell: Vector3i) -> bool:
	if grid == null:
		return false
	var tile := grid.get_tile(cell)
	return tile != null and tile.is_object_top

# elevation of the lowest tile drawn in front of cell, or -1 if none.
# occlusion_map lists are sorted highest-first, so the lowest is last.
static func _lowest_occluder_z(grid: BattleGrid, cell: Vector3i) -> int:
	if grid == null:
		return -1
	var occluders: Array = grid.occlusion_map.get(cell, [])
	if occluders.is_empty():
		return -1
	return occluders[occluders.size() - 1].z
