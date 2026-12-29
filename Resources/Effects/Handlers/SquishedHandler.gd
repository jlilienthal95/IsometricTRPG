class_name SquishedHandler
extends EffectHandler

# SQUISHED: Pinned under a fallen or shoved object: the unit can't move until it's
# freed.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.SQUISHED

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status()
	config.blocks_movement = true
	return config
