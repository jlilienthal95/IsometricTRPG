class_name Direction
extends RefCounted

# The four grid directions, named by the screen diagonal each one runs along
# in the isometric view (measured with map_to_local: +x draws right-and-down).
#
#        NW (-x)   NE (-y)
#               \ /
#               / \
#        SW (+y)   SE (+x)
#
# A direction is always a Cardinal: headings on effects, a line's direction,
# which way a unit is walking or being pushed, the debug panel's choice. NONE
# means "no heading" (still air, not moving). Only grid arithmetic needs the
# cell offset: to_vector() / step() turn a Cardinal into it at that one point,
# and between() / from_vector() turn cell positions back into a Cardinal.
# Direction.NE etc. are shorthands for Cardinal.NE etc.
#
# Elevation: cells are elevation-shifted, so a cell n levels up sits at
# (x-n, y-n, z+n). Headings between cells are therefore measured on their
# ground footprints (x+z, y+z), never on the raw coordinates: a step up a ledge
# is (-2, -1, +1) raw but a plain NW step on the ground.

enum Cardinal { NONE, NE, SE, SW, NW }

const NONE := Cardinal.NONE
const NE := Cardinal.NE
const SE := Cardinal.SE
const SW := Cardinal.SW
const NW := Cardinal.NW

# every direction, in a fixed order (+x, -x, +y, -y: the order pathfinding has
# always expanded neighbours in, so tie-breaks between equal paths don't change)
const ALL: Array[Cardinal] = [SE, NW, SW, NE]

# the one-cell offset of each Cardinal, indexed by its value (z is always 0)
const _OFFSETS: Array[Vector3i] = [
	Vector3i.ZERO,			# NONE
	Vector3i(0, -1, 0),		# NE
	Vector3i(1, 0, 0),		# SE
	Vector3i(0, 1, 0),		# SW
	Vector3i(-1, 0, 0),		# NW
]

# the one-cell offset for a direction (ZERO for NONE)
static func to_vector(direction: Cardinal) -> Vector3i:
	return _OFFSETS[direction]

# the neighbouring cell at the same elevation
static func step(cell: Vector3i, direction: Cardinal) -> Vector3i:
	return cell + _OFFSETS[direction]

# the Cardinal for any XY delta: its larger axis wins (z ignored; a perfect
# diagonal goes to the x axis). Zero delta -> NONE.
static func from_vector(delta: Vector3i) -> Cardinal:
	if delta.x == 0 and delta.y == 0:
		return NONE
	if absi(delta.x) >= absi(delta.y):
		return SE if delta.x > 0 else NW
	return SW if delta.y > 0 else NE

static func name_of(direction: Cardinal) -> String:
	return Cardinal.keys()[direction]

# the heading from one cell toward another, read from their ground footprints
# so a change of elevation never skews it. Same ground -> NONE.
static func between(from: Vector3i, to: Vector3i) -> Cardinal:
	var ground_from := Vector3i(from.x + from.z, from.y + from.z, 0)
	var ground_to := Vector3i(to.x + to.z, to.y + to.z, 0)
	return from_vector(ground_to - ground_from)

# whether a direction draws toward the left of the screen (NW, SW): the side a
# sprite has to be flipped to face
static func is_screen_left(direction: Cardinal) -> bool:
	return direction == NW or direction == SW

static func opposite(direction: Cardinal) -> Cardinal:
	return from_vector(-_OFFSETS[direction])

# quarter turns, clockwise on screen: NE -> SE -> SW -> NW -> NE
static func rotate_clockwise(direction: Cardinal) -> Cardinal:
	var s := _OFFSETS[direction]
	return from_vector(Vector3i(-s.y, s.x, 0))

static func rotate_counterclockwise(direction: Cardinal) -> Cardinal:
	var s := _OFFSETS[direction]
	return from_vector(Vector3i(s.y, -s.x, 0))
