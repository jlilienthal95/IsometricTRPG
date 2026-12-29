class_name StaggeredHandler
extends EffectHandler

# STAGGERED: Knocked off balance (a wind crash, a heavy shove): the unit can't move on
# its next turn but can still act.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.STAGGERED

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status()
	config.blocks_movement = true
	return config
