class_name WindyHandler
extends EffectHandler

# WINDY: a gust on a tile. An actor entering it is FEATHERed and pushed along
# the gust's direction until it leaves the windy tiles (ForcedMovement PUSH).
#
# Wind never spreads: it lies in straight columns, laid down by whatever
# summons it (Call Wind's line, a map vent), and its heading is fixed when it
# lands: taken from the applying context's direction in on_applied. A gust
# landing on an already windy tile redirects it (the latest wind wins). A WINDY
# tile with no heading is still air: nothing gets pushed.

const EFFECT = EffectId.Id.WINDY
# TODO: damage scaling
const CRASH_MULTIPLIER: float = 1.0

var _push: ForcedMovement = _build_push()

func _build_push() -> ForcedMovement:
	var force: ForcedMovement = ForcedMovement.new()
	force.movement_type = MovementSequence.MovementType.PUSH
	force.suppressed_effects = [EFFECT, EffectId.Id.FEATHER, EffectId.Id.SLIPPERY]
	force.crash_multiplier = CRASH_MULTIPLIER	# blown into a wall, an edge or a body that can't give way
	force.moves_bodies = true
	force.moves_objects = true
	force.continues_past = _continues_past
	force.configure_sequence = MovementEasing.gust
	return force

# the push a gust gives, for predicting it
func force() -> ForcedMovement:
	return _push

# whether a gust would carry this actor off (see _lift), without touching it
static func can_carry(actor: BattleActor) -> bool:
	if actor is BattleObject and not actor.data.is_movable:
		return false
	if actor.is_alive() and actor.has_effect(EffectId.Id.FEATHER):
		return true
	return not actor.data.immunities.has(EffectId.Id.FEATHER)

func get_effect_config() -> EffectConfig:
	var config = EffectConfig.new()
	config.propagation_style = PropagationStyle.NONE
	config.has_visual_effects = true
	config.appears_all_at_once = true
	config.spreads_to_occupants = false
	config.spreads_on_entry = false	# entering a gust FEATHERs and pushes; it never makes the actor windy
	return config

@warning_ignore("unused_parameter")
func on_applied(target, instance: EffectInstance, context: EffectContext, refreshed: bool) -> void:
	if context != null and context.direction != Direction.Cardinal.NONE:
		instance.direction = context.direction

# a gust that lands on someone shoves them right away
func on_landed(target, instance: EffectInstance, context: EffectContext) -> void:
	if context == null or context.direction == Direction.Cardinal.NONE:
		return
	if target is BattleTileData:
		if target.unit_ref != null:
			await on_actor_entered_tile(target.unit_ref, context.grid.get_tile(target.unit_ref.grid_position), instance, context)
		if target.object_ref != null:
			await on_actor_entered_tile(target.object_ref, context.grid.get_tile(target.object_ref.grid_position), instance, context)

func on_actor_entered_tile(actor: BattleActor, tile: BattleTileData, instance: EffectInstance, context: EffectContext) -> void:
	var lifted: bool = await _lift(actor, context)
	# no heading, no gust: a zero-direction push would build an empty path and
	# read as "fall in place", stopping the actor's walk dead on this tile
	if instance.direction == Direction.NONE or not lifted:
		return
	# awaited: the mover is shared, so the next push must wait for this one
	await _push.execute(actor, instance.direction, 999, context, context.mover.is_moving())
	print("wind: push initiated")
	print("		direction:	", Direction.name_of(instance.direction))

# whether the wind can carry this actor, feathering a living one if so. The
# feather the wind gives has no time limit (one granted by an ability keeps its
# own). A body takes no effects: it goes unless what it wears holds it down
func _lift(actor: BattleActor, context: EffectContext) -> bool:
	if actor is BattleObject and not actor.data.is_movable:
		return false
	if not actor.is_alive():
		return not actor.data.immunities.has(EffectId.Id.FEATHER)
	if not actor.has_effect(EffectId.Id.FEATHER):
		await _spread_effect(actor, EffectId.Id.FEATHER, context)
		if actor.has_effect(EffectId.Id.FEATHER):
			actor.data.get_effect(EffectId.Id.FEATHER).rounds_remaining = -1
	return actor.has_effect(EffectId.Id.FEATHER)

func _continues_past(tile: BattleTileData) -> bool:
	return tile.has_effect(EFFECT)
