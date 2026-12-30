class_name DepthOrder
extends RefCounted

# The single place battle z-indices are computed. Every drawable that sits on
# the grid (terrain layers, actors, tile effect sprites, overlays, cursor, lights)
# asks here instead of re-deriving "lowest occluder" and object-top offsets.
#
# Each elevation e owns the band [e*S, e*S + S) with S = Z_INDEX_LAYER_STRIDE (16):
#
#   e*S + 0 ......... terrain of elevation e (+ layer "z_offset" meta, 0..3)
#   e*S + 1..3 ...... overlays on that terrain (range 1, path 2, arrow 3)
#   ... spare ...
#   O - 9 ........... tile effect sprite on a cell hidden by elevation e
#   O - 8 ........... actor / object on that cell
#   O - 7 ........... effect on an object's top   (object-top stack, drawn in
#   O - 6..-4 ....... overlays on an object's top  the OBJECT's band so the whole
#   O - 3 ........... cursor on an object's top    stack stays behind whatever
#   O - 2 ........... unit riding on the object    hides the object)
#   O - 1 ........... floating marker (wind arrow): over every actor and shadow
#                     in its band, still hidden by terrain in front of the cell
#
# where O = L*S and L is the elevation of the lowest tile drawn in front of the
# cell. With nothing in front, L = MAX_ELEVATION + 1 (the UNOCCLUDED band), so
# occluded and unoccluded drawables follow exactly the same layout.
# The terrain-level cursor is global, not per-cell: UNOCCLUDED_BAND_Z + SLOT_CURSOR
# sits above ALL terrain and overlays (max MAX_ELEVATION*S + 3) and below every
# unoccluded tile effect / actor, so it is never hidden by the tile it points at.
#
# Slots sit above O - S + 3 (the hidden cell's own terrain overlays at most) and
# below O (the occluding terrain), which is why the stride needs >= 12.

const SLOT_CURSOR := -10			# terrain-level cursor, unoccluded band only
const SLOT_TILE_EFFECT := -9
const SLOT_ACTOR := -8
const SLOT_TOP_EFFECT := -7
const SLOT_TOP_OVERLAY := -7		# + tier 1..3
const SLOT_TOP_CURSOR := -3
const SLOT_RIDER := -2
const SLOT_FLOATING := -1

static func terrain_z(elevation: int, z_offset: int = 0) -> int:
	return elevation * Constants.Z_INDEX_LAYER_STRIDE + z_offset

# an actor (unit or object) standing at cell. A unit on an object's top rides in
# the object's band, so a wall hiding the object hides its rider too.
static func actor_z(grid: BattleGrid, cell: Vector3i) -> int:
	var top_base = _object_top_base(grid, cell)
	if top_base != null:
		return _band(grid, top_base) + SLOT_RIDER
	return _band(grid, cell) + SLOT_ACTOR

# an actor mid-step between two cells. Uses the LOWER of the two, so a unit
# walking out from behind a wall stays behind it until it has actually arrived
# (callers reapply actor_z(to) once the step finishes).
static func moving_actor_z(grid: BattleGrid, from: Vector3i, to: Vector3i) -> int:
	return mini(actor_z(grid, from), actor_z(grid, to))

# a tile effect sprite (fire, ice...): one slot under an actor on the same tile;
# on an object top, just above the object sprite (the surface is the object)
static func tile_effect_z(grid: BattleGrid, cell: Vector3i) -> int:
	var top_base = _object_top_base(grid, cell)
	if top_base != null:
		return _band(grid, top_base) + SLOT_TOP_EFFECT
	return _band(grid, cell) + SLOT_TILE_EFFECT

# a flat overlay drawn on a tile (range/path highlight, force arrow). tier: 1..3
static func overlay_z(grid: BattleGrid, cell: Vector3i, tier: int) -> int:
	var top_base = _object_top_base(grid, cell)
	if top_base != null:
		return _band(grid, top_base) + SLOT_TOP_OVERLAY + tier
	return terrain_z(cell.z) + tier

# a marker that must read over units and their shadows (the wind arrow): the
# top slot of the cell's band, so it floats over every actor there but is
# still hidden by any terrain drawn in front of the cell, like the units are
static func floating_z(grid: BattleGrid, cell: Vector3i) -> int:
	var top_base = _object_top_base(grid, cell)
	return _band(grid, top_base if top_base != null else cell) + SLOT_FLOATING

# the selection cursor. On an object's top it joins that object's stack; on
# terrain it draws above every terrain layer (see SLOT_CURSOR).
static func cursor_z(grid: BattleGrid, cell: Vector3i) -> int:
	var top_base = _object_top_base(grid, cell)
	if top_base != null:
		return _band(grid, top_base) + SLOT_TOP_CURSOR
	return Constants.UNOCCLUDED_BAND_Z + SLOT_CURSOR

# an effect light on a tile
static func light_z(cell: Vector3i) -> int:
	return terrain_z(cell.z)

# the base of the occlusion band a drawable at cell belongs to: the bottom of the
# lowest occluding tile's elevation, or the unoccluded band if nothing is in front
static func _band(grid: BattleGrid, cell: Vector3i) -> int:
	var lowest := _lowest_occluder_z(grid, cell)
	if lowest < 0:
		return Constants.UNOCCLUDED_BAND_Z
	return terrain_z(lowest)

# for an object's stand-on (top) cell, the object's base cell; otherwise null.
# Top cells aren't in the occlusion map: their stack is ordered by the object's.
static func _object_top_base(grid: BattleGrid, cell: Vector3i):
	if grid == null:
		return null
	var tile := grid.get_tile(cell)
	if tile == null or not tile.is_object_top:
		return null
	return tile.object_base

# elevation of the lowest tile drawn in front of cell, or -1 if none.
# occlusion_map lists are sorted highest-first, so the lowest is last.
static func _lowest_occluder_z(grid: BattleGrid, cell: Vector3i) -> int:
	if grid == null:
		return -1
	var occluders: Array = grid.occlusion_map.get(cell, [])
	if occluders.is_empty():
		return -1
	return occluders[occluders.size() - 1].z
