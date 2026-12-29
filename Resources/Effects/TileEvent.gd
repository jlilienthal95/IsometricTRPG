class_name TileEvent
extends RefCounted

# A single thing that happened ON a tile, handed to every effect present on
# that tile via EffectHandler.on_tile_event. Deliberately event-shaped rather
# than actor-shaped: an ability striking an occupied tile and an arrow landing
# on an empty one both flow through the same hook, so effects like SLIPPERY
# (slide the occupant) or MAGNETIC (grab the projectile) each decide what a
# given event means to them.

enum Type {
	NONE,
	ABILITY_HIT,		# an ability's blow landed on the actor occupying this tile
	PROJECTILE_LANDED,	# a projectile arrived at this tile (occupied or not)
}

var type: Type = Type.NONE
var caster: Unit = null		# the source actor — origin of knockback/attribution
var force: AbilityForce.Level = AbilityForce.Level.NONE	# knockback strength of the source ability
# explicit knockback heading (unit XY step). ZERO = derive it from caster -> tile.
# Line abilities set it so everything along the line is pushed the way the line runs.
var direction: Vector3i = Vector3i.ZERO

static func create(type: Type, caster: Unit, force: AbilityForce.Level = AbilityForce.Level.NONE) -> TileEvent:
	var event = TileEvent.new()
	event.type = type
	event.caster = caster
	event.force = force
	return event
