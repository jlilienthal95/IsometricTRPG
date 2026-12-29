extends Node

var testing_mode: bool = false

const TILE_ORIGIN_OFFSET: int = 16
const TILE_WORLD_SIZE: float = 32.0  # world-space distance of one flat tile step
const MAX_ELEVATION: int = 14
const UNIT_EFFECT_OFFSET: int = TILE_ORIGIN_OFFSET + 10
const FADE_TIMER: float = 0.2
const ACTION_BUTTON_X = 24
const ACTION_BUTTON_Y = 16
const BASE_DAMAGE_UNIT: float = 10.0
const UNIT_ALPHA_FADE: float = 0.6

#Unit Stat Constants
# default unit base HP. Target curve (job modifiers 0.9-1.2 spread it):
#   lv1 25-50 · lv10 35-60 · lv20 45-70 · lv30 55-80  (~+1 HP per level)
# so authored unit bases should sit roughly in 28-40.
const UNIT_BASE_HP: int = 40
const UNIT_BASE_MP: int = 15
const UNIT_BASE_ATTACK: int = 20
const UNIT_BASE_DEFENSE: int = 16
const UNIT_BASE_MOVE_RANGE: int = 3
const UNIT_BASE_JUMP_HEIGHT: int = 2

# Default per-level growth: a FLAT amount added on top of (base * job_modifier)
# in UnitData.resolve_stats. Jobs override these (JobData.*_growth), the way
# FFT jobs / Fire Emblem classes set growth, so a Knight can toughen faster
# than an Archer.
#
# Balanced so HP, attack and defense all reach 1.75x their level-1 value by
# level 30 (40->70, 20->35, 16->28). With ActionResolver's ratio mitigation,
# equal units then take ~3.6 hits to kill each other at EVERY level instead of
# fights getting shorter as levels rise. Defense grows a bit slower than attack
# (common guidance) so armor never outpaces damage.
# move_range / jump_height / speed are categorical, not scaled.
const UNIT_HP_PER_LEVEL: float = 1.0
const UNIT_MP_PER_LEVEL: float = 2.0
const UNIT_ATTACK_PER_LEVEL: float = 0.5
const UNIT_DEFENSE_PER_LEVEL: float = 0.4

const BASE_EXP_PER_LEVEL: int = 100
const BASE_XP_REQ_MOD: float = 1.5

#Battle Constants
const BASE_CRIT_CHANCE: float = 0.05
const CRIT_MULTIPLIER: float = 2.0
const POWER_VARIANCE: float = 0.2
# how hard defense pushes back in ActionResolver.mitigation:
# damage *= attack / (attack + defense * DEFENSE_WEIGHT). 1.0 = equal attack and
# defense halve a hit; raise it to make defense stronger, lower it to weaken it.
const DEFENSE_WEIGHT: float = 1.0

# --- Z-index / occlusion layering ---
# Every elevation level owns a band of this many z-index slots: its terrain and
# tile highlights at the bottom, and, at the top, everything that stands BEHIND
# a tile of this elevation (occluded actors, their tile effects, an occluded
# object's top stack). The slot layout lives in DepthOrder, which is the only
# place z-indices are computed.
const Z_INDEX_LAYER_STRIDE: int = 16
# the band above the highest possible terrain: where anything with nothing in
# front of it draws (DepthOrder treats "unoccluded" as occluded by elevation MAX+1)
const UNOCCLUDED_BAND_Z: int = (MAX_ELEVATION + 1) * Z_INDEX_LAYER_STRIDE
# an actor with no occluders (ability visuals also fly at this z)
const UNOCCLUDED_ACTOR_Z_INDEX: int = UNOCCLUDED_BAND_Z - 8

#const ARROW_TRAVEL_DISTANCE: int = 50

# one elevation step is equivalent to this many flat grid steps for distance estimation.
# derived from elevation neighbor offset formula: one z level shifts x and y by 1 each.
const ELEVATION_DISTANCE_MULTIPLIER: int = 2

# reduces an arbitrary grid delta to a unit step on the XY plane (each axis
# signed to -1/0/1, z discarded). Vector3i.ZERO in -> Vector3i.ZERO out. Used
# for travel/knockback direction, where only the heading matters, not distance.
static func direction_step(delta: Vector3i) -> Vector3i:
	return Vector3i(signi(delta.x), signi(delta.y), 0)

# heading from one cell toward another, reduced to a unit XY step (z discarded).
# Same cell in -> Vector3i.ZERO out. Convenience over direction_step when you
# have the endpoints rather than the delta (e.g. knockback from source to target).
static func direction_between(from: Vector3i, to: Vector3i) -> Vector3i:
	return direction_step(to - from)

static func level_from_xp(current_exp: int) -> int:
	return floori(pow((current_exp / BASE_EXP_PER_LEVEL), 1.0 / BASE_XP_REQ_MOD))

# returns the 4 elevation-shifted neighbor cells exactly n levels above the given cell
static func get_elevation_neighbors_up(cell: Vector3i, n: int = 1) -> Array[Vector3i]:
	return [
		Vector3i(cell.x - (n + 1), cell.y - n, cell.z + n),	# front
		Vector3i(cell.x - (n - 1), cell.y - n, cell.z + n),	# behind
		Vector3i(cell.x - n, cell.y - (n + 1), cell.z + n),	# left
		Vector3i(cell.x - n, cell.y - (n - 1), cell.z + n),	# right
	]

# returns the 4 elevation-shifted neighbor cells exactly n levels below the given cell
static func get_elevation_neighbors_down(cell: Vector3i, n: int = 1) -> Array[Vector3i]:
	return [
		Vector3i(cell.x + (n + 1), cell.y + n, cell.z - n),	# front
		Vector3i(cell.x + (n - 1), cell.y + n, cell.z - n),	# behind
		Vector3i(cell.x + n, cell.y + (n + 1), cell.z - n),	# left
		Vector3i(cell.x + n, cell.y + (n - 1), cell.z - n),	# right
	]
