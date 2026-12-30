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
const CRASH_DAMAGE: int = 5

var _push: ForcedMovement = _build_push()

func _build_push() -> ForcedMovement:
	var force: ForcedMovement = ForcedMovement.new()
	force.movement_type = MovementSequence.MovementType.PUSH
	force.suppressed_effects = [EFFECT, EffectId.Id.FEATHER, EffectId.Id.SLIPPERY]
	force.crash_damage = CRASH_DAMAGE	# blown into a wall, an edge or a body that can't give way
	force.continues_past = _continues_past
	force.configure_sequence = MovementEasing.gust
	return force

func get_effect_config() -> EffectConfig:
	var config = EffectConfig.new()
	config.propagation_style = PropagationStyle.NONE
	config.has_visual_effects = true
	config.spreads_to_occupants = false
	config.spreads_on_entry = false	# entering a gust FEATHERs and pushes; it never makes the actor windy
	return config

@warning_ignore("unused_parameter")
func on_applied(target, instance: EffectInstance, context: EffectContext, refreshed: bool) -> void:
	if context != null and context.direction != Direction.Cardinal.NONE:
		instance.direction = context.direction
		if target is BattleTileData and target.unit_ref != null:
			print("Wind: attempting push")
			await on_actor_entered_tile(target.unit_ref, context.grid.get_tile(target.unit_ref.grid_position), instance, context)

func on_actor_entered_tile(actor: BattleActor, tile: BattleTileData, instance: EffectInstance, context: EffectContext) -> void:
	await _spread_effect(actor, EffectId.Id.FEATHER, context)
	# no heading, no gust: a zero-direction push would build an empty path and
	# read as "fall in place", stopping the actor's walk dead on this tile
	if instance.direction == Direction.NONE:
		return
	if actor.has_effect(EffectId.Id.FEATHER):
		# awaited: the mover is shared, so the next push must wait for this one
		await _push.execute(actor, instance.direction, 999, context, context.mover.is_moving())
		print("wind: push initiated")
		print("		direction:	", Direction.name_of(instance.direction))

func _continues_past(tile: BattleTileData) -> bool:
	return tile.has_effect(EFFECT)
